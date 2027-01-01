"""Install one Luma compiler from a release pinned in this checkout."""

import argparse
import hashlib
import http.client
import os
from pathlib import Path
import re
import tempfile
import urllib.request


HERE = Path(__file__).resolve().parent
RELEASES = "https://github.com/luma-lang/luma/releases/download"
MAX_BYTES = 32 * 1024 * 1024


def assets(version):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("expected a release number such as 0.11.0")
    path = HERE / f"{version}.sha256"
    if not path.is_file():
        raise ValueError(f"no checksums for Luma {version} in this checkout")
    result = {}
    for line in path.read_text(encoding="ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  (luma-([a-z]+-[a-z0-9_]+)(?:\.exe)?)", line)
        if not match or match[2].endswith(".exe") != match[3].startswith("windows-"):
            raise ValueError(f"invalid or duplicate compiler in {path.name}")
        digest, name, target = match.groups()
        # The first 0.11.0 asset named macos-x86_64 was an ARM64
        # executable. Only use the verified Intel build for that host.
        if version == "0.11.0" and target == "macos-x86_64":
            raise ValueError("use the corrected 0.11.0 Intel Mac manifest")
        if version == "0.11.0" and target == "macos-intel":
            target = "macos-x86_64"
        if target in result:
            raise ValueError(f"invalid or duplicate compiler in {path.name}")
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
    parser.add_argument("version", help="release number, for example 0.11.0")
    parser.add_argument("target", nargs="?", help="compiler host, for example linux-x86_64")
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
            if not args.target or not args.into:
                parser.error("specify a target and --into DIR, or use --list")
            print(install(args.version, args.target, args.into, args.offline))
    except (ValueError, OSError, http.client.HTTPException) as exc:
        parser.exit(1, f"install: {exc}\n")


if __name__ == "__main__":
    main()
