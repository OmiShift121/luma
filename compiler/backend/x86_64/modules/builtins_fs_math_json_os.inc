# compiler/backend/x86_64/modules/builtins_fs_math_json_os.inc — Builtins: fs ext, math, json, regex & os
.Lcc_fs_mkdir:
    mov r14d, 0; jmp .Lcc_fs_path_1arg
.Lcc_fs_rmdir:
    mov r14d, 1; jmp .Lcc_fs_path_1arg
.Lcc_os_chdir:
    mov r14d, 3
.Lcc_fs_path_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp                                        # rdx = &out_res
    mov edi, 0xB9; call emit_u8; mov edi, r14d; call emit_u32                             # mov ecx, op
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                                           # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, to
    mov edi, 0x5F; call emit_u8                                                           # pop rdi (from)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp                                        # rdx = &out_res
    mov edi, 0xB9; call emit_u8; mov edi, 2; call emit_u32                                # mov ecx, 2
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_is_dir:
    mov r14d, 0; jmp .Lcc_fs_stat_bool
.Lcc_fs_is_file:
    mov r14d, 1
.Lcc_fs_stat_bool:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, 0xBA; call emit_u8; mov edi, r14d; call emit_u32                             # mov edx, op
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_file_size:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_res
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32                                # mov edx, 2
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_list_dir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_vec
    mov edi, HELPER_FS_LIST_DIR; mov esi, HBIT2_FS_LIST_DIR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_abs:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0xF0BA0F48; call emit_u32
    mov edi, 63; call emit_u8              # btr rax, 63
    jmp .Lce_ret
1:  mov edi, 0x25; call emit_u8
    mov edi, 0x7FFFFFFF; call emit_u32     # and eax, 0x7fffffff
    jmp .Lce_ret
.Lcc_sqrt:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x6E0F4866; call emit_u32
    mov edi, 0xC0; call emit_u8             # movq xmm0, rax
    mov edi, 0xC0510FF2                     # sqrtsd xmm0, xmm0
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    inc edi                                 # sqrtss xmm0, xmm0
1:  call emit_u32
    mov edi, 0x7E0F4866; call emit_u32
    mov edi, 0xC0; call emit_u8             # movq rax, xmm0
    jmp .Lce_ret

emit_u16:
    push rbx; mov ebx, edi; call emit_u8; mov edi, ebx; shr edi, 8; pop rbx; jmp emit_u8

emit_u24:
    push rbx; mov ebx, edi; call emit_u16; mov edi, ebx; shr edi, 16; pop rbx; jmp emit_u8

.Lcc_math_pi:
    mov edi, 0xB848; call emit_u16          # movabs rax, PI
    movabs rdi, 0x400921FB54442D18; call emit_u64
    jmp .Lce_ret
.Lcc_math_e:
    mov edi, 0xB848; call emit_u16          # movabs rax, E
    movabs rdi, 0x4005BF0A8B145769; call emit_u64
    jmp .Lce_ret
.Lcc_math_isnan:
.Lcc_math_isinf:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call cg_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0xF0BA0F48; call emit_u32; mov edi, 63; call emit_u8 # btr rax, 63
    mov edi, 0xB948; call emit_u16; movabs rdi, 0x7FF0000000000000; call emit_u64
    mov edi, 0x3948; call emit_u16; mov edi, 0xC8; call emit_u8 # cmp rax, rcx (48 39 C8)
    jmp 2f
1:  mov edi, 0x25; call emit_u8; mov edi, 0x7FFFFFFF; call emit_u32
    mov edi, 0x3D; call emit_u8; mov edi, 0x7F800000; call emit_u32
2:  mov edi, 0x970F                     # seta al
    cmp ebx, BUILTIN_MATH_IS_NAN; je 3f
    mov edi, 0x940F                     # sete al
3:  call emit_u16; mov edi, 0xC0; call emit_u8
    mov edi, 0xB60F; call emit_u16; mov edi, 0xC0; call emit_u8 # movzx eax, al (0F B6 C0)
    jmp .Lce_ret
.Lcc_math_minmax:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call cg_emit_expr
    mov edi, 0x50; call emit_u8         # push a
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # rax = b
    mov edi, 0x59; call emit_u8         # pop rcx (a)
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC1; call emit_u8 # movq xmm0, rcx (a)
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC8; call emit_u8 # movq xmm1, rax (b)
    mov edi, 0xC15D0FF2                 # minsd xmm0, xmm1
    cmp ebx, BUILTIN_MATH_MIN; je 1f
    mov edi, 0xC15F0FF2                 # maxsd xmm0, xmm1
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 2f
    inc edi                             # minss / maxss
2:  call emit_u32
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8 # movq rax, xmm0
    jmp .Lce_ret
.Lcc_math_u:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8 # movq xmm0, rax
    mov edi, 0xC05A0FF3; call emit_u32  # cvtss2sd xmm0, xmm0
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8 # movq rax, xmm0
1:  mov edi, 0x8948; call emit_u16; mov edi, 0xC6; call emit_u8 # mov rsi, rax (48 89 C6)
    xor edx, edx
    call .Lcc_math_op_id
    push rax
    mov edi, 0xBF; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call emit_call_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lce_ret
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8 # movq xmm0, rax
    mov edi, 0xC05A0FF2; call emit_u32  # cvtsd2ss xmm0, xmm0
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8 # movq rax, xmm0
    jmp .Lce_ret
.Lcc_math_b:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
    mov edi, 0xC05A0FF3; call emit_u32
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
1:  mov edi, 0x50; call emit_u8         # push a (f64 bits)
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 2f
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
    mov edi, 0xC05A0FF3; call emit_u32
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
2:  mov edi, 0x8948; call emit_u16; mov edi, 0xC2; call emit_u8 # mov rdx, rax (b)
    mov edi, 0x5E; call emit_u8         # pop rsi (a)
    call .Lcc_math_op_id
    push rax
    mov edi, 0xBF; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call emit_call_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lce_ret
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
    mov edi, 0xC05A0FF2; call emit_u32
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lcc_math_op_id:
    xor eax, eax
    cmp ebx, BUILTIN_MATH_FLOOR; je 9f
    mov eax, 1; cmp ebx, BUILTIN_MATH_CEIL;  je 9f
    mov eax, 2; cmp ebx, BUILTIN_MATH_ROUND; je 9f
    mov eax, 3; cmp ebx, BUILTIN_MATH_TRUNC; je 9f
    mov eax, 4; cmp ebx, BUILTIN_MATH_FMOD;  je 9f
    mov eax, 5; cmp ebx, BUILTIN_MATH_SIN;   je 9f
    mov eax, 6; cmp ebx, BUILTIN_MATH_COS;   je 9f
    mov eax, 7; cmp ebx, BUILTIN_MATH_TAN;   je 9f
    mov eax, 8; cmp ebx, BUILTIN_MATH_EXP;   je 9f
    mov eax, 9; cmp ebx, BUILTIN_MATH_LN;    je 9f
    mov eax, 10; cmp ebx, BUILTIN_MATH_LOG2; je 9f
    mov eax, 11; cmp ebx, BUILTIN_MATH_LOG10;je 9f
    mov eax, 12; cmp ebx, BUILTIN_MATH_POW;  je 9f
    mov eax, 13; cmp ebx, BUILTIN_MATH_ATAN; je 9f
    mov eax, 14; cmp ebx, BUILTIN_MATH_ATAN2;je 9f
    mov eax, 15; cmp ebx, BUILTIN_MATH_ASIN; je 9f
    mov eax, 16
9:  ret

.Lcc_json_op:
    # HELPER_JSON_OP(rdi=op 0..12, rsi=s, rdx=arg1, rcx=arg2, r8=out_opt) -> rax (wrapper sets r9=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_JSON_VALIDATE
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr         # s
    cmp r15d, 1
    jne .Lcc_jo_a2
    mov edi, 0xC68948; call emit_u24        # mov rsi, rax
    mov edi, 0xD231; call emit_u16          # xor edx, edx
    mov edi, 0xC931; call emit_u16          # xor ecx, ecx
    jmp .Lcc_jo_opt
.Lcc_jo_a2:
    mov edi, 0x50; call emit_u8             # push s
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr         # arg1
    cmp r15d, 2
    jne .Lcc_jo_a3
    mov edi, 0xC28948; call emit_u24        # mov rdx, rax
    mov edi, 0xC931; call emit_u16          # xor ecx, ecx
    mov edi, 0x5E; call emit_u8             # pop rsi (s)
    jmp .Lcc_jo_opt
.Lcc_jo_a3:
    mov edi, 0x50; call emit_u8             # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # arg2
    mov edi, 0xC18948; call emit_u24        # mov rcx, rax
    mov edi, 0x5A; call emit_u8             # pop rdx (arg1)
    mov edi, 0x5E; call emit_u8             # pop rsi (s)
.Lcc_jo_opt:
    mov eax, 1; mov ecx, r14d; shl eax, cl
    test eax, 0x02FC
    jz .Lcc_jo_noopt
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 8; call cg_emit_lea_rbp # lea r8, [rbp + temp_opt]
    jmp .Lcc_jo_call
.Lcc_jo_noopt:
    mov edi, 0xC03145; call emit_u24        # xor r8d, r8d
.Lcc_jo_call:
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    mov edi, HELPER_JSON_OP; mov esi, HBIT2_JSON_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_regex_op:
    # HELPER_REGEX_OP(rdi=op 0..7, rsi=pat, rdx=text, rcx=arg3) -> rax (wrapper sets r8=alloc, r9=vpush)
    mov r14d, ebx
    sub r14d, BUILTIN_REGEX_TEST
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr         # pat
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr         # text
    cmp r15d, 3
    jne .Lcc_ro_2
    mov edi, 0x50; call emit_u8             # push text
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # repl
    mov edi, 0xC18948; call emit_u24        # mov rcx, rax (repl)
    mov edi, 0x5A; call emit_u8             # pop rdx (text)
    mov edi, 0x5E; call emit_u8             # pop rsi (pat)
    jmp .Lcc_ro_call
.Lcc_ro_2:
    mov edi, 0xC28948; call emit_u24        # mov rdx, rax (text)
    mov edi, 0x5E; call emit_u8             # pop rsi (pat)
    mov eax, 1; mov ecx, r14d; shl eax, cl
    test eax, 0x96
    jz .Lcc_ro_noout
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 1; call cg_emit_lea_rbp # lea rcx, [rbp + temp_slot]
    jmp .Lcc_ro_call
.Lcc_ro_noout:
    mov edi, 0xC931; call emit_u16          # xor ecx, ecx
.Lcc_ro_call:
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    mov edi, HELPER_REGEX_OP; mov esi, HBIT2_REGEX_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_pid:
    mov edi, 0x31; call emit_u8; mov edi, 0xF6; call emit_u8                              # xor esi, esi (op=0)
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_fork:
    lea rdi, [rip + .Llinux_fork]
    mov esi, .Llinux_fork_end - .Llinux_fork
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
    lea rdi, [rip + .Lfbsd_fork]
    mov esi, .Lfbsd_fork_end - .Lfbsd_fork
    jmp 1f
2:  lea rdi, [rip + .Lmac_fork]
    mov esi, .Lmac_fork_end - .Lmac_fork
1:  call emit_bytes
    jmp .Lce_ret

.Lcc_os_str_mark:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lcc_push_u8buf
    mov edi, 0x59; call emit_u8             # pop rcx (len)
    mov edi, 0x5F; call emit_u8             # pop rdi (ptr)
    mov edi, 0x31; call emit_u8; mov edi, 0xF6; call emit_u8 # xor esi, esi
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_str_rewind:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lcc_push_u8buf
    mov edi, 0x59; call emit_u8             # pop rcx (len)
    mov edi, 0x5F; call emit_u8             # pop rdi (ptr)
    mov edi, 0xBE; call emit_u8; mov edi, 1; call emit_u32   # mov esi, 1
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call emit_call_helper2
    mov edi, dword ptr [rip + cg_str_cache_off]
    test edi, edi
    jz 1f
    call cg_clear_length_cache
1:  jmp .Lce_ret

.Lcc_os_str_alloc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_STR_ALLOC
    mov esi, HBIT_STR_ALLOC
    call emit_call_helper
    jmp .Lce_ret

.Lcc_os_ptr_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    jmp .Lce_ret

.Lcc_os_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, ms
    mov edi, 0xBE; call emit_u8; mov edi, 1; call emit_u32                                # mov esi, 1
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_cwd:
    mov edi, 0xBE; call emit_u8; mov edi, 2; call emit_u32                                # mov esi, 2
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, cmd
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8                              # xor edx, edx (op=0)
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_exec_out:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, cmd
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_res
    mov edi, 0xBA; call emit_u8; mov edi, 1; call emit_u32                                # mov edx, 1
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call emit_call_helper2
    jmp .Lce_ret

# addrOf(lvalue): ptr (x86_64)
.Lcc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_FIELD; je .Lcc_ao_field
    cmp eax, NODE_INDEX; je .Lcc_ao_index
    # NODE_IDENT: if byref param or slice -> load ptr; else lea rax, [rbp + slot]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    push rdi
    call cg_var_type
    pop rdi
    test eax, VMETA_BYREF
    jnz .Lcc_ao_load
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcc_ao_lea
    cmp ecx, TY_ARRAY_BASE; jb .Lcc_ao_load
.Lcc_ao_lea:
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp .Lce_ret
.Lcc_ao_load:
    call cg_load_var_rax
    jmp .Lce_ret
.Lcc_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov eax, dword ptr [r13 + NODE_OFF_EXTRA]
    test eax, eax; jz .Lce_ret
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x05; call emit_u8
    pop rdi; call emit_u32
    jmp .Lce_ret
.Lcc_ao_index:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr                       # rax = index
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR; je 1f
    cmp cl, TY_VEC_AGG; jne .Lcc_aoi_sc
    mov edi, ecx; call ty_vec_elem
    mov edi, eax; call ty_elem_stride
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    pop rdi; call emit_u32                  # imul rax, rax, elem_sz
    jmp 1f
.Lcc_aoi_sc:
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    cmp ecx, 2; je .Lcc_aoi_s1
    cmp ecx, 4; je .Lcc_aoi_s2
    cmp ecx, 8; jne 1f
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 3; call emit_u8
    jmp 1f
.Lcc_aoi_s2:
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 2; call emit_u8
    jmp 1f
.Lcc_aoi_s1:
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 1; call emit_u8
1:  mov edi, 0x50; call emit_u8             # push scaled index
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    movzx ecx, byte ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_VEC_BASE + 1; jb .Lcc_aoi_ld
    cmp ecx, TY_SLICE_BASE; jb .Lcc_aoi_vec
    cmp ecx, TY_ARRAY_BASE; jb .Lcc_aoi_ld
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lcc_aoi_ld
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
.Lcc_aoi_vec:
    call cg_emit_vec_ptr_rsi
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x06; call emit_u8 # mov rax, [rsi]
    jmp 2f
.Lcc_aoi_ld:
    call cg_load_var_rax
2:  mov edi, 0x59; call emit_u8             # pop rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC8; call emit_u8 # add rax, rcx
    jmp .Lce_ret

# fnPtr(func): ptr -> lea rax, [rip + PATCH_CALL_FN(fn_idx)]
.Lcc_fn_ptr:
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    xor ecx, ecx
    call patch_add
    jmp .Lce_ret

