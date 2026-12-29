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
    varied_gets(proc, address, pipelined=False)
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


def batch(peer, count):
    expected = (b"HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Type: application/json\r\n"
                b"Content-Length: 12\r\n\r\n" + BODY) * count
    data = bytearray()
    while len(data) < len(expected):
        chunk = peer.recv(len(expected) - len(data))
        assert chunk
        data.extend(chunk)
    assert data == expected


def varied_gets(proc, address, pipelined):
    # Change values at fixed offsets, then move later fields by varying lengths.
    requests = []
    for i, width in enumerate((8, 8, 8, 31, 32, 33, 16, 64, 128, 960, 960, 8)):
        path = "/" if i % 4 == 3 else "/health"
        host = ("Host", "HOST", "hOsT", "host")[i % 4]
        requests.append((
            f"GET {path} HTTP/1.1\r\n{host}: edge{i % 3}.example:8080\r\n"
            f"X-Trace: node:{i:0{width}x}\r\nUser-Agent: monitor/1.{i}\r\n"
            "Accept: application/json\r\nConnection: keep-alive\r\n\r\n"
        ).encode("ascii"))

    with connect(proc, address) as peer:
        if pipelined:
            # Wait for the first replies while the next field is incomplete.
            first, rest = requests[:4], b"".join(requests[4:])
            cut = rest.index(b"node:") + len(b"node:")
            peer.sendall(b"".join(first) + rest[:cut])
            batch(peer, len(first))
            peer.sendall(rest[cut:] + CLOSE)
            batch(peer, len(requests) - len(first))
        else:
            for request in requests:
                cut = request.index(b".example")
                peer.sendall(request[:cut])
                time.sleep(0.01)
                peer.sendall(request[cut:])
                response(peer, keep=True)
            peer.sendall(CLOSE)
        response(peer)


def pipeline(proc, address):
    varied_gets(proc, address, pipelined=True)
    implicit = GET + b"\r\n"
    other = b"GET / HTTP/1.1\r\nHost: example\r\nX-Trace: a:b\r\n\r\n"
    with connect(proc, address) as peer:
        # Cross both the reply batch limit and the read buffer boundary.
        peer.sendall(KEEP * 150 + implicit + other + CLOSE)
        batch(peer, 152)
        response(peer)
    # Reuse a validated request across reads. A change in a later header
    # must still be checked after the first value change was accepted.
    with connect(proc, address) as peer:
        changed = KEEP.replace(b"localhost", b"otherhost")
        for request in (KEEP, KEEP, changed):
            peer.sendall(request)
            batch(peer, 1)
        peer.sendall(changed.replace(b"Keep-Alive", b"not-a-mode"))
        response(peer, status=400)
    with connect(proc, address) as peer:
        peer.sendall(KEEP)
        batch(peer, 1)
        peer.sendall(KEEP[:10])
        time.sleep(0.01)
        peer.sendall(KEEP[10:] + CLOSE)
        batch(peer, 1)
        response(peer)
    with connect(proc, address) as peer:
        # Fill both halves of the per-socket slot. A fragmented header
        # reclaims all of it, invalidating both saved requests.
        pad = GET + b"X: "
        small = pad + b"a" * (1024 - len(pad) - 4) + b"\r\n\r\n"
        big = pad + b"b" * (2048 - len(pad) - 4) + b"\r\n\r\n"
        for request in (small, other, small, other):
            peer.sendall(request)
            batch(peer, 1)
        peer.sendall(big[:-1])
        time.sleep(0.01)
        peer.sendall(big[-1:] + other + small + other + small)
        batch(peer, 5)
        peer.sendall((KEEP + other) * 2 + KEEP.replace(b"Host", b"Post"))
        batch(peer, 4)
        response(peer, status=400)
    for tail in (1, 2, 3, 17):
        with connect(proc, address) as peer, connect(proc, address) as fast:
            peer.sendall(implicit + KEEP[:-tail])
            batch(peer, 1)
            fast.sendall(other * 2 + CLOSE)
            batch(fast, 2)
            response(fast)
            peer.sendall(KEEP[-tail:] + KEEP * 2 + CLOSE)
            batch(peer, 3)
            response(peer)
    prefix = GET + b"X: "
    full = prefix + b"a" * (2048 - len(prefix) - 4) + b"\r\n\r\n"
    with connect(proc, address) as peer:
        peer.sendall(full + full + CLOSE + KEEP)
        batch(peer, 2)
        response(peer)
    for tail, status in [
        (KEEP.replace(b"health", b"bogus!"), 400),
        (KEEP.replace(b"GET", b"PUT"), 400),
        (KEEP.replace(b"Host", b"Post"), 400),
        (KEEP.replace(b"localhost", b" " * 9), 400),
        (KEEP.replace(b"Keep-Alive", b"not-a-mode"), 400),
        (KEEP.replace(b"\r\nc", b"\rXc"), 400),
        (GET + b"hOst: other\r\n\r\n", 400),
        (GET + b"Content-Length: 0\r\n\r\n", 400),
        (GET + b"Transfer-Encoding: chunked\r\n\r\n", 400),
        (GET + b"Connection: close\r\nConnection: close\r\n\r\n", 400),
        (full.replace(b"X: ", b"X: b"), 431),
        (b"x" * 3000, 431),
    ]:
        with connect(proc, address) as peer:
            peer.sendall(KEEP * 2 + tail + KEEP)
            batch(peer, 2)
            response(peer, status=status)
    with connect(proc, address) as peer:
        peer.sendall(KEEP + full[:-1])
        batch(peer, 1)
        peer.sendall(b"b\r\n\r\n")
        response(peer, status=431)

    # Compare the same request alone (always parsed) and after a valid GET.
    # Cover every byte, including separators and the LF after a field value.
    original = GET + b"X-Trace: a:b\r\ncONNEction: Keep-Alive\r\n\r\n"
    for i in range(len(original)):
        for replacement in (b"!", b"\x00", b" "):
            request = original[:i] + replacement + original[i + 1:] + CLOSE
            with connect(proc, address) as peer:
                peer.sendall(request)
                expected = b"".join(iter(lambda: peer.recv(1024), b""))
            with connect(proc, address) as peer:
                peer.sendall(original + request)
                batch(peer, 1)
                actual = b"".join(iter(lambda: peer.recv(1024), b""))
            assert actual == expected, (i, replacement, expected, actual)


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
        for check, flags in ((exercise, []), (pipeline, ["--pipeline"])):
            with subprocess.Popen([*runner, exe, str(address[1]), *flags], cwd=tmp) as proc:
                try:
                    check(proc, address)
                    assert proc.poll() is None
                finally:
                    proc.terminate()
        for flags in (["--pipeline", "--state-dir", tmp], ["--state-dir", tmp, "--pipeline"]):
            result = subprocess.run([*runner, exe, str(address[1]), *flags], cwd=tmp, timeout=5)
            assert result.returncode == 2


if __name__ == "__main__":
    main()
