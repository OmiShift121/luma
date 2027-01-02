#!/usr/bin/env python3
"""`if (x % 2 == 0) { r = y op (x / c); } else { r = y op (x % c); }` is compiled without a branch.

Compare it with the same division by a variable, for values and constants at every boundary.

Usage: if_divide.py COMPILER
"""
import subprocess
import sys
import tempfile
from pathlib import Path

CONSTANTS = sorted({2, 3, 5, 6, 7, 9, 10, 11, 12, 13, 25, 100, 125, 625, 641, 1000, 2147483647, 2147483648, 4294967297,
                    (1 << 62) - 1, (1 << 62) + 1, (1 << 63) - 1, (1 << 63) - 2, *(1 << k for k in range(1, 63, 3)), 1 << 62})
OPS = ("^", "+%", "-%", "&", "|")


def source():
    out = ["function slow(x: i64, y: i64, c: i64, k: i64): i64 {",
           "    const d = x / c; const m = x % c; const v = x % 2 == 0 ? d : m;".replace("x % 2 == 0 ? d : m", "pick(x, d, m)")]
    out += [f"    if (k == {i}) {{ return y {op} v; }}" for i, op in enumerate(OPS)]
    out += ["    return v;", "}", "function pick(x: i64, a: i64, b: i64): i64 { if (x % 2 == 0) { return a; } return b; }"]
    calls = []
    for n, c in enumerate(CONSTANTS):
        k = n % (len(OPS) + 1)
        a, b = (f"y {OPS[k]} (x / {c})", f"y {OPS[k]} (x % {c})") if k < len(OPS) else (f"x / {c}", f"x % {c}")
        out.append(f"""function check{n}(xs: i64[]): i64 {{
    let bad: i64 = 0; let y: i64 = 1234567890123;
    for (const x of xs) {{
        let r: i64 = 0;
        if (x % 2 == 0) {{ r = {a}; }} else {{ r = {b}; }}
        if (r != slow(x, y, {c}, {k})) {{ bad += 1; println("wrong: " + x.toString() + " with {c}"); }}
        y = y *% 6364136223846793005 +% r;
    }}
    return bad;
}}""")
        calls.append(f"    for (const v of 0..40) {{ xs[9 + v] = ({c} - 20 +% v) *% ((v % 7) - 3); }}\n    bad += check{n}(xs);")
    out.append("""function main(): i64 {
    let xs: i64[100] = [0; 100];
    xs[1] = 1; xs[2] = -1; xs[3] = -2; xs[4] = 9223372036854775807; xs[5] = -9223372036854775807 - 1;
    xs[6] = -9223372036854775807; xs[7] = 9223372036854775806; xs[8] = 2;
    let s: i64 = 88172645463325252;
    for (const i of 49..100) { s = s ^ (s << 13); s = s ^ ((s >> 7) & 144115188075855871); s = s ^ (s << 17); xs[i] = s; }
    let bad: i64 = 0;""")
    out += calls
    out.append("    println(bad);\n    return 0;\n}")
    return "\n".join(out)


def main():
    luma = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as tmp:
        src, exe = Path(tmp, "t.lm"), Path(tmp, "t")
        src.write_text(source())
        for flags in ([], ["--release"]):
            p = subprocess.run([luma, "build", str(src), "-o", str(exe), *flags], capture_output=True, text=True, timeout=60)
            if p.returncode:
                print((p.stdout + p.stderr)[:1500])
                return 1
            p = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
            if p.stdout != "0\n" or p.returncode:
                print(f"{flags}: exit {p.returncode}\n{p.stdout[:800]}{p.stderr[:300]}")
                return 1
    print(f"if_divide: PASS ({2 * 100 * len(CONSTANTS)} results)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
