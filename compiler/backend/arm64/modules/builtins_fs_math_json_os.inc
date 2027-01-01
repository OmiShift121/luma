# compiler/backend/arm64/modules/builtins_fs_math_json_os.inc — Builtins: fs ext, math, json, regex & os
.Lac_fs_mkdir:
    mov r14d, 0; jmp .Lac_fs_path_1arg
.Lac_fs_rmdir:
    mov r14d, 1; jmp .Lac_fs_path_1arg
.Lac_os_chdir:
    mov r14d, 3
.Lac_fs_path_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var   # x2 = &out_res
    mov edi, 3; mov esi, r14d; call a64_mov_imm64                         # x3 = op
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32                                  # mov x1, x0 (to)
    xor edi, edi; call a64_pop                                            # pop x0 (from)
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var   # x2 = &out_res
    mov edi, 0xD2800043; call a64_emit32                                  # mov x3, #2
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_is_dir:
    mov r14d, 0; jmp .Lac_fs_stat_bool
.Lac_fs_is_file:
    mov r14d, 1
.Lac_fs_stat_bool:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 2; mov esi, r14d; call a64_mov_imm64                         # x2 = op
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_file_size:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_res
    mov edi, 0xD2800042; call a64_emit32                                  # mov x2, #2
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_list_dir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_vec
    mov edi, HELPER_FS_LIST_DIR; mov esi, HBIT2_FS_LIST_DIR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_math:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E21C000                     # fsqrt s0, s0
    cmp ebx, BUILTIN_MATH_SQRT; je 1f
    mov edi, 0x1E20C000                     # fabs s0, s0
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret

.Lac_math_rnd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E254000                     # frintm (floor)
    cmp ebx, BUILTIN_MATH_FLOOR; je 1f
    mov edi, 0x1E24C000                     # frintp (ceil)
    cmp ebx, BUILTIN_MATH_CEIL;  je 1f
    mov edi, 0x1E264000                     # frinta (round)
    cmp ebx, BUILTIN_MATH_ROUND; je 1f
    mov edi, 0x1E25C000                     # frintz (trunc)
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_minmax:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    mov edi, 0xF81F0FE0; call a64_emit32    # str x0, [sp, #-16]!
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # x0 = b
    mov edi, 0xF84107E1; call a64_emit32    # ldr x1, [sp], #16 (a)
    mov edi, 0x9E670020; call a64_emit32    # fmov d0, x1 (a)
    mov edi, 0x9E670001; call a64_emit32    # fmov d1, x0 (b)
    mov edi, 0x1E215800                     # fmin s0, s0, s1
    cmp ebx, BUILTIN_MATH_MIN; je 1f
    mov edi, 0x1E214800                     # fmax s0, s0, s1
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_pi:
    xor edi, edi; movabs rsi, 0x400921FB54442D18; call a64_mov_imm64
    jmp .Lae_ret
.Lac_math_e:
    xor edi, edi; movabs rsi, 0x4005BF0A8B145769; call a64_mov_imm64
    jmp .Lae_ret

.Lac_math_isnan:
.Lac_math_isinf:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0x9240F800; call a64_emit32    # and x0, x0, #0x7fffffffffffffff
    mov edi, 9; movabs rsi, 0x7FF0000000000000; call a64_mov_imm64
    mov edi, 0xEB09001F; call a64_emit32    # cmp x0, x9
    jmp 2f
1:  mov edi, 0x12007800; call a64_emit32    # and w0, w0, #0x7fffffff
    mov edi, 9; mov esi, 0x7F800000; call a64_mov_imm64
    mov edi, 0x6B09001F; call a64_emit32    # cmp w0, w9
2:  mov edi, 0x9A9F97E0                     # cset x0, hi (isNaN)
    cmp ebx, BUILTIN_MATH_IS_NAN; je 3f
    mov edi, 0x9A9F17E0                     # cset x0, eq (isInf)
3:  call a64_emit32
    jmp .Lae_ret

.Lac_math_u:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E22C000; call a64_emit32    # fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32
1:  mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (a)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    call .Lac_math_op_id
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call a64_emit_bl_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lae_ret
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E624000; call a64_emit32    # fcvt s0, d0
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_b:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E22C000; call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
1:  mov edi, 0xF81F0FE0; call a64_emit32    # push a
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 2f
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E22C000; call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (b)
    mov edi, 0xF84107E1; call a64_emit32    # pop x1 (a)
    call .Lac_math_op_id
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call a64_emit_bl_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lae_ret
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E624000; call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_op_id:
    mov eax, 4;  cmp ebx, BUILTIN_MATH_FMOD;  je 9f
    mov eax, 5;  cmp ebx, BUILTIN_MATH_SIN;   je 9f
    mov eax, 6;  cmp ebx, BUILTIN_MATH_COS;   je 9f
    mov eax, 7;  cmp ebx, BUILTIN_MATH_TAN;   je 9f
    mov eax, 8;  cmp ebx, BUILTIN_MATH_EXP;   je 9f
    mov eax, 9;  cmp ebx, BUILTIN_MATH_LN;    je 9f
    mov eax, 10; cmp ebx, BUILTIN_MATH_LOG2;  je 9f
    mov eax, 11; cmp ebx, BUILTIN_MATH_LOG10; je 9f
    mov eax, 12; cmp ebx, BUILTIN_MATH_POW;   je 9f
    mov eax, 13; cmp ebx, BUILTIN_MATH_ATAN;  je 9f
    mov eax, 14; cmp ebx, BUILTIN_MATH_ATAN2; je 9f
    mov eax, 15; cmp ebx, BUILTIN_MATH_ASIN;  je 9f
    mov eax, 16
9:  ret

.Lac_json_op:
    # HELPER_JSON_OP(x0=op 0..12, x1=s, x2=arg1, x3=arg2, x4=out_opt) -> x0 (wrapper sets x5=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_JSON_VALIDATE         # op = 0..12
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # s
    cmp r15d, 1
    jne .Lac_jo_a2
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = s
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    jmp .Lac_jo_opt
.Lac_jo_a2:
    call a64_push_x0                        # push s
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr        # arg1
    cmp r15d, 2
    jne .Lac_jo_a3
    mov edi, 0xAA0003E2; call a64_emit32    # x2 = arg1
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    mov edi, 1; call a64_pop                # x1 = s
    jmp .Lac_jo_opt
.Lac_jo_a3:
    call a64_push_x0                        # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # arg2
    mov edi, 0xAA0003E3; call a64_emit32    # x3 = arg2
    mov edi, 2; call a64_pop                # x2 = arg1
    mov edi, 1; call a64_pop                # x1 = s
.Lac_jo_opt:
    # Ops returning Optional<T> at NODE_OFF_D: 2,3,4,5,6,7,9 (mask = 0x02FC)
    mov eax, 1
    mov ecx, r14d
    shl eax, cl
    test eax, 0x02FC
    jz .Lac_jo_noopt
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 4
    call a64_lea_var                        # x4 = &temp_opt
    jmp .Lac_jo_call
.Lac_jo_noopt:
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
.Lac_jo_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_JSON_OP; mov esi, HBIT2_JSON_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_regex_op:
    # HELPER_REGEX_OP(x0=op 0..7, x1=pat, x2=text, x3=arg3) -> x0 (wrapper sets x4=alloc, x5=vec_push)
    mov r14d, ebx
    sub r14d, BUILTIN_REGEX_TEST            # op = 0..7
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # pat
    call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr        # text
    cmp r15d, 3
    jne .Lac_ro_2
    call a64_push_x0                        # push text
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # repl
    mov edi, 0xAA0003E3; call a64_emit32    # x3 = repl
    mov edi, 2; call a64_pop                # x2 = text
    mov edi, 1; call a64_pop                # x1 = pat
    jmp .Lac_ro_call
.Lac_ro_2:
    mov edi, 0xAA0003E2; call a64_emit32    # x2 = text
    mov edi, 1; call a64_pop                # x1 = pat
    # Ops using NODE_OFF_D (out_opt / out_vec): 1,2,4,7 (mask = 0x96)
    mov eax, 1
    mov ecx, r14d
    shl eax, cl
    test eax, 0x96
    jz .Lac_ro_noout
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    jmp .Lac_ro_call
.Lac_ro_noout:
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
.Lac_ro_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_REGEX_OP; mov esi, HBIT2_REGEX_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_pid:
    mov edi, 0xD2800001; call a64_emit32                                  # mov x1, #0
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_fork:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 0xD2800220; call a64_emit32    # mov x0, #17 (SIGCHLD)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 220; xor esi, esi; call a64_emit_syscall   # Linux SYS_clone
    jmp .Lae_ret
1:  xor edi, edi; mov esi, 2; call a64_emit_syscall     # Darwin SYS_fork
    mov edi, 0x54000063; call a64_emit32    # b.cc +12
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xB4000041; call a64_emit32    # cbz x1, +8
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (child)
    jmp .Lae_ret

.Lac_os_str_mark:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lac_load_u8buf_ptr_x0
    or qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xA9402909; call a64_emit32    # ldp x9, x10, [x8]
    mov edi, 0xA9002809; call a64_emit32    # stp x9, x10, [x0]
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]
    mov edi, 0xA9012009; call a64_emit32    # stp x9, x8, [x0, #16]
    jmp .Lae_ret

.Lac_os_str_rewind:
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 91f
    mov qword ptr [rip + g_bss_size], 0x61000
91: mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lac_load_u8buf_ptr_x0
    # Inline 5-instruction fast path when slab didn't grow (99.9999% of rewinds: 0 function call!)
    mov edi, 0xA9402809; call a64_emit32    # ldp x9, x10, [x0] (saved cur, rem)
    mov edi, 0xA941200B; call a64_emit32    # ldp x11, x8, [x0, #16] (saved slab, &hdr)
    mov edi, 0xF940090C; call a64_emit32    # ldr x12, [x8, #16] (cur slab)
    mov edi, 0xEB0B019F; call a64_emit32    # cmp x12, x11
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax # b.ne slow_free
    mov edi, 0xA9002909; call a64_emit32    # stp x9, x10, [x8]
    # Invalidate output str-len cache slots 0..3; range-check input slots 4..5 against [cur, cur+rem)
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x9000000C; call a64_emit32    # adrp x12, bss_page
    mov edi, r15d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x9141818C; call a64_emit32    # add x12, x12, #0x60, lsl #12
    mov edi, 0x9105018C; call a64_emit32    # add x12, x12, #0x140
    mov edi, 0xF900019F; call a64_emit32    # str xzr, [x12, #0]  (GPR store: 0 SIMD-to-GPR stall!)
    mov edi, 0xF900099F; call a64_emit32    # str xzr, [x12, #16]
    mov edi, 0xF900119F; call a64_emit32    # str xzr, [x12, #32]
    mov edi, 0xF900199F; call a64_emit32    # str xzr, [x12, #48]
    mov edi, 0xF900319F; call a64_emit32    # str xzr, [x12, #96]  (clear last-slash cache!)
    mov edi, 0xF900399F; call a64_emit32    # str xzr, [x12, #112] (clear ext-len cache!)
    mov edi, 0xF940218D; call a64_emit32    # ldr x13, [x12, #64]
    mov edi, 0xCB0901AE; call a64_emit32    # sub x14, x13, x9
    mov edi, 0xEB0A01DF; call a64_emit32    # cmp x14, x10
    mov edi, 0x54000042; call a64_emit32    # b.hs +8
    mov edi, 0xF900219F; call a64_emit32    # str xzr, [x12, #64]
    mov edi, 0xF940298D; call a64_emit32    # ldr x13, [x12, #80]
    mov edi, 0xCB0901AE; call a64_emit32    # sub x14, x13, x9
    mov edi, 0xEB0A01DF; call a64_emit32    # cmp x14, x10
    mov edi, 0x54000042; call a64_emit32    # b.hs +8
    mov edi, 0xF900299F; call a64_emit32    # str xzr, [x12, #80]
    call a64_emit_b_ph; mov r14, rax        # b done_rewind
    # Slow path: free extra slabs via HELPER_STR_SCOPE and clear ALL 6 str-len cache slots
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE2BE9; call a64_emit32    # stp x9, x10, [sp, #-32]!
    mov edi, 0xA90123EB; call a64_emit32    # stp x11, x8, [sp, #16]
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call a64_emit_bl_helper2
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x9000000C; call a64_emit32    # adrp x12, bss_page
    mov edi, r15d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x9141818C; call a64_emit32    # add x12, x12, #0x60, lsl #12
    mov edi, 0x9105018C; call a64_emit32    # add x12, x12, #0x140
    mov edi, 0x4F00E400; call a64_emit32    # movi v0.16b, #0
    mov edi, 0xAD000180; call a64_emit32    # stp q0, q0, [x12, #0]
    mov edi, 0xAD010180; call a64_emit32    # stp q0, q0, [x12, #32]
    mov edi, 0xAD020180; call a64_emit32    # stp q0, q0, [x12, #64]
    mov edi, 0xAD030180; call a64_emit32    # stp q0, q0, [x12, #96] (clear last-slash & ext caches!)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jc 1f
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
1:  jmp .Lae_ret

.Lac_os_str_alloc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, HELPER_STR_ALLOC
    xor esi, esi
    call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_os_ptr_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    jmp .Lae_ret

.Lac_os_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800021; call a64_emit32                                  # mov x1, #1
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_cwd:
    mov edi, 0xD2800041; call a64_emit32                                  # mov x1, #2
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800002; call a64_emit32                                  # mov x2, #0
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_exec_out:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_res
    mov edi, 0xD2800022; call a64_emit32                                  # mov x2, #1
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_FIELD; je .Lac_ao_field
    cmp eax, NODE_INDEX; je .Lac_ao_index
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    push rdi
    call a64_var_type
    pop rdi
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE + 16; jb .Lac_ao_lea
1:  test eax, VMETA_BYREF; jnz .Lac_ao_ld
    cmp ecx, TY_SLICE_BASE; jb .Lac_ao_lea
    cmp ecx, TY_ARRAY_BASE; jb .Lac_ao_ld
.Lac_ao_lea:
    xor esi, esi; call a64_lea_var
    jmp .Lae_ret
.Lac_ao_ld:
    xor esi, esi; call a64_load_var
    jmp .Lae_ret
.Lac_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr
    mov esi, dword ptr [r13 + NODE_OFF_EXTRA]
    test esi, esi; jz .Lae_ret
    mov edi, 9; call a64_mov_imm64
    mov edi, 0x8B090000; call a64_emit32    # add x0, x0, x9
    jmp .Lae_ret
.Lac_ao_index:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR; je 1f
    cmp cl, TY_VEC_AGG; jne .Lac_aoi_sc
    mov edi, ecx; call ty_vec_elem
    mov edi, eax; call ty_elem_stride
    mov esi, eax; mov edi, 9; call a64_mov_imm64
    mov edi, 0x9B097C00; call a64_emit32    # mul x0, x0, x9
    jmp 1f
.Lac_aoi_sc:
    and ecx, 15
    lea rdx, [rip + .La64_size_log]
    movzx ecx, byte ptr [rdx + rcx]
    test ecx, ecx; jz 1f
    mov edi, 9; mov esi, ecx; call a64_mov_imm64
    mov edi, 0x9AC92000; call a64_emit32    # lsl x0, x0, x9
1:  call a64_push_x0
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    movzx ecx, byte ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_VEC_BASE + 1; jb .Lac_aoi_ld
    cmp ecx, TY_SLICE_BASE; jb .Lac_aoi_vec
    cmp ecx, TY_ARRAY_BASE; jb .Lac_aoi_ld
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lac_aoi_ld
    xor esi, esi; call a64_lea_var; jmp 2f
.Lac_aoi_vec:
    xor esi, esi; call a64_emit_vec_ptr
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0, #0] (data ptr)
    jmp 2f
.Lac_aoi_ld:
    xor esi, esi; call a64_load_var
2:  mov edi, 9; call a64_pop
    mov edi, 0x8B090000; call a64_emit32    # add x0, x0, x9
    jmp .Lae_ret

.Lac_fn_ptr:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x10000000; call a64_emit32    # adr x0, delta (patched via PATCH_CALL_FN)
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; xor ecx, ecx
    call patch_add
    jmp .Lae_ret

