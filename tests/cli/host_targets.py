"""Verify the output architecture independently of whether the OS can run it."""

import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile


def check_image(path, target):
    data = path.read_bytes()
    system, arch = target.split("-", 1)
    if system == "macos":
        # Both Intel and ARM64 executables run on Apple Silicon with Rosetta.
        cpu = {"x86_64": 0x01000007, "arm64": 0x0100000C}[arch]
        assert struct.unpack_from("<II", data) == (0xFEEDFACF, cpu), (path, target, data[:8])
    elif system == "windows":
        machine = {"x86_64": 0x8664, "arm64": 0xAA64, "x86": 0x14C, "arm32": 0x1C4}[arch]
        pe, = struct.unpack_from("<I", data, 0x3C)
        assert data[:2] == b"MZ" and data[pe:pe+6] == struct.pack("<4sH", b"PE\0\0", machine), target
    else:
        elf_class, machine = {"x86_64": (2, 62), "arm64": (2, 183), "arm32": (1, 40),
                              "x86": (1, 3), "riscv32": (1, 243), "riscv64": (2, 243)}[arch]
        assert data[:6] == b"\x7fELF" + bytes([elf_class, 1]), target
        assert struct.unpack_from("<H", data, 18)[0] == machine, target


def check_compiler(compiler, host, root, bootstrap=False, runner=()):
    def run(*args, reject=False, error=b"E0501"):
        result = subprocess.run([*runner, compiler, *args], cwd=root, capture_output=True, timeout=20)
        if reject:
            diagnostic = result.stdout + result.stderr
            assert result.returncode and error in diagnostic, result
            return diagnostic
        assert result.returncode == 0, result
        return result.stdout.strip()

    if host.startswith("macos-"):
        check_image(compiler, host if bootstrap else "macos-x86_64")
    assert run("targets", "native").decode() == host
    source = root / "hello.lm"
    source.write_text("function main() { println(42); }\n")
    exe = root / ("app.exe" if host.startswith("windows-") else "app")
    foreign = "linux-arm64" if host.startswith("macos-") else "macos-arm64"

    def build(expected, *args):
        if exe.exists():
            exe.unlink()
        run("build", *args, "-o", exe)
        check_image(exe, expected)
        if expected == host:
            assert subprocess.check_output([*runner, exe], cwd=root, timeout=10).strip() == b"42"

    build(host, source)
    if host == "macos-arm64":
        assert run("run", "--target", "macos-x86_64", source) == b"42"
    if host == "windows-x86_64":
        assert run("run", "--target", "windows-x86", source) == b"42"
    run("build", "--target", "linux-arm65", source, reject=True, error=b"unknown target")
    run("build", source, "--target", reject=True, error=b"--target")
    for target in ("linux-x86_64", "linux-arm64", "linux-x86", "linux-arm32",
                   "linux-riscv32", "linux-riscv64", "macos-arm64", "macos-x86_64",
                   "windows-arm64", "windows-x86_64", "windows-x86", "windows-arm32"):
        build(target, "--target", target, source)
    if bootstrap and host.startswith("linux-") and shutil.which("qemu-aarch64"):
        # A 32-bit bootstrap must not fold 64-bit arithmetic in a host word.
        source.write_text("""function main() {
    println(65537);
    println(-65537);
    println(1 << 40);
    println(1024 *% 4194304);
    println(-(-2147483648));
}
""")
        run("build", "--target", "linux-arm64", source, "-o", exe)
        actual = subprocess.check_output(["qemu-aarch64", exe], timeout=10)
        assert actual == b"65537\n-65537\n1099511627776\n4294967296\n2147483648\n", actual
    if bootstrap and host in ("linux-x86", "linux-arm32", "linux-riscv32", "linux-riscv64",
                              "windows-x86", "windows-arm32"):
        run("check", "--batch", reject=True)
    run("run", "--target", foreign, source, reject=True)
    run(source, "--target", foreign, reject=True)
    source.write_text(f'@target("{foreign}")\nfunction main() {{ println(42); }}\n')
    build(foreign, source)
    build(host, "--target", "native", source)
    run(source, reject=True)
    source.write_text('@target\n( // architecture\n/* selected\nhere */ "bad"\n)\nfunction main() {}\n')
    diagnostic = run("check", source, reject=True)
    assert (b"line 4" if bootstrap else b":4:") in diagnostic, diagnostic
    source.write_text("@target('native')\nfunction main() {}\n")
    run("check", source, reject=True, error=b"E0001")
    for directive in ('@target', '@target "native"', '@target native', '@target()', '@target(linux-arm64)',
                      '@target("native"', '@target(+)', '@target(,)', '@target(123)'):
        source.write_text(directive + "\nfunction main() {}\n")
        run("check", source, reject=True, error=b"E0002")
        run("check", "--target", "native", source, reject=True, error=b"E0002")
    source.write_text('@target("linux-arm65")\nfunction main() { println(42); }\n')
    run("check", source, reject=True)
    build(host, "--target", "native", source)

    run("new", "portable")
    root = root / "portable"
    manifest = root / "luma.toml"
    assert 'target = "native"' in manifest.read_text(), manifest.read_text()
    version = (Path(__file__).resolve().parents[2] / "VERSION").read_text().strip()
    assert f'luma_version = "{version}"' in manifest.read_text(), manifest.read_text()
    main = root / "src/main.lm"
    program = "function main() { println(42); }\n"
    main.write_text(program)
    build(host)
    manifest.write_text(f'[package]\nname = "portable"\n# target = "native"\n'
                        f'[build]\ntarget = "{foreign}"\n')
    build(foreign)
    run("run", reject=True)
    build(host, "--target", "native")
    build("macos-x86_64", "--target", "macos-x86_64")
    for directive in ('@singleCore @target( native )', '@target\n(/* host */\n"native" // default\n)'):
        main.write_text(directive + "\n" + program)
        build(host)
        build(foreign, "--target", foreign)
    main.write_text(program)
    manifest.write_text("target = \"native\"\n[tool.other]\ntarget = 'native'\n[ build ]\n"
                        f'"target" = \'{foreign}\' # cross-build\n')
    build(foreign)
    if not runner:
        assert run("run", "--target", "native") == b"42"
    manifest.write_text('[build]\ntarget = "linux-arm65"\n')
    run("build", reject=True)
    build(host, "--target", "native")
    for value in ('42', '"native" trailing', '"unterminated'):
        manifest.write_text(f'[build]\ntarget = {value}\n')
        run("build", "--target", "native", reject=True, error=b"luma.toml")
    print(f"PASS {compiler.name}: native {host}, explicit targets and project precedence")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("host")
    parser.add_argument("--bootstrap", action="store_true")
    parser.add_argument("--runner")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        check_compiler(args.compiler.resolve(), args.host, Path(tmp), args.bootstrap,
                       [args.runner] if args.runner else [])
