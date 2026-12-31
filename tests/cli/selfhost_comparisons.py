"""Exercise x86 bootstrap comparison branches and signed integer division."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check_division(target, runner, src, out):
    bits = 64 if target == "linux-x86_64" else 32
    values = [-(1 << (bits - 1)), -65537, -17, -2, -1, 0, 1, 2, 17, 65537, (1 << (bits - 1)) - 1]
    for divisors, optimized in (([1 << k for k in range(31)], True), ([3, -2, -17], False)):
        program = ["function test(x: i64) {"]
        for divisor in divisors:
            program.extend([f"    println(x / {divisor});", f"    println(x % {divisor});"])
        program.extend(["}", "function main() {", *(f"    test({x});" for x in values), "}"])
        src.write_text("\n".join(program) + "\n")
        subprocess.run([sys.argv[1], "build", "--target", target, src, "-o", out],
                       check=True, capture_output=True, timeout=10)
        data = subprocess.check_output([*runner, out], text=True, timeout=5)
        expected = []
        for x in values:
            for d in divisors:
                q = abs(x) // abs(d)
                if (x < 0) != (d < 0):
                    q = -q
                expected.extend((q, x - q * d))
        assert list(map(int, data.splitlines())) == expected, target
        assert (b"\xf7\xf9" not in out.read_bytes()) == optimized, (target, divisors)

    src.write_text("function main() { println(9 / 0); }")
    subprocess.run([sys.argv[1], "build", "--target", target, src, "-o", out],
                   check=True, capture_output=True, timeout=10)
    assert subprocess.run([*runner, out], capture_output=True, timeout=5).returncode == 101


def main():
    operators = ("==", "!=", "<", "<=", ">", ">=")
    cases = [(-3, 4), (0, 0), (7, -1), (-2, -2), (-1, 0)]
    program = ["function compare(a: i64, b: i64) {", "    let mask = 0;"]
    for i, op in enumerate(operators):
        program.append(f"    if (a {op} b) {{ mask += {1 << i}; }}")
        program.append(f"    println(a {op} b);")
    program.extend(["    println(mask);", "}", "function main() {"])
    expected = []
    for a, b in cases:
        program.append(f"    compare({a}, {b});")
        row = [a == b, a != b, a < b, a <= b, a > b, a >= b]
        expected.extend(str(x).lower() for x in row)
        expected.append(str(sum(1 << i for i, value in enumerate(row) if value)))
    program.append("}")
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp) / "compare.lm", Path(tmp) / "compare"
        for target, runner in (("linux-x86_64", []), ("linux-x86", ["qemu-i386"])):
            src.write_text("\n".join(program) + "\n")
            subprocess.run([sys.argv[1], "build", "--target", target, src, "-o", out],
                           check=True, capture_output=True, timeout=10)
            if not runner or shutil.which(runner[0]):
                got = subprocess.check_output([*runner, out], text=True, timeout=5)
                assert got.splitlines() == expected, (target, got)
            # cmp (e)ax, (e)cx followed immediately by the inverse Jcc.
            image = out.read_bytes()
            for cc in (0x85, 0x84, 0x8D, 0x8F, 0x8E, 0x8C):
                assert bytes((0x39, 0xC8, 0x0F, cc)) in image, (target, hex(cc))
            if not runner or shutil.which(runner[0]):
                check_division(target, runner, src, out)


if __name__ == "__main__":
    main()
