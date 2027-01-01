#!/usr/bin/env python3
"""tools/x64_to_arm64.py, which translates the compiler for ARM64 computers.

A macro followed by other statements on its line took them in as part of its last argument.
Compilers built for ARM64 then left out an instruction of riscv32 programs.

Usage: translator.py [COMPILER]         (the compiler is not used)
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = """.intel_syntax noprefix
.text
.macro SET2 first, second
    mov edi, \\first
    mov esi, \\second
    call both
.endm
.macro TEXT text
    .ascii "\\text"
.endm
.global one
one:
    SET2 11, 22; jmp end
    mov edx, 33; SET2 44, 55; mov edx, 66
end: ret
both: ret
    TEXT "quoted"
"""
WANT = ["11", "22", "both", "end", "33", "44", "55", "both", "66", '.ascii "quoted"']


def main():
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp, "t.s"), Path(tmp, "t.arm64.s")
        src.write_text(SOURCE)
        p = subprocess.run([sys.executable, str(ROOT / "tools/x64_to_arm64.py"), str(src), "-o", str(out), "--root", tmp],
                           capture_output=True, text=True)
        text = out.read_text() if out.exists() else ""
    at = 0
    for word in WANT:
        found = text.find(word, at)
        if p.returncode or found < 0:
            print(f"translator: FAIL: {word} is missing or out of order\n{p.stderr[-500:]}{text}")
            return 1
        at = found + len(word)
    print("translator: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
