# /// script
# requires-python = ">=3.14"
# dependencies = [
#     "capstone>=5.0.9",
#     "typer>=0.29.3",
# ]
# ///
"""Locate the Tern internals the inline-code hook uses and write them as a C++ header.

Tern ships stripped and its internal addresses move with every release, so nothing here is
an address. The Git block's class names lead to Tern's set-class function and to what Tern
does next with each element it gives such a class: it passes the element to a keyed-text
function, which gets the element's text node from a text-node function and hands it to the
place function, which puts it under the element with the insert-child function. Following
those calls gives the three GOT slots the hook swaps, set-class, set-text and insert-child,
and the functions it builds chips with, down to the keyed-span function that makes the
commit list's subject element. Any mismatch fails the build instead of hooking code that
changed.
"""

import mmap
import re
import struct
import sys
from collections.abc import Iterator
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Annotated, Self

import typer
from capstone import CS_AC_WRITE, CS_ARCH_X86, CS_GRP_JUMP, CS_MODE_64, Cs, CsInsn
from capstone.x86 import (
    X86_OP_IMM,
    X86_OP_MEM,
    X86_OP_REG,
    X86_REG_INVALID,
    X86_REG_RIP,
)

# Classes of the elements holding commit subjects and bodies; must match inline_code.cpp.
MESSAGE_CLASSES = ("kg-subj", "kg-sum", "ki-subject", "ki-body")
# The message element a chip is made like: a span, filled through the text-node function.
SPAN_CLASS = "kg-subj"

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
# `call rel32`.
CALL = 0xE8
# Instructions that copy a value unchanged or widened.
MOVES = ("mov", "movzx", "movsx", "movsxd")
# How many instructions after loading a class Tern passes it on; 14 at most in the builds
# seen.
CLASS_WINDOW = 32
# How many instructions lie between classing a message element and giving it its text; 90
# at most in the builds seen.
TEXT_WINDOW = 256
# How many bytes before loading a subject's class Tern makes its element; 28 at most in the
# builds seen.
MAKER_WINDOW = 64
# The longest function followed whole; the keyed functions have some 200 instructions.
FUNCTION_LIMIT = 1024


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
    """What a register held where a walk began: at a function's entry, an argument."""

    register: str


@dataclass(frozen=True)
class Slot:
    """What a frame slot holds that the walk never saw written: a stack argument from 0x10
    up, else what a caller left or a callee wrote there."""

    offset: int


@dataclass(frozen=True)
class Constant:
    value: int


@dataclass(frozen=True)
class Literal:
    """Address of data in the image."""

    address: int


@dataclass(frozen=True)
class Result:
    """What the call at `call` returned in `register`."""

    call: int
    register: str


# A value the walk can name; `Load` is the value a `Memory` place holds.
type Term = Entry | Slot | Constant | Literal | Result | Load


@dataclass(frozen=True)
class Memory:
    """The place `base + index * scale + offset`."""

    base: Term
    offset: int
    index: Term | None = None
    scale: int = 1


@dataclass(frozen=True)
class Load:
    """What the place `source` holds."""

    source: Memory


# Base of the places in the walked function's own frame.
FRAME = Entry("rbp")


@dataclass(frozen=True)
class Call:
    address: int
    # GOT slot of `call qword ptr [rip + disp]`, or None for any other call.
    slot: int | None
    # None for a call through a register.
    target: int | None
    arguments: dict[str, Term | None]


@dataclass(frozen=True)
class Access:
    """An instruction reading or writing a known place; `value` is what a move stored."""

    memory: Memory
    size: int
    written: bool
    value: Term | None = None


@dataclass(frozen=True)
class Compare:
    """A `cmp` of two known values."""

    left: Term
    right: Term


@dataclass(frozen=True)
class Return:
    rax: Term | None
    rdx: Term | None


@dataclass(frozen=True)
class Truncated:
    """The walk reached its instruction limit with code left to follow."""


type Event = Call | Access | Compare | Return | Truncated


@dataclass(frozen=True)
class KeyedText:
    place_slot: int
    discard_child: int
    text_node: int


@dataclass(frozen=True)
class TextNode:
    set_text_slot: int
    string_pointer: int
    string_length: int


@dataclass(frozen=True)
class KeyedSpan:
    # Bytes of its state the function uses for key 0.
    state_size: int
    # Offset in the DOM of the number of nodes its slab holds.
    slab_length: int


@dataclass(frozen=True)
class Layout:
    set_class_slot: int
    set_text_slot: int
    insert_child_slot: int
    discard_child: int
    text_node: int
    keyed_span: int
    keyed_state_size: int
    slab_length: int
    string_pointer: int
    string_length: int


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

    def is_function(self, vaddr: int) -> bool:
        if not self.is_code(vaddr):
            return False
        offset = self.file_offset(vaddr)
        return self.data[offset : offset + len(PROLOGUE)] == PROLOGUE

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

    def instructions(self, vaddr: int, limit: int) -> Iterator[CsInsn]:
        offset = self.file_offset(vaddr)
        code = self.data[offset : offset + limit * 15]
        for count, insn in enumerate(self.disassembler.disasm(code, vaddr)):
            if count == limit:
                return
            yield insn


def register(insn: CsInsn, reg: int) -> str:
    return FULL_REGISTER.get(insn.reg_name(reg), "")


@dataclass
class State:
    """Register and frame contents along one path as terms, None where unknown.

    A frame slot keeps what the function stored in it across calls."""

    registers: dict[str, Term | None] = field(default_factory=dict)
    # By offset from rbp: the term stored and how many bytes it covers.
    frame: dict[int, tuple[Term | None, int]] = field(default_factory=dict)

    def copy(self) -> Self:
        return replace(self, registers=dict(self.registers), frame=dict(self.frame))

    def register(self, name: str) -> Term | None:
        return self.registers.get(name, Entry(name))

    def memory(self, insn: CsInsn, operand) -> Memory | None:
        """The place a memory operand names, None when a register in it is unknown."""
        base = register(insn, operand.mem.base)
        indexed = operand.mem.index != X86_REG_INVALID
        if base == "rbp":
            return None if indexed else Memory(FRAME, operand.mem.disp)
        if not base or (base_term := self.register(base)) is None:
            return None
        if not indexed:
            return Memory(base_term, operand.mem.disp)
        if (index := self.register(register(insn, operand.mem.index))) is None:
            return None
        return Memory(base_term, operand.mem.disp, index, operand.mem.scale)

    def value(self, insn: CsInsn, operand) -> Term | None:
        """What an operand holds before the instruction runs."""
        if operand.type == X86_OP_REG:
            return self.register(register(insn, operand.reg))
        if operand.type == X86_OP_IMM:
            return Constant(operand.imm)
        if memory := self.memory(insn, operand):
            return self.load(memory, operand.size)
        return None

    def load(self, memory: Memory, size: int) -> Term | None:
        if memory.base != FRAME:
            return Load(memory)
        for offset, (term, covered) in self.frame.items():
            if offset == memory.offset and covered >= size:
                return term
            if offset < memory.offset + size and memory.offset < offset + covered:
                return None
        return Slot(memory.offset)

    def store(self, memory: Memory, size: int, term: Term | None) -> None:
        if memory.base != FRAME:
            return
        for offset, (_, covered) in list(self.frame.items()):
            if offset < memory.offset + size and memory.offset < offset + covered:
                del self.frame[offset]
        self.frame[memory.offset] = (term, size)


def step(image: Image, insn: CsInsn, state: State) -> Iterator[Event]:
    """Applies one instruction to `state` and reports what it calls, accesses or returns."""
    operands = insn.operands
    if insn.mnemonic == "call":
        (operand,) = operands
        slot = target = None
        if operand.type == X86_OP_MEM and operand.mem.base == X86_REG_RIP:
            slot = insn.address + insn.size + operand.mem.disp
            target = image.slot_target(slot)
        elif operand.type == X86_OP_IMM:
            target = operand.imm
        arguments = {name: state.register(name) for name in ARGUMENT_REGISTERS}
        yield Call(insn.address, slot, target, arguments)
        for name in CALLER_SAVED:
            state.registers[name] = None
        for name in ("rax", "rdx"):
            state.registers[name] = Result(insn.address, name)
        return
    if (
        insn.mnemonic == "jmp"
        and operands[0].type == X86_OP_MEM
        and operands[0].mem.base == X86_REG_RIP
    ):
        # A jump through a GOT slot ends the function in a call of what the slot holds.
        slot = insn.address + insn.size + operands[0].mem.disp
        arguments = {name: state.register(name) for name in ARGUMENT_REGISTERS}
        yield Call(insn.address, slot, image.slot_target(slot), arguments)
        return
    if insn.mnemonic == "ret":
        yield Return(state.register("rax"), state.register("rdx"))
        return
    if insn.mnemonic == "lea":
        destination, source = operands
        state.registers[register(insn, destination.reg)] = (
            Literal(insn.address + insn.size + source.mem.disp)
            if source.mem.base == X86_REG_RIP
            else None
        )
        return

    if insn.mnemonic in MOVES and len(operands) == 2:
        destination, source = operands
        value = state.value(insn, source)
        if source.type == X86_OP_MEM and (memory := state.memory(insn, source)):
            yield Access(memory, source.size, written=False)
        if destination.type == X86_OP_REG:
            # A write to the low byte or word leaves the rest of the register.
            state.registers[register(insn, destination.reg)] = (
                value if destination.size >= 4 else None
            )
        elif memory := state.memory(insn, destination):
            state.store(memory, destination.size, value)
            yield Access(memory, destination.size, written=True, value=value)
        return

    if (
        insn.mnemonic == "xor"
        and operands[0].type == operands[1].type == X86_OP_REG
        and operands[0].reg == operands[1].reg
    ):
        state.registers[register(insn, operands[0].reg)] = Constant(0)
        return

    if insn.mnemonic == "cmp":
        left, right = (state.value(insn, operand) for operand in operands)
        if left is not None and right is not None:
            yield Compare(left, right)
    for operand in operands:
        if operand.type == X86_OP_MEM and (memory := state.memory(insn, operand)):
            written = bool(operand.access & CS_AC_WRITE)
            if written:
                state.store(memory, operand.size, None)
            yield Access(memory, operand.size, written)
    for reg in insn.regs_access()[1]:
        if name := register(insn, reg):
            state.registers[name] = None


def walk(image: Image, start: int, limit: int) -> Iterator[Event]:
    """Follows the code from `start` along every path, each instruction once with the
    state of the first path to reach it: the fall-through of a conditional jump first, its
    target once that path has ended. A path ends where it returns, traps, jumps through a
    register or runs into the next function. Ends with `Truncated` when more than `limit`
    instructions are reachable."""
    pending = [(start, State())]
    seen: set[int] = set()
    while pending:
        address, state = pending.pop()
        if not image.is_code(address):
            continue
        for insn in image.instructions(address, limit):
            if insn.address in seen:
                break
            if insn.address != start and image.is_function(insn.address):
                break
            if len(seen) == limit:
                yield Truncated()
                return
            seen.add(insn.address)
            yield from step(image, insn, state)
            if insn.mnemonic in ("ret", "ud2", "int3"):
                break
            if insn.group(CS_GRP_JUMP):
                (operand,) = insn.operands
                unconditional = insn.mnemonic == "jmp"
                if operand.type == X86_OP_IMM:
                    pending.append(
                        (operand.imm, state if unconditional else state.copy())
                    )
                if unconditional or operand.type != X86_OP_IMM:
                    break


def function_events(image: Image, entry: int) -> list[Event]:
    events = list(walk(image, entry, FUNCTION_LIMIT))
    if events and isinstance(events[-1], Truncated):
        raise LocateError(
            f"function at {entry:#x} has more than {FUNCTION_LIMIT} instructions"
        )
    return events


def slot_calls(events: list[Event]) -> list[Call]:
    return [
        event for event in events if isinstance(event, Call) and event.slot is not None
    ]


def class_use(image: Image, site: int, literal: int, name: str) -> Call | None:
    """The call that sets the class whose literal is loaded at `site`; None when the literal
    is used some other way, as the start of a longer class is.

    Tern calls set_class(dom, node, class, enabled) with the class as (pointer, length) in
    rcx/r8 and the flag in r9."""
    for event in walk(image, site, CLASS_WINDOW):
        if isinstance(event, Call):
            given = [event.arguments[name] for name in ("rcx", "r8", "r9")]
            wanted = [Literal(literal), Constant(len(name)), Constant(1)]
            return event if given == wanted else None
    return None


def text_callee(image: Image, site: int, name: str) -> int:
    """The function that gives the element classed at `site` its text: after
    set_class(dom, element, class), the first direct call that takes the same DOM in rsi
    and the element in edx:ecx, as a keyed-text function takes its parent, is to it."""
    events = walk(image, site, TEXT_WINDOW)
    set_class = next(event for event in events if isinstance(event, Call))
    element = [set_class.arguments[name] for name in ("rdi", "rsi", "rdx")]
    if None in element:
        raise LocateError(f"cannot tell which element gets `{name}` at {site:#x}")
    for event in events:
        if (
            isinstance(event, Call)
            and event.slot is None
            and event.target is not None
            and [event.arguments[name] for name in ("rsi", "rdx", "rcx")] == element
        ):
            return event.target
    raise LocateError(
        f"nothing takes the `{name}` element classed at {site:#x} as the parent of its "
        f"text within {TEXT_WINDOW} instructions"
    )


def returns_element(image: Image, call: int, set_class: Call) -> bool:
    """Whether the call at `call` makes the element `set_class` classes: Tern reads the
    element's id and whether it is fresh from the frame right after the call, and classes
    the fresh element before calling anything else."""
    events = walk(image, call, CLASS_WINDOW + MAKER_WINDOW)
    first = next(events, None)
    if not isinstance(first, Call) or first.address != call:
        return False
    read: set[tuple[int, int]] = set()
    for event in events:
        if isinstance(event, Access) and event.memory.base == FRAME:
            read.add((event.memory.offset, event.size))
        elif isinstance(event, Call):
            generation = event.arguments["rsi"]
            return (
                event.address == set_class.address
                and isinstance(generation, Slot)
                and event.arguments["rdx"] == Slot(generation.offset + 4)
                and (generation.offset + 8, 1) in read
            )
    return False


def element_maker(image: Image, site: int, set_class: Call) -> int:
    """The function whose call just before the class load at `site` makes the element
    `set_class` classes."""
    offset = image.file_offset(site)
    makers = []
    for back in range(5, MAKER_WINDOW):
        if image.data[offset - back] != CALL:
            continue
        call = site - back
        (displacement,) = struct.unpack_from("<i", image.data, offset - back + 1)
        target = call + 5 + displacement
        if image.is_function(target) and returns_element(image, call, set_class):
            makers.append(target)
    if len(makers) != 1:
        raise LocateError(
            f"found {len(makers)} calls making the element classed at {site:#x}, want 1"
        )
    return makers[0]


def analyse_keyed_text(image: Image, function: int) -> KeyedText:
    """Reads what `keyed_text(state, dom, parent, key, cursor, text)` at `function` calls:
    text_node(text, dom, node) for the text node of its key, place(dom, parent, node,
    cursor) with the node that returned and its own cursor, and discard_child(dom, parent,
    node, borrowed) with the node and the flag its state held for the key."""
    state, dom, parent, key, cursor = (
        Entry("rdi"),
        Entry("rsi"),
        [Entry("rdx"), Entry("rcx")],
        Entry("r8"),
        Entry("r9"),
    )
    calls = slot_calls(function_events(image, function))
    on_parent = [
        call
        for call in calls
        if [call.arguments[name] for name in ARGUMENT_REGISTERS[:3]] == [dom, *parent]
    ]
    with_dom = {call.address: call for call in calls if call.arguments["rsi"] == dom}

    def made(call: Call) -> Call | None:
        """The call whose result `call` takes as its node."""
        generation = call.arguments["rcx"]
        if (
            isinstance(generation, Result)
            and generation.register == "rax"
            and call.arguments["r8"] == Result(generation.call, "rdx")
        ):
            return with_dom.get(generation.call)
        return None

    def kept(call: Call) -> bool:
        """Whether `call` takes the node and the flag the state holds for the key."""
        generation, index, borrowed = (
            call.arguments[name] for name in ARGUMENT_REGISTERS[3:]
        )
        return (
            isinstance(generation, Load)
            and generation.source.base == state
            and generation.source.index == key
            and index
            == Load(replace(generation.source, offset=generation.source.offset + 4))
            and isinstance(borrowed, Load)
            and borrowed.source.base == state
            and borrowed.source.index == key
        )

    places = {
        call.slot for call in on_parent if made(call) and call.arguments["r9"] == cursor
    }
    text_nodes = {maker.target for call in on_parent if (maker := made(call))}
    discards = {call.target for call in on_parent if kept(call)}
    if len(places) != 1 or len(text_nodes) != 1 or len(discards) != 1:
        raise LocateError(
            f"keyed-text function at {function:#x} places its node at its cursor through "
            f"{len(places)} GOT slots, gets it from {len(text_nodes)} functions and "
            f"discards the node it held through {len(discards)}, want 1 each"
        )
    (place_slot,) = places
    (text_node,) = text_nodes
    (discard_child,) = discards
    if (
        place_slot is None
        or text_node is None
        or discard_child is None
        or not image.is_code(text_node)
        or not image.is_code(discard_child)
    ):
        raise LocateError(
            f"keyed-text function at {function:#x} calls through a GOT slot that "
            f"does not hold a function"
        )
    return KeyedText(place_slot, discard_child, text_node)


def analyse_place(image: Image, slot: int) -> int:
    """Reads what `place(dom, parent, node, cursor)` in the GOT slot `slot` does: it puts
    the node under its parent with insert_child(dom, parent, node, before) unless the node
    stands at the cursor already, and advances the cursor. Returns the GOT slot it calls
    insert_child through."""
    function = image.slot_target(slot)
    if function is None or not image.is_code(function):
        raise LocateError(f"GOT slot {slot:#x} does not hold a function")
    insert_child_slot = forwarding_slot(image, function)
    if not any(
        isinstance(event, Access)
        and event.written
        and event.memory == Memory(Entry("r9"), 0)
        and event.size == 8
        for event in function_events(image, function)
    ):
        raise LocateError(
            f"place function at {function:#x} does not advance its cursor"
        )
    target = image.slot_target(insert_child_slot)
    if target is None or not image.is_code(target):
        raise LocateError(f"GOT slot {insert_child_slot:#x} does not hold a function")
    return insert_child_slot


def forwarding_slot(image: Image, function: int) -> int:
    """GOT slot through which `function` calls with the five arguments it was given."""
    given = [Entry(name) for name in ARGUMENT_REGISTERS[:5]]
    slots = {
        call.slot
        for call in slot_calls(function_events(image, function))
        if call.slot is not None
        and [call.arguments[name] for name in ARGUMENT_REGISTERS[:5]] == given
    }
    if len(slots) != 1:
        raise LocateError(
            f"function at {function:#x} passes its arguments on through {len(slots)} GOT "
            f"slots, want 1"
        )
    (slot,) = slots
    return slot


def analyse_text_node(image: Image, function: int) -> TextNode:
    """Reads what `text_node(text, dom, node)` at `function` does: set_text(dom, node,
    text.ptr, text.len), with the node it is given, which it also returns. It calls
    set_text through its GOT slot, or a function that passes those arguments on through
    the slot unless something else takes the text.

    The text is a Rust `String`, three words the hook fills in itself."""
    text, dom, node = Entry("rdi"), Entry("rsi"), [Entry("rdx"), Entry("rcx")]
    events = function_events(image, function)
    setters = [
        (call, call.target)
        for call in events
        if isinstance(call, Call)
        and call.target is not None
        and [call.arguments[name] for name in ARGUMENT_REGISTERS[:3]] == [dom, *node]
        and all(
            isinstance(part := call.arguments[name], Load)
            and part.source.base == text
            and part.source.index is None
            for name in ("rcx", "r8")
        )
    ]
    if len(setters) != 1:
        raise LocateError(
            f"text-node function at {function:#x} sets its text through {len(setters)} "
            f"calls, want 1"
        )
    ((set_text, callee),) = setters
    pointer, length = (
        part.source.offset
        for name in ("rcx", "r8")
        if isinstance(part := set_text.arguments[name], Load)
    )
    fields = {
        event.memory.offset
        for event in events
        if isinstance(event, Access) and event.memory.base == text
    }
    if fields != {0, 8, 16} or pointer == length:
        raise LocateError(
            f"text-node function at {function:#x} reads its text at "
            f"{sorted(fields)}, want the three words of a String"
        )
    returns = [event for event in events if isinstance(event, Return)]
    if not returns or any([event.rax, event.rdx] != node for event in returns):
        raise LocateError(
            f"text-node function at {function:#x} does not return the node it is given"
        )
    slot = set_text.slot
    if slot is None:
        slot = forwarding_slot(image, callee)
    target = image.slot_target(slot)
    if target is None or not image.is_code(target):
        raise LocateError(f"GOT slot {slot:#x} does not hold a function")
    return TextNode(slot, pointer, length)


def calls_slot(image: Image, function: int, slot: int, hops: int) -> bool:
    """Whether `function` calls through `slot`, itself or in a function it calls directly
    at most `hops` calls on."""
    return any(
        isinstance(event, Call)
        and (
            event.slot == slot
            or (
                hops > 0
                and event.slot is None
                and event.target is not None
                and calls_slot(image, event.target, slot, hops - 1)
            )
        )
        for event in walk(image, function, FUNCTION_LIMIT)
    )


def check_text_path(
    image: Image, function: int, name: str, place_slots: set[int], set_text_slot: int
) -> None:
    """Checks that the keyed-text function a message class uses sets its text through the
    set-text slot, itself or in a function it hands the DOM or one that function calls, and
    places the text node in its parent through one of `place_slots`, the insert-child slot
    or the place slot that leads to it: the two calls the hook stands in front of."""
    dom, parent = Entry("rsi"), [Entry("rdx"), Entry("rcx")]
    calls = [
        event for event in function_events(image, function) if isinstance(event, Call)
    ]
    if not any(
        call.slot in place_slots
        and [call.arguments[name] for name in ARGUMENT_REGISTERS[:3]] == [dom, *parent]
        for call in calls
    ):
        raise LocateError(
            f"the text of `{name}` (function at {function:#x}) is not placed through "
            f"the insert-child slot"
        )
    if not any(
        (call.slot == set_text_slot and call.arguments["rdi"] == dom)
        or (
            dom in (call.arguments["rdi"], call.arguments["rsi"])
            and call.target is not None
            and calls_slot(image, call.target, set_text_slot, hops=1)
        )
        for call in calls
    ):
        raise LocateError(
            f"the text of `{name}` (function at {function:#x}) is not set through the "
            f"set-text slot"
        )


def analyse_keyed_span(image: Image, function: int, place_slot: int) -> KeyedSpan:
    """Reads what `keyed_span(made, state, dom, parent, key, cursor)` at `function` does.

    It must place a node under its parent at its cursor with place, report that node's id
    in the first two words of `made` and whether it is fresh in the byte after, and reach
    into its state only by key. Before it looks a node up it compares the node's index with
    the length of the DOM's slab, which gives that field's offset."""
    made, state, dom, parent, key, cursor = (
        Entry("rdi"),
        Entry("rsi"),
        Entry("rdx"),
        [Entry("rcx"), Entry("r8")],
        Entry("r9"),
        Slot(0x10),
    )
    events = function_events(image, function)
    inserts = [
        call
        for call in slot_calls(events)
        if call.slot == place_slot
        and [call.arguments[name] for name in ARGUMENT_REGISTERS[:3]] == [dom, *parent]
    ]
    if len(inserts) != 1:
        raise LocateError(
            f"keyed-span function at {function:#x} places a node under its parent "
            f"{len(inserts)} times, want 1"
        )
    node = [inserts[0].arguments[name] for name in ("rcx", "r8")]
    accesses = [event for event in events if isinstance(event, Access)]
    reported = {
        (event.memory.offset, event.size): event.value
        for event in accesses
        if event.memory.base == made and event.written
    }
    if (
        None in node
        or [reported.get((0, 4)), reported.get((4, 4))] != node
        or reported.keys() != {(0, 4), (4, 4), (8, 1)}
        or any(event.memory.base == made and not event.written for event in accesses)
    ):
        raise LocateError(
            f"keyed-span function at {function:#x} does not report the node it places "
            f"as (generation, index, fresh)"
        )
    if inserts[0].arguments["r9"] != cursor:
        raise LocateError(
            f"keyed-span function at {function:#x} does not place its node at its cursor"
        )
    used = [event for event in accesses if event.memory.base == state]
    if not used or any(event.memory.index not in (None, key) for event in used):
        raise LocateError(
            f"keyed-span function at {function:#x} does not keep its state by key"
        )
    indices = (node[1], parent[1])
    lengths = {
        length.source.offset
        for event in events
        if isinstance(event, Compare)
        for length, index in (
            (event.left, event.right),
            (event.right, event.left),
        )
        if index in indices
        and isinstance(length, Load)
        and length.source.base == dom
        and length.source.index is None
    }
    if len(lengths) != 1:
        raise LocateError(
            f"keyed-span function at {function:#x} checks node indices against "
            f"{len(lengths)} DOM fields, want 1"
        )
    (slab_length,) = lengths
    return KeyedSpan(
        state_size=max(event.memory.offset + event.size for event in used),
        slab_length=slab_length,
    )


def locate(image: Image) -> Layout:
    literals = {name: image.find_literals(name.encode()) for name in MESSAGE_CLASSES}
    sites = image.rip_leas(
        {address for addresses in literals.values() for address in addresses}
    )
    uses = {
        name: [
            (site, call)
            for address in addresses
            for site in sites.get(address, [])
            if (call := class_use(image, site, address, name))
        ]
        for name, addresses in literals.items()
    }
    for name, found in uses.items():
        if not found:
            raise LocateError(f"no Git block element gets class `{name}` any more")
    slots = {call.slot for found in uses.values() for _, call in found}
    set_class_slot = next(iter(slots)) if len(slots) == 1 else None
    if set_class_slot is None:
        raise LocateError(
            f"Git block classes are set through {len(slots)} functions, want 1 GOT slot"
        )
    set_class = image.slot_target(set_class_slot)
    if set_class is None or not image.is_code(set_class):
        raise LocateError(f"GOT slot {set_class_slot:#x} does not hold a function")

    keyed_texts = {
        name: {text_callee(image, site, name) for site, _ in found}
        for name, found in uses.items()
    }
    if len(keyed_texts[SPAN_CLASS]) != 1:
        raise LocateError(
            f"`{SPAN_CLASS}` elements get their text from "
            f"{len(keyed_texts[SPAN_CLASS])} functions, want 1"
        )
    (keyed_text,) = keyed_texts[SPAN_CLASS]
    text = analyse_keyed_text(image, keyed_text)
    insert_child_slot = analyse_place(image, text.place_slot)
    node = analyse_text_node(image, text.text_node)
    for name, functions in keyed_texts.items():
        for function in sorted(functions):
            check_text_path(
                image,
                function,
                name,
                {text.place_slot, insert_child_slot},
                node.set_text_slot,
            )

    keyed_spans = {element_maker(image, site, call) for site, call in uses[SPAN_CLASS]}
    if len(keyed_spans) != 1:
        raise LocateError(
            f"`{SPAN_CLASS}` elements are made by {len(keyed_spans)} functions, want 1"
        )
    (keyed_span,) = keyed_spans
    span = analyse_keyed_span(image, keyed_span, text.place_slot)
    return Layout(
        set_class_slot=set_class_slot,
        set_text_slot=node.set_text_slot,
        insert_child_slot=insert_child_slot,
        discard_child=text.discard_child,
        text_node=text.text_node,
        keyed_span=keyed_span,
        keyed_state_size=span.state_size,
        slab_length=span.slab_length,
        string_pointer=node.string_pointer,
        string_length=node.string_length,
    )


def header(image: Image, layout: Layout) -> str:
    constants = (
        (
            "set_class_slot",
            layout.set_class_slot,
            "GOT slot Tern calls `set_class` through.",
        ),
        ("set_class", image.slot_target(layout.set_class_slot), "`set_class` itself."),
        (
            "set_text_slot",
            layout.set_text_slot,
            "GOT slot Tern calls `set_text` through.",
        ),
        ("set_text", image.slot_target(layout.set_text_slot), "`set_text` itself."),
        (
            "insert_child_slot",
            layout.insert_child_slot,
            "GOT slot Tern calls `insert_child` through.",
        ),
        (
            "insert_child",
            image.slot_target(layout.insert_child_slot),
            "`insert_child` itself.",
        ),
        (
            "discard_child",
            layout.discard_child,
            "Removes the child a keyed slot held before.",
        ),
        (
            "text_node",
            layout.text_node,
            "Sets a `String` on a text node, making the node when given none.",
        ),
        (
            "keyed_span",
            layout.keyed_span,
            "Makes the span of a keyed slot under a parent.",
        ),
        (
            "keyed_state_size",
            layout.keyed_state_size,
            "Bytes of keyed state `keyed_span` uses for key 0.",
        ),
        (
            "slab_length",
            layout.slab_length,
            "Offset in a DOM of the number of nodes its slab holds.",
        ),
        (
            "string_pointer",
            layout.string_pointer,
            "Offset of the text pointer in a `String`.",
        ),
        (
            "string_length",
            layout.string_length,
            "Offset of the text length in a `String`.",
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
