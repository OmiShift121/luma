"""Compare complete runtime diagnostics from the two Linux assembly compilers."""

from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def execute(compiler, runner, target, source, work, flags):
    binary = work / "checked"
    binary.unlink(missing_ok=True)
    subprocess.run([*runner, compiler, "build", "--target", target, *flags, source.name, "-o", binary],
                   cwd=source.parent, check=True, stdout=subprocess.DEVNULL, timeout=15)
    result = subprocess.run([*runner, binary], cwd=work, stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=10)
    return result.returncode, result.stdout, result.stderr


def check(arm64, work):
    # An inlined callee has the same trap kind and definition line as a
    # successful local call. Their cold stubs must retain distinct origins.
    (work / "imported.lm").write_text(
        "export function imported(n: i64, d: i64): i64 { return n % (d - 1); }\n")
    entry = work / "entry.lm"
    entry.write_text("""function local(n: i64, d: i64): i64 { return n % (d - 1); }
import { imported } from "./imported.lm";
function relay(n: i64, d: i64): i64 { return imported(n, d); }
function main() {
    assert(local(-9, 4) == 0);
    assert(relay(-9, 4) == 0);
    println(relay(i64.MIN, 1));
}
""")
    cases = [(entry, [], b"at imported.lm:1:58"),
             (entry, ["--release"], b"in function 'imported' (defined at imported.lm:1)")]
    for source in sorted((ROOT / "tests/runtime").glob("*.lm")):
        for profile, expected in re.findall(rb"^// expect-(error|release): (.+)$", source.read_bytes(), re.M):
            cases.append((source, ["--release"] if profile == b"release" else [], expected))
    failures = []
    for source, flags, expected in cases:
        ref = execute(ROOT / "build/luma", [], "x86_64", source, work, flags)
        arm = execute(arm64, ["qemu-aarch64"], "linux-arm64", source, work, flags)
        if arm != ref or ref[0] != 101 or expected not in ref[2]:
            failures.append(f"{source.name} {flags} ARM64 {arm!r}, x86-64 {ref!r}, expected {expected!r}")
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"Matched runtime output and status for {len(cases)} Linux ARM64 cases")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp))
