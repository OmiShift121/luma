#!/usr/bin/env python3
"""ARM64 Linux programs must use only instructions that the processor has.

HMAC, HKDF, PBKDF2 and TLS used the SHA-2 instructions without asking, which ends the program
on a processor without them, such as the one in a Raspberry Pi 4. AES has no software version and
must say so. The program runs in a small root folder whose /proc/self/auxv claims other features.

Usage: cpu_features.py COMPILER        (ARM64 Linux, as root or with user namespaces; otherwise skips)
"""
import hashlib
import hmac
import os
import platform
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

PROGRAM = '''import * as crypto from "crypto";
import * as uuid from "uuid";
function main() {
    for (const n of 0..200) {
        const s = "abcdefg".repeat(n);
        println(crypto.sha1(s)); println(crypto.sha256(s)); println(crypto.hmacSha256("key", s)); println(crypto.hmacSha1("key", s));
    }
    println(crypto.pbkdf2Sha256("password", "salt", 3, 50));
    println(uuid.v5("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "example.com"));
}
'''
# FIPS 197, appendix C.1: in counter mode, zero bytes give the encrypted counter.
AES = '''import * as crypto from "crypto";
function main() {
    let key: u8[16] = [0; 16]; let iv: u8[16] = [0; 16]; let data: u8[16] = [0; 16]; let out: u8[16] = [0; 16];
    for (let i: i64 = 0; i < 16; i += 1) { key[i] = i as u8; iv[i] = (i * 17) as u8; }
    println(crypto.aes128CtrXor(key, iv, data, 16, out));
    for (const b of out) { println(b); }
}
'''
AES_OUT = ["16", *map(str, bytes.fromhex("69c4e0d86a7b0430d8cdb78070b4c55a"))]


def expected():
    out = []
    for n in range(200):
        s = b"abcdefg" * n
        out += [hashlib.sha1(s).hexdigest(), hashlib.sha256(s).hexdigest(),
                hmac.new(b"key", s, "sha256").hexdigest(), hmac.new(b"key", s, "sha1").hexdigest()]
    return out + [hashlib.pbkdf2_hmac("sha256", b"password", b"salt", 3, 50).hex(), "cfbff0d1-9375-5685-968c-48ce8b15ae17"]


def main():
    luma, bad = str(Path(sys.argv[1]).resolve()), 0
    if platform.system() != "Linux" or platform.machine() != "aarch64":
        print("cpu_features: SKIP (ARM64 Linux only)")
        return 0
    jail = ["chroot"] if os.geteuid() == 0 else ["unshare", "-Ur", "chroot"]
    with tempfile.TemporaryDirectory() as tmp:
        for name, text in (("digests", PROGRAM), ("aes", AES)):
            Path(tmp, name + ".lm").write_text(text)
            subprocess.run([luma, "build", name + ".lm", "-o", name], cwd=tmp, check=True, capture_output=True, timeout=60)
        if subprocess.run([*jail, tmp, "/digests"], capture_output=True).returncode:
            print("cpu_features: SKIP (cannot change the root folder)")
            return 0
        auxv = Path(tmp, "proc/self/auxv")
        for features in ("all", "none", "unknown"):
            shutil.rmtree(Path(tmp, "proc"), ignore_errors=True)
            if features != "unknown":
                auxv.parent.mkdir(parents=True)
                bits = struct.unpack("@2Q", next(iter_auxv()))[1] if features == "all" else 0b11
                auxv.write_bytes(struct.pack("@6Q", 6, 4096, 16, bits, 0, 0))
            p = subprocess.run([*jail, tmp, "/digests"], capture_output=True, text=True, timeout=60)
            if p.returncode or p.stdout.split() != expected():
                bad += 1
                print(f"digests, features {features}: exit {p.returncode}, {sum(a != b for a, b in zip(p.stdout.split(), expected()))} differ")
            p = subprocess.run([*jail, tmp, "/aes"], capture_output=True, text=True, timeout=60)
            good = (p.returncode == 101 and "no AES instructions" in p.stderr) if features == "none" else p.stdout.split() == AES_OUT
            if not good:
                bad += 1
                print(f"AES, features {features}: exit {p.returncode} {p.stdout!r} {p.stderr!r}")
    print(f"cpu_features: {'FAIL' if bad else 'PASS'}")
    return bool(bad)


def iter_auxv():
    data = Path("/proc/self/auxv").read_bytes()
    for i in range(0, len(data) - 15, 16):
        if struct.unpack_from("@Q", data, i)[0] == 16:
            yield data[i:i + 16]


if __name__ == "__main__":
    raise SystemExit(main())
