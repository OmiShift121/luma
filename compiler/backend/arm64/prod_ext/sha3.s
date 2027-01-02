// compiler/backend/arm64/prod_ext/sha3.s
// 100% Pure ARM64 Assembly: FIPS 202 SHA3-256 / SHA3-512 (Keccak-f[1600] sponge).
// NOTE: one instruction per line; ARM assemblers treat ';' as a comment.
//   pe_sha3_raw(x0=in, x1=len, x2=out, w3=outlen)   outlen = 32 or 64

pe_sha3_raw:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    sub sp, sp, #352                  // [sp..199]=state, [sp+208..351]=tail block
    mov x19, x0                      // input
    mov x20, x1                      // remaining bytes
    mov x21, x2                      // output
    mov x22, x3                      // outlen
    mov x23, #200
    add x9, x3, x3
    sub x23, x23, x9                 // rate = 200 - 2*outlen (136 or 72)
    mov x0, sp
    mov w1, #0
    mov x2, #200
    bl pe_memset
.Lsh3_full:
    cmp x20, x23
    b.lo .Lsh3_tail
    lsr x9, x23, #3
    mov x10, #0
1:  ldr x11, [x19, x10, lsl #3]
    ldr x12, [sp, x10, lsl #3]
    eor x12, x12, x11
    str x12, [sp, x10, lsl #3]
    add x10, x10, #1
    cmp x10, x9
    b.lo 1b
    mov x0, sp
    bl pe_keccakf
    add x19, x19, x23
    sub x20, x20, x23
    b .Lsh3_full
.Lsh3_tail:
    add x0, sp, #208
    mov w1, #0
    mov x2, x23
    bl pe_memset
    add x0, sp, #208
    mov x1, x19
    mov x2, x20
    bl pe_memcpy
    add x9, sp, #208
    mov w10, #0x06
    strb w10, [x9, x20]
    sub x11, x23, #1
    ldrb w10, [x9, x11]
    orr w10, w10, #0x80
    strb w10, [x9, x11]
    lsr x11, x23, #3
    mov x10, #0
2:  ldr x12, [x9, x10, lsl #3]
    ldr x13, [sp, x10, lsl #3]
    eor x13, x13, x12
    str x13, [sp, x10, lsl #3]
    add x10, x10, #1
    cmp x10, x11
    b.lo 2b
    mov x0, sp
    bl pe_keccakf
    lsr x11, x22, #3
    mov x10, #0
3:  ldr x12, [sp, x10, lsl #3]
    str x12, [x21, x10, lsl #3]
    add x10, x10, #1
    cmp x10, x11
    b.lo 3b
    add sp, sp, #352
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// pe_keccakf(x0 = state[25] u64)
pe_keccakf:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    sub sp, sp, #208                  // B[25]
    mov x19, x0                      // state
    adr x20, .Lak_rc                 // round constants
    mov w21, #24
.Lak_round:
    // theta
    ldr x0, [x19, #0]
    ldr x5, [x19, #40]
    eor x0, x0, x5
    ldr x5, [x19, #80]
    eor x0, x0, x5
    ldr x5, [x19, #120]
    eor x0, x0, x5
    ldr x5, [x19, #160]
    eor x0, x0, x5
    ldr x1, [x19, #8]
    ldr x5, [x19, #48]
    eor x1, x1, x5
    ldr x5, [x19, #88]
    eor x1, x1, x5
    ldr x5, [x19, #128]
    eor x1, x1, x5
    ldr x5, [x19, #168]
    eor x1, x1, x5
    ldr x2, [x19, #16]
    ldr x5, [x19, #56]
    eor x2, x2, x5
    ldr x5, [x19, #96]
    eor x2, x2, x5
    ldr x5, [x19, #136]
    eor x2, x2, x5
    ldr x5, [x19, #176]
    eor x2, x2, x5
    ldr x3, [x19, #24]
    ldr x5, [x19, #64]
    eor x3, x3, x5
    ldr x5, [x19, #104]
    eor x3, x3, x5
    ldr x5, [x19, #144]
    eor x3, x3, x5
    ldr x5, [x19, #184]
    eor x3, x3, x5
    ldr x4, [x19, #32]
    ldr x5, [x19, #72]
    eor x4, x4, x5
    ldr x5, [x19, #112]
    eor x4, x4, x5
    ldr x5, [x19, #152]
    eor x4, x4, x5
    ldr x5, [x19, #192]
    eor x4, x4, x5
    ror x5, x1, #63
    eor x5, x5, x4
    ldr x6, [x19, #0]
    eor x6, x6, x5
    str x6, [x19, #0]
    ldr x6, [x19, #40]
    eor x6, x6, x5
    str x6, [x19, #40]
    ldr x6, [x19, #80]
    eor x6, x6, x5
    str x6, [x19, #80]
    ldr x6, [x19, #120]
    eor x6, x6, x5
    str x6, [x19, #120]
    ldr x6, [x19, #160]
    eor x6, x6, x5
    str x6, [x19, #160]
    ror x5, x2, #63
    eor x5, x5, x0
    ldr x6, [x19, #8]
    eor x6, x6, x5
    str x6, [x19, #8]
    ldr x6, [x19, #48]
    eor x6, x6, x5
    str x6, [x19, #48]
    ldr x6, [x19, #88]
    eor x6, x6, x5
    str x6, [x19, #88]
    ldr x6, [x19, #128]
    eor x6, x6, x5
    str x6, [x19, #128]
    ldr x6, [x19, #168]
    eor x6, x6, x5
    str x6, [x19, #168]
    ror x5, x3, #63
    eor x5, x5, x1
    ldr x6, [x19, #16]
    eor x6, x6, x5
    str x6, [x19, #16]
    ldr x6, [x19, #56]
    eor x6, x6, x5
    str x6, [x19, #56]
    ldr x6, [x19, #96]
    eor x6, x6, x5
    str x6, [x19, #96]
    ldr x6, [x19, #136]
    eor x6, x6, x5
    str x6, [x19, #136]
    ldr x6, [x19, #176]
    eor x6, x6, x5
    str x6, [x19, #176]
    ror x5, x4, #63
    eor x5, x5, x2
    ldr x6, [x19, #24]
    eor x6, x6, x5
    str x6, [x19, #24]
    ldr x6, [x19, #64]
    eor x6, x6, x5
    str x6, [x19, #64]
    ldr x6, [x19, #104]
    eor x6, x6, x5
    str x6, [x19, #104]
    ldr x6, [x19, #144]
    eor x6, x6, x5
    str x6, [x19, #144]
    ldr x6, [x19, #184]
    eor x6, x6, x5
    str x6, [x19, #184]
    ror x5, x0, #63
    eor x5, x5, x3
    ldr x6, [x19, #32]
    eor x6, x6, x5
    str x6, [x19, #32]
    ldr x6, [x19, #72]
    eor x6, x6, x5
    str x6, [x19, #72]
    ldr x6, [x19, #112]
    eor x6, x6, x5
    str x6, [x19, #112]
    ldr x6, [x19, #152]
    eor x6, x6, x5
    str x6, [x19, #152]
    ldr x6, [x19, #192]
    eor x6, x6, x5
    str x6, [x19, #192]
    // rho + pi
    ldr x5, [x19, #0]
    str x5, [sp, #0]
    ldr x5, [x19, #8]
    ror x5, x5, #63
    str x5, [sp, #80]
    ldr x5, [x19, #16]
    ror x5, x5, #2
    str x5, [sp, #160]
    ldr x5, [x19, #24]
    ror x5, x5, #36
    str x5, [sp, #40]
    ldr x5, [x19, #32]
    ror x5, x5, #37
    str x5, [sp, #120]
    ldr x5, [x19, #40]
    ror x5, x5, #28
    str x5, [sp, #128]
    ldr x5, [x19, #48]
    ror x5, x5, #20
    str x5, [sp, #8]
    ldr x5, [x19, #56]
    ror x5, x5, #58
    str x5, [sp, #88]
    ldr x5, [x19, #64]
    ror x5, x5, #9
    str x5, [sp, #168]
    ldr x5, [x19, #72]
    ror x5, x5, #44
    str x5, [sp, #48]
    ldr x5, [x19, #80]
    ror x5, x5, #61
    str x5, [sp, #56]
    ldr x5, [x19, #88]
    ror x5, x5, #54
    str x5, [sp, #136]
    ldr x5, [x19, #96]
    ror x5, x5, #21
    str x5, [sp, #16]
    ldr x5, [x19, #104]
    ror x5, x5, #39
    str x5, [sp, #96]
    ldr x5, [x19, #112]
    ror x5, x5, #25
    str x5, [sp, #176]
    ldr x5, [x19, #120]
    ror x5, x5, #23
    str x5, [sp, #184]
    ldr x5, [x19, #128]
    ror x5, x5, #19
    str x5, [sp, #64]
    ldr x5, [x19, #136]
    ror x5, x5, #49
    str x5, [sp, #144]
    ldr x5, [x19, #144]
    ror x5, x5, #43
    str x5, [sp, #24]
    ldr x5, [x19, #152]
    ror x5, x5, #56
    str x5, [sp, #104]
    ldr x5, [x19, #160]
    ror x5, x5, #46
    str x5, [sp, #112]
    ldr x5, [x19, #168]
    ror x5, x5, #62
    str x5, [sp, #192]
    ldr x5, [x19, #176]
    ror x5, x5, #3
    str x5, [sp, #72]
    ldr x5, [x19, #184]
    ror x5, x5, #8
    str x5, [sp, #152]
    ldr x5, [x19, #192]
    ror x5, x5, #50
    str x5, [sp, #32]
    // chi
    ldr x0, [sp, #0]
    ldr x1, [sp, #8]
    ldr x2, [sp, #16]
    ldr x3, [sp, #24]
    ldr x4, [sp, #32]
    bic x5, x2, x1
    eor x5, x5, x0
    bic x6, x3, x2
    eor x6, x6, x1
    bic x7, x4, x3
    eor x7, x7, x2
    bic x8, x0, x4
    eor x8, x8, x3
    bic x9, x1, x0
    eor x9, x9, x4
    str x5, [x19, #0]
    str x6, [x19, #8]
    str x7, [x19, #16]
    str x8, [x19, #24]
    str x9, [x19, #32]
    ldr x0, [sp, #40]
    ldr x1, [sp, #48]
    ldr x2, [sp, #56]
    ldr x3, [sp, #64]
    ldr x4, [sp, #72]
    bic x5, x2, x1
    eor x5, x5, x0
    bic x6, x3, x2
    eor x6, x6, x1
    bic x7, x4, x3
    eor x7, x7, x2
    bic x8, x0, x4
    eor x8, x8, x3
    bic x9, x1, x0
    eor x9, x9, x4
    str x5, [x19, #40]
    str x6, [x19, #48]
    str x7, [x19, #56]
    str x8, [x19, #64]
    str x9, [x19, #72]
    ldr x0, [sp, #80]
    ldr x1, [sp, #88]
    ldr x2, [sp, #96]
    ldr x3, [sp, #104]
    ldr x4, [sp, #112]
    bic x5, x2, x1
    eor x5, x5, x0
    bic x6, x3, x2
    eor x6, x6, x1
    bic x7, x4, x3
    eor x7, x7, x2
    bic x8, x0, x4
    eor x8, x8, x3
    bic x9, x1, x0
    eor x9, x9, x4
    str x5, [x19, #80]
    str x6, [x19, #88]
    str x7, [x19, #96]
    str x8, [x19, #104]
    str x9, [x19, #112]
    ldr x0, [sp, #120]
    ldr x1, [sp, #128]
    ldr x2, [sp, #136]
    ldr x3, [sp, #144]
    ldr x4, [sp, #152]
    bic x5, x2, x1
    eor x5, x5, x0
    bic x6, x3, x2
    eor x6, x6, x1
    bic x7, x4, x3
    eor x7, x7, x2
    bic x8, x0, x4
    eor x8, x8, x3
    bic x9, x1, x0
    eor x9, x9, x4
    str x5, [x19, #120]
    str x6, [x19, #128]
    str x7, [x19, #136]
    str x8, [x19, #144]
    str x9, [x19, #152]
    ldr x0, [sp, #160]
    ldr x1, [sp, #168]
    ldr x2, [sp, #176]
    ldr x3, [sp, #184]
    ldr x4, [sp, #192]
    bic x5, x2, x1
    eor x5, x5, x0
    bic x6, x3, x2
    eor x6, x6, x1
    bic x7, x4, x3
    eor x7, x7, x2
    bic x8, x0, x4
    eor x8, x8, x3
    bic x9, x1, x0
    eor x9, x9, x4
    str x5, [x19, #160]
    str x6, [x19, #168]
    str x7, [x19, #176]
    str x8, [x19, #184]
    str x9, [x19, #192]
    // iota
    ldr x5, [x20], #8
    ldr x6, [x19]
    eor x6, x6, x5
    str x6, [x19]
    subs w21, w21, #1
    b.ne .Lak_round
    add sp, sp, #208
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

.p2align 3
.Lak_rc:
    .quad 0x0000000000000001
    .quad 0x0000000000008082
    .quad 0x800000000000808a
    .quad 0x8000000080008000
    .quad 0x000000000000808b
    .quad 0x0000000080000001
    .quad 0x8000000080008081
    .quad 0x8000000000008009
    .quad 0x000000000000008a
    .quad 0x0000000000000088
    .quad 0x0000000080008009
    .quad 0x000000008000000a
    .quad 0x000000008000808b
    .quad 0x800000000000008b
    .quad 0x8000000000008089
    .quad 0x8000000000008003
    .quad 0x8000000000008002
    .quad 0x8000000000000080
    .quad 0x000000000000800a
    .quad 0x800000008000000a
    .quad 0x8000000080008081
    .quad 0x8000000000008080
    .quad 0x0000000080000001
    .quad 0x8000000080008008

// ============================================================================
// Op 57: crypto.sha3_256(s) -> hex ; Op 58: crypto.sha3_512(s) -> hex
// ============================================================================
.Lpe_op_sha3_256:
    sub sp, sp, #48
    ldr x19, [x19, #0]
    mov x0, x19
    bl pe_strlen
    mov x1, x0
    mov x0, x19
    mov x2, sp
    mov x3, #32
    bl pe_sha3_raw
    mov x0, sp
    mov x1, #32
    bl pe_bytes_to_hex
    add sp, sp, #48
    b .Lpe_ret

.Lpe_op_sha3_512:
    sub sp, sp, #80
    ldr x19, [x19, #0]
    mov x0, x19
    bl pe_strlen
    mov x1, x0
    mov x0, x19
    mov x2, sp
    mov x3, #64
    bl pe_sha3_raw
    mov x0, sp
    mov x1, #64
    bl pe_bytes_to_hex
    add sp, sp, #80
    b .Lpe_ret
