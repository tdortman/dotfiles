# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Make a Tern executable draw images at their pixel size, whatever density they store.

Tern scales an image by what its name says (`@2x.`, `@3x.`), else by the print density the
file stores (PNG pHYs, JFIF, BMP, TIFF), else by 1. It takes the stored density as the
scale unconverted, so a figure saved at 300 dpi draws at 1/300 of its size. This turns the
branch that falls back to 1 for a file without a density into a jump, so every file falls
back to 1 and draws one image pixel per CSS pixel, as browsers do.

Tern ships stripped and its addresses and register choices move with every release, so the
branch is found by what the code does: after the function that tests a name for `@3x.`
does so, it tests whether a value in its frame is 1 and branches, when it is not, to code
that loads the float 1.0. Any mismatch fails the build instead of patching code that
changed.
"""

import mmap
import re
import struct
import sys
from pathlib import Path
from typing import Annotated

import typer
from capstone import CS_ARCH_X86, CS_MODE_64, Cs
from capstone.x86 import X86_OP_IMM, X86_OP_MEM, X86_OP_REG, X86_REG_RIP, X86_REG_XMM0

PT_LOAD = 1
PF_X = 1
NAME_LITERAL = b"@3x."
# `lea r64, [rip + disp32]`: REX.W(+R), 8D, ModRM with mod 00 and rm 101.
RIP_LEA = re.compile(rb"[\x48\x4c]\x8d[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", re.DOTALL)
# How far past the name test the density test may sit; 0x2b8 at most in the builds seen.
SEARCH_BYTES = 0x800
# How Tern has tested for a density, and the branch each test takes without one.
WITHOUT_DENSITY = {"cmp": "jne", "test": "je"}


class LocateError(Exception):
    pass


class Image:
    """View of a little-endian x86-64 ELF executable."""

    def __init__(self, data: mmap.mmap) -> None:
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[18] != 62:
            raise LocateError("not an x86-64 ELF64 executable")
        self.data = data
        (phoff,) = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
        # File offset, size, address and whether it is code, for each loaded segment.
        self.segments: list[tuple[int, int, int, bool]] = []
        for index in range(phnum):
            kind, flags, offset, vaddr, _, filesz, _, _ = struct.unpack_from(
                "<IIQQQQQQ", data, phoff + index * phentsize
            )
            if kind == PT_LOAD:
                self.segments.append((offset, filesz, vaddr, bool(flags & PF_X)))
        self.disassembler = Cs(CS_ARCH_X86, CS_MODE_64)
        self.disassembler.detail = True

    def file_offset(self, vaddr: int) -> int | None:
        for offset, size, start, _ in self.segments:
            if start <= vaddr < start + size:
                return offset + vaddr - start
        return None

    def name_tests(self) -> list[int]:
        """Addresses of the instructions loading the `@3x.` literal."""
        literals = set()
        for offset, size, vaddr, code in self.segments:
            if code:
                continue
            position = offset
            while (position := self.data.find(NAME_LITERAL, position, offset + size)) >= 0:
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

    def loads_one(self, vaddr: int) -> bool:
        """Whether the instruction at `vaddr` loads the float 1.0 into a vector register."""
        offset = self.file_offset(vaddr)
        if offset is None:
            return False
        insn = next(self.disassembler.disasm(self.data[offset : offset + 15], vaddr), None)
        if insn is None or insn.mnemonic not in ("movd", "movss") or len(insn.operands) != 2:
            return False
        register, memory = insn.operands
        if (
            register.type != X86_OP_REG
            or not X86_REG_XMM0 <= register.reg < X86_REG_XMM0 + 16
            or memory.type != X86_OP_MEM
            or memory.mem.base != X86_REG_RIP
        ):
            return False
        constant = self.file_offset(insn.address + insn.size + memory.mem.disp)
        return constant is not None and self.data[constant : constant + 4] == struct.pack("<f", 1.0)


def locate(image: Image) -> tuple[int, bytes]:
    """File offset of the branch taken for an image without a density, and the jump to
    write over it."""
    found = {}
    for site in image.name_tests():
        offset = image.file_offset(site)
        code = image.data[offset : offset + SEARCH_BYTES]
        window: list = []
        for insn in image.disassembler.disasm(code, site):
            # The branch follows the test, at most one instruction apart.
            tests = {
                earlier.mnemonic
                for earlier in window[-2:]
                if earlier.mnemonic in WITHOUT_DENSITY
                and earlier.operands[0].type == X86_OP_MEM
                and earlier.operands[1].type == X86_OP_IMM
                and earlier.operands[1].imm == 1
            }
            if (
                insn.mnemonic in {WITHOUT_DENSITY[test] for test in tests}
                and insn.operands[0].type == X86_OP_IMM
                and image.loads_one(insn.operands[0].imm)
            ):
                found[insn.address] = bytes(insn.bytes)
            window.append(insn)
    if len(found) != 1:
        places = ", ".join(f"{address:#x}" for address in found)
        raise LocateError(f"found {len(found)} image density branches, want 1: {places}")
    ((address, branch),) = found.items()
    # A two-byte branch becomes `jmp rel8`; a six-byte one a `nop` and a `jmp rel32`, which
    # ends where the branch did.
    jump = b"\xeb" + branch[1:] if len(branch) == 2 else b"\x90\xe9" + branch[2:]
    return image.file_offset(address), jump


def main(
    binary: Annotated[Path, typer.Argument(help="Tern executable to patch in place.")],
) -> None:
    """Make BINARY draw images at their pixel size, whatever density they store."""
    with (
        binary.open("r+b") as file,
        mmap.mmap(file.fileno(), 0) as data,
    ):
        try:
            offset, jump = locate(Image(data))
        except LocateError as error:
            print(f"tern-image-density: {error}", file=sys.stderr)
            raise typer.Exit(1) from error
        data[offset : offset + len(jump)] = jump


if __name__ == "__main__":
    typer.run(main)
