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


def get(path, field=b""):
    return b"GET " + path + b" HTTP/1.1\r\nHost:x\r\n" + field + b"\r\n"


def reply(body, mime=b"text/plain"):
    return (b"HTTP/1.1 200 OK\r\nContent-Type: " + mime
            + b"\r\nContent-Length: " + str(len(body)).encode() + b"\r\n\r\n" + body)


def exchange(peer, request, expected):
    peer.sendall(request)
    data = bytearray()
    while len(data) < len(expected):
        part = peer.recv(len(expected) - len(data))
        assert part, (len(data), len(expected))
        data.extend(part)
    assert data == expected, (data[:128], expected[:128])


def check_requests(proc, address):
    hi = reply(b"Hi")
    json = reply(b'{"message":"Hello, World!"}', b"application/json")
    with connect(proc, address) as peer:
        # The first newline occupies a SIMD block without the terminator.
        exchange(peer, get(b"/") * 256, hi * 256)
        exchange(peer, get(b"/json") * 256, json * 256)
        exchange(peer, get(b"/id/42069"), reply(b"42069"))
        # Neither another field nor a longer token should end the connection.
        exchange(peer, get(b"/", b"Conspiracy: close\r\nConnection: closer\r\n"), hi)
        exchange(peer, get(b"/json", b"Connection:close\r\n"), json)
        assert peer.recv(1) == b""

    with connect(proc, address) as peer:
        exchange(peer, get(b"/", b"Connection:close\r\n") * 2, hi)
        assert peer.recv(1) == b""

    with connect(proc, address) as peer:
        # The requests fit in one read. Their replies span the output buffer.
        batch = (get(b"/") + get(b"/json")) * 500
        last = get(b"/id/9", b"cONNECTION: keep-alive,\tClOsE \r\n")
        exchange(peer, batch + last, (hi + json) * 500 + reply(b"9"))
        assert peer.recv(1) == b""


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
            check_requests(proc, address)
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
