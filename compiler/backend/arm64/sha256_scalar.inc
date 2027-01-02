// SHA-256 without the SHA-2 instructions: x0=state, x1=data, x2=number of blocks, at least 1.
// Uses the table .Lsha256_k. Saves x19 to x30.
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #256                // W[64] = 256 bytes
    mov x19, x0                     // state_ptr
    mov x20, x1                     // data_ptr
    mov x21, x2                     // num_blocks
    adr x22, .Lsha256_k             // K[64]
.Lsbs_blk:
    // Load & bswap W[0..15]
    mov x8, #0
.Lsbs_w0:
    ldr w9, [x20, x8, lsl #2]
    rev w9, w9
    str w9, [sp, x8, lsl #2]
    add x8, x8, #1
    cmp x8, #16
    b.lo .Lsbs_w0
    // Expand W[16..63]
.Lsbs_w1:
    sub x9, x8, #15
    ldr w10, [sp, x9, lsl #2]       // w[i-15]
    ror w11, w10, #7
    eor w11, w11, w10, ror #18
    eor w11, w11, w10, lsr #3       // s0
    sub x9, x8, #2
    ldr w10, [sp, x9, lsl #2]       // w[i-2]
    ror w12, w10, #17
    eor w12, w12, w10, ror #19
    eor w12, w12, w10, lsr #10      // s1
    sub x9, x8, #16
    ldr w13, [sp, x9, lsl #2]
    sub x9, x8, #7
    ldr w14, [sp, x9, lsl #2]
    add w13, w13, w11
    add w13, w13, w14
    add w13, w13, w12
    str w13, [sp, x8, lsl #2]
    add x8, x8, #1
    cmp x8, #64
    b.lo .Lsbs_w1

    // Load a..h into w23..w28, w14, w15
    ldp w23, w24, [x19, #0]         // a, b
    ldp w25, w26, [x19, #8]         // c, d
    ldp w27, w28, [x19, #16]        // e, f
    ldp w14, w15, [x19, #24]        // g, h
    mov x8, #0
.Lsbs_rnd:
    // S1 = rotr(e,6)^rotr(e,11)^rotr(e,25)
    ror w9, w27, #6
    eor w9, w9, w27, ror #11
    eor w9, w9, w27, ror #25
    // ch = (e & f) ^ (~e & g)
    and w10, w27, w28
    bic w11, w14, w27
    eor w10, w10, w11
    ldr w11, [x22, x8, lsl #2]      // K[i]
    ldr w12, [sp, x8, lsl #2]       // W[i]
    add w9, w9, w15                 // + h
    add w9, w9, w10                 // + ch
    add w9, w9, w11                 // + K[i]
    add w9, w9, w12                 // temp1
    // S0 = rotr(a,2)^rotr(a,13)^rotr(a,22)
    ror w10, w23, #2
    eor w10, w10, w23, ror #13
    eor w10, w10, w23, ror #22
    // maj = (a & b) ^ (a & c) ^ (b & c)
    and w11, w23, w24
    and w12, w23, w25
    eor w11, w11, w12
    and w12, w24, w25
    eor w11, w11, w12
    add w10, w10, w11               // temp2
    mov w15, w14                    // h = g
    mov w14, w28                    // g = f
    mov w28, w27                    // f = e
    add w27, w26, w9                // e = d + temp1
    mov w26, w25                    // d = c
    mov w25, w24                    // c = b
    mov w24, w23                    // b = a
    add w23, w9, w10                // a = temp1 + temp2
    add x8, x8, #1
    cmp x8, #64
    b.lo .Lsbs_rnd

    ldp w8, w9, [x19, #0]
    add w8, w8, w23
    add w9, w9, w24
    stp w8, w9, [x19, #0]
    ldp w8, w9, [x19, #8]
    add w8, w8, w25
    add w9, w9, w26
    stp w8, w9, [x19, #8]
    ldp w8, w9, [x19, #16]
    add w8, w8, w27
    add w9, w9, w28
    stp w8, w9, [x19, #16]
    ldp w8, w9, [x19, #24]
    add w8, w8, w14
    add w9, w9, w15
    stp w8, w9, [x19, #24]

    add x20, x20, #64
    subs x21, x21, #1
    b.ne .Lsbs_blk
    add sp, sp, #256
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
