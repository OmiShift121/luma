"""Boot a disposable image and check COM1, VGA text cells and rendered pixels."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

BANNER = b"Luma kernel ready"


def command(proc, name, **args):
    message = {"execute": name, "arguments": args}
    proc.stdin.write(json.dumps(message) + "\n")
    proc.stdin.flush()
    while True:
        reply = json.loads(proc.stdout.readline())
        if "event" not in reply:
            assert "return" in reply, reply
            return


def check(qemu, image, root):
    serial = root / "serial"
    cells = root / "cells"
    screen = root / "screen.ppm"
    with subprocess.Popen([qemu, "-snapshot", "-drive", f"format=raw,if=ide,file={image}",
                           "-boot", "c", "-no-reboot", "-display", "none", "-nic", "none",
                           "-serial", f"file:{serial}", "-qmp", "stdio"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        try:
            assert "QMP" in json.loads(proc.stdout.readline())
            command(proc, "qmp_capabilities")
            deadline = time.monotonic() + 10
            while proc.poll() is None and time.monotonic() < deadline:
                if serial.exists() and serial.read_bytes().endswith(b"\n"):
                    break
                time.sleep(0.05)
            assert serial.read_bytes() == BANNER + b"\r\n", serial.read_bytes()
            command(proc, "pmemsave", val=0xb8000, size=len(BANNER) * 2, filename=str(cells))
            assert cells.read_bytes() == b"".join(bytes([ch, 11]) for ch in BANNER)
            command(proc, "screendump", filename=str(screen))
            fmt, geometry, depth, pixels = screen.read_bytes().split(b"\n", 3)
            width, height = map(int, geometry.split())
            assert fmt == b"P6" and depth == b"255" and len(pixels) == width * height * 3
            # The bright cyan message occupies the first of 25 text rows.
            row = pixels[:width * (height // 25) * 3]
            assert any(g > r and b > r for r, g, b in zip(row[::3], row[1::3], row[2::3]))
            command(proc, "quit")
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.kill()


with tempfile.TemporaryDirectory() as tmp:
    check(sys.argv[1], sys.argv[2], Path(tmp))
