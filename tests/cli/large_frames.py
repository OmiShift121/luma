"""Check stack slots on both sides of the register allocation limit."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check(compiler):
    runner = shutil.which("qemu-aarch64")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "locals.lm"
        # Keep the early and late locals live at once. The array needs
        # a different stack slot and belongs to a later frame layout pass.
        source.write_text(
            "function main() {\n"
            + "".join(f"    let v{i} = {i};\n" for i in range(513))
            + "    let pair = [v256, v512];\n"
            + "    let items: Vec<i64> = Vec.new();\n"
            + "    items.push(pair[1]);\n"
            + "    let total = pair[0] + items[0];\n"
            + "".join(f"    total = total + v{i};\n" for i in range(513))
            + "    println(total);\n}\n"
        )
        for target in ("x86_64", "linux-arm64", "macos-arm64", "windows-arm64",
                       "macos-x86_64", "windows-x86_64"):
            for flags in ([], ["--release"]):
                command = [compiler, "build", "--target", target, "--single-core",
                           *flags, source, "-o", root / "app"]
                subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
                expected = (root / "app").read_bytes()
                subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
                if (root / "app").read_bytes() != expected:
                    raise AssertionError(f"inconsistent {target} output with {flags}")
                if target == "x86_64" or (target == "linux-arm64" and runner):
                    prefix = [] if target == "x86_64" else [runner]
                    result = subprocess.check_output([*prefix, root / "app"], timeout=10)
                    if result != f"{sum(range(513)) + 256 + 512}\n".encode():
                        raise AssertionError(result)


if __name__ == "__main__":
    check(sys.argv[1])
