# Run Luma inside Linux

This example checks the same x86-64 accounting function twice. First Linux
calls it during boot. Then the guest loads a module containing the function
three times and unloads it after each test. No host module is installed.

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

## What runs

- [component.lm](component.lm) builds with `--release --target linux-kernel`.
  [check_object.py](check_object.py) checks its exported function, callback,
  relocations and a few instruction and stack constraints. This check is
  specific to the current short function. Larger code needs a separate
  review of stack depth, calling conventions, alignment and unwinding.
- [adapter.c](adapter.c) owns two signed 64-bit byte counters. It checks
  their layout, passes a borrowed pointer and length, and expects Luma
  to call back once with 4,608 bytes. Null, short and overflowing inputs
  must return an error without calling back. No allocation takes place.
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
