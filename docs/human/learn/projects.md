# Debug three small changes

Each exercise uses a copy of a real example. The practice directory
contains one deliberately broken service rule and two new acceptance
tests. You can do the exercises in any order.

Use the same shell as [the first lesson](README.md#set-up-a-practice-directory).
If you're starting here, run these commands from the repository root
on Linux x86-64.

```sh
make
export PATH="$PWD/build:$PATH"
export LESSONS="$(mktemp -d)/practice"
python3 examples/learn/check.py --prepare "$LESSONS"
```

The test runner creates a fresh directory and refuses to replace one
that already exists. Follow the paths under `$LESSONS` for edits.
The links below lead to the original examples for comparison.

## A service fails at the threshold

The [Healthcheck](../../../examples/healthcheck/) worker must finish at
least five jobs per window. The counter advances from 11 to 16 and the
service reports a failure. Reproduce the problem without starting a server.

```sh
cd "$LESSONS/healthcheck"
luma test
```

1. Find the failed test, `counterChanges`, in `tests/basic.lm`. It tests
   both the measured change and the policy applied to that change.
2. Read `progress` in `src/rules.lm`. For 11 and 16, the second value is
   larger, so the function returns `ok(5)`. Follow those five jobs into
   `assess("heartbeat", 5, 5)`.
3. Check what happens at four, five and six. Only four is below the minimum.
   In your copy, the condition also rejects equality.

**Repair.** In the heartbeat branch of `assess`, replace
`value <= threshold` with `value < threshold`. Keep both assertions.
Then run the tests and validate a sample configuration.

```sh
luma test
luma run -- --check sample.conf
```

Look for `3 passed` and `valid config, 4 checks`. The configuration check
doesn't read worker state. Try the [stalled worker demo](../../../examples/healthcheck/README.md#build-and-try-it)
to see how a failed check looks in a report.

## Keep 50 chat messages

Install GTK 3 development files, a C compiler, pkg-config, GNU Make and
coreutils. For headless tests also install Xvfb and xauth. The
[local chat](../../../examples/chat/) needs no account or network access.

```sh
cd "$LESSONS/chat"
xvfb-run -a make LUMA="$(command -v luma)" test
```

On a graphical Linux desktop you can omit `xvfb-run -a`. The new test
in `checkComposer` fails with `assertion failed`.

1. In `main.lm`, look at the final assertion of `checkComposer`. Why
   should 50 messages occupy 51 lines?
2. Follow the button click to `chatSend`. Each message ends with a newline,
   leaving one empty line at the end of the GTK buffer.
3. The code checks when to trim and calculates how many lines to discard.
   A change to just one of these expressions would make them disagree.

**Repair.** In `chatSend`, change `lines > 201` to `lines > 51` and
`lines - 201` to `lines - 51`. Keep the assertion at 51. Repeat the command
and look for `Chat self-test passed`. That test also sends Thai and Japanese
messages and an emoji. To open the window on your desktop, run
`make LUMA="$(command -v luma)" run`.

## Make the kernel spinner green

Use the [standalone kernel](../../../examples/mini_os/) in QEMU. Install
GNU Make, GNU binutils, coreutils and `qemu-system-x86_64`. This exercise
boots a temporary BIOS image in an emulator with networking disabled.

```sh
cd "$LESSONS/mini_os"
make LUMA="$(command -v luma)" test
```

1. Look for `('spinner color', 14)`. By this point the serial message,
   title cells and first row of pixels have already passed.
2. In `boot_test.py`, `check_clock` samples the VGA cell at `0xb80a0`.
   The first byte is the spinner character. The second is its color.
3. Find that address in `src/main.lm`. The interrupt handler combines
   the character with `0x0e00`. The high byte is 14, which encodes yellow.
   The new test expects 10 for light green.

**Repair.** Change only the spinner constant from `0x0e00` to `0x0a00`.
Leave the title color and timer logic in place. Repeat the test.
A successful run exits with status zero after checking all four spinner
characters. Use `make LUMA="$(command -v luma)" run` to see it in a
QEMU window. Close the window when you're done.

## Make a contribution

Choose a small change in a fresh checkout. Reproduce the behavior with
a test, implement the change and run both the focused test and `make test`.
Include the command, observed behavior and result in your pull request.
For a guide correction, include the first command or sentence that left
you unsure what to do. The deliberate failures belong only in the practice
copies.
