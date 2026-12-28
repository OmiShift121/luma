"""Linux loopback HTTP with a separate connection per request."""

import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import resource
import socket
import statistics
import subprocess
import tempfile
import time

from persistent import SEED, orders, versions


HERE = Path(__file__).resolve().parent
REQUEST = b"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
REPLY = (b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\n"
         b"Connection: close\r\n\r\nHello Luma\n")
HEALTH_REPLY = (b"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\n"
                b'Content-Length: 12\r\n\r\n{"ok":true}\n')


def cpu_list(cpus):
    return ",".join(map(str, cpus))


def reserve_ports(count):
    with ExitStack() as stack:
        sockets = [stack.enter_context(socket.socket()) for _ in range(count)]
        for sock in sockets:
            sock.bind(("127.0.0.1", 0))
        return [sock.getsockname()[1] for sock in sockets]


def build(args, work, ports):
    cc = [os.environ.get("CC", "gcc"), "-O3", "-march=native", "-pthread"]
    if args.epoll_before:
        cc.append("-DHEALTH")
    subprocess.run([*cc, "-DSYNC_CLIENTS", HERE / "client.c", "-o", work / "client"], check=True)
    threads = len(args.server_cpus) if args.pool else 1
    servers = {}
    if args.epoll_before:
        # Both versions of the example take a port at runtime.
        source = HERE.parents[2] / "examples/http_epoll/main.lm"
        for name, compiler, src in (("Before", args.baseline, args.epoll_before),
                                    ("Luma", args.luma, source)):
            exe = work / name
            subprocess.run([compiler.resolve(), "build", "--release", "--single-core", src, "-o", exe],
                           check=True, stdout=subprocess.DEVNULL)
            servers[name] = [[exe, str(port)] for port in ports]
        return servers
    if not (args.split or args.branch):
        # The C and Rust controls send the entire response in one call.
        subprocess.run([*cc, "-DCOALESCE_CLOSE", HERE / "server.c", "-o", work / "C"], check=True)
        subprocess.run(["rustc", "-C", "opt-level=3", "-C", "target-cpu=native",
                        HERE / "server.rs", "-o", work / "Rust"], check=True)
        servers = {lang: [[work / lang, str(p), str(threads)] for p in ports] for lang in ("C", "Rust")}
        if args.spin:
            servers["Rust-spin"] = [[*cmd, str(args.spin)] for cmd in servers["Rust"]]
    program = "branch.lm" if args.branch else "split.lm" if args.split else "server.lm"
    source = (HERE / program).read_text()
    if source.count("18951") != 1:
        raise RuntimeError("Update the server.lm port substitution")
    compilers = [("Luma", args.luma), ("Before", args.baseline)]
    if args.spin:
        compilers.append(("Luma-spin", args.luma))
    if args.auto:
        compilers.append(("Luma-auto", args.luma))
    for name, compiler in compilers:
        if compiler is None:
            continue
        servers[name] = []
        for i, port in enumerate(ports):
            src, exe = work / "server.lm", work / f"{name}-{i}"
            src.write_text(source.replace("18951", str(port)))
            flags = [] if threads > 1 else ["--single-core"]
            if name == "Luma-spin":
                flags += ["--tcp-spin", str(args.spin)]
            elif name == "Luma-auto":
                flags += ["--tcp-spin", "auto"]
            subprocess.run([compiler.resolve(), "build", "--release", *flags, src, "-o", exe],
                           check=True, stdout=subprocess.DEVNULL)
            servers[name].append([exe])
    return servers


def ready(proc, port, reply):
    deadline = time.monotonic() + 5
    while True:
        if proc.poll() is not None:
            raise RuntimeError(f"{proc.args} exited during startup")
        try:
            conn = socket.create_connection(("127.0.0.1", port), timeout=5)
            break
        except ConnectionRefusedError:
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.005)
    with conn:
        conn.sendall(REQUEST)
        with conn.makefile("rb") as stream:
            if stream.read(len(reply) + 1) != reply:
                raise RuntimeError(f"{proc.args} failed response or EOF check")


def sample(args, commands, client, ports):
    def measure(requests, clients):
        cmd = ["taskset", "-c", cpu_list(args.client_cpus), client,
               ",".join(map(str, ports)), str(requests), str(clients)]
        line = subprocess.check_output(cmd, text=True, timeout=60)
        fields = dict(field.split("=") for field in line.split())
        if int(fields["ok"]) != requests or int(fields["errs"]):
            raise RuntimeError(line)
        return {k: float(fields[k]) for k in ("rps", "p50_us", "p99_us")}

    with ExitStack() as stack:
        processes = []
        for i, (port, cmd) in enumerate(zip(ports, commands)):
            cpus = args.server_cpus if args.pool else [args.server_cpus[i]]
            proc = stack.enter_context(subprocess.Popen(
                ["taskset", "-c", cpu_list(cpus), *cmd], stdout=subprocess.DEVNULL))
            stack.callback(proc.kill)
            processes.append(proc)
            ready(proc, port, HEALTH_REPLY if args.epoll_before else REPLY)
        measure(256, args.clients)
        expected = len(args.server_cpus) if args.pool else 1
        for proc in processes:
            threads = len(list(Path(f"/proc/{proc.pid}/task").iterdir()))
            if threads != expected:
                raise RuntimeError(f"{proc.args} started {threads} threads, expected {expected}")
        result = measure(args.requests, args.clients)
        if any(proc.poll() is not None for proc in processes):
            raise RuntimeError("server exited during measurement")
        before = resource.getrusage(resource.RUSAGE_CHILDREN)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu = after.ru_utime - before.ru_utime + after.ru_stime - before.ru_stime
    result["server_cpu_us_per_exchange"] = cpu * 1e6 / (len(ports) + 256 + args.requests)
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--luma", type=Path, default=HERE.parents[2] / "build/luma")
    p.add_argument("--baseline", type=Path)
    p.add_argument("--server-cpus", type=int, nargs="+", required=True, help="one worker per CPU")
    p.add_argument("--client-cpus", type=int, nargs="+", required=True)
    p.add_argument("--pool", action="store_true", help="use threads on one shared listener")
    p.add_argument("--auto", action="store_true", help="also run Luma with --tcp-spin auto")
    p.add_argument("--spin", type=int, default=0, help="add Luma and Rust TCP polling controls (1..128)")
    variant = p.add_mutually_exclusive_group()
    variant.add_argument("--epoll-before", type=Path, metavar="FILE",
                         help="compare the epoll health example with a previous source and compiler")
    variant.add_argument("--branch", action="store_true",
                         help="compare two Luma builds choosing a reply before a shared close")
    variant.add_argument("--split", action="store_true",
                         help="compare two Luma builds sending headers and body separately")
    p.add_argument("--clients", type=int, default=32)
    p.add_argument("--requests", type=int, default=4096)
    p.add_argument("--rounds", type=int, default=12)
    p.add_argument("--json", type=Path)
    args = p.parse_args()
    if (args.branch or args.split) and not args.baseline:
        p.error("use --baseline with --branch or --split")
    if args.epoll_before and (not args.baseline or args.pool or args.spin or args.auto):
        p.error("--epoll-before requires --baseline and separate workers without polling")
    allowed = os.sched_getaffinity(0)
    for cpus in (args.server_cpus, args.client_cpus):
        if not set(cpus) <= allowed or len(set(cpus)) != len(cpus):
            p.error("CPU lists must contain distinct available CPU IDs")
    workers = len(args.server_cpus)
    if not 0 <= args.spin <= 128:
        p.error("use 0..128 TCP probes")
    if not (workers <= 8 and workers <= args.clients <= 128 and args.rounds > 0
            and args.clients <= args.requests <= 1000000):
        p.error("use 1..8 workers, workers..128 clients, clients..1000000 requests and positive rounds")
    info = versions(args)
    info["cc"] = subprocess.check_output([os.environ.get("CC", "gcc"), "--version"],
                                         text=True).splitlines()[0]
    print(info, flush=True)
    layout = "shared listener" if args.pool else "separate listeners"
    print(f"Workers: {workers} ({layout}), clients: {args.clients}, "
          f"server CPUs {args.server_cpus}, client CPUs {args.client_cpus}", flush=True)
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        ports = reserve_ports(1 if args.pool else workers)
        servers = build(args, work, ports)
        for i, order in enumerate(orders(servers, args.rounds), 1):
            for slot, name in enumerate(order, 1):
                result = sample(args, servers[name], work / "client", ports)
                rows.append(dict(round=i, slot=slot, server=name, **result))
    for name in servers:
        samples = [r for r in rows if r["server"] == name]
        rate, tail, cpu = [statistics.median(r[k] for r in samples)
                           for k in ("rps", "p99_us", "server_cpu_us_per_exchange")]
        print(f"{name:9} median {rate:,.0f} req/s, p99 {tail:.1f} us, server CPU {cpu:.2f} us/request")
    if args.json:
        report = dict(options=vars(args), info=info, seed=SEED, warmup=256, samples=rows)
        args.json.write_text(json.dumps(report, default=str, indent=2) + "\n")


if __name__ == "__main__":
    main()
