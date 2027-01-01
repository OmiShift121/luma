#!/usr/bin/env python3
"""Compare Luma with every language installed on this machine.

Usage: bench.py [inventory] [size] [startup] [compile] [kernels] [selfbuild]
Results go to results/<system>.json; report.py turns them into tables.
LUMA_BEFORE=/path/to/older/luma-tree adds that build as "Luma (before)".
"""
import json
import os
from pathlib import Path
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
CPUS = os.cpu_count()
MAC = sys.platform == "darwin"
OUT = HERE / "results" / f"{'macos' if MAC else 'linux'}-{platform.machine()}.json"
WORK = Path(os.environ.get("BENCH_WORK") or tempfile.mkdtemp(prefix="luma-bench-"))
BEFORE = os.environ.get("LUMA_BEFORE")


def sh(cmd, **kw):
    return subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, **kw)


def first(*names):
    for n in names:
        p = shutil.which(os.path.expanduser(n))
        if p:
            return p
    return None


def brew(package, binary):
    return f"/opt/homebrew/opt/{package}/bin/{binary}"


LUMA = str(ROOT / "build/luma")
CLANG = brew("llvm@22", "clang") if os.path.exists(brew("llvm@22", "clang")) else first("clang")
NODE = first(brew("node@22", "node"), "node")
BLOOD = first("blood", "~/.blood/bin/blood")
PY = first("python3.15", "python3")
# Linker option that drops symbols
S = "-Wl,-s" if not MAC else "-Wl,-x"


class Lang:
    """{s} is the source, {o} the output, {d} an empty directory for caches."""

    def __init__(self, name, ext, tool, version, build=None, run=None, link="", flags="", strip=False, home=None):
        self.name, self.ext, self.tool, self.version = name, ext, tool, version
        self.build, self.run, self.link, self.strip, self.home = build, run or ["{o}"], link, strip, home
        self.flags = flags or (" ".join(build[1:]) if build else "")


dyn = "dynamic libSystem" if MAC else "dynamic glibc"
LANGS = [
    Lang("Luma", "lm", LUMA, "--version", [LUMA, "build", "--release", "{s}", "-o", "{o}"], link="static, no libc"),
    Lang("C (Apple clang)" if MAC else "C (gcc)", "c", first("/usr/bin/cc"), "--version", ["/usr/bin/cc", "-O3", "-march=native", "-flto", S, "{s}", "-o", "{o}"], link=dyn, strip=True),
    Lang("C (clang 22)" if "22" in CLANG else "C (clang)", "c", CLANG, "--version", [CLANG, "-O3", "-march=native", "-flto", S, "{s}", "-o", "{o}"], link=dyn, strip=True),
    Lang("C++ (clang 22)" if "22" in CLANG else "C++ (clang)", "cpp", str(CLANG) + "++", "--version", [str(CLANG) + "++", "-std=c++20", "-O3", "-march=native", "-flto", S, "{s}", "-o", "{o}"], link=dyn + " + libc++", strip=True),
    Lang("Rust", "rs", first("rustc"), "--version", [first("rustc"), "--edition=2021", "-Copt-level=3", "-Ctarget-cpu=native", "-Clto=fat", "-Ccodegen-units=1", "-Cpanic=abort", "-Cstrip=symbols", "{s}", "-o", "{o}"], link="static std, " + dyn),
    Lang("Zig", "zig", first("zig"), "version", [first("zig"), "build-exe", "-OReleaseFast", "-fstrip", "-mcpu=native", "--cache-dir", "{d}", "-femit-bin={o}", "{s}"], link="static std, " + (dyn if MAC else "no libc")),
    Lang("Go", "go", first("go"), "version", [first("go"), "build", "-trimpath", "-ldflags=-s -w", "-o", "{o}", "{s}"], link="static std, " + (dyn if MAC else "no libc")),
    Lang("Swift", "swift", first("swiftc"), "--version", [first("swiftc"), "-Ounchecked", "-wmo", "{s}", "-o", "{o}"], link="dynamic Swift runtime", strip=True),
    Lang("Nim", "nim", first("nim"), "--version", [first("nim"), "c", "-d:danger", "--opt:speed", "-d:lto", "--mm:arc", "--passC:-march=native", "--hints:off", "--nimcache:{d}", "-o:{o}", "{s}"], link="static std, " + dyn, strip=True),
    Lang("OCaml", "ml", first("ocamlopt"), "-version", [first("ocamlopt"), "-O3", "-unsafe", "-inline", "200", "-I", "+unix", "unix.cmxa", "{s}", "-o", "{o}"], link="static runtime, " + dyn, strip=True),
    Lang("Blood", "blood", BLOOD, "--version", [BLOOD, "build", "--release", "--opt", "3", "--lto", "full", "-o", "{o}"], link="static std, " + dyn, strip=True, home="~/.blood"),
    Lang("Java (HotSpot)", "java", first(brew("openjdk", "java"), "java"), "-version", run=[first(brew("openjdk", "java"), "java"), "-XX:+UseParallelGC", "-Xshare:auto", "-cp", "{d}", "{class}"], link="JIT runtime"),
    Lang("Node.js", "mjs", NODE, "--version", run=[NODE, "{s}"], link="JIT runtime"),
    Lang("Bun", "mjs", first("bun"), "--version", run=[first("bun"), "{s}"], link="JIT runtime"),
    Lang("Deno", "mjs", first("deno"), "--version", run=[first("deno"), "run", "-A", "{s}"], link="JIT runtime"),
    Lang("LuaJIT", "lua", first("luajit"), "-v", run=[first("luajit"), "{s}"], link="JIT runtime"),
    Lang("Lua", "lua", first("lua"), "-v", run=[first("lua"), "{s}"], link="interpreter"),
    Lang("Python", "py", PY, "--version", run=[PY, "{s}"], link="interpreter"),
    Lang("Ruby (YJIT)", "rb", first(brew("ruby", "ruby"), "ruby"), "--version", run=[first(brew("ruby", "ruby"), "ruby"), "--yjit", "{s}"], link="interpreter + JIT"),
    Lang("PHP (JIT)", "php", first("php"), "--version", run=[first("php"), "-d", "opcache.enable_cli=1", "-d", "opcache.jit=tracing", "-d", "opcache.jit_buffer_size=64M", "-d", "memory_limit=-1", "{s}"], link="interpreter + JIT"),
    Lang("Perl", "pl", first("perl"), "--version", run=[first("perl"), "{s}"], link="interpreter"),
    Lang("Tcl", "tcl", first("tclsh"), "", run=[first("tclsh"), "{s}"], link="interpreter"),
    Lang("zsh", "sh", first("zsh"), "--version", run=[first("zsh"), "-f", "{s}"], link="interpreter"),
    Lang("bash", "sh", "/bin/bash", "--version", run=["/bin/bash", "{s}"], link="interpreter"),
    Lang("awk", "awk", first("awk"), "--version", run=[first("awk"), "-f", "{s}"], link="interpreter"),
]
if BEFORE:
    old = str(Path(BEFORE) / "build/luma")
    LANGS.insert(1, Lang("Luma (before)", "lm", old, "--version", [old, "build", "--release", "{s}", "-o", "{o}"], link="static, no libc"))
LANGS = [l for l in LANGS if l.tool and os.path.exists(l.tool)]
only = os.environ.get("BENCH_LANGS")
if only:
    LANGS = [l for l in LANGS if any(l.name.startswith(x) for x in only.split(","))]


def slug(name):
    return re.sub(r"\W+", "_", name).strip("_").lower()


def tree_kb(path):
    return int(sh(["du", "-skL" if Path(path).is_symlink() else "-sk", str(path)]).stdout.split()[0])


def toolchain_dir(l):
    """The directory that holds everything the language installs."""
    if l.name.startswith("Luma"):
        return None
    if l.home:
        return Path(l.home).expanduser()
    if "Apple" in l.name or l.name == "Swift":
        return Path(sh("xcode-select -p").stdout.strip()) / "Toolchains/XcodeDefault.xctoolchain" \
            if "Xcode" in sh("xcode-select -p").stdout else Path("/Library/Developer/CommandLineTools")
    if l.name == "Rust":
        return Path(sh("rustc --print sysroot").stdout.strip())
    real = Path(l.tool).resolve()
    for p in real.parents:
        if p.parent.parent.name == "Cellar":
            return p
    return None


def place(l, kernel, folder):
    """Copy the source, build it, and return (command, build result, output)."""
    folder.mkdir(parents=True, exist_ok=True)
    cache = folder / "cache"
    cache.mkdir(exist_ok=True)
    src = WORK / "small" / f"{kernel}.{l.ext}" if kernel in ("hello", "empty", "compute") else HERE / "kernels" / f"kernels.{l.ext}"
    cls = "Kernels"
    if l.ext == "java":
        cls = "Hello" if kernel == "hello" else "Kernels"
        src = src.with_name(cls + ".java")
    if not src.exists():
        return None, None, None
    dst = folder / src.name
    shutil.copy(src, dst)
    out = folder / f"{slug(l.name)}_{kernel}"
    fill = lambda part: part.replace("{s}", str(dst)).replace("{o}", str(out)).replace("{d}", str(cache)).replace("{class}", cls)
    built = None
    if l.ext == "blood":
        main = "kernels" if kernel == "kernels" else kernel
        shutil.move(dst, folder / "main.blood")
        (folder / "package.blood").write_text(f'Package {{\n    name: "{main}"\n    version: "0.1.0"\n    entry: "{main}.main"\n}}\n')
    if l.ext == "java":
        built = sh([str(Path(l.tool).with_name("javac")), "-d", str(cache), str(dst)])
    if l.build:
        cmd = [fill(x) for x in l.build]
        if l.ext == "ml" and kernel != "kernels":
            cmd = [x for x in cmd if x not in ("-I", "+unix", "unix.cmxa")]
        if kernel == "kernels" and l.ext in ("c", "cpp") and not MAC:
            cmd.append("-lcrypto")
        built = sh(cmd, cwd=folder)
    if built is not None and built.returncode:
        raise SystemExit(f"{l.name} {kernel} does not build:\n{(built.stdout + built.stderr)[:2000]}")
    return [fill(x) for x in l.run], built, out


def spawn(n, cmd, **kw):
    """n runs of a command -> lists of wall ms, cpu ms, peak KB"""
    exe = WORK / "spawn"
    if not exe.exists():
        subprocess.run(["cc", "-O2", str(HERE / "spawn.c"), "-o", str(exe)], check=True)
    r = sh([str(exe), str(n), *cmd], **kw)
    rows = [list(map(int, line.split())) for line in r.stdout.splitlines()]
    if len(rows) != n or any(row[4] for row in rows):
        raise RuntimeError(f"{cmd}: {r.stdout[-300:]} {r.stderr[-500:]}")
    return [a / 1e6 for a, *_ in rows], [(b + c) / 1e3 for _, b, c, *_ in rows], [d for *_, d, _ in rows]


def stats(values):
    return {"median": statistics.median(values), "mean": statistics.mean(values), "min": min(values), "max": max(values),
            "stdev": statistics.stdev(values) if len(values) > 1 else 0.0, "n": len(values)}


def load():
    return json.loads(OUT.read_text()) if OUT.exists() else {}


def save(section, data):
    all_ = load()
    all_.setdefault(section, {}).update(data)
    OUT.parent.mkdir(exist_ok=True)
    OUT.write_text(json.dumps(all_, indent=1) + "\n")


def small():
    if not (WORK / "small").exists():
        subprocess.run(["sh", str(HERE / "small/gen.sh"), str(WORK / "small")], check=True)


def inventory():
    if MAC:
        get = lambda k: sh(["sysctl", "-n", k]).stdout.strip()
        hw = {"cpu": get("machdep.cpu.brand_string"), "cores": f"{get('hw.perflevel0.physicalcpu')} performance + {get('hw.perflevel1.physicalcpu')} efficiency",
              "l1i": get("hw.perflevel0.l1icachesize"), "l1d": get("hw.perflevel0.l1dcachesize"), "l2": get("hw.perflevel0.l2cachesize"),
              "ram": get("hw.memsize"), "os": "macOS " + sh("sw_vers -productVersion").stdout.strip(), "kernel": platform.platform()}
    else:
        info = dict(re.findall(r"^([^:\n]+?)\s*:\s*(.*)$", sh("lscpu").stdout, re.M))
        hw = {"cpu": info.get("Model name", "?"), "cores": str(CPUS), "l1i": info.get("L1i cache"), "l1d": info.get("L1d cache"), "l2": info.get("L2 cache"),
              "l3": info.get("L3 cache"), "ram": str(os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")), "os": platform.platform(), "kernel": platform.release()}
    langs = {}
    for l in LANGS:
        r = sh("echo 'puts [info patchlevel]' | tclsh") if l.name == "Tcl" else sh([l.tool, l.version])
        text = (r.stdout + r.stderr).strip()
        home = toolchain_dir(l)
        langs[l.name] = {"version": next((x for x in text.splitlines() if re.search(r"\d+\.\d|version .\d", x)), "?")[:90], "path": str(l.tool).replace(str(ROOT), ".").replace(os.path.expanduser("~"), "~"),
                         "flags": l.flags or "-", "link": l.link, "executable": os.path.getsize(os.path.realpath(l.tool)),
                         "installed_kb": tree_kb(home) if home and home.exists() else None}
    save("hardware", hw)
    save("languages", langs)


def sizes():
    small()
    for l in LANGS:
        if not l.build:
            continue
        row = {}
        for kernel in ("hello", "empty", "compute", "kernels"):
            cmd, built, out = place(l, kernel, WORK / "size" / slug(l.name) / kernel)
            if not cmd:
                continue
            raw = out.stat().st_size
            if l.strip and shutil.which("strip"):
                sh(["strip", str(out)])
            row[kernel] = {"raw": raw, "stripped": out.stat().st_size}
            if kernel == "compute":
                got = sh([str(out), "42"]).stdout.strip()
                assert got == "18726715", (l.name, got)
        save("size", {l.name: row})
        print(l.name, {k: v["stripped"] for k, v in row.items()}, flush=True)


def startup():
    small()
    ready = []
    for l in LANGS:
        cmd, _, _ = place(l, "hello", WORK / "start" / slug(l.name))
        if cmd:
            assert sh(cmd).stdout.strip() == "Hello", l.name
            ready.append((l, cmd, [], []))
    # Three rounds, so that a busy moment cannot hit one language only.
    for _ in range(3):
        for l, cmd, wall, rss in ready:
            w, _, m = spawn(23, cmd)
            wall += w[3:]
            rss += m[3:]
    for l, _, wall, rss in ready:
        save("startup", {l.name: {"ms": stats(wall), "rss_kb": statistics.median(rss)}})
        print(f"{l.name:18s} {statistics.median(wall):8.2f} ms {statistics.median(rss):8.0f} KB", flush=True)


EXPECT = {"loop": "49882514", "tak": "9", "fib": "2178309", "mem": "104852550", "churn": "9883780",
          "sha1": "7b961ac18d33b99122ed5d88d1ce62dd19fc8c69", "b64": "1398181"}


def kernels():
    budget = float(os.environ.get("BENCH_SECONDS", "0.7"))
    ready = []
    for l in LANGS:
        if l.ext in ("sh", "awk"):
            continue
        cmd, _, _ = place(l, "kernels", WORK / "kern" / slug(l.name))
        if cmd:
            ready.append((l, cmd))
    plan, runs = {}, {l.name: {} for l, _ in ready}
    for l, cmd in ready:
        for k, want in EXPECT.items():
            try:
                probe = sh([*cmd, k, "1"], timeout=100)
            except subprocess.TimeoutExpired:
                runs[l.name][k] = {"over_s": 100}
                continue
            if probe.returncode == 3:
                runs[l.name][k] = None
                continue
            if probe.returncode or probe.stdout.split()[0] != want:
                raise SystemExit(f"{l.name} {k}: wrong result {probe.stdout[:200]} {probe.stderr[:400]}")
            one = max(int(probe.stdout.split()[1]), 1000) / 1e9
            # At least five timed runs, each after warm-up runs; two when one run takes over 5 s. Short kernels repeat
            # up to 200 times per round after 100 warm-up runs: languages that compile at run time need them.
            reps = 2 if one > 5 else min(max(5, round(budget / one)), 1000)
            plan[l.name, k] = (max(1, reps // 5), 0 if one > 5 else max(1, reps // 10), 2 if one > 5 else 5)
            runs[l.name][k] = []
    # Rounds over all languages, so that a busy moment or a slower clock does not hit only one of them.
    for r in range(5):
        for l, cmd in ready:
            for k, want in EXPECT.items():
                reps, warm, rounds = plan.get((l.name, k), (0, 0, 0))
                if r < rounds:
                    lines = [x.split() for x in sh([*cmd, k, str(reps + warm)], timeout=300).stdout.splitlines()]
                    assert len(lines) == reps + warm and all(x[0] == want for x in lines), (l.name, k)
                    runs[l.name][k] += [int(x[1]) / 1e6 for x in lines[-reps:]]
    for l, _ in ready:
        row = {k: stats(v) if isinstance(v, list) else v for k, v in runs[l.name].items()}
        save("kernels", {l.name: row})
        print(f"{l.name:18s}", " ".join(f"{k}={'-' if v is None else format(v['median'], '.3f') if 'median' in v else 'over 100 s'}" for k, v in row.items()), flush=True)


def program(lang, folder, modules, functions):
    """Write a program of many modules. Every function is used and the result is printed."""
    folder.mkdir(parents=True, exist_ok=True)
    for old in folder.iterdir():
        if old.is_file():
            old.unlink()
    T = {
        "lm": ("export function m{m}_f{f}(x: i64): i64 {{ let a = (x * {k} + {f}) % 1000003; if (a % 3 == 0) {{ a += {m}; }} else {{ a = a ^ (x % 1024); }} for (let i: i64 = 0; i < x % 4; i += 1) {{ a = (a * 31 + i) % 1000003; }} return a; }}\n",
               "export function run{m}(x: i64): i64 {{ let s: i64 = x;\n", "    s = (s + m{m}_f{f}(s)) % 1000003;\n", "    return s;\n}\n"),
        "c": ("long long m{m}_f{f}(long long x) {{ long long a = (x * {k} + {f}) % 1000003; if (a % 3 == 0) a += {m}; else a ^= x % 1024; for (long long i = 0; i < x % 4; i++) a = (a * 31 + i) % 1000003; return a; }}\n",
              "long long run{m}(long long x) {{ long long s = x;\n", "    s = (s + m{m}_f{f}(s)) % 1000003;\n", "    return s;\n}\n"),
        "rs": ("pub fn m{m}_f{f}(x: i64) -> i64 {{ let mut a = (x * {k} + {f}) % 1000003; if a % 3 == 0 {{ a += {m} }} else {{ a ^= x % 1024 }} for i in 0..x % 4 {{ a = (a * 31 + i) % 1000003; }} a }}\n",
               "pub fn run{m}(x: i64) -> i64 {{ let mut s = x;\n", "    s = (s + m{m}_f{f}(s)) % 1000003;\n", "    s\n}\n"),
        "go": ("func m{m}_f{f}(x int64) int64 {{ a := (x*{k} + {f}) % 1000003; if a%3 == 0 {{ a += {m} }} else {{ a ^= x % 1024 }}; for i := int64(0); i < x%4; i++ {{ a = (a*31 + i) % 1000003 }}; return a }}\n",
               "func run{m}(x int64) int64 {{ s := x\n", "    s = (s + m{m}_f{f}(s)) % 1000003\n", "    return s\n}\n"),
        "zig": ("pub fn m{m}_f{f}(x: i64) i64 {{ var a: i64 = @rem(x * {k} + {f}, 1000003); if (@rem(a, 3) == 0) {{ a += {m}; }} else {{ a ^= @rem(x, 1024); }} var i: i64 = 0; while (i < @rem(x, 4)) : (i += 1) {{ a = @rem(a * 31 + i, 1000003); }} return a; }}\n",
                "pub fn run{m}(x: i64) i64 {{ var s: i64 = x;\n", "    s = @rem(s + m{m}_f{f}(s), 1000003);\n", "    return s;\n}\n"),
    }
    T["cpp"] = T["c"]
    fn, head, call, tail = T[lang]
    nonce = time.time_ns()
    comment = f"// {nonce}\n"
    for m in range(modules):
        body = comment + ("package main\n" if lang == "go" else "")
        body += "".join(fn.format(m=m, f=f, k=(m * 131 + f * 17) % 997 + 3) for f in range(functions))
        body += head.format(m=m) + "".join(call.format(m=m, f=f) for f in range(functions)) + tail
        (folder / f"mod{m}.{lang}").write_text(body)
    M = range(modules)
    if lang == "lm":
        text = comment + "".join(f'import {{ run{m} }} from "./mod{m}.lm";\n' for m in M) + "function main() {\n    let s: i64 = 7;\n" + "".join(f"    s = run{m}(s);\n" for m in M) + "    println(s);\n}\n"
    elif lang in ("c", "cpp"):
        text = comment + "#include <stdio.h>\n" + "".join(f"long long run{m}(long long);\n" for m in M) + "int main(void) { long long s = 7;\n" + "".join(f"    s = run{m}(s);\n" for m in M) + '    printf("%lld\\n", s); }\n'
    elif lang == "rs":
        text = comment + "".join(f"mod mod{m};\n" for m in M) + "fn main() { let mut s = std::hint::black_box(7i64);\n" + "".join(f"    s = mod{m}::run{m}(s);\n" for m in M) + '    println!("{s}"); }\n'
    elif lang == "go":
        (folder / "go.mod").write_text("module many\n\ngo 1.21\n")
        text = comment + 'package main\nimport "fmt"\nfunc main() { s := int64(7)\n' + "".join(f"    s = run{m}(s)\n" for m in M) + "    fmt.Println(s) }\n"
    else:
        text = comment + 'const std = @import("std");\n' + "pub fn main(init: std.process.Init) !void { var s: i64 = 7; std.mem.doNotOptimizeAway(&s);\n" + "".join(f'    s = @import("mod{m}.zig").run{m}(s);\n' for m in M) + "    var b: [32]u8 = undefined; try std.Io.File.stdout().writeStreamingAll(init.io, try std.fmt.bufPrint(&b, \"{d}\\n\", .{s})); }\n"
    (folder / f"main.{lang}").write_text(text)
    return sum(p.stat().st_size for p in folder.iterdir() if p.is_file())


PROGRAMS = {"small": (1, 10), "medium": (10, 50), "large": (50, 200)}


def compile_speed():
    picked = [l for l in LANGS if l.ext in ("lm", "c", "cpp", "rs", "go", "zig") and "Apple" not in l.name]
    for size, (modules, functions) in PROGRAMS.items():
        if os.environ.get("BENCH_PROGRAM", size) != size:
            continue
        answers = {}
        for l in picked:
            folder = WORK / "compile" / slug(l.name) / size
            out = folder / "out"
            cache = WORK / "compile" / slug(l.name) / "cache"
            wall, cpu, rss = [], [], []
            for turn in range({"small": 8, "medium": 6, "large": 4}[size]):
                text = program(l.ext, folder, modules, functions)        # new text, so no result is reused
                shutil.rmtree(cache, ignore_errors=True)
                cache.mkdir(parents=True)
                cmd = [x.replace("{s}", str(folder / f"main.{l.ext}")).replace("{o}", str(out)).replace("{d}", str(cache)) for x in l.build]
                if l.ext in ("c", "cpp"):
                    flags = " ".join(x for x in l.build[1:] if not x.startswith("{") and x != "-o")
                    cmd = ["sh", "-c", f"ls *.{l.ext} | xargs -P {CPUS} -n 1 {l.build[0]} {flags.replace(S, '')} -c && {l.build[0]} {flags} *.o -o {out}"]
                if l.ext == "go":
                    cmd = [*l.build[:-1], "."]
                    cmd = [x.replace("{o}", str(out)) for x in cmd]
                w, c, m = spawn(1, cmd, cwd=folder)
                if turn:                                                   # the first run fills file and library caches
                    wall += w; cpu += c; rss += m
                if turn >= 2 and sum(wall) > 15000:                        # two runs are enough for a very slow build
                    break
            answers[l.name] = sh([str(out)]).stdout.strip()
            row = {"ms": stats(wall), "cpu_per_wall": statistics.median(a / b for a, b in zip(cpu, wall)), "rss_mb": statistics.median(rss) / 1024,
                   "source_kb": text // 1024, "output": out.stat().st_size}
            save("compile_" + size, {l.name: row})
            print(f"{size:7s}{l.name:18s} {row['ms']['median']:9.1f} ms  cpu/wall {row['cpu_per_wall']:5.2f}  {row['rss_mb']:7.1f} MB", flush=True)
        if len(set(answers.values())) != 1:
            raise SystemExit(f"different results: {answers}")


def selfbuild():
    trees = {"Luma": ROOT}
    if BEFORE:
        trees["Luma (before)"] = Path(BEFORE)
    counts = [n for n in (1, 2, 4, 8, 16, 32) if n < CPUS] + [CPUS]
    for name, tree in trees.items():
        copy = WORK / "self" / slug(name)
        copy.mkdir(parents=True)
        for item in ("Makefile", "VERSION", "compiler", "tools", "std"):
            if (tree / item).exists():
                sh(["cp", "-R", str(tree / item), str(copy / item)])
        row = {}
        for n in counts:
            wall, cpu, rss = [], [], []
            for _ in range(3):
                shutil.rmtree(copy / "build", ignore_errors=True)
                w, c, m = spawn(1, ["make", f"-j{n}"], cwd=copy)
                wall += w; cpu += c; rss += m
            row[str(n)] = {"ms": stats(wall), "cpu_per_wall": statistics.median(a / b for a, b in zip(cpu, wall)), "rss_mb": max(rss) / 1024}
        for label, touch in (("nothing changed", None), ("one file changed", "compiler/frontend/lexer.s")):
            built = (copy / "build/luma").stat().st_mtime_ns
            if touch:
                time.sleep(1.1)                 # the make of macOS compares whole seconds
                os.utime(copy / touch)
            w, c, m = spawn(1, ["make", f"-j{CPUS}"], cwd=copy)
            assert ((copy / "build/luma").stat().st_mtime_ns != built) == bool(touch), label
            row[label] = {"ms": stats(w), "cpu_per_wall": c[0] / w[0], "rss_mb": m[0] / 1024}
        row["compiler_bytes"] = (copy / "build/luma").stat().st_size
        save("selfbuild", {name: row})
        print(name, {k: (round(v["ms"]["median"]) if isinstance(v, dict) else v) for k, v in row.items()}, flush=True)


if __name__ == "__main__":
    steps = {"inventory": inventory, "size": sizes, "startup": startup, "compile": compile_speed, "kernels": kernels, "selfbuild": selfbuild}
    for step in sys.argv[1:] or steps:
        steps[step]()
