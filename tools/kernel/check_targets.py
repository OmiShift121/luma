#!/usr/bin/env python3
"""Compile a freestanding Luma component and optionally test its ABI under QEMU."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import NamedTuple


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EXAMPLE = ROOT / "examples/linux_component/component.lm"
COMMON = (
    "-std=gnu11 -O2 -Werror -ffreestanding -nostdinc -fno-pic -fno-PIE "
    "-fno-stack-protector -fno-strict-aliasing -fno-asynchronous-unwind-tables "
    "-fno-unwind-tables"
)
CLANG_FLAGS = ["-fno-vectorize", "-fno-slp-vectorize"]


class Target(NamedTuple):
    triple: str
    machine: int
    bits: int
    order: str
    flags: str
    entry: str = ""
    format: str = "ELF"


# Each profile picks one ABI from arch/*/Makefile. A real kernel gets its flags
# from Kbuild. Only the separate test executable calls Linux exit(probe()).
X86 = "-mno-sse -mno-sse2 -mno-mmx -mno-avx -mno-3dnow -mno-sse4a"
ARM = "-march=armv7-a -marm -mabi=aapcs-linux -msoft-float -mno-unaligned-access"
RV = "-mcmodel=medany -mno-relax -mno-save-restore"
MIPS = "-G0 -mno-abicalls -msoft-float"
PPC = "-msoft-float -mno-altivec -mno-vsx -mno-mma"
ARM_START = "bl probe; mov r7, #1; svc #0"
A64_START = "bl probe; mov x8, #93; svc #0"
RV_START = "call probe; li a7, 93; ecall"
MIPS_START = "jal probe; nop; move $4, $2; li $2, 4001; syscall"
MIPS64_START = "jal probe; nop; move $4, $2; li $2, 5058; syscall"
PPC64_START = "lis 2, .TOC.@ha; addi 2, 2, .TOC.@l; stdu 1, -64(1); bl probe; nop; li 0, 1; sc"
CLANG_TARGETS = {
    "x86_64": Target("x86_64-linux-gnu", 62, 64, "little",
                     X86 + " -march=x86-64 -mno-80387 -mno-red-zone -mcmodel=kernel -mstack-alignment=8",
                     "call probe; mov %eax, %edi; mov $60, %eax; syscall"),
    "i386": Target("i386-linux-gnu", 3, 32, "little",
                   X86 + " -march=i686 -msoft-float -mregparm=3 -freg-struct-return -mstack-alignment=4",
                   "call probe; mov %eax, %ebx; mov $1, %eax; int $0x80"),
    "arm": Target("arm-linux-gnueabi", 40, 32, "little", ARM, ARM_START),
    "armeb": Target("armeb-linux-gnueabi", 40, 32, "big", ARM, ARM_START),
    "aarch64": Target("aarch64-linux-gnu", 183, 64, "little", "-mgeneral-regs-only", A64_START),
    "aarch64_be": Target("aarch64_be-linux-gnu", 183, 64, "big", "-mgeneral-regs-only", A64_START),
    "riscv32": Target("riscv32-linux-gnu", 243, 32, "little", RV + " -march=rv32ima -mabi=ilp32", RV_START),
    "riscv64": Target("riscv64-linux-gnu", 243, 64, "little", RV + " -march=rv64ima -mabi=lp64", RV_START),
    "loongarch32": Target("loongarch32-linux-gnusf", 258, 32, "little",
                          "-march=la32v1.0 -mabi=ilp32s -msoft-float -mno-relax"),
    "loongarch64": Target("loongarch64-linux-gnusf", 258, 64, "little",
                          "-march=loongarch64 -mabi=lp64s -msoft-float -mno-relax",
                          "bl probe; li.w $a7, 93; syscall 0"),
    "mips": Target("mips-linux-gnu", 8, 32, "big", MIPS + " -march=mips32r2 -mabi=32", MIPS_START),
    "mipsel": Target("mipsel-linux-gnu", 8, 32, "little", MIPS + " -march=mips32r2 -mabi=32", MIPS_START),
    "mips64": Target("mips64-linux-gnuabi64", 8, 64, "big", MIPS + " -march=mips64r2 -mabi=64", MIPS64_START),
    "mips64el": Target("mips64el-linux-gnuabi64", 8, 64, "little",
                       MIPS + " -march=mips64r2 -mabi=64", MIPS64_START),
    "ppc": Target("powerpc-linux-gnu", 20, 32, "big", PPC + " -mcpu=powerpc",
                  "stwu 1, -32(1); bl probe; li 0, 1; sc"),
    "ppc64": Target("powerpc64-linux-gnu", 21, 64, "big", PPC + " -mcpu=power8 -mabi=elfv2", PPC64_START),
    "ppc64le": Target("powerpc64le-linux-gnu", 21, 64, "little",
                      PPC + " -mcpu=power8 -mabi=elfv2", PPC64_START),
    "s390x": Target("s390x-linux-gnu", 22, 64, "big", "-march=z10 -mpacked-stack -mbackchain -msoft-float",
                    "aghi %r15, -160; brasl %r14, probe; svc 1"),
    "hexagon": Target("hexagon-linux-musl", 164, 32, "little",
                      "-mv68 -G0 -fno-short-enums -mlong-calls -ffixed-r19",
                      "call probe; r6 = #93; trap0(#1)"),
    "sparc": Target("sparc-linux-gnu", 2, 32, "big", "-mcpu=v8 -mno-fpu",
                    "call probe; nop; mov 1, %g1; ta 0x10"),
    "sparc64": Target("sparc64-linux-gnu", 43, 64, "big", "-mcpu=ultrasparc -mcmodel=medlow -mno-fpu",
                      "call probe; nop; mov 1, %g1; ta 0x6d"),
    "windows-i386": Target("i386-pc-windows-msvc", 0x14C, 32, "little", X86, format="COFF"),
    "windows-x86_64": Target("x86_64-pc-windows-msvc", 0x8664, 64, "little", X86, format="COFF"),
    "windows-arm": Target("armv7-pc-windows-msvc", 0x1C4, 32, "little", "-mfpu=none", format="COFF"),
    "windows-arm64": Target("aarch64-pc-windows-msvc", 0xAA64, 64, "little",
                            "-mgeneral-regs-only", format="COFF"),
    "macos-x86_64": Target("x86_64-apple-macos11", 0x1000007, 64, "little", X86, format="Mach-O"),
    "macos-arm64": Target("arm64-apple-macos11", 0x100000C, 64, "little",
                          "-mgeneral-regs-only", format="Mach-O"),
    "wasm32": Target("wasm32-unknown-unknown", 0, 32, "little", "-mno-simd128", format="Wasm"),
    "wasm64": Target("wasm64-unknown-unknown", 0, 64, "little", "-mno-simd128", format="Wasm"),
}

# kernel.org's nolibc toolchains, selected by the Linux architecture name.
GCC_TARGETS = {
    "alpha": Target("alpha-linux", 0x9026, 64, "little",
                    "-mcpu=ev56 -mtune=ev6 -mno-fp-regs -ffixed-8 -Wa,-mev6",
                    "br $gp, 0f; 0: ldgp $gp, 0($gp); lda $27, probe; jsr $26, ($27), probe; "
                    "mov $0, $16; lda $0, 1; callsys"),
    "arc": Target("arc-linux", 195, 32, "little",
                  "-mcpu=hs38 -mmedium-calls -mswape -mno-unaligned-access -mno-sdata"),
    "csky": Target("csky-linux", 252, 32, "little",
                   "-mcpu=ck810 -Wa,-mcpu=ck810 -msoft-float -mdiv -mno-stack-size -mlittle-endian"),
    "m68k": Target("m68k-linux", 4, 32, "big", "-m68040 -ffixed-a2 -msoft-float",
                   "jsr probe; movel %d0, %d1; moveq #1, %d0; trap #0"),
    "microblaze": Target("microblaze-linux", 189, 32, "big", "-mcpu=v7.10.d -mbig-endian",
                         "brlid r15,probe; nop; add r5,r3,r0; addik r12,r0,1; brki r14,8"),
    "nios2": Target("nios2-linux", 113, 32, "little", "-march=r1 -mno-hw-mul -mno-hw-div"),
    "openrisc": Target("or1k-linux", 92, 32, "big", "-msfimm -mshftimm -msoft-mul -msoft-div",
                       "l.jal probe; l.nop; l.add r3,r11,r0; l.ori r11,r0,93; l.sys 1"),
    "parisc": Target("hppa-linux", 15, 32, "big",
                     "-march=1.1 -mno-space-regs -mfast-indirect-calls -mdisable-fpregs -mlong-calls",
                     ".import $global$; ldil L%$global$, %dp; ldo R%$global$(%dp), %dp; "
                     "bl probe,%rp; nop; copy %r28, %r26; ble 0x100(%sr2,%r0); ldi 1,%r20"),
    "sh": Target("sh4-linux", 42, 32, "little", "-m4-nofpu -ml -mno-fdpic",
                 "bsr probe; nop; mov r0,r4; mov #1,r3; trapa #31"),
    "xtensa": Target("xtensa-linux", 94, 32, "big",
                     "-mlongcalls -mtext-section-literals -mforce-no-pic -mabi=call0"),
}
TARGETS = {**CLANG_TARGETS, **GCC_TARGETS}


def audit(path, target, export=None, imports=()):
    with path.open("rb") as obj:
        header = obj.read(20)
    if target.format != "ELF":
        # Check the file type and CPU rather than accepting a host object.
        if target.format == "Wasm":
            # Clang stores memory width in the target_features custom section.
            data = path.read_bytes()
            valid = (header[:8] == b"\0asm\x01\0\0\0" and b"\x07linking" in data and
                     b"\x0ftarget_features" in data and (b"+\x08memory64" in data) == (target.bits == 64))
        elif target.format == "COFF":
            valid = (len(header) == 20 and int.from_bytes(header[:2], "little") == target.machine
                     and header[16:18] == b"\0\0")  # No PE optional header
        else:
            valid = (header[:4] == b"\xcf\xfa\xed\xfe" and
                     int.from_bytes(header[4:8], "little") == target.machine and
                     int.from_bytes(header[12:16], "little") == 1)  # MH_OBJECT
        if not valid:
            raise ValueError(f"expected a {target.triple} {target.format} object")
        return
    order = target.order
    if (header[:4] != b"\x7fELF" or len(header) != 20 or
            header[4] != target.bits // 32 or header[5] != (1 if order == "little" else 2) or
            int.from_bytes(header[16:18], order) != 1 or
            int.from_bytes(header[18:20], order) != target.machine):
        raise ValueError(f"expected a {target.bits}-bit {order}-endian {target.triple} ELF object")
    if export is None:
        return
    env = dict(os.environ, LC_ALL="C")
    symbols = subprocess.check_output(["readelf", "-Ws", path], text=True, env=env)
    undefined, functions = set(), set()
    for row in symbols.splitlines():
        fields = row.split()
        if len(fields) < 8 or not fields[0].endswith(":"):
            continue
        if fields[-2] == "UND":
            undefined.add(fields[-1])
        elif fields[3:5] == ["FUNC", "GLOBAL"]:
            functions.add(fields[-1])
    if target.machine == 21:
        undefined.discard(".TOC.")  # PowerPC64 linker-defined table of contents
    if functions != {export} or undefined != set(imports):
        raise ValueError(f"{path.name}: unexpected exports {functions} or imports {undefined}")
    if imports:
        relocations = subprocess.check_output(["readelf", "-Wr", path], text=True, env=env)
        if not set(imports).issubset(relocations.split()):
            raise ValueError(f"{path.name}: missing callback relocation")


def build(args, directory, source, arrays, name):
    target = TARGETS[name]
    linker = args.lld
    emulator = "qemu-" + name
    if name in GCC_TARGETS:
        prefix = args.gcc_directory / target.triple / "bin" / target.triple
        cc = [f"{prefix}-gcc", "-fno-tree-vectorize"]
        linker = f"{prefix}-ld"
        emulator = "qemu-" + target.triple.split("-")[0]
    else:
        cc = [args.clang, "--target=" + target.triple, *CLANG_FLAGS]
        if name == "sparc" and args.run:
            # LLD emits SPARC64 executables only.
            linker = args.gcc_directory / "sparc-linux/bin/sparc-linux-ld"
    cc.extend(COMMON.split() + target.flags.split())
    obj = directory / (name + ".o")
    subprocess.run([*cc, "-c", source, "-o", obj], check=True)
    if args.source:
        audit(obj, target)
    else:
        audit(obj, target, "accountBytes", ("recordTotal",))
    if arrays:
        slots = directory / (name + "-arrays.o")
        subprocess.run([*cc, "-c", arrays, "-o", slots], check=True)
        audit(slots, target, "slotValue")
    if args.run:
        probe = directory / "probe.o"
        exe = directory / "test"
        entry = ".text\\n.global _start\\n_start:\\n" + target.entry.replace("; ", "\\n")
        code = (HERE / "probe.c").read_text() + f'\n__asm__("{entry}\\n");\n'
        subprocess.run([*cc, "-DLUMA_ARRAY_PROBE", "-x", "c", "-c", "-", "-o", probe],
                       input=code, text=True, check=True)
        subprocess.run([linker, "-static", "-e", "_start", probe, obj, slots, "-o", exe], check=True)
        subprocess.run([emulator, exe], check=True, timeout=10)
    if args.output:
        shutil.copyfile(obj, args.output)
    print(f"PASS {name} {target.format}{target.bits} {target.order}-endian" +
          (" QEMU user ABI" if args.run else " object"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", default=ROOT / "build/luma")
    parser.add_argument("--clang", default="clang")
    parser.add_argument("--lld", default="ld.lld")
    parser.add_argument("--gcc-directory", type=Path,
                        help="also check GCC targets in a kernel.org gcc-*-nolibc directory")
    parser.add_argument("--list", action="store_true", help="show the target profiles and test coverage")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--target", action="append", choices=TARGETS, help="repeat to select profiles")
    selection.add_argument("--triple", help="build for a custom Clang target without a profile audit")
    parser.add_argument("--cflag", action="append", default=[], help="repeat --cflag=-... with --triple")
    parser.add_argument("--run", action="store_true", help="link the example driver and run under QEMU user mode")
    parser.add_argument("--source", type=Path, help="build your own .lm file for one profile")
    parser.add_argument("-o", "--output", type=Path, help="save the relocatable object")
    args = parser.parse_args()
    if args.list:
        for name, profile in TARGETS.items():
            check = "object + QEMU user" if profile.entry else "object only"
            if name == "sparc":
                check += " (requires sparc-linux-ld)"
            compiler = "GCC" if name in GCC_TARGETS else "Clang"
            print(f"{name:16} {profile.triple:26} {compiler:7} {profile.format:7} {check}")
        return 0
    if args.cflag and not args.triple:
        parser.error("--cflag requires --triple")
    if args.triple and (args.run or not args.output):
        parser.error("--triple requires -o and cannot be used with --run")
    if args.source and (args.run or not args.output):
        parser.error("--source requires -o and cannot be used with --run")
    if args.output and not args.triple and len(args.target or []) != 1:
        parser.error("-o requires exactly one --target")
    source_path = args.source or EXAMPLE
    if args.output and (args.output.resolve() == source_path.resolve() or
                        (args.output.exists() and args.output.samefile(source_path))):
        parser.error("input and output paths must differ")
    defaults = TARGETS if args.gcc_directory else CLANG_TARGETS
    names = args.target or [name for name, target in defaults.items()
                            if not args.run or (target.entry and (args.gcc_directory or name != "sparc"))]
    if not args.gcc_directory and any(name in GCC_TARGETS or (args.run and name == "sparc") for name in names):
        parser.error("GCC profiles and SPARC32 QEMU tests require --gcc-directory")
    if args.run:
        for name in names:
            if not TARGETS[name].entry:
                parser.error(f"{name} supports object checks only")
    with tempfile.TemporaryDirectory(prefix="luma-kernel-") as temp:
        directory = Path(temp)
        source = directory / "component.c"
        subprocess.run([args.luma, "build", "--target", "linux-kernel-c", "--release",
                        args.source or EXAMPLE, "-o", source], check=True)
        if args.triple:
            obj = directory / "custom.o"
            subprocess.run([args.clang, "--target=" + args.triple, *COMMON.split(), *CLANG_FLAGS, *args.cflag,
                            "-c", source, "-o", obj], check=True)
            shutil.copyfile(obj, args.output)
            print(f"Built {args.output} for {args.triple} without a profile audit")
            return 0
        # Keep user-supplied sources and saved component objects independent
        # of the extra test fixture. Every QEMU run links both components.
        arrays = None
        if args.run or not args.output:
            arrays = directory / "arrays.c"
            subprocess.run([args.luma, "build", "--target", "linux-kernel-c", "--release",
                            HERE / "arrays.lm", "-o", arrays], check=True)
        failed = []
        for name in names:
            try:
                build(args, directory, source, arrays, name)
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                failed.append(name)
                print(f"FAIL {name} {error}", file=sys.stderr)
        print(f"{len(names) - len(failed)} passed, {len(failed)} failed")
        return int(bool(failed))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
