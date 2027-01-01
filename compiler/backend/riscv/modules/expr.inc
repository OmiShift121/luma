# compiler/backend/riscv/modules/expr.inc — Binary ops & expression emitters
# --- Binary Operations (RV64IMFD with overflow/div0/shift checks) ---
# rv_emit_binop(edi=op_tok, esi=operand_type): a0 = a0 <op> a1
rv_emit_binop:
    push rbx; push r12
    mov ebx, edi
    mov r12d, esi
    cmp r12d, TY_F64; je .Lrvb_f64
    cmp r12d, TY_F32; je .Lrvb_f32
    cmp ebx, TOK_PLUS;    je .Lrvb_add
    cmp ebx, TOK_MINUS;   je .Lrvb_sub
    cmp ebx, TOK_STAR;    je .Lrvb_mul
    cmp ebx, TOK_SLASH;   je .Lrvb_div
    cmp ebx, TOK_PERCENT; je .Lrvb_rem
    cmp ebx, TOK_AMP;     je .Lrvb_and
    cmp ebx, TOK_PIPE;    je .Lrvb_or
    cmp ebx, TOK_CARET;   je .Lrvb_xor
    cmp ebx, TOK_SHL;     je .Lrvb_shl
    cmp ebx, TOK_SHR;     je .Lrvb_shr
    cmp ebx, TOK_EQ;      je .Lrvb_eq
    cmp ebx, TOK_NEQ;     je .Lrvb_neq
    cmp ebx, TOK_LT;         je .Lrvb_lt
    cmp ebx, TOK_LE;         je .Lrvb_le
    cmp ebx, TOK_GT;         je .Lrvb_gt
    cmp ebx, TOK_GE;         je .Lrvb_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lrvb_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lrvb_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lrvb_mulw
    cmp ebx, TOK_PLUS_SAT;   je .Lrvb_adds
    cmp ebx, TOK_MINUS_SAT;  je .Lrvb_subs
    cmp ebx, TOK_STAR_SAT;   je .Lrvb_muls
    jmp .Lrvb_ret

.Lrvb_addw:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret
.Lrvb_subw:
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret
.Lrvb_mulw:
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret

.Lrvb_adds:
    cmp r12d, TY_U64; jne 1f
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 7; mov esi, RV_T2; mov edx, RV_A0; mov ecx, 8; call rv_emit_b_short # bgeu t2, a0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; xor ecx, ecx; mov r8d, -1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 5; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bge t0, 0, ok
    mov edi, RV_T2; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A1; mov r8d, 0x43F; call rv_i # srai t0, a1, 63
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
2:  mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_subs:
    cmp r12d, TY_U64; jne 1f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A1; mov ecx, 8; call rv_emit_b_short # bgeu a0, a1, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 5; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bge t0, 0, ok
    mov edi, RV_T2; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A1; mov r8d, 0x43F; call rv_i
    mov edi, 0x13; mov esi, 4; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, -1; call rv_i
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
2:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_muls:
    cmp r12d, TY_U64; jne 1f
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulhu
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, 8; call rv_emit_b_short # beq t0, 0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -1; call rv_i
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 1; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulh
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; mov esi, 5; mov edx, RV_T1; mov ecx, RV_A0; mov r8d, 0x43F; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax # beq t0, t1, ok
    mov edi, RV_A0; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    mov edi, 0x13; mov esi, 5; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 0x43F; call rv_i
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvb_ret
2:  mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    cmp r12d, TY_U32; jne 3f
    # Check the upper word before a signed clamp can misinterpret bit 63.
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 32; call rv_i # srli t0, a0, 32
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short # beq t0, zero, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -1; call rv_i # li a0, -1
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 32; call rv_i # srli a0, a0, 32
    jmp .Lrvb_ret
3:  mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_add:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_addu64
    cmp r12d, TY_I64; jne 1f
    # Signed 64-bit add overflow: t2 = a0+a1; ((a0^t2)&(a1^t2)) < 0 -> trap
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 4; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
.Lrvb_addu64:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 6; mov esi, RV_T2; mov edx, RV_A0; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
1:  mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_sub:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_subu64
    cmp r12d, TY_I64; jne 1f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 4; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
.Lrvb_subu64:
    mov edi, 6; mov esi, RV_A0; mov edx, RV_A1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    jmp .Lrvb_ret
1:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_mulu64
    cmp r12d, TY_I64; jne 1f
    mov edi, 0x33; mov esi, 1; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulh
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mul
    mov edi, 0x13; mov esi, 5; mov edx, RV_T1; mov ecx, RV_A0; mov r8d, 0x43F; call rv_i # srai t1, a0, 63
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    jmp .Lrvb_ret
.Lrvb_mulu64:
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulhu
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    jmp .Lrvb_ret
1:  mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_div:
    mov edi, 0; mov esi, RV_A1; mov edx, RV_ZERO; mov ecx, TRAP_DIV0; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz .Lrvb_divu
    # Signed MIN / -1 overflow check
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    lea rax, [rip + g_ty_min]; mov rsi, qword ptr [rax + r12 * 8]
    mov edi, RV_T0; call rv_li
    mov edi, 1; mov esi, RV_A0; mov edx, RV_T0; mov ecx, 16; call rv_emit_b_short # bne a0, MIN, +16
    mov edi, RV_T1; mov rsi, -1; call rv_li                                       # +4 (1 insn)
    mov edi, 0; mov esi, RV_A1; mov edx, RV_T1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap # +8 (2 insns)
1:  mov edi, 0x33; mov esi, 4; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # div
    jmp .Lrvb_ret
.Lrvb_divu:
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # divu
    jmp .Lrvb_ret

.Lrvb_rem:
    mov edi, 0; mov esi, RV_A1; mov edx, RV_ZERO; mov ecx, TRAP_DIV0; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x33; mov esi, 6; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # rem
    jmp .Lrvb_ret
1:  mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # remu
    jmp .Lrvb_ret

.Lrvb_and:
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r; jmp .Lrvb_ret
.Lrvb_or:
    mov edi, 0x33; mov esi, 6; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r; jmp .Lrvb_ret
.Lrvb_xor:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r; jmp .Lrvb_ret

.Lrvb_shl:
    lea rax, [rip + g_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, RV_T0; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T0; mov ecx, TRAP_SHIFT; call rv_emit_b_trap
    mov edi, 0x33; mov esi, 1; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap
    jmp .Lrvb_ret

.Lrvb_shr:
    lea rax, [rip + g_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, RV_T0; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T0; mov ecx, TRAP_SHIFT; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x33; mov esi, 5; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # sra
    jmp .Lrvb_ret
1:  mov edi, 0x33; mov esi, 5; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # srl
    jmp .Lrvb_ret

.Lrvb_eq:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # xor
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu a0, a0, 1
    jmp .Lrvb_ret
.Lrvb_neq:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r # sltu a0, x0, a0
    jmp .Lrvb_ret
.Lrvb_lt:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    jmp .Lrvb_ret
.Lrvb_gt:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A1; mov r9d, RV_A0; call rv_r
    jmp .Lrvb_ret
.Lrvb_le:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A1; mov r9d, RV_A0; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # xori 1
    jmp .Lrvb_ret
.Lrvb_ge:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    jmp .Lrvb_ret

# RV64FD Floating-Point Binary Ops
.Lrvb_f64:
    # fmv.d.x fa0(10), a0(10); fmv.d.x fa1(11), a1(11)
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_A1; xor r9d, r9d; call rv_r
    cmp ebx, TOK_PLUS;  je 1f
    cmp ebx, TOK_MINUS; je 2f
    cmp ebx, TOK_STAR;  je 3f
    cmp ebx, TOK_SLASH; je 4f
    cmp ebx, TOK_EQ;    je 5f
    cmp ebx, TOK_NEQ;   je 6f
    cmp ebx, TOK_LT;    je 7f
    cmp ebx, TOK_LE;    je 8f
    cmp ebx, TOK_GT;    je 9f
    # >= : fle.d a0, fa1, fa0
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r; jmp .Lrvb_ret
1:  mov edx, 0x01; jmp 10f
2:  mov edx, 0x05; jmp 10f
3:  mov edx, 0x09; jmp 10f
4:  mov edx, 0x0D
10: mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrvb_ret
5:  mov edi, 0x53; mov esi, 2; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
6:  mov edi, 0x53; mov esi, 2; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i; jmp .Lrvb_ret
7:  mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
8:  mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
9:  mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r; jmp .Lrvb_ret

.Lrvb_f32:
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 11; mov r8d, RV_A1; xor r9d, r9d; call rv_r
    cmp ebx, TOK_PLUS;  je 1f
    cmp ebx, TOK_MINUS; je 2f
    cmp ebx, TOK_STAR;  je 3f
    cmp ebx, TOK_SLASH; je 4f
    cmp ebx, TOK_EQ;    je 5f
    cmp ebx, TOK_NEQ;   je 6f
    cmp ebx, TOK_LT;    je 7f
    cmp ebx, TOK_LE;    je 8f
    cmp ebx, TOK_GT;    je 9f
    mov edi, 0x53; xor esi, esi; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r; jmp .Lrvb_ret
1:  mov edx, 0x00; jmp 10f
2:  mov edx, 0x04; jmp 10f
3:  mov edx, 0x08; jmp 10f
4:  mov edx, 0x0C
10: mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrvb_ret
5:  mov edi, 0x53; mov esi, 2; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
6:  mov edi, 0x53; mov esi, 2; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i; jmp .Lrvb_ret
7:  mov edi, 0x53; mov esi, 1; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
8:  mov edi, 0x53; xor esi, esi; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
9:  mov edi, 0x53; mov esi, 1; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r

.Lrvb_ret:
    pop r12; pop rbx
    ret

# --- Expressions (result in a0) ---
# Local collections live in the frame. Borrowed parameters hold an address.
rv_emit_vec_addr:
    push rdi; call rv_var_type; pop rdi
    mov esi, RV_A0
    test eax, VMETA_BYREF; jnz rv_load_var
    jmp rv_lea_var

rv_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lrve_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT;        je .Lrve_int
    cmp eax, NODE_FLOAT;      je .Lrve_int
    cmp eax, NODE_BOOL;       je .Lrve_int
    cmp eax, NODE_STR;        je .Lrve_str
    cmp eax, NODE_IDENT;      je .Lrve_ident
    cmp eax, NODE_ENUM_VAL;   je .Lrve_enum_val
    cmp eax, NODE_STRUCT_LIT; je .Lrve_struct_lit
    cmp eax, NODE_FIELD;      je .Lrve_field
    cmp eax, NODE_NULL;       je .Lrve_null
    cmp eax, NODE_OPT_WRAP;   je .Lrve_opt_wrap
    cmp eax, NODE_OPT_UNWRAP; je .Lrve_opt_unwrap
    cmp eax, NODE_COALESCE;   je .Lrve_coalesce
    cmp eax, NODE_RES_OK;     je .Lrve_res_ctor
    cmp eax, NODE_RES_ERR;    je .Lrve_res_ctor
    cmp eax, NODE_TRY_OP;     je .Lrve_try_op
    cmp eax, NODE_UNARY;      je .Lrve_unary
    cmp eax, NODE_BINARY;     je .Lrve_binary
    cmp eax, NODE_CAST;       je .Lrve_cast
    cmp eax, NODE_INDEX;      je .Lrve_index
    cmp eax, NODE_LEN;        je .Lrve_len
    cmp eax, NODE_METHOD;     je .Lrve_method
    cmp eax, NODE_CALL;       je .Lrve_call
    jmp .Lrve_unsupported

.Lrve_int:
    mov edi, RV_A0; mov rsi, qword ptr [r12 + NODE_OFF_A]; call rv_li
    jmp .Lrve_ret

.Lrve_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    jmp .Lrve_ret

.Lrve_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_var_type
    mov edi, eax; call ty_agg_size
    test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    jmp .Lrve_ret

.Lrve_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, RV_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    jmp .Lrve_ret
1:  mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, RV_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_s
    mov r14, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
2:  cmp r14, -1; je 3f
    mov rdi, r14; call rv_emit_expr
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    lea r8d, [r15d * 8 + 8]
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; call rv_s
    inc r15d
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret

.Lrve_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 3f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call rv_emit_expr
    mov ebx, dword ptr [r15 + NODE_OFF_TYPE]
    mov edi, ebx; call ty_agg_size; test eax, eax; jnz 2f
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, RV_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    mov edi, ebx; cmp edi, TY_ENUM_BASE; jb 10f; mov edi, TY_I64
10: call rv_store_t2
    jmp 20f
2:  mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov edi, RV_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A2; mov r8d, RV_A2; mov r9d, RV_T0; call rv_r
    mov edi, ebx; call ty_exact_size; mov edi, eax; call rv_emit_agg_copy_bytes
20: movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp 1b
3:  mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret

.Lrve_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, RV_T0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    mov ebx, dword ptr [r12 + NODE_OFF_TYPE]
    mov edi, ebx; call ty_agg_size; test eax, eax; jz 1f
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
1:  mov edi, ebx; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I64
2:  call rv_load_t2
    jmp .Lrve_ret

.Lrve_null:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_A0; mov ecx, RV_ZERO; xor r8d, r8d; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_A0; mov ecx, RV_ZERO; mov r8d, 8; call rv_s
    jmp .Lrve_ret

.Lrve_opt_wrap:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; mov r8d, 8; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

.Lrve_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_lea_var
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
2:  mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    jmp .Lrve_ret

.Lrve_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_OPT_BASE; jb 1f
    cmp eax, TY_RES_BASE; jb 2f
1:  mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
2:  call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_res_ctor:
    xor r14d, r14d
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r14b
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov rcx, qword ptr [r12 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rcx + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; mov r8d, 8; call rv_s
    jmp 2f
1:  push rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 8; call rv_i
    pop rdi; call rv_emit_agg_copy
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
2:  mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, r14d; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

.Lrve_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax                                # ok branch
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]    # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lrve_to_catch
    # Propagate Err via sret (var_id 0)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    xor edi, edi; mov esi, RV_A2; call rv_load_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_A2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 8; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 8; call rv_i
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 1f
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_A2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    jmp 2f
1:  mov edi, eax; call rv_emit_agg_copy
2:  xor edi, edi; mov esi, RV_A0; call rv_load_var
    call rv_emit_epilogue
    jmp .Lrve_to_ok
.Lrve_to_catch:
    mov r15, qword ptr [rip + rv_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1; je 4f
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 3f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    mov edi, ebx; mov esi, RV_A0; call rv_store_var
    jmp 4f
3:  push rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; mov r8d, 8; call rv_i
    mov edi, ebx; mov esi, RV_A2; call rv_lea_var
    pop rdi; call rv_emit_agg_copy
4:  lea rdi, [r15 + 12]; call riscv_link_exit
.Lrve_to_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size; test eax, eax; jnz 5f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    jmp .Lrve_ret
5:  mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    jmp .Lrve_ret

.Lrve_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    # TOK_MINUS
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je 3f
    cmp ecx, TY_F32; je 4f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 5f
    mov rdi, r12; call rv_set_loc
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]      # rv_set_loc clobbers ecx
    lea rdx, [rip + g_ty_min]; mov rsi, qword ptr [rdx + rcx * 8]
    mov edi, RV_T0; call rv_li
    mov edi, 0; mov esi, RV_A0; mov edx, RV_T0; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
5:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_wrap
    jmp .Lrve_ret
1:  mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu 1
    jmp .Lrve_ret
2:  mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, -1; call rv_i # xori -1
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_wrap
    jmp .Lrve_ret
3:  mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; mov esi, 1; mov edx, 0x11; mov ecx, 10; mov r8d, 10; mov r9d, 10; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
4:  mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; mov esi, 1; mov edx, 0x10; mov ecx, 10; mov r8d, 10; mov r9d, 10; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret

.Lrve_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lrve_and
    cmp ebx, TOK_OR;  je .Lrve_or
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    je .Lrve_null_cmp
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; je .Lrve_str_concat
    mov edi, HELPER_STR_EQ; call rv_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lrve_ret
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    jmp .Lrve_ret
.Lrve_str_concat:
    mov edi, HELPER_STR_CONCAT; call rv_emit_call_helper
    jmp .Lrve_ret
1:  mov rdi, r12; call rv_set_loc
    mov edi, ebx; mov esi, r13d; call rv_emit_binop
    jmp .Lrve_ret

.Lrve_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_null_cmp:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  call rv_emit_expr                           # a0 = &opt
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i # ld a0, 0(a0)
    cmp ebx, TOK_EQ
    jne .Lrve_ret
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu 1
    jmp .Lrve_ret

.Lrve_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r13d, r14d; je .Lrve_ret
    cmp r14d, TY_F64; je .Lrve_to_f64
    cmp r14d, TY_F32; je .Lrve_to_f32
    cmp r13d, TY_F64; je .Lrve_from_f64
    cmp r13d, TY_F32; je .Lrve_from_f32
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret
.Lrve_to_f64:
    cmp r13d, TY_F32; jne 1f
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x21; mov ecx, 10; mov r8d, 10; xor r9d, r9d; call rv_r # fcvt.d.s
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
1:  mov r9d, 2; cmp r13d, TY_U64; jne 2f; mov r9d, 3
2:  mov edi, 0x53; xor esi, esi; mov edx, 0x69; mov ecx, 10; mov r8d, RV_A0; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
.Lrve_to_f32:
    cmp r13d, TY_F64; jne 1f
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x20; mov ecx, 10; mov r8d, 10; mov r9d, 1; call rv_r # fcvt.s.d
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
1:  mov r9d, 2; cmp r13d, TY_U64; jne 2f; mov r9d, 3
2:  mov edi, 0x53; xor esi, esi; mov edx, 0x68; mov ecx, 10; mov r8d, RV_A0; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
.Lrve_from_f64:
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov r9d, 2; cmp r14d, TY_U64; jne 1f; mov r9d, 3
1:  mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_A0; mov r8d, 10; call rv_r
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret
.Lrve_from_f32:
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov r9d, 2; cmp r14d, TY_U64; jne 1f; mov r9d, 3
1:  mov edi, 0x53; mov esi, 1; mov edx, 0x60; mov ecx, RV_A0; mov r8d, 10; call rv_r
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret

.Lrve_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lrve_idx_str
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call rv_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jz 1f
    RV64_ADDI RV_A0, RV_T2, 0
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    jmp .Lrve_ret
.Lrve_idx_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    call rv_push_a0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    call rv_push_a0
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A0; xor r8d, r8d; call rv_i # a2 = len
    mov edi, RV_T2; call rv_pop                 # t2 = s
    mov edi, RV_A1; call rv_pop                 # a1 = idx
    mov rdi, r12; call rv_set_loc
    mov edi, 7; mov esi, RV_A1; mov edx, RV_A2; mov ecx, TRAP_INDEX; call rv_emit_b_trap
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_A1; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

.Lrve_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lrve_len_vec
    cmp ecx, TY_ARRAY_BASE; jb 2f
    mov edi, RV_A0; mov esi, eax; shr esi, 16; call rv_li
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    jmp .Lrve_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; mov esi, RV_A0; call rv_load_var
    jmp .Lrve_ret

.Lrve_len_vec:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_emit_vec_addr
    RV64_LD RV_A0, RV_A0, 8
    jmp .Lrve_ret

.Lrve_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_VEC_PUSH; je .Lrvm_vec_push
    cmp ebx, BUILTIN_VEC_CLEAR; je .Lrvm_sb_clear
    cmp ebx, BUILTIN_SET_ADD; je .Lrvm_set_add
    cmp ebx, BUILTIN_STR_SPLIT; je .Lrvm_split
    cmp ebx, BUILTIN_SB_APPEND; je .Lrvm_sb_append
    cmp ebx, BUILTIN_SB_APPEND_INT; je .Lrvm_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lrvm_sb_append
    cmp ebx, BUILTIN_SB_CLEAR; je .Lrvm_sb_clear
    cmp ebx, BUILTIN_SB_TO_STR; je .Lrvm_sb_to_str
    cmp ebx, BUILTIN_VEC_LEN; je .Lrvm_vec_len
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lrvm_vec_len
    cmp ebx, BUILTIN_STR_SLICE; je .Lrvm_slice
    cmp ebx, BUILTIN_STR_TRIM; je .Lrvm_trim
    mov r14d, HELPER_STR_STARTS
    cmp ebx, BUILTIN_STR_STARTS; je .Lrvm_affix
    mov r14d, HELPER_STR_ENDS
    cmp ebx, BUILTIN_STR_ENDS; je .Lrvm_affix
    cmp ebx, BUILTIN_STR_LEN;      je .Lrvm_str_len
    cmp ebx, BUILTIN_TO_STRING;    je .Lrvm_to_str
    jmp .Lrve_unsupported
.Lrvm_affix:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov edi, r14d; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvm_split:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A2; call rv_lea_var
    mov edi, HELPER_STR_SPLIT; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvm_set_add:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    mov edi, RV_A2; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call rv_li
    call rv_emit_growth_owner
    mov edi, HELPER_MAP_SET; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvm_vec_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    mov r13d, eax
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    test r13d, r13d; jnz 1f
    # Use the scalar's low bytes as the source for the generic copy.
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_SD RV_A1, RV_SP, 0
    RV64_ADDI RV_A1, RV_SP, 0
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_elem_stride
    test eax, eax; jz .Lrve_unsupported
    cmp eax, 8; ja .Lrve_unsupported
    mov edi, RV_A2; mov esi, eax; call rv_li
    call rv_emit_growth_owner
    mov edi, HELPER_VEC_PUSH; call rv_emit_call_helper
    RV64_ADDI RV_SP, RV_SP, 16
    jmp .Lrve_ret
1:  mov edi, RV_A2; mov esi, r13d; call rv_li
    call rv_emit_growth_owner
    mov edi, HELPER_VEC_PUSH; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvm_sb_append:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    cmp ebx, BUILTIN_SB_APPEND_INT; jne 1f
    RV64_ADDI RV_A1, RV_ZERO, 0
    mov edi, HELPER_I64_TO_STR; call rv_emit_call_helper
1:  RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    xor esi, esi; cmp ebx, BUILTIN_SB_APPEND_BYTE; sete sil
    mov edi, RV_A2; call rv_li                  # 1 for a single byte, 0 for text
    call rv_emit_growth_owner
    mov edi, HELPER_SB_APPEND; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvm_sb_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    RV64_SD RV_ZERO, RV_A0, 8
    jmp .Lrve_ret
.Lrvm_vec_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    RV64_LD RV_A0, RV_A0, 8
    cmp ebx, BUILTIN_VEC_IS_EMPTY; jne .Lrve_ret
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    jmp .Lrve_ret
.Lrvm_sb_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_SB_TO_STR; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvm_trim:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_STR_TRIM; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvm_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr; call rv_push_a0
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    RV64_ADDI RV_A2, RV_A0, 0
    mov edi, RV_A1; call rv_pop
    mov edi, RV_A0; call rv_pop
    mov edi, HELPER_STR_SLICE; call rv_emit_call_helper
    mov rdi, r12; call rv_set_loc
    xor edi, edi; mov esi, RV_A0; xor edx, edx; mov ecx, TRAP_INDEX; call rv_emit_b_trap
    jmp .Lrve_ret

.Lrvm_str_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    jmp .Lrve_ret
.Lrvm_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je .Lrve_ret
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8; jb .Lrve_unsupported
    cmp eax, TY_U64; ja .Lrve_unsupported
2:  xor esi, esi; cmp eax, TY_U64; sete sil
    mov edi, RV_A1; call rv_li
    mov edi, HELPER_I64_TO_STR; call rv_emit_call_helper
    jmp .Lrve_ret
1:  lea rdi, [rip + .Lrv_s_true];  mov esi, 4; call rv_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lrv_s_false]; mov esi, 5; call rv_add_rodata; mov r15d, eax
    mov edi, RV_T0; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, RV_T1; mov esi, PATCH_RODATA; mov edx, r15d; call rv_emit_adr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short # beq a0, x0, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x0080006F; call rv_emit32         # jal x0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T1; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

