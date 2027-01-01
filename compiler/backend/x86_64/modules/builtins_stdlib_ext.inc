# compiler/backend/x86_64/modules/builtins_stdlib_ext.inc — Builtins: crypto, encoding, time, rand, path, os/net ext

# Helper: emit `call HELPER_STDLIB_EXT` with 64-bit STDLIB_EXT_BIT set
# The operation is the constant that the last instruction (mov edi, imm32) loads.
.Lcc_call_stdlib_ext:
    mov rax, qword ptr [rip + g_code_len]
    add rax, qword ptr [rip + g_code_buf]
    mov esi, dword ptr [rax - 4]
    lea rdi, [rip + g_stdlib_ops]
    call ext_use
    bts qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    mov edi, HELPER_STDLIB_EXT
    xor esi, esi
    jmp emit_call_helper2

# net.shutdown(fd: i64, how: i64): i64
.Lcc_net_shutdown:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    mov edi, 0xC68948; call emit_u24        # mov rsi, rax (how)
    mov edi, 0x5F; call emit_u8             # pop rdi (fd)
    mov edi, 0xB8; call emit_u8
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    mov edi, 48; jmp 2f                     # Linux x86_64 SYS_shutdown
1:  mov edi, 0x2000086; jmp 2f              # Darwin SYS_shutdown (134)
11: mov edi, 134                            # FreeBSD SYS_shutdown (134)
2:  call emit_u32
    mov edi, 0x050F; call emit_u16          # syscall
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne .Lce_ret
    mov edi, 0x480373; call emit_u24        # jnc +3; REX.W
    mov edi, 0xD8F7; call emit_u16          # neg rax
    jmp .Lce_ret

# os.kill(pid: i64, sig: i64): i64
.Lcc_os_kill:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push pid
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    mov edi, 0xC68948; call emit_u24        # mov rsi, rax (sig)
    mov edi, 0x5F; call emit_u8             # pop rdi (pid)
    mov edi, 0xB8; call emit_u8
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    mov edi, 62; jmp 2f                     # Linux x86_64 SYS_kill
1:  mov edi, 0x2000025; jmp 2f              # Darwin SYS_kill (37)
11: mov edi, 37                             # FreeBSD SYS_kill (37)
2:  call emit_u32
    mov edi, 0x050F; call emit_u16          # syscall
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne .Lce_ret
    mov edi, 0x480373; call emit_u24        # jnc +3; REX.W
    mov edi, 0xD8F7; call emit_u16          # neg rax
    jmp .Lce_ret

# os.platform(): str
.Lcc_os_platform:
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 4f
    lea rdi, [rip + .Lx64_s_linux]; mov esi, 5; jmp 3f
1:  lea rdi, [rip + .Lx64_s_darwin]; mov esi, 6; jmp 3f
2:  lea rdi, [rip + .Lx64_s_windows]; mov esi, 7; jmp 3f
4:  lea rdi, [rip + .Lx64_s_freebsd]; mov esi, 7
3:  call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x058D48; call emit_u24
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_RODATA; mov rdx, rbx; xor ecx, ecx; call patch_add
    jmp .Lce_ret

# os.arch(): str
.Lcc_os_arch:
    lea rdi, [rip + .Lx64_s_x86_64]; mov esi, 6
    call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x058D48; call emit_u24
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_RODATA; mov rdx, rbx; xor ecx, ecx; call patch_add
    jmp .Lce_ret

# os.tempDir(): str
.Lcc_os_temp_dir:
    lea rdi, [rip + .Lx64_s_tmp]; mov esi, 4
    call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x058D48; call emit_u24
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_RODATA; mov rdx, rbx; xor ecx, ecx; call patch_add
    jmp .Lce_ret

# 0-arg stdlib_ext ops: nowNs(8), unixMs(9), unixSec(10), rand.u64/i64(13), rand.f64(15), rand.secureU64(16), cpuCount(21)
.Lcc_se_0arg:
    mov r14d, 8;  cmp ebx, BUILTIN_TIME_NOW_NS;   je 1f
    mov r14d, 9;  cmp ebx, BUILTIN_TIME_UNIX_MS;  je 1f
    mov r14d, 10; cmp ebx, BUILTIN_TIME_UNIX_SEC; je 1f
    mov r14d, 13; cmp ebx, BUILTIN_RAND_U64;      je 1f
    cmp ebx, BUILTIN_RAND_I64;                    je 1f
    mov r14d, 15; cmp ebx, BUILTIN_RAND_F64;      je 1f
    mov r14d, 16; cmp ebx, BUILTIN_RAND_SECURE_U64; je 1f
    mov r14d, 21
1:  mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    call .Lcc_call_stdlib_ext
    jmp .Lce_ret

# 1-arg stdlib_ext ops: sha256(0), b64Enc(4), hexEnc(6), sleepUs(11), rand.seed(12), basename(18), dirname(19), ext(20)
.Lcc_se_1arg:
    mov r14d, 0;  cmp ebx, BUILTIN_CRYPTO_SHA256; je 1f
    mov r14d, 24; cmp ebx, BUILTIN_CRYPTO_MD5;    je 1f
    mov r14d, 4;  cmp ebx, BUILTIN_ENC_B64_ENC;   je 1f
    mov r14d, 6;  cmp ebx, BUILTIN_ENC_HEX_ENC;   je 1f
    mov r14d, 11; cmp ebx, BUILTIN_TIME_SLEEP_US; je 1f
    mov r14d, 12; cmp ebx, BUILTIN_RAND_SEED;     je 1f
    mov r14d, 18; cmp ebx, BUILTIN_PATH_BASENAME; je 1f
    mov r14d, 19; cmp ebx, BUILTIN_PATH_DIRNAME;  je 1f
    mov r14d, 20
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC68948; call emit_u24        # mov rsi, rax
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    call .Lcc_call_stdlib_ext
    jmp .Lce_ret


# 1-arg Optional<str> ops: b64Dec(5), hexDec(7), b64uDec(28), b32Dec(29), urlDec(30)
.Lcc_se_1arg_opt:
    mov r14d, 5;  cmp ebx, BUILTIN_ENC_B64_DEC;    je 1f
    mov r14d, 7;  cmp ebx, BUILTIN_ENC_HEX_DEC;    je 1f
    mov r14d, 28; cmp ebx, BUILTIN_ENC_B64U_DEC;   je 1f
    mov r14d, 29; cmp ebx, BUILTIN_ENC_BASE32_DEC; je 1f
    mov r14d, 30
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC68948; call emit_u24        # mov rsi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 8; call cg_emit_lea_rbp # lea r8, [rbp + temp_opt]
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    call .Lcc_call_stdlib_ext
    jmp .Lce_ret


# 2-arg stdlib_ext ops: hmacSha256(2), rand.range(14), path.join(17)
.Lcc_se_2arg:
    mov r14d, 2;  cmp ebx, BUILTIN_CRYPTO_HMAC256; je 1f
    mov r14d, 14; cmp ebx, BUILTIN_RAND_RANGE;     je 1f
    mov r14d, 17
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push arg0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    mov edi, 0xC28948; call emit_u24        # mov rdx, rax (arg1)
    mov edi, 0x5E; call emit_u8             # pop rsi (arg0)
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    call .Lcc_call_stdlib_ext
    jmp .Lce_ret


# (buf: u8[], len: i64) ops: sha256Bytes(1), randomBytes(3), md5Bytes(25)
.Lcc_se_buf_len:
    mov r14d, 1;  cmp ebx, BUILTIN_CRYPTO_SHA256_B; je 1f
    mov r14d, 25; cmp ebx, BUILTIN_CRYPTO_MD5_B;    je 1f
    mov r14d, 3
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # pushes ptr, then cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # rax = req_len
    mov edi, 0xD231; call emit_u16          # xor edx, edx
    mov edi, 0xC08548; call emit_u24        # test rax, rax (after xor, which clears SF)
    mov edi, 0xC2480F48; call emit_u32      # cmovs rax, rdx
    mov edi, 0x5A; call emit_u8             # pop rdx (cap)
    mov edi, 0xD03948; call emit_u24        # cmp rax, rdx
    mov edi, 0x0F48; call emit_u16; mov edi, 0xD042; call emit_u16 # cmovb rdx, rax
    mov edi, 0x5E; call emit_u8             # pop rsi (ptr)
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    call .Lcc_call_stdlib_ext
    jmp .Lce_ret

# Generic dispatcher for all 47 Phase 3 & Phase 4 Production Builtins (0x10110..0x1013E)
.Lcc_prod_ext:
    sub ebx, BUILTIN_PROD_BASE
    mov r14d, ebx                           # op (0..46)
    mov edi, 0x60EC8348; call emit_u32      # sub rsp, 96 (ProdArgs: 6 x {ptr/val, len})
    mov r13, qword ptr [r12 + NODE_OFF_A]   # cur arg node
    xor r15d, r15d                          # byte offset 0, 16, 32, 48, 64, 80
.Lcc_pe_loop:
    cmp r13, -1; je .Lcc_pe_call
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE + TY_U8;  je .Lcc_pe_buf
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lcc_pe_buf
    cmp ecx, TY_ARRAY_BASE + TY_U8;  je .Lcc_pe_buf
    cmp ecx, TY_VEC_BASE + TY_U8;    je .Lcc_pe_buf
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x24448948; call emit_u32; mov edi, r15d; call emit_u8
    mov edi, 0x2444C748; call emit_u32; lea edi, [r15d + 8]; call emit_u8
    xor edi, edi; call emit_u32
    jmp .Lcc_pe_next
.Lcc_pe_buf:
    mov rdi, r13; call .Lcc_push_u8buf      # pushes ptr, then len
    mov edi, 0x5A; call emit_u8             # pop rdx (len)
    mov edi, 0x58; call emit_u8             # pop rax (ptr)
    mov edi, 0x24448948; call emit_u32; mov edi, r15d; call emit_u8
    mov edi, 0x24548948; call emit_u32; lea edi, [r15d + 8]; call emit_u8
.Lcc_pe_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    add r15d, 16
    jmp .Lcc_pe_loop
.Lcc_pe_call:
    mov edi, 0xE68948; call emit_u24        # mov rsi, rsp (&ProdArgs)
    lea rdi, [rip + g_prod_ops]; mov esi, r14d; call ext_use
    mov r14d, eax                           # operations are numbered by first use
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    or  qword ptr [rip + g_used_helpers], HBIT_STR_ALLOC
    bts qword ptr [rip + g_used_helpers2], PROD_EXT_BIT
    mov edi, 0xE8; call emit_u8
    mov r8, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_PROD_EXT; xor ecx, ecx; call patch_add
    mov edi, 0x60C48348; call emit_u32      # add rsp, 96
    jmp .Lce_ret

# ----------------------------------------------------------------------------
# bits.* emitter: ProdArgs = { value, width, count }. The width is known at
# compile time from the argument's static type, so clz/ctz/popcount/rotate
# use the programmer's intended width rather than always 64.
# ----------------------------------------------------------------------------
.Lcc_bits_ext:
    mov r14d, ebx
    sub r14d, BUILTIN_PROD_BASE
    mov edi, 0x30EC8348; call emit_u32      # sub rsp, 48
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x24448948; call emit_u32; xor edi, edi; call emit_u8   # mov [rsp+0], rax
    # width from the first argument's type
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    mov r8d, 64
    cmp ecx, TY_I8;  je .Lcbi_w8
    cmp ecx, TY_U8;  je .Lcbi_w8
    cmp ecx, TY_I16; je .Lcbi_w16
    cmp ecx, TY_U16; je .Lcbi_w16
    cmp ecx, TY_I32; je .Lcbi_w32
    cmp ecx, TY_U32; je .Lcbi_w32
    jmp .Lcbi_wdone
.Lcbi_w8:  mov r8d, 8;  jmp .Lcbi_wdone
.Lcbi_w16: mov r8d, 16; jmp .Lcbi_wdone
.Lcbi_w32: mov r8d, 32
.Lcbi_wdone:
    mov edi, 0x2444C748; call emit_u32; mov edi, 8; call emit_u8
    mov edi, r8d; call emit_u32             # mov qword [rsp+8], width
    # rotate count only for rotl/rotr
    cmp ebx, BUILTIN_BITS_ROTL; je .Lcbi_arg1
    cmp ebx, BUILTIN_BITS_ROTR; jne .Lcbi_call
.Lcbi_arg1:
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x24448948; call emit_u32; mov edi, 16; call emit_u8
.Lcbi_call:
    mov edi, 0xE68948; call emit_u24         # mov rsi, rsp
    lea rdi, [rip + g_prod_ops]; mov esi, r14d; call ext_use
    mov r14d, eax
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    bts qword ptr [rip + g_used_helpers2], PROD_EXT_BIT
    mov edi, 0xE8; call emit_u8
    mov r8, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_PROD_EXT; xor ecx, ecx
    call patch_add
    mov edi, 0x30C48348; call emit_u32       # add rsp, 48
    # canonicalize narrow return values
    movzx eax, byte ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I8;  je .Lcbi_ret_i8
    cmp eax, TY_U8;  je .Lcbi_ret_u8
    cmp eax, TY_BOOL; je .Lcbi_ret_u8
    cmp eax, TY_I16; je .Lcbi_ret_i16
    cmp eax, TY_U16; je .Lcbi_ret_u16
    cmp eax, TY_I32; je .Lcbi_ret_i32
    cmp eax, TY_U32; je .Lcbi_ret_u32
    jmp .Lce_ret
.Lcbi_ret_i8:
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0xBE; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lcbi_ret_i16:
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0xBF; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lcbi_ret_i32:
    mov edi, 0x48; call emit_u8; mov edi, 0x63; call emit_u8
    mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lcbi_ret_u8:
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8
    mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lcbi_ret_u16:
    mov edi, 0x0F; call emit_u8; mov edi, 0xB7; call emit_u8
    mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lcbi_ret_u32:
    mov edi, 0x89; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

# ============================================================================
# x86_64 4x Parallel WyRand Reduction Loop Optimizer (cg_try_rand_while)
# Matches `while (i < limit) { acc = acc (^ | +) rand.u64(); i = i + 1; }`
# ============================================================================
cg_try_rand_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=i_var, [4]=acc_var, [8]=is_add(0=xor,1=add), [16]=limit_node

    mov r15, qword ptr [r12 + NODE_OFF_A]; cmp r15, -1; je .Lcrw_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_BINARY; jne .Lcrw_no
    cmp dword ptr [r15 + NODE_OFF_EXTRA], TOK_LT; jne .Lcrw_no
    mov ecx, dword ptr [r15 + NODE_OFF_AUX]
    cmp ecx, TY_I64; je 1f
    cmp ecx, TY_U64; jne .Lcrw_no
1:  mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lcrw_no
    mov edi, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 0], edi
    mov r9, qword ptr [r15 + NODE_OFF_B]; mov qword ptr [rsp + 16], r9
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r10 + NODE_OFF_KIND]
    cmp ecx, NODE_INT; je 2f
    cmp ecx, NODE_IDENT; jne .Lcrw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], edi; je .Lcrw_no
2:
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lcrw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lcrw_no
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lcrw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Lcrw_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Lcrw_no

    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lcrw_no
    mov ebx, dword ptr [r13 + NODE_OFF_SYM]
    cmp ebx, dword ptr [rsp + 0]; je .Lcrw_no
    # A reduction that changes its own bound has no fixed trip count.
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lcrw_bound_ok
    cmp ebx, dword ptr [r10 + NODE_OFF_SYM]; je .Lcrw_no
.Lcrw_bound_ok:
    mov dword ptr [rsp + 4], ebx
    mov rax, qword ptr [r13 + NODE_OFF_A]; cmp rax, -1; je .Lcrw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lcrw_no
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    mov dword ptr [rsp + 8], 0
    cmp ecx, TOK_CARET; je 3f
    cmp ecx, TOK_PLUS; jne .Lcrw_no
    # The batched helper wraps and cannot report intermediate overflows.
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Lcrw_no
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_U64; jne .Lcrw_no
    mov dword ptr [rsp + 8], 1
3:  mov r10, qword ptr [rax + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lcrw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Lcrw_no
    mov r11, qword ptr [rax + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_CALL; jne .Lcrw_no
    mov ecx, dword ptr [r11 + NODE_OFF_SYM]
    cmp ecx, BUILTIN_RAND_U64; je 4f
    cmp ecx, BUILTIN_RAND_I64; jne .Lcrw_no
4:
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lcrw_no
    mov ecx, dword ptr [rsp + 0]
    cmp dword ptr [r14 + NODE_OFF_SYM], ecx; jne .Lcrw_no
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Lcrw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lcrw_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lcrw_no
    mov r10, qword ptr [rax + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [rax + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lcrw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Lcrw_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lcrw_no
    cmp qword ptr [r11 + NODE_OFF_A], 1; jne .Lcrw_no

    # === MATCHED! Emit call to x86_64 4x WyRand Reduction (op 22/23)! ===
    mov rdi, qword ptr [rsp + 16]; call cg_emit_expr # rax = limit
    mov edi, 0x50; call emit_u8                      # push rax (limit)
    mov edi, dword ptr [rsp + 0]; call cg_load_var_rax # rax = i
    mov edi, 0x5E; call emit_u8                      # pop rsi (limit)
    mov edi, 0x56; call emit_u8                      # push rsi (limit)
    mov edi, 0xC62948; call emit_u24                 # sub rsi, rax (rem = limit - i)
    mov edi, 0x8E0F                                  # jle .done (signed)
    cmp dword ptr [r15 + NODE_OFF_AUX], TY_U64
    jne .Lcrw_emit_skip
    mov edi, 0x860F                                  # jbe .done (unsigned)
.Lcrw_emit_skip:
    call emit_u16
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Store i = limit, load acc -> rdx, call HELPER_STDLIB_EXT(op=22|23)
    mov edi, 0x58; call emit_u8                      # pop rax (limit)
    mov edi, 0x56; call emit_u8                      # push rsi (rem)
    mov edi, dword ptr [rsp + 0]; call cg_store_var_rax # i = limit
    mov edi, dword ptr [rsp + 4]; call cg_load_var_rax  # rax = acc
    mov edi, 0xC28948; call emit_u24                 # mov rdx, rax
    mov edi, 0x5E; call emit_u8                      # pop rsi (rem)
    mov edi, 0xBF; call emit_u8
    mov edi, 22
    cmp dword ptr [rsp + 8], 0; je 5f
    mov edi, 23
5:  call emit_u32
    call .Lcc_call_stdlib_ext
    mov edi, dword ptr [rsp + 4]; call cg_store_var_rax # acc = rax
    mov edi, 0xEB; call emit_u8; mov edi, 1; call emit_u8 # skip the empty-loop pop
    # .done: pop unused limit
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], eax
    mov edi, 0x58; call emit_u8                      # pop rax
    mov eax, 1; add rsp, 48; pop r15; pop r14; pop r13; pop rbx; pop rbp; ret
.Lcrw_no:
    xor eax, eax; add rsp, 48; pop r15; pop r14; pop r13; pop rbx; pop rbp; ret
