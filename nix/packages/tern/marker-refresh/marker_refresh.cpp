/**
 * @file
 * @brief Places the Markdown view's Git change markers again when the view scrolls.
 *
 * Tern places the markers only for the paragraphs in view, and its per-frame update places
 * them again only when the editor's refresh flag is set, which scrolling does not do, so
 * paragraphs scrolled into view have no markers. Tern's executable links this library,
 * which at load replaces the update's test of that flag with a call that also answers yes
 * when a node the placement measures moved or changed size since the frame before.
 *
 * `marker_layout.hpp` holds the addresses, offsets and instructions, which `locate.py`
 * derives from the Tern executable at build time.
 */

#include <link.h>
#include <sys/mman.h>
#include <unistd.h>

#include <array>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <unordered_map>

#include "marker_layout.hpp"

namespace tern_marker_refresh {

/// @brief Room for the box Tern's `node_rect` writes, in words so that it is aligned for
/// anything Tern keeps in one and holds no padding.
using Box = std::array<uint64_t, (layout::box_size + 7) / 8>;

using NodeRectFn = void (*)(Box* box, void* document, uint32_t generation, uint32_t index);

/// @brief Tern's own function, resolved at load.
constinit NodeRectFn node_rect{};

/// @brief The boxes of the nodes one editor's marker placement measures.
using Boxes = std::array<Box, layout::measured_nodes.size()>;

/// @brief Each editor's boxes as of the frame before, on the thread updating it.
// shortcut: a closed editor's boxes stay, under 100 bytes each and at worst one extra
// placement for an editor allocated where it was; hook the editor's drop if that adds up.
thread_local std::unordered_map<const std::byte*, Boxes> boxes_seen;

extern "C" {

/// @brief Runs the update's own test and argument loads and returns the answer of
/// `tern_marker_refresh_due` in al, every other register as the update left it.
[[gnu::visibility("hidden")]] void tern_marker_refresh_entry();

/// @brief Whether Tern should place the markers of @p editor again this frame: its flag
/// @p asked for it, or a node the placement measures is not where the frame before left it.
[[gnu::visibility("hidden"), gnu::used]] bool
tern_marker_refresh_due(const std::byte* editor, void* document, bool asked) {
    Boxes boxes{};
    for (size_t node = 0; node < boxes.size(); ++node) {
        std::array<uint32_t, 2> id{};
        std::memcpy(id.data(), editor + layout::measured_nodes[node], sizeof id);
        node_rect(&boxes[node], document, id[0], id[1]);
    }
    Boxes& seen = boxes_seen[editor];
    // Bytes, not values: a box Tern cannot measure may hold NaN.
    const bool moved = std::memcmp(&boxes, &seen, sizeof boxes) != 0;
    seen = boxes;
    return asked || moved;
}

}  // extern "C"

// The update reaches this from the replaced test. The test's bytes and the argument loads
// run here as Tern ships them, so they must see the update's registers and stack: only al
// changes before them, and rsp goes back to the update's while they run. The return
// address and the six argument registers wait below rsp meanwhile, in the 128 bytes the
// ABI keeps signal handlers out of. From there 0x38 + 0x10 + 0x108 bytes hold every
// register C++ is free to overwrite and bring the stack to the 16 bytes a call needs.
asm(R"(
    .pushsection .text
    .type tern_marker_refresh_entry, @function
tern_marker_refresh_entry:
)" TERN_MARKER_REFRESH_TAKE_FLAG R"(
    setne %al
    lea 0x08(%rsp), %rsp
    mov %rdi, -0x10(%rsp)
    mov %rsi, -0x18(%rsp)
    mov %rdx, -0x20(%rsp)
    mov %rcx, -0x28(%rsp)
    mov %r8, -0x30(%rsp)
    mov %r9, -0x38(%rsp)
)" TERN_MARKER_REFRESH_ARGUMENTS R"(
    lea -0x38(%rsp), %rsp
    push %r10
    push %r11
    sub $0x108, %rsp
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
    movzbl %al, %edx
    call tern_marker_refresh_due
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
    add $0x108, %rsp
    pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rcx
    pop %rdx
    pop %rsi
    pop %rdi
    ret
    .size tern_marker_refresh_entry, . - tern_marker_refresh_entry
    .popsection
)");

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
/// executable has no code where `marker_layout.hpp` puts Tern's.
[[nodiscard]] uintptr_t executable_base() {
    uintptr_t base = 0;
    // The executable is always the first object reported; its load address is never 0,
    // since Tern is position-independent.
    dl_iterate_phdr(
        [](dl_phdr_info* info, size_t, void* data) {
            if (maps_code(*info, layout::check, layout::shipped.size()) &&
                maps_code(*info, layout::node_rect, 1)) {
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
    const uintptr_t base = executable_base();
    auto* check = reinterpret_cast<uint8_t*>(base + layout::check);
    if (base == 0 || std::memcmp(check, layout::shipped.data(), layout::shipped.size()) != 0) {
        std::fputs(
            "tern-marker-refresh: update does not match marker_layout.hpp, leaving Tern as is\n",
            stderr
        );
        return;
    }

    node_rect = reinterpret_cast<NodeRectFn>(base + layout::node_rect);
    auto code = layout::hooked;
    const auto entry = reinterpret_cast<uintptr_t>(&tern_marker_refresh_entry);
    std::memcpy(code.data() + layout::entry_at, &entry, sizeof entry);
    if (!overwrite(check, code)) {
        std::perror("tern-marker-refresh: cannot write Tern's update");
    }
}

}  // namespace tern_marker_refresh
