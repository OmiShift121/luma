# Luma development checklist

Try the [local health endpoint](examples/healthcheck/README.md#serve-a-health-report) and [SQLite history](examples/healthcheck/history/). Next, test [service shutdown](#a-linux-service) during blocked I/O and add history pagination to the [desktop chat](#a-discord-client-in-luma).

The baseline is [Luma 0.10.11](docs/releases/v0.10.11.md). Open boxes describe proposed work. The version numbers below give a suggested order. Each project can ship working examples earlier.

| Proposed milestone | What a programmer should be able to do |
| --- | --- |
| 0.10.10 (done) | Run the same workload in flat and nested loops without retaining temporary strings. |
| 0.10.11 (done) | Link a package that defines `close` without overriding the system function. |
| 0.11.0 | Build, profile, test and operate a Linux service with bounded memory. |
| 0.12.0 | Build the same project for multiple systems and choose how it links native libraries. |
| 0.13.0 | Use packaged HTTP, TLS, WebSocket, JSON and database libraries together. |
| 0.14.0 | Install a desktop chat client and recover a session after losing connectivity. |
| Kernel work in parallel | Boot Linux with a tested Luma component and boot a separate Luma kernel in QEMU. |

## Start coding today

From a Linux checkout with the [build tools](docs/human/guide/getting-started.md) installed, try the existing Healthcheck project.

```sh
make
export PATH="$PWD/build:$PATH"
cd examples/healthcheck
luma test
luma run -- --check sample.conf
```

The three tests should pass and the last command should print `valid config, 4 checks`. For a first change, add a test for a heartbeat counter that stays at 7. Check that [progress](examples/healthcheck/src/rules.lm) returns a delta of zero and that a minimum of one reports `insufficient_progress`. Follow the [worked exercise](examples/healthcheck/README.md#exercise-a-stalled-worker), then try the [stalled worker demo](examples/healthcheck/README.md).

## Memory and ownership

- [x] [Compare flat and batched loops in CI](tests/fs/string_arena.py). One million request IDs sum to 13,888,890 bytes. The longer run checks 100 batches, allocation positions and resident memory separately.
- [x] Reclaim temporary strings in eligible nested loops and helper calls. [Lifetime tests](tests/run/str_reclaim.lm) cover strings returned to the caller, captured by closures or stored in structs and collections. Linux runs the tests on x86-64 and on ARM64 under QEMU.
- [ ] Define ownership transfer, borrowing and cleanup on error paths. Reject dangling slices, double frees and invalid cross-thread references. Document which side releases each C or Rust buffer.
- [ ] Test per-thread arenas and per-request cleanup with concurrent clients. Retained responses must survive the next read. Check cancellation, worker shutdown, allocation failure and explicit memory limits.
- [ ] Expose allocation counts, live bytes, cached bytes and high-water marks. Try `luma run --memory-stats` and `luma test --check-leaks` as opt-in interfaces. Include OS handles in leak checks.

## A Linux service

Build on [Healthcheck](examples/healthcheck/) and [Logwatch](examples/logwatch/). Keep their one-shot commands usable from scripts. Start on Linux x86-64 and run the same service tests on ARM64.

- [x] Add [watch mode](examples/healthcheck/README.md#watch-a-worker-on-linux) with sequential scheduling, cooperative deadlines, stop-file cancellation and config reload. [Test](examples/healthcheck/tests/watch.py) that a malformed replacement leaves the previous config active.
- [ ] Handle stalled filesystems and blocked log consumers. Check shutdown while I/O is blocked.
- [x] Add a [local health endpoint and structured reports](examples/healthcheck/tests/endpoint.py). Test slow clients, partial reads, disconnections, log rotation and a worker that stops making progress.
- [x] Sample [history in SQLite](examples/healthcheck/history/). Test [schema initialization, rollback, retention limits and database locks](examples/healthcheck/tests/history.py) and [full disks](examples/healthcheck/tests/full_disk.py). Keep a file-only configuration.
- [x] Ship a [systemd user service](examples/healthcheck/healthcheck.service), unprivileged installation instructions and a sample configuration.
- [ ] Automate upgrade and rollback tests. Run a 24-hour load test. Publish throughput, p99 latency, memory and open file counts before and after repeated restarts and reconnects.

## A Discord client in Luma

Use a desktop chat client to find the gaps in Luma's GUI, networking and storage support. Develop the interface against synthetic messages and a local server so contributors can run it without a Discord account.

- [x] Build a [Linux desktop window](examples/chat/README.md) with workspace and channel navigation, local history, a composer and keyboard shortcuts. Exercise Thai, Japanese and emoji in the GTK self-test.
- [ ] Test input methods, scaling, keyboard-only operation and screen-reader navigation on a real desktop.
- [x] Connect [two GTK clients](examples/chat/live/) to a local WebSocket server. Test offline startup, sending, reconnects, draft preservation and bounded replay.
- [x] [Save chat messages in SQLite](examples/chat/live/#save-messages-across-restarts) and retry unconfirmed sends by ID. [Tests](examples/chat/live/tests/peers.py) cover a lost receipt, a locked database and replay after restart.
- [ ] Support edits, deletion, history pagination and unread counts. Limit database growth and outgoing queues for slow clients. Move disk I/O off the GTK and server event loops.
- [ ] Map each Discord feature to a documented API, account type and permission. List gaps in normal user login, history, direct messages, sending messages and voice before promising client compatibility. Keep the [Discord Gateway](https://docs.discord.com/developers/events/gateway) integration separate from the local backend. Follow [Discord's account automation rules](https://support.discord.com/hc/en-us/articles/115002192352-Automated-User-Accounts-Self-Bots).
- [ ] Implement supported Discord flows with revocable authorization, OS credential storage, rate-limit handling, heartbeat and session resume. Test revoked access and keep secrets out of logs. Keep bot credentials on a service controlled by the operator.
- [ ] Package and test on Linux, Windows and macOS. Add notifications, attachments and search. Evaluate audio, video and screen sharing separately with permission and device-loss tests. Publish a feature matrix showing what works locally and what works with Discord.

## Linux kernel and standalone OS

The current `linux-kernel` target emits an x86-64 relocatable ELF object. A Linux module, a Linux kernel containing Luma code and an independently bootable OS each need their own build and test.

- [ ] Audit generated objects for stack limits, red-zone use, register conventions, relocations, alignment, unwinding and unexpected runtime calls. Diagnose unsupported operations at compile time. Test explicit allocator, logging and panic hooks.
- [ ] Build a small external Linux module with [Kbuild](https://docs.kernel.org/kbuild/modules.html). Call Luma from a thin C adapter, verify data layouts and callbacks, then load, exercise and unload the module repeatedly in a disposable QEMU guest.
- [ ] Compile a small Luma component into a pinned Linux kernel source tree. Boot the resulting kernel to userspace under QEMU and run the component's tests. Record the required C glue, compiler flags and kernel versions. Expand to a driver or subsystem after this works.
- [x] [Boot a standalone Luma kernel](examples/mini_os/README.md) from a BIOS image. Test serial output, VGA text cells and rendered pixels in QEMU. Document the boot stub, linker script and a first exercise.
- [x] Handle timer interrupts in Luma and [test a fixed page pool](examples/mini_os/src/pages.lm). Check the ticking clock and VGA spinner in QEMU.
- [ ] Read the physical memory map, add fault diagnostics and save a full task context. Test scheduling, userspace, files and a shell in stages.

## Compiler and platform support

The command names and flags in these tasks are proposals. Check [the CLI reference](docs/ai/parts/cli.md) for commands available today.

- [ ] Keep standalone Linux builds independent of libc. Add optional glibc and musl selection, static and dynamic linking, target toolchains and sysroots. Test clean glibc and musl environments and report missing or incompatible dependencies.
- [x] [Cross-build Healthcheck](examples/healthcheck/README.md#cross-build-the-command) into separate directories for six 64-bit Linux, Windows and macOS targets. Check executable headers separately from runtime tests.
- [ ] Generalize multi-target builds in the compiler and list target capabilities. Test Windows ARM64 execution. Bring Healthcheck to the six smaller backends, starting with `startsWith` and `fs.isFile`.
- [ ] Extend C and Rust interoperability to Linux ARM64, Windows DLLs and macOS dynamic libraries. Test structs, callbacks, calling conventions and ownership. Provide an optional tool for generating reviewable C header bindings.
- [ ] Test [threads and synchronization](std/sync/README.md) on x86-64 and ARM64 Windows and macOS hosts. Extend support to 32-bit targets. Add portable network polling and test cancellation, bounded queues and backpressure with epoll, kqueue and IOCP. Track the self-hosted compiler separately.
- [ ] Add debug symbols, source-level stepping, stack traces, package-aware diagnostics and reliable rename and navigation in the language server. Test across files, Unicode text and multiple open editor buffers.
- [ ] Prioritize language features demonstrated by real programs. Track deferred cleanup, trait bounds, fixed-array returns, nested arrays and character handling in the [language roadmap](docs/architecture/roadmap.md). Evaluate Android, iOS and WebAssembly after measuring current platform coverage.
- [ ] Try `luma targets list`, `luma build --all-targets` and `luma package` on the service and client. Support a project target list, explicit toolchain downloads and `--libc` selection independent of `--static`. Install the resulting packages on clean machines and verify that missing native dependencies produce useful errors.

## Packages and tools

Keep language semantics, low-level platform primitives and the build tools in this repository. Put reusable integrations in [luma-lang/library](https://github.com/luma-lang/library). Keep application-specific behavior in the applications.

- [x] Publish [WebSocket 0.1.0](https://github.com/luma-lang/library/tree/e142f500edae9f49f1f0f0dae68c16903830435d/network/websocket) with a loopback listener and a TLS client. Test certificate trust, fragmented messages, malformed input and text limits.
- [x] Publish [JSON 0.2.0](https://github.com/luma-lang/library/tree/e4ade825583187cc38477a3aa58921419c2c8893/data/json) with typed lookups, Unicode strings and caller-owned byte buffers.
- [ ] Extend the [local HTTP server](std/http/README.md#local-handlers) and publish HTTP client, streaming I/O and TLS packages. Add cancellation, connection deadlines, slow receiver limits and typed networking errors.
- [x] Extend [SQLite 0.2.0](https://github.com/luma-lang/library/tree/0d2638d980882664dd64733ca8ceaef738aecb2c/database/sqlite) with bound parameters, writes and transactions.
- [x] Read bounded [SQLite 0.3.0](https://github.com/luma-lang/library/tree/1b74b58c9c5bbb6df5ba9a41d64af38fa2ff0e65/database/sqlite) results with integer, text and NULL checks.
- [ ] Add PostgreSQL, migrations and an optional ORM after the drivers pass integration tests.
- [ ] Package GUI and accessibility bindings, a Discord API adapter and test helpers. Include a minimal working consumer, native requirements, tested platforms and a versioned release for each package.
- [ ] Extend the existing [catalog and lockfile workflow](docs/ai/parts/modules.md#git-dependencies) with native dependencies by target, integrity checks, explicit updates, registry publishing and script dependencies. Test fresh, locked and offline builds. Keep builds and editor requests free of implicit downloads.

## Performance and binary size

**Keep optimizing Luma until it beats the fastest verified C and Rust implementations on every benchmark and real application we test, with safety checks enabled.** Track each workload, platform and core count separately. Keep losses, ties and missing comparisons open. Follow the [rules for fair comparisons](bench/compare/README.md#rules-for-fair-comparisons) before claiming a win.

When a source change speeds up a Luma program, apply the same technique to C and Rust and tune each implementation. Retain faster alternatives in every language. For compiler changes, measure the same Luma source before and after the change.

- [ ] Compare checked Luma against GCC and Clang at `-O3` and Rust at `-C opt-level=3`. Also test native CPU tuning, link-time optimization and profile-guided optimization where supported. Save the fastest correct builds for each workload and repeat on fresh inputs.
- [ ] Port [Luma's adaptive radix sort](std/core/sort.lm) to [C](bench/compare/sort/radix.c) and [Rust](bench/compare/sort/radix.rs). Match the sampling, combined histograms and fallback for outliers. Retain the 8-bit and 11-bit variants and test varied key ranges and input sizes.
- [ ] Track end-to-end performance alongside microbenchmarks. Start with log processing, file I/O and an HTTP service that parses requests and reads application data. Publish all results and a reproducible case for each gap. Profile the bottleneck, improve Luma and rerun all three languages.
- [x] [Compare static GETs with Elysia on Bun](bench/compare/http/elysia/). Test eight clients without pipelining, change the Host header, alternate routes and vary field lengths. Record single-worker and multiworker results separately.
- [x] [Reduce repeated header scans](https://github.com/luma-lang/luma/pull/20) in the epoll example. The `fields` workload varies header lengths on each request. [Tests](tests/net/epoll_http.py) cover malformed and fragmented requests on Linux x86-64 and ARM64.
- [ ] Extend the [benchmark runner](bench/compare/run_all.py) so one command compares Luma, C and Rust on nested loops, math, ASCII comparisons in either order, 11-bit radix sort and HTTP with one and eight clients. Verify outputs before timing. Report single-core and multicore runs separately.
- [ ] Measure TCP write coalescing, keep-alive, request parsing and TLS separately. Track throughput, CPU, p50 and p99 latency, peak and steady-state memory, startup, compile time and stripped binary size. Include hardware, tools, flags and run counts.
- [ ] Evaluate inlining, SIMD, loop optimization, fewer system calls and profile-guided optimization against checked baselines. Measure dead-code elimination, shared constants and separate debug information before adding speed and size profiles. Keep safety checks and test observable behavior in every mode.

### Single-core compiler work

Keep safety checks enabled. Build the same source with the old and new compilers, then compare generated instructions, median runtime and executable size.

- [ ] Run the same algorithms in Luma, C and Rust in CI. Test per-pixel and scanline rendering separately and compare framebuffers byte for byte. Verify the final generator value and prime count. Fail on incorrect output. Record timings, compiler versions, flags and overflow settings for each build.
- [ ] Track integer ranges through branches and loops. Remove an overflow check only when every possible input is safe. Test values at both limits and paths where only an intermediate result overflows.
- [ ] Optimize scalar loops that repeatedly update a linear congruential generator (LCG). Combine steps when only the final value is used and no intermediate trap can be lost. Test runtime loop counts, including zero and counts that leave a partial group.
- [ ] Improve integer division and remainder in loops such as trial division for primes. Reuse a division when both results are needed. Test signed and unsigned inputs, negative remainders, zero divisors and the minimum signed value divided by `-1`.
- [ ] Improve register allocation in hot loops. Inspect the scanline renderer for avoidable moves, spills and reloads. Test register pressure and values that must survive a function call.

## Learning Luma

- [ ] Write a tested path from [a first script](examples/scripts/hello.lm) to a project with modules, tests, error handling, collections, memory lifetimes and an installed package. Give each lesson a small exercise, expected output and a solution.
- [ ] Add guided changes to the Linux service, desktop client and kernel example. Include a failing test, a debugging walkthrough and a working checkpoint. Explain differences for programmers coming from C, Rust, Python and C#.
- [ ] Publish searchable API and package references, platform requirements and troubleshooting steps. Run the examples in CI with the documented compiler. Ask a new contributor to build a project, fix a bug and submit a tested change using only the guide.
