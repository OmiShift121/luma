"""Audit the small, acyclic x86-64 function in component.lm with GNU binutils."""

from pathlib import Path
import os
import re
import subprocess
import sys


LIMIT = 256
SAVED = {"rbx", "rbp", "r12", "r13", "r14", "r15"}
GPR = r"(?:[re](?:[abcd]x|[sd]i|bp)|r(?:[89]|1[0-5])d?)"
BRANCH = r"j(?:mp|e|ne|o|no|le|ge|l|g|s|ns|a|ae|b|be)"
# Older compilers materialize boolean comparisons in AL before branching.
BOOL_MOVES = {(op, "al") for op in ("sete", "setne", "setl", "setle", "setg", "setge")}
BOOL_MOVES.add(("movzx", "rax,al"))


def inspect(*args):
    return subprocess.check_output(args, text=True, env=dict(os.environ, LC_ALL="C"))


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check_elf(obj):
    header = inspect("readelf", "-h", obj)
    require("ELF64" in header and "REL (Relocatable file)" in header and
            "X86-64" in header and "little endian" in header, "need an x86-64 ELF object")
    sections = {}
    for line in inspect("readelf", "-SW", obj).splitlines():
        if re.match(r"\s*\[\s*[1-9]\d*\]", line):
            number, entry = line.split("]", 1)
            row = entry.split()
            flags = row[6] if len(row) == 10 else ""
            sections[row[0]] = (flags, int(row[-1]), number.split("[")[1].strip())
    executable = [name for name, (flags, _, _) in sections.items() if "X" in flags]
    require(executable == [".text"] and sections[".text"][0] == "AX",
            "expected .text as the only executable section")
    require(sections[".text"][1] >= 16, ".text needs 16-byte alignment")
    require(".note.GNU-stack" in sections, "missing .note.GNU-stack")

    symbols = inspect("readelf", "-Ws", obj)
    public = []
    for line in symbols.splitlines():
        row = line.split()
        if len(row) == 8 and row[0][:-1].isdigit() and row[4] != "LOCAL":
            public.append((row[7], row[3], row[4], row[6], int(row[1], 16)))
    require(sorted(public) == [("accountBytes", "FUNC", "GLOBAL", sections[".text"][2], 0),
                              ("recordTotal", "NOTYPE", "GLOBAL", "UND", 0)],
            f"unexpected global symbols or entry offset\n{symbols}")

    relocs = {}
    for line in inspect("readelf", "-Wr", obj).splitlines():
        if line.startswith("Relocation section"):
            require("'.rela.text'" in line, f"unexpected relocation section {line}")
        elif re.match(r"\s*[0-9a-f]+\s", line):
            fields = line.split()
            offset = int(fields[0], 16)
            require(offset not in relocs and len(fields) == 7 and fields[-2:] == ["-", "4"],
                    f"unexpected relocation {line}")
            relocs[offset] = (fields[2], fields[4])
    return relocs


def disassemble(obj, relocs):
    asm = inspect("objdump", "-dz", "--no-show-raw-insn", "-M", "intel", "-j", ".text", obj)
    code = {}
    for line in asm.splitlines():
        match = re.match(r"\s*([0-9a-f]+):\s+(\S+)\s*(.*)", line)
        if match:
            pc, op, args = match.groups()
            code[int(pc, 16)] = (op, args.split("#")[0].split("<")[0].strip())
    require(0 in code, "missing accountBytes entry")
    following = dict(zip(code, list(code)[1:]))
    callbacks = set()
    for pc, (op, args) in code.items():
        where = f"accountBytes+0x{pc:x}"
        if op == "call":
            target = relocs.pop(pc + 1, None)
            require(re.fullmatch("[0-9a-f]+", args), f"{where} indirect call")
            if target is None:
                require(code.get(int(args, 16)) == ("ud2", ""), f"{where} unexpected local call")
            else:
                require(target in {("R_X86_64_PLT32", "recordTotal"),
                                   ("R_X86_64_PC32", "recordTotal")} and
                        following.get(pc) == pc + 5, f"{where} invalid callback relocation")
                callbacks.add(pc)
        elif op == "lea":
            require(re.fullmatch(GPR + r",\[rip\+0x0\]", args) and
                    relocs.pop(pc + 3, None) == ("R_X86_64_PC32", ".rodata"),
                    f"{where} unsupported address calculation")
        elif (op, args) in BOOL_MOVES:
            continue
        elif op not in {"mov", "movabs", "add", "sub", "xor", "test", "cmp", "push",
                        "pop", "nop", "ret", "ud2"} and not re.fullmatch(BRANCH, op):
            raise SystemExit(f"{where} unsupported instruction {op}")
    require(not relocs, f"unexpected relocation sites {relocs}")
    require(len(callbacks) == 1, "expected one direct recordTotal call site")
    return code, following, callbacks.pop()


def transfer(stack, op, args, where):
    """One slot per eight bytes. Named slots are pushes, None is scratch space."""
    if op in {"push", "pop"}:
        require(re.fullmatch(GPR, args) and args.startswith("r") and not args.endswith("d"),
                f"{where} unsupported {op} operand")
        if op == "push":
            return stack + (args,)
        require(stack and stack[-1] == args, f"{where} mismatched pop {args}")
        return stack[:-1]
    if op in {"sub", "add"} and args.startswith("rsp,"):
        require(re.fullmatch("rsp,0x[0-9a-f]+", args), f"{where} dynamic stack adjustment")
        size = int(args.split(",")[1], 16)
        require(0 < size <= LIMIT and size % 8 == 0, f"{where} unsupported frame size")
        n = size // 8
        if op == "sub":
            return stack + (None,) * n
        require(stack[-n:] == (None,) * n, f"{where} invalid stack release")
        return stack[:-n]

    dst = args.split(",")[0]
    if op not in {"cmp", "test"}:
        reg = re.sub("^e", "r", dst).removesuffix("d")
        require(reg not in SAVED or reg in stack, f"{where} unsaved write to {reg}")
    if op == "lea":  # Already restricted to a PC-relative read-only data address.
        return stack
    for operand in args.split(","):
        require("[rsp-" not in operand, f"{where} red-zone access")
        if operand == "QWORD PTR [rax]" and op == "mov" and operand != dst:
            continue  # Borrowed counters in this specific example.
        local = re.fullmatch(r"QWORD PTR \[rsp(?:\+0x([\da-f]+))?\]", operand)
        if local:
            off = int(local[1] or "0", 16)
            require(off % 8 == 0 and off < len(stack) * 8 and stack[-1 - off // 8] is None,
                    f"{where} access outside local stack slots")
        else:
            require(re.fullmatch(GPR + "|0x[0-9a-f]+", operand),
                    f"{where} unsupported register or memory operand {operand}")
    return stack


def check(obj):
    code, following, callback = disassemble(obj, check_elf(obj))
    pending = [(0, ())]
    seen = set()
    peak = 0
    returned = called = False
    while pending:
        pc, stack = pending.pop()
        if (pc, stack) in seen:
            continue
        seen.add((pc, stack))
        require(pc in code and len(seen) <= 2048, "invalid or overly complex control flow")
        op, args = code[pc]
        where = f"accountBytes+0x{pc:x}"
        if op == "ret":
            require(not args and not stack, f"{where} unbalanced return")
            returned = True
            continue
        if op == "ud2":
            continue
        if op == "call":
            peak = max(peak, 8 * (len(stack) + 1))  # outgoing return address
            require(peak <= LIMIT, f"{where} exceeds {LIMIT} stack bytes")
            if pc != callback:
                continue  # Local call straight to the non-returning UD2 trap.
            # Include accountBytes' incoming return address. Preserve the
            # caller's pre-call RSP modulo 16 at the callback.
            require(len(stack) % 2 == 1, f"{where} callback stack alignment")
            called = True
        elif op.startswith("j"):
            require(re.fullmatch("[0-9a-f]+", args) and int(args, 16) > pc,
                    f"{where} unsupported branch {args}")
            pending.append((int(args, 16), stack))
            if op == "jmp":
                continue
        elif op != "nop" and (op, args) not in BOOL_MOVES:
            stack = transfer(stack, op, args, where)
            peak = max(peak, len(stack) * 8)
            require(peak <= LIMIT, f"{where} exceeds {LIMIT} stack bytes")
        require(pc in following, f"{where} falls off the end of .text")
        pending.append((following[pc], stack))
    require(called and returned, "expected a reachable callback and return")
    print(f"accountBytes checked, up to {peak} stack bytes including outgoing return addresses")
    return peak


if __name__ == "__main__":
    require(len(sys.argv) == 2, "usage: check_object.py component.o")
    check(Path(sys.argv[1]))
