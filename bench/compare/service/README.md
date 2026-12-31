# HTTP quote service

Measure verified HTTP/1.1 responses per second with one server worker and
one or eight concurrent clients. The server reads an inventory catalog at
startup. Each request asks for the price and availability of a quantity
of one product. A successful response includes the client's request ID,
unit price, total price, stock count and whether the order can be filled.

All four servers link the **same C socket loop**. Each language implements
request parsing, lookup, arithmetic and JSON serialization. This lets you
measure how the application code affects end-to-end latency and throughput
under one transport policy. This test cannot rank the languages' HTTP
libraries. For a Luma HTTP stack test, see the [epoll comparison](../http/elysia/).

See [the 40-round comparison](results.md) for measurements and raw samples.

## Run the correctness check

Use Linux x86-64 with a full Luma compiler, GCC, Clang, Rust 1.63 or later,
Python 3.9 or later, `taskset` and a mounted `/proc`. From the repository
root, run

```sh
make
python3 bench/compare/service/run.py --smoke
```

Use `--luma PATH`, `--gcc PATH`, `--clang PATH` or `--rustc PATH` to
select compilers. The smoke run builds every handler in a temporary directory.
It checks Luma in both debug and release modes, each with and without
`--single-core`. It exercises two clients with fragmented requests, checks
malformed fields and verifies successful and missing-product responses.
It then runs both concurrency levels with two warmups per connection and
64 measured requests per build. The smoke test checks correctness
without imposing a timing threshold. A missing compiler, timeout, wrong byte, unexpected
trailing data or failed server exits the runner with an error.

## Run a study

Choose available CPU IDs on separate physical cores. Keep the machine
quiet. Each client thread runs on the client CPU set. The server alone
uses the specified server CPU within this benchmark. For example, on
a machine with the listed CPUs, run

```sh
python3 bench/compare/service/run.py \
  --cpu 0 --client-cpus 1 2 3 4 5 6 7 15 \
  --rounds 40 --seed 271828 --requests 16384 --warmup 128 --budget-us 250 \
  --json service.json --csv service.csv
```

Add `--portable` for a separate run without native CPU options in C and
Rust. Pass `--clients 1` or `--clients 8` to isolate one case. Request
counts are total per build per round and must divide evenly between
clients. Warmup counts apply to each connection. The JSON report includes
compiler versions, flags, run settings, sample order, medians and paired
intervals. The CSV contains one sample per row in execution order.

## Time just the handler

Use `--handler-only` to measure request parsing, catalog lookups and
JSON output without a socket, HTTP response headers or client scheduling.
For example, run the following command on an available Linux CPU.

```sh
python3 -B bench/compare/service/run.py --handler-only --cpu 5 \
  --warmup 1024 --rounds 50 --baseline-luma /path/to/older/luma \
  --seed 712 --csv calls.csv
```

The [driver](handler_clock.c) reads the same generated requests and
expected responses as the HTTP client. It times batches of up to 4,096
calls using the monotonic clock. Loading inputs, starting processes,
warming up and checking all return values and output buffers happen
outside the timer. The driver verifies the JSON body for a successful
quote and the error code for a missing product. The HTTP run separately
checks response headers and malformed requests.

In this mode, `clients` is zero in the raw data. The table reports
nanoseconds per call. The paired rate compares calls per second.
Use a separate socket run to measure throughput and tail latency.

## What each server does

1. [The transport](transport.c) loads 8,192 pairs of 64-bit price and
   stock values from a generated file. It binds an ephemeral IPv4 loopback
   port, accepts the specified number of clients and closes the listener.
   One thread uses `poll`, blocking sockets and `TCP_NODELAY`. All clients
   keep their connections open with one outstanding request per connection.
2. The transport collects up to 1,024 bytes per request, including the
   terminating blank line. The [Luma](handler.lm), [C](handler.c) or
   [Rust](handler.rs) handler checks this exact request grammar. The three
   numbers may vary in length. This deliberately small grammar permits no
   additional headers, pipelining, request bodies, TLS or other routes.

   ```http
   GET /v1/quote/412?qty=3 HTTP/1.1
   Host: localhost
   Accept: application/json
   X-Request-ID: 17

   ```

3. Each field is a positive decimal integer with up to nine digits.
   Quantities above 99 are invalid. Bad requests produce HTTP 400.
   Products outside the catalog produce HTTP 404. A successful lookup
   reads the two integers at the product's index. The handler multiplies
   unit price by quantity and compares stock with quantity. Money stays
   in cents. The largest permitted total is 98,999,901 cents.
4. The handler writes compact JSON into a 256-byte output slice. Each
   language emits decimal digits in reverse, then reverses that part of
   the buffer. C uses `memcmp` and `memcpy` for fixed strings, Rust uses
   slice operations and Luma uses checked byte loops. The shared transport
   supplies error bodies, status and response headers, computes the exact
   content length and sends the contiguous response, retrying partial sends.

The handler ABI passes each slice as an address and a length in elements.
The transport owns all three nonoverlapping buffers for the duration of
the call. Luma uses `--release --single-core --obj` with safety checks on.
Rust uses optimization level 3, one codegen unit and aborting panics,
with checked slice accesses and release integer arithmetic. GCC and Clang
use `-O3`. C checks input lengths and the full output capacity explicitly.
Prices are bounded at load time and parsing limits keep the arithmetic
in range. Native runs add `-march=native` and `-C target-cpu=native`.
GCC builds the transport object once per invocation and links every
executable. Cross-language link-time optimization and profile-guided
optimization are outside this comparison.

## Read the measurements

[The runner](run.py) generates a fresh catalog and request sequence for
each round. A seeded random draw selects a missing product with probability
1/20. Python independently constructs the expected headers and body using
its JSON encoder. Every build gets the same bytes per round, including
warmup requests. The [Rust load generator](client.rs) loads these fixtures
before timing. It verifies each response byte for byte and checks EOF on
every connection.

- **Throughput** covers release of the synchronized clients through the
  last verified response. It includes scheduling, TCP, parsing, lookup,
  serialization and client verification. It excludes fixture generation,
  startup, connections, warmups and shutdown.
- **Latency** spans the start of the client write through reply validation.
  Each sample reports nearest-rank p50, p95 and p99 across all its clients.
  This closed-loop workload cannot measure the wait in an open arrival queue.
- **CPU** uses the server's process clock between sending the last warmup
  response and sending the last measured reply. It includes user and kernel
  CPU time for that process, excluding client CPU.
- **Memory** is the server's lifetime peak resident memory from Linux
  `VmHWM`, including startup and the catalog. It excludes client fixtures.

To measure a compiler change, pass `--baseline-luma /path/to/older/luma`.
The extra `before` build uses the same checked handler source and build
options as `luma`. Both run on the same catalog and requests each round.

Use a multiple of four rounds, or five with `--baseline-luma`. Each block rotates a seeded shuffle so
each build runs in every position. The table reports minimum elapsed
time and medians over rounds, including the median of the per-round
p99 values. The p99 budget applies to each round individually. A build
meets the target when all replies are correct and no round exceeds
that budget. Keep over-budget rows in the report. With at least four rounds, the runner
also estimates a paired 95% percentile interval by resampling the
per-round percentage differences in throughput 10,000 times. A positive
percentage favors Luma. An interval crossing zero leaves the direction
unresolved. Repeat with new seeds before drawing conclusions.
