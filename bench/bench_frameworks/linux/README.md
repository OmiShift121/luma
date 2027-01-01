# Linux HTTP framework comparison

This driver uses the [same four routes](../run_bench_frameworks.py) as the macOS comparison. All servers listen on loopback. Each run serves plaintext, static JSON, a path parameter and a JSON POST. A fifth test sends 16 requests per batch to the JSON route.

## Run

Use Linux, Python 3.11 or newer, Go, Rust and Cargo, Bun, Node.js, npm, Deno, taskset and procps. Build Luma with `make` and put a checkout of [Lumora](https://github.com/luma-lang/lumora) next to the Luma repository. The January run used Lumora `5315494`.

Choose separate physical cores for the servers and clients. From the Luma root, prepare a **new scratch directory** for dependencies, generated sources, server binaries and requests. Preparing the dependencies and the first Rust build require network access.

```sh
work=$(mktemp -d)
mkdir "$work/js" "$work/go"
(
    cd "$work/js" || exit 1
    npm init -y
    npm install --no-audit --no-fund --ignore-scripts --save-exact \
        elysia@1.4.34 express@5.3.0 fastify@5.12.10 hono@4.13.28
)
(
    cd "$work/go" || exit 1
    go mod init lumabench
    go get github.com/gofiber/fiber/v2@v2.52.16 github.com/gin-gonic/gin@v1.13.0
)
python3 -B bench/bench_frameworks/linux/run.py \
    --work "$work" --lumora ../lumora --output "$work/results.json" \
    --server-cpus 1 2 3 4 --client-cpus 10 11 12 13 \
    --connections 64 --warm-ms 350 --ms 1050 --rounds 3
```

Keep the dependency lockfiles from the scratch directory to reproduce the exact dependency graph. The runner shuffles server order with a fixed seed every round. Every server uses the first listed server CPU except `Lumora-4c`, which gets all four. Compare the four-worker result separately.

## Read the measurements

The preflight checks each HTTP status and parses JSON before comparing the fields. The Go client then checks every response against the full body returned by that server in preflight. A connection error, incorrect reply or idle connection invalidates the run. Failed rows have no median. To catch slow connections, use a measurement period long enough for all clients to complete requests after warmup.

Throughput counts replies to batches sent and completed inside the timed window. The client records latency from batch submission to each response, capped at 100,000 microseconds. In the pipelined case this includes waiting behind earlier requests. Startup ends after a successful GET. RSS sums resident pages reported by `ps` for the server group after the last route, so it may count shared pages more than once.

These figures describe this client, concurrency and workload. The client can limit throughput, especially with pipelining. Inspect latency and failures alongside throughput. The test has no database or TLS.
