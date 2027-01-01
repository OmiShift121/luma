"""Test assembly compiler expression grouping across both optimizer table sizes."""

from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "operators.lm"
        exe = Path(tmp) / "app"
        # Include main in the count. Reference the last function to exercise
        # the end of the argument propagation and inline tables.
        for functions, locals_ in [(2, 2), (127, 2), (128, 2), (129, 2),
                                   (2, 255), (2, 256), (2, 257)]:
            defs = "".join(f"function f{i}(): i64 {{ return {i}; }}\n"
                           for i in range(1, functions))
            bindings = "".join(f"    const v{i} = {i};\n" for i in range(locals_))
            source.write_text(defs + "function main() {\n" + bindings + f"""
    println(f{functions-1}() + v{locals_-1});
    println(1 << 1 + 2 | 7 ^ 3 & 1);
    println(7 | 4 ^ 3 & 1);
    println(3 < 4 == 9 >= 9 && 8 > 2 || false);
}}
""")
            expected = f"{functions + locals_ - 2}\n14\n7\ntrue\n".encode()
            for flags in ([], ["--release"]):
                subprocess.run([compiler, "build", *flags, source, "-o", exe],
                               check=True, stdout=subprocess.DEVNULL, timeout=15)
                actual = subprocess.check_output([exe], timeout=10)
                if actual != expected:
                    raise AssertionError((functions, locals_, flags, actual, expected))


if __name__ == "__main__":
    main()
