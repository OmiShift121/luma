# Luma Memory Safety Part (`docs/ai/parts/safety.md`)

| Pattern | Allowed in safe code? | Diagnostic if violated |
| :--- | :---: | :--- |
| `const x = 1;` | Yes | — |
| `x = 2;` (on `const x`) | **No** | `E0201` (immutable binding) |
| `let x = 1; x = 2;` | Yes | — |
| `xs[0] = 1;` (on `readonly T[]` or `const` array) | **No** | `E0201` (read-only slice / immutable array) |
| `unsafe const p = 0xB8000;` / `unsafe let p = ...;` | Yes (marks `p` unsafe) | Reading/writing `p` outside `unsafe { }` triggers `E0101` |
| `memRead(addr)` / `memWrite(addr, v)` (8/16/32/64) | **No** | `E0101` (requires `unsafe { ... }`) |
| Calling `unsafe function foo()` or `extern "C" function` | **No** | `E0101` (requires `unsafe { ... }`) |
| `unsafe { memWrite(p, 42); }` | Yes | — |

Runtime checks (ON by default in debug and `--release`, exit 101): integer overflow, array/slice bounds, division by zero, and oversized shift. Passing `--no-overflow-checks` opts out of integer overflow traps (arithmetic wraps), while array bounds, division-by-zero and shift checks remain active.

For `Vec<i64>` and `Vec<u64>`, `.sum()` starts at zero and checks additions
from left to right. An empty vector returns zero. Summing `i64.MAX`, `1`
and `-1` in that order traps at the second element, even though the final
mathematical total would fit. The diagnostic points to the `.sum()` call
in debug builds.

On x86-64, the compiler can sum a block of 64 values together when it
can prove that every intermediate sum fits. It resumes ordered addition
at the start of the first block that fails this check. This also applies
when the CPU lacks AVX2. Applications need no CPU-specific build flags.

Rule of thumb for LLMs: Prefer `const` and `readonly T[]` unless mutation is needed; keep all application logic safe and isolate raw address/MMIO/FFI calls inside minimal `unsafe { ... }` blocks.

The runtime can reuse temporary string storage after each iteration of a single-threaded loop when the compiler can prove that every temporary stays inside the loop. This applies to x86_64 and to eligible `while` loops on Linux and macOS ARM64. Allocated strings that escape the loop stay valid until exit.

Owned collection buffers have separate lifetimes. Reuse builders and avoid repeated conversions in long-running loops. Network receive buffers can be overwritten by later calls. Copy their contents before retaining them.

Passing a vector to a slice parameter borrows its current storage. The
full compiler rejects `grow(v, v)` with `E0205` when `grow` takes both
`mut dst: Vec<i64>` and `src: readonly i64[]`. A push or reassignment
through `dst` could invalidate `src`. This check covers either argument
order and both slice types. `consume(v, append(v))` also fails if the
second argument borrows `v` mutably after the first has taken a slice.
Evaluating `append(v)` first lets the next argument take a fresh slice.
Repeated read-only arguments are allowed. The check tracks direct uses
of one binding and conservatively checks both sides of `&&` and `||`,
including branches that can be skipped. It does not infer aliases across
function boundaries.

## Sync handles

Give a mutex, atomic or channel one owner. Stop the workers and join
them before freeing a handle they share. Closing a channel stops new
sends. Receivers can still drain queued values before the owner frees it.

When a local `const` comes from `sync.atomicNew`, `sync.mutexNew` or
`sync.chanNew`, a standalone free invalidates its immutable aliases.
A later sync operation on that path reports `E0204` at the argument and
points back to the constructor. See the [accepted cases](../../../tests/sync/handle_lifetime.lm)
and [diagnostic examples](../../../tests/diagnostics/sync_lifetime_fail.lm).

This check follows straight-line statements and nested uses. It cannot
prove ownership for mutable bindings, computed or stored integers, free
operations across branch joins or loop iterations, or a handle passed
to another function or thread. The caller must still coordinate those
lifetimes. See also [buffer ownership at the C ABI](ffi.md#who-releases-a-native-buffer).
