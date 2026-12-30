# compiler/backend/riscv/rv32_codegen.s - Pure x86_64 ASM -> Native RISC-V 32 (RV32IM) Codegen
# Emits direct RV32IM machine code for Linux RISC-V 32 static ELF32 (e_machine = 243).
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ R32_MAX_JUMPS,  256
.equ R32_MAX_TRAPS,  2048

# RV32 register indices
.equ R32_ZERO, 0
.equ R32_RA,   1
.equ R32_SP,   2
.equ R32_T0,   5
.equ R32_T1,   6
.equ R32_T2,   7
.equ R32_S0,   8
.equ R32_S1,   9
.equ R32_A0,   10
.equ R32_A1,   11
.equ R32_A2,   12
.equ R32_A3,   13
.equ R32_A4,   14
.equ R32_A5,   15
.equ R32_A7,   17
.equ R32_S2,   18
.equ R32_S3,   19
.equ R32_S4,   20
.equ R32_S5,   21
.equ R32_T3,   28
.equ R32_T4,   29
.equ R32_T6,   31

# Short forms for the RV32 instructions used by the string runtime.
.macro RV32_ADDI dst, src, imm
    mov edi, 0x13; xor esi, esi; mov edx, \dst; mov ecx, \src; mov r8d, \imm; call r32_i
.endm
.macro RV32_ADD dst, lhs, rhs
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, \dst; mov r8d, \lhs; mov r9d, \rhs; call r32_r
.endm
.macro RV32_SUB dst, lhs, rhs
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, \dst; mov r8d, \lhs; mov r9d, \rhs; call r32_r
.endm
.macro RV32_LW dst, base, off
    mov edi, 0x03; mov esi, 2; mov edx, \dst; mov ecx, \base; mov r8d, \off; call r32_i
.endm
.macro RV32_SW src, base, off
    mov edi, 0x23; mov esi, 2; mov edx, \base; mov ecx, \src; mov r8d, \off; call r32_s
.endm
.macro RV32_LBU dst, base, off
    mov edi, 0x03; mov esi, 4; mov edx, \dst; mov ecx, \base; mov r8d, \off; call r32_i
.endm
.macro RV32_SB src, base, off
    mov edi, 0x23; xor esi, esi; mov edx, \base; mov ecx, \src; mov r8d, \off; call r32_s
.endm
.macro RV32_B cond, lhs, rhs, delta
    mov edi, \cond; mov esi, \lhs; mov edx, \rhs; mov ecx, \delta; call r32_emit_b_short
.endm

# Copy a bounded span, leaving dst at the first byte after the copy.
.macro RV32_COPY dst, src, len
    RV32_B 0, \len, R32_ZERO, 28
    RV32_LBU R32_T6, \src, 0
    RV32_SB R32_T6, \dst, 0
    RV32_ADDI \src, \src, 1
    RV32_ADDI \dst, \dst, 1
    RV32_ADDI \len, \len, -1
    RV32_B 1, \len, R32_ZERO, -20
.endm

SEC_BSS
.p2align 3
r32_frame_sz:     .quad 0
r32_cur_vmeta:    .quad 0
r32_cur_fn_idx:   .quad 0
r32_fn_loc:       .quad 0
r32_trap_loc:     .quad 0
r32_loop_depth:   .quad 0
r32_brk_cnt:      .quad 0
r32_cnt_cnt:      .quad 0
r32_brk_offs:     .space R32_MAX_JUMPS * 4
r32_brk_depths:   .space R32_MAX_JUMPS * 4
r32_cnt_offs:     .space R32_MAX_JUMPS * 4
r32_cnt_depths:   .space R32_MAX_JUMPS * 4
r32_scope_active:  .quad 0                       # current function has a loop mark
r32_scope_safe:    .quad 0
r32_try_frame:    .quad 0
r32_trap_cnt:     .quad 0
r32_trap_tab:     .space R32_MAX_TRAPS * 16     # { jal_off(4), code(4), pad(8) }

SEC_TEXT

# --- Low-Level RV32IM Instruction Emitters ---

r32_emit32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

r32_add_rodata:
    push rbx; push r12; push r13
    mov r13, rdi; mov r12, rsi
    mov rbx, qword ptr [rip + g_rodata_len]
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdi, [rax + rbx]
    mov rsi, r13; mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r13; pop r12; pop rbx
    ret

# r32_r(edi=op, esi=f3, edx=f7, ecx=rd, r8d=rs1, r9d=rs2)
r32_r:
    shl edx, 25; shl r9d, 20; shl r8d, 15; shl esi, 12; shl ecx, 7
    or edi, edx; or edi, r9d; or edi, r8d; or edi, esi; or edi, ecx
    jmp r32_emit32

# r32_i(edi=op, esi=f3, edx=rd, ecx=rs1, r8d=imm12)
r32_i:
    and r8d, 0xFFF; shl r8d, 20; shl ecx, 15; shl esi, 12; shl edx, 7
    or edi, r8d; or edi, ecx; or edi, esi; or edi, edx
    jmp r32_emit32

# r32_s(edi=op, esi=f3, edx=rs1, ecx=rs2, r8d=imm12)
r32_s:
    mov eax, r8d; and eax, 0x1F; shl eax, 7; or edi, eax
    mov eax, r8d; shr eax, 5; and eax, 0x7F; shl eax, 25; or edi, eax
    shl ecx, 20; shl edx, 15; shl esi, 12
    or edi, ecx; or edi, edx; or edi, esi
    jmp r32_emit32

# r32_u(edi=op, esi=rd, edx=top20)
r32_u:
    and edx, 0xFFFFF000; shl esi, 7; or edi, edx; or edi, esi
    jmp r32_emit32

r32_patch_j:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rax + rdi]
    shr ecx, 7; and ecx, 0x1F
    sub esi, edi
    push rdi
    mov edi, ecx
    call riscv_encode_jal
    pop rdi
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdi], eax
    ret

r32_emit_j_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x0000006F
    call r32_emit32
    pop rax
    ret

r32_emit_b_long:
    xor edi, 1
    shl edx, 20; shl esi, 15; shl edi, 12
    or edi, edx; or edi, esi; or edi, 0x0463
    call r32_emit32
    jmp r32_emit_j_ph

r32_emit_b_short:
    mov eax, ecx; shr eax, 12; and eax, 1; shl eax, 31
    mov r8d, ecx; shr r8d, 5; and r8d, 0x3F; shl r8d, 25; or eax, r8d
    mov r8d, ecx; and r8d, 0x1E; shl r8d, 7; or eax, r8d
    mov r8d, ecx; shr r8d, 11; and r8d, 1; shl r8d, 7; or eax, r8d
    shl edx, 20; shl esi, 15; shl edi, 12
    or edi, edx; or edi, esi; or edi, eax; or edi, 0x63
    jmp r32_emit32

r32_emit_call_helper:
    push rbx
    mov ebx, edi
    cmp ebx, 64; jae 1f
    mov eax, edi
    bts qword ptr [rip + g_used_helpers], rax
    jmp 2f
1:  mov ecx, ebx; sub ecx, 64; mov rax, 1; shl rax, cl
    or qword ptr [rip + g_used_helpers2], rax
2:  mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x000000EF                         # jal ra, 0
    call r32_emit32
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; xor ecx, ecx
    call patch_add
    pop rbx
    ret

r32_emit_adr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x17; mov esi, ebx; xor edx, edx; call r32_u     # auipc rd, 0
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, ebx; xor r8d, r8d; call r32_i
    pop rdi
    mov esi, r12d; mov edx, r13d; xor ecx, ecx
    call patch_add
    pop r13; pop r12; pop rbx
    ret

# r32_li(edi=rd, esi=imm32): loads any 32-bit immediate into x<rd> in 1 or 2 insns
r32_li:
    push rbx; push r12
    mov ebx, edi
    mov r12d, esi
    cmp r12d, -2048
    jl 1f
    cmp r12d, 2047
    jg 1f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; xor ecx, ecx; mov r8d, r12d
    call r32_i                                  # addi rd, x0, imm12
    pop r12; pop rbx; ret
1:  lea eax, [r12d + 0x800]
    and eax, 0xFFFFF000
    mov edi, 0x37; mov esi, ebx; mov edx, eax
    call r32_u                                  # lui rd, hi20
    mov eax, r12d; and eax, 0xFFF
    test eax, eax; jz 2f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, ebx; mov r8d, eax
    call r32_i                                  # addi rd, rd, lo12
2:  pop r12; pop rbx; ret

# r32_push_a0() / r32_pop(edi=rd): 16-byte aligned stack push/pop (4-byte sw/lw)
r32_push_a0:
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_A0; xor r8d, r8d; jmp r32_s

r32_pop:
    push rdi
    mov edx, edi
    mov edi, 0x03; mov esi, 2; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    pop rdi
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 16; jmp r32_i

r32_var_type:
    mov rcx, qword ptr [rip + r32_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    ret

r32_lea_var:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi
    cmp r12d, -2048; jl 1f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, R32_S0; mov r8d, r12d
    call r32_i
    pop r12; pop rbx; ret
1:  mov edi, R32_T6; mov esi, r12d; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, ebx; mov r8d, R32_S0; mov r9d, R32_T6
    call r32_r
    pop r12; pop rbx; ret

r32_load_var:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi
    cmp r12d, -2048; jl 1f
    mov edi, 0x03; mov esi, 2; mov edx, ebx; mov ecx, R32_S0; mov r8d, r12d
    call r32_i                                  # lw rd, -off(s0)
    pop r12; pop rbx; ret
1:  mov edi, R32_T6; mov esi, r12d; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T6; mov r8d, R32_S0; mov r9d, R32_T6
    call r32_r
    mov edi, 0x03; mov esi, 2; mov edx, ebx; mov ecx, R32_T6; xor r8d, r8d
    call r32_i
    pop r12; pop rbx; ret

r32_store_var:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi
    cmp r12d, -2048; jl 1f
    mov edi, 0x23; mov esi, 2; mov edx, R32_S0; mov ecx, ebx; mov r8d, r12d
    call r32_s                                  # sw rs, -off(s0)
    pop r12; pop rbx; ret
1:  mov edi, R32_T6; mov esi, r12d; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T6; mov r8d, R32_S0; mov r9d, R32_T6
    call r32_r
    mov edi, 0x23; mov esi, 2; mov edx, R32_T6; mov ecx, ebx; xor r8d, r8d
    call r32_s
    pop r12; pop rbx; ret

r32_set_loc:
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
r32_set_loc_tok:
    cmp edi, 0; jl 1f
    mov eax, edi; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LINE]
    cmp ecx, TRAP_LINE_MAX; jbe 2f; mov ecx, TRAP_LINE_MAX
2:  shl ecx, 12
    mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp edx, 0xFFF; jbe 3f; mov edx, 0xFFF
3:  or ecx, edx
    mov dword ptr [rip + r32_trap_loc], ecx
1:  ret

r32_record_trap:
    mov rax, qword ptr [rip + r32_trap_cnt]
    mov r8, rax; inc rax; mov qword ptr [rip + r32_trap_cnt], rax
    shl r8, 4; lea r9, [rip + r32_trap_tab]; add r9, r8
    mov dword ptr [r9 + 0], edi
    lea eax, [esi - 1]; shl eax, TRAP_KIND_SHIFT
    cmp qword ptr [rip + g_release], 0; je 1f
    or eax, TRAP_REL_FLAG; or eax, dword ptr [rip + r32_fn_loc]; jmp 2f
1:  or eax, dword ptr [rip + r32_trap_loc]
2:  mov dword ptr [r9 + 4], eax
    # Flush the batch before the next trap can overwrite or drop an entry.
    cmp qword ptr [rip + r32_trap_cnt], R32_MAX_TRAPS; jb 9f
    call r32_emit_j_ph; push rax
    call r32_flush_traps
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; jmp r32_patch_j
9:  ret

r32_emit_b_trap:
    push rcx
    call r32_emit_b_long
    pop rsi
    mov edi, eax
    jmp r32_record_trap

r32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + r32_trap_cnt]
    test r12, r12; jz .Lr32ft_done
    xor ebx, ebx
.Lr32ft_loop:
    cmp rbx, r12; jae .Lr32ft_rst
    mov rax, rbx; shl rax, 4; lea r13, [rip + r32_trap_tab]; add r13, rax
    mov edi, dword ptr [r13 + 0]
    mov rsi, qword ptr [rip + g_code_len]
    call r32_patch_j
    mov edi, R32_A0; mov esi, dword ptr [r13 + 4]; call r32_li
    mov edi, HELPER_TRAP; call r32_emit_call_helper
    inc rbx; jmp .Lr32ft_loop
.Lr32ft_rst:
    mov qword ptr [rip + r32_trap_cnt], 0
.Lr32ft_done:
    pop r13; pop r12; pop rbx
    ret

# r32_emit_wrap(edi=type): normalize 32-bit a0 to i8/i16/u8/u16
r32_emit_wrap:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U8;  je 3f
    cmp edi, TY_U16; je 4f
    ret
1:  mov edi, 0x13; mov esi, 1; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 24; call r32_i
    mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 0x418; jmp r32_i
2:  mov edi, 0x13; mov esi, 1; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 16; call r32_i
    mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 0x410; jmp r32_i
3:  mov edi, 0x13; mov esi, 7; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 0xFF; jmp r32_i
4:  mov edi, 0x13; mov esi, 1; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 16; call r32_i
    mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 16; jmp r32_i

r32_emit_norm_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne r32_emit_wrap
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 1f
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    ret
1:  push rbx
    mov ebx, edi
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    cmp ebx, TY_I8;  je 2f
    cmp ebx, TY_I16; je 3f
    cmp ebx, TY_U8;  je 4f
    mov edi, 0x13; mov esi, 1; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 16; call r32_i
    mov edi, 0x13; mov esi, 5; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 16; call r32_i
    jmp 5f
2:  mov edi, 0x13; mov esi, 1; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 24; call r32_i
    mov edi, 0x13; mov esi, 5; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 0x418; call r32_i
    jmp 5f
3:  mov edi, 0x13; mov esi, 1; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 16; call r32_i
    mov edi, 0x13; mov esi, 5; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 0x410; call r32_i
    jmp 5f
4:  mov edi, 0x13; mov esi, 7; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 0xFF; call r32_i
5:  mov edi, 1; mov esi, R32_A0; mov edx, R32_T0; mov ecx, TRAP_OVERFLOW
    call r32_emit_b_trap
    pop rbx; ret

r32_is_unsigned:
    xor eax, eax
    cmp edi, TY_U8; jb 1f
    cmp edi, TY_U64; ja 1f
    mov eax, 1
1:  ret

# r32_emit_elem_addr(edi=base var_id, esi=arr_or_slice_type, edx=1 to bounds-check)
# Input: a0 = index. Output: t2 = element address.
r32_emit_elem_addr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    movzx eax, r12b
    cmp eax, TY_ARRAY_BASE; jb .Lr32ea_slice
    test r13d, r13d; jz .Lr32ea_arr
    mov edi, R32_A2; mov esi, r12d; shr esi, 16; call r32_li
    mov edi, 7; mov esi, R32_A0; mov edx, R32_A2; mov ecx, TRAP_INDEX; call r32_emit_b_trap
.Lr32ea_arr:
    mov edi, ebx; mov esi, R32_T2; call r32_lea_var
    jmp .Lr32ea_scale
.Lr32ea_slice:
    test r13d, r13d; jz .Lr32ea_sptr
    lea edi, [ebx + 1]; mov esi, R32_A2; call r32_load_var
    mov edi, 7; mov esi, R32_A0; mov edx, R32_A2; mov ecx, TRAP_INDEX; call r32_emit_b_trap
.Lr32ea_sptr:
    mov edi, ebx; mov esi, R32_T2; call r32_load_var
.Lr32ea_scale:
    movzx eax, r12b; and eax, 15
    lea rcx, [rip + .Lr32_size_log]
    movzx r8d, byte ptr [rcx + rax]
    mov edi, 0x13; mov esi, 1; mov edx, R32_T0; mov ecx, R32_A0; call r32_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_T0
    call r32_r
    pop r13; pop r12; pop rbx
    ret

r32_load_t2:
    mov esi, 2                                  # lw (default 32-bit)
    cmp edi, TY_I8;   jne 1f; mov esi, 0; jmp 8f # lb
1:  cmp edi, TY_I16;  jne 2f; mov esi, 1; jmp 8f # lh
2:  cmp edi, TY_U8;   je  3f
    cmp edi, TY_BOOL; jne 4f
3:  mov esi, 4; jmp 8f                           # lbu
4:  cmp edi, TY_U16;  jne 8f; mov esi, 5         # lhu
8:  mov edi, 0x03; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d
    jmp r32_i

r32_store_t2:
    mov esi, 2                                  # sw
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    jmp 8f
1:  mov esi, 0; jmp 8f                           # sb
2:  mov esi, 1                                   # sh
8:  mov edi, 0x23; mov edx, R32_T2; mov ecx, R32_A0; xor r8d, r8d
    jmp r32_s

r32_emit_copy_bytes:
    push rbx
    mov ebx, edi
    mov edi, R32_T0; mov esi, ebx; call r32_li
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_A1; xor r8d, r8d; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A2; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, -1; call r32_i
    mov edi, 1; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, -20; call r32_emit_b_short
    pop rbx; ret

# --- Top-Level RISC-V 32 Codegen Entrypoint ---
.global riscv32_codegen
riscv32_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + r32_loop_depth], 0
    call cg_detect_prog_mt
    call r32_check_builder_escapes
    mov qword ptr [rip + r32_scope_active], 0
    mov qword ptr [rip + r32_try_frame], 0
    mov qword ptr [rip + r32_brk_cnt], 0
    mov qword ptr [rip + r32_cnt_cnt], 0
    mov qword ptr [rip + r32_trap_cnt], 0

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1; jne .Lr32_has_main
    lea rdi, [rip + .Lr32_main]; mov esi, 4; call sema_find_fn
    cmp rax, -1; jne .Lr32_has_main
    mov edi, STDERR_FD; lea rsi, [rip + .Lr32_no_main]; call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1; jmp .Lr32_ret

.Lr32_has_main:
    mov rbx, rax
    cmp qword ptr [rip + g_os_used], 0
    je .Lr32_start_call
    cmp qword ptr [rip + g_bss_size], 0x60040; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60040
1:  mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    mov edi, 0x03; mov esi, 2; mov edx, R32_T1; mov ecx, R32_SP; xor r8d, r8d; call r32_i # lw argc
    mov edi, 0x13; xor esi, esi; mov edx, R32_T2; mov ecx, R32_SP; mov r8d, 4; call r32_i # argv=sp+4
    mov edi, 0x23; mov esi, 2; mov edx, R32_T0; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x23; mov esi, 2; mov edx, R32_T0; mov ecx, R32_T2; mov r8d, 4;   call r32_s
.Lr32_start_call:
    # _start: jal ra, main; li a0, 0; li a7, 94; ecall
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x000000EF; call r32_emit32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94;  call r32_i
    mov edi, 0x00000073; call r32_emit32

    xor r12d, r12d
.Lr32_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]; jae .Lr32_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz 1f
    mov rdi, r12; call r32_emit_fn
1:  inc r12; jmp .Lr32_fn_loop

.Lr32_helpers:
    call r32_emit_runtime_helpers

    # Resolve all patches (ELF32 headers: 84 bytes for 1 Phdr, 116 bytes for 2 Phdrs)
    mov r15d, 84
    cmp qword ptr [rip + g_bss_size], 0; je 1f
    mov r15d, 116
1:  mov r14, qword ptr [rip + g_code_len]
    mov r8, r14; add r8, qword ptr [rip + g_rodata_len]; add r8, r15
    add r8, 0xFFF; and r8, -0x1000; sub r8, r15
    push r8

    xor r12d, r12d
.Lr32_ploop:
    cmp r12, qword ptr [rip + g_patch_count]; jae .Lr32_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .Lr32p_fn
    cmp eax, PATCH_HELPER;  je .Lr32p_helper
    cmp eax, PATCH_RODATA;  je .Lr32p_rodata
    cmp eax, PATCH_BSS;     je .Lr32p_bss
    jmp .Lr32p_next

.Lr32p_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov r8, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [r8 + rcx]; and eax, 0x7F
    cmp eax, 0x17; je .Lr32p_auipc
    mov edi, ecx; call r32_patch_j; jmp .Lr32p_next
.Lr32p_helper:
    lea rax, [rip + g_helper_offs]; mov rsi, qword ptr [rax + rdx * 8]
    mov edi, ecx; call r32_patch_j; jmp .Lr32p_next
.Lr32p_rodata:
    lea rsi, [r14 + rdx]; jmp .Lr32p_auipc
.Lr32p_bss:
    mov rsi, qword ptr [rsp]; add rsi, rdx
.Lr32p_auipc:
    sub rsi, rcx
    lea eax, [esi + 0x800]; and eax, 0xFFFFF000
    and esi, 0xFFF; shl esi, 20
    mov r8, qword ptr [rip + g_code_buf]
    or dword ptr [r8 + rcx], eax
    or dword ptr [r8 + rcx + 4], esi
.Lr32p_next:
    inc r12; jmp .Lr32_ploop

.Lr32_pdone:
    pop r8
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0; je .Lr32_ret
    mov rax, -1
.Lr32_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# The shared loop analysis tracks escaped strings. Collection backing also
# uses the arena here, so skip rewinds if the program moves an owning handle
# through assignment or returns one from a function.
r32_check_builder_escapes:
    mov qword ptr [rip + r32_scope_safe], 0
    mov rsi, qword ptr [rip + g_nodes]
    mov rdx, rsi
    mov rcx, qword ptr [rip + g_node_count]
1:  test rcx, rcx; jz 4f
    mov eax, dword ptr [rdx + NODE_OFF_KIND]
    cmp eax, NODE_ASSIGN; je 2f
    cmp eax, NODE_RETURN; jne 3f
2:  mov rax, qword ptr [rdx + NODE_OFF_A]
    cmp rax, -1; je 3f
    shl rax, NODE_SHIFT
    movzx eax, byte ptr [rsi + rax + NODE_OFF_TYPE]
    cmp eax, TY_SB; je 5f
3:  add rdx, NODE_SIZE; dec rcx; jmp 1b
4:  mov qword ptr [rip + r32_scope_safe], 1
5:  ret

r32_mark_loop:
    xor eax, eax
    cmp qword ptr [rip + r32_scope_safe], 0; je 1f
    cmp qword ptr [rip + r32_scope_active], 0; jne 1f
    cmp qword ptr [rip + r32_try_frame], 0; jne 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + r32_cur_fn_idx]
    mov rdx, qword ptr [rip + r32_cur_vmeta]
    call cg_check_str_loop
    test eax, eax; jz 1f
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_LW R32_T1, R32_T0, 0
    RV32_SW R32_T1, R32_SP, 0
    RV32_LW R32_T1, R32_T0, 8
    RV32_SW R32_T1, R32_SP, 8
    RV32_LW R32_T1, R32_T0, 16
    RV32_SW R32_T1, R32_SP, 16
    RV32_LW R32_T1, R32_T0, 24
    RV32_SW R32_T1, R32_SP, 24
    RV32_SW R32_SP, R32_T0, 24
    mov qword ptr [rip + r32_scope_active], 1
    mov eax, 1
1:  ret

# --- Function Emitter ---
r32_emit_epilogue:
    cmp qword ptr [rip + r32_scope_active], 0; je 1f
    call r32_emit_frame_sp
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
1:
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_S0; xor r8d, r8d; call r32_i
    mov edi, 0x03; mov esi, 2; mov edx, R32_RA; mov ecx, R32_SP; mov r8d, 12; call r32_i
    mov edi, 0x03; mov esi, 2; mov edx, R32_S0; mov ecx, R32_SP; mov r8d, 8;  call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 16; call r32_i
    mov edi, 0x00008067; jmp r32_emit32

# Set sp to the bottom of the current frame, discarding any expression
# temporaries left on the stack when a '?' branches to its catch block.
r32_emit_frame_sp:
    mov r8d, dword ptr [rip + r32_frame_sz]
    cmp qword ptr [rip + r32_scope_active], 0; je 2f
    add r8d, 32
2:
    cmp r8d, 2048; ja 1f
    neg r8d
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_S0; jmp r32_i
1:  mov edi, R32_T6; mov esi, r8d; call r32_li
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_SP; mov r8d, R32_S0; mov r9d, R32_T6; jmp r32_r

r32_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + r32_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + r32_cur_vmeta], rdx

    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]; call r32_set_loc_tok
    mov eax, dword ptr [rip + r32_trap_loc]; mov dword ptr [rip + r32_fn_loc], eax

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Lay out local variables below s0 (4-byte scalar slots; RV32 element widths for arrays)
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    lea r10, [rip + backend_var_off]
    mov rsi, qword ptr [rip + r32_cur_vmeta]
.Lr32f_layout:
    cmp r8d, r13d; jae .Lr32f_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .Lr32f_lscalar
    cmp edx, TY_SLICE_BASE; jb .Lr32f_lagg
    cmp edx, TY_ARRAY_BASE; jb .Lr32f_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .Lr32f_lagg
    and edx, 15
    lea rdi, [rip + .Lr32_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16; imul eax, edx
    add eax, 3; and eax, -4
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lr32f_lnext
.Lr32f_lagg:
    mov edi, eax; call ty_agg_size
    test eax, eax; jz .Lr32f_lscalar
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lr32f_lnext
.Lr32f_lscalar:
    add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.Lr32f_lnext:
    inc r8d; jmp .Lr32f_layout

.Lr32f_ldone:
    add r9d, 15; and r9d, -16
    mov qword ptr [rip + r32_frame_sz], r9

    # Prologue: addi sp, sp, -16; sw ra, 12(sp); sw s0, 8(sp); mv s0, sp; sub sp, frame
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_RA; mov r8d, 12; call r32_s
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_S0; mov r8d, 8;  call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_S0; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    test r9d, r9d; jz .Lr32f_params
    call r32_emit_frame_sp

.Lr32f_params:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lr32f_ploop
    xor edi, edi; mov esi, R32_A0; call r32_store_var
    mov ebx, 1
.Lr32f_ploop:
    cmp r14, -1; je .Lr32f_body
    cmp ebx, 6; jae .Lr32f_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    lea esi, [ebx + R32_A0]
    call r32_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi
    lea esi, [ebx + R32_A0]
    call r32_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lr32f_ploop

.Lr32f_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call r32_emit_block
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
    call r32_emit_epilogue
    call r32_flush_traps
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Statements ---
r32_emit_block:
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
r32_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call r32_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

r32_emit_stmt:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lr32s_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;          je .Lr32s_let
    cmp eax, NODE_ASSIGN;       je .Lr32s_assign
    cmp eax, NODE_INDEX_ASSIGN; je .Lr32s_idx_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lr32s_field_assign
    cmp eax, NODE_IF;           je .Lr32s_if
    cmp eax, NODE_WHILE;        je .Lr32s_while
    cmp eax, NODE_FOR;          je .Lr32s_for
    cmp eax, NODE_FOR_RANGE;    je .Lr32s_for_range
    cmp eax, NODE_FOR_EACH;     je .Lr32s_for_each
    cmp eax, NODE_TRY;          je .Lr32s_try
    cmp eax, NODE_SWITCH;       je .Lr32s_switch
    cmp eax, NODE_BREAK;        je .Lr32s_break
    cmp eax, NODE_CONTINUE;     je .Lr32s_continue
    cmp eax, NODE_RETURN;       je .Lr32s_return
    cmp eax, NODE_EXPR_STMT;    je .Lr32s_expr
    cmp eax, NODE_BLOCK;        je .Lr32s_block
    jmp .Lr32s_ret

.Lr32s_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call r32_var_type; mov r14d, eax
    mov edi, r14d; call ty_agg_size
    test eax, eax; jnz .Lr32s_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lr32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lr32s_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call r32_emit_arr_init
    jmp .Lr32s_ret
.Lr32s_let_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, ebx; mov esi, R32_A0; call r32_store_var
    jmp .Lr32s_ret

.Lr32s_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call r32_var_type; mov r14d, eax
    cmp r14d, TY_SB | VMETA_BYREF; je .Lr32s_unsupported
    mov edi, r14d; call ty_agg_size
    test eax, eax; jnz .Lr32s_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lr32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lr32s_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call r32_emit_arr_init
    jmp .Lr32s_ret
.Lr32s_agg_assign:
    mov r13d, eax
    # Copying an existing builder would alias its mutable buffer.
    cmp r14d, TY_SB; jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lr32s_unsupported
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lr32s_unsupported
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_SB_NEW; jne .Lr32s_unsupported
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, ebx; mov esi, R32_A2; call r32_lea_var
    mov edi, r13d; call r32_emit_copy_bytes
    jmp .Lr32s_ret

.Lr32s_idx_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov rdi, r12; call r32_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call r32_emit_elem_addr
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_T2; xor r8d, r8d; call r32_s
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, R32_T2; call r32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    mov rdi, r12; call r32_set_loc
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_T2; xor r8d, r8d; call r32_s
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call r32_emit_binop
    mov edi, R32_T2; call r32_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_store_t2
    jmp .Lr32s_ret

.Lr32s_field_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, R32_T0; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, R32_T2; call r32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_T2; xor r8d, r8d; call r32_s
    mov rdi, r12; call r32_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_binop
    mov edi, R32_T2; call r32_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I32
2:  call r32_store_t2
    jmp .Lr32s_ret

.Lr32s_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    call r32_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    jmp .Lr32s_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    jmp .Lr32s_ret

.Lr32s_while:
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call r32_mark_loop; push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    cmp qword ptr [rsp], 0; je 1f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
1:  call r32_emit_j_ph
    mov edi, eax; mov esi, r13d; call r32_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call r32_patch_j
    mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    pop rax; test eax, eax; jz 2f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
    mov qword ptr [rip + r32_scope_active], 0
2:  dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_stmt
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call r32_mark_loop; push rax
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je 1f
    call r32_emit_expr
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_stmt
    cmp qword ptr [rsp], 0; je 8f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
8:  call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, ebx; call r32_patch_j
2:  mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    pop rax; test eax, eax; jz 9f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
    mov qword ptr [rip + r32_scope_active], 0
9:  dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A0; call r32_store_var
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call r32_mark_loop; push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A1; call r32_load_var
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 1f
    mov edi, 5; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long
    jmp 2f
1:  mov edi, 4; mov esi, R32_A1; mov edx, R32_A0; call r32_emit_b_long
2:  mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    cmp qword ptr [rsp], 0; je 8f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
8:  call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call r32_patch_j
    mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    pop rax; test eax, eax; jz 9f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
    mov qword ptr [rip + r32_scope_active], 0
9:  dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call r32_var_type; push rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A0; call r32_store_var
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A0; call r32_load_var
    mov rax, qword ptr [rsp]; movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, R32_A1; mov esi, eax; shr esi, 16; call r32_li; jmp 2f
1:  lea edi, [ebx + 1]; mov esi, R32_A1; call r32_load_var
2:  mov edi, 5; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long
    mov r14, rax
    mov edi, ebx; mov rsi, qword ptr [rsp]; xor edx, edx; call r32_emit_elem_addr
    mov edi, dword ptr [rsp]; and edi, 15; call r32_load_t2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax
    mov edi, eax; mov esi, R32_A0; call r32_load_var
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i
    pop rdi; mov esi, R32_A0; call r32_store_var
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    pop rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call r32_patch_j
    mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_try:
    mov rdi, r12; call r32_emit_try; jmp .Lr32s_ret

.Lr32s_switch:
    mov rdi, r12; call r32_emit_switch; jmp .Lr32s_ret

.Lr32s_break:
    call r32_emit_j_ph
    mov rcx, qword ptr [rip + r32_brk_cnt]
    cmp rcx, R32_MAX_JUMPS; jae .Lr32s_too_many_jumps
    lea rdx, [rip + r32_brk_offs]; mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + r32_brk_depths]; mov r8, qword ptr [rip + r32_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + r32_brk_cnt]
    jmp .Lr32s_ret

.Lr32s_continue:
    call r32_emit_j_ph
    mov rcx, qword ptr [rip + r32_cnt_cnt]
    cmp rcx, R32_MAX_JUMPS; jae .Lr32s_too_many_jumps
    lea rdx, [rip + r32_cnt_offs]; mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + r32_cnt_depths]; mov r8, qword ptr [rip + r32_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + r32_cnt_cnt]
    jmp .Lr32s_ret

.Lr32s_too_many_jumps:
.Lr32s_unsupported:
    mov rdi, r12; call backend_unsupported_expr
    jmp .Lr32s_ret

.Lr32s_return:
    mov rax, qword ptr [rip + r32_cur_fn_idx]; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_SB; je .Lr32s_unsupported
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz .Lr32s_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call r32_emit_expr; jmp 2f
1:  mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
2:  call r32_emit_epilogue; jmp .Lr32s_ret
.Lr32s_ret_sret:
    mov edi, dword ptr [rax + FN_OFF_RET_TYPE]; call ty_agg_size; mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    xor edi, edi; mov esi, R32_A2; call r32_load_var
    mov edi, r13d; call r32_emit_copy_bytes
    xor edi, edi; mov esi, R32_A0; call r32_load_var
    call r32_emit_epilogue; jmp .Lr32s_ret

.Lr32s_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr; jmp .Lr32s_ret
.Lr32s_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_stmts
.Lr32s_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

r32_patch_breaks:
    push rbx; push r12
    mov rbx, rdi; mov r12, qword ptr [rip + r32_loop_depth]; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + r32_brk_cnt]; jae 3f
    lea rdx, [rip + r32_brk_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; lea rdx, [rip + r32_brk_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call r32_patch_j; pop rcx
    lea rdx, [rip + r32_brk_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

r32_patch_continues:
    push rbx; push r12
    mov rbx, rdi; mov r12, qword ptr [rip + r32_loop_depth]; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + r32_cnt_cnt]; jae 3f
    lea rdx, [rip + r32_cnt_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; lea rdx, [rip + r32_cnt_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call r32_patch_j; pop rcx
    lea rdx, [rip + r32_cnt_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

r32_emit_arr_init:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi; mov r14d, edx
    mov eax, r14d; and eax, 15; mov r15d, eax
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT; jne 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A1; call r32_lea_var
    mov edi, r13d; mov esi, R32_A2; call r32_lea_var
    mov eax, r14d; shr eax, 16
    lea rdx, [rip + .Lr32_ty_size]; movzx edx, byte ptr [rdx + r15]
    imul eax, edx
    mov edi, eax; call r32_emit_copy_bytes; jmp .Lr32ai_done
10: test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .Lr32ai_rep
    mov rbx, qword ptr [r12 + NODE_OFF_A]; xor ecx, ecx
1:  cmp rbx, -1; je .Lr32ai_done
    push rcx
    mov rdi, rbx; call r32_emit_expr
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    lea rdx, [rip + .Lr32_ty_size]; movzx edx, byte ptr [rdx + r15]
    mov rcx, qword ptr [rsp]; imul rcx, rdx
    mov edi, R32_T0; mov esi, ecx; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_T0; call r32_r
    mov edi, r15d; call r32_store_t2
    pop rcx; inc rcx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lr32ai_rep:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    call r32_push_a0
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    mov edi, R32_T1; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    mov edi, R32_A0; call r32_pop
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r15d; call r32_store_t2
    lea rdx, [rip + .Lr32_ty_size]; movzx r8d, byte ptr [rdx + r15]
    mov edi, 0x13; xor esi, esi; mov edx, R32_T2; mov ecx, R32_T2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; mov ecx, R32_T1; mov r8d, -1; call r32_i
    mov edi, 1; mov esi, R32_T1; mov edx, R32_ZERO; call r32_emit_b_long
    mov edi, eax; mov esi, ebx; call r32_patch_j
.Lr32ai_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

r32_emit_switch:
    push rbp; mov rbp, rsp
    sub rsp, 16
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov dword ptr [rbp - 8], -1                 # jumps to end of switch
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r13d; call ty_agg_size
    mov r14d, eax                               # is_agg_scrut

    mov rbx, qword ptr [r12 + NODE_OFF_B]
.Lr32sw_loop:
    cmp rbx, -1; je .Lr32sw_def
    mov r15, rbx; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    test r14d, r14d; jz 1f
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A0; xor r8d, r8d; call r32_i # lw a0, 0(a0)
1:  cmp qword ptr [r15 + NODE_OFF_A], -1
    je 2f
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz 2f
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    push rdi; call backend_check_word; pop rdi
    test eax, eax; jnz 4f
    call backend_unsupported_expr
    jmp .Lr32sw_def
4:  mov esi, dword ptr [rdi + NODE_OFF_A]
    mov edi, R32_A1
    call r32_li
    jmp 3f
2:  mov edi, R32_A1; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call r32_li
3:  mov edi, 1; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long # bne next_case
    push rax                                    # [rsp] = next_case jal
    # Bind payload vars if enum/Result case
    test r14d, r14d; jz 5f
    mov rcx, qword ptr [r15 + NODE_OFF_B]
    xor edx, edx
4:  cmp rcx, -1; je 5f
    push rcx; push rdx
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 40f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A1; call r32_load_var
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call ty_agg_size
    mov rdx, qword ptr [rsp + 8]
    lea r8d, [edx * 8 + 8]
    test eax, eax; jnz 41f
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A1; call r32_i
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    jmp 40f
41: push rax                                    # agg_size
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; call r32_i
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_A2; call r32_lea_var
    pop rdi; call r32_emit_copy_bytes
    pop rax
40: pop rdx; pop rcx
    inc edx
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r15 + NODE_OFF_C]; call r32_emit_block
    lea rdi, [rbp - 8]; call riscv_link_exit
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    movsxd rbx, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lr32sw_loop

.Lr32sw_def:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lr32sw_end
    call r32_emit_block
.Lr32sw_end:
    mov edi, dword ptr [rbp - 8]; call riscv_patch_exits
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# r32_emit_try(rdi=node_ptr)
r32_emit_try:
    push rbp; mov rbp, rsp
    sub rsp, 16
    push rbx; push r12
    mov r12, rdi
    mov rax, qword ptr [rip + r32_try_frame]
    mov qword ptr [rbp - 16], rax               # enclosing handler
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rbp - 8], eax                # catch binding
    mov dword ptr [rbp - 4], -1                 # jumps to catch
    lea rax, [rbp - 16]
    mov qword ptr [rip + r32_try_frame], rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_block
    mov rax, qword ptr [rbp - 16]
    mov qword ptr [rip + r32_try_frame], rax
    call r32_emit_j_ph; mov rbx, rax             # skip handler on success
    mov edi, dword ptr [rbp - 4]; call riscv_patch_exits
    call r32_emit_frame_sp
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_block
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop r12; pop rbx
    leave; ret

# --- Binary Operations (RV32IM) ---
r32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp ebx, TOK_PLUS;       je .Lr32b_add
    cmp ebx, TOK_MINUS;      je .Lr32b_sub
    cmp ebx, TOK_STAR;       je .Lr32b_mul
    cmp ebx, TOK_SLASH;      je .Lr32b_div
    cmp ebx, TOK_PERCENT;    je .Lr32b_rem
    cmp ebx, TOK_AMP;        je .Lr32b_and
    cmp ebx, TOK_PIPE;       je .Lr32b_or
    cmp ebx, TOK_CARET;      je .Lr32b_xor
    cmp ebx, TOK_SHL;        je .Lr32b_shl
    cmp ebx, TOK_SHR;        je .Lr32b_shr
    cmp ebx, TOK_EQ;         je .Lr32b_eq
    cmp ebx, TOK_NEQ;        je .Lr32b_neq
    cmp ebx, TOK_LT;         je .Lr32b_lt
    cmp ebx, TOK_LE;         je .Lr32b_le
    cmp ebx, TOK_GT;         je .Lr32b_gt
    cmp ebx, TOK_GE;         je .Lr32b_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lr32b_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lr32b_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lr32b_mulw
    jmp .Lr32b_ret

.Lr32b_addw:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret
.Lr32b_subw:
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret
.Lr32b_mulw:
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret

.Lr32b_add:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lr32b_addu32
    cmp r12d, TY_U64; je .Lr32b_addu32
    cmp r12d, TY_I32; je .Lr32b_addi32
    cmp r12d, TY_I64; jne 1f
.Lr32b_addi32:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_T2; call r32_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_T1; mov r8d, R32_A1; mov r9d, R32_T2; call r32_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_T0; mov r9d, R32_T1; call r32_r
    mov edi, 4; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i
    jmp .Lr32b_ret
.Lr32b_addu32:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 6; mov esi, R32_T2; mov edx, R32_A0; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i
    jmp .Lr32b_ret
1:  mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_norm_check; jmp .Lr32b_ret

.Lr32b_sub:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lr32b_subu32
    cmp r12d, TY_U64; je .Lr32b_subu32
    cmp r12d, TY_I32; je .Lr32b_subi32
    cmp r12d, TY_I64; jne 1f
.Lr32b_subi32:
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_T2; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T2; call r32_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_T0; mov r9d, R32_T1; call r32_r
    mov edi, 4; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i
    jmp .Lr32b_ret
.Lr32b_subu32:
    mov edi, 6; mov esi, R32_A0; mov edx, R32_A1; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    jmp .Lr32b_ret
1:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_norm_check; jmp .Lr32b_ret

.Lr32b_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lr32b_mulu32
    cmp r12d, TY_U64; je .Lr32b_mulu32
    cmp r12d, TY_I32; je .Lr32b_muli32
    cmp r12d, TY_I64; jne 1f
.Lr32b_muli32:
    mov edi, 0x33; mov esi, 1; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r # mulh
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r # mul
    mov edi, 0x13; mov esi, 5; mov edx, R32_T1; mov ecx, R32_A0; mov r8d, 0x41F; call r32_i # srai t1, a0, 31
    mov edi, 1; mov esi, R32_T0; mov edx, R32_T1; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    jmp .Lr32b_ret
.Lr32b_mulu32:
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r # mulhu
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 1; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    jmp .Lr32b_ret
1:  mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_norm_check; jmp .Lr32b_ret

.Lr32b_div:
    mov edi, 0; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_DIV0; call r32_emit_b_trap
    mov edi, r12d; call r32_is_unsigned; test eax, eax; jnz 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov esi, 0x80000000
    cmp r12d, TY_I8;  jne 10f; mov esi, -128; jmp 11f
10: cmp r12d, TY_I16; jne 11f; mov esi, -32768
11: mov edi, R32_T0; call r32_li
    mov edi, 1; mov esi, R32_A0; mov edx, R32_T0; mov ecx, 16; call r32_emit_b_short
    mov edi, R32_T1; mov esi, -1; call r32_li
    mov edi, 0; mov esi, R32_A1; mov edx, R32_T1; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
1:  mov edi, 0x33; mov esi, 4; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
2:  mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret

.Lr32b_rem:
    mov edi, 0; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_DIV0; call r32_emit_b_trap
    mov edi, r12d; call r32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x33; mov esi, 6; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
1:  mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret

.Lr32b_and:
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
.Lr32b_or:
    mov edi, 0x33; mov esi, 6; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
.Lr32b_xor:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret

.Lr32b_shl:
    lea rax, [rip + .Lr32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, R32_T0; call r32_li
    mov edi, 7; mov esi, R32_A1; mov edx, R32_T0; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    mov edi, 0x33; mov esi, 1; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret

.Lr32b_shr:
    lea rax, [rip + .Lr32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, R32_T0; call r32_li
    mov edi, 7; mov esi, R32_A1; mov edx, R32_T0; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    mov edi, r12d; call r32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x33; mov esi, 5; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
1:  mov edi, 0x33; mov esi, 5; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret

.Lr32b_eq:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 0x13; mov esi, 3; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i; jmp .Lr32b_ret
.Lr32b_neq:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_ZERO; mov r9d, R32_A0; call r32_r; jmp .Lr32b_ret
.Lr32b_lt:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
.Lr32b_gt:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A1; mov r9d, R32_A0; call r32_r; jmp .Lr32b_ret
.Lr32b_le:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A1; mov r9d, R32_A0; call r32_r
    mov edi, 0x13; mov esi, 4; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i; jmp .Lr32b_ret
.Lr32b_ge:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    mov edi, 0x13; mov esi, 4; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i
.Lr32b_ret:
    pop r12; pop rbx; ret

# --- Expressions ---
r32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lr32e_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .Lr32e_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .Lr32e_unsupported
    cmp eax, NODE_INT;        je .Lr32e_int
    cmp eax, NODE_BOOL;       je .Lr32e_int
    cmp eax, NODE_STR;        je .Lr32e_str
    cmp eax, NODE_IDENT;      je .Lr32e_ident
    cmp eax, NODE_STRUCT_LIT; je .Lr32e_struct_lit
    cmp eax, NODE_FIELD;      je .Lr32e_field
    cmp eax, NODE_ENUM_VAL;   je .Lr32e_enum_val
    cmp eax, NODE_RES_OK;     je .Lr32e_res_ctor
    cmp eax, NODE_RES_ERR;    je .Lr32e_res_ctor
    cmp eax, NODE_TRY_OP;     je .Lr32e_try_op
    cmp eax, NODE_UNARY;      je .Lr32e_unary
    cmp eax, NODE_BINARY;     je .Lr32e_binary
    cmp eax, NODE_CAST;       je .Lr32e_cast
    cmp eax, NODE_INDEX;      je .Lr32e_index
    cmp eax, NODE_LEN;        je .Lr32e_len
    cmp eax, NODE_METHOD;     je .Lr32e_method
    cmp eax, NODE_CALL;       je .Lr32e_call
    jmp .Lr32e_unsupported

.Lr32e_int:
    mov rdi, r12
    call backend_check_word
    test eax, eax; jz .Lr32e_unsupported
    mov edi, R32_A0; mov esi, dword ptr [r12 + NODE_OFF_A]; call r32_li; jmp .Lr32e_ret

.Lr32e_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr; jmp .Lr32e_ret

.Lr32e_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call r32_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_lea_var; jmp .Lr32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var; jmp .Lr32e_ret

.Lr32e_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, R32_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    jmp .Lr32e_ret
1:  mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, R32_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_A0; xor r8d, r8d; call r32_s
    mov r14, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
2:  cmp r14, -1; je 3f
    mov rdi, r14; call r32_emit_expr
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    lea r8d, [r15d * 8 + 8]
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_A0; call r32_s
    inc r15d
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  mov edi, r13d; mov esi, R32_A0; call r32_lea_var
    jmp .Lr32e_ret

.Lr32e_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 2f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call r32_emit_expr
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    mov edi, R32_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_T0; call r32_r
    mov edi, dword ptr [r15 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 10f; mov edi, TY_I32
10: call r32_store_t2
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; mov esi, R32_A0; call r32_lea_var; jmp .Lr32e_ret

.Lr32e_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, R32_T0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 1f; mov edi, TY_I32
1:  call r32_load_t2; jmp .Lr32e_ret

.Lr32e_res_ctor:
    xor r14d, r14d
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r14b
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov rcx, qword ptr [r12 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_SB; je .Lr32e_unsupported
    mov edi, dword ptr [rcx + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_A0; mov r8d, 8; call r32_s
    jmp 2f
1:  push rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, r13d; mov esi, R32_A2; call r32_lea_var
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 8; call r32_i
    pop rdi; call r32_emit_copy_bytes
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
2:  mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, r14d; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_T0; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i
    jmp .Lr32e_ret

.Lr32e_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x03; mov esi, 2; mov edx, R32_T0; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T0; mov edx, R32_ZERO; call r32_emit_b_long
    mov r13, rax                                # ok branch
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]    # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lr32e_to_catch
    # Propagate Err via sret (var_id 0)
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    xor edi, edi; mov esi, R32_A2; call r32_load_var
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_A2; mov ecx, R32_T0; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, 8; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 8; call r32_i
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 1f
    mov edi, 0x03; mov esi, 2; mov edx, R32_T1; mov ecx, R32_A1; xor r8d, r8d; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_A2; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    jmp 2f
1:  mov edi, eax; call r32_emit_copy_bytes
2:  xor edi, edi; mov esi, R32_A0; call r32_load_var
    call r32_emit_epilogue
    jmp .Lr32e_to_ok
.Lr32e_to_catch:
    mov r15, qword ptr [rip + r32_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1; je 4f
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 3f
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 8; call r32_i
    mov edi, ebx; mov esi, R32_A0; call r32_store_var
    jmp 4f
3:  push rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; mov r8d, 8; call r32_i
    mov edi, ebx; mov esi, R32_A2; call r32_lea_var
    pop rdi; call r32_emit_copy_bytes
4:  lea rdi, [r15 + 12]; call riscv_link_exit
.Lr32e_to_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size; test eax, eax; jnz 5f
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 8; call r32_i
    jmp .Lr32e_ret
5:  mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 8; call r32_i
    jmp .Lr32e_ret

.Lr32e_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_ZERO; mov r9d, R32_A0; call r32_r
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_wrap; jmp .Lr32e_ret
1:  mov edi, 0x13; mov esi, 3; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i; jmp .Lr32e_ret
2:  mov edi, 0x13; mov esi, 4; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, -1; call r32_i
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_wrap; jmp .Lr32e_ret

.Lr32e_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lr32e_and
    cmp ebx, TOK_OR;  je .Lr32e_or
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A0; call r32_pop
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; jne 3f
    mov edi, HELPER_STR_CONCAT; call r32_emit_call_helper; jmp .Lr32e_ret
3:
    cmp ebx, TOK_EQ; je 2f
    cmp ebx, TOK_NEQ; jne .Lr32e_unsupported
2:
    mov edi, HELPER_STR_EQ; call r32_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lr32e_ret
    mov edi, 0x13; mov esi, 4; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i; jmp .Lr32e_ret
1:  mov rdi, r12; call r32_set_loc
    mov edi, ebx; mov esi, r13d; call r32_emit_binop; jmp .Lr32e_ret

.Lr32e_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_ZERO; mov r9d, R32_A0; call r32_r
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j; jmp .Lr32e_ret

.Lr32e_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_ZERO; mov r9d, R32_A0; call r32_r
    call r32_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j; jmp .Lr32e_ret

.Lr32e_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_emit_wrap; jmp .Lr32e_ret

.Lr32e_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lr32e_idx_str
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov rdi, r12; call r32_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call r32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2; jmp .Lr32e_ret
.Lr32e_idx_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr; call r32_push_a0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_T2; call r32_pop
    mov edi, R32_A1; call r32_pop
    mov rdi, r12; call r32_set_loc
    mov edi, 7; mov esi, R32_A1; mov edx, R32_A2; mov ecx, TRAP_INDEX; call r32_emit_b_trap
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_A1; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i; jmp .Lr32e_ret

.Lr32e_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    cmp eax, TY_SB; je .Lr32e_len_sb
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    mov edi, R32_A0; mov esi, eax; shr esi, 16; call r32_li; jmp .Lr32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper; jmp .Lr32e_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; mov esi, R32_A0; call r32_load_var; jmp .Lr32e_ret

.Lr32e_len_sb:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    push rdi; call r32_var_type; pop rdi
    mov esi, R32_A0
    test eax, VMETA_BYREF; jnz 1f
    call r32_lea_var; jmp 2f
1:  call r32_load_var
2:  RV32_LW R32_A0, R32_A0, 8
    jmp .Lr32e_ret

.Lr32e_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_SB_APPEND; je .Lr32m_sb_append
    cmp ebx, BUILTIN_SB_APPEND_INT; je .Lr32m_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lr32m_sb_append
    cmp ebx, BUILTIN_SB_CLEAR; je .Lr32m_sb_clear
    cmp ebx, BUILTIN_SB_TO_STR; je .Lr32m_sb_to_str
    cmp ebx, BUILTIN_VEC_LEN; je .Lr32m_sb_len
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lr32m_sb_len
    cmp ebx, BUILTIN_STR_SLICE; je .Lr32m_slice
    cmp ebx, BUILTIN_STR_TRIM; je .Lr32m_trim
    cmp ebx, BUILTIN_TO_STRING; je .Lr32m_to_str
    mov r14d, HELPER_STR_STARTS
    cmp ebx, BUILTIN_STR_STARTS; je .Lr32m_affix
    mov r14d, HELPER_STR_ENDS
    cmp ebx, BUILTIN_STR_ENDS; je .Lr32m_affix
    cmp ebx, BUILTIN_STR_LEN; jne .Lr32e_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32m_affix:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A0; call r32_pop
    mov edi, r14d; call r32_emit_call_helper
    jmp .Lr32e_ret

.Lr32m_sb_append:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr; call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    cmp ebx, BUILTIN_SB_APPEND_INT; jne 1f
    RV32_ADDI R32_A1, R32_ZERO, 0
    mov edi, HELPER_I64_TO_STR; call r32_emit_call_helper
1:  RV32_ADDI R32_A1, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    xor esi, esi; cmp ebx, BUILTIN_SB_APPEND_BYTE; sete sil
    mov edi, R32_A2; call r32_li                  # 1 for a single byte, 0 for text
    mov edi, HELPER_SB_APPEND; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32m_sb_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    RV32_SW R32_ZERO, R32_A0, 8
    jmp .Lr32e_ret
.Lr32m_sb_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_SB; jne .Lr32e_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    RV32_LW R32_A0, R32_A0, 8
    cmp ebx, BUILTIN_VEC_IS_EMPTY; jne .Lr32e_ret
    mov edi, 0x13; mov esi, 3; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i
    jmp .Lr32e_ret
.Lr32m_sb_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_SB_TO_STR; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32m_trim:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_STR_TRIM; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32m_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr; call r32_push_a0
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    RV32_ADDI R32_A2, R32_A0, 0
    mov edi, R32_A1; call r32_pop
    mov edi, R32_A0; call r32_pop
    mov edi, HELPER_STR_SLICE; call r32_emit_call_helper
    mov rdi, r12; call r32_set_loc
    xor edi, edi; mov esi, R32_A0; xor edx, edx; mov ecx, TRAP_INDEX; call r32_emit_b_trap
    jmp .Lr32e_ret

.Lr32m_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je .Lr32e_ret
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8; jb .Lr32e_unsupported
    cmp eax, TY_U64; ja .Lr32e_unsupported
2:  xor esi, esi; cmp eax, TY_U8; setae sil
    mov edi, R32_A1; call r32_li
    mov edi, HELPER_I64_TO_STR; call r32_emit_call_helper
    jmp .Lr32e_ret
1:  lea rdi, [rip + .Lr32_s_true];  mov esi, 4; call r32_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lr32_s_false]; mov esi, 5; call r32_add_rodata; mov r15d, eax
    mov edi, R32_T0; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, R32_T1; mov esi, PATCH_RODATA; mov edx, r15d; call r32_emit_adr
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short # beq a0, x0, +12
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0x0080006F; call r32_emit32         # jal x0, +8
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T1; xor r8d, r8d; call r32_i
    jmp .Lr32e_ret

.Lr32e_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_SB_NEW;      je .Lr32c_sb_new
    cmp ebx, BUILTIN_PRINT;       je .Lr32c_print
    cmp ebx, BUILTIN_PRINTLN;     je .Lr32c_println
    cmp ebx, BUILTIN_PANIC;       je .Lr32c_panic
    cmp ebx, BUILTIN_ASSERT;      je .Lr32c_assert
    cmp ebx, BUILTIN_STR_EQ;      je .Lr32c_str_eq
    cmp ebx, BUILTIN_MEM_READ;    je .Lr32c_mread32
    cmp ebx, BUILTIN_MEM_WRITE;   je .Lr32c_mwrite32
    cmp ebx, BUILTIN_MEM_READ8;   je .Lr32c_mread8
    cmp ebx, BUILTIN_MEM_READ16;  je .Lr32c_mread16
    cmp ebx, BUILTIN_MEM_READ32;  je .Lr32c_mread32
    cmp ebx, BUILTIN_MEM_WRITE8;  je .Lr32c_mwrite8
    cmp ebx, BUILTIN_MEM_WRITE16; je .Lr32c_mwrite16
    cmp ebx, BUILTIN_MEM_WRITE32; je .Lr32c_mwrite32
    cmp ebx, BUILTIN_OS_SLEEP_MS;    je .Lr32c_sleep_ms
    cmp ebx, BUILTIN_OS_PID;         je .Lr32c_os_pid
    cmp ebx, BUILTIN_FS_WRITE_FILE;  je .Lr32c_fs_write_file
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lr32c_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lr32c_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lr32c_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lr32c_fs_exists
    cmp ebx, BUILTIN_FS_IS_DIR;      je .Lr32c_fs_is_dir
    cmp ebx, BUILTIN_FS_IS_FILE;     je .Lr32c_fs_is_file
    cmp ebx, BUILTIN_FS_FILE_SIZE;   je .Lr32c_fs_file_size
    cmp ebx, BUILTIN_FS_RMDIR;       je .Lr32c_fs_rmdir
    cmp ebx, BUILTIN_FS_RENAME;      je .Lr32c_fs_rename
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lr32c_fs_remove
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lr32c_fs_mkdir
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lr32c_os_chdir
    cmp ebx, BUILTIN_OS_ARGC;        je .Lr32c_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;     je .Lr32c_os_arg_str
    cmp ebx, BUILTIN_OS_EXIT;        je .Lr32c_os_exit
    cmp ebx, BUILTIN_OS_EXEC;        je .Lr32c_os_exec
    cmp ebx, BUILTIN_ADDR_OF;     je .Lr32c_addr_of
    cmp ebx, BUILTIN_FN_PTR;      je .Lr32c_fn_ptr
    cmp ebx, BUILTIN_ASM;         je .Lr32c_asm
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lr32e_unsupported

    # User function call
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Lr32c_unsup
    xor r15d, r15d
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jz 1f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_A0; call r32_lea_var
    call r32_push_a0
    pop rax; mov r15d, 1
1:  mov eax, dword ptr [rax + FN_OFF_NODE]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lr32c_arg_loop:
    cmp r13, -1; je .Lr32c_pop_args
    xor ecx, ecx
    cmp r14, -1; je 2f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
2:  cmp ecx, TY_SLICE_BASE; jb .Lr32c_arg_sc
    cmp ecx, TY_ARRAY_BASE; jae .Lr32c_arg_sc
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call r32_var_type; pop rdi; push rax
    movzx edx, al; cmp edx, TY_ARRAY_BASE; jb 3f
    mov esi, R32_A0; call r32_lea_var; call r32_push_a0
    pop rax; mov edi, R32_A0; mov esi, eax; shr esi, 16; call r32_li; call r32_push_a0
    add r15d, 2; jmp .Lr32c_arg_next
3:  push rdi; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    pop rdi; pop rax; inc edi; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    add r15d, 2; jmp .Lr32c_arg_next
.Lr32c_arg_sc:
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    inc r15d
.Lr32c_arg_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lr32c_arg_loop
.Lr32c_pop_args:
    mov r13d, r15d
4:  test r13d, r13d; jz 5f
    dec r13d; lea edi, [r13d + R32_A0]; call r32_pop; jmp 4b
5:  mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x000000EF; call r32_emit32
    mov edi, r14d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    jmp .Lr32e_ret

.Lr32c_print:
    xor r14d, r14d; jmp 1f
.Lr32c_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je 2f
    cmp eax, TY_BOOL; je 3f
    cmp eax, TY_U32;  je 4f
    cmp eax, TY_U64;  je 4f
    mov edi, HELPER_PRINT_I64; call r32_emit_call_helper; jmp 5f
2:  mov edi, HELPER_PRINT_STR; call r32_emit_call_helper; jmp 5f
3:  mov edi, HELPER_PRINT_BOOL; call r32_emit_call_helper; jmp 5f
4:  mov edi, HELPER_PRINT_U64; call r32_emit_call_helper
5:  test r14d, r14d; jz .Lr32e_ret
    mov edi, HELPER_PRINT_NL; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_PANIC; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr; jmp 2f
1:  lea rdi, [rip + .Lr32_s_assert]; mov esi, 16; call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
2:  mov edi, HELPER_PANIC; call r32_emit_call_helper
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j; jmp .Lr32e_ret

.Lr32c_sb_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_A0; call r32_lea_var
    # Keep the creating loop's mark beside the pointer in the 24-byte
    # descriptor. Only a buffer born in this iteration can be rewound.
    cmp qword ptr [rip + g_bss_size], 0x10040; jae 1f
    mov qword ptr [rip + g_bss_size], 0x10040
1:  mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    RV32_LW R32_T1, R32_T0, 24
    RV32_SW R32_ZERO, R32_A0, 0
    RV32_SW R32_T1, R32_A0, 4
    RV32_SW R32_ZERO, R32_A0, 8
    RV32_SW R32_ZERO, R32_A0, 16
    jmp .Lr32e_ret

.Lr32c_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A0; call r32_pop
    mov edi, HELPER_STR_EQ; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_mread8:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x03; mov esi, 4; mov edx, R32_A0; mov ecx, R32_A0; xor r8d, r8d; call r32_i; jmp .Lr32e_ret
.Lr32c_mread16:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x03; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; xor r8d, r8d; call r32_i; jmp .Lr32e_ret
.Lr32c_mread32:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A0; xor r8d, r8d; call r32_i; jmp .Lr32e_ret
.Lr32c_mwrite8:
    xor r14d, r14d; jmp 1f
.Lr32c_mwrite16:
    mov r14d, 1; jmp 1f
.Lr32c_mwrite32:
    mov r14d, 2
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    mov edi, R32_T2; call r32_pop
    mov edi, 0x23; mov esi, r14d; mov edx, R32_T2; mov ecx, R32_A0; xor r8d, r8d; call r32_s; jmp .Lr32e_ret

.Lr32c_os_argc:
    mov edi, HELPER_OS_ARGC; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_OS_ARG; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_OS_MISC; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_os_pid:
    mov edi, R32_A7; mov esi, 172; call r32_li    # getpid
    mov edi, 0x00000073; call r32_emit32; jmp .Lr32e_ret

.Lr32c_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A0; call r32_pop
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_T0; call r32_lea_var
    mov edi, HELPER_FS_WRITE_FILE; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lr32c_push_u8buf
    mov edi, R32_A2; call r32_pop
    mov edi, R32_A1; call r32_pop
    mov edi, R32_A0; call r32_pop
    mov edi, 0x13; xor esi, esi; mov edx, R32_A3; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, HELPER_FS_RAW_IO; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lr32c_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lr32c_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    mov edi, 5; mov esi, R32_A0; mov edx, R32_ZERO; mov ecx, 8; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, R32_A2; call r32_pop
    mov edi, 7; mov esi, R32_A0; mov edx, R32_A2; mov ecx, 8; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A1; call r32_pop
    mov edi, R32_A0; call r32_pop
    mov edi, R32_A3; mov esi, r15d; call r32_li
    mov edi, HELPER_FS_RAW_IO; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    lea edi, [ebx + 1]; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    pop r12; pop rbx; ret
1:  push rcx; mov edi, ebx; mov esi, R32_A0; call r32_lea_var; call r32_push_a0
    pop rcx; shr ecx, 16; mov edi, R32_A0; mov esi, ecx; call r32_li; call r32_push_a0
    pop r12; pop rbx; ret

.Lr32c_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32; jmp .Lr32e_ret

.Lr32c_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_OS_EXEC; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_exists:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    mov edi, HELPER_FS_EXISTS; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_is_dir:
    mov r14d, 4; jmp .Lr32c_fs_stat               # S_IFDIR >> 12
.Lr32c_fs_is_file:
    mov r14d, 8; jmp .Lr32c_fs_stat               # S_IFREG >> 12
.Lr32c_fs_file_size:
    xor r14d, r14d
.Lr32c_fs_stat:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
    test r14d, r14d; jnz 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_T0; call r32_lea_var
1:  mov edi, R32_T1; mov esi, r14d; call r32_li
    mov edi, HELPER_FS_STAT_OP; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A3; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A0; call r32_pop
    mov edi, R32_A4; xor esi, esi; call r32_li
    mov r14d, 276; mov r15d, -100; jmp .Lr32c_fs_path # renameat2, AT_FDCWD
.Lr32c_fs_remove:
    mov r14d, 35; xor r15d, r15d; jmp .Lr32c_fs_one # unlinkat
.Lr32c_fs_rmdir:
    mov r14d, 35; mov r15d, 512; jmp .Lr32c_fs_one  # unlinkat, AT_REMOVEDIR
.Lr32c_fs_mkdir:
    mov r14d, 34; mov r15d, 0755; jmp .Lr32c_fs_one # mkdirat
.Lr32c_os_chdir:
    mov r14d, 49; xor r15d, r15d
.Lr32c_fs_one:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_expr
.Lr32c_fs_path:
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_T0; call r32_lea_var
    mov edi, R32_A2; movsxd rsi, r15d; call r32_li
    mov edi, R32_A7; mov esi, r14d; call r32_li
    mov edi, HELPER_FS_PATH_OP; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_lea_var; jmp .Lr32e_ret
.Lr32c_fn_ptr:
    mov edi, R32_A0; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; call r32_emit_adr; jmp .Lr32e_ret

.Lr32c_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]; mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Lr32a_loop:
    cmp rbx, r15; jae .Lr32e_ret
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lr32a_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Lr32a_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]; mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    lea r13, [rip + .Lasm_r32_tab]
8:  mov rdx, qword ptr [r13]; test rdx, rdx; jz 9f
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr; test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov edi, dword ptr [r13 + 8]; call r32_emit32; jmp .Lr32a_loop
9:  add rsp, 16
    mov edi, STDERR_FD; lea rsi, [rip + .Lr32_asm_err]; call write_cstr
    inc qword ptr [rip + g_err_count]; jmp .Lr32e_ret

.Lr32c_unsup:
    mov edi, STDERR_FD; lea rsi, [rip + .Lr32_unsup]; call write_cstr
    inc qword ptr [rip + g_err_count]

    jmp .Lr32e_ret
.Lr32e_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lr32e_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

r32_emit_strings:
    # StringBuilder stores a buffer, byte count and capacity. Reuse it on
    # clear and grow geometrically. The trailing NUL occupies one byte.
    bt rbx, HELPER_SB_APPEND; jnc .Lr32h_str_snapshot
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    RV32_ADDI R32_SP, R32_SP, -48
    RV32_SW R32_RA, R32_SP, 40
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 8
    RV32_B 0, R32_A2, R32_ZERO, 20                # append(str)
    RV32_SB R32_A1, R32_SP, 32                    # appendByte(u8)
    RV32_ADDI R32_A1, R32_SP, 32
    RV32_SW R32_A1, R32_SP, 8
    RV32_B 0, R32_ZERO, R32_ZERO, 16
    RV32_ADDI R32_A0, R32_A1, 0
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    RV32_ADDI R32_A2, R32_A0, 0
    RV32_SW R32_A2, R32_SP, 16
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_T0, 8
    RV32_ADD R32_T2, R32_T1, R32_A2
    RV32_B 7, R32_T2, R32_T1, 8
    mov edi, 0x00100073; call r32_emit32
    RV32_ADDI R32_T2, R32_T2, 1
    RV32_B 4, R32_ZERO, R32_T2, 8
    mov edi, 0x00100073; call r32_emit32          # length overflow
    RV32_LW R32_T3, R32_T0, 16
    mov edi, 7; mov esi, R32_T3; mov edx, R32_T2; call r32_emit_b_long; push rax
    RV32_ADD R32_A0, R32_T3, R32_T3
    RV32_B 5, R32_A0, R32_ZERO, 8
    RV32_ADDI R32_A0, R32_T2, 0              # doubling exceeds a signed word
    RV32_B 1, R32_A0, R32_ZERO, 8
    RV32_ADDI R32_A0, R32_ZERO, 64
    RV32_B 7, R32_A0, R32_T2, 8
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_SW R32_A0, R32_SP, 24
    RV32_LW R32_A1, R32_SP, 0
    mov edi, HELPER_VEC_GROW; call r32_emit_call_helper
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_T0, 8
    RV32_LW R32_T2, R32_T0, 0
    RV32_LW R32_T3, R32_SP, 24
    RV32_SW R32_T3, R32_T0, 16
    RV32_SW R32_A0, R32_T0, 0
    RV32_COPY R32_A0, R32_T2, R32_T1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    RV32_LW R32_T1, R32_T0, 8
    RV32_LW R32_T2, R32_T0, 0
    RV32_ADD R32_T2, R32_T2, R32_T1
    RV32_LW R32_A1, R32_SP, 8
    RV32_LW R32_A2, R32_SP, 16
    RV32_ADD R32_T1, R32_T1, R32_A2
    RV32_SW R32_T1, R32_T0, 8
    RV32_COPY R32_T2, R32_A1, R32_A2
    RV32_SB R32_ZERO, R32_T2, 0
    RV32_LW R32_RA, R32_SP, 40
    RV32_ADDI R32_SP, R32_SP, 48
    mov edi, 0x00008067; call r32_emit32

    # Snapshots, slices and trims share the same length-delimited copy.
.Lr32h_str_snapshot:
    mov r13d, -1
    bt rbx, HELPER_SB_TO_STR; jnc .Lr32h_str_slice
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    RV32_LW R32_A1, R32_A0, 8
    RV32_LW R32_A0, R32_A0, 0
    call r32_emit_j_ph; mov r13, rax
.Lr32h_str_slice:
    mov r14d, -1
    bt rbx, HELPER_STR_SLICE; jnc .Lr32h_str_trim
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    # Require 0 <= start <= end and stop at the first NUL. A null
    # result causes an index trap at the caller's source location.
    RV32_B 6, R32_A2, R32_A1, 36
    RV32_ADDI R32_T0, R32_A0, 0
    RV32_ADDI R32_T1, R32_ZERO, 0
    RV32_B 0, R32_T1, R32_A2, 32
    RV32_LBU R32_T2, R32_T0, 0
    RV32_B 0, R32_T2, R32_ZERO, 16
    RV32_ADDI R32_T0, R32_T0, 1
    RV32_ADDI R32_T1, R32_T1, 1
    RV32_B 0, R32_ZERO, R32_ZERO, -20
    RV32_ADDI R32_A0, R32_ZERO, 0
    mov edi, 0x00008067; call r32_emit32
    RV32_ADD R32_A0, R32_A0, R32_A1
    RV32_SUB R32_A1, R32_A2, R32_A1
    call r32_emit_j_ph; mov r14, rax
.Lr32h_str_trim:
    bt rbx, HELPER_STR_TRIM; jnc .Lr32h_str_copy
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    # Track the first byte and the byte after the last non-whitespace byte.
    RV32_ADDI R32_T0, R32_A0, 0
    RV32_ADDI R32_A1, R32_A0, 0
    RV32_LBU R32_T1, R32_T0, 0
    RV32_B 0, R32_T1, R32_ZERO, 64
    RV32_ADDI R32_T2, R32_ZERO, 32
    RV32_B 0, R32_T1, R32_T2, 36
    RV32_ADDI R32_T2, R32_ZERO, 9
    RV32_B 0, R32_T1, R32_T2, 28
    RV32_ADDI R32_T2, R32_ZERO, 10
    RV32_B 0, R32_T1, R32_T2, 20
    RV32_ADDI R32_T2, R32_ZERO, 13
    RV32_B 0, R32_T1, R32_T2, 12
    RV32_ADDI R32_A1, R32_T0, 1
    RV32_B 0, R32_ZERO, R32_ZERO, 16
    RV32_B 1, R32_T0, R32_A0, 12
    RV32_ADDI R32_A0, R32_A0, 1
    RV32_ADDI R32_A1, R32_A0, 0
    RV32_ADDI R32_T0, R32_T0, 1
    RV32_B 0, R32_ZERO, R32_ZERO, -64
    RV32_SUB R32_A1, R32_A1, R32_A0
.Lr32h_str_copy:
    cmp r13d, -1; jne 1f
    cmp r14d, -1; jne 2f
    bt rbx, HELPER_STR_TRIM; jnc .Lr32h_str_done
    jmp 3f
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    cmp r14d, -1; je 3f
2:  mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
3:  RV32_ADDI R32_SP, R32_SP, -32
    RV32_SW R32_RA, R32_SP, 24
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 8
    RV32_ADDI R32_A0, R32_A1, 1
    mov edi, HELPER_STR_ALLOC; call r32_emit_call_helper
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_SP, 8
    RV32_ADDI R32_T2, R32_A0, 0
    RV32_COPY R32_T2, R32_T0, R32_T1
    RV32_SB R32_ZERO, R32_T2, 0
    RV32_LW R32_RA, R32_SP, 24
    RV32_ADDI R32_SP, R32_SP, 32
    mov edi, 0x00008067; call r32_emit32
.Lr32h_str_done:

    # Concat saves both inputs and byte lengths before requesting storage.
    bt rbx, HELPER_STR_CONCAT; jnc .Lr32h_itoa
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_SW R32_RA, R32_SP, 28
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 4
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    RV32_SW R32_A0, R32_SP, 8
    RV32_LW R32_A0, R32_SP, 4
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    RV32_SW R32_A0, R32_SP, 12
    RV32_LW R32_T0, R32_SP, 8
    RV32_ADD R32_A0, R32_A0, R32_T0
    RV32_B 7, R32_A0, R32_T0, 8
    mov edi, 0x00100073; call r32_emit32
    RV32_ADDI R32_A0, R32_A0, 1
    RV32_B 4, R32_ZERO, R32_A0, 8
    mov edi, 0x00100073; call r32_emit32
    mov edi, HELPER_STR_ALLOC; call r32_emit_call_helper
    RV32_ADDI R32_T2, R32_A0, 0
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_SP, 8
    RV32_COPY R32_T2, R32_T0, R32_T1
    RV32_LW R32_T0, R32_SP, 4
    RV32_LW R32_T1, R32_SP, 12
    RV32_COPY R32_T2, R32_T0, R32_T1
    RV32_SB R32_ZERO, R32_T2, 0
    RV32_LW R32_RA, R32_SP, 28
    RV32_ADDI R32_SP, R32_SP, 32
    mov edi, 0x00008067; call r32_emit32

    # a0 is the integer, a1 selects unsigned conversion. Format directly
    # into the new allocation backwards, including the i32 minimum.
.Lr32h_itoa:
    bt rbx, HELPER_I64_TO_STR; jnc .Lr32h_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    RV32_ADDI R32_SP, R32_SP, -16
    RV32_SW R32_RA, R32_SP, 12
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 4
    RV32_ADDI R32_A0, R32_ZERO, 16
    mov edi, HELPER_STR_ALLOC; call r32_emit_call_helper
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_SP, 4
    RV32_LW R32_RA, R32_SP, 12
    RV32_ADDI R32_SP, R32_SP, 16
    RV32_ADDI R32_A0, R32_A0, 15
    RV32_SB R32_ZERO, R32_A0, 0
    RV32_ADDI R32_T2, R32_ZERO, 0
    RV32_B 1, R32_T1, R32_ZERO, 16
    RV32_B 5, R32_T0, R32_ZERO, 12
    RV32_ADDI R32_T2, R32_ZERO, 1
    RV32_SUB R32_T0, R32_ZERO, R32_T0
    RV32_ADDI R32_T1, R32_ZERO, 10
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T3; mov r8d, R32_T0; mov r9d, R32_T1; call r32_r
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_T0; mov r9d, R32_T1; call r32_r
    RV32_ADDI R32_T3, R32_T3, 48
    RV32_ADDI R32_A0, R32_A0, -1
    RV32_SB R32_T3, R32_A0, 0
    RV32_B 1, R32_T0, R32_ZERO, -20
    RV32_B 0, R32_T2, R32_ZERO, 16
    RV32_ADDI R32_T3, R32_ZERO, 45
    RV32_ADDI R32_A0, R32_A0, -1
    RV32_SB R32_T3, R32_A0, 0
    mov edi, 0x00008067; call r32_emit32

.Lr32h_scope:
    # The mark saves the allocation cursor, remaining bytes, slab head and
    # previous mark. Preserve a0 in case this runs at a function return.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .Lr32h_no_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    RV32_ADDI R32_T6, R32_A0, 0
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    RV32_LW R32_T1, R32_SP, 16
    RV32_LW R32_T2, R32_T0, 16
    RV32_B 0, R32_T2, R32_T1, 28
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_LW R32_A1, R32_T2, 8
    RV32_LW R32_T2, R32_T2, 0
    RV32_ADDI R32_A7, R32_ZERO, 215              # munmap
    mov edi, 0x00000073; call r32_emit32
    RV32_B 0, R32_ZERO, R32_ZERO, -24
    RV32_SW R32_T1, R32_T0, 16
    RV32_LW R32_T2, R32_SP, 0
    RV32_SW R32_T2, R32_T0, 0
    RV32_LW R32_T2, R32_SP, 8
    RV32_SW R32_T2, R32_T0, 8
    RV32_LW R32_T2, R32_SP, 24
    RV32_SW R32_T2, R32_T0, 24
    RV32_ADDI R32_SP, R32_SP, 32
    RV32_ADDI R32_A0, R32_T6, 0
    mov edi, 0x00008067; call r32_emit32
.Lr32h_no_scope:

    # HELPER_STR_ALLOC(a0=size): use the original BSS slab, then map fresh
    # storage. Returned strings can outlive the function that created them.
.Lr32h_salloc:
    bt rbx, HELPER_STR_ALLOC; jnc .Lr32h_str_return
    cmp qword ptr [rip + g_bss_size], 0x60000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_GROW * 8], rax
    # Buffers owned by another scope must survive rewinds.
    # Route their capacity growth through a second, persistent cursor.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 1f
    bt rbx, HELPER_SB_APPEND; jnc 1f
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    RV32_LW R32_T1, R32_T0, 24
    RV32_B 0, R32_T1, R32_ZERO, 16
    RV32_LW R32_T2, R32_A1, 4
    RV32_B 0, R32_T2, R32_T1, 8
    RV32_ADDI R32_T0, R32_T0, 32
    call r32_emit_j_ph; push rax
    jmp 3f
1:  push -1
3:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    pop rdi; cmp rdi, -1; je 4f
    mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
4:  # Guard the signed byte count before adding alignment and slab metadata.
    mov edi, R32_T4; mov esi, 0x7fffffe8; call r32_li
    RV32_B 7, R32_T4, R32_A0, 8
    mov edi, 0x00100073; call r32_emit32
    RV32_ADDI R32_T1, R32_A0, 7
    mov edi, 0x13; mov esi, 7; mov edx, R32_T1; mov ecx, R32_T1; mov r8d, -8; call r32_i
    RV32_LW R32_T2, R32_T0, 0                      # next byte
    RV32_LW R32_T3, R32_T0, 8                      # remaining bytes
    mov edi, 1; mov esi, R32_T2; xor edx, edx; call r32_emit_b_long; push rax
    mov edi, 0x13; mov esi, 7; mov edx, R32_T4; mov ecx, R32_T0; mov r8d, 32; call r32_i
    mov edi, 1; mov esi, R32_T4; xor edx, edx; call r32_emit_b_long; push rax
    RV32_ADDI R32_T2, R32_T0, 64
    mov edi, R32_T3; mov esi, 0x4ffc0; call r32_li
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 7; mov esi, R32_T3; mov edx, R32_T1; call r32_emit_b_long; push rax
    # mmap2(NULL, max(aligned_size, 64 KiB), READ|WRITE, PRIVATE|ANON, -1, 0)
    mov edi, R32_T3; mov esi, 65536; call r32_li
    RV32_B 7, R32_T3, R32_T1, 8
    RV32_ADDI R32_T3, R32_T1, 0
    RV32_ADDI R32_A0, R32_ZERO, 0
    RV32_ADDI R32_A1, R32_T3, 16                 # previous slab and mapping size
    RV32_ADDI R32_A2, R32_ZERO, 3
    RV32_ADDI R32_A3, R32_ZERO, 34
    RV32_ADDI R32_A4, R32_ZERO, -1
    RV32_ADDI R32_A5, R32_ZERO, 0
    RV32_ADDI R32_A7, R32_ZERO, 222
    mov edi, 0x00000073; call r32_emit32
    # RV32 mappings may use bit 31. Only the Linux errno range is invalid.
    mov edi, R32_T4; mov esi, -4095; call r32_li
    RV32_B 0, R32_A0, R32_ZERO, 8
    RV32_B 6, R32_A0, R32_T4, 8
    mov edi, 0x00100073; call r32_emit32          # allocation failed
    RV32_LW R32_T4, R32_T0, 16
    RV32_SW R32_T4, R32_A0, 0
    RV32_SW R32_A1, R32_A0, 8
    RV32_SW R32_A0, R32_T0, 16
    RV32_ADDI R32_T2, R32_A0, 16
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_ADD R32_T2, R32_T2, R32_T1
    RV32_SUB R32_T3, R32_T3, R32_T1
    RV32_SW R32_T2, R32_T0, 0
    RV32_SW R32_T3, R32_T0, 8
    mov edi, 0x00008067; call r32_emit32

.Lr32h_str_return:
    ret

# --- RV32IM Runtime Helpers (Linux RV32 syscalls: write=64, exit_group=94) ---
r32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    bt rbx, HELPER_SB_APPEND; jc 1f
    bt rbx, HELPER_STR_CONCAT; jnc 2f
1:  bts rbx, HELPER_STR_LEN
    jmp 3f
2:  test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jnz 3f
    bt rbx, HELPER_SB_TO_STR; jc 3f
    bt rbx, HELPER_STR_SLICE; jc 3f
    bt rbx, HELPER_STR_TRIM; jc 3f
    bt rbx, HELPER_I64_TO_STR; jnc 4f
3:  bts rbx, HELPER_STR_ALLOC
4:  mov qword ptr [rip + g_used_helpers], rbx
    call r32_emit_strings

    test ebx, HBIT_STR_STARTS | HBIT_STR_ENDS
    jz 1f
    call riscv_emit_str_affixes
1:
    # HELPER_PRINT_STR(a0=cstr)
    bt rbx, HELPER_PRINT_STR; jnc .Lr32h_nl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A1; mov r9d, R32_A2; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T1; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_NL()
.Lr32h_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lr32h_i32
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, 10; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_SP; mov ecx, R32_T0; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 16; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_I64 (signed 32-bit decimal)
.Lr32h_i32:
    bt rbx, HELPER_PRINT_I64; jnc .Lr32h_u32
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T3; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T4; xor ecx, ecx; mov r8d, 10; call r32_i
    mov edi, 5; mov esi, R32_A0; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_T3; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_ZERO; mov r9d, R32_A0; call r32_r
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r # divu
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r # remu
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; mov ecx, R32_T1; mov r8d, 48; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, -1; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A1; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0; mov esi, R32_T3; mov edx, R32_ZERO; mov ecx, 16; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; xor ecx, ecx; mov r8d, 45; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, -1; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A1; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A2; mov r8d, R32_A2; mov r9d, R32_A1; call r32_r
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_U64 (unsigned 32-bit decimal)
.Lr32h_u32:
    bt rbx, HELPER_PRINT_U64; jnc .Lr32h_bool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T4; xor ecx, ecx; mov r8d, 10; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; mov ecx, R32_T1; mov r8d, 48; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, -1; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A1; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A2; mov r8d, R32_A2; mov r9d, R32_A1; call r32_r
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_BOOL
.Lr32h_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lr32h_panic
    lea rdi, [rip + .Lr32_s_true];  mov esi, 4; call r32_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lr32_s_false]; mov esi, 5; call r32_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; mov r13, rax
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 4; call r32_i
    call r32_emit_j_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r15d; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 5; call r32_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PANIC(a0=msg)
.Lr32h_panic:
    bt rbx, HELPER_PANIC; jnc .Lr32h_trap
    lea rdi, [rip + .Lr32_s_panic]; mov esi, 14; call r32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_S1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 14; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_S1; mov r9d, R32_A2; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T1; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_S1; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, 10; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_SP; mov ecx, R32_T0; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 101; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32

    # HELPER_TRAP(a0=packed_code) -> stderr + exit 101
.Lr32h_trap:
    bt rbx, HELPER_TRAP; jnc .Lr32h_streq
    lea rdi, [rip + .Lr32_t_ovf]; mov esi, 24; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_idx]; mov esi, 27; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_div]; mov esi, 24; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_shf]; mov esi, 33; call r32_add_rodata; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 0x13; mov esi, 5; mov edx, R32_T0; mov ecx, R32_A0; mov r8d, 30; call r32_i
    mov edi, 0x13; mov esi, 7; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 3; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0; mov esi, R32_T0; mov edx, R32_ZERO; call r32_emit_b_long; push rax
    mov edi, 0; mov esi, R32_T0; mov edx, R32_T1;   call r32_emit_b_long; push rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0; mov esi, R32_T0; mov edx, R32_T1;   call r32_emit_b_long; push rax
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 33; call r32_i
    call r32_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 24; call r32_i
    call r32_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 27; call r32_i
    call r32_emit_j_ph; mov r13, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 24; call r32_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    add rsp, 32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 101; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32

    # HELPER_STR_EQ(a0=s1, a1=s2) -> a0
.Lr32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lr32h_slen
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, R32_T0; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_A1; xor r8d, r8d; call r32_i
    mov edi, 1; mov esi, R32_T0; mov edx, R32_T1; mov ecx, 28; call r32_emit_b_short
    mov edi, 0; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, 16; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x00008067; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_STR_LEN(a0=s) -> a0
.Lr32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lr32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_T2; mov ecx, R32_T1; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T2; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_OS_ARGC
.Lr32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lr32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_OS_ARG(a0=idx) -> a0=argv[idx] or ""
.Lr32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lr32h_fs_raw
    lea rdi, [rip + .Lr32_empty_s]; xor esi, esi; call r32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 4; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; push rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    mov edi, 0x03; mov esi, 2; mov edx, R32_T1; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 5; mov esi, R32_A0; mov edx, R32_T1; call r32_emit_b_long; push rax
    mov edi, 0x03; mov esi, 2; mov edx, R32_T2; mov ecx, R32_T0; mov r8d, 4; call r32_i
    mov edi, 0x13; mov esi, 1; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 2; call r32_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_A0; call r32_r
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x00008067; call r32_emit32

.Lr32h_fs_raw:
    mov edi, 2; call riscv_emit_fs_helpers

    # RV32 Linux uses clock_nanosleep_time64 with two 64-bit timespec fields.
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lr32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    RV32_B 4, R32_ZERO, R32_A0, 8
    mov edi, 0x00008067; call r32_emit32
    RV32_ADDI R32_SP, R32_SP, -16
    RV32_ADDI R32_T0, R32_ZERO, 1000
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T2; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, R32_T0; mov esi, 1000000; call r32_li
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_T0; call r32_r
    RV32_SW R32_T1, R32_SP, 0
    RV32_SW R32_ZERO, R32_SP, 4
    RV32_SW R32_T2, R32_SP, 8
    RV32_SW R32_ZERO, R32_SP, 12
    RV32_ADDI R32_A7, R32_ZERO, 407
    RV32_ADDI R32_A1, R32_ZERO, 0
    RV32_ADDI R32_A2, R32_SP, 0
    RV32_ADDI R32_A3, R32_SP, 0             # reuse request for remaining time
    RV32_ADDI R32_T0, R32_ZERO, -4          # -EINTR
    RV32_ADDI R32_A0, R32_ZERO, 1           # CLOCK_MONOTONIC
    mov edi, 0x00000073; call r32_emit32
    RV32_B 0, R32_A0, R32_T0, -8
    RV32_ADDI R32_SP, R32_SP, 16
    mov edi, 0x00008067; call r32_emit32

.Lr32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lr32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -160; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_S1; mov r8d, 144; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_S1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 17; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A3; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A4; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 220; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 4; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; push rax # [1] err
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; push rax # [2] parent
    lea rdi, [rip + .Lr32_s_sh]; mov esi, 7; call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_A0; mov r8d, 0; call r32_s
    lea rdi, [rip + .Lr32_s_dashc]; mov esi, 2; call r32_add_rodata
    mov edi, R32_T0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_T0; mov r8d, 4; call r32_s
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_S1; mov r8d, 8; call r32_s
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_ZERO; mov r8d, 12; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 221; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 127; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32
    # parent: waitid(P_PID=1, pid=a0, &siginfo=sp, WEXITED=4, NULL) (syscall 95 on RV32)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [2]
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i # a1 = pid
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i     # a0 = P_PID
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_SP; xor r8d, r8d; call r32_i # a2 = &siginfo
    mov edi, 0x13; xor esi, esi; mov edx, R32_A3; xor ecx, ecx; mov r8d, 4; call r32_i     # a3 = WEXITED
    mov edi, 0x13; xor esi, esi; mov edx, R32_A4; xor ecx, ecx; xor r8d, r8d; call r32_i   # a4 = NULL
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 95; call r32_i    # SYS_waitid
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_SP; mov r8d, 20; call r32_i   # lw a0, 20(sp) (si_status)
    call r32_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [1]
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, -1; call r32_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 0x03; mov esi, 2; mov edx, R32_S1; mov ecx, R32_SP; mov r8d, 144; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 160; call r32_i
    mov edi, 0x00008067; call r32_emit32

.Lr32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lr32_size_log: .byte 0, 2, 0, 2, 2, 0, 1, 2, 0, 1, 2, 2, 2, 2
.Lr32_ty_size:  .byte 0, 4, 1, 4, 4, 1, 2, 4, 1, 2, 4, 4, 4, 4
.Lr32_main:     .asciz "main"
.Lr32_empty_s:  .asciz ""
.Lr32_s_sh:     .asciz "/bin/sh"
.Lr32_s_dashc:  .asciz "-c"
.Lr32_no_main:  .asciz "error: no 'main' function found in program\n"
.Lr32_s_true:   .ascii "true"
.Lr32_s_false:  .ascii "false"
.Lr32_s_panic:  .ascii "error: panic: "
.Lr32_s_assert: .ascii "assertion failed"
.Lr32_t_ovf:    .ascii "error: integer overflow\n"
.Lr32_t_idx:    .ascii "error: index out of bounds\n"
.Lr32_t_div:    .ascii "error: division by zero\n"
.Lr32_t_shf:    .ascii "error: shift count out of bounds\n"
.Lr32_unsup:    .asciz "error[E0501]: builtin or feature not yet supported on --target riscv32\n"
.Lr32_asm_err:  .asciz "error[E0501]: unsupported instruction in inline asm() for riscv32\n  help / what you can do: supported RV32 instructions are nop, wfi, ebreak, ecall, fence, ret\n"

.Lasm_r32_nop:    .asciz "nop"
.Lasm_r32_wfi:    .asciz "wfi"
.Lasm_r32_ebreak: .asciz "ebreak"
.Lasm_r32_ecall:  .asciz "ecall"
.Lasm_r32_fence:  .asciz "fence"
.Lasm_r32_ret:    .asciz "ret"

SEC_RELRO
.p2align 3
.Lasm_r32_tab:
    .quad .Lasm_r32_nop,    0x00000013
    .quad .Lasm_r32_wfi,    0x10500073
    .quad .Lasm_r32_ebreak, 0x00100073
    .quad .Lasm_r32_ecall,  0x00000073
    .quad .Lasm_r32_fence,  0x0FF0000F
    .quad .Lasm_r32_ret,    0x00008067
    .quad 0, 0
