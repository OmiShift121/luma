# Run Luma inside Linux

Linux calls a Luma accounting function during boot. Then the guest loads
a module containing that function three times and unloads it after each
test. Portable builds also check array reads and writes on every call to
the test routine. No host module is installed.

Use a Linux x86-64 machine with GNU Make, GCC, binutils, Python 3, tar, xz,
flex, bison, bc, perl, pkg-config, libelf development headers and
`qemu-system-x86_64`. Allow several GiB of temporary space. Run from the
repository root as a regular user.

```sh
make
curl -fLO https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.80.tar.xz
JOBS=8 bash examples/linux_component/test.sh linux-6.12.80.tar.xz
```

The script checks the [upstream archive digest](https://cdn.kernel.org/pub/linux/kernel/v6.x/sha256sums.asc)
before unpacking into a temporary directory. It uses software emulation by
default. Set `ACCEL=kvm` for hardware virtualization. The guest has no network
or attached drives. The build directory goes away on exit.

## Cross-build and boot

The default command uses Luma’s native x86-64 object. To compile the same
code with the kernel toolchain, use the portable target. Cross-builds also
need `rsync`, the matching GNU cross-compiler and the appropriate QEMU system
emulator. Set `CROSS_COMPILE` if your toolchain uses a different prefix.

```sh
archive=linux-6.12.80.tar.xz
TARGET=linux-kernel-c bash examples/linux_component/test.sh "$archive"
ARCH=riscv32 CROSS_COMPILE=riscv32-linux- bash examples/linux_component/test.sh "$archive"
```

For x86-64 use the first command. For a cross-build, substitute the
two variables from your guest's row in the second command. The prefixes
below match the kernel.org GCC 14.2.0 nolibc toolchains. Use an absolute
prefix such as
`/opt/cross/riscv32-linux/bin/riscv32-linux-` if the tools are outside
your shell's search path.

| ARCH | CROSS_COMPILE | QEMU guest |
| --- | --- | --- |
| `x86_64` | Leave unset | x86-64 with the portable target selected above |
| `i386` | `i386-linux-` | 32-bit x86 |
| `arm` | `arm-linux-gnueabi-` | ARMv7-A, little-endian |
| `armeb` | `arm-linux-gnueabi-` | ARMv7-A, big-endian data (BE8) |
| `arm64` | `aarch64-linux-` | ARM64 |
| `loongarch` | `loongarch64-linux-` | LoongArch64 |
| `mips` | `mips-linux-` | MIPS32 Malta, big-endian |
| `mipsel` | `mips-linux-` | MIPS32 Malta, little-endian |
| `powerpc` | `powerpc64-linux-` | PowerPC64 pSeries, big-endian |
| `riscv32` | `riscv32-linux-` | RISC-V 32 |
| `riscv` | `riscv64-linux-` | RISC-V 64 |
| `s390` | `s390-linux-` | s390x, big-endian |

The ARM toolchain needs BE8 support for `armeb`. The Malta tests use
the O32 ABI. The MIPS toolchain above supports both byte orders.

Kbuild compiles the generated `component.c` and `arrays.c` for each
portable guest. The adapter passes a 64-bit integer address on every
architecture. The [cross-compilation guide](../../tools/kernel/) explains
how to build your own component against a prepared Linux kernel.

## What runs

- [component.lm](component.lm) builds with `--release --target linux-kernel`.
  For native x86-64, [check_object.py](check_object.py) checks the object before Kbuild links
  it. You can also [run the audit locally](#check-the-object-without-booting-linux).
- [adapter.c](adapter.c) owns two signed 64-bit byte counters. It checks
  their layout, passes a borrowed pointer and length, and expects Luma
  to call back once with 4,608 bytes. Null, short and overflowing inputs
  must return an error without calling back. No allocation takes place.
- On the portable target, [arrays.lm](../../tools/kernel/arrays.lm)
  passes a mutable slice and a read-only slice to a helper. The adapter
  checks each slot in turn. A write must leave the next slot unchanged.
  Look for `luma: checked all four array slots` four times
  in the console log, once at boot and once per module load.
- [Kbuild](Kbuild) combines the adapter with the same Luma object in
  `drivers/luma` and in an external module. [guest.config](guest.config)
  selects a small test kernel with frame pointers and module unloading.
  It is intended for this disposable guest only.
- The kernel starts [init.c](init.c), compiled with Linux's nolibc headers
  and `-nostdlib -static`. A successful boot reports
  `luma: built-in verified 4608 bytes`, three module checks and
  `luma: userspace verified three module cycles`. Linux marks the guest
  kernel as tainted when it loads the external module.

For an exercise, change the second counter to 1,024 and run the test.
The adapter will reject the old expected total. Update both assertions,
the log messages and the matching checks in the script to 5,120.

## Check the object without booting Linux

On x86-64 Linux with GNU binutils and Python 3.9 or later, run the following
from the repository root.

```sh
make
python3 -B examples/linux_component/test_check_object.py
```

This builds the Luma component and assembles small passing and failing objects
in a temporary directory. To inspect a single object, run
`python3 examples/linux_component/check_object.py path/to/component.o`.

The audit expects one x86-64 ELF function at the start of 16-byte-aligned
`.text`, a non-executable stack note and one direct call site for `recordTotal`.
It permits a PC-relative reference to read-only data and the compiler's local
call to its non-returning `ud2` trap. It rejects other calls, unexpected
relocations, system calls and instructions outside the example's integer subset.

The checker follows both sides of forward branches. Each ordinary return must
restore the stack and saved registers. At the callback, the stack pointer must
have the same offset modulo 16 as the caller had before calling `accountBytes`.
Direct stack accesses must stay in allocated scratch slots. The 256-byte limit
includes saved registers and outgoing return addresses. The current build peaks
at 64 bytes, excluding the caller's return address and the callback's own frame.

This audit covers the current acyclic function. It rejects loops, computed
branches and dynamic frames. The adapter still owns pointer validity. Inspect
absolute stack alignment, unwind metadata and stack use across nested calls
separately for the actual kernel configuration.

## License

The [adapter](adapter.c) and [init program](init.c) retain their
[GPL version 2](../../LICENSES/GPL-2.0-only.txt) notices. They build
separately from the Luma compiler. See [NOTICE](../../NOTICE) for
the license of Luma's runtime and generated code.
