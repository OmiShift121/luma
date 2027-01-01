#!/usr/bin/env python3
"""Build the native C/POSIX builtins for x86-64 Linux.

Assembles compiler/backend/x86_64/libc_ext/all.s and writes:
  x86_64/libc_ext_blob.lz.inc   all sections, LZSS-compressed
  x86_64/libc_ext_tab_blob.inc  section and relocation tables (bytes)
  x86_64/libc_ext_defs.inc      counts and indexes for codegen
  sema/modules/libc_ext_sigs.inc  names and signatures for name resolution
  docs/libc_builtins.md         the signature reference

Each function is a section. The compiler emits the sections a program reaches
by following the relocation table, so unused builtins cost nothing.
Needs clang or GNU as. Run after editing libc_ext/*.s or SIGS.
"""
import hashlib, shutil, struct, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from compress_blobs import lz_compress, lz_decompress, write_byte_inc

X64 = ROOT / "compiler/backend/x86_64"
# name: (parameters, result). "!" keeps the native code in programs linked
# against the C library; the others then bind to the library's symbol so that
# errno, the heap and the locale are shared with foreign code.
SIGS = """
Allocator
calloc(count: u64, size: u64): ptr
realloc(memory: ptr, size: u64): ptr
free(memory: ptr)
malloc_trim(keep: u64): i32
malloc(size: u64): ptr
Memory and strings
memcpy(to: ptr, from: ptr, size: u64): ptr
memmove(to: ptr, from: ptr, size: u64): ptr
memcmp(a: ptr, b: ptr, size: u64): i32
memmem(text: ptr, size: u64, needle: str, needleSize: u64): ptr
strlen(text: ptr): u64
strcmp(a: ptr, b: ptr): i32
strdup(text: ptr): ptr
strndup(text: ptr, size: u64): ptr
strstr(text: ptr, needle: str): str
strchr(text: str, byte: i32): ptr
strcasecmp(a: ptr, b: str): i32
strncasecmp(a: ptr, b: str, size: u64): i32
CRYPTO_memcmp(a: ptr, b: ptr, size: u64): i32 !
Sockets and files
socket(family: i32, kind: i32, protocol: i32): i32
bind(fd: i32, address: ptr, size: u32): i32
listen(fd: i32, backlog: i32): i32
accept4(fd: i32, address: ptr, size: ptr, flags: i32): i32
connect(fd: i32, address: ptr, size: u32): i32
setsockopt(fd: i32, level: i32, name: i32, value: ptr, size: u32): i32
getsockopt(fd: i32, level: i32, name: i32, value: ptr, size: ptr): i32
recv(fd: i32, to: ptr, size: u64, flags: i32): i64
send(fd: i32, from: ptr, size: u64, flags: i32): i64
read(fd: i32, to: ptr, size: u64): i64
close(fd: i32): i32
shutdown(fd: i32, how: i32): i32
write(fd: i32, from: ptr, size: u64): i64
pread(fd: i32, to: ptr, size: u64, offset: i64): i64
pwrite(fd: i32, from: ptr, size: u64, offset: i64): i64
lseek(fd: i32, offset: i64, whence: i32): i64
fsync(fd: i32): i32
openat(folder: i32, path: ptr, flags: i32, mode: u32): i32
mkdirat(folder: i32, path: ptr, mode: u32): i32
unlinkat(folder: i32, path: ptr, flags: i32): i32
stat(path: ptr, out: ptr): i32
fstat(fd: i32, out: ptr): i32
epoll
epoll_create1(flags: i32): i32
epoll_ctl(ep: i32, op: i32, fd: i32, event: ptr): i32
epoll_wait(ep: i32, events: ptr, max: i32, timeout: i32): i32
DNS
getaddrinfo(host: ptr, service: ptr, hints: ptr, result: ptr): i32
freeaddrinfo(list: ptr)
errno
__errno_location(): ptr
Signals
signal(number: i32, handler: ptr): ptr
sigemptyset(set: ptr): i32
sigaddset(set: ptr, number: i32): i32
sigprocmask(how: i32, set: ptr, old: ptr): i32
signalfd(fd: i32, set: ptr, flags: i32): i32
Time
clock_gettime(clock: i32, out: ptr): i32
time(out: ptr): i64
localtime_r(seconds: ptr, out: ptr): ptr
strftime(to: ptr, max: u64, format: str, parts: ptr): u64
TLS (OpenSSL)
TLS_client_method(): ptr @
SSL_CTX_new(method: ptr): ptr @
SSL_CTX_free(ctx: ptr) @
SSL_CTX_ctrl(ctx: ptr, command: i32, number: i64, data: ptr): i64 @
SSL_CTX_set_verify(ctx: ptr, mode: i32, callback: ptr) @
SSL_CTX_load_verify_locations(ctx: ptr, file: str, folder: ptr): i32 @
SSL_new(ctx: ptr): ptr @
SSL_set_fd(ssl: ptr, fd: i32): i32 @
SSL_set_connect_state(ssl: ptr) @
SSL_ctrl(ssl: ptr, command: i32, number: i64, data: ptr): i64 @
SSL_set1_host(ssl: ptr, host: ptr): i32 @
SSL_do_handshake(ssl: ptr): i32 @
SSL_read(ssl: ptr, to: ptr, size: i32): i32 @
SSL_write(ssl: ptr, from: ptr, size: i32): i32 @
SSL_get_error(ssl: ptr, result: i32): i32 @
SSL_free(ssl: ptr) @
ERR_clear_error() @
Digests, encoding and random bytes
SHA1(data: ptr, size: u64, out: ptr): ptr !
EVP_EncodeBlock(out: ptr, data: ptr, size: i32): i32 !
RAND_bytes(out: ptr, size: i32): i32 !
Formatting
luma_snprintf(out: ptr, size: u64, format: str, args: ptr, count: u64): i32 !
"""
GUARD = ("guard_on", "guard_alloc", "guard_size", "guard_free")    # left out of release builds
TYPES = {"": 0, "i64": 1, "ptr": 1, "str": 3, "i32": 7, "u32": 10, "u64": 11}   # TY_* in defs.inc


def check_types():
    defs = (ROOT / "compiler/common/defs.inc").read_text()
    for name, tag in (("VOID", 0), ("I64", 1), ("STR", 3), ("I32", 7), ("U32", 10), ("U64", 11)):
        if not any(line.split(",")[0].split()[-1:] == [f"TY_{name}"] and int(line.split(",")[1].split()[0]) == tag
                   for line in defs.splitlines() if line.startswith(".equ TY_")):
            raise SystemExit(f"TY_{name} changed in defs.inc; update TYPES")


def assemble(tmp: Path) -> bytes:
    obj = tmp / "lc.o"; src = X64 / "libc_ext"
    if sys.platform.startswith("linux") and shutil.which("as") and subprocess.run(["as", "--64", "-I", src, "-o", obj, src / "all.s"]).returncode == 0:
        return obj.read_bytes()
    subprocess.run(["clang", "-target", "x86_64-unknown-linux-gnu", "-x", "assembler", "-c", "-I", src, src / "all.s", "-o", obj], check=True)
    return obj.read_bytes()


def parse(data: bytes):
    shoff = struct.unpack_from("<Q", data, 40)[0]; num, strx = struct.unpack_from("<HH", data, 60)
    sec = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * 64) for i in range(num)]
    text = lambda base, off: data[base + off:data.index(b"\0", base + off)].decode()
    names = [text(sec[strx][4], s[0]) for s in sec]
    symtab = next(s for s in sec if s[1] == 2); stroff = sec[symtab[6]][4]
    syms = []
    for o in range(symtab[4], symtab[4] + symtab[5], 24):
        n, info, _, shndx, value, _ = struct.unpack_from("<IBBHQQ", data, o); syms.append((text(stroff, n), shndx, value))
    order = [i for i, n in enumerate(names) if n.startswith(".text.lc_")]
    index = {s: k for k, s in enumerate(order)}; bss = names.index(".bss")
    out = []
    for i in order:
        s = sec[i]; code = data[s[4]:s[4] + s[5]]; rels = []
        for r in sec:
            if r[1] != 4 or r[7] != i: continue
            for o in range(r[4], r[4] + r[5], 24):
                site, info, add = struct.unpack_from("<QQq", data, o); kind = info & 0xFFFFFFFF; name, shndx, value = syms[info >> 32]
                assert kind in (2, 4), f"{names[i]}: relocation type {kind}"
                if shndx == bss:
                    v = value + add + 4; assert v >= 0; rels.append((site, 0x80000000 | v))
                else:
                    assert shndx in index and value == 0 and add == -4, f"{names[i]} -> {name}{add:+d}"
                    rels.append((site, index[shndx]))
        out.append((names[i][9:], code, rels, s[8]))
    return out, sec[bss][5]


def byte_lines(data: bytes):
    return [".byte " + ",".join(f"0x{b:02x}" for b in data[o:o + 16]) for o in range(0, len(data), 16)]


def main():
    check_types()
    with tempfile.TemporaryDirectory() as tmp: secs, bss = parse(assemble(Path(tmp)))
    code, table, rels = bytearray(), bytearray(), bytearray()
    for name, body, rel, align in secs:
        assert align <= 16
        table += struct.pack("<IHHII", len(code), len(body), 16 if align > 1 else 1, len(rels) // 8, len(rel))
        code += body + b"\xcc" * (-len(body) % 16)
        for site, target in rel: rels += struct.pack("<II", site, target)
    number = {s[0]: i for i, s in enumerate(secs)}
    lz = lz_compress(bytes(code)); assert lz_decompress(lz) == code
    write_byte_inc(X64 / "libc_ext_blob.lz.inc", len(code), lz, hashlib.sha256(code).hexdigest()[:16])
    (X64 / "libc_ext_tab_blob.inc").write_text("\n".join(
        ["# Generated by tools/build_libc_ext.py: u32 offset, u16 size, alignment, u32 first relocation, count; then u32 site, target"] + byte_lines(bytes(table + rels))) + "\n")
    (X64 / "libc_ext_defs.inc").write_text(f"# Generated by tools/build_libc_ext.py\n.equ LX_NSEC,  {len(secs)}\n.equ LX_START, {number['start']}\n.equ LX_GUARD_OFF, {number['guard_off']}\n" + "".join(f".equ LX_{n.upper()}, {number[n]}\n" for n in GUARD) + f".equ LX_BSS,   {(bss + 63) & -64}\n")
    sigs, docs, count = [], [], 0
    for line in SIGS.strip().splitlines():
        if "(" not in line or line.startswith("TLS ("):
            docs += ["", f"## {line}", ""]; continue
        mark = line[-1] if line[-1] in "!@" else ""; sig = line.rstrip(" !@"); name, rest = sig.split("(", 1)
        args, ret = rest.rsplit(")", 1); params = [a.split(": ")[1] for a in args.split(", ") if a]
        # u8 flags (1 native when linked, 2 OpenSSL), section + 1, name size, result, parameter count, types, name
        sec = 0 if mark == "@" else number[name] + 1; assert sec < 256
        data = [{"": 0, "!": 1, "@": 2}[mark], sec, len(name), TYPES[ret.lstrip(": ")], len(params)] + [TYPES[p] for p in params]
        sigs.append(f'.byte {",".join(map(str, data))}\n.ascii "{name}"'); docs.append(f"- `{sig}`"); count += 1
    (ROOT / "compiler/sema/modules/libc_ext_sigs.inc").write_text("# Generated by tools/build_libc_ext.py\n" + "\n".join(sigs) + "\n.byte 255\n")
    doc = ROOT / "docs/libc_builtins.md"
    if doc.exists():
        head = doc.read_text().split("<!-- signatures -->")[0]
        doc.write_text(head + "<!-- signatures -->\n" + "\n".join(docs).strip() + "\n")
    print(f"{count} builtins, {len(secs)} sections, {len(code)} bytes -> {len(lz)} compressed, {len(rels) // 8} relocations, {bss} bytes of state")


if __name__ == "__main__": main()
