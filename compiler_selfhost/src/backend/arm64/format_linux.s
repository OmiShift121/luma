// SPDX-License-Identifier: MIT
// Match compiler/backend/arm64/modules/rt_core_uefi.inc's six-decimal
// formatting. x0 = f64 bits. x1 = allocator for toString or null for print.
.text
.p2align 2
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x1, [sp, #16]
    add x9, sp, #32
    lsl x2, x0, #1
    cbnz x2, .Lnonzero
    mov w2, #'0'
    strb w2, [x9], #1
    b .Ldone
.Lnonzero:
    lsr x3, x2, #53
    cmp x3, #2047
    b.ne .Lsign
    lsl x3, x0, #12
    cbnz x3, .Lnan
.Lsign:
    tbz x0, #63, .Lpositive
    mov w3, #'-'
    strb w3, [x9], #1
.Lpositive:
    lsr x0, x2, #1
    lsr x3, x0, #52
    cmp x3, #2047
    b.ne .Lfinite
    adr x0, .Linfinity
    b .Lspecial
.Lnan:
    adr x0, .Lnotnumber
.Lspecial:
    ldrb w2, [x0], #1
    cbz w2, .Ldone
    strb w2, [x9], #1
    b .Lspecial
.Lfinite:
    fmov d0, x0
    mov x11, #0
    ldr d1, .Llarge
    fcmp d0, d1
    b.ge .Lscientific
    ldr d1, .Lsmall
    fcmp d0, d1
    b.ge .Lround
.Lscientific:
    fmov d1, #10.0
    fmov d2, #1.0
    ldr d3, .Lten10
    ldr d4, .Ltenminus10
1:  fcmp d0, d3
    b.mi 2f
    fdiv d0, d0, d3
    add x11, x11, #10
    b 1b
2:  fcmp d0, d1
    b.mi 3f
    fdiv d0, d0, d1
    add x11, x11, #1
    b 2b
3:  fcmp d0, d4
    b.ge 4f
    fmul d0, d0, d3
    sub x11, x11, #10
    b 3b
4:  fcmp d0, d2
    b.ge .Lround
    fmul d0, d0, d1
    sub x11, x11, #1
    b 4b
.Lround:
    fcvtzs x13, d0
    scvtf d1, x13
    fsub d0, d0, d1
    ldr d1, .Lmillion
    fmul d0, d0, d1
    fmov d1, #0.5
    fadd d0, d0, d1
    fcvtzs x14, d0
    mov w1, #0x4240
    movk w1, #15, lsl #16
    cmp x14, x1
    b.lo .Linteger
    sub x14, x14, x1
    add x13, x13, #1
    cbz x11, .Linteger
    cmp x13, #10
    b.lt .Linteger
    mov x13, #1
    add x11, x11, #1
.Linteger:
    mov x15, #10
    bl .Ldigits
    cbz x14, .Lexponent
    mov w1, #'.'
    strb w1, [x9], #1
    add x9, x9, #6
    mov x5, x9
    mov x6, #6
1:  udiv x3, x14, x15
    msub x4, x3, x15, x14
    add w4, w4, #'0'
    strb w4, [x5, #-1]!
    mov x14, x3
    subs x6, x6, #1
    b.ne 1b
2:  ldurb w1, [x9, #-1]
    cmp w1, #'0'
    b.ne .Lexponent
    sub x9, x9, #1
    b 2b
.Lexponent:
    cbz x11, .Ldone
    mov w1, #'e'
    strb w1, [x9], #1
    cmp x11, #0
    cneg x13, x11, lt
    mov w1, #'+'
    mov w2, #'-'
    csel w1, w2, w1, lt
    strb w1, [x9], #1
    cmp x13, #10
    b.ge 1f
    mov w1, #'0'
    strb w1, [x9], #1
1:  bl .Ldigits
.Ldone:
    add x1, sp, #32
    sub x2, x9, x1
    ldr x3, [sp, #16]
    cbnz x3, .Lstring
    mov x0, #1
    mov x8, #64
    svc #0
    b .Lreturn
.Lstring:
    strb wzr, [x9]
    add x0, x2, #1
    blr x3
    add x1, sp, #32
    mov x2, x0
1:  ldrb w3, [x1], #1
    strb w3, [x2], #1
    cbnz w3, 1b
.Lreturn:
    ldp x29, x30, [sp], #112
    ret
.Ldigits:
    add x5, sp, #112
    mov x6, x5
1:  udiv x3, x13, x15
    msub x4, x3, x15, x13
    add w4, w4, #'0'
    strb w4, [x5, #-1]!
    mov x13, x3
    cbnz x13, 1b
2:  ldrb w1, [x5], #1
    strb w1, [x9], #1
    cmp x5, x6
    b.ne 2b
    ret
.p2align 3
.Llarge:      .double 1.0e15
.Lsmall:      .double 1.0e-4
.Lten10:      .double 1.0e10
.Ltenminus10: .double 1.0e-10
.Lmillion:    .double 1.0e6
.Linfinity:   .asciz "Infinity"
.Lnotnumber:  .asciz "NaN"
.p2align 2
