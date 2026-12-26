"""Exercise the Linux x86_64 driver's target and output-mode decisions."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "app.lm"
        output = root / "out"
        source.write_text("function main() { println(42); }\n")
        (root / "tests.lm").write_text("@test\nfunction test_ok() { assert(true); }\n")

        def run(*args, status=0, error=""):
            result = subprocess.run([compiler, *args], cwd=root, capture_output=True,
                                    text=True, timeout=15)
            if result.returncode != status or error not in result.stderr:
                raise AssertionError(f"{args}: exit {result.returncode}, "
                                     f"stdout={result.stdout!r} stderr={result.stderr!r}")
            return result.stdout

        # Check the resolved target before starting a test process.
        assert "1 passed" in run("test", "tests.lm")
        for target in ("windows-x86_64", "uefi", "obj"):
            assert not run("test", "tests.lm", "--target", target, status=1, error="cannot run")

        output.write_bytes(b"keep this output")
        for flags in (["--lib", "--obj"], ["-c", "--lib"], ["--lib", "--target", "obj"]):
            run("build", source, *flags, "-o", output, status=2, error="--lib")
        run("run", "--lib", source, status=2, error="--lib")
        run("test", "--lib", "tests.lm", status=2, error="--lib")
        for flags in (["--target", "windows-x86_64", "--lib"], ["--target", "linux-arm64", "-lm"]):
            run("build", source, *flags, "-o", output, status=1, error="native linking")
        run("build", source, *(["-lm"] * 64), "--lib", "-o", output,
            status=2, error="too many native")
        assert output.read_bytes() == b"keep this output"

        if not shutil.which("cc"):
            return
        math = Path(__file__).resolve().parents[2] / "examples/scripts/ffi_math.lm"
        expected = "hypot(3, 4) = 5\nsqrt(144)   = 12\nsin^2+cos^2 = 1\n"
        for directive, flags in (("", ["--target", "x86_64"]), ('@target("x86_64")\n', [])):
            source.write_text(directive + math.read_text())
            run("build", source, *flags, "-lm", "-o", output)
            assert subprocess.check_output([output], cwd=root, text=True, timeout=15) == expected
            assert run("run", source, *flags, "-lm") == expected
            assert run(source, *flags, "-lm") == expected

        run("new", "libdemo", "--template", "lib")
        root = root / "libdemo"
        run("build")
        run("build", "--lib", "--target", "x86_64")
        assert (root / "build/debug/libdemo.so").read_bytes()[:4] == b"\x7fELF"
        assert subprocess.check_output([root / "build/debug/libdemo"], text=True, timeout=15) == "42\n"


if __name__ == "__main__":
    main()
