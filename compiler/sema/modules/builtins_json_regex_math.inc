# compiler/sema/modules/builtins_json_regex_math.inc — Builtins: json, regex & math
# --- Builtin "json" & "regex" type-checking handlers ---
.Lsbj_bool_1str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL; jmp .Lse_ret
.Lsbj_bool_2str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL; jmp .Lse_ret
.Lsbj_i64_1str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_i64_2str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_i64_3str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_str_1str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lsbj_str_3str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lsbj_optstr_2str:
    mov r15d, TY_OPT_BASE + TY_STR; jmp .Lsbj_opt_2str_do
.Lsbj_opti64_2str:
    mov r15d, TY_OPT_BASE + TY_I64; jmp .Lsbj_opt_2str_do
.Lsbj_optf64_2str:
    mov r15d, TY_OPT_BASE + TY_F64; jmp .Lsbj_opt_2str_do
.Lsbj_optbool_2str:
    mov r15d, TY_OPT_BASE + TY_BOOL
.Lsbj_opt_2str_do:
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret
.Lsbj_optstr_str_i64:
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret
.Lsbj_vecstr_2str:
    call .Lsbf_check_alloc
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

# math.sqrt and math.abs preserve the argument precision.
.Lsbm_unary:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64 # recover from bad arguments
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lsbm_unary_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbm_binary:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    cmp r13d, 2; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_TYPE], eax
    jne .Lsbn_tyerr
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lsbm_const:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_F64
    jmp .Lse_ret

