"""Run kernel expressions through a host C compiler and check the public ABI."""

import os
from pathlib import Path
import resource
import shlex
import signal
import subprocess as sp
import sys
import tempfile


SOURCE = """
extern "C" function nextValue(): i64;
extern "C" function pair(a: i64, b: i64): i64;
function join(a: i64, b: i64): i64 { return a * 100 + b; }
export "C" function ordered(skip: bool): i64 {
    unsafe {
        if (skip || nextValue() == 0) { return 0; }
        return join(pair(nextValue(), nextValue()), nextValue() * 10 + nextValue());
    }
}
export "C" function memory(p: i64, x: i64): i64 {
    unsafe {
        memWrite8(p, x as u8);
        memWrite16(p + 1, x as u16);
        memWrite32(p + 3, x as u32);
        memWrite(p + 7, x);
        let val = memRead(p + 7);
        memWrite(addrOf(val), val + (memRead32(p + 3) as i64));
        return val + (memRead16(p + 1) as i64) + (memRead8(p) as i64);
    }
}
export "C" function add(a: u8, b: u8): u8 { return a + b; }
export "C" function sub(a: i16, b: i16): i16 { return a - b; }
export "C" function mul(a: i64, b: i64): i64 { return a * b; }
export "C" function quot(a: i64, b: i64): i64 { return a / b; }
export "C" function rem(a: i64, b: i64): i64 { return a % b; }
export "C" function shift(a: i32, b: i64): i32 { return (a >> b) << b; }
export "C" function saturate(a: i8, b: i8): i8 { return a *| b; }
export "C" function wrap(a: u64): u64 { return (a +% u64.MAX) ^ (i64.MIN as u64); }
"""

DRIVER = """
#include <stdint.h>

static int64_t count;
int64_t nextValue(void) { return ++count; }
int64_t pair(int64_t a, int64_t b) { return a * 10 + b; }

int64_t ordered(_Bool);
int64_t memory(int64_t, int64_t);
uint8_t add(uint8_t, uint8_t);
int16_t sub(int16_t, int16_t);
int64_t mul(int64_t, int64_t);
int64_t quot(int64_t, int64_t);
int64_t rem(int64_t, int64_t);
int32_t shift(int32_t, int64_t);
int8_t saturate(int8_t, int8_t);
uint64_t wrap(uint64_t);

#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)
int main(int argc, char **argv) {
    unsigned char bytes[17] = {0};
    if (argc > 1) {
        switch (argv[1][0]) {
        case 'a': CHECK(add(255, 1) == 0); break;
        case 's': CHECK(sub(INT16_MIN, 1) == INT16_MAX); break;
        case 'm': CHECK(mul(INT64_MAX, 2) == -2); break;
        case 'q': CHECK(quot(INT64_MIN, -1) == INT64_MIN); break;
        case 'z': quot(1, 0); break;
        case 'n': shift(1, -1); break;
        case 'w': shift(1, 32); break;
        default: return 1;
        }
        return 0;
    }
    CHECK(ordered(1) == 0 && count == 0);
    CHECK(ordered(0) == 2345 && count == 5);
    CHECK(memory((intptr_t)&bytes[1], 0x100020304LL) == 0x100020304LL + 0x20304 + 0x304 + 4);
    CHECK(bytes[0] == 0 && bytes[1] == 4 && bytes[16] == 0);
    CHECK(add(200, 55) == 255 && sub(-300, 5) == -305 && mul(-8, 6) == -48);
    CHECK(quot(-17, 8) == -2 && rem(-17, 8) == -1 && rem(INT64_MIN, -1) == 0);
    CHECK(shift(-7, 2) == -8 && saturate(100, -2) == INT8_MIN);
    CHECK(wrap(0) == INT64_MAX);
    return 0;
}
"""


def main():
    default = Path(__file__).resolve().parents[2] / "build/luma"
    luma = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ.get("LUMA", default)).resolve()
    cc = shlex.split(os.environ.get("CC", "cc"))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        (path / "expr.lm").write_text(SOURCE)
        (path / "probe.c").write_text(DRIVER)
        for flags in [[], ["--no-overflow-checks"]]:
            sp.run([luma, "build", "expr.lm", "--release", "--target", "linux-kernel-c",
                    *flags, "-o", "expr.c"], cwd=tmp, check=True, stdout=sp.DEVNULL, timeout=10)
            sp.run([*cc, "-O2", "-std=gnu11", "-ffreestanding", "-Wall", "-Wextra", "-Werror",
                    "expr.c", "probe.c", "-o", "probe"], cwd=tmp, check=True, timeout=20)
            sp.run(["./probe"], cwd=tmp, check=True, timeout=5)
            for case in ["add", "sub", "mul", "quot", "zero", "negative", "width"]:
                rc = sp.run(["./probe", case], cwd=tmp, timeout=5).returncode
                if flags and case in {"add", "sub", "mul", "quot"}:
                    assert rc == 0, (flags, case, rc)
                else:
                    assert rc in {-signal.SIGILL, -signal.SIGTRAP}, (flags, case, rc)


if __name__ == "__main__":
    main()
