#!/usr/bin/env python3
"""Every extension operation must work in a program that contains only that operation.

The compiler links only the parts of stdlib_ext and prod_ext that a program uses.
A missing reference would show up as a crash or a wrong result here. Each operation
runs alone and again in a program that links all of them; both must print the same. TLS sessions are covered by prod_tls_test.py.

Usage: ext_isolation.py COMPILER [TARGET [RUNNER...]] [--reference OLD_COMPILER]
"""
import concurrent.futures
import os
import platform
from pathlib import Path
import subprocess
import sys
import tempfile

LONG = '"The quick brown fox jumps over the lazy dog. ".repeat(9)'
IMPORTS = "crypto encoding time rand path os gzip net tls uuid bytes bits".split()
# key, nonce, additional data, message and two outputs
SETUP = """    let k16: u8[16] = [7; 16]; let k32: u8[32] = [9; 32]; let n12: u8[12] = [3; 12]; let n16: u8[16] = [5; 16];
    let aad: u8[20] = [1; 20]; let msg: u8[300] = [65; 300]; let out: u8[1024] = [0; 1024]; let two: u8[1024] = [0; 1024];
    for (let i: i64 = 0; i < 300; i += 1) { msg[i] = (i * 7 % 251) as u8; }
"""
SHOW = """function show(b: u8[]): void {
    let h: i64 = 7;
    for (let i: i64 = 0; i < b.len() as i64; i += 1) { h = (h * 131 + b[i] as i64) % 1000000007; }
    println(h);
}
"""


def cases():
    one = lambda name, *args: (name, "".join(f"println({name}({a}));" for a in args))
    buf = lambda name, args: (name, f"println({name}({args})); show(out);")
    yield one("crypto.sha256", '"abc"', LONG)
    yield ("crypto.sha256Bytes", "println(crypto.sha256Bytes(msg, 300)); println(crypto.sha256Bytes(msg, 1));")
    yield one("crypto.hmacSha256", f'"key", {LONG}', f'{LONG}, "data"')
    yield ("crypto.randomBytes", "println(crypto.randomBytes(out, 64)); let s: i64 = 0; for (let i: i64 = 0; i < 64; i += 1) { s += out[i] as i64; } println(s > 0);")
    yield one("encoding.base64Encode", '""', '"a"', '"ab"', LONG)
    yield one("encoding.hexEncode", '""', '"az"', LONG)
    for name, good in (("base64Decode", "aGVsbG8gd29ybGQ="), ("hexDecode", "68656c6c6f"), ("base64UrlDecode", "aGVsbG8gd29ybGQ"),
                       ("base32Decode", "NBSWY3DP"), ("urlDecode", "a%20b%2Fc")):
        yield (f"encoding.{name}", f'println(encoding.{name}("{good}") ?? "none"); println(encoding.{name}("%%!!") ?? "none");')
    yield ("encoding.base64Decode", 'println(encoding.base64Decode("' + "QUJDREVGR0hJSktM" * 12 + '") ?? "none");')
    yield ("time.nowNs", "const a = time.nowNs(); const b = time.nowNs(); println(a > 0); println(b >= a);")
    yield ("time.unixMs", "println(time.unixMs() > 1700000000000);")
    yield ("time.unixSec", "println(time.unixSec() > 1700000000);")
    yield ("time.sleepUs", 'time.sleepUs(1500); println("slept");')
    yield ("rand.seed", "rand.seed(42); println(rand.u64()); println(rand.u64());")
    yield ("rand.range", "const r = rand.range(5, 9); println(r >= 5 && r <= 9);")
    yield ("rand.f64", "const r = rand.f64(); println(r >= 0.0 && r < 1.0);")
    yield ("rand.secureU64", "println(rand.secureU64() != rand.secureU64());")
    yield ("rand.u64", "println(rand.u64() != rand.u64());")
    yield ("path.join", 'const d = "/usr".repeat(1); println(path.join("a", "b")); println(path.join(d, "../lib//x"));')
    for name in ("basename", "dirname", "ext"):
        yield (f"path.{name}", f'const p = "/a/b/file.tar.gz".repeat(1); println(path.{name}("/a/b/c.txt")); println(path.{name}(p)); println(path.{name}(""));')
    yield ("os.cpuCount", "println(os.cpuCount() > 0);")
    yield one("crypto.md5", '"abc"', LONG)
    yield ("crypto.md5Bytes", "println(crypto.md5Bytes(msg, 300));")
    for name in ("sha1", "sha384", "sha512", "sha3_256", "sha3_512", "blake2b"):
        yield one(f"crypto.{name}", '""', '"abc"', LONG)
    for name in ("hmacSha384", "hmacSha512", "hkdfExtract", "hmacSha1", "hmacMd5"):
        yield one(f"crypto.{name}", f'"key", {LONG}', f'{LONG}, "data"')
    yield one("crypto.hkdfExpand", '"' + "ab" * 32 + '", "info", 42')
    yield one("crypto.pbkdf2Sha256", '"password", "salt", 10, 40')
    for name, key in (("aes128Gcm", "k16"), ("aes256Gcm", "k32"), ("chacha20Poly1305", "k32")):
        yield buf(f"crypto.{name}Encrypt", f"{key}, n12, aad, msg, out")
        yield (f"crypto.{name}Decrypt", f"println(crypto.{name}Decrypt({key}, n12, aad, msg, out));")
        yield (f"crypto.{name}Encrypt+Decrypt", f"const n = crypto.{name}Encrypt({key}, n12, aad, msg, out); println(n); let box = Vec<u8>.new(); "
               f"for (let i: i64 = 0; i < n; i += 1) {{ box.push(out[i]); }} println(crypto.{name}Decrypt({key}, n12, aad, box, two)); show(two);")
    for name in ("x25519Public", "p256Public", "ed25519Public"):
        yield buf(f"crypto.{name}", "k32, out")
    yield buf("crypto.x25519Shared", "k32, k32, out")
    yield ("crypto.p256Shared", "println(crypto.p256Shared(k32, msg, out));")
    yield ("crypto.p256Public+Shared", "println(crypto.p256Public(k32, out)); let pub: u8[65] = [0; 65]; for (let i: i64 = 0; i < 65; i += 1) "
           "{ pub[i] = out[i]; } println(crypto.p256Shared(k32, pub, two)); show(two);")
    yield buf("crypto.ed25519Sign", "k32, msg, out")
    yield ("crypto.ed25519Verify", "let sig: u8[64] = [1; 64]; println(crypto.ed25519Verify(k32, msg, sig));")
    yield ("crypto.ed25519 round trip", "let pub: u8[32] = [0; 32]; let sig: u8[64] = [0; 64]; crypto.ed25519Public(k32, pub); "
           "crypto.ed25519Sign(k32, msg, sig); println(crypto.ed25519Verify(pub, msg, sig)); msg[0] = 99; println(crypto.ed25519Verify(pub, msg, sig));")
    for name in ("compress", "deflate"):
        yield buf(f"gzip.{name}", "msg, out")
    for pack, unpack in (("compress", "decompress"), ("deflate", "inflate")):
        yield (f"gzip.{unpack}", f"println(gzip.{unpack}(aad, out));")
        yield (f"gzip.{pack}+{unpack}", f"const n = gzip.{pack}(msg, out); let z = Vec<u8>.new(); for (let i: i64 = 0; i < n; i += 1) "
               f"{{ z.push(out[i]); }} println(gzip.{unpack}(z, two)); show(two);")
    yield ("gzip.crc32", "println(gzip.crc32(msg));")
    for name, key in (("aes128", "k16"), ("aes256", "k32")):
        for mode in ("CtrXor", "CbcEncrypt", "CbcDecrypt"):
            yield buf(f"crypto.{name}{mode}", f"{key}, n16, msg, 288, out")
    yield ("net.resolve", 'println(net.resolve("127.0.0.1"));')
    yield ("net.resolve6", 'println(net.resolve6("::1"));')
    yield ("net.tcpListen6", 'println(net.tcpListen6("::1", 0) > 2);')
    yield ("net.tcpConnect6", 'println(net.tcpConnect6("::1", 1) < 0);')
    yield ("net.udpBind6", 'println(net.udpBind6("::1", 0) > 2);')
    yield ("net.udpSendTo6", 'println(net.udpSendTo6(-1, msg, 3, "::1", 9) < 0);')
    yield ("net.udpRecvFrom6", "println(net.udpRecvFrom6(-1, out) < 0);")
    for call in ('connect("127.0.0.1", 1)', 'connectVersion("127.0.0.1", 1, 12, 13)', 'listen("127.0.0.1", 0, "x", "y")',
                 'listenVersion("127.0.0.1", 0, "x", "y", 12, 13)', "accept(-1)", 'send(-1, "x")', "sendBytes(-1, msg, 3)",
                 "recvBytes(-1, out)", "protocolVersion(-1)", "close(-1)", 'dtlsListen("127.0.0.1", 0, "x", "y", 12, 13)',
                 "dtlsAccept(-1)", 'wrapFd(-1, 0, "h", "", 12, 13)'):
        yield (f"tls.{call.split('(')[0]}", f"println(tls.{call} < 1);")
    yield ("tls.recv", "println(tls.recv(-1, 10));")
    yield ("uuid.v4", "println(uuid.v4().len());")
    # The first 48 bits are milliseconds since 1970, here after November 2023.
    yield ("uuid.v7", 'const u = uuid.v7(); println(u.len()); println(u.slice(0, 2)); println(u.slice(14, 15));')
    yield ("uuid.nil", "println(uuid.nil());")
    u = '"6ba7b810-9dad-11d1-80b4-00c04fd430c8"'
    for name in ("isValid", "version", "variant"):
        yield one(f"uuid.{name}", u, '"bad"')
    for name in ("v3", "v5"):
        yield one(f"uuid.{name}", f'{u}, "example.com"')
    yield ("uuid.toBytes", f"println(uuid.toBytes({u}, out)); show(out);")
    yield ("uuid.fromBytes", "println(uuid.fromBytes(n16));")
    yield buf("bytes.copy", "out, msg, 200")
    yield buf("bytes.fill", "out, 7, 99")
    yield ("bytes.compare", "println(bytes.compare(msg, aad)); println(bytes.compare(aad, aad));")
    yield ("bytes.equal", "println(bytes.equal(msg, aad)); println(bytes.equal(aad, aad));")
    yield ("bytes.findByte", "println(bytes.findByte(msg, 14, 0)); println(bytes.findByte(aad, 99, 0));")
    for name in ("popcount", "clz", "ctz", "width", "bswap", "bitReverse", "isPow2"):
        yield one(f"bits.{name}", "40", "0x1234567890")
    for name in ("rotl", "rotr"):
        yield one(f"bits.{name}", "0x1234567890, 12")
    for name in ("iso8601", "year", "month", "day", "hour", "minute", "second", "weekday", "yearDay"):
        yield one(f"time.{name}", "1709210096", "0", "-86401")
    yield one("time.daysFromCivil", "2024, 2, 29", "1969, 12, 31")
    for name in ("base64UrlEncode", "base32Encode", "urlEncode"):
        yield one(f"encoding.{name}", '""', '"a b/c?"', LONG)


def source(functions, main):
    text = functions + main
    used = [m for m in IMPORTS if m + "." in text]
    return "".join(f'import * as {m} from "{m}";\n' for m in used) + SHOW + functions + "function main() {\n" + main + "\n}\n"


def build(compiler, target, text, path):
    path.with_suffix(".lm").write_text(text)
    done = subprocess.run([compiler, "build", path.with_suffix(".lm"), "--target", target, "-o", path], capture_output=True, text=True)
    return None if done.returncode == 0 else (done.stdout + done.stderr)[:600]


def main():
    args, reference = sys.argv[1:], None
    if "--reference" in args:
        at = args.index("--reference")
        reference, args = args[at + 1], args[:at] + args[at + 2:]
    compiler = str(Path(args[0]).resolve())
    host = ("macos-" if sys.platform == "darwin" else "linux-") + ("arm64" if platform.machine() in ("arm64", "aarch64") else "x86_64")
    target = args[1] if len(args) > 1 else {"linux-x86_64": "x86_64"}.get(host, host)
    runner = args[2:]
    tests = list(cases())
    # One program with every operation runs the case that its argument count selects.
    every = source("".join(f"function case{i}() {{\n{SETUP}    {body}\n}}\n" for i, (_, body) in enumerate(tests)),
                   "    const n = os.argStr(1);\n" + "".join(f'    if (n == "{i}") {{ case{i}(); }}\n' for i in range(len(tests))))

    def output(*command):
        try:
            ran = subprocess.run([*runner, *command], capture_output=True, timeout=30)
        except subprocess.TimeoutExpired:
            return "timeout", b""
        return ran.returncode, ran.stdout

    with tempfile.TemporaryDirectory() as folder:
        tmp = Path(folder)
        together = []
        for name, cc in (("every", compiler), ("reference", reference)):
            if cc:
                problem = build(cc, target, every, tmp / name)
                if problem:
                    raise SystemExit(f"FAIL {name}: {problem}")
                together.append(tmp / name)

        def run(number):
            exe = tmp / f"case{number}"
            problem = build(compiler, target, source("", SETUP + "    " + tests[number][1]), exe)
            if problem:
                return f"does not compile: {problem}", 0
            alone, size = output(exe), exe.stat().st_size
            exe.unlink()
            if alone[0] != 0 or not alone[1]:
                return f"alone: {alone}", size
            others = [output(other, str(number)) for other in together]
            return (None if all(o == alone for o in others) else f"alone {alone}, together {others}"), size

        failed = 0
        with concurrent.futures.ThreadPoolExecutor(min(8, os.cpu_count() or 1)) as pool:
            for (name, _), (problem, size) in zip(tests, pool.map(run, range(len(tests)))):
                if problem:
                    failed += 1
                    print(f"FAIL {name}: {problem}")
                elif os.environ.get("SIZES"):
                    print(f"{size:7d} {name}")
    print(f"{'FAIL' if failed else 'PASS'} {target}: {len(tests) - failed} of {len(tests)} operations work alone")
    return failed > 0


if __name__ == "__main__":
    sys.exit(main())
