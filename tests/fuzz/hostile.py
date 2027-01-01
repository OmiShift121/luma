#!/usr/bin/env python3
"""Damaged and absurd source files: the compiler has to answer each with success or an error.

A signal, an exit code above 2, or no answer within --limit seconds is a failure. Nothing that
was compiled is started.

Usage: hostile.py COMPILER [--count N] [--seed N] [--jobs N] [--limit S] [--keep DIR]
"""
import argparse
import os
import random
import re
import subprocess
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TARGETS = ("x86_64 linux-arm64 linux-x86 linux-arm32 riscv64 riscv32 windows-x86_64 windows-arm64 windows-x86 "
           "windows-arm32 macos-x86_64 macos-arm64 freebsd-x86_64 freebsd-arm64 obj linux-kernel-c mbr uefi "
           "uefi-arm64 arm-cortex-m").split()
TOKEN = re.compile(rb'"(?:\\.|[^"\\\n])*"|[A-Za-z_]\w*|\d[\w.]*|\s+|//[^\n]*|[-+*/%&|^<>=!?.:]+|.', re.S)
ODD = (b"9223372036854775807", b"-9223372036854775808", b"18446744073709551616", b"1" * 400, b"0x", b"1e999999",
       b"0.0000000000000000000000000000001", b"\0", b"\xff\xfe", b"\xe2\x80\xae", b"\"", b"'", b"`", b"`${", b"/*",
       b"//", b"\\", b"\r", b"(", b")", b"{", b"}", b"[", b"]", b"<", b">", b"<<", b">>", b"=>", b"?", b"??", b"|>",
       b"..", b"..=", b"@", b"#", b"$", b";", b",", b".", b":", b"!", b"&&", b"||", b"return", b"match", b"switch",
       b"self", b"null", b"extern", b"import", b"export", b"enum", b"struct", b"trait", b"impl", b"unsafe", b"async",
       b"await", b"spawn", b"i64", b"str", b"Vec<", b"Result<", b"i64[]", b"function", b"const", b"let", b"mut",
       b"[0; 99999999999]", b"1 << 64", b"1 / 0", b"main")


def sources():
    files = []
    for d in ("tests", "examples", "benchmarks"):
        files += [p for p in sorted((ROOT / d).rglob("*.lm")) if p.stat().st_size < 60000]
    return [p.read_bytes() for p in files]


def damage(r, pool):
    text = r.choice(pool)
    how = r.randrange(12)
    if how == 0:
        return bytes(r.randrange(256) for _ in range(r.randrange(1, 3000)))
    if how == 1:
        return text[:r.randrange(len(text) + 1)]
    if how == 2:
        return text[r.randrange(len(text) + 1):]
    if how == 3:
        b = bytearray(text)
        for _ in range(r.randrange(1, 30)):
            if b:
                b[r.randrange(len(b))] = r.randrange(256)
        return bytes(b)
    if how == 4:
        other = r.choice(pool)
        return text[:r.randrange(len(text) + 1)] + other[r.randrange(len(other) + 1):]
    if how == 5:
        return b" ".join(r.choice(ODD) for _ in range(r.randrange(1, 2000)))
    t = TOKEN.findall(text)
    if not t:
        return text
    if how == 6:                                # one part many times
        i = r.randrange(len(t))
        part = b"".join(t[i:i + r.randrange(1, 12)])
        return b"".join(t[:i]) + part * r.choice((3, 50, 2000, 50000)) + b"".join(t[i:])
    if how == 7:                                # names replaced by other names
        names = [x for x in t if x[:1].isalpha()] or [b"x"]
        return b"".join(r.choice(names) if x[:1].isalpha() and r.random() < .05 else x for x in t)
    if how == 8:                                # the same declarations twice
        return text + b"\n" + text
    for _ in range(r.choice((1, 1, 2, 5, 40))):
        if not t:
            break
        i = r.randrange(len(t))
        k = r.randrange(5)
        if k == 0:
            del t[i:i + r.randrange(1, 4)]
        elif k == 1:
            t.insert(i, r.choice(ODD))
        elif k == 2:
            t[i] = r.choice(ODD)
        elif k == 3:
            j = r.randrange(len(t))
            t[i], t[j] = t[j], t[i]
        else:
            t.insert(i, t[r.randrange(len(t))])
    return b"".join(t)


def run(job):
    luma, first, count, limit, keep = job
    pool = sources()
    bad = []
    done = dict(accepted=0, refused=0)
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp, "t.lm"), Path(tmp, "t.out")
        for seed in range(first, first + count):
            r = random.Random(seed)
            src.write_bytes(damage(r, pool))
            cmd = r.choice((["check", str(src)], ["fmt", "--stdin"], None, None, None, None))
            if cmd is None:
                cmd = ["build", str(src), "-o", str(out), "--target", r.choice(TARGETS)]
                cmd += r.choice(([], ["--release"], ["--single-core"]))
            try:
                with open(src, "rb") as stdin:
                    p = subprocess.run([luma, *cmd], stdin=stdin, capture_output=True, timeout=limit, cwd=tmp)
                code = p.returncode
            except subprocess.TimeoutExpired:
                code = f"no answer after {limit} s"
            if code in (0, 1, 2):
                done["refused" if code else "accepted"] += 1
                continue
            bad.append(f"seed {seed}: {code}: {' '.join(cmd)}")
            if keep:
                Path(keep).mkdir(parents=True, exist_ok=True)
                Path(keep, f"{seed}.lm").write_bytes(src.read_bytes())
    return done, bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("compiler")
    ap.add_argument("--count", type=int, default=5000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 1))
    ap.add_argument("--limit", type=float, default=10)
    ap.add_argument("--keep")
    a = ap.parse_args()
    luma = str(Path(a.compiler).resolve())
    step = 50
    jobs = [(luma, s, min(step, a.seed + a.count - s), a.limit, a.keep)
            for s in range(a.seed, a.seed + a.count, step)]
    yes = no = 0
    bad = []
    with ProcessPoolExecutor(a.jobs) as pool:
        for done, b in pool.map(run, jobs):
            yes += done["accepted"]
            no += done["refused"]
            bad += b
    for line in bad[:20]:
        print("  " + line)
    print(f"hostile input: {a.count} files, {yes} accepted, {no} refused, {len(bad)} crashed or hung")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main())
