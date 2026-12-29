# Boot a Luma kernel in QEMU

This x86-64 example boots from a small BIOS disk image, writes
`Luma kernel ready` to the VGA screen and serial port and animates a yellow spinner
with timer interrupts. It runs without a host OS. The compiler's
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
and color of each VGA cell, visible cyan pixels in the first row, a
reused page, an advancing clock and all four spinner frames.

## Follow the boot process

1. The BIOS loads [boot.s](boot.s) at `0x7c00`. Its first 512 bytes end
   in the boot signature `55 aa`. A disk read error prints `E`.
2. The stub reads 16 sectors into `0x7e00`. [image.ld](image.ld) checks
   that all loaded sections fit there. The rest of the image is padding.
3. Page tables at `0x1000`, `0x2000` and `0x3000` map the first 2 MiB
   to the same physical addresses. The stub enters 64-bit mode, sets the
   stack pointer to `0x70000`, clears BSS and installs 256 interrupt gates
   at `0x4000`. Interrupts stay disabled while Luma's `main` runs.
4. [pages.lm](src/pages.lm) manages sixteen 4 KiB frames from `0x40000`
   through `0x4ffff` using one bitmap. The boot test fills the pool, checks
   exhaustion, rejects invalid and duplicate frees, then checks that a
   reused page is zeroed without changing its neighbors. It reserves a
   page for the clock and stores its address at `0x5000`.
5. [main.lm](src/main.lm) remaps the interrupt controllers, unmasks only
   IRQ0 and configures the interval timer for about 20 ticks a second.
   It writes each ASCII character to COM1 and to a two-byte text cell at
   `0xb8000`. The low byte holds the character and the high byte its color.
6. Once `main` returns, the boot stub enables interrupts and waits with
   `hlt`. Vector 32 saves the volatile integer registers and calls Luma's
   `onTick`. The handler increments the clock, updates the second text
   row every four ticks and acknowledges the interrupt. The stub returns
   with `iretq`. Unexpected vectors or a failed page test print `!` on
   COM1 and halt.

## Try a change

Change `0x0b00` in `main.lm` to `0x0a00` and run the test. The serial
check still passes. The cell assertion in [boot_test.py](boot_test.py)
fails because it expects 11 in each high byte and now reads 10. Run the
windowed example to see green text, then restore `0x0b00` and retest.

Use this image only in an emulator. It assumes a BIOS with extended disk
reads and a VGA adapter. The fixed pool assumes that the
specified low memory is usable. It does not discover a physical memory
map or change page tables. Only the idle loop can be interrupted. To
schedule other code, first handle full CPU context, stack ownership and
floating-point state. The example has no scheduler or userspace.
