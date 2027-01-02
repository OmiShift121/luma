#!/usr/bin/env python3
"""Build, run, build to the same path and run again while another process has the file open.

macOS keeps the signature of a file in use, so overwriting it breaks the new program.
File sharing, backup tools and editors all hold files like this.
"""
import mmap
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as folder:
        tmp = Path(folder)
        source, program, link = tmp / "a.lm", tmp / "a", tmp / "link"

        def build(text, output):
            # Regular expressions bring enough code for several pages.
            source.write_text('import * as os from "os";\nimport * as regex from "regex";\n'
                              f'function main() {{ println("{text}"); if (regex.test("^x+$", os.argStr(1))) {{ println("x"); }} }}\n')
            subprocess.run([compiler, "build", source, "-o", output], check=True, capture_output=True)

        def run(path):
            return subprocess.run([path], capture_output=True, timeout=5, text=True).stdout

        held = []
        for text in ("first", "first", "second", "second"):
            build(text, program)
            assert run(program) == text + "\n", text
            if sys.platform == "darwin":        # Linux refuses to change a mapped executable
                with open(program, "rb") as file:
                    held.append(mmap.mmap(file.fileno(), 0, prot=mmap.PROT_READ))
                    sum(held[-1][::4096])
        if sys.platform == "darwin":
            assert program.stat().st_size > 20000, "too small to show the problem"
        link.symlink_to(program)
        build("through a link", link)
        assert link.is_symlink()
        assert program.read_bytes() == link.read_bytes()
        readonly = tmp / "readonly"
        build("old", readonly)
        readonly.chmod(0o555)
        source.write_text('function main() { println("new"); }\n')
        refused = subprocess.run([compiler, "build", source, "-o", readonly], capture_output=True)
        assert refused.returncode != 0 or __import__("os").geteuid() == 0
    print("PASS rebuilt programs run")


if __name__ == "__main__":
    main()
