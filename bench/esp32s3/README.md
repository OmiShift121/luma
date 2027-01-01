# ESP32-S3 audio benchmark

[The Luma function](main/audio.lm) applies integer gain, mixes a second
sample and corrects an offset. Each step clips to the signed 16-bit range.
One ESP-IDF image measures five versions with the same inputs and call ABI.

| Function | Implementation |
| --- | --- |
| `process16` | Luma with `--target esp32s3-c` and Xtensa CLAMPS |
| `portable16` | The same Luma code through the portable GNU C backend |
| `c_clamp` | C with 32-bit intermediates and explicit limits |
| `c_overflow` | C with GCC overflow builtins |
| `c_asm` | C with hand-written inline Xtensa CLAMPS |

The Luma compiler generates the two components from one source file.
ESP-IDF provides startup, USB console and timing. All five implementations
use Xtensa GCC at `-O3` without link-time optimization. Both Luma builds
keep overflow checks enabled.

## Results on the ESP32-S3

All three RAM loads on an ESP32-S3 revision 0.2 at 240 MHz gave the
same medians. The [raw cycle counts](cycles.csv) include every trial. The checksum was 500000 in
each implementation. The build used ESP-IDF 5.5.5 and Xtensa GCC 14.2.0.

| Implementation | Median cycles for 2,048 samples | Cycles per sample |
| --- | ---: | ---: |
| Luma for ESP32-S3 | 53,251 | 26.001 |
| C with inline Xtensa assembly | 53,251 | 26.001 |
| C with explicit limits | 65,539 | 32.001 |
| C with overflow builtins | 78,166 | 38.167 |
| Portable Luma | 80,391 | 39.253 |

For this operation the S3 backend used 33.76% fewer cycles than portable
Luma and 18.75% fewer than C with explicit limits. Hand-tuned C and Luma
compiled to the same instructions. The S3 backend uses a 32-bit
intermediate, clips it with CLAMPS and communicates the resulting range to
GCC so it can omit sign extensions between stages.

## Build and run in RAM

Use an ESP32-S3 with its USB Serial/JTAG port, the full Luma development
compiler, ESP-IDF 5.5 and esptool 4.x. From a terminal with the ESP-IDF
environment active, run these commands at the repository root.

```sh
make
export PATH="$PWD/build:$PATH"
work=$(mktemp -d)
IDF_TARGET=esp32s3 idf.py -C bench/esp32s3 -B "$work/build" -D SDKCONFIG="$work/sdkconfig" build
python3 bench/esp32s3/run.py --port /dev/ttyACM0 "$work/build/luma_s3.bin"
```

Use the board's actual port. The last command resets the board and runs the
image from RAM. It interrupts the current application. The benchmark does
not need to write flash. Press reset after measuring to boot the installed
firmware. Close other serial monitors before starting.

## How to read the measurements

The device checks all 65,536 input pairs for each signed 8-bit operation,
64 signed 16-bit edge pairs per operation and the output of every sample in
all five implementations. The runner requires the device's success marker.
It reports median CPU cycles per sample across 35 trials. Each trial uses
2,048 precomputed samples. The order rotates so that every function runs
first seven times. Timings include the shared input loads, indirect call
and checksum accumulation. The checks, random input generation and USB
output run outside the timed interval.

The workload uses full-range 16-bit inputs and integer gains from -4 to 4.
Clipping is frequent. These results cover this specific scalar operation.
Block processing, other distributions and peripherals need separate tests.
