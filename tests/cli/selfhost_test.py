#!/usr/bin/env python3
"""Comprehensive verification & micro-benchmark test suite for Luma's native self-hosted compiler."""
import os
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LUMA = str(ROOT / "build/luma")
SELFHOST = str(ROOT / "build/dist/luma-macos-arm64")


def build_selfhost_macos():
    dist = ROOT / "build/dist"
    dist.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)
        for p in (ROOT / "compiler_selfhost/src").rglob("*.lm"):
            rel = p.relative_to(ROOT / "compiler_selfhost/src")
            dst = tdp / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(p.read_bytes())
        (tdp / "host_target.lm").write_text(
            'import * as fs from "fs";\n'
            'import { runDriverWithArenas } from "./entry/driver.lm";\n'
            'export function hostDefaultTarget(): i64 { return 6; }\n'
            'export function hostTargetName(): str { return "macos-arm64"; }\n'
            'export function hostReadLine(): str { return fs.readLine() ?? ""; }\n'
            'export function hostBytesToStr(buf: u8[], off: i64, len: i64): str {\n'
            '    let sb = StringBuilder.new();\n'
            '    for (let i: i64 = 0; i < len; i = i + 1) { sb.appendByte(buf[off + i]); }\n'
            '    return sb.toString();\n'
            '}\n'
            'export function hostRun() {\n'
            '    let ir = Vec<i64>.zeroed(2621440);\n'
            '    let mem = Vec<u8>.zeroed(4194304);\n'
            '    let out = Vec<u8>.zeroed(4194304);\n'
            '    runDriverWithArenas(ir, mem, out);\n'
            '}\n'
        )
        if Path(SELFHOST).exists():
            Path(SELFHOST).unlink()
        subprocess.run(
            [LUMA, "build", "--release", "--single-core", "--target", "macos-arm64", "main.lm", "-o", SELFHOST],
            cwd=tdp,
            check=True,
        )


def main():
    build_selfhost_macos()
    # 1. --version
    v = subprocess.run([SELFHOST, "--version"], capture_output=True, text=True, check=True)
    assert "0.10.12" in v.stdout and "macos-arm64" in v.stdout and "self-hosted" in v.stdout, v.stdout
    print(f"[PASS] selfhost --version: {v.stdout.strip()}")

    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)

        # 2. Compute program: recursion (fib), nested loops (nest), primes, arithmetic, arrays, structs, bitwise, fs I/O
        prog_ok = r"""
struct Pair {
    a: i64,
    b: i64,
}

function fib(n: i64): i64 {
    if (n < 2) { return n; }
    return fib(n - 1) + fib(n - 2);
}

function nest(seed: i64): i64 {
    let s = seed;
    for (let i: i64 = 0; i < 256; i = i + 1) {
        for (let j: i64 = 0; j < 256; j = j + 1) {
            s = (s * 33 + (i ^ j)) & 16777215;
        }
    }
    return s;
}

function countPrimes(lim: i64): i64 {
    let s: i64 = 0;
    for (let x: i64 = 2; x < lim; x = x + 1) {
        let d: i64 = 2;
        while (d * d <= x) {
            if (x % d == 0) { break; }
            d = d + 1;
        }
        if (d * d > x) { s = s + x; }
    }
    return s;
}

function sumArr(): i64 {
    let arr: i64[16] = [0; 16];
    for (let i: i64 = 0; i < 16; i = i + 1) {
        arr[i] = i * 3 + 1;
    }
    let acc: i64 = 0;
    for (let i: i64 = 0; i < 16; i = i + 1) {
        acc = acc + arr[i];
    }
    return acc;
}

function main() {
    let p = Pair { a: 17, b: 25 };
    println(p.a + p.b);
    println(fib(20));
    println(nest(1));
    println(countPrimes(1000));
    println(sumArr());
}
"""
        prog_bad = prog_ok + "\nfunction broken(): i64 { let x: i64 = \"not_an_int\"; return x; }\n"
        src_ok = tdp / "ok.lm"
        src_bad = tdp / "bad.lm"
        src_ok.write_text(prog_ok)
        src_bad.write_text(prog_bad)

        # 3. Cold check (valid + invalid)
        r_ok = subprocess.run([SELFHOST, "check", str(src_ok)], capture_output=True, text=True)
        assert r_ok.returncode == 0 and "OK:" in r_ok.stdout, (r_ok.returncode, r_ok.stdout, r_ok.stderr)
        r_bad = subprocess.run([SELFHOST, "check", str(src_bad)], capture_output=True, text=True)
        assert r_bad.returncode != 0, "expected error on bad.lm"
        print("[PASS] selfhost check (valid + type-error rejection)")

        # 4. Persistent --batch check mode
        bp = subprocess.Popen([SELFHOST, "check", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        t0 = time.perf_counter()
        N = 20
        for _ in range(N):
            bp.stdin.write(f"{src_bad}\n"); bp.stdin.flush()
            seen_err = False
            while True:
                l = bp.stdout.readline().strip()
                if l == "ERR":
                    seen_err = True
                    break
                assert l != "", "unexpected EOF"
            assert seen_err
            bp.stdin.write(f"{src_ok}\n"); bp.stdin.flush()
            l2 = bp.stdout.readline().strip()
            assert l2 == "OK", l2
        batch_cycle_ms = ((time.perf_counter() - t0) * 1000.0) / N
        bp.stdin.close()
        bp.wait(timeout=5)
        print(f"[PASS] selfhost check --batch ({N} error+fix cycles: {batch_cycle_ms:.3f} ms/cycle!)")

        # 5. Build with selfhost vs full build/luma and compare EXACT outputs!
        sh_bin = tdp / "app_selfhost"
        asm_bin = tdp / "app_asm"
        subprocess.run([SELFHOST, "build", str(src_ok), "-o", str(sh_bin)], check=True, stdout=subprocess.DEVNULL)
        subprocess.run([LUMA, "build", "--release", "--single-core", str(src_ok), "-o", str(asm_bin)], check=True, stdout=subprocess.DEVNULL)
        out_sh = subprocess.check_output([str(sh_bin)], text=True, timeout=5).strip()
        out_asm = subprocess.check_output([str(asm_bin)], text=True, timeout=5).strip()
        assert out_sh == out_asm, f"MISMATCH:\nselfhost:\n{out_sh}\nasm:\n{out_asm}"
        print(f"[PASS] selfhost native ARM64 Mach-O output matches full compiler bit-for-bit!\n  outputs: {out_sh.splitlines()}")

        # 6. Measure cold check & cold build latency of native ARM64 selfhost
        chk_ts, bld_ts = [], []
        for i in range(9):
            t0 = time.perf_counter()
            subprocess.run([SELFHOST, "check", str(src_ok)], check=True, stdout=subprocess.DEVNULL)
            if i >= 2: chk_ts.append((time.perf_counter() - t0) * 1000.0)
            t0 = time.perf_counter()
            subprocess.run([SELFHOST, "build", str(src_ok), "-o", str(sh_bin)], check=True, stdout=subprocess.DEVNULL)
            if i >= 2: bld_ts.append((time.perf_counter() - t0) * 1000.0)
        print(f"[BENCH] selfhost cold check = {statistics.median(chk_ts):.2f} ms, cold build = {statistics.median(bld_ts):.2f} ms, bin = {sh_bin.stat().st_size} bytes")

    # 7. True Stage-1 -> Stage-2 -> Stage-3 bit-identical fixed-point self-hosting bootstrap!
    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)
        for p in (ROOT / "compiler_selfhost/src").rglob("*.lm"):
            rel = p.relative_to(ROOT / "compiler_selfhost/src")
            dst = tdp / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(p.read_bytes())
        (tdp / "host_target.lm").write_text(
            'import * as fs from "fs";\n'
            'import { runDriverWithArenas } from "./entry/driver.lm";\n'
            'export function hostDefaultTarget(): i64 { return 6; }\n'
            'export function hostTargetName(): str { return "macos-arm64"; }\n'
            'export function hostReadLine(): str { return fs.readLine() ?? ""; }\n'
            'export function hostBytesToStr(buf: u8[], off: i64, len: i64): str {\n'
            '    let sb = StringBuilder.new();\n'
            '    for (let i: i64 = 0; i < len; i = i + 1) { sb.appendByte(buf[off + i]); }\n'
            '    return sb.toString();\n'
            '}\n'
            'export function hostRun() {\n'
            '    let ir = Vec<i64>.zeroed(2621440);\n'
            '    let mem = Vec<u8>.zeroed(4194304);\n'
            '    let out = Vec<u8>.zeroed(4194304);\n'
            '    runDriverWithArenas(ir, mem, out);\n'
            '}\n'
        )
        s2 = tdp / "luma_s2"
        s3 = tdp / "luma_s3"
        t0 = time.perf_counter()
        subprocess.run([SELFHOST, "build", "main.lm", "-o", str(s2)], cwd=tdp, check=True, stdout=subprocess.DEVNULL)
        t_s1 = (time.perf_counter() - t0) * 1000.0
        t0 = time.perf_counter()
        subprocess.run([str(s2), "build", "main.lm", "-o", str(s3)], cwd=tdp, check=True, stdout=subprocess.DEVNULL)
        t_s2 = (time.perf_counter() - t0) * 1000.0
        b2 = s2.read_bytes()
        b3 = s3.read_bytes()
        assert b2 == b3, f"Stage-2 ({len(b2)}B) != Stage-3 ({len(b3)}B) bootstrap mismatch!"
        v3 = subprocess.run([str(s3), "--version"], capture_output=True, text=True, check=True).stdout.strip()
        assert "native self-hosted" in v3, v3
        print(f"[PASS] True Self-Hosting Stage-1->2 ({t_s1:.1f} ms) -> Stage-2->3 ({t_s2:.1f} ms): BIT-IDENTICAL ({len(b2)} bytes)!")


if __name__ == "__main__":
    main()
