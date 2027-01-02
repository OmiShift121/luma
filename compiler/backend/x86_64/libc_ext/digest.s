# compiler/backend/x86_64/libc_ext/digest.s
# SHA-1 (SHA-NI or scalar) and Base64. SHA-1 is broken for signatures; it is
# here for protocols that fix it, such as the WebSocket handshake.

    .bss
    .p2align 4
lcb_sha1md:  .skip 32           # result for SHA1(.., NULL), as in OpenSSL

LCFN SHA1
    push r12; push r13; push r14
    sub rsp, 160                # state at 0, final blocks at 32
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
    # The bytes after the last whole block, 0x80, zeros and the length in bits
    pxor xmm0, xmm0
    mov ecx, 112
2:  movups xmmword ptr [rsp + rcx + 32], xmm0
    sub ecx, 16
    jns 2b
    mov ecx, r13d
    and ecx, 63
    lea rsi, [r12 + r13]
    sub rsi, rcx
    lea rdi, [rsp + 32]
    lea edx, [rcx + 8 + 64]
    rep movsb
    mov byte ptr [rdi], 0x80
    shr edx, 6                  # one block, or two if the length does not fit
    mov dword ptr [rsp + 24], edx
    shl edx, 6
    lea rax, [r13 * 8]
    bswap rax
    mov qword ptr [rsp + rdx + 32 - 8], rax
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    shr rdx, 6
    jz 3f
    call lc_sha1_blocks
3:  mov rdi, rsp
    lea rsi, [rsp + 32]
    mov edx, dword ptr [rsp + 24]
    call lc_sha1_blocks
    xor ecx, ecx
4:  mov eax, dword ptr [rsp + rcx * 4]
    bswap eax
    mov dword ptr [r14 + rcx * 4], eax
    inc ecx
    cmp ecx, 5
    jb 4b
    mov rax, r14
    add rsp, 160
    pop r14; pop r13; pop r12
    ret

LCFN sha1_blocks
    CPU_FLAGS
    test eax, CPU_SHA
    jnz lc_sha1_ni
    jmp lc_sha1_x64

# One round: e += W + K + f(b, c, d) + (a rol 5), b = b ror 2. r8 points at W, r9d is K.
.macro S1R f, i, a, b, c, d, e
    add \e, dword ptr [r8 + \i * 4]
    add \e, r9d
    .ifc \f, choose
    mov esi, \c
    xor esi, \d
    and esi, \b
    xor esi, \d
    .endif
    .ifc \f, parity
    mov esi, \b
    xor esi, \c
    xor esi, \d
    .endif
    .ifc \f, majority
    mov esi, \b
    mov edi, \b
    xor esi, \c
    and edi, \c
    and esi, \d
    add \e, edi
    .endif
    add \e, esi
    mov edi, \a
    rol edi, 5
    add \e, edi
    ror \b, 2
.endm
# Five rounds, which return a..e to their registers, and the end of the loop
.macro S1R5 f
    S1R \f, 0, eax, ebx, ecx, edx, ebp
    S1R \f, 1, ebp, eax, ebx, ecx, edx
    S1R \f, 2, edx, ebp, eax, ebx, ecx
    S1R \f, 3, ecx, edx, ebp, eax, ebx
    S1R \f, 4, ebx, ecx, edx, ebp, eax
    add r8, 20
    cmp r8, r12
    jb 2b
    add r12, 80
.endm
# W[t..t+3] = (W[t-6] ^ W[t-16] ^ W[t-28] ^ W[t-32]) rol 2, for t >= 32. r11 points at W[t].
.macro S1W
    movaps xmm1, xmmword ptr [r11 - 32]
    shufpd xmm1, xmm0, 1
    pxor xmm1, xmmword ptr [r11 - 64]
    pxor xmm1, xmmword ptr [r11 - 112]
    pxor xmm1, xmmword ptr [r11 - 128]
    movaps xmm0, xmm1
    pslld xmm0, 2
    psrld xmm1, 30
    por xmm0, xmm1
    movaps xmmword ptr [r11], xmm0
    add r11, 16
.endm

# (rdi = state, rsi = data, rdx = blocks). Any x86-64 processor: the schedule uses SSE2.
# Each of the 16 loop rounds makes four words and then uses five. Starting with 16 words,
# the last five are ready just in time.
LCFN sha1_x64, 4
    push rbx; push rbp; push r12; push r13; push r14
    mov r10, rdi
    mov r13, rsi
    mov r14, rdx
    mov rax, rsp
    and rsp, -16
    sub rsp, 336                            # 80 words + saved rsp at [rsp + 320]
    mov qword ptr [rsp + 320], rax
1:  mov r8, rsp
    lea r11, [rsp + 64]
    # W[0..15]: the input with its bytes swapped
2:  movups xmm0, xmmword ptr [r13]
    movaps xmm1, xmm0
    psllw xmm0, 8
    psrlw xmm1, 8
    por xmm0, xmm1
    pshuflw xmm0, xmm0, 0xB1
    pshufhw xmm0, xmm0, 0xB1
    movaps xmmword ptr [r8], xmm0
    add r13, 16
    add r8, 16
    cmp r8, r11
    jne 2b
    mov r8, rsp
    lea r12, [rsp + 80]
    mov eax, dword ptr [r10]
    mov ebx, dword ptr [r10 + 4]
    mov ecx, dword ptr [r10 + 8]
    mov edx, dword ptr [r10 + 12]
    mov ebp, dword ptr [r10 + 16]
    mov r9d, 0x5A827999
    # W[t] = (W[t-3] ^ W[t-8] ^ W[t-14] ^ W[t-16]) rol 1. W[t+3] needs W[t], so add it after.
2:  movaps xmm1, xmmword ptr [r11 - 64]
    movaps xmm2, xmm1
    shufpd xmm1, xmmword ptr [r11 - 48], 1
    pxor xmm2, xmm1
    pxor xmm2, xmmword ptr [r11 - 32]
    psrldq xmm0, 4
    pxor xmm0, xmm2
    movaps xmm1, xmm0
    movaps xmm2, xmm0
    pslldq xmm2, 12
    paddd xmm0, xmm0
    psrld xmm1, 31
    movaps xmm3, xmm2
    por xmm0, xmm1
    pslld xmm2, 2
    psrld xmm3, 30
    pxor xmm0, xmm2
    pxor xmm0, xmm3
    movaps xmmword ptr [r11], xmm0
    add r11, 16
    S1R5 choose
    mov r9d, 0x6ED9EBA1
    call 8f
    mov r9d, 0x8F1BBCDC
2:  S1W
    S1R5 majority
    mov r9d, 0xCA62C1D6
    call 8f
    add dword ptr [r10], eax
    add dword ptr [r10 + 4], ebx
    add dword ptr [r10 + 8], ecx
    add dword ptr [r10 + 12], edx
    add dword ptr [r10 + 16], ebp
    dec r14
    jnz 1b
    mov rsp, qword ptr [rsp + 320]
    pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret
8:
2:  S1W
    S1R5 parity
    ret

# Twenty rounds, four in each pass. xmm0 = A to D, xmm1 = those of four rounds ago, which
# hold the next E, xmm3 to xmm6 = the next 16 words.
.macro S1N k
    .if \k
    mov ecx, 5
    .endif
2:  sha1nexte xmm1, xmm3
3:  movaps xmm2, xmm0
    sha1rnds4 xmm0, xmm1, \k
    movaps xmm1, xmm2
    sha1msg1 xmm3, xmm4
    xorps xmm3, xmm5
    sha1msg2 xmm3, xmm6
    movaps xmm2, xmm3
    movaps xmm3, xmm4
    movaps xmm4, xmm5
    movaps xmm5, xmm6
    movaps xmm6, xmm2
    dec ecx
    jnz 2b
.endm
LCFN sha1_ni, 4
    movups xmm0, xmmword ptr [rdi]
    pshufd xmm0, xmm0, 0x1B
    movd xmm1, dword ptr [rdi + 16]
    pslldq xmm1, 12
    movaps xmm7, xmmword ptr [rip + 9f]
1:  movaps xmm8, xmm0
    movaps xmm9, xmm1
    movups xmm3, xmmword ptr [rsi]
    pshufb xmm3, xmm7
    movups xmm4, xmmword ptr [rsi + 16]
    pshufb xmm4, xmm7
    movups xmm5, xmmword ptr [rsi + 32]
    pshufb xmm5, xmm7
    movups xmm6, xmmword ptr [rsi + 48]
    pshufb xmm6, xmm7
    paddd xmm1, xmm3            # the first E needs no rotation
    mov ecx, 5
    jmp 3f
    S1N 0
    S1N 1
    S1N 2
    S1N 3
    sha1nexte xmm1, xmm9
    paddd xmm0, xmm8
    add rsi, 64
    dec rdx
    jnz 1b
    pshufd xmm0, xmm0, 0x1B
    movups xmmword ptr [rdi], xmm0
    psrldq xmm1, 12
    movd dword ptr [rdi + 16], xmm1
    ret
    .p2align 4
9:  .quad 0x08090A0B0C0D0E0F, 0x0001020304050607

# EVP_EncodeBlock(out, data, size) -> characters written, without the NUL.
# -1 for a negative size or one whose result would not fit in an i32.
LCFN EVP_EncodeBlock, 4
    test edx, edx
    js 9f
    cmp edx, 1610612733
    ja 9f
    mov r9, rdi
    lea r8, [rip + 80f + 64]
    cmp edx, 16
    jb 4f
    CPU_FLAGS
    test al, CPU_SSSE3
    jz 4f
    cmp edx, 28
    jb 2f
    test al, CPU_AVX2
    jz 2f
    vbroadcasti128 ymm3, xmmword ptr [r8 - 64]
    vbroadcasti128 ymm4, xmmword ptr [r8 - 48]
    vbroadcasti128 ymm5, xmmword ptr [r8 - 32]
    vbroadcasti128 ymm6, xmmword ptr [r8 - 16]
    vbroadcasti128 ymm7, xmmword ptr [r8]
    vbroadcasti128 ymm8, xmmword ptr [r8 + 16]
    vbroadcasti128 ymm9, xmmword ptr [r8 + 32]
    vbroadcasti128 ymm10, xmmword ptr [r8 + 48]
    vbroadcasti128 ymm11, xmmword ptr [r8 + 64]
1:  vmovdqu xmm0, xmmword ptr [rsi]         # 24 bytes used, 28 read
    vinserti128 ymm0, ymm0, xmmword ptr [rsi + 12], 1
    vpshufb ymm0, ymm0, ymm3
    vpand ymm1, ymm0, ymm4
    vpmulhuw ymm1, ymm1, ymm5
    vpand ymm0, ymm0, ymm6
    vpmullw ymm0, ymm0, ymm7
    vpor ymm0, ymm0, ymm1
    vpsubusb ymm1, ymm0, ymm8
    vpcmpgtb ymm2, ymm9, ymm0
    vpand ymm2, ymm2, ymm11
    vpor ymm1, ymm1, ymm2
    vpshufb ymm2, ymm10, ymm1
    vpaddb ymm0, ymm0, ymm2
    vmovdqu ymmword ptr [rdi], ymm0
    add rsi, 24
    add rdi, 32
    sub edx, 24
    cmp edx, 28
    jae 1b
    vzeroupper
    cmp edx, 16
    jb 4f
2:  movaps xmm3, xmmword ptr [r8 - 64]
    movaps xmm4, xmmword ptr [r8 - 48]
    movaps xmm5, xmmword ptr [r8 - 32]
    movaps xmm6, xmmword ptr [r8 - 16]
    movaps xmm7, xmmword ptr [r8]
3:  movups xmm0, xmmword ptr [rsi]          # 12 bytes used, 16 read
    pshufb xmm0, xmm3
    movaps xmm1, xmm0
    pand xmm1, xmm4
    pmulhuw xmm1, xmm5
    pand xmm0, xmm6
    pmullw xmm0, xmm7
    por xmm0, xmm1              # sixteen 6-bit values
    movaps xmm1, xmm0
    psubusb xmm1, xmmword ptr [r8 + 16]     # 51
    movaps xmm2, xmmword ptr [r8 + 32]      # 26
    pcmpgtb xmm2, xmm0
    pand xmm2, xmmword ptr [r8 + 64]
    por xmm1, xmm2
    movaps xmm2, xmmword ptr [r8 + 48]
    pshufb xmm2, xmm1
    paddb xmm0, xmm2
    movups xmmword ptr [rdi], xmm0
    add rsi, 12
    add rdi, 16
    sub edx, 12
    cmp edx, 16
    jae 3b
4:  test edx, edx
    jz 8f
5:  movzx eax, byte ptr [rsi]   # up to three bytes
    shl eax, 16
    cmp edx, 2
    jb 6f
    mov ah, byte ptr [rsi + 1]
    je 6f
    mov al, byte ptr [rsi + 2]
6:  mov ecx, 3
7:  mov r10d, eax
    and r10d, 63
    movzx r10d, byte ptr [r8 + r10 + 80]
    mov byte ptr [rdi + rcx], r10b
    shr eax, 6
    dec ecx
    jns 7b
    add rsi, 3
    add rdi, 4
    sub edx, 3
    ja 5b
    je 8f
    mov byte ptr [rdi - 1], '='
    cmp edx, -2
    jne 8f
    mov byte ptr [rdi - 2], '='
8:  mov byte ptr [rdi], 0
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
    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
