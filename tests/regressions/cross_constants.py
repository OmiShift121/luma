#!/usr/bin/env python3
"""A compiler built for ARM64 must write the same x86-64 program as one built for x86-64.

For `state = (state * A + B) & M` repeated a fixed number of times, the compiler works out one
multiplication and one addition. Compilers built for ARM64 worked out `* 1 + 0`, because the tool
that translates them ignored the bit that a shift moves into the carry flag.

Usage: cross_constants.py COMPILER
"""
import subprocess
import sys
import tempfile
from pathlib import Path


def main():
    luma, bad = str(Path(sys.argv[1]).resolve()), 0
    cases = [(a, b, n) for a, b in ((1103515245, 12345), (17, 21), (69069, 1)) for n in (8, 9, 16, 31, 32, 100, 127, 1000003)]
    with tempfile.TemporaryDirectory() as tmp:
        for a, b, n in cases:
            # The first step is a separate instruction; this is the rest.
            m, c = 1, 0
            for _ in range(n - 1):
                m, c = m * a & 0xFFFFFFFF, (c * a + b) & 0xFFFFFFFF
            Path(tmp, "t.lm").write_text(
                f"function f(seed: i64): i64 {{ let s = seed; for (const i of 0..{n}) {{ s = (s * {a} + {b}) & 2147483647; }} return s; }}\n"
                "function main() { println(f(7)); println(f(8)); }\n")
            p = subprocess.run([luma, "build", "t.lm", "-o", "t", "--target", "x86_64"], cwd=tmp, capture_output=True, text=True, timeout=60)
            code = Path(tmp, "t").read_bytes() if p.returncode == 0 else b""
            # imul eax, eax, m; add eax, c
            if b"\x69\xc0" + m.to_bytes(4, "little") + b"\x05" + c.to_bytes(4, "little") not in code:
                bad += 1
                print(f"{n} times x * {a} + {b}: expected * {m} + {c} in the program {p.stderr[:200]}")
    print(f"cross_constants: {'FAIL' if bad else 'PASS'} ({len(cases)} loops)")
    return bool(bad)


if __name__ == "__main__":
    raise SystemExit(main())
