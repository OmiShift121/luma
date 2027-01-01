# compiler/backend/riscv/modules/builtins.inc — Calls, fs/os/net builtins
# --- Calls & Builtins ---
.Lrve_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;       je .Lrvc_print
    cmp ebx, BUILTIN_PRINTLN;     je .Lrvc_println
    cmp ebx, BUILTIN_PANIC;       je .Lrvc_panic
    cmp ebx, BUILTIN_ASSERT;      je .Lrvc_assert
    cmp ebx, BUILTIN_STR_EQ;      je .Lrvc_str_eq
    cmp ebx, BUILTIN_MEM_READ;    je .Lrvc_mread64
    cmp ebx, BUILTIN_MEM_WRITE;   je .Lrvc_mwrite64
    cmp ebx, BUILTIN_MEM_READ8;   je .Lrvc_mread8
    cmp ebx, BUILTIN_MEM_READ16;  je .Lrvc_mread16
    cmp ebx, BUILTIN_MEM_READ32;  je .Lrvc_mread32
    cmp ebx, BUILTIN_MEM_WRITE8;  je .Lrvc_mwrite8
    cmp ebx, BUILTIN_MEM_WRITE16; je .Lrvc_mwrite16
    cmp ebx, BUILTIN_MEM_WRITE32; je .Lrvc_mwrite32
    cmp ebx, BUILTIN_INT_PARSE;      je .Lrvc_int_parse
    cmp ebx, BUILTIN_VEC_NEW;        je .Lrvc_vec_new
    cmp ebx, BUILTIN_SB_NEW;         je .Lrvc_sb_new
    cmp ebx, BUILTIN_OS_SLEEP_MS;    je .Lrvc_sleep_ms
    cmp ebx, BUILTIN_OS_PID;         je .Lrvc_os_pid
    cmp ebx, BUILTIN_FS_WRITE_FILE;  je .Lrvc_fs_write_file
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lrvc_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lrvc_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lrvc_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lrvc_fs_exists
    cmp ebx, BUILTIN_FS_IS_DIR;      je .Lrvc_fs_is_dir
    cmp ebx, BUILTIN_FS_IS_FILE;     je .Lrvc_fs_is_file
    cmp ebx, BUILTIN_FS_FILE_SIZE;   je .Lrvc_fs_file_size
    cmp ebx, BUILTIN_FS_RMDIR;       je .Lrvc_fs_rmdir
    cmp ebx, BUILTIN_FS_RENAME;      je .Lrvc_fs_rename
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lrvc_fs_remove
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lrvc_fs_mkdir
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lrvc_os_chdir
    cmp ebx, BUILTIN_OS_EXIT;     je .Lrvc_os_exit
    cmp ebx, BUILTIN_OS_ARGC;     je .Lrvc_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;  je .Lrvc_os_arg_str
    cmp ebx, BUILTIN_OS_NOW_MS;   je .Lrvc_os_now_ms
    cmp ebx, BUILTIN_OS_EXEC;     je .Lrvc_os_exec
    cmp ebx, BUILTIN_ADDR_OF;     je .Lrvc_addr_of
    cmp ebx, BUILTIN_FN_PTR;      je .Lrvc_fn_ptr
    cmp ebx, BUILTIN_ASM;         je .Lrvc_asm
    cmp ebx, BUILTIN_MATH_SQRT;   je .Lrvc_math
    cmp ebx, BUILTIN_MATH_ABS;    je .Lrvc_math
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lrve_unsupported

    # User function call
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lrve_unsupported
    xor r15d, r15d
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 1f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A0; call rv_lea_var
    call rv_push_a0
    pop rax
    mov r15d, 1
1:  mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lrvc_arg_loop:
    cmp r13, -1; je .Lrvc_pop_args
    xor ecx, ecx
    cmp r14, -1; je 2f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
2:  cmp ecx, TY_SLICE_BASE; jb .Lrvc_arg_sc
    cmp ecx, TY_ARRAY_BASE; jae .Lrvc_arg_sc
    mov rdi, r13; call .Lrvc_push_slice
    add r15d, 2; jmp .Lrvc_arg_next
.Lrvc_arg_sc:
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    inc r15d
.Lrvc_arg_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lrvc_arg_loop
.Lrvc_pop_args:
    cmp r15d, 8
    ja .Lrvc_stack_args
    mov r13d, r15d
4:  test r13d, r13d; jz .Lrvc_call
    dec r13d
    lea edi, [r13d + RV_A0]; call rv_pop
    jmp 4b
.Lrvc_stack_args:
    # The evaluator pushed one 16-byte slot per word, left to right.
    # Point t0 just above slot zero and fill a0..a7 in source order.
    mov esi, r15d
    shl esi, 4
    mov edi, RV_T0
    call rv_li
    RV64_ADD RV_T0, RV_SP, RV_T0
    xor r13d, r13d
1:  mov r8d, r13d
    inc r8d
    shl r8d, 4
    neg r8d
    lea edx, [r13d + RV_A0]
    mov edi, 0x03; mov esi, 3; mov ecx, RV_T0; call rv_i
    inc r13d
    cmp r13d, 8
    jb 1b
    # Pack the remaining words into 8-byte slots at the call boundary.
    # Reserve a separate aligned area so no unread argument is overwritten.
    lea r13d, [r15d * 8 - 64 + 15]
    and r13d, -16
    mov esi, r13d; mov edi, RV_T1; call rv_li
    RV64_SUB RV_SP, RV_SP, RV_T1
    RV64_ADDI RV_T1, RV_SP, 0
    RV64_ADDI RV_T0, RV_T0, -144
    lea esi, [r15d - 8]; mov edi, RV_T2; call rv_li
    RV64_LD RV_T3, RV_T0, 0
    RV64_SD RV_T3, RV_T1, 0
    RV64_ADDI RV_T0, RV_T0, -16
    RV64_ADDI RV_T1, RV_T1, 8
    RV64_ADDI RV_T2, RV_T2, -1
    RV64_B 1, RV_T2, RV_ZERO, -20
.Lrvc_call:
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x00000F97; call rv_emit32         # auipc t6, 0
    mov edi, 0x000F80E7; call rv_emit32         # jalr ra, t6, 0
    mov edi, r14d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    cmp r15d, 8
    jbe .Lrve_ret
    mov esi, r15d
    shl esi, 4
    add esi, r13d
    mov edi, RV_T0; call rv_li
    RV64_ADD RV_SP, RV_SP, RV_T0
    jmp .Lrve_ret

.Lrvc_print:
    xor r14d, r14d; jmp 1f
.Lrvc_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je .Lrvp_s
    cmp eax, TY_BOOL; je .Lrvp_b
    cmp eax, TY_U64;  je .Lrvp_u
    cmp eax, TY_F64;  je .Lrvp_f64
    cmp eax, TY_F32;  je .Lrvp_f32
    mov edi, HELPER_PRINT_I64; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_f32:
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x21; mov ecx, 10; mov r8d, 10; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
.Lrvp_f64:
    mov edi, HELPER_PRINT_F64; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_b:
    mov edi, HELPER_PRINT_BOOL; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_u:
    mov edi, HELPER_PRINT_U64; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_s:
    mov edi, HELPER_PRINT_STR; call rv_emit_call_helper
.Lrvp_nl:
    test r14d, r14d; jz .Lrve_ret
    mov edi, HELPER_PRINT_NL; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvc_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_PANIC; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvc_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    jmp 2f
1:  lea rdi, [rip + .Lrv_s_assert]; mov esi, 16; call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
2:  mov edi, HELPER_PANIC; call rv_emit_call_helper
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrvc_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov edi, HELPER_STR_EQ; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvc_mread64:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mread8:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mread16:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mread32:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 6; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mwrite64:
    mov r14d, 3; jmp 1f
.Lrvc_mwrite8:
    xor r14d, r14d; jmp 1f
.Lrvc_mwrite16:
    mov r14d, 1; jmp 1f
.Lrvc_mwrite32:
    mov r14d, 2
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, RV_T2; call rv_pop
    mov edi, 0x23; mov esi, r14d; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_s
    jmp .Lrve_ret

.Lrvc_math:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    xor r13d, r13d
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    sete r13b                              # D format sets the low funct7 bit
    lea edx, [r13 + 0x78]                  # fmv.w.x / fmv.d.x fa0, a0
    mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    lea edx, [r13 + 0x2C]                  # fsqrt.s / fsqrt.d fa0, fa0, rne
    xor esi, esi
    xor r9d, r9d
    cmp ebx, BUILTIN_MATH_SQRT; je 1f
    lea edx, [r13 + 0x10]                  # fsgnjx.s / fsgnjx.d fa0, fa0, fa0
    mov esi, 2
    mov r9d, 10
1:  mov edi, 0x53; mov ecx, 10; mov r8d, 10; call rv_r
    lea edx, [r13 + 0x70]                  # fmv.x.w / fmv.x.d a0, fa0
    mov edi, 0x53; xor esi, esi; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret

.Lrvc_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32
    jmp .Lrve_ret

.Lrvc_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_OS_EXEC; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_exists:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_FS_EXISTS; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_is_dir:
    mov r14d, 4; jmp .Lrvc_fs_stat               # S_IFDIR >> 12
.Lrvc_fs_is_file:
    mov r14d, 8; jmp .Lrvc_fs_stat               # S_IFREG >> 12
.Lrvc_fs_file_size:
    xor r14d, r14d
.Lrvc_fs_stat:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    test r14d, r14d; jnz 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_T0; call rv_lea_var
1:  mov edi, RV_T1; mov esi, r14d; call rv_li
    mov edi, HELPER_FS_STAT_OP; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov edi, RV_A4; xor esi, esi; call rv_li
    mov r14d, 276; mov r15d, -100; jmp .Lrvc_fs_path # renameat2, AT_FDCWD
.Lrvc_fs_remove:
    mov r14d, 35; xor r15d, r15d; jmp .Lrvc_fs_one # unlinkat
.Lrvc_fs_rmdir:
    mov r14d, 35; mov r15d, 512; jmp .Lrvc_fs_one  # unlinkat, AT_REMOVEDIR
.Lrvc_fs_mkdir:
    mov r14d, 34; mov r15d, 0755; jmp .Lrvc_fs_one # mkdirat
.Lrvc_os_chdir:
    mov r14d, 49; xor r15d, r15d
.Lrvc_fs_one:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
.Lrvc_fs_path:
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_T0; call rv_lea_var
    mov edi, RV_A2; movsxd rsi, r15d; call rv_li
    mov edi, RV_A7; mov esi, r14d; call rv_li
    mov edi, HELPER_FS_PATH_OP; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_os_argc:
    mov edi, HELPER_OS_ARGC; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_OS_ARG; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_int_parse:
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_I64; je 1f
    cmp r13d, TY_I8; jb .Lrve_unsupported
    cmp r13d, TY_U64; ja .Lrve_unsupported
1:  cmp dword ptr [r12 + NODE_OFF_D], -1; je .Lrve_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    lea rcx, [rip + g_ty_min]; mov rsi, qword ptr [rcx + r13 * 8]; mov edi, RV_A1; call rv_li
    lea rcx, [rip + g_ty_max]; mov rsi, qword ptr [rcx + r13 * 8]; mov edi, RV_A2; call rv_li
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A3; call rv_lea_var
    mov edi, HELPER_STR_PARSE_INT; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_vec_new:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp al, TY_SET; je 1f
    cmp al, TY_VEC_BASE; jbe .Lrve_unsupported
    cmp al, TY_VEC_BASE + TY_F64; ja .Lrve_unsupported
    cmp al, TY_VEC_AGG; jne .Lrvc_sb_new
    shr eax, 16
    cmp eax, TY_OPT_BASE; jb .Lrve_unsupported
    cmp eax, TY_FN_BASE; jae .Lrve_unsupported
    jmp .Lrvc_sb_new
1:  # Set keys use integer or string equality.
    shr eax, 16
    cmp eax, TY_BOOL; je .Lrvc_sb_new
    cmp eax, TY_STR; je .Lrvc_sb_new
    cmp eax, TY_I64; je .Lrvc_sb_new
    cmp eax, TY_I8; jb .Lrve_unsupported
    cmp eax, TY_U64; ja .Lrve_unsupported
.Lrvc_sb_new:
    cmp dword ptr [r12 + NODE_OFF_D], -1; je .Lrve_unsupported
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A0; call rv_lea_var
    RV64_SD RV_ZERO, RV_A0, 0
    RV64_SD RV_ZERO, RV_A0, 8
    RV64_SD RV_ZERO, RV_A0, 16
    jmp .Lrve_ret

.Lrvc_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_OS_MISC; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_os_pid:
    mov edi, RV_A7; mov esi, 172; call rv_li    # getpid
    mov edi, 0x00000073; call rv_emit32; jmp .Lrve_ret

.Lrvc_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_T0; call rv_lea_var
    mov edi, HELPER_FS_WRITE_FILE; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lrvc_push_slice
    mov edi, RV_A2; call rv_pop
    mov edi, RV_A1; call rv_pop
    mov edi, RV_A0; call rv_pop
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, HELPER_FS_RAW_IO; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lrvc_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lrvc_push_slice
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 8; call rv_emit_b_short # bge a0, 0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, RV_A2; call rv_pop
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A2; mov ecx, 8; call rv_emit_b_short # bgeu a0, a2, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A1; call rv_pop
    mov edi, RV_A0; call rv_pop
    mov edi, RV_A3; mov esi, r15d; call rv_li
    mov edi, HELPER_FS_RAW_IO; call rv_emit_call_helper; jmp .Lrve_ret

# Pass a pointer and an element count. Only a slice parameter has a second
# variable slot for its length. A Vec keeps both fields in its descriptor.
.Lrvc_push_slice:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT; jne 3f
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call rv_var_type
    cmp al, TY_ARRAY_BASE; jae 1f
    cmp al, TY_SLICE_BASE; jb 2f
    mov edi, ebx; mov esi, RV_A0; call rv_load_var; call rv_push_a0
    lea edi, [ebx + 1]; mov esi, RV_A0; call rv_load_var; call rv_push_a0
    pop r12; pop rbx; ret
1:  cmp al, TY_ARRAY_BASE + 16; jae 3f
    shr eax, 16; push rax
    mov edi, ebx; mov esi, RV_A0; call rv_lea_var; call rv_push_a0
    pop rsi; mov edi, RV_A0; call rv_li; call rv_push_a0
    pop r12; pop rbx; ret
2:  cmp al, TY_VEC_BASE; jbe 3f
    cmp al, TY_MAP; jae 3f
    mov edi, ebx; call rv_emit_vec_addr
    RV64_LD RV_T0, RV_A0, 8
    RV64_LD RV_A0, RV_A0, 0
    call rv_push_a0
    RV64_ADDI RV_A0, RV_T0, 0
    call rv_push_a0
    pop r12; pop rbx; ret
3:  mov rdi, r12; call backend_unsupported_expr
    pop r12; pop rbx; ret

.Lrvc_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX; je .Lrvc_ao_index
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_FIELD; je .Lrvc_ao_field
    # A borrowed aggregate or slice already holds the caller's pointer.
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    call rv_var_type
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, RV_A0
    test eax, VMETA_BYREF; jnz 2f
    cmp al, TY_SLICE_BASE; jb 1f
    cmp al, TY_ARRAY_BASE; jb 2f
1:  call rv_lea_var
    jmp .Lrve_ret
2:  call rv_load_var
    jmp .Lrve_ret
.Lrvc_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call rv_emit_expr
    mov edi, RV_T0; mov esi, dword ptr [r13 + NODE_OFF_EXTRA]; call rv_li
    RV64_ADD RV_A0, RV_A0, RV_T0
    jmp .Lrve_ret
.Lrvc_ao_index:
    # Evaluate the index once. Like x86-64, addrOf forms a raw pointer
    # without loading the element, so a one-past address is valid.
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call rv_emit_expr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, dword ptr [r13 + NODE_OFF_AUX]
    cmp esi, TY_STR; je 1f
    xor edx, edx
    call rv_emit_elem_addr
    RV64_ADDI RV_A0, RV_T2, 0
    jmp .Lrve_ret
1:  mov esi, RV_T2; call rv_load_var
    RV64_ADD RV_A0, RV_T2, RV_A0
    jmp .Lrve_ret
.Lrvc_fn_ptr:
    mov edi, RV_A0; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; call rv_emit_adr
    jmp .Lrve_ret

.Lrvc_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]
    mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Lrva_loop:
    cmp rbx, r15; jae .Lrve_ret
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lrva_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Lrva_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]
    mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    lea r13, [rip + .Lasm_rv_tab]
8:  mov rdx, qword ptr [r13]
    test rdx, rdx; jz 9f
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr
    test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov edi, dword ptr [r13 + 8]; call rv_emit32
    jmp .Lrva_loop
9:  add rsp, 16
    mov edi, STDERR_FD; lea rsi, [rip + .Lrv_asm_err]; call write_cstr
    inc qword ptr [rip + g_err_count]

    jmp .Lrve_ret
.Lrve_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lrve_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# Binary calls pass path, buffer, byte count and mode in a0..a3. Text
# writes pass path, text and a Result address in a0, a1 and t0. Both
# entry points share the transfer loop and always close an opened fd.
rv_emit_fs_io:
    bt rbx, HELPER_FS_RAW_IO; jc 1f
    bt rbx, HELPER_FS_WRITE_FILE; jnc .Lrvio_done
    jmp .Lrvio_text
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    bt rbx, HELPER_FS_WRITE_FILE; jnc .Lrvio_open
    mov edi, RV_T0; xor esi, esi; call rv_li
    call rv_emit_j_ph; push rax
.Lrvio_text:
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    mov edi, RV_A3; mov esi, 0644; call rv_li
    mov edi, RV_A2; xor esi, esi; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A1; mov r9d, RV_A2; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_i
    xor edi, edi; mov esi, RV_T2; xor edx, edx; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 1; call rv_i
    xor edi, edi; xor esi, esi; xor edx, edx; mov ecx, -16; call rv_emit_b_short
    bt rbx, HELPER_FS_RAW_IO; jnc .Lrvio_open
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j

.Lrvio_open:
    # Keep the buffer, length, operation, fd and count in t1..t5 across ecalls.
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_A2; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A2; xor esi, esi; call rv_li
    mov edi, RV_T3; mov esi, 63; call rv_li      # read
    xor edi, edi; mov esi, RV_A3; xor edx, edx; mov ecx, 12; call rv_emit_b_short
    mov edi, RV_T3; mov esi, 64; call rv_li      # write
    mov edi, RV_A2; mov esi, 0x241; call rv_li   # O_WRONLY | O_CREAT | O_TRUNC
    mov edi, RV_A7; mov esi, 56; call rv_li      # openat
    mov edi, RV_T6; mov rsi, -4; call rv_li      # -EINTR
    mov edi, RV_A0; mov rsi, -100; call rv_li    # AT_FDCWD
    mov edi, 0x00000073; call rv_emit32
    xor edi, edi; mov esi, RV_A0; mov edx, RV_T6; mov ecx, -8; call rv_emit_b_short
    mov edi, 4; mov esi, RV_A0; xor edx, edx; call rv_emit_b_long; push rax # open error
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_T5; xor esi, esi; call rv_li

    # Advance by the actual transfer size and retry interrupted calls.
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 7; mov esi, RV_T5; mov edx, RV_T2; call rv_emit_b_long; mov r15, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T4; xor r8d, r8d; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A1; mov r8d, RV_T1; mov r9d, RV_T5; call rv_r
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_T2; mov r9d, RV_T5; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; mov ecx, RV_T3; xor r8d, r8d; call rv_i
    mov edi, 0x00000073; call rv_emit32
    xor edi, edi; mov esi, RV_A0; mov edx, RV_T6; mov ecx, -20; call rv_emit_b_short
    mov edi, 5; xor esi, esi; mov edx, RV_A0; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T5; mov r8d, RV_T5; mov r9d, RV_A0; call rv_r
    call rv_emit_j_ph; mov edi, eax; mov esi, r14d; call rv_patch_j

    # A zero read ends at EOF. A zero write with bytes left is an I/O error.
    mov edi, 1; mov esi, RV_A0; xor edx, edx; mov ecx, 16; call rv_emit_b_short
    mov edi, RV_T6; mov esi, 63; call rv_li
    xor edi, edi; mov esi, RV_T3; mov edx, RV_T6; mov ecx, 12; call rv_emit_b_short
    mov edi, RV_A0; mov rsi, -5; call rv_li      # -EIO
    mov edi, 0x13; xor esi, esi; mov edx, RV_T5; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T4; xor r8d, r8d; call rv_i
    mov edi, RV_A7; mov esi, 57; call rv_li      # close
    mov edi, 0x00000073; call rv_emit32
    # Preserve a transfer error, otherwise report a close error.
    mov edi, 5; mov esi, RV_A0; xor edx, edx; mov ecx, 8; call rv_emit_b_short
    mov edi, 5; mov esi, RV_T5; xor edx, edx; mov ecx, 8; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T5; xor r8d, r8d; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    bt rbx, HELPER_FS_RAW_IO; jnc rv_emit_fs_result
    bt rbx, HELPER_FS_WRITE_FILE; jnc 1f
    mov edi, 1; mov esi, RV_T0; xor edx, edx; mov ecx, 16; call rv_emit_b_short
1:  mov edi, 5; mov esi, RV_A0; xor edx, edx; mov ecx, 8; call rv_emit_b_short
    mov edi, RV_A0; mov rsi, -1; call rv_li
    mov edi, 0x00008067; call rv_emit32
    bt rbx, HELPER_FS_WRITE_FILE; jc rv_emit_fs_result
.Lrvio_done:
    ret

# RV32 and RV64 share the Linux statx layout and syscall numbers. edi is
# the load/store funct3 for an XLEN word, r12 points to the helper offsets.
.global riscv_emit_fs_helpers
riscv_emit_fs_helpers:
    push r13; mov r13d, edi
    push r14; push r15
    call rv_emit_fs_io
    pop r15; pop r14
    bt rbx, HELPER_FS_EXISTS; jnc .Lrvh_fsstat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -100; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 48; call rv_i # faccessat
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu a0, a0, 1
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fsstat:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP; jz .Lrvh_fspath
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], rax
    # a0 = path, t1 = file type or zero for fileSize, t0 = Result address.
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -256; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; mov rsi, -100; call rv_li    # AT_FDCWD
    mov edi, RV_A2; xor esi, esi; call rv_li     # follow symlinks
    mov edi, RV_A3; mov esi, 0x201; call rv_li   # STATX_TYPE | STATX_SIZE
    mov edi, 0x13; xor esi, esi; mov edx, RV_A4; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, RV_A7; mov esi, 291; call rv_li     # statx
    mov edi, 0x00000073; call rv_emit32
    xor edi, edi; mov esi, RV_T1; xor edx, edx; call rv_emit_b_long; push rax
    # Type predicates return false on failure, otherwise compare S_IFMT.
    mov edi, 4; mov esi, RV_A0; xor edx, edx; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 5; mov edx, RV_A0; mov ecx, RV_SP; mov r8d, 28; call rv_i # stx_mode
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 12; call rv_i
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_T1; call rv_r
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    xor edi, edi; xor esi, esi; xor edx, edx; mov ecx, 8; call rv_emit_b_short
    mov edi, RV_A0; xor esi, esi; call rv_li
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 256; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # fileSize preserves a negative syscall result until Result construction.
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    cmp r13d, 2; je .Lrvh_fssize_rv32
    mov edi, 4; mov esi, RV_A0; xor edx, edx; call rv_emit_b_long; push rax
    mov edi, 0x03; mov esi, r13d; mov edx, RV_A0; mov ecx, RV_SP; mov r8d, 40; call rv_i # stx_size
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 256; call rv_i
    call rv_emit_fs_result
    jmp .Lrvh_fspath
.Lrvh_fssize_rv32:
    # RV32 full 64-bit stx_size (lo at 40(sp), hi at 44(sp)) or positive errno.
    mov edi, 4; mov esi, RV_A0; xor edx, edx; call rv_emit_b_long; push rax # error
    mov edi, 0x03; mov esi, 2; mov edx, RV_A0; mov ecx, RV_SP; mov r8d, 40; call rv_i # lo
    mov edi, 0x03; mov esi, 2; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 44; call rv_i # hi
    mov edi, RV_T1; xor esi, esi; call rv_li     # tag = 0 (Ok)
    call rv_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; xor r8d, r8d; mov r9d, RV_A0; call rv_r # -errno
    mov edi, RV_T2; xor esi, esi; call rv_li     # hi = 0
    mov edi, RV_T1; mov esi, 1; call rv_li       # tag = 1 (Err)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 256; call rv_i
    mov edi, 0x23; mov esi, 2; mov edx, RV_T0; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x23; mov esi, 2; mov edx, RV_T0; mov ecx, RV_ZERO; mov r8d, 4; call rv_s
    mov edi, 0x23; mov esi, 2; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 8; call rv_s
    mov edi, 0x23; mov esi, 2; mov edx, RV_T0; mov ecx, RV_T2; mov r8d, 12; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fspath:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz 1f
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    # a0 = path, a2..a4 = optional arguments, a7 = syscall, t0 = Result.
    mov edi, RV_T1; mov esi, 49; call rv_li
    xor edi, edi; mov esi, RV_A7; mov edx, RV_T1; mov ecx, 12; call rv_emit_b_short # chdir(path)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; mov rsi, -100; call rv_li   # *at(AT_FDCWD, path, ...)
    mov edi, 0x00000073; call rv_emit32
    call rv_emit_fs_result
1:  pop r13; ret

# Convert negative syscall errors into err(positive errno), or return ok(a0).
rv_emit_fs_result:
    mov edi, 0x13; mov esi, 2; mov edx, RV_T1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # slti t1,a0,0
    mov edi, 5; mov esi, RV_A0; xor edx, edx; mov ecx, 8; call rv_emit_b_short
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; xor r8d, r8d; mov r9d, RV_A0; call rv_r
    mov edi, 0x23; mov esi, r13d; mov edx, RV_T0; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x23; mov esi, r13d; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 8; call rv_s
    cmp r13d, 2; jne 1f
    mov edi, 0x23; mov esi, 2; mov edx, RV_T0; mov ecx, RV_ZERO; mov r8d, 4; call rv_s
    mov edi, 0x23; mov esi, 2; mov edx, RV_T0; mov ecx, RV_ZERO; mov r8d, 12; call rv_s
1:  mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; jmp rv_emit32

# Both Linux targets use the same RV32I byte loads, branches and XLEN
# pointer arithmetic. The runtime emitters pass rbx=helper mask and
# r12=g_helper_offs. Generated calls take a0=text, a1=prefix or suffix.
.global riscv_emit_str_affixes
riscv_emit_str_affixes:
    push r13
    bt rbx, HELPER_STR_ENDS; jnc .Lrv_affix_compare
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax

    # Walk t0 ahead of a0 by the suffix length, failing on a shorter text.
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T2; mov edx, RV_ZERO; mov ecx, 32; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_T2; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j

    # Advance both cursors until t0 reaches NUL. Now a0 points at the tail.
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T2; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j

.Lrv_affix_compare:
    # startsWith enters here. An empty pattern succeeds before reading text.
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_STARTS * 8], r13
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, 16; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_T1; mov r8d, 1; call rv_i # seqz a0, t1
    mov edi, 0x00008067; call rv_emit32
    pop r13
    ret

