"""Exercise real glibc and musl toolchains for the Linux x86-64 driver."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--glibc-static-dir", type=Path, help="for split libc.a packages")
    args = parser.parse_args()
    compiler = args.compiler.resolve()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        program = root / "example.lm"
        program.write_text('extern "C" function strlen(text: str): i64;\n'
                           'function main() { unsafe { println(strlen("native")); } }\n')
        for libc, loader in (("glibc", "ld-linux-x86-64"), ("musl", "ld-musl-x86_64")):
            for static in (False, True):
                output = root / f"{libc}-{static}"
                flags = ["--static"] if static else []
                if not static and libc == "glibc":
                    flags.append("--sysroot=/")
                if static and libc == "glibc" and args.glibc_static_dir:
                    flags.append(f"-L{args.glibc_static_dir.resolve()}")
                subprocess.run([compiler, "build", program, "--release", "--libc", libc,
                                *flags, "-o", output], check=True, timeout=30, cwd=root)
                headers = subprocess.check_output(["readelf", "-Wl", output], text=True)
                assert ("INTERP" not in headers) if static else loader in headers, headers
                assert subprocess.check_output([output], timeout=5) == b"6\n"


if __name__ == "__main__":
    main()
