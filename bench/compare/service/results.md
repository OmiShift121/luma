# Quote service measurements

On this Linux host, Luma needed more CPU time per quote than the C and
Rust handlers. With native CPU flags for C and Rust, Clang had the highest
median throughput at both concurrency levels. Luma trailed Clang by a
median of 1.62% in paired one-client rounds and 4.96% with eight clients.
The same C transport serves every handler.

## Reproduce the run

See [the workload and verification rules](README.md). The reference run
used Linux 7.4.0 on an AMD Ryzen 9 5950X, Python 3.14.11, GCC 16.2.0,
Clang 23.1.7, rustc 1.100.1 and Luma 0.10.12 from `48cf9a8`.
Both runs used the same saved Luma executable. Its SHA-256 was
`c4ace45a6b21a955f7cd1044b31c9718932cd02a85eabf07bcd50df3669192f3`.
Background system activity was possible. Each build ran ten times
in each position for each concurrency level.

Run these commands from the repository root with the desired compiler
in `build/luma`. Adjust CPU IDs for another machine.

```sh
python3 bench/compare/service/run.py \
  --cpu 0 --client-cpus 1 2 3 4 5 6 7 15 --rounds 40 --seed 271828 \
  --requests 16384 --warmup 128 --budget-us 250 --csv service-native.csv
python3 bench/compare/service/run.py --portable \
  --cpu 0 --client-cpus 1 2 3 4 5 6 7 15 --rounds 40 --seed 271828 \
  --requests 16384 --warmup 128 --budget-us 250 --csv service-portable.csv
```

Each sample includes 16,384 timed replies after 128 warmups per client.
The server's CPU time and peak resident memory exclude the load generator.
Tables show medians except for minimum elapsed time and the count of
rounds over the 250 µs p99 limit. Every timed response passed the byte
check, including expected 404 replies. Across both profiles, clients
verified 10,485,760 timed replies.

The portable and native runs also differ in how the shared C transport
and Rust load generator were compiled. Compare handlers within a profile.
The results cover the stated flags. They do not establish a maximum
for any compiler.

## Native C and Rust

[Raw native samples](native.csv)

| Clients | Handler | req/s | Min ms | Median ms | p50 µs | p95 µs | p99 µs | CPU ns/req | Peak KiB | Over budget |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma | 67,311 | 229.00 | 243.41 | 14.66 | 15.54 | 18.38 | 6,332 | 2,464 | 0/40 |
| 1 | GCC | 68,786 | 226.27 | 238.19 | 14.33 | 15.33 | 18.14 | 6,028 | 2,456 | 0/40 |
| 1 | Clang | 68,837 | 222.89 | 238.01 | 14.31 | 15.19 | 18.16 | 6,029 | 2,460 | 0/40 |
| 1 | Rust | 68,453 | 225.19 | 239.35 | 14.36 | 15.50 | 18.52 | 6,070 | 2,732 | 0/40 |
| 8 | Luma | 170,024 | 94.10 | 96.36 | 39.60 | 79.43 | 81.87 | 3,771 | 2,456 | 0/40 |
| 8 | GCC | 177,064 | 89.77 | 92.53 | 37.77 | 75.59 | 77.89 | 3,520 | 2,476 | 0/40 |
| 8 | Clang | 178,719 | 89.63 | 91.67 | 37.59 | 75.15 | 77.12 | 3,502 | 2,456 | 0/40 |
| 8 | Rust | 177,433 | 89.96 | 92.34 | 37.72 | 75.51 | 78.06 | 3,520 | 2,712 | 0/40 |

## Portable C and Rust

[Raw portable samples](portable.csv)

| Clients | Handler | req/s | Min ms | Median ms | p50 µs | p95 µs | p99 µs | CPU ns/req | Peak KiB | Over budget |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma | 67,519 | 230.80 | 242.66 | 14.64 | 15.21 | 18.09 | 6,310 | 2,458 | 0/40 |
| 1 | GCC | 68,554 | 224.90 | 239.00 | 14.44 | 14.95 | 17.78 | 6,085 | 2,462 | 0/40 |
| 1 | Clang | 68,768 | 219.97 | 238.25 | 14.37 | 15.00 | 17.73 | 6,018 | 2,476 | 0/40 |
| 1 | Rust | 68,526 | 227.14 | 239.09 | 14.44 | 15.02 | 17.82 | 6,089 | 2,712 | 0/40 |
| 8 | Luma | 169,068 | 96.21 | 96.91 | 39.94 | 80.05 | 83.66 | 3,805 | 2,462 | 0/40 |
| 8 | GCC | 176,983 | 91.81 | 92.57 | 38.00 | 76.14 | 79.07 | 3,534 | 2,460 | 0/40 |
| 8 | Clang | 177,017 | 91.64 | 92.56 | 38.04 | 76.18 | 79.26 | 3,543 | 2,464 | 0/40 |
| 8 | Rust | 177,173 | 91.94 | 92.47 | 38.04 | 76.20 | 79.09 | 3,547 | 2,724 | 0/40 |

## Paired throughput differences

Each percentage compares Luma with the other handler in the same
round. Negative values mean Luma processed fewer requests per second.
All intervals lie below zero in this run. No build exceeded the p99
budget in any round.

| Profile | Clients | Other handler | Luma ahead | Median difference | 95% interval |
| --- | ---: | --- | ---: | ---: | --- |
| native | 1 | GCC | 10/40 | -1.55% | [-2.21%, -0.92%] |
| native | 1 | Clang | 4/40 | -1.62% | [-2.35%, -1.14%] |
| native | 1 | Rust | 10/40 | -1.53% | [-2.08%, -1.01%] |
| native | 8 | GCC | 4/40 | -4.55% | [-4.88%, -3.73%] |
| native | 8 | Clang | 3/40 | -4.96% | [-5.92%, -4.48%] |
| native | 8 | Rust | 5/40 | -4.12% | [-5.63%, -3.29%] |
| portable | 1 | GCC | 4/40 | -1.60% | [-2.31%, -1.33%] |
| portable | 1 | Clang | 3/40 | -1.97% | [-2.62%, -1.65%] |
| portable | 1 | Rust | 6/40 | -1.50% | [-1.97%, -1.01%] |
| portable | 8 | GCC | 4/40 | -4.52% | [-4.69%, -4.27%] |
| portable | 8 | Clang | 1/40 | -4.51% | [-4.83%, -4.20%] |
| portable | 8 | Rust | 5/40 | -4.52% | [-4.72%, -4.26%] |

## Where to look next

At eight clients, native Luma used about 269 more server CPU
nanoseconds per request than native Clang. In the Luma object,
`take` compares the request prefix one byte at a time and `append`
copies fixed JSON keys with a checked loop. The C and Rust sources
use bulk string and slice operations. Profile checked byte-copy
and comparison code generation before attributing the entire gap to
those loops. The measured server CPU time includes socket work too.

## Reusing a checked byte index

We compiled the same `handler.lm` with `8e242ab` and `8e3dba5`, using
`--release --single-core --obj`. The x86-64 backend can store a computed
byte at a checked index held in a register. The quote handler object
shrank by 80 bytes. The source and destination checks still run before
an out-of-bounds access.

In [32 paired rounds](byte-stores.csv) per client count, the server ran
on CPU 10 and the clients on CPUs 1 through 8. Both builds used the same
transport, catalog and workload. We used seed 271828, 96 warmups per
connection and 8,192 timed replies per build per round. The programs
swapped order in consecutive rounds. All 1,048,576 timed replies passed
verification. This is a separate comparison of two Luma compilers.

| Clients | Paired throughput change | 95% interval |
| ---: | ---: | ---: |
| 1 | +0.12% | −0.49% to +0.41% |
| 8 | +0.43% | +0.17% to +0.77% |

The one-client result is inconclusive. With eight clients, median server
CPU time went from 4,573 to 4,548 ns per reply. That small improvement
does not close the gap to the fastest C and Rust runs above.

## Scanning the first bytes of a string

Luma `529a020` checks the first 16 bytes of a string in one load when
they fit in the current page. The previous version checked individual
bytes until it reached a 16-byte boundary. The x86-64 string
length checks still stop at the first zero. The guard-page test covers
every start offset in two readable pages followed by an unreadable page.

We repeated the [paired test](string-length.csv) above with the same
handler source and compilers `2f80c53` and `529a020`. Each used the same
CPU placement, seed, catalog and requests as the byte-store experiment.
All 1,048,576 timed replies passed. The Luma object grew by 16 bytes.
With eight clients, median server CPU time went from 4,620 to 4,588 ns
per request. The one-client result is inconclusive.

| Clients | Paired throughput change | 95% interval |
| ---: | ---: | ---: |
| 1 | +0.95% | −0.44% to +1.23% |
| 8 | +0.45% | +0.14% to +1.05% |

A separate [40-round comparison](length-native.csv) used the native
command above with seed 161803 and the same toolchain versions.
The compiler was built on `2f80c53` with the code change in `529a020`.
The client checked 5,242,880 timed replies. All rounds met the 250 µs
p99 target. Values are median requests per second.

| Clients | Luma | GCC | Clang | Rust |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 69,263 | 70,277 | 70,601 | 70,315 |
| 8 | 175,443 | 182,347 | 182,241 | 181,687 |

With eight clients, Luma trailed GCC by 3.82% in paired throughput
(95% interval 3.46% to 4.37%). The handlers use a common C socket loop.
The tests cover plain HTTP with one request in flight per connection.

## Copying strings into response buffers

The x86-64 backend can copy several bytes at a time when the complete
string fits in the destination slice and the buffers are disjoint.
Short buffers and overlapping copies use the original checked loop.
This added 112 bytes to the handler object.

We ran `b7e8e97` and `f23019e` together on the same Ryzen 9 5950X with
the native C and Rust flags above. The server ran on CPU 14 and the
clients used CPUs 0–3 and 6–9. Other cores were running compiler tests.
Each of the [40 rounds](range-copy.csv) used a fresh catalog and 16,384
timed requests per build. All replies matched and every round met the
250 µs p99 budget. The table shows median requests per second.

| Clients | Luma before | Luma after | GCC | Clang | Rust |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 53,971 | 54,167 | 54,687 | 54,633 | 54,723 |
| 8 | 138,195 | 138,747 | 140,593 | 141,320 | 141,020 |

The paired rate change for Luma was −0.27% with one client and +0.45%
with eight. The 95% intervals were −1.14% to +0.82% and −0.45% to
+3.08%. Neither run established an end-to-end improvement.

## Comparing strings while parsing a request

We also measured the copy change together with a faster test for equal
byte ranges. Both versions still parse the complete request and build
the response. They run the original byte loop on a mismatch so a
difference in the first byte can still return before a later index
would fail.

### Direct handler calls

Use [the direct driver](README.md#time-just-the-handler) with `b7e8e97`
as the baseline and `0945537` as the current compiler. We ran on CPU 5
with 1,024 warmup calls and 16,384 timed calls per build per round.
Each row links to all 50 rounds. Values are median nanoseconds per call.

| Seed | Luma before | Luma after | GCC | Clang | Rust |
| ---: | ---: | ---: | ---: | ---: | ---: |
| [712](handler-712.csv) | 242.91 | 160.62 | 57.39 | 61.86 | 65.03 |
| [1861](handler-1861.csv) | 244.13 | 159.83 | 57.17 | 61.42 | 64.62 |

Luma processed about 52% more calls per second on both seeds. GCC
still finished each call in about a third of the time Luma needed.

### HTTP over loopback

We ran the same two compiler builds over the shared C transport. The
table shows median requests per second over 40 rounds with 16,384
timed requests and 128 warmups per client per round. The first run
overlapped compiler tests on other cores. The repeat used a fresh
seed after the tests finished. All replies matched. Each Luma round
met the 250 µs p99 budget.

| Seed | Clients | Luma before | Luma after | GCC | Clang | Rust |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [712](range-both.csv) | 1 | 52,250 | 52,487 | 52,442 | 52,938 | 53,250 |
| 712 | 8 | 136,672 | 136,714 | 138,950 | 138,721 | 139,585 |
| [1861](range-repeat.csv) | 1 | 53,440 | 53,753 | 53,895 | 54,031 | 54,110 |
| 1861 | 8 | 136,990 | 137,948 | 140,391 | 140,885 | 140,285 |

With eight clients the paired change from the earlier Luma build was
−0.39% on seed 712 and +1.09% on seed 1861. The 95% intervals were
−1.57% to +1.05% and −1.31% to +3.45%. We could measure a gain in the
handler alone. The HTTP timings leave the effect on throughput uncertain.

To repeat either HTTP run, substitute the two compiler paths and seed.

```sh
python3 -B bench/compare/service/run.py --luma /path/to/current/luma \
  --baseline-luma /path/to/older/luma --seed 1861 --rounds 40 \
  --cpu 14 --client-cpus 0 1 2 3 6 7 8 9 --csv quotes.csv
```
