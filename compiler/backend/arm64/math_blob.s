.text
.p2align 3
// HELPER_MATH_OP(x0=op, x1=a_bits, x2=b_bits) -> x0=res_bits
// op: 0=floor 1=ceil 2=round 3=trunc 4=fmod 5=sin 6=cos 7=tan
//     8=exp 9=ln 10=log2 11=log10 12=pow 13=atan 14=atan2 15=asin 16=acos
// Pure IEEE-754 double precision, zero external calls, 100% position-independent.
.globl _luma_a64_math_start
_luma_a64_math_start:
    fmov d0, x1
    fmov d1, x2
    cmp x0, #0
     b.eq .Lfloor
    cmp x0, #1
     b.eq .Lceil
    cmp x0, #2
     b.eq .Lround
    cmp x0, #3
     b.eq .Ltrunc
    cmp x0, #4
     b.eq .Lfmod
    cmp x0, #5
     b.eq .Lsin
    cmp x0, #6
     b.eq .Lcos
    cmp x0, #7
     b.eq .Ltan
    cmp x0, #8
     b.eq .Lexp
    cmp x0, #9
     b.eq .Lln
    cmp x0, #10
    b.eq .Llog2
    cmp x0, #11
    b.eq .Llog10
    cmp x0, #12
    b.eq .Lpow
    cmp x0, #13
    b.eq .Latan
    cmp x0, #14
    b.eq .Latan2
    cmp x0, #15
    b.eq .Lasin
    cmp x0, #16
    b.eq .Lacos
    fmov x0, d0
    ret

.Lfloor: frintm d0, d0
    fmov x0, d0
    ret
.Lceil:  frintp d0, d0
    fmov x0, d0
    ret
.Lround: frinta d0, d0
    fmov x0, d0
    ret
.Ltrunc: frintz d0, d0
    fmov x0, d0
    ret
.Lfmod:
    fdiv d2, d0, d1
    frintz d2, d2
    fmsub d0, d2, d1, d0
    fmov x0, d0
    ret

// .Lsincos_fn(d0=x) -> d0=sin, d1=cos (clobbers d2..d7, x9..x11)
.Lsincos_fn:
    adr x9, .Lc_inv_pi2
    ldr d2, [x9]                // inv_pi2
    fmul d2, d0, d2
    frinta d2, d2               // k (double)
    fcvtzs x10, d2              // k (int64)
    adr x9, .Lc_pi2_hi
    ldr d3, [x9]
    adr x9, .Lc_pi2_lo
    ldr d4, [x9]
    fmsub d0, d2, d3, d0        // d0 = x - k * pi2_hi
    fmsub d0, d2, d4, d0        // r = d0 - k * pi2_lo
    fmul d2, d0, d0             // r2
    fmov d5, #1.0               // one
    fmov d3, #1.0               // s = 1
    adr x9, .Lc_sin_c
    mov w11, #6
1:  ldr d4, [x9], #8
    fmul d4, d4, d2
    fmsub d3, d4, d3, d5        // s = 1 - (c*r2)*s
    subs w11, w11, #1
    b.ne 1b
    fmul d3, d3, d0             // s *= r
    fmov d4, #1.0               // c = 1
    adr x9, .Lc_cos_c
    mov w11, #7
2:  ldr d6, [x9], #8
    fmul d6, d6, d2
    fmsub d4, d6, d4, d5        // c = 1 - (coef*r2)*c
    subs w11, w11, #1
    b.ne 2b
    and x10, x10, #3
    cmp x10, #0
    b.eq 3f
    cmp x10, #1
    b.eq 4f
    cmp x10, #2
    b.eq 5f
    fneg d0, d4
    fmov d1, d3
    ret
3:  fmov d0, d3
    fmov d1, d4
    ret
4:  fmov d0, d4
    fneg d1, d3
    ret
5:  fneg d0, d3
    fneg d1, d4
    ret

.Lsin:
    str x30, [sp, #-16]!
    bl .Lsincos_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Lcos:
    str x30, [sp, #-16]!
    bl .Lsincos_fn
    fmov x0, d1
    ldr x30, [sp], #16
    ret
.Ltan:
    str x30, [sp, #-16]!
    bl .Lsincos_fn
    fdiv d0, d0, d1
    fmov x0, d0
    ldr x30, [sp], #16
    ret

// .Lexp_fn(d0=x) -> d0=exp(x) (clobbers d2..d5, x9..x11
// preserves d1!
.Lexp_fn:
    adr x9, .Lc_exp_hi
    ldr d2, [x9]
    fcmp d0, d2
    b.gt .Le_inf
    adr x9, .Lc_exp_lo
    ldr d2, [x9]
    fcmp d0, d2
    b.lt .Le_zero
    adr x9, .Lc_inv_ln2
    ldr d2, [x9]
    fmul d2, d0, d2
    frinta d2, d2               // k (double)
    fcvtzs x10, d2              // k (int64)
    adr x9, .Lc_ln2_hi
    ldr d3, [x9]
    adr x9, .Lc_ln2_lo
    ldr d4, [x9]
    fmsub d0, d2, d3, d0
    fmsub d0, d2, d4, d0        // r
    fmov d5, #1.0
    fmov d2, #1.0               // p = 1
    adr x9, .Lc_exp_c
    mov w11, #13
1:  ldr d3, [x9], #8
    fmul d2, d2, d0
    fmadd d2, d2, d3, d5        // p = 1 + p*r*c
    subs w11, w11, #1
    b.ne 1b
    cmp x10, #-1022
    b.lt 2f
    add x10, x10, #1023
    lsl x10, x10, #52
    fmov d3, x10
    fmul d0, d2, d3
    ret
2:  add x10, x10, #1535
    lsl x10, x10, #52
    fmov d3, x10
    fmul d2, d2, d3
    adr x9, .Lc_scale_dn
    ldr d3, [x9]
    fmul d0, d2, d3
    ret
.Le_inf:
    adr x9, .Lc_pinf
    ldr d0, [x9]
    ret
.Le_zero:
    fmov d0, xzr
    ret

.Lexp:
    str x30, [sp, #-16]!
    bl .Lexp_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret

// .Lln_fn(d0=x) -> d0=ln(x) (clobbers d2..d5, x9..x11
// preserves d1!
.Lln_fn:
    fcmp d0, #0.0
    b.vs .Lln_nan
    b.lt .Lln_nan
    b.eq .Lln_ninf
    fmov x9, d0
    adr x10, .Lc_pinf
    ldr x11, [x10]
    cmp x9, x11
    b.eq .Lln_pinf
    ubfx x10, x9, #52, #11
    sub x10, x10, #1023         // e
    cmn x10, #1023
    b.ne 1f
    adr x11, .Lc_two54
    ldr d2, [x11]
    fmul d0, d0, d2
    fmov x9, d0
    ubfx x10, x9, #52, #11
    sub x10, x10, #1077         // e - 54
1:  movz x11, #0x3FF0, lsl #48
    and x9, x9, #0x000FFFFFFFFFFFFF
    orr x9, x9, x11
    fmov d0, x9
    adr x11, .Lc_sqrt2
    ldr d2, [x11]
    fcmp d0, d2
    b.le 2f
    fmov d2, #0.5
    fmul d0, d0, d2
    add x10, x10, #1
2:  fmov d5, #1.0
    fsub d2, d0, d5             // m - 1
    fadd d0, d0, d5             // m + 1
    fdiv d2, d2, d0             // t
    fmul d3, d2, d2             // t2
    fmov d4, xzr                // p = 0
    adr x9, .Lc_ln_c
    mov w11, #14
3:  ldr d0, [x9], #8
    fmadd d4, d4, d3, d0        // p = p*t2 + c
    subs w11, w11, #1
    b.ne 3b
    fmul d4, d4, d2
    fmov d5, #2.0
    fmul d4, d4, d5             // 2*t*p
    scvtf d5, x10
    adr x9, .Lc_ln2
    ldr d0, [x9]
    fmadd d0, d5, d0, d4
    ret
.Lln_nan:  adr x9, .Lc_qnan
    ldr d0, [x9]
    ret
.Lln_ninf: adr x9, .Lc_ninf
    ldr d0, [x9]
    ret
.Lln_pinf: adr x9, .Lc_pinf
    ldr d0, [x9]
    ret

.Lln:
    str x30, [sp, #-16]!
    bl .Lln_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Llog2:
    str x30, [sp, #-16]!
    bl .Lln_fn
    adr x9, .Lc_inv_ln2
    ldr d2, [x9]
    fmul d0, d0, d2
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Llog10:
    str x30, [sp, #-16]!
    bl .Lln_fn
    adr x9, .Lc_inv_ln10
    ldr d2, [x9]
    fmul d0, d0, d2
    fmov x0, d0
    ldr x30, [sp], #16
    ret

.Lpow:
    fcmp d1, #0.0
    b.ne 1f
    fmov d0, #1.0
    fmov x0, d0
    ret
1:  fcmp d0, #0.0
    b.ne 2f
    fcmp d1, #0.0
    b.gt 11f
    adr x9, .Lc_pinf
    ldr x0, [x9]
    ret
11: mov x0, xzr
    ret
2:  str x30, [sp, #-16]!
    fcmp d0, #0.0
    b.gt 3f
    frintz d2, d1
    fcmp d2, d1
    b.ne 4f
    fcvtzs x12, d1
    fneg d0, d0
    bl .Lln_fn
    fmul d0, d0, d1
    bl .Lexp_fn
    tbz x12, #0, 5f
    fneg d0, d0
5:  fmov x0, d0
    ldr x30, [sp], #16
    ret
3:  bl .Lln_fn
    fmul d0, d0, d1
    bl .Lexp_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
4:  adr x9, .Lc_qnan
    ldr x0, [x9]
    ldr x30, [sp], #16
    ret

// .Latan_fn(d0=x) -> d0=atan(x) (clobbers d2..d5, x9..x11)
.Latan_fn:
    mov w10, #0
    fcmp d0, #0.0
    b.ge 1f
    orr w10, w10, #1
    fneg d0, d0
1:  fmov d5, #1.0
    fcmp d0, d5
    b.le 2f
    orr w10, w10, #2
    fdiv d0, d5, d0
2:  adr x9, .Lc_tan_pi12
    ldr d2, [x9]
    fcmp d0, d2
    b.le 3f
    orr w10, w10, #4
    adr x9, .Lc_sqrt3
    ldr d2, [x9]
    fmul d3, d0, d2
    fsub d3, d3, d5
    fadd d0, d0, d2
    fdiv d0, d3, d0
3:  fmul d2, d0, d0             // x2
    fmov d3, xzr                // p = 0
    adr x9, .Lc_atn_c
    mov w11, #11
4:  ldr d4, [x9], #8
    fmadd d3, d3, d2, d4
    subs w11, w11, #1
    b.ne 4b
    fmul d0, d0, d3             // r = x * p
    tbz w10, #2, 5f
    adr x9, .Lc_pi_6
    ldr d2, [x9]
    fadd d0, d0, d2
5:  tbz w10, #1, 6f
    adr x9, .Lc_pi_2
    ldr d2, [x9]
    fsub d0, d2, d0
6:  tbz w10, #0, 7f
    fneg d0, d0
7:  ret

.Latan:
    str x30, [sp, #-16]!
    bl .Latan_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret

// .Latan2_fn(d0=y, d1=x) -> d0
.Latan2_fn:
    fcmp d1, #0.0
    b.vs 4f
    b.gt 1f
    b.lt 2f
    fcmp d0, #0.0
    b.gt 3f
    b.lt 31f
    fmov d0, xzr
    ret
1:  fdiv d0, d0, d1
    b .Latan_fn
2:  str x30, [sp, #-16]!
    fmov d6, d0
    fdiv d0, d0, d1
    bl .Latan_fn
    adr x9, .Lc_pi
    ldr d2, [x9]
    fcmp d6, #0.0
    b.lt 21f
    fadd d0, d0, d2
    ldr x30, [sp], #16
    ret
21: fsub d0, d0, d2
    ldr x30, [sp], #16
    ret
3:  adr x9, .Lc_pi_2
    ldr d0, [x9]
    ret
31: adr x9, .Lc_pi_2
    ldr d0, [x9]
    fneg d0, d0
    ret
4:  adr x9, .Lc_qnan
    ldr d0, [x9]
    ret

.Latan2:
    str x30, [sp, #-16]!
    bl .Latan2_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Lasin:
    str x30, [sp, #-16]!
    fmov d5, #1.0
    fmul d2, d0, d0
    fsub d2, d5, d2
    fsqrt d1, d2
    bl .Latan2_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Lacos:
    str x30, [sp, #-16]!
    fmov d1, d0
    fmov d5, #1.0
    fmul d2, d0, d0
    fsub d2, d5, d2
    fsqrt d0, d2
    bl .Latan2_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret

.p2align 3
.Lc_pi:       .quad 0x400921FB54442D18
.Lc_pi_2:     .quad 0x3FF921FB54442D18
.Lc_pi_6:     .quad 0x3FE0C152382D7365
.Lc_pi2_hi:   .quad 0x3FF921FB54400000
.Lc_pi2_lo:   .quad 0x3DD0B4611A626331
.Lc_inv_pi2:  .quad 0x3FE45F306DC9C883
.Lc_ln2_hi:   .quad 0x3FE62E42FEFA0000
.Lc_ln2_lo:   .quad 0x3D7CF78000000000
.Lc_inv_ln2:  .quad 0x3FF71547652B82FE
.Lc_ln2:      .quad 0x3FE62E42FEFA39EF
.Lc_inv_ln10: .quad 0x3FDBCB7B1526E50D
.Lc_sqrt2:    .quad 0x3FF6A09E667F3BCD
.Lc_sqrt3:    .quad 0x3FFBB67AE8584CAA
.Lc_tan_pi12: .quad 0x3FD126145E9ECD58
.Lc_exp_hi:   .quad 0x40862E42FEFA39EF
.Lc_exp_lo:   .quad 0xC0874910D52D3052
.Lc_two54:    .quad 0x4350000000000000
.Lc_scale_dn: .quad 0x1FF0000000000000
.Lc_pinf:     .quad 0x7FF0000000000000
.Lc_ninf:     .quad 0xFFF0000000000000
.Lc_qnan:     .quad 0x7FF8000000000000
.Lc_sin_c:
    .quad 0x3F7A41A41A41A41A, 0x3F829E4129E4129E, 0x3F8C71C71C71C71C
    .quad 0x3F98618618618618, 0x3FA999999999999A, 0x3FC5555555555555
.Lc_cos_c:
    .quad 0x3F76816816816817, 0x3F7F07C1F07C1F08, 0x3F86C16C16C16C17
    .quad 0x3F92492492492492, 0x3FA1111111111111, 0x3FB5555555555555
    .quad 0x3FE0000000000000
.Lc_exp_c:
    .quad 0x3FB3B13B13B13B14, 0x3FB5555555555555, 0x3FB745D1745D1746
    .quad 0x3FB999999999999A, 0x3FBC71C71C71C71C, 0x3FC0000000000000
    .quad 0x3FC2492492492492, 0x3FC5555555555555, 0x3FC999999999999A
    .quad 0x3FD0000000000000, 0x3FD5555555555555, 0x3FE0000000000000
    .quad 0x3FF0000000000000
.Lc_ln_c:
    .quad 0x3FA2F684BDA12F68, 0x3FA47AE147AE147B, 0x3FA642C8590B2164
    .quad 0x3FA8618618618618, 0x3FAAF286BCA1AF28, 0x3FAE1E1E1E1E1E1E
    .quad 0x3FB1111111111111, 0x3FB3B13B13B13B14, 0x3FB745D1745D1746
    .quad 0x3FBC71C71C71C71C, 0x3FC2492492492492, 0x3FC999999999999A
    .quad 0x3FD5555555555555, 0x3FF0000000000000
.Lc_atn_c:
    .quad 0x3FA8618618618618, 0xBFAAF286BCA1AF28, 0x3FAE1E1E1E1E1E1E
    .quad 0xBFB1111111111111, 0x3FB3B13B13B13B14, 0xBFB745D1745D1746
    .quad 0x3FBC71C71C71C71C, 0xBFC2492492492492, 0x3FC999999999999A
    .quad 0xBFD5555555555555, 0x3FF0000000000000
.globl _luma_a64_math_end
_luma_a64_math_end:
