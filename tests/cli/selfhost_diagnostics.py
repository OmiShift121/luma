"""Compare diagnostic and safety rejections and exercise nearby valid programs."""

import argparse
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def compile_case(compiler, work, src, mode, expected=None, *, detailed=False):
    exe = work / "app"
    exe.unlink(missing_ok=True)
    flags = ["--release", "-o", exe] if mode == "build" else []
    result = subprocess.run([compiler, mode, src, *flags], cwd=work,
                            capture_output=True, text=True, timeout=10)
    if expected is not None:
        assert result.returncode == 0, (src, result)
        assert "error[" not in result.stdout + result.stderr, (src, result)
        if mode == "build":
            assert subprocess.check_output([exe], cwd=work, timeout=5) == expected, src
        return None
    assert result.returncode == 1 and not exe.exists(), (src, result)
    log = result.stdout + result.stderr
    error = re.search(r"^error\[(E\d{4})\]: (.+)$", log, re.M)
    assert error, (src, result)
    if not detailed:
        return error[1]
    # Require the first error's site, even when no full compiler is available.
    site = re.match(r"\n  --> (.+):([1-9]\d*):([1-9]\d*)\n", log[error.end():])
    assert site, (src, result)
    return error[1], error[2], Path(site[1]), int(site[2]), int(site[3])


def compare_fixtures(compiler, full, work):
    fixtures = [src for folder in ("diagnostics", "safety")
                for src in sorted((ROOT / "tests" / folder).glob("*_fail.lm"))]
    assert fixtures
    for src in fixtures:
        first = None
        for mode in ("check", "build"):
            actual = compile_case(compiler, work, src, mode, detailed=True)
            assert actual[2].is_file(), (src, actual)
            if first:
                assert first == actual, (src, mode, first, actual)
            first = actual
            if full:
                reference = compile_case(full, work, src, mode, detailed=True)
                assert actual == reference, (src, mode, reference, actual)
    print(f"Check and release rejected {len(fixtures)} negative fixtures" +
          (" with matching first error codes, messages and file locations" if full else ""))


def retry_diagnostics(compiler, work):
    # The first arena runs out of generic metadata inside a print argument.
    # No diagnostic from that abandoned parse should reach the caller.
    fixture = ROOT / "tests/run/functional.lm"
    src = work / "retry.lm"
    for mode in ("check", "build"):
        compile_case(compiler, work, fixture, mode, fixture.with_suffix(".out").read_bytes())
        src.write_text(fixture.read_text() + "\nfunction invalid() { println(println(12)); }\n")
        assert compile_case(compiler, work, src, mode) == "E0401"


def batch_sites(compiler, work):
    # The longer name pushes the file table into the usual string literal area.
    files = [work / "short.lm", work / ("x" * 210 + ".lm")]
    for src in files:
        src.write_text('const bad: i64 = "text";\n')
    requests = files + files[::-1]
    result = subprocess.run([compiler, "check", "--batch"], cwd=work, text=True,
                            input="".join(f"{src}\n" for src in requests),
                            capture_output=True, check=True, timeout=10)
    locations = [line for line in result.stdout.splitlines() if line.startswith("  --> ")]
    assert locations == [f"  --> {src}:1:7" for src in requests], result


def variants(compiler, work, full=False):
    src = work / "case.lm"

    def check(source, code=None, output=b"", *, site=None):
        src.write_text(source + "\n")
        for mode in ("check", "build"):
            actual = compile_case(compiler, work, src, mode, None if code else output,
                                  detailed=site is not None)
            if site:
                assert actual[2:] == site, (mode, source, site, actual)
                actual = actual[0]
            assert actual == code, (mode, source, code, actual)

    for op in ("<", "<=", ">", ">=", "&&", "||"):
        check(f'const s = "cat"; println("dog" {op} s);', "E0401")
    check('const s = "dog"; println("dog" == s && s != "cat");', output=b"true\n")

    for body in (
        "println(s.len());",
        "if (s == null) { println(s.len()); }",
        "if (s != null) { s = null; println(s.len()); }",
        "if (s != null) { println(s.len()); } println(s.len());",
        "if (s != null || s.len() == 3) { return; }",
        "if (s != null && s.len() > 0 || true) { println(s.len()); }",
        "if (s != null) { let s: str? = null; println(s.len()); }",
    ):
        check(f'function main() {{ let s: str? = "abc"; {body} }}', "E0401")
    check("function main() { let s: str? = null; println(s.len()); }", "E0401")
    check("""
function size(s: str?, t: str?): i64 {
    if (null == s || t == null || s.len() == 0) { return 0; }
    return s.len() + t.len();
}
function main() {
    println(size(null, "x"));
    println(size("abc", "d"));
    let s: str? = "abc";
    if (null != (s) && s.len() == 3) { println(s.len()); }
    if (s == null) { return; } else { println(s.len()); }
    while (s != null) { println(s.len()); s = null; }
    println((s ?? "hi").len());
}""", output=b"0\n4\n3\n3\n3\n2\n")

    check("const x: f32 = 1.0 as f64;", "E0401")
    check("const x: f32 = 1.0 + 2.0;", "E0401")
    check("const x: f32 = 1.0; const y = 2.0; println(x + y);", "E0401")
    check("const x: f32 = 1.0; const y = 2.0; println(y < x);", "E0401")
    check("let x: f32 = 1.0; const y = 2.0; x += y;", "E0401")
    check("function f(x: f32) {} function main() { const y = 1.0; f(y); }", "E0401")
    check("function f(): f32 { return 1.0 as f64; } function main() {}", "E0401")
    check("const x: f32 = 1.0; const y = 2.0; println((x as f64) + y);", output=b"3\n")

    check("const x: u8 = 256; println(x);", "E0402")
    check("const x: i8 = -129; println(x);", "E0402", site=(src, 1, 16))
    check("const x: i8 =\n (-129);", "E0402", site=(src, 2, 4))
    check("const x: u8 = 255; println(x);", output=b"255\n")
    check("let x: u8 = 1; x /= -1;", "E0402")
    check("let a: u8[2] = [8; 2]; a[0] += -1;", "E0402")
    check("let x: i8 = 16; let y: i64 = 1152921504606846976; x *= y;", "E0401")
    check("let x: u8 = 1; x >>= true;", "E0401")
    check("let x = i8.MAX; println(x + 18446744073709551615);", "E0402")
    check("let x: i8 = 18446744073709551615; println(x);", "E0402")
    check("let x: u8 = 255; x >>= 1; x &= 15; x ^= 5; x |= 32; println(x);", output=b"42\n")
    check("println(-(9223372036854775808));", output=b"-9223372036854775808\n")
    params = ", ".join(f"a{i}: i64" for i in range(17))
    check(f"function many({params}) {{}} function main() {{}}")

    vectors = """
function grow(mut a: Vec<i64>, b: readonly i64[]) { a.push(b.len()); }
function reset(b: readonly i64[], mut a: Vec<i64>) { a = Vec<i64>.new(); a.push(b.len()); }
function size(b: readonly i64[], n: i64) { println(b.len() + n); }
function push(mut a: Vec<i64>): i64 { a.push(0); return a.len(); }
function main() {
    let a = Vec<i64>.new();
    let b = Vec<i64>.new();
    b.push(5);
"""
    for call, column in (("grow(a, a);", 9), ("reset(a, a);", 7), ("size(a, 2 * push(a));", 6)):
        check(vectors + call + "}", "E0205", site=(src, vectors.count("\n") + 1, column))
    check(vectors + "grow(a, b); reset(b, a); size(a, 2 * push(b)); }", output=b"5\n")

    # Test individual functions so an earlier diagnostic cannot hide a later regression.
    sync = (ROOT / "tests/diagnostics/sync_lifetime_fail.lm").read_text()
    header, *functions, _ = re.split(r"(?=^function )", sync, flags=re.M)
    for function in functions:
        check(header + function + "function main() {}", "E0204")
    check(header + """function main() {
        const n = sync.atomicNew(0);
        if (true) { sync.atomicFree(n); } else { sync.atomicFree(n); }
    }""")

    version = (ROOT / "VERSION").read_text().strip()
    major, minor, patch = map(int, version.split("."))
    for requirement in (f"{major + 1}.0.0", f"v{major}.{minor + 1}", f">={major}.{minor}.{patch + 1}"):
        check(f'@luma("{requirement}")\nprintln(1);', "E0502")
    for requirement in (version, f">={major}.{minor}", "v0.0.0"):
        check(f'@luma("{requirement}") println(1);', output=b"1\n")
    check('// @luma("99.0")\nprintln("@luma");', output=b"@luma\n")

    module = work / "module.lm"
    module.unlink(missing_ok=True)
    entry = 'import { one } from "./module";\nprintln(one());'
    declaration = 'export function one(): i64 { return 1; }'
    check(entry, "E0305")
    module.write_text(declaration)
    check(entry, output=b"1\n")
    check('import { one as local } from "./module"; function local() {} function main() {}', "E0202")
    check('import { one as local } from "./module"; println(local());', output=b"1\n")
    module.write_text("println(2);\n" + declaration)
    check(entry, "E0002")
    module.write_text('import { two } from "./inner";\n' + declaration)
    inner = work / "inner.lm"
    inner.unlink(missing_ok=True)
    check(entry, "E0305", site=(module, 1, 21))
    inner.write_text('export function two(): i64 { return 2; }\nprintln(2);')
    check(entry, "E0002", site=(inner, 2, 1))
    inner.write_text(f'@luma("{major + 1}.0.0")\nexport function two(): i64 {{ return 2; }}')
    check(entry, "E0502", site=(inner, 1, 7))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--full", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        if args.full:
            variants(args.full.resolve(), work, full=True)
        compare_fixtures(args.compiler.resolve(), args.full and args.full.resolve(), work)
        retry_diagnostics(args.compiler.resolve(), work)
        batch_sites(args.compiler.resolve(), work)
        variants(args.compiler.resolve(), work)
