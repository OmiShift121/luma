"""Linux x86-64 formatter, descriptor I/O and companion language server checks."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def test_templates(work, compiler, full):
    raw = (b'function main() {\n'
           b'    println(`  one  \r\n  two  \r\n\r\n  three  `+"!");\n'
           b'    println(`${"}" + `a=b`}`);\n'
           b'    println(`x${1+/* } ` */ 2} a=b`);\n'
           b'    println(`x${1+// } `\n2} a=b`);\n'
           b'}\n')
    expected = raw.replace(b'`+"!"', b'` + "!"')

    def fmt(data):
        return subprocess.check_output([compiler, "fmt", "--stdin"], input=data, cwd=work, timeout=10)

    formatted = fmt(raw)
    assert formatted == expected, (compiler, formatted)
    assert fmt(formatted) == formatted, compiler
    if full:
        source, binary = work / "templates.lm", work / "templates"
        for program in (raw, formatted):
            source.write_bytes(program)
            binary.unlink(missing_ok=True)
            subprocess.run([full, "build", source, "-o", binary], cwd=work, check=True,
                           timeout=10, stdout=subprocess.DEVNULL)
            output = subprocess.check_output([binary], cwd=work, timeout=5)
            assert output == b"  one  \r\n  two  \r\n\r\n  three  !\n}a=b\nx3 a=b\nx3 a=b\n", output


def test_commands(work, compiler, full):
    def run(*args, data=b"", status=0, stdout=subprocess.PIPE):
        result = subprocess.run([compiler, *args], cwd=work, input=data, stdout=stdout,
                                stderr=subprocess.PIPE, env={"PATH": str(work)}, timeout=10)
        assert result.returncode == status, result
        return result

    for command in ("fmt", "lsp"):
        usage = f"Usage: luma {command}".encode()
        assert usage in run("help", command).stdout
        # Help must work before a sibling compiler is installed.
        for flag in ("-h", "--help"):
            assert usage in run(command, flag).stdout
            if full:
                assert usage in subprocess.check_output([full, command, flag], cwd=work,
                                                        input=b"", timeout=10)

    raw = b'function  f(x:i64):i64{\r\nif(x==0){\nx+=1; // }\n}\nreturn x;\n}\n'
    formatted = b'function f(x: i64): i64 {\n    if (x == 0) {\n        x += 1; // }\n    }\n    return x;\n}\n'
    first, second = work / "first file.lm", work / "$(unused).lm"
    first.write_bytes(raw)
    second.write_bytes(b'let x=1;\n')
    for flags in (["--bad"], ["--check", "--stdout"], ["--stdin"], ["--stdin", "--check"]):
        result = run("fmt", first, *flags, status=2)
        assert not result.stdout and result.stderr and first.read_bytes() == raw, result
    result = run("fmt", first, "--check", second, status=1)
    assert result.stderr == f"needs formatting: {first}\nneeds formatting: {second}\n".encode()
    assert run("fmt", first, second, "--stdout").stdout == formatted + b"let x = 1;\n"
    assert first.read_bytes() == raw and second.read_bytes() == b'let x=1;\n'
    assert run("fmt", "--stdin", data=raw).stdout == formatted
    run("fmt", first, second)
    assert first.read_bytes() == formatted and second.read_bytes() == b"let x = 1;\n"
    run("fmt", "--check", first, second)
    run("fmt", status=1)
    (work / "luma.toml").write_text('[package]\nname = "editor"\n')
    assert run("fmt", "--check", status=1).stderr.count(b"src/main.lm") == 1
    (work / "src").mkdir()
    main = work / "src/main.lm"
    main.write_bytes(raw)
    run("fmt")
    assert main.read_bytes() == formatted

    # Multiple pipe reads and writes, with NUL, UTF-8 and non-UTF-8 input.
    text = b"//" + bytes([0, 226, 152, 131, 255]) * 30000
    assert run("fmt", "--stdin", data=text).stdout == text + b"\n"
    with open("/dev/full", "wb") as sink:
        assert b"stdout" in run("fmt", "--stdin", data=raw, status=1, stdout=sink).stderr

    # No full compiler installed. The search must ignore cwd and PATH.
    (work / "luma").symlink_to(shutil.which("true"))
    sibling = compiler.with_name("luma")
    for kind in ("missing", "symlink", "hardlink"):
        if kind == "symlink":
            sibling.symlink_to(compiler)
        if kind == "hardlink":
            sibling.hardlink_to(compiler)
        failed = run("lsp", status=1)
        assert not failed.stdout and b"full compiler" in failed.stderr, failed
        sibling.unlink(missing_ok=True)
    print("PASS standalone self-hosted formatter and language server lookup")
    if full:
        fixtures = sorted((ROOT / "tests/run").glob("*.lm"))
        fixtures += sorted((ROOT / "compiler_selfhost/src").rglob("*.lm"))
        expected = subprocess.check_output([full, "fmt", "--stdout", *fixtures], cwd=work, timeout=15)
        assert run("fmt", *fixtures, "--stdout").stdout == expected
        print(f"PASS formatter matched {len(fixtures)} sources")
        sibling.symlink_to(full)
        # Invoking a symlink in the project should still find the installation.
        link = work / "compiler"
        link.symlink_to(compiler)
        for test in ("lsp_test.py", "lsp_completion_test.py"):
            subprocess.run([sys.executable, "-B", ROOT / "tests/cli" / test, link],
                           cwd=work, check=True, timeout=30)


def test_lowering(work, compiler):
    source = work / "bytes.lm"
    binary = work / "bytes"
    for module, imports, read, write in (("fs", "{ read as receive, write }", "receive", "write"),
                                        ("std/fs", "{ read as receive, write }", "receive", "write"),
                                        ("fs", "* as files", "files.read", "files.write")):
        source.write_text('''import %s from "%s";
function main() {
    unsafe { asm("nop; pause; mfence; .byte 0x90"); }
    let buf: u8[8] = [0; 8];
    const count = %s(0, buf, 2, 3);
    assert(count == 3);
    assert(%s(1, buf, 2, count) == count);
}
''' % (imports, module, read, write))
        for flags in ([], ["--release"]):
            binary.unlink(missing_ok=True)
            subprocess.run([compiler, "build", *flags, source, "-o", binary], cwd=work, check=True,
                           timeout=10, stdout=subprocess.DEVNULL)
            assert subprocess.check_output([binary], input=b"A\x00B", cwd=work, timeout=5) == b"A\x00B"
    for body, code in [('asm("nop");', b"E0101"), ('unsafe { asm(".byte 0xzz"); }', b"E0501")]:
        source.write_text("function main() { " + body + " }")
        result = subprocess.run([compiler, "check", source], cwd=work, capture_output=True, timeout=5)
        assert result.returncode != 0 and code in result.stdout + result.stderr, result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--full", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="luma-editor-") as directory:
        work = Path(directory)
        install = work / "install with spaces"
        install.mkdir()
        compiler = install / "luma-selfhost"
        shutil.copy(args.compiler, compiler)
        full = args.full.resolve() if args.full else None
        test_templates(work, compiler, full)
        if full:
            test_templates(work, full, full)
        test_lowering(work, compiler)
        test_commands(work, compiler, full)


if __name__ == "__main__":
    main()
