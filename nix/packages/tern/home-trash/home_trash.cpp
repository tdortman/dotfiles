/**
 * @file
 * @brief Moves files on the home folder's mount to the home Trash.
 *
 * Tern uses the home Trash for a file only when the file's device is that of the data
 * folder (`$XDG_DATA_HOME`, or the nearest folder above it that exists), and otherwise
 * makes a `.Trash-$uid` at the top of the file's volume, where the device changes. Each
 * Btrfs subvolume has a device of its own, so a project in a subvolume of the home mount
 * gets a `.Trash-1000` of its own instead of going to the Trash the desktop shows.
 *
 * Tern's executable links this library, which:
 *
 * - at load replaces Tern's comparison of the two devices with a jump to an entry that
 *   also takes the home Trash when both devices are on one mount;
 * - stands in front of libc's `statx` to keep the mount of each device a thread statted
 *   last, which is how that entry learns the mounts of the two devices Tern just statted;
 * - stands in front of libc's `syscall` so that a `renameat2` into or out of the home
 *   Trash's `files` failing with `EXDEV` (Btrfs renames nothing across subvolumes) copies
 *   the entry and removes the original instead, as moving it would leave it.
 *
 * `home_trash_layout.hpp` holds the comparison's address and instructions, which
 * `locate.py` derives from the Tern executable at build time.
 */

#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <link.h>
#include <sys/mman.h>
#include <sys/sendfile.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <unistd.h>

#include <array>
#include <atomic>
#include <cerrno>
#include <climits>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <system_error>

#include "home_trash_layout.hpp"

namespace tern_home_trash {

/// @brief A device and the mount it was statted through.
struct Mount {
    dev_t device;
    uint64_t id;
};

/// @brief How many of a thread's last statted devices it keeps the mounts of; Tern stats
/// the file and the data folder right before comparing their devices.
constexpr size_t remembered = 8;

[[gnu::tls_model("initial-exec")]] thread_local constinit std::array<Mount, remembered> mounts{};
[[gnu::tls_model("initial-exec")]] thread_local constinit size_t next_mount = 0;

void remember(dev_t device, uint64_t id) {
    mounts[next_mount] = {device, id};
    next_mount = (next_mount + 1) % remembered;
}

/// @brief The mount this thread last statted @p device through.
std::optional<uint64_t> mount_of(dev_t device) {
    for (size_t age = 1; age <= remembered; ++age) {
        const Mount& mount = mounts[(next_mount + remembered - age) % remembered];
        // Mount ids start at 1, so 0 marks a slot never filled.
        if (mount.id != 0 && mount.device == device) {
            return mount.id;
        }
    }
    return std::nullopt;
}

using SyscallFn = long (*)(long, ...);

/// @brief libc's `syscall`, resolved without a guarded static: the guard's wait is itself
/// a `syscall`.
constinit std::atomic<SyscallFn> next_syscall{nullptr};

SyscallFn real_syscall() {
    SyscallFn fn = next_syscall.load(std::memory_order_relaxed);
    if (fn == nullptr) {
        fn = reinterpret_cast<SyscallFn>(dlsym(RTLD_NEXT, "syscall"));
        next_syscall.store(fn, std::memory_order_relaxed);
    }
    return fn;
}

int real_statx(int dirfd, const char* path, int flags, unsigned int mask, struct statx* buffer) {
    static const auto fn = reinterpret_cast<int (*)(int, const char*, int, unsigned int, struct statx*)>(
        dlsym(RTLD_NEXT, "statx")
    );
    return fn(dirfd, path, flags, mask, buffer);
}

/// @brief Whether @p path names an entry right in the home Trash's `files`, where Tern
/// moves what it trashes there and from where it puts it back.
bool in_home_trash(const char* path) {
    const char* data = std::getenv("XDG_DATA_HOME");
    const char* home = std::getenv("HOME");
    std::filesystem::path files;
    if (data != nullptr && data[0] == '/') {
        files = data;
    } else if (home != nullptr) {
        files = std::filesystem::path{home} / ".local/share";
    } else {
        return false;
    }
    files /= "Trash/files";
    const std::filesystem::path entry{path};
    return entry.has_filename() && entry.parent_path() == files;
}

int copy(const std::string& from, const std::string& to);

/// @brief Copies the rest of @p in to @p out, sharing extents where the file system can:
/// `copy_file_range` clones them on Btrfs.
int copy_contents(int in, int out) {
    constexpr size_t chunk = size_t{1} << 30;
    bool copied = false;
    for (;;) {
        const ssize_t size = copy_file_range(in, nullptr, out, nullptr, chunk, 0);
        if (size > 0) {
            copied = true;
        } else if (size == 0) {
            return 0;
        } else if (errno != EINTR) {
            if (copied || (errno != EXDEV && errno != EINVAL && errno != EOPNOTSUPP &&
                           errno != ENOSYS)) {
                return errno;
            }
            break;
        }
    }
    for (;;) {
        const ssize_t size = sendfile(out, in, nullptr, chunk);
        if (size == 0) {
            return 0;
        }
        if (size < 0 && errno != EINTR) {
            return errno;
        }
    }
}

int copy_file(const std::string& from, const std::string& to, mode_t mode) {
    const int in = open(from.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (in < 0) {
        return errno;
    }
    const int out = open(to.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR);
    if (out < 0) {
        const int error = errno;
        close(in);
        return error;
    }
    int error = copy_contents(in, out);
    if (error == 0 && fchmod(out, mode & 07777) != 0) {
        error = errno;
    }
    close(in);
    if (close(out) != 0 && error == 0) {
        error = errno;
    }
    return error;
}

int copy_folder(const std::string& from, const std::string& to, mode_t mode) {
    // Removing the original afterwards unlinks what the folder holds; find out now that
    // it cannot rather than after copying it.
    if (access(from.c_str(), W_OK | X_OK) != 0) {
        return errno;
    }
    if (mkdir(to.c_str(), S_IRWXU) != 0) {
        return errno;
    }
    DIR* folder = opendir(from.c_str());
    if (folder == nullptr) {
        return errno;
    }
    int error = 0;
    for (;;) {
        errno = 0;
        const dirent* entry = readdir(folder);
        if (entry == nullptr) {
            error = errno;
            break;
        }
        const std::string_view name = entry->d_name;
        if (name == "." || name == "..") {
            continue;
        }
        if ((error = copy(from + '/' + entry->d_name, to + '/' + entry->d_name)) != 0) {
            break;
        }
    }
    closedir(folder);
    if (error == 0 && chmod(to.c_str(), mode & 07777) != 0) {
        error = errno;
    }
    return error;
}

int copy_link(const std::string& from, const std::string& to) {
    std::array<char, PATH_MAX> target{};
    const ssize_t size = readlink(from.c_str(), target.data(), target.size() - 1);
    if (size < 0) {
        return errno;
    }
    return symlink(target.data(), to.c_str()) == 0 ? 0 : errno;
}

/// @brief Copies the entry @p from to @p to, which does not exist, with what a rename
/// keeps: contents, modes, times and symbolic links as links.
// shortcut: owners, extended attributes and hard links between the entry's files are
// not kept; copy them too if trashing or restoring across subvolumes needs them.
int copy(const std::string& from, const std::string& to) {
    struct stat info{};
    if (lstat(from.c_str(), &info) != 0) {
        return errno;
    }
    int error = 0;
    switch (info.st_mode & S_IFMT) {
        case S_IFREG:
            error = copy_file(from, to, info.st_mode);
            break;
        case S_IFDIR:
            error = copy_folder(from, to, info.st_mode);
            break;
        case S_IFLNK:
            error = copy_link(from, to);
            break;
        case S_IFIFO:
        case S_IFSOCK:
            error = mknod(to.c_str(), info.st_mode, 0) == 0 ? 0 : errno;
            break;
        default:
            // Making a device file takes a privilege moving one does not.
            return EXDEV;
    }
    if (error != 0) {
        return error;
    }
    const std::array times{info.st_atim, info.st_mtim};
    return utimensat(AT_FDCWD, to.c_str(), times.data(), AT_SYMLINK_NOFOLLOW) == 0 ? 0 : errno;
}

/// @brief Moves @p from to @p to, which must not exist, by copying and removing.
int move(const char* from, const char* to) {
    struct stat info{};
    if (lstat(to, &info) == 0) {
        return EEXIST;
    }
    if (const int error = copy(from, to); error != 0) {
        // EEXIST is the destination appearing meanwhile, which is not the copy's to remove.
        if (error != EEXIST) {
            std::error_code ignored;
            std::filesystem::remove_all(to, ignored);
        }
        return error;
    }
    std::error_code error;
    std::filesystem::remove_all(from, error);
    return error.value();
}

/// @brief Finishes a `renameat2` that failed with `EXDEV`, @p args as `syscall` got them.
long rename_across(const std::array<long, 6>& args) {
    const auto* from = reinterpret_cast<const char*>(args[1]);
    const auto* to = reinterpret_cast<const char*>(args[3]);
    if (static_cast<int>(args[0]) != AT_FDCWD || static_cast<int>(args[2]) != AT_FDCWD ||
        static_cast<unsigned int>(args[4]) != RENAME_NOREPLACE ||
        !(in_home_trash(to) || in_home_trash(from))) {
        errno = EXDEV;
        return -1;
    }
    if (const int error = move(from, to); error != 0) {
        errno = error;
        return -1;
    }
    return 0;
}

}  // namespace tern_home_trash

extern "C" {

/// @brief Tern's code after its comparison: where a file for the home Trash continues,
/// and where one for its volume's Trash does. Both are set at load.
[[gnu::visibility("hidden"), gnu::used]] constinit uintptr_t tern_home_trash_home = 0;
[[gnu::visibility("hidden"), gnu::used]] constinit uintptr_t tern_home_trash_volume = 0;

/// @brief Runs in place of Tern's comparison and continues where Tern's own branch would
/// with the answer of `tern_home_trash_elsewhere`, every register as Tern's code left it
/// but rax, which holds the file's device as Tern's load left it.
[[gnu::visibility("hidden")]] void tern_home_trash_entry();

/// @brief Whether the file on @p file goes to a Trash other than the home one, the data
/// folder being on @p folder: when the two are neither one device nor on one mount.
[[gnu::visibility("hidden"), gnu::used]] bool tern_home_trash_elsewhere(dev_t file, dev_t folder) {
    using namespace tern_home_trash;
    if (file == folder) {
        return false;
    }
    const auto file_mount = mount_of(file);
    return !file_mount || file_mount != mount_of(folder);
}

}  // extern "C"

// Tern reaches this by a jump from its frame, keeping its rbp, so the entry reads the two
// devices from Tern's frame and saves every register C++ is free to overwrite on a stack
// it aligns itself.
asm(R"(
    .pushsection .text
    .type tern_home_trash_entry, @function
tern_home_trash_entry:
    push %rbx
    mov %rsp, %rbx
    and $-16, %rsp
    push %rdi
    push %rsi
    push %rdx
    push %rcx
    push %r8
    push %r9
    push %r10
    push %r11
    sub $0x100, %rsp
    movdqu %xmm0, 0x00(%rsp)
    movdqu %xmm1, 0x10(%rsp)
    movdqu %xmm2, 0x20(%rsp)
    movdqu %xmm3, 0x30(%rsp)
    movdqu %xmm4, 0x40(%rsp)
    movdqu %xmm5, 0x50(%rsp)
    movdqu %xmm6, 0x60(%rsp)
    movdqu %xmm7, 0x70(%rsp)
    movdqu %xmm8, 0x80(%rsp)
    movdqu %xmm9, 0x90(%rsp)
    movdqu %xmm10, 0xa0(%rsp)
    movdqu %xmm11, 0xb0(%rsp)
    movdqu %xmm12, 0xc0(%rsp)
    movdqu %xmm13, 0xd0(%rsp)
    movdqu %xmm14, 0xe0(%rsp)
    movdqu %xmm15, 0xf0(%rsp)
    mov )" TERN_HOME_TRASH_FILE_DEVICE R"(, %rdi
    mov )" TERN_HOME_TRASH_FOLDER_DEVICE R"(, %rsi
    call tern_home_trash_elsewhere
    movdqu 0x00(%rsp), %xmm0
    movdqu 0x10(%rsp), %xmm1
    movdqu 0x20(%rsp), %xmm2
    movdqu 0x30(%rsp), %xmm3
    movdqu 0x40(%rsp), %xmm4
    movdqu 0x50(%rsp), %xmm5
    movdqu 0x60(%rsp), %xmm6
    movdqu 0x70(%rsp), %xmm7
    movdqu 0x80(%rsp), %xmm8
    movdqu 0x90(%rsp), %xmm9
    movdqu 0xa0(%rsp), %xmm10
    movdqu 0xb0(%rsp), %xmm11
    movdqu 0xc0(%rsp), %xmm12
    movdqu 0xd0(%rsp), %xmm13
    movdqu 0xe0(%rsp), %xmm14
    movdqu 0xf0(%rsp), %xmm15
    add $0x100, %rsp
    pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rcx
    pop %rdx
    pop %rsi
    pop %rdi
    mov %rbx, %rsp
    pop %rbx
    test %al, %al
    mov )" TERN_HOME_TRASH_FILE_DEVICE R"(, %rax
    jnz 1f
    jmp *tern_home_trash_home(%rip)
1:
    jmp *tern_home_trash_volume(%rip)
    .size tern_home_trash_entry, . - tern_home_trash_entry
    .popsection
)");

namespace tern_home_trash {

/// @brief Whether the executable described by @p info maps code over @p size bytes at
/// @p address, an address as its file gives it.
[[nodiscard]] bool maps_code(const dl_phdr_info& info, uintptr_t address, size_t size) {
    for (size_t index = 0; index < info.dlpi_phnum; ++index) {
        const auto& segment = info.dlpi_phdr[index];
        if (segment.p_type == PT_LOAD && (segment.p_flags & PF_X) != 0 &&
            address >= segment.p_vaddr && address + size <= segment.p_vaddr + segment.p_memsz) {
            return true;
        }
    }
    return false;
}

/// @brief Load address of the executable this library was loaded into, or 0 when that
/// executable has no code where `home_trash_layout.hpp` puts Tern's.
[[nodiscard]] uintptr_t executable_base() {
    uintptr_t base = 0;
    // The executable is always the first object reported; its load address is never 0,
    // since Tern is position-independent.
    dl_iterate_phdr(
        [](dl_phdr_info* info, size_t, void* data) {
            if (maps_code(*info, layout::test, layout::shipped.size()) &&
                maps_code(*info, layout::volume, 1)) {
                *static_cast<uintptr_t*>(data) = info->dlpi_addr;
            }
            return 1;
        },
        &base
    );
    return base;
}

/// @brief Writes @p code over Tern's code at @p address, which is mapped read-only.
template <size_t Size>
[[nodiscard]] bool overwrite(uint8_t* address, const std::array<uint8_t, Size>& code) {
    const auto page_size = static_cast<uintptr_t>(sysconf(_SC_PAGESIZE));
    const auto start = reinterpret_cast<uintptr_t>(address) & ~(page_size - 1);
    const size_t length = reinterpret_cast<uintptr_t>(address) + code.size() - start;
    void* pages = reinterpret_cast<void*>(start);
    if (mprotect(pages, length, PROT_READ | PROT_WRITE) != 0) {
        return false;
    }
    std::memcpy(address, code.data(), code.size());
    return mprotect(pages, length, PROT_READ | PROT_EXEC) == 0;
}

[[gnu::constructor]] void install() {
    real_syscall();
    const uintptr_t base = executable_base();
    auto* test = reinterpret_cast<uint8_t*>(base + layout::test);
    if (base == 0 || std::memcmp(test, layout::shipped.data(), layout::shipped.size()) != 0) {
        std::fputs(
            "tern-home-trash: Tern does not match home_trash_layout.hpp, leaving it as is\n",
            stderr
        );
        return;
    }

    tern_home_trash_home = base + layout::test + layout::shipped.size();
    tern_home_trash_volume = base + layout::volume;
    auto code = layout::hooked;
    const auto entry = reinterpret_cast<uintptr_t>(&tern_home_trash_entry);
    std::memcpy(code.data() + layout::entry_at, &entry, sizeof entry);
    if (!overwrite(test, code)) {
        std::perror("tern-home-trash: cannot write Tern's code");
    }
}

}  // namespace tern_home_trash

extern "C" {

[[gnu::visibility("default")]] int
statx(int dirfd, const char* path, int flags, unsigned int mask, struct statx* buffer) noexcept {
    using namespace tern_home_trash;
    const int result = real_statx(dirfd, path, flags, mask, buffer);
    if (result == 0 && (buffer->stx_mask & STATX_MNT_ID) != 0) {
        remember(makedev(buffer->stx_dev_major, buffer->stx_dev_minor), buffer->stx_mnt_id);
    }
    return result;
}

[[gnu::visibility("default")]] long syscall(long number, ...) noexcept {
    using namespace tern_home_trash;
    std::array<long, 6> args{};
    va_list list;
    va_start(list, number);
    for (long& arg : args) {
        arg = va_arg(list, long);
    }
    va_end(list);
    const long result =
        real_syscall()(number, args[0], args[1], args[2], args[3], args[4], args[5]);
    if (number != SYS_renameat2 || result == 0 || errno != EXDEV) {
        return result;
    }
    return rename_across(args);
}

}  // extern "C"
