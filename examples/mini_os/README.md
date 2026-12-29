# Boot a Luma kernel in QEMU

This x86-64 example boots from a small BIOS disk image, writes
`Luma kernel ready` to the VGA screen and serial port, then halts with
interrupts disabled. It runs without a host OS. The compiler's
`linux-kernel` target supplies a freestanding object file. No Linux
source or Linux module is involved.

On Linux x86-64, install GNU Make, GNU binutils, Python 3 and
`qemu-system-x86_64`. From the repository root, run

```sh
make
make -C examples/mini_os test
make -C examples/mini_os run
```

Close the QEMU window to exit. On a machine without a graphical display,
run `make -C examples/mini_os serial` and press Ctrl+A then X to quit.
The test runs without a window. It checks the serial line, the character
and color of each VGA cell, and visible cyan pixels in the first row.

## Follow the boot process

1. The BIOS loads [boot.s](boot.s) at `0x7c00`. Its first 512 bytes end
   in the boot signature `55 aa`. A disk read error prints `E`.
2. The stub reads 16 sectors into `0x7e00`. [image.ld](image.ld) checks
   that all loaded sections fit there. The rest of the image is padding.
3. Page tables at `0x1000`, `0x2000` and `0x3000` map the first 2 MiB
   to the same physical addresses. The stub enters 64-bit mode, sets the
   stack pointer to `0x70000`, clears BSS and calls Luma's `main`.
4. [main.lm](src/main.lm) writes each ASCII character to COM1 and to
   a two-byte text cell at `0xb8000`. The low byte holds the character.
   The high byte holds the color.

## Try a change

Change `0x0b00` in `main.lm` to `0x0a00` and run the test. The serial
check still passes. The cell assertion in [boot_test.py](boot_test.py)
fails because it expects 11 in each high byte and now reads 10. Run the
windowed example to see green text, then restore `0x0b00` and retest.

Use this image only in an emulator. It assumes a BIOS with extended disk
reads and a VGA adapter. It has no interrupt handlers, memory allocator,
scheduler or userspace. Adding an interrupt table is a separate step
before enabling interrupts.
