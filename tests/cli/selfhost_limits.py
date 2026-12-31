"""A bootstrap limit must not hang the checker or replace an existing output."""

import subprocess
import sys
import tempfile
from pathlib import Path


def arrays(n):
    return "".join(f"let a{i} = [1,2,3,4,5,6,7,8,9,10];" for i in range(n))


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, output = root / "large.lm", root / "app"
        output.write_bytes(b"unchanged")

        def reject(area, code, target="linux-x86_64", *, declarations=False, build_only=False):
            src.write_text(code + "function main() {}" if declarations else "function main() {" + code + "}")
            for mode in (["build"] if build_only else ["check", "build"]):
                result = subprocess.run([compiler, mode, "--target", target, src, "-o", output],
                                        cwd=root, text=True, capture_output=True, timeout=5)
                log = result.stdout + result.stderr
                assert result.returncode == 1 and "error[E0501]" in log and area in log, (area, result)
                assert output.read_bytes() == b"unchanged", (area, mode)

        reject("tokens", "let n = 0;" + "n += 1;" * 1600 + "println(n);")
        good = root / "small.lm"
        good.write_text("function main() { println(42); }")
        batch = subprocess.run([compiler, "check", "--batch"], cwd=root, text=True,
                               input="large.lm\nsmall.lm\n", capture_output=True, check=True, timeout=5)
        assert [s for s in batch.stdout.splitlines() if s in ("OK", "ERR")] == ["ERR", "OK"], batch
        empty = root / "empty.lm"
        empty.write_text("")
        for n in (15, 16):
            run = subprocess.run([compiler, "check", good, *([empty] * n)], cwd=root, text=True,
                                 capture_output=True, timeout=5)
            assert run.returncode == int(n == 16), run
            if n == 16:
                assert "E0501" in run.stdout and "input files" in run.stdout, run
        reject("string data", 'println("' + "x" * 8250 + '");')
        reject("symbols", "".join(f"let x{i} = 1;" for i in range(381)))
        reject("stack slots", "let values: i64[65535] = [0; 65535];")
        reject("functions", "".join(f"function f{i}() {{}}" for i in range(381)), declarations=True)
        reject("structs", "".join(f"struct S{i} {{ n: i64; }}" for i in range(61)), declarations=True)
        reject("fields", "struct S {" + "".join(f"f{i}: i64;" for i in range(251)) + "}", declarations=True)
        reject("labels", "println(" + "false || " * 525 + "true);")
        reject("instructions", arrays(170))
        reject("patches", "println(1);" * 1050, build_only=True)
        reject("machine code", "let n = 1;" + "n += n;" * 1400, "riscv64", build_only=True)
        reject("output", arrays(135), "macos-arm64", build_only=True)
        reject("boot sector", 'println("' + "x" * 505 + '");', "mbr", build_only=True)
        reject("expression", "println(" + "1 + (" * 150 + "2" + ")" * 150 + ");", "linux-arm64", build_only=True)


if __name__ == "__main__":
    main()
