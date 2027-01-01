#!/usr/bin/env python3
"""Strings made in a loop are reused, and strings that leave the loop stay intact.

Loops inside `try`, loops in functions that return a Result, and String.repeat kept every string
until the program ended: reading a 60 KB file 20,000 times took 1.2 GB on ARM64.

Usage: loop_memory.py COMPILER
"""
import os
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

HEAD = 'import * as fs from "fs";\nimport * as encoding from "encoding";\n'
LOOP = "for (let i: i64 = 0; i < 4000; i += 1) {"
READ = 'const s = fs.readFile("large")?; t += s.len() as i64;'
TEXT = 'const s = pad + i.toString(); const u = s.repeat(8); t += u.len() as i64;'
PAD = 'const pad = "0123456789abcdef".repeat(256); let t: i64 = 0;'
CALL = 'function main() { try { println(f()?); } catch (e) { println("error"); } }'
TEXTS = 8 * (4000 * 4096 + 10 * 1 + 90 * 2 + 900 * 3 + 3000 * 4)
FLAT = {
    "read in a Result function": (f"function f(): Result<i64, i64> {{ {PAD} {LOOP} {READ} }} return ok(t); }} {CALL}", 4000 * 61440),
    "read in try": (f'function main() {{ {PAD} try {{ {LOOP} {READ} }} println(t); }} catch (e) {{ println("error"); }} }}', 4000 * 61440),
    "text in a Result function": (f"function f(): Result<i64, i64> {{ {PAD} {LOOP} {TEXT} }} return ok(t); }} {CALL}", TEXTS),
    "text in try": (f'function g(n: i64): Result<i64, i64> {{ if (n < 0) {{ return err(1); }} return ok(n); }} function main() {{ {PAD} try {{ {LOOP} {TEXT} t += g(0)?; }} println(t); }} catch (e) {{ println("error"); }} }}', TEXTS),
    "text in main": (f"function main() {{ {PAD} {LOOP} {TEXT} }} println(t); }}", TEXTS),
}

# Each round makes 10 MB of text and looks at all of it again.
def rounds(keep, after):
    return f"""function main() {{ {PAD} let bad: i64 = 0; let keep: str = "first";
        for (let r: i64 = 0; r < 60; r += 1) {{
            let all = Vec<str>.new(); const mark = "round " + r.toString();
            for (let i: i64 = 0; i < 1200; i += 1) {{ all.push(pad + (r * 10000 + i).toString()); }}
            const big = pad.repeat(300) + mark;
            for (let i: i64 = 0; i < 1200; i += 1) {{ if (all[i] != pad + (r * 10000 + i).toString()) {{ bad += 1; }} t += all[i].len() as i64; }}
            if (!big.endsWith(mark)) {{ bad += 1; }} {keep}
        }} println(t * 10 + bad); if (keep != "{after}") {{ println(keep); }} }}""".replace("\n", " ")


ALL = 10 * sum(4096 + len(str(r * 10000 + i)) for r in range(60) for i in range(1200))
FLAT["many blocks in a round"] = (rounds("", "first"), ALL)
# x86-64 gives the memory of such a loop back only when the program ends.
if platform.machine() in ("arm64", "aarch64"):
    FLAT["many blocks and a string that stays"] = (rounds("keep = keep.slice(0, 5) + mark;", "firstround 59"), ALL)
KEEP = '''
function fail(i: i64, at: i64): Result<i64, str> { if (i == at) { return err("stop at " + i.toString()); } return ok(i); }
function number(i: i64, at: i64): Result<i64, i64> { if (i == at) { return err(i); } return ok(i); }
function churn(): i64 { let t: i64 = 0; for (const i of 0..300) { const s = "noise".repeat(40) + i.toString(); t += s.len() as i64; } return t; }
function last(at: i64): i64 {
    let kept: str = "none";
    try {
        for (const i of 0..100) { kept = "item " + i.toString(); const x = "x".repeat(9) + kept; number(i, at)?; if (x.len() == 0) { return 0; } }
    } catch (e) { churn(); println("caught " + e.toString() + " " + kept); return kept.len() as i64; }
    churn(); println("end " + kept); return kept.len() as i64;
}
function nested(at: i64): str {
    let out: str = "";
    for (const r of 0..3) {
        try {
            for (const i of 0..20) { const a = "a".repeat(i % 5) + r.toString(); for (const k of 0..3) { const b = a + k.toString(); out = b + ":" + i.toString(); number(i, at + r)?; } }
        } catch (e) { const m = "[" + out + "]"; churn(); out = m; println(m); }
    }
    return out;
}
function text(at: i64): Result<i64, str> { let t: i64 = 0; for (const i of 0..50) { const s = "v".repeat(20) + i.toString(); t += s.len() as i64 + fail(i, at)?; } return ok(t); }
function early(at: i64): Result<str, i64> { for (const i of 0..50) { const s = "early ".repeat(2) + i.toString(); if (i == at) { return ok(s); } number(i, 40)?; } return ok("never"); }
function main() {
    println(last(7)); println(last(-1)); println(nested(4)); println(nested(50));
    try { println(text(-1)?); println(text(9)?); } catch (e) { churn(); println(e); }
    try { const a = early(3)?; churn(); println(a); println(early(45)?); } catch (e) { println(e); }
    let all = Vec<str>.new();
    try { for (const i of 0..60) { all.push("n".repeat(i % 4) + i.toString()); number(i, 55)?; } } catch (e) { churn(); println(e); }
    churn(); let sum: i64 = 0; for (const i of 0..all.len() as i64) { if (all[i] != "n".repeat(i % 4) + i.toString()) { println("lost " + i.toString()); } sum += all[i].len() as i64; }
    println(sum);
    let e64: str = ""; for (const i of 0..30) { const s = "q".repeat(i % 7); e64 = encoding.base64Encode(s); } churn(); println(e64);
}
'''
WANT = ["caught 7 item 7", "6", "end item 99", "7", *(f"[{'a' * ((4 + r) % 5)}{r}0:{4 + r}]" for r in range(3)),
        "[a20:6]", "aaaa22:19", str(50 * 20 + 90 + 49 * 25), "stop at 9", "early early 3", "40", "55",
        str(sum(i % 4 + len(str(i)) for i in range(56))), "cQ=="]


def build(luma, tmp, name, text, flags):
    Path(tmp, "t.lm").write_text(HEAD + text)
    p = subprocess.run([luma, "build", "t.lm", "-o", "t", *flags], cwd=tmp, capture_output=True, text=True, timeout=60)
    assert p.returncode == 0, f"{name} {flags}: {p.stdout[:400]}{p.stderr[:800]}"


def main():
    luma, bad, most = str(Path(sys.argv[1]).resolve()), 0, 0
    with tempfile.TemporaryDirectory() as tmp:
        Path(tmp, "large").write_text("a" * 61440)
        for flags in ([], ["--release"], ["--release", "--single-core"]):
            for name, (text, want) in FLAT.items():
                build(luma, tmp, name, text, flags)
                p = subprocess.Popen(["./t"], cwd=tmp, stdout=subprocess.PIPE, text=True)
                out = p.stdout.read()
                _, status, usage = os.wait4(p.pid, 0)
                p.returncode = status
                kb = usage.ru_maxrss // (1024 if sys.platform == "darwin" else 1)
                most = max(most, kb)
                if status or out != f"{want}\n" or kb > 40000:
                    bad += 1
                    print(f"{name} {flags}: status {status}, {kb} KB, {out.strip()} instead of {want}")
            build(luma, tmp, "kept strings", KEEP, flags)
            p = subprocess.run(["./t"], cwd=tmp, capture_output=True, text=True, timeout=60)
            if p.returncode or p.stdout.split("\n")[:-1] != WANT:
                bad += 1
                print(f"kept strings {flags}: exit {p.returncode} {p.stderr[:200]}")
                for a, b in zip(p.stdout.split("\n"), WANT + [""]):
                    print("  ", "ok " if a == b else "BAD", repr(a), repr(b))
    print(f"loop_memory: {'FAIL' if bad else 'PASS'} (at most {most} KB)")
    return bool(bad)


if __name__ == "__main__":
    raise SystemExit(main())
