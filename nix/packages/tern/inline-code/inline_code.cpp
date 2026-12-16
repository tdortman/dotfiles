/**
 * @file
 * @brief Draws `code` spans in Tern's Git block commit messages as inline code chips.
 *
 * Tern keeps each commit subject and body in an element with one text node, which it makes
 * once and whose text it sets again on every render, so Markdown backticks stay literal.
 * Tern's executable links this library, which swaps three of its GOT entries at load:
 * `set_class` also remembers the elements that get a commit message class, `insert_child`
 * the text node Tern places in such an element, and `set_text` gives that node only the
 * message's text before its first code span. The rest of the message follows the text node
 * as further children of the element: for each code span a span with the class Tern's
 * surfaces give inline code, and a text node for the text between them. A message that
 * changes drops those children and gets new ones.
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
#include <initializer_list>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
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

/// @brief Tern DOM node id: a slab index and the generation that owns it. No node has
/// generation 0.
struct NodeId {
    uint32_t generation{};
    uint32_t index{};

    constexpr bool operator==(const NodeId&) const = default;
};

/// @brief A node id as Tern returns it: Rust passes the `(u32, u32)` pair back in rax:rdx.
struct ReturnedNode {
    uint64_t generation{};
    uint64_t index{};
};

/// @brief What Tern's keyed span function reports: the span for the key, and whether the
/// call made it.
struct KeyedSpan {
    NodeId node;
    bool fresh{};
};

using SetClassFn = void (*)(
    void* dom,
    uint32_t generation,
    uint32_t index,
    const char* name,
    size_t length,
    bool enabled
);
using SetTextFn =
    void (*)(void* dom, uint32_t generation, uint32_t index, const char* text, size_t length);
/// Places a child before the sibling @p before, or last when that has generation 0.
using InsertChildFn = void (*)(
    void* dom,
    uint32_t parent_generation,
    uint32_t parent_index,
    uint32_t generation,
    uint32_t index,
    uint32_t before_generation,
    uint32_t before_index
);
/// Removes a child its keyed slot no longer holds; @p borrowed only detaches it.
using DiscardChildFn = void (*)(
    void* dom,
    uint32_t parent_generation,
    uint32_t parent_index,
    uint32_t generation,
    uint32_t index,
    uint32_t borrowed
);
/// Sets the Rust `String` @p text on a text node, making the node for generation 0.
using TextNodeFn =
    ReturnedNode (*)(const void* text, void* dom, uint32_t generation, uint32_t index);
/// Makes the span of slot @p key of the keyed @p state, as the child of the parent that
/// @p cursor counts.
using KeyedSpanFn = void (*)(
    KeyedSpan* made,
    void* state,
    void* dom,
    uint32_t parent_generation,
    uint32_t parent_index,
    size_t key,
    size_t* cursor
);

/// @brief Tern's own functions, resolved at load.
struct Tern {
    SetClassFn set_class{};
    SetTextFn set_text{};
    InsertChildFn insert_child{};
    DiscardChildFn discard_child{};
    TextNodeFn text_node{};
    KeyedSpanFn keyed_span{};
};

constinit Tern tern{};

/// @brief One commit message element and what this library made of its text.
struct Message {
    uint32_t generation{};
    /// The text node Tern keeps in the element; generation 0 before Tern places one.
    NodeId text;
    /// The message Tern last set on the text node, unknown right after Tern places it.
    std::optional<std::string> shown;
    /// The children after the text node that hold the message from its first code span on.
    std::vector<NodeId> added;
};

/// @brief The commit messages of one DOM. Tern reuses slab indices, so both maps stay
/// within the size of the DOM's slab.
struct Messages {
    /// How many nodes the DOM's slab held when this library last looked.
    size_t nodes{};
    /// By the slab index of the message element.
    std::unordered_map<uint32_t, Message> elements;
    /// Slab index of a message's element by the slab index of its text node.
    std::unordered_map<uint32_t, uint32_t> text_parents;

    [[nodiscard]] Message* element(NodeId node) {
        const auto found = elements.find(node.index);
        return found != elements.end() && found->second.generation == node.generation
                   ? &found->second
                   : nullptr;
    }

    /// The message whose text node is @p text, with the slab index of its element.
    [[nodiscard]] std::pair<Message*, uint32_t> of_text(NodeId text) {
        const auto parent = text_parents.find(text.index);
        if (parent == text_parents.end()) {
            return {};
        }
        const auto found = elements.find(parent->second);
        return found != elements.end() && found->second.text == text
                   ? std::pair{&found->second, parent->second}
                   : std::pair<Message*, uint32_t>{};
    }
};

/// @brief The node Tern last set text on that is no message's text node, with that text
/// when it has a backtick: Tern sets a new message's text just before it places the text
/// node in the message element.
struct UnplacedText {
    const void* dom{};
    NodeId node;
    std::string text;
};

/// Tern builds each DOM on one thread, so the state is per thread and needs no lock.
thread_local std::unordered_map<const void*, Messages> messages;
thread_local UnplacedText unplaced;
/// Set while this library builds nodes, which runs Tern's functions through the hooks.
thread_local bool building = false;

/// @brief Brings what is known of @p dom up to date with the DOM at that address.
///
/// Node ids start over in every DOM and a DOM's slab only grows, so a slab shorter than it
/// was belongs to a new DOM at the address of one that is gone, whose nodes are forgotten.
Messages& current(const void* dom, Messages& known) {
    const size_t nodes =
        *reinterpret_cast<const size_t*>(static_cast<const std::byte*>(dom) + layout::slab_length);
    if (nodes < known.nodes) {
        known = {};
    }
    known.nodes = nodes;
    return known;
}

/// @brief What is known of the messages in @p dom, null before it had any.
[[nodiscard]] Messages* messages_in(const void* dom) {
    const auto known = messages.find(dom);
    return known == messages.end() ? nullptr : &current(dom, known->second);
}

/// @brief Makes a text node holding @p text as the last child of @p parent.
NodeId append_text(void* dom, NodeId parent, std::string_view text) {
    // A Rust `String` of capacity 0 owns no buffer, so Tern reads the text and frees nothing.
    std::array<uint64_t, 3> string{};
    string[layout::string_pointer / sizeof(uint64_t)] = reinterpret_cast<uintptr_t>(text.data());
    string[layout::string_length / sizeof(uint64_t)] = text.size();
    const ReturnedNode made = tern.text_node(string.data(), dom, 0, 0);
    const NodeId node{static_cast<uint32_t>(made.generation), static_cast<uint32_t>(made.index)};
    tern.insert_child(dom, parent.generation, parent.index, node.generation, node.index, 0, 0);
    return node;
}

/// @brief Makes an inline code chip holding @p code as the last child of @p parent.
NodeId append_code(void* dom, NodeId parent, std::string_view code) {
    // An empty keyed state holds no span for the key, so Tern makes one, and a cursor past
    // the last child puts it at the end.
    alignas(uint64_t) std::array<std::byte, layout::keyed_state_size> state{};
    size_t cursor = SIZE_MAX;
    KeyedSpan chip;
    tern.keyed_span(&chip, state.data(), dom, parent.generation, parent.index, 0, &cursor);
    // `sf-t-code` draws the chip, but Tern's stylesheet scopes it to an `sf-region`, the
    // root of a surface, so each chip is a region of its own. That root sets its own font:
    // Tern's monospace at the size its surfaces use.
    for (const std::string_view name : {"sf-region", "sf-t-code"}) {
        tern.set_class(dom, chip.node.generation, chip.node.index, name.data(), name.size(), true);
    }
    append_text(dom, chip.node, code);
    return chip.node;
}

/// @brief Removes the children this library added to @p element for @p message.
void discard_added(void* dom, NodeId element, Message& message) {
    for (const NodeId node : message.added) {
        tern.discard_child(dom, element.generation, element.index, node.generation, node.index, 0);
    }
    message.added.clear();
}

/// @brief Shows @p text in @p element: the part before the first code span in the text
/// node Tern keeps there, the rest in children added after it.
void show(void* dom, NodeId element, Message& message, std::string_view text) {
    building = true;
    discard_added(dom, element, message);
    std::vector<Segment> segments = split_code_spans(text);
    // Tern takes the text as a Rust `&str`, whose pointer is never null.
    std::string_view first{""};
    if (!segments.empty() && !segments.front().code) {
        first = segments.front().text;
        segments.erase(segments.begin());
    }
    tern.set_text(dom, message.text.generation, message.text.index, first.data(), first.size());
    for (const Segment& segment : segments) {
        message.added.push_back(
            segment.code ? append_code(dom, element, segment.text)
                         : append_text(dom, element, segment.text)
        );
    }
    message.shown = text;
    building = false;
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
    if (!building && enabled &&
        std::ranges::contains(message_classes, std::string_view{name, length})) {
        Message& message = current(dom, messages[dom]).elements[index];
        if (message.generation != generation) {
            message = Message{};
            message.generation = generation;
        }
    }
}

void set_text_hook(
    void* dom,
    uint32_t generation,
    uint32_t index,
    const char* text,
    size_t length
) {
    const std::string_view message{text, length};
    if (!building) {
        if (Messages* known = messages_in(dom)) {
            if (const auto [shown, element] = known->of_text({generation, index}); shown) {
                // Tern sets the whole message on every render; the text node holds only its
                // start, so the message is compared here instead of in Tern.
                if (shown->shown != message) {
                    show(dom, {shown->generation, element}, *shown, message);
                }
                return;
            }
        }
        unplaced.dom = dom;
        unplaced.node = {generation, index};
        unplaced.text.assign(message.contains('`') ? message : std::string_view{});
    }
    tern.set_text(dom, generation, index, text, length);
}

void insert_child_hook(
    void* dom,
    uint32_t parent_generation,
    uint32_t parent_index,
    uint32_t generation,
    uint32_t index,
    uint32_t before_generation,
    uint32_t before_index
) {
    tern.insert_child(
        dom, parent_generation, parent_index, generation, index, before_generation, before_index
    );
    if (building) {
        return;
    }
    Messages* known = messages_in(dom);
    if (known == nullptr) {
        return;
    }
    const NodeId element{parent_generation, parent_index};
    const NodeId child{generation, index};
    Message* message = known->element(element);
    if (message == nullptr || message->text == child) {
        return;
    }
    // The only child Tern gives a message element is its text node; a new one replaces the
    // node the added children belong to.
    building = true;
    discard_added(dom, element, *message);
    building = false;
    message->text = child;
    message->shown.reset();
    known->text_parents[index] = parent_index;
    if (unplaced.dom == dom && unplaced.node == child && !unplaced.text.empty()) {
        show(dom, element, *message, unplaced.text);
    }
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
    struct Hook {
        uintptr_t slot;
        uintptr_t function;
        uintptr_t hook;
    };
    const std::array hooks{
        Hook{
            layout::set_class_slot,
            layout::set_class,
            reinterpret_cast<uintptr_t>(&set_class_hook),
        },
        Hook{
            layout::set_text_slot,
            layout::set_text,
            reinterpret_cast<uintptr_t>(&set_text_hook),
        },
        Hook{
            layout::insert_child_slot,
            layout::insert_child,
            reinterpret_cast<uintptr_t>(&insert_child_hook),
        },
    };
    if (!std::ranges::all_of(hooks, [base](const Hook& hook) {
            return *reinterpret_cast<uintptr_t*>(base + hook.slot) == base + hook.function;
        })) {
        std::fputs("tern-inline-code: GOT does not match layout.hpp, leaving Tern as is\n", stderr);
        return;
    }

    tern = {
        reinterpret_cast<SetClassFn>(base + layout::set_class),
        reinterpret_cast<SetTextFn>(base + layout::set_text),
        reinterpret_cast<InsertChildFn>(base + layout::insert_child),
        reinterpret_cast<DiscardChildFn>(base + layout::discard_child),
        reinterpret_cast<TextNodeFn>(base + layout::text_node),
        reinterpret_cast<KeyedSpanFn>(base + layout::keyed_span),
    };
    for (const Hook& hook : hooks) {
        if (!overwrite(reinterpret_cast<uintptr_t*>(base + hook.slot), hook.hook)) {
            std::perror("tern-inline-code: cannot write Tern's GOT");
            return;
        }
    }
}

}  // namespace tern_inline_code
