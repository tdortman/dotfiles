# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Locate the Tern internals the inline-code hook uses and write them as a C++ header.

Tern ships stripped and its internal addresses move with every release, so nothing here is
an address. The Git block's class names lead to Tern's set-class function, and the one
function that passes its own arguments to it as a class and appends its span argument's
text is the helper that appends a classed span; the helper's data flow then identifies the
append-text function and the struct offsets they use. Any mismatch fails the build instead
of hooking code that changed.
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
from capstone.x86 import (
    X86_OP_IMM,
    X86_OP_MEM,
    X86_OP_REG,
    X86_REG_INVALID,
    X86_REG_RIP,
)

# Classes of the elements holding commit subjects and bodies; must match inline_code.cpp.
MESSAGE_CLASSES = ("kg-subj", "kg-sum", "ki-subject", "ki-body")

PT_LOAD, PT_DYNAMIC, PT_NOTE = 1, 2, 4
PF_X = 1
DT_RELA, DT_RELASZ = 7, 8
R_X86_64_RELATIVE = 8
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
        **{f"r{n}": (f"r{n}d", f"r{n}w", f"r{n}b") for n in range(8, 16)},
    }.items()
    for name in (full, *names)
}
# `lea r64, [rip + disp32]`: REX.W(+R), 8D, ModRM with mod 00 and rm 101.
RIP_LEA = re.compile(rb"[\x48\x4c]\x8d[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", re.DOTALL)
# `push rbp; mov rbp, rsp`: Tern keeps frame pointers, so this opens its functions.
PROLOGUE = b"\x55\x48\x89\xe5"


class LocateError(Exception):
    pass


@dataclass(frozen=True)
class Segment:
    vaddr: int
    offset: int
    size: int
    executable: bool


@dataclass(frozen=True)
class Value:
    """Register content relative to a function argument: `param + offset`, or the word
    loaded from that address when `loaded`."""

    param: str
    offset: int = 0
    loaded: bool = False


@dataclass(frozen=True)
class Call:
    address: int
    # GOT slot of `call qword ptr [rip + disp]`, or None for a direct call.
    slot: int | None
    target: int | None
    arguments: dict[str, Value | None]


@dataclass(frozen=True)
class SpanHelper:
    address: int
    set_class_slot: int
    append_text_slot: int
    dom_in_document: int
    text_pointer: int
    text_length: int


class Image:
    """Read-only view of a little-endian x86-64 ELF executable."""

    def __init__(self, data: mmap.mmap) -> None:
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[18] != 62:
            raise LocateError("not an x86-64 ELF64 executable")
        self.data = data
        (phoff,) = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
        self.segments: list[Segment] = []
        dynamic = None
        self.build_id = ""
        for index in range(phnum):
            kind, flags, offset, vaddr, _, filesz, _, _ = struct.unpack_from(
                "<IIQQQQQQ", data, phoff + index * phentsize
            )
            if kind == PT_LOAD:
                self.segments.append(Segment(vaddr, offset, filesz, bool(flags & PF_X)))
            elif kind == PT_DYNAMIC:
                dynamic = (offset, filesz)
            elif kind == PT_NOTE:
                self.build_id = self.build_id or self._build_id(offset, filesz)
        if dynamic is None:
            raise LocateError("no dynamic section")
        self.relative = self._relative_relocations(*dynamic)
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

    def _relative_relocations(self, offset: int, size: int) -> dict[int, int]:
        tags: dict[int, int] = {}
        for entry in range(offset, offset + size, 16):
            tag, value = struct.unpack_from("<qQ", self.data, entry)
            if tag == 0:
                break
            tags.setdefault(tag, value)
        if DT_RELA not in tags:
            return {}
        table = self.file_offset(tags[DT_RELA])
        relative = {}
        for entry in range(table, table + tags[DT_RELASZ], 24):
            slot, info, addend = struct.unpack_from("<QQq", self.data, entry)
            if info & 0xFFFFFFFF == R_X86_64_RELATIVE:
                relative[slot] = addend
        return relative

    def segment(self, vaddr: int) -> Segment:
        for segment in self.segments:
            if segment.vaddr <= vaddr < segment.vaddr + segment.size:
                return segment
        raise LocateError(f"{vaddr:#x} is outside the image")

    def file_offset(self, vaddr: int) -> int:
        segment = self.segment(vaddr)
        return segment.offset + vaddr - segment.vaddr

    def is_code(self, vaddr: int) -> bool:
        try:
            return self.segment(vaddr).executable
        except LocateError:
            return False

    def slot_target(self, slot: int) -> int | None:
        """Function a GOT slot holds after relocation."""
        if slot in self.relative:
            return self.relative[slot]
        (stored,) = struct.unpack_from("<Q", self.data, self.file_offset(slot))
        return stored or None

    def find_literals(self, text: bytes) -> list[int]:
        found = []
        for segment in self.segments:
            if segment.executable:
                continue
            position = segment.offset
            end = segment.offset + segment.size
            while (position := self.data.find(text, position, end)) >= 0:
                found.append(segment.vaddr + position - segment.offset)
                position += 1
        return found

    def rip_leas(self, targets: set[int]) -> dict[int, list[int]]:
        """Addresses of `lea r64, [rip + disp]` instructions, keyed by the target they load."""
        sites: dict[int, list[int]] = {}
        for segment in self.segments:
            if not segment.executable:
                continue
            end = segment.offset + segment.size
            for match in RIP_LEA.finditer(self.data, segment.offset, end):
                position = match.start()
                (disp,) = struct.unpack_from("<i", self.data, position + 3)
                site = segment.vaddr + position - segment.offset
                if (target := site + 7 + disp) in targets:
                    sites.setdefault(target, []).append(site)
        return sites

    def slot_callers(self, slot: int) -> set[int]:
        """Entries of the functions calling through GOT `slot`: the nearest prologue before
        each `call [rip + disp]`."""
        entries = set()
        for segment in self.segments:
            if not segment.executable:
                continue
            position = segment.offset
            end = segment.offset + segment.size
            while (position := self.data.find(b"\xff\x15", position, end)) >= 0:
                (disp,) = struct.unpack_from("<i", self.data, position + 2)
                site = segment.vaddr + position - segment.offset
                if site + 6 + disp == slot:
                    entry = self.data.rfind(PROLOGUE, segment.offset, position)
                    if entry >= 0:
                        entries.add(segment.vaddr + entry - segment.offset)
                position += 1
        return entries

    def instructions(self, vaddr: int, limit: int) -> Iterator[CsInsn]:
        offset = self.file_offset(vaddr)
        code = self.data[offset : offset + limit * 15]
        for count, insn in enumerate(self.disassembler.disasm(code, vaddr)):
            if count == limit:
                return
            yield insn


def register(insn: CsInsn, reg: int) -> str:
    return FULL_REGISTER.get(insn.reg_name(reg), "")


def trace_calls(image: Image, entry: int) -> tuple[list[Call], list[Value]] | None:
    """Follows argument-relative values through one function's straight-line code.

    Returns every call with its argument values, and every argument-relative address the
    function dereferences, computes or passes on; None for a function that does not return
    within 400 instructions.
    """
    registers: dict[str, Value | None] = {
        name: Value(name) for name in ARGUMENT_REGISTERS
    }
    frame: dict[int, Value | None] = {}
    calls: list[Call] = []
    accesses: list[Value] = []

    def address_of(insn: CsInsn, operand) -> Value | None:
        memory = operand.mem
        if memory.index != X86_REG_INVALID or memory.base in (
            X86_REG_INVALID,
            X86_REG_RIP,
        ):
            return None
        base = registers.get(register(insn, memory.base))
        if base is None or base.loaded:
            return None
        return Value(base.param, base.offset + memory.disp)

    for insn in image.instructions(entry, 400):
        if insn.mnemonic == "ret":
            return calls, accesses
        operands = insn.operands
        accesses += [
            address
            for operand in operands
            if operand.type == X86_OP_MEM and (address := address_of(insn, operand))
        ]

        if insn.mnemonic == "call":
            (operand,) = operands
            slot = target = None
            if operand.type == X86_OP_MEM and operand.mem.base == X86_REG_RIP:
                slot = insn.address + insn.size + operand.mem.disp
                target = image.slot_target(slot)
            elif operand.type == X86_OP_IMM:
                target = operand.imm
            arguments = {name: registers.get(name) for name in ARGUMENT_REGISTERS}
            # An argument still in its own register may just be left over, not passed on.
            accesses += [
                value
                for name, value in arguments.items()
                if value and not value.loaded and value != Value(name)
            ]
            calls.append(Call(insn.address, slot, target, arguments))
            for name in CALLER_SAVED:
                registers.pop(name, None)
            continue

        if (
            insn.mnemonic in ("mov", "lea")
            and len(operands) == 2
            and operands[0].size == 8
        ):
            destination, source = operands
            if destination.type == X86_OP_REG:
                name = register(insn, destination.reg)
                if source.type == X86_OP_REG:
                    registers[name] = registers.get(register(insn, source.reg))
                elif source.type == X86_OP_MEM and insn.mnemonic == "lea":
                    registers[name] = address_of(insn, source)
                elif (
                    source.type == X86_OP_MEM
                    and register(insn, source.mem.base) == "rbp"
                ):
                    registers[name] = frame.get(source.mem.disp)
                elif source.type == X86_OP_MEM and (
                    address := address_of(insn, source)
                ):
                    registers[name] = Value(address.param, address.offset, loaded=True)
                else:
                    registers[name] = None
                continue
            if (
                destination.type == X86_OP_MEM
                and register(insn, destination.mem.base) == "rbp"
            ):
                if source.type == X86_OP_REG:
                    frame[destination.mem.disp] = registers.get(
                        register(insn, source.reg)
                    )
                else:
                    frame.pop(destination.mem.disp, None)
                continue

        for operand in operands:
            if operand.type == X86_OP_MEM and register(insn, operand.mem.base) == "rbp":
                frame.pop(operand.mem.disp, None)
        for reg in insn.regs_access()[1]:
            registers.pop(register(insn, reg), None)
    return None


def follow_class_literal(image: Image, site: int, name: str) -> Call | None:
    """The call a class literal loaded at `site` is passed to, with its length alongside.

    Tern passes a class as (pointer, length) in rcx/r8 to set_class and in r8/r9 to the
    span helper.
    """
    instructions = image.instructions(site, 16)
    lea = next(instructions)
    length_register = {"rcx": "r8d", "r8": "r9d"}.get(
        register(lea, lea.operands[0].reg)
    )
    length_seen = False
    for insn in instructions:
        operands = insn.operands
        if (
            insn.mnemonic == "mov"
            and operands[0].type == X86_OP_REG
            and insn.reg_name(operands[0].reg) == length_register
            and operands[1].type == X86_OP_IMM
            and operands[1].imm == len(name)
        ):
            length_seen = True
        elif insn.mnemonic == "call":
            (operand,) = operands
            if not length_seen:
                return None
            if operand.type == X86_OP_IMM:
                return Call(insn.address, None, operand.imm, {})
            if operand.type == X86_OP_MEM and operand.mem.base == X86_REG_RIP:
                slot = insn.address + insn.size + operand.mem.disp
                return Call(insn.address, slot, image.slot_target(slot), {})
            return None
    return None


def analyse_span_helper(
    image: Image, address: int, set_class_slot: int
) -> SpanHelper | None:
    """Reads what `append_span(document, parent, span, class)` at `address` calls:
    set_class(dom, node, class) and append_text(dom, node, span.ptr, span.len).

    Returns None for a function that does not make those two calls, and fails for one that
    makes them in a way the hook cannot use."""
    if (trace := trace_calls(image, address)) is None:
        return None
    calls, accesses = trace
    set_class = [
        call
        for call in calls
        if call.slot == set_class_slot
        and call.arguments["rcx"] == Value("r8")
        and call.arguments["r8"] == Value("r9")
    ]
    append_text = [
        call
        for call in calls
        if call.slot
        and (text := call.arguments["rcx"])
        and (length := call.arguments["r8"])
        and text.param == length.param == "rcx"
        and text.loaded
        and length.loaded
    ]
    if len(set_class) != 1 or len(append_text) != 1:
        return None
    (set_class_call,) = set_class
    (append_text_call,) = append_text
    dom = set_class_call.arguments["rdi"]
    if (
        dom is None
        or dom.param != "rdi"
        or dom.loaded
        or dom != append_text_call.arguments["rdi"]
    ):
        raise LocateError(
            f"span helper at {address:#x} does not pass one DOM to both calls"
        )
    if set_class_call.slot == append_text_call.slot:
        raise LocateError(
            f"span helper at {address:#x} calls one function for class and text"
        )
    # The hook reaches this helper with a DOM, not the document around it, so the helper may
    # only touch the document through its DOM.
    document = [use.offset for use in accesses if use.param == "rdi"]
    if outside := [offset for offset in document if offset < dom.offset]:
        raise LocateError(
            f"span helper at {address:#x} uses its document at {outside[0]:#x}, "
            f"before the DOM at {dom.offset:#x}"
        )
    # The hook builds the span argument itself, filling in only the text.
    text = append_text_call.arguments["rcx"].offset
    length = append_text_call.arguments["r8"].offset
    span = {use.offset for use in accesses if use.param == "rcx"}
    if span != {text, length}:
        raise LocateError(
            f"span helper at {address:#x} reads span fields {sorted(span)}, "
            f"want only the text at {text:#x} and {length:#x}"
        )
    for call in (set_class_call, append_text_call):
        if call.target is None or not image.is_code(call.target):
            raise LocateError(f"GOT slot {call.slot:#x} does not hold a function")
    return SpanHelper(
        address=address,
        set_class_slot=set_class_call.slot,
        append_text_slot=append_text_call.slot,
        dom_in_document=dom.offset,
        text_pointer=text,
        text_length=length,
    )


def locate(image: Image) -> SpanHelper:
    literals = {name: image.find_literals(name.encode()) for name in MESSAGE_CLASSES}
    sites = image.rip_leas(
        {address for addresses in literals.values() for address in addresses}
    )
    uses = {
        name: [
            call
            for address in addresses
            for site in sites.get(address, [])
            if (call := follow_class_literal(image, site, name))
        ]
        for name, addresses in literals.items()
    }

    # Views set a message class themselves or leave it to the span helper, so the helper is
    # found from set_class's callers, not from the classes it is given.
    slots = {call.slot for calls in uses.values() for call in calls if call.slot}
    if len(slots) != 1:
        raise LocateError(
            f"Git block classes are set through {len(slots)} GOT slots, want 1"
        )
    (set_class_slot,) = slots
    helpers = [
        helper
        for entry in sorted(image.slot_callers(set_class_slot))
        if (helper := analyse_span_helper(image, entry, set_class_slot))
    ]
    if len(helpers) != 1:
        raise LocateError(f"found {len(helpers)} span helpers, want 1")
    (helper,) = helpers

    set_class = image.slot_target(set_class_slot)
    for name, calls in uses.items():
        if not any(call.target in (set_class, helper.address) for call in calls):
            raise LocateError(f"no Git block element gets class `{name}` any more")
    return helper


def header(image: Image, helper: SpanHelper) -> str:
    constants = (
        (
            "set_class_slot",
            helper.set_class_slot,
            "GOT slot Tern calls `set_class` through.",
        ),
        ("set_class", image.slot_target(helper.set_class_slot), "`set_class` itself."),
        (
            "append_text_slot",
            helper.append_text_slot,
            "GOT slot Tern calls `append_text` through.",
        ),
        (
            "append_text",
            image.slot_target(helper.append_text_slot),
            "`append_text` itself.",
        ),
        ("append_span", helper.address, "The Git block's `append_span` helper."),
        (
            "dom_in_document",
            helper.dom_in_document,
            "Offset of a view's DOM in its document.",
        ),
        (
            "span_text_pointer",
            helper.text_pointer,
            "Offset of the text pointer in a span.",
        ),
        (
            "span_text_length",
            helper.text_length,
            "Offset of the text length in a span.",
        ),
    )
    body = "".join(
        f"/// {doc}\ninline constexpr uintptr_t {name} = {value:#x};\n"
        for name, value, doc in constants
    )
    return f"""\
// Generated by locate.py for Tern build-id {image.build_id}. Do not edit.
#pragma once

#include <cstdint>

namespace tern_inline_code::layout {{

{body}
}}  // namespace tern_inline_code::layout
"""


def main(
    binary: Annotated[Path, typer.Argument(help="Tern executable to inspect.")],
    output: Annotated[Path, typer.Option(help="Header to write.")],
) -> None:
    """Write the addresses and offsets inline_code.cpp needs for BINARY."""
    with (
        binary.open("rb") as file,
        mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as data,
    ):
        try:
            image = Image(data)
            output.write_text(header(image, locate(image)))
        except LocateError as error:
            print(f"tern-inline-code: {error}", file=sys.stderr)
            raise typer.Exit(1) from error


if __name__ == "__main__":
    typer.run(main)
