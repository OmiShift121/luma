"""Exercise ARM64 string optimizations and compare with byte-level results."""

from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


def fold(text, seed):
    for byte in text.encode():
        seed = (seed * 3 + (byte + 32 if 65 <= byte <= 90 else byte)) & 127
    return seed


def check_hash(check):
    source = """function fold(text: str, seed: i64, first: i64, last: i64): i64 {
    let value = seed;
    for (const i of first..last) {
        let c = text[i] as i64;
        if (c >= 65 && c <= 90) { c += 32; }
        value = (value * 3 + c) & 127;
    }
    return value;
}
function main() {
"""

    def program(calls):
        return source + "".join(f"    println(fold({call}));\n" for call in calls) + "}\n"

    calls, expected = [], []
    for text in ("", "A", "AZ", "ABC", "@AZ[", "éAกz", "abcDEF123"):
        for seed in (0, -1, 2**31, -(2**40), (2**63 - 1 - 255) // 3):
            calls.append(f'"{text}", {seed}, 0, {len(text.encode())}')
            expected.append(str(fold(text, seed)))
    check(program(calls), expected, unrolled=True)

    # An invalid first index precedes overflow, which precedes a later
    # out-of-bounds access. The failing index can be greater than len.
    check(program(['"A", i64.MAX, 3, 4']), error="index 3, length 1")
    check(program(['"A", i64.MAX, -1, 0']), error="index -1, length 1")
    check(program(['"A", 7, 0, 2']), error="index 1, length 1")
    mul = program(['"ABCD", i64.MIN, 0, 4'])
    add = program(['"A", 3074457345618258602, 0, 2'])
    check(mul, error="integer overflow", column=24)
    check(add, error="integer overflow", column=28)
    check(mul.replace(" + c", " +% c"), error="integer overflow", column=24)
    check(add.replace(" * 3", " *% 3"), error="integer overflow", column=29)
    inputs = program(['"A", i64.MAX, 0, 0', '"ABCD", i64.MIN, 0, 4',
                      '"A", 3074457345618258602, 0, 1'])
    expected = [str(2**63 - 1), str(fold("ABCD", -(2**63))), "95"]
    check(inputs.replace(" * 3 + c", " *% 3 +% c"), expected)
    check(inputs, expected, unchecked=True)


def main():
    native = platform.machine() in ("arm64", "aarch64")
    target = "macos-arm64" if native and sys.platform == "darwin" else "linux-arm64"
    runner = [] if native else ["qemu-aarch64"]
    if runner and not shutil.which(runner[0]):
        print("SKIP ARM64 execution requires qemu-aarch64 or an ARM64 host")
        return
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "strings.lm"
        binary = Path(tmp) / "strings"

        def check(source, expected=None, *, error=None, column=None, unchecked=False, unrolled=False):
            path.write_text(source, encoding="utf-8")
            for flags in ([], ["--release"]):
                cmd = [sys.argv[1], "build", "--target", target, *flags, path, "-o", binary]
                if unchecked:
                    cmd.append("--no-overflow-checks")
                subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, timeout=20)
                if unrolled:
                    # ldr w0, [x9], #4 marks the four-byte hash loop.
                    assert bytes.fromhex("204540b8") in binary.read_bytes(), "missing unrolled hash"
                result = subprocess.run([*runner, binary], text=True, capture_output=True, timeout=10)
                if error:
                    assert result.returncode == 101 and error in result.stderr, result
                    if column and not flags:
                        assert f"strings.lm:6:{column}" in result.stderr, result
                else:
                    assert result.returncode == 0, result
                    assert result.stdout.splitlines() == expected, (result.stdout, expected)

        check_hash(check)


if __name__ == "__main__":
    main()
