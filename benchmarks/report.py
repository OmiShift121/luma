#!/usr/bin/env python3
"""Turn results/*.json into Markdown tables: report.py > results/REPORT.md"""
import json
from pathlib import Path

RESULTS = Path(__file__).resolve().parent / "results"
OLD = "Luma (before)"


def load(name):
    p = RESULTS / name
    return json.loads(p.read_text()) if p.exists() else {}


def table(head, rows):
    print("| " + " | ".join(head) + " |\n|" + "---|" * len(head))
    for r in rows:
        print("| " + " | ".join("–" if x is None else str(x) for x in r) + " |")
    print()


def num(x, digits=None):
    if x is None:
        return None
    if digits is None:
        digits = 0 if x >= 100 else 1 if x >= 10 else 2 if x >= 0.1 else 3
    return f"{x:,.{digits}f}"


def med(d, *path):
    for k in path:
        d = (d or {}).get(k)
    return d.get("median") if d else None


def kernel(d, name, k):
    v = d.get("kernels", {}).get(name, {}).get(k)
    return None if not v else "over 100 s" if "over_s" in v else num(v["median"])


def megabytes(kb):
    return None if kb is None else f"{kb / 1024:,.1f} MB"


def change(before, after):
    return None if not before or after is None else f"{(after - before) / before * 100:+.1f}%"


def inventory(d):
    hw = d["hardware"]
    print("## Machine and languages\n")
    print(f"{hw['cpu']}, {hw['cores']} cores, {int(hw['ram']) >> 30} GB RAM, L1i {int(hw['l1i']) >> 10} KB, L1d {int(hw['l1d']) >> 10} KB, "
          f"L2 {int(hw['l2']) >> 20} MB. {hw['os']}, {hw['kernel']}.\n")
    clean = lambda f: " ".join(x for x in f.replace("{s}", "").replace("{o}", "").replace("-femit-bin=", "").replace("--cache-dir {d}", "").replace("--nimcache:{d}", "").split() if x not in ("-o", "-o:"))
    table(["Language", "Version", "Flags", "Linkage", "Path"],
          [[n, x["version"], f"`{clean(x['flags'])}`" if x["flags"] != "-" else None, x["link"], f"`{x['path']}`"] for n, x in d["languages"].items() if n != OLD])


ONE_FILE = ("Luma", "Luma (before)", "Bun")


def master(d, title):
    print(f"## {title}\n")
    print("Times are medians in milliseconds; lower is better. Binary sizes are stripped bytes. `Kernels` is the program with every test "
          "in this table. `fib` is listed apart because Luma rewrites that recursion into a loop. Toolchains without a size are "
          "spread over system folders and were not measured.\n")
    rows = []
    for n, x in d["languages"].items():
        size = d["size"].get(n, {})
        rows.append([n, megabytes(x["installed_kb"]) or (f"{x['executable'] / 1e6:,.2f} MB, one file" if n in ONE_FILE else "–"), num(size.get("hello", {}).get("stripped"), 0), num(size.get("kernels", {}).get("stripped"), 0),
                     num(med(d, "startup", n, "ms"), 2), num(med(d, "compile_medium", n, "ms"), 1),
                     *[kernel(d, n, k) for k in ("loop", "tak", "mem", "churn", "sha1", "b64", "fib")]])
    table(["Language", "Toolchain installed", "Hello bytes", "Kernels bytes", "Startup", "Compile 500 functions", "Loop", "Calls (tak)", "Memory/string", "Allocator", "SHA-1 1 MB", "Base64 1 MB", "fib"], rows)
    means = sorted((v["b64"]["mean"], n) for n, v in d["kernels"].items() if (v.get("b64") or {}).get("mean") and n != "Luma (before)")
    if means:
        print("\nThe table has medians. Languages with a garbage collector do part of their work in a few slow runs, which a median "
              "leaves out. Mean time for Base64: " + ", ".join(f"{n} {m:.4f} ms" for m, n in means[:5]) + ".")
    print("\n### Compile speed\n")
    rows = []
    for size in ("small", "medium", "large"):
        for n, x in d.get("compile_" + size, {}).items():
            rows.append([size, n, num(x["ms"]["median"], 1), num(x["ms"]["min"], 1), num(x["ms"]["max"], 1), x["ms"]["n"], f"{x['cpu_per_wall']:.2f}", f"{x['rss_mb']:,.1f}"])
    table(["Program", "Language", "Median ms", "Min", "Max", "Runs", "CPU/wall", "Peak MB"], rows)


def linux(lin):
    L = lin["languages"]
    print("## Linux x86-64\n")
    print(f"{lin['cpu']}, kernel {lin['kernel']}." + (" **This CPU is emulated (Rosetta), so compare rows with each other, not with native hardware.**" if lin["emulated"] else "") + "\n")
    table(["Language", "Linkage", "Flags"], [[n, x["link"], f"`{x['flags']}`"] for n, x in L.items() if n != OLD])
    mbs = lambda x, op: num(1048576 / x["ops"][op]["median"] * 1e9 / 1e6, 0)
    table(["Language", "Hello bytes", "Empty", "Compute", "Systems", "Startup ms", "SHA-1 MB/s", "Base64 MB/s", "Allocator ns/op", "RSS with 64 MB", "RSS after free", "Echo requests/s", "p50 µs", "p95", "p99", "Server RSS KB"],
          [[n, *[num(x["size"][k], 0) for k in ("hello", "empty", "compute", "systems")], num(med(x, "startup_ms"), 2), mbs(x, "sha1 1048576"), mbs(x, "base64 1048576"), num(x["ops"]["churn 1"]["median"]),
            *[num(v, 0) for v in x["rss_kb"].values()], *[num(med(x, "echo", k), 0) for k in ("rps", "p50_us", "p95_us", "p99_us", "rss_kb")]] for n, x in L.items()])
    print("Nanoseconds for each call:\n")
    ops = [k for k in next(iter(L.values()))["ops"] if k.split()[0] not in ("sha1", "base64", "churn")]
    table(["Operation, bytes", *L], [[o, *[num(x["ops"][o]["median"]) for x in L.values()]] for o in ops])


def before_after(d, lin, arm):
    rows = []
    def add(what, unit, a, b, digits=None):
        if a is not None and b is not None:
            rows.append([what, unit, num(a, digits), num(b, digits), change(a, b)])
    both = lambda *p: (med(d, *p[:1], OLD, *p[1:]), med(d, *p[:1], "Luma", *p[1:]))
    sb = d.get("selfbuild", {})
    if OLD in sb:
        add("Compiler, macOS", "bytes", sb[OLD]["compiler_bytes"], sb["Luma"]["compiler_bytes"], 0)
        for cores in [k for k in sb["Luma"] if k.isdigit()]:
            add(f"Compiler builds itself, {cores} job{'s' if cores != '1' else ''}", "ms", med(sb, OLD, cores, "ms"), med(sb, "Luma", cores, "ms"), 0)
    for k in ("hello", "compute", "kernels"):
        s = d["size"]
        add(f"{k} program, macOS", "bytes", s.get(OLD, {}).get(k, {}).get("raw"), s["Luma"][k]["raw"], 0)
    for k in ("small", "medium", "large"):
        add(f"Compile {k} program", "ms", *both("compile_" + k, "ms"))
        c = d.get("compile_" + k, {})
        if OLD in c:
            add(f"Compile {k} program, peak memory", "MB", c[OLD]["rss_mb"], c["Luma"]["rss_mb"])
    add("Startup, macOS", "ms", *both("startup", "ms"))
    for k in ("loop", "tak", "mem", "churn", "sha1", "b64"):
        add(f"{k} kernel, macOS", "ms", *both("kernels", k))
    k = arm.get("kernels", {})
    if OLD in k:
        add("Compiler, Linux arm64", "bytes", arm["selfbuild"][OLD]["compiler_bytes"], arm["selfbuild"]["Luma"]["compiler_bytes"], 0)
        for jobs in [j for j in arm["selfbuild"]["Luma"] if j.isdigit()]:
            add(f"Compiler builds itself on Linux arm64, {jobs} job{'s' if jobs != '1' else ''}", "ms", med(arm, "selfbuild", OLD, jobs, "ms"), med(arm, "selfbuild", "Luma", jobs, "ms"), 0)
        add("Startup, Linux arm64", "ms", med(arm, "startup", OLD, "ms"), med(arm, "startup", "Luma", "ms"))
        for name in ("loop", "tak", "mem", "churn", "sha1", "b64"):
            add(f"{name} kernel, Linux arm64", "ms", med(k, OLD, name), med(k, "Luma", name))
    L = lin.get("languages", {})
    if OLD in L:
        a, b = L[OLD], L["Luma"]
        sb = lin.get("selfbuild", {})
        if OLD in sb:
            add("Compiler, Linux x86-64", "bytes", sb[OLD]["compiler_bytes"], sb["Luma"]["compiler_bytes"], 0)
            for jobs in [j for j in sb["Luma"] if j.isdigit()]:
                add(f"Compiler builds itself on Linux, {jobs} job{'s' if jobs != '1' else ''}", "ms", med(sb, OLD, jobs, "ms"), med(sb, "Luma", jobs, "ms"), 0)
        for k in a["size"]:
            add(f"{k} program, Linux", "bytes", a["size"][k], b["size"][k], 0)
        add("Startup, Linux", "ms", med(a, "startup_ms"), med(b, "startup_ms"))
        for k in a["ops"]:
            add(f"{k} bytes, Linux" if "churn" not in k else "Allocator, Linux", "ns", med(a, "ops", k), med(b, "ops", k))
        for k, unit in (("rps", "requests/s"), ("p99_us", "µs"), ("rss_kb", "KB")):
            add(f"Echo server {k}, Linux", unit, med(a, "echo", k), med(b, "echo", k), 0)
    print("## Luma before and after\n")
    table(["Measurement", "Unit", "Before", "After", "Change"], rows)


def main():
    d, lin, arm = load("macos-arm64.json"), load("linux-x86_64.json"), load("linux-aarch64.json")
    print("# Benchmark results\n\nMade by `benchmarks/report.py` from the JSON files in this folder. How each number is measured: `benchmarks/README.md`.\n")
    if d:
        inventory(d)
        master(d, "All languages, macOS arm64 (native)")
    if arm:
        master(arm, "Linux arm64 (native CPU, in a virtual machine)")
        print("Versions: " + "; ".join(f"{n}: {x['version']}" for n, x in arm["languages"].items() if n != OLD) + ".\n")
    if lin:
        linux(lin)
    before_after(d, lin, arm)


if __name__ == "__main__":
    main()
