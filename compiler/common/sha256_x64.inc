# sys_sha256_blocks(rdi=state, rsi=data, rdx=blocks, rcx=round constants) -> eax=1,
# or 0 with nothing done if this computer has no SHA instructions. For code signatures.
SEC_BSS
sha256_cpu:     .zero 4                     # 0 = not asked yet, 1 = no, 2 = yes

SEC_TEXT
.global sys_sha256_blocks
sys_sha256_blocks:
    push rbx
    mov r8, rcx
    mov r9, rdx
    mov eax, dword ptr [rip + sha256_cpu]
    test eax, eax
    jnz 2f
    xor r10d, r10d
    cpuid                                   # eax = 0: highest leaf
    cmp eax, 7
    jb 1f
    mov eax, 1
    cpuid
    bt ecx, 19                              # SSE4.1
    jnc 1f
    mov eax, 7
    xor ecx, ecx
    cpuid
    bt ebx, 29                              # SHA
    jnc 1f
    inc r10d
1:  lea eax, [r10 + 1]
    mov dword ptr [rip + sha256_cpu], eax
2:  dec eax
    jz 9f

    movdqu xmm1, xmmword ptr [rdi]
    movdqu xmm2, xmmword ptr [rdi + 16]
    pshufd xmm1, xmm1, 0xB1
    pshufd xmm2, xmm2, 0x1B
    movdqa xmm7, xmm1
    palignr xmm1, xmm2, 8                   # ABEF
    pblendw xmm2, xmm7, 0xF0                # CDGH
    movdqu xmm10, xmmword ptr [rip + sha256_swap]
3:  test r9, r9
    jz 8f
    movdqa xmm8, xmm1
    movdqa xmm9, xmm2
    movdqu xmm3, xmmword ptr [rsi]
    movdqu xmm4, xmmword ptr [rsi + 16]
    movdqu xmm5, xmmword ptr [rsi + 32]
    movdqu xmm6, xmmword ptr [rsi + 48]
    .irp m, xmm3, xmm4, xmm5, xmm6
    pshufb \m, xmm10
    .endr
    xor ecx, ecx
4:  movdqu xmm0, xmmword ptr [r8 + rcx]     # four rounds with the words in xmm3
    paddd xmm0, xmm3
    sha256rnds2 xmm2, xmm1
    pshufd xmm0, xmm0, 0x0E
    sha256rnds2 xmm1, xmm2
    # the next four words, then xmm3 .. xmm6 move on by one
    sha256msg1 xmm3, xmm4
    movdqa xmm7, xmm6
    palignr xmm7, xmm5, 4
    paddd xmm3, xmm7
    sha256msg2 xmm3, xmm6
    movdqa xmm7, xmm3
    movdqa xmm3, xmm4
    movdqa xmm4, xmm5
    movdqa xmm5, xmm6
    movdqa xmm6, xmm7
    add ecx, 16
    cmp ecx, 256
    jb 4b
    paddd xmm1, xmm8
    paddd xmm2, xmm9
    add rsi, 64
    dec r9
    jmp 3b
8:  pshufd xmm1, xmm1, 0x1B
    pshufd xmm2, xmm2, 0xB1
    movdqa xmm7, xmm1
    pblendw xmm1, xmm2, 0xF0
    palignr xmm2, xmm7, 8
    movdqu xmmword ptr [rdi], xmm1
    movdqu xmmword ptr [rdi + 16], xmm2
    mov eax, 1
9:  pop rbx
    ret

SEC_RODATA
sha256_swap:    .byte 3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12
SEC_TEXT
