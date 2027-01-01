# compiler/backend/riscv/codegen.s - Pure x86_64 ASM -> Native RISC-V 64 (RV64IMFD) Codegen
# Emits direct RV64IMFD machine code for Linux RISC-V 64 static ELF64 (e_machine = 243).
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ RV_MAX_JUMPS,  JUMPS_MAX
.equ RV_MAX_TRAPS,  65536
.equ RV_SCOPE_VARS, 256                         # same limit as cg_check_str_loop

# RV64 register indices
.equ RV_ZERO, 0
.equ RV_RA,   1
.equ RV_SP,   2
.equ RV_T0,   5
.equ RV_T1,   6
.equ RV_T2,   7
.equ RV_S0,   8
.equ RV_S1,   9
.equ RV_A0,   10
.equ RV_A1,   11
.equ RV_A2,   12
.equ RV_A3,   13
.equ RV_A4,   14
.equ RV_A5,   15
.equ RV_A6,   16
.equ RV_A7,   17
.equ RV_S2,   18
.equ RV_S3,   19
.equ RV_S4,   20
.equ RV_S5,   21
.equ RV_T3,   28
.equ RV_T4,   29
.equ RV_T5,   30
.equ RV_T6,   31

# Short forms for the RV64 instructions used by the string runtime.
.macro RV64_ADDI dst, src, imm
    mov edi, 0x13; xor esi, esi; mov edx, \dst; mov ecx, \src; mov r8d, \imm; call rv_i
.endm
.macro RV64_ADD dst, lhs, rhs
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, \dst; mov r8d, \lhs; mov r9d, \rhs; call rv_r
.endm
.macro RV64_SUB dst, lhs, rhs
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, \dst; mov r8d, \lhs; mov r9d, \rhs; call rv_r
.endm
.macro RV64_LD dst, base, off
    mov edi, 0x03; mov esi, 3; mov edx, \dst; mov ecx, \base; mov r8d, \off; call rv_i
.endm
.macro RV64_SD src, base, off
    mov edi, 0x23; mov esi, 3; mov edx, \base; mov ecx, \src; mov r8d, \off; call rv_s
.endm
.macro RV64_LBU dst, base, off
    mov edi, 0x03; mov esi, 4; mov edx, \dst; mov ecx, \base; mov r8d, \off; call rv_i
.endm
.macro RV64_SB src, base, off
    mov edi, 0x23; xor esi, esi; mov edx, \base; mov ecx, \src; mov r8d, \off; call rv_s
.endm
.macro RV64_B cond, lhs, rhs, delta
    mov edi, \cond; mov esi, \lhs; mov edx, \rhs; mov ecx, \delta; call rv_emit_b_short
.endm

# Copy a bounded span, leaving dst at the first byte after the copy.
.macro RV64_COPY dst, src, len
    RV64_B 0, \len, RV_ZERO, 28
    RV64_LBU RV_T6, \src, 0
    RV64_SB RV_T6, \dst, 0
    RV64_ADDI \src, \src, 1
    RV64_ADDI \dst, \dst, 1
    RV64_ADDI \len, \len, -1
    RV64_B 1, \len, RV_ZERO, -20
.endm

SEC_BSS
.p2align 3
rv_frame_sz:      .quad 0
rv_cur_vmeta:     .quad 0
rv_cur_fn_idx:    .quad 0
rv_fn_loc:        .quad 0
rv_trap_loc:      .quad 0
rv_loop_depth:    .quad 0
rv_brk_cnt:       .quad 0
rv_cnt_cnt:       .quad 0
rv_brk_offs:      .quad 0
rv_brk_depths:    .quad 0
rv_cnt_offs:      .quad 0
rv_cnt_depths:    .quad 0
rv_scope_active:  .quad 0                       # current function has a loop mark
rv_scope_safe:    .quad 0
rv_scope_locals:  .space RV_SCOPE_VARS          # declared within the active loop
rv_try_frame:     .quad 0
rv_trap_cnt:      .quad 0
rv_trap_tab:      .quad 0                       # { jal_off(4), code(4), pad(8) }

SEC_TEXT

rv_ensure_bufs:
    cmp qword ptr [rip + rv_brk_offs], 0
    jne 1f
    mov rdi, (RV_MAX_JUMPS * 4) * 4 + (RV_MAX_TRAPS * 16)
    call sys_mmap_anon
    mov qword ptr [rip + rv_brk_offs], rax
    add rax, RV_MAX_JUMPS * 4
    mov qword ptr [rip + rv_brk_depths], rax
    add rax, RV_MAX_JUMPS * 4
    mov qword ptr [rip + rv_cnt_offs], rax
    add rax, RV_MAX_JUMPS * 4
    mov qword ptr [rip + rv_cnt_depths], rax
    add rax, RV_MAX_JUMPS * 4
    mov qword ptr [rip + rv_trap_tab], rax
1:  ret

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/backend/riscv/modules/emit_utils.inc"
.include "compiler/backend/riscv/modules/driver_fn.inc"
.include "compiler/backend/riscv/modules/stmt.inc"
.include "compiler/backend/riscv/modules/expr.inc"
.include "compiler/backend/riscv/modules/builtins.inc"
.include "compiler/backend/riscv/modules/runtime.inc"
