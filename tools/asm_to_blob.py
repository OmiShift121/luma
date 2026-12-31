#!/usr/bin/env python3
"""
tools/asm_to_blob.py
Pure-Assembly to position-independent machine-code blob (.inc) builder.
Assembles hand-written ARM64 (.s) or x86_64 (.s) directly via assembler only (NO C!),
verifies 0 relocations and 0 undefined symbols, and emits .long / .byte .inc tables.
"""
import base64, os, struct, subprocess, sys, tempfile


def extract_macho_text(obj_path: str) -> bytes:
    data = open(obj_path, "rb").read()
    magic, cputype, cpusub, filetype, ncmds, sizeofcmds, flags, res = struct.unpack_from("<IIIIIIII", data, 0)
    assert magic == 0xFEEDFACF, f"Not Mach-O 64: {hex(magic)}"
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            soff = off + 72
            for _ in range(nsects):
                sectname = data[soff:soff + 16].rstrip(b"\x00").decode()
                segname = data[soff + 16:soff + 32].rstrip(b"\x00").decode()
                addr, size, foff, align, reloff, nreloc, sflags = struct.unpack_from("<QQIIIII", data, soff + 32)
                if segname == "__TEXT" and sectname == "__text":
                    if nreloc != 0:
                        r_out = subprocess.check_output(["otool", "-rv", obj_path], text=True)
                        raise RuntimeError(f"Expected 0 relocations in __TEXT,__text, found {nreloc}:\n{r_out[:2000]}")
                    return data[foff:foff + size]
                soff += 80
        off += cmdsize
    raise RuntimeError("__TEXT,__text section not found")


def extract_elf64_text(obj_path: str) -> bytes:
    data = open(obj_path, "rb").read()
    assert data[:4] == b"\x7fELF" and data[4] == 2, "Not ELF64"
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
    shstr_off = struct.unpack_from("<Q", data, e_shoff + e_shstrndx * e_shentsize + 24)[0]
    text_bytes = None
    for i in range(e_shnum):
        so = e_shoff + i * e_shentsize
        sh_name, sh_type, sh_flags, sh_addr, sh_off, sh_size = struct.unpack_from("<IIQQQQ", data, so)
        end = data.index(b"\x00", shstr_off + sh_name)
        name = data[shstr_off + sh_name:end].decode()
        if name == ".rela.text" and sh_size != 0:
            r_out = subprocess.check_output(["objdump", "-r", obj_path], text=True)
            raise RuntimeError(f"Expected 0 relocations in .text, found:\n{r_out[:2000]}")
        if name == ".text":
            text_bytes = data[sh_off:sh_off + sh_size]
    if text_bytes is None:
        raise RuntimeError(".text section not found")
    return text_bytes


def emit_luma_blob(blob: bytes, luma_out: str, fn_name: str, arch: str):
    b64 = base64.b64encode(blob).decode("ascii")
    chunks = [b64[i:i + 1024] for i in range(0, len(b64), 1024)]
    lines = [
        f"// Generated from pure {arch} assembly ({len(blob)} bytes, 0 relocations)",
        'import { emit8 } from "../../common/defs.lm";',
        "",
        "function b64Val(c: i64): i64 {",
        "    if (c >= 65 && c <= 90) { return c - 65; }",
        "    if (c >= 97 && c <= 122) { return c - 71; }",
        "    if (c >= 48 && c <= 57) { return c + 4; }",
        "    if (c == 43) { return 62; }",
        "    if (c == 47) { return 63; }",
        "    return -1;",
        "}",
        "",
        "function emitB64Chunk(ir: i64[], mem: u8[], s: str) {",
        "    const n = s.len() as i64;",
        "    let i: i64 = 0;",
        "    while (i + 3 < n) {",
        "        const a = b64Val(s[i] as i64);",
        "        const b = b64Val(s[i + 1] as i64);",
        "        const c = b64Val(s[i + 2] as i64);",
        "        const d = b64Val(s[i + 3] as i64);",
        "        emit8(ir, mem, (a << 2) | (b >> 4));",
        "        if (c >= 0) { emit8(ir, mem, ((b & 15) << 4) | (c >> 2)); }",
        "        if (d >= 0) { emit8(ir, mem, ((c & 3) << 6) | d); }",
        "        i = i + 4;",
        "    }",
        "}",
        "",
        f"export function {fn_name}(ir: i64[], mem: u8[]) {{",
    ]
    for ch in chunks:
        lines.append(f'    emitB64Chunk(ir, mem, "{ch}");')
    lines.append("}")
    open(luma_out, "w").write("\n".join(lines) + "\n")
    print(f"Emitted {luma_out}: {len(blob)} bytes ({len(chunks)} chunks)")


def assemble_blob(arch: str, src_s: str, out_inc: str, luma_out: str = "", luma_fn: str = ""):
    is_arm64 = (arch == "arm64")
    with tempfile.TemporaryDirectory() as td:
        obj = os.path.join(td, "blob.o")
        if is_arm64:
            cmd = ["clang", "-arch", "arm64", "-x", "assembler", "-c", "-march=armv8.2-a+crypto+crc+sha3", src_s, "-o", obj]
            subprocess.check_call(cmd)
            nm_out = subprocess.check_output(["nm", "-u", obj], text=True).strip()
            if nm_out:
                raise RuntimeError(f"Undefined external symbols in {src_s}:\n{nm_out}")
            blob = extract_macho_text(obj)
        else:
            cmd = ["clang", "-target", "x86_64-unknown-linux-gnu", "-x", "assembler", "-c", src_s, "-o", obj]
            subprocess.check_call(cmd)
            blob = extract_elf64_text(obj)
        base = os.path.basename(src_s)
        if is_arm64:
            while len(blob) % 4 != 0:
                blob += b"\x1f\x20\x03\xd5"
            words = struct.unpack(f"<{len(blob) // 4}I", blob)
            lines = [f"# Generated from pure ARM64 assembly {base} ({len(blob)} bytes, 0 relocations)"]
            for i in range(0, len(words), 8):
                chunk = ", ".join(f"0x{w:08x}" for w in words[i:i + 8])
                lines.append(f"    .long {chunk}")
            open(out_inc, "w").write("\n".join(lines) + "\n")
        else:
            lines = [f"# Generated from pure x86_64 assembly {base} ({len(blob)} bytes, 0 relocations)"]
            for i in range(0, len(blob), 16):
                chunk = ", ".join(f"0x{b:02x}" for b in blob[i:i + 16])
                lines.append(f"    .byte {chunk}")
            open(out_inc, "w").write("\n".join(lines) + "\n")
        print(f"Assembled {out_inc}: {len(blob)} bytes (pure {arch} asm, 0 relocations)")
        if luma_out and luma_fn:
            emit_luma_blob(blob, luma_out, luma_fn, arch)


if __name__ == "__main__":
    if len(sys.argv) not in (4, 6):
        print("Usage: asm_to_blob.py <arm64|x86_64> <input.s> <output.inc> [<luma_out.lm> <luma_fn>]", file=sys.stderr)
        sys.exit(1)
    if len(sys.argv) == 6:
        assemble_blob(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
    else:
        assemble_blob(sys.argv[1], sys.argv[2], sys.argv[3])
