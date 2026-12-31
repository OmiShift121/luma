#!/usr/bin/env python3
"""Compare the native self-hosted compiler with the full compiler on this machine."""
import argparse
import os
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

from host_targets import check_image

ROOT = Path(__file__).resolve().parents[2]
SUFFIX = ".exe" if os.name == "nt" else ""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    parser.add_argument("--selfhost", type=Path, help="use an existing native self-hosted build")
    args = parser.parse_args()
    luma = args.luma.resolve()
    host = subprocess.check_output([luma, "targets", "native"], text=True, timeout=10).strip()
    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)
        if args.selfhost:
            selfhost = args.selfhost.resolve()
        else:
            subprocess.run(["bash", "tools/build_dist_compilers.sh", "--host", "native"], cwd=ROOT,
                           env=dict(os.environ, LUMA=luma.as_posix(), DIST=tdp.as_posix()),
                           check=True, timeout=90)
            selfhost = tdp / ("luma-" + host + SUFFIX)
        check_image(selfhost, host)
        version = (ROOT / "VERSION").read_text().strip()
        v = subprocess.check_output([selfhost, "--version"], text=True, timeout=10)
        assert version in v and host in v and "self-hosted" in v, v
        print(f"[PASS] selfhost --version: {v.strip()}")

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

        r_ok = subprocess.run([selfhost, "check", src_ok], capture_output=True, text=True, timeout=15)
        assert r_ok.returncode == 0 and "OK:" in r_ok.stdout, (r_ok.returncode, r_ok.stdout, r_ok.stderr)
        r_bad = subprocess.run([selfhost, "check", src_bad], capture_output=True, text=True, timeout=15)
        assert r_bad.returncode != 0, "expected error on bad.lm"
        print("[PASS] selfhost check (valid + type-error rejection)")

        # Bound both reads and writes, including a stalled compiler on a CI runner.
        cycles = 20
        t0 = time.perf_counter()
        batch = subprocess.run([selfhost, "check", "--batch"], input="bad.lm\nok.lm\n" * cycles, cwd=tdp,
                               capture_output=True, text=True, check=True, timeout=20)
        batch_cycle_ms = (time.perf_counter() - t0) * 1000 / cycles
        statuses = [s for s in batch.stdout.splitlines() if s in ("OK", "ERR")]
        assert statuses == ["ERR", "OK"] * cycles, batch
        assert batch.stdout.count("error[E0401]") == cycles, batch
        print(f"[PASS] selfhost check --batch ({cycles} error+fix cycles: {batch_cycle_ms:.3f} ms/cycle)")

        # A source directive applies to its own request only. A CLI override
        # applies to every request, including one with a conflicting directive.
        read_line = 'import * as fs from "fs"; function main() { println(fs.readLine()); }\n'
        (tdp / "arm.lm").write_text('@target("linux-arm64")\n' + read_line)
        (tdp / "win.lm").write_text('@target("windows-x86_64")\n' + read_line)
        (tdp / "bare.lm").write_text(read_line)
        fallback = "OK" if host in ("linux-arm64", "macos-arm64") else "ERR"
        for override, expected in (([], ["OK", "ERR", "OK", fallback]),
                                   (["--target", "linux-arm64"], ["OK"] * 4),
                                   (["--target", "native"], [fallback] * 4)):
            batch = subprocess.run([selfhost, "check", "--batch", *override], cwd=tdp,
                                   input="arm.lm\nwin.lm\narm.lm\nbare.lm\n", capture_output=True,
                                   text=True, check=True, timeout=15)
            assert [s for s in batch.stdout.splitlines() if s in ("OK", "ERR")] == expected, batch
        print("[PASS] selfhost batch target isolation and CLI precedence")

        sh_bin = tdp / ("app_selfhost" + SUFFIX)
        asm_bin = tdp / ("app_asm" + SUFFIX)
        subprocess.run([selfhost, "build", src_ok, "-o", sh_bin], check=True, stdout=subprocess.DEVNULL, timeout=15)
        subprocess.run([luma, "build", "--release", "--single-core", src_ok, "-o", asm_bin], check=True, stdout=subprocess.DEVNULL, timeout=15)
        check_image(sh_bin, host)
        check_image(asm_bin, host)
        out_sh = subprocess.check_output([str(sh_bin)], text=True, timeout=5).strip()
        out_asm = subprocess.check_output([str(asm_bin)], text=True, timeout=5).strip()
        assert out_sh == out_asm == "42\n6765\n10977281\n76127\n376", (out_sh, out_asm)
        print(f"[PASS] {host}: both programs printed {out_sh.splitlines()}")

        # Measure cold check and build latency.
        chk_ts, bld_ts = [], []
        for i in range(9):
            t0 = time.perf_counter()
            subprocess.run([selfhost, "check", src_ok], check=True, stdout=subprocess.DEVNULL, timeout=15)
            if i >= 2: chk_ts.append((time.perf_counter() - t0) * 1000.0)
            t0 = time.perf_counter()
            subprocess.run([selfhost, "build", src_ok, "-o", sh_bin], check=True, stdout=subprocess.DEVNULL, timeout=15)
            if i >= 2: bld_ts.append((time.perf_counter() - t0) * 1000.0)
        print(f"[BENCH] selfhost cold check = {statistics.median(chk_ts):.2f} ms, cold build = {statistics.median(bld_ts):.2f} ms, bin = {sh_bin.stat().st_size} bytes")


if __name__ == "__main__":
    main()
