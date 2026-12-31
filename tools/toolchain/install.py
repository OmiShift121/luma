"""Install one Luma compiler from a release pinned in this checkout."""

import argparse
import hashlib
import http.client
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import urllib.request


HERE = Path(__file__).resolve().parent
RELEASES = "https://github.com/luma-lang/luma/releases/download"
MAX_BYTES = 32 * 1024 * 1024
X64 = ("x86_64", "amd64", "x64")
X86 = ("x86", "i386", "i486", "i586", "i686")
ARM64 = ("aarch64", "arm64")
HOSTS = {
    "Darwin": {"macos-x86_64": X64, "macos-arm64": ARM64},
    "Linux": {
        "linux-x86_64": X64, "linux-x86": X86, "linux-arm64": ARM64,
        "linux-arm32": ("armv7l", "armv8l", "arm32"),
        "linux-riscv32": ("riscv32",), "linux-riscv64": ("riscv64",),
    },
    "Windows": {
        "windows-x86_64": X64, "windows-x86": X86, "windows-arm64": ARM64,
        "windows-arm32": ("arm", "arm32", "armv7"),
    },
}


def darwin_x64_host():
    # The sysctl executable can run natively even when Python is translated.
    # A positive answer from either probe identifies Apple Silicon.
    intel = True
    for key in ("sysctl.proc_translated", "hw.optional.arm64"):
        try:
            value = subprocess.check_output(
                ["/usr/sbin/sysctl", "-in", key], stderr=subprocess.DEVNULL, timeout=3
            ).strip()
        except (OSError, subprocess.SubprocessError):
            intel = False
            continue
        if value == b"1":
            return "macos-arm64"
        if value not in (b"", b"0"):  # -i ignores a key missing on Intel.
            intel = False
    if intel:
        return "macos-x86_64"
    raise ValueError("cannot identify this Mac; use --list and specify a compiler host")


def windows_machine():
    # Emulated x64 Python can report AMD64 without PROCESSOR_ARCHITEW6432.
    try:
        import ctypes
        query = ctypes.WinDLL("kernel32").IsWow64Process2
        word = ctypes.c_ushort
        query.argtypes = (ctypes.c_void_p, ctypes.POINTER(word), ctypes.POINTER(word))
        process, native = word(), word()
        # -1 is the current process pseudo-handle. The default return type is BOOL (int).
        if query(-1, ctypes.byref(process), ctypes.byref(native)):
            machines = {0x014C: "x86", 0x8664: "amd64", 0x01C4: "arm", 0xAA64: "arm64"}
            return machines.get(native.value, f"0x{native.value:04x}")
    except (ImportError, AttributeError, OSError):
        pass
    return os.environ.get("PROCESSOR_ARCHITEW6432") or platform.machine()


def native_host():
    system = platform.system()
    machine = windows_machine() if system == "Windows" else platform.machine()
    if sys.byteorder == "little":
        for host, aliases in HOSTS.get(system, {}).items():
            if machine.lower() in aliases:
                return darwin_x64_host() if host == "macos-x86_64" else host
    raise ValueError(f"unsupported native host {system}/{machine} ({sys.byteorder}-endian); "
                     "use --list and specify a compiler host")


def assets(version):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("expected a release number such as 0.10.11")
    path = HERE / f"{version}.sha256"
    if not path.is_file():
        raise ValueError(f"no checksums for Luma {version} in this checkout")
    result = {}
    for line in path.read_text(encoding="ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  (luma-([a-z]+-[a-z0-9_]+)(?:\.exe)?)", line)
        if not match or match[3] in result or match[2].endswith(".exe") != match[3].startswith("windows-"):
            raise ValueError(f"invalid or duplicate compiler in {path.name}")
        digest, name, target = match.groups()
        result[target] = name, digest
    if not result:
        raise ValueError(f"empty release manifest {path.name}")
    return result


def read_verified(stream, digest):
    data = stream.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("compiler failed SHA-256 verification")
    return data


def install(version, target, directory, offline=None):
    table = assets(version)
    if target not in table:
        raise ValueError(f"no {target} compiler for Luma {version}")
    name, digest = table[target]
    destination = directory / ("luma.exe" if name.endswith(".exe") else "luma")
    if os.path.lexists(destination):
        raise FileExistsError(f"{destination} already exists, choose another directory")
    if offline is None:
        url = f"{RELEASES}/v{version}/{name}"
        with urllib.request.urlopen(url, timeout=30) as response:
            data = read_verified(response, digest)
    else:
        with (offline / name).open("rb") as source:
            data = read_verified(source, digest)

    directory.mkdir(parents=True, exist_ok=True)
    # Publish the completed file without replacing a file created during the download.
    with tempfile.TemporaryDirectory(dir=directory) as stage:
        binary = Path(stage) / destination.name
        binary.write_bytes(data)
        binary.chmod(0o755)
        os.link(binary, destination)
    return destination


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="release number, for example 0.10.11")
    parser.add_argument("target", nargs="?",
                        help="compiler host, e.g. linux-x86_64 (default: native)")
    parser.add_argument("--list", action="store_true", help="list available hosts offline")
    parser.add_argument("--into", type=Path, help="directory to receive luma or luma.exe")
    parser.add_argument("--offline", type=Path, metavar="DIR", help="read a release asset from DIR")
    args = parser.parse_args()
    try:
        if args.list:
            if args.target or args.into or args.offline:
                parser.error("--list takes only the version")
            print("\n".join(assets(args.version)))
        else:
            if not args.into:
                parser.error("specify --into DIR or use --list")
            target = args.target
            if target in (None, "native"):
                target = native_host()
                if not target.endswith("-x86_64"):
                    warning = f"warning: {target} is self-hosted and supports a smaller language subset."
                    if target == "macos-arm64":
                        warning += " For the full compiler under Rosetta, specify macos-x86_64."
                    print(warning, file=sys.stderr)
            print(install(args.version, target, args.into, args.offline))
    except (ValueError, OSError, http.client.HTTPException) as exc:
        parser.exit(1, f"install: {exc}\n")


if __name__ == "__main__":
    main()
