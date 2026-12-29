"""Check offline project creation and optionally run the published HTTP package."""

import argparse
import http.client
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import time


def check(luma, root, live):
    def run(cwd, *args):
        return subprocess.check_output([luma, *args], cwd=cwd, text=True, timeout=60)

    help_text = run(root, "help", "new")
    assert "http" in help_text, help_text
    output = run(root, "new", "local api", "--template", "http")
    assert "luma install" in output and "luma run" in output, output
    app = root / "local api"
    manifest = (app / "luma.toml").read_text()
    assert 'name = "local api"' in manifest
    assert '[dependencies]' in manifest
    assert 'http = { git = "https://github.com/luma-lang/library.git"' in manifest
    assert re.search(r'rev = "[a-f0-9]{40}", subdir = "network/http"', manifest)
    assert not (app / ".luma").exists() and not (app / "luma.lock").exists()
    main = app / "src/main.lm"
    source = main.read_text()
    assert 'from "http"' in source and "serve(8080," in source
    assert "test_invalid_port" in (app / "tests/basic.lm").read_text()
    run(app, "fmt", "--check")
    if not live:
        return

    run(app, "install")
    run(app, "install", "--locked", "--offline")
    run(app, "check")
    assert "test_invalid_port ... ok" in run(app, "test")
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    main.write_text(source.replace("8080", str(port)))
    run(app, "build", "--release")
    with subprocess.Popen([app / "build/release/local api"], cwd=app) as server:
        try:
            deadline = time.monotonic() + 5
            while True:
                try:
                    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
                    conn.connect()
                    break
                except ConnectionRefusedError:
                    if server.poll() is not None or time.monotonic() > deadline:
                        raise
                    time.sleep(0.02)
            for method, path, body, status, expected in [
                ("GET", "/", None, 200, b"Hello, Luma!\n"),
                ("GET", "/health?ready", None, 200, b'{"ok":true}\n'),
                ("HEAD", "/health", None, 200, b""),
                ("POST", "/echo", "สวัสดี".encode(), 200, "สวัสดี".encode()),
                ("GET", "/missing", None, 404, None),
            ]:
                conn.request(method, path, body)
                response = conn.getresponse()
                assert response.status == status, (method, path, response.status)
                data = response.read()
                assert expected is None or data == expected, (method, path, data)
                conn.close()
        finally:
            server.terminate()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("luma", type=Path)
    parser.add_argument("--live", action="store_true", help="install the package and try each route")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        check(args.luma.resolve(), Path(temp), args.live)
