# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Make the Delete key move the Files pane's selection to the Trash.

The Files pane trashes its selection on Ctrl+Backspace (Cmd+Backspace on a Mac) and does
nothing on Delete. Its key handler branches through a jump table on the kind of key
pressed: Backspace's case tests for the primary modifier and calls the function that
trashes, and Delete's entry, the one after Backspace's, leads where the handler ignores a
key. This points Delete's entry past that modifier test, at the call, so Delete trashes
whatever modifiers are held.

Tern ships stripped and its addresses and register choices move with every release, so
the entry is found by what the code does: the function that trashes the selection is the
one asking about files with unsaved changes, its one caller is Backspace's case, and the
jump table leading there is the handler's. Any mismatch fails the build instead of
patching code that changed, and the install check presses Delete in a headless Tern.
"""

import mmap
import re
import struct
import sys
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Annotated

import typer
from capstone import CS_ARCH_X86, CS_MODE_64, Cs, CsInsn
from capstone.x86 import X86_OP_IMM, X86_OP_MEM, X86_OP_REG, X86_REG_RIP

PT_LOAD, PT_DYNAMIC = 1, 2
PF_X = 1
DT_RELA, DT_RELASZ = 7, 8
R_X86_64_RELATIVE = 8
# The confirmation the trashing function shows for files with unsaved changes.
UNSAVED_LITERAL = b"files_carly.files_ops.trash_files_with_unsaved_changes"
# `lea r64, [rip + disp32]`: REX.W(+R), 8D, ModRM with mod 00 and rm 101.
RIP_LEA = re.compile(rb"[\x48\x4c]\x8d[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", re.DOTALL)
# `push rbp; mov rbp, rsp`: Tern keeps frame pointers, so this opens its functions.
PROLOGUE = b"\x55\x48\x89\xe5"
# How far past its entry the key handler's code may reach; 0xeaa in the builds seen.
HANDLER_BYTES = 0x4000
# Kinds of key the dispatch may tell apart; 16 in the builds seen.
MOST_KINDS = 64
# Moves a case may take to load the selection into `rdi`; at most 2 in the builds seen.
MOST_MOVES = 4


class LocateError(Exception):
    pass


@dataclass(frozen=True)
class Segment:
    vaddr: int
    offset: int
    size: int
    executable: bool


@dataclass(frozen=True)
class Entry:
    """Delete's entry in the key handler's jump table and the address it is to lead to."""

    table: int
    offset: int
    target: int


class Image:
    """View of a little-endian x86-64 ELF executable."""

    def __init__(self, data: mmap.mmap) -> None:
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[18] != 62:
            raise LocateError("not an x86-64 ELF64 executable")
        self.data = data
        (phoff,) = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
        self.segments: list[Segment] = []
        dynamic = None
        for index in range(phnum):
            kind, flags, offset, vaddr, _, filesz, _, _ = struct.unpack_from(
                "<IIQQQQQQ", data, phoff + index * phentsize
            )
            if kind == PT_LOAD:
                self.segments.append(Segment(vaddr, offset, filesz, bool(flags & PF_X)))
            elif kind == PT_DYNAMIC:
                dynamic = (offset, filesz)
        if dynamic is None:
            raise LocateError("no dynamic section")
        self.dynamic = dynamic
        self.disassembler = Cs(CS_ARCH_X86, CS_MODE_64)
        self.disassembler.detail = True

    def segment(self, vaddr: int) -> Segment | None:
        for segment in self.segments:
            if segment.vaddr <= vaddr < segment.vaddr + segment.size:
                return segment
        return None

    def file_offset(self, vaddr: int) -> int:
        if (segment := self.segment(vaddr)) is None:
            raise LocateError(f"{vaddr:#x} is outside the image")
        return segment.offset + vaddr - segment.vaddr

    def is_code(self, vaddr: int) -> bool:
        return (segment := self.segment(vaddr)) is not None and segment.executable

    def slots_holding(self, target: int) -> set[int]:
        """GOT slots the loader fills with `target`."""
        tags: dict[int, int] = {}
        offset, size = self.dynamic
        for entry in range(offset, offset + size, 16):
            tag, value = struct.unpack_from("<qQ", self.data, entry)
            if tag == 0:
                break
            tags.setdefault(tag, value)
        if DT_RELA not in tags:
            return set()
        table = self.file_offset(tags[DT_RELA])
        slots = set()
        for slot, info, addend in struct.iter_unpack(
            "<QQq", self.data[table : table + tags[DT_RELASZ]]
        ):
            if info & 0xFFFFFFFF == R_X86_64_RELATIVE and addend == target:
                slots.add(slot)
        return slots

    def find_literals(self, text: bytes) -> set[int]:
        found = set()
        for segment in self.segments:
            if segment.executable:
                continue
            position = segment.offset
            end = segment.offset + segment.size
            while (position := self.data.find(text, position, end)) >= 0:
                found.add(segment.vaddr + position - segment.offset)
                position += 1
        return found

    def rip_leas(self, targets: set[int]) -> list[int]:
        """Addresses of the `lea r64, [rip + disp]` instructions loading one of `targets`."""
        sites = []
        for segment in self.segments:
            if not segment.executable:
                continue
            end = segment.offset + segment.size
            for match in RIP_LEA.finditer(self.data, segment.offset, end):
                (disp,) = struct.unpack_from("<i", self.data, match.start() + 3)
                site = segment.vaddr + match.start() - segment.offset
                if site + 7 + disp in targets:
                    sites.append(site)
        return sites

    def calls_through(self, slots: set[int]) -> list[int]:
        """Addresses of the `call qword ptr [rip + disp]` instructions through `slots`."""
        sites = []
        for segment in self.segments:
            if not segment.executable:
                continue
            position = segment.offset
            end = segment.offset + segment.size
            while (position := self.data.find(b"\xff\x15", position, end)) >= 0:
                (disp,) = struct.unpack_from("<i", self.data, position + 2)
                site = segment.vaddr + position - segment.offset
                if site + 6 + disp in slots:
                    sites.append(site)
                position += 1
        return sites

    def entry_of(self, vaddr: int) -> int:
        """Entry of the function holding `vaddr`: the nearest prologue before it."""
        segment = self.segment(vaddr)
        assert segment is not None
        position = self.data.rfind(PROLOGUE, segment.offset, self.file_offset(vaddr))
        if position < 0:
            raise LocateError(f"no function entry before {vaddr:#x}")
        return segment.vaddr + position - segment.offset

    def instructions(self, vaddr: int, limit: int) -> Iterator[CsInsn]:
        offset = self.file_offset(vaddr)
        code = self.data[offset : offset + limit * 15]
        for count, insn in enumerate(self.disassembler.disasm(code, vaddr)):
            if count == limit:
                return
            yield insn

    def int32(self, vaddr: int) -> int:
        return struct.unpack_from("<i", self.data, self.file_offset(vaddr))[0]


def trash_call(image: Image) -> int:
    """Address of the one call of the function that trashes the Files pane's selection."""
    loads = image.rip_leas(image.find_literals(UNSAVED_LITERAL))
    functions = {image.entry_of(site) for site in loads}
    if len(functions) != 1:
        raise LocateError(
            f"found {len(functions)} functions asking about unsaved files, want 1"
        )
    (function,) = functions
    calls = image.calls_through(image.slots_holding(function))
    if len(calls) != 1:
        raise LocateError(f"found {len(calls)} calls trashing the selection, want 1")
    return calls[0]


def jump_tables(image: Image, start: int, end: int) -> Iterator[int]:
    """Tables of `lea base, [rip + table]; movsxd target, [base + index*4]` in a range."""
    window: list[CsInsn] = []
    offset = image.file_offset(start)
    for insn in image.disassembler.disasm(
        image.data[offset : offset + end - start], start
    ):
        if (
            window
            and insn.mnemonic == "movsxd"
            and insn.operands[1].type == X86_OP_MEM
            and insn.operands[1].mem.scale == 4
            and insn.operands[1].mem.disp == 0
            and window[-1].mnemonic == "lea"
            and window[-1].operands[1].type == X86_OP_MEM
            and window[-1].operands[1].mem.base == X86_REG_RIP
            and insn.operands[1].mem.base == window[-1].operands[0].reg
        ):
            lea = window[-1]
            yield lea.address + lea.size + lea.operands[1].mem.disp
        window = [insn]


def modifier_case(image: Image, case: int, call: int) -> tuple[int, int] | None:
    """For a case that tests a modifier, branches when it is up and otherwise loads the
    selection into `rdi` and makes `call`: where it branches to, and the instruction after
    the branch."""
    insns = list(image.instructions(case, 3 + MOST_MOVES))
    if len(insns) < 4:
        return None
    test, branch, *rest = insns
    moves = [insn for insn in rest if insn.address < call]
    if (
        test.mnemonic != "test"
        or test.operands[0].type != X86_OP_REG
        or test.operands[1].type != X86_OP_IMM
        or branch.mnemonic != "je"
        or branch.operands[0].type != X86_OP_IMM
        or not moves
        or len(moves) == len(rest)
        or rest[len(moves)].address != call
        or any(
            move.mnemonic != "mov" or move.operands[0].type != X86_OP_REG
            for move in moves
        )
        or moves[-1].reg_name(moves[-1].operands[0].reg) != "rdi"
    ):
        return None
    return branch.operands[0].imm, moves[0].address


def locate(image: Image) -> Entry:
    call = trash_call(image)
    handler = image.entry_of(call)
    found = []
    for table in jump_tables(image, handler, handler + HANDLER_BYTES):
        targets = []
        for index in range(MOST_KINDS):
            target = table + image.int32(table + 4 * index)
            if not handler <= target < handler + HANDLER_BYTES or not image.is_code(
                target
            ):
                break
            targets.append(target)
        for index, target in enumerate(targets[:-1]):
            if (case := modifier_case(image, target, call)) is None:
                continue
            ignored, trash = case
            # Delete's kind follows Backspace's and goes where keys the pane ignores go.
            if targets[index + 1] == ignored:
                found.append(Entry(table, 4 * (index + 1), trash))
    if len(found) != 1:
        places = ", ".join(f"{entry.table + entry.offset:#x}" for entry in found)
        raise LocateError(
            f"found {len(found)} ignored keys after trashing ones, want 1: {places}"
        )
    return found[0]


def main(
    binary: Annotated[Path, typer.Argument(help="Tern executable to patch in place.")],
) -> None:
    """Make Delete in BINARY's Files pane move the selection to the Trash."""
    with (
        binary.open("r+b") as file,
        mmap.mmap(file.fileno(), 0) as data,
    ):
        try:
            image = Image(data)
            entry = locate(image)
            offset = image.file_offset(entry.table + entry.offset)
        except LocateError as error:
            print(f"tern-delete-key: {error}", file=sys.stderr)
            raise typer.Exit(1) from error
        data[offset : offset + 4] = struct.pack("<i", entry.target - entry.table)


if __name__ == "__main__":
    typer.run(main)
