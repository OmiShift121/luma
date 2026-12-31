# compiler/backend/arm64/modules/builtins_uefi.inc — Builtins: uefi (AArch64)
# --- Built-in "uefi" module calls (AArch64) ---
.Lac_uefi_arch:
    lea rdi, [rip + .La64_s_aarch64]; mov esi, 7; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    jmp .Lae_ret

.Lac_uefi_vendor:
    mov edi, HELPER_UEFI_VENDOR; mov esi, HBIT2_UEFI_VENDOR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_mem_bytes:
    mov edi, HELPER_UEFI_MEM; mov esi, HBIT2_UEFI_MEM; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_imgh:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400100; call a64_emit32    # ldr x0, [x8, #0]
    jmp .Lae_ret

.Lac_uefi_systab:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400500; call a64_emit32    # ldr x0, [x8, #8]
    jmp .Lae_ret

.Lac_uefi_spec_maj:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 0xB9400920; call a64_emit32    # ldr w0, [x9, #8]
    mov edi, 0x53107C00; call a64_emit32    # lsr w0, w0, #16
    jmp .Lae_ret

.Lac_uefi_spec_min:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 0xB9400920; call a64_emit32    # ldr w0, [x9, #8]
    mov edi, 0x12003C00; call a64_emit32    # and w0, w0, #0xFFFF
    jmp .Lae_ret

.Lac_uefi_fw_rev:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 0xB9402120; call a64_emit32    # ldr w0, [x9, #32]
    jmp .Lae_ret

.Lac_uefi_clear:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_setcolor:
    mov r14d, 0xD2800020                    # mov x0, #1
    jmp .Lac_uefi_conctl_2arg
.Lac_uefi_setcursor:
    mov r14d, 0xD2800040                    # mov x0, #2
.Lac_uefi_conctl_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0
    mov edi, 1; call a64_pop                # pop x1
    mov edi, r14d; call a64_emit32          # mov x0, #op
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_en_cursor:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0xD2800060; call a64_emit32    # mov x0, #3
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_read_key:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_wait_key:
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, HELPER_UEFI_STALL; mov esi, HBIT2_UEFI_STALL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_reboot:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (EfiResetCold)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_shutdown:
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_fexists:
    mov r14d, 0xD2800002                    # mov x2, #0
    jmp .Lac_uefi_fs_1arg
.Lac_uefi_fsize:
    mov r14d, 0xD2800022                    # mov x2, #1
.Lac_uefi_fs_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, r14d; call a64_emit32
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_readfile:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_opt
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_cmdline:
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_bootimg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (cmdline)
    xor edi, edi; call a64_pop              # pop x0 (path)
    mov edi, HELPER_UEFI_BOOT; mov esi, HBIT2_UEFI_BOOT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_q:
    mov esi, ebx
    sub esi, BUILTIN_UEFI_GOP_W             # op = 0..5
    xor edi, edi; call a64_mov_imm64        # mov x0, #op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_rect:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push x
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push y
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push w
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push h
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (rgb)
    mov edi, 3; call a64_pop                # x3 = h
    mov edi, 2; call a64_pop                # x2 = w
    mov edi, 1; call a64_pop                # x1 = y
    xor edi, edi; call a64_pop              # x0 = x
    mov edi, HELPER_UEFI_BLT; mov esi, HBIT2_UEFI_BLT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_alloc_pg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_free_pg:
    mov r14d, 1
    jmp .Lac_uefi_sys_2arg
.Lac_uefi_loc_proto:
    mov r14d, 3
.Lac_uefi_sys_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; call a64_pop              # x0 = arg0
    mov edi, 2; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_exit_bs:
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_time_q:
    mov esi, ebx
    sub esi, BUILTIN_UEFI_TIME_Y            # field = 0..5
    xor edi, edi; call a64_mov_imm64        # mov x0, #field
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_bl_uefi_fs_rw:
    bts qword ptr [rip + g_used_helpers2], UEFI_FS_RW_BIT
    mov edi, HELPER_UEFI_FS_RW; xor esi, esi
    jmp a64_emit_bl_helper2

.Lac_bl_uefi_var:
    bts qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    mov edi, HELPER_UEFI_VAR; xor esi, esi
    jmp a64_emit_bl_helper2

.Lac_uefi_con_cols:
    mov edi, 0xD2800080; call a64_emit32    # mov x0, #4
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_con_rows:
    mov edi, 0xD28000A0; call a64_emit32    # mov x0, #5
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_mcnt:
    mov edi, 0xD28000C0; call a64_emit32    # mov x0, #6
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_mode:
    mov edi, 0xD28000E0; call a64_emit32    # mov x0, #7
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_mw:
    mov r14d, 8; jmp .Lac_uefi_gop_1arg
.Lac_uefi_gop_mh:
    mov r14d, 9; jmp .Lac_uefi_gop_1arg
.Lac_uefi_gop_setm:
    mov r14d, 10
.Lac_uefi_gop_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (mode)
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # mov x0, #op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_cfgtab:
    mov r14d, 4
    jmp .Lac_uefi_sys_2arg

.Lac_uefi_watchdog:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD28000A2; call a64_emit32    # mov x2, #5
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_writefile:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (data)
    xor edi, edi; call a64_pop              # pop x0 (path)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_removefile:
    mov r14d, 0xD2800023; jmp .Lac_uefi_fs_rw_1arg # mov x3, #1
.Lac_uefi_mkdir:
    mov r14d, 0xD2800043                    # mov x3, #2
.Lac_uefi_fs_rw_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, r14d; call a64_emit32
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_listdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var # x1 = &out_vec
    mov edi, 0xD2800063; call a64_emit32    # mov x3, #3
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # x0 = path
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (preserved by .Lac_load_u8buf_x0_x1)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_load_u8buf_x0_x1              # x0 = ptr, x1 = cap
    mov edi, 0xAA0103E2; call a64_emit32    # mov x2, x1 (cap)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (path)
    mov edi, 0xD2800083; call a64_emit32    # mov x3, #4
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_write_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = req_len
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FA000; call a64_emit32    # csel x0, x0, xzr, ge
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (preserved by .Lac_load_u8buf_x0_x1)
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    mov edi, 0xEB01005F; call a64_emit32    # cmp x2, x1
    mov edi, 0x9A813042; call a64_emit32    # csel x2, x2, x1, lo
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    xor edi, edi; call a64_pop              # pop x0 (path)
    mov edi, 0xD28000A3; call a64_emit32    # mov x3, #5
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_getvar:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var # x1 = &out_opt
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    call .Lac_bl_uefi_var
    jmp .Lae_ret

.Lac_uefi_setvar:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push name
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (val)
    xor edi, edi; call a64_pop              # pop x0 (name)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call .Lac_bl_uefi_var
    jmp .Lae_ret

.Lac_uefi_delvar:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    call .Lac_bl_uefi_var
    jmp .Lae_ret

.Lac_uefi_secboot:
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3
    call .Lac_bl_uefi_var
    jmp .Lae_ret

