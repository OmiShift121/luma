#!/usr/bin/env python3
"""Library routines must not touch memory after the end of their input or output.

Each text and byte buffer is placed so that it ends at a page that may not be read or written.
Any access past the end stops the program. The results must equal those for the same data elsewhere.

Usage: guard_pages.py COMPILER [TARGET]
"""
import platform
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

BASES = (0x500000000, 0x600000000)               # two areas: 64 KB of memory, then 64 KB without access
SIZE = 65536


def arm64(calls, macos):
    """System calls that keep every register"""
    out = [0xD103C3FF, *(0xA9000000 | (i * 2) << 15 | (2 * i + 1) << 10 | 31 << 5 | 2 * i for i in range(10))]
    for nr, args in calls:
        for reg, v in [*enumerate(args), (16 if macos else 8, nr)]:
            v &= (1 << 64) - 1
            out += [(0xF2800000 if k else 0xD2800000) | k << 21 | (v >> 16 * k & 0xFFFF) << 5 | reg for k in range(4)]
        out.append(0xD4001001 if macos else 0xD4000001)
    out += [0xA9400000 | (i * 2) << 15 | (2 * i + 1) << 10 | 31 << 5 | 2 * i for i in range(10)] + [0x9103C3FF]
    return struct.pack(f"<{len(out)}I", *out)


def x86_64(calls):
    out = bytes.fromhex("488d642480" "50575652" "4152" "4150" "4151" "51" "4153")
    for nr, args in calls:
        regs = ("48bf", "48be", "48ba", "49ba", "49b8", "49b9")
        out += b"".join(bytes.fromhex(r) + struct.pack("<Q", v & (1 << 64) - 1) for r, v in zip(regs, args))
        out += bytes.fromhex("48b8") + struct.pack("<Q", nr) + bytes.fromhex("0f05")
    return out + bytes.fromhex("415b" "59" "4159" "4158" "415a" "5a5e5f58" "488da42480000000")


def setup(target):
    macos = target.startswith("macos")
    mmap, mprotect, flags = {"x86_64": (9, 10, 0x32), "linux-arm64": (222, 226, 0x32), "macos-arm64": (197, 74, 0x1012)}[target]
    calls = [c for b in BASES for c in ((mmap, (b, 2 * SIZE, 3, flags, -1, 0)), (mprotect, (b + SIZE, SIZE, 0)))]
    code = x86_64(calls) if target == "x86_64" else arm64(calls, macos)
    return "; ".join(f".byte 0x{b:02x}" for b in code)


HASHES = ("sha1", "sha256", "sha384", "sha512", "sha3_256", "blake2b", "md5")
ENCODERS = {"base64Encode": "base64Decode", "hexEncode": "hexDecode", "base64UrlEncode": "base64UrlDecode",
            "base32Encode": "base32Decode", "urlEncode": "urlDecode"}


def text_checks():
    """(name, condition) for a text h and its copy g before the guard page; i and j are other texts there"""
    for name in HASHES:
        yield name, f"crypto.{name}(h) == crypto.{name}(g)"
    yield "hmac", "crypto.hmacSha256(h, g) == crypto.hmacSha256(g, h)"
    for enc in ENCODERS:
        yield enc, f"encoding.{enc}(h) == encoding.{enc}(g)"
    yield "len", "g.len() == h.len()"
    yield "compare", "g == h && h == g && !(g != h)"
    yield "join", "(g + h) == (h + g) && (g + g) == (h + h)"
    for m in ("toUpper()", "toLower()", "trim()", "repeat(3)", 'replace("c", "--")', 'replace("zz", "")'):
        yield m.split("(")[0], f"g.{m} == h.{m}"
    yield "slice", "g.slice(n / 2, n) == h.slice(n / 2, n) && g.slice(0, n / 3) == h.slice(0, n / 3)"
    yield "contains", 'g.contains(h) && h.contains(g) && !g.contains("~") && !g.contains(h + "a")'
    at = lambda s, x: f"({s}.indexOf({x}) ?? -1)"
    yield "indexOf", " && ".join(f"{at('g', x)} == {at('h', x)}" for x in ('"~"', '"y"', "h"))
    yield "starts", 'g.startsWith(h) && h.startsWith(g) && !g.startsWith(h + "a") && !g.startsWith("~")'
    yield "ends", 'g.endsWith(h) && h.endsWith(g) && !g.endsWith("a" + h) && !g.endsWith("~")'
    yield "split", 'g.split("c").len() == h.split("c").len()'
    yield "basename", "path.basename(g) == path.basename(h) && path.dirname(g) == path.dirname(h) && path.join(g, h) == path.join(h, g)"


def source(target):
    a, b = BASES
    lines = [f'import * as {m} from "{m}";' for m in "bytes crypto encoding gzip os path".split()]
    lines += [f"""
function put(s: str, end: i64): str {{
    const n = s.len() as i64;
    unsafe {{ for (let i: i64 = 0; i < n; i += 1) {{ memWrite8(end - 1 - n + i, s[i]); }} memWrite8(end - 1, 0); return os.ptrToStr(end - 1 - n); }}
}}
function bad(what: str, n: i64): i64 {{ println("wrong: " + what + " at length " + n.toString()); return 1; }}
function texts(h: str, n: i64): i64 {{
    let b: i64 = 0; const g = put(h, {a + SIZE});"""]
    lines += [f'    if (!({c})) {{ b += bad("{name}", n); }}' for name, c in text_checks()]
    for enc, dec in ENCODERS.items():
        lines.append(f'    {{ const e = encoding.{enc}(h); const x = put(e, {b + SIZE}); if ((encoding.{dec}(x) ?? "none") != h) {{ b += bad("{dec}", n); }} }}')
    lines += [f"""    return b;
}}
function same(x: u8[], y: u8[], n: i64): bool {{ for (let i: i64 = 0; i < n; i += 1) {{ if (x[i] != y[i]) {{ return false; }} }} return true; }}
function buffers(h: u8[], g: u8[], d: u8[], n: i64): i64 {{
    let b: i64 = 0;
    for (let i: i64 = 0; i < n; i += 1) {{ h[i] = ((i * 37 + n) % 251) as u8; d[i] = 255; }}
    if (bytes.copy(g, h, n) != n || !same(g, h, n)) {{ b += bad("copy to", n); }}
    if (bytes.copy(d, g, n) != n || !same(d, h, n)) {{ b += bad("copy", n); }}
    if (!bytes.equal(g, d) || bytes.compare(g, d) != 0) {{ b += bad("equal", n); }}
    if (bytes.findByte(g, 252, 0) != -1) {{ b += bad("findByte", n); }}
    if (n > 0) {{
        d[n - 1] = 252;
        if (bytes.findByte(d, 252, 0) != n - 1 || bytes.findByte(d, 252, n - 1) != n - 1) {{ b += bad("findByte last", n); }}
        if (bytes.equal(g, d) || bytes.compare(g, d) != -1 || bytes.compare(d, g) != 1) {{ b += bad("compare last", n); }}
        d[n - 1] = g[n - 1];
    }}
    if (gzip.crc32(g) != gzip.crc32(d)) {{ b += bad("crc32", n); }}
    if (crypto.sha256Bytes(g, n) != crypto.sha256Bytes(h, n)) {{ b += bad("sha256Bytes", n); }}
    if (crypto.md5Bytes(g, n) != crypto.md5Bytes(h, n)) {{ b += bad("md5Bytes", n); }}
    let k: u8[16] = [7; 16]; let iv: u8[16] = [3; 16]; let k32: u8[32] = [9; 32]; let n12: u8[12] = [5; 12];
    if (crypto.aes128CtrXor(k, iv, g, n, d) != n && n > 0) {{ b += bad("aes128CtrXor", n); }}
    if (crypto.aes128CtrXor(k, iv, d, n, d) != n && n > 0) {{ b += bad("aes128CtrXor back", n); }}
    if (!same(d, h, n)) {{ b += bad("aes round trip", n); }}
    if (n >= 16) {{
        // The sealed message, with its 16 byte tag, fills the output exactly.
        let m = Vec<u8>.new(); for (let i: i64 = 0; i < n - 16; i += 1) {{ m.push(h[i]); }}
        let back: u8[5000] = [0; 5000];
        if (crypto.aes128GcmEncrypt(k, n12, iv, m, d) != n || crypto.aes128GcmDecrypt(k, n12, iv, d, back) != n - 16 || !same(back, h, n - 16)) {{ b += bad("aes128Gcm", n); }}
        if (crypto.chacha20Poly1305Encrypt(k32, n12, iv, m, d) != n || crypto.chacha20Poly1305Decrypt(k32, n12, iv, d, back) != n - 16 || !same(back, h, n - 16)) {{ b += bad("chacha20", n); }}
    }}
    if (bytes.fill(d, 9, n) != n || bytes.findByte(d, 255, 0) != -1) {{ b += bad("fill", n); }}
    for (let i: i64 = 0; i < n; i += 1) {{ if (d[i] != 9) {{ b += bad("fill value", n); return b; }} }}
    return b;
}}
function pair(n: i64): i64 {{
    let h: u8[5000] = [0; 5000]; let g = Vec<u8>.new(); let d = Vec<u8>.new(); let b: i64 = 0;
    unsafe {{
        memWrite8({a + SIZE} - n - 1, 77); memWrite8({b + SIZE} - n - 1, 78);
        const p = addrOf(g); memWrite(p, {a + SIZE} - n); memWrite(p + 8, n); memWrite(p + 16, n);
        const q = addrOf(d); memWrite(q, {b + SIZE} - n); memWrite(q + 8, n); memWrite(q + 16, n);
    }}
    b = buffers(h, g, d, n);
    unsafe {{
        const p = addrOf(g); memWrite(p, 0); memWrite(p + 8, 0); memWrite(p + 16, 0);
        const q = addrOf(d); memWrite(q, 0); memWrite(q + 8, 0); memWrite(q + 16, 0);
        if (memRead8({a + SIZE} - n - 1) != 77 || memRead8({b + SIZE} - n - 1) != 78) {{ b += bad("bytes before the buffer", n); }}
    }}
    return b;
}}
function main() {{
    unsafe {{ asm("{setup(target)}"); }}
    let b: i64 = 0; const all = "abcxyz 0123/.AZ%+-_~!".slice(0, 19).repeat(260);
    for (let i: i64 = 0; i < 300; i += 1) {{
        let n = i;
        if (i >= 270) {{ n = (i - 269) * 160 + i % 7 - 3; }}
        b += texts(all.slice(0, n), n); b += pair(n);
    }}
    println(b);
}}"""]
    return "\n".join(lines)


def main():
    luma = str(Path(sys.argv[1]).resolve())
    arm = platform.machine() in ("arm64", "aarch64")
    target = sys.argv[2] if len(sys.argv) > 2 else ("macos-arm64" if sys.platform == "darwin" else "linux-arm64") if arm else "x86_64"
    with tempfile.TemporaryDirectory() as tmp:
        Path(tmp, "t.lm").write_text(source(target))
        for flags in ([], ["--release"]):
            p = subprocess.run([luma, "build", "t.lm", "-o", "t", "--target", target, *flags], cwd=tmp, capture_output=True, text=True, timeout=60)
            if p.returncode:
                print((p.stdout + p.stderr)[:3000])
                return 1
            p = subprocess.run(["./t"], cwd=tmp, capture_output=True, text=True, timeout=60)
            if p.returncode or p.stdout != "0\n":
                print(f"guard_pages {flags}: exit {p.returncode}\n{p.stdout[-1500:]}{p.stderr[-500:]}")
                return 1
    print(f"guard_pages: PASS ({2 * 300 * (len(list(text_checks())) + len(ENCODERS) + 18)} checks)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
