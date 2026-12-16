# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Make the Delete key move the Files pane's selection to the Trash.

The Files pane trashes its selection on Ctrl+Backspace (Cmd+Backspace on a Mac) and does
nothing on Delete. Two functions decide that, each branching through a jump table on the
kind of key pressed. The function handing keys to the pane first asks one whether the pane
takes the key: Backspace's case answers by the primary modifier and Delete's answers no,
so Delete goes on to the rest of the window. A key the pane takes is queued for the pane's
key handler, where Backspace's case tests for the primary modifier and calls the function
that trashes, and Delete's entry, the one after Backspace's, leads where the handler
ignores a key. This points Delete's entry in the first table at the case answering yes and
in the second past the modifier test, at the call, so Delete trashes whatever modifiers
are held.

Tern ships stripped and its addresses and register choices move with every release, so
the entries are found by what the code does. The function that trashes the selection is
the one asking about files with unsaved changes; the call of it that follows a modifier
test in a jump table's case is Backspace's, and that table is the handler's. The handler's
one caller is a closure, the one function naming that closure's vtable queues it, and the
one caller of that function hands keys to the pane; of the functions it calls before
queueing, the one whose jump table sends Delete to a bare return and another kind to an
answer of yes is the one asked. Any mismatch fails the build instead of patching code that
changed, and the install check presses Delete in a headless Tern.
"""

import mmap
import re
import struct
import sys
from collections.abc import Collection, Iterator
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
# `call rel32` and `jmp rel32`.
DIRECT_BRANCH = re.compile(rb"[\xe8\xe9]", re.DOTALL)
# `push rbp; mov rbp, rsp`: Tern keeps frame pointers, so this opens its functions.
PROLOGUE = b"\x55\x48\x89\xe5"
# A Rust vtable holds the value's drop function, size and alignment before its methods.
VTABLE_HEADER = 24
# How far past its entry the key handler's code may reach; at most 0xeaa in the builds seen.
HANDLER_BYTES = 0x4000
# How far past its entry the code of the function asked about a key may reach; 0xeb in the
# builds seen.
ASKED_BYTES = 0x400
# Kinds of key the dispatch may tell apart; 16 in the builds seen.
MOST_KINDS = 64
# Moves a case may take to load the selection into `rdi`; from none to 2 in the builds seen.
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
    """Delete's entry in a jump table and the address it is to lead to."""

    table: int
    kind: int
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

    def branches_to(self, target: int) -> list[int]:
        """Addresses of the `call rel32` and `jmp rel32` instructions leading to `target`."""
        sites = []
        for segment in self.segments:
            if not segment.executable:
                continue
            end = segment.offset + segment.size - 4
            for match in DIRECT_BRANCH.finditer(self.data, segment.offset, end):
                (disp,) = struct.unpack_from("<i", self.data, match.start() + 1)
                site = segment.vaddr + match.start() - segment.offset
                if site + 5 + disp == target:
                    sites.append(site)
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


def sole(found: Collection[int], what: str) -> int:
    if len(found) != 1:
        raise LocateError(f"found {len(found)} {what}, want 1")
    (one,) = found
    return one


def trash_calls(image: Image) -> list[int]:
    """Addresses of the calls of the function that trashes the Files pane's selection."""
    loads = image.rip_leas(image.find_literals(UNSAVED_LITERAL))
    function = sole(
        {image.entry_of(site) for site in loads},
        "functions asking about unsaved files",
    )
    calls = image.calls_through(image.slots_holding(function))
    if not calls:
        raise LocateError("found no calls trashing the selection")
    return calls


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


def cases(image: Image, table: int, start: int, end: int) -> list[int]:
    """Where a jump table's entries lead, up to the first that leaves `start` to `end`."""
    targets: list[int] = []
    for index in range(MOST_KINDS):
        target = table + image.int32(table + 4 * index)
        if not start <= target < end or not image.is_code(target):
            break
        targets.append(target)
    return targets


def ignored_exits(image: Image, target: int) -> set[int]:
    """Where the handler ends for a key it ignores, given where a case branches to when it
    ignores the key: `target`, and the destination of the jump after it when `target` only
    clears the result (`xor eax, eax`) first."""
    exits = {target}
    insns = list(image.instructions(target, 2))
    if len(insns) == 2:
        clear, jump = insns
        if (
            clear.mnemonic == "xor"
            and [operand.type for operand in clear.operands] == [X86_OP_REG] * 2
            and clear.operands[0].reg == clear.operands[1].reg
            and clear.reg_name(clear.operands[0].reg) == "eax"
            and jump.mnemonic == "jmp"
            and jump.operands[0].type == X86_OP_IMM
        ):
            exits.add(jump.operands[0].imm)
    return exits


def modifier_case(image: Image, case: int, call: int) -> tuple[set[int], int] | None:
    """For a case that tests a modifier, branches when it is up and otherwise makes `call`,
    first loading the selection into `rdi` when it is not there yet: where it ends up when
    it ignores the key, and the instruction after the branch."""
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
        or len(moves) == len(rest)
        or rest[len(moves)].address != call
        or any(
            move.mnemonic != "mov" or move.operands[0].type != X86_OP_REG
            for move in moves
        )
        or (moves and moves[-1].reg_name(moves[-1].operands[0].reg) != "rdi")
    ):
        return None
    return ignored_exits(image, branch.operands[0].imm), rest[0].address


def handler_entry(image: Image) -> tuple[int, Entry]:
    """The Files pane's key handler, and Delete's entry in its jump table with the call
    that trashes as where it is to lead."""
    found = []
    for call in trash_calls(image):
        handler = image.entry_of(call)
        for table in jump_tables(image, handler, handler + HANDLER_BYTES):
            targets = cases(image, table, handler, handler + HANDLER_BYTES)
            for index, target in enumerate(targets[:-1]):
                if (case := modifier_case(image, target, call)) is None:
                    continue
                ignored, trash = case
                # Delete's kind follows Backspace's and goes where keys the pane ignores go.
                if targets[index + 1] in ignored:
                    found.append((handler, Entry(table, index + 1, trash)))
    if len(found) != 1:
        places = ", ".join(f"{entry.table + 4 * entry.kind:#x}" for _, entry in found)
        raise LocateError(
            f"found {len(found)} ignored keys after trashing ones, want 1: {places}"
        )
    return found[0]


def queueing_call(image: Image, handler: int) -> int:
    """Address of the call that queues a key for `handler`, in the function handing keys
    to the Files pane."""
    closure = image.entry_of(
        sole(image.branches_to(handler), "callers of the key handler")
    )
    method = sole(
        image.slots_holding(closure), "vtables of the closure calling the key handler"
    )
    queue = image.entry_of(
        sole(
            image.rip_leas({method - VTABLE_HEADER}),
            "functions queueing the closure calling the key handler",
        )
    )
    return sole(image.branches_to(queue), "callers of the function queueing keys")


def called_before(image: Image, site: int) -> set[int]:
    """Functions that the function holding `site` calls directly ahead of it."""
    start = image.entry_of(site)
    offset = image.file_offset(start)
    called = set()
    end = start
    for insn in image.disassembler.disasm(
        image.data[offset : offset + site - start], start
    ):
        if insn.mnemonic == "call" and insn.operands[0].type == X86_OP_IMM:
            called.add(insn.operands[0].imm)
        end = insn.address + insn.size
    if end != site:
        raise LocateError(f"cannot read the code from {start:#x} to {site:#x}")
    return called


def returns_answer(image: Image, case: int) -> bool:
    """Whether `case` returns the answer in `al` as it stands."""
    for insn in image.instructions(case, 3):
        if insn.mnemonic == "ret":
            return True
        if (insn.mnemonic, insn.op_str) not in {("and", "al, 1"), ("pop", "rbp")}:
            break
    return False


def asked_entry(image: Image, function: int, kind: int) -> Entry | None:
    """For a function whose jump table sends kind `kind` to a bare return of the answer,
    the kind before it to a case of its own and another kind to `mov al, 1` running on
    into that return: the entry of `kind`, with the `mov` as where it is to lead."""
    found = []
    for table in jump_tables(image, function, function + ASKED_BYTES):
        targets = cases(image, table, function, function + ASKED_BYTES)
        if (
            len(targets) <= kind
            or targets.count(targets[kind - 1]) != 1
            or not returns_answer(image, targets[kind])
        ):
            continue
        for target in set(targets) - {targets[kind], targets[kind - 1]}:
            insns = list(image.instructions(target, 2))
            if (
                len(insns) == 2
                and (insns[0].mnemonic, insns[0].op_str) == ("mov", "al, 1")
                and insns[1].address == targets[kind]
            ):
                found.append(Entry(table, kind, target))
    if len(found) > 1:
        raise LocateError(f"found {len(found)} answers of yes in {function:#x}, want 1")
    return found[0] if found else None


def locate(image: Image) -> list[Entry]:
    handler, handled = handler_entry(image)
    asked = [
        entry
        for function in called_before(image, queueing_call(image, handler))
        if image.is_code(function)
        and (entry := asked_entry(image, function, handled.kind)) is not None
    ]
    if len(asked) != 1:
        raise LocateError(
            f"found {len(asked)} functions asked whether the pane takes a key, want 1"
        )
    return [handled, *asked]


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
            entries = locate(image)
            offsets = [
                image.file_offset(entry.table + 4 * entry.kind) for entry in entries
            ]
        except LocateError as error:
            print(f"tern-delete-key: {error}", file=sys.stderr)
            raise typer.Exit(1) from error
        for entry, offset in zip(entries, offsets, strict=True):
            data[offset : offset + 4] = struct.pack("<i", entry.target - entry.table)


if __name__ == "__main__":
    typer.run(main)
