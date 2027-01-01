"""Exercise ARM64 emission on both 32- and 64-bit bootstrap hosts."""

from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile


PROGRAM = """function main() {
    let value = 2147483647;
    println(value & 2147483647);
    println(-65537);
    println(100000 * 100000);
    println(1 << 40);
    println(((1 << 62) *% 4) == 0);
    println(((1 << 62) +% (1 << 62)) < 0);
    println(((1 << 63) -% 1) > 0);
}
"""
EXPECTED = b"2147483647\n-65537\n10000000000\n1099511627776\ntrue\ntrue\ntrue\n"
TESTS = Path(__file__).resolve().parents[1]


def check_indexing(compiler, work):
    # Exercise a call below a live value, constant slice accessors, and
    # both sides of the 12-bit scaled load/store immediate limit.
    source = work / "index.lm"
    binary = work / "index"
    prefix = """function second(a: i64[]): i64 { return a[1]; }
function byteAt(a: u8[]): u8 { return a[1]; }
function index(): i64 { return 3; }
function write(a: i64[], n: i64, v: i64) { a[n] = v; }
function read(a: i64[], n: i64): i64 { return a[n]; }
function combine(a: i64[], b: u8[]): i64 { return second(a) + byteAt(b); }
function main() {
    let a: i64[4097] = [0; 4097];
    let b: u8[2] = [0; 2];
    a[1] = 41;
    b[1] = 255;
    a[index()] = 1 + second(a);
    a[4095] = read(a, 3);
    a[4096] = a[4095] + second(a);
    println(combine(a, b));
    println(a[4095]);
    println(a[4096]);
"""
    for extra in ("", "let tiny: i64[1] = [0; 1]; println(combine(tiny, b));",
                  "let tiny: u8[1] = [0; 1]; println(combine(a, tiny));",
                  "write(a, -1, 17);", "println(read(a, 4097));"):
        source.write_text(prefix + extra + "}\n")
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", *flags, "--target", "linux-arm64", source, "-o", binary],
                           check=True, timeout=15, stdout=subprocess.DEVNULL)
            result = subprocess.run(["qemu-aarch64", binary], capture_output=True, timeout=10)
            assert result.returncode == (101 if extra else 0), (extra, flags, result)
            assert result.stdout.splitlines()[:3] == [b"296", b"42", b"83"], (extra, flags, result)


def check(dist, work):
    if shutil.which("qemu-aarch64"):
        check_indexing(dist / "luma-linux-x86_64", work)
    source = work / "wide.lm"
    source.write_text(PROGRAM)
    hosts = (("x86_64", None), ("arm64", "qemu-aarch64"), ("riscv64", "qemu-riscv64"),
             ("x86", "qemu-i386"), ("arm32", "qemu-arm"), ("riscv32", "qemu-riscv32"))
    for arch, runner in hosts:
        if runner and not shutil.which(runner):
            continue
        compiler = dist / f"luma-linux-{arch}"
        prefix = [runner] if runner else []
        for target in ("linux-arm64", "macos-arm64", "windows-arm64"):
            binary = work / f"{arch}-{target}"
            subprocess.run([*prefix, compiler, "build", "--target", target, source, "-o", binary],
                           check=True, timeout=15, stdout=subprocess.DEVNULL)
            data = binary.read_bytes()
            if target == "linux-arm64":
                assert data[:4] == b"\x7fELF" and struct.unpack_from("<H", data, 18)[0] == 183, (arch, target, data[:20])
                if shutil.which("qemu-aarch64"):
                    output = subprocess.check_output(["qemu-aarch64", binary], timeout=10)
                    assert output == EXPECTED, (arch, output)
            elif target == "macos-arm64":
                assert struct.unpack_from("<II", data) == (0xFEEDFACF, 0x0100000C), (arch, target, data[:8])
            else:
                offset, = struct.unpack_from("<I", data, 60)
                assert data[:2] == b"MZ" and data[offset:offset + 6] == b"PE\0\0\x64\xaa", (arch, target, data[:2], data[offset:offset + 6])
        if shutil.which("qemu-aarch64"):
            for case in ("selfhost/arm64_loops", "run/contextual_names", "run/expression_calls"):
                src = TESTS / (case + ".lm")
                binary = work / f"{arch}-{src.stem}"
                subprocess.run([*prefix, compiler, "build", "--target", "linux-arm64", src, "-o", binary],
                               check=True, timeout=15, stdout=subprocess.DEVNULL)
                output = subprocess.check_output(["qemu-aarch64", binary], timeout=10)
                assert output == src.with_suffix(".out").read_bytes(), (arch, case, output)
        print(f"PASS linux-{arch} bootstrap built all three ARM64 targets")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp))
