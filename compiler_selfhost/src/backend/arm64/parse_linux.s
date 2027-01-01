// SPDX-License-Identifier: MIT
// x0 = string, x1 = minimum, x2 = maximum, x3 = output Result, x4 = unsigned.
.text
.p2align 2
    mov x5, #0
    ldrb w6, [x0]
    cmp w6, #'-'
    b.ne 1f
    cbnz x4, .Linvalid
    mov x5, #1
    neg x2, x1
    b 2f
1:  cmp w6, #'+'
    b.ne 3f
2:  add x0, x0, #1
3:  mov x7, #0
    mov x8, #10
    mov x9, #-1
    udiv x9, x9, x8
4:  ldrb w6, [x0], #1
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi .Linvalid
    cmp x7, x9
    b.hi .Loverflow
    mul x7, x7, x8
    adds x7, x7, x6
    b.cs .Loverflow
    ldrb w6, [x0]
    cbnz w6, 4b
    cmp x7, x2
    b.hi .Loverflow
    cmp x5, #0
    cneg x7, x7, ne
    stp xzr, x7, [x3]
    mov x0, x3
    ret
.Linvalid:
    adr x7, .Lbad
    b .Lerror
.Loverflow:
    adr x7, .Llarge
.Lerror:
    mov x6, #1
    stp x6, x7, [x3]
    mov x0, x3
    ret
.Lbad: .asciz "invalid integer"
.Llarge: .asciz "integer overflow"
.p2align 2
