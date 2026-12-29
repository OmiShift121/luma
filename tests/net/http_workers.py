"""Check fork results and the HTTP examples that start worker processes."""

import argparse
from pathlib import Path
import socket
import subprocess
import sys
import tempfile

from readable import ROOT, connect

FORK = r'''
import * as os from "os";

function main() {
    const child = os.fork();
    if (child < 0) { os.exit(2); }
    if (child == 0) {
        print("child " + os.pid().toString() + "\n");
        os.exit(0);
    }
    print("parent " + child.toString() + "\n");
}
'''


def check_fork(build, runner, tmp):
    source = tmp / "fork.lm"
    source.write_text(FORK, encoding="utf-8")
    exe = tmp / "fork"
    for flags in ([], ["--release"]):
        subprocess.run([*build, *flags, source, "-o", exe], check=True, timeout=15)
        # Each process writes a single line. Either one may finish first.
        lines = subprocess.check_output([*runner, exe], timeout=8).splitlines()
        assert len(lines) == 2, lines
        pids = dict(line.split() for line in lines)
        assert pids[b"parent"] == pids[b"child"] and int(pids[b"child"]) > 0, lines
    for target in ("windows-x86_64", "windows-arm64", "linux-kernel"):
        result = subprocess.run([build[0], "check", "--target", target, source],
                                capture_output=True, timeout=15)
        assert result.returncode > 0 and b"E0501" in result.stderr, (target, result)


def check_server(name, build, runner, tmp):
    exe = tmp / name
    source = ROOT / "examples" / name / "main.lm"
    subprocess.run([*build, "--release", "--single-core", source, "-o", exe],
                   check=True, timeout=15)
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        address = probe.getsockname()
    with subprocess.Popen([*runner, exe, str(address[1]), "1"], cwd=tmp) as proc:
        try:
            with connect(proc, address) as peer:
                # The first newline occupies a SIMD block without the terminator.
                for path, mime, body, count in (
                    (b"/", b"text/plain", b"Hi", 256),
                    (b"/json", b"application/json", b'{"message":"Hello, World!"}', 256),
                    (b"/id/42069", b"text/plain", b"42069", 1),
                ):
                    request = b"GET " + path + b" HTTP/1.1\r\nHost: localhost\r\n\r\n"
                    reply = (b"HTTP/1.1 200 OK\r\nContent-Type: " + mime
                             + b"\r\nContent-Length: " + str(len(body)).encode() + b"\r\n\r\n" + body)
                    peer.sendall(request * count)
                    expected = reply * count
                    data = bytearray()
                    while len(data) < len(expected):
                        part = peer.recv(len(expected) - len(data))
                        assert part, (name, path, len(data))
                        data.extend(part)
                    assert data == expected, (name, path, data[:128])
        finally:
            proc.terminate()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", type=Path)
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()
    build = [args.luma.resolve(), "build"]
    if args.target:
        build.extend(["--target", args.target])
    runner = [args.runner] if args.runner else []
    with tempfile.TemporaryDirectory() as tmp:
        check_fork(build, runner, Path(tmp))
        if sys.platform.startswith("linux"):
            for name in ("http_fast", "http_multi"):
                check_server(name, build, runner, Path(tmp))


if __name__ == "__main__":
    main()
