#!/usr/bin/env python3
"""SHA-1 of every length from 0 to 131072 and Base64 of every length from 0 to 65536.

Compared with OpenSSL (through hashlib) and Python's base64. Each result goes into a running
checksum, and the checksum is printed every 1024 lengths to show where a difference starts.

Usage: digest_lengths.py COMPILER [SHA1_MAX BASE64_MAX]
"""
import base64
import concurrent.futures
import hashlib
import subprocess
import sys
import tempfile
from pathlib import Path

SOURCE = '''import * as crypto from "crypto";
import * as encoding from "encoding";
function mix(h: i64, s: str): i64 {
    const d = crypto.sha1(s); let v: i64 = h;
    for (let i: i64 = 0; i < 16; i += 1) { v = v *% 1099511628211 +% d[i] as i64; }
    return v;
}
function main() {
    // Letters that do not repeat with a period the block sizes could hide.
    let all: str = ""; let x: i64 = 12345;
    { let v = Vec<str>.new(); for (let i: i64 = 0; i < 64; i += 1) { let line: str = "";
        for (let k: i64 = 0; k < 2049; k += 1) { x = x * 48271 % 2147483647; line = line + "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+-".slice(x % 64, x % 64 + 1); } all = all + line; } }
    let h: i64 = 7;
    for (let n: i64 = 0; n <= SHA1_MAX; n += 1) { h = mix(h, all.slice(0, n)); if (n % 1024 == 0) { println(h); } }
    h = 7;
    for (let n: i64 = 0; n <= BASE64_MAX; n += 1) {
        const s = all.slice(0, n); const e = encoding.base64Encode(s); h = mix(h, e);
        if ((encoding.base64Decode(e) ?? "none") != s) { println("decode " + n.toString()); }
        if (n % 1024 == 0) { println(h); }
    }
}
'''


def model(sha_max, b64_max):
    letters = b"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+-"
    x, out = 12345, bytearray()
    for _ in range(64 * 2049):
        x = x * 48271 % 2147483647
        out.append(letters[x % 64])
    data, lines = bytes(out), []

    def mix(h, s):
        for c in hashlib.sha1(s).hexdigest()[:16].encode():
            h = (h * 1099511628211 + c) & (1 << 64) - 1
        return h
    for top, f in ((sha_max, lambda s: s), (b64_max, base64.b64encode)):
        h = 7
        for n in range(top + 1):
            h = mix(h, f(data[:n]))
            if n % 1024 == 0:
                lines.append(str(h - (1 << 64) if h >> 63 else h))
    return lines


def main():
    luma = str(Path(sys.argv[1]).resolve())
    tops = [int(a) for a in sys.argv[2:4]] or [131072, 65536]
    with tempfile.TemporaryDirectory() as tmp, concurrent.futures.ProcessPoolExecutor(1) as pool:
        want = pool.submit(model, *tops)
        Path(tmp, "t.lm").write_text(SOURCE.replace("SHA1_MAX", str(tops[0])).replace("BASE64_MAX", str(tops[1])))
        p = subprocess.run([luma, "build", "t.lm", "-o", "t", "--release"], cwd=tmp, capture_output=True, text=True, timeout=60)
        if p.returncode:
            print((p.stdout + p.stderr)[:2000])
            return 1
        p = subprocess.run(["./t"], cwd=tmp, capture_output=True, text=True, timeout=300)
        got, want = p.stdout.split("\n")[:-1], want.result()
    if p.returncode or got != want:
        first = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
        print(f"digest_lengths: FAIL: exit {p.returncode}, {len(got)} lines instead of {len(want)}, first difference at line {first}: {got[first:first + 2]} {want[first:first + 2]} {p.stderr[:300]}")
        return 1
    print(f"digest_lengths: PASS (SHA-1 of {tops[0] + 1} lengths, Base64 of {tops[1] + 1})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
