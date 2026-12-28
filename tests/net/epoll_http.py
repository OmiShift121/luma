"""Exercise a Linux HTTP event loop with stalled and concurrent clients."""

import argparse
from contextlib import ExitStack
from pathlib import Path
import socket
import subprocess
import tempfile
import time

from readable import ROOT, connect

SOURCE = ROOT / "examples/http_epoll/main.lm"
GET = b"GET /health HTTP/1.1\r\nHost: localhost\r\n"
CLOSE = GET + b"Connection: close\r\n\r\n"
KEEP = GET + b"cONNEction: Keep-Alive\r\n\r\n"
BODY = b'{"ok":true}\n'


def response(peer, keep=False, status=200):
    data = b""
    while b"\r\n\r\n" not in data:
        block = peer.recv(1024)
        assert block and len(data) < 2048, data
        data += block
    headers, body = data.split(b"\r\n\r\n", 1)
    assert headers.startswith(f"HTTP/1.1 {status} ".encode()), headers
    connection = b"keep-alive" if keep else b"close"
    assert b"Connection: " + connection in headers, headers
    expected = BODY if status == 200 else b""
    assert f"Content-Length: {len(expected)}".encode() in headers
    while len(body) < len(expected):
        block = peer.recv(1024)
        assert block
        body += block
    assert body == expected, body
    if not keep:
        assert peer.recv(1) == b""


def exercise(proc, address):
    with connect(proc, address) as slow:
        slow.sendall(GET)
        with ExitStack() as stack:
            peers = [stack.enter_context(connect(proc, address)) for _ in range(128)]
            for peer in peers:
                peer.sendall(GET)
            for peer in reversed(peers):
                peer.sendall(b"\r\n")
            for peer in peers:
                response(peer)
        slow.sendall(b"\r\n")
        response(slow)
    with connect(proc, address) as peer:
        peer.sendall(KEEP[:-1])
        time.sleep(0.02)
        peer.sendall(KEEP[-1:])
        response(peer, keep=True)
        peer.sendall(CLOSE)
        response(peer)
    with connect(proc, address) as peer:
        for i in range(64):
            peer.sendall(KEEP)
            response(peer, keep=i < 63)
    # A ready request may have skipped epoll registration. Exercise every
    # split of the terminator after a keep-alive reply on that connection.
    for tail in (1, 2, 3):
        with connect(proc, address) as peer:
            peer.sendall(KEEP)
            response(peer, keep=True)
            peer.sendall(CLOSE[:-tail])
            time.sleep(0.01)
            peer.sendall(CLOSE[-tail:])
            response(peer)
    prefix = GET + b"X-Pad: "
    full = prefix + b"a" * (2048 - len(prefix) - 4) + b"\r\n\r\n"
    with connect(proc, address) as peer:
        peer.sendall(full[:-2])
        time.sleep(0.01)
        peer.sendall(full[-2:])
        response(peer)
    with connect(proc, address) as peer:
        peer.sendall(full[:1024])
        time.sleep(0.01)
        peer.sendall(b"a" * 1024)
        response(peer, status=431)
    # Disconnect partway through a header, then reuse the server's slots.
    with connect(proc, address) as peer:
        peer.sendall(GET[:-2])
    for request, status in [
        (full, 200),
        (GET + b"Content-Length: 2\r\n\r\n", 400),
        (GET + b"Transfer-Encoding: chunked\r\n\r\n", 400),
        (GET + b"Host: other\r\n\r\n", 400),
        (GET + b"X: a\x00b\r\n\r\n", 400),
        (b"GET / HTTP/1.1\r\n\r\n", 400),
        (b"x" * 2048, 431),
        (b"GET / HTTP/1.1\r\nHost: local\r\n\r\n", 200),
    ]:
        with connect(proc, address) as peer:
            peer.sendall(request)
            response(peer, status=status)
    with connect(proc, address) as peer:
        start = time.monotonic()
        peer.sendall(GET)
        time.sleep(1)
        peer.sendall(b"X: a")
        assert peer.recv(1) == b""
        assert 1.8 <= time.monotonic() - start < 2.9
    with connect(proc, address) as peer:
        peer.sendall(CLOSE)
        response(peer)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", type=Path)
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()
    build = [args.luma.resolve(), "build", "--release"]
    if args.target:
        build.extend(["--target", args.target])
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "health"
        subprocess.run([*build, SOURCE, "-o", exe], check=True, timeout=12)
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            address = probe.getsockname()
        runner = [args.runner] if args.runner else []
        with subprocess.Popen([*runner, exe, str(address[1])], cwd=tmp) as proc:
            try:
                exercise(proc, address)
                assert proc.poll() is None
            finally:
                proc.terminate()


if __name__ == "__main__":
    main()
