# compiler/backend/x86_64/libc_ext/digest.s
# SHA-1 (SHA-NI or scalar) and Base64. SHA-1 is broken for signatures; it is
# here for protocols that fix it, such as the WebSocket handshake.

    .bss
    .p2align 4
lcb_sha1md:  .skip 32           # result for SHA1(.., NULL), as in OpenSSL

LCFN SHA1
    push rbx; push rbp; push r12; push r13; push r14; push r15
    sub rsp, 120                # state at 0, final block at 32
    test rdx, rdx
    jnz 1f
    lea rdx, [rip + lcb_sha1md]
1:  mov r14, rdx                # out
    mov r12, rdi
    mov r13, rsi
    mov rax, 0xEFCDAB8967452301
    mov qword ptr [rsp], rax
    mov rax, 0x1032547698BADCFE
    mov qword ptr [rsp + 8], rax
    mov dword ptr [rsp + 16], 0xC3D2E1F0
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    shr rdx, 6
    jz 2f
    call lc_sha1_blocks
2:  mov rcx, r13
    and ecx, 63
    mov rsi, r12
    add rsi, r13
    sub rsi, rcx
    # Tail block at rsp+32..95
    pxor xmm0, xmm0
    movdqu xmmword ptr [rsp + 32], xmm0
    movdqu xmmword ptr [rsp + 48], xmm0
    movdqu xmmword ptr [rsp + 64], xmm0
    movdqu xmmword ptr [rsp + 80], xmm0
    mov ebx, ecx
    lea rdi, [rsp + 32]
    rep movsb
    mov byte ptr [rdi], 0x80
    cmp ebx, 56
    jb 3f
    mov rdi, rsp
    lea rsi, [rsp + 32]
    mov edx, 1
    call lc_sha1_blocks
    pxor xmm0, xmm0
    movdqu xmmword ptr [rsp + 32], xmm0
    movdqu xmmword ptr [rsp + 48], xmm0
    movdqu xmmword ptr [rsp + 64], xmm0
    movdqu xmmword ptr [rsp + 80], xmm0
3:  lea rax, [r13 * 8]
    bswap rax
    mov qword ptr [rsp + 88], rax
    mov rdi, rsp
    lea rsi, [rsp + 32]
    mov edx, 1
    call lc_sha1_blocks
    xor ecx, ecx
4:  mov eax, dword ptr [rsp + rcx * 4]
    bswap eax
    mov dword ptr [r14 + rcx * 4], eax
    inc ecx
    cmp ecx, 5
    jb 4b
    mov rax, r14
    add rsp, 120
    pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret

LCFN sha1_blocks
    CPU_FLAGS
    test eax, CPU_SHA
    jnz lc_sha1_ni
    jmp lc_sha1_x64

# Round registers rotate through a..e. W is a 16-word ring at rsp.
.macro S1W i
    mov eax, dword ptr [rsp + ((\i + 13) & 15) * 4]
    xor eax, dword ptr [rsp + ((\i + 8) & 15) * 4]
    xor eax, dword ptr [rsp + ((\i + 2) & 15) * 4]
    xor eax, dword ptr [rsp + (\i & 15) * 4]
    rol eax, 1
    mov dword ptr [rsp + (\i & 15) * 4], eax
.endm
.macro S1R i, a, b, c, d, e
    .if \i < 16
    mov eax, dword ptr [rsi + \i * 4]
    bswap eax
    mov dword ptr [rsp + \i * 4], eax
    .else
    S1W \i
    .endif
    .if \i < 20
    lea \e, [\e + eax + 0x5A827999]
    mov ecx, \c
    xor ecx, \d
    and ecx, \b
    xor ecx, \d
    .elseif \i < 40
    lea \e, [\e + eax + 0x6ED9EBA1]
    mov ecx, \b
    xor ecx, \c
    xor ecx, \d
    .elseif \i < 60
    lea \e, [\e + eax - 0x70E44324]
    mov ecx, \b
    or ecx, \c
    and ecx, \d
    mov eax, \b
    and eax, \c
    or ecx, eax
    .else
    lea \e, [\e + eax - 0x359D3E2A]
    mov ecx, \b
    xor ecx, \c
    xor ecx, \d
    .endif
    add \e, ecx
    mov eax, \a
    rol eax, 5
    add \e, eax
    ror \b, 2
.endm

# (rdi = state, rsi = data, rdx = blocks)
LCFN sha1_x64
    push rbx; push rbp; push r12
    sub rsp, 64
    mov ebx, dword ptr [rdi]
    mov ebp, dword ptr [rdi + 4]
    mov r8d, dword ptr [rdi + 8]
    mov r9d, dword ptr [rdi + 12]
    mov r10d, dword ptr [rdi + 16]
1:
    .set .Li, 0
    .rept 16
    S1R .Li,     ebx, ebp, r8d, r9d, r10d
    S1R (.Li+1), r10d, ebx, ebp, r8d, r9d
    S1R (.Li+2), r9d, r10d, ebx, ebp, r8d
    S1R (.Li+3), r8d, r9d, r10d, ebx, ebp
    S1R (.Li+4), ebp, r8d, r9d, r10d, ebx
    .set .Li, .Li + 5
    .endr
    add ebx, dword ptr [rdi]
    add ebp, dword ptr [rdi + 4]
    add r8d, dword ptr [rdi + 8]
    add r9d, dword ptr [rdi + 12]
    add r10d, dword ptr [rdi + 16]
    mov dword ptr [rdi], ebx
    mov dword ptr [rdi + 4], ebp
    mov dword ptr [rdi + 8], r8d
    mov dword ptr [rdi + 12], r9d
    mov dword ptr [rdi + 16], r10d
    add rsi, 64
    dec rdx
    jnz 1b
    add rsp, 64
    pop r12; pop rbp; pop rbx
    ret

# Four rounds. e0 holds E plus the schedule, e1 receives the next E.
.macro S1N k, m0, m1, m2, m3, e0, e1
    sha1nexte \e0, \m0
    movdqa \e1, xmm0
    sha1msg2 \m1, \m0
    sha1rnds4 xmm0, \e0, \k
    sha1msg1 \m3, \m0
    pxor \m2, \m0
.endm
LCFN sha1_ni
    movdqu xmm0, xmmword ptr [rdi]
    pshufd xmm0, xmm0, 0x1B
    movd xmm1, dword ptr [rdi + 16]
    pslldq xmm1, 12
    movdqa xmm7, xmmword ptr [rip + 9f]
1:  movdqa xmm8, xmm0
    movdqa xmm9, xmm1
    movdqu xmm3, xmmword ptr [rsi]
    pshufb xmm3, xmm7
    paddd xmm1, xmm3
    movdqa xmm2, xmm0
    sha1rnds4 xmm0, xmm1, 0
    movdqu xmm4, xmmword ptr [rsi + 16]
    pshufb xmm4, xmm7
    sha1nexte xmm2, xmm4
    movdqa xmm1, xmm0
    sha1rnds4 xmm0, xmm2, 0
    sha1msg1 xmm3, xmm4
    movdqu xmm5, xmmword ptr [rsi + 32]
    pshufb xmm5, xmm7
    sha1nexte xmm1, xmm5
    movdqa xmm2, xmm0
    sha1rnds4 xmm0, xmm1, 0
    sha1msg1 xmm4, xmm5
    pxor xmm3, xmm5
    movdqu xmm6, xmmword ptr [rsi + 48]
    pshufb xmm6, xmm7
    S1N 0, xmm6, xmm3, xmm4, xmm5, xmm2, xmm1
    S1N 0, xmm3, xmm4, xmm5, xmm6, xmm1, xmm2
    S1N 1, xmm4, xmm5, xmm6, xmm3, xmm2, xmm1
    S1N 1, xmm5, xmm6, xmm3, xmm4, xmm1, xmm2
    S1N 1, xmm6, xmm3, xmm4, xmm5, xmm2, xmm1
    S1N 1, xmm3, xmm4, xmm5, xmm6, xmm1, xmm2
    S1N 1, xmm4, xmm5, xmm6, xmm3, xmm2, xmm1
    S1N 2, xmm5, xmm6, xmm3, xmm4, xmm1, xmm2
    S1N 2, xmm6, xmm3, xmm4, xmm5, xmm2, xmm1
    S1N 2, xmm3, xmm4, xmm5, xmm6, xmm1, xmm2
    S1N 2, xmm4, xmm5, xmm6, xmm3, xmm2, xmm1
    S1N 2, xmm5, xmm6, xmm3, xmm4, xmm1, xmm2
    S1N 3, xmm6, xmm3, xmm4, xmm5, xmm2, xmm1
    S1N 3, xmm3, xmm4, xmm5, xmm6, xmm1, xmm2
    S1N 3, xmm4, xmm5, xmm6, xmm3, xmm2, xmm1
    S1N 3, xmm5, xmm6, xmm3, xmm4, xmm1, xmm2
    sha1nexte xmm2, xmm6
    movdqa xmm1, xmm0
    sha1rnds4 xmm0, xmm2, 3
    sha1nexte xmm1, xmm9
    paddd xmm0, xmm8
    add rsi, 64
    dec rdx
    jnz 1b
    pshufd xmm0, xmm0, 0x1B
    movdqu xmmword ptr [rdi], xmm0
    psrldq xmm1, 12
    movd dword ptr [rdi + 16], xmm1
    ret
    .p2align 4
9:  .quad 0x08090A0B0C0D0E0F, 0x0001020304050607

# EVP_EncodeBlock(out, data, size) -> characters written, without the NUL.
# -1 for a negative size or one whose result would not fit in an i32.
LCFN EVP_EncodeBlock
    test edx, edx
    js 9f
    cmp edx, 1610612733
    ja 9f
    mov r9, rdi
    mov edx, edx
    cmp edx, 16
    jb 2f
    CPU_FLAGS
    test eax, CPU_SSSE3
    jz 2f
    movdqa xmm3, xmmword ptr [rip + 80f]
    movdqa xmm4, xmmword ptr [rip + 80f + 16]
    movdqa xmm5, xmmword ptr [rip + 80f + 32]
    movdqa xmm6, xmmword ptr [rip + 80f + 48]
    movdqa xmm7, xmmword ptr [rip + 80f + 64]
    movdqa xmm8, xmmword ptr [rip + 80f + 80]
    movdqa xmm9, xmmword ptr [rip + 80f + 96]
    movdqa xmm10, xmmword ptr [rip + 80f + 112]
1:  movdqu xmm0, xmmword ptr [rsi]          # 12 bytes used, 16 read
    pshufb xmm0, xmm3
    movdqa xmm1, xmm0
    pand xmm1, xmm4
    pmulhuw xmm1, xmm5
    pand xmm0, xmm6
    pmullw xmm0, xmm7
    por xmm0, xmm1              # sixteen 6-bit values
    movdqa xmm1, xmm0
    psubusb xmm1, xmm8          # 51
    movdqa xmm2, xmm9           # 26
    pcmpgtb xmm2, xmm0
    pand xmm2, xmmword ptr [rip + 80f + 128]
    por xmm1, xmm2
    movdqa xmm2, xmm10
    pshufb xmm2, xmm1
    paddb xmm0, xmm2
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 12
    add rdi, 16
    sub edx, 12
    cmp edx, 16
    jae 1b
2:  lea r8, [rip + 81f]
3:  cmp edx, 3
    jb 4f
    movzx eax, byte ptr [rsi]
    shl eax, 16
    movzx ecx, byte ptr [rsi + 1]
    shl ecx, 8
    or eax, ecx
    movzx ecx, byte ptr [rsi + 2]
    or eax, ecx
    mov ecx, eax
    shr ecx, 18
    movzx ecx, byte ptr [r8 + rcx]
    mov byte ptr [rdi], cl
    mov ecx, eax
    shr ecx, 12
    and ecx, 63
    movzx ecx, byte ptr [r8 + rcx]
    mov byte ptr [rdi + 1], cl
    mov ecx, eax
    shr ecx, 6
    and ecx, 63
    movzx ecx, byte ptr [r8 + rcx]
    mov byte ptr [rdi + 2], cl
    and eax, 63
    movzx eax, byte ptr [r8 + rax]
    mov byte ptr [rdi + 3], al
    add rsi, 3
    add rdi, 4
    sub edx, 3
    jmp 3b
4:  test edx, edx
    jz 6f
    movzx eax, byte ptr [rsi]
    shl eax, 8
    mov r10d, '='
    cmp edx, 1
    je 5f
    movzx ecx, byte ptr [rsi + 1]
    or eax, ecx
    mov ecx, eax
    and ecx, 15
    movzx r10d, byte ptr [r8 + rcx * 4]
5:  mov ecx, eax
    shr ecx, 10
    movzx ecx, byte ptr [r8 + rcx]
    mov byte ptr [rdi], cl
    shr eax, 4
    and eax, 63
    movzx eax, byte ptr [r8 + rax]
    mov byte ptr [rdi + 1], al
    mov byte ptr [rdi + 2], r10b
    mov byte ptr [rdi + 3], '='
    add rdi, 4
6:  mov byte ptr [rdi], 0
    mov rax, rdi
    sub rax, r9
    ret
9:  or eax, -1
    ret
    .p2align 4
80: .byte 1,0,2,1,4,3,5,4,7,6,8,7,10,9,11,10
    .fill 4, 4, 0x0FC0FC00
    .fill 4, 4, 0x04000040
    .fill 4, 4, 0x003F03F0
    .fill 4, 4, 0x01000010
    .fill 16, 1, 51
    .fill 16, 1, 26
    .byte 71, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 237, 240, 65, 0, 0
    .fill 16, 1, 13
81: .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
