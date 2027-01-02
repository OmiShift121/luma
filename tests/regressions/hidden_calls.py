#!/usr/bin/env python3
"""Values in registers have to survive operations that call a helper without looking like a call.

On x86-64 a function with a string join but no visible call kept its variables in registers
that the join overwrites.

Usage: hidden_calls.py COMPILER [--target T] [--runner CMD]
"""
import argparse
import shlex
import subprocess
import tempfile
from pathlib import Path

# name, statements that use s, t: str, a: i64, xs: i64[], f: f64 and set r: i64, and what r becomes
OPS = (
    ("join", 'const j = s + "lit" + t; r = 1;', 1),
    ("join_literals", 'let j: str = "ab" + ("cd" + "ef"); r = 2;', 2),
    ("join_loop", 'for (let i: i64 = 0; i < 3; i += 1) { let j: str = s + t; r += 1; }', 3),
    ("equal", 'if (s == t) { r = 9; } else { r = 4; }', 4),
    ("not_equal", 'if (s != "hello") { r = 9; } else { r = 5; }', 5),
    ("equal_function", 'if (!strEq(s, t)) { r = 6; }', 6),
    ("switch_join", 'switch (a) { case 2: r = 8; case 3: const j = s + t; r = 7; default: r = 9; }', 7),
    ("if_join", 'if (a > 2) { const j = s + t; } r = 8;', 8),
    ("length", 'r = (s.len() as i64) + 4;', 9),
    ("index", 'r = (s[1] as i64) - 91;', 10),
    ("slice", 'const j = s.slice(1, 3); r = 11;', 11),
    ("template", 'const j = `${a}-${s}`; r = 12;', 12),
    ("number_text", 'const j = a.toString(); r = 13;', 13),
    ("upper", 'const j = s.toUpper(); r = 14;', 14),
    ("array", 'let b: i64[40] = [a; 40]; r = b[39] + 12;', 15),
    ("copy", 'let b: i64[40] = [a; 40]; let c: i64[40] = b; r = c[7] + 13;', 16),
    ("sum_each", 'for (const x of xs) { r += x; } r += 11;', 17),
    ("optional", 'const o: i64? = a; if (o != null) { r = o + 15; }', 18),
    ("divide", 'r = a / 3 + a % 2 + 17;', 19),
    ("float", 'r = ((f * 2.0) as i64) + 15;', 20),
    ("struct", 'let p = P { a: a, b: s, c: 5 }; let q = p; r = q.c + 16;', 21),
    ("text_each", 'for (const i of 0..s.len() as i64) { if (s[i] == t[i]) { r += 1; } } r += 21;', 22),
)
N = 9


def source():
    out = ["struct P { a: i64, b: str, c: i64 }"]
    want = []
    for k, (name, code, r) in enumerate(OPS):
        for ty in ("i64", "u8"):
            fn = f"{name}_{ty}"
            first = "a" if ty == "i64" else "(a as u8)"
            lets = "".join(f"    let v{i}: {ty} = {first} + {i + k};\n" for i in range(N))
            total = " + ".join(f"(v{i} as i64) * {i + 1}" for i in range(N))
            out.append(f"function {fn}(s: str, t: str, a: i64, xs: i64[], f: f64): i64 {{\n{lets}    let r: i64 = 0;\n"
                       f"    {code}\n    v3 -= v0;\n    return ({total}) * 100 + r;\n}}")
            v = [3 + i + k for i in range(N)]
            v[3] -= v[0]
            want.append(f"{fn} {sum(x * (i + 1) for i, x in enumerate(v)) * 100 + r}\n")
    calls = "".join(f'    println("{n}_{ty} " + {n}_{ty}("hello", "world", 3, xs, 2.5).toString());\n'
                    for n, _, _ in OPS for ty in ("i64", "u8"))
    # No parameter is text and no call is visible, so this one was compiled as if it made no call.
    out.append("""function quiet(a: i64): i64 {
    let p: u8 = 193;
    let r: i64 = 0;
    if (a < a) { for (const k of 1..=3) { } } else {
        let q: u8 = p;
        for (let i: i64 = 1; i < 3; i += 2) { let s: str = "ab" + ("cd" + "ef"); }
        q -= p;
        r = q as i64;
    }
    return r;
}""")
    calls += '    println("quiet " + quiet(3).toString());\n'
    want.append("quiet 0\n")
    out.append(f"function main() {{\n    let xs: i64[3] = [1, 2, 3];\n{calls}}}\n")
    return "\n".join(out), want


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("compiler")
    ap.add_argument("--target")
    ap.add_argument("--runner", default="")
    a = ap.parse_args()
    luma = str(Path(a.compiler).resolve())
    text, want = source()
    bad = 0
    with tempfile.TemporaryDirectory() as tmp:
        src, exe = Path(tmp, "t.lm"), Path(tmp, "t")
        src.write_text(text)
        for flags in ([], ["--release"], ["--single-core"]):
            cmd = [luma, "build", str(src), "-o", str(exe), *flags, *(["--target", a.target] if a.target else [])]
            p = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
            if p.returncode:
                print((p.stdout + p.stderr)[:1500])
                return 1
            p = subprocess.run([*shlex.split(a.runner), str(exe)], capture_output=True, text=True, timeout=60)
            got = p.stdout.splitlines(True)
            for i, w in enumerate(want):
                g = got[i] if i < len(got) else f"nothing, exit {p.returncode} {p.stderr[:120]}\n"
                if g != w:
                    bad += 1
                    print(f"  {' '.join(flags) or 'debug'}: {w.strip()} expected, got {g.strip()}")
                    if i >= len(got):
                        break
    print(f"hidden_calls: {'PASS' if not bad else 'FAIL'} ({3 * len(want)} results)")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main())
