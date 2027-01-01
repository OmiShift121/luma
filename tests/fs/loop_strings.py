"""Check retained values and bounded space when a loop replaces a string."""

from pathlib import Path
import subprocess
import sys
import tempfile

SOURCE = """
import * as fs from "fs";

function latest(n: i64): str {
    let saved = "empty";
    for (let i = 0; i < n; i += 1) {
        let text = "row-" + i.toString() + "-end";
        saved = text;
    }
    return saved;
}

function main() {
    let prefix = "LONG_PREFIX";
    let large = "";
    for (let k = 0; k < 1000; k += 1) {
        large = prefix + k.toString();
    }
    println(large.len());
    println(latest(0));
    let before = latest(100);
    let after = latest(300000);
    let copy = "fresh-" + (1000).toString();
    println(before);
    println(after);
    println(copy);
    let chain = "a";
    let held = "";
    for (let i = 0; i < 10; i += 1) {
        chain = chain + i.toString();
        if (i == 3) { held = chain; }
        if (i == 5) { continue; }
        if (i == 7) { break; }
    }
    println(chain);
    println(held);
    let first = "prefix";
    for (let j = 0; j < 5; j += 1) {
        let t = "overwrite-" + j.toString();
        first = first + t;
    }
    println(first);
    println(fs.readLine() ?? "");
}
"""
EXPECTED = [b"8203", b"empty", b"row-99-end", b"row-299999-end", b"fresh-1000",
            b"a01234567", b"a0123", b"prefix" + b"".join(b"overwrite-%d" % i for i in range(5))]


def check(compiler, root, release):
    src, binary = root / "case.lm", root / "case"
    src.write_text(SOURCE.replace("LONG_PREFIX", "x" * 8200))
    flags = ["--release"] if release else []
    subprocess.run([compiler, "build", *flags, src, "-o", binary], check=True, timeout=15)
    with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            for expected in EXPECTED:
                actual = proc.stdout.readline()
                assert actual == expected + b"\n", (compiler, flags, expected, actual)
            # Read while blocked on input, without counting a launcher or the compiler.
            if release:
                status = Path(f"/proc/{proc.pid}/status").read_text()
                peak = int(status.split("VmHWM:")[1].split()[0])
                assert peak < 4096, (compiler, peak)
            output, _ = proc.communicate(b"done\n", timeout=10)
            assert proc.returncode == 0 and output == b"done\n", (compiler, output)
        finally:
            if proc.poll() is None:
                proc.kill()


with tempfile.TemporaryDirectory() as tmp:
    for compiler in sys.argv[1:]:
        for release in (True, False):
            check(Path(compiler).resolve(), Path(tmp), release)
