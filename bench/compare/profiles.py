"""Release, native, LTO and profile-guided builds for matched comparisons."""
import os
import random
import statistics
import subprocess


def profiles(args):
    yield "lm", "lm", [str(args.luma.resolve()), "build", "--release", "--single-core"]
    compilers = {"c": os.environ.get("CC", "gcc")}
    if args.clang:
        compilers["clang"] = args.clang
    for label, cc in compilers.items():
        yield "c", label, [cc, "-O3"]
        if args.tuned:
            yield "c", label + "_native", [cc, "-O3", "-march=native"]
            yield "c", label + "_lto", [cc, "-O3", "-march=native", "-flto"]
    rust = ["rustc", "-C", "opt-level=3"]
    yield "rs", "rs", rust
    if args.tuned:
        native = rust + ["-C", "target-cpu=native"]
        yield "rs", "rs_native", native
        yield "rs", "rs_lto", native + ["-C", "lto=fat", "-C", "codegen-units=1"]


def compile_binary(cmd, src, path):
    subprocess.run([*cmd, str(src), "-o", str(path)], check=True, stdout=subprocess.DEVNULL)


def profile(cmd, source, binary, ext, version, train):
    """Train a native LTO build with the supplied workload on independent inputs."""
    directory = binary.with_name(binary.stem + "_profile")
    directory.mkdir()
    llvm = ext == "rs" or "clang" in version.lower()
    merged = directory / "merged.profdata"
    if ext == "rs":
        generate = ["-C", f"profile-generate={directory}"]
        use = ["-C", f"profile-use={merged}"]
    elif llvm:
        generate = [f"-fprofile-instr-generate={directory}/train-%p.profraw"]
        use = [f"-fprofile-instr-use={merged}", "-Werror=profile-instr-out-of-date"]
    else:
        generate = [f"-fprofile-generate={directory}"]
        use = [f"-fprofile-use={directory}", "-Werror=missing-profile"]

    compile_binary(cmd + generate, source, binary)
    training = train(binary)
    if llvm:
        subprocess.run(["llvm-profdata", "merge", *directory.glob("*.profraw"),
                        "-o", merged], check=True)
    compile_binary(cmd + use, source, binary)
    return {"training_seed": training, "bytes": binary.stat().st_size, "samples_ms": [],
            "flags": [flag.replace(str(directory), "<profile>") for flag in cmd + use]}


def compare(programs, baseline=None):
    """Pair the current build with competitors and an optional older Luma."""
    def best(language):
        builds = (exe for exe, row in programs.items()
                  if row["language"] == language and exe != baseline)
        return min(builds, key=lambda exe: statistics.median(programs[exe]["samples_ms"]))

    pairs = []
    luma = best("lm")
    times = programs[luma]["samples_ms"]
    others = [best("c"), best("rs")]
    if baseline is not None:
        others.append(baseline)
    for other in others:
        changes = [100 * (a / b - 1) for a, b in zip(times, programs[other]["samples_ms"])]
        rng = random.Random(27)
        samples = sorted(statistics.median(rng.choices(changes, k=len(changes)))
                         for _ in range(10000))
        mid = statistics.median(changes)
        lo, hi = samples[250], samples[9749]
        print(f"{luma.stem} time vs {other.stem} {mid:+.2f}% "
              f"(paired 95% interval {lo:+.2f}% to {hi:+.2f}%)")
        pairs.append({"luma": luma.stem, "other": other.stem,
                      "median_time_change_pct": mid, "interval95_pct": [lo, hi]})
    return pairs
