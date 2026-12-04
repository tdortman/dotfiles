# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Locate the Tern internals the marker-refresh hook uses and write them as a C++ header.

Tern ships stripped, and its addresses, struct offsets and register choices move with every
release, so nothing here is one of those. The hook replaces one test in the Markdown view's
per-frame update, found by what the code around it does:

- the test reads a byte flag of the editor, clears it, and branches past a call when the
  flag was clear;
- the function that call reaches measures two or more nodes whose ids it reads from the
  editor, all through one function and all in the document it was given. That is the
  function placing the Git change markers.

The header carries the test as Tern ships it, its replacement, and the instructions that
load the placement's arguments, which the hook runs itself to get the editor and the
document. Any mismatch fails the build instead of hooking code that changed.
"""

import mmap
import re
import struct
import sys
from collections.abc import Iterator
from dataclasses import dataclass
from itertools import pairwise
from pathlib import Path
from typing import Annotated

import typer
from capstone import CS_ARCH_X86, CS_MODE_64, Cs, CsInsn
from capstone.x86 import X86_OP_IMM, X86_OP_MEM, X86_OP_REG, X86_REG_INVALID

PT_LOAD, PT_NOTE = 1, 4
PF_X = 1
ARGUMENT_REGISTERS = ("rdi", "rsi", "rdx", "rcx", "r8", "r9")
CALLER_SAVED = ("rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11")
# 64-bit register for each register name capstone prints.
FULL_REGISTER = {
    name: full
    for full, names in {
        "rax": ("eax", "ax", "al", "ah"),
        "rbx": ("ebx", "bx", "bl", "bh"),
        "rcx": ("ecx", "cx", "cl", "ch"),
        "rdx": ("edx", "dx", "dl", "dh"),
        "rsi": ("esi", "si", "sil"),
        "rdi": ("edi", "di", "dil"),
        "rbp": ("ebp", "bp", "bpl"),
        "rsp": ("esp", "sp", "spl"),
        "rip": ("eip",),
        "rflags": ("eflags", "flags"),
        **{f"r{n}": (f"r{n}d", f"r{n}w", f"r{n}b") for n in range(8, 16)},
    }.items()
    for name in (full, *names)
}
# `cmp byte ptr [base + disp], imm8`: 80 /7 with an 8- or 32-bit displacement.
BYTE_COMPARE = re.compile(rb"\x80[\x78-\x7f\xb8-\xbf]", re.DOTALL)
REX_PREFIXES = range(0x40, 0x50)
# `mov rax, entry; call rax; test al, al`, the entry filled in when the hook loads.
HOOK_CALL = bytes.fromhex("48b8 0000000000000000 ffd0 84c0")
ENTRY_AT = 2
# The hook measures every node the placement does, each frame, into boxes on its stack.
MOST_NODES = 4
LARGEST_BOX = 256


class LocateError(Exception):
    pass


@dataclass(frozen=True)
class Check:
    """The update's test of the refresh flag: `cmp`, the clearing `mov` and the branch."""

    address: int
    shipped: bytes
    # The `cmp` and the `mov`, which the hook runs in place of the test.
    take_flag: bytes
    # Low nibble of the branch's condition code, and where it goes.
    condition: int
    target: int
    # Where the update continues to place the markers, and where it continues without.
    refresh: int
    skip: int


@dataclass(frozen=True)
class Placement:
    """The call that places the markers, as the update makes it."""

    # The instructions between the test and the call, which load the call's arguments.
    arguments: bytes
    node_rect: int
    measured_nodes: tuple[int, ...]
    # Room to give `node_rect` for the box it writes.
    box_size: int


class Image:
    """Read-only view of a little-endian x86-64 ELF executable."""

    def __init__(self, data: mmap.mmap) -> None:
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[18] != 62:
            raise LocateError("not an x86-64 ELF64 executable")
        self.data = data
        (phoff,) = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
        # File offset, size and address of each executable segment.
        self.code: list[tuple[int, int, int]] = []
        self.build_id = ""
        for index in range(phnum):
            kind, flags, offset, vaddr, _, filesz, _, _ = struct.unpack_from(
                "<IIQQQQQQ", data, phoff + index * phentsize
            )
            if kind == PT_LOAD and flags & PF_X:
                self.code.append((offset, filesz, vaddr))
            elif kind == PT_NOTE:
                self.build_id = self.build_id or self._build_id(offset, filesz)
        self.disassembler = Cs(CS_ARCH_X86, CS_MODE_64)
        self.disassembler.detail = True

    def _build_id(self, offset: int, size: int) -> str:
        end = offset + size
        while offset + 12 <= end:
            namesz, descsz, kind = struct.unpack_from("<III", self.data, offset)
            name = offset + 12
            desc = name + (namesz + 3) // 4 * 4
            if kind == 3 and self.data[name : name + namesz] == b"GNU\0":
                return self.data[desc : desc + descsz].hex()
            offset = desc + (descsz + 3) // 4 * 4
        return ""

    def file_offset(self, vaddr: int) -> int:
        for offset, size, start in self.code:
            if start <= vaddr < start + size:
                return offset + vaddr - start
        raise LocateError(f"{vaddr:#x} is outside the code")

    def instructions(self, vaddr: int, limit: int) -> Iterator[CsInsn]:
        offset = self.file_offset(vaddr)
        code = self.data[offset : offset + limit * 15]
        for count, insn in enumerate(self.disassembler.disasm(code, vaddr)):
            if count == limit:
                return
            yield insn


def register(insn: CsInsn, reg: int) -> str:
    return FULL_REGISTER.get(insn.reg_name(reg) or "", "")


def field_of(insn: CsInsn, operand) -> tuple[str, int] | None:
    """Base register and displacement of a plain `[base + disp]` operand."""
    memory = operand.mem
    if operand.type != X86_OP_MEM or memory.index != X86_REG_INVALID:
        return None
    return register(insn, memory.base), memory.disp


def touched(insn: CsInsn) -> tuple[set[str], set[str]]:
    """Registers an instruction reads and writes, flags included."""
    read, written = insn.regs_access()
    return (
        {register(insn, reg) for reg in read},
        {register(insn, reg) for reg in written},
    )


def clearing_move(code: bytes) -> bytes | None:
    """The `mov byte ptr [base + disp], 0` for the operand of the `cmp byte ptr [base +
    disp], 0` that `code` starts with; None when it compares with anything else."""
    prefix = 0 if code[0] == 0x80 else 1
    modrm = code[prefix + 1]
    # An rsp or r12 base takes a SIB byte; the displacement is one byte or four.
    operand = (1 if modrm & 7 == 4 else 0) + (1 if modrm < 0x80 else 4)
    end = prefix + 2 + operand
    if code[end] != 0:
        return None
    return code[:prefix] + bytes([0xC6, modrm - 0x38]) + code[prefix + 2 : end + 1]


def checks(image: Image) -> Iterator[Check]:
    """Every test, clear and branch on one byte of a struct."""
    data = image.data
    for offset, size, vaddr in image.code:
        for match in BYTE_COMPARE.finditer(data, offset, offset + size):
            # The byte before may be the compare's REX prefix or the end of the
            # instruction before it.
            starts = [match.start()]
            if data[starts[0] - 1] in REX_PREFIXES:
                starts.append(starts[0] - 1)
            for start in starts:
                if check := check_at(image, start, vaddr + start - offset):
                    yield check


def check_at(image: Image, start: int, address: int) -> Check | None:
    """The test, clear and branch at file offset `start`, if that is what is there."""
    data = image.data
    # Disassembling every byte compare takes minutes, so first look for the clear, which
    # follows the compare or the branch after it.
    expected = clearing_move(data[start : start + 12])
    if expected is None or expected not in data[start + 4 : start + 22 + len(expected)]:
        return None
    head = list(image.disassembler.disasm(data[start : start + 45], 0, 3))
    if len(head) != 3:
        return None
    compare, second, third = head
    flag = compare.operands and field_of(compare, compare.operands[0])
    if (
        compare.mnemonic != "cmp"
        or not flag
        or flag[0] in ("rsp", "rip")
        or compare.operands[0].size != 1
        or compare.operands[1].type != X86_OP_IMM
        or compare.operands[1].imm != 0
    ):
        return None

    def clears(insn: CsInsn) -> bool:
        return (
            insn.mnemonic == "mov"
            and insn.operands[0].size == 1
            and field_of(insn, insn.operands[0]) == flag
            and insn.operands[1].type == X86_OP_IMM
            and insn.operands[1].imm == 0
        )

    # Clearing first is the same whichever way the branch goes; clearing after the branch
    # is the same only on the path the flag was set on.
    if clears(second) and third.mnemonic in ("je", "jne"):
        clear, branch = second, third
    elif second.mnemonic == "je" and clears(third):
        branch, clear = second, third
    else:
        return None

    size = third.address + third.size
    target = address + branch.operands[0].imm
    taken_when_clear = branch.mnemonic == "je"
    return Check(
        address=address,
        shipped=bytes(data[start : start + size]),
        take_flag=bytes(compare.bytes) + bytes(clear.bytes),
        condition=0x4 if taken_when_clear else 0x5,
        target=target,
        refresh=address + size if taken_when_clear else target,
        skip=target if taken_when_clear else address + size,
    )


def placement_call(image: Image, check: Check) -> tuple[bytes, int] | None:
    """The instructions that load a call's arguments at the start of the refresh path, and
    the function called; None when that path does anything else first."""
    arguments = b""
    loaded = set()
    for insn in image.instructions(check.refresh, len(ARGUMENT_REGISTERS) + 1):
        operands = insn.operands
        if insn.mnemonic == "call":
            if operands[0].type != X86_OP_IMM or not {"rdi", "rsi"} <= loaded:
                return None
            return arguments, operands[0].imm
        read, written = touched(insn)
        if (
            insn.mnemonic not in ("mov", "lea")
            or operands[0].type != X86_OP_REG
            or operands[0].size != 8
            or not written <= set(ARGUMENT_REGISTERS)
            # The hook runs these on the update's stack, but away from this address and
            # with its own rax.
            or read & {"rip", "rax"}
        ):
            return None
        loaded |= written
        arguments += bytes(insn.bytes)
    return None


def measured_nodes(image: Image, entry: int) -> tuple[int, tuple[int, ...], int] | None:
    """The function `entry(editor, document, ..)` measures nodes through, the offsets in the
    editor of those nodes' ids, and room enough for the box it writes; None unless `entry`
    measures two or more nodes that way.

    A node id is a pair of 32-bit words, and Tern's `node_rect(box, document, id.0, id.1)`
    takes them in edx and ecx and writes the box into the caller's frame. Follows the
    editor, the document, the words loaded from the editor and the addresses of frame
    slots through registers and frame slots along the function's straight-line code. A
    frame slot is one at a fixed distance from rbp or rsp: Tern has shipped built with and
    without a frame pointer.
    """
    editor, document = "editor", "document"
    registers: dict[str, object] = {"rdi": editor, "rsi": document}
    frame: dict[tuple[str, int], object] = {}
    callees: set[int] = set()
    nodes: list[int] = []
    boxes: set[tuple[str, int]] = set()

    for insn in image.instructions(entry, 400):
        if insn.mnemonic == "ret":
            break
        operands = insn.operands
        if insn.mnemonic == "call":
            first, second = registers.get("rdx"), registers.get("rcx")
            box = registers.get("rdi")
            if (
                operands[0].type == X86_OP_IMM
                and registers.get("rsi") == document
                and isinstance(box, tuple)
                and isinstance(first, int)
                and isinstance(second, int)
                and second == first + 4
            ):
                callees.add(operands[0].imm)
                nodes.append(first)
                boxes.add(box)
            for name in CALLER_SAVED:
                registers.pop(name, None)
            continue

        for base in touched(insn)[1] & {"rbp", "rsp"}:
            frame = {slot: value for slot, value in frame.items() if slot[0] != base}

        if (
            insn.mnemonic == "lea"
            and operands[0].size == 8
            and (field := field_of(insn, operands[1]))
            and field[0] in ("rbp", "rsp")
        ):
            registers[register(insn, operands[0].reg)] = field
            continue

        if insn.mnemonic == "mov" and len(operands) == 2:
            destination, source = operands
            size = destination.size
            if destination.type == X86_OP_REG and size in (4, 8):
                name = register(insn, destination.reg)
                value = None
                if source.type == X86_OP_REG:
                    value = registers.get(register(insn, source.reg))
                elif field := field_of(insn, source):
                    # Without a frame pointer rbp is a register like any other.
                    if size == 4 and registers.get(field[0]) == editor:
                        value = field[1]
                    elif field[0] in ("rbp", "rsp"):
                        value = frame.get(field)
                # A pointer fills a register; a node id word fills half of one.
                if isinstance(value, int) != (size == 4):
                    value = None
                registers[name] = value
                continue
            if (field := field_of(insn, destination)) and field[0] in ("rbp", "rsp"):
                value = None
                if source.type == X86_OP_REG and size in (4, 8):
                    value = registers.get(register(insn, source.reg))
                    if isinstance(value, int) != (size == 4):
                        value = None
                frame[field] = value
                continue

        for operand in operands:
            if (field := field_of(insn, operand)) and field[0] in ("rbp", "rsp"):
                frame.pop(field, None)
        for name in touched(insn)[1]:
            registers.pop(name, None)

    if len(callees) != 1 or not 2 <= len(set(nodes)) <= MOST_NODES:
        return None
    # The boxes are separate objects in one frame, so none is larger than the distance to
    # the next.
    slots = sorted(disp for _, disp in boxes)
    if len({base for base, _ in boxes}) != 1 or len(slots) < 2:
        raise LocateError(f"cannot tell how large a box the function at {entry:#x} measures into")
    box_size = min(upper - lower for lower, upper in pairwise(slots))
    if box_size > LARGEST_BOX:
        raise LocateError(f"the function at {entry:#x} measures into boxes of {box_size} bytes")
    return callees.pop(), tuple(dict.fromkeys(nodes)), box_size


def overwrites_rax(image: Image, vaddr: int, budget: int = 48) -> bool:
    """Whether the code at `vaddr` writes rax before reading it.

    The hook leaves its answer in rax, which Tern's own test never touched. The flags need
    no such care: `test al, al` on that answer leaves what Tern's compare of a flag that
    is 0 or 1 leaves."""
    for insn in image.instructions(vaddr, budget):
        operands = insn.operands
        read, written = touched(insn)
        zeroing = (
            insn.mnemonic in ("xor", "sub")
            and operands[0].type == operands[1].type == X86_OP_REG
            and operands[0].reg == operands[1].reg
        )
        if insn.mnemonic == "ret" or ("rax" in read and not zeroing):
            return False
        if insn.mnemonic == "call":
            # A call's arguments travel in other registers, and no callee keeps rax.
            return True
        if insn.mnemonic.startswith("j"):
            if operands[0].type != X86_OP_IMM:
                return False
            if insn.mnemonic == "jmp":
                return overwrites_rax(image, operands[0].imm, budget // 2)
            if not overwrites_rax(image, operands[0].imm, budget // 2):
                return False
        # Writing part of rax leaves the rest as the hook left it.
        if (
            "rax" in written
            and operands
            and operands[0].type == X86_OP_REG
            and operands[0].size in (4, 8)
            and register(insn, operands[0].reg) == "rax"
        ):
            return True
    return False


def hooked(check: Check) -> bytes:
    """The check's replacement: ask the hook, then branch as Tern did on its answer."""
    branch_at = check.address + len(HOOK_CALL)
    short = check.target - (branch_at + 2)
    if -0x80 <= short <= 0x7F:
        branch = bytes([0x70 | check.condition]) + struct.pack("<b", short)
    else:
        near = check.target - (branch_at + 6)
        branch = bytes([0x0F, 0x80 | check.condition]) + struct.pack("<i", near)
    code = HOOK_CALL + branch
    if len(code) > len(check.shipped):
        raise LocateError(
            f"the refresh test at {check.address:#x} is {len(check.shipped)} bytes, "
            f"too short for the {len(code)} of the hook's"
        )
    return code + b"\x90" * (len(check.shipped) - len(code))


def locate(image: Image) -> tuple[Check, Placement]:
    found = []
    for check in checks(image):
        if (call := placement_call(image, check)) is None:
            continue
        arguments, target = call
        if (measured := measured_nodes(image, target)) is None:
            continue
        found.append((check, Placement(arguments, *measured)))
    if len(found) != 1:
        places = ", ".join(f"{check.address:#x}" for check, _ in found)
        raise LocateError(f"found {len(found)} marker refresh tests, want 1: {places}")
    ((check, placement),) = found

    for path in (check.refresh, check.skip):
        if not overwrites_rax(image, path):
            raise LocateError(f"the update reads rax at {path:#x} before writing it")
    return check, placement


def array(values: bytes | tuple[int, ...], kind: str) -> str:
    return f"std::array<{kind}, {len(values)}>{{{', '.join(f'{v:#04x}' for v in values)}}}"


def assembly(code: bytes) -> str:
    return f'".byte {", ".join(f"{byte:#04x}" for byte in code)}\\n"'


def header(image: Image, check: Check, placement: Placement) -> str:
    return f"""\
// Generated by locate.py for Tern build-id {image.build_id}. Do not edit.
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace tern_marker_refresh::layout {{

/// The update's test, clear and branch on an editor's refresh flag.
inline constexpr uintptr_t check = {check.address:#x};
/// Those instructions as Tern ships them.
inline constexpr auto shipped = {array(check.shipped, "uint8_t")};
/// Their replacement, which asks the hook and branches the same way on its answer.
inline constexpr auto hooked = {array(hooked(check), "uint8_t")};
/// Where in the replacement the address of the hook's entry goes.
inline constexpr size_t entry_at = {ENTRY_AT};
/// Tern's function that measures a node.
inline constexpr uintptr_t node_rect = {placement.node_rect:#x};
/// Offsets in an editor of the ids of the nodes the marker placement measures.
inline constexpr auto measured_nodes = {array(placement.measured_nodes, "uintptr_t")};
/// Room that function needs for the box it writes.
inline constexpr size_t box_size = {placement.box_size};

}}  // namespace tern_marker_refresh::layout

/// The update's test and clear of the refresh flag, which leave the flags of the test.
#define TERN_MARKER_REFRESH_TAKE_FLAG {assembly(check.take_flag)}
/// The update's instructions loading the editor into rdi and the document into rsi.
#define TERN_MARKER_REFRESH_ARGUMENTS {assembly(placement.arguments)}
"""


def main(
    binary: Annotated[Path, typer.Argument(help="Tern executable to inspect.")],
    output: Annotated[Path, typer.Option(help="Header to write.")],
) -> None:
    """Write the addresses, offsets and instructions marker_refresh.cpp needs for BINARY."""
    with (
        binary.open("rb") as file,
        mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as data,
    ):
        try:
            image = Image(data)
            output.write_text(header(image, *locate(image)))
        except LocateError as error:
            print(f"tern-marker-refresh: {error}", file=sys.stderr)
            raise typer.Exit(1) from error


if __name__ == "__main__":
    typer.run(main)
