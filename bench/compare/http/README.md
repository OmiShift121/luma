# Linux TCP and HTTP comparisons

Run these from the repository root on Linux x86-64 with Python 3.9+, `taskset`,
`rustc` and a built full Luma compiler. Fresh connections also require GCC or
Clang with pthreads. All sockets use loopback. Select CPU IDs available on
your machine. Add `--baseline /path/to/older/luma` to either fixed-message benchmark to time
the same Luma source with an older compiler.

## Static JSON with Elysia

The [HTTP/1.1 comparison](elysia/) runs the Linux epoll example with
`--pipeline` and two static Elysia routes on Bun. Try one outstanding
request per connection first. Larger batches measure the effect of
pipelining. The driver checks every reply before it counts it.
Use [`--example http_fast`](elysia/http_fast.md) to run the same driver
against the worker example and Elysia serving `/json`.

## Persistent connections

```sh
python3 bench/compare/http/persistent.py --cpu 0 --client-cpu 2 \
  --spin 128 --requests 5000 --rounds 25 --json persistent.json
```

The server and client run on separate CPUs. Each sample uses one connection,
200 warmup exchanges and one outstanding request at a time. The TCP client
changes its four printable bytes on every exchange and checks the exact echo.
The HTTP client sends a fixed HTTP/1.1 GET and checks the full header and
11-byte body. Both servers accumulate short reads and wait for the client
to finish before closing. The HTTP test measures fixed-size framing and
response transmission; it excludes TLS and general HTTP parsing.

By default, both servers wait for data with blocking reads. `--spin N` adds
two controls: Luma compiled with `--tcp-spin N`, and Rust using the same
`MSG_DONTWAIT` probes and CPU pause before falling back to a blocking read.
Each receive stops on the first successful read, EOF or error other than
`EAGAIN`. The budget counts attempts. After the last probe, a blocking
socket can still wait for data indefinitely. A nonzero budget can reduce
context switches at the cost of more CPU time. Start
with the default for shared CPUs or infrequent traffic.

## Fresh connections

```sh
python3 bench/compare/http/fresh.py --server-cpus 0 1 2 3 --client-cpus 4 5 6 7 \
  --clients 32 --requests 4096 --spin 128 --rounds 30 --json fresh.json
python3 bench/compare/http/fresh.py --server-cpus 0 --client-cpus 1 2 3 \
  --clients 8 --requests 4096 --rounds 24
python3 bench/compare/http/fresh.py --server-cpus 0 --client-cpus 1 2 3 \
  --clients 128 --requests 4096 --rounds 24
```

Each server CPU gets a separate single-worker process on its own port.
The client assigns threads to the ports round-robin, so 32 clients on four
workers give each worker eight clients. `--pool` instead starts one process
with a shared listener and checks the worker thread count. Luma selects the
thread count from its runtime CPU affinity, up to eight workers. The
`--server-cpus` and `--client-cpus` lists may overlap on small machines;
report that overlap because the load generator competes with the server.

The existing `server.lm`, `server.c` and `server.rs` programs read once
per connection and serve the same fixed response. Luma and C use
`MSG_MORE` on the final send and inherit `TCP_NODELAY` from the listener.
Rust uses `TcpStream::write_all` and sets `TCP_NODELAY` after accepting.
The optional Rust and Luma polling controls change only receive behavior.
The C control uses `-DCOALESCE_CLOSE`.

The harness checks each listener, then sends 256 warmup requests. The timed
client starts all threads at a barrier, opens a new connection for each
request and checks the entire reply and EOF. Timing includes connect,
send, receive and close. Thread creation and joins are outside the timed
interval. The earlier `paired.py` and `run_all.py` clients retain their
original timing boundaries.

## Reading the results

Luma uses `--release` with safety checks enabled and `--single-core` for
one-worker processes. Rust uses optimization level 3 and `target-cpu=native`.
C uses `-O3 -march=native`. Each block of rounds rotates a seeded shuffle
through all positions. With a baseline and spinning enabled, use a multiple
of five rounds for persistence or six for fresh connections.

The reported throughput is the median of the per-round rates. For latency,
the client records each exchange and the harness reports the median of the
rounds' 99th percentiles. Server CPU is user plus system time over the
server processes' full lifetimes, divided by all exchanges including
warmups and readiness requests. It includes launch and shutdown and
excludes the client. `--json` saves the options, compiler versions, order
and samples for independent analysis.

## HTTP health checks

These tests run the [epoll health server](../../../examples/http_epoll)
from each release with its own compiler. The same client opens a connection
for each GET, reads the complete JSON reply and checks EOF. The server
parses the request and handles fragmented headers. The fixed-response
language race uses a separate server.

```sh
git show v0.10.6:examples/http_epoll/main.lm > /tmp/health-106.lm
python3 bench/compare/http/fresh.py --baseline /path/to/0.10.6/luma \
  --epoll-before /tmp/health-106.lm --clients 128 --rounds 40 --requests 4096 \
  --server-cpus 4 --client-cpus 0 1 2 3 8 9 10 11 12 13 14 15 --json health.json
```

For eight clients change `--clients` to 8. For four separate workers use
`--server-cpus 4 5 6 7 --clients 32 --requests 8192`. Each row below shows
medians over 40 pairs on a Ryzen 9 5950X running Linux x86_64. Arrows show
0.10.6 → 0.10.7. The host also ran other jobs, so compare each pair of
builds within a run. CPU time includes server startup and shutdown.

| Cores / clients | Requests/s | p99 µs | Server CPU µs/request |
| --- | ---: | ---: | ---: |
| 1 / 8 | 39,920 → 72,541 | 377.4 → 269.6 | 16.30 → 10.64 |
| 1 / 8 repeat | 29,259 → 54,924 | 459.2 → 325.6 | 22.07 → 13.93 |
| 1 / 128 | 39,745 → 69,886 | 11,487.5 → 9,588.7 | 16.28 → 11.27 |
| 1 / 128 repeat | 40,188 → 69,349 | 11,081.8 → 10,205.9 | 15.72 → 11.10 |
| 4 / 32 | 105,166 → 129,840 | 549.2 → 581.0 | 20.90 → 17.41 |
| 4 / 32 repeat | 128,458 → 133,216 | 558.4 → 543.7 | 19.63 → 16.30 |

When the entire header arrives with the connection, the server can reply
before registering the socket with epoll. Single-worker p99 fell in both
runs. The four-worker change in p99 reversed on the repeat.

## Conditional TCP replies

To measure the compiler change alone, both compilers build [branch.lm](branch.lm).
It reads once and picks a reply from the first byte. Both branches share a
single close. The Linux x86_64 compiler can now mark the last send with
`MSG_MORE` so the reply and FIN can travel together. Reads, writes and
close still happen in source order.

```sh
python3 bench/compare/http/fresh.py --baseline /path/to/0.10.6/luma \
  --branch --clients 128 --rounds 40 --requests 4096 \
  --server-cpus 4 --client-cpus 0 1 2 3 8 9 10 11 12 13 14 15 --json branch.json
```

Use the same CPU and client combinations as above. Add `--pool` for four
threads on one shared listener. Each row covers another 40 pairs.

| Cores / clients | Requests/s | p99 µs | Server CPU µs/request |
| --- | ---: | ---: | ---: |
| 1 / 8 | 45,293 → 71,127 | 339.9 → 308.2 | 12.25 → 9.78 |
| 1 / 8 repeat | 30,620 → 41,669 | 582.9 → 564.1 | 16.41 → 14.18 |
| 1 / 128 | 42,098 → 76,230 | 12,246.0 → 9,865.5 | 12.16 → 9.27 |
| 1 / 128 repeat | 39,935 → 66,907 | 11,551.3 → 9,950.5 | 12.50 → 9.70 |
| 4 / 32 shared | 112,810 → 114,814 | 721.5 → 718.8 | 14.77 → 13.62 |
| 4 / 32 shared repeat | 110,328 → 120,450 | 691.3 → 603.4 | 14.03 → 13.19 |
| 4 / 32 | 112,875 → 125,887 | 806.0 → 706.6 | 15.02 → 13.45 |
| 4 / 32 repeat | 74,601 → 81,875 | 2,550.2 → 2,318.0 | 16.17 → 14.22 |

## Sending headers and body separately

```sh
python3 bench/compare/http/fresh.py --server-cpus 4 --client-cpus 0 1 2 3 8 9 10 11 12 13 14 15 \
  --clients 8 --requests 4096 --rounds 40 --split --baseline /path/to/0.10.5/luma
```

The [two-write server](split.lm) sends the same bytes as [server.lm](server.lm).
It sends the header, then the body, then closes the connection. Each call
still makes its own system call. The compiler sets `MSG_MORE` on both sends
so Linux can deliver the response with the final packet. The client checks
the full response and EOF. This comparison runs only the two Luma builds.

For four workers use `--server-cpus 4 5 6 7 --clients 32 --requests 8192`.
Each row below covers 40 paired rounds on a Ryzen 9 5950X running Linux
x86_64. Entries show the medians for 0.10.5 and the new build.

| Workers / clients | Requests/s | Server CPU µs/request | p99 µs |
| --- | ---: | ---: | ---: |
| 1 / 8 | 47,301 → 75,590 | 12.46 → 9.40 | 290.5 → 225.8 |
| 1 / 8 repeat | 48,260 → 81,139 | 12.25 → 9.27 | 276.4 → 225.2 |
| 4 / 32 | 121,530 → 125,929 | 14.47 → 12.60 | 691.1 → 642.4 |
| 4 / 32 repeat | 93,550 → 87,930 | 14.67 → 12.95 | 1,656.7 → 2,091.8 |
| 4 / 32 third run | 135,977 → 136,158 | 14.13 → 12.37 | 497.6 → 491.2 |

Both single-worker runs improved throughput and latency. With four workers
the server used less CPU in every run. Throughput and p99 varied, including
one regression. The scored language race writes a single response, so this
optimization does not apply there.

## Measuring received string lengths

```sh
python3 bench/compare/http/recv_length.py --cpu 4 --client-cpu 0 --baseline /path/to/0.10.5/luma
```

For each limit, a local Unix stream delivers 32,768 times that many bytes.
The Luma receiver sums `net.recv(fd, limit).len()` until EOF. Each sample
includes process startup, data transfer and shutdown. We check the byte count on every sample.
After two warmups we alternate the order in pairs. The following 40-round
comparison used Linux x86_64 on a Ryzen 9 5950X.

| Limit | 0.10.5 min / median | New min / median |
| ---: | ---: | ---: |
| 4 bytes | 16.855 / 17.806 ms | 16.802 / 17.138 ms |
| 64 bytes | 16.936 / 17.557 ms | 16.221 / 16.776 ms |
| 1,024 bytes | 19.483 / 19.853 ms | 18.804 / 19.393 ms |

Each binary shrank from 1,278 to 896 bytes. When only the length is used,
the receiver can scan the bytes it just read on the stack. An embedded
zero still ends the string. For binary data, use `net.recvBytes`.

## Slow headers

```sh
python3 bench/compare/http/slow_header.py --cpu 4 --client-cpu 0 --json slow.json
python3 bench/compare/http/slow_header.py --cpu 4 --client-cpu 0 --pause-ms 0 --json ready.json
```

This compares two Luma examples. One client connects first and waits
100 ms before sending the last CRLF. Another 128 clients request
`/health` over fresh connections. The Python client times each of those
128 from before connect to EOF, checks every response and excludes the
first client from p99. The second command sends the first header in full.

On a Ryzen 9 5950X running Linux x86_64, the table shows the median p99
over 40 paired rounds, rotating the order. Both examples use
`--release --single-core`. The figures include client scheduling and
batch submission time. The examples parse different HTTP subsets.

| First client | [Serial script](../../../examples/scripts/http_server.lm) | [Event loop](../../../examples/http_epoll/) |
| --- | ---: | ---: |
| 100 ms pause | 100.780 ms | 7.107 ms |
| No pause | 7.030 ms | 7.140 ms |

The event loop helps when a client stalls. With every client ready,
the two servers were close. This test measures a different workload
from the fixed-message language race.

## Automatic polling

Add `--auto` to either harness to include a separate Luma build with
`--tcp-spin auto`. The default build still blocks. With automatic polling,
an empty first probe triggers extra probes only if the previous empty
first probe on that descriptor was less than 64 µs ago. In a burst the
limit is 48 probes including the first one. If all 48 find an empty socket,
the next 256 µs from the start of the burst allow just one probe per call.
After that, two empty first probes within 64 µs can start a new burst.

### Time between requests

```sh
python3 bench/compare/http/persistent.py --cpu 4 --client-cpu 0 --auto \
  --baseline /path/to/0.10.5/luma --baseline-auto --rounds 40 --requests 1600 --gap-us 25
```

Use `--gap-us 0` for back-to-back exchanges. The client spins on its own
CPU before sending each request. The gap counts toward total throughput
and is excluded from individual response times. The CPU column covers the
server only. `--baseline-auto` requires a compiler that accepts `--tcp-spin auto`.

These medians compare automatic polling in 40 paired rounds on a Ryzen 9
5950X running Linux x86_64. Both builds have bounds and overflow checks.

| Exchange | Gap | CPU µs per exchange, before → after | Exchanges/s, before → after |
| --- | ---: | ---: | ---: |
| TCP echo | 0 µs | 9.43 → 9.43 | 89,685 → 89,494 |
| TCP echo | 10 µs | 19.49 → 18.63 | 47,132 → 46,677 |
| TCP echo | 25 µs | 21.97 → 8.43 | 25,657 → 25,639 |
| HTTP keep-alive | 0 µs | 9.40 → 9.41 | 90,337 → 89,971 |
| HTTP keep-alive | 10 µs | 19.43 → 18.23 | 47,078 → 46,477 |
| HTTP keep-alive | 25 µs | 21.97 → 8.34 | 25,572 → 25,574 |

The largest savings came when the next request arrived too late for even 48
probes. Blocking still used less CPU at a 25 µs gap, about 5.7 µs per
exchange. The 10 µs gap showed a small throughput cost for both protocols.

### Original polling measurements in 0.10.5

On a Ryzen 9 5950X running Linux x86_64, these are medians of 40 rounds
with the server on CPU 4. The p99 column is the median of per-round tail
latencies. Both variants use the same source, checks and client.

| Workload | Polling | Requests/s | p99 | Server CPU per request |
| --- | --- | ---: | ---: | ---: |
| Keep-alive | Off | 70,517 | 18.87 µs | 5.61 µs |
| Keep-alive | Auto | 87,449 | 15.30 µs | 9.49 µs |
| 128 clients, fresh connections | Off | 81,857 | 10.18 ms | 8.86 µs |
| 128 clients, fresh connections | Auto | 82,628 | 9.44 ms | 8.79 µs |

The keep-alive server used more CPU per exchange. The fresh-connection
results were less consistent. In a separate 40-round run with the
[language race](../../race/README.md) client, median p99 went from
9.87 ms to 10.05 ms. Measure your workload before enabling polling.

```sh
python3 bench/compare/http/persistent.py --cpu 4 --client-cpu 0 --auto --rounds 40 --requests 3000
python3 bench/compare/http/fresh.py --server-cpus 4 --client-cpus 0 1 2 3 8 9 10 11 12 13 14 15 --auto --clients 128 --requests 4096 --rounds 40
```

## Local measurements

Linux 6.12, Intel Xeon (Sapphire Rapids) VM with four vCPUs, Rust 1.101.0
and GCC 14.2. Each server ran in a private loopback network with the same
client as its peers. The baseline is `18ed905`, and the new compiler is
`4c022ef`. The polling columns use 128 probes. The other columns use
blocking reads. All numbers are medians.

### Persistent connections

The first run used CPU 0 for the server, CPU 2 for the client and 25 rounds
of 5,000 exchanges. The repeat used CPUs 1 and 3 and 20 rounds of 4,096.

| Workload and unit | Before | Luma | Luma polling | Rust | Rust polling |
| --- | ---: | ---: | ---: | ---: | ---: |
| TCP echo (round trips/s) | 23,548 | 22,752 | 52,038 | 22,763 | 51,523 |
| TCP echo repeat (round trips/s) | 22,373 | 20,590 | 48,542 | 20,655 | 48,860 |
| Keep-alive (req/s) | 23,775 | 23,185 | 45,313 | 23,313 | 49,560 |
| Keep-alive repeat (req/s) | 24,903 | 22,754 | 54,695 | 24,567 | 52,442 |

| First run | Before | Luma | Luma polling | Rust | Rust polling |
| --- | ---: | ---: | ---: | ---: | ---: |
| TCP echo p99 (µs) | 130.72 | 137.35 | 87.04 | 133.84 | 80.70 |
| TCP echo server CPU (µs/exchange) | 13.00 | 13.78 | 18.37 | 13.76 | 18.74 |
| Keep-alive p99 (µs) | 133.30 | 140.70 | 92.17 | 145.49 | 88.46 |
| Keep-alive server CPU (µs/exchange) | 12.52 | 13.12 | 20.62 | 13.48 | 19.15 |

Polling reduced voluntary server context switches from about 999 per 1,000
exchanges to 29 for TCP and 35 for keep-alive in the first run. Server
CPU per exchange increased. Across both runs polling Luma finished ahead
of blocking Rust in 45/45 rounds for each workload. Against polling Rust
the counts were 20/45 for TCP and 25/45 for keep-alive. The benefit came
from the waiting strategy. Blocking Luma showed no repeatable improvement.

### Fresh connections

The four-worker runs shared CPUs 0–3 with the client. The one-worker runs
used CPU 0 for the server and CPUs 1–3 for the client. To repeat the
four-worker run on this layout, change the first `fresh.py` command to
`--client-cpus 0 1 2 3` and supply the baseline compiler. The repeat used
6,144 requests per round; the other rows used 4,096. All rows below
include `--spin 128` as a separate control.

| Workers / clients (rounds) | Before (req/s) | Luma (req/s) | Luma polling (req/s) | Rust (req/s) | Rust polling (req/s) | C (req/s) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 4 processes / 32 (30) | 58,558 | 57,680 | 56,832 | 54,433 | 52,639 | 57,382 |
| 4 processes / 32 repeat (24) | 58,730 | 59,431 | 58,960 | 54,103 | 55,551 | 59,833 |
| 4 threads / 32 (18) | 60,251 | 59,906 | 57,488 | 57,958 | 58,155 | 58,668 |
| 1 process / 8 (24) | 54,625 | 56,389 | 58,730 | 48,817 | 51,535 | 53,641 |
| 1 process / 128 (24) | 50,267 | 50,421 | 47,477 | 48,387 | 49,159 | 53,934 |

Blocking Luma was ahead of Rust in both four-process medians. Its change
versus the earlier compiler went in opposite directions across the two
runs. Keep blocking reads for this workload unless measurements on the
deployment host show a clear benefit from polling.
