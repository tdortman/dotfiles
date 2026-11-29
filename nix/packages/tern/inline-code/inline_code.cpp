/**
 * @file
 * @brief Draws `code` spans in Tern's Git block commit messages as inline code chips.
 *
 * Tern gives each commit subject and body element one plain text node, so Markdown
 * backticks stay literal. Tern's executable links this library, which swaps two of its GOT
 * entries at load: `set_class` now also remembers the nodes that carry a commit message
 * class, and `append_text` splits text bound for such a node at its code spans, adding each
 * span through Tern's own span helper with the classes Tern's views use for inline code.
 *
 * `layout.hpp` holds the addresses and offsets, which `locate.py` derives from the Tern
 * executable at build time.
 */

#include <link.h>
#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <initializer_list>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "layout.hpp"

namespace tern_inline_code {

/// @brief Classes of the elements holding commit subjects and bodies; see `locate.py`.
constexpr std::array<std::string_view, 4> message_classes{
    "kg-subj",
    "kg-sum",
    "ki-subject",
    "ki-body",
};

/// @brief One run of a commit message: plain text, or the contents of a code span.
struct Segment {
    std::string_view text;
    bool code{};

    constexpr bool operator==(const Segment&) const = default;
};

/// @brief Length of the run of backticks starting at @p position.
[[nodiscard]] constexpr size_t backtick_run(std::string_view text, size_t position) {
    return std::min(text.find_first_not_of('`', position), text.size()) - position;
}

/// @brief Whether @p line is blank or starts a list item, which ends a code span's block.
[[nodiscard]] constexpr bool starts_block(std::string_view line) {
    const size_t indent = line.find_first_not_of(' ');
    if (indent == std::string_view::npos) {
        return true;
    }
    line.remove_prefix(indent);
    // A list marker is one of `-*+`, or digits followed by `.` or `)`.
    size_t marker_end = 1;
    if (!std::string_view{"-*+"}.contains(line.front())) {
        marker_end = line.find_first_not_of("0123456789");
        if (marker_end == 0 || marker_end == std::string_view::npos ||
            !std::string_view{".)"}.contains(line[marker_end])) {
            return false;
        }
        ++marker_end;
    }
    return marker_end == line.size() || line[marker_end] == ' ';
}

/// @brief Position of the line break ending the paragraph or list item around @p position.
[[nodiscard]] constexpr size_t block_end(std::string_view message, size_t position) {
    size_t line_end = message.find('\n', position);
    while (line_end != std::string_view::npos) {
        const size_t next = line_end + 1;
        const size_t next_end = message.find('\n', next);
        if (starts_block(message.substr(next, next_end - next))) {
            return line_end;
        }
        line_end = next_end;
    }
    return message.size();
}

/// @brief Appends a code span's contents as one chip per line, keeping each line break and
/// the spaces around it as plain text so the message keeps its line layout.
constexpr void push_code(std::vector<Segment>& segments, std::string_view code) {
    for (size_t newline = code.find('\n'); newline != std::string_view::npos;
         newline = code.find('\n')) {
        // npos + 1 wraps to 0 for a line of spaces.
        const size_t line_end = code.substr(0, newline).find_last_not_of(' ') + 1;
        const size_t next = std::min(code.find_first_not_of(' ', newline + 1), code.size());
        if (line_end > 0) {
            segments.push_back({code.substr(0, line_end), true});
        }
        segments.push_back({code.substr(line_end, next - line_end)});
        code.remove_prefix(next);
    }
    if (!code.empty()) {
        segments.push_back({code, true});
    }
}

/**
 * @brief Splits @p message into plain runs and code span contents.
 *
 * Follows CommonMark code spans: a run of backticks opens a span that the next run of the
 * same length in the same paragraph or list item closes, and an unmatched run stays literal.
 * A span that starts and ends with a space or line break loses one at each end unless it
 * holds nothing else.
 */
[[nodiscard]] constexpr std::vector<Segment> split_code_spans(std::string_view message) {
    constexpr auto is_space = [](char c) {
        return c == ' ' || c == '\n';
    };
    std::vector<Segment> segments;
    size_t plain_start = 0;
    size_t open = message.find('`');
    while (open != std::string_view::npos) {
        const size_t fence = backtick_run(message, open);
        const size_t limit = block_end(message, open);
        size_t close = message.find('`', open + fence);
        while (close < limit && backtick_run(message, close) != fence) {
            close = message.find('`', close + backtick_run(message, close));
        }
        if (close >= limit) {
            open = message.find('`', open + fence);
            continue;
        }

        std::string_view code = message.substr(open + fence, close - open - fence);
        if (code.size() >= 2 && is_space(code.front()) && is_space(code.back()) &&
            !std::ranges::all_of(code, is_space)) {
            code = code.substr(1, code.size() - 2);
        }
        if (open > plain_start) {
            segments.push_back({message.substr(plain_start, open - plain_start)});
        }
        push_code(segments, code);
        plain_start = close + fence;
        open = message.find('`', plain_start);
    }
    if (plain_start < message.size()) {
        segments.push_back({message.substr(plain_start)});
    }
    return segments;
}

[[nodiscard]] constexpr bool
splits_into(std::string_view message, std::initializer_list<Segment> expected) {
    return std::ranges::equal(split_code_spans(message), expected);
}

static_assert(splits_into("no code", {{"no code"}}));
static_assert(splits_into("add `x` and `y`", {{"add "}, {"x", true}, {" and "}, {"y", true}}));
static_assert(splits_into("`a` first, last `b`", {{"a", true}, {" first, last "}, {"b", true}}));
static_assert(splits_into("a lone ` stays", {{"a lone ` stays"}}));
static_assert(splits_into("``one `tick` inside``", {{"one `tick` inside", true}}));
static_assert(splits_into("`` ` ``", {{"`", true}}));
static_assert(splits_into("` `", {{" ", true}}));
static_assert(splits_into("`a``b`", {{"a``b", true}}));
static_assert(splits_into("``a`", {{"``a`"}}));
static_assert(
    splits_into("see `a\nb` here", {{"see "}, {"a", true}, {"\n"}, {"b", true}, {" here"}})
);
static_assert(splits_into(
    "- item `a \n  b` here",
    {{"- item "}, {"a", true}, {" \n  "}, {"b", true}, {" here"}}
));
static_assert(splits_into("`a\n`", {{"a", true}, {"\n"}}));
static_assert(splits_into("`a\n\nb`", {{"`a\n\nb`"}}));
static_assert(splits_into("`a\n  \nb`", {{"`a\n  \nb`"}}));
static_assert(splits_into("- `a\n- b`", {{"- `a\n- b`"}}));
static_assert(splits_into("`a\n2. b`", {{"`a\n2. b`"}}));
static_assert(splits_into("`a\n-b`", {{"a", true}, {"\n"}, {"-b", true}}));
static_assert(splits_into("`a\n2024 b`", {{"a", true}, {"\n"}, {"2024 b", true}}));
static_assert(splits_into("`\nb`", {{"\n"}, {"b", true}}));
static_assert(splits_into("`a\n*`", {{"a", true}, {"\n"}, {"*", true}}));
static_assert(splits_into("`a\n* b`", {{"`a\n* b`"}}));

/// @brief Tern DOM node id: a slab index and the generation that owns it.
struct NodeId {
    uint32_t generation{};
    uint32_t index{};
};

/// @brief A node id as Tern returns it: Rust passes the `(u32, u32)` pair back in rax:rdx.
struct ReturnedNode {
    uint64_t generation{};
    uint64_t index{};
};

using SetClassFn = void (*)(
    void* dom,
    uint32_t generation,
    uint32_t index,
    const char* name,
    size_t length,
    bool enabled
);
using AppendTextFn = ReturnedNode (*)(
    void* dom,
    uint32_t generation,
    uint32_t index,
    const char* text,
    size_t length
);
using AppendSpanFn = ReturnedNode (*)(
    void* document,
    uint32_t generation,
    uint32_t index,
    const void* span,
    const char* name,
    size_t length
);

/// @brief Tern's own functions, resolved at load.
struct Tern {
    SetClassFn set_class{};
    AppendTextFn append_text{};
    AppendSpanFn append_span{};
};

constinit Tern tern{};

/// @brief The commit message nodes one rendering thread has seen, per DOM and slab index.
class MessageNodes {
   public:
    void mark(const void* dom, NodeId node) {
        generations_[dom][node.index] = node.generation;
    }

    [[nodiscard]] bool contains(const void* dom, NodeId node) const {
        const auto nodes = generations_.find(dom);
        if (nodes == generations_.end()) {
            return false;
        }
        const auto generation = nodes->second.find(node.index);
        return generation != nodes->second.end() && generation->second == node.generation;
    }

   private:
    std::unordered_map<const void*, std::unordered_map<uint32_t, uint32_t>> generations_;
};

thread_local MessageNodes message_nodes;

/// @brief Size of the span argument Tern's span helper reads its text from.
constexpr size_t span_size =
    std::max(layout::span_text_pointer, layout::span_text_length) + sizeof(uint64_t);

/// @brief Appends @p code to @p parent as an inline code chip.
ReturnedNode append_code(void* dom, NodeId parent, std::string_view code) {
    // Tern's span helper reads only the text from its span argument.
    alignas(uint64_t) std::array<std::byte, span_size> span{};
    const char* text = code.data();
    const size_t length = code.size();
    std::memcpy(span.data() + layout::span_text_pointer, &text, sizeof text);
    std::memcpy(span.data() + layout::span_text_length, &length, sizeof length);

    void* document = static_cast<std::byte*>(dom) - layout::dom_in_document;
    const ReturnedNode chip =
        tern.append_span(document, parent.generation, parent.index, span.data(), "sf-t-code", 9);
    tern.set_class(
        dom,
        static_cast<uint32_t>(chip.generation),
        static_cast<uint32_t>(chip.index),
        "mono",
        4,
        true
    );
    return chip;
}

void set_class_hook(
    void* dom,
    uint32_t generation,
    uint32_t index,
    const char* name,
    size_t length,
    bool enabled
) {
    tern.set_class(dom, generation, index, name, length, enabled);
    if (enabled && std::ranges::contains(message_classes, std::string_view{name, length})) {
        message_nodes.mark(dom, {generation, index});
    }
}

ReturnedNode
append_text_hook(void* dom, uint32_t generation, uint32_t index, const char* text, size_t length) {
    const std::string_view message{text, length};
    if (!message.contains('`') || !message_nodes.contains(dom, {generation, index})) {
        return tern.append_text(dom, generation, index, text, length);
    }
    ReturnedNode last{generation, index};
    for (const Segment& segment : split_code_spans(message)) {
        last = segment.code ? append_code(dom, {generation, index}, segment.text)
                            : tern.append_text(
                                  dom, generation, index, segment.text.data(), segment.text.size()
                              );
    }
    return last;
}

/// @brief Load address of the executable this library was loaded into.
[[nodiscard]] uintptr_t executable_base() {
    uintptr_t base = 0;
    // The executable is always the first object reported.
    dl_iterate_phdr(
        [](dl_phdr_info* info, size_t, void* data) {
            *static_cast<uintptr_t*>(data) = info->dlpi_addr;
            return 1;
        },
        &base
    );
    return base;
}

/// @brief Writes @p value to a GOT @p slot, which RELRO keeps read-only after relocation.
[[nodiscard]] bool overwrite(uintptr_t* slot, uintptr_t value) {
    const auto page_size = static_cast<uintptr_t>(sysconf(_SC_PAGESIZE));
    void* page = reinterpret_cast<void*>(reinterpret_cast<uintptr_t>(slot) & ~(page_size - 1));
    if (mprotect(page, page_size, PROT_READ | PROT_WRITE) != 0) {
        return false;
    }
    *slot = value;
    return mprotect(page, page_size, PROT_READ) == 0;
}

[[gnu::constructor]] void install() {
    const uintptr_t base = executable_base();
    auto* set_class_slot = reinterpret_cast<uintptr_t*>(base + layout::set_class_slot);
    auto* append_text_slot = reinterpret_cast<uintptr_t*>(base + layout::append_text_slot);
    if (*set_class_slot != base + layout::set_class ||
        *append_text_slot != base + layout::append_text) {
        std::fputs("tern-inline-code: GOT does not match layout.hpp, leaving Tern as is\n", stderr);
        return;
    }

    tern = {
        reinterpret_cast<SetClassFn>(base + layout::set_class),
        reinterpret_cast<AppendTextFn>(base + layout::append_text),
        reinterpret_cast<AppendSpanFn>(base + layout::append_span),
    };
    if (!overwrite(set_class_slot, reinterpret_cast<uintptr_t>(&set_class_hook)) ||
        !overwrite(append_text_slot, reinterpret_cast<uintptr_t>(&append_text_hook))) {
        std::perror("tern-inline-code: cannot write Tern's GOT");
    }
}

}  // namespace tern_inline_code
