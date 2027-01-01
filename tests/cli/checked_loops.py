"""Compare generated remainders to Python and exercise recycled Linux vectors."""

from pathlib import Path
import subprocess
import sys
import tempfile


def run(compiler, folder, flags, source, expected):
    code = folder / "case.lm"
    exe = folder / "run"
    code.write_text(source)
    subprocess.run([compiler, "build", *flags, code, "-o", exe],
                   stdout=subprocess.DEVNULL, check=True, timeout=20)
    result = subprocess.run([exe], capture_output=True, timeout=10)
    if expected is None:
        assert result.returncode == 101 and b"integer overflow" in result.stderr, result
    else:
        assert result.returncode == 0 and result.stdout == expected, result


def residues():
    functions, calls, outputs = [], [], []
    for idx, (factor, divisor) in enumerate([
            (3, 7), (53, 65521), (211, 86028121), (511, 1024),
            (65537, 4294967297), (1, 1), (999983, 9223372036854775783)]):
        functions.append(f"""
function step{idx}(seed: i64): i64 {{
    let s = seed & 1048575;
    for (const i of 5..=105) {{
        s = (s * {factor} + i) % {divisor};
        s = (s ^ (s >> 3)) & 1048575;
    }}
    return s;
}}
""")
        for seed in (0, -1, 2, 1048574, 123456789):
            calls.append(f"println(step{idx}({seed}));")
            s = seed & 1048575
            for i in range(5, 106):
                s = (s * factor + i) % divisor
                s = (s ^ (s >> 3)) & 1048575
            outputs.append(f"{s}\n")
    return "".join(functions) + "function main() {\n" + "\n".join(calls) + "\n}", "".join(outputs).encode()


VECTORS = """
function fill(seed: i64) {
    let values = Vec<i64>.new();
    for (const i of 9..=65544) { values.push(i + seed); }
    assert(values.len() == 65536 && values[0] == 9 + seed && values[65535] == 65544 + seed);
    values.push(55);
    assert(values[65536] == 55);
}
function checkZeros() {
    let bytes = Vec<u8>.zeroed(524288);
    for (const i of 0..524288) { assert(bytes[i] == 0); }
    bytes[0] = 91;
}
function main() {
    for (const j of 0..5) { fill(j); checkZeros(); }
    let small = Vec<i16>.new();
    small.push(42);
    for (const i of 3..8200) { small.push(i as i16); }
    assert(small[0] == 42 && small[8197] == 8199);
    let empty = Vec<i64>.new();
    for (const i of 10..1) { empty.push(i); }
    assert(empty.len() == 0);
    println("ok");
}
"""


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        for flags in ([], ["--release", "--single-core"]):
            run(compiler, Path(tmp), flags, *residues())
            run(compiler, Path(tmp), flags, VECTORS, b"ok\n")
            for x, factor, y in [("i64.MAX", 3, 1), ("i64.MAX / 3", 3, 5)]:
                run(compiler, Path(tmp), flags, f"""
function step(x: i64, y: i64): i64 {{ return (x * {factor} + y) % 97; }}
function main() {{ println(step({x}, {y})); }}
""", None)
            run(compiler, Path(tmp), flags, """
function step(x: i64, y: i64): i64 { return (x * 41 + y) % 17; }
function main() { println(step(-7, 3)); }
""", b"-12\n")
    print("PASS checked remainders, traps and recycled vector storage")


if __name__ == "__main__":
    main()
