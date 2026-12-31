# compiler/sema/modules/builtins_stdlib_ext.inc — Builtins: crypto, encoding, time, rand, path & os/net extensions
.Lsbx_str_0:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret

.Lsbx_u64_0_hosted:
    call .Lsbf_check_hosted
.Lsbx_u64_0:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_U64; jmp .Lse_ret

.Lsbx_i64_0:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64; jmp .Lse_ret

.Lsbx_void_1i64:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID; jmp .Lse_ret

.Lsbx_i64_2:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64; jmp .Lse_ret

.Lsbx_str_2str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret

.Lsbx_optstr_1str:
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

# crypto.sha256Bytes(buf: readonly u8[], len: i64): str
.Lsbx_str_u8buf_i64:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr_str
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret

# crypto.randomBytes(buf: u8[], len: i64): i64
.Lsbx_i64_mu8buf_i64:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
