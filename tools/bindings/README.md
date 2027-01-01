# Draft Luma declarations from C headers

Use this optional Python 3 tool to inspect C11 function prototypes.
It defaults to the Linux x86-64 System V ABI. Use `--portable` to select
a [component target](#portable-components). Clang reads the header and its includes.
The tool writes `extern "C"` declarations for review. It never changes
the compiler or links a library for you.

## Try a call

Install Python 3.9 or later, Clang, a C compiler and the full Luma
compiler. Run these commands from the repository root.

```sh
make
work=$(mktemp -d)
python3 tools/bindings/header.py tools/bindings/example.h -o "$work/draft.lm"
cat "$work/draft.lm"
```

The [C header](example.h) declares a byte buffer and a size. The draft
uses `ptr` for the buffer and `u64` for this target's `size_t`.

```ts
extern "C" function sumBytes(bytes: ptr, size: u64): u64;
```

Check the [implementation](example.c) and the [caller](caller.lm).
The buffer lives through the call. Its size is in bytes and the C
function neither retains nor frees it. Combine the reviewed declaration
with the Luma code that calls it and link the implementation.

```sh
cat "$work/draft.lm" tools/bindings/caller.lm > "$work/main.lm"
cc -O2 -c tools/bindings/example.c -o "$work/example.o"
build/luma build --release "$work/main.lm" --link "$work/example.o" -o "$work/check"
"$work/check"
```

Expect `261`. See the [FFI reference](../../docs/ai/parts/ffi.md) for
library link flags and the scope of `unsafe`.

## Review a library header

Use the same include paths and preprocessor definitions as the native
build. Repeat `--only` to select individual symbols. Without `-o` the draft
goes to stdout. An existing output file is never overwritten.

```sh
python3 tools/bindings/header.py api.h -I include -DAPI_VERSION=3 --only openDevice --only closeDevice
```

Only declarations in the requested file are selected. Included headers
can provide types. By default, widths follow Linux x86-64, including signed
and unsigned char, short, int, long and long long. Float and double use
`f32` and `f64`. In native mode, object and void pointers, including C
strings and array parameters adjusted to pointers by Clang, become raw
`ptr` values.
Missing or reserved parameter names receive generated names.

**Review every draft before calling native code.** Compare the ABI,
pointer depth, nullability, constant data, buffer lengths, ownership and
error conventions with the installed library. The tool cannot infer
these contracts, verify exported symbols or generate safe wrappers.
Choose the target explicitly for portable components.

Unsupported selected declarations fail the whole generation. This
includes static or inline functions, definitions, variadic functions,
unprototyped functions, callbacks, attributes, globals, plain char or
aggregates passed by value, and functions exceeding 16 scalar arguments.
Macros and type definitions do not produce callable symbols. Write a
small C wrapper for unsupported interfaces and select its prototype.

## Portable components

Use the full compiler to generate a freestanding component. The
`linux-kernel-c` target emits GNU C and the target C compiler selects the
object format and ABI. It works for integer and boolean code in user
programs as well as kernel adapters. Keep floats, hosted services and
aggregate parameters outside the component.

`--portable` rejects C pointer parameters and results. The component
emitter represents Luma `ptr` as a signed 64-bit integer in C. Even when
the widths match, that declaration is incompatible with a C pointer.
For a pointer API, write a C wrapper with a distinct name and expose
addresses as `uint64_t` parameters or results. Convert through `uintptr_t`
inside the wrapper on targets that support the round trip. Select the
wrapper with `--only`. Native drafts still use `ptr` directly.

For example, draft the host function declaration for Linux ARM64 and
compare it with the first line of [packet.lm](../../tests/ffi/packet/packet.lm).
Then compile the component to an AArch64 ELF object.

```sh
work=$(mktemp -d)
python3 tools/bindings/header.py --portable linux-arm64 \
    tests/ffi/packet/packet.h --only invoke
build/luma build --release --target linux-kernel-c \
    tests/ffi/packet/packet.lm -o "$work/packet.c"
clang --target=aarch64-unknown-linux-gnu -std=gnu11 -ffreestanding -O2 \
    -c "$work/packet.c" -o "$work/packet.o"
```

The [C](../../tests/ffi/packet/caller.c) and [Rust](../../tests/ffi/packet/caller.rs)
callers supply a borrowed byte buffer and a 16-byte output record.
They verify field offsets, a reserved byte and a score larger than 32 bits.
The record uses C layout, including `#[repr(C)]` on Rust's `Summary`.
Only the caller can guarantee that the supplied addresses refer to buffers
of the stated lengths.

The component calls `invoke` with the integer address from `fnPtr(adjust)`.
Both hosts convert that address back to a function taking two `int64_t`
arguments and returning `int64_t`. The hosts call it immediately. Use this
pattern only where the target ABI supports a round trip through an integer
and the exact callback signature is known. Write a wrapper for C function
pointer parameters. The header tool rejects those parameters.

The portable mode uses freestanding Clang headers. Supply include paths for
your target's libraries. All listed targets have 64-bit pointers and
`size_t`. Windows uses 32-bit `long`. The other targets use 64-bit `long`.

| `--portable` value | C and Rust check |
| --- | --- |
| `x86_64`, `linux-arm64`, `riscv64` | Link and execute Linux programs with QEMU user mode |
| `macos-x86_64`, `macos-arm64` | Link Mach-O with `ld64.lld` |
| `windows-x86_64`, `windows-arm64` | Link PE with `lld-link` |

## Test

```sh
python3 tools/bindings/test.py
```

Pass `--clang PATH` to either tool to choose Clang. Tests build a C
object, call it from debug and release Luma builds and check rejection
of unsupported declarations, invalid syntax and missing symbols.

On Linux x86-64, run the following command to check both native `--obj`
and portable objects. It runs the Rust caller when `rustc` is available.
The Rust example uses `offset_of!` and needs Rust 1.77 or newer.

```sh
python3 -B tools/bindings/test_portable.py
```

For cross builds, install Clang, LLD and QEMU user mode. Include
`--rustc rustc` to build the Rust caller with the matching target libraries.
Omit it to run only the C caller. Each check uses debug and release builds.

```sh
rustup target add aarch64-unknown-linux-gnu riscv64gc-unknown-linux-gnu
python3 -B tools/bindings/test_portable.py --rustc rustc \
    --target linux-arm64 --target riscv64
```
