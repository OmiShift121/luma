# compiler/backend/x86_64/prod_ext/blake2b.s
# 100% Pure x86_64 Assembly: BLAKE2b-512 (unkeyed, RFC 7693).
#   xpe_blake2b_raw(rdi=in, rsi=len, rdx=out64)

xpe_blake2b_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 192                      # [0..63]=h, [64..191]=final block
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor r14d, r14d                    # total bytes processed
    lea rsi, [rip + .Lb2x_iv]
    mov rdi, rsp; mov edx, 64; call xpe_memcpy
    mov rax, 0x01010040
    xor qword ptr [rsp], rax
.Lb2x_loop:
    cmp r12, 128
    jbe .Lb2x_tail
    mov rdi, rsp
    mov rsi, rbx
    lea rdx, [r14 + 128]
    xor ecx, ecx
    call xpe_blake2b_comp
    add rbx, 128
    sub r12, 128
    add r14, 128
    jmp .Lb2x_loop
.Lb2x_tail:
    lea rdi, [rsp + 64]; xor esi, esi; mov edx, 128; call xpe_memset
    lea rdi, [rsp + 64]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    add r14, r12
    mov rdi, rsp
    lea rsi, [rsp + 64]
    mov rdx, r14
    mov ecx, 1
    call xpe_blake2b_comp
    mov rax, qword ptr [rsp + 0]; mov qword ptr [r13 + 0], rax
    mov rax, qword ptr [rsp + 8]; mov qword ptr [r13 + 8], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [r13 + 16], rax
    mov rax, qword ptr [rsp + 24]; mov qword ptr [r13 + 24], rax
    mov rax, qword ptr [rsp + 32]; mov qword ptr [r13 + 32], rax
    mov rax, qword ptr [rsp + 40]; mov qword ptr [r13 + 40], rax
    mov rax, qword ptr [rsp + 48]; mov qword ptr [r13 + 48], rax
    mov rax, qword ptr [rsp + 56]; mov qword ptr [r13 + 56], rax
    add rsp, 192
    pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

# xpe_blake2b_comp(rdi=h64, rsi=m128, rdx=t, rcx=last)
xpe_blake2b_comp:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 128                      # v[16]
    mov rbx, rdi
    mov r12, rsi
    mov r13, rcx
    mov rax, qword ptr [rbx + 0]; mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rbx + 8]; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rbx + 16]; mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rbx + 24]; mov qword ptr [rsp + 24], rax
    mov rax, qword ptr [rbx + 32]; mov qword ptr [rsp + 32], rax
    mov rax, qword ptr [rbx + 40]; mov qword ptr [rsp + 40], rax
    mov rax, qword ptr [rbx + 48]; mov qword ptr [rsp + 48], rax
    mov rax, qword ptr [rbx + 56]; mov qword ptr [rsp + 56], rax
    lea rax, [rip + .Lb2x_iv]
    mov rcx, qword ptr [rax + 0]; mov qword ptr [rsp + 64], rcx
    mov rcx, qword ptr [rax + 8]; mov qword ptr [rsp + 72], rcx
    mov rcx, qword ptr [rax + 16]; mov qword ptr [rsp + 80], rcx
    mov rcx, qword ptr [rax + 24]; mov qword ptr [rsp + 88], rcx
    mov rcx, qword ptr [rax + 32]; mov qword ptr [rsp + 96], rcx
    mov rcx, qword ptr [rax + 40]; mov qword ptr [rsp + 104], rcx
    mov rcx, qword ptr [rax + 48]; mov qword ptr [rsp + 112], rcx
    mov rcx, qword ptr [rax + 56]; mov qword ptr [rsp + 120], rcx
    xor qword ptr [rsp + 96], rdx     # v12 ^= t (low 64 bits)
    test r13, r13
    jz .Lb2x_nolast
    not qword ptr [rsp + 112]         # v14 ^= ~0 when last
.Lb2x_nolast:
    # round 0 G(0,4,8,12) m[0],m[1]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 0 G(1,5,9,13) m[2],m[3]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 0 G(2,6,10,14) m[4],m[5]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 0 G(3,7,11,15) m[6],m[7]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 0 G(0,5,10,15) m[8],m[9]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 0 G(1,6,11,12) m[10],m[11]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 0 G(2,7,8,13) m[12],m[13]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 0 G(3,4,9,14) m[14],m[15]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 1 G(0,4,8,12) m[14],m[10]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 1 G(1,5,9,13) m[4],m[8]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 1 G(2,6,10,14) m[9],m[15]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 1 G(3,7,11,15) m[13],m[6]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 1 G(0,5,10,15) m[1],m[12]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 1 G(1,6,11,12) m[0],m[2]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 1 G(2,7,8,13) m[11],m[7]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 1 G(3,4,9,14) m[5],m[3]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 2 G(0,4,8,12) m[11],m[8]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 2 G(1,5,9,13) m[12],m[0]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 2 G(2,6,10,14) m[5],m[2]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 2 G(3,7,11,15) m[15],m[13]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 2 G(0,5,10,15) m[10],m[14]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 2 G(1,6,11,12) m[3],m[6]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 2 G(2,7,8,13) m[7],m[1]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 2 G(3,4,9,14) m[9],m[4]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 3 G(0,4,8,12) m[7],m[9]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 3 G(1,5,9,13) m[3],m[1]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 3 G(2,6,10,14) m[13],m[12]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 3 G(3,7,11,15) m[11],m[14]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 3 G(0,5,10,15) m[2],m[6]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 3 G(1,6,11,12) m[5],m[10]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 3 G(2,7,8,13) m[4],m[0]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 3 G(3,4,9,14) m[15],m[8]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 4 G(0,4,8,12) m[9],m[0]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 4 G(1,5,9,13) m[5],m[7]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 4 G(2,6,10,14) m[2],m[4]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 4 G(3,7,11,15) m[10],m[15]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 4 G(0,5,10,15) m[14],m[1]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 4 G(1,6,11,12) m[11],m[12]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 4 G(2,7,8,13) m[6],m[8]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 4 G(3,4,9,14) m[3],m[13]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 5 G(0,4,8,12) m[2],m[12]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 5 G(1,5,9,13) m[6],m[10]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 5 G(2,6,10,14) m[0],m[11]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 5 G(3,7,11,15) m[8],m[3]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 5 G(0,5,10,15) m[4],m[13]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 5 G(1,6,11,12) m[7],m[5]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 5 G(2,7,8,13) m[15],m[14]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 5 G(3,4,9,14) m[1],m[9]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 6 G(0,4,8,12) m[12],m[5]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 6 G(1,5,9,13) m[1],m[15]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 6 G(2,6,10,14) m[14],m[13]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 6 G(3,7,11,15) m[4],m[10]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 6 G(0,5,10,15) m[0],m[7]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 6 G(1,6,11,12) m[6],m[3]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 6 G(2,7,8,13) m[9],m[2]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 6 G(3,4,9,14) m[8],m[11]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 7 G(0,4,8,12) m[13],m[11]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 7 G(1,5,9,13) m[7],m[14]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 7 G(2,6,10,14) m[12],m[1]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 7 G(3,7,11,15) m[3],m[9]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 7 G(0,5,10,15) m[5],m[0]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 7 G(1,6,11,12) m[15],m[4]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 7 G(2,7,8,13) m[8],m[6]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 7 G(3,4,9,14) m[2],m[10]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 8 G(0,4,8,12) m[6],m[15]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 8 G(1,5,9,13) m[14],m[9]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 8 G(2,6,10,14) m[11],m[3]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 8 G(3,7,11,15) m[0],m[8]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 8 G(0,5,10,15) m[12],m[2]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 8 G(1,6,11,12) m[13],m[7]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 8 G(2,7,8,13) m[1],m[4]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 8 G(3,4,9,14) m[10],m[5]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 9 G(0,4,8,12) m[10],m[2]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 9 G(1,5,9,13) m[8],m[4]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 9 G(2,6,10,14) m[7],m[6]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 9 G(3,7,11,15) m[1],m[5]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 9 G(0,5,10,15) m[15],m[11]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 9 G(1,6,11,12) m[9],m[14]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 9 G(2,7,8,13) m[3],m[12]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 9 G(3,4,9,14) m[13],m[0]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 10 G(0,4,8,12) m[0],m[1]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 10 G(1,5,9,13) m[2],m[3]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 10 G(2,6,10,14) m[4],m[5]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 10 G(3,7,11,15) m[6],m[7]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 10 G(0,5,10,15) m[8],m[9]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 10 G(1,6,11,12) m[10],m[11]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 10 G(2,7,8,13) m[12],m[13]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 10 G(3,4,9,14) m[14],m[15]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 11 G(0,4,8,12) m[14],m[10]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 112]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 80]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    # round 11 G(1,5,9,13) m[4],m[8]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 32]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 64]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 11 G(2,6,10,14) m[9],m[15]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 72]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 120]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 11 G(3,7,11,15) m[13],m[6]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 104]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 48]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 11 G(0,5,10,15) m[1],m[12]
    mov r8, qword ptr [rsp + 0]; add r8, qword ptr [rsp + 40]; add r8, qword ptr [r12 + 8]; mov qword ptr [rsp + 0], r8
    mov r9, qword ptr [rsp + 120]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 120], r9
    mov r10, qword ptr [rsp + 80]; add r10, r9; mov qword ptr [rsp + 80], r10
    mov r11, qword ptr [rsp + 40]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 40], r11
    add r8, r11; add r8, qword ptr [r12 + 96]; mov qword ptr [rsp + 0], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 120], r9
    add r10, r9; mov qword ptr [rsp + 80], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 40], r11
    # round 11 G(1,6,11,12) m[0],m[2]
    mov r8, qword ptr [rsp + 8]; add r8, qword ptr [rsp + 48]; add r8, qword ptr [r12 + 0]; mov qword ptr [rsp + 8], r8
    mov r9, qword ptr [rsp + 96]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 96], r9
    mov r10, qword ptr [rsp + 88]; add r10, r9; mov qword ptr [rsp + 88], r10
    mov r11, qword ptr [rsp + 48]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 48], r11
    add r8, r11; add r8, qword ptr [r12 + 16]; mov qword ptr [rsp + 8], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 96], r9
    add r10, r9; mov qword ptr [rsp + 88], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 48], r11
    # round 11 G(2,7,8,13) m[11],m[7]
    mov r8, qword ptr [rsp + 16]; add r8, qword ptr [rsp + 56]; add r8, qword ptr [r12 + 88]; mov qword ptr [rsp + 16], r8
    mov r9, qword ptr [rsp + 104]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 104], r9
    mov r10, qword ptr [rsp + 64]; add r10, r9; mov qword ptr [rsp + 64], r10
    mov r11, qword ptr [rsp + 56]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 56], r11
    add r8, r11; add r8, qword ptr [r12 + 56]; mov qword ptr [rsp + 16], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 104], r9
    add r10, r9; mov qword ptr [rsp + 64], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 56], r11
    # round 11 G(3,4,9,14) m[5],m[3]
    mov r8, qword ptr [rsp + 24]; add r8, qword ptr [rsp + 32]; add r8, qword ptr [r12 + 40]; mov qword ptr [rsp + 24], r8
    mov r9, qword ptr [rsp + 112]; xor r9, r8; ror r9, 32; mov qword ptr [rsp + 112], r9
    mov r10, qword ptr [rsp + 72]; add r10, r9; mov qword ptr [rsp + 72], r10
    mov r11, qword ptr [rsp + 32]; xor r11, r10; ror r11, 24; mov qword ptr [rsp + 32], r11
    add r8, r11; add r8, qword ptr [r12 + 24]; mov qword ptr [rsp + 24], r8
    xor r9, r8; ror r9, 16; mov qword ptr [rsp + 112], r9
    add r10, r9; mov qword ptr [rsp + 72], r10
    xor r11, r10; ror r11, 63; mov qword ptr [rsp + 32], r11
    mov rax, qword ptr [rsp + 0]; xor rax, qword ptr [rsp + 64]; xor qword ptr [rbx + 0], rax
    mov rax, qword ptr [rsp + 8]; xor rax, qword ptr [rsp + 72]; xor qword ptr [rbx + 8], rax
    mov rax, qword ptr [rsp + 16]; xor rax, qword ptr [rsp + 80]; xor qword ptr [rbx + 16], rax
    mov rax, qword ptr [rsp + 24]; xor rax, qword ptr [rsp + 88]; xor qword ptr [rbx + 24], rax
    mov rax, qword ptr [rsp + 32]; xor rax, qword ptr [rsp + 96]; xor qword ptr [rbx + 32], rax
    mov rax, qword ptr [rsp + 40]; xor rax, qword ptr [rsp + 104]; xor qword ptr [rbx + 40], rax
    mov rax, qword ptr [rsp + 48]; xor rax, qword ptr [rsp + 112]; xor qword ptr [rbx + 48], rax
    mov rax, qword ptr [rsp + 56]; xor rax, qword ptr [rsp + 120]; xor qword ptr [rbx + 56], rax
    add rsp, 128
    pop r13; pop r12; pop rbx; pop rbp
    ret

.p2align 4
.Lb2x_iv:
    .quad 0x6a09e667f3bcc908, 0xbb67ae8584caa73b
    .quad 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1
    .quad 0x510e527fade682d1, 0x9b05688c2b3e6c1f
    .quad 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179

# ============================================================================
# Op 59: crypto.blake2b(s) -> 128-char hex (BLAKE2b-512)
# ============================================================================
.Lxpe_op_blake2b:
    sub rsp, 64
    mov rdi, qword ptr [r12 + 0]
    call xpe_strlen
    mov rsi, rax
    mov rdi, qword ptr [r12 + 0]
    mov rdx, rsp
    call xpe_blake2b_raw
    mov rdi, rsp
    mov esi, 64
    call xpe_bytes_to_hex
    add rsp, 64
    jmp .Lxpe_ret

