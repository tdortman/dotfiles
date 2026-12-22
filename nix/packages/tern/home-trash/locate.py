# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Locate the test the home-trash hook replaces and write it as a C++ header.

To trash a file Tern compares the device of the file with that of the folder the home
Trash goes in, `$XDG_DATA_HOME`, and uses the home Trash only when they are equal. Tern
ships stripped and its addresses and frame offsets move with every release, so the test is
found by what the code does: it loads one device from the frame, compares it with the
other, branches away when they differ, and the code it falls through to joins `Trash`
(five bytes) onto a path. Any mismatch fails the build instead of hooking code that
changed.
"""

import mmap
import re
import struct
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Annotated

import typer
from capstone import CS_ARCH_X86, CS_MODE_64, Cs, CsInsn
from capstone.x86 import X86_OP_IMM, X86_OP_MEM, X86_OP_REG, X86_REG_RBP

PT_LOAD, PT_NOTE = 1, 4
PF_X = 1
TRASH = b"Trash"
# `lea r64, [rip + disp32]`: REX.W(+R), 8D, ModRM with mod 00 and rm 101.
RIP_LEA = re.compile(rb"[\x48\x4c]\x8d[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", re.DOTALL)
# The longest the load, compare and branch can be: two 7-byte frame accesses and a jne rel32.
LONGEST_TEST = 20
# How many instructions past the `Trash` literal the length of the join is loaded.
JOIN_WINDOW = 4
# `movabs rax, entry; jmp rax`, the entry filled in when the hook loads.
HOOK_JUMP = bytes.fromhex("48b8 0000000000000000 ffe0")
ENTRY_AT = 2


class LocateError(Exception):
    pass


@dataclass(frozen=True)
class Test:
    """Tern's test of whether a file goes to the home Trash."""

    address: int
    shipped: bytes
    # Frame offsets, from rbp, of the file's device and the data folder's.
    file_device: int
    folder_device: int
    # Where Tern goes when the devices differ: the Trash on the file's own volume.
    volume: int


class Image:
    """Read-only view of a little-endian x86-64 ELF executable."""

    def __init__(self, data: mmap.mmap) -> None:
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[18] != 62:
            raise LocateError("not an x86-64 ELF64 executable")
        self.data = data
        (phoff,) = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
        # File offset, size, address and whether it is code, for each loaded segment.
        self.segments: list[tuple[int, int, int, bool]] = []
        self.build_id = ""
        for index in range(phnum):
            kind, flags, offset, vaddr, _, filesz, _, _ = struct.unpack_from(
                "<IIQQQQQQ", data, phoff + index * phentsize
            )
            if kind == PT_LOAD:
                self.segments.append((offset, filesz, vaddr, bool(flags & PF_X)))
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
        for offset, size, start, _ in self.segments:
            if start <= vaddr < start + size:
                return offset + vaddr - start
        raise LocateError(f"{vaddr:#x} is outside the image")

    def literal_loads(self, text: bytes) -> list[int]:
        """Addresses of the `lea r64, [rip + disp]` instructions loading data that starts
        with `text`."""
        literals = set()
        for offset, size, vaddr, code in self.segments:
            if code:
                continue
            position = offset
            while (position := self.data.find(text, position, offset + size)) >= 0:
                literals.add(vaddr + position - offset)
                position += 1
        sites = []
        for offset, size, vaddr, code in self.segments:
            if not code:
                continue
            for match in RIP_LEA.finditer(self.data, offset, offset + size):
                (disp,) = struct.unpack_from("<i", self.data, match.start() + 3)
                site = vaddr + match.start() - offset
                if site + 7 + disp in literals:
                    sites.append(site)
        return sites

    def instructions(self, vaddr: int, size: int) -> list[CsInsn]:
        offset = self.file_offset(vaddr)
        return list(self.disassembler.disasm(self.data[offset : offset + size], vaddr))


def frame_slot(insn: CsInsn, operand) -> int | None:
    """Offset from rbp of a plain `qword ptr [rbp + disp]` operand."""
    if operand.type != X86_OP_MEM or operand.size != 8:
        return None
    memory = operand.mem
    if memory.base != X86_REG_RBP or memory.index != 0 or memory.segment != 0:
        return None
    return memory.disp


def test_before(image: Image, site: int) -> Test | None:
    """The load, compare and branch ending right at `site`, if that is what is there."""
    for start in range(site - LONGEST_TEST, site):
        insns = image.instructions(start, site - start)
        if len(insns) != 3 or insns[-1].address + insns[-1].size != site:
            continue
        load, compare, branch = insns
        if (
            load.mnemonic != "mov"
            or load.operands[0].type != X86_OP_REG
            or load.reg_name(load.operands[0].reg) != "rax"
            or (file_device := frame_slot(load, load.operands[1])) is None
            or compare.mnemonic != "cmp"
            or branch.mnemonic != "jne"
            or branch.operands[0].type != X86_OP_IMM
        ):
            continue
        # Either order of the compare's operands tests the same equality.
        operands = list(compare.operands)
        registers = [op for op in operands if op.type == X86_OP_REG]
        slots = [frame_slot(compare, op) for op in operands if op.type == X86_OP_MEM]
        if (
            len(registers) != 1
            or compare.reg_name(registers[0].reg) != "rax"
            or len(slots) != 1
            or slots[0] is None
        ):
            continue
        return Test(
            address=start,
            shipped=bytes(
                image.data[image.file_offset(start) : image.file_offset(site)]
            ),
            file_device=file_device,
            folder_device=slots[0],
            volume=branch.operands[0].imm,
        )
    return None


def joins_trash(image: Image, site: int) -> bool:
    """Whether the `lea` of `Trash` at `site` is soon followed by the join's length, 5."""
    following = image.instructions(site, (JOIN_WINDOW + 1) * 15)[1 : JOIN_WINDOW + 1]
    return any(
        insn.mnemonic == "mov"
        and insn.operands[0].type == X86_OP_REG
        and insn.operands[1].type == X86_OP_IMM
        and insn.operands[1].imm == len(TRASH)
        for insn in following
    )


def locate(image: Image) -> Test:
    found = [
        test
        for site in image.literal_loads(TRASH)
        if joins_trash(image, site) and (test := test_before(image, site)) is not None
    ]
    if len(found) != 1:
        places = ", ".join(f"{test.address:#x}" for test in found)
        raise LocateError(f"found {len(found)} home Trash tests, want 1: {places}")
    test = found[0]
    if len(test.shipped) < len(HOOK_JUMP):
        raise LocateError(
            f"the home Trash test at {test.address:#x} is {len(test.shipped)} bytes, "
            f"too short for the {len(HOOK_JUMP)} of the hook's jump"
        )
    return test


def array(values: bytes, kind: str) -> str:
    return (
        f"std::array<{kind}, {len(values)}>{{{', '.join(f'{v:#04x}' for v in values)}}}"
    )


def frame_operand(disp: int) -> str:
    return f'"{"-" if disp < 0 else ""}{abs(disp):#x}(%rbp)"'


def header(image: Image, test: Test) -> str:
    hooked = HOOK_JUMP + b"\x90" * (len(test.shipped) - len(HOOK_JUMP))
    return f"""\
// Generated by locate.py for Tern build-id {image.build_id}. Do not edit.
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace tern_home_trash::layout {{

/// Tern's load, compare and branch on the devices of a file and the data folder.
inline constexpr uintptr_t test = {test.address:#x};
/// Those instructions as Tern ships them.
inline constexpr auto shipped = {array(test.shipped, "uint8_t")};
/// Their replacement, a jump to the hook's entry.
inline constexpr auto hooked = {array(hooked, "uint8_t")};
/// Where in the replacement the address of the hook's entry goes.
inline constexpr size_t entry_at = {ENTRY_AT};
/// Where Tern goes when the devices differ, to the Trash on the file's own volume.
inline constexpr uintptr_t volume = {test.volume:#x};

}}  // namespace tern_home_trash::layout

/// The frame slot holding the device of the file to trash.
#define TERN_HOME_TRASH_FILE_DEVICE {frame_operand(test.file_device)}
/// The frame slot holding the device of the folder Tern statted for the data folder.
#define TERN_HOME_TRASH_FOLDER_DEVICE {frame_operand(test.folder_device)}
"""


def main(
    binary: Annotated[Path, typer.Argument(help="Tern executable to inspect.")],
    output: Annotated[Path, typer.Option(help="Header to write.")],
) -> None:
    """Write the address and instructions home_trash.cpp needs for BINARY."""
    with (
        binary.open("rb") as file,
        mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as data,
    ):
        try:
            image = Image(data)
            output.write_text(header(image, locate(image)))
        except LocateError as error:
            print(f"tern-home-trash: {error}", file=sys.stderr)
            raise typer.Exit(1) from error


if __name__ == "__main__":
    typer.run(main)
