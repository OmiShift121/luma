# Cross-compile a Luma component

The `linux-kernel-c` target emits freestanding GNU C. Use Kbuild for code
that will run in a particular Linux kernel. To test portability without a
kernel tree, use [check_targets.py](check_targets.py) from the repository root.

## Build for a configured kernel

Prepare the kernel build directory with `make modules_prepare` using the
kernel's own architecture, configuration and compiler. For example, for
an arm64 tree built with LLVM, run the following after building Luma.

```sh
LLVM=1 tools/kernel/kbuild.sh /path/to/kernel-build arm64 \
    examples/linux_component/component.lm component.o
```

For a GNU cross build, set `CROSS_COMPILE` to the same prefix used to build
the kernel. Kbuild selects the ABI, CPU, instrumentation and other flags.
The result is a relocatable object. The kernel adapter still needs to supply
the external symbols and link the object into a module or the kernel.
The [Linux example](../../examples/linux_component/) shows how to test both
in QEMU.

## What Luma compiles

The assembly compiler accepts `@target("linux-kernel-c")` in a source file,
`target = "linux-kernel-c"` in a project, or a command-line override.
The output defaults to `a.c` for a single file or `build/<mode>/<name>.c`
for a project. Run `luma check --target linux-kernel-c driver.lm` for a
diagnostic before building. The original `linux-kernel` target still
writes an x86-64 ELF object directly.

```sh
./build/luma build --target linux-kernel-c examples/linux_component/component.lm -o component.c
```

Use integer and boolean parameters, local variables, casts, calls,
conditionals, `while`, C-style `for` or integer ranges. Checked arithmetic
traps on overflow even in release builds. Division by zero and invalid
shift counts always trap. `assert` and `panic` trap without printing.
Use a return value for recoverable errors. The example checks for overflow
before adding counters, so bad input returns an error to the adapter.

Declare the kernel interface with `extern "C"` and `export "C"`.
In an `unsafe` block, `addrOf`, `memRead` and `memWrite` operate on raw
addresses. Use `fnPtr` for a defined Luma function when an adapter expects
a [callback address](../bindings/#portable-components). Match the exact
signature and the target's representation of a function pointer.
The adapter owns the memory and its lifetime. Cast pointers
through an unsigned pointer-sized integer before passing an `i64` address
on a 32-bit target. Reads and writes use the target's native byte order.
Use architecture-specific kernel accessors in the adapter for device I/O.

### Local arrays and slices

Use a fixed array for a small buffer. Pass it to another Luma function as
`T[]` to allow writes or `readonly T[]` for reads. The compiler carries the
element count with the pointer. For example, [arrays.lm](arrays.lm) passes
two arrays with different element types to the same function.

```ts
function update(slots: i64[], index: i64, value: i64) {
    if (index >= 0 && index < slots.len()) { slots[index] = value; }
}

export "C" function first(index: i64, value: i64): i64 {
    let slots: i64[4] = [7; 4];
    update(slots, index, value);
    return slots[0];
}
```

The array lives on the kernel stack. Check the stack budget for your target
before increasing its size. List initializers run left to right and a repeat
initializer runs once. Every indexed access checks the full index against
the element count before converting to the target pointer width. Invalid
indices trap even in release builds. Check untrusted indices explicitly so
you can return an error instead. Keep slice parameters internal and use
scalar parameters and results for exported and external functions.

This target rejects hosted services, floats, general strings, growable collections,
structs and inline assembly. Keep platform-specific code in the adapter.
Compiling a component requires a GNU C compiler such as GCC or Clang.
Check undefined symbols when linking a new program. Some targets need
toolchain helpers for wide multiplication, unwind data or traps.

## Linux build coverage

On Linux 6.12.80, Kbuild compiled and linked the accounting example and
its C adapter for 25 configurations covering all 21 architecture directories.
Both default builds and `W=1 KCFLAGS=-Werror` builds passed. Each produced
a relocatable `luma_account.o`. The same 25 configurations compiled
[arrays.lm](arrays.lm) to `arrays.o` with both sets of flags. These are
component build checks. The guest tests below cover a smaller set of kernels.
Use a separate build directory per configuration.

| Toolchain | Kbuild ARCH and configuration |
| --- | --- |
| Clang 23.1.7 | `arm`, `arm64`, `hexagon`, `loongarch`, `powerpc`, `riscv`, `s390` with `defconfig` |
| Clang 23.1.7 | `x86` i386_defconfig, `mips` malta_defconfig, `powerpc` ppc6xx_defconfig, `riscv` rv32_defconfig |
| GCC 16.2.0 | `um` defconfig on x86-64, `x86` x86_64_defconfig |
| GCC 14.2.0 | `alpha`, `arc`, `csky`, `m68k`, `microblaze`, `nios2`, `openrisc`, `parisc`, `sh`, `sparc`, `sparc64`, `xtensa` with `defconfig` |

For example, set `KERNEL` to the extracted Linux source directory. For
Hexagon and Xtensa, enable `CONFIG_MODULES` after configuring and run
`olddefconfig` before `modules_prepare`. The [QEMU guest tests](../../examples/linux_component/)
also link the final module, load it and call the Luma code. On the portable
target they verify all four array slots at boot and on each module load.
To include those checks in a manual build, generate `arrays.c` from
[`arrays.lm`](arrays.lm) alongside `component.c` before running Kbuild.

```sh
work=$(mktemp -d)
mkdir "$work/module"
make -C "$KERNEL" O="$work/build" ARCH=arm64 LLVM=1 defconfig
make -C "$KERNEL" O="$work/build" ARCH=arm64 LLVM=1 modules_prepare
cp examples/linux_component/{Kbuild,adapter.c} "$work/module/"
./build/luma build --target linux-kernel-c examples/linux_component/component.lm -o "$work/module/component.c"
make -C "$work/build" ARCH=arm64 LLVM=1 M="$work/module" W=1 KCFLAGS=-Werror luma_account.o
```

## Check a target without a kernel tree

Use Python 3, Clang and GNU `readelf`. For execution, also install LLD and
the QEMU user-mode emulators for your targets. The defaults are
`build/luma`, `clang` and `ld.lld`. Override these with `--luma`, `--clang`
and `--lld`. Use an unwrapped Clang if your distribution adds host flags.

```sh
make
python3 tools/kernel/check_targets.py --list
python3 tools/kernel/check_targets.py --target aarch64 --target mips
python3 tools/kernel/check_targets.py --run --target aarch64 --target mips
```

By default the checker compiles [component.lm](../../examples/linux_component/component.lm)
and [arrays.lm](arrays.lm) into separate objects for each target. Each ELF check
verifies the CPU, bit width, byte order, file type and symbols. The accounting
example exports `accountBytes` and calls `recordTotal`. The array example exports
`slotValue` and needs no external symbols. Unexpected imports such as compiler
helpers fail the check. The COFF, Mach-O and WebAssembly checks cover object
format and target architecture or memory width.

With `--run`, a [C caller](probe.c) links statically with both objects and runs
in QEMU user mode without libc. It checks the accounting callback, null pointers,
short inputs, negative values and a sum that would overflow. It also passes
four indices to `slotValue`, which reads from a byte array through a read-only
slice and writes into a second array through a mutable slice. Each result checks
both the updated value and an adjacent slot that should still hold its initial
value. The test process exits through a Linux system call.

Omit `--target` to check all enabled profiles. With `--run`, the default
set includes only runnable profiles. An explicit unsupported target,
missing compiler, linker or emulator causes a failure.

## Enable the GCC profiles

On x86-64 Linux, use the [kernel.org GCC 14.2.0 cross toolchains](https://cdn.kernel.org/pub/tools/crosstool/files/bin/x86_64/14.2.0/).
For each required toolchain, download
`x86_64-gcc-14.2.0-nolibc-<name>-linux.tar.xz`, verify it against the
[upstream checksums](https://cdn.kernel.org/pub/tools/crosstool/files/bin/x86_64/14.2.0/sha256sums.asc)
and extract into a common directory. Use `alpha`, `arc`, `csky`, `hppa`,
`m68k`, `microblaze`, `nios2`, `or1k`, `sh4` and `xtensa` for the full
object check. The SPARC32 execution test also needs the linker from
`sparc`. Pass the directory containing `alpha-linux/bin/alpha-linux-gcc`
and its peers. You can install just one and select it with `--target`.

```sh
gcc_dir=/path/to/gcc-14.2.0-nolibc
python3 tools/kernel/check_targets.py --gcc-directory "$gcc_dir"
python3 tools/kernel/check_targets.py --gcc-directory "$gcc_dir" --run
```

The following profiles were checked with Clang and LLD 23.1.7, GCC 14.2.0
and QEMU 11.1.2. Some LLVM distributions omit individual backends.

| Toolchain and format | QEMU user tests | Object checks only |
| --- | --- | --- |
| Clang ELF | x86-64, i386, ARM and AArch64 (both byte orders), RISC-V 32/64, LoongArch64, MIPS 32/64 (both byte orders), PowerPC32, PowerPC64 (both byte orders), s390x, Hexagon, SPARC64 | LoongArch32 |
| Clang ELF with GNU linker | SPARC32 | |
| GCC ELF | Alpha, m68k, MicroBlaze, OpenRISC, PA-RISC, SuperH | ARC, C-SKY, Nios II, Xtensa |
| Clang COFF | | Windows i386, x86-64, ARM and ARM64 |
| Clang Mach-O | | macOS x86-64 and ARM64 |
| Clang WebAssembly | | wasm32 and wasm64 |

The 31 ELF profiles cover the 20 CPU families in Linux 7.4-rc4.
User-Mode Linux (`ARCH=um`) uses the host architecture selected by
`SUBARCH` and has no separate instruction set. These checks use representative
flags from Linux's `arch/*/Makefile` and `scripts/Makefile.clang`. They
do not test a kernel boot, every CPU variant or every kernel configuration.
In particular, the Xtensa object check does not establish compatibility
with a specific Xtensa core.

## Save an object for your own code

Pass a freestanding Luma source file and a single profile. For custom
sources the checker verifies the object header and leaves the choice of
symbols and calling convention to the caller.

```sh
python3 tools/kernel/check_targets.py --source my_driver.lm --target riscv64 -o my_driver.o
```

For a triple outside the list, supply your own Clang target flags. This
mode skips the profile checks and cannot be combined with `--run`.

```sh
python3 tools/kernel/check_targets.py --source my_driver.lm -o my_driver.o \
    --triple=arm-none-eabi --cflag=-mcpu=cortex-m4 --cflag=-mthumb --cflag=-mfloat-abi=soft
```
