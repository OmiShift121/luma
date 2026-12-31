# compiler/backend/x86_64/modules/builtins_stdlib_ext.inc — Builtins: crypto, encoding, time, rand, path, os/net ext

# Helper: emit `call HELPER_STDLIB_EXT` with 64-bit STDLIB_EXT_BIT set
.Lcc_call_stdlib_ext:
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
    mov edi, 48; jmp 2f                     # Linux x86_64 SYS_shutdown
1:  mov edi, 0x2000086                      # Darwin SYS_shutdown (134)
2:  call emit_u32
    mov edi, 0x050F; call emit_u16          # syscall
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
    mov edi, 62; jmp 2f                     # Linux x86_64 SYS_kill
1:  mov edi, 0x2000025                      # Darwin SYS_kill (37)
2:  call emit_u32
    mov edi, 0x050F; call emit_u16          # syscall
    jmp .Lce_ret

# os.platform(): str
.Lcc_os_platform:
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 2f
    lea rdi, [rip + .Lx64_s_linux]; mov esi, 5; jmp 3f
1:  lea rdi, [rip + .Lx64_s_darwin]; mov esi, 6; jmp 3f
2:  lea rdi, [rip + .Lx64_s_windows]; mov esi, 7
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

# 1-arg Optional<str> ops: b64Dec(5), hexDec(7)
.Lcc_se_1arg_opt:
    mov r14d, 5;  cmp ebx, BUILTIN_ENC_B64_DEC;   je 1f
    mov r14d, 7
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

# (buf: u8[], len: i64) ops: sha256Bytes(1), randomBytes(3)
.Lcc_se_buf_len:
    mov r14d, 1;  cmp ebx, BUILTIN_CRYPTO_SHA256_B; je 1f
    mov r14d, 3
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # pushes ptr, then cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # rax = req_len
    mov edi, 0xC08548; call emit_u24        # test rax, rax
    mov edi, 0xD231; call emit_u16          # xor edx, edx
    mov edi, 0x0F48; call emit_u16; mov edi, 0xC248; call emit_u16 # cmovs rax, rdx (Wait: 48 0F 48 C2 -> emit cleanly!)
    mov edi, 0x5A; call emit_u8             # pop rdx (cap)
    mov edi, 0xD03948; call emit_u24        # cmp rax, rdx
    mov edi, 0x0F48; call emit_u16; mov edi, 0xD042; call emit_u16 # cmovb rdx, rax
    mov edi, 0x5E; call emit_u8             # pop rsi (ptr)
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32
    call .Lcc_call_stdlib_ext
    jmp .Lce_ret
