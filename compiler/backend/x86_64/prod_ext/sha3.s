# compiler/backend/x86_64/prod_ext/sha3.s
# 100% Pure x86_64 Assembly: FIPS 202 SHA3-256 / SHA3-512 (Keccak-f[1600] sponge).
#   xpe_sha3_raw(rdi=in, rsi=len, rdx=out, ecx=outlen)   outlen = 32 or 64

xpe_sha3_raw:
    push rbp; push rbx; push r12; push r13; push r14; push r15
    sub rsp, 352                      # [rsp..199]=state, [rsp+208..351]=tail block
    mov rbx, rdi                      # input
    mov r12, rsi                      # remaining bytes
    mov r13, rdx                      # output
    mov r14d, ecx                     # outlen
    mov r15d, 200
    lea eax, [rcx + rcx]
    sub r15d, eax                     # rate = 200 - 2*outlen (136 or 72)
    lea rdi, [rsp]; xor esi, esi; mov edx, 200; call xpe_memset
.Lsh3_full:
    cmp r12, r15
    jb .Lsh3_tail
    xor ecx, ecx
1:  mov rax, qword ptr [rbx + rcx*8]
    xor qword ptr [rsp + rcx*8], rax
    inc ecx
    mov edx, r15d; shr edx, 3
    cmp ecx, edx
    jb 1b
    mov rdi, rsp; call xpe_keccakf
    add rbx, r15; sub r12, r15
    jmp .Lsh3_full
.Lsh3_tail:
    lea rdi, [rsp + 208]; xor esi, esi; mov edx, r15d; call xpe_memset
    lea rdi, [rsp + 208]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    lea rax, [rsp + 208]
    mov byte ptr [rax + r12], 0x06
    lea rcx, [r15 - 1]
    or byte ptr [rax + rcx], 0x80
    xor ecx, ecx
2:  mov rdx, qword ptr [rax + rcx*8]
    xor qword ptr [rsp + rcx*8], rdx
    inc ecx
    mov edx, r15d; shr edx, 3
    cmp ecx, edx
    jb 2b
    mov rdi, rsp; call xpe_keccakf
    xor ecx, ecx
3:  mov rax, qword ptr [rsp + rcx*8]
    mov qword ptr [r13 + rcx*8], rax
    inc ecx
    mov edx, r14d; shr edx, 3
    cmp ecx, edx
    jb 3b
    add rsp, 352
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

# xpe_keccakf(rdi = state[25] u64)
xpe_keccakf:
    push rbx; push rbp; push r12; push r14
    sub rsp, 200                      # B[25]
    mov rbx, rdi
    lea rbp, [rip + .Lxk_rc]
    mov r14d, 24
.Lxk_round:
    mov rax, qword ptr [rbx + 0]; xor rax, qword ptr [rbx + 40]; xor rax, qword ptr [rbx + 80]; xor rax, qword ptr [rbx + 120]; xor rax, qword ptr [rbx + 160]
    mov rcx, qword ptr [rbx + 8]; xor rcx, qword ptr [rbx + 48]; xor rcx, qword ptr [rbx + 88]; xor rcx, qword ptr [rbx + 128]; xor rcx, qword ptr [rbx + 168]
    mov rdx, qword ptr [rbx + 16]; xor rdx, qword ptr [rbx + 56]; xor rdx, qword ptr [rbx + 96]; xor rdx, qword ptr [rbx + 136]; xor rdx, qword ptr [rbx + 176]
    mov rsi, qword ptr [rbx + 24]; xor rsi, qword ptr [rbx + 64]; xor rsi, qword ptr [rbx + 104]; xor rsi, qword ptr [rbx + 144]; xor rsi, qword ptr [rbx + 184]
    mov rdi, qword ptr [rbx + 32]; xor rdi, qword ptr [rbx + 72]; xor rdi, qword ptr [rbx + 112]; xor rdi, qword ptr [rbx + 152]; xor rdi, qword ptr [rbx + 192]
    mov r8, rcx; rol r8, 1; xor r8, rdi
    xor qword ptr [rbx + 0], r8; xor qword ptr [rbx + 40], r8; xor qword ptr [rbx + 80], r8; xor qword ptr [rbx + 120], r8; xor qword ptr [rbx + 160], r8
    mov r8, rdx; rol r8, 1; xor r8, rax
    xor qword ptr [rbx + 8], r8; xor qword ptr [rbx + 48], r8; xor qword ptr [rbx + 88], r8; xor qword ptr [rbx + 128], r8; xor qword ptr [rbx + 168], r8
    mov r8, rsi; rol r8, 1; xor r8, rcx
    xor qword ptr [rbx + 16], r8; xor qword ptr [rbx + 56], r8; xor qword ptr [rbx + 96], r8; xor qword ptr [rbx + 136], r8; xor qword ptr [rbx + 176], r8
    mov r8, rdi; rol r8, 1; xor r8, rdx
    xor qword ptr [rbx + 24], r8; xor qword ptr [rbx + 64], r8; xor qword ptr [rbx + 104], r8; xor qword ptr [rbx + 144], r8; xor qword ptr [rbx + 184], r8
    mov r8, rax; rol r8, 1; xor r8, rsi
    xor qword ptr [rbx + 32], r8; xor qword ptr [rbx + 72], r8; xor qword ptr [rbx + 112], r8; xor qword ptr [rbx + 152], r8; xor qword ptr [rbx + 192], r8
    mov rax, qword ptr [rbx + 0]; mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rbx + 8]; rol rax, 1; mov qword ptr [rsp + 80], rax
    mov rax, qword ptr [rbx + 16]; rol rax, 62; mov qword ptr [rsp + 160], rax
    mov rax, qword ptr [rbx + 24]; rol rax, 28; mov qword ptr [rsp + 40], rax
    mov rax, qword ptr [rbx + 32]; rol rax, 27; mov qword ptr [rsp + 120], rax
    mov rax, qword ptr [rbx + 40]; rol rax, 36; mov qword ptr [rsp + 128], rax
    mov rax, qword ptr [rbx + 48]; rol rax, 44; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rbx + 56]; rol rax, 6; mov qword ptr [rsp + 88], rax
    mov rax, qword ptr [rbx + 64]; rol rax, 55; mov qword ptr [rsp + 168], rax
    mov rax, qword ptr [rbx + 72]; rol rax, 20; mov qword ptr [rsp + 48], rax
    mov rax, qword ptr [rbx + 80]; rol rax, 3; mov qword ptr [rsp + 56], rax
    mov rax, qword ptr [rbx + 88]; rol rax, 10; mov qword ptr [rsp + 136], rax
    mov rax, qword ptr [rbx + 96]; rol rax, 43; mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rbx + 104]; rol rax, 25; mov qword ptr [rsp + 96], rax
    mov rax, qword ptr [rbx + 112]; rol rax, 39; mov qword ptr [rsp + 176], rax
    mov rax, qword ptr [rbx + 120]; rol rax, 41; mov qword ptr [rsp + 184], rax
    mov rax, qword ptr [rbx + 128]; rol rax, 45; mov qword ptr [rsp + 64], rax
    mov rax, qword ptr [rbx + 136]; rol rax, 15; mov qword ptr [rsp + 144], rax
    mov rax, qword ptr [rbx + 144]; rol rax, 21; mov qword ptr [rsp + 24], rax
    mov rax, qword ptr [rbx + 152]; rol rax, 8; mov qword ptr [rsp + 104], rax
    mov rax, qword ptr [rbx + 160]; rol rax, 18; mov qword ptr [rsp + 112], rax
    mov rax, qword ptr [rbx + 168]; rol rax, 2; mov qword ptr [rsp + 192], rax
    mov rax, qword ptr [rbx + 176]; rol rax, 61; mov qword ptr [rsp + 72], rax
    mov rax, qword ptr [rbx + 184]; rol rax, 56; mov qword ptr [rsp + 152], rax
    mov rax, qword ptr [rbx + 192]; rol rax, 14; mov qword ptr [rsp + 32], rax
    mov rax, qword ptr [rsp + 0]
    mov rcx, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp + 16]
    mov rsi, qword ptr [rsp + 24]
    mov rdi, qword ptr [rsp + 32]
    mov r8, rcx; not r8; and r8, rdx; xor r8, rax; mov qword ptr [rbx + 0], r8
    mov r8, rdx; not r8; and r8, rsi; xor r8, rcx; mov qword ptr [rbx + 8], r8
    mov r8, rsi; not r8; and r8, rdi; xor r8, rdx; mov qword ptr [rbx + 16], r8
    mov r8, rdi; not r8; and r8, rax; xor r8, rsi; mov qword ptr [rbx + 24], r8
    mov r8, rax; not r8; and r8, rcx; xor r8, rdi; mov qword ptr [rbx + 32], r8
    mov rax, qword ptr [rsp + 40]
    mov rcx, qword ptr [rsp + 48]
    mov rdx, qword ptr [rsp + 56]
    mov rsi, qword ptr [rsp + 64]
    mov rdi, qword ptr [rsp + 72]
    mov r8, rcx; not r8; and r8, rdx; xor r8, rax; mov qword ptr [rbx + 40], r8
    mov r8, rdx; not r8; and r8, rsi; xor r8, rcx; mov qword ptr [rbx + 48], r8
    mov r8, rsi; not r8; and r8, rdi; xor r8, rdx; mov qword ptr [rbx + 56], r8
    mov r8, rdi; not r8; and r8, rax; xor r8, rsi; mov qword ptr [rbx + 64], r8
    mov r8, rax; not r8; and r8, rcx; xor r8, rdi; mov qword ptr [rbx + 72], r8
    mov rax, qword ptr [rsp + 80]
    mov rcx, qword ptr [rsp + 88]
    mov rdx, qword ptr [rsp + 96]
    mov rsi, qword ptr [rsp + 104]
    mov rdi, qword ptr [rsp + 112]
    mov r8, rcx; not r8; and r8, rdx; xor r8, rax; mov qword ptr [rbx + 80], r8
    mov r8, rdx; not r8; and r8, rsi; xor r8, rcx; mov qword ptr [rbx + 88], r8
    mov r8, rsi; not r8; and r8, rdi; xor r8, rdx; mov qword ptr [rbx + 96], r8
    mov r8, rdi; not r8; and r8, rax; xor r8, rsi; mov qword ptr [rbx + 104], r8
    mov r8, rax; not r8; and r8, rcx; xor r8, rdi; mov qword ptr [rbx + 112], r8
    mov rax, qword ptr [rsp + 120]
    mov rcx, qword ptr [rsp + 128]
    mov rdx, qword ptr [rsp + 136]
    mov rsi, qword ptr [rsp + 144]
    mov rdi, qword ptr [rsp + 152]
    mov r8, rcx; not r8; and r8, rdx; xor r8, rax; mov qword ptr [rbx + 120], r8
    mov r8, rdx; not r8; and r8, rsi; xor r8, rcx; mov qword ptr [rbx + 128], r8
    mov r8, rsi; not r8; and r8, rdi; xor r8, rdx; mov qword ptr [rbx + 136], r8
    mov r8, rdi; not r8; and r8, rax; xor r8, rsi; mov qword ptr [rbx + 144], r8
    mov r8, rax; not r8; and r8, rcx; xor r8, rdi; mov qword ptr [rbx + 152], r8
    mov rax, qword ptr [rsp + 160]
    mov rcx, qword ptr [rsp + 168]
    mov rdx, qword ptr [rsp + 176]
    mov rsi, qword ptr [rsp + 184]
    mov rdi, qword ptr [rsp + 192]
    mov r8, rcx; not r8; and r8, rdx; xor r8, rax; mov qword ptr [rbx + 160], r8
    mov r8, rdx; not r8; and r8, rsi; xor r8, rcx; mov qword ptr [rbx + 168], r8
    mov r8, rsi; not r8; and r8, rdi; xor r8, rdx; mov qword ptr [rbx + 176], r8
    mov r8, rdi; not r8; and r8, rax; xor r8, rsi; mov qword ptr [rbx + 184], r8
    mov r8, rax; not r8; and r8, rcx; xor r8, rdi; mov qword ptr [rbx + 192], r8
    mov rax, qword ptr [rbp]
    xor qword ptr [rbx], rax
    add rbp, 8
    dec r14d
    jnz .Lxk_round
    add rsp, 200
    pop r14; pop r12; pop rbp; pop rbx
    ret

.p2align 4
.Lxk_rc:
    .quad 0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000
    .quad 0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009
    .quad 0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a
    .quad 0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003
    .quad 0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a
    .quad 0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008

# ============================================================================
# Op 57: crypto.sha3_256(s) -> 64-char hex ; Op 58: crypto.sha3_512(s) -> 128-char hex
# ============================================================================
.Lxpe_op_sha3_256:
    sub rsp, 32
    mov rdi, qword ptr [r12 + 0]
    call xpe_strlen
    mov rsi, rax
    mov rdi, qword ptr [r12 + 0]
    mov rdx, rsp
    mov ecx, 32
    call xpe_sha3_raw
    mov rdi, rsp
    mov esi, 32
    call xpe_bytes_to_hex
    add rsp, 32
    jmp .Lxpe_ret

.Lxpe_op_sha3_512:
    sub rsp, 64
    mov rdi, qword ptr [r12 + 0]
    call xpe_strlen
    mov rsi, rax
    mov rdi, qword ptr [r12 + 0]
    mov rdx, rsp
    mov ecx, 64
    call xpe_sha3_raw
    mov rdi, rsp
    mov esi, 64
    call xpe_bytes_to_hex
    add rsp, 64
    jmp .Lxpe_ret
