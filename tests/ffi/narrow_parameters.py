"""C callers can leave the high bits of narrow System V arguments unspecified."""

from pathlib import Path
import subprocess
import sys
import tempfile


def main(compiler):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / "args.lm").write_text("""
export "C" function skipFloat(a: f64, b: f32, c: f64): f64 { return c; }
export "C" function skip(unused: i16, x: i16): i64 { return x as i64; }
export "C" function checkArgs(a: i8, b: i16, c: i32, d: u8, e: i16, f: i32,
                              g: i16, h: i32, i: u32, j: bool): i64 {
    if (a != -128 || b != -32768 || c != -1000000) { return 1; }
    if (d != 240 || e != -32767 || f != -7) { return 2; }
    if (g != -777 || h != -90001 || i != 4000000000 || !j) { return 3; }
    return 0;
}

export "C" function process16(sample: i16, gain: i16, mix: i16, offset: i16): i16 {
    return ((sample *| gain) +| mix) -| offset;
}
""")
        (work / "caller.c").write_text("""
#include <stdint.h>
extern double skipFloat(double, float, double);
extern int64_t skip(int16_t, int16_t);
extern int64_t checkArgs(int8_t, int16_t, int32_t, uint8_t, int16_t, int32_t,
                         int16_t, int32_t, uint32_t, _Bool);
extern int16_t process16(int16_t, int16_t, int16_t, int16_t);
static int32_t clip(int32_t x) {
    return x < INT16_MIN ? INT16_MIN : x > INT16_MAX ? INT16_MAX : x;
}
static uint32_t seed = 1234;
static int16_t sample(void) {
    seed = seed * 1664525u + 1013904223u;
    return (int16_t)(seed >> 16);
}
int main(void) {
    if (skipFloat(0.0, 1.0f, -4.5) != -4.5) return 7;
    if (skip(42, -32768) != -32768) return 6;
    int result = checkArgs(-128, -32768, -1000000, 240, -32767, -7,
                           -777, -90001, 4000000000u, 1);
    if (result) return result;
    if (process16(-10859, 13132, -7698, -28222) != -4546) return 4;
    for (int i = 0; i < 1000000; ++i) {
        int16_t a = sample(), b = sample(), c = sample(), d = sample();
        if (i & 1) b %= 5;
        int32_t expected = clip(clip(clip((int32_t)a * b) + c) - d);
        if (process16(a, b, c, d) != expected) return 5;
    }
    return 0;
}
""")
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--obj", *flags, "args.lm", "-o", "args.o"],
                           cwd=work, check=True, stdout=subprocess.DEVNULL)
            subprocess.run(["cc", "-O3", "-no-pie", "caller.c", "args.o", "-o", "app"],
                           cwd=work, check=True)
            subprocess.run([work / "app"], check=True, timeout=10)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
