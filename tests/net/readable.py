"""Socket readiness, slow HTTP headers, disconnects and graceful shutdown."""

import argparse
from pathlib import Path
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "examples/scripts/http_server.lm"


def connect(proc, address):
    deadline = time.monotonic() + 10
    while True:
        try:
            return socket.create_connection(address, timeout=4)
        except ConnectionRefusedError:
            if proc.poll() is not None or time.monotonic() >= deadline:
                raise
            time.sleep(0.02)


def serve(command, cwd):
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        address = probe.getsockname()
    stop = cwd / "stop"
    cmd = [*command, str(address[1]), "--timeout-ms", "750", "--stop-file", stop.name]
    with subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE) as proc:
        try:
            with connect(proc, address) as slow:
                start = time.monotonic()
                slow.sendall(b"GET / HTTP/1.1\r\n")
                time.sleep(0.45)
                slow.sendall(b"Host: localhost\r\n")
                reply = slow.recv(1024)
                assert reply.startswith(b"HTTP/1.1 408 "), reply
                assert time.monotonic() - start >= 0.65
            # An incomplete request followed by EOF must release the server.
            with connect(proc, address) as early:
                early.sendall(b"GET /")
            with connect(proc, address) as good:
                good.sendall(b"GET /health HTTP/1.1\r\nHost: localhost\r\n\r")
                time.sleep(0.05)
                stop.touch()
                good.sendall(b"\n")
                reply = b"".join(iter(lambda: good.recv(1024), b""))
                assert reply.startswith(b"HTTP/1.1 200 ") and reply.endswith(b'{"ok":true}\n'), reply
            proc.communicate(timeout=4)
            assert proc.returncode == 0, proc.returncode
        finally:
            if proc.poll() is None:
                proc.kill()
            stop.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", type=Path)
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()
    luma = args.luma.resolve()
    build = [luma, "build", "--release"]
    if args.target:
        build.extend(["--target", args.target])
    with tempfile.TemporaryDirectory() as tmp:
        cwd = Path(tmp)
        exe = cwd / "server.exe"
        cmd = [args.runner, exe] if args.runner else [exe]
        source = cwd / "wait.lm"
        for path in (ROOT / "tests/run/socket_wait.lm", SERVER):
            subprocess.run([*build, path, "-o", exe], check=True, stdout=subprocess.DEVNULL, timeout=12)
            if path != SERVER:
                assert subprocess.check_output(cmd, cwd=cwd, timeout=10).strip() == b"ok"
            else:
                serve(cmd, cwd)
        invalid = ROOT / "tests/diagnostics/socket_wait_fail.lm"
        result = subprocess.run([luma, "check", invalid], timeout=10, capture_output=True)
        assert result.returncode == 1 and b"E0401" in result.stderr, result
        source.write_text('import * as net from "net";\nnet.waitReadable(0, 10);\n')
        result = subprocess.run([luma, "check", "--target", "windows-arm64", source],
                                timeout=10, capture_output=True)
        assert result.returncode == 1 and b"E0501" in result.stderr, result


if __name__ == "__main__":
    main()
