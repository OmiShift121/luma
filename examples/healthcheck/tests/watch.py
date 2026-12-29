"""Linux watch mode, including live reload, shutdown and process resources."""

import json
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import time

from service import exercise as exercise_service

MAIN = Path(__file__).resolve().parents[1] / "src/main.lm"


def update(path, text):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(text)
    tmp.replace(path)


def event(proc):
    assert select.select([proc.stdout], [], [], 5)[0], "no report within five seconds"
    line = proc.stdout.readline()
    assert line, ("watch exited", proc.poll())
    return json.loads(line)


def until(proc, field, name=None):
    # A check may already be running when a new config is installed.
    for _ in range(10):
        row = event(proc)
        if field in row and (name is None or row["checks"][0]["name"] == name):
            return row
    raise AssertionError((field, name, row))


def exercise(root, cmd):
    config = root / "checks.conf"
    stop = root / "stop"
    state = root / "state"
    run = [*cmd, "--json", "--stop-file", stop, "--watch-ms", "20", config]
    stop.unlink(missing_ok=True)
    state.write_text("ok")
    update(config, "broken")
    initial = subprocess.run(run, capture_output=True, timeout=5)
    assert initial.returncode == 2 and json.loads(initial.stdout)["line"] == 1
    update(config, "one ready ok state")
    with subprocess.Popen(run, stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            assert event(proc)["failed"] == 0
            update(config, "two ready ok state\ninvalid")
            assert until(proc, "error")["line"] == 2
            assert event(proc)["checks"][0]["name"] == "one"
            config.unlink()
            assert until(proc, "error")["line"] == 0
            assert event(proc)["checks"][0]["name"] == "one"
            update(config, "new ready changed state")
            assert until(proc, "checks", "new")["failed"] == 1
            state.write_text("changed")
            assert until(proc, "checks", "new")["failed"] == 0
            stop.touch()
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.kill()

    # A deadline cuts a long heartbeat short. A stop during the next
    # sampling window must cancel it without writing a partial JSON object.
    state.write_text("7")
    update(config, "job heartbeat 1 state")
    stop.unlink()
    with subprocess.Popen([*run, "--window-ms", "60000", "--timeout-ms", "100"],
                          stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            assert event(proc)["checks"][0]["status"] == "deadline_exceeded"
            stop.touch()
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    stop.unlink()
    with subprocess.Popen([*run, "--window-ms", "60000"], stdout=subprocess.PIPE) as proc:
        try:
            time.sleep(0.2)
            stop.touch()
            output, _ = proc.communicate(timeout=3)
            assert proc.returncode == 0 and output == b"", output
        finally:
            if proc.poll() is None:
                proc.kill()

    stop.unlink()
    update(config, "".join(f"p{i} ready 7 state\n" for i in range(48)))
    with subprocess.Popen([*cmd, "--watch-ms", "1", "--stop-file", stop, "--state-dir", root,
                           "--json", config],
                          stdout=subprocess.PIPE) as proc:
        try:
            info = Path(f"/proc/{proc.pid}")
            rss = []
            fds = []
            for i in range(400):
                row = json.loads(proc.stdout.readline())
                assert row["failed"] == 0 and len(row["checks"]) == 48
                if i >= 30 and i % 10 == 0:
                    rss.append(int((info / "smaps_rollup").read_text().split("Rss:")[1].split()[0]))
                    fds.append(len(list((info / "fd").iterdir())))
            stop.touch()
            proc.communicate(timeout=3)
            assert proc.returncode == 0
            summary = json.loads((root / "health.json").read_bytes())
            assert summary["total"] == 48 and summary["failed"] == 0, summary
            assert max(rss) - min(rss) < 4096, rss
            assert max(fds) - min(fds) <= 2, fds
            print(cmd[0], "watch RSS KiB", min(rss), max(rss), "open files", min(fds), max(fds))
        finally:
            if proc.poll() is None:
                proc.kill()


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for target in ("x86_64", "linux-arm64"):
        if target == "linux-arm64" and not shutil.which("qemu-aarch64"):
            continue
        exe = root / target
        subprocess.run([sys.argv[1], "build", "--release", "--target", target, MAIN, "-o", exe],
                       check=True, stdout=subprocess.DEVNULL)
        exercise(root, [exe] if target == "x86_64" else ["qemu-aarch64", exe])
        exercise_service(sys.argv[1], target)
