# Draft Luma declarations from C headers

Use this optional Python 3 tool to inspect C11 function prototypes for
the Linux x86-64 System V ABI. Clang reads the header and its includes.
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
can provide types. Integer widths follow Linux x86-64, including signed
and unsigned char, short, int, long and long long. Float and double use
`f32` and `f64`. Object and void pointers, including C strings and array
parameters adjusted to pointers by Clang, become raw `ptr` values.
Missing or reserved parameter names receive generated names.

**Review every draft before calling native code.** Compare the ABI,
pointer depth, nullability, constant data, buffer lengths, ownership and
error conventions with the installed library. The tool cannot infer
these contracts, verify exported symbols or generate safe wrappers.
Its fixed target is unsuitable for Windows, macOS or other architectures.

Unsupported selected declarations fail the whole generation. This
includes static or inline functions, definitions, variadic functions,
unprototyped functions, callbacks, attributes, globals, plain char or
aggregates passed by value, and functions exceeding 16 scalar arguments.
Macros and type definitions do not produce callable symbols. Write a
small C wrapper for unsupported interfaces and select its prototype.

## Test

```sh
python3 tools/bindings/test.py
```

Pass `--clang PATH` to either tool to choose Clang. Tests build a C
object, call it from debug and release Luma builds and check rejection
of unsupported declarations, invalid syntax and missing symbols.
