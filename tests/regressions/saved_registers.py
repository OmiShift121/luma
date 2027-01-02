#!/usr/bin/env python3
"""Values that a function keeps in registers while it calls another one.

Every caller holds up to 12 whole and 14 floating-point values, calls a random function and checks them
afterwards, so a callee that does not save and restore each register it uses is found. The callees differ
in how many values they keep themselves, in the size of their frame, and in how they end: by running on, by
returning from a loop, by an error that is caught, or by calling themselves.

Usage: saved_registers.py LUMA [SEED] [FUNCTIONS] [TARGET [RUNNER...]]
"""
import random
import subprocess
import sys
import tempfile
from pathlib import Path


def function(r, n):
    """-> Luma source and a Python function with the same result"""
    ints, floats = r.randrange(0, 14), r.randrange(0, 12)
    array = r.choice((0, 0, 3, 40, 700))
    end = r.choice(("plain", "loop", "error", "again", "again first"))
    k = [r.randrange(1, 1000) for _ in range(ints)]
    m = [r.randrange(1, 1000) for _ in range(floats)]
    b = [f"function f{n}(a: i64, x: f64): i64 {{"]
    if end == "again first":
        b.append("if (a <= 0) { return a; }")
    b += [f"let v{i} = a + {c};" for i, c in enumerate(k)]
    b += [f"let w{i} = x + {c}.5;" for i, c in enumerate(m)]
    if array:
        b.append(f"let t: i64[{array}] = [0; {array}]; t[{array - 1}] = a * 2;")
    b.append("let s: i64 = helper(a); let z = half(x);")
    b.append("for (let i: i64 = 0; i < 3; i += 1) {")
    b += [f"v{i} += helper(i);" for i in range(ints)]
    b += [f"w{i} += half(1.0);" for i in range(floats)]
    if end == "loop":
        b.append("if (i == 2 && a > 4) { return s + 7; }")
    b.append("}")
    if end == "error":
        b.append("try { s += fails(a)?; } catch (e) { s += e; }")
    b += [f"s += v{i};" for i in range(ints)]
    b += [f"z += w{i};" for i in range(floats)]
    if array:
        b.append(f"s += t[{array - 1}];")
    b.append("s += (z * 2.0) as i64;")
    b.append(f"if (a > 3) {{ return f{n}(a - 4, x); }} return s; }}" if end.startswith("again") else "return s; }")

    def run(a, x):
        if end == "again first" and a <= 0:
            return a
        s, z = a * 3 + 1, x / 2
        if end == "loop" and a > 4:
            return s + 7
        if end == "error":
            s += 5 if a % 2 else a
        s += sum(a + c + 1 + 4 + 7 for c in k)
        z += sum(x + c + 0.5 + 1.5 for c in m)
        if array:
            s += a * 2
        if end.startswith("again") and a > 3:
            return run(a - 4, x)
        return s + int(z * 2)
    return "\n".join(b), run


def caller(r, n):
    ints, floats = r.randrange(1, 13), r.randrange(1, 15)
    b = [f"function call{n}(a: i64, x: f64): i64 {{"]
    b += [f"const k{i} = a * {i + 3};" for i in range(ints)] + [f"const g{i} = x + {i}.25;" for i in range(floats)]
    b.append(f"const r = f{n}(a, x); let bad: i64 = 0;")
    b += [f"if (k{i} != a * {i + 3}) {{ bad += 1; }}" for i in range(ints)] + [f"if (g{i} != x + {i}.25) {{ bad += 1; }}" for i in range(floats)]
    b.append('if (bad > 0) { println("call%d loses values: " + bad.toString()); } return r; }' % n)
    return "\n".join(b)


def main():
    luma = str(Path(sys.argv[1]).resolve())
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    count = int(sys.argv[3]) if len(sys.argv) > 3 else 150
    target, runner = sys.argv[4:5], sys.argv[5:]
    r = random.Random(seed)
    made = [function(r, n) for n in range(count)]
    args = [(a, x) for a in (-3, 0, 1, 4, 9, 30) for x in (0.0, 2.0, 7.0)]
    source = ("function helper(a: i64): i64 { let s: i64 = 1; for (let i = 0; i < 3; i += 1) { s += a; } return s; }\n"
              "function half(x: f64): f64 { return x / 2.0; }\n"
              "function fails(a: i64): Result<i64, i64> { if (a % 2 != 0) { return err(5); } return ok(a); }\n" + "\n".join(f for f, _ in made) +
              "\n" + "\n".join(caller(r, n) for n in range(count)) + "\nfunction test(a: i64, x: f64) {\n" +
              "".join(f"println(call{n}(a, x));\n" for n in range(count)) + "}\nfunction main() {\n" +
              "".join(f"test({a}, {x});\n" for a, x in args) + "}\n")
    want = [str(run(a, x)) for a, x in args for _, run in made]
    with tempfile.TemporaryDirectory(prefix="luma-saved-") as d:
        src = Path(d, "t.lm")
        src.write_text(source)
        for mode in ([], ["--release"]):
            out = Path(d, f"t{len(mode)}")
            b = subprocess.run([luma, "build", str(src), "-o", str(out), *(["--target", *target] if target else []), *mode], capture_output=True, text=True)
            if b.returncode:
                sys.exit(f"saved_registers: does not compile\n{b.stdout}{b.stderr}"[:2000])
            got = subprocess.run([*runner, str(out)], capture_output=True, text=True, timeout=60)
            lines = got.stdout.splitlines()
            if got.returncode or lines != want:
                k = next((i for i, (g, w) in enumerate(zip(lines, want)) if g != w), min(len(lines), len(want)))
                sys.exit(f"saved_registers: FAIL seed {seed} {mode} exit {got.returncode} at {k}: f{k % count}{args[k // count] if k < len(want) else ''} "
                         f"gives {lines[k:k + 1]}, not {want[k:k + 1]}\n{got.stderr[:300]}")
    print(f"saved_registers: PASS ({count} functions, {len(args)} calls each, debug and release)")


if __name__ == "__main__":
    main()
