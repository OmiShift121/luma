#!/usr/bin/env python3
"""Addresses and strings on Cortex-M.

addrOf of an element ignored the index and a field stopped the compiler. The length of a string was 0,
s[i] always trapped, == compared addresses and + added them.
A message about an unsupported operation also has to name the target that was asked for.

Usage: cortex_m.py LUMA        runs the program when qemu-system-arm is installed
"""
import shutil, struct, subprocess, sys, tempfile, time
from pathlib import Path

LUMA = Path(sys.argv[1]).resolve()
PROGRAM = """
function last(t: str): u8 { return t[t.len() - 1]; }
function same(a: str, b: str): bool { return a == b; }
function main() {
    let a: i32[4] = [10, 20, 30, 40];
    let b: u8[5] = [1, 2, 3, 4, 5];
    const s = "abcdef";
    unsafe {
        println(memRead32(addrOf(a[0])));
        for (let i: i32 = 0; i < 4; i += 1) { memWrite32(addrOf(a[i]), a[i] + i); }
        println(a[0]); println(a[1]); println(a[2]); println(a[3]);
        println(addrOf(a[3]) - addrOf(a));
        memWrite8(addrOf(b[3]), 77);
        println(b[2]); println(b[3]); println(b[4]);
        println(memRead8(addrOf(s[4])));
    }
    println(s.len()); println("".len()); println(last("xyz"));
    const t = "abcde";
    println(s == "abcdef"); println(s == t); println(t != s); println(same("", "")); println(same("x", ""));
    println("END");
}
"""
WANT = "10 10 21 32 43 12 3 77 5 101 6 0 122 true false true true false END".split()
FIELD = "struct P { x: i32; y: i32; }\nfunction main() { let p = P { x: 1, y: 2 }; unsafe { println(addrOf(p.y)); } }\n"


def build(d, name, source, target):
    (d / f"{name}.lm").write_text(source)
    return subprocess.run([LUMA, "build", d / f"{name}.lm", "-o", d / name, "--target", target],
                          capture_output=True, text=True, timeout=30)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        p = build(d, "field", FIELD, "arm-cortex-m")
        if p.returncode != 1 or "error[" not in p.stderr + p.stdout or "riscv" in p.stderr + p.stdout:
            return f"field: exit {p.returncode}: {p.stderr}{p.stdout}"
        p = build(d, "join", 'function main() { const s = "a"; const t = "b"; println(s + t); }\n', "arm-cortex-m")
        if p.returncode != 1 or "caused by: arm-cortex-m" not in p.stderr + p.stdout:
            return f"join: exit {p.returncode}: {p.stderr}{p.stdout}"
        for target in ("linux-x86", "riscv32", "linux-arm32"):
            p = build(d, "call", 'import { v4 } from "uuid";\nfunction main() { println(v4()); }\n', target)
            if p.returncode == 1 and "caused by: " in p.stderr and "unavailable on the selected" in p.stderr \
                    and f"caused by: {target}" not in p.stderr:
                return f"{target} is not named in: {p.stderr}"
        p = build(d, "elements", PROGRAM, "arm-cortex-m")
        if p.returncode:
            return f"elements: {p.stderr}{p.stdout}"
        uf2, raw = (d / "elements").read_bytes(), b""
        for i in range(0, len(uf2), 512):
            raw += uf2[i + 32:i + 32 + struct.unpack_from("<I", uf2, i + 16)[0]]
        (d / "raw").write_bytes(raw)
        if not shutil.which("qemu-system-arm"):
            print("PASS Cortex-M addresses and strings (built, not run: no qemu-system-arm)")
            return 0
        q = subprocess.Popen(["qemu-system-arm", "-M", "lm3s6965evb", "-display", "none", "-serial",
                              f"file:{d / 'uart'}", "-kernel", d / "raw"], stderr=subprocess.DEVNULL)
        got, end = [], time.time() + 20
        while time.time() < end and "END" not in got:
            time.sleep(0.05)
            got = (d / "uart").read_text().split() if (d / "uart").exists() else []
        q.kill()
        q.wait()
        if got != WANT:
            return f"got {got}, expected {WANT}"
    print("PASS Cortex-M addresses and strings")
    return 0


sys.exit(main())
