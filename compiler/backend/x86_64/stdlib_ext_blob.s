# compiler/backend/x86_64/stdlib_ext_blob.s
# Pure-Assembly x86_64 Stdlib Engine (0 relocations, 0 libc)
#
# Entry: (rdi=op, rsi=a1, rdx=a2, rcx=a3, r8=out_opt, r9=alloc_fn, r10=bss_ptr, r11=os_flag)
#   os_flag: 0 = Linux x86_64, 1 = macOS x86_64
#   bss_ptr: 64-byte aligned BSS block: [0..31] = xoshiro256** state, [32] = init_flag
.intel_syntax noprefix
.text
.p2align 4
.globl _luma_x64_stdlib_ext_start
_luma_x64_stdlib_ext_start:
    # === ZERO-STACK LEAF FAST PATHS ===
    cmp rdi, 13; je Lxe_rand_u64_leaf
    cmp rdi, 14; je Lxe_rand_range_leaf
    cmp rdi, 15; je Lxe_rand_f64_leaf
    cmp rdi, 8;  je Lxe_time_now_ns_leaf
    cmp rdi, 12; je Lxe_rand_seed_leaf

    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 56
    # [rbp-48]=op, [rbp-56]=a1, [rbp-64]=a2, [rbp-72]=out_opt, [rbp-80]=alloc_fn, [rbp-88]=bss_ptr, [rbp-96]=os_flag
    mov qword ptr [rbp - 48], rdi
    mov qword ptr [rbp - 56], rsi
    mov qword ptr [rbp - 64], rdx
    mov qword ptr [rbp - 72], r8
    mov qword ptr [rbp - 80], r9
    mov qword ptr [rbp - 88], r10
    mov qword ptr [rbp - 96], r11

    cmp rdi, 0;  je Lxe_sha256_str
    cmp rdi, 1;  je Lxe_sha256_bytes
    cmp rdi, 2;  je Lxe_hmac_sha256
    cmp rdi, 3;  je Lxe_rand_bytes
    cmp rdi, 4;  je Lxe_b64_enc
    cmp rdi, 5;  je Lxe_b64_dec
    cmp rdi, 6;  je Lxe_hex_enc
    cmp rdi, 7;  je Lxe_hex_dec
    cmp rdi, 9;  je Lxe_time_unix_ms
    cmp rdi, 10; je Lxe_time_unix_sec
    cmp rdi, 11; je Lxe_time_sleep_us
    cmp rdi, 16; je Lxe_rand_secure_u64
    cmp rdi, 17; je Lxe_path_join
    cmp rdi, 18; je Lxe_path_basename
    cmp rdi, 19; je Lxe_path_dirname
    cmp rdi, 20; je Lxe_path_ext
    cmp rdi, 21; je Lxe_os_cpucount
    xor eax, eax

Lxe_ret:
    add rsp, 56
    pop r15; pop r14; pop r13; pop r12; pop rbx
    pop rbp
    ret

# ============================================================================
# LEAF FAST PATHS: time.nowNs, rand.seed, rand.u64, rand.range, rand.f64
# ============================================================================
Lxe_time_now_ns_leaf:
    sub rsp, 32
    test r11, r11
    jnz Lxe_now_mac
    mov edi, 1                      # CLOCK_MONOTONIC
    mov rsi, rsp
    mov eax, 228                    # Linux SYS_clock_gettime
    syscall
    mov rax, qword ptr [rsp]
    imul rax, rax, 1000000000
    add rax, qword ptr [rsp + 8]
    add rsp, 32
    ret
Lxe_now_mac:
    mov rdi, rsp
    xor esi, esi
    xor edx, edx
    mov eax, 0x2000074              # Darwin gettimeofday
    syscall
    mov rax, qword ptr [rsp]
    imul rax, rax, 1000000000
    mov ecx, dword ptr [rsp + 8]
    imul rcx, rcx, 1000
    add rax, rcx
    add rsp, 32
    ret

Lxe_rand_seed_leaf:
    or rsi, 1
    mov qword ptr [r10], rsi
    xor eax, eax
    ret

Lxe_rand_autoseed:
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov rsi, 0xcafedeadbeeffeed
    xor rsi, rax
    or rsi, 1
    mov qword ptr [r10], rsi
    ret

Lxe_rand_u64_leaf:
    mov rax, qword ptr [r10]
    test rax, rax
    jnz Lxe_wy_step
    call Lxe_rand_autoseed
    mov rax, qword ptr [r10]
Lxe_wy_step:
    mov rcx, 0xa0761d6478bd642f
    add rax, rcx
    mov qword ptr [r10], rax
    mov rcx, 0xe7037ed1a0b428db
    xor rcx, rax
    mul rcx                         # rdx:rax = s * (s ^ c)
    xor rax, rdx
    ret

Lxe_rand_range_leaf:
    # rsi = min, rdx = max
    mov rdi, rdx
    sub rdi, rsi
    jle Lxe_rr_bad
    push rsi
    push rdi
    call Lxe_rand_u64_leaf
    pop rdi
    pop rsi
    mul rdi                         # rdx:rax = u64 * span -> high 64 bits in rdx!
    lea rax, [rsi + rdx]
    ret
Lxe_rr_bad:
    mov rax, rsi
    ret

Lxe_rand_f64_leaf:
    call Lxe_rand_u64_leaf
    shr rax, 11
    cvtsi2sd xmm0, rax
    mov rcx, 0x3ca0000000000000
    movq xmm1, rcx
    mulsd xmm0, xmm1
    movq rax, xmm0
    ret

# ============================================================================
# UTILITY: Fast SSE2 strlen(rdi=s) -> rax
# ============================================================================
Lxe_strlen:
    mov rax, rdi
    pxor xmm0, xmm0
Lxs_a:
    test al, 15; jz Lxs_v
    cmp byte ptr [rax], 0; je Lxs_d
    inc rax; jmp Lxs_a
Lxs_v:
    movdqa xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    test edx, edx; jnz Lxs_h
    add rax, 16; jmp Lxs_v
Lxs_h:
    bsf edx, edx; add rax, rdx
Lxs_d:
    sub rax, rdi
    ret

# ============================================================================
# CRYPTO: Fast Register-Resident SHA-256 + HMAC-SHA256
# ============================================================================
# Lxsha_init(rdi=state32)
Lxsha_init:
    lea rax, [rip + Lxsha_iv]
    movdqu xmm0, xmmword ptr [rax]
    movdqu xmm1, xmmword ptr [rax + 16]
    movdqu xmmword ptr [rdi], xmm0
    movdqu xmmword ptr [rdi + 16], xmm1
    ret

# Lxsha_blocks(rdi=state32, rsi=data, rdx=num_blocks)
Lxsha_blocks:
    test rdx, rdx
    jz Lxsb_done
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 288                    # [rsp..rsp+255]=W[64], [rsp+256]=state, [rsp+264]=data, [rsp+272]=nblks
    mov qword ptr [rsp + 256], rdi
    mov qword ptr [rsp + 264], rsi
    mov qword ptr [rsp + 272], rdx
Lxsb_blk:
    mov rsi, qword ptr [rsp + 264]
    xor ecx, ecx
Lxsb_w0:
    mov eax, dword ptr [rsi + rcx * 4]
    bswap eax
    mov dword ptr [rsp + rcx * 4], eax
    inc ecx
    cmp ecx, 16
    jb Lxsb_w0
Lxsb_w1:
    mov eax, dword ptr [rsp + rcx * 4 - 60] # w[i-15]
    mov edx, eax; ror edx, 7
    mov edi, eax; ror edi, 18
    xor edx, edi
    shr eax, 3; xor edx, eax                # s0
    mov eax, dword ptr [rsp + rcx * 4 - 8]  # w[i-2]
    mov edi, eax; ror edi, 17
    mov r8d, eax; ror r8d, 19
    xor edi, r8d
    shr eax, 10; xor edi, eax               # s1
    add edx, dword ptr [rsp + rcx * 4 - 64]
    add edx, dword ptr [rsp + rcx * 4 - 28]
    add edx, edi
    mov dword ptr [rsp + rcx * 4], edx
    inc ecx
    cmp ecx, 64
    jb Lxsb_w1

    mov rdi, qword ptr [rsp + 256]
    mov r8d,  dword ptr [rdi + 0]   # a
    mov r9d,  dword ptr [rdi + 4]   # b
    mov r10d, dword ptr [rdi + 8]   # c
    mov r11d, dword ptr [rdi + 12]  # d
    mov r12d, dword ptr [rdi + 16]  # e
    mov r13d, dword ptr [rdi + 20]  # f
    mov r14d, dword ptr [rdi + 24]  # g
    mov r15d, dword ptr [rdi + 28]  # h
    lea rsi, [rip + Lxsha_k]
    xor ecx, ecx
Lxsb_rnd:
    # S1(e)
    mov eax, r12d; ror eax, 6
    mov edx, r12d; ror edx, 11; xor eax, edx
    mov edx, r12d; ror edx, 25; xor eax, edx
    # ch(e,f,g)
    mov edx, r12d; and edx, r13d
    mov ebx, r12d; not ebx; and ebx, r14d
    xor edx, ebx
    add eax, r15d                   # + h
    add eax, edx                    # + ch
    add eax, dword ptr [rsi + rcx * 4]
    add eax, dword ptr [rsp + rcx * 4] # temp1 in eax
    # S0(a)
    mov edx, r8d; ror edx, 2
    mov ebx, r8d; ror ebx, 13; xor edx, ebx
    mov ebx, r8d; ror ebx, 22; xor edx, ebx
    # maj(a,b,c)
    mov ebx, r8d; and ebx, r9d
    mov edi, r8d; and edi, r10d; xor ebx, edi
    mov edi, r9d; and edi, r10d; xor ebx, edi
    add edx, ebx                    # temp2 in edx
    mov r15d, r14d                  # h = g
    mov r14d, r13d                  # g = f
    mov r13d, r12d                  # f = e
    lea r12d, [r11d + eax]          # e = d + temp1
    mov r11d, r10d                  # d = c
    mov r10d, r9d                   # c = b
    mov r9d,  r8d                   # b = a
    lea r8d,  [eax + edx]           # a = temp1 + temp2
    inc ecx
    cmp ecx, 64
    jb Lxsb_rnd

    mov rdi, qword ptr [rsp + 256]
    add dword ptr [rdi + 0],  r8d
    add dword ptr [rdi + 4],  r9d
    add dword ptr [rdi + 8],  r10d
    add dword ptr [rdi + 12], r11d
    add dword ptr [rdi + 16], r12d
    add dword ptr [rdi + 20], r13d
    add dword ptr [rdi + 24], r14d
    add dword ptr [rdi + 28], r15d

    add qword ptr [rsp + 264], 64
    dec qword ptr [rsp + 272]
    jnz Lxsb_blk
    add rsp, 288
    pop r15; pop r14; pop r13; pop r12; pop rbx
    pop rbp
Lxsb_done:
    ret

# Lxsha_raw(rdi=data, rsi=len, rdx=out32)
Lxsha_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 168                    # [rsp..31]=state, [rsp+32..159]=pad(128B)
    mov r12, rdi; mov r13, rsi; mov rbx, rdx
    mov rdi, rsp; call Lxsha_init
    mov rdx, r13; shr rdx, 6
    test rdx, rdx; jz Lxsr_pad
    mov rdi, rsp; mov rsi, r12; call Lxsha_blocks
    mov rax, r13; and rax, -64; add r12, rax
Lxsr_pad:
    pxor xmm0, xmm0
    mov rcx, 0
Lxsr_z:
    movdqu xmmword ptr [rsp + 32 + rcx], xmm0
    add rcx, 16; cmp rcx, 128; jb Lxsr_z
    mov rcx, r13; and rcx, 63
    lea rdi, [rsp + 32]
    mov rsi, r12
    push rcx
    cld; rep movsb
    pop rcx
    mov byte ptr [rsp + 32 + rcx], 0x80
    mov rax, r13; shl rax, 3; bswap rax
    cmp rcx, 56; jae Lxsr_two
    mov qword ptr [rsp + 32 + 56], rax
    mov edx, 1; jmp Lxsr_fin
Lxsr_two:
    mov qword ptr [rsp + 32 + 120], rax
    mov edx, 2
Lxsr_fin:
    mov rdi, rsp; lea rsi, [rsp + 32]; call Lxsha_blocks
    xor ecx, ecx
Lxsr_out:
    mov eax, dword ptr [rsp + rcx * 4]
    bswap eax
    mov dword ptr [rbx + rcx * 4], eax
    inc ecx; cmp ecx, 8; jb Lxsr_out
    add rsp, 168
    pop r13; pop r12; pop rbx
    pop rbp
    ret

# Lxdigest_hex(rdi=digest32, rsi=alloc_fn) -> rax=64-char hex str
Lxdigest_hex:
    push rbx; push r12
    mov r12, rdi
    mov edi, 65
    call rsi
    mov rbx, rax
    lea r8, [rip + Lxhex_lut]
    xor ecx, ecx
Lxdh_l:
    movzx edx, byte ptr [r12 + rcx]
    mov eax, edx; shr eax, 4
    mov al, byte ptr [r8 + rax]
    mov byte ptr [rbx + rcx * 2], al
    and edx, 15
    mov al, byte ptr [r8 + rdx]
    mov byte ptr [rbx + rcx * 2 + 1], al
    inc ecx; cmp ecx, 32; jb Lxdh_l
    mov byte ptr [rbx + 64], 0
    mov rax, rbx
    pop r12; pop rbx
    ret

Lxe_sha256_str:
    mov rdi, qword ptr [rbp - 56]
    call Lxe_strlen
    mov qword ptr [rbp - 64], rax
Lxe_sha256_bytes:
    sub rsp, 32
    mov rdi, qword ptr [rbp - 56]
    mov rsi, qword ptr [rbp - 64]
    mov rdx, rsp
    call Lxsha_raw
    mov rdi, rsp
    mov rsi, qword ptr [rbp - 80]
    call Lxdigest_hex
    add rsp, 32
    jmp Lxe_ret

Lxe_hmac_sha256:
    sub rsp, 256                    # [rsp..63]=k_pad, [64..95]=inner, [96..191]=outer_buf(96B), [192..223]=state
    mov rdi, qword ptr [rbp - 56]; call Lxe_strlen; mov r12, rax # key_len
    mov rdi, qword ptr [rbp - 64]; call Lxe_strlen; mov r13, rax # data_len
    pxor xmm0, xmm0
    movdqu xmmword ptr [rsp], xmm0
    movdqu xmmword ptr [rsp + 16], xmm0
    movdqu xmmword ptr [rsp + 32], xmm0
    movdqu xmmword ptr [rsp + 48], xmm0
    cmp r12, 64; ja Lxhm_hk
    mov rdi, rsp; mov rsi, qword ptr [rbp - 56]; mov rcx, r12; cld; rep movsb
    jmp Lxhm_kok
Lxhm_hk:
    mov rdi, qword ptr [rbp - 56]; mov rsi, r12; mov rdx, rsp; call Lxsha_raw
Lxhm_kok:
    xor ecx, ecx
Lxhm_ip:
    mov al, byte ptr [rsp + rcx]; xor al, 0x36; mov byte ptr [rsp + 96 + rcx], al
    inc ecx; cmp ecx, 64; jb Lxhm_ip
    lea rdi, [rsp + 192]; call Lxsha_init
    lea rdi, [rsp + 192]; lea rsi, [rsp + 96]; mov edx, 1; call Lxsha_blocks
    mov r14, qword ptr [rbp - 64]
    mov rdx, r13; shr rdx, 6
    test rdx, rdx; jz Lxhm_ipad
    lea rdi, [rsp + 192]; mov rsi, r14; call Lxsha_blocks
    mov rax, r13; and rax, -64; add r14, rax
Lxhm_ipad:
    sub rsp, 128
    pxor xmm0, xmm0
    xor ecx, ecx
Lxhm_iz:
    movdqu xmmword ptr [rsp + rcx], xmm0
    add rcx, 16; cmp rcx, 128; jb Lxhm_iz
    mov rcx, r13; and rcx, 63
    mov rdi, rsp; mov rsi, r14
    push rcx; cld; rep movsb; pop rcx
    mov byte ptr [rsp + rcx], 0x80
    lea rax, [r13 + 64]; shl rax, 3; bswap rax
    cmp rcx, 56; jae Lxhm_i2
    mov qword ptr [rsp + 56], rax; mov edx, 1; jmp Lxhm_if
Lxhm_i2:
    mov qword ptr [rsp + 120], rax; mov edx, 2
Lxhm_if:
    lea rdi, [rsp + 128 + 192]; mov rsi, rsp; call Lxsha_blocks
    add rsp, 128
    xor ecx, ecx
Lxhm_io:
    mov eax, dword ptr [rsp + 192 + rcx * 4]; bswap eax; mov dword ptr [rsp + 64 + rcx * 4], eax
    inc ecx; cmp ecx, 8; jb Lxhm_io
    xor ecx, ecx
Lxhm_op:
    mov al, byte ptr [rsp + rcx]; xor al, 0x5c; mov byte ptr [rsp + 96 + rcx], al
    inc ecx; cmp ecx, 64; jb Lxhm_op
    movdqu xmm0, xmmword ptr [rsp + 64]; movdqu xmmword ptr [rsp + 160], xmm0
    movdqu xmm1, xmmword ptr [rsp + 80]; movdqu xmmword ptr [rsp + 176], xmm1
    lea rdi, [rsp + 96]; mov esi, 96; lea rdx, [rsp + 64]; call Lxsha_raw
    lea rdi, [rsp + 64]; mov rsi, qword ptr [rbp - 80]; call Lxdigest_hex
    add rsp, 256
    jmp Lxe_ret

# ============================================================================
# CSPRNG: randomBytes (op 3) & secureU64 (op 16)
# ============================================================================
Lxe_rand_bytes:
    mov r12, qword ptr [rbp - 56]
    mov r13, qword ptr [rbp - 64]
    test r13, r13; jle Lxe_rb_z
    mov r14, r13
Lxe_rb_l:
    test r14, r14; jz Lxe_rb_d
    cmp qword ptr [rbp - 96], 0; jne Lxe_rb_mac
    mov rdi, r12; mov rsi, r14; xor edx, edx
    mov eax, 318                    # Linux x86_64 SYS_getrandom
    syscall
    cmp rax, -4; je Lxe_rb_l
    test rax, rax; jle Lxe_rb_e
    add r12, rax; sub r14, rax
    jmp Lxe_rb_l
Lxe_rb_mac:
    mov rsi, 256
    cmp r14, rsi; cmovb rsi, r14
    mov rdi, r12
    mov eax, 0x20001f4              # Darwin SYS_getentropy (500)
    syscall
    jc Lxe_rb_e
    add r12, rsi; sub r14, rsi
    jmp Lxe_rb_l
Lxe_rb_d:
    mov rax, r13; jmp Lxe_ret
Lxe_rb_z:
    xor eax, eax; jmp Lxe_ret
Lxe_rb_e:
    mov rax, -1; jmp Lxe_ret

Lxe_rand_secure_u64:
    sub rsp, 16
    cmp qword ptr [rbp - 96], 0; jne Lxe_rsu_m
    mov rdi, rsp; mov esi, 8; xor edx, edx; mov eax, 318; syscall
    jmp Lxe_rsu_d
Lxe_rsu_m:
    mov rdi, rsp; mov esi, 8; mov eax, 0x20001f4; syscall
Lxe_rsu_d:
    mov rax, qword ptr [rsp]
    add rsp, 16
    jmp Lxe_ret

# ============================================================================
# ENCODING: Base64 & Hex Encode/Decode
# ============================================================================
Lxe_b64_enc:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, r13; jz Lxe_empty_str
    lea rax, [r13 + 2]; xor edx, edx; mov ecx, 3; div rcx
    lea rdi, [rax * 4 + 1]
    call qword ptr [rbp - 80]
    mov r14, rax                    # out_base
    mov rdi, rax                    # dst
    mov rsi, r12                    # src
    mov rcx, r13                    # rem
    lea r8, [rip + Lxb64_enc_lut]
Lxb64e_l:
    cmp rcx, 3; jb Lxb64e_t
    movzx eax, byte ptr [rsi]
    shl eax, 16
    movzx edx, byte ptr [rsi + 1]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [rsi + 2]
    or eax, edx
    mov edx, eax; shr edx, 18; and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi], dl
    mov edx, eax; shr edx, 12; and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi + 1], dl
    mov edx, eax; shr edx, 6;  and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi + 2], dl
    and eax, 63;                            mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + 3], al
    add rsi, 3; add rdi, 4; sub rcx, 3
    jmp Lxb64e_l
Lxb64e_t:
    test rcx, rcx; jz Lxb64e_f
    cmp rcx, 1; jne Lxb64e_t2
    movzx eax, byte ptr [rsi]
    mov edx, eax; shr edx, 2; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi], dl
    and eax, 3; shl eax, 4;   mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + 1], al
    mov word ptr [rdi + 2], 0x3d3d  # "=="
    add rdi, 4; jmp Lxb64e_f
Lxb64e_t2:
    movzx eax, byte ptr [rsi]; shl eax, 8
    movzx edx, byte ptr [rsi + 1]; or eax, edx
    mov edx, eax; shr edx, 10; and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi], dl
    mov edx, eax; shr edx, 4;  and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi + 1], dl
    and eax, 15; shl eax, 2;                mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + 2], al
    mov byte ptr [rdi + 3], '='
    add rdi, 4
Lxb64e_f:
    mov byte ptr [rdi], 0
    mov rax, r14
    jmp Lxe_ret
Lxe_empty_str:
    mov edi, 1; call qword ptr [rbp - 80]
    mov byte ptr [rax], 0
    jmp Lxe_ret

Lxe_b64_dec:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, r13; jz Lxb64d_emp
    test r13, 3; jnz Lxb64d_null
    mov rax, r13; shr rax, 2; lea rax, [rax + rax * 2]
    xor ecx, ecx
    cmp byte ptr [r12 + r13 - 1], '='; jne Lxb64d_al
    inc rcx
    cmp byte ptr [r12 + r13 - 2], '='; jne Lxb64d_al
    inc rcx
Lxb64d_al:
    sub rax, rcx; lea rdi, [rax + 1]
    call qword ptr [rbp - 80]
    mov r14, rax; mov rdi, rax
    mov rsi, r12
    lea r8, [rip + Lxb64_dec_lut]
    lea rcx, [r13 - 4]
    xor r9d, r9d
Lxb64d_l:
    cmp r9, rcx; jae Lxb64d_last
    movzx eax, byte ptr [rsi];     movzx eax, byte ptr [r8 + rax]
    movzx edx, byte ptr [rsi + 1]; movzx edx, byte ptr [r8 + rdx]
    movzx r10d, byte ptr [rsi + 2];movzx r10d, byte ptr [r8 + r10]
    movzx r11d, byte ptr [rsi + 3];movzx r11d, byte ptr [r8 + r11]
    mov ebx, eax; or ebx, edx; or ebx, r10d; or ebx, r11d
    test ebx, 0x80; jnz Lxb64d_null
    shl eax, 2; mov ebx, edx; shr ebx, 4; or eax, ebx; mov byte ptr [rdi], al
    shl edx, 4; mov ebx, r10d; shr ebx, 2; or edx, ebx; mov byte ptr [rdi + 1], dl
    shl r10d, 6; or r10d, r11d; mov byte ptr [rdi + 2], r10b
    add rsi, 4; add rdi, 3; add r9, 4
    jmp Lxb64d_l
Lxb64d_last:
    movzx eax, byte ptr [rsi];     movzx eax, byte ptr [r8 + rax]
    movzx edx, byte ptr [rsi + 1]; movzx edx, byte ptr [r8 + rdx]
    mov ebx, eax; or ebx, edx; test ebx, 0x80; jnz Lxb64d_null
    shl eax, 2; mov ebx, edx; shr ebx, 4; or eax, ebx; mov byte ptr [rdi], al; inc rdi
    movzx r10d, byte ptr [rsi + 2]
    cmp r10b, '='; je Lxb64d_p2
    movzx r10d, byte ptr [r8 + r10]; test r10d, 0x80; jnz Lxb64d_null
    shl edx, 4; mov ebx, r10d; shr ebx, 2; or edx, ebx; mov byte ptr [rdi], dl; inc rdi
    movzx r11d, byte ptr [rsi + 3]
    cmp r11b, '='; je Lxb64d_ok
    movzx r11d, byte ptr [r8 + r11]; test r11d, 0x80; jnz Lxb64d_null
    shl r10d, 6; or r10d, r11d; mov byte ptr [rdi], r10b; inc rdi
    jmp Lxb64d_ok
Lxb64d_p2:
    cmp byte ptr [rsi + 3], '='; jne Lxb64d_null
Lxb64d_ok:
    mov byte ptr [rdi], 0
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    jmp Lxe_ret
Lxb64d_emp:
    mov edi, 1; call qword ptr [rbp - 80]
    mov byte ptr [rax], 0
    mov r14, rax
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    jmp Lxe_ret
Lxb64d_null:
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp Lxe_ret

Lxe_hex_enc:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; call Lxe_strlen; mov r13, rax
    lea rdi, [r13 * 2 + 1]
    call qword ptr [rbp - 80]
    mov r14, rax; mov rdi, rax
    lea r8, [rip + Lxhex_lut]
    xor ecx, ecx
Lxhe_l:
    cmp rcx, r13; jae Lxhe_f
    movzx edx, byte ptr [r12 + rcx]
    mov eax, edx; shr eax, 4; mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + rcx * 2], al
    and edx, 15;              mov al, byte ptr [r8 + rdx]; mov byte ptr [rdi + rcx * 2 + 1], al
    inc rcx; jmp Lxhe_l
Lxhe_f:
    mov byte ptr [rdi + r13 * 2], 0
    mov rax, r14
    jmp Lxe_ret

Lxe_hex_dec:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, 1; jnz Lxb64d_null
    mov rcx, r13; shr rcx, 1
    lea rdi, [rcx + 1]
    push rcx
    call qword ptr [rbp - 80]
    pop rcx
    mov r14, rax; mov rdi, rax; mov rsi, r12
    lea r8, [rip + Lxhex_dec_lut]
Lxhd_l:
    test rcx, rcx; jz Lxb64d_ok
    movzx eax, byte ptr [rsi];     movzx eax, byte ptr [r8 + rax]
    movzx edx, byte ptr [rsi + 1]; movzx edx, byte ptr [r8 + rdx]
    mov ebx, eax; or ebx, edx; test ebx, 0x80; jnz Lxb64d_null
    shl eax, 4; or eax, edx; mov byte ptr [rdi], al
    add rsi, 2; inc rdi; dec rcx
    jmp Lxhd_l

# ============================================================================
# TIME: unixMs (9), unixSec (10), sleepUs (11)
# ============================================================================
Lxe_time_unix_ms:
    sub rsp, 32
    cmp qword ptr [rbp - 96], 0; jne Lxtm_m
    xor edi, edi; mov rsi, rsp; mov eax, 228; syscall
    mov rax, qword ptr [rsp]; imul rax, rax, 1000
    mov rcx, qword ptr [rsp + 8]; mov rdx, rcx
    mov rdi, 1000000; mov rax, rcx; xor edx, edx; div rdi
    mov rcx, qword ptr [rsp]; imul rcx, rcx, 1000; add rax, rcx
    add rsp, 32; jmp Lxe_ret
Lxtm_m:
    mov rdi, rsp; xor esi, esi; xor edx, edx; mov eax, 0x2000074; syscall
    mov eax, dword ptr [rsp + 8]; xor edx, edx; mov ecx, 1000; div rcx
    mov rcx, qword ptr [rsp]; imul rcx, rcx, 1000; add rax, rcx
    add rsp, 32; jmp Lxe_ret

Lxe_time_unix_sec:
    sub rsp, 32
    cmp qword ptr [rbp - 96], 0; jne Lxts_m
    xor edi, edi; mov rsi, rsp; mov eax, 228; syscall
    mov rax, qword ptr [rsp]; add rsp, 32; jmp Lxe_ret
Lxts_m:
    mov rdi, rsp; xor esi, esi; xor edx, edx; mov eax, 0x2000074; syscall
    mov rax, qword ptr [rsp]; add rsp, 32; jmp Lxe_ret

Lxe_time_sleep_us:
    mov rax, qword ptr [rbp - 56]
    test rax, rax; jle Lxsu_d
    sub rsp, 32
    xor edx, edx; mov rcx, 1000000; div rcx
    cmp qword ptr [rbp - 96], 0; jne Lxsu_m
    imul rdx, rdx, 1000
    mov qword ptr [rsp], rax; mov qword ptr [rsp + 8], rdx
    mov rdi, rsp; xor esi, esi; mov eax, 35; syscall
    add rsp, 32; jmp Lxsu_d
Lxsu_m:
    mov qword ptr [rsp], rax; mov dword ptr [rsp + 8], edx
    xor edi, edi; xor esi, esi; xor edx, edx; xor r10d, r10d; mov r8, rsp
    mov eax, 0x200005d; syscall
    add rsp, 32
Lxsu_d:
    xor eax, eax; jmp Lxe_ret

# ============================================================================
# PATH: join (17), basename (18), dirname (19), ext (20)
# ============================================================================
Lxe_path_join:
    mov r12, qword ptr [rbp - 56]; mov rdi, r12; call Lxe_strlen; mov r13, rax
    mov r14, qword ptr [rbp - 64]; mov rdi, r14; call Lxe_strlen; mov r15, rax
    test r15, r15; jz Lxpj_a
    test r13, r13; jz Lxpj_b
    cmp byte ptr [r14], '/'; je Lxpj_b
Lxpj_tr:
    cmp r13, 1; jbe Lxpj_sep
    cmp byte ptr [r12 + r13 - 1], '/'; jne Lxpj_sep
    dec r13; jmp Lxpj_tr
Lxpj_sep:
    mov ebx, 1
    cmp r13, 1; jne Lxpj_al
    cmp byte ptr [r12], '/'; jne Lxpj_al
    xor ebx, ebx
Lxpj_al:
    lea rdi, [r13 + r15]
    add rdi, rbx; inc rdi
    call qword ptr [rbp - 80]
    mov rdi, rax; push rax
    mov rsi, r12; mov rcx, r13; cld; rep movsb
    test ebx, ebx; jz Lxpj_cb
    mov byte ptr [rdi], '/'; inc rdi
Lxpj_cb:
    mov rsi, r14; mov rcx, r15; cld; rep movsb
    mov byte ptr [rdi], 0
    pop rax; jmp Lxe_ret
Lxpj_a: mov rax, r12; jmp Lxe_ret
Lxpj_b: mov rax, r14; jmp Lxe_ret

Lxe_path_basename:
    mov r12, qword ptr [rbp - 56]; mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, r13; jz Lxe_empty_str
Lxpb_s:
    cmp r13, 1; jbe Lxpb_sc
    cmp byte ptr [r12 + r13 - 1], '/'; jne Lxpb_sc
    dec r13; jmp Lxpb_s
Lxpb_sc:
    mov r14, r13
Lxpb_l:
    test r14, r14; jz Lxpb_cp
    cmp byte ptr [r12 + r14 - 1], '/'; je Lxpb_cp
    dec r14; jmp Lxpb_l
Lxpb_cp:
    mov r15, r13; sub r15, r14
    lea rdi, [r15 + 1]; call qword ptr [rbp - 80]
    mov rdi, rax; push rax
    lea rsi, [r12 + r14]; mov rcx, r15; cld; rep movsb
    mov byte ptr [rdi], 0
    pop rax; jmp Lxe_ret

Lxe_path_dirname:
    mov r12, qword ptr [rbp - 56]; mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, r13; jz Lxpd_dot
Lxpd_s:
    cmp r13, 1; jbe Lxpd_sc
    cmp byte ptr [r12 + r13 - 1], '/'; jne Lxpd_sc
    dec r13; jmp Lxpd_s
Lxpd_sc:
    mov r14, r13
Lxpd_l:
    test r14, r14; jz Lxpd_dot
    dec r14
    cmp byte ptr [r12 + r14], '/'; jne Lxpd_l
    test r14, r14; jz Lxpd_root
    lea rdi, [r14 + 1]; call qword ptr [rbp - 80]
    mov rdi, rax; push rax
    mov rsi, r12; mov rcx, r14; cld; rep movsb
    mov byte ptr [rdi], 0
    pop rax; jmp Lxe_ret
Lxpd_dot:
    mov edi, 2; call qword ptr [rbp - 80]; mov word ptr [rax], 0x002e; jmp Lxe_ret
Lxpd_root:
    mov edi, 2; call qword ptr [rbp - 80]; mov word ptr [rax], 0x002f; jmp Lxe_ret

Lxe_path_ext:
    mov r12, qword ptr [rbp - 56]; mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, r13; jz Lxe_empty_str
    mov r14, r13
Lxpe_l:
    test r14, r14; jz Lxe_empty_str
    dec r14
    mov al, byte ptr [r12 + r14]
    cmp al, '/'; je Lxe_empty_str
    cmp al, '.'; jne Lxpe_l
    test r14, r14; jz Lxe_empty_str
    cmp byte ptr [r12 + r14 - 1], '/'; je Lxe_empty_str
    mov r15, r13; sub r15, r14
    lea rdi, [r15 + 1]; call qword ptr [rbp - 80]
    mov rdi, rax; push rax
    lea rsi, [r12 + r14]; mov rcx, r15; cld; rep movsb
    mov byte ptr [rdi], 0
    pop rax; jmp Lxe_ret

# ============================================================================
# OS: op 21 os.cpuCount() -> i64
# ============================================================================
Lxe_os_cpucount:
    sub rsp, 144
    cmp qword ptr [rbp - 96], 0; jne Lxcpu_m
    xor edi, edi; mov esi, 128; mov rdx, rsp
    mov eax, 204                    # Linux x86_64 SYS_sched_getaffinity
    syscall
    test rax, rax; jle Lxcpu_fb
    mov rcx, rax; xor r8d, r8d; xor r9d, r9d
Lxcpu_cnt:
    cmp r9, rcx; jae Lxcpu_ld
    movzx eax, byte ptr [rsp + r9]
Lxcpu_bc:
    test eax, eax; jz Lxcpu_nx
    mov edx, eax; dec edx; and eax, edx; inc r8; jmp Lxcpu_bc
Lxcpu_nx:
    inc r9; jmp Lxcpu_cnt
Lxcpu_ld:
    add rsp, 144; mov rax, r8; cmp rax, 1; jge Lxe_ret; mov eax, 1; jmp Lxe_ret
Lxcpu_m:
    mov dword ptr [rsp], 6          # CTL_HW
    mov dword ptr [rsp + 4], 3      # HW_NCPU
    mov dword ptr [rsp + 8], 0
    mov qword ptr [rsp + 16], 4
    mov rdi, rsp; mov esi, 2; lea rdx, [rsp + 8]; lea r10, [rsp + 16]
    xor r8d, r8d; xor r9d, r9d
    mov eax, 0x20000ca              # Darwin SYS___sysctl (202)
    syscall
    mov eax, dword ptr [rsp + 8]
    add rsp, 144; cmp rax, 1; jge Lxe_ret; mov eax, 1; jmp Lxe_ret
Lxcpu_fb:
    add rsp, 144; mov eax, 1; jmp Lxe_ret

.p2align 4
Lxsha_iv:
    .long 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .long 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
Lxsha_k:
    .long 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5
    .long 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .long 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3
    .long 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .long 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc
    .long 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .long 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7
    .long 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .long 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13
    .long 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .long 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3
    .long 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .long 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5
    .long 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .long 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208
    .long 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
Lxhex_lut:
    .ascii "0123456789abcdef"
Lxb64_enc_lut:
    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
Lxb64_dec_lut:
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255, 62,255,255,255, 63
    .byte  52, 53, 54, 55, 56, 57, 58, 59, 60, 61,255,255,255,255,255,255
    .byte 255,  0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14
    .byte  15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,255,255,255,255,255
    .byte 255, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40
    .byte  41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,255,255,255,255,255
    .fill 128, 1, 255
Lxhex_dec_lut:
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte   0,  1,  2,  3,  4,  5,  6,  7,  8,  9,255,255,255,255,255,255
    .byte 255, 10, 11, 12, 13, 14, 15,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255, 10, 11, 12, 13, 14, 15,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .fill 128, 1, 255
.globl _luma_x64_stdlib_ext_end
_luma_x64_stdlib_ext_end:
