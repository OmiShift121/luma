# compiler/backend/x86_64/modules/builtins_uefi.inc — Builtins: uefi (x86_64)
# --- Built-in "uefi" module calls (x86_64) ---
.Lcc_uefi_arch:
    lea rdi, [rip + .Lcg_s_x86_64]
    mov esi, 6
    call add_rodata_cstr
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    pop rdx
    mov edi, ebx; mov esi, PATCH_RODATA; xor ecx, ecx; call patch_add
    jmp .Lce_ret

.Lcc_uefi_vendor:
    mov edi, HELPER_UEFI_VENDOR; mov esi, HBIT2_UEFI_VENDOR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_mem_bytes:
    mov edi, HELPER_UEFI_MEM; mov esi, HBIT2_UEFI_MEM; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_imgh:
    mov edx, UEFI_DATA_IMGH
    jmp .Lcc_uefi_load_data
.Lcc_uefi_systab:
    mov edx, UEFI_DATA_SYSTAB
.Lcc_uefi_load_data:
    push rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    pop rdx
    mov edi, ebx; mov esi, PATCH_DATA; xor ecx, ecx; call patch_add
    jmp .Lce_ret

.Lcc_uefi_spec_maj:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    # mov eax, dword ptr [rax + 8]; shr eax, 16
    mov edi, 0x8B; call emit_u8; mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0xC1; call emit_u8; mov edi, 0xE8; call emit_u8; mov edi, 0x10; call emit_u8
    jmp .Lce_ret

.Lcc_uefi_spec_min:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    # mov eax, dword ptr [rax + 8]; and eax, 0xFFFF
    mov edi, 0x8B; call emit_u8; mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x25; call emit_u8; mov edi, 0xFFFF; call emit_u32
    jmp .Lce_ret

.Lcc_uefi_fw_rev:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    # mov eax, dword ptr [rax + 0x20]
    mov edi, 0x8B; call emit_u8; mov edi, 0x40; call emit_u8; mov edi, 0x20; call emit_u8
    jmp .Lce_ret

.Lcc_uefi_clear:
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8   # xor edi, edi
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_setcolor:
    mov r14d, 1
    jmp .Lcc_uefi_conctl_2arg
.Lcc_uefi_setcursor:
    mov r14d, 2
.Lcc_uefi_conctl_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push rax (arg0)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, rax
    mov edi, 0x5E; call emit_u8                                # pop rsi
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32  # mov edi, op
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_en_cursor:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
    mov edi, 0xBF; call emit_u8; mov edi, 3; call emit_u32     # mov edi, 3
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_read_key:
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8   # xor edi, edi
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_wait_key:
    mov edi, 0xBF; call emit_u8; mov edi, 1; call emit_u32     # mov edi, 1
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_UEFI_STALL; mov esi, HBIT2_UEFI_STALL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_reboot:
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8   # xor edi, edi (EfiResetCold)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_shutdown:
    mov edi, 0xBF; call emit_u8; mov edi, 2; call emit_u32     # mov edi, 2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_fexists:
    mov r14d, 0
    jmp .Lcc_uefi_fs_1arg
.Lcc_uefi_fsize:
    mov r14d, 1
.Lcc_uefi_fs_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, 0xBA; call emit_u8; mov edi, r14d; call emit_u32                             # mov edx, op
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_readfile:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_opt
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32                                # mov edx, 2
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_cmdline:
    mov edi, 0xBA; call emit_u8; mov edi, 3; call emit_u32                                # mov edx, 3
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_bootimg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push rax (path)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (cmdline)
    mov edi, 0x5F; call emit_u8                                # pop rdi (path)
    mov edi, HELPER_UEFI_BOOT; mov esi, HBIT2_UEFI_BOOT; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_q:
    mov r14d, ebx
    sub r14d, BUILTIN_UEFI_GOP_W                               # op = 0..5
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32  # mov edi, op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_rect:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push x
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push y
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push w
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push h
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC0; call emit_u8 # mov r8, rax (rgb)
    mov edi, 0x59; call emit_u8                                # pop rcx (h)
    mov edi, 0x5A; call emit_u8                                # pop rdx (w)
    mov edi, 0x5E; call emit_u8                                # pop rsi (y)
    mov edi, 0x5F; call emit_u8                                # pop rdi (x)
    mov edi, HELPER_UEFI_BLT; mov esi, HBIT2_UEFI_BLT; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_alloc_pg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8                               # xor edx, edx (op=0)
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_free_pg:
    mov r14d, 1
    jmp .Lcc_uefi_sys_2arg
.Lcc_uefi_loc_proto:
    mov r14d, 3
.Lcc_uefi_sys_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push arg0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (arg1)
    mov edi, 0x5F; call emit_u8                                # pop rdi (arg0)
    mov edi, 0xBA; call emit_u8; mov edi, r14d; call emit_u32  # mov edx, op
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_exit_bs:
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32     # mov edx, 2
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_time_q:
    mov r14d, ebx
    sub r14d, BUILTIN_UEFI_TIME_Y                              # field = 0..5
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32  # mov edi, field
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call emit_call_helper2
    jmp .Lce_ret

.Lcc_call_uefi_fs_rw:
    bts qword ptr [rip + g_used_helpers2], UEFI_FS_RW_BIT
    mov edi, HELPER_UEFI_FS_RW; xor esi, esi
    jmp emit_call_helper2

.Lcc_call_uefi_var:
    bts qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    mov edi, HELPER_UEFI_VAR; xor esi, esi
    jmp emit_call_helper2

.Lcc_uefi_con_cols:
    mov edi, 0xBF; call emit_u8; mov edi, 4; call emit_u32
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_con_rows:
    mov edi, 0xBF; call emit_u8; mov edi, 5; call emit_u32
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_mcnt:
    mov edi, 0xBF; call emit_u8; mov edi, 6; call emit_u32
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_mode:
    mov edi, 0xBF; call emit_u8; mov edi, 7; call emit_u32
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_mw:
    mov r14d, 8; jmp .Lcc_uefi_gop_1arg
.Lcc_uefi_gop_mh:
    mov r14d, 9; jmp .Lcc_uefi_gop_1arg
.Lcc_uefi_gop_setm:
    mov r14d, 10
.Lcc_uefi_gop_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32                             # mov edi, op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_cfgtab:
    mov r14d, 4
    jmp .Lcc_uefi_sys_2arg

.Lcc_uefi_watchdog:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, 0xBA; call emit_u8; mov edi, 5; call emit_u32                                # mov edx, 5
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_writefile:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, data
    mov edi, 0x5F; call emit_u8                                # pop rdi (path)
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8   # xor ecx, ecx (op=0)
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_removefile:
    mov r14d, 1; jmp .Lcc_uefi_fs_rw_1arg
.Lcc_uefi_mkdir:
    mov r14d, 2
.Lcc_uefi_fs_rw_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, 0xB9; call emit_u8; mov edi, r14d; call emit_u32                             # mov ecx, op
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_listdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_vec
    mov edi, 0xB9; call emit_u8; mov edi, 3; call emit_u32                                # mov ecx, 3
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lcc_push_u8buf                                       # push ptr, push cap
    mov edi, 0x5A; call emit_u8                                # pop rdx (cap)
    mov edi, 0x5E; call emit_u8                                # pop rsi (ptr)
    mov edi, 0x5F; call emit_u8                                # pop rdi (path)
    mov edi, 0xB9; call emit_u8; mov edi, 4; call emit_u32     # mov ecx, 4
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_write_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lcc_push_u8buf                         # push ptr, push cap
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                                          # rax = req_len
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8 # test rax, rax
    mov edi, 0x79; call emit_u8; mov edi, 2; call emit_u8                                 # jns +2
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8                              # xor eax, eax
    mov edi, 0x5A; call emit_u8                                                           # pop rdx (cap)
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xD0; call emit_u8 # cmp rax, rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x42; call emit_u8; mov edi, 0xD0; call emit_u8 # cmovb rdx, rax
    mov edi, 0x5E; call emit_u8                                # pop rsi (ptr)
    mov edi, 0x5F; call emit_u8                                # pop rdi (path)
    mov edi, 0xB9; call emit_u8; mov edi, 5; call emit_u32     # mov ecx, 5
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_getvar:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, name
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_opt
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8                              # xor edx, edx (op=0)
    call .Lcc_call_uefi_var
    jmp .Lce_ret

.Lcc_uefi_setvar:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push name
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, val
    mov edi, 0x5F; call emit_u8                                # pop rdi (name)
    mov edi, 0xBA; call emit_u8; mov edi, 1; call emit_u32     # mov edx, 1
    call .Lcc_call_uefi_var
    jmp .Lce_ret

.Lcc_uefi_delvar:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, name
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32     # mov edx, 2
    call .Lcc_call_uefi_var
    jmp .Lce_ret

.Lcc_uefi_secboot:
    mov edi, 0xBA; call emit_u8; mov edi, 3; call emit_u32     # mov edx, 3
    call .Lcc_call_uefi_var
    jmp .Lce_ret

