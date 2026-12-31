# Luma

Luma is a systems programming language with TypeScript-style syntax. It compiles to native code for Linux, macOS and Windows. You can also use it to build firmware and BIOS boot sectors.

Luma uses the 2026 edition. See the [0.10.11 release](https://github.com/luma-lang/luma/releases/tag/v0.10.11) for downloads and the [roadmap](docs/architecture/roadmap.md) for planned changes.

The [website](https://luma.mindhas403.dev) has its own [source repository](https://github.com/luma-lang/website). The [language reference](docs/ai/) lives here.

## Usage

From the repository root, build the compiler and run a file.

```sh
make
./build/luma examples/scripts/hello.lm
```

On Linux x86_64, install Make and GNU binutils. On macOS, use the Xcode Command Line Tools. On Windows x64, run Make in the MSYS2 UCRT64 shell. The [getting started guide](docs/human/guide/getting-started.md) covers setup and project creation.

### Run a script

The full compiler passes arguments after the file name to the program.
From a checkout, try this local server and send it a request from another terminal.

```sh
./build/luma examples/scripts/http_server.lm 8080 --once
```

```sh
curl http://127.0.0.1:8080/health
# {"ok":true}
```

The [server](examples/scripts/http_server.lm) listens on loopback and handles one client at a time.
Omit `--once` to keep it running. Each client has five seconds to send the headers.
Use `--timeout-ms 1500` to shorten that deadline. With `--stop-file stop.txt`,
creating `stop.txt` lets the server finish the current client and exit.
See the [socket API](docs/ai/parts/modules.md) for details.

### Write your own HTTP handler

In a Luma project, run `luma install http`. Put this handler in `src/main.lm`
and start it with `luma run`. Try `curl http://127.0.0.1:8080/health`.

```ts
import { serve, json, notFound } from "http";
import * as os from "os";

os.exit(serve(8080, (req) => {
    if (req.path == "/health") { return json("{\"ok\":true}"); }
    return notFound();
}));
```

The [HTTP package](https://github.com/luma-lang/library/tree/main/network/http)
serves one local client at a time. The handler receives the method, path,
query string and body. See the [POST example](std/http/README.md#local-handlers)
to echo text.

### Serve concurrent requests on Linux

On Linux x86_64 and ARM64, the [concurrent example](examples/http_epoll/)
uses `epoll` to serve other clients while one is still sending its headers.
Run `./build/luma examples/http_epoll/main.lm 8080` and try the same request.
Add [`--pipeline`](examples/http_epoll/#pipeline-static-requests) to send
several GETs on one connection before reading the static JSON replies.

With a compiler built from `main`, run `./build/luma examples/http_fast/main.lm 8080`
on Linux to try [the worker example](examples/http_fast/main.lm). It serves
`/`, `/json` and `/id/42` on loopback. A second argument sets the worker count.
With more than one worker, the server calls `os.fork()` after opening the listener.

For standalone TCP services on Linux x86_64, try `--tcp-spin auto`
on a dedicated core. During bursts it tries up to 48 nonblocking reads
before falling back to the normal read. If all 48 attempts find no data,
Luma skips extra probes for 256 µs from the start of the burst. Polling
can reduce latency at the cost of CPU time. The default stays at zero probes. See the [HTTP measurements](bench/compare/http/README.md#automatic-polling).

To count status codes without printing IP addresses or requests, run
`./build/luma examples/scripts/access_log.lm < access.log` with a Common or Combined Log Format file.

[Logwatch](examples/logwatch/) reads Nginx status codes and request times from standard input.
It reports how many requests exceeded your error or latency budget and exits with a status a scheduler can check.

The [health checker](examples/healthcheck/) is a complete project. It checks readiness files, worker counters and file sizes. Validate its sample configuration with
`./build/luma run examples/healthcheck/src/main.lm -- --check --json examples/healthcheck/sample.conf`.
Use `--` to pass an option that Luma also recognizes, such as `--release`.

### Stream a large file

For large binary files on Linux x86_64, use [streaming I/O](std/io/).
Persistent file handles and buffered readers/writers reuse caller-provided
storage. This example copies a file with a 16 KiB buffer:

```sh
./build/luma examples/scripts/stream_copy.lm input.bin output.bin
```

## Reading Luma code

This example sorts an array in place. The function takes a mutable slice, so the caller sees the changes. The loop starts at index 1 because the first element is already sorted.

```ts
function insertionSort(xs: i64[]) {
    for (const i of 1..xs.len()) {
        const key = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > key) {
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = key;
    }
}

function main() {
    let data = [5, 3, 8, 1, 9, 2];
    insertionSort(data);
    for (const v of data) { println(v); }
}
```

Use `const` for a binding that stays fixed and `let` for one you change. Here, `key` keeps its value while `j` moves left. The range `1..xs.len()` excludes the upper bound.

By default, integer overflow, division by zero and out-of-bounds access stop the program and report the source location. Raw memory access requires an `unsafe` block. See the [memory safety guide](docs/human/guide/memory-safety.md) for examples.

## Working with a project

```sh
./build/luma new hello_app
cd hello_app
../build/luma check
../build/luma run
../build/luma test
```

`luma check` checks the project without writing an executable. Use `luma fmt` to format the source and `luma build --release` to build a release binary.

In this checkout, new desktop projects use `target = "native"`. Run `luma targets native`
to see the default on this computer. To cross-compile, use an explicit
target such as `luma build --target windows-x86_64`. `--target native`
overrides a target in the source or manifest for one build. These options
require a compiler built from this checkout; the 0.10.11 release predates them.

### Start a local HTTP project

With the full compiler built from `main` and Git on your path, run

```sh
luma new api --template http
cd api
luma install
luma run
```

Open <http://127.0.0.1:8080/> or try `curl --data 'hello' http://127.0.0.1:8080/echo`.
Edit the handler in `src/main.lm` to add a route. The server handles one local
client at a time. The [getting started guide](docs/human/guide/getting-started.md#start-a-local-http-server)
also covers starting with Luma 0.10.11.

### Use a local library

The full compiler can install a library from a local directory. Changes to that library are picked up the next time you build.

With `luma` on your `PATH`, start in an empty directory.

```sh
luma new geometry --template lib
luma new viewer
cd viewer
luma install --path ../geometry
```

Replace `viewer/src/main.lm` with the following code and run `luma run` from `viewer`. The library template exports `lumaAdd`, so the program prints `42`.

```ts
import { lumaAdd } from "geometry";
println(lumaAdd(20, 22));
```

The installer adds `geometry = { path = "../geometry" }` under `[dependencies]` in `viewer/luma.toml`. Edit the library and run the app again to see the change. Keep the two directories in the same relative locations when sharing the project.

### Install a package

Run `luma install sqlite` in the directory containing your application's `luma.toml`. The full compiler uses Git to look up the default release in the [library catalog](https://github.com/luma-lang/library/tree/main/catalog). To choose a particular version and check the resulting cache, run these commands.

```sh
luma install sqlite@0.3.0
luma install --locked --offline
```

You can also install directly from a repository with `luma install --git URL --tag TAG`. Replace `--tag TAG` with `--branch BRANCH` or `--rev COMMIT` to choose a branch or a full commit. Add `--subdir DIR` if the library lives in a subdirectory.

Luma saves the exact commit. Repeat the install command to update it. Commit `luma.toml` and `luma.lock`. On another machine, run `luma install --locked` to fetch the same commits. Keep the project cache (`.luma/`) out of Git. Builds and editor tools use files already on disk.

The SQLite example requires Linux x86-64 and a system SQLite library. Follow the [native linking instructions](https://github.com/luma-lang/library/tree/1b74b58c9c5bbb6df5ba9a41d64af38fa2ff0e65/database/sqlite#installation) before running it. See [package installation](docs/ai/parts/modules.md#git-dependencies) and the [library guide](https://luma.mindhas403.dev/learn/libraries/) for details.

## Projects to try

- [Monitor a worker](examples/healthcheck/README.md) and see how a stalled counter changes a JSON report.
- [Build a local chat window](examples/chat/README.md) with GTK 3 on Linux x86-64. Switch channels, type a message and test the send callback. [Connect two windows](examples/chat/live/) through a local WebSocket server and [save messages across restarts](examples/chat/live/#save-messages-across-restarts) with SQLite.
- [Boot a standalone kernel](examples/mini_os/README.md) in a QEMU window and follow the page allocator and timer interrupt handler.

## Current status (v0.10.12 in development)

[Try the built-in JSON, regex and collection methods](docs/human/learn/builtins.md)
to read a worker event, find job IDs or summarize request times.
On x86-64 and ARM64, `Vec<i64>.sum()` and `Vec<u64>.sum()` check overflow
in input order, including in release builds. On Linux x86-64, large sums
can use AVX2 when the CPU and operating system support it. The
[vector sum benchmark](bench/compare/sum/) compares the same inputs with
checked C and Rust programs.

The full compiler supports functions, first-class closures `(T) => R` (including generic closure signatures `(T) => U` like `compose<A, B, C>`), arrow lambdas, pipe `|>`, chainable collection/optional combinators (`.map`, `.filter`, `.reduce`/`.fold`, `.forEach`, `.any`, `.all`, `.find`, `T?.map`, `T?.unwrapOr`), `Vec<Struct>`/`Vec<Enum>`/`Vec<Fn>`, `Struct?`/`Enum?`/`((T) => R)?` optionals, structs (with inline & `impl` methods), compile-time monomorphized generics, template strings (`` `...${expr}...` ``), enums, fixed arrays, slices, dynamic collections, OS threads/atomics/mutexes/channels (`"sync"` on Linux x86_64 & ARM64), non-blocking `epoll` networking (`"net"` on Linux x86_64 & ARM64), and a built-in zero-dependency Language Server (`luma lsp`). Use `T?` for an optional value and `Result<T, E>` for an operation that can fail. The [language reference](docs/ai/parts/syntax.md) lists the syntax and built-in types.

<details>
<summary>Language features, tools and compilation targets</summary>

| Area | What exists |
| :--- | :--- |
| Comments | `// line`, `/* block */` (not nestable) |
| Types | `i8` `i16` `i32` `i64` `u8` `u16` `u32` `u64` (plus `isize`/`usize`), `f32` `f64` (IEEE-754 SSE2 / ARM64 FP / RV64FD), `bool`, immutable UTF-8 `str` (template strings `` `hello ${name}` ``, `.len()`, `==`/`!=`, `+`, bounds-checked `s[i]: u8`, `.slice(a, b)`, `.split(delim): Vec<str>`, `.trim()`, `.replace(from, to)`, `.toUpper()`, `.toLower()`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf(): i64?`), owned heap-backed `Vec<T>`, `Map<K, V>`, `Set<T>`, & `StringBuilder` with automatic cleanup at scope exit (`mmap`/`munmap`/`mremap` on Linux/macOS, `VirtualAlloc`/`VirtualFree` on Windows), `struct` (`@packed` & C-ABI layout, `T.SIZE`, nested aggregates, inline & `impl` methods with `self`/`mut self`, static methods, custom `toString()`, `mut p: Struct` parameters), monomorphized generic structs (`Pair<A, B>`) & generic functions (`maxOf<T>` with explicit or inferred type args), `enum` (unit + data-carrying tagged unions), optionals `T?` + `null` with TypeScript-style control-flow narrowing, built-in `Result<T, E>` (`ok`/`err`), fixed arrays `T[N]`, slice parameters `readonly T[]` / `T[]`. Type inference with `const`/`let`, `T.MIN` / `T.MAX`, `T.parse(s): Result<T, str>`, `.toString()` / `toString(x)`, `as` casts, lossless implicit integer widening. |
| Operators | `+ - * / %` (float `+ - * /`, string `+`), wrapping `+% -% *%`, saturating `+\| -\| *\|`, bitwise `& \| ^ ~ << >>`, comparisons (NaN-safe float, string `==`/`!=`, unit-enum `==`/`!=`, optional `== null` / `!= null`), `&& \|\|` (short-circuit), `!`, nullish coalescing `??` (short-circuit & chainable), postfix `?` propagation, pipe `\|>` (`x \|> f \|> add(10)`), arrow lambda `=>`, all compound assignments (`+= ... >>=`), `++ --` |
| Arrays & Collections | Fixed arrays (`[1, 2, 3]`, `[0; 100]`), owned dynamic `Vec<T>` (supports scalars, `str`, `Struct`, `Enum`, closures `(T) => R`, `T?`, and `Result<T, E>`: `Vec<T>.new()`, `.push()`, `.pop(): T?`, `.len()`, `.cap()`, `.isEmpty()`, `.clear()`, bounds-checked `v[i]`/`v[i] = x`/`v[i].field = x`, `for (const x of v)`, slice coercion to `readonly T[]`/`T[]`, return-by-move, `mut v: Vec<T>`), chainable functional combinators (`.map`, `.filter`, `.reduce`/`.fold`, `.forEach`, `.any`, `.all`, `.find` on `Vec<T>`/slices/arrays; `.map` and `.unwrapOr` on `T?`), owned hash `Map<K, V>` (`new`, `set`, `get(): V?`, `has`, `remove`, `len`, `isEmpty`, `clear`, `mut m`), owned hash `Set<T>` (`new`, `add`, `has`, `remove`, `len`, `isEmpty`, `clear`, `mut s`), owned `StringBuilder` (`.append()`, `.appendByte()`, `.appendInt()`, `.toString()`), automatic cleanup at scope exit |
| Structs & Enums | `struct Name { field: Type, ... }`, `@packed struct`, out-of-order struct literals, chained `.field` reads & compound mutations, mutable struct parameters (`function f(mut p: Point)` — enforced mutable at call site), unit & tagged-union `enum Name { A, B(T0, T1) }`, value copy semantics, aggregate parameters & `sret` return values |
| Optionals & Results | explicit `T?` + `null` for scalars, structs (`Point?`), enums (`Shape?`), and closures (`((i64) => i64)?`) with no implicit null, narrowing in `if`/`else`/`while`/`&&`/`\|\|` and early-exit guards (`return`/`break`/`continue`/`panic`), short-circuit `??`, built-in `Result<T, E>` with `ok(v)` / `err(e)`, exhaustive `switch` (`case ok(v):` / `case err(e):`), postfix `?` propagation, zero-cost `try { ... } catch (e) { ... }` (no exceptions/unwinding), `assert(cond [, msg])`, `panic("msg")` |
| Functions | `function` (`fn` alias accepted), first-class function/closure types `(T1, T2) => R` (incl. generic closure parameters/returns `(T) => U`), arrow lambdas `(x) => x * 2` / block bodies with contextual type inference, safe immutable by-value capturing closures (heap env, zero dangling stack refs, rejects mutating captures with `E0201` and capturing owned collections/slices with `E0401`, loop-scoped reclamation for non-escaping closures), currying `f(a)(b)`, typed params (6 argument registers, a slice uses 2, `mut` params by mutable ref) and scalar/struct/enum/optional/Result/closure/`Vec`/`Map`/`Set`/`StringBuilder` return types, recursion, `unsafe function`, `@test` unit tests, implicit `main` for top-level scripts |
| Modules | one module per file, `export function`, `import { a, b as c } from "./file.lm";`, namespace `import * as ns from ...;`, built-in `"math"` (`sqrt`, `abs` on `f32` and `f64`), `"fs"` (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `writeExec`, `exists`, `remove`, `readLine`, `mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`), `"os"` (`argc`, `arg`, `argStr`, `env`, `nowMs`, `exit`, `pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`), `"net"` (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv`, plus Linux x86_64 & ARM64 non-blocking `setNonBlocking`, `epollCreate`, `epollAdd`, `epollMod`, `epollDel`, `epollWait`), `"sync"` (Linux x86_64 & ARM64 zero-libc OS threads `spawn`/`join`, `atomicNew`/`Load`/`Store`/`Add`/`Cas`/`Free`, futex `mutexNew`/`Lock`/`Unlock`/`Free`, bounded MPMC `chanNew`/`Send`/`Recv`/`Close`/`Free`), and freestanding `"uefi"` (console, key input, GOP framebuffer, file/volume I/O, memory map, ACPI/SMBIOS, ExitBootServices, timers, power/reset) |
| Control flow | `if / else if / else`, `switch` (scalars, bools, exhaustive enum & `Result` payload destructuring with `E0404`), `try { ... } catch (e) { ... }`, `while`, C-style `for`, `for (const i of a..b)` and `a..=b`, `for (const v of xs)` (arrays, slices, `Vec<T>`), `break`, `continue`, `return` |
| Safety | `const` (immutable) and `let` (mutable), `readonly T[]` slices, `mut` param enforcement (`E0201`), `unsafe { }` / `unsafe const` / `unsafe let` / `unsafe function` gates; runtime checks for overflow (ON by default, opt-out via `--no-overflow-checks`), division by zero, shift range and array/`Vec`/string bounds; deterministic auto-drop for owned collection buffers |
| Builtins | `print`, `println` (ints, floats, bool, str), `toString(x)`, `strEq(a, b)`, `.len()`, `ok(v)`, `err(e)`, `assert(cond [, msg])`, `panic("msg")`, `memRead`/`memWrite` (8/16/32/64, `unsafe`), x86 `inb`/`outb` (`unsafe`), inline `asm("...")` (`unsafe`, x86_64/kernel/ARM64/RISC-V/Cortex-M), `addrOf(x)` & `fnPtr(f)` (`unsafe`) |
| Errors | compile-time diagnostics `E0001`–`E0502` (including `E0404` non-exhaustive enum/`Result` `switch`); runtime errors, `assert`, and `panic("msg")` print to stderr and exit with 101 |
| Targets | Linux `x86_64`, `linux-arm64`, `riscv64` (RV64IMFD) ELF64 & 32-bit `linux-x86` (i386), `linux-arm32` (ARMv7-A EABI5), `riscv32` (RV32IM) ELF32, signed macOS `macos-arm64` & `macos-x86_64` Mach-O, Windows `windows-x86_64` & `windows-arm64` (`0xAA64`) PE32+ & 32-bit `windows-x86` & `windows-arm32` (ARMNT `0x01C4` Thumb-2) PE32 (`.exe` with `kernel32.dll` + optional `ws2_32.dll` IAT), native shared libraries (`--lib` -> `.so`), x86-64 ELF64 `.o` (`--obj` / `--target linux-kernel`), [freestanding GNU C for Kbuild](tools/kernel/) (`--target linux-kernel-c`), `x86_64` & `AArch64` UEFI PE32+ (`.efi`, `uefi` / `uefi-arm64`), ARM Cortex-M Thumb-2 UF2 firmware (`arm-cortex-m` / `pico`), 16-bit real-mode 512-byte MBR |
| Native Hosts | The full compiler runs on Linux x86_64, Windows x64 and macOS x86_64. Apple Silicon uses Rosetta for the compiler and defaults to native ARM64 output. The 12 self-hosted binaries implement a smaller language subset. |
| FFI & GUI | [Windows x64 DLL imports](docs/human/guide/ffi.md#calling-windows-apis) with `extern "kernel32.dll" function` and the Microsoft x64 ABI. Linux x86_64 supports `extern "C"` and `export "C"` (System V AMD64), `.so` libraries via `--lib`, `.o` relocations, CLI linking (`-lSDL2 -lm --link helper.o`) and `[dependencies.native]` in `luma.toml`. Foreign calls require `unsafe`. |
| Optimizer | x86_64 runtime CPUID-dispatched AVX2 (with portable SSE2 fallback) for `Vec<i32>` sums, `toLower`/`toUpper`, and `strlen`; ARM64 NEON for `strlen`, `toLower`/`toUpper`, `Vec<i32>` sums, plus Linux ARM64 `mremap`/Vec recycling cache and 4 KiB buffered `readLine()`; automatic loop-scoped string arena reclamation for non-escaping loops; x86_64 scalar floating-point expression trees and direct construction of fresh structs, register allocation, constant folding/propagation, strength reduction, constant div/mod via multiply, tail-recursion & do-while fusion, Linux x86_64 work-stealing pool for pure `for .. of` reductions, binary recursion, divide-and-conquer slice recursion, and multi-worker `net.tcpAccept` loops |
| Tooling | Create projects with `luma new`, install dependencies with `luma install` and run tests with `luma test`. Use `luma fmt` and `luma lsp` in your editor. The [VS Code extension](https://github.com/luma-lang/luma-vscode) v0.8.1 adds starter templates, icons and completions for namespace aliases. |

</details>

**Upgrading from 0.10.0** — If you use format on save, update the compiler
your editor runs and restart `luma lsp`. In 0.10.0, formatting could replace
a file with text from another open file. Since 0.10.1, Luma keeps each buffer
separate and fixes hover and diagnostic positions after Unicode text.

### Changes in 0.10.12

- [Build a Linux kernel component](tools/kernel/) with your kernel’s compiler. [Boot it in QEMU](examples/linux_component/) to check a callback and array writes on 32-bit and 64-bit Linux.
- [Build and package for up to 12 targets](docs/ai/parts/cli.md) from Linux x86-64. Choose glibc or musl for native Linux projects.
- [Compare checked loops](bench/compare/) and [signed integer sorting](bench/compare/sort/#fixed-array-indexing) against tuned C and Rust builds. See the [change notes](docs/releases/v0.10.12.md) for arithmetic fixes and limits.
- Try [checked arrays and slices](tools/kernel/arrays.lm) in a portable kernel component or [debug a standalone kernel](examples/mini_os/).

### Changes in 0.10.11

- Rebuild Linux x86-64 applications that link native libraries. Imported Luma functions such as `close` can no longer replace libc functions by accident. See the [migration notes](docs/releases/v0.10.11.md) for exporting a native API.
- Serve a [health report](examples/healthcheck/README.md#serve-a-health-report) over loopback HTTP, save samples in [SQLite](examples/healthcheck/history/) or follow the [QEMU kernel](examples/mini_os/) as it allocates pages and handles timer interrupts.

### Changes in 0.10.10

- Rebuild programs that create temporary strings inside nested loops. The [release notes](docs/releases/v0.10.10.md) show the memory measurements and supported targets.
- [Watch a worker on Linux](examples/healthcheck/README.md#watch-a-worker-on-linux) with config reloads, a [local HTTP endpoint](examples/healthcheck/README.md#serve-a-health-report) and optional [SQLite history](examples/healthcheck/history/).

### Changes in 0.10.9

- Install a library by name, exact version, Git tag or branch. See the [release notes](docs/releases/v0.10.9.md) for examples.

### Changes in 0.10.8

- The full compiler can install Git packages by commit, restore dependencies from `luma.lock` and verify cached sources offline.
- The website builds in [luma-lang/website](https://github.com/luma-lang/website). Its checkout pins the language reference to a compiler commit.

### Changes in 0.10.7

- **Rebuild x86_64 programs that pass a vector to a slice parameter after another argument.** Earlier compilers could omit the length and pass later arguments in the wrong registers. This could cause a bounds error or a crash.
- The [Linux HTTP example](examples/http_epoll) reads once when it accepts a connection. If the full request is ready and the connection can close, the server replies immediately.
- On Linux x86_64, Luma can coalesce the last TCP write with the close even when an `if` chooses which reply to send.

### Changes in 0.10.6

These changes apply to Linux x86_64 programs built with the full compiler.

- When you only need the length, `net.recv(fd, limit).len()` can use a temporary stack buffer for limits up to 4,096 bytes. An embedded zero still ends the string. Use `net.recvBytes` to count binary data.
- With `--tcp-spin auto`, the server backs off for 256 µs after 48 empty probes. Blocking reads are still the default.
- When a server sends headers and a body separately and immediately closes the socket, Luma can let Linux send them together. The two calls remain separate.

### Changes in 0.10.5

- Read binary data into a reusable array, slice or pre-sized vector with `net.recvBytes(fd, buffer)`. It returns a byte count, including embedded zeros, or a negative number on error.
- On Linux, try the [concurrent health check server](examples/http_epoll/) to keep serving requests while another client pauses.
- Use `--tcp-spin auto` for short bursts of TCP traffic on a dedicated Linux x86_64 core. It can reduce latency at the cost of CPU time. The default stays off.

### Changes in 0.10.4

- Set a deadline for a socket read with `net.waitReadable(fd, timeoutMs)`. The [HTTP example](examples/scripts/http_server.lm) uses it to return 408 when a client takes too long to send its headers.
- [Logwatch](examples/logwatch/) counts failed and slow requests in a stream of Nginx timings. On Linux and macOS ARM64, eligible `while` loops now reuse temporary string storage.
- Windows x64 programs can open, list and rename files with Unicode paths.
- Windows readers can keep reading a file while a publisher replaces it. See [file sharing](docs/ai/parts/modules.md#windows-file-sharing) for the limits.
- After checking a `str?` for null, you can call `.len()` directly. The editor also completes built-in module aliases such as `sockets.` after `import * as sockets from "net";`.
- On x86_64, the compiler speeds up some remainders by constants. An expression such as `f() % 1` still calls `f()` and checks for overflow.

### Changes in 0.10.3

- On Apple Silicon, `fs.readLine()` handles the last line of a pipe or file even when it has no trailing newline.
- Direct scripts and `luma run` accept program arguments. Windows x64 programs read UTF-8 arguments, including empty strings and quoted paths.
- Nested types like `Vec<Result<i64, str>>` no longer need a space between the closing brackets.
- In the editor, typing `item.` suggests fields and methods for the type of `item`. Go to definition follows unsaved edits in an imported file. Closing the file restores the version on disk.
- The x86_64 compiler recognizes more ways to write [trial division and decimal parsing loops](bench/compare/processing/README.md#changing-one-expression). Each expression keeps its own overflow checks.
- The [Linux benchmark runner](bench/race/README.md) uses kernel timestamps for checksum writes. A delay in the Python reader no longer shortens the next measurement.

### Choosing a target

The full compiler runs on Linux x86_64, Windows x64 and Intel macOS. On Apple Silicon, it runs under Rosetta and emits ARM64 code by default. The Windows x64 compiler defaults to x64 under emulation, too. Use `--target windows-arm64` for ARM64 output. The [FFI guide](docs/human/guide/ffi.md) covers Windows DLLs and linking C and Rust libraries on Linux.

All 11 non-interactive examples passed on native Linux x86_64 and emulated Linux ARM64 with the full compiler. The desktop CI jobs also compile nine additional examples. Run `make test` on Windows x64 or macOS to check examples and compare debug, release, default and single-core behavior. The full Windows x64 compiler accepts Unicode input, import and output paths. Its Windows x64 programs also accept Unicode paths in `fs`, `os.cwd` and `os.chdir`.

[Healthcheck](examples/healthcheck/README.md#cross-build-the-command) runs on Linux RISC-V 64 under QEMU. Its watcher can reload checks, update a report and shut down on a deadline. The [cross-build script](examples/healthcheck/build_targets.py) builds seven 64-bit executables.

On Linux x86, ARM32 and RISC-V and Windows x86 and ARM32, you can build strings with `+` or `StringBuilder`, trim and slice text, write files and handle errors with `?`. See [file operations and size limits](docs/ai/parts/modules.md#files-on-32-bit-and-risc-v-targets).

The 32-bit backends use word-sized arithmetic and have limited library coverage. They report `E0501` for unsupported float expressions, values wider than one word and unavailable calls. The RISC-V 64 backend supports hardware floats and a subset of the standard library. The self-hosted compiler currently builds 5 of the 11 runnable examples. Use the full compiler for the complete frontend and optimizer.

On x86_64 and in eligible ARM64 `while` loops on Linux and macOS, the runtime reuses temporary string storage after each iteration when the compiler can prove that no string escapes the loop. Strings that escape a loop (into outer variables, `Vec<str>`, `Map`, or `return`) remain valid until exit; reuse a `StringBuilder` for long-lived incremental concatenation. [Storage and concurrency details](docs/architecture/memory-safety.md).

### Planned features

[Learn Luma](docs/human/learn/) walks through a script, a tested package and three debugging exercises.

The [development checklist](TODO.md) tracks the Linux service, desktop chat client, kernel work and learning guides. It also includes a first exercise you can run today.

- `char`, returning fixed arrays, nested fixed arrays
- Ownership/borrowing beyond slices, `mut` params, scoped string reclamation, and `Vec`/`Map`/`Set`/`StringBuilder` auto-drop (see [docs/architecture/memory-safety.md](docs/architecture/memory-safety.md))
- Trait bounds on generics, cross-OS Windows/macOS `"sync"` backend, public registry publishing
- Xtensa (ESP32) and PowerPC backends

## Performance

On Linux x86_64, the compiler can spread some reductions and recursive calls across cores. Use `--single-core` or `@singleCore` to run them on one core. The [benchmark guide](bench/compare/README.md) includes recent measurements and explains how to repeat them.

### HTTP health checks in 0.10.7

We compared the [epoll example](examples/http_epoll) from each release with its own compiler. Clients opened a new connection for every GET, checked the JSON response and waited for EOF. The table shows medians over 40 pairs on a Ryzen 9 5950X running Linux x86_64.

| Server cores / clients | 0.10.6 requests/s | 0.10.7 requests/s | 0.10.6 p99 | 0.10.7 p99 |
| --- | ---: | ---: | ---: | ---: |
| 1 / 8 | 39,920 | 72,541 | 377 µs | 270 µs |
| 1 / 128 | 39,745 | 69,886 | 11.49 ms | 9.59 ms |
| 4 / 32 | 105,166 | 129,840 | 549 µs | 581 µs |

Four workers used less CPU per request. Their p99 went up in this run and down in a repeat. See the [repeat measurements and commands](bench/compare/http/README.md#http-health-checks). The fixed-response language race uses a different server.

### TCP polling in 0.10.6

How much CPU time does a server spend waiting for the next message? We pinned a loopback echo server and its client to separate cores on a Ryzen 9 5950X running Linux x86_64. The client sent four bytes at a time and checked each reply. These are medians over 40 paired rounds with `--tcp-spin auto`.

| Client pause | 0.10.5 CPU per exchange | 0.10.6 CPU per exchange | 0.10.5 exchanges/s | 0.10.6 exchanges/s |
| --- | ---: | ---: | ---: | ---: |
| None | 9.43 µs | 9.43 µs | 89,685 | 89,494 |
| 10 µs | 19.49 µs | 18.63 µs | 47,132 | 46,677 |
| 25 µs | 21.97 µs | 8.43 µs | 25,657 | 25,639 |

The biggest saving came when the next request arrived too late for polling to help. Blocking reads still used less CPU. See [how to repeat the tests](bench/compare/http/README.md#time-between-requests) and the [two-write HTTP results](bench/compare/http/README.md#sending-headers-and-body-separately).

### HTTP in 0.10.5

We ran [two loopback tests](bench/compare/http/README.md#slow-headers) on a Ryzen 9 5950X running Linux x86_64. Each row shows the median of 40 rounds with a single server core. In each round, 99% of requests finished within the reported p99 for that round.

| Workload | Server | p99 |
| --- | --- | ---: |
| One keep-alive client | Blocking reads | 18.87 µs |
| One keep-alive client | `--tcp-spin auto` | 15.30 µs |
| 128 clients while another pauses for 100 ms | Serial script | 100.78 ms |
| 128 clients while another pauses for 100 ms | Linux event loop | 7.11 ms |

Automatic polling raised keep-alive throughput from 70,517 to 87,449 requests per second. Server CPU time per request rose from 5.61 to 9.49 µs. On fresh connections with 128 clients, polling results varied between runs. When every client sent a full header immediately, both examples had a p99 near 7 ms.

### Remainders by constants

On a Ryzen 9 5950X running Linux x86_64, we timed the [integer arithmetic loop](bench/race/kernels.py) on one pinned core with `--release --single-core` and the default safety checks. Each of 40 paired runs made 20 calls. The table shows the median time per call. The compiler uses the shorter sequence only when it can prove that the dividend stays within range.

| Workload | 0.10.3 | 0.10.4 |
| --- | ---: | ---: |
| 650,000 iterations with `% 1000003` | 1.974 ms | 1.835 ms |

### Equivalent expressions

The x86_64 compiler recognizes either order of an ASCII range
check in a byte loop. For example, `c >= 65 && c <= 90` and
`c <= 90 && c >= 65` can use the same vectorized hash loop. You can use
the order that reads best without turning off safety checks.

On a Ryzen 9 5950X running Linux, the table below shows the median time for 100 calls to the [text processing loop](bench/race/kernels.py). Each call reads 48 KiB and hashes it 16 times. Both compilers used `--release --single-core` on the same pinned core. Each row covers 40 timed runs per version after warmup. All four builds returned `1136465750`.

| ASCII check | 0.10.0 | 0.10.1 |
| --- | ---: | ---: |
| `c >= 65 && c <= 90` | 13.42 ms | 13.48 ms |
| `c <= 90 && c >= 65` | 125.85 ms | 13.44 ms |

The [loop comparison](bench/compare/processing/README.md#changing-one-expression)
uses two equivalent versions of each workload. These are median times per
call over 40 rounds on one pinned Linux x86_64 core with `--release --single-core`.
The original trial division and decimal loops took 0.616 ms and 0.271 ms
respectively with the new compiler.

| Alternate loop | 0.10.1 | 0.10.3 |
| --- | ---: | ---: |
| Trial division | 1.892 ms | 0.616 ms |
| Decimal scan | 0.747 ms | 0.272 ms |

### Earlier cross-language results

These medians come from one AMD Ryzen 9 5950X (16 cores, 32 threads) running Linux x86_64 (`v0.8.1`). The command was `python3 bench/compare/run_all.py -n 5 --http-reqs 5000`, using GCC 16.2, Rust 1.100.1, Go 1.27 and Python 3.14.11. Python uses fewer samples on the slow workloads.

| Workload | Luma checked | Luma overflow off | GCC -O3 | Rust -O3 | Go | Python 3 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Integer math, one core | **40.91 ms** | 40.07 ms | 48.65 ms | 53.13 ms | 76.17 ms | 2533.93 ms |
| Integer math, multi-core | **3.42 ms** | 3.61 ms | 6.30 ms | 7.26 ms | 9.23 ms | 316.45 ms |
| Sorting 40 × 10k integers, one core | **17.64 ms** | 17.94 ms | 18.04 ms | 17.42 ms | 20.11 ms | 555.33 ms |
| Systems algorithms, one core | **18.87 ms** | 19.27 ms | 28.20 ms | 28.37 ms | 34.90 ms | 2433.40 ms |
| HTTP, 8 connections, 1 worker (req/s) | **91,793** | — | 55,746 | 57,999 | 39,134 | 42,121 |
| HTTP, 8 connections, 8 workers (req/s) | **112,831** | — | 102,787 | 100,635 | — | — |

The checked Luma builds keep overflow and bounds checks enabled. The optimized C and Rust baselines use their default overflow behavior. Rust with overflow checking took 21.45 ms on the systems workload and 72.77 ms on single-core math; C with `MSG_MORE` coalescing took 94,823 req/s on 1-worker HTTP. Luma's parallel sort took **10.61 ms**. The HTTP rows use a fixed response over loopback with a fresh TCP connection for every request.

Additional `v0.9.0` comparisons on the same host (pinned CPU 2, 21 rounds, checked Luma with runtime CPUID AVX2 vs `-C target-cpu=native` Rust and `-O3 -march=native` GCC):
- **CLI CSV log summary** (60,000 B, startup + I/O + parse + output): Luma **0.325 ms**, C 0.563 ms, Rust 0.774 ms.
- **Vectors & JSON integers** ([processing](bench/compare/processing/README.md)): `append` i64 **0.884 ms** (GCC 0.966, Rust 0.977), `append32` i32 **0.510 ms** (Rust 0.577, GCC 0.594; holdout **0.064 ms** vs Rust 0.088 ms), signed `json` **0.394 ms** (Rust 0.522, GCC 0.683), holdout nonnegative `json` **0.056 ms** (Rust 0.107, GCC 0.149).
- **Warm file I/O** (32 KiB, [files](bench/compare/files/README.md)): Luma wins all 5/5 cases (`read-text` 4.68 vs 6.09 µs, `read-bytes` 3.71 vs 3.84 µs, `write-text` 4.81 vs 5.11/16.45 µs, `write-bytes` 4.88 vs 5.20/16.40 µs).
- **Persistent TCP/HTTP round trips** ([http](bench/compare/http/README.md)): Luma 72,489 rt/s (89,350 req/s with `--tcp-spin 128`) vs Rust 72,246 (88,871 spun).

See [benchmark methodology and tradeoffs](bench/compare/README.md).

## Building and testing the compiler

Run these commands from the repository root. The [bare-metal guide](docs/human/guide/baremetal-and-mbr.md) explains how to run the firmware examples.

```sh
make test             # Run the compiler tests
make bench            # Measure compile time and executable size
make mbr-demo         # Build a 512-byte BIOS boot sector
make uefi-demo        # Build the x86_64 UEFI example
make uefi-arm64-demo  # Build the ARM64 UEFI example
make selfhost         # Build just the bootstrap compiler for this host
make dist-compilers   # Build the self-hosted compilers in build/dist/
```

## Layout

- `compiler/` contains the optimizing compiler, written in x86_64 assembly. The [architecture overview](docs/architecture/overview.md) follows a file from source to machine code.
- `compiler_selfhost/` contains a smaller compiler written in Luma.
- `std/` contains the standard library, including [integer sorting](std/core/sort.lm).
- `docs/` contains the guides, website, reference material and design notes.
- `templates/` contains the project templates used by `luma new`.
- `examples/` contains scripts, projects and firmware examples.
- `tests/`, `bench/` and `tools/` contain tests, benchmarks and development tools.

The compiler reads its version from [VERSION](VERSION).
