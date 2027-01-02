#!/usr/bin/env python3
"""Linux x86-64 suite: sizes, startup, C-style operations, allocator and TCP echo.

linux_bench.py build DIR    compile every program (can run on another system)
linux_bench.py measure DIR  run them on Linux and write results/linux-x86_64.json
"""
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
LUMA = [str(ROOT / "build/luma"), "build", "--release", "--target", "x86_64", "{s}", "-o", "{o}"]
BEFORE = os.environ.get("LUMA_BEFORE")
GCC = ["gcc", "-O3", "-march=native", "-flto", "-s", "{s}", "-o", "{o}"]
RUST = ["rustc", "--edition=2021", "--target", "x86_64-unknown-linux-musl", "-Copt-level=3", "-Ctarget-cpu=x86-64-v3", "-Clto=fat", "-Ccodegen-units=1", "-Cpanic=abort",
        "-Cstrip=symbols", "-Clinker=rust-lld", "-Clinker-flavor=ld.lld", "-Clink-self-contained=yes", "{s}", "-o", "{o}"]
# Rosetta cannot start programs that Zig links with RELRO.
ZIG = ["zig", "build-exe", "-target", "x86_64-linux", "-mcpu=x86_64_v3", "-OReleaseFast", "-fstrip", "-z", "norelro", "--cache-dir", "{d}", "-femit-bin={o}", "{s}"]
GO = ["env", "CGO_ENABLED=0", "GOOS=linux", "GOARCH=amd64", "GOAMD64=v3", "go", "build", "-trimpath", "-ldflags=-s -w", "-o", "{o}", "{s}"]
# name, source type, command, linkage, built on the Linux side
LANGS = [("Luma", "lm", LUMA, "static, no libc", False),
         ("C (gcc)", "c", GCC, "dynamic glibc + libcrypto", True),
         ("C (gcc, static)", "c", [*GCC[:-3], "-static", *GCC[-3:]], "static glibc + libcrypto", True),
         ("C (clang)", "c", ["clang", "-O3", "-march=native", "-s", "{s}", "-o", "{o}"], "dynamic glibc + libcrypto", True),
         ("Rust", "rs", RUST, "static musl", False), ("Zig", "zig", ZIG, "static, no libc", False), ("Go", "go", GO, "static, no libc", False)]
if BEFORE:
    LANGS.insert(1, ("Luma (before)", "lm", [str(Path(BEFORE) / "build/luma"), *LUMA[1:]], "static, no libc", False))
OPS = ["memcpy", "memmove", "memcmp", "strlen", "memmem"]
SIZES = [16, 1024, 65536, 1 << 24]


def slug(name):
    return "".join(c if c.isalnum() else "_" for c in name).lower()


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def build(out, native):
    small = out / "small"
    if not small.exists():
        subprocess.run(["sh", str(HERE / "small/gen.sh"), str(small)], check=True)
    for name, ext, cmd, _, on_linux in LANGS:
        if on_linux != native:
            continue
        for program in ("hello", "empty", "compute", "systems"):
            src = small / f"{program}.{ext}" if program != "systems" else HERE / "linux" / f"systems.{ext}"
            target = out / f"{slug(name)}.{program}"
            target.unlink(missing_ok=True)
            full = [x.replace("{s}", str(src)).replace("{o}", str(target)).replace("{d}", str(out / "cache")) for x in cmd]
            if ext == "c" and program == "systems":
                # Debian's static libcrypto also needs zlib and zstd (zlib1g-dev, libzstd-dev).
                full += ["-lcrypto", "-lz", "-lzstd"] if "-static" in cmd else ["-lcrypto"]
            r = sh(full)
            if not target.exists():
                sys.exit(f"{name} {program} does not build\n{(r.stdout + r.stderr)[-1500:]}")


def stats(v):
    return {"median": statistics.median(v), "min": min(v), "max": max(v), "stdev": statistics.stdev(v) if len(v) > 1 else 0.0, "n": len(v)}


def measure(out):
    build(out, True)
    for tool, src in (("spawn", HERE / "spawn.c"), ("load", HERE / "linux/load.c")):
        subprocess.run(["gcc", "-O2", str(src), "-o", str(out / tool)], check=True)
    res = {n: {"link": link, "flags": " ".join(os.path.basename(x) if i == 0 else x for i, x in enumerate(c) if x not in ("env", "-o", "{s}", "{o}", "-femit-bin={o}")), "size": {}, "ops": {}} for n, _, c, link, _ in LANGS}
    exe = lambda n, p: str(out / f"{slug(n)}.{p}")
    names = [x[0] for x in LANGS]
    for n in names:
        for p in ("hello", "empty", "compute", "systems"):
            res[n]["size"][p] = os.path.getsize(exe(n, p))
        assert sh([exe(n, "hello")]).stdout == "Hello\n" and sh([exe(n, "compute"), "42"]).stdout.strip() == "18726715", n
    wall = {n: [] for n in names}
    for _ in range(3):
        for n in names:
            rows = [x.split() for x in sh([str(out / "spawn"), "23", exe(n, "hello")]).stdout.splitlines()][3:]
            wall[n] += [int(x[0]) / 1e6 for x in rows]
            res[n]["startup_rss_kb"] = statistics.median(int(x[3]) for x in rows)
    for n in names:
        res[n]["startup_ms"] = stats(wall[n])
    jobs = [(op, size) for op in OPS for size in SIZES] + [("sha1", 1 << 20), ("base64", 1 << 20), ("churn", 1)]
    for op, size in jobs:
        sums, line = {}, []
        for n in names:
            probe = int(sh([exe(n, "systems"), op, str(size), "1"]).stdout.split()[1])
            reps = max(5, min(25, int(5e7 / max(probe, 1))))
            rows = [x.split() for x in sh([exe(n, "systems"), op, str(size), str(reps + 1)]).stdout.splitlines()][1:]
            assert len(rows) == reps and len({x[0] for x in rows}) == 1, (n, op, size)
            sums[n] = rows[0][0]
            loops = (1 << 26) // (size + 64) if op in OPS else 200_000 if op == "churn" else 1
            s = stats([int(x[1]) / loops for x in rows])              # nanoseconds for each call
            res[n]["ops"][f"{op} {size}"] = s
            line.append(f"{s['median']:.1f}")
        assert len(set(sums.values())) == 1, (op, size, sums)
        print(f"{op:8s}{size:9d} " + " ".join(f"{x:>12s}" for x in line), flush=True)
    for n in names:
        r = sh([exe(n, "systems"), "rss", "1"]).stdout.split()
        res[n]["rss_kb"] = {"64 MB allocated": int(r[0]), "after free": int(r[1])}
    port = 45100
    rounds = {n: [] for n in names}
    for _ in range(3):
        for n in names:
            port += 1
            server = subprocess.Popen([exe(n, "systems"), "serve", str(port)], stdout=subprocess.PIPE, text=True)
            try:
                assert server.stdout.readline() == "ready\n", n
                r = sh([str(out / "load"), str(port), "64", "1.2"])
                assert r.returncode == 0, (n, r)
                peak = next(int(x.split()[1]) for x in Path(f"/proc/{server.pid}/status").read_text().splitlines() if x.startswith("VmHWM"))
                rounds[n].append([*map(float, r.stdout.split()[:4]), peak])
            finally:
                server.kill()
                server.wait()
    for n in names:
        res[n]["echo"] = dict(zip(("rps", "p50_us", "p95_us", "p99_us", "rss_kb"), (stats(list(c)) for c in zip(*rounds[n]))))
        print(n, {k: v["median"] for k, v in res[n]["echo"].items()}, res[n]["rss_kb"], res[n]["size"], f"{res[n]['startup_ms']['median']:.2f} ms", flush=True)
    cpu = next(x.split(":")[1].strip() for x in open("/proc/cpuinfo") if x.startswith("model name"))
    (HERE / "results").mkdir(exist_ok=True)
    tools = {t: sh([t, "--version"]).stdout.splitlines()[0] for t in ("gcc", "clang")}
    dest = Path(os.environ.get("BENCH_OUT") or HERE / "results/linux-x86_64.json")
    dest.write_text(json.dumps({"cpu": cpu, "kernel": os.uname().release, "emulated": "VirtualApple" in cpu, "tools": tools, "languages": res}, indent=1) + "\n")


if __name__ == "__main__":
    folder = Path(sys.argv[2]).resolve()
    folder.mkdir(parents=True, exist_ok=True)
    build(folder, False) if sys.argv[1] == "build" else measure(folder)
