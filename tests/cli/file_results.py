"""Exercise the filesystem and Result ABI in generated Linux and PE32 programs."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

LINUX = {
    "linux-x86": "qemu-i386",
    "linux-arm32": "qemu-arm",
    "riscv32": "qemu-riscv32",
    "riscv64": "qemu-riscv64",
}
WINDOWS = ("windows-x86", "windows-arm32")

SOURCE = r'''
import * as fs from "fs";
import * as os from "os";

struct Info { size: i64, marker: i64 }
enum Problem { Unknown, Write(i64, i64) }

function failed(): Result<i64, Problem> {
    return err(Problem.Write(17, 42));
}

function describe(path: str): Result<Info, i64> {
    const n = fs.fileSize(path)?;
    return ok(Info { size: n, marker: 19 });
}

function show(path: str) {
    switch (describe(path)) {
        case ok(info): { println(info.size); println(info.marker); }
        case err(e): { println(-e); }
    }
}

function mark(path: str): str { println(path); return path; }
function fail(): Result<i64, i64> { return err(47); }

function main() {
    if (os.pid() > 0 && os.pid() == os.pid()) { println(1); }
    if (fs.isFile("a b") && !fs.isDir("a b")) { println(2); }
    if (fs.isDir(".") && !fs.isFile(".")) { println(3); }
    if (!fs.exists("absent") && !fs.isDir("absent") && !fs.isFile("absent")) { println(4); }
    show("a b");
    show("absent");
    switch (fs.fileSize(mark("a b"))) {
        case err(e): { println(-e); }
        case ok(n): { println(n); }
    }
    try {
        fs.mkdir("stage")?;
        println(fs.writeFile("stage/out", "hello é\0ignored")?);
        show("stage/out");
        fs.rename(mark("stage/out"), mark("moved"))?;
        if (!fs.exists("stage/out") && fs.isFile("moved")) { println(5); }
        os.chdir("stage")?;
        println(fs.writeFile("empty", "")?);
        show("empty");
        fs.remove("empty")?;
        os.chdir("..")?;
        fs.rmdir("stage")?;
        switch (fs.rmdir("stage")) {
            case ok(_): { println(999); }
            case err(e): { if (e > 0) { println(6); } }
        }
        try {
            println(1 + fs.writeFile("absent/out", "x")?);
        } catch (e) { if (e > 0) { println(7); } }
        println(1 + fail()?);
    } catch (outer) { println(outer); }
    switch (fs.remove("missing")) {
        case ok(_): { println(999); }
        case err(e): { println(-e); }
    }
    switch (11) {
        case 9: { println(999); }
        case 11: { println(8); }
        default: { println(999); }
    }
    switch (23) {
        case 1: { println(999); }
        default: { println(9); }
    }
    try {
        // MANY
        println(2 + fail()?);
    } catch (last) { println(last); }
    try { println(failed()?); } catch (problem) {
        switch (problem) {
            case Problem.Unknown: { println(999); }
            case Problem.Write(a, b): { println(a); println(b); }
        }
    }
    // PLATFORM
}
'''
EXPECTED = """1
2
3
4
5
19
-2
a b
5
8
8
19
stage/out
moved
5
0
0
19
6
7
47
-2
8
9
47
17
42
"""

UNIX_CASES = '''
    if (fs.isFile("link") && fs.isDir("directory")) { println(10); }
    if (!fs.isFile("broken") && !fs.isDir("broken")) { println(11); }
    if (!fs.isFile("fifo") && !fs.isDir("fifo")) { println(12); }
    show("link");
    show("limit");
    show("big");
    show("huge");
    try { println(fs.writeFile("/dev/full", "payload")?); }
    catch (e) { println(-e); }
'''


def prepare(root, target):
    (root / "a b").write_bytes(b"hello")
    platform = ""
    expected = EXPECTED
    if target in LINUX:
        platform = UNIX_CASES
        (root / "link").symlink_to("a b")
        (root / "directory").symlink_to(".")
        (root / "broken").symlink_to("absent")
        os.mkfifo(root / "fifo")
        for name, length in [("limit", 2**31 - 1), ("big", 2**31), ("huge", 2**32 + 5)]:
            with (root / name).open("wb") as f:
                f.truncate(length)
        expected += "10\n11\n12\n5\n19\n2147483647\n19\n"
        expected += "2147483648\n19\n4294967301\n19\n" if target == "riscv64" else "-75\n-75\n"
        expected += "-28\n"
    # The error jump after 530 successful calls must still reach this catch.
    many = '        fs.fileSize("a b")?;\n' * 530
    return SOURCE.replace("// PLATFORM", platform).replace("// MANY", many), expected


def build(luma, root, target, release, source):
    src = root / "test.lm"
    src.write_text(source, encoding="utf-8")
    exe = root / ("test.exe" if target in WINDOWS else "test")
    args = [luma, "build", "--target", target]
    if release:
        args.append("--release")
    subprocess.run([*args, src, "-o", exe], check=True, timeout=15, stdout=subprocess.DEVNULL)
    return exe


def check_short_write(luma, work, target, runner):
    # Set a file limit in the child so the first write can only transfer half
    # of its input. The retry must surface EFBIG and leave the prefix intact.
    import resource
    import signal

    def limit_file():
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (1024, 1024))

    src = r"""import * as fs from "fs";
function main() {
    try { println(fs.writeFile("limited", "DATA")?); }
    catch (e) { println(-e); }
}
""".replace("DATA", "x" * 2048)
    exe = build(luma, work, target, True, src)
    output = subprocess.check_output([runner, exe], cwd=work, timeout=10, preexec_fn=limit_file)
    if output != b"-27\n" or (work / "limited").read_bytes() != b"x" * 1024:
        raise AssertionError((target, "file size limit", output))


def check_width(luma, work, target):
    if target == "riscv64":
        return
    source = work / "wide.lm"
    source.write_text(
        "function main() { switch (0) { case 4294967296: println(1); default: println(0); } }",
        encoding="utf-8",
    )
    result = subprocess.run([luma, "build", "--target", target, source, "-o", work / "wide"],
                            capture_output=True, timeout=10)
    if result.returncode == 0 or b"E0501" not in result.stderr + result.stdout:
        raise AssertionError((target, "oversized switch case", result))


def exercise(luma, root):
    windows = sys.platform == "win32"
    targets = ["windows-x86"] if windows else [*LINUX, *WINDOWS]
    for target in targets:
        runner = LINUX.get(target)
        live = windows or (runner and shutil.which(runner))
        for release in (False, True):
            work = root / f"{target}-{release}"
            work.mkdir()
            source, expected = prepare(work, target)
            exe = build(luma, work, target, release, source)
            if not live:
                continue
            cmd = [runner, exe] if runner else [exe]
            output = subprocess.check_output(cmd, cwd=work, timeout=15, encoding="utf-8")
            if output != expected:
                raise AssertionError((target, release, expected, output))
            if (work / "moved").read_bytes() != "hello é".encode() or (work / "stage").exists():
                raise AssertionError((target, release, "unexpected contents after rename"))
        if live and runner:
            check_short_write(luma, work, target, runner)
        check_width(luma, work, target)
        print(f"{target} debug and release: {'passed' if live else 'built only'}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(sys.argv[1]).resolve(), Path(directory))
