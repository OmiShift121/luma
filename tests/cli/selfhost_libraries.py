"""Run the Linux x86-64 bootstrap's file, process and loopback examples."""

import argparse
import json
import select
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
EXAMPLES = ROOT / "examples"
HOST = "127.0.0.1"


def native_examples(compiler, root):
    sys.path.insert(0, str(ROOT / "tools"))
    from run_examples import RUNNABLE_EXAMPLES, BUILD_ONLY_EXAMPLES

    examples = RUNNABLE_EXAMPLES + [(path, None) for path, target in BUILD_ONLY_EXAMPLES
                                    if target is None]
    for path, expected in examples:
        binary = root / "example"
        binary.unlink(missing_ok=True)
        for args in (["check", ROOT / path], ["build", "--release", ROOT / path, "-o", binary]):
            subprocess.run([compiler, *args], cwd=root, check=True, timeout=20,
                           stdout=subprocess.DEVNULL)
        assert binary.is_file(), path
        # The TCP/UDP test below allocates ephemeral ports instead of using fixed ports.
        if expected is not None and path != "examples/net_tcp_udp_test.lm":
            out = subprocess.check_output([binary], cwd=root, timeout=10)
            assert out == expected.encode(), (path, out)
    print(f"Checked and built {len(examples)} native examples in release mode")


def port(kind=socket.SOCK_STREAM):
    with socket.socket(socket.AF_INET, kind) as probe:
        probe.bind((HOST, 0))
        return probe.getsockname()[1]


def request(binary, chunks, status, body):
    address = HOST, port()
    with subprocess.Popen([binary, str(address[1]), "--once"], stdout=subprocess.PIPE) as proc:
        try:
            assert select.select([proc.stdout], [], [], 5)[0], "server failed to start"
            line = proc.stdout.readline()
            assert line == f"Listening on http://{HOST}:{address[1]}\n".encode(), line
            with socket.create_connection(address, timeout=5) as connection:
                for chunk in chunks:
                    connection.sendall(chunk)
                    if len(chunks) > 1:
                        time.sleep(0.01)
                data = b"".join(iter(lambda: connection.recv(4096), b""))
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    headers, received = data.split(b"\r\n\r\n", 1)
    assert headers.startswith(b"HTTP/1.1 " + status + b" "), data
    assert received == body, data


def test(compiler, root, flags):
    source = root / "test.lm"
    binary = root / "test"

    def build(path):
        subprocess.run([compiler, "build", *flags, path, "-o", binary], check=True,
                       cwd=root, timeout=10, stdout=subprocess.DEVNULL)
        return binary

    def run(path):
        return subprocess.check_output([build(path)], cwd=root, timeout=10, text=True).splitlines()

    source.write_text(r'println("\e\b\f\v\x41\x6f\x4B\x4z\xQ0\x4\x");')
    assert subprocess.check_output([build(source)], cwd=root, timeout=10) == b"\x1b\b\f\vAoKx4zxQ0x4x\n"

    assert run(EXAMPLES / "scripts/fs_os_demo.lm") == [
        "isdir=true", "read=hello luma fs size=13", "list=3:7", "cleaned=true", "pid_ok=true",
        "cwd_ok=true", "sleep_ok=true", "exec_rc=0", "exec_out=LUMA_EXEC_OK",
    ]
    assert run(ROOT / "tests/fs/unicode_paths.lm") == ["ok"]

    # Exercise multiple pipe reads, growth beyond one page and positive errno.
    source.write_text('''import { execOutput } from "os";
import { readFile as load, writeFile, fileSize, listDir } from "fs";
function main() {
    try {
        const text = execOutput("printf %020000d 42")?;
        assert(text.len() == 20000 && text.endsWith("0042"));
        assert(writeFile("temp", text)? == 20000);
        assert(fileSize("temp")? == 20000);
        assert(load("temp")? == text);
        const empty = execOutput("true")?;
        println(empty.len());
        const failed = execOutput("printf unexpected && exit 57")?;
        println(failed);
    } catch (err) { println(err); }
    try { println(load("missing")?); } catch (err) { println(err); }
    const names = listDir("entries");
    println(names.len());
}
''')
    entries = root / "entries"
    entries.mkdir(exist_ok=True)
    for i in range(210):
        (entries / str(i)).touch()
    assert run(source) == ["0", "57", "2", "210"]

    # A loop may rewind local strings across continue. Keep borrowed
    # inputs, values escaping via mutable arguments and callbacks, and
    # bytes copied to an independent builder alive.
    source.write_text('''function owned(prefix: str): str { return prefix + "-retained"; }
function update(data: str[], prefix: str) { data[0] = owned(prefix); }
function read(data: readonly str[]): str { return data[0]; }
function through(callback: (str) => str, prefix: str): str { return callback(prefix); }
function main() {
    const prefix = "before" + "-loop";
    let data = ["empty", prefix];
    let repeat = true;
    while (true) {
        if (repeat) {
            update(data, prefix);
            repeat = false;
            continue;
        }
        println(owned("changed"));
        break;
    }
    println(read(data));
    let saved = "";
    repeat = true;
    while (true) {
        if (repeat) {
            saved = through(owned, prefix);
            repeat = false;
            continue;
        }
        println(owned("changed"));
        break;
    }
    println(saved);
    let builder = StringBuilder.new();
    repeat = true;
    while (true) {
        if (repeat) {
            builder.append(owned(read(data)));
            repeat = false;
            continue;
        }
        println(owned("changed"));
        break;
    }
    println(builder.toString());
    println(prefix);
}
''')
    assert run(source) == ["changed-retained", "before-loop-retained",
                           "changed-retained", "before-loop-retained",
                           "changed-retained", "before-loop-retained-retained", "before-loop"]

    # The published script uses two fixed ports. Isolate concurrent test runs.
    network = (EXAMPLES / "net_tcp_udp_test.lm").read_text()
    source.write_text(network.replace("18921", str(port())).replace("18922", str(port(socket.SOCK_DGRAM))))
    assert run(source) == ["PING_TCP_LUMA", "true", "PONG_TCP_LUMA", "true", "HELLO_UDP_LUMA", "true", "40"]

    peer, child = socket.socketpair()
    with peer, child:
        fd = child.fileno()
        source.write_text(f'''import {{ recvBytes, sendBytes }} from "net";
function main() {{
    let data: u8[4] = [0; 4];
    println(recvBytes({fd}, data));
    println(sendBytes({fd}, data, -1));
    println(sendBytes({fd}, data, 99));
}}
''')
        peer.sendall(b"A\0B")
        peer.shutdown(socket.SHUT_WR)
        output = subprocess.check_output([build(source)], pass_fds=(fd,), timeout=5)
        child.close()
        peer.settimeout(5)
        assert output == b"3\n0\n4\n", output
        assert b"".join(iter(lambda: peer.recv(32), b"")) == b"A\0B\0"

    for path in ("scripts/http_server.lm", "net_http_server.lm"):
        build(EXAMPLES / path)
        request(binary, [b"GET /hea", b"lth HTTP/1.1\r\nHost: localhost\r\n\r", b"\n"],
                b"200", b'{"ok":true}\n')
        request(binary, [b"HEAD / HTTP/1.0\r\n\r\n"], b"200", b"")
        request(binary, [b"GET / HTTP/1.1\r\nHost: a\0b\r\n\r\n"], b"400", b"{}\n")

    project = EXAMPLES / "healthcheck"
    build(project / "src/main.lm")
    subprocess.run([sys.executable, project / "tests/integration.py", "--binary", binary],
                   cwd=root, timeout=30, check=True)
    # Watch mode publishes an atomic summary and honors a stop file.
    count = 48
    (root / "checks.conf").write_text("".join(f"p{i} min-bytes 1 temp\n" for i in range(count)))
    with subprocess.Popen([binary, "--watch-ms", "1", "--stop-file", "stop", "--state-dir", ".",
                           "--json", "checks.conf"], cwd=root, stdout=subprocess.PIPE) as proc:
        try:
            # Repeated reports exceed one allocator slab. Check the same
            # release-mode RSS bound as examples/healthcheck/tests/watch.py.
            samples = []
            for i in range(400 if "--release" in flags else 1):
                assert select.select([proc.stdout], [], [], 5)[0], "no watch report"
                assert json.loads(proc.stdout.readline())["failed"] == 0
                if i >= 30 and i % 10 == 0:
                    stats = Path(f"/proc/{proc.pid}/smaps_rollup").read_text()
                    samples.append(int(stats.split("Rss:")[1].split()[0]))
            if samples:
                assert max(samples) - min(samples) < 4096, samples
            (root / "stop").touch()
            proc.communicate(timeout=5)
            assert proc.returncode == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    summary = json.loads((root / "health.json").read_bytes())
    assert summary["total"] == count and summary["failed"] == 0 and summary["at_ms"] > 0, summary


def diagnostics(compiler, root):
    source = root / "bad.lm"
    for target, statement, code in (
        ("linux-x86_64", 'println(fs.readFile("a"));', "E0401"),
        ("linux-x86_64", 'fs.rename("a", 7);', "E0401"),
        ("linux-x86_64", 'os.sleepMs("1");', "E0401"),
        ("linux-x86_64", 'net.udpSendTo(3, "127.0.0.1", "bad", "body");', "E0401"),
        ("linux-x86_64", 'const b: u8[4] = [0; 4]; net.recvBytes(3, b);', "E0201"),
        ("macos-x86_64", 'net.udpBind(0);', "E0501"),
        ("windows-x86_64", 'fs.writeFile("a", "text");', "E0501"),
        ("linux-arm64", 'os.execOutput("echo");', "E0501"),
    ):
        source.write_text('import * as fs from "fs"; import * as os from "os"; import * as net from "net";\n'
                          f'function main() {{ {statement} }}\n')
        result = subprocess.run([compiler, "check", "--target", target, source], cwd=root,
                                capture_output=True, text=True, timeout=10)
        assert result.returncode == 1 and code in result.stdout + result.stderr, (statement, result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    compiler = parser.parse_args().compiler.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        native_examples(compiler, root)
        diagnostics(compiler, root)
        for flags, name in (([], "debug"), (["--release"], "release")):
            (root / name).mkdir()
            test(compiler, root / name, flags)
    print("selfhost Linux x86-64 file, process and socket checks passed")
