# compiler/backend/riscv/rv32_modules/stmt.inc — Statements & binary ops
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
    mov edi, r14d; call r32_copy_size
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
    mov edi, r14d; and edi, ~VMETA_BYREF; call r32_copy_size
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
    RV32_ADDI R32_A1, R32_A0, 0
    mov edi, ebx; mov esi, R32_A2
    test r14d, VMETA_BYREF; jnz 2f
    call r32_lea_var
    jmp 3f
2:  call r32_load_var                           # assign through the caller's pointer
3:  mov edi, r13d; call r32_emit_copy_bytes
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
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_store_field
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
    mov rdx, qword ptr [rip + r32_brk_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + r32_brk_depths]; mov r8, qword ptr [rip + r32_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + r32_brk_cnt]
    jmp .Lr32s_ret

.Lr32s_continue:
    call r32_emit_j_ph
    mov rcx, qword ptr [rip + r32_cnt_cnt]
    cmp rcx, R32_MAX_JUMPS; jae .Lr32s_too_many_jumps
    mov rdx, qword ptr [rip + r32_cnt_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + r32_cnt_depths]; mov r8, qword ptr [rip + r32_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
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
    mov edi, dword ptr [rax + FN_OFF_RET_TYPE]; call r32_copy_size; mov r13d, eax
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
    mov rdx, qword ptr [rip + r32_brk_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; mov rdx, qword ptr [rip + r32_brk_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call r32_patch_j; pop rcx
    mov rdx, qword ptr [rip + r32_brk_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

r32_patch_continues:
    push rbx; push r12
    mov rbx, rdi; mov r12, qword ptr [rip + r32_loop_depth]; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + r32_cnt_cnt]; jae 3f
    mov rdx, qword ptr [rip + r32_cnt_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; mov rdx, qword ptr [rip + r32_cnt_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call r32_patch_j; pop rcx
    mov rdx, qword ptr [rip + r32_cnt_depths]; mov dword ptr [rdx + rcx * 4], -1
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
    cmp ebx, TOK_STAR_SAT;   jne .Lr32b_ret
    cmp r12d, TY_U32; je .Lr32b_mulu32
    cmp r12d, TY_U64; je .Lr32b_mulu32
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
    cmp ebx, TOK_STAR_SAT; jne 2f
    mov edi, 0; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, 8; call r32_emit_b_short # beq t0, zero, +8
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, -1; call r32_i # li a0, -1
    jmp .Lr32b_ret
2:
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

