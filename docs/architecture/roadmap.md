# Luma Roadmap

This roadmap tracks compiler and language changes. The [syntax reference](../ai/parts/syntax.md) describes what you can use today.

## Current development work

The [0.12.0 release notes](../releases/v0.12.0.md) show how to combine
trailing defaults, fixed-array returns and deferred cleanup. Compiler
parity and target-specific native dependencies remain open work.

The [0.11.0 release notes](../releases/v0.11.0.md) cover Linux ARM64
page sizes, compiler bootstrapping and runtime fixes. The
[January measurements](../../bench/compare/linux-2027-01-01/verified/)
track rebuild times separately from the performance of generated code.
The [assembly compiler follow-up](../../bench/compare/linux-2027-01-01/assembly/runtime/)
measures operator parsing, string allocation and networking on Linux x86-64.

### Self-hosted development

On Linux x86-64, an existing Luma compiler can build and test the next
version without assembling a new compiler. See the [bootstrap guide](../../compiler_selfhost/)
and [rebuild comparison](../../bench/compare/linux-2027-01-01/selfhost/).
The bootstrap tools build all 12 compiler images from a Luma-built
seed. The Linux x86-64 and ARM64 compilers pass all 101
output fixtures in debug and release, including single-precision rounding
and four-byte `f32` storage. The Linux tests compare runtime messages
and exercise worker cleanup after repeated requests. Apple Silicon CI
rebuilds the ARM64 and Intel macOS images, using Rosetta for Intel.

On Linux x86-64 the formatter runs in Luma. The language server still
requires the full compiler beside it. The assembly compiler remains the
release default while command coverage, diagnostics and platform support
differ. Windows ARM32 execution needs a host that can run ARM32 programs.

### Language and platform changes

Luma 0.12.0 keeps [Edition 2027](../ai/parts/cli.md#project-editions)
for new projects. The [compatibility test](../../tests/cli/editions.py)
builds an Edition 2026 project before and after the upgrade with both
compilers. The change leaves existing source and manifest files alone.

On Linux x86-64 and ARM64 the full compiler now [retries a busy
output](../../tests/cli/busy_output.py) when a previous process is
still exiting. The compiler checks the output path again after each wait.

The [0.10.12 changes](../releases/v0.10.12.md) cover checked integer loops and vector sums, multi-target builds and native linking. [Built-in JSON and regex examples](../human/learn/builtins.md) show how to use the new modules alongside installed packages. [Healthcheck](../../examples/healthcheck/) has a local HTTP endpoint, SQLite history, upgrade tests and a [load test](../../examples/healthcheck/tests/soak.py) for the service milestone.

The [desktop chat example](../../examples/chat/live/) uses WebSocket, JSON and SQLite packages. A saved room retries unconfirmed sends, pages through cached history and writes through a bounded worker queue. The [Discord feature map](../../examples/chat/discord.md) describes the separate requirements for a Discord integration.

Luma installs packages by name, exact version, Git tag or branch. The full compiler saves the resolved commit in the manifest and lockfile. [Package installation](../ai/parts/modules.md#git-dependencies) describes the current commands. Public registry publishing and version ranges remain future work.

- The full compiler supports `fnPtr` in portable components. [C and Rust callers](../../tools/bindings/#portable-components) check buffers, field offsets and callbacks on Linux x86-64, ARM64 and RISC-V 64. The macOS and Windows checks cover linking.
- The [HTTP package](../../std/http/README.md#local-handlers) supports GET, HEAD, POST and OPTIONS requests in version 0.2.0. Install it with `luma install http` and write the routes in a single handler.
- The x86-64 and ARM64 backends [test functions with more than 256 locals](../../tests/cli/large_frames.py). Later variables have stack slots and participate in cleanup when the function returns.
- The Linux x86-64 driver can [build and package](../ai/parts/cli.md) standalone projects for 12 Linux, Windows and macOS targets. Six require an explicit entry in `[build] targets`.
- The x86_64 backend can use a register directly to index a fixed `i64` array. [Sorting measurements](../../bench/compare/sort/#fixed-array-indexing) cover five seeds, including a case with no clear speedup. Shift assignments such as `x = x >> 64` retain the shift count check.
- Checked parallel sums replay uncertain cases in source order. Unsupported calls in the smaller backends now produce located diagnostics.
- Windows file readers allow replacement by rename. The [file tests](../../tests/cli/file_results.py) check both rename and write access on Windows x86 and x64.
- [Healthcheck](../../examples/healthcheck/) runs on Linux RISC-V 64 under QEMU. The five 32-bit targets now support full 64-bit `i64`/`u64` arithmetic, `os.nowMs()` timestamps, [file operations](../../tests/cli/file_results.py) and [text processing](../../tests/cli/portable_text.lm). They still need more collection operations to run the watcher.
- [Checked vector sums](../../bench/compare/sum/) use AVX2 or SSE2 on Linux x86-64. The benchmark includes short vectors, wide integers and inputs read at runtime.
- The x86_64 and ARM64 backends retain strings that escape a loop and cache one length per eligible invocation. The x86_64 backend also keeps arithmetic in XMM registers and constructs some structs directly at their destination.
- The Windows x64 compiler uses wide paths. The macOS build handles LLVM assembler label differences. CI checks native desktop runtime output and traps. The self-hosted compiler has separate coverage.
- The [Linux epoll example](../../examples/http_epoll/#pipeline-static-requests) can serve pipelined GETs for its two static routes. Watcher reports still read the file for each request.
- The [HTTP worker example](../../examples/http_fast/main.lm) shares a listener across processes. Tests cover `os.fork()` and pipelined responses on Linux x86_64 and ARM64.
- The [HTTP project template](../human/guide/getting-started.md#start-a-local-http-server) creates a loopback server with three routes and a pinned dependency.
- The comparison suite measures matched HTTP workers and a checked CSV summary. Track single-core performance and peak memory separately from parallel throughput.

### Remaining work

Linux x86_64 now has [persistent file streams and buffered byte I/O](../../std/io/).
Tests cover short reads, partial writes, flush retries and bounded-memory
file copies. Porting the stream primitives to other desktop targets and
publishing the source helpers as an installable package remain future work.

Use the [development checklist](../../TODO.md) for project tasks, dependencies and acceptance tests. It separates the Linux service, Discord client, Linux kernel integration and standalone OS work.

| Area | Next acceptance check |
| --- | --- |
| Memory and ownership | Extend temporary string reuse to more ARM64 loops. Check retained network values and track memory during sustained server runs. |
| Code generation | Compare inlining, loop-invariant code motion, SIMD, register allocation and profile-guided optimization against checked scalar baselines. Include sorting and floating-point workloads. |
| Hosts and interoperability | Bring the native ARM64 compiler to full example parity. Test Windows x64 ABI calls, DLLs, Unicode runtime paths and macOS dylibs. |
| Parallelism and networking | Match worker lifetimes across languages. Add portable pools, cancellation and backpressure. Exercise IOCP and kqueue with partial reads and disconnects. |
| Language and libraries | Specify ownership, generics, user methods, deferred cleanup and concurrency primitives. Test JSON, streaming I/O and HTTP parsing on malformed input. |
| Developer tools | Test debugger metadata, language-server diagnostics and reproducible dependency resolution on each desktop OS. |

## 1. What the code would look like

```ts
// --- Type inference: no need to write types ---
const name = "Luma";        // str (UTF-8)
const count = 42;           // i64 (default integer)
const ratio = 1.5;          // f64 (default float)
const ok = true;            // bool, prints "true"
let port: u16? = null;      // optional: null is only allowed on `?` types

// --- Explicit widths when you want them ---
const small: u8 = 200;
const delta: i32 = -5;
const pi: f32 = 3.14;

// --- Limits ---
println(i16.MAX);           // 32767
println(i32.MAX);           // 2147483647
println(i64.MIN);           // -9223372036854775808
println(u8.MAX);            // 255

// --- Overflow is never silent ---
const a: u8 = 250;
const b = a + 10;           // runtime error: integer overflow at file.lm:23:11
const c = a +% 10;          // 4   (explicit wrapping)
const d = a +| 10;          // 255 (explicit saturating)

// --- Conversions ---
const n = i32.parse("123")?;  // Result<i32, ParseError>
const s = n.toString();       // "123"
const w: i64 = n;             // widening: implicit, always safe
const t = i16.from(n)?;       // narrowing: checked, returns Result
const u = n as u8;            // explicit truncation: allowed, but visible

// --- Arrays with bounds checks ---
let xs = [5, 3, 8, 1];      // i64[4]
xs[2] = 9;
xs[10] = 1;                 // compile error (constant index), runtime error otherwise
for (const v of xs) { println(v); }
println(xs.len());

// --- Structs, enums with data, switch ---
struct Point { x: f64, y: f64 }

enum Shape {
    Circle(f64),
    Rect(f64, f64),
}

function area(s: Shape): f64 {
    switch (s) {
        case Circle(r): return 3.14159 * r * r;
        case Rect(w, h): return w * h;
    }
}

// --- Null safety with TypeScript-style narrowing ---
function describe(p: u16?) {
    if (p != null) {
        println(p + 1);     // p is u16 here
    }
    println(p + 1);         // compile error: p may be null
}

// --- Errors: Result + `?`, with try/catch as syntax ---
enum ParseError { Empty, BadDigit(i64) }

function parsePort(text: str): Result<u16, ParseError> {
    if (text.len() == 0) { return err(ParseError.Empty); }
    const n = u16.parse(text)?;   // `?` returns the error to the caller
    return ok(n);
}

function main() {
    try {
        const p = parsePort("8080")?; // inside try, `?` jumps to catch
        println(p);
    } catch (e) {
        switch (e) {
            case Empty: println("empty input");
            case BadDigit(i): println("bad digit at", i);
        }
    }
}
```

`try { } catch (e) { }` is only syntax on top of `Result`. There are no hidden exceptions, no stack unwinding and no runtime cost, so it still works for kernels and microcontrollers.

## 2. Status (v0.12.0)

| Area | Item | Today | Planned |
| :--- | :--- | :--- | :--- |
| **Types** | `i8`–`u64` with real widths | ✅ v0.2.0 | — |
| | `f32`, `f64` (SSE2 + ARM64 FP + RV64FD) | ✅ v0.3.0 / v0.5.0 | — |
| | `isize`, `usize` | ✅ v0.2.0 (aliases of `i64` / `u64`) | — |
| | `T.MIN` / `T.MAX` / `Struct.SIZE` | ✅ v0.2.0 / v0.3.0 | — |
| | Fixed arrays, slice parameters | ✅ v0.2.0 | — |
| | Fixed-array returns and deferred cleanup | Full compiler on hosted x86-64 and ARM64 | Other targets and self-hosted builds |
| | Binary and octal literals | Both compilers | — |
| | Trailing literal defaults | Direct calls in the full compiler | Self-hosted builds |
| | Owned `Vec<T>` (scalars, `str`, structs, enums, closures, `T?`, `Result`), `Map<K, V>`, `Set<T>`, & `StringBuilder` + heap allocator + auto-drop | ✅ v0.5.0 / v0.6.0 / v0.10.0 | — |
| | Structs (C-ABI + `@packed` + nested + `mut` params + inline/`impl` methods + `self`/`mut self` + custom `toString()`) | ✅ v0.3.0 / v0.4.0 / v0.9.0 | — |
| | Generics (monomorphized generic structs `Pair<A, B>` & generic functions `maxOf<T>` + generic closure signatures `(T) => U` like `compose<A, B, C>`) | ✅ v0.9.0 / v0.10.0 | trait bounds |
| | Functional programming: first-class `(T) => R` closures, arrow lambdas, safe by-value captures, currying, pipe `\|>`, collection & optional combinators (`.map`/`.filter`/`.reduce`/`.fold`/`.forEach`/`.any`/`.all`/`.find`/`T?.map`/`T?.unwrapOr`), `Vec<Fn>` & `((T)=>R)?` | ✅ v0.9.0 / v0.10.0 (x86_64 & ARM64) | — |
| | UTF-8 strings (`len`, `==`, `+`, template strings `` `...${expr}...` ``, `s[i]`, `slice`, `split`, `trim`, `replace`, `toUpper`/`toLower`, `startsWith`/`endsWith`/`contains`/`indexOf`, scoped loop reclamation) | ✅ v0.4.0–v0.9.0 | — |
| | Enums with data + exhaustive `switch` | ✅ v0.3.0 | — |
| | No implicit null (`T?` for scalars, structs `Point?`, enums `Shape?`, closures `((T)=>R)?` + narrowing + `??`) | ✅ v0.3.1 / v0.10.0 | — |
| | `Result<T, E>`, `?`, `try/catch`, `assert`, `panic("msg")` | ✅ v0.3.1 / v0.5.0 | — |
| | `const` immutable / `let` mutable | ✅ | — |
| **Safety** | Bounds checking (arrays, `Vec<T>`, & strings) | ✅ v0.2.0 / v0.5.0 | — |
| | Overflow trap + `+%` / `+\|` | ✅ v0.2.0, cheaper checks in v0.2.1 | — |
| | `unsafe` boundary | ✅ (`unsafe {}`, `unsafe const`/`let`, `unsafe function`, `asm`, `addrOf`, `fnPtr`, x86 `inb`/`outb`) | — |
| | C / Rust FFI & native linking | ✅ v0.4.0–v0.6.0 (`xmm0..7`, `export "C"`, `luma build --lib` `.so`, `addrOf`, `fnPtr`, `-l`/`-L`/`--link`, `[dependencies.native]`) | Windows `.dll` in v0.7 |
| **Std lib** | Heap allocator, `Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder` | ✅ v0.5.0 / v0.6.0 (Linux/macOS/Windows) | — |
| | Built-in `"fs"` module (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `writeExec`, `exists`, `remove`, `readLine`, `mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`) | ✅ v0.4.0–v0.8 (Linux/macOS/Windows) | — |
| | Parse / format (`T.parse(s)`, `.toString()`, `toString(x)`, template strings `` `...${expr}...` ``) | ✅ v0.4.0 / v0.9.0 | — |
| | Built-in `"os"` (`argc`, `arg`, `argStr`, `env`, `nowMs`, `exit`, `pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`) & `"net"` modules (incl. Windows WinSock2 `ws2_32.dll` and Linux x86_64 & ARM64 non-blocking `epoll`) | ✅ v0.4.0–v0.10.0 (Linux/macOS/Windows) | — |
| | HTTP health checks | v0.10.7 registers incomplete and persistent connections with epoll and coalesces eligible replies across a branch on Linux x86_64 | Measure four-worker p99 under sustained load and mixed request sizes |
| | Socket read lengths and split writes | v0.10.6 uses temporary stack buffers for short receive lengths and coalesces eligible TCP writes before close | Measure workloads with more than one active connection per worker |
| | TCP receive polling | On Linux x86_64, `--tcp-spin auto` skips extra probes for 256 µs when a burst finds no data | Compare CPU use on shared hosts |
| | Socket buffers and HTTP concurrency | v0.10.5 added `net.recvBytes`, a Linux event loop example and optional adaptive polling for Linux x86_64 | Portable event loops |
| | Socket readiness and Unicode file paths | v0.10.4 added `net.waitReadable` on the full desktop targets and Unicode paths in the Windows x64 runtime | Portable event loops |
| | Hardware square root and absolute value | `math.sqrt`, `math.abs` on x86_64, ARM64 and RISC-V 64 | Extend the math library |
| | Threads, channels, atomics, mutexes | ✅ v0.9.0 / v0.10.0 / v0.10.11 (`"sync"` module: `spawn`/`join`, `Atomic`, `Mutex`, bounded MPMC `Channel` on Linux x86_64 & ARM64 (`clone`/`futex`), macOS ARM64 (Mach `thread_create_running`/`__ulock`) & x86_64 (`pthread`/`__ulock`), Windows x86_64 & ARM64 (`CreateThread`/`CreateEventA`) + automatic parallel loops on Linux x86_64) | 32-bit targets |
| **Tooling** | Modules / imports | ✅ v0.2.3: `export function`, `import { f as g } from "./file.lm";`, `"fs"`/`"os"`/`"net"`/`"sync"` | — |
| | Build system + VS Code extension | ✅ `luma new/install/build/run/check/test/fmt/lsp`, `luma file.lm ARGS`, `luma run -- ARGS` + [`luma-vscode`](https://github.com/luma-lang/luma-vscode) v0.8.0 | public registry publishing |
| | Formatter (`luma fmt`) | ✅ v0.5.0 (`--check`, `--stdout`, `--stdin`, Format on Save in VS Code) | — |
| | Test runner (`luma test`) | ✅ v0.5.0 (`@test` / `test_*`, isolated per-test execution, `assert()`) | — |
| | Built-in LSP (`luma lsp`) | ✅ v0.10.0 added diagnostics, hover, cross-file definitions, symbols, completion and formatting. Since v0.10.1, open files have separate buffers and positions use UTF-16. | semantic tokens / rename |
| | Readable errors | ✅ compile time and runtime (file:line:col; function name with `--release`) | — |
| **Performance** | Single-core speed vs `gcc -O3` / Rust `-O3` | [Measured results by workload](../../README.md#performance). Since v0.10.1, x86_64 byte loops recognize either order of ASCII bounds. | — |
| **Targets** | Linux x86_64/ARM64/RISC-V 64 ELF64 & 32-bit x86/ARM32/RISC-V 32 ELF32, signed macOS ARM64/x86_64 Mach-O, Windows x86_64 & ARM64 (`0xAA64`) PE32+ & 32-bit x86 & ARM32 (`0x01C4` Thumb-2) PE32 (`.exe`), ARM Cortex-M Thumb-2 UF2 (`arm-cortex-m`/`pico`), UEFI x86_64 & AArch64 PE32+ (`.efi` + `"uefi"` runtime), 16-bit MBR, `linux-kernel` `.o`, `.so` (`--lib`) | ✅ | — |
| **Compiler hosts** | The full compiler runs on Linux x86_64, macOS and Windows x64. `make dist-compilers` builds the self-hosted compiler for 12 platforms. | ✅ v0.8.0 | — |
| | Xtensa, PowerPC, more | ❌ | see section 4 |

## 3. Milestones

```mermaid
flowchart LR
    A["v0.2 Types & Arrays (done)"] --> M["v0.2.3 Modules (done)"]
    M --> B["v0.3 Data, Optionals & Errors (done)"]
    B --> C["v0.4 Strings, Windows, fs/os, FFI & VS Code (done)"]
    C --> D["v0.5 Vec, StringBuilder, fmt, test & RISC-V 64 (done)"]
    D --> E["v0.6 Map/Set, --lib, Inline ASM & MCUs (done)"]
    E --> F["v0.7 32-bit Targets, Win64 Host & Self-Hosted Compilers (done)"]
    F --> G["v0.8 Windows ARM64/ARM32, UEFI Runtime, Extended fs/os & 12 Compiler Hosts (done)"]
    G --> H["v0.9 AVX2/NEON Parity, String Reclamation, Templates, Methods, Generics, Functional Programming, Sync & Epoll (done)"]
    H --> J["v0.10 Vec<Struct>/Struct?, Generic Closures, ARM64 Sync/Epoll & Built-in LSP (done)"]
    J --> K["v0.10.1 Editor fixes and local packages (done)"]
    K --> L["v0.10.3 Script arguments and editor completions (done)"]
    L --> M["v0.10.4 Streaming, sockets and Unicode paths (done)"]
    M --> N["v0.10.5 Socket buffers and concurrent HTTP (done)"]
    N --> O["v0.10.6 TCP polling and split writes (done)"]
    O --> P["v0.10.7 HTTP health checks and vector arguments (done)"]
    P --> Q["v0.10.8 Pinned Git dependencies and lockfiles (done)"]
    Q --> R["v0.10.9 Library catalog, tags and branches (done)"]
    R --> S["v0.10.10 Nested string lifetimes and watch mode (done)"]
    S --> T["v0.10.11 Native symbol visibility (done)"]
    T --> U["v0.10.12 Checked loops and native builds (done)"]
    U --> V["v0.11.0 Edition 2027 and Linux services (done)"]
    V --> W["v0.12.0 Language features and ESP32-S3 components (done)"]
    W --> I["v1.0 Cross-OS Sync, Trait Bounds & Package Registry"]
```

| Version | Scope |
| :--- | :--- |
| **v0.2 Types & arrays** ✅ released | real `i8`–`u64`, `isize`/`usize`, `MIN`/`MAX`, `as` casts, overflow traps + `+%`/`+\|`, fixed arrays with bounds checks, slices, `for (let v of xs)`, bitwise ops, `%=`, `true`/`false` printing, runtime errors with file:line, camelCase builtins |
| **v0.2.1 Faster checks** ✅ released | error paths moved out of the hot code, checks the compiler can prove safe are dropped (e.g. `n - 1` after `if (n <= 1) return`), cheaper `x * c` checks, rotated loops, 16-byte aligned functions and loop bodies, shared per-function error paths with `--release` |
| **v0.2.2 Single-core speed** ✅ released | single-core benchmark level with `gcc -O3` and ahead of Rust `-O3` with every check still on: value ranges for mutable variables and across loops, one-compare `x * c` checks, branchless if/else selects, one level of inlining for binary recursion, base cases answered before the prologue, register argument passing, dead last-iteration assignments skipped |
| **v0.2.3 Modules** ✅ released | one module per file, `export function`, `import { a, b as c } from "./file.lm";`, private functions per file, each file loaded once (cycles allowed), compile and runtime errors name the file they come from |
| **v0.3.0 Core data & types** ✅ released | native `f32`/`f64` (x86_64 SSE2 + ARM64 FP, NaN-safe comparisons, casts, decimal/scientific formatting), `struct` (natural C-ABI layout, `@packed`, `Struct.SIZE`, nested structs & enums, field compound ops), `enum` (unit + data-carrying tagged unions, value semantics, `sret` aggregate returns), exhaustive `switch` (`E0404`) with payload destructuring |
| **v0.3.1 Optionals & error syntax** ✅ released | `T?` + `null` with TypeScript-style control-flow narrowing (`if`/`else`/`while`/`&&`/`||`, early-exit guards, un-narrowing on reassign), short-circuit & chainable `??`, built-in `Result<T, E>` (`ok`/`err`, exhaustive `switch` with `E0404`), postfix `?` propagation, zero-cost `try { ... } catch (e) { ... }` (no exceptions/unwinding), `panic("msg")` (x86_64, ARM64, UEFI, kernel `ud2`) |
| **v0.4.0 Strings, Windows, I/O, FFI & IDE** ✅ released | UTF-8 `str` (`len`, `==`/`!=`, `+`, bounds-checked `s[i]: u8`, `slice`, `startsWith`/`endsWith`/`contains`/`indexOf: i64?`), `.toString()` / `toString(x)`, `T.parse(s): Result<T, str>`, `mut p: Struct` parameters, standalone `windows-x86_64` PE32+ `.exe` with `kernel32.dll` IAT, `"fs"` & `"os"` modules (Linux x86_64/ARM64, macOS ARM64/x86_64, Windows x86_64), System V `xmm0..7` float FFI & `export "C"` callbacks, `addrOf`/`fnPtr`, `.bss` in `.o`, one-command `-l`/`-L`/`--link` linking (plus SDL2 GUI example), and [VS Code extension (`luma-vscode`)](https://github.com/luma-lang/luma-vscode) |
| **v0.5.0 Dynamic collections, tooling & RISC-V 64** ✅ released | dynamic heap allocator (`mmap`/`munmap`, `VirtualAlloc`/`VirtualFree`), owned `Vec<T>` & `StringBuilder` with automatic cleanup at scope exit, `str.split(delim): Vec<str>`, `fs.readLine(): str?`, `luma test` (`@test` / `test_*` isolated unit test runner + `assert()`), `luma fmt` (formatter that preserves comments with `--check`/`--stdout`/`--stdin`), declarative `[dependencies.native]` in `luma.toml`, native RISC-V 64 (`riscv64`, RV64IMFD static Linux ELF64) backend, x86 `inb`/`outb` hardware port I/O, and [`luma-vscode`](https://github.com/luma-lang/luma-vscode) v0.5.0 (Format on Save + Run Tests) |
| **v0.6.0 Map/Set, `--lib`, inline ASM & MCUs** ✅ released | owned `Map<K, V>` and `Set<T>` with deterministic auto-drop, `str` ergonomics (`.trim()`, `.replace()`, `.toUpper()`, `.toLower()`), native shared library emission (`luma build --lib` -> `.so`), inline `unsafe { asm("..."); }` across x86_64/kernel/ARM64/RISC-V/Cortex-M, Windows WinSock2 (`ws2_32.dll` IAT for `"net"`), native RISC-V 32 (`riscv32`, RV32IM static ELF32), native ARM Cortex-M Thumb-2 + RP2040 UF2 (`arm-cortex-m` / `pico`, verified live on QEMU Cortex-M3 UART0), and [`luma-vscode`](https://github.com/luma-lang/luma-vscode) v0.6.0 |
| **v0.7.0 32-bit targets, Win64 host & all-platform native compilers** ✅ released | binary I/O (`fs.readBytes`, `fs.writeBytes`, `fs.writeExec`, `os.argStr`) + Windows >4 KB stack probes across all backends; native 32-bit x86 Linux (`linux-x86` ELF32, verified live on `qemu-i386`) and 32-bit Windows (`windows-x86` PE32 `.exe` with 32-bit `kernel32.dll` IAT); native 32-bit ARMv7-A Linux (`linux-arm32` ELF32 EABI5, verified live on `qemu-arm`); Windows x64 host shim (`compiler/common/sys_win64.s`, `-lkernel32` only); self-hosted multi-target Luma compiler (`compiler_selfhost/`) cross-compiled via `make dist-compilers` into standalone native compiler binaries for all 10 64-bit & 32-bit Linux/macOS/Windows hosts (`build/dist/`, 128–347 KB each, verified live across all 6 QEMU/native architectures + cryptographic SHA-256 macOS signing); and [`luma-vscode`](https://github.com/luma-lang/luma-vscode) v0.7.0 |
| **v0.8.0 Windows ARM64/ARM32, UEFI runtime, extended `fs`/`os` & 12 compiler hosts** ✅ released | native Windows ARM64 (`windows-arm64`, PE32+ `0xAA64`, 30 `kernel32.dll` imports, >4 KB stack guard probe) and Windows ARM32 (`windows-arm32`, PE32 `0x01C4` ARMNT 100% Thumb-2, hardware `sdiv`/`mls`, verified live on `qemu-arm`); full `"uefi"` bootloader/runtime APIs for `uefi` x86_64 and `uefi-arm64` (console, GOP framebuffer, FS/volume I/O, memory map, ACPI/SMBIOS, ExitBootServices, timers); extended `"fs"` (`mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`) and `"os"` (`pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`); upgraded self-hosted compiler (`compiler_selfhost/`) with 56 KB/64 KB buffers, direct `luma <file.lm>` / `luma run` / `luma new` / `luma build` (`luma.toml`), multi-file builds, bounds-checked arrays/slices, structs, `switch`, `as` casts, strings, `windows-arm64`/`windows-arm32` codegen, Stage-2 -> Stage-3 native bootstrap verification, and all **12** standalone native host binaries (`build/dist/`); Docker wrapper removed; and [`luma-vscode`](https://github.com/luma-lang/luma-vscode) v0.8.0 |
| **v0.9.0 Concurrency, generics & functional programming** ✅ released | explicit threads/channels/atomics (`"sync"`), non-blocking `epoll`, user-defined monomorphized generics, struct methods/`impl`, template strings, first-class closures/lambdas/pipe/combinators, opt-in `--tcp-spin` |
| **v0.10.0 Aggregate generics, ARM64 sync/epoll & built-in LSP** ✅ released | `Vec<Struct>`/`Vec<Enum>`/`Vec<Fn>` (with grow-safe `v.push(v[0])` snapshot & inline field mutation `v[i].x += ...`), `Struct?`/`Enum?`/`((T)=>R)?` optionals, generic closure signatures `(T) => U` (`compose<A, B, C>`), Linux ARM64 `"sync"` (clone/futex threads, ARMv8 LL/SC atomics, Drepper futex mutex, bounded MPMC channel) & non-blocking `epoll` parity (verified live on `qemu-aarch64`), and built-in zero-libc `luma lsp` (LSP 3.17 stdio: live diagnostics, hover, cross-file definition, documentSymbol, completion incl. `.` members, formatting) |
| **[v0.10.1 Editor fixes and local packages](../releases/v0.10.1.md)** ✅ released | Per-file formatting, UTF-16 positions, editable path dependencies, ARM64 vector fixes, x86_64 byte loops and optional TCP polling on Linux x86_64. |
| **[v0.10.3 Script arguments and editor completions](../releases/v0.10.3.md)** ✅ released | Script and project arguments, Apple Silicon stdin handling, Windows x64 UTF-8 arguments, nested Result types, completions by type, unsaved imports and x86_64 loop optimizations |
| **[v0.10.4 Streaming, sockets and Unicode paths](../releases/v0.10.4.md)** released | Socket readiness, Logwatch, ARM64 string reuse, Windows x64 paths, built-in module completion and x86_64 remainders |
| **[v0.10.5 Socket buffers and concurrent HTTP](../releases/v0.10.5.md)** released | Binary socket reads, a Linux health check server and optional polling for TCP bursts |
| **[v0.10.6 TCP polling and split writes](../releases/v0.10.6.md)** released | Less CPU time between bursts, shorter receive code and TCP coalescing for two writes before close |
| **[v0.10.7 HTTP health checks and vector arguments](../releases/v0.10.7.md)** released | Earlier replies for ready requests, shared TCP close handling and correct vector lengths in x86_64 calls |
| **[v0.10.8 Git packages](../releases/v0.10.8.md)** | Pinned commits, package directories, lockfiles and offline verification |
| **[v0.10.9 Package selection](../releases/v0.10.9.md)** | Catalog names, exact versions, Git tags and branches resolve to pinned commits |
| **[v0.10.10 Temporary strings](../releases/v0.10.10.md)** | Nested loop cleanup, scalar helpers and continuous Healthcheck monitoring |
| **[v0.10.11 Native symbols](../releases/v0.10.11.md)** | Keep imported Luma names local when linking ELF objects |
| **[v0.10.12 Checked loops and native builds](../releases/v0.10.12.md)** | Checked arithmetic, error recovery, container copies, desktop targets, native linking and kernel tests |
| **[v0.11.0 Edition 2027](../releases/v0.11.0.md)** | Linux ARM64 page sizes, x86-64 C calls, checked self-hosted builds and bounded Healthcheck monitoring |
| **[v0.12.0 Language features](../releases/v0.12.0.md)** | Literal defaults, deferred cleanup, fixed-array returns, editor references and ESP32-S3 components |

## 4. Target architectures

The optimizing compiler in `compiler/` runs on Linux x86_64, Windows x64 and macOS. The smaller compiler in `compiler_selfhost/` is written in Luma. Run `make dist-compilers` to build the 12 executables in `build/dist/`.

The optimizing compiler shares its parser and type checker across targets. Each backend handles the instruction set, calling convention and output format for its target.

| Target | Word size | Output | Priority |
| :--- | :--- | :--- | :--- |
| x86_64 Linux | 64 | ELF64 (exec & `.o`) | ✅ done |
| x86_64 Linux kernel | 64 | ELF64 `.o` (`linux-kernel`) | [Built-in component and external module](../../examples/linux_component/) tested on Linux 6.12.80 in QEMU. |
| Portable Linux kernel component | 32 / 64 | GNU C for Kbuild (`linux-kernel-c`) | [Local arrays and slices](../../tools/kernel/) built with 25 Linux 6.12.80 configurations. [QEMU guests](../../examples/linux_component/) check array writes in both byte orders. The C interface accepts scalars. |
| AArch64 (ARM64) Linux | 64 | ELF64 (`linux-arm64`) | ✅ done |
| macOS ARM64 & x86_64 | 64 | Signed Mach-O 64-bit | ✅ done |
| Windows x86_64 | 64 | PE32+ Console (`.exe`, `kernel32.dll` + `ws2_32.dll` IAT) | ✅ done |
| Windows ARM64 (`windows-arm64`) | 64 | PE32+ Console (`0xAA64`, `.exe`, `kernel32.dll` IAT) | ✅ done |
| Windows ARM32 (`windows-arm32` / `armnt`) | 32 | PE32 Console (`0x01C4`, 100% Thumb-2 `.exe`, `kernel32.dll` IAT) | ✅ done |
| x86 16-bit real mode | 16 | 512-byte MBR | ✅ done |
| x86 32-bit Linux (`linux-x86` / `i386`) | 32 | ELF32 (`EM_386=3`) | ✅ done |
| Windows x86 32-bit (`windows-x86` / `win32`) | 32 | PE32 Console (`.exe`, 32-bit `kernel32.dll` IAT) | ✅ done |
| ARM 32-bit Linux (`linux-arm32` / `armv7`) | 32 | ELF32 (`EM_ARM=40`, EABI5) | ✅ done |
| ARM Cortex-M3 (Thumb-2) | 32 | UF2 (`arm-cortex-m` / `pico`) | QEMU lm3s6965evb only. Pico hardware support remains open. |
| RISC-V 64 (RV64IMFD Linux) | 64 | ELF64 (`riscv64`) | ✅ done |
| RISC-V 32 (RV32IM Linux) | 32 | ELF32 (`riscv32`) | ✅ done |
| PowerPC (PPC32, PPC64 big-endian and `ppc64le`) | 32 / 64 | ELF | medium |
| Xtensa LX7 (ESP32-S3) | 32 | ESP-IDF component (`esp32s3-c`) | [RAM benchmark](../../bench/esp32s3/) |
| Xtensa (ESP32) | 32 | Direct ESP image | medium |
| MIPS (32 / 64) | 32 / 64 | ELF | later |
| LoongArch64 | 64 | ELF | later |
| s390x | 64 | ELF | later |
| UEFI x86_64 | 64 | PE32+ (`.efi`) | ✅ done |
| UEFI AArch64 | 64 | PE32+ (`.efi`, `uefi-arm64`) | ✅ done |
| WebAssembly | 32 | `.wasm` | later |

Needed first, in this order:

1. A target description in the compiler (pointer size, endianness, registers, calling convention) instead of x86_64 constants spread through codegen.
2. 32-bit integer and pointer support, so `isize`/`usize` follow the target and `i64` is split into register pairs on 32-bit targets.
3. Big-endian support for memory access and data layout (PowerPC, s390x, MIPS).
4. One new backend at a time, each with the same `tests/run` programs passing (under QEMU user mode or system mode).

## 5. How the reference languages are used

I don't need to clone the repositories. I know these languages' designs and will borrow from:

| From | What |
| :--- | :--- |
| TypeScript | syntax (`function`, `const`/`let`, `T[N]`/`T[]`/`readonly T[]`, `switch`), `T?` + narrowing, `try/catch` look, `camelCase` |
| Rust | enums with data, `Option`/`Result`, `?`, `unsafe` |
| Zig | `+%` wrapping and `+\|` saturating ops, trap-on-overflow, freestanding std split |
| Go | one official tool for build/test/fmt |
| Odin / C | simple memory layout, C ABI for FFI |
| Swift | `i32.MAX`-style limits, safe integer conversions |

## 6. Decisions (confirmed)

| Topic | Decision |
| :--- | :--- |
| Default integer for `const x = 1` / `let x = 1` | `i64` |
| Errors | `Result` + `?` + `try/catch` syntax, no hidden exceptions |
| Naming | `camelCase` functions and variables, `PascalCase` types. Builtins and examples were renamed in v0.2.0 (`memRead`, `memWrite`, `@singleCore`). |
| Overflow | always traps; `+%` wraps and `+\|` saturates on purpose |
