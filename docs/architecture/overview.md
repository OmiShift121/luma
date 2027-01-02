# How the Luma compiler works

## 1. From source to executable

The compiler in `compiler/` is written in x86_64 assembly. For a standalone program, it generates the machine code and builds the executable in memory. It calls an external linker when you link native libraries.

```text
Source (.lm)
  │
  ▼  compiler/frontend/lexer.s       Single-pass zero-copy lexer (32-byte tokens in mmap arena)
  ▼  compiler/frontend/parser.s      Recursive-descent parser (64-byte flat AST nodes)
  ▼  compiler/sema/sema.s            Type checking, immutability and unsafe-boundary checks
  ▼  compiler/diag/diagnostics.s     Diagnostics (file:line:col, snippet, caused by, used by, help)
  ▼  compiler/ir/opt.s               Constant folding/propagation, tail-recursion and parallelization analysis
  ▼  compiler/backend/<arch>/        Machine-code emitters and freestanding GNU C components
  ▼  compiler/backend/formats/       Binary writers for executables, objects, firmware and QEMU demos
  │
  ▼  Output binary (or immediate in-memory execution via memfd_create + execveat)
```

## 2. Multi-Core by Default

- **Compiled programs (implemented)**: on hosted `x86_64` targets, pure `for .. of` reductions and pure binary recursion are split across CPU cores using Linux `clone` + `futex` with a work-stealing counter. Each worker thread gets an 8 MiB stack with a guard page. Functions that run repeatedly (called from loops or recursion) stay sequential to avoid nested or repeated thread creation. Opt out with `@singleCore` or `--single-core`. MBR and other bare-metal targets are always single-core.
- **Compiler (not yet parallel)**: the compiler detects the CPU count but runs its stages sequentially. `--single-core` / `-j 1` are accepted for forward compatibility.

### ARM64 self tail calls

The full compiler can reuse the current frame for `return self(...)`, including
an `f64` result. In a `void` function it also recognizes a final self call in
a block or in either arm of a trailing `if`/`else`, including nested branches
(up to 32 call sites). Argument evaluation can use temporary stack space.

The arguments must fit in seven integer and seven floating-point argument
registers. A forwarded slice uses two integer registers. An aggregate argument
must be the same parameter in the same position. Functions with a hidden result
pointer, spilled parameters or pending drops, and calls inside active `try` or
`defer` scopes can still use a new frame. A function that rewinds temporary
strings on exit also keeps its frame if arguments could carry those strings.

## 3. Universal Targets & Tiny Binaries

Because Luma emits machine code directly and includes only the runtime helpers a program uses (no libc, no GC):

| Target Flag | Architecture | Output Format | Status |
| :--- | :--- | :--- | :--- |
| `--target x86_64` | x86_64 (Linux) | Minimal ELF64 (~0.4–4 KB) | Working |
| `--target linux-arm64` | AArch64 (Linux) | Minimal static ELF64 (~0.4–4 KB) | Working |
| `--target freebsd-x86_64` | x86_64 (FreeBSD) | Minimal static ELF64 (`EI_OSABI=9`, ~0.4–4 KB) | Working |
| `--target freebsd-arm64` | AArch64 (FreeBSD) | Minimal static ELF64 (`EI_OSABI=9`, ~0.4–4 KB) | Working |
| `--target macos-arm64` | ARM64 (Apple Silicon) | Ad-hoc SHA-256 signed Mach-O 64-bit (~16.6 KB) | Working |
| `--target macos-x86_64` | x86_64 (macOS) | Ad-hoc SHA-256 signed Mach-O 64-bit (~4.3 KB) | Working |
| `--target mbr` | x86 16-bit Real Mode | 512-byte flat binary (`0x7C00`, `0xAA55`), print-only | Working (v0.1) |
| `--target uefi` | x86_64 | PE32+ `.efi` (MS x64 ABI, ~2.5 KB) | Working |
| `--target uefi-arm64` | AArch64 (ARM64) | PE32+ `.efi` (AAPCS64, ~2.5 KB) | Working |
| `--obj` / `--target obj` | x86_64 (Linux) | Relocatable ELF64 `.o` (`extern`/`export "C"`) | Working |
| `--target linux-kernel` | x86_64 (ARM64 / RISC-V planned) | Freestanding relocatable ELF64 `.o` (`ud2` traps, zero syscalls) | Working (x86_64) |
| `--target arm-cortex-m` | Cortex-M3 (ARMv7-M) | UF2 | QEMU lm3s6965evb only |
| `--target riscv32` | RISC-V 32 | Linux ELF32 | Working |
| `--target riscv64` | RISC-V 64 | Linux ELF64 | Working |
| `--target esp32s3-c` | Xtensa LX7 (ESP32-S3) | GNU C for ESP-IDF | [Benchmarked in RAM](../../bench/esp32s3/) |
| `--target xtensa` | Xtensa LX6/LX7 (ESP32) | Flat bin / ELF32 | Planned |

## 4. Linux Kernel Readiness Roadmap (Planned)

To serve alongside C and Rust inside the Linux kernel:
1. **Zero implicit runtime**: Freestanding mode (`std/core` only) emits zero syscalls, zero allocator assumptions, and zero unwinding tables.
2. **Exact memory layout**: `#[repr(C)]` / `@packed` / `@align(N)` layout guarantees matching C kernel headers.
3. **Predictable C ABI**: Direct `extern "C"` linkage with kernel symbols and clean error-code propagation (`Result<T, Errno>` without exceptions).
4. **Explicit `unsafe` auditing**: All MMIO, raw pointer dereferences, inline ASM, and FFI kernel calls are lexically confined to `unsafe { ... }` blocks.
