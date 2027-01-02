#!/usr/bin/env python3
"""Check bytes.copy/fill/compare/equal/findByte and SHA-1 against plain loops and hashlib.

Usage: bytes_ops.py COMPILER [TARGET [RUNNER...]]
Covers every length from 0 to 150 (copies: to 900, and 300,000), a copy onto itself,
the bytes next to the destination, and a difference at every position.
"""
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

SOURCE = r'''
import * as bytes from "bytes";
import * as crypto from "crypto";

function fresh(n: i64): Vec<u8> {
    let v = Vec<u8>.new();
    for (let i: i64 = 0; i < n; i += 1) { v.push(((i * 37 + i / 7 + 11) % 251) as u8); }
    return v;
}

function main() {
    let bad: i64 = 0;
    for (let n: i64 = 0; n <= 150; n += 1) {
        // A copy into a longer buffer must leave the rest alone.
        let a = fresh(n); let b = Vec<u8>.new();
        for (let i: i64 = 0; i < n + 40; i += 1) { b.push(255 as u8); }
        if (bytes.copy(b, a, n) != n) { bad += 1; }
        for (let i: i64 = 0; i < n; i += 1) { if (b[i] != a[i]) { bad += 1; } }
        for (let i: i64 = n; i < n + 40; i += 1) { if (b[i] != 255 as u8) { bad += 1; } }
        if (bytes.fill(b, 90 as u8, n) != n) { bad += 1; }
        for (let i: i64 = 0; i < n; i += 1) { if (b[i] != 90 as u8) { bad += 1; } }
        for (let i: i64 = n; i < n + 40; i += 1) { if (b[i] != 255 as u8) { bad += 1; } }
        // A copy onto itself changes nothing.
        let e = fresh(n);
        if (bytes.copy(e, e, n) != n || bytes.compare(e, a) != 0) { bad += 1; }
        // A difference at every position, in both directions.
        let c = fresh(n);
        if (bytes.compare(a, c) != 0 || !bytes.equal(a, c)) { bad += 1; }
        for (let i: i64 = 0; i < n; i += 1) {
            const old = c[i];
            c[i] = 252 as u8;
            if (bytes.compare(a, c) != -1 || bytes.compare(c, a) != 1 || bytes.equal(a, c)) { bad += 1; }
            for (let s: i64 = 0; s <= n; s += 13) {
                let want: i64 = -1;
                if (s <= i) { want = i; }
                if (bytes.findByte(c, 252 as u8, s) != want) { bad += 1; }
            }
            c[i] = old;
        }
        if (bytes.findByte(a, 252 as u8, 0) != -1 || bytes.findByte(a, 1 as u8, n) != -1) { bad += 1; }
        c.push(0 as u8);
        if (bytes.compare(a, c) != -1 || bytes.compare(c, a) != 1 || bytes.equal(a, c)) { bad += 1; }
        // Too long is an error and changes nothing.
        if (bytes.copy(a, c, n + 1) != -1 || bytes.fill(a, 1 as u8, n + 1) != -1) { bad += 1; }
    }
    // Longer copies start at a cache line of the destination. Buffers of different sizes before it
    // move the destination.
    for (let n: i64 = 150; n <= 900; n += 1) {
        let gap = Vec<u8>.new(); for (let i: i64 = 0; i < n * 7 % 129; i += 1) { gap.push(1 as u8); }
        let b = fresh(n + 90); let a = Vec<u8>.new();
        for (let i: i64 = 0; i < n; i += 1) { a.push(((i * 91 + n) % 253) as u8); }
        if (bytes.copy(b, a, n) != n) { bad += 1; }
        for (let i: i64 = 0; i < n + 90; i += 1) {
            let want = ((i * 37 + i / 7 + 11) % 251) as u8;
            if (i < n) { want = ((i * 91 + n) % 253) as u8; }
            if (b[i] != want) { bad += 1; }
        }
        if (bytes.copy(a, a, n) != n || a[n - 1] != (((n - 1) * 91 + n) % 253) as u8) { bad += 1; }
    }
    let big = fresh(300001); let to = Vec<u8>.new();
    for (let i: i64 = 0; i < 300001; i += 1) { to.push(0 as u8); }
    if (bytes.copy(to, big, 300000) != 300000 || to[300000] != 0 as u8) { bad += 1; }
    to[300000] = big[300000];
    if (!bytes.equal(to, big)) { bad += 1; }
    println(bad);
    for (let n: i64 = 0; n <= 200; n += 1) {
        let text = "";
        for (let i: i64 = 0; i < n; i += 1) { text = text + "k"; }
        println(crypto.sha1(text));
    }
}
'''


def main():
    compiler, target, *runner = sys.argv[1:] + ([""] if len(sys.argv) == 2 else [])
    with tempfile.TemporaryDirectory(prefix="luma-bytes-") as d:
        src, out = Path(d, "t.lm"), Path(d, "t")
        src.write_text(SOURCE)
        cmd = [compiler, "build", str(src), "-o", str(out)] + (["--target", target] if target else [])
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"bytes_ops: does not compile\n{r.stdout}{r.stderr}")
        got = subprocess.run([*runner, str(out)], capture_output=True, text=True, timeout=50)
        lines = got.stdout.split()
        want = ["0"] + [hashlib.sha1(b"k" * n).hexdigest() for n in range(201)]
        if got.returncode or lines != want:
            wrong = [i for i, (x, y) in enumerate(zip(lines, want)) if x != y]
            sys.exit(f"bytes_ops: FAIL exit={got.returncode} lines={len(lines)} wrong={wrong[:5]} errors={lines[:1]} {got.stderr[:300]}")
    print("bytes_ops: PASS")


if __name__ == "__main__":
    main()
