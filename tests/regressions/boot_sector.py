#!/usr/bin/env python3
"""A boot sector prints more than one line.

The print routine ended in a 32-bit return when the compiler was built on macOS, so the second line never
came. With qemu-system-i386 the image is started and its serial port read; the bytes are checked everywhere.

Usage: boot_sector.py COMPILER
"""
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="luma-boot-") as d:
        src, out = Path(d, "t.lm"), Path(d, "t.img")
        src.write_text('function main() { println("first"); println("second"); println("third"); }\n')
        r = subprocess.run([compiler, "build", str(src), "-o", str(out), "--target", "mbr"], capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"boot_sector: does not compile\n{r.stdout}{r.stderr}")
        image = out.read_bytes()
        if len(image) != 512 or image[510:] != b"\x55\xaa":
            sys.exit("boot_sector: not a boot sector")
        # out dx, al ; jmp to the start of the loop ; ret
        if b"\xee\xeb\xef\xc3" not in image:
            sys.exit("boot_sector: FAIL the print routine does not end in a 16-bit return")
        qemu = shutil.which("qemu-system-i386")
        if not qemu:
            print("boot_sector: PASS (bytes only; no qemu-system-i386)")
            return
        p = subprocess.Popen([qemu, "-drive", f"file={out},format=raw", "-display", "none", "-serial", "stdio", "-monitor", "none", "-no-reboot"],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        got, end = b"", time.time() + 40
        while time.time() < end and b"third" not in got:
            if select.select([p.stdout], [], [], 0.5)[0]:
                part = os.read(p.stdout.fileno(), 4096)
                if not part:
                    break
                got += part
        p.kill()
        p.wait()
        if [x.strip() for x in got.decode("latin-1").split("\n") if x.strip()][-3:] != ["first", "second", "third"]:
            sys.exit(f"boot_sector: FAIL printed {got!r}")
        print("boot_sector: PASS (started in QEMU)")


if __name__ == "__main__":
    main()
