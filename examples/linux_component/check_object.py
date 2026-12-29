"""Check the specific freestanding ABI used by the accounting example."""

from pathlib import Path
import os
import re
import subprocess
import sys


def inspect(*args):
    return subprocess.check_output(args, text=True, env=dict(os.environ, LC_ALL="C"))


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check(obj):
    header = inspect("readelf", "-h", obj)
    require("ELF64" in header and "REL (Relocatable file)" in header and
            "X86-64" in header, "need an x86-64 ELF object")
    symbols = inspect("nm", "-g", "--format=posix", obj)
    names = {tuple(line.split()[:2]) for line in symbols.splitlines()}
    require(names == {("accountBytes", "T"), ("recordTotal", "U")}, symbols)
    relocs = inspect("readelf", "-Wr", obj)
    require(set(re.findall(r'R_X86_64_\w+', relocs)) <= {"R_X86_64_PC32", "R_X86_64_PLT32"},
            relocs)
    asm = inspect("objdump", "-d", "-M", "intel", obj)
    require(not re.search(r'\b(syscall|sysenter|[xyz]mm\d+|mm\d+)\b|\[rsp-',
                          asm), "unexpected system call, SIMD register or red-zone access")
    # Conservative upper bound for this straight-line function with no dynamic frame.
    pushes = len(re.findall(r'\bpush\s', asm)) * 8
    frame = sum(int(x, 16) for x in re.findall(r'\bsub\s+rsp,0x([\da-f]+)', asm))
    require(frame + pushes <= 256, "unexpected stack usage in accountBytes")
    print(f"accountBytes checked, up to {frame + pushes} bytes of local stack")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
