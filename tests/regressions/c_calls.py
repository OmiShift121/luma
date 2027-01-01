#!/usr/bin/env python3
"""The x86-64 System V calling convention, both ways, with random functions.

C calls Luma, directly and through a Luma function: registers that must survive hold markers, unused halves of 32-bit and 8-bit
arguments hold junk, up to 16 arguments (so general and xmm registers both run out), slices as
a pointer and a length. Luma calls C: the callee
checks the 16-byte stack alignment and the direction flag, then destroys every register it is
allowed to, and returns 32-bit results with junk in the upper half. Results are compared with
the same arithmetic done here.

Usage: c_calls.py LUMA [SEED] [FUNCTIONS]. Needs x86-64 Linux and a C compiler; else it says SKIP.
"""
import os
import platform
import random
import shutil
import struct
import subprocess
import sys
import tempfile

LUMA = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "build/luma")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
COUNT = int(sys.argv[3]) if len(sys.argv) > 3 else 150

HARNESS = r"""
#include <stdio.h>
#include <string.h>
typedef unsigned long u64;
long arr[] = { 41, -7, 1L << 40, 12, 9 };
u64 regs_i[6], stack_a[40], n_stack, out_i, bad_regs, bad_stack; double regs_f[8], out_f;
void *target; u64 save_sp;
__asm__(".intel_syntax noprefix\n.text\n"
"trampoline: push rbx; push rbp; push r12; push r13; push r14; push r15; sub rsp, 8\n"
" mov [rip+save_sp], rsp\n"
" mov rcx, [rip+n_stack]; mov rax, rcx; inc rax; and rax, -2; shl rax, 3; sub rsp, rax\n"
" lea rsi, [rip+stack_a]; xor edx, edx\n"
"1: cmp rdx, rcx; jae 2f; mov rax, [rsi+rdx*8]; mov [rsp+rdx*8], rax; inc rdx; jmp 1b\n"
"2: lea rax, [rip+regs_f]\n"
" movsd xmm0,[rax]; movsd xmm1,[rax+8]; movsd xmm2,[rax+16]; movsd xmm3,[rax+24]\n"
" movsd xmm4,[rax+32]; movsd xmm5,[rax+40]; movsd xmm6,[rax+48]; movsd xmm7,[rax+56]\n"
" mov rdi,[rip+regs_i]; mov rsi,[rip+regs_i+8]; mov rdx,[rip+regs_i+16]\n"
" mov rcx,[rip+regs_i+24]; mov r8,[rip+regs_i+32]; mov r9,[rip+regs_i+40]\n"
" mov rbx, 0x1111111111111111; mov rbp, 0x2222222222222222; mov r12, 0x3333333333333333\n"
" mov r13, 0x4444444444444444; mov r14, 0x5555555555555555; mov r15, 0x6666666666666666\n"
" mov rax, 0x7777777777777777; mov r10, rax; mov r11, rax\n"
" call [rip+target]\n"
" mov [rip+out_i], rax; movsd [rip+out_f], xmm0\n"
" pushfq; pop rcx; and ecx, 0x400\n"
" mov rax, 0x1111111111111111; xor rax, rbx; or rcx, rax\n"
" mov rax, 0x2222222222222222; xor rax, rbp; or rcx, rax\n"
" mov rax, 0x3333333333333333; xor rax, r12; or rcx, rax\n"
" mov rax, 0x4444444444444444; xor rax, r13; or rcx, rax\n"
" mov rax, 0x5555555555555555; xor rax, r14; or rcx, rax\n"
" mov rax, 0x6666666666666666; xor rax, r15; or rcx, rax\n"
" or [rip+bad_regs], rcx\n"
" mov rsp, [rip+save_sp]; add rsp, 8; pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx; ret\n"
".macro CB name\n .globl \\name\n\\name: lea rax, [rsp+8]; and eax, 15; or [rip+bad_stack], rax\n"
" pushfq; pop rax; and eax, 0x400; or [rip+bad_stack], rax\n"
" push rbp; mov rbp, rsp; push [rbp+24]; push [rbp+16]; call \\name\\()_c; mov rsp, rbp; pop rbp\n"
" mov rcx, 0x8888888888888888; mov rdx, rcx; mov rsi, rcx; mov rdi, rcx; mov r8, rcx; mov r9, rcx\n"
" mov r10, rcx; mov r11, rcx; movq xmm1, rcx\n"
" .irp n,2,3,4,5,6,7,8,9,10,11,12,13,14,15\n movaps xmm\\n, xmm1\n .endr\n.endm\n"
"CB cb_i\n movaps xmm0, xmm1\n ret\n"
"CB cb_w\n mov eax, eax; mov rcx, 0xABCDEF0100000000; or rax, rcx; movaps xmm0, xmm1\n ret\n"
"CB cb_f\n mov rax, rcx\n ret\n"
"CB cb_8\n movaps xmm0, xmm1\n ret\n"
".att_syntax\n");
void trampoline(void);
long cb_i_c(long a, int b, double c) { return (long)((u64)a * 3 + (u64)((long)b * 5) + (u64)(long)c); }
int cb_w_c(unsigned char a, long b) { return (int)((u64)a * 7 + (u64)b); }
double cb_f_c(double x, long a) { return x * 0.5 + (double)(a & 1023); }
long cb_8_c(long a, long b, long c, long d, long e, long f, long g, long h)
{ return (long)((u64)a + 2*(u64)b + 3*(u64)c + 4*(u64)d + 5*(u64)e + 6*(u64)f + 7*(u64)g + 8*(u64)h); }
__attribute__((unused)) static void *keep[] = { cb_i_c, cb_w_c, cb_f_c, cb_8_c };
"""
M = (1 << 64) - 1
ARR = [41, -7, 1 << 40, 12, 9]
CTYPE = {"i8": "signed char", "i16": "short", "i32": "int", "u8": "unsigned char", "u16": "unsigned short",
         "u32": "unsigned", "i64": "long", "f32": "float", "f64": "double"}
WIDTH = {"i8": 8, "i16": 16, "i32": 32, "u8": 8, "u16": 16, "u32": 32, "bool": 1, "i64": 64}


def i64(v):
    v &= M
    return v - (1 << 64) if v >> 63 else v


def narrow(v, t):
    """The value of the low bits of `v` as type `t`"""
    w = WIDTH[t]
    v &= (1 << w) - 1
    return v - (1 << w) if t[0] == "i" and v >> (w - 1) else v


def i32(v):
    return narrow(v, "i32")


def make(r, k):
    """One function: (source, parameter types, model)"""
    kinds = [r.choice(["i64", "i64", "i64", "f64", "f64", "f32", "i8", "i16", "i32", "u8", "u16", "u32", "bool", "i64[]"])
             for _ in range(r.randint(0, r.choice([8, 16])))]
    ret_t = r.choice(["i64", "i64", "i64", "f64", "f64", "f32", "i8", "i16", "i32", "u8", "u16", "u32"])
    ret_f = ret_t[0] == "f"
    lines, steps = [], []
    ints, flts = ["s"], ["q"]
    lines.append(f"    let s: i64 = {r.randint(-99, 99)};".replace("= -", "= 0 - "))
    first = int(lines[0].split("=")[1].strip(" ;").replace("0 - ", "-"))
    lines.append("    let q: f64 = 1.5;")
    steps.append(lambda e: e.update(s=first, q=1.5))
    for n, t in enumerate(kinds):
        p = f"p{n}"
        if t == "f64":
            flts.append(p)
        elif t == "f32":
            lines.append(f"    let g{n}: f64 = {p} as f64;")
            steps.append(lambda e, n=n, p=p: e.__setitem__(f"g{n}", e[p]))
            flts.append(f"g{n}")
        elif t == "i64[]":
            lines.append(f"    let w{n}: i64 = {p}.len() *% 1000 +% {p}[{p}.len() - 1];")
            steps.append(lambda e, n=n, p=p: e.__setitem__(f"w{n}", len(e[p]) * 1000 + e[p][-1]))
            ints.append(f"w{n}")
        elif t == "bool":
            lines.append(f"    let w{n}: i64 = 5;\n    if ({p}) {{ w{n} = 11; }}")
            steps.append(lambda e, n=n, p=p: e.__setitem__(f"w{n}", 11 if e[p] else 5))
            ints.append(f"w{n}")
        else:
            lines.append(f"    let w{n}: i64 = {p} as i64;")
            steps.append(lambda e, n=n, p=p: e.__setitem__(f"w{n}", e[p]))
            ints.append(f"w{n}")
    for n in range(r.randint(0, 9)):               # many live variables
        a, b, c = r.choice(ints), r.choice(ints), r.randint(1, 99)
        lines.append(f"    let v{n}: i64 = {a} *% {c} +% {b};")
        steps.append(lambda e, n=n, a=a, b=b, c=c: e.__setitem__(f"v{n}", i64(e[a] * c + e[b])))
        ints.append(f"v{n}")
    times = r.choice([1, 1, 3, 7])
    body, acts = [], []
    for _ in range(r.randint(1, 5)):
        d, a, b = r.choice(ints), r.choice(ints), r.choice(ints)
        x, kind = r.choice(flts), r.randrange(7)
        if kind == 0:
            body.append(f"unsafe {{ {d} = {d} +% cb_i({a}, i as i32, {x}); }}")
            acts.append(lambda e, i, d=d, a=a, x=x: e.__setitem__(d, i64(e[d] + e[a] * 3 + i * 5 + int(e[x]))))
        elif kind == 1:
            body.append(f"unsafe {{ {d} = {d} +% (cb_w(i as u8, {a}) as i64); }}")
            acts.append(lambda e, i, d=d, a=a: e.__setitem__(d, i64(e[d] + i32(i * 7 + e[a]))))
        elif kind == 2:
            body.append(f"unsafe {{ q = cb_f({x}, {a}); }}")
            acts.append(lambda e, i, a=a, x=x: e.__setitem__("q", e[x] * 0.5 + (e[a] & 1023)))
        elif kind == 3:
            args = [r.choice(ints) for _ in range(8)]
            body.append(f"unsafe {{ {d} = cb_8({', '.join(args)}); }}")
            acts.append(lambda e, i, d=d, args=args: e.__setitem__(d, i64(sum((m + 1) * e[v] for m, v in enumerate(args)))))
        elif kind == 4:
            body.append(f"{d} = {a} *% {b} +% i;")
            acts.append(lambda e, i, d=d, a=a, b=b: e.__setitem__(d, i64(e[a] * e[b] + i)))
        elif kind == 5:
            body.append(f"q = q + {x};")
            acts.append(lambda e, i, x=x: e.__setitem__("q", e["q"] + e[x]))
        else:
            body.append(f"if ({a} < {b}) {{ {d} = {d} +% 1; }} else {{ {d} = {b}; }}")
            acts.append(lambda e, i, d=d, a=a, b=b: e.__setitem__(d, i64(e[d] + 1) if e[a] < e[b] else e[b]))
    lines.append(f"    for (let i = 0; i < {times}; i += 1) {{")
    lines += ["        " + b for b in body] + ["    }"]
    total = "q" if ret_f else " +% ".join(ints)
    params = ", ".join(f"p{n}: {t}" for n, t in enumerate(kinds))
    src = f'export "C" function f{k}({params}): {ret_t} {{\n' + "\n".join(lines) + f"\n    return {total if ret_t in ("i64", "f64") else f"({total}) as {ret_t}"};\n}}\n"
    passed = ", ".join(f"p{n}" for n in range(len(kinds)))      # Luma calls the same function
    src += f'export "C" function g{k}({params}): {ret_t} {{ return f{k}({passed}); }}\n'

    def model(args):
        e = {f"p{n}": v for n, v in enumerate(args)}
        for st in steps:
            st(e)
        for i in range(times):
            for act in acts:
                act(e, i)
        if ret_f:
            return struct.unpack("f", struct.pack("f", e["q"]))[0] if ret_t == "f32" else e["q"]
        return narrow(sum(e[v] for v in ints), ret_t)
    return src, kinds, ret_t, model


def main():
    cc = shutil.which("gcc") or shutil.which("cc")
    if platform.system() != "Linux" or platform.machine() != "x86_64" or not cc:
        print("SKIP C calls: needs x86-64 Linux and a C compiler")
        return
    r = random.Random(SEED)
    funcs = [make(r, k) for k in range(COUNT)]
    luma = ('extern "C" unsafe function cb_i(a: i64, b: i32, c: f64): i64;\n'
            'extern "C" unsafe function cb_w(a: u8, b: i64): i32;\n'
            'extern "C" unsafe function cb_f(x: f64, a: i64): f64;\n'
            'extern "C" unsafe function cb_8(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64, h: i64): i64;\n'
            + "".join(f[0] for f in funcs))
    calls, want = [], []
    for k, (_, kinds, ret_t, model) in enumerate(funcs):
        for name in "fgf":
            args, ni, nf, ns = [], 0, 0, 0
            code = []
            for t in kinds:
                if t in ("f64", "f32"):
                    v = float(r.randint(-4000, 4000)) / 4
                    bits = struct.unpack("Q", struct.pack("d", v))[0] if t == "f64" else \
                        struct.unpack("I", struct.pack("f", v))[0] | r.getrandbits(32) << 32
                    words = [f"{bits:#x}UL"]
                elif t == "i64[]":
                    a = r.randrange(5)
                    b = r.randint(a + 1, 5)
                    v = ARR[a:b]
                    words = [f"(u64)(arr+{a})", f"{b - a}"]
                else:
                    bits = r.getrandbits(64)
                    if t == "bool":             # 0 or 1 in the low byte, anything above
                        bits = bits & ~0xFF | bits >> 8 & 1
                    v = narrow(bits, t)
                    words = [f"{bits:#x}UL"]
                for w in words:
                    if t[0] == "f" and nf < 8:
                        code.append(f"((u64*)regs_f)[{nf}]={w};")
                        nf += 1
                    elif t[0] != "f" and ni < 6:
                        code.append(f"regs_i[{ni}]={w};")
                        ni += 1
                    else:
                        code.append(f"stack_a[{ns}]={w};")
                        ns += 1
                args.append(v)
            calls.append("".join(code) + f"n_stack={ns};target={name}{k};trampoline();"
                         + (f'printf("{k} %ld",(long)({CTYPE[ret_t]})out_i);' if ret_t[0] != "f" else
                            f'printf("{k} %.17g",(double)*({CTYPE[ret_t]}*)&out_f);')
                         + 'puts(bad_regs?" REGS":bad_stack?" STACK":"");bad_regs=bad_stack=0;')
            v = model(args)
            want.append(f"{k} " + (("%.17g" % v if ret_t[0] == "f" else str(v))))
    decl = "".join(f"void f{k}(void), g{k}(void);\n" for k in range(COUNT))
    with tempfile.TemporaryDirectory() as d:
        open(d + "/a.lm", "w").write(luma)
        open(d + "/h.c", "w").write(HARNESS + decl + "int main(void){setbuf(stdout,0);\n" + "\n".join(calls) + "\nreturn 0;}\n")
        subprocess.run([cc, "-O1", "-w", "-fno-pie", "-c", "h.c", "-o", "h.o"], cwd=d, check=True)
        for mode in ([], ["--release"]):
            p = subprocess.run([LUMA, "build", "--obj", "a.lm", "-o", "a.o", *mode], cwd=d, capture_output=True, text=True)
            assert p.returncode == 0, p.stdout + p.stderr
            subprocess.run([cc, "-no-pie", "h.o", "a.o", "-o", "t"], cwd=d, check=True)
            p = subprocess.run(["./t"], cwd=d, capture_output=True, text=True, timeout=60)
            got = p.stdout.splitlines()
            bad = [(g, w) for g, w in zip(got, want) if g != w]
            if bad or p.returncode or len(got) != len(want):
                k = int((bad[0][1] if bad else want[min(len(got), len(want) - 1)]).split()[0])
                print("FAIL", mode, "exit", p.returncode, len(bad), "of", len(want), bad[:4])
                print(funcs[k][0])
                sys.exit(1)
    print(f"PASS C calls: {COUNT} functions, {2 * len(want)} calls")


main()
