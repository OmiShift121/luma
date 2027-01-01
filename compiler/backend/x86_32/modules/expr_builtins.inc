# compiler/backend/x86_32/modules/expr_builtins.inc — Binary ops, expressions & builtins
# --- Binary Operations (eax = lhs, ecx = rhs -> eax = result) ---
x32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp ebx, TOK_PLUS;       je .Lx32b_add
    cmp ebx, TOK_MINUS;      je .Lx32b_sub
    cmp ebx, TOK_STAR;       je .Lx32b_mul
    cmp ebx, TOK_SLASH;      je .Lx32b_div
    cmp ebx, TOK_PERCENT;    je .Lx32b_rem
    cmp ebx, TOK_AMP;        je .Lx32b_and
    cmp ebx, TOK_PIPE;       je .Lx32b_or
    cmp ebx, TOK_CARET;      je .Lx32b_xor
    cmp ebx, TOK_SHL;        je .Lx32b_shl
    cmp ebx, TOK_SHR;        je .Lx32b_shr
    cmp ebx, TOK_EQ;         je .Lx32b_eq
    cmp ebx, TOK_NEQ;        je .Lx32b_neq
    cmp ebx, TOK_LT;         je .Lx32b_lt
    cmp ebx, TOK_LE;         je .Lx32b_le
    cmp ebx, TOK_GT;         je .Lx32b_gt
    cmp ebx, TOK_GE;         je .Lx32b_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lx32b_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lx32b_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lx32b_mulw
    cmp ebx, TOK_STAR_SAT;   jne .Lx32b_ret
    cmp r12d, TY_U32; je 1f
    cmp r12d, TY_U64; jne .Lx32b_ret
1:  mov edi, 0xE1F7; call x32_u16                   # mul ecx
    mov edi, 0xC919; call x32_u16                   # sbb ecx, ecx (all ones if high word != 0)
    mov edi, 0xC809; call x32_u16                   # or eax, ecx
    jmp .Lx32b_ret

.Lx32b_addw:
    mov edi, 0x01; call x32_u8; mov edi, 0xC8; call x32_u8
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret
.Lx32b_subw:
    mov edi, 0x29; call x32_u8; mov edi, 0xC8; call x32_u8
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret
.Lx32b_mulw:
    mov edi, 0x0F; call x32_u8; mov edi, 0xAF; call x32_u8; mov edi, 0xC1; call x32_u8
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret

.Lx32b_add:
    mov edi, 0x01; call x32_u8; mov edi, 0xC8; call x32_u8 # add eax, ecx
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret # jo
2:  mov edi, 0x82; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret # jc
1:  mov edi, r12d; call x32_emit_norm_check; jmp .Lx32b_ret

.Lx32b_sub:
    mov edi, 0x29; call x32_u8; mov edi, 0xC8; call x32_u8 # sub eax, ecx
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
2:  mov edi, 0x82; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
1:  mov edi, r12d; call x32_emit_norm_check; jmp .Lx32b_ret

.Lx32b_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0x0F; call x32_u8; mov edi, 0xAF; call x32_u8; mov edi, 0xC1; call x32_u8
    mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
2:  mov edi, 0xF7; call x32_u8; mov edi, 0xE1; call x32_u8 # mul ecx
    mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
1:  mov edi, 0x0F; call x32_u8; mov edi, 0xAF; call x32_u8; mov edi, 0xC1; call x32_u8
    mov edi, r12d; call x32_emit_norm_check; jmp .Lx32b_ret

.Lx32b_div:
    mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8 # test ecx, ecx
    mov edi, 0x84; mov esi, TRAP_DIV0; call x32_emit_jcc_trap
    mov edi, r12d; call x32_is_unsigned; test eax, eax; jnz 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov esi, 0x80000000
    cmp r12d, TY_I8;  jne 10f; mov esi, -128; jmp 11f
10: cmp r12d, TY_I16; jne 11f; mov esi, -32768
11: push rsi
    mov edi, 0x3D; call x32_u8; pop rdi; call x32_u32 # cmp eax, MIN
    mov edi, 0x75; call x32_u8; mov edi, 9; call x32_u8 # jne +9 (3 + 6)
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; mov edi, 0xFF; call x32_u8 # cmp ecx, -1
    mov edi, 0x84; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap
1:  mov edi, 0x99; call x32_u8                      # cdq
    mov edi, 0xF7; call x32_u8; mov edi, 0xF9; call x32_u8 # idiv ecx
    jmp .Lx32b_ret
2:  mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8 # xor edx, edx
    mov edi, 0xF7; call x32_u8; mov edi, 0xF1; call x32_u8 # div ecx
    jmp .Lx32b_ret

.Lx32b_rem:
    mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8
    mov edi, 0x84; mov esi, TRAP_DIV0; call x32_emit_jcc_trap
    mov edi, r12d; call x32_is_unsigned; test eax, eax; jnz 1f
    # Guard INT_MIN % -1 -> 0 (avoid #DE)
    mov edi, 0x3D; call x32_u8; mov edi, 0x80000000; call x32_u32
    mov edi, 0x75; call x32_u8; mov edi, 9; call x32_u8
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; mov edi, 0xFF; call x32_u8
    mov edi, 0x75; call x32_u8; mov edi, 4; call x32_u8
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov edi, 0xEB; call x32_u8; mov edi, 5; call x32_u8
    mov edi, 0x99; call x32_u8
    mov edi, 0xF7; call x32_u8; mov edi, 0xF9; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xD0; call x32_u8 # mov eax, edx
    jmp .Lx32b_ret
1:  mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8
    mov edi, 0xF7; call x32_u8; mov edi, 0xF1; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xD0; call x32_u8
    jmp .Lx32b_ret

.Lx32b_and:
    mov edi, 0x21; call x32_u8; mov edi, 0xC8; call x32_u8; jmp .Lx32b_ret
.Lx32b_or:
    mov edi, 0x09; call x32_u8; mov edi, 0xC8; call x32_u8; jmp .Lx32b_ret
.Lx32b_xor:
    mov edi, 0x31; call x32_u8; mov edi, 0xC8; call x32_u8; jmp .Lx32b_ret

.Lx32b_shl:
    lea rax, [rip + .Lx32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    push rsi
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; pop rdi; call x32_u8 # cmp ecx, width
    mov edi, 0x83; mov esi, TRAP_SHIFT; call x32_emit_jcc_trap
    mov edi, 0xD3; call x32_u8; mov edi, 0xE0; call x32_u8 # shl eax, cl
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret

.Lx32b_shr:
    lea rax, [rip + .Lx32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    push rsi
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; pop rdi; call x32_u8
    mov edi, 0x83; mov esi, TRAP_SHIFT; call x32_emit_jcc_trap
    mov edi, r12d; call x32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0xD3; call x32_u8; mov edi, 0xF8; call x32_u8; jmp .Lx32b_ret # sar
1:  mov edi, 0xD3; call x32_u8; mov edi, 0xE8; call x32_u8; jmp .Lx32b_ret # shr

.Lx32b_eq:  mov ebx, 0x94; jmp .Lx32b_cmp
.Lx32b_neq: mov ebx, 0x95; jmp .Lx32b_cmp
.Lx32b_lt:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9C; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x92; jmp .Lx32b_cmp
.Lx32b_le:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9E; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x96; jmp .Lx32b_cmp
.Lx32b_gt:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9F; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x97; jmp .Lx32b_cmp
.Lx32b_ge:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9D; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x93
.Lx32b_cmp:
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x0F; call x32_u8; mov edi, ebx;  call x32_u8; mov edi, 0xC0; call x32_u8 # setcc al
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8 # movzx eax, al
.Lx32b_ret:
    pop r12; pop rbx; ret

# Bind the payload at [eax+esi] to a local, ignoring wildcards.
x32_bind_payload:
    cmp edi, -1; je 2f
    push rbx; mov ebx, edi
    push rsi; call x32_var_type
    mov edi, eax; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, 0x808B; call x32_u16; pop rdi; call x32_u32
    mov edi, ebx; call x32_store_var
    pop rbx; ret
1:  mov esi, eax; mov edi, 1; call x32_emit_mov_imm
    mov edi, 0xB08D; call x32_u16; pop rdi; call x32_u32  # lea esi, [eax+off]
    mov edi, ebx; call x32_lea_var
    mov edi, 0xC789; call x32_u16
    mov edi, 0xA4F3; call x32_u16
    pop rbx
2:  ret

# --- Expressions (result in eax) ---
x32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lx32e_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .Lx32e_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .Lx32e_unsupported
    cmp eax, NODE_INT;        je .Lx32e_int
    cmp eax, NODE_BOOL;       je .Lx32e_int
    cmp eax, NODE_STR;        je .Lx32e_str
    cmp eax, NODE_IDENT;      je .Lx32e_ident
    cmp eax, NODE_STRUCT_LIT; je .Lx32e_struct_lit
    cmp eax, NODE_FIELD;      je .Lx32e_field
    cmp eax, NODE_ENUM_VAL;   je .Lx32e_enum_val
    cmp eax, NODE_UNARY;      je .Lx32e_unary
    cmp eax, NODE_BINARY;     je .Lx32e_binary
    cmp eax, NODE_CAST;       je .Lx32e_cast
    cmp eax, NODE_INDEX;      je .Lx32e_index
    cmp eax, NODE_LEN;        je .Lx32e_len
    cmp eax, NODE_METHOD;     je .Lx32e_method
    cmp eax, NODE_CALL;       je .Lx32e_call
    cmp eax, NODE_TRY_OP;     je .Lx32e_try_op
    cmp eax, NODE_RES_OK;     je .Lx32e_result
    cmp eax, NODE_RES_ERR;    jne .Lx32e_unsupported
.Lx32e_result:
    xor r15d, r15d; cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r15b
    jmp .Lx32e_tagged
.Lx32e_enum_val:
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz .Lx32e_tagged
    xor edi, edi; mov esi, r15d; call x32_emit_mov_imm; jmp .Lx32e_ret
.Lx32e_tagged:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r14d, dword ptr [r12 + NODE_OFF_SYM]
    mov ebx, 8
.Lx32e_payload:
    cmp r13, -1; je .Lx32e_tag
    mov rdi, r13; call x32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, r14d; call x32_lea_var_edx
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; cmp edi, TY_SB; je .Lx32e_unsupported
    call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, 0x8289; call x32_u16; mov edi, ebx; call x32_u32
    jmp 2f
1:  cmp dword ptr [r12 + NODE_OFF_KIND], NODE_ENUM_VAL; je .Lx32e_unsupported
    mov esi, eax; mov edi, 1; call x32_emit_mov_imm
    mov edi, 0xC689; call x32_u16                    # mov esi, eax
    mov edi, 0x7A8D; call x32_u16; mov edi, 8; call x32_u8
    mov edi, 0xA4F3; call x32_u16                    # rep movsb
2:  add ebx, 8
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; jmp .Lx32e_payload
.Lx32e_tag:
    mov edi, r14d; call x32_lea_var
    mov edi, 0x00C7; call x32_u16                    # mov dword [eax], tag
    mov edi, r15d; call x32_u32
    jmp .Lx32e_ret

.Lx32e_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x3883; call x32_u16; xor edi, edi; call x32_u8  # cmp dword [eax], 0
    mov edi, 0x84; call x32_emit_jcc_ph; mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_SYM], 0; je 1f
    call x32_emit_jmp_ph; mov rdi, rax
    mov rsi, qword ptr [rip + x32_catch]; call x32_patch_rel32
    jmp 2f
1:  # On propagation the enclosing function's success type can be different.
    mov edi, 0xC689; call x32_u16                    # mov esi, eax
    xor edi, edi; call x32_load_var                  # eax = sret pointer
    mov edi, 0xC789; call x32_u16
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    test eax, eax; jnz 3f
    mov eax, 4
3:  lea esi, [rax + 8]; mov edi, 1; call x32_emit_mov_imm
    mov edi, 0xA4F3; call x32_u16
    call x32_emit_epilogue
2:  mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 4f
    mov edi, 0x408B; call x32_u16; mov edi, 8; call x32_u8
    jmp .Lx32e_ret
4:  mov edi, 0x408D; call x32_u16; mov edi, 8; call x32_u8
    jmp .Lx32e_ret

.Lx32e_int:
    mov rdi, r12
    call backend_check_word
    test eax, eax; jz .Lx32e_unsupported
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_A]; call x32_emit_mov_imm; jmp .Lx32e_ret

.Lx32e_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call x32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call x32_emit_mov_abs; jmp .Lx32e_ret

.Lx32e_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_lea_var; jmp .Lx32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var; jmp .Lx32e_ret


.Lx32e_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 2f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call x32_emit_expr
    mov edi, r13d; call x32_lea_var_edx
    mov ecx, dword ptr [r15 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 10f
    push rcx
    mov edi, 0x81; call x32_u8; mov edi, 0xC2; call x32_u8
    pop rdi; call x32_u32
10: mov edi, dword ptr [r15 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 11f; mov edi, TY_I32
11: call x32_store_edx
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; call x32_lea_var; jmp .Lx32e_ret

.Lx32e_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # mov edx, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 1f
    push rcx
    mov edi, 0x81; call x32_u8; mov edi, 0xC2; call x32_u8
    pop rdi; call x32_u32
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I32
2:  call x32_load_edx; jmp .Lx32e_ret

.Lx32e_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, 0xF7; call x32_u8; mov edi, 0xD8; call x32_u8 # neg eax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_emit_wrap; jmp .Lx32e_ret
1:  mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x94; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    jmp .Lx32e_ret
2:  mov edi, 0xF7; call x32_u8; mov edi, 0xD0; call x32_u8 # not eax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_emit_wrap; jmp .Lx32e_ret

.Lx32e_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lx32e_and
    cmp ebx, TOK_OR;  je .Lx32e_or
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8                      # push lhs
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, rhs
    mov edi, 0x58; call x32_u8                      # pop eax = lhs
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; jne 3f
    mov edi, 0xCA89; call x32_u16                    # mov edx, ecx
    mov edi, HELPER_STR_CONCAT; call x32_emit_call_helper
    jmp .Lx32e_ret
3:  cmp ebx, TOK_EQ; je 2f
    cmp ebx, TOK_NEQ; jne .Lx32e_unsupported
2:
    mov edi, 0x89; call x32_u8; mov edi, 0xCA; call x32_u8 # mov edx, ecx
    mov edi, HELPER_STR_EQ; call x32_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lx32e_ret
    mov edi, 0x83; call x32_u8; mov edi, 0xF0; call x32_u8; mov edi, 1; call x32_u8 # xor eax, 1
    jmp .Lx32e_ret
1:  mov edi, ebx; mov esi, r13d; call x32_emit_binop; jmp .Lx32e_ret

.Lx32e_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x95; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32e_ret

.Lx32e_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x85; call x32_emit_jcc_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x95; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    call x32_emit_jmp_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, 1; call x32_emit_mov_imm
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32e_ret

.Lx32e_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; call x32_emit_wrap; jmp .Lx32e_ret

.Lx32e_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lx32e_idx_str
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call x32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_edx; jmp .Lx32e_ret

.Lx32e_idx_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8                      # push idx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, 0x50; call x32_u8                      # push ptr
    mov edi, HELPER_STR_LEN; call x32_emit_call_helper # eax = len
    mov edi, 0x5A; call x32_u8                      # pop edx = ptr
    mov edi, 0x59; call x32_u8                      # pop ecx = idx
    mov edi, 0x39; call x32_u8; mov edi, 0xC1; call x32_u8 # cmp ecx, eax
    mov edi, 0x83; mov esi, TRAP_INDEX; call x32_emit_jcc_trap
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x04; call x32_u8; mov edi, 0x0A; call x32_u8 # movzx eax, [edx+ecx]
    jmp .Lx32e_ret

.Lx32e_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_SB; jne 3f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_var_type
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    test eax, VMETA_BYREF; jnz 4f
    call x32_lea_var; jmp 5f
4:  call x32_load_var
5:  mov edi, 0x408B; call x32_u16; mov edi, 8; call x32_u8
    jmp .Lx32e_ret
3:
    cmp eax, TY_STR; je 1f
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    xor edi, edi; mov esi, eax; shr esi, 16; call x32_emit_mov_imm; jmp .Lx32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, HELPER_STR_LEN; call x32_emit_call_helper; jmp .Lx32e_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; call x32_load_var; jmp .Lx32e_ret

.Lx32e_affix:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0xC289; call x32_u16                   # mov edx, eax
    mov edi, 0x58; call x32_u8                      # pop eax
    mov edi, r14d; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32e_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [r13 + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0xC289; call x32_u16                    # mov edx, eax
    mov edi, 0x5859; call x32_u16                    # pop ecx; pop eax
    mov edi, HELPER_STR_SLICE; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32e_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    cmp edi, TY_STR; je .Lx32e_ret
    cmp edi, TY_BOOL; je 1f
    call x32_is_unsigned
    mov esi, eax; mov edi, 1; call x32_emit_mov_imm
    mov edi, HELPER_I64_TO_STR; call x32_emit_call_helper
    jmp .Lx32e_ret
1:  lea rdi, [rip + .Lx32_s_true]; mov esi, 4; call x32_add_rodata; mov r13d, eax
    lea rdi, [rip + .Lx32_s_false]; mov esi, 5; call x32_add_rodata; mov r14d, eax
    mov edi, 0xC085; call x32_u16
    mov edi, 0x0774; call x32_u16
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs
    mov edi, 0x05EB; call x32_u16
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    jmp .Lx32e_ret

.Lx32e_sb_append:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    cmp ebx, BUILTIN_SB_APPEND_INT; jne 1f
    mov edi, 0xC931; call x32_u16
    mov edi, HELPER_I64_TO_STR; call x32_emit_call_helper
1:  mov edi, 0xC289; call x32_u16
    mov edi, 0x58; call x32_u8
    xor esi, esi; cmp ebx, BUILTIN_SB_APPEND_BYTE; sete sil
    mov edi, 1; call x32_emit_mov_imm
    mov edi, HELPER_SB_APPEND; call x32_emit_call_helper
    jmp .Lx32e_ret
.Lx32e_sb_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x40C7; call x32_u16; mov edi, 8; call x32_u8; xor edi, edi; call x32_u32
    jmp .Lx32e_ret
.Lx32e_sb_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_SB; jne .Lx32e_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x408B; call x32_u16; mov edi, 8; call x32_u8
    cmp ebx, BUILTIN_VEC_IS_EMPTY; jne .Lx32e_ret
    mov edi, 0xC085; call x32_u16
    mov edi, 0x940F; call x32_u16; mov edi, 0xC0; call x32_u8
    mov edi, 0xB60F; call x32_u16; mov edi, 0xC0; call x32_u8
    jmp .Lx32e_ret
.Lx32e_text_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, r14d; call x32_emit_call_helper
    jmp .Lx32e_ret
.Lx32e_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_STR_SLICE; je .Lx32e_slice
    cmp ebx, BUILTIN_TO_STRING; je .Lx32e_to_str
    cmp ebx, BUILTIN_SB_APPEND; je .Lx32e_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lx32e_sb_append
    cmp ebx, BUILTIN_SB_APPEND_INT; je .Lx32e_sb_append
    cmp ebx, BUILTIN_SB_CLEAR; je .Lx32e_sb_clear
    cmp ebx, BUILTIN_VEC_LEN; je .Lx32e_sb_len
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lx32e_sb_len
    mov r14d, HELPER_STR_TRIM
    cmp ebx, BUILTIN_STR_TRIM; je .Lx32e_text_unary
    mov r14d, HELPER_SB_TO_STR
    cmp ebx, BUILTIN_SB_TO_STR; je .Lx32e_text_unary
    mov r14d, HELPER_STR_STARTS
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_STARTS; je .Lx32e_affix
    mov r14d, HELPER_STR_ENDS
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_ENDS; je .Lx32e_affix
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .Lx32e_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_STR_LEN; call x32_emit_call_helper; jmp .Lx32e_ret

# --- Calls & Builtins ---
.Lx32e_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_SB_NEW; je .Lx32e_unsupported

    cmp ebx, BUILTIN_PRINT;          je .Lx32c_print
    cmp ebx, BUILTIN_PRINTLN;        je .Lx32c_println
    cmp ebx, BUILTIN_PANIC;          je .Lx32c_panic
    cmp ebx, BUILTIN_ASSERT;         je .Lx32c_assert
    cmp ebx, BUILTIN_MEM_READ;       je .Lx32c_mrd32
    cmp ebx, BUILTIN_MEM_READ8;      je .Lx32c_mrd8
    cmp ebx, BUILTIN_MEM_READ16;     je .Lx32c_mrd16
    cmp ebx, BUILTIN_MEM_READ32;     je .Lx32c_mrd32
    cmp ebx, BUILTIN_MEM_WRITE;      je .Lx32c_mwr32
    cmp ebx, BUILTIN_MEM_WRITE8;     je .Lx32c_mwr8
    cmp ebx, BUILTIN_MEM_WRITE16;    je .Lx32c_mwr16
    cmp ebx, BUILTIN_MEM_WRITE32;    je .Lx32c_mwr32
    cmp ebx, BUILTIN_INB;            je .Lx32c_inb
    cmp ebx, BUILTIN_OUTB;           je .Lx32c_outb
    cmp ebx, BUILTIN_ADDR_OF;        je .Lx32c_addr_of
    cmp ebx, BUILTIN_FN_PTR;         je .Lx32c_fn_ptr
    cmp ebx, BUILTIN_ASM;            je .Lx32c_asm
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lx32c_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_FILE;  je .Lx32c_write_file
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lx32c_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lx32c_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lx32c_fs_exists
    cmp ebx, BUILTIN_FS_IS_DIR;      je .Lx32c_fs_stat
    cmp ebx, BUILTIN_FS_IS_FILE;     je .Lx32c_fs_stat
    cmp ebx, BUILTIN_FS_FILE_SIZE;   je .Lx32c_fs_stat
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lx32c_fs_path
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lx32c_fs_path
    cmp ebx, BUILTIN_FS_RMDIR;       je .Lx32c_fs_path
    cmp ebx, BUILTIN_FS_RENAME;      je .Lx32c_fs_path
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lx32c_fs_path
    cmp ebx, BUILTIN_OS_SLEEP_MS;   je .Lx32c_sleep
    cmp ebx, BUILTIN_OS_PID;        je .Lx32c_os_pid
    cmp ebx, BUILTIN_OS_ARGC;        je .Lx32c_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;     je .Lx32c_os_arg_str
    cmp ebx, BUILTIN_OS_EXIT;        je .Lx32c_os_exit
    cmp ebx, BUILTIN_OS_EXEC;        je .Lx32c_os_exec
    cmp ebx, BUILTIN_STR_EQ;         je .Lx32c_str_eq

    # User function call (cdecl: push args right-to-left)
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lx32e_unsupported
    mov r14, rbx; shl r14, FN_SHIFT; add r14, qword ptr [rip + g_fns]
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lx32e_unsupported
    # Collect arg node indices into small stack array so we push right-to-left
    sub rsp, 256
    xor r15d, r15d
    mov r13, qword ptr [r12 + NODE_OFF_A]
1:  cmp r13, -1; je 2f
    cmp r15d, 32; jae 2f
    mov qword ptr [rsp + r15 * 8], r13
    inc r15d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  # Push args in reverse order (r15d-1 .. 0); slices/arrays push len then ptr
    xor ecx, ecx                                    # total 4-byte stack slots pushed
    mov r8d, r15d
3:  test r8d, r8d; jz 4f
    dec r8d
    push rcx; push r8
    mov r13, qword ptr [rsp + 16 + r8 * 8]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    movzx esi, dl
    cmp esi, TY_ARRAY_BASE; jb 31f
    cmp esi, TY_ARRAY_BASE + 16; jae 31f
    # Fixed array -> push len, push ptr (2 slots)
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    xor edi, edi; mov esi, edx; shr esi, 16; call x32_emit_mov_imm
    mov edi, 0x50; call x32_u8
    pop rdi; call x32_lea_var
    mov edi, 0x50; call x32_u8
    pop r8; pop rcx; add ecx, 2; jmp 3b
31: cmp esi, TY_SLICE_BASE; jb 32f
    cmp esi, TY_ARRAY_BASE; jae 32f
    # Slice -> push len, push ptr (2 slots)
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    lea edi, [r9d + 1]; call x32_load_var
    mov edi, 0x50; call x32_u8
    pop rdi; call x32_load_var
    mov edi, 0x50; call x32_u8
    pop r8; pop rcx; add ecx, 2; jmp 3b
32: mov rdi, r13; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    pop r8; pop rcx; inc ecx; jmp 3b
4:  # If sret, push &dst_slot as arg0
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_FN_SRET; jz 5f
    push rcx
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var
    mov edi, 0x50; call x32_u8
    pop rcx; inc ecx
5:  add rsp, 256
    push rcx
    mov edi, 0xE8; call x32_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call x32_u32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    pop rcx
    test ecx, ecx; jz .Lx32e_ret
    shl ecx, 2
    push rcx
    mov edi, 0x81; call x32_u8; mov edi, 0xC4; call x32_u8 # add esp, slots*4
    pop rdi; call x32_u32
    jmp .Lx32e_ret

.Lx32c_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # mov edx, eax
    mov edi, 0x58; call x32_u8                             # pop eax
    mov edi, HELPER_STR_EQ; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_print:
    xor r14d, r14d; jmp 1f
.Lx32c_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je 3f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    mov rdi, r13; call x32_emit_expr
    cmp r15d, TY_STR;  je 21f
    cmp r15d, TY_BOOL; je 22f
    mov edi, r15d; call x32_is_unsigned
    test eax, eax; jnz 23f
    mov edi, 0x99; call x32_u8                      # cdq: sign mask in edx
    jmp 24f
23: mov edi, 0xD231; call x32_u16                   # xor edx, edx
24: mov edi, HELPER_PRINT_I64; call x32_emit_call_helper; jmp 3f
21: mov edi, HELPER_PRINT_STR;  call x32_emit_call_helper; jmp 3f
22: mov edi, HELPER_PRINT_BOOL; call x32_emit_call_helper
3:  test r14d, r14d; jz .Lx32e_ret
    mov edi, HELPER_PRINT_NL; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call x32_emit_expr
    mov edi, HELPER_PRINT_STR; call x32_emit_call_helper
    mov edi, HELPER_PRINT_NL;  call x32_emit_call_helper
1:  xor edi, edi; xor esi, esi; call x32_emit_mov_imm
    mov edi, HELPER_TRAP; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; xor esi, esi; call x32_emit_jcc_trap
    jmp .Lx32e_ret

.Lx32c_mrd8:  mov r14d, TY_U8;  jmp .Lx32c_mrd
.Lx32c_mrd16: mov r14d, TY_U16; jmp .Lx32c_mrd
.Lx32c_mrd32: mov r14d, TY_U32
.Lx32c_mrd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8
    mov edi, r14d; call x32_load_edx; jmp .Lx32e_ret

.Lx32c_mwr8:  mov r14d, TY_U8;  jmp .Lx32c_mwr
.Lx32c_mwr16: mov r14d, TY_U16; jmp .Lx32c_mwr
.Lx32c_mwr32: mov r14d, TY_U32
.Lx32c_mwr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0x5A; call x32_u8
    mov edi, r14d; call x32_store_edx; jmp .Lx32e_ret

.Lx32c_inb:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # mov edx, eax
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov edi, 0xEC; call x32_u8                             # in al, dx
    jmp .Lx32e_ret

.Lx32c_outb:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0x5A; call x32_u8                             # pop edx = port
    mov edi, 0xEE; call x32_u8                             # out dx, al
    jmp .Lx32e_ret

.Lx32c_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; call x32_lea_var; jmp .Lx32e_ret

.Lx32c_fn_ptr:
    xor edi, edi; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call x32_emit_mov_abs; jmp .Lx32e_ret

.Lx32c_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]; mov r15, qword ptr [r13 + NODE_OFF_B]
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_nop]; call slice_eq_cstr
    test eax, eax; jz 1f
    mov edi, 0x90; call x32_u8; jmp .Lx32e_ret
1:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_pause]; call slice_eq_cstr
    test eax, eax; jz 2f
    mov edi, 0xF3; call x32_u8; mov edi, 0x90; call x32_u8; jmp .Lx32e_ret
2:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_mfence]; call slice_eq_cstr
    test eax, eax; jz 3f
    mov edi, 0x0F; call x32_u8; mov edi, 0xAE; call x32_u8; mov edi, 0xF0; call x32_u8; jmp .Lx32e_ret
3:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_hlt]; call slice_eq_cstr
    test eax, eax; jz 4f
    mov edi, 0xF4; call x32_u8; jmp .Lx32e_ret
4:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_cli]; call slice_eq_cstr
    test eax, eax; jz 5f
    mov edi, 0xFA; call x32_u8; jmp .Lx32e_ret
5:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_sti]; call slice_eq_cstr
    test eax, eax; jz .Lx32e_ret
    mov edi, 0xFB; call x32_u8; jmp .Lx32e_ret

.Lx32c_sleep:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_OS_MISC; call x32_emit_call_helper
    jmp .Lx32e_ret
.Lx32c_os_pid:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    xor edi, edi; mov esi, 20; call x32_emit_mov_imm
    mov edi, 0x80CD; call x32_u16
    jmp .Lx32e_ret
1:  mov edi, WIN_IAT_GET_CUR_PID; call x32_emit_call_iat
    jmp .Lx32e_ret

.Lx32c_os_argc:
    mov edi, HELPER_OS_ARGC; call x32_emit_call_helper; jmp .Lx32e_ret

.Lx32c_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_OS_ARG; call x32_emit_call_helper; jmp .Lx32e_ret

.Lx32c_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # mov ebx, eax
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    jmp .Lx32e_ret
1:  mov edi, 0x50; call x32_u8                             # push eax
    mov edi, WIN_IAT_EXIT_PROCESS; call x32_emit_call_iat
    jmp .Lx32e_ret

.Lx32c_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_OS_EXEC; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_exists:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_FS_EXISTS; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [r13 + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0xC189; call x32_u16                    # mov ecx, eax
    mov edi, 0x58; call x32_u8
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var_edx
    mov edi, 6; mov esi, -1; call x32_emit_mov_imm     # text mode
    mov edi, HELPER_FS_RAW_IO; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_stat:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    cmp ebx, BUILTIN_FS_FILE_SIZE; jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var_edx
1:  mov edi, 1; lea esi, [rbx - BUILTIN_FS_IS_DIR]; call x32_emit_mov_imm
    mov edi, HELPER_FS_STAT_OP; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_path:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr
    cmp ebx, BUILTIN_FS_RENAME; jne 1f
    mov edi, 0x50; call x32_u8                       # save source path
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [r13 + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0xC189; call x32_u16                    # mov ecx, eax
    mov edi, 0x58; call x32_u8
1:  cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32c_win_path
    mov edi, 0x53; call x32_u8
    mov edi, 0xC389; call x32_u16                    # mov ebx, eax
    mov esi, 10; cmp ebx, BUILTIN_FS_REMOVE; je 2f   # unlink
    mov esi, 40; cmp ebx, BUILTIN_FS_RMDIR; je 2f
    mov esi, 38; cmp ebx, BUILTIN_FS_RENAME; je 2f
    mov esi, 12; cmp ebx, BUILTIN_OS_CHDIR; je 2f
    mov edi, 1; mov esi, 0755; call x32_emit_mov_imm
    mov esi, 39                                      # mkdir
2:  xor edi, edi; call x32_emit_mov_imm
    mov edi, 0x80CD; call x32_u16                    # int 0x80
    mov edi, 0x5B; call x32_u8
    mov edi, 0xD8F7; call x32_u16                    # neg eax (positive errno)
    jmp .Lx32c_path_result
.Lx32c_win_path:
    mov r13d, WIN_IAT_DELETE_FILE_A; cmp ebx, BUILTIN_FS_REMOVE; je 2f
    mov r13d, WIN_IAT_REMOVE_DIR_A; cmp ebx, BUILTIN_FS_RMDIR; je 2f
    mov r13d, WIN_IAT_SET_CUR_DIR_A; cmp ebx, BUILTIN_OS_CHDIR; je 2f
    cmp ebx, BUILTIN_FS_RENAME; jne 1f
    mov edi, 0x51; call x32_u8                       # destination
    mov r13d, WIN_IAT_MOVE_FILE_A; jmp 2f
1:  mov edi, 0x006A; call x32_u16                    # NULL attributes
    mov r13d, WIN_IAT_CREATE_DIR_A
2:  mov edi, 0x50; call x32_u8
    mov edi, r13d; call x32_emit_call_iat
    mov edi, 0xC085; call x32_u16
    mov edi, 0x84; call x32_emit_jcc_ph; mov r13, rax
    mov edi, 0xC031; call x32_u16
    call x32_emit_jmp_ph; mov r14, rax
    mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, WIN_IAT_GET_LAST_ERROR; call x32_emit_call_iat
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
.Lx32c_path_result:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var_edx
    mov edi, 0x4289; call x32_u16; mov edi, 8; call x32_u8   # mov [edx+8], eax
    mov edi, 0xC085; call x32_u16
    mov edi, 0x950F; call x32_u16; mov edi, 0xC0; call x32_u8
    mov edi, 0xB60F; call x32_u16; mov edi, 0xC0; call x32_u8
    mov edi, 0x0289; call x32_u16                    # mov [edx], eax
    mov edi, 0xD089; call x32_u16
    jmp .Lx32e_ret

.Lx32c_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; call x32_load_var; mov edi, 0x50; call x32_u8
    lea edi, [ebx + 1]; call x32_load_var; mov edi, 0x50; call x32_u8
    pop r12; pop rbx; ret
1:  shr ecx, 16; mov r12d, ecx
    mov edi, ebx; call x32_lea_var; mov edi, 0x50; call x32_u8
    xor edi, edi; mov esi, r12d; call x32_emit_mov_imm; mov edi, 0x50; call x32_u8
    pop r12; pop rbx; ret

.Lx32c_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8 # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lx32c_push_u8buf # push ptr, cap
    mov edi, 0x59; call x32_u8                      # pop ecx = cap
    mov edi, 0x5A; call x32_u8                      # pop edx = ptr
    mov edi, 0x58; call x32_u8                      # pop eax = path
    mov edi, 0x31; call x32_u8; mov edi, 0xF6; call x32_u8 # xor esi, esi (mode=0 read)
    mov edi, HELPER_FS_RAW_IO; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lx32c_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8 # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lx32c_push_u8buf            # push ptr, cap
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr # eax = len
    # Clamp len to [0, cap]
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8 # test eax, eax
    mov edi, 0x79; call x32_u8; mov edi, 2; call x32_u8    # jns +2
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov edi, 0x59; call x32_u8                             # pop ecx = cap
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x73; call x32_u8; mov edi, 2; call x32_u8    # jae +2
    mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, eax
    mov edi, 0x5A; call x32_u8                             # pop edx = ptr
    mov edi, 0x58; call x32_u8                             # pop eax = path
    mov edi, 6; mov esi, r15d; call x32_emit_mov_imm       # mov esi, mode
    mov edi, HELPER_FS_RAW_IO; call x32_emit_call_helper
    jmp .Lx32e_ret
.Lx32e_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lx32e_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

