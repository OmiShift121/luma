# Using C, Rust & Native Libraries

The full compiler can import DLL functions on Windows x64 and link C libraries on Linux x86_64.

## Calling Windows APIs

Name the DLL and use the exact exported function name. For example, save this as `pid.lm`:

```ts
extern "kernel32.dll" function GetCurrentProcessId(): u32;

function main() {
    unsafe {
        println(GetCurrentProcessId());
    }
}
```

In PowerShell, run it directly or build a standalone executable:

```powershell
.\build\luma.exe pid.lm
.\build\luma.exe build pid.lm -o pid.exe
.\pid.exe
```

To cross-compile, use `./build/luma build --target windows-x86_64 pid.lm -o pid.exe`.
The compiler writes the DLL imports into the executable. You can build without a
Windows SDK, import library, or `-l` flag. Windows resolves the imports at startup,
so the DLL must be installed or shipped with the application.

Check that the installed DLL exports the function on your platform. For
example, Wine 10's `msvcrt.dll` lacks `fabsf`. For absolute values, use
`import * as math from "math";` and `math.abs(x)` with `f32` or `f64`.

- Use up to 16 fixed scalar parameters. Match the Windows signature exactly:
  `DWORD` is `u32`, `BOOL` is `i32`, and handles and addresses use `ptr`.
  Use `addrOf` for output parameters. Structs by value, variadic calls, and
  Windows callbacks are unsupported.
- `str` supplies a NUL-terminated UTF-8 pointer. Windows `W` functions expect
  UTF-16 buffers. Use `MultiByteToWideChar` to convert UTF-8 first, as in the
  [Unicode test](../../../tests/ffi/windows.lm). Use the `A` or `W` suffix where
  the Windows headers would normally select one for you.
- Use a DLL filename such as `user32.dll`, without a directory. The compiler
  checks the Luma types and `unsafe` block. You are responsible for matching
  the actual DLL signature and providing buffers of the required size.

The [Win32 example](../../../examples/scripts/windows_api.lm) passes a handle
and an output pointer to `WriteFile`.

## Calling C Libraries on Linux

Declare foreign C functions with `extern "C"` (up to 16 scalar System V AMD64 arguments) and call them inside `unsafe { ... }`:

```ts
extern "C" function puts(s: str): i32;

function main() {
    unsafe {
        puts("Hello from C!");
    }
}
```

Compile to `.o` and link with `cc` (or `gcc`/`clang`):

```bash
./build/luma build --obj app.lm -o app.o
cc app.o -o app
```

## Exporting Luma Functions to C

Use `export function` to share a function between Luma files. When the
compiler links an executable or a shared library, these names stay local
to the object. A package can define `close` without replacing the system
function. Use `export "C" function` for symbols that native code needs
to call. Direct `--obj` and `--target linux-kernel` output also keeps
plain exports from the entry file global for assembly callers.

```ts
export "C" function lumaAdd(a: i64, b: i64): i64 {
    return a + b;
}
```

For a native x86-64 object, compile with `--obj` (hosted Linux) or `--target linux-kernel` (freestanding, zero syscalls, `ud2` traps) and link the `.o` into your C project. For other architectures, [generate freestanding GNU C](../../../tools/kernel/) with `--target linux-kernel-c` and use the target toolchain to compile your scalar functions.

On Linux x86_64, `luma build --lib app.lm -o libapp.so` creates a shared library.
For a project named `demo`, `luma build --lib` writes `build/debug/demo.so`
and leaves the executable `build/debug/demo` intact.
The Windows x64 executable backend supports DLL imports.

## Passing a buffer and a callback

For a [portable component](../../../tools/bindings/#portable-components),
build the integer and boolean subset with `--target linux-kernel-c`. The
target C compiler then produces the object. The [C caller](../../../tests/ffi/packet/caller.c)
and [Rust caller](../../../tests/ffi/packet/caller.rs) each lend Luma a byte
array containing a zero byte and a 16-byte output record. The explicit
length keeps the bytes after the zero in the sum.

The [Luma component](../../../tests/ffi/packet/packet.lm) passes
`fnPtr(adjust)` to the host's `invoke` function inside an `unsafe` block.
The host casts that address to a C function taking two signed 64-bit
integers and returning one. It calls the function before returning.
The buffers stay alive throughout the call and the host retains ownership.
