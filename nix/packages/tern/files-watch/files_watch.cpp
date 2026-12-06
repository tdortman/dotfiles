/**
 * @file
 * @brief Keeps the Files pane's Git change marks current.
 *
 * The Files pane reads Git status again when inotify reports a change in a folder it has
 * listed, and asks inotify only for entries appearing, going, moving and changing
 * attributes. A file written in place, a change in a folder the tree never opened, and a
 * commit or `git add` report nothing, so the marks stay as they were until some other
 * change comes.
 *
 * Tern's executable links this library, whose `inotify_add_watch`, `read` and `close`
 * stand in front of libc's. For a watch one of the pane's threads starts in a Git work tree:
 *
 * - a worker thread adds every folder below the pane's to the same inotify instance, and
 *   the Git folder of every work tree among them with its `logs`;
 * - a file closed after writing in any of these folders, and any other change in one the
 *   pane does not watch itself, reaches the pane as an attribute change: of that file, or
 *   of the entry, in the nearest folder the pane watches, that holds the changed one.
 *
 * Tern reads Git status only once a pane's watches fell silent, so the hook reports in
 * rounds at least `report_gap` apart: a build writing below the tree without a pause
 * would otherwise hold the marks back until it ends. The pane gets a round with its next
 * read, which the worker causes by queueing an event of the hook's own.
 *
 * Every other inotify instance and descriptor passes through untouched.
 */

// The fortified `read` is an inline definition this file's own would clash with.
#undef _FORTIFY_SOURCE

#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <utility>

namespace tern_files_watch {

/// @brief The events the Files pane asks inotify for.
constexpr uint32_t pane_events =
    IN_ATTRIB | IN_MOVED_FROM | IN_MOVED_TO | IN_CREATE | IN_DELETE | IN_DELETE_SELF | IN_MOVE_SELF;

/// @brief The events the pane's folders and the hook's own report.
constexpr uint32_t watched_events = pane_events | IN_CLOSE_WRITE;

/// @brief Folders the hook watches per pane watch at the most, nearest the pane's first;
/// the kernel keeps about a kilobyte for each.
constexpr size_t max_folders = 10'000;

using Clock = std::chrono::steady_clock;

/// @brief How long a round of the hook's reports to a pane waits for more after its
/// first: one file's creating, writing and closing, or one commit's files, make one round.
constexpr std::chrono::milliseconds settle{50};

/// @brief The least time between two rounds: twice the silence of about 300 ms Tern waits
/// for.
constexpr std::chrono::milliseconds report_gap{600};

/// @brief Descriptors from this one on pass through untouched.
constexpr int max_fd = 1 << 16;

enum class Kind : uint8_t {
    pane,      ///< A folder the pane watches.
    tree,      ///< A folder below the pane's, watched by the hook.
    git,       ///< A work tree's Git folder, for `index` and `HEAD`.
    git_logs,  ///< Its `logs`, for `HEAD`, which every commit appends to.
};

struct Folder {
    /// @brief The folder; of a Git folder the work tree's `.git`, which is it or names it.
    std::string path;
    Kind kind;
};

struct PathHash {
    using is_transparent = void;
    size_t operator()(std::string_view path) const noexcept {
        return std::hash<std::string_view>{}(path);
    }
};

/// @brief One inotify instance of the pane.
struct Watch {
    uint64_t id = 0;
    std::unordered_map<int, Folder> folders;
    std::unordered_map<std::string, int, PathHash, std::equal_to<>> pane_folders;
    /// @brief The hook's watches it removed, until their IN_IGNORED arrives.
    std::unordered_set<int> removed;
    /// @brief Attribute changes for the pane to read: its watch and the entry there, and
    /// whether the entry is a folder.
    std::map<std::pair<int, std::string>, bool> pending;
    /// @brief When the pane reads `pending`; while nothing is pending, the earliest time
    /// it may.
    Clock::time_point due;
    /// @brief Whether the worker is to have the pane read at `due`.
    bool wake = false;
    /// @brief How many of `folders` are the hook's.
    size_t own = 0;
};

struct Job {
    enum class What : uint8_t { scan_below, add_and_scan, forget };
    What what;
    int fd;
    uint64_t id;
    std::string path;
};

struct State {
    std::mutex mutex;
    std::unordered_map<int, Watch> watches;
    std::deque<Job> jobs;
    std::condition_variable work_added;
    uint64_t next_id = 1;
    bool working = false;
};

/// @brief Never destroyed: the worker may still run while exit-time destructors do.
State& state() {
    static auto* const instance = new State;
    return *instance;
}

/// @brief What the inotify instance behind a descriptor is, as its first watch tells.
enum class Instance : uint8_t { unseen, pane, other };

/// @brief Each descriptor's instance, read without the lock.
constinit std::array<std::atomic<Instance>, max_fd> instances{};

/// @brief Whether this is a forked child, where no worker runs and the lock may stay held
/// by a thread that does not exist: there everything passes through.
constinit std::atomic<bool> forked{false};

[[gnu::constructor]] void install() {
    pthread_atfork(nullptr, nullptr, [] { forked.store(true); });
}

template <typename Fn>
Fn next_definition(const char* name) {
    return reinterpret_cast<Fn>(dlsym(RTLD_NEXT, name));
}

ssize_t real_read(int fd, void* buffer, size_t size) {
    static const auto fn = next_definition<ssize_t (*)(int, void*, size_t)>("read");
    return fn(fd, buffer, size);
}

int real_close(int fd) {
    static const auto fn = next_definition<int (*)(int)>("close");
    return fn(fd);
}

int real_add_watch(int fd, const char* path, uint32_t mask) {
    static const auto fn =
        next_definition<int (*)(int, const char*, uint32_t)>("inotify_add_watch");
    return fn(fd, path, mask);
}

int real_rm_watch(int fd, int wd) {
    static const auto fn = next_definition<int (*)(int, int)>("inotify_rm_watch");
    return fn(fd, wd);
}

std::string join(std::string_view folder, std::string_view entry) {
    std::string path{folder};
    if (!path.ends_with('/')) {
        path += '/';
    }
    path += entry;
    return path;
}

/// @brief Whether @p path is @p folder or lies below it.
bool within(std::string_view path, std::string_view folder) {
    return path.starts_with(folder) &&
           (path.size() == folder.size() || folder.ends_with('/') || path[folder.size()] == '/');
}

bool on_files_thread() {
    std::array<char, 16> name{};
    return pthread_getname_np(pthread_self(), name.data(), name.size()) == 0 &&
           std::string_view{name.data()}.starts_with("files-");
}

/// @brief Whether @p path or a folder above it holds `.git`.
bool in_work_tree(std::string_view path) {
    std::string folder{path};
    for (;;) {
        struct stat info{};
        if (lstat(join(folder, ".git").c_str(), &info) == 0) {
            return true;
        }
        const size_t slash = folder.rfind('/');
        if (slash == std::string::npos || folder == "/") {
            return false;
        }
        folder.resize(std::max<size_t>(slash, 1));
    }
}

/// @brief The pane's watch nearest above @p path and its entry holding @p path.
std::optional<std::pair<int, std::string_view>>
pane_entry(const Watch& watch, std::string_view path) {
    for (size_t slash = path.rfind('/'); slash != std::string_view::npos;
         slash = path.rfind('/', slash - 1)) {
        const std::string_view folder = path.substr(0, std::max<size_t>(slash, 1));
        if (const auto found = watch.pane_folders.find(folder); found != watch.pane_folders.end()) {
            const std::string_view below = path.substr(slash + 1);
            return std::pair{found->second, below.substr(0, below.find('/'))};
        }
        if (slash == 0) {
            break;
        }
    }
    return std::nullopt;
}

void work();

/// @brief Starts the worker if none runs and has it look for work; the caller holds the lock.
void rouse(State& s) {
    if (!s.working) {
        s.working = true;
        std::thread{work}.detach();
    }
    s.work_added.notify_one();
}

/// @brief Queues @p job for the worker; the caller holds the lock.
void enqueue(State& s, Job job) {
    s.jobs.push_back(std::move(job));
    rouse(s);
}

enum class Added : uint8_t { folder, pane, failed, full, gone };

/// @brief Watches @p folder for the hook as @p role in the pane's instance @p fd, if that
/// is still @p id.
Added add(int fd, uint64_t id, const std::string& folder, Folder role) {
    State& s = state();
    const std::lock_guard lock{s.mutex};
    const auto found = s.watches.find(fd);
    if (found == s.watches.end() || found->second.id != id) {
        return Added::gone;
    }
    Watch& watch = found->second;
    if (watch.own >= max_folders) {
        return Added::full;
    }
    const int wd = real_add_watch(fd, folder.c_str(), watched_events | IN_ONLYDIR | IN_DONT_FOLLOW);
    if (wd < 0) {
        return Added::failed;
    }
    const auto [known, fresh] = watch.folders.try_emplace(wd, role);
    if (fresh) {
        ++watch.own;
        return Added::folder;
    }
    if (known->second.kind == Kind::pane) {
        return Added::pane;
    }
    // Moved here, or reached again.
    known->second = std::move(role);
    return Added::folder;
}

/// @brief The start of the file @p path, as much as fits @p buffer; nothing when it
/// cannot be read.
std::string_view head(const std::string& path, std::span<char> buffer) {
    const int file = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (file < 0) {
        return {};
    }
    const ssize_t size = real_read(file, buffer.data(), buffer.size());
    real_close(file);
    return {buffer.data(), size > 0 ? static_cast<size_t>(size) : 0};
}

/// @brief Whether @p path holds what Git ignores anyway and changes often: packages, or a
/// cache that says so with a `CACHEDIR.TAG` or a `.gitignore` of `*`.
bool skipped(const std::string& path) {
    if (path.ends_with("/node_modules")) {
        return true;
    }
    struct stat info{};
    if (lstat(join(path, "CACHEDIR.TAG").c_str(), &info) == 0) {
        return true;
    }
    std::array<char, 3> text{};
    const std::string_view ignored = head(join(path, ".gitignore"), text);
    return ignored == "*" || ignored == "*\n";
}

/// @brief The Git folder of the work tree whose `.git` is @p entry: the entry, or the
/// folder it names when it is the file of a linked work tree or a submodule.
std::string git_folder(const std::string& entry) {
    constexpr std::string_view prefix = "gitdir: ";
    std::array<char, 4096> text{};
    std::string_view named = head(entry, text);
    if (!named.starts_with(prefix)) {
        return entry;
    }
    named.remove_prefix(prefix.size());
    named = named.substr(0, named.find('\n'));
    return named.starts_with('/') ? std::string{named}
                                  : join(entry.substr(0, entry.rfind('/')), named);
}

enum class Next : uint8_t { list, skip, stop };

/// @brief Watches @p path, a folder or a work tree's `.git`, as its name calls for, and
/// says what comes next.
Next take(int fd, uint64_t id, const std::string& path) {
    const auto stops = [](Added added) {
        return added == Added::full || added == Added::gone;
    };
    if (path.ends_with("/.git")) {
        const std::string folder = git_folder(path);
        Added added = add(fd, id, folder, Folder{path, Kind::git});
        if (added == Added::folder) {
            added = add(fd, id, join(folder, "logs"), Folder{path, Kind::git_logs});
        }
        return stops(added) ? Next::stop : Next::skip;
    }
    if (skipped(path)) {
        return Next::skip;
    }
    const Added added = add(fd, id, path, Folder{path, Kind::tree});
    if (added == Added::folder) {
        return Next::list;
    }
    return stops(added) ? Next::stop : Next::skip;
}

bool is_folder(int parent, const dirent& entry) {
    if (entry.d_type != DT_UNKNOWN) {
        return entry.d_type == DT_DIR;
    }
    struct stat info{};
    return fstatat(parent, entry.d_name, &info, AT_SYMLINK_NOFOLLOW) == 0 && S_ISDIR(info.st_mode);
}

/// @brief Watches the folders below @p root, nearest first, and the Git folders of the
/// work trees among them.
void scan_below(int fd, uint64_t id, std::string root) {
    std::deque<std::string> unlisted{std::move(root)};
    while (!unlisted.empty()) {
        const std::string folder = std::move(unlisted.front());
        unlisted.pop_front();
        const int handle = open(folder.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        if (handle < 0) {
            continue;
        }
        DIR* const listing = fdopendir(handle);
        if (listing == nullptr) {
            real_close(handle);
            continue;
        }
        while (const dirent* entry = readdir(listing)) {
            const std::string_view name = entry->d_name;
            // A work tree's `.git` may be a file.
            if (name == "." || name == ".." ||
                (name != ".git" && !is_folder(dirfd(listing), *entry))) {
                continue;
            }
            std::string path = join(folder, name);
            const Next next = take(fd, id, path);
            if (next == Next::stop) {
                closedir(listing);
                return;
            }
            if (next == Next::list) {
                unlisted.push_back(std::move(path));
            }
        }
        closedir(listing);
    }
}

/// @brief Stops the hook's watches of @p path and below.
void forget(int fd, uint64_t id, std::string_view path) {
    State& s = state();
    const std::lock_guard lock{s.mutex};
    const auto found = s.watches.find(fd);
    if (found == s.watches.end() || found->second.id != id) {
        return;
    }
    Watch& watch = found->second;
    std::erase_if(watch.folders, [&](const auto& item) {
        const auto& [wd, folder] = item;
        if (folder.kind == Kind::pane || !within(folder.path, path)) {
            return false;
        }
        real_rm_watch(fd, wd);
        watch.removed.insert(wd);
        --watch.own;
        return true;
    });
}

/// @brief Has the pane read @p fd, and with that the reports waiting in @p watch.
void wake_reader(int fd, Watch& watch) {
    watch.wake = false;
    // Removing a watch queues an event; `/dev/null` is no folder, so no watch of the
    // instance's is the one removed.
    const int wd = real_add_watch(fd, "/dev/null", IN_DELETE_SELF);
    if (wd >= 0 && real_rm_watch(fd, wd) == 0) {
        watch.removed.insert(wd);
    }
}

void work() {
    pthread_setname_np(pthread_self(), "tern-files-tree");
    State& s = state();
    std::unique_lock lock{s.mutex};
    for (;;) {
        std::optional<Clock::time_point> next_wake;
        const Clock::time_point now = Clock::now();
        for (auto& [fd, watch] : s.watches) {
            if (!watch.wake) {
                continue;
            }
            if (watch.due <= now) {
                wake_reader(fd, watch);
            } else if (!next_wake || watch.due < *next_wake) {
                next_wake = watch.due;
            }
        }
        if (s.jobs.empty()) {
            if (next_wake) {
                s.work_added.wait_until(lock, *next_wake);
            } else {
                s.work_added.wait(lock);
            }
            continue;
        }
        const Job job = std::move(s.jobs.front());
        s.jobs.pop_front();
        lock.unlock();
        switch (job.what) {
            case Job::What::scan_below:
                scan_below(job.fd, job.id, job.path);
                break;
            case Job::What::add_and_scan:
                if (take(job.fd, job.id, job.path) == Next::list) {
                    scan_below(job.fd, job.id, job.path);
                }
                break;
            case Job::What::forget:
                forget(job.fd, job.id, job.path);
                break;
        }
        lock.lock();
    }
}

/// @brief Has the pane read, with the hook's next round, an attribute change of @p entry
/// in the folder of its watch @p wd. The caller holds the lock.
void report(State& s, Watch& watch, int wd, std::string_view entry, bool is_folder) {
    if (watch.pending.empty()) {
        watch.due = std::max(watch.due, Clock::now() + settle);
        watch.wake = true;
        rouse(s);
    }
    watch.pending.try_emplace({wd, std::string{entry}}, is_folder);
}

/// @brief Updates the hook's state for @p event and returns whether the pane gets it as
/// it is. The caller holds the lock.
bool take_event(State& s, int fd, Watch& watch, const inotify_event& event, std::string_view name) {
    const auto found = watch.folders.find(event.wd);
    if (found == watch.folders.end()) {
        // One of the hook's removed watches.
        if ((event.mask & IN_IGNORED) != 0) {
            watch.removed.erase(event.wd);
        }
        return false;
    }
    const Kind kind = found->second.kind;
    const std::string folder = found->second.path;
    if ((kind == Kind::pane || kind == Kind::tree) && (event.mask & IN_ISDIR) != 0) {
        if ((event.mask & (IN_CREATE | IN_MOVED_TO)) != 0) {
            enqueue(s, Job{Job::What::add_and_scan, fd, watch.id, join(folder, name)});
        }
        if ((event.mask & IN_MOVED_FROM) != 0) {
            enqueue(s, Job{Job::What::forget, fd, watch.id, join(folder, name)});
        }
    }
    if ((event.mask & IN_IGNORED) != 0) {
        watch.folders.erase(found);
        if (kind != Kind::pane) {
            --watch.own;
            return false;
        }
        if (const auto pane = watch.pane_folders.find(folder);
            pane != watch.pane_folders.end() && pane->second == event.wd) {
            watch.pane_folders.erase(pane);
        }
        // A folder the pane let go of below one it keeps.
        if (pane_entry(watch, folder)) {
            enqueue(s, Job{Job::What::add_and_scan, fd, watch.id, folder});
        }
        return true;
    }
    if (kind == Kind::pane) {
        if ((event.mask & IN_CLOSE_WRITE) == 0) {
            return true;
        }
        report(s, watch, event.wd, name, false);
        return false;
    }
    if ((event.mask & (IN_DELETE_SELF | IN_MOVE_SELF)) != 0 ||
        (kind == Kind::git && name != "index" && name != "HEAD") ||
        (kind == Kind::git_logs && name != "HEAD")) {
        return false;
    }
    if (const auto entry = pane_entry(watch, folder)) {
        report(s, watch, entry->first, entry->second, true);
    }
    return false;
}

/// @brief Leaves of the @p size bytes of events in @p buffer those the pane gets, in
/// place, and returns how many bytes they are, or nothing when the bytes are not this
/// watch's events, which then stay as they are.
std::optional<size_t> translate(State& s, int fd, Watch& watch, std::byte* buffer, size_t size) {
    for (size_t at = 0; at < size;) {
        inotify_event event{};
        if (size - at < sizeof event) {
            return std::nullopt;
        }
        std::memcpy(&event, buffer + at, sizeof event);
        if (event.len > size - at - sizeof event ||
            (event.wd != -1 && !watch.folders.contains(event.wd) &&
             !watch.removed.contains(event.wd))) {
            return std::nullopt;
        }
        at += sizeof event + event.len;
    }
    size_t kept = 0;
    for (size_t at = 0; at < size;) {
        inotify_event event{};
        std::memcpy(&event, buffer + at, sizeof event);
        const size_t whole = sizeof event + event.len;
        const auto* const name = reinterpret_cast<const char*>(buffer + at + sizeof event);
        // The queue overflowing has no watch; the pane decides what that means.
        if (event.wd == -1 || take_event(s, fd, watch, event, {name, strnlen(name, event.len)})) {
            std::memmove(buffer + kept, buffer + at, whole);
            kept += whole;
        }
        at += whole;
    }
    return kept;
}

/// @brief Writes the pending attribute changes that fit after the @p used bytes of
/// @p buffer and returns the bytes used then.
size_t deliver(Watch& watch, std::byte* buffer, size_t used, size_t size) {
    for (auto next = watch.pending.begin(); next != watch.pending.end();
         next = watch.pending.erase(next)) {
        const auto& [wd, entry] = next->first;
        const auto folder = watch.folders.find(wd);
        if (folder == watch.folders.end() || folder->second.kind != Kind::pane) {
            continue;
        }
        inotify_event event{};
        // Padded with NULs to whole headers, as the kernel pads names.
        const size_t length = (entry.size() + sizeof event) / sizeof event * sizeof event;
        if (size - used < sizeof event + length) {
            break;
        }
        event.wd = wd;
        event.mask = IN_ATTRIB | (next->second ? IN_ISDIR : 0);
        event.len = static_cast<uint32_t>(length);
        std::memcpy(buffer + used, &event, sizeof event);
        std::memset(buffer + used + sizeof event, 0, length);
        std::memcpy(buffer + used + sizeof event, entry.data(), entry.size());
        used += sizeof event + length;
    }
    return used;
}

/// @brief Reads the pane's events from @p fd: the kernel's without those of the hook's
/// own watches, then the hook's reports once they are due.
ssize_t read_events(int fd, std::byte* buffer, size_t size) {
    State& s = state();
    for (;;) {
        const ssize_t got = real_read(fd, buffer, size);
        const int error = errno;
        const std::lock_guard lock{s.mutex};
        const auto found = s.watches.find(fd);
        if (found == s.watches.end() || got == 0 || (got < 0 && error != EAGAIN)) {
            errno = error;
            return got;
        }
        Watch& watch = found->second;
        size_t used = 0;
        if (got > 0) {
            const auto events = translate(s, fd, watch, buffer, static_cast<size_t>(got));
            if (!events) {
                return got;
            }
            used = *events;
        }
        if (const Clock::time_point now = Clock::now(); !watch.pending.empty() && now >= watch.due) {
            used = deliver(watch, buffer, used, size);
            // What did not fit goes with the pane's next read.
            if (watch.pending.empty()) {
                watch.due = now + report_gap;
            }
        }
        if (used > 0) {
            return static_cast<ssize_t>(used);
        }
        if (got < 0) {
            errno = error;
            return got;
        }
        // Everything read was the hook's own: read on for events of the pane's.
    }
}

}  // namespace tern_files_watch

extern "C" {

[[gnu::visibility("default")]] int
inotify_add_watch(int fd, const char* path, uint32_t mask) noexcept {
    using namespace tern_files_watch;
    if (fd < 0 || fd >= max_fd || path == nullptr || forked.load()) {
        return real_add_watch(fd, path, mask);
    }
    const bool pane_mask = (mask & IN_ALL_EVENTS) == pane_events;
    Instance instance = instances[fd].load();
    if (instance == Instance::unseen) {
        instance =
            pane_mask && on_files_thread() && in_work_tree(path) ? Instance::pane : Instance::other;
        instances[fd].store(instance);
    }
    if (instance != Instance::pane || !pane_mask) {
        return real_add_watch(fd, path, mask);
    }
    State& s = state();
    const std::lock_guard lock{s.mutex};
    const int wd = real_add_watch(fd, path, mask | IN_CLOSE_WRITE);
    if (wd < 0) {
        return wd;
    }
    const auto [found, fresh] = s.watches.try_emplace(fd);
    Watch& watch = found->second;
    if (fresh) {
        watch.id = s.next_id++;
    }
    const auto [folder, added] = watch.folders.try_emplace(wd, Folder{path, Kind::pane});
    if (!added) {
        Folder& known = folder->second;
        if (known.kind == Kind::pane && known.path == path) {
            // The pane asks again for a folder it watches.
            return wd;
        }
        if (known.kind != Kind::pane) {
            --watch.own;
        } else if (const auto old = watch.pane_folders.find(known.path);
                   old != watch.pane_folders.end() && old->second == wd) {
            watch.pane_folders.erase(old);
        }
        known = Folder{path, Kind::pane};
    }
    watch.pane_folders.insert_or_assign(std::string{path}, wd);
    enqueue(s, Job{Job::What::scan_below, fd, watch.id, path});
    return wd;
}

[[gnu::visibility("default")]] ssize_t read(int fd, void* buffer, size_t size) {
    using namespace tern_files_watch;
    if (fd < 0 || fd >= max_fd || instances[fd].load(std::memory_order_relaxed) != Instance::pane ||
        forked.load(std::memory_order_relaxed)) {
        return real_read(fd, buffer, size);
    }
    return read_events(fd, static_cast<std::byte*>(buffer), size);
}

[[gnu::visibility("default")]] int close(int fd) {
    using namespace tern_files_watch;
    if (fd >= 0 && fd < max_fd && instances[fd].load() != Instance::unseen && !forked.load()) {
        // Forgotten before the descriptor can be reused.
        State& s = state();
        const std::lock_guard lock{s.mutex};
        s.watches.erase(fd);
        instances[fd].store(Instance::unseen);
    }
    return real_close(fd);
}

}  // extern "C"
