"""Fixed-size loopback races. Only connect to the local servers we launch."""

import argparse
import json
import os
import random
import socket
import subprocess as sp
import time
from contextlib import ExitStack, contextmanager
from pathlib import Path

from measure import save

from build import EXT, LANGS, prepare

HERE = Path(__file__).resolve().parent
TESTS = [
    ("ping", 1, 3000, 1),
    ("close", 8, 4096, 1),
    ("close", 128, 4096, 1),
    ("keep", 1, 3000, 1),
    ("close", 32, 8192, 4),
]
SAMPLES = 7


def build(out, mode):
    keep = mode != "close"
    header = "keep-alive" if keep else "close"
    request = f"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: {header}\r\n\r\n"
    reply = f"HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: {header}\r\n\r\nHello Luma\n"
    if mode == "ping":
        request, reply = "PING", "PONG"
    fld = out / "network" / mode
    fld.mkdir(parents=True, exist_ok=True)
    wire = (
        f"static const char request[] = {json.dumps(request)};\n"
        f"static const char reply[] = {json.dumps(reply)};\n"
        f"static const int keep = {int(keep)};\n"
    )
    (fld / "wire.h").write_text(wire)
    sp.run(["gcc", "-O3", "-pthread", "-I", fld, HERE / "client.c", "-o", fld / "client"], check=True)
    servers = {}
    for lang in LANGS:
        e = EXT[lang]
        program = (HERE / "servers" / ("server." + e + ".in")).read_text()
        flag = {"c": str(int(keep)), "py": str(keep)}.get(e, str(keep).lower())
        write = (
            "if (net.send(fd, response) < 0) { net.close(fd); break; }"
            if keep
            else "net.send(fd, response); net.close(fd); break;"
        )
        program = (
            program.replace("@SIZE@", str(len(request)))
            .replace("@REPLY@", json.dumps(reply))
            .replace("@KEEP@", flag)
            .replace("@WRITE@", write)
        )
        folder = fld / lang
        cmd, servers[lang] = prepare(lang, folder, program)
        if cmd:
            sp.run(cmd, cwd=folder, check=True, timeout=120)
    return fld / "client", servers


@contextmanager
def workers(run, ports, cpu):
    with ExitStack() as stack:
        for i, port in enumerate(ports):
            proc = sp.Popen(["taskset", "-c", str(cpu + i), *run, str(port)])
            stack.enter_context(proc)
            stack.callback(proc.terminate)
            for _ in range(300):
                if proc.poll() is not None:
                    raise RuntimeError(f"{run} exited before listening")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=1):
                        break
                except ConnectionRefusedError:
                    time.sleep(0.01)
            else:
                raise RuntimeError(f"startup timeout {run}")
        yield


def bench(out, core, smoke):
    rng = random.Random(73)
    allowed = sorted(os.sched_getaffinity(0) - set(range(core, core + 4)))
    clients = ",".join(map(str, allowed[:12]))
    if not allowed or not set(range(core, core + 4)).issubset(os.sched_getaffinity(0)):
        raise SystemExit("Choose four consecutive server CPUs and at least one load generator CPU")
    with ExitStack() as stack:
        ports = []
        for _ in range(4):
            sock = stack.enter_context(socket.socket())
            sock.bind(("127.0.0.1", 0))
            ports.append(sock.getsockname()[1])
    builds = {mode: build(out, mode) for mode in ("close", "ping", "keep")}
    results = {lang: [[] for _ in TESTS] for lang in LANGS}
    for index, (mode, connections, count, ncpu) in enumerate(TESTS):
        client, programs = builds[mode]
        order = LANGS.copy()
        rng.shuffle(order)
        for sample in range(1 if smoke else SAMPLES):
            # Rotate the order and warm every fresh process on the same mix.
            for lang in order[sample:] + order[:sample]:
                print(index, sample, lang, flush=True)
                cmd = ["taskset", "-c", clients, str(client)]
                args = [str(connections), *map(str, ports[:ncpu])]
                with workers(programs[lang], ports[:ncpu], core):
                    for size in [max(256, count // 4), 256 if smoke else count]:
                        line = sp.check_output([*cmd, str(size), *args], timeout=12)
                    results[lang][index].append(list(map(float, line.split())))
    save(out / ("smoke.json" if smoke else "network.json"), results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--cpu", type=int, default=4)
    parser.add_argument("--smoke", action="store_true")
    args = parser.parse_args()
    bench(args.out.resolve(), args.cpu, args.smoke)
