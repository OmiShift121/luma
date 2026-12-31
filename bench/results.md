# Benchmark results on macOS

These are historical measurements on Apple Silicon. Compare the same workloads,
flags and concurrency before drawing conclusions. For repeatable experiments
on Linux, see the [matched workloads](compare/).

## Twenty languages

The [scripts and results](bench20/) cover one Apple Silicon machine running macOS. The score averages seven ranks across compute, checking, the fix cycle, file reads and writes, TCP and HTTP. The table lists release build time separately. Missing measurements are excluded, so Lua, for example, has five scores.

The [HTTP test](bench20/results_io_net.json) used one persistent connection and the median of three rounds. Luma recorded 71,409 responses per second and C recorded 71,369. The difference is less than 0.1%. These measurements alone cannot establish a reliable lead.

### Compute, development tools, files and networking

| Rank | Language | Avg Rank ↓ | Compute (11 kernels) | Release Build | Check | Fix Cycle | File Read | File Write | TCP Echo | HTTP |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma (`0.10.12`) | `3.00` | `7.72 ms` (#1) | `2.74 ms` (#1) | `2.27 ms` (#1) | `5.34 ms` (#1) | `8.23 ms` (#2) | `44.27 ms` (#13) | `71.8K` (#2) | `71,409` (#1) |
| 2 | LuaJIT 2.1 | `6.86` | `18.10 ms` (#15) | — | `3.49 ms` (#3) | `6.71 ms` (#3) | `8.16 ms` (#1) | `40.61 ms` (#7) | `69.7K` (#7) | `64.5K` (#12) |
| 3 | Blood 0.0.28 | `7.29` | `11.85 ms` (#6) | `560.9 ms` (#7) | `7.57 ms` (#7) | `25.79 ms` (#9) | `9.03 ms` (#3) | `46.03 ms` (#15) | `70.1K` (#5) | `70.1K` (#6) |
| 3 | Zig 0.17 | `7.29` | `10.06 ms` (#4) | `4,592 ms` (#11) | `22.47 ms` (#10) | `45.10 ms` (#10) | `10.35 ms` (#12) | `40.39 ms` (#5) | `70.1K` (#6) | `70.9K` (#4) |
| 5 | Lua 5.4 | `7.60` | `105.7 ms` (#17) | — | `2.75 ms` (#2) | `6.24 ms` (#2) | `10.34 ms` (#11) | `40.49 ms` (#6) | — | — |
| 6 | Rust (`lto=fat`) | `7.71` | `10.02 ms` (#3) | `1,788 ms` (#10) | `34.62 ms` (#13) | `70.00 ms` (#13) | `10.57 ms` (#14) | `38.81 ms` (#3) | `74.0K` (#1) | `70.1K` (#7) |
| 7 | OCaml 5.5 | `8.43` | `14.84 ms` (#12) | `128.7 ms` (#3) | `12.05 ms` (#9) | `20.70 ms` (#8) | `9.06 ms` (#4) | `40.29 ms` (#4) | `64.0K` (#13) | `69.9K` (#9) |
| 8 | C (`clang -O3 -flto`) | `8.57` | `9.21 ms` (#2) | `132.4 ms` (#4) | `25.87 ms` (#11) | `54.32 ms` (#11) | `10.76 ms` (#15) | `46.84 ms` (#16) | `71.4K` (#3) | `71,369` (#2) |
| 9 | Bun 1.3 | `10.00` | `13.91 ms` (#10) | — | `6.18 ms` (#5) | `12.30 ms` (#5) | `9.22 ms` (#6) | `41.49 ms` (#10) | `53.6K` (#17) | `56.0K` (#17) |
| 10 | Swift 6.3 | `10.57` | `13.54 ms` (#9) | `764.1 ms` (#8) | `147.7 ms` (#17) | `287.2 ms` (#17) | `9.14 ms` (#5) | `42.05 ms` (#11) | `65.8K` (#10) | `70.2K` (#5) |
| 11 | C++ (`-O3 -flto`) | `10.86` | `10.63 ms` (#5) | `348.7 ms` (#6) | `257.6 ms` (#19) | `485.1 ms` (#18) | `10.56 ms` (#13) | `44.31 ms` (#14) | `70.8K` (#4) | `71.0K` (#3) |
| 11 | Perl 5.34 | `10.86` | `680.3 ms` (#20) | — | `4.18 ms` (#4) | `8.62 ms` (#4) | `13.27 ms` (#18) | `42.81 ms` (#12) | `67.9K` (#8) | `68.1K` (#10) |
| 13 | Go 1.27 | `11.00` | `12.42 ms` (#7) | `41.45 ms` (#2) | `87.01 ms` (#16) | `129.0 ms` (#16) | `9.53 ms` (#8) | `36.90 ms` (#1) | `61.0K` (#15) | `62.5K` (#14) |
| 14 | Python 3.15 | `11.43` | `299.0 ms` (#19) | — | `26.77 ms` (#12) | `61.39 ms` (#12) | `9.46 ms` (#7) | `40.77 ms` (#8) | `67.1K` (#9) | `63.4K` (#13) |
| 15 | Nim 2.4 | `12.29` | `14.03 ms` (#11) | `790.7 ms` (#9) | `397.9 ms` (#20) | `790.2 ms` (#20) | `10.27 ms` (#10) | `38.49 ms` (#2) | `64.1K` (#12) | `67.6K` (#11) |
| 16 | Ruby 4.0 | `13.29` | `204.2 ms` (#18) | — | `6.23 ms` (#6) | `12.88 ms` (#6) | `12.45 ms` (#17) | `50.22 ms` (#17) | `61.5K` (#14) | `62.3K` (#15) |
| 17 | Node.js 22 | `13.86` | `16.07 ms` (#13) | — | `38.76 ms` (#14) | `83.59 ms` (#15) | `10.24 ms` (#9) | `41.41 ms` (#9) | `51.6K` (#19) | `54.5K` (#18) |
| 18 | PHP 8.5 | `14.57` | `99.53 ms` (#16) | — | `40.19 ms` (#15) | `79.72 ms` (#14) | `19.66 ms` (#19) | `54.31 ms` (#19) | `64.8K` (#11) | `70.0K` (#8) |
| 19 | Deno 2 | `15.14` | `16.61 ms` (#14) | — | `8.29 ms` (#8) | `18.15 ms` (#7) | `31.41 ms` (#20) | `62.75 ms` (#20) | `51.9K` (#18) | `50.7K` (#19) |
| 20 | Java 25 | `15.86` | `13.46 ms` (#8) | `254.5 ms` (#5) | `249.3 ms` (#18) | `498.8 ms` (#19) | `11.11 ms` (#16) | `52.17 ms` (#18) | `58.1K` (#16) | `58.0K` (#16) |

A separate run with a warm language server took 0.218 ms for an in-memory check and fix.

## Standard library

On Apple Silicon, Luma ranked first in seven tests and second in two. Its average rank was 1.22. The nine median times add up to 21.25 ms for Luma, 28.31 ms for C and 33.12 ms for Rust. Deno led MD5 by 0.007 ms and C led Base64 encoding by 0.006 ms. The [recorded results](bench_stdlib/results_stdlib_20langs.json) give medians without the individual samples needed to judge those margins.

The [runner](bench_stdlib/bench_stdlib_20langs.py) checks eight outputs against reference values. The random number test measures five million draws using different generators and records the elapsed time without checking the output.

| Rank | Language | Avg Rank ↓ | Total (ms) | SHA-256 (10 MB) | MD5 (10 MB) | HMAC (20K) | B64 Enc (10 MB) | B64 Dec (14 MB) | Hex E+D (22.5 MB) | Rand (5M u64) | Time (2M ns) | Path (800K ops) |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma (`--release`) | `1.22` | `21.25` | `3.03` (#1) | `11.198` (#2) | `2.73` (#1) | `0.393` (#2) | `0.61` (#1) | `0.59` (#1) | `0.93` (#1) | `0.61` (#1) | `1.16` (#1) |
| 2 | C (`clang -O3 -flto` + NEON) | `3.78` | `28.31` | `3.25` (#3) | `11.82` (#7) | `6.28` (#6) | `0.387` (#1) | `0.66` (#2) | `0.74` (#2) | `1.12` (#3) | `0.96` (#2) | `3.10` (#8) |
| 3 | C++ (`clang++ -O3 -flto` + NEON) | `5.33` | `29.68` | `3.44` (#6) | `12.57` (#13) | `7.05` (#9) | `0.42` (#3) | `0.71` (#3) | `0.79` (#4) | `1.10` (#2) | `0.98` (#3) | `2.60` (#5) |
| 4 | Rust (`opt=3 lto=fat` + NEON) | `6.78` | `33.12` | `4.13` (#14) | `12.78` (#14) | `3.47` (#2) | `0.46` (#4) | `0.75` (#5) | `0.77` (#3) | `1.14` (#4) | `1.49` (#6) | `8.14` (#9) |
| 5 | Swift 6.3 (`-Ounchecked`) | `8.11` | `56.02` | `3.33` (#5) | `12.35` (#9) | `7.35` (#11) | `2.57` (#10) | `2.62` (#10) | `5.16` (#8) | `1.14` (#6) | `18.84` (#8) | `2.66` (#6) |
| 6 | Zig 0.17 (`-OReleaseFast`) | `8.56` | `36.02` | `3.53` (#8) | `12.98` (#16) | `3.75` (#4) | `3.70` (#17) | `2.80` (#12) | `5.11` (#7) | `1.14` (#5) | `1.01` (#4) | `2.00` (#4) |
| 7 | Nim 2.4 (`-d:danger -flto`) | `8.67` | `38.11` | `3.48` (#7) | `12.81` (#15) | `7.16` (#10) | `2.59` (#11) | `2.69` (#11) | `5.23` (#9) | `1.18` (#7) | `1.03` (#5) | `1.95` (#3) |
| 8 | Java 25 (JVM C2) | `9.11` | `56.41` | `3.53` (#9) | `11.77` (#5) | `4.31` (#5) | `3.65` (#16) | `4.47` (#16) | `6.58` (#12) | `1.69` (#8) | `18.91` (#9) | `1.49` (#2) |
| 9 | Deno | `9.11` | `246.96` | `3.29` (#4) | `11.191` (#1) | `30.07` (#15) | `1.07` (#7) | `1.32` (#7) | `4.00` (#5) | `6.96` (#12) | `138.99` (#17) | `50.07` (#14) |
| 10 | Bun 1.3 | `9.56` | `130.09` | `3.65` (#12) | `12.36` (#10) | `6.96` (#8) | `0.51` (#5) | `0.72` (#4) | `5.00` (#6) | `11.07` (#14) | `37.77` (#12) | `52.04` (#15) |
| 11 | LuaJIT 2.1 (FFI) | `9.78` | `123.90` | `3.19` (#2) | `11.40` (#3) | `6.82` (#7) | `2.69` (#12) | `3.75` (#15) | `5.64` (#11) | `6.90` (#11) | `39.48` (#14) | `44.03` (#13) |
| 12 | Go 1.27 | `10.33` | `82.25` | `3.57` (#10) | `11.80` (#6) | `3.51` (#3) | `3.15` (#14) | `3.17` (#14) | `7.96` (#13) | `1.76` (#10) | `25.23` (#11) | `22.10` (#12) |
| 13 | Blood 0.0.28 (`-O3 --lto full`) | `11.56` | `123.16` | `29.87` (#18) | `29.46` (#19) | `31.26` (#16) | `2.56` (#9) | `2.54` (#9) | `5.47` (#10) | `1.76` (#9) | `17.24` (#7) | `3.00` (#7) |
| 14 | PHP 8 (OPcache JIT) | `11.89` | `139.20` | `25.98` (#17) | `12.46` (#12) | `29.02` (#14) | `0.76` (#6) | `0.96` (#6) | `11.45` (#16) | `20.14` (#16) | `23.85` (#10) | `14.60` (#10) |
| 15 | Node.js 22 | `12.44` | `151.96` | `3.71` (#13) | `12.40` (#11) | `16.81` (#13) | `1.18` (#8) | `1.39` (#8) | `11.25` (#15) | `7.50` (#13) | `45.05` (#15) | `52.67` (#16) |
| 16 | Python 3 | `14.11` | `902.00` | `3.60` (#11) | `12.17` (#8) | `15.68` (#12) | `2.75` (#13) | `2.86` (#13) | `8.97` (#14) | `430.80` (#19) | `257.65` (#18) | `167.52` (#19) |
| 17 | Perl 5 | `16.11` | `1594.89` | `18.64` (#16) | `11.64` (#4) | `35.09` (#17) | `3.42` (#15) | `7.52` (#18) | `28.92` (#18) | `143.53` (#18) | `285.94` (#19) | `1060.19` (#20) |
| 18 | OCaml 5.5 (`-O3`) | `16.56` | `249.45` | `57.95` (#19) | `13.04` (#17) | `63.01` (#19) | `8.69` (#19) | `13.17` (#19) | `17.19` (#17) | `17.70` (#15) | `38.75` (#13) | `19.94` (#11) |
| 19 | Ruby 4.0 (YJIT) | `17.67` | `1192.78` | `7.11` (#15) | `14.90` (#18) | `54.45` (#18) | `5.41` (#18) | `5.09` (#17) | `53.23` (#19) | `826.74` (#20) | `81.77` (#16) | `144.09` (#18) |
| 20 | Lua 5.4 | `19.33` | `5839.66` | `1033.70` (#20) | `426.30` (#20) | `1111.02` (#20) | `623.96` (#20) | `391.70` (#20) | `1671.23` (#20) | `96.38` (#17) | `428.14` (#20) | `57.23` (#17) |

### macOS x86-64 under Rosetta 2

These x86-64 timings were reported under Rosetta 2 on macOS. The repository has no per-run samples for this comparison. The last column divides C time by Luma time. The reported totals differ from the sum of the rounded rows by 0.01 ms.

| Kernel | Luma x86_64 | C x86_64 (`clang -O3 -flto` + SSSE3 + CommonCrypto) | Speedup |
| --- | ---: | ---: | ---: |
| `crypto.sha256` (10 MB) | `24.84 ms` | `26.07 ms` | 1.05× faster |
| `crypto.md5` (10 MB) | `16.54 ms` | `18.89 ms` | 1.14× faster |
| `crypto.hmacSha256` (20K) | `25.01 ms` | `27.46 ms` | 1.10× faster |
| `encoding.base64Encode` (10 MB) | `1.06 ms` | `1.34 ms` | 1.26× faster |
| `encoding.base64Decode` (14 MB) | `1.72 ms` | `1.95 ms` | 1.13× faster |
| `encoding.hexEncode/Decode` (22.5 MB) | `1.74 ms` | `1.73 ms` | `0.99×` |
| `rand.u64` (5M draws) | `1.17 ms` | `1.42 ms` | 1.21× faster |
| `time.nowNs` (2M calls) | `14.19 ms` | `17.56 ms` | 1.24× faster |
| `path.*` (800K ops) | `4.33 ms` | `4.18 ms` | `0.97×` |
| Total (All 9 Kernels) | `90.61 ms` | `100.61 ms` | 1.11× (7 of 9 faster) |

## Self-hosted compiler

The [self-hosted compiler](../compiler_selfhost/) implements a subset of Luma. This comparison uses four compute kernels. The table above uses eleven.

| Compiler / Language | 4 Core Kernels | Release Build | Check | Fix Cycle | File Read | TCP Echo | HTTP | Binary Size |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Luma (`build/luma`) | `4.38 ms` | `2.74 ms` | `2.27 ms` | `5.34 ms` (`0.22 ms` LSP) | `8.23 ms` | `71.8K` | `71.4K` | `16.7 KB` |
| Self-hosted Luma | `5.61 ms` | `2.42 ms` | `2.14 ms` | `4.06 ms` (`0.17 ms` batch) | `8.75 ms` | `71.4K` | `71.3K` | `16.7 KB` |
| C (`clang -O3 -flto`) | `4.87 ms` | `132.4 ms` | `25.87 ms` | `54.32 ms` | `10.76 ms` | `71.4K` | `71.4K` | `34.2 KB` |
| Zig 0.17 (`-OReleaseFast`) | `5.60 ms` | `4,592 ms` | `22.47 ms` | `45.10 ms` | `10.35 ms` | `70.1K` | `70.9K` | `381.2 KB` |
| Rust (`opt=3 lto=fat`) | `5.74 ms` | `1,788 ms` | `34.62 ms` | `70.00 ms` | `10.57 ms` | `74.0K` | `70.1K` | `428.5 KB` |
| Swift 6.3 | `6.32 ms` | `764.1 ms` | `147.7 ms` | `287.2 ms` | `9.14 ms` | `65.8K` | `70.2K` | `55.7 KB` |
| C++ (`clang++ -O3 -flto`) | `6.33 ms` | `348.7 ms` | `257.6 ms` | `485.1 ms` | `10.56 ms` | `70.8K` | `71.0K` | `36.0 KB` |
| Go 1.27 | `6.62 ms` | `41.45 ms` | `87.01 ms` | `129.0 ms` | `9.53 ms` | `61.0K` | `62.5K` | `1,604 KB` |
| Blood 0.0.28 (`--opt 3 --lto full`) | `6.71 ms` | `560.9 ms` | `7.57 ms` | `25.79 ms` | `9.03 ms` | `70.1K` | `70.1K` | `168.5 KB` |
| OCaml 5.5 (`ocamlopt -O3`) | `7.27 ms` | `128.7 ms` | `12.05 ms` | `20.70 ms` | `9.06 ms` | `64.0K` | `69.9K` | `1,037 KB` |
| Java 25 | `7.68 ms` | `254.5 ms` | `249.3 ms` | `498.8 ms` | `11.11 ms` | `58.1K` | `58.0K` | `4.3 KB` (`.class`) |
| Nim 2.4 | `8.36 ms` | `790.7 ms` | `397.9 ms` | `790.2 ms` | `10.27 ms` | `64.1K` | `67.6K` | `72.6 KB` |

## HTTP frameworks

The [HTTP/1.1 benchmark](bench_frameworks/results_frameworks.json) used 64 connections. Each request rate is in responses per second. The last column measures JSON responses with a pipeline depth of 16. The other columns use keep-alive with one request at a time per connection.

| Framework | RSS Memory | Cold Start | `GET /` (Text) | `GET /json` | `GET /api/users/:id` | `POST /api/users` | Pipelined (d=16) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Lumora (Luma 4c) | 2.78 MB | 2.80 ms | 204,824 | 205,340 | 201,876 | 201,550 | 3,197,872 |
| Lumora (Luma 1c) | 1.81 MB | 146.56 ms | 229,706 | 226,744 | 200,034 | 172,839 | 2,805,912 |
| Rust Axum (Tokio) | 9.47 MB | 5.47 ms | 203,502 | 203,237 | 204,016 | 200,374 | 1,394,441 |
| Go Fiber (v2) | 24.22 MB | 613.33 ms | 187,352 | 184,734 | 183,691 | 183,667 | 1,059,280 |
| Bun.serve (Raw) | 45.78 MB | 13.45 ms | 260,282 | 237,804 | 217,500 | 163,452 | 514,326 |
| Go Gin | 36.27 MB | 424.93 ms | 178,622 | 171,097 | 174,585 | 172,878 | 425,044 |
| Go net/http | 27.06 MB | 392.65 ms | 178,094 | 176,583 | 173,748 | 166,912 | 390,378 |
| Hono (Deno) | 58.00 MB | 133.46 ms | 218,780 | 212,745 | 196,548 | 139,639 | 339,786 |
| Fastify (Node 22) | 89.23 MB | 146.31 ms | 121,680 | 116,329 | 113,440 | 89,330 | 176,574 |
| ElysiaJS (Bun) | 159.62 MB | 46.55 ms | 191,446 | 183,784 | 165,430 | 120,701 | 44,323 |
| Hono (Bun) | 73.83 MB | 22.98 ms | 218,858 | 192,422 | 169,244 | 133,828 | 43,850 |
| Express (Node 22) | 194.36 MB | 117.53 ms | 23,640 | 23,918 | 23,246 | 20,860 | 27,108 |
