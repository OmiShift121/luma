// compiler/backend/arm64/json_blob.s
// Pure-Assembly ARM64 NEON SIMD RFC-8259 JSON Engine (zero libc, zero syscalls, 0 relocations)
//
// Entry: _luma_a64_json_op(x0=op, x1=s, x2=arg1, x3=arg2, x4=out_opt, x5=alloc_fn) -> x0
//   op 0:  validate(s) -> bool (0/1)
//   op 1:  has(s, key) -> bool (0/1)
//   op 2:  getStr(s, key, out_opt) -> out_opt (str?)
//   op 3:  getInt(s, key, out_opt) -> out_opt (i64?)
//   op 4:  getFloat(s, key, out_opt) -> out_opt (f64?)
//   op 5:  getBool(s, key, out_opt) -> out_opt (bool?)
//   op 6:  getRaw(s, key, out_opt) -> out_opt (str?)
//   op 7:  getPath(s, path, out_opt) -> out_opt (str?)
//   op 8:  arrayLen(s) -> i64 (-1 if not array)
//   op 9:  arrayGet(s, idx, out_opt) -> out_opt (str?)
//   op 10: stringifyStr(s) -> str
//   op 11: minify(s) -> str
//   op 12: countMatches(ndjson, key, val) -> i64
.text
.p2align 2
.globl _luma_a64_json_start
_luma_a64_json_start:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                     // op
    mov x20, x1                     // s
    mov x21, x2                     // arg1
    mov x22, x3                     // arg2
    mov x23, x4                     // out_opt
    mov x24, x5                     // alloc_fn

    cmp x19, #0
    b.eq .Lj_op_validate
    cmp x19, #1
    b.eq .Lj_op_has
    cmp x19, #2
    b.eq .Lj_op_getstr
    cmp x19, #3
    b.eq .Lj_op_getint
    cmp x19, #7
    b.eq .Lj_op_getpath

    // Compute slen via hybrid GPR-SWAR (zero NEON->GP stall on short JSON!) -> 16B NEON for >64B
    mov x0, x20
    bl .Lj_strlen
    mov x25, x0                     // x25 = slen
    add x26, x20, x25               // x26 = s_end

    cmp x19, #4
    b.eq .Lj_op_getfloat
    cmp x19, #5
    b.eq .Lj_op_getbool
    cmp x19, #6
    b.eq .Lj_op_getraw
    cmp x19, #8
    b.eq .Lj_op_arrlen
    cmp x19, #9
    b.eq .Lj_op_arrget
    // Preload NEON constants ONLY for ops that use NEON string scanning!
    mov w8, #34
    dup v28.16b, w8
    mov w8, #92
    dup v29.16b, w8
    mov w8, #32
    dup v30.16b, w8
    cmp x19, #10
    b.eq .Lj_op_stringify
    cmp x19, #11
    b.eq .Lj_op_minify
    cmp x19, #12
    b.eq .Lj_op_count
    mov x0, #0
    b .Lj_exit

// ============================================================================
// Core Helpers
// ============================================================================

// .Lj_strlen(x0=s) -> x0=len (hybrid: 8B GPR SWAR for short strings -> 16B NEON for long!)
.Lj_strlen:
    mov x8, x0
    mov x10, #0x0101010101010101
    mov x11, #0x8080808080808080
.Ljsl_al:
    tst x8, #7
    b.eq .Ljsl_g
    ldrb w9, [x8]
    cbz w9, .Ljsl_d
    add x8, x8, #1
    b .Ljsl_al
.Ljsl_g:
    // Fast 8B GPR SWAR (zero NEON->GP stall!) up to 64 bytes
    mov x12, #8
.Ljsl_gl:
    ldr x9, [x8]
    sub x13, x9, x10
    bic x13, x13, x9
    tst x13, x11
    b.ne .Ljsl_gh
    add x8, x8, #8
    subs x12, x12, #1
    b.ne .Ljsl_gl
    // >64B: switch to 16B NEON aligned scan
    tst x8, #8
    b.eq .Ljsl_v
    ldr x9, [x8]
    sub x13, x9, x10
    bic x13, x13, x9
    tst x13, x11
    b.ne .Ljsl_gh
    add x8, x8, #8
.Ljsl_v:
    ldr q0, [x8]
    cmeq v0.16b, v0.16b, #0
    shrn v0.8b, v0.8h, #4
    fmov x9, d0
    cbnz x9, .Ljsl_h
    add x8, x8, #16
    b .Ljsl_v
.Ljsl_gh:
    and x13, x13, x11
    rbit x13, x13
    clz x13, x13
    add x8, x8, x13, lsr #3
    sub x0, x8, x0
    ret
.Ljsl_h:
    rbit x9, x9
    clz x9, x9
    add x8, x8, x9, lsr #2
.Ljsl_d:
    sub x0, x8, x0
    ret

// .Lj_skip_ws(x0=p, x1=end) -> x0=p (clobbers w8)
.Lj_skip_ws:
    cmp x0, x1
    b.hs .Lsw_ret
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Lsw_ret                   // 1-branch fast exit for all printable ASCII > ' '!
    b.eq .Lsw_adv
    cmp w8, #10
    b.eq .Lsw_adv
    cmp w8, #13
    b.eq .Lsw_adv
    cmp w8, #9
    b.ne .Lsw_ret
.Lsw_adv:
    add x0, x0, #1
    b .Lj_skip_ws
.Lsw_ret:
    ret

// .Lj_memcpy(x0=dst, x1=src, x2=n) (clobbers x0..x3, v0)
.Lj_memcpy:
    cmp x2, #16
    b.lo .Ljmc_8
.Ljmc_16:
    ldr q0, [x1], #16
    str q0, [x0], #16
    sub x2, x2, #16
    cmp x2, #16
    b.hs .Ljmc_16
.Ljmc_8:
    cmp x2, #8
    b.lo .Ljmc_1
    ldr x3, [x1], #8
    str x3, [x0], #8
    sub x2, x2, #8
.Ljmc_1:
    cbz x2, .Ljmc_r
.Ljmc_b:
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne .Ljmc_b
.Ljmc_r:
    ret

// .Lj_skip_str(x0=p_at_quote, x1=end, x2=strict_validate) -> x0=after_closing_quote or 0 on error
// Zero-stall ccmp scan: 1 branch/byte, ZERO dependent L1D loads!
.Lj_skip_str:
    cmp x0, x1
    b.hs .Ljss_err
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Ljss_err
    add x0, x0, #1
    mov w14, #34
    mov w15, #92
.Ljss_loop:
.Ljss_scalar:
    cmp x0, x1
    b.hs .Ljss_err
    ldrb w8, [x0], #1
    cmp w8, #32
    ccmp w8, w14, #4, hs
    ccmp w8, w15, #4, ne
    b.ne .Ljss_scalar
    cmp w8, #34                     // '"'
    b.eq .Ljss_ok
    cmp w8, #92                     // '\\'
    b.eq .Ljss_esc
    cbnz x2, .Ljss_err              // strict rejects 0x00..0x1F
    cbz w8, .Ljss_err
    b .Ljss_scalar
.Ljss_esc:
    cmp x0, x1
    b.hs .Ljss_err
    ldrb w8, [x0]
    cbz x2, .Ljss_esc_fast
    // Strict RFC 8259 escape check: " \ / b f n r t u
    cmp w8, #34
    b.eq .Ljss_esc_1
    cmp w8, #92
    b.eq .Ljss_esc_1
    cmp w8, #47
    b.eq .Ljss_esc_1
    cmp w8, #98
    b.eq .Ljss_esc_1 // 'b'
    cmp w8, #102
    b.eq .Ljss_esc_1 // 'f'
    cmp w8, #110
    b.eq .Ljss_esc_1 // 'n'
    cmp w8, #114
    b.eq .Ljss_esc_1 // 'r'
    cmp w8, #116
    b.eq .Ljss_esc_1 // 't'
    cmp w8, #117
    b.ne .Ljss_err // 'u'
    // Validate 4 hex digits
    add x9, x0, #5
    cmp x9, x1
    b.hi .Ljss_err
    mov x10, #1
.Ljss_uhex:
    ldrb w8, [x0, x10]
    sub w11, w8, #48
    cmp w11, #9
    b.ls .Ljss_uok
    orr w11, w8, #32
    sub w11, w11, #97
    cmp w11, #5
    b.hi .Ljss_err
.Ljss_uok:
    add x10, x10, #1
    cmp x10, #5
    b.lo .Ljss_uhex
    add x0, x0, #5
    b .Ljss_loop
.Ljss_esc_fast:
.Ljss_esc_1:
    add x0, x0, #1
    b .Ljss_loop
.Ljss_ok:
    ret
.Ljss_err:
    mov x0, #0
    ret

// .Lj_skip_val(x0=p, x1=end, x2=strict, x3=depth) -> x0=after_val or 0 on error
// Leaf fast path for ALL scalar values (string, number, true, false, null) — ZERO stack traffic!
.Lj_skip_val:
    // Inline skip_ws fast check
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljsv_disp
.Ljsv_ws:
    cmp w8, #32
    b.eq 1f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.ne .Ljsv_disp
1:  add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    b .Ljsv_ws
.Ljsv_disp:
    cmp w8, #34
    b.eq .Lj_skip_str               // tail-call leaf string skip!
    cmp w8, #123
    b.eq .Ljsv_obj_entry            // '{'
    cmp w8, #91
    b.eq .Ljsv_arr_entry            // '['
    cmp w8, #116
    b.eq .Ljsv_true_leaf            // 't'
    cmp w8, #102
    b.eq .Ljsv_false_leaf           // 'f'
    cmp w8, #110
    b.eq .Ljsv_null_leaf            // 'n'
    // Number (leaf, zero stack traffic!)
    cmp w8, #45                     // '-'
    b.ne .Ljsv_num_d
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
.Ljsv_num_d:
    cmp w8, #48                     // '0'
    b.eq .Ljsv_num_zero
    sub w9, w8, #49
    cmp w9, #8                      // '1'..'9'
    b.hi .Ljsv_err
    add x0, x0, #1
.Ljsv_num_int:
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_num_frac
    add x0, x0, #1
    b .Ljsv_num_int
.Ljsv_num_zero:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
.Ljsv_num_frac:
    cmp w8, #46                     // '.'
    b.ne .Ljsv_num_exp
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_err
    add x0, x0, #1
.Ljsv_num_fl:
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_num_exp
    add x0, x0, #1
    b .Ljsv_num_fl
.Ljsv_num_exp:
    orr w9, w8, #32
    cmp w9, #101                    // 'e'/'E'
    b.ne .Ljsv_ret_leaf
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    cmp w8, #43
    b.eq .Ljsv_exp_s
    cmp w8, #45
    b.ne .Ljsv_exp_d
.Ljsv_exp_s:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
.Ljsv_exp_d:
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_err
    add x0, x0, #1
.Ljsv_exp_l:
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_ret_leaf
    add x0, x0, #1
    b .Ljsv_exp_l
.Ljsv_true_leaf:
    add x9, x0, #4
    cmp x9, x1
    b.hi .Ljsv_err
    ldr w8, [x0]
    mov w9, #0x7274
    movk w9, #0x6575, lsl #16
    cmp w8, w9
    b.ne .Ljsv_err
    add x0, x0, #4
.Ljsv_ret_leaf:
    ret
.Ljsv_null_leaf:
    add x9, x0, #4
    cmp x9, x1
    b.hi .Ljsv_err
    ldr w8, [x0]
    mov w9, #0x756E
    movk w9, #0x6C6C, lsl #16
    cmp w8, w9
    b.ne .Ljsv_err
    add x0, x0, #4
    ret
.Ljsv_false_leaf:
    add x9, x0, #5
    cmp x9, x1
    b.hi .Ljsv_err
    ldr w8, [x0]
    mov w9, #0x6166
    movk w9, #0x736C, lsl #16
    cmp w8, w9
    b.ne .Ljsv_err
    ldrb w8, [x0, #4]
    cmp w8, #101
    b.ne .Ljsv_err
    add x0, x0, #5
    ret
.Ljsv_obj_entry:
    cbz x2, .Ljsv_fast_container
    cmp x3, #128
    b.hi .Ljsv_err
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    b .Ljsv_obj
.Ljsv_arr_entry:
    cbz x2, .Ljsv_fast_container
    cmp x3, #128
    b.hi .Ljsv_err
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    b .Ljsv_arr

// Flat non-recursive zero-stall ccmp container skip for non-strict mode (x2 == 0).
// ZERO stack frames, ZERO recursion, ZERO dependent L1D loads!
.Ljsv_fast_container:
    mov w9, #1                      // depth = 1
    add x0, x0, #1                  // past opening '{' or '['
    mov w12, #123
    mov w13, #125
    mov w14, #34
    mov w15, #92
    mov w16, #91
    mov w17, #93
.Lfc_sc:
    ldrb w8, [x0], #1
    cbz w8, .Ljsv_err
    cmp w8, w14
    ccmp w8, w16, #4, ne
    ccmp w8, w17, #4, ne
    ccmp w8, w12, #4, ne
    ccmp w8, w13, #4, ne
    b.ne .Lfc_sc
    cmp w8, w14                     // '"'
    b.eq .Lfc_sc_str
    cmp w8, w12                     // '{'
    b.eq .Lfc_sc_inc
    cmp w8, w16                     // '['
    b.eq .Lfc_sc_inc
    subs w9, w9, #1                 // '}' or ']'
    b.ne .Lfc_sc
    ret
.Lfc_sc_inc:
    add w9, w9, #1
    b .Lfc_sc
.Lfc_sc_str:
    ldrb w8, [x0], #1
    cbz w8, .Ljsv_err
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Lfc_sc_str
    cmp w8, w14
    b.eq .Lfc_sc
    ldrb w8, [x0], #1               // skip escaped char
    cbz w8, .Ljsv_err
    b .Lfc_sc_str

.Ljsv_arr:
    add x0, x0, #1
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #93                     // ']'
    b.eq .Ljsv_close1
    add x3, x3, #1
.Ljsv_arr_l:
    stp x2, x3, [sp, #-16]!
    bl .Lj_skip_val
    ldp x2, x3, [sp], #16
    cbz x0, .Ljsv_err_pop
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #93
    b.eq .Ljsv_close1
    cmp w8, #44                     // ','
    b.ne .Ljsv_err_pop
    add x0, x0, #1
    b .Ljsv_arr_l

.Ljsv_obj:
    add x0, x0, #1
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #125                    // '}'
    b.eq .Ljsv_close1
    add x3, x3, #1
.Ljsv_obj_l:
    bl .Lj_skip_ws
    bl .Lj_skip_str                 // key string
    cbz x0, .Ljsv_err_pop
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #58                     // ':'
    b.ne .Ljsv_err_pop
    add x0, x0, #1
    stp x2, x3, [sp, #-16]!
    bl .Lj_skip_val
    ldp x2, x3, [sp], #16
    cbz x0, .Ljsv_err_pop
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #125
    b.eq .Ljsv_close1
    cmp w8, #44
    b.ne .Ljsv_err_pop
    add x0, x0, #1
    b .Ljsv_obj_l

.Ljsv_close1:
    add x0, x0, #1
.Ljsv_ok_pop:
    ldp x29, x30, [sp], #16
    ret
.Ljsv_err_pop:
    ldp x29, x30, [sp], #16
.Ljsv_err:
    mov x0, #0
    ret

// .Lj_find_key_pos(x0=obj_p, x1=end, x2=key_ptr, x3=key_len) -> x0=val_start (or 0)
// ZERO val_end scan! Ideal for getPath intermediate segments, getStr, getInt, has, getBool!
.Lj_find_key_pos:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x1                     // end
    mov x20, x2                     // key_ptr
    mov x21, x3                     // key_len

    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
    cmp w8, #123                    // '{'
    b.ne .Ljfp_no
    add x0, x0, #1
.Ljfp_loop:
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 1f
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
1:  cmp w8, #125                    // '}'
    b.eq .Ljfp_no
    cmp w8, #34                     // '"'
    b.ne .Ljfp_no
    add x22, x0, #1                 // key_start
    // Fast check: if remaining >= key_len + 2 and quote sits at key_start + key_len, compare directly!
    add x9, x22, x21
    cmp x9, x19
    b.hs .Ljfp_sk_gen
    ldrb w10, [x9]
    cmp w10, #34                    // '"' right at key_start + key_len?
    b.ne .Ljfp_sk_gen
    // Fast word-compare for common key lengths (4..8 bytes in 1-2 cycles!)
    cmp x21, #4
    b.lo .Ljfp_cmp
    cmp x21, #8
    b.hi .Ljfp_cmp
    ldr w11, [x22]
    ldr w12, [x20]
    cmp w11, w12
    b.ne .Ljfp_sk_gen
    cmp x21, #4
    b.eq .Ljfp_qmatch
    sub x10, x21, #4
    ldr w11, [x22, x10]
    ldr w12, [x20, x10]
    cmp w11, w12
    b.ne .Ljfp_sk_gen
    b .Ljfp_qmatch
.Ljfp_cmp:
    mov x10, #0
.Ljfp_cmp_l:
    cmp x10, x21
    b.hs .Ljfp_qmatch
    ldrb w11, [x22, x10]
    ldrb w12, [x20, x10]
    cmp w11, w12
    b.ne .Ljfp_sk_gen
    add x10, x10, #1
    b .Ljfp_cmp_l
.Ljfp_qmatch:
    add x0, x9, #1                  // past closing '"'
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 2f
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
2:  cmp w8, #58                     // ':'
    b.ne .Ljfp_no
    add x0, x0, #1
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljfp_done
    mov x1, x19
    bl .Lj_skip_ws
    b .Ljfp_done
.Ljfp_sk_gen:
    mov x1, x19
    mov x2, #0
    bl .Lj_skip_str
    cbz x0, .Ljfp_no
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 3f
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
3:  cmp w8, #58                     // ':'
    b.ne .Ljfp_no
    add x0, x0, #1
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val
    cbz x0, .Ljfp_no
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 4f
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfp_no
    ldrb w8, [x0]
4:  cmp w8, #44                     // ','
    b.ne .Ljfp_no
    add x0, x0, #1
    b .Ljfp_loop
.Ljfp_no:
    mov x0, #0
.Ljfp_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_arr_elem_pos(x0=arr_p, x1=end, x2=idx) -> x0=elem_start (or 0) — ZERO val_end scan!
.Lj_arr_elem_pos:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x1                     // end
    mov x20, x2                     // target idx
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljap_no
    ldrb w8, [x0]
    cmp w8, #91                     // '['
    b.ne .Ljap_no
    add x0, x0, #1
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljap_no
    ldrb w8, [x0]
    cmp w8, #93                     // ']'
    b.eq .Ljap_no
    mov x4, #0                      // cur idx
.Ljap_loop:
    cmp x4, x20
    b.eq .Ljap_ret
    mov x1, x19
    mov x2, #0
    mov x3, #0
    stp x4, xzr, [sp, #-16]!
    bl .Lj_skip_val
    ldp x4, xzr, [sp], #16
    cbz x0, .Ljap_no
    add x4, x4, #1
    cmp x0, x19
    b.hs .Ljap_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 1f
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljap_no
    ldrb w8, [x0]
1:  cmp w8, #44                     // ','
    b.ne .Ljap_no
    add x0, x0, #1
    cmp x0, x19
    b.hs .Ljap_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljap_loop
    mov x1, x19
    bl .Lj_skip_ws
    b .Ljap_loop
.Ljap_no:
    mov x0, #0
.Ljap_ret:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_unescape_direct(x0=qstart, x1=end, x2=alloc_fn) -> x0=new_str (or 0 if not string)
// Single-pass: finds closing '"' AND copies without needing a separate skip_str + skip_val!
.Lj_unescape_direct:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    cmp x0, x1
    b.hs .Ljud_no
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Ljud_no
    add x19, x0, #1                 // src_start
    mov x20, x1                     // buf_end
    mov x21, x2                     // alloc_fn
    // Fast tight GPR scan for closing '"' or '\\' (zero NEON->GP stall!)
    mov x4, x19
    mov x5, #0                      // has_esc = 0
.Ljud_scan:
    cmp x4, x20
    b.hs .Ljud_no
    ldrb w8, [x4]
    cmp w8, #34
    b.eq .Ljud_found
    cmp w8, #92
    b.ne 1f
    mov x5, #1
    add x4, x4, #1
    cmp x4, x20
    b.hs .Ljud_no
1:  add x4, x4, #1
    b .Ljud_scan
.Ljud_found:
    cbnz x5, .Ljud_esc
    // Zero-escape fast path: exact-size alloc + memcpy!
    sub x22, x4, x19                // len
    add x0, x22, #1
    blr x21
    mov x6, x0
    mov x1, x19
    mov x2, x22
    bl .Lj_memcpy
    strb wzr, [x6, x22]
    mov x0, x6
    b .Ljud_ret
.Ljud_esc:
    // Has escapes: delegate to full RFC-8259 unescaper
    sub x0, x19, #1
    add x1, x4, #1
    mov x2, x21
    bl .Lj_unescape_str
    b .Ljud_ret
.Ljud_no:
    mov x0, #0
.Ljud_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_find_key(x0=obj_p, x1=end, x2=key_ptr, x3=key_len) -> x0=val_start (or 0), x1=val_end
// Zero-alloc scan of top-level keys of JSON object [obj_p..end).
.Lj_find_key:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x1                     // end
    mov x20, x2                     // key_ptr
    mov x21, x3                     // key_len

    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #123                    // '{'
    b.ne .Ljfk_no
    add x0, x0, #1
.Ljfk_loop:
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #125                    // '}'
    b.eq .Ljfk_no
    cmp w8, #34                     // '"'
    b.ne .Ljfk_no
    add x22, x0, #1                 // key_start = after '"'
    mov x1, x19
    mov x2, #0
    bl .Lj_skip_str                 // x0 = after closing '"'
    cbz x0, .Ljfk_no
    sub x9, x0, #1
    sub x9, x9, x22                 // cand_key_len
    // Skip ws and ':'
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #58                     // ':'
    b.ne .Ljfk_no
    add x0, x0, #1
    mov x1, x19
    bl .Lj_skip_ws
    // Compare key_len & key bytes (exact match!)
    cmp x9, x21
    b.ne .Ljfk_skip
    mov x10, #0
.Ljfk_cmp:
    cmp x10, x21
    b.hs .Ljfk_hit
    ldrb w11, [x22, x10]
    ldrb w12, [x20, x10]
    cmp w11, w12
    b.ne .Ljfk_skip
    add x10, x10, #1
    b .Ljfk_cmp
.Ljfk_hit:
    // Found! Find value end too
    mov x22, x0                     // val_start
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val                 // x0 = val_end
    cbz x0, .Ljfk_no
    mov x1, x0                      // x1 = val_end
    mov x0, x22                     // x0 = val_start
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.Ljfk_skip:
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val
    cbz x0, .Ljfk_no
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #44                     // ','
    b.ne .Ljfk_no
    add x0, x0, #1
    b .Ljfk_loop
.Ljfk_no:
    mov x0, #0
    mov x1, #0
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_unescape_str(x0=qstart, x1=qend, x2=alloc_fn) -> x0=new_str (or 0 if not string)
// qstart points at opening '"', qend points just past closing '"'
.Lj_unescape_str:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub x9, x1, x0
    cmp x9, #2
    b.lo .Lju_no
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Lju_no
    add x19, x0, #1                 // src = inside quotes
    sub x20, x1, #1                 // src_end = at closing '"'
    mov x21, x2                     // alloc_fn
    sub x22, x20, x19               // raw_len
    add x0, x22, #1
    blr x21
    mov w8, #92
    dup v29.16b, w8
    mov x4, x0                      // out_base
    mov x5, x0                      // dst
    mov x6, x19                     // cur
.Lju_loop:
    add x7, x6, #16
    cmp x7, x20
    b.hi .Lju_sc
    ldr q0, [x6]
    cmeq v1.16b, v0.16b, v29.16b    // any '\\'?
    shrn v1.8b, v1.8h, #4
    fmov x8, d1
    cbnz x8, .Lju_sc
    str q0, [x5], #16
    add x6, x6, #16
    b .Lju_loop
.Lju_sc:
    cmp x6, x20
    b.hs .Lju_done
    ldrb w8, [x6], #1
    cmp w8, #92                     // '\\'
    b.ne .Lju_put
    cmp x6, x20
    b.hs .Lju_done
    ldrb w8, [x6], #1
    cmp w8, #110
    b.ne 1f
    mov w8, #10
    b .Lju_put // \n
1:  cmp w8, #114
    b.ne 2f
    mov w8, #13
    b .Lju_put // \r
2:  cmp w8, #116
    b.ne 3f
    mov w8, #9
    b .Lju_put // \t
3:  cmp w8, #98
    b.ne 4f
    mov w8, #8
    b .Lju_put // \b
4:  cmp w8, #102
    b.ne 5f
    mov w8, #12
    b .Lju_put // \f
5:  cmp w8, #117
    b.ne .Lju_put // \uXXXX
    add x7, x6, #4
    cmp x7, x20
    b.hi .Lju_put
    mov w9, #0
    mov x10, #0
.Lju_hex:
    ldrb w11, [x6, x10]
    sub w12, w11, #48
    cmp w12, #9
    b.ls .Lju_hd
    orr w12, w11, #32
    sub w12, w12, #87
.Lju_hd:
    lsl w9, w9, #4
    orr w9, w9, w12
    add x10, x10, #1
    cmp x10, #4
    b.lo .Lju_hex
    add x6, x6, #4
    // Encode codepoint w9 as UTF-8 (1/2/3 bytes)
    cmp w9, #0x80
    b.hs .Lju_u2
    strb w9, [x5], #1
    b .Lju_loop
.Lju_u2:
    cmp w9, #0x800
    b.hs .Lju_u3
    lsr w10, w9, #6
    orr w10, w10, #0xC0
    strb w10, [x5], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    b .Lju_loop
.Lju_u3:
    lsr w10, w9, #12
    orr w10, w10, #0xE0
    strb w10, [x5], #1
    lsr w10, w9, #6
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    b .Lju_loop
.Lju_put:
    strb w8, [x5], #1
    b .Lju_loop
.Lju_done:
    strb wzr, [x5]
    mov x0, x4
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.Lju_no:
    mov x0, #0
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_arr_elem(x0=arr_p, x1=end, x2=target_idx) -> x0=elem_start(or 0), x1=elem_end, x2=total_count(if target_idx<0)
.Lj_arr_elem:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x1                     // end
    mov x20, x2                     // target_idx (-1 => count only)
    mov x21, #0                     // idx = 0

    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljae_bad
    ldrb w8, [x0]
    cmp w8, #91                     // '['
    b.ne .Ljae_bad
    add x0, x0, #1
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljae_bad
    ldrb w8, [x0]
    cmp w8, #93                     // ']' empty array
    b.eq .Ljae_empty
.Ljae_loop:
    mov x1, x19
    bl .Lj_skip_ws
    mov x22, x0                     // elem_start
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val                 // x0 = elem_end
    cbz x0, .Ljae_bad
    cmp x21, x20
    b.eq .Ljae_hit
    add x21, x21, #1
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljae_bad
    ldrb w8, [x0]
    cmp w8, #93
    b.eq .Ljae_end
    cmp w8, #44
    b.ne .Ljae_bad
    add x0, x0, #1
    b .Ljae_loop
.Ljae_hit:
    mov x1, x0
    mov x0, x22
    mov x2, x21
    b .Ljae_ret
.Ljae_empty:
.Ljae_end:
    mov x0, #0
    mov x1, #0
    mov x2, x21
    b .Ljae_ret
.Ljae_bad:
    mov x0, #0
    mov x1, #0
    mov x2, #-1
.Ljae_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Operation Implementations
// ============================================================================

// op 0: validate(s) -> bool (strlen-free iterative ccmp RFC-8259 validator!)
// Uses a 64-bit GPR container bitstack in x4 (depth <= 64: ZERO stack frame, ZERO stack loads/stores!)
.Lj_op_validate:
    mov x4, #0                      // bitstack: bit 0 = innermost container (1=obj, 0=arr)
    mov x0, x20
    mov x3, #0                      // depth = 0
    mov w14, #34                    // pinned '"' for ccmp
    mov w15, #92                    // pinned '\\' for ccmp

.Ljv_val:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljv_vdisp
.Ljv_ws1:
    cmp w8, #32
    b.eq 1f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.ne .Ljv_vdisp
1:  ldrb w8, [x0, #1]!
    b .Ljv_ws1

.Ljv_vdisp:
    cmp w8, #34                     // '"' string
    b.eq .Ljv_str
    cmp w8, #123                    // '{' object
    b.eq .Ljv_obj_open
    cmp w8, #91                     // '[' array
    b.eq .Ljv_arr_open
    cmp w8, #116                    // 't'
    b.eq .Ljv_true
    cmp w8, #102                    // 'f'
    b.eq .Ljv_false
    cmp w8, #110                    // 'n'
    b.eq .Ljv_null
    // Number
    cmp w8, #45
    b.ne .Ljv_nd
    ldrb w8, [x0, #1]!
.Ljv_nd:
    cmp w8, #48
    b.eq .Ljv_nz
    sub w9, w8, #49
    cmp w9, #8
    b.hi .Ljv_fail
    add x0, x0, #1
.Ljv_ni:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_nf
    add x0, x0, #1
    b .Ljv_ni
.Ljv_nz:
    ldrb w8, [x0, #1]!
.Ljv_nf:
    cmp w8, #46
    b.ne .Ljv_ne
    ldrb w8, [x0, #1]!
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_fail
    add x0, x0, #1
.Ljv_nfl:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_ne
    add x0, x0, #1
    b .Ljv_nfl
.Ljv_ne:
    orr w9, w8, #32
    cmp w9, #101
    b.ne .Ljv_after
    ldrb w8, [x0, #1]!
    cmp w8, #43
    b.eq 2f
    cmp w8, #45
    b.ne 3f
2:  ldrb w8, [x0, #1]!
3:  sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_fail
    add x0, x0, #1
.Ljv_nel:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_after
    add x0, x0, #1
    b .Ljv_nel

.Ljv_true:
    ldrb w8, [x0, #1]
    cmp w8, #114
    b.ne .Ljv_fail
    ldrb w8, [x0, #2]
    cmp w8, #117
    b.ne .Ljv_fail
    ldrb w8, [x0, #3]
    cmp w8, #101
    b.ne .Ljv_fail
    add x0, x0, #4
    b .Ljv_after
.Ljv_null:
    ldrb w8, [x0, #1]
    cmp w8, #117
    b.ne .Ljv_fail
    ldrb w8, [x0, #2]
    cmp w8, #108
    b.ne .Ljv_fail
    ldrb w8, [x0, #3]
    cmp w8, #108
    b.ne .Ljv_fail
    add x0, x0, #4
    b .Ljv_after
.Ljv_false:
    ldrb w8, [x0, #1]
    cmp w8, #97
    b.ne .Ljv_fail
    ldrb w8, [x0, #2]
    cmp w8, #108
    b.ne .Ljv_fail
    ldrb w8, [x0, #3]
    cmp w8, #115
    b.ne .Ljv_fail
    ldrb w8, [x0, #4]
    cmp w8, #101
    b.ne .Ljv_fail
    add x0, x0, #5
    b .Ljv_after

.Ljv_str:
    // Zero-stall ccmp string skip (1 branch/byte, ZERO dependent L1D load!)
    add x0, x0, #1
.Ljv_ssc:
    ldrb w8, [x0], #1
    cmp w8, #32
    ccmp w8, w14, #4, hs
    ccmp w8, w15, #4, ne
    b.ne .Ljv_ssc
    cmp w8, #34                     // '"' -> x0 is ALREADY past closing quote!
    b.eq .Ljv_after
    cmp w8, #92                     // '\\'
    b.ne .Ljv_fail                  // 0x00..0x1F invalid
    sub x0, x0, #1
    bl .Lj_skip_str_esc_nul
    cbz x0, .Ljv_fail
    b .Ljv_ssc

.Ljv_obj_open:
    ldrb w8, [x0, #1]!
    cmp w8, #32
    b.hi 4f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
4:  cmp w8, #125                    // empty {}
    b.eq .Ljv_empty_close
    cmp x3, #64
    b.hs .Ljv_fail_deep
    lsl x4, x4, #1
    orr x4, x4, #1                  // push 1 = object
    add x3, x3, #1
    b .Ljv_key

.Ljv_arr_open:
    ldrb w8, [x0, #1]!
    cmp w8, #32
    b.hi 5f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
5:  cmp w8, #93                     // empty []
    b.eq .Ljv_empty_close
    cmp x3, #64
    b.hs .Ljv_fail_deep
    lsl x4, x4, #1                  // push 0 = array
    add x3, x3, #1
    b .Ljv_val

.Ljv_empty_close:
    add x0, x0, #1
    b .Ljv_after

.Ljv_key:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 6f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
6:  cmp w8, #34
    b.ne .Ljv_fail
    add x0, x0, #1
.Ljv_kloop:
    ldrb w8, [x0], #1
    cmp w8, #32
    ccmp w8, w14, #4, hs
    ccmp w8, w15, #4, ne
    b.ne .Ljv_kloop
    cmp w8, #34                     // '"' -> x0 is ALREADY past closing quote!
    b.eq .Ljv_kdone
    cmp w8, #92                     // '\\'
    b.ne .Ljv_fail
    sub x0, x0, #1
    bl .Lj_skip_str_esc_nul
    cbz x0, .Ljv_fail
    b .Ljv_kloop
.Ljv_kdone:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 7f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
7:  cmp w8, #58                     // ':'
    b.ne .Ljv_fail
    add x0, x0, #1
    b .Ljv_val

.Ljv_after:
    cbz x3, .Ljv_root_done
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 8f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
8:  tbnz x4, #0, .Ljv_after_obj
    // Array
    cmp w8, #44                     // ','
    b.eq .Ljv_arr_next
    cmp w8, #93                     // ']'
    b.ne .Ljv_fail
    lsr x4, x4, #1
    sub x3, x3, #1
    add x0, x0, #1
    b .Ljv_after
.Ljv_arr_next:
    add x0, x0, #1
    b .Ljv_val
.Ljv_after_obj:
    cmp w8, #44                     // ','
    b.eq .Ljv_obj_next
    cmp w8, #125                    // '}'
    b.ne .Ljv_fail
    lsr x4, x4, #1
    sub x3, x3, #1
    add x0, x0, #1
    b .Ljv_after
.Ljv_obj_next:
    add x0, x0, #1
    b .Ljv_key

.Ljv_root_done:
    ldrb w8, [x0]
    cbz w8, .Ljv_ok
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cbnz w8, .Ljv_fail
.Ljv_ok:
    mov x0, #1
    b .Lj_exit
.Ljv_fail_deep:
    // Depth > 64: delegate safely to stack-based validator (supports up to 128!)
    mov x0, x20
    bl .Lj_strlen
    add x1, x20, x0
    mov x0, x20
    mov x2, #1
    mov x3, #0
    bl .Lj_skip_val
    cbz x0, .Ljv_fail
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cbnz w8, .Ljv_fail
    mov x0, #1
    b .Lj_exit
.Ljv_fail:
    b .Lj_ret0

.Lj_skip_ws_nul:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Lswn_r
    b.eq .Lswn_a
    cmp w8, #10
    b.eq .Lswn_a
    cmp w8, #13
    b.eq .Lswn_a
    cmp w8, #9
    b.ne .Lswn_r
.Lswn_a:
    add x0, x0, #1
    b .Lj_skip_ws_nul
.Lswn_r:
    ret

// NUL-safe strict escape validator: x0 points at '\\', returns x0 after escape sequence (or 0 on error)
.Lj_skip_str_esc_nul:
    ldrb w8, [x0, #1]!
    cbz w8, .Ljsen_bad
    cmp w8, #34
    b.eq .Ljsen_1
    cmp w8, #92
    b.eq .Ljsen_1
    cmp w8, #47
    b.eq .Ljsen_1
    cmp w8, #98
    b.eq .Ljsen_1
    cmp w8, #102
    b.eq .Ljsen_1
    cmp w8, #110
    b.eq .Ljsen_1
    cmp w8, #114
    b.eq .Ljsen_1
    cmp w8, #116
    b.eq .Ljsen_1
    cmp w8, #117
    b.ne .Ljsen_bad
    mov x10, #1
.Ljsen_uh:
    ldrb w8, [x0, x10]
    sub w11, w8, #48
    cmp w11, #9
    b.ls .Ljsen_uok
    orr w11, w8, #32
    sub w11, w11, #97
    cmp w11, #5
    b.hi .Ljsen_bad
.Ljsen_uok:
    add x10, x10, #1
    cmp x10, #5
    b.lo .Ljsen_uh
    add x0, x0, #5
    ret
.Ljsen_1:
    add x0, x0, #1
    ret
.Ljsen_bad:
    mov x0, #0
    ret

// Strict escape validator: x0 points at '\\', returns x0 after escape sequence (or 0 on error)
.Lj_skip_str_esc_ret:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljse_bad
    ldrb w8, [x0]
    cmp w8, #34
    b.eq .Ljse_1
    cmp w8, #92
    b.eq .Ljse_1
    cmp w8, #47
    b.eq .Ljse_1
    cmp w8, #98
    b.eq .Ljse_1
    cmp w8, #102
    b.eq .Ljse_1
    cmp w8, #110
    b.eq .Ljse_1
    cmp w8, #114
    b.eq .Ljse_1
    cmp w8, #116
    b.eq .Ljse_1
    cmp w8, #117
    b.ne .Ljse_bad
    add x9, x0, #5
    cmp x9, x1
    b.hi .Ljse_bad
    mov x10, #1
.Ljse_uh:
    ldrb w8, [x0, x10]
    sub w11, w8, #48
    cmp w11, #9
    b.ls .Ljse_uok
    orr w11, w8, #32
    sub w11, w11, #97
    cmp w11, #5
    b.hi .Ljse_bad
.Ljse_uok:
    add x10, x10, #1
    cmp x10, #5
    b.lo .Ljse_uh
    add x0, x0, #5
    ret
.Ljse_1:
    add x0, x0, #1
    ret
.Ljse_bad:
    mov x0, #0
    ret

// ============================================================================
// Stlen-free NUL-safe fast paths for op 1 (has), op 2 (getStr), op 3 (getInt), op 7 (getPath)
// Eliminates redundant strlen(doc) scan on EVERY call!
// ============================================================================

// .Lj_find_key_nul(x0=obj_p, x2=key_ptr, x3=key_len) -> x0=val_start (or 0)
.Lj_find_key_nul:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x2                     // key_ptr
    mov x20, x3                     // key_len
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cmp w8, #123                    // '{'
    b.ne .Ljfn_no
    add x0, x0, #1
.Ljfn_loop:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 1f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
1:  cmp w8, #34                     // '"'
    b.ne .Ljfn_no
    add x4, x0, #1                  // key_start
    mov x5, #0                      // i = 0
.Ljfn_cmp:
    cmp x5, x20
    b.hs .Ljfn_cend
    ldrb w6, [x4, x5]
    ldrb w7, [x19, x5]
    cmp w6, w7
    b.ne .Ljfn_skip_k
    add x5, x5, #1
    b .Ljfn_cmp
.Ljfn_cend:
    ldrb w6, [x4, x20]
    cmp w6, #34                     // closing '"' right after key?
    b.ne .Ljfn_skip_k
    add x0, x4, x20
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 2f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
2:  cmp w8, #58                     // ':'
    b.ne .Ljfn_no
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljfn_done
    bl .Lj_skip_ws_nul
    b .Ljfn_done
.Ljfn_skip_k:
    add x0, x4, x5                  // skip remaining key bytes
    mov w14, #34
    mov w15, #92
.Ljfn_skl:
    ldrb w8, [x0], #1
    cbz w8, .Ljfn_no
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Ljfn_skl
    cmp w8, #34
    b.eq .Ljfn_sk_col
    ldrb w8, [x0], #1
    cbz w8, .Ljfn_no
    b .Ljfn_skl
.Ljfn_sk_col:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 3f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
3:  cmp w8, #58                     // ':'
    b.ne .Ljfn_no
    add x0, x0, #1
    bl .Lj_skip_val_nul
    cbz x0, .Ljfn_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 4f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
4:  cmp w8, #44                     // ','
    b.ne .Ljfn_no
    add x0, x0, #1
    b .Ljfn_loop
.Ljfn_no:
    mov x0, #0
.Ljfn_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_skip_val_nul(x0=p) -> x0=after_val (or 0 on EOF) — flat zero-stall ccmp!
.Lj_skip_val_nul:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Lsvn_d
.Lsvn_w:
    cmp w8, #32
    b.eq 1f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.ne .Lsvn_d
1:  ldrb w8, [x0, #1]!
    b .Lsvn_w
.Lsvn_d:
    cbz w8, .Lsvn_err
    cmp w8, #34                     // '"'
    b.eq .Lsvn_str
    cmp w8, #123                    // '{'
    b.eq .Ljsv_fast_container
    cmp w8, #91                     // '['
    b.eq .Ljsv_fast_container
    // scalar token (number / true / false / null): advance until delimiter (',' '}' ']' ws '\0')
    add x0, x0, #1
    mov w13, #125
    mov w17, #93
.Lsvn_tok:
    ldrb w8, [x0]
    cmp w8, #32
    b.ls .Lsvn_ok
    cmp w8, #44
    ccmp w8, w13, #4, ne
    ccmp w8, w17, #4, ne
    b.eq .Lsvn_ok
    add x0, x0, #1
    b .Lsvn_tok
.Lsvn_str:
    add x0, x0, #1
    mov w14, #34
    mov w15, #92
.Lsvn_sl:
    ldrb w8, [x0], #1
    cbz w8, .Lsvn_err
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Lsvn_sl
    cmp w8, #34
    b.eq .Lsvn_ok
    ldrb w8, [x0], #1
    cbz w8, .Lsvn_err
    b .Lsvn_sl
.Lsvn_ok:
    ret
.Lsvn_err:
    mov x0, #0
    ret

// op 1: has(s, key) -> bool (strlen-free!)
.Lj_op_has:
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x2, x21
    bl .Lj_find_key_nul
    cmp x0, #0
    cset x0, ne
    b .Lj_exit

// op 2: getStr(s, key, out_opt) -> out_opt (str?) (strlen-free!)
.Lj_op_getstr:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x2, x21
    bl .Lj_find_key_nul
    cbz x0, .Lj_ret_opt
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Lj_ret_opt
    add x19, x0, #1                 // src_start
    mov x4, x19
    mov x5, #0                      // has_esc
    mov w14, #34
    mov w15, #92
.Ljgs_sc:
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Ljgs_sc
    cmp w8, #34
    b.eq .Ljgs_f
    mov x5, #1
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    b .Ljgs_sc
.Ljgs_f:
    cbnz x5, .Ljgs_esc
    sub x4, x4, #1                  // at closing '"'
    sub x22, x4, x19                // len
    add x0, x22, #1
    blr x24
    mov x25, x0
    mov x1, x19
    mov x2, x22
    bl .Lj_memcpy
    strb wzr, [x25, x22]
    mov x1, #1
    str x1, [x23]
    str x25, [x23, #8]
    b .Lj_ret_opt
.Ljgs_esc:
    sub x0, x19, #1
    mov x1, x4
    mov x2, x24
    bl .Lj_unescape_str
    cbz x0, .Lj_ret_opt
    mov x1, #1
    str x1, [x23]
    str x0, [x23, #8]
    b .Lj_ret_opt

// op 3: getInt(s, key, out_opt) -> out_opt (i64?) (strlen-free!)
.Lj_op_getint:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x2, x21
    bl .Lj_find_key_nul
    cbz x0, .Lj_ret_opt
    // Parse exact signed decimal integer directly from val_start up to delimiter
    mov x4, #0                      // neg
    ldrb w8, [x0]
    cmp w8, #45
    b.ne .Ljgi_d0
    mov x4, #1
    add x0, x0, #1
.Ljgi_d0:
    ldrb w8, [x0], #1
    sub w8, w8, #48
    cmp w8, #9
    b.hi .Lj_ret_opt                // must start with digit
    mov x5, x8                      // acc
.Ljgi_loop:
    ldrb w8, [x0], #1
    cbz w8, .Ljgi_ok
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljgi_delim
    mov x6, #10
    mul x5, x5, x6
    add x5, x5, x9
    b .Ljgi_loop
.Ljgi_delim:
    cmp w8, #46                     // '.' -> float, not int!
    b.eq .Lj_ret_opt
    orr w9, w8, #32
    cmp w9, #101                    // 'e'/'E' -> float, not int!
    b.eq .Lj_ret_opt
.Ljgi_ok:
    cbz x4, 1f
    neg x5, x5
1:  mov x1, #1
    str x1, [x23]
    str x5, [x23, #8]
    b .Lj_ret_opt

// op 4: getFloat(s, key, out_opt) -> out_opt (f64?)
.Lj_op_getfloat:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_find_key
    cbz x0, .Lj_ret_opt
    // Parse JSON number [x0..x1) -> f64 bits in x5
    mov x4, #0                      // neg
    ldrb w8, [x0]
    cmp w8, #45
    b.ne .Ljgf_d0
    mov x4, #1
    add x0, x0, #1
    cmp x0, x1
    b.hs .Lj_ret_opt
.Ljgf_d0:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Lj_ret_opt
    mov x5, #0                      // mantissa (up to 18 digits)
    mov x6, #0                      // sig_digits
    mov x7, #0                      // exp10
    mov x9, #0                      // in_frac
.Ljgf_loop:
    cmp x0, x1
    b.hs .Ljgf_scale
    ldrb w8, [x0]
    cmp w8, #46                     // '.'
    b.ne .Ljgf_ce
    cbnz x9, .Lj_ret_opt
    mov x9, #1
    add x0, x0, #1
    b .Ljgf_loop
.Ljgf_ce:
    orr w10, w8, #32
    cmp w10, #101                   // 'e'/'E'
    b.eq .Ljgf_exp
    sub w8, w8, #48
    cmp w8, #9
    b.hi .Lj_ret_opt
    add x0, x0, #1
    cmp x6, #18
    b.hs .Ljgf_extra
    mov x11, #10
    mul x5, x5, x11
    add x5, x5, x8
    add x6, x6, #1
    cbz x9, .Ljgf_loop
    sub x7, x7, #1
    b .Ljgf_loop
.Ljgf_extra:
    cbnz x9, .Ljgf_loop
    add x7, x7, #1
    b .Ljgf_loop
.Ljgf_exp:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Lj_ret_opt
    mov x10, #0                     // eneg
    ldrb w8, [x0]
    cmp w8, #43
    b.eq .Ljgf_es
    cmp w8, #45
    b.ne .Ljgf_ed
    mov x10, #1
.Ljgf_es:
    add x0, x0, #1
.Ljgf_ed:
    mov x11, #0                     // eval
.Ljgf_el:
    cmp x0, x1
    b.hs .Ljgf_ea
    ldrb w8, [x0], #1
    sub w8, w8, #48
    cmp w8, #9
    b.hi .Lj_ret_opt
    mov x12, #10
    mul x11, x11, x12
    add x11, x11, x8
    b .Ljgf_el
.Ljgf_ea:
    cbz x10, 1f
    sub x7, x7, x11
    b .Ljgf_scale
1:  add x7, x7, x11
.Ljgf_scale:
    ucvtf d0, x5
    cbz x7, .Ljgf_sign
    fmov d2, #10.0
    cmp x7, #0
    b.lt .Ljgf_neg_e
.Ljgf_pos_l:
    fmul d0, d0, d2
    subs x7, x7, #1
    b.ne .Ljgf_pos_l
    b .Ljgf_sign
.Ljgf_neg_e:
    neg x7, x7
.Ljgf_neg_l:
    fdiv d0, d0, d2
    subs x7, x7, #1
    b.ne .Ljgf_neg_l
.Ljgf_sign:
    cbz x4, 2f
    fneg d0, d0
2:  fmov x5, d0
    mov x1, #1
    str x1, [x23]
    str x5, [x23, #8]
    b .Lj_ret_opt

// op 5: getBool(s, key, out_opt) -> out_opt (bool?)
.Lj_op_getbool:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_find_key
    cbz x0, .Lj_ret_opt
    sub x2, x1, x0
    cmp x2, #4
    b.ne .Ljgb_f
    ldrb w8, [x0]
    cmp w8, #116                    // 't'
    b.ne .Lj_ret_opt
    mov x3, #1
    mov x4, #1
    str x3, [x23]
    str x4, [x23, #8]
    b .Lj_ret_opt
.Ljgb_f:
    cmp x2, #5
    b.ne .Lj_ret_opt
    ldrb w8, [x0]
    cmp w8, #102                    // 'f'
    b.ne .Lj_ret_opt
    mov x3, #1
    str x3, [x23]
    str xzr, [x23, #8]
    b .Lj_ret_opt

// op 6: getRaw(s, key, out_opt) -> out_opt (str?)
.Lj_op_getraw:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_find_key
    cbz x0, .Lj_ret_opt
.Lj_copy_slice_opt:
    // x0=start, x1=end -> copy slice into alloc_fn and store in out_opt
    mov x27, x0
    sub x28, x1, x0
    add x0, x28, #1
    blr x24
    mov x19, x0
    mov x1, x27
    mov x2, x28
    bl .Lj_memcpy
    strb wzr, [x19, x28]
    mov x1, #1
    str x1, [x23]
    str x19, [x23, #8]
    b .Lj_ret_opt

// op 7: getPath(s, path, out_opt) -> out_opt (str?)
// Completely strlen-free on doc AND path! Zero redundant scans!
.Lj_op_getpath:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x27, x20                    // cur_start
    mov x19, x21                    // path_cur
.Ljgp_seg:
    ldrb w8, [x19]
    cbz w8, .Ljgp_leaf
    // Find next '.' or '\0'
    mov x4, x19
.Ljgp_dot:
    ldrb w8, [x4]
    cbz w8, .Ljgp_have
    cmp w8, #46                     // '.'
    b.eq .Ljgp_have
    add x4, x4, #1
    b .Ljgp_dot
.Ljgp_have:
    sub x5, x4, x19                 // seg_len
    cbz x5, .Lj_ret_opt
    mov x6, x4
    cbz w8, 1f
    add x6, x6, #1
1:  mov x0, x27
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 2f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
2:  cmp w8, #123                    // '{' -> object key lookup
    b.eq .Ljgp_obj
    cmp w8, #91                     // '[' -> parse integer index
    b.ne .Lj_ret_opt
    mov x7, #0
    mov x9, #0
.Ljgp_pidx:
    cmp x9, x5
    b.hs .Ljgp_aidx
    ldrb w10, [x19, x9]
    sub w10, w10, #48
    cmp w10, #9
    b.hi .Lj_ret_opt
    mov x11, #10
    mul x7, x7, x11
    add x7, x7, x10
    add x9, x9, #1
    b .Ljgp_pidx
.Ljgp_aidx:
    // Inline NUL-safe array element lookup (idx = x7)
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 3f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
3:  cmp w8, #93                     // ']'
    b.eq .Lj_ret_opt
    mov x9, #0
.Ljgp_al:
    cmp x9, x7
    b.eq .Ljgp_ah
    bl .Lj_skip_val_nul
    cbz x0, .Lj_ret_opt
    add x9, x9, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 4f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
4:  cmp w8, #44                     // ','
    b.ne .Lj_ret_opt
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljgp_al
    bl .Lj_skip_ws_nul
    b .Ljgp_al
.Ljgp_ah:
    mov x27, x0
    mov x19, x6
    b .Ljgp_seg
.Ljgp_obj:
    mov x2, x19
    mov x3, x5
    mov x19, x6
    bl .Lj_find_key_nul
    cbz x0, .Lj_ret_opt
    mov x27, x0
    b .Ljgp_seg
.Ljgp_leaf:
    mov x0, x27
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cbz w8, .Lj_ret_opt
    cmp w8, #34
    b.ne .Ljgp_raw
    add x19, x0, #1
    mov x4, x19
    mov x5, #0
    mov w14, #34
    mov w15, #92
.Ljgpl_sc:
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Ljgpl_sc
    cmp w8, #34
    b.eq .Ljgpl_f
    mov x5, #1
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    b .Ljgpl_sc
.Ljgpl_f:
    cbnz x5, .Ljgpl_esc
    sub x4, x4, #1
    sub x22, x4, x19
    add x0, x22, #1
    blr x24
    mov x25, x0
    mov x1, x19
    mov x2, x22
    bl .Lj_memcpy
    strb wzr, [x25, x22]
    mov x1, #1
    str x1, [x23]
    str x25, [x23, #8]
    b .Lj_ret_opt
.Ljgpl_esc:
    sub x0, x19, #1
    mov x1, x4
    mov x2, x24
    bl .Lj_unescape_str
    cbz x0, .Lj_ret_opt
    mov x1, #1
    str x1, [x23]
    str x0, [x23, #8]
    b .Lj_ret_opt
.Ljgp_raw:
    mov x27, x0
    bl .Lj_skip_val_nul
    cbz x0, .Lj_ret_opt
    mov x1, x0
    mov x0, x27
    b .Lj_copy_slice_opt

// op 8: arrayLen(s) -> i64
.Lj_op_arrlen:
    mov x0, x20
    mov x1, x26
    mov x2, #-1
    bl .Lj_arr_elem
    mov x0, x2
    b .Lj_exit

// op 9: arrayGet(s, idx, out_opt) -> out_opt (str?)
.Lj_op_arrget:
    str xzr, [x23]
    str xzr, [x23, #8]
    cmp x21, #0
    b.lt .Lj_ret_opt
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_arr_elem
    cbz x0, .Lj_ret_opt
    b .Lj_copy_slice_opt

// op 10: stringifyStr(s) -> str ("..." with SIMD fast path when no escaping needed!)
.Lj_op_stringify:
    // Worst-case size = slen * 2 + 3 (if only single-char escapes) or slen * 6 + 3 (for \u00XX)
    // Pass 1: count extra bytes needed using 16B NEON!
    mov x0, x20
    mov x1, #0                      // extra
.Ljss_cnt:
    add x2, x0, #16
    cmp x2, x26
    b.hi .Ljss_cnt_sc
    ldr q0, [x0]
    cmeq v1.16b, v0.16b, v28.16b
    cmeq v2.16b, v0.16b, v29.16b
    cmhi v3.16b, v30.16b, v0.16b
    orr v1.16b, v1.16b, v2.16b
    orr v1.16b, v1.16b, v3.16b
    shrn v1.8b, v1.8h, #4
    fmov x3, d1
    cbnz x3, .Ljss_cnt_sc16
    add x0, x0, #16
    b .Ljss_cnt
.Ljss_cnt_sc16:
    mov x4, #16
.Ljss_c16l:
    ldrb w8, [x0], #1
    cmp w8, #34
    b.eq 1f
    cmp w8, #92
    b.eq 1f
    cmp w8, #32
    b.hs 2f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.eq 1f
    cmp w8, #8
    b.eq 1f
    cmp w8, #12
    b.eq 1f
    add x1, x1, #5
    b 2f
1:  add x1, x1, #1
2:  subs x4, x4, #1
    b.ne .Ljss_c16l
    b .Ljss_cnt
.Ljss_cnt_sc:
    cmp x0, x26
    b.hs .Ljss_alloc
    ldrb w8, [x0], #1
    cmp w8, #34
    b.eq 3f
    cmp w8, #92
    b.eq 3f
    cmp w8, #32
    b.hs .Ljss_cnt_sc
    cmp w8, #10
    b.eq 3f
    cmp w8, #13
    b.eq 3f
    cmp w8, #9
    b.eq 3f
    cmp w8, #8
    b.eq 3f
    cmp w8, #12
    b.eq 3f
    add x1, x1, #5
    b .Ljss_cnt_sc
3:  add x1, x1, #1
    b .Ljss_cnt_sc

.Ljss_alloc:
    add x27, x25, x1
    add x27, x27, #2                // quoted len
    add x0, x27, #1
    blr x24
    mov x28, x0                     // out_base
    mov w8, #34
    strb w8, [x0], #1
    cbnz x1, .Ljss_esc_emit
    // Zero-escape fast path: direct 16B NEON copy!
    mov x1, x20
    mov x2, x25
    bl .Lj_memcpy
    add x0, x28, x25
    add x0, x0, #1
    mov w8, #34
    strb w8, [x0], #1
    strb wzr, [x0]
    mov x0, x28
    b .Lj_exit

.Ljss_esc_emit:
    mov x2, x20
.Ljss_el:
    cmp x2, x26
    b.hs .Ljss_edone
    ldrb w8, [x2], #1
    cmp w8, #34
    b.eq .Lje_q
    cmp w8, #92
    b.eq .Lje_bs
    cmp w8, #32
    b.hs .Lje_raw
    cmp w8, #10
    b.eq .Lje_n
    cmp w8, #13
    b.eq .Lje_r
    cmp w8, #9
    b.eq .Lje_t
    cmp w8, #8
    b.eq .Lje_b
    cmp w8, #12
    b.eq .Lje_f
    // \u00XX
    mov w9, #92
    strb w9, [x0], #1
    mov w9, #117
    strb w9, [x0], #1
    mov w9, #48
    strb w9, [x0], #1
    strb w9, [x0], #1
    lsr w9, w8, #4
    add w9, w9, #48
    cmp w9, #57
    b.ls 4f
    add w9, w9, #39
4:  strb w9, [x0], #1
    and w9, w8, #15
    add w9, w9, #48
    cmp w9, #57
    b.ls 5f
    add w9, w9, #39
5:  strb w9, [x0], #1
    b .Ljss_el
    .Lje_q:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #34
    b .Lje_raw
    .Lje_bs: mov w9, #92
    strb w9, [x0], #1
    mov w8, #92
    b .Lje_raw
    .Lje_n:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #110
    b .Lje_raw
    .Lje_r:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #114
    b .Lje_raw
    .Lje_t:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #116
    b .Lje_raw
    .Lje_b:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #98
    b .Lje_raw
    .Lje_f:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #102
.Lje_raw:
    strb w8, [x0], #1
    b .Ljss_el
.Ljss_edone:
    mov w8, #34
    strb w8, [x0], #1
    strb wzr, [x0]
    mov x0, x28
    b .Lj_exit

// op 11: minify(s) -> str (strips all out-of-string whitespace with NEON string copy!)
.Lj_op_minify:
    add x0, x25, #1
    blr x24
    mov x28, x0                     // out_base
    mov x1, x0                      // dst
    mov x0, x20                     // src
.Ljm_loop:
    cmp x0, x26
    b.hs .Ljm_done
    ldrb w8, [x0]
    cmp w8, #32
    b.eq .Ljm_skip
    cmp w8, #10
    b.eq .Ljm_skip
    cmp w8, #13
    b.eq .Ljm_skip
    cmp w8, #9
    b.eq .Ljm_skip
    cmp w8, #34
    b.eq .Ljm_str
    strb w8, [x1], #1
    add x0, x0, #1
    b .Ljm_loop
.Ljm_skip:
    add x0, x0, #1
    b .Ljm_loop
.Ljm_str:
    strb w8, [x1], #1
    add x0, x0, #1
.Ljm_sl:
    add x2, x0, #16
    cmp x2, x26
    b.hi .Ljm_sc
    ldr q0, [x0]
    cmeq v1.16b, v0.16b, v28.16b
    cmeq v2.16b, v0.16b, v29.16b
    orr v1.16b, v1.16b, v2.16b
    shrn v1.8b, v1.8h, #4
    fmov x3, d1
    cbnz x3, .Ljm_sc
    str q0, [x1], #16
    add x0, x0, #16
    b .Ljm_sl
.Ljm_sc:
    cmp x0, x26
    b.hs .Ljm_done
    ldrb w8, [x0], #1
    strb w8, [x1], #1
    cmp w8, #34
    b.eq .Ljm_loop
    cmp w8, #92
    b.ne .Ljm_sl
    cmp x0, x26
    b.hs .Ljm_done
    ldrb w8, [x0], #1
    strb w8, [x1], #1
    b .Ljm_sl
.Ljm_done:
    strb wzr, [x1]
    mov x0, x28
    b .Lj_exit

// op 12: countMatches(ndjson=x20, key=x21, val=x22) -> i64
// Ultra-fast NEON 2-byte ("<key>" first+last) scanner across multi-MB NDJSON/JSON!
.Lj_op_count:
    mov x0, x21
    bl .Lj_strlen
    mov x27, x0                     // key_len
    cbz x27, .Lj_ret0
    mov x0, x22
    bl .Lj_strlen
    mov x28, x0                     // val_len

    // Build quoted key `"key"` on stack (max 128B)
    cmp x27, #120
    b.hi .Lj_ret0
    sub sp, sp, #128
    mov x19, sp
    mov w8, #34
    strb w8, [x19]
    add x0, x19, #1
    mov x1, x21
    mov x2, x27
    bl .Lj_memcpy
    add x3, x27, #1
    mov w8, #34
    strb w8, [x19, x3]
    add x4, x27, #2                 // needle_len = key_len + 2
    sub x5, x4, #1                  // nlen - 1 (last byte is '"', first byte is '"', key[0] is at +1!)
    // Use first = key[0] at offset +1 AND last = '"' at offset nlen-1 for super-low false positive rate!
    ldrb w6, [x19, #1]              // key[0]
    dup v1.16b, w6                  // v1 = splat(key[0])
    dup v2.16b, w8                  // v2 = splat('"')

    mov x0, x20                     // p = ndjson
    mov x10, #0                     // count = 0
    cmp x25, x4
    b.lo .Ljc_done
    sub x11, x26, x4                // last valid start

.Ljc_vec32:
    add x12, x0, #32
    cmp x12, x11
    b.hi .Ljc_vec
    add x14, x0, #1
    add x15, x0, x5
    ldp q0, q4, [x14]               // p[1..32] == key[0]
    ldp q3, q5, [x15]               // p[nlen-1..+31] == '"'
    cmeq v0.16b, v0.16b, v1.16b
    cmeq v3.16b, v3.16b, v2.16b
    cmeq v4.16b, v4.16b, v1.16b
    cmeq v5.16b, v5.16b, v2.16b
    and v0.16b, v0.16b, v3.16b
    and v4.16b, v4.16b, v5.16b
    orr v6.16b, v0.16b, v4.16b
    shrn v6.8b, v6.8h, #4
    fmov x7, d6
    cbnz x7, .Ljc_v32_hit
    add x0, x0, #32
    b .Ljc_vec32
.Ljc_v32_hit:
    shrn v0.8b, v0.8h, #4
    fmov x7, d0
    cbnz x7, .Ljc_vcand
    add x0, x0, #16
    shrn v4.8b, v4.8h, #4
    fmov x7, d4
    cbnz x7, .Ljc_vcand
    add x0, x0, #16
    b .Ljc_vec32

.Ljc_vec:
    add x12, x0, #16
    cmp x12, x11
    b.hi .Ljc_tail
    ldr q0, [x0, #1]                // p[1..16] == key[0]
    ldr q3, [x0, x5]                // p[nlen-1..+15] == '"'
    cmeq v0.16b, v0.16b, v1.16b
    cmeq v3.16b, v3.16b, v2.16b
    and v0.16b, v0.16b, v3.16b
    shrn v0.8b, v0.8h, #4
    fmov x7, d0
    cbz x7, .Ljc_vnext
.Ljc_vcand:
    rbit x8, x7
    clz x8, x8
    lsr x9, x8, #2                  // lane 0..15
    add x13, x0, x9                 // cand = p + lane
    ldrb w14, [x13]
    cmp w14, #34                    // opening '"'?
    b.ne .Ljc_vmiss
    // Verify remaining key bytes [2..key_len]
    mov x14, #2
.Ljc_kcmp:
    cmp x14, x5
    b.hs .Ljc_khit
    ldrb w15, [x13, x14]
    ldrb w16, [x19, x14]
    cmp w15, w16
    b.ne .Ljc_vmiss
    add x14, x14, #1
    b .Ljc_kcmp
.Ljc_khit:
    // After `"key"`: skip ws, expect ':', skip ws, then match val (quoted OR raw!)
    add x13, x13, x4
.Ljc_ws1:
    cmp x13, x26
    b.hs .Ljc_vmiss
    ldrb w15, [x13]
    cmp w15, #32
    b.eq 1f
    cmp w15, #9
    b.ne 2f
1:  add x13, x13, #1
    b .Ljc_ws1
2:  cmp w15, #58                    // ':'
    b.ne .Ljc_vmiss
    add x13, x13, #1
.Ljc_ws2:
    cmp x13, x26
    b.hs .Ljc_vmiss
    ldrb w15, [x13]
    cmp w15, #32
    b.eq 3f
    cmp w15, #9
    b.ne 4f
3:  add x13, x13, #1
    b .Ljc_ws2
4:  // Check if value is quoted string `"val"` or raw token `val`
    mov x17, #0                     // is_quoted
    cmp w15, #34
    b.ne .Ljc_vcmp_go
    mov x17, #1
    add x13, x13, #1
.Ljc_vcmp_go:
    add x14, x13, x28
    cmp x14, x26
    b.hi .Ljc_vmiss
    mov x14, #0
.Ljc_vcmp:
    cmp x14, x28
    b.hs .Ljc_vend
    ldrb w15, [x13, x14]
    ldrb w16, [x22, x14]
    cmp w15, w16
    b.ne .Ljc_vmiss
    add x14, x14, #1
    b .Ljc_vcmp
.Ljc_vend:
    cbz x17, .Ljc_vraw_end
    // Quoted: next byte MUST be '"'
    cmp x14, x26
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_vmiss
    ldrb w16, [x15]
    cmp w16, #34
    b.ne .Ljc_vmiss
    add x10, x10, #1
    b .Ljc_vmiss
.Ljc_vraw_end:
    // Raw value (number/bool/null): next byte must be delimiter (',' '}' ']' ws or EOF)
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_vinc
    ldrb w16, [x15]
    cmp w16, #44
    b.eq .Ljc_vinc
    cmp w16, #125
    b.eq .Ljc_vinc
    cmp w16, #93
    b.eq .Ljc_vinc
    cmp w16, #32
    b.ls .Ljc_vinc
    b .Ljc_vmiss
.Ljc_vinc:
    add x10, x10, #1
.Ljc_vmiss:
    lsl x9, x9, #2
    mov x8, #15
    lsl x8, x8, x9
    bic x7, x7, x8
    cbnz x7, .Ljc_vcand
.Ljc_vnext:
    add x0, x0, #16
    b .Ljc_vec32

.Ljc_tail:
    cmp x0, x11
    b.hi .Ljc_done
    ldrb w14, [x0]
    cmp w14, #34
    b.ne .Ljc_tn
    mov x14, #1
.Ljc_tk:
    cmp x14, x4
    b.hs .Ljc_thit
    ldrb w15, [x0, x14]
    ldrb w16, [x19, x14]
    cmp w15, w16
    b.ne .Ljc_tn
    add x14, x14, #1
    b .Ljc_tk
.Ljc_thit:
    add x13, x0, x4
.Ljc_tw1:
    cmp x13, x26
    b.hs .Ljc_tn
    ldrb w15, [x13]
    cmp w15, #32
    b.eq 5f
    cmp w15, #9
    b.ne 6f
5:  add x13, x13, #1
    b .Ljc_tw1
6:  cmp w15, #58
    b.ne .Ljc_tn
    add x13, x13, #1
.Ljc_tw2:
    cmp x13, x26
    b.hs .Ljc_tn
    ldrb w15, [x13]
    cmp w15, #32
    b.eq 7f
    cmp w15, #9
    b.ne 8f
7:  add x13, x13, #1
    b .Ljc_tw2
8:  mov x17, #0
    cmp w15, #34
    b.ne 9f
    mov x17, #1
    add x13, x13, #1
9:  add x14, x13, x28
    cmp x14, x26
    b.hi .Ljc_tn
    mov x14, #0
.Ljc_tvc:
    cmp x14, x28
    b.hs .Ljc_tve
    ldrb w15, [x13, x14]
    ldrb w16, [x22, x14]
    cmp w15, w16
    b.ne .Ljc_tn
    add x14, x14, #1
    b .Ljc_tvc
.Ljc_tve:
    cbz x17, .Ljc_traw
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_tn
    ldrb w16, [x15]
    cmp w16, #34
    b.ne .Ljc_tn
    add x10, x10, #1
    b .Ljc_tn
.Ljc_traw:
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_tinc
    ldrb w16, [x15]
    cmp w16, #44
    b.eq .Ljc_tinc
    cmp w16, #125
    b.eq .Ljc_tinc
    cmp w16, #93
    b.eq .Ljc_tinc
    cmp w16, #32
    b.ls .Ljc_tinc
    b .Ljc_tn
.Ljc_tinc:
    add x10, x10, #1
.Ljc_tn:
    add x0, x0, #1
    b .Ljc_tail

.Ljc_done:
    add sp, sp, #128
    mov x0, x10
    b .Lj_exit

.Lj_ret_opt:
    mov x0, x23
    b .Lj_exit
.Lj_ret0:
    mov x0, #0
.Lj_exit:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
