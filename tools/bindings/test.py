"""Check native calls and portable declarations against the target C ABI."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

from header import PORTABLE

HERE = Path(__file__).resolve().parent


def exercise(root, args):
    def generate(header, *options, reject=False):
        result = subprocess.run([sys.executable, HERE / "header.py", "--clang", args.clang,
                                 header, *options], capture_output=True, text=True, timeout=65)
        if reject:
            assert result.returncode != 0 and not result.stdout, result
            return result.stderr
        assert result.returncode == 0, result.stderr
        return result.stdout

    def run(source, implementation, expected, *flags):
        obj = root / "ffi.o"
        app = root / "main.lm"
        app.write_text(source)
        subprocess.run([args.cc, "-std=c11", "-O2", *flags, "-c", implementation, "-o", obj], check=True)
        for mode in ([], ["--release"]):
            binary = root / "app"
            subprocess.run([args.luma, "build", *mode, app, "--link", obj, "-o", binary],
                           timeout=30, check=True)
            assert subprocess.check_output([binary], timeout=3, text=True) == expected

    sample = generate(HERE / "example.h")
    assert 'function sumBytes(bytes: ptr, size: u64): u64;' in sample, sample
    run(sample + (HERE / "caller.lm").read_text(), HERE / "example.c", "261\n")

    portable = root / "portable.h"
    portable.write_text("""
        #include <stddef.h>
        #include <stdint.h>
        unsigned long amount(long value, size_t count, uint64_t address);
        void *getptr(void);
        void takeBytes(const unsigned char *bytes);
        typedef struct Hidden *Handle;
        Handle getHandle(void);
        int readArray(int values[]);
        double unsupported(float number);
    """)
    native = generate(portable)
    assert "function getptr(): ptr;" in native
    assert "function takeBytes(bytes: ptr): void;" in native
    assert "function getHandle(): ptr;" in native
    assert "function readArray(values: ptr): i32;" in native
    packet = HERE.parents[1] / "tests/ffi/packet"
    for target in PORTABLE:
        options = ("--portable", target)
        width = 32 if target.startswith("windows-") else 64
        result = generate(portable, *options, "--only", "amount")
        assert f"function amount(value: i{width}, count: u64, address: u64): u{width};" in result, result
        errors = generate(portable, *options, "--only", "unsupported", reject=True)
        assert "unsupported:" in errors
        for name in ("getptr", "takeBytes", "getHandle", "readArray"):
            errors = generate(portable, *options, "--only", name, reject=True)
            assert f"{name}: portable pointer" in errors, errors
        declaration = generate(packet / "packet.h", *options, "--only", "invoke")
        assert declaration.splitlines()[1] in (packet / "packet.lm").read_text().splitlines()

    includes = root / "my headers"
    includes.mkdir()
    (includes / "types.h").write_text("""
        #include <stdint.h>
        typedef int64_t Amount;
        typedef struct Hidden Hidden;
        int unrelated(int data);
        int skip(const char *, ...);
    """)
    header = root / "api.h"
    header.write_text("""
        #include <types.h>
        extern Amount sum(int8_t first, uint16_t second, int32_t, unsigned int);
        Amount sum(int8_t, uint16_t, int32_t, unsigned int);
        double blend(float, double);
        void nothing(void);
        const Hidden *getObject(void);
        unsigned long sixteen(int,int,int,int,int,int,int,int,int,int,int,int,int,int,int,int);
        #ifdef EXTRA
        long long number(unsigned long long, unsigned char);
        #endif
    """)
    generated = generate(header, "-I", includes, "-DEXTRA")
    assert generated.count("function sum(") == 1, generated
    assert "function getObject(): ptr;" in generated
    assert "function number(arg0: u64, arg1: u8): i64;" in generated
    assert "unrelated" not in generated and "skip(" not in generated
    assert "missing" in generate(header, "-I", includes, "--only", "unrelated", reject=True)
    output = root / "review.lm"
    generate(header, "-I", includes, "--only", "blend", "-o", output)
    selected = output.read_text()
    assert selected.count("function ") == 1 and "function blend(" in selected
    generate(header, "-I", includes, "-o", output, reject=True)
    assert output.read_text() == selected

    implementation = root / "api.c"
    implementation.write_text("""
        #include "api.h"
        int64_t sum(int8_t a, uint16_t b, int32_t c, unsigned int d) {
            return (int64_t)a + b + c + d;
        }
        double blend(float a, double b) { return a + b; }
        void nothing(void) {}
        const Hidden *getObject(void) { return 0; }
        unsigned long sixteen(int a,int b,int c,int d,int e,int f,int g,int h,
                              int i,int j,int k,int l,int m,int n,int o,int p) {
            return a + h + i + p;
        }
        long long number(unsigned long long a, unsigned char b) { return a - b; }
    """)
    run(generated + """
        function main() {
            unsafe {
                assert(sum(-8, 65535, -5, 42) == 65564);
                assert(blend(1.5 as f32, 2.25) == 3.75);
                nothing();
                assert(getObject() == 0);
                assert(sixteen(1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16) == 34);
                assert(number(1000, 250) == 750);
                println("ok");
            }
        }
    """, implementation, "ok\n", "-I", includes, "-DEXTRA")

    invalid = root / "unsupported.h"
    invalid.write_text("""
        struct Value { int x; };
        typedef void (*Method)(int);
        int good(void);
        void old();
        void many(int n, ...);
        long double wide(double x);
        int byValue(struct Value value);
        int callback(Method handler);
        static inline int onlyHere(void) { return 1; }
        int otherABI(int x) __attribute__((ms_abi));
        int renamed(void) __asm__("different");
        extern int variable;
        int fn(int n);
        int tooMany(int,int,int,int,int,int,int,int,int,int,int,int,int,int,int,int,int);
    """)
    draft = root / "unsupported.lm"
    errors = generate(invalid, "-o", draft, reject=True)
    assert not draft.exists()
    for name in ("old", "many", "wide", "byValue", "callback", "onlyHere", "otherABI",
                 "renamed", "variable", "fn", "tooMany"):
        assert f"{name}:" in errors, errors
    assert "function good(): i32;" in generate(invalid, "--only", "good")
    invalid.write_text("int broken(\n")
    generate(invalid, reject=True)
    print("PASS native calls, portable C prototypes and unsupported declarations")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clang", default="clang")
    parser.add_argument("--cc", default="cc")
    parser.add_argument("--luma", default=str(HERE.parents[1] / "build/luma"))
    with tempfile.TemporaryDirectory() as tmp:
        exercise(Path(tmp), parser.parse_args())
