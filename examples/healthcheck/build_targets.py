"""Cross-build Healthcheck with the full Linux compiler and check each executable header."""

import argparse
from pathlib import Path
import struct
import subprocess
import tempfile


PROJECT = Path(__file__).resolve().parent
TARGETS = {
    # Output name, Luma target, object format, machine ID.
    "linux-x86_64": ("x86_64", "ELF", 62),
    "linux-arm64": ("linux-arm64", "ELF", 183),
    "linux-riscv64": ("riscv64", "ELF", 243),
    "windows-x86_64": ("windows-x86_64", "PE", 0x8664),
    "windows-arm64": ("windows-arm64", "PE", 0xAA64),
    "macos-x86_64": ("macos-x86_64", "Mach-O", 0x01000007),
    "macos-arm64": ("macos-arm64", "Mach-O", 0x0100000C),
}


def machine(data, fmt):
    if fmt == "ELF" and data.startswith(b"\x7fELF\x02\x01"):
        return struct.unpack_from("<H", data, 18)[0]
    if fmt == "PE" and data.startswith(b"MZ"):
        offset = struct.unpack_from("<I", data, 60)[0]
        if data[offset:offset + 4] == b"PE\0\0":
            return struct.unpack_from("<H", data, offset + 4)[0]
    if fmt == "Mach-O" and data.startswith(b"\xcf\xfa\xed\xfe"):
        return struct.unpack_from("<I", data, 4)[0]
    return None


def build(compiler, output):
    for platform, (target, fmt, expected) in TARGETS.items():
        folder = output / platform
        folder.mkdir(parents=True, exist_ok=True)
        dest = folder / ("healthcheck.exe" if fmt == "PE" else "healthcheck")
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            binary = Path(tmp) / dest.name
            subprocess.run([compiler, "build", "--release", "--target", target,
                            PROJECT / "src/main.lm", "-o", binary], check=True,
                           stdout=subprocess.DEVNULL, timeout=30)
            data = binary.read_bytes()
            if machine(data, fmt) != expected:
                raise SystemExit(f"{platform} build has the wrong format or machine ID")
            binary.replace(dest)
        print(f"{platform:16} {fmt:7} {len(data):6} bytes  {dest}")
    print("Checked executable headers only. Run integration.py on each target to test behavior.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", default="luma", help="path to the full Luma compiler")
    parser.add_argument("--output", type=Path, default=PROJECT / "build/targets")
    args = parser.parse_args()
    build(args.luma, args.output)
