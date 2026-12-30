// compiler/backend/arm64/regex_blob.s
// Pure-Assembly ARM64 NEON SIMD-Prefiltered Thompson NFA Regex Engine
// Zero libc, zero syscalls, zero heap during compilation, 100% PIC (0 relocations).
//
// Entry: _luma_a64_regex_start(x0=op, x1=pat, x2=text, x3=arg3, x4=alloc_fn, x5=vec_push_fn) -> x0
//   op 0: test(pat, text) -> bool (0|1)
//   op 1: find(pat, text, out_opt) -> out_opt (str?)
//   op 2: findIndex(pat, text, out_opt) -> out_opt (i64?)
//   op 3: count(pat, text) -> i64
//   op 4: findAll(pat, text, out_vec) -> out_vec (Vec<str>)
//   op 5: replace(pat, text, repl) -> str
//   op 6: replaceAll(pat, text, repl) -> str
//   op 7: split(pat, text, out_vec) -> out_vec (Vec<str>)
//
// Context layout at x19 (4096 bytes on stack):
//   +0    .. +1023 : states[128]     (8B each: +0 op, +1 arg1, +2 arg2, +3 pad, +4 u16 out1, +6 u16 out2)
//   +1024 .. +1535 : classes[16][32] (256-bit charclass bitmaps)
//   +1536 .. +2559 : start_cur[128]  (i64 leftmost match start per active state)
//   +2560 .. +3583 : start_nxt[128]  (i64 leftmost match start for next step)
//   +3584 .. +3839 : lit_buf[4][64]  (up to 4 unescaped literals for SIMD prefilters)
//   +3840 .. +3871 : lit_lens[4]     (i64[4])
//   +3872 .. +3903 : pf_bytes[4]     (4 bytes: multi-first bytes OR [lo, span])
//   +3904 : op
//   +3912 : pat
//   +3920 : text
//   +3928 : arg3 (repl or out_ptr)
//   +3936 : alloc_fn
//   +3944 : vec_push_fn
//   +3952 : pat_len
//   +3960 : text_len
//   +3968 : nstates
//   +3976 : nclasses
//   +3984 : flags (bit0=icase, bit1=multiline, bit2=dotall, bit3=has_lazy)
//   +3992 : pf_mode (0=general, 1=pure_lit, 2=pure_alt_lit, 3=lit_prefix, 4=multi_first, 5=anchored, 6=range_first)
//   +4000 : pf_count
//   +4008 : pat_cur
//   +4016 : pat_end
//   +4024 : comp_err
//   +4032 : repl_len
//   +4040 : tmp0
//   +4048 : tmp1
//   +4056 : tmp2
//
// Opcodes:
//   0 = OP_MATCH
//   1 = OP_CHAR   (arg1=byte, arg2=icase, out1=next)
//   2 = OP_ANY    (arg1=dotall, out1=next)
//   3 = OP_CLASS  (arg1=class_idx, out1=next)
//   4 = OP_SPLIT  (arg2=lazy, out1=branch1, out2=branch2)
//   5 = OP_JMP    (out1=target)
//   6 = OP_BOL    (arg1=multiline, out1=next)
//   7 = OP_EOL    (arg1=multiline, out1=next)
//   8 = OP_WB     (out1=next)
//   9 = OP_NWB    (out1=next)

.text
.balign 4
.globl _luma_a64_regex_start
_luma_a64_regex_start:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #4096
    mov x19, sp
    str xzr, [x19]                  // touch page (safe on 4KB guard pages)

    str x0, [x19, #3904]            // op
    str x1, [x19, #3912]            // pat
    str x2, [x19, #3920]            // text
    str x3, [x19, #3928]            // arg3
    str x4, [x19, #3936]            // alloc_fn
    str x5, [x19, #3944]            // vec_push_fn
    str xzr, [x19, #3968]           // nstates = 0
    str xzr, [x19, #3976]           // nclasses = 0
    str xzr, [x19, #3984]           // flags = 0
    str xzr, [x19, #3992]           // pf_mode = 0
    str xzr, [x19, #4000]           // pf_count = 0
    str xzr, [x19, #4024]           // comp_err = 0

    // Measure pat_len and text_len with NEON strlen
    mov x0, x1
    bl .Lr_strlen
    str x0, [x19, #3952]            // pat_len
    ldr x1, [x19, #3912]
    add x8, x1, x0
    str x1, [x19, #4008]            // pat_cur
    str x8, [x19, #4016]            // pat_end

    ldr x0, [x19, #3920]
    bl .Lr_strlen
    str x0, [x19, #3960]            // text_len

    // Pre-init out_opt / out_vec if applicable (so error path returns valid empty value)
    ldr x8, [x19, #3904]
    cmp x8, #1
    b.eq .Lr_init_opt
    cmp x8, #2
    b.eq .Lr_init_opt
    cmp x8, #4
    b.eq .Lr_init_vec
    cmp x8, #7
    b.eq .Lr_init_vec
    b .Lr_do_compile
.Lr_init_opt:
    ldr x9, [x19, #3928]
    stp xzr, xzr, [x9]
    b .Lr_do_compile
.Lr_init_vec:
    ldr x9, [x19, #3928]
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]

.Lr_do_compile:
    // Compile regex into NFA states + analyze 6-tier SIMD prefilter
    bl .Lr_compile
    ldr x8, [x19, #4024]
    cbnz x8, .Lr_comp_fail
    bl .Lr_analyze_pf

    // Dispatch operation
    ldr x8, [x19, #3904]
    cbz x8, .Lr_op_test
    cmp x8, #1
    b.eq .Lr_op_find
    cmp x8, #2
    b.eq .Lr_op_find_idx
    cmp x8, #3
    b.eq .Lr_op_count
    cmp x8, #4
    b.eq .Lr_op_find_all
    cmp x8, #5
    b.eq .Lr_op_replace
    cmp x8, #6
    b.eq .Lr_op_replace_all
    cmp x8, #7
    b.eq .Lr_op_split
    b .Lr_ret0

.Lr_comp_fail:
    ldr x8, [x19, #3904]
    cmp x8, #1
    b.eq .Lr_ret_arg3
    cmp x8, #2
    b.eq .Lr_ret_arg3
    cmp x8, #4
    b.eq .Lr_ret_arg3
    cmp x8, #7
    b.eq .Lr_ret_arg3
    cmp x8, #5
    b.eq .Lr_ret_text
    cmp x8, #6
    b.eq .Lr_ret_text
    b .Lr_ret0

.Lr_ret_text:
    ldr x0, [x19, #3920]
    b .Lr_exit
.Lr_ret_arg3:
    ldr x0, [x19, #3928]
    b .Lr_exit
.Lr_ret0:
    mov x0, #0
.Lr_exit:
    add sp, sp, #4096
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Low-level Helpers: NEON strlen, memcpy, hex digit, is_word
// ============================================================================
// .Lr_strlen(x0=s) -> x0=len (clobbers x8..x11, v0..v1)
.Lr_strlen:
    mov x8, x0
    cbz x8, .Lrsl_zero
    and x9, x8, #15
    cbz x9, .Lrsl_vec
.Lrsl_al:
    ldrb w10, [x8]
    cbz w10, .Lrsl_done
    add x8, x8, #1
    tst x8, #15
    b.ne .Lrsl_al
.Lrsl_vec:
    ldr q0, [x8]
    cmeq v0.16b, v0.16b, #0
    shrn v0.8b, v0.8h, #4
    fmov x10, d0
    cbnz x10, .Lrsl_hit
    add x8, x8, #16
    b .Lrsl_vec
.Lrsl_hit:
    rbit x10, x10
    clz x10, x10
    add x8, x8, x10, lsr #2
.Lrsl_done:
    sub x0, x8, x0
    ret
.Lrsl_zero:
    mov x0, #0
    ret

// .Lr_memcpy(x0=dst, x1=src, x2=len) (clobbers x8..x10, q0)
.Lr_memcpy:
    cbz x2, .Lrmc_ret
    mov x8, x0
    mov x9, x1
    mov x10, x2
.Lrmc_16:
    cmp x10, #16
    b.lo .Lrmc_1
    ldr q0, [x9], #16
    str q0, [x8], #16
    sub x10, x10, #16
    b .Lrmc_16
.Lrmc_1:
    cbz x10, .Lrmc_ret
    ldrb w11, [x9], #1
    strb w11, [x8], #1
    sub x10, x10, #1
    b .Lrmc_1
.Lrmc_ret:
    ret

// .Lr_is_word(w0=byte) -> w0=0|1
.Lr_is_word:
    sub w8, w0, #48
    cmp w8, #10
    b.lo .Lriw_1
    orr w8, w0, #32
    sub w8, w8, #97
    cmp w8, #26
    b.lo .Lriw_1
    cmp w0, #95
    b.eq .Lriw_1
    mov w0, #0
    ret
.Lriw_1:
    mov w0, #1
    ret

// .Lr_hex_val(w0=ch) -> w0=0..15 or -1
.Lr_hex_val:
    sub w8, w0, #48
    cmp w8, #10
    b.lo .Lrhv_ok
    orr w8, w0, #32
    sub w8, w8, #97
    cmp w8, #6
    b.lo .Lrhv_af
    mov w0, #-1
    ret
.Lrhv_af:
    add w8, w8, #10
.Lrhv_ok:
    mov w0, w8
    ret

// .Lr_set_class_bit(x0=class_ptr, w1=byte, w2=icase)
.Lr_set_class_bit:
    and w8, w1, #255
    lsr w9, w8, #3
    and w10, w8, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x0, x9]
    orr w12, w12, w11
    strb w12, [x0, x9]
    cbz w2, .Lrscb_ret
    orr w13, w8, #32
    sub w14, w13, #97
    cmp w14, #26
    b.hs .Lrscb_ret
    eor w8, w8, #32
    lsr w9, w8, #3
    and w10, w8, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x0, x9]
    orr w12, w12, w11
    strb w12, [x0, x9]
.Lrscb_ret:
    ret

// .Lr_fill_predef_class(x0=class_ptr, w1=letter 'd','D','w','W','s','S')
.Lr_fill_predef_class:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    mov x20, x0
    mov w21, w1
    // Determine if uppercase (negated)
    mov w9, #0
    cmp w21, #97
    b.hs .Lfpc_lc
    mov w9, #1
    orr w21, w21, #32
.Lfpc_lc:
    // Loop c = 0..255
    mov w8, #0
.Lfpc_l:
    cmp w21, #100                   // 'd'
    b.eq .Lfpc_d
    cmp w21, #119                   // 'w'
    b.eq .Lfpc_w
    // 's': space(32), \t(9), \n(10), \v(11), \f(12), \r(13)
    cmp w8, #32
    b.eq .Lfpc_y
    sub w10, w8, #9
    cmp w10, #5
    b.lo .Lfpc_y
    b .Lfpc_n
.Lfpc_d:
    sub w10, w8, #48
    cmp w10, #10
    b.lo .Lfpc_y
    b .Lfpc_n
.Lfpc_w:
    sub w10, w8, #48
    cmp w10, #10
    b.lo .Lfpc_y
    orr w10, w8, #32
    sub w10, w10, #97
    cmp w10, #26
    b.lo .Lfpc_y
    cmp w8, #95
    b.eq .Lfpc_y
.Lfpc_n:
    cbnz w9, .Lfpc_set
    b .Lfpc_nx
.Lfpc_y:
    cbnz w9, .Lfpc_nx
.Lfpc_set:
    lsr w10, w8, #3
    and w11, w8, #7
    mov w12, #1
    lsl w12, w12, w11
    ldrb w13, [x20, x10]
    orr w13, w13, w12
    strb w13, [x20, x10]
.Lfpc_nx:
    add w8, w8, #1
    cmp w8, #256
    b.lo .Lfpc_l
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Regex Compiler (Recursive Descent -> 128-State NFA on stack)
// ============================================================================
// .Lr_emit(w0=op, w1=arg1, w2=arg2, w3=out1, w4=out2) -> w0=state_idx (or -1 on overflow)
.Lr_emit:
    ldr x8, [x19, #3968]
    cmp x8, #127
    b.hs .Lrem_full
    add x9, x19, x8, lsl #3
    strb w0, [x9, #0]
    strb w1, [x9, #1]
    strb w2, [x9, #2]
    strb wzr, [x9, #3]
    strh w3, [x9, #4]
    strh w4, [x9, #6]
    mov x0, x8
    add x8, x8, #1
    str x8, [x19, #3968]
    ret
.Lrem_full:
    mov x8, #1
    str x8, [x19, #4024]
    mov x0, #-1
    ret

// .Lr_shift_states(x0=a0, x1=a1): shifts states[a0..a1-1] to [a0+1..a1], relocates out1/out2 in [a0..a1] by +1
.Lr_shift_states:
    ldr x8, [x19, #3968]
    cmp x8, #127
    b.hs .Lrsh_err
    mov x9, x1
.Lrsh_l:
    cmp x9, x0
    b.ls .Lrsh_done
    sub x9, x9, #1
    add x10, x19, x9, lsl #3
    ldr x11, [x10]                  // load full 8-byte state
    // Relocate out1 (bits 32..47) and out2 (bits 48..63)
    ubfx x12, x11, #32, #16
    cmp x12, x0
    b.lo .Lrsh_o2
    cmp x12, x1
    b.hi .Lrsh_o2
    add x12, x12, #1
    bfi x11, x12, #32, #16
.Lrsh_o2:
    ubfx x12, x11, #48, #16
    cmp x12, x0
    b.lo .Lrsh_st
    cmp x12, x1
    b.hi .Lrsh_st
    add x12, x12, #1
    bfi x11, x12, #48, #16
.Lrsh_st:
    str x11, [x10, #8]
    b .Lrsh_l
.Lrsh_done:
    add x8, x8, #1
    str x8, [x19, #3968]
    ret
.Lrsh_err:
    mov x8, #1
    str x8, [x19, #4024]
    ret

// .Lr_clone_states(x0=a0, x1=a1) -> x0=new_start (clones [a0..a1-1] to nstates, relocates out1/out2 in [a0..a1])
.Lr_clone_states:
    ldr x8, [x19, #3968]            // dst_start = nstates
    sub x9, x1, x0                  // count = a1 - a0
    add x10, x8, x9
    cmp x10, #127
    b.hs .Lrcl_err
    sub x13, x8, x0                 // delta = dst_start - a0
    mov x14, #0
.Lrcl_l:
    cmp x14, x9
    b.hs .Lrcl_done
    add x11, x0, x14
    add x11, x19, x11, lsl #3
    ldr x12, [x11]
    ubfx x15, x12, #32, #16
    cmp x15, x0
    b.lo .Lrcl_o2
    cmp x15, x1
    b.hi .Lrcl_o2
    add x15, x15, x13
    bfi x12, x15, #32, #16
.Lrcl_o2:
    ubfx x15, x12, #48, #16
    cmp x15, x0
    b.lo .Lrcl_st
    cmp x15, x1
    b.hi .Lrcl_st
    add x15, x15, x13
    bfi x12, x15, #48, #16
.Lrcl_st:
    add x11, x8, x14
    add x11, x19, x11, lsl #3
    str x12, [x11]
    add x14, x14, #1
    b .Lrcl_l
.Lrcl_done:
    str x10, [x19, #3968]
    mov x0, x8
    ret
.Lrcl_err:
    mov x8, #1
    str x8, [x19, #4024]
    mov x0, x8
    ret

// .Lr_compile(): parses inline flags (?ims), compiles expr, emits OP_MATCH
.Lr_compile:
    stp x29, x30, [sp, #-16]!
    // Check inline flags prefix "(?i)", "(?m)", "(?s)", "(?ims)"
    ldr x8, [x19, #4008]            // pat_cur
    ldr x9, [x19, #4016]            // pat_end
    sub x10, x9, x8
    cmp x10, #3
    b.lo .Lrc_go
    ldrb w11, [x8]
    cmp w11, #40                    // '('
    b.ne .Lrc_go
    ldrb w11, [x8, #1]
    cmp w11, #63                    // '?'
    b.ne .Lrc_go
    add x12, x8, #2
    mov x13, #0                     // candidate flags
.Lrc_fl:
    cmp x12, x9
    b.hs .Lrc_go
    ldrb w11, [x12]
    cmp w11, #41                    // ')'
    b.eq .Lrc_fl_ok
    cmp w11, #105                   // 'i'
    b.eq .Lrc_fi
    cmp w11, #109                   // 'm'
    b.eq .Lrc_fm
    cmp w11, #115                   // 's'
    b.eq .Lrc_fs
    b .Lrc_go                       // not a pure flag group (e.g. "(?:")
.Lrc_fi:
    orr x13, x13, #1
    add x12, x12, #1
    b .Lrc_fl
.Lrc_fm:
    orr x13, x13, #2
    add x12, x12, #1
    b .Lrc_fl
.Lrc_fs:
    orr x13, x13, #4
    add x12, x12, #1
    b .Lrc_fl
.Lrc_fl_ok:
    str x13, [x19, #3984]           // flags
    add x12, x12, #1
    str x12, [x19, #4008]           // advance pat_cur past "(?ims)"
.Lrc_go:
    bl .Lr_parse_expr
    ldr x8, [x19, #4024]
    cbnz x8, .Lrc_ret
    // Must have consumed entire pattern
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.ne .Lrc_err
    // Emit OP_MATCH
    mov w0, #0
    mov w1, #0
    mov w2, #0
    mov w3, #0xFFFF
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrc_ret
.Lrc_err:
    mov x8, #1
    str x8, [x19, #4024]
.Lrc_ret:
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_expr(): branch ('|' branch)*
// Uses 128 bytes on stack for up to 16 end_jmp indices.
.Lr_parse_expr:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    sub sp, sp, #128
    ldr x20, [x19, #3968]           // b0 = start of first branch
    bl .Lr_parse_branch
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpe_ret
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpe_ret
    ldrb w10, [x8]
    cmp w10, #124                   // '|'
    b.ne .Lrpe_ret

    // Alternation! Record end_jmps in [sp] (x21 = count), x22 = current split idx
    mov x21, #0
.Lrpe_alt:
    // Current branch is [x20 .. nstates-1]. Shift it up by 1 so SPLIT lives at x20!
    mov x0, x20
    ldr x1, [x19, #3968]
    bl .Lr_shift_states
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpe_ret
    // Emit OP_JMP at end of this branch to jump to final join point
    mov w0, #5                      // OP_JMP
    mov w1, #0
    mov w2, #0
    mov w3, #0xFFFF
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpe_ret
    cmp x21, #16
    b.hs .Lrpe_err
    str x0, [sp, x21, lsl #3]
    add x21, x21, #1
    // Fill SPLIT at x20: out1 = x20 + 1, out2 = nstates (start of next branch!)
    ldr x23, [x19, #3968]           // next_b0
    add x10, x19, x20, lsl #3
    mov w11, #4                     // OP_SPLIT
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    add w12, w20, #1
    strh w12, [x10, #4]             // out1 = shifted branch start
    strh w23, [x10, #6]             // out2 = next branch start

    // Consume '|'
    ldr x8, [x19, #4008]
    add x8, x8, #1
    str x8, [x19, #4008]
    mov x20, x23                    // next branch starts at x23
    bl .Lr_parse_branch
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpe_ret
    // Another '|' ?
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpe_patch
    ldrb w10, [x8]
    cmp w10, #124                   // '|'
    b.eq .Lrpe_alt

.Lrpe_patch:
    // Patch all saved end_jmps to nstates
    ldr x12, [x19, #3968]
    mov x13, #0
.Lrpe_pl:
    cmp x13, x21
    b.hs .Lrpe_ret
    ldr x14, [sp, x13, lsl #3]
    add x15, x19, x14, lsl #3
    strh w12, [x15, #4]
    add x13, x13, #1
    b .Lrpe_pl

.Lrpe_err:
    mov x8, #1
    str x8, [x19, #4024]
.Lrpe_ret:
    add sp, sp, #128
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_branch(): piece* until end, '|', or ')'
.Lr_parse_branch:
    stp x29, x30, [sp, #-16]!
.Lrpb_l:
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpb_ret
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpb_ret
    ldrb w10, [x8]
    cmp w10, #124                   // '|'
    b.eq .Lrpb_ret
    cmp w10, #41                    // ')'
    b.eq .Lrpb_ret
    bl .Lr_parse_piece
    b .Lrpb_l
.Lrpb_ret:
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_piece(): atom followed by optional quantifier (*, +, ?, {n,m}) and optional lazy '?'
.Lr_parse_piece:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    ldr x20, [x19, #3968]           // a0 = start of atom
    bl .Lr_parse_atom
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    ldr x21, [x19, #3968]           // a1 = end of atom
    cmp x20, x21
    b.eq .Lrpp_ret                  // empty group ()

    // Check for quantifier
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpp_ret
    ldrb w10, [x8]
    cmp w10, #42                    // '*'
    b.eq .Lrpp_star
    cmp w10, #43                    // '+'
    b.eq .Lrpp_plus
    cmp w10, #63                    // '?'
    b.eq .Lrpp_quest
    cmp w10, #123                   // '{'
    b.eq .Lrpp_brace
    b .Lrpp_ret

// Helper check lazy '?' after consuming quantifier -> w22 = 0|1
.Lrpp_star:
    add x8, x8, #1
    str x8, [x19, #4008]
    bl .Lr_chk_lazy
    mov w22, w0
    // Shift [a0..a1-1] up by 1 -> SPLIT at a0, atom at [a0+1..a1], JMP(a0) at a1+1
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    // Emit JMP back to a0 at a1+1
    mov w0, #5                      // OP_JMP
    mov w1, #0
    mov w2, #0
    mov w3, w20
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    // Write SPLIT at a0: greedy out1=a0+1, out2=nstates; lazy out1=nstates, out2=a0+1 (arg2=w22)
    ldr x12, [x19, #3968]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb w22, [x10, #2]
    strb wzr, [x10, #3]
    add w13, w20, #1
    cbnz w22, .Lrpp_s_lz
    strh w13, [x10, #4]
    strh w12, [x10, #6]
    b .Lrpp_ret
.Lrpp_s_lz:
    strh w12, [x10, #4]
    strh w13, [x10, #6]
    b .Lrpp_ret

.Lrpp_plus:
    add x8, x8, #1
    str x8, [x19, #4008]
    bl .Lr_chk_lazy
    mov w22, w0
    // Append SPLIT at a1: greedy out1=a0, out2=a1+1; lazy out1=a1+1, out2=a0
    mov w0, #4
    mov w1, #0
    mov w2, w22
    add w13, w21, #1
    cbnz w22, .Lrpp_p_lz
    mov w3, w20
    mov w4, w13
    bl .Lr_emit
    b .Lrpp_ret
.Lrpp_p_lz:
    mov w3, w13
    mov w4, w20
    bl .Lr_emit
    b .Lrpp_ret

.Lrpp_quest:
    add x8, x8, #1
    str x8, [x19, #4008]
    bl .Lr_chk_lazy
    mov w22, w0
    // Shift [a0..a1-1] up by 1 -> SPLIT at a0, atom at [a0+1..a1], exit at a1+1=nstates
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    ldr x12, [x19, #3968]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb w22, [x10, #2]
    strb wzr, [x10, #3]
    add w13, w20, #1
    cbnz w22, .Lrpp_q_lz
    strh w13, [x10, #4]
    strh w12, [x10, #6]
    b .Lrpp_ret
.Lrpp_q_lz:
    strh w12, [x10, #4]
    strh w13, [x10, #6]
    b .Lrpp_ret

// {n}, {n,}, {n,m} with optional lazy '?'
.Lrpp_brace:
    // Save pat_cur in case it's not a valid {n,m}
    add x11, x8, #1                 // p = after '{'
    mov x12, #0                     // min_n = 0
    mov x14, #0                     // has_d1
.Lrpb_n1:
    cmp x11, x9
    b.hs .Lrpp_ret                  // not a valid brace quantifier -> treat '{' literally next? Wait, '{' wasn't consumed!
    ldrb w10, [x11]
    sub w15, w10, #48
    cmp w15, #10
    b.hs .Lrpb_c1
    mov x16, #10
    mul x12, x12, x16
    add x12, x12, x15
    mov x14, #1
    add x11, x11, #1
    cmp x12, #64
    b.hi .Lrpp_err
    b .Lrpb_n1
.Lrpb_c1:
    cbz x14, .Lrpp_ret
    mov x13, x12                    // max_m = min_n by default
    cmp w10, #125                   // '}'
    b.eq .Lrpb_ok
    cmp w10, #44                    // ','
    b.ne .Lrpp_ret
    add x11, x11, #1
    cmp x11, x9
    b.hs .Lrpp_ret
    ldrb w10, [x11]
    cmp w10, #125                   // '{n,}' unbounded
    b.eq .Lrpb_unb
    mov x13, #0
    mov x14, #0
.Lrpb_n2:
    cmp x11, x9
    b.hs .Lrpp_ret
    ldrb w10, [x11]
    sub w15, w10, #48
    cmp w15, #10
    b.hs .Lrpb_c2
    mov x16, #10
    mul x13, x13, x16
    add x13, x13, x15
    mov x14, #1
    add x11, x11, #1
    cmp x13, #64
    b.hi .Lrpp_err
    b .Lrpb_n2
.Lrpb_c2:
    cbz x14, .Lrpp_ret
    cmp w10, #125                   // '}'
    b.ne .Lrpp_ret
    cmp x13, x12
    b.lo .Lrpp_err
    b .Lrpb_ok
.Lrpb_unb:
    mov x13, #-1                    // unbounded
.Lrpb_ok:
    add x11, x11, #1                // consume '}'
    str x11, [x19, #4008]
    stp x12, x13, [sp, #-16]!       // save min_n, max_m
    bl .Lr_chk_lazy
    mov w22, w0
    ldp x12, x13, [sp], #16
    // Handle min_n == 0 special case: first copy at [x20..x21) becomes optional or removed!
    cbnz x12, .Lrpb_min_pos
    // min_n == 0:
    cmp x13, #0
    b.eq .Lrpb_zero0
    cmp x13, #-1
    b.eq .Lrpb_z_star
    // {0, m} (m >= 1): emit m-1 optional clones after turning [x20..x21) optional!
    sub x23, x13, #1                // extra optional copies = m - 1
    // First clone (m-1) copies BEFORE turning original into SPLIT? Actually turn [x20..x21) into optional LAST or clone from [x20..x21) first!
    // Even simpler: save original [x20..x21) as source, emit (m-1) optional copies of it, THEN shift [x20..x21) to make first copy optional!
    // Wait: if we shift [x20..x21), states after x21 would be overwritten! So make [x20..x21) optional FIRST, then clone from [x20+1..x21+1)!
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    ldr x14, [x19, #3968]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb w22, [x10, #2]
    strb wzr, [x10, #3]
    add w15, w20, #1
    cbnz w22, .Lrpb_z0_lz
    strh w15, [x10, #4]
    strh w14, [x10, #6]
    b .Lrpb_z0_nx
.Lrpb_z0_lz:
    strh w14, [x10, #4]
    strh w15, [x10, #6]
.Lrpb_z0_nx:
    add x20, x20, #1                // body source is now [x20..x21)
    add x21, x21, #1
    b .Lrpb_opt_loop

.Lrpb_zero0:
    // {0}: discard atom [x20..x21)
    str x20, [x19, #3968]
    b .Lrpp_ret

.Lrpb_z_star:
    // {0,} == *
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    mov w0, #5
    mov w1, #0
    mov w2, #0
    mov w3, w20
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    ldr x14, [x19, #3968]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb w22, [x10, #2]
    strb wzr, [x10, #3]
    add w15, w20, #1
    cbnz w22, .Lrpb_zs_lz
    strh w15, [x10, #4]
    strh w14, [x10, #6]
    b .Lrpp_ret
.Lrpb_zs_lz:
    strh w14, [x10, #4]
    strh w15, [x10, #6]
    b .Lrpp_ret

.Lrpb_min_pos:
    // min_n >= 1: emit (min_n - 1) mandatory clones of [x20..x21)
    stp x12, x13, [sp, #-16]!
    sub x23, x12, #1
    mov x16, x20                    // last_copy_start = x20
.Lrpb_req_l:
    cbz x23, .Lrpb_req_done
    mov x0, x20
    mov x1, x21
    bl .Lr_clone_states
    mov x16, x0                     // last_copy_start
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpb_pop_ret
    sub x23, x23, #1
    b .Lrpb_req_l
.Lrpb_req_done:
    ldp x12, x13, [sp], #16
    cmp x13, #-1
    b.eq .Lrpb_unb_tail
    sub x23, x13, x12               // opt_count = max_m - min_n
.Lrpb_opt_loop:
    cbz x23, .Lrpp_ret
    // Emit placeholder SPLIT, clone [x20..x21), patch SPLIT to (body, nstates)
    mov w0, #4
    mov w1, #0
    mov w2, w22
    mov w3, #0xFFFF
    mov w4, #0xFFFF
    bl .Lr_emit
    mov x14, x0                     // split_idx
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    stp x14, xzr, [sp, #-16]!
    mov x0, x20
    mov x1, x21
    bl .Lr_clone_states
    ldp x14, xzr, [sp], #16
    mov x15, x0                     // body_start
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpp_ret
    ldr x16, [x19, #3968]           // skip_target
    add x10, x19, x14, lsl #3
    cbnz w22, .Lrpb_ol_lz
    strh w15, [x10, #4]
    strh w16, [x10, #6]
    b .Lrpb_ol_nx
.Lrpb_ol_lz:
    strh w16, [x10, #4]
    strh w15, [x10, #6]
.Lrpb_ol_nx:
    sub x23, x23, #1
    b .Lrpb_opt_loop

.Lrpb_unb_tail:
    // {n,} where n >= 1: last copy starts at x16, append SPLIT back to x16 (same as '+' on last copy!)
    ldr x14, [x19, #3968]
    add w15, w14, #1
    mov w0, #4
    mov w1, #0
    mov w2, w22
    cbnz w22, .Lrpb_ut_lz
    mov w3, w16
    mov w4, w15
    bl .Lr_emit
    b .Lrpp_ret
.Lrpb_ut_lz:
    mov w3, w15
    mov w4, w16
    bl .Lr_emit
    b .Lrpp_ret

.Lrpb_pop_ret:
    add sp, sp, #16
    b .Lrpp_ret
.Lrpp_err:
    mov x8, #1
    str x8, [x19, #4024]
.Lrpp_ret:
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_chk_lazy() -> w0=0|1 (consumes '?' if present and sets flags bit 3)
.Lr_chk_lazy:
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrclz_0
    ldrb w10, [x8]
    cmp w10, #63                    // '?'
    b.ne .Lrclz_0
    add x8, x8, #1
    str x8, [x19, #4008]
    ldr x11, [x19, #3984]
    orr x11, x11, #8                // has_lazy
    str x11, [x19, #3984]
    mov w0, #1
    ret
.Lrclz_0:
    mov w0, #0
    ret

// .Lr_parse_atom(): parses single regex atom
.Lr_parse_atom:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #4008]

    cmp w10, #40                    // '('
    b.eq .Lrpa_grp
    cmp w10, #91                    // '['
    b.eq .Lrpa_cls
    cmp w10, #46                    // '.'
    b.eq .Lrpa_any
    cmp w10, #94                    // '^'
    b.eq .Lrpa_bol
    cmp w10, #36                    // '$'
    b.eq .Lrpa_eol
    cmp w10, #92                    // '\\'
    b.eq .Lrpa_esc
    cmp w10, #42                    // unescaped '*', '+', '?' -> error
    b.eq .Lrpa_err
    cmp w10, #43
    b.eq .Lrpa_err
    cmp w10, #63
    b.eq .Lrpa_err

.Lrpa_char:
    // Emit OP_CHAR(w10, icase)
    ldr x11, [x19, #3984]
    and w2, w11, #1                 // icase
    mov w1, w10
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #1                      // OP_CHAR
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_any:
    ldr x11, [x19, #3984]
    ubfx w1, w11, #2, #1            // dotall
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #2                      // OP_ANY
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_bol:
    ldr x11, [x19, #3984]
    ubfx w1, w11, #1, #1            // multiline
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #6                      // OP_BOL
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_eol:
    ldr x11, [x19, #3984]
    ubfx w1, w11, #1, #1            // multiline
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #7                      // OP_EOL
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_grp:
    // Optional "(?:" non-capturing prefix
    cmp x8, x9
    b.hs .Lrpa_err
    sub x11, x9, x8
    cmp x11, #2
    b.lo .Lrpa_g_in
    ldrb w12, [x8]
    cmp w12, #63                    // '?'
    b.ne .Lrpa_g_in
    ldrb w12, [x8, #1]
    cmp w12, #58                    // ':'
    b.ne .Lrpa_g_in
    add x8, x8, #2
    str x8, [x19, #4008]
.Lrpa_g_in:
    bl .Lr_parse_expr
    ldr x8, [x19, #4024]
    cbnz x8, .Lrpa_ret
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    cmp w10, #41                    // ')'
    b.ne .Lrpa_err
    add x8, x8, #1
    str x8, [x19, #4008]
    b .Lrpa_ret

.Lrpa_esc:
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #4008]
    cmp w10, #98                    // '\b'
    b.eq .Lrpa_wb
    cmp w10, #66                    // '\B'
    b.eq .Lrpa_nwb
    cmp w10, #100                   // '\d'
    b.eq .Lrpa_pcls
    cmp w10, #68                    // '\D'
    b.eq .Lrpa_pcls
    cmp w10, #119                   // '\w'
    b.eq .Lrpa_pcls
    cmp w10, #87                    // '\W'
    b.eq .Lrpa_pcls
    cmp w10, #115                   // '\s'
    b.eq .Lrpa_pcls
    cmp w10, #83                    // '\S'
    b.eq .Lrpa_pcls
    cmp w10, #110                   // '\n'
    b.ne 1f
    mov w10, #10
    b .Lrpa_char
1:  cmp w10, #114                   // '\r'
    b.ne 2f
    mov w10, #13
    b .Lrpa_char
2:  cmp w10, #116                   // '\t'
    b.ne 3f
    mov w10, #9
    b .Lrpa_char
3:  cmp w10, #102                   // '\f'
    b.ne 4f
    mov w10, #12
    b .Lrpa_char
4:  cmp w10, #118                   // '\v'
    b.ne 5f
    mov w10, #11
    b .Lrpa_char
5:  cmp w10, #120                   // '\xHH'
    b.ne .Lrpa_char
    sub x11, x9, x8
    cmp x11, #2
    b.lo .Lrpa_err
    ldrb w0, [x8]
    bl .Lr_hex_val
    cmp w0, #0
    b.lt .Lrpa_err
    lsl w20, w0, #4
    ldr x8, [x19, #4008]
    ldrb w0, [x8, #1]
    bl .Lr_hex_val
    cmp w0, #0
    b.lt .Lrpa_err
    orr w10, w20, w0
    ldr x8, [x19, #4008]
    add x8, x8, #2
    str x8, [x19, #4008]
    b .Lrpa_char

.Lrpa_wb:
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #8
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret
.Lrpa_nwb:
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #9
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_pcls:
    // Allocate a class bitmap for \d \D \w \W \s \S
    ldr x20, [x19, #3976]
    cmp x20, #16
    b.hs .Lrpa_err
    add x11, x20, #1
    str x11, [x19, #3976]
    add x0, x19, #1024
    add x0, x0, x20, lsl #5
    stp xzr, xzr, [x0]
    stp xzr, xzr, [x0, #16]
    mov w1, w10
    bl .Lr_fill_predef_class
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #3                      // OP_CLASS
    mov w1, w20
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_cls:
    // Allocate class bitmap [x20 = ci], x21 = negate flag
    ldr x20, [x19, #3976]
    cmp x20, #16
    b.hs .Lrpa_err
    add x11, x20, #1
    str x11, [x19, #3976]
    add x12, x19, #1024
    add x12, x12, x20, lsl #5       // class_ptr
    stp xzr, xzr, [x12]
    stp xzr, xzr, [x12, #16]

    mov x21, #0                     // negate = 0
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    cmp w10, #94                    // '^'
    b.ne .Lrpa_cl_first
    mov x21, #1
    add x8, x8, #1
    str x8, [x19, #4008]
.Lrpa_cl_first:
    // Allow literal ']' as very first item inside [...]
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    cmp w10, #93
    b.ne .Lrpa_cl_l
    add x8, x8, #1
    str x8, [x19, #4008]
    add x0, x19, #1024
    add x0, x0, x20, lsl #5
    mov w1, #93
    mov w2, #0
    bl .Lr_set_class_bit
.Lrpa_cl_l:
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #4008]
    cmp w10, #93                    // ']'
    b.eq .Lrpa_cl_end
    // Check escape inside [...]
    cmp w10, #92
    b.ne .Lrpa_cl_c1
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #4008]
    cmp w10, #100
    b.eq .Lrpa_cl_pd
    cmp w10, #68
    b.eq .Lrpa_cl_pd
    cmp w10, #119
    b.eq .Lrpa_cl_pd
    cmp w10, #87
    b.eq .Lrpa_cl_pd
    cmp w10, #115
    b.eq .Lrpa_cl_pd
    cmp w10, #83
    b.eq .Lrpa_cl_pd
    cmp w10, #110
    b.ne 1f
    mov w10, #10
    b .Lrpa_cl_c1
1:  cmp w10, #114
    b.ne 2f
    mov w10, #13
    b .Lrpa_cl_c1
2:  cmp w10, #116
    b.ne 3f
    mov w10, #9
    b .Lrpa_cl_c1
3:  cmp w10, #102
    b.ne 4f
    mov w10, #12
    b .Lrpa_cl_c1
4:  cmp w10, #118
    b.ne .Lrpa_cl_c1
    mov w10, #11
    b .Lrpa_cl_c1
.Lrpa_cl_pd:
    add x0, x19, #1024
    add x0, x0, x20, lsl #5
    mov w1, w10
    bl .Lr_fill_predef_class
    b .Lrpa_cl_l

.Lrpa_cl_c1:
    // Check if followed by '-' and not ']'
    ldr x8, [x19, #4008]
    ldr x9, [x19, #4016]
    sub x11, x9, x8
    cmp x11, #2
    b.lo .Lrpa_cl_single
    ldrb w12, [x8]
    cmp w12, #45                    // '-'
    b.ne .Lrpa_cl_single
    ldrb w13, [x8, #1]
    cmp w13, #93                    // ']'
    b.eq .Lrpa_cl_single
    // Range c1 (w10) .. c2 (w13)
    add x8, x8, #2
    str x8, [x19, #4008]
    cmp w13, #92                    // escaped end char
    b.ne .Lrpa_cl_rng
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w13, [x8]
    add x8, x8, #1
    str x8, [x19, #4008]
    cmp w13, #110
    b.ne 1f
    mov w13, #10
    b .Lrpa_cl_rng
1:  cmp w13, #114
    b.ne 2f
    mov w13, #13
    b .Lrpa_cl_rng
2:  cmp w13, #116
    b.ne .Lrpa_cl_rng
    mov w13, #9
.Lrpa_cl_rng:
    cmp w10, w13
    b.hi .Lrpa_err
    mov w4, w10                     // c1 (preserved across .Lr_set_class_bit)
    mov w5, w13                     // c2
    ldr x6, [x19, #3984]
    and w6, w6, #1                  // icase
    add x7, x19, #1024
    add x7, x7, x20, lsl #5         // class_ptr
.Lrpa_cl_rl:
    mov x0, x7
    mov w1, w4
    mov w2, w6
    bl .Lr_set_class_bit
    cmp w4, w5
    b.eq .Lrpa_cl_l
    add w4, w4, #1
    b .Lrpa_cl_rl

.Lrpa_cl_single:
    ldr x14, [x19, #3984]
    and w2, w14, #1
    add x0, x19, #1024
    add x0, x0, x20, lsl #5
    mov w1, w10
    bl .Lr_set_class_bit
    b .Lrpa_cl_l

.Lrpa_cl_end:
    cbz x21, .Lrpa_cl_emit
    // Invert 32 bytes (4 u64 words)
    add x12, x19, #1024
    add x12, x12, x20, lsl #5
    ldp x8, x9, [x12]
    mvn x8, x8
    mvn x9, x9
    stp x8, x9, [x12]
    ldp x8, x9, [x12, #16]
    mvn x8, x8
    mvn x9, x9
    stp x8, x9, [x12, #16]
.Lrpa_cl_emit:
    ldr x12, [x19, #3968]
    add w3, w12, #1
    mov w0, #3                      // OP_CLASS
    mov w1, w20
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_err:
    mov x8, #1
    str x8, [x19, #4024]
.Lrpa_ret:
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// 6-Tier SIMD Prefilter Analyzer (.Lr_analyze_pf)
// ============================================================================
.Lr_analyze_pf:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!

    // 1. Check PF_PURE_LIT (1) or PF_PURE_ALT_LIT (2) directly on pattern string
    ldr x20, [x19, #3912]           // p = pat
    ldr x8, [x19, #3952]
    add x21, x20, x8                // pend
    // Skip leading (?ims) if present
    sub x9, x21, x20
    cmp x9, #3
    b.lo .Lra_chk_wrap
    ldrb w10, [x20]
    cmp w10, #40
    b.ne .Lra_chk_wrap
    ldrb w10, [x20, #1]
    cmp w10, #63
    b.ne .Lra_chk_wrap
    add x11, x20, #2
1:  cmp x11, x21
    b.hs .Lra_chk_wrap
    ldrb w10, [x11]
    cmp w10, #41
    b.eq 2f
    cmp w10, #105
    b.eq 3f
    cmp w10, #109
    b.eq 3f
    cmp w10, #115
    b.eq 3f
    b .Lra_chk_wrap
3:  add x11, x11, #1
    b 1b
2:  add x20, x11, #1

.Lra_chk_wrap:
    // Optional single outer (...) or (?:...) wrapper when parens contain no nested parens
    sub x9, x21, x20
    cmp x9, #3
    b.lo .Lra_pure_scan
    ldrb w10, [x20]
    cmp w10, #40
    b.ne .Lra_pure_scan
    ldrb w10, [x21, #-1]
    cmp w10, #41
    b.ne .Lra_pure_scan
    add x11, x20, #1
    ldrb w10, [x11]
    cmp w10, #63
    b.ne 4f
    ldrb w10, [x11, #1]
    cmp w10, #58
    b.ne .Lra_pure_scan
    add x11, x11, #2
4:  mov x20, x11
    sub x21, x21, #1

.Lra_pure_scan:
    cmp x20, x21
    b.hs .Lra_chk_nfa               // empty pattern -> general
    mov x22, #0                     // branch idx k = 0
    add x12, x19, #3584             // dst = lit_buf[0]
    mov x13, #0                     // cur_len = 0
.Lra_pl:
    cmp x20, x21
    b.hs .Lra_p_end
    ldrb w10, [x20], #1
    cmp w10, #124                   // '|'
    b.eq .Lra_p_bar
    // Reject any regex metacharacter
    cmp w10, #94
    b.eq .Lra_chk_nfa // ^
    cmp w10, #36
    b.eq .Lra_chk_nfa // $
    cmp w10, #46
    b.eq .Lra_chk_nfa // .
    cmp w10, #42
    b.eq .Lra_chk_nfa // *
    cmp w10, #43
    b.eq .Lra_chk_nfa // +
    cmp w10, #63
    b.eq .Lra_chk_nfa // ?
    cmp w10, #40
    b.eq .Lra_chk_nfa // (
    cmp w10, #41
    b.eq .Lra_chk_nfa // )
    cmp w10, #91
    b.eq .Lra_chk_nfa // [
    cmp w10, #93
    b.eq .Lra_chk_nfa // ]
    cmp w10, #123
    b.eq .Lra_chk_nfa // {
    cmp w10, #125
    b.eq .Lra_chk_nfa // }
    cmp w10, #92                    // '\\'
    b.ne .Lra_p_put
    cmp x20, x21
    b.hs .Lra_chk_nfa
    ldrb w10, [x20], #1
    cmp w10, #100
    b.eq .Lra_chk_nfa // \d
    cmp w10, #68
    b.eq .Lra_chk_nfa
    cmp w10, #119
    b.eq .Lra_chk_nfa // \w
    cmp w10, #87
    b.eq .Lra_chk_nfa
    cmp w10, #115
    b.eq .Lra_chk_nfa // \s
    cmp w10, #83
    b.eq .Lra_chk_nfa
    cmp w10, #98
    b.eq .Lra_chk_nfa // \b
    cmp w10, #66
    b.eq .Lra_chk_nfa
    cmp w10, #120
    b.eq .Lra_chk_nfa // \x (let NFA handle)
    cmp w10, #110
    b.ne 1f
    mov w10, #10
    b .Lra_p_put
1:  cmp w10, #114
    b.ne 2f
    mov w10, #13
    b .Lra_p_put
2:  cmp w10, #116
    b.ne .Lra_p_put
    mov w10, #9
.Lra_p_put:
    cmp x13, #64
    b.hs .Lra_chk_nfa
    strb w10, [x12, x13]
    add x13, x13, #1
    b .Lra_pl
.Lra_p_bar:
    cbz x13, .Lra_chk_nfa           // empty alt branch -> general
    add x14, x19, #3840
    str x13, [x14, x22, lsl #3]
    add x22, x22, #1
    cmp x22, #4
    b.hs .Lra_chk_nfa               // >4 branches -> NFA
    add x12, x19, #3584
    add x12, x12, x22, lsl #6       // lit_buf[k]
    mov x13, #0
    b .Lra_pl
.Lra_p_end:
    cbz x13, .Lra_chk_nfa
    add x14, x19, #3840
    str x13, [x14, x22, lsl #3]
    add x22, x22, #1
    str x22, [x19, #4000]           // pf_count = k
    cmp x22, #1
    b.ne .Lra_set_alt
    mov x8, #1                      // PF_PURE_LIT
    str x8, [x19, #3992]
    b .Lra_ret
.Lra_set_alt:
    mov x8, #2                      // PF_PURE_ALT_LIT
    str x8, [x19, #3992]
    b .Lra_ret

    // 2. Inspect compiled NFA states for Anchored / LitPrefix / MultiFirst / RangeFirst
.Lra_chk_nfa:
    ldrb w8, [x19, #0]              // states[0].op
    // Check PF_ANCHORED (^... without multiline)
    cmp w8, #6                      // OP_BOL
    b.ne .Lra_chk_pref
    ldrb w9, [x19, #1]              // multiline
    cbnz w9, .Lra_chk_pref
    mov x8, #5                      // PF_ANCHORED
    str x8, [x19, #3992]
    b .Lra_ret

.Lra_chk_pref:
    // Tier 7: PF_FLAT_SEQ — straight-line sequence of OP_CHAR(non-icase) & OP_CLASS (2..32 states)
    // containing at least one OP_CHAR anchor (e.g. "[0-9]{4}-[0-9]{2}-[0-9]{2}")!
    ldr x10, [x19, #3968]           // nstates
    sub x11, x10, #1                // L = nstates - 1 (excluding OP_MATCH)
    cmp x11, #2
    b.lo .Lra_chk_pref_go
    cmp x11, #32
    b.hi .Lra_chk_pref_go
    mov x12, #0                     // s = 0..L-1
    mov x14, #-1                    // a1_off
    mov x15, #-1                    // a2_off
    mov w4, #0                      // a1_byte
    mov w5, #0                      // a2_byte
    mov x6, #0                      // has_class
.Lra_fs_l:
    cmp x12, x11
    b.hs .Lra_fs_end
    add x13, x19, x12, lsl #3
    ldrb w8, [x13, #0]
    ldrh w9, [x13, #4]
    add x7, x12, #1
    cmp w9, w7
    b.ne .Lra_chk_pref_go
    cmp w8, #1                      // OP_CHAR
    b.eq .Lra_fs_ch
    cmp w8, #3                      // OP_CLASS
    b.ne .Lra_chk_pref_go
    mov x6, #1
    b .Lra_fs_nx
.Lra_fs_ch:
    ldrb w9, [x13, #2]              // icase?
    cbnz w9, .Lra_chk_pref_go
    ldrb w9, [x13, #1]
    cmp x14, #-1
    b.ne .Lra_fs_a2
    mov x14, x12
    mov w4, w9
.Lra_fs_a2:
    mov x15, x12
    mov w5, w9
.Lra_fs_nx:
    add x12, x12, #1
    b .Lra_fs_l
.Lra_fs_end:
    cbz x6, .Lra_chk_pref_go        // no OP_CLASS -> already PF_PURE_LIT
    cmp x14, #-1
    b.eq .Lra_chk_pref_go           // no OP_CHAR anchor
    add x17, x19, #3872             // pf_bytes
    strb w14, [x17, #0]             // a1_off
    strb w4, [x17, #1]              // a1_byte
    strb w15, [x17, #2]             // a2_off
    strb w5, [x17, #3]              // a2_byte
    add x14, x19, #3840
    str x11, [x14]                  // lit_lens[0] = L
    mov x8, #7                      // PF_FLAT_SEQ
    str x8, [x19, #3992]
    b .Lra_ret

.Lra_chk_pref_go:
    // Follow linear chain of OP_CHAR from state 0 (up to 32 bytes)
    mov x10, #0                     // s = 0
    mov x11, #0                     // len = 0
    add x12, x19, #3584             // lit_buf[0]
.Lra_pr_l:
    add x13, x19, x10, lsl #3
    ldrb w8, [x13, #0]
    cmp w8, #1                      // OP_CHAR
    b.ne .Lra_pr_done
    ldrb w9, [x13, #1]
    strb w9, [x12, x11]
    add x11, x11, #1
    cmp x11, #32
    b.hs .Lra_pr_done
    ldrh w10, [x13, #4]             // out1
    b .Lra_pr_l
.Lra_pr_done:
    cbz x11, .Lra_chk_eps
    add x14, x19, #3840
    str x11, [x14]                  // lit_lens[0] = len
    mov x8, #3                      // PF_LIT_PREFIX
    str x8, [x19, #3992]
    b .Lra_ret

.Lra_chk_eps:
    // Compute pure epsilon closure (SPLIT/JMP only) from state 0 in (x20=lo, x21=hi)
    mov x20, #1                     // bit 0
    mov x21, #0
.Lra_ec_l:
    mov x22, x20
    mov x23, x21
    mov x8, #0                      // s = 0..nstates-1
    ldr x9, [x19, #3968]
.Lra_ec_s:
    cmp x8, x9
    b.hs .Lra_ec_nx
    cmp x8, #64
    b.hs 1f
    lsr x10, x20, x8
    tbz x10, #0, .Lra_ec_i
    b 2f
1:  sub x11, x8, #64
    lsr x10, x21, x11
    tbz x10, #0, .Lra_ec_i
2:  add x12, x19, x8, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #5                     // OP_JMP
    b.eq .Lra_ec_jmp
    cmp w13, #4                     // OP_SPLIT
    b.ne .Lra_ec_i
    ldrh w14, [x12, #6]             // out2
    mov x15, #1
    cmp w14, #64
    b.hs 3f
    lsl x15, x15, x14
    orr x20, x20, x15
    b .Lra_ec_jmp
3:  sub x14, x14, #64
    lsl x15, x15, x14
    orr x21, x21, x15
.Lra_ec_jmp:
    ldrh w14, [x12, #4]             // out1
    mov x15, #1
    cmp w14, #64
    b.hs 4f
    lsl x15, x15, x14
    orr x20, x20, x15
    b .Lra_ec_i
4:  sub x14, x14, #64
    lsl x15, x15, x14
    orr x21, x21, x15
.Lra_ec_i:
    add x8, x8, #1
    b .Lra_ec_s
.Lra_ec_nx:
    cmp x20, x22
    b.ne .Lra_ec_l
    cmp x21, x23
    b.ne .Lra_ec_l

    // Inspect all non-(SPLIT/JMP) states in (x20, x21)
    mov x8, #0
    ldr x9, [x19, #3968]
    mov x10, #0                     // char_cnt (up to 4)
    mov x11, #0                     // class_cnt
    mov x16, #-1                    // class_idx
    add x17, x19, #3872             // pf_bytes
.Lra_ins:
    cmp x8, x9
    b.hs .Lra_ins_done
    cmp x8, #64
    b.hs 1f
    lsr x12, x20, x8
    tbz x12, #0, .Lra_ins_nx
    b 2f
1:  sub x13, x8, #64
    lsr x12, x21, x13
    tbz x12, #0, .Lra_ins_nx
2:  add x12, x19, x8, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #4                     // OP_SPLIT
    b.eq .Lra_ins_nx
    cmp w13, #5                     // OP_JMP
    b.eq .Lra_ins_nx
    cmp w13, #1                     // OP_CHAR
    b.eq .Lra_ins_ch
    cmp w13, #3                     // OP_CLASS
    b.eq .Lra_ins_cl
    b .Lra_ret                      // MATCH/ANY/anchor -> PF_GENERAL (0)
.Lra_ins_ch:
    ldrb w14, [x12, #2]             // icase?
    cbnz w14, .Lra_ret              // keep general if icase multi
    ldrb w14, [x12, #1]
    // Dedup in pf_bytes[0..x10-1]
    mov x15, #0
3:  cmp x15, x10
    b.hs 4f
    ldrb w0, [x17, x15]
    cmp w0, w14
    b.eq .Lra_ins_nx
    add x15, x15, #1
    b 3b
4:  cmp x10, #4
    b.hs .Lra_ret                   // >4 distinct first bytes -> general
    strb w14, [x17, x10]
    add x10, x10, #1
    b .Lra_ins_nx
.Lra_ins_cl:
    add x11, x11, #1
    ldrb w16, [x12, #1]
.Lra_ins_nx:
    add x8, x8, #1
    b .Lra_ins

.Lra_ins_done:
    // Case A: only OP_CHARs (1..4 distinct bytes, 0 classes) -> PF_MULTI_FIRST (4)
    cbnz x11, .Lra_ins_rng
    cbz x10, .Lra_ret
    str x10, [x19, #4000]
    mov x8, #4                      // PF_MULTI_FIRST
    str x8, [x19, #3992]
    b .Lra_ret

.Lra_ins_rng:
    // Case B: 0 OP_CHARs and 1 OP_CLASS -> check if contiguous range [lo..hi]
    cbnz x10, .Lra_ret
    cmp x11, #1
    b.ne .Lra_ret
    add x12, x19, #1024
    add x12, x12, x16, lsl #5
    mov w13, #-1                    // lo
    mov w14, #-1                    // hi
    mov w15, #0                     // popcnt
    mov w8, #0                      // b = 0..255
.Lra_rl:
    lsr w9, w8, #3
    and w0, w8, #7
    ldrb w1, [x12, x9]
    lsr w1, w1, w0
    tbz w1, #0, .Lra_rnx
    cmp w13, #-1
    b.ne 1f
    mov w13, w8
1:  mov w14, w8
    add w15, w15, #1
.Lra_rnx:
    add w8, w8, #1
    cmp w8, #256
    b.lo .Lra_rl
    cbz w15, .Lra_ret
    sub w0, w14, w13
    add w1, w0, #1
    cmp w1, w15
    b.ne .Lra_ret                   // non-contiguous class
    cmp w15, #128
    b.hi .Lra_ret                   // huge class (like \D) -> general
    strb w13, [x17, #0]             // lo
    strb w0, [x17, #1]              // span = hi - lo
    mov x8, #6                      // PF_RANGE_FIRST
    str x8, [x19, #3992]

.Lra_ret:
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Anchored Thompson NFA (.Lr_nfa_anchored)
// Input: x0 = start_pos, x1 = max_steps (0 = unlimited)
// Output: x0 = m_end (>= start_pos), or -1 (no match), or -2 (budget exceeded)
// ============================================================================
.Lr_nfa_anchored:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x24, x0                     // pos = start_pos
    mov x25, x1                     // budget (0 = unlimited)
    mov x26, #-1                    // best_end = -1
    ldr x27, [x19, #3960]           // text_len
    // cur = {0}
    mov x20, #1
    mov x21, #0
    mov x22, #0                     // steps = 0

.Lna_loop:
    // Compute epsilon closure of (x20, x21) at position x24
    mov x0, x20
    mov x1, x21
    mov x2, x24
    bl .Lr_eps_closure
    mov x20, x0
    mov x21, x1
    // Check if OP_MATCH (state nstates-1) is active!
    ldr x8, [x19, #3968]
    sub x8, x8, #1                  // match_state
    cmp x8, #64
    b.hs 1f
    lsr x9, x20, x8
    b 2f
1:  sub x10, x8, #64
    lsr x9, x21, x10
2:  tbz x9, #0, .Lna_no_m
    mov x26, x24                    // best_end = pos
    // If has_lazy flag is set, return FIRST (shortest) match immediately!
    ldr x10, [x19, #3984]
    tbnz x10, #3, .Lna_done
.Lna_no_m:
    // If pos == text_len, done!
    cmp x24, x27
    b.hs .Lna_done
    // Budget check
    cbz x25, .Lna_step
    add x22, x22, #1
    cmp x22, x25
    b.hi .Lna_budget
.Lna_step:
    // Consume byte c = text[x24]
    ldr x8, [x19, #3920]
    ldrb w23, [x8, x24]             // c
    mov x0, #0                      // nxt_lo
    mov x1, #0                      // nxt_hi
    // Iterate set bits in x20 (states 0..63)
    mov x10, x20
.Lna_b0:
    cbz x10, .Lna_b1_init
    rbit x11, x10
    clz x11, x11                    // s = ctz(x10)
    sub x12, x10, #1
    and x10, x10, x12               // clear lowest set bit
    bl .Lr_step_state               // updates (x0, x1) for state x11 & byte w23
    b .Lna_b0
.Lna_b1_init:
    mov x10, x21
.Lna_b1:
    cbz x10, .Lna_next
    rbit x11, x10
    clz x11, x11
    sub x12, x10, #1
    and x10, x10, x12
    add x11, x11, #64
    bl .Lr_step_state
    b .Lna_b1
.Lna_next:
    mov x20, x0
    mov x21, x1
    orr x8, x20, x21
    cbz x8, .Lna_done               // no active states left!
    add x24, x24, #1
    b .Lna_loop

.Lna_budget:
    // Only bail out if we haven't found a match yet
    cmp x26, #-1
    b.ne .Lna_done
    mov x0, #-2
    b .Lna_ret
.Lna_done:
    mov x0, x26
.Lna_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Inline leaf helper: .Lr_step_state(x11=state_idx, w23=byte, x0=nxt_lo, x1=nxt_hi) -> updates x0,x1
// Preserves x10, x20..x27! Clobbers x8, x9, x12..x16.
.Lr_step_state:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]             // op
    cmp w13, #1                     // OP_CHAR
    b.eq .Lss_char
    cmp w13, #2                     // OP_ANY
    b.eq .Lss_any
    cmp w13, #3                     // OP_CLASS
    b.eq .Lss_cls
    ret
.Lss_char:
    ldrb w14, [x12, #1]
    cmp w23, w14
    b.eq .Lss_add
    ldrb w15, [x12, #2]             // icase?
    cbz w15, .Lss_no
    orr w8, w14, #32
    sub w8, w8, #97
    cmp w8, #26
    b.hs .Lss_no
    eor w14, w14, #32
    cmp w23, w14
    b.ne .Lss_no
    b .Lss_add
.Lss_any:
    ldrb w14, [x12, #1]             // dotall
    cbnz w14, .Lss_add
    cmp w23, #10                    // '\n'
    b.eq .Lss_no
    b .Lss_add
.Lss_cls:
    ldrb w14, [x12, #1]             // class_idx
    add x15, x19, #1024
    add x15, x15, x14, lsl #5
    lsr w8, w23, #3
    and w9, w23, #7
    ldrb w16, [x15, x8]
    lsr w16, w16, w9
    tbz w16, #0, .Lss_no
.Lss_add:
    ldrh w14, [x12, #4]             // out1
    mov x15, #1
    cmp w14, #64
    b.hs 1f
    lsl x15, x15, x14
    orr x0, x0, x15
    ret
1:  sub w14, w14, #64
    lsl x15, x15, x14
    orr x1, x1, x15
.Lss_no:
    ret

// .Lr_eps_closure(x0=lo, x1=hi, x2=pos) -> (x0=lo, x1=hi)
// Follows OP_SPLIT, OP_JMP, OP_BOL, OP_EOL, OP_WB, OP_NWB at byte offset x2!
.Lr_eps_closure:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    mov x20, x2                     // pos
    ldr x21, [x19, #3960]           // text_len
.Lec_outer:
    mov x8, x0                      // prev_lo
    mov x9, x1                      // prev_hi
    // Scan active bits in x0 (0..63) then x1 (64..127)
    mov x10, x0
.Lec_b0:
    cbz x10, .Lec_b1_init
    rbit x11, x10
    clz x11, x11
    sub x12, x10, #1
    and x10, x10, x12
    bl .Lec_one
    b .Lec_b0
.Lec_b1_init:
    mov x10, x1
.Lec_b1:
    cbz x10, .Lec_chk
    rbit x11, x10
    clz x11, x11
    sub x12, x10, #1
    and x10, x10, x12
    add x11, x11, #64
    bl .Lec_one
    b .Lec_b1
.Lec_chk:
    cmp x0, x8
    b.ne .Lec_outer
    cmp x1, x9
    b.ne .Lec_outer
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lec_one(x11=s, x0=lo, x1=hi, x20=pos, x21=text_len) -> updates x0, x1
.Lec_one:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #4                     // OP_SPLIT
    b.eq .Leco_sp
    cmp w13, #5                     // OP_JMP
    b.eq .Leco_j1
    cmp w13, #6                     // OP_BOL
    b.eq .Leco_bol
    cmp w13, #7                     // OP_EOL
    b.eq .Leco_eol
    cmp w13, #8                     // OP_WB
    b.eq .Leco_wb
    cmp w13, #9                     // OP_NWB
    b.eq .Leco_nwb
    ret
.Leco_sp:
    ldrh w14, [x12, #6]             // out2
    mov x15, #1
    cmp w14, #64
    b.hs 1f
    lsl x15, x15, x14
    orr x0, x0, x15
    b .Leco_j1
1:  sub w14, w14, #64
    lsl x15, x15, x14
    orr x1, x1, x15
.Leco_j1:
    ldrh w14, [x12, #4]             // out1
    mov x15, #1
    cmp w14, #64
    b.hs 2f
    lsl x15, x15, x14
    orr x0, x0, x15
    ret
2:  sub w14, w14, #64
    lsl x15, x15, x14
    orr x1, x1, x15
    ret
.Leco_bol:
    cbz x20, .Leco_j1
    ldrb w14, [x12, #1]             // multiline
    cbz w14, .Leco_ret
    ldr x15, [x19, #3920]
    sub x16, x20, #1
    ldrb w14, [x15, x16]
    cmp w14, #10
    b.eq .Leco_j1
    ret
.Leco_eol:
    cmp x20, x21
    b.eq .Leco_j1
    ldrb w14, [x12, #1]             // multiline
    cbz w14, .Leco_ret
    ldr x15, [x19, #3920]
    ldrb w14, [x15, x20]
    cmp w14, #10
    b.eq .Leco_j1
    ret
.Leco_wb:
    mov w16, #1                     // want_diff = 1
    b .Leco_wb_c
.Leco_nwb:
    mov w16, #0                     // want_diff = 0
.Leco_wb_c:
    ldr x15, [x19, #3920]
    mov w14, #0                     // left_is_word
    cbz x20, .Leco_wb_r
    sub x17, x20, #1
    ldrb w14, [x15, x17]
    // Inline is_word(w14) -> w14 = 0|1
    sub w17, w14, #48
    cmp w17, #10
    b.lo 3f
    orr w17, w14, #32
    sub w17, w17, #97
    cmp w17, #26
    b.lo 3f
    cmp w14, #95
    b.eq 3f
    mov w14, #0
    b .Leco_wb_r
3:  mov w14, #1
.Leco_wb_r:
    mov w17, #0                     // right_is_word
    cmp x20, x21
    b.hs .Leco_wb_cmp
    ldrb w17, [x15, x20]
    sub w4, w17, #48
    cmp w4, #10
    b.lo 4f
    orr w4, w17, #32
    sub w4, w4, #97
    cmp w4, #26
    b.lo 4f
    cmp w17, #95
    b.eq 4f
    mov w17, #0
    b .Leco_wb_cmp
4:  mov w17, #1
.Leco_wb_cmp:
    eor w14, w14, w17               // 1 if boundary, 0 if not
    cmp w14, w16
    b.eq .Leco_j1
.Leco_ret:
    ret

// ============================================================================
// Single-Pass Linear-Time Leftmost-First Thompson NFA (.Lr_nfa_general)
// Guaranteed O(N * M) — 100% immune to ReDoS (e.g. "(a+)+b" on 10,000 'a's)!
// Input: x0 = search_pos
// Output: x0 = m_start (-1 if no match), x1 = m_end
// ============================================================================
.Lr_nfa_general:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x24, x0                     // pos = search_pos
    mov x20, #0                     // cur_lo = 0
    mov x21, #0                     // cur_hi = 0
    mov x25, #-1                    // best_start = -1
    mov x26, #-1                    // best_end = -1
    ldr x27, [x19, #3960]           // text_len

.Lng_loop:
    // If best_start == -1, inject state 0 with start = pos (only if state 0 not already active with earlier start!)
    cmp x25, #-1
    b.ne .Lng_eps
    tbnz x20, #0, .Lng_eps          // bit 0 already active -> its start <= pos
    orr x20, x20, #1
    add x8, x19, #1536              // start_cur
    str x24, [x8]                   // start_cur[0] = pos

.Lng_eps:
    // Epsilon closure propagating earliest start_cur[s] (min semantics!)
    mov x0, x20
    mov x1, x21
    mov x2, x24
    bl .Lr_eps_closure_st
    mov x20, x0
    mov x21, x1

    // Check OP_MATCH (state nstates - 1)
    ldr x8, [x19, #3968]
    sub x8, x8, #1
    cmp x8, #64
    b.hs 1f
    lsr x9, x20, x8
    b 2f
1:  sub x10, x8, #64
    lsr x9, x21, x10
2:  tbz x9, #0, .Lng_no_m
    add x10, x19, #1536
    ldr x11, [x10, x8, lsl #3]      // st = start_cur[match_state]
    cmp x25, #-1
    b.eq .Lng_take_m
    cmp x11, x25
    b.lo .Lng_take_m
    b.hi .Lng_no_m
    // st == best_start: greedy updates best_end; lazy keeps first best_end!
    ldr x12, [x19, #3984]
    tbnz x12, #3, .Lng_prune
    mov x26, x24
    b .Lng_prune
.Lng_take_m:
    mov x25, x11
    mov x26, x24
.Lng_prune:
    // Prune any active state whose start_cur[s] > best_start (or >= best_start if lazy!)
    ldr x12, [x19, #3984]
    ubfx x12, x12, #3, #1           // is_lazy
    add x13, x19, #1536
    mov x14, #0                     // new_lo
    mov x15, #0                     // new_hi
    mov x10, x20
.Lng_p0:
    cbz x10, .Lng_p1_i
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    ldr x9, [x13, x11, lsl #3]
    cmp x9, x25
    b.hi .Lng_p0
    b.lo 3f
    cbnz x12, .Lng_p0               // lazy: kill equal-start threads too!
3:  mov x8, #1
    lsl x8, x8, x11
    orr x14, x14, x8
    b .Lng_p0
.Lng_p1_i:
    mov x10, x21
.Lng_p1:
    cbz x10, .Lng_pd
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x8, x11, #64
    ldr x9, [x13, x8, lsl #3]
    cmp x9, x25
    b.hi .Lng_p1
    b.lo 4f
    cbnz x12, .Lng_p1
4:  mov x8, #1
    lsl x8, x8, x11
    orr x15, x15, x8
    b .Lng_p1
.Lng_pd:
    mov x20, x14
    mov x21, x15
    orr x8, x20, x21
    cbz x8, .Lng_done               // no candidate left that can improve best_start!

.Lng_no_m:
    cmp x24, x27
    b.hs .Lng_done

    // Step forward with byte c = text[x24], propagating min start into start_nxt[128]
    ldr x8, [x19, #3920]
    ldrb w23, [x8, x24]
    mov x0, #0                      // nxt_lo
    mov x1, #0                      // nxt_hi
    mov x10, x20
.Lng_s0:
    cbz x10, .Lng_s1_i
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    bl .Lr_step_state_st
    b .Lng_s0
.Lng_s1_i:
    mov x10, x21
.Lng_s1:
    cbz x10, .Lng_swap
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x11, x11, #64
    bl .Lr_step_state_st
    b .Lng_s1

.Lng_swap:
    mov x20, x0
    mov x21, x1
    // Copy active start_nxt -> start_cur (only for active bits!)
    add x13, x19, #1536             // start_cur
    add x14, x19, #2560             // start_nxt
    mov x10, x20
.Lng_c0:
    cbz x10, .Lng_c1_i
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    ldr x9, [x14, x11, lsl #3]
    str x9, [x13, x11, lsl #3]
    b .Lng_c0
.Lng_c1_i:
    mov x10, x21
.Lng_c1:
    cbz x10, .Lng_adv
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x11, x11, #64
    ldr x9, [x14, x11, lsl #3]
    str x9, [x13, x11, lsl #3]
    b .Lng_c1

.Lng_adv:
    // If best_start != -1 and cur == 0, done!
    cmp x25, #-1
    b.eq 5f
    orr x8, x20, x21
    cbz x8, .Lng_done
5:  add x24, x24, #1
    b .Lng_loop

.Lng_done:
    mov x0, x25
    mov x1, x26
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_step_state_st(x11=s, w23=c, x0=nxt_lo, x1=nxt_hi): propagates start_cur[s] into start_nxt[out1] with min
.Lr_step_state_st:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #1
    b.eq .Lsss_char
    cmp w13, #2
    b.eq .Lsss_any
    cmp w13, #3
    b.eq .Lsss_cls
    ret
.Lsss_char:
    ldrb w14, [x12, #1]
    cmp w23, w14
    b.eq .Lsss_add
    ldrb w15, [x12, #2]
    cbz w15, .Lsss_no
    orr w8, w14, #32
    sub w8, w8, #97
    cmp w8, #26
    b.hs .Lsss_no
    eor w14, w14, #32
    cmp w23, w14
    b.ne .Lsss_no
    b .Lsss_add
.Lsss_any:
    ldrb w14, [x12, #1]
    cbnz w14, .Lsss_add
    cmp w23, #10
    b.eq .Lsss_no
    b .Lsss_add
.Lsss_cls:
    ldrb w14, [x12, #1]
    add x15, x19, #1024
    add x15, x15, x14, lsl #5
    lsr w8, w23, #3
    and w9, w23, #7
    ldrb w16, [x15, x8]
    lsr w16, w16, w9
    tbz w16, #0, .Lsss_no
.Lsss_add:
    add x15, x19, #1536
    ldr x16, [x15, x11, lsl #3]     // src_start = start_cur[s]
    ldrh w14, [x12, #4]             // dst = out1
    add x15, x19, #2560             // start_nxt
    mov x17, #1
    cmp w14, #64
    b.hs 1f
    lsl x17, x17, x14
    tst x0, x17
    b.eq 2f
    ldr x8, [x15, x14, lsl #3]
    cmp x16, x8
    b.hs .Lsss_no
2:  orr x0, x0, x17
    str x16, [x15, x14, lsl #3]
    ret
1:  sub w9, w14, #64
    lsl x17, x17, x9
    tst x1, x17
    b.eq 3f
    ldr x8, [x15, x14, lsl #3]
    cmp x16, x8
    b.hs .Lsss_no
3:  orr x1, x1, x17
    str x16, [x15, x14, lsl #3]
.Lsss_no:
    ret

// .Lr_eps_closure_st(x0=lo, x1=hi, x2=pos) -> (x0=lo, x1=hi), propagating min start_cur[s]
.Lr_eps_closure_st:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    mov x20, x2                     // pos
    ldr x21, [x19, #3960]           // text_len
.Lecs_outer:
    mov x22, #0                     // changed = 0
    mov x10, x0
.Lecs_b0:
    cbz x10, .Lecs_b1_i
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    bl .Lecs_one
    b .Lecs_b0
.Lecs_b1_i:
    mov x10, x1
.Lecs_b1:
    cbz x10, .Lecs_chk
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x11, x11, #64
    bl .Lecs_one
    b .Lecs_b1
.Lecs_chk:
    cbnz x22, .Lecs_outer
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lecs_add(w14=dst, x23=src_start) -> updates x0, x1, sets x22=1 if changed
.Lecs_add:
    add x15, x19, #1536
    mov x17, #1
    cmp w14, #64
    b.hs 1f
    lsl x17, x17, x14
    tst x0, x17
    b.eq 2f
    ldr x8, [x15, x14, lsl #3]
    cmp x23, x8
    b.hs 9f
2:  orr x0, x0, x17
    str x23, [x15, x14, lsl #3]
    mov x22, #1
    ret
1:  sub w9, w14, #64
    lsl x17, x17, x9
    tst x1, x17
    b.eq 3f
    ldr x8, [x15, x14, lsl #3]
    cmp x23, x8
    b.hs 9f
3:  orr x1, x1, x17
    str x23, [x15, x14, lsl #3]
    mov x22, #1
9:  ret

.Lecs_one:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #4
    b.lo .Lecso_ret
    add x15, x19, #1536
    ldr x23, [x15, x11, lsl #3]     // src_start
    cmp w13, #4
    b.eq .Lecso_sp
    cmp w13, #5
    b.eq .Lecso_j1
    cmp w13, #6
    b.eq .Lecso_bol
    cmp w13, #7
    b.eq .Lecso_eol
    cmp w13, #8
    b.eq .Lecso_wb
    cmp w13, #9
    b.eq .Lecso_nwb
    ret
.Lecso_sp:
    stp x29, x30, [sp, #-16]!
    ldrh w14, [x12, #6]
    bl .Lecs_add
    ldrh w14, [x12, #4]
    bl .Lecs_add
    ldp x29, x30, [sp], #16
    ret
.Lecso_j1:
    ldrh w14, [x12, #4]
    b .Lecs_add
.Lecso_bol:
    cbz x20, .Lecso_j1
    ldrb w14, [x12, #1]
    cbz w14, .Lecso_ret
    ldr x15, [x19, #3920]
    sub x16, x20, #1
    ldrb w14, [x15, x16]
    cmp w14, #10
    b.eq .Lecso_j1
    ret
.Lecso_eol:
    cmp x20, x21
    b.eq .Lecso_j1
    ldrb w14, [x12, #1]
    cbz w14, .Lecso_ret
    ldr x15, [x19, #3920]
    ldrb w14, [x15, x20]
    cmp w14, #10
    b.eq .Lecso_j1
    ret
.Lecso_wb:
    mov w16, #1
    b .Lecso_wbc
.Lecso_nwb:
    mov w16, #0
.Lecso_wbc:
    ldr x15, [x19, #3920]
    mov w14, #0
    cbz x20, .Lecso_wbr
    sub x17, x20, #1
    ldrb w14, [x15, x17]
    sub w4, w14, #48
    cmp w4, #10
    b.lo 3f
    orr w4, w14, #32
    sub w4, w4, #97
    cmp w4, #26
    b.lo 3f
    cmp w14, #95
    b.eq 3f
    mov w14, #0
    b .Lecso_wbr
3:  mov w14, #1
.Lecso_wbr:
    mov w17, #0
    cmp x20, x21
    b.hs .Lecso_wbm
    ldrb w17, [x15, x20]
    sub w4, w17, #48
    cmp w4, #10
    b.lo 4f
    orr w4, w17, #32
    sub w4, w4, #97
    cmp w4, #26
    b.lo 4f
    cmp w17, #95
    b.eq 4f
    mov w17, #0
    b .Lecso_wbm
4:  mov w17, #1
.Lecso_wbm:
    eor w14, w14, w17
    cmp w14, w16
    b.eq .Lecso_j1
.Lecso_ret:
    ret

// ============================================================================
// 6-Tier NEON SIMD Match Finder (.Lr_find_next)
// Input: x0 = search_pos
// Output: x0 = m_start (-1 if no match), x1 = m_end
// ============================================================================
// Helper: .Lr_lit_eq(x0=text_ptr, x1=lit_ptr, x2=len, x3=icase) -> w0=0|1
.Lr_lit_eq:
    mov x8, #0
    cbnz x3, .Lle_ic
.Lle_cs:
    sub x9, x2, x8
    cmp x9, #8
    b.lo .Lle_cs1
    ldr x10, [x0, x8]
    ldr x11, [x1, x8]
    cmp x10, x11
    b.ne .Lle_no
    add x8, x8, #8
    b .Lle_cs
.Lle_cs1:
    cmp x8, x2
    b.hs .Lle_yes
    ldrb w10, [x0, x8]
    ldrb w11, [x1, x8]
    cmp w10, w11
    b.ne .Lle_no
    add x8, x8, #1
    b .Lle_cs1
.Lle_ic:
    cmp x8, x2
    b.hs .Lle_yes
    ldrb w10, [x0, x8]
    ldrb w11, [x1, x8]
    cmp w10, w11
    b.eq .Lle_ic_nx
    orr w12, w11, #32
    sub w12, w12, #97
    cmp w12, #26
    b.hs .Lle_no
    eor w11, w11, #32
    cmp w10, w11
    b.ne .Lle_no
.Lle_ic_nx:
    add x8, x8, #1
    b .Lle_ic
.Lle_yes:
    mov w0, #1
    ret
.Lle_no:
    mov w0, #0
    ret

.Lr_find_next:
    ldr x8, [x19, #3992]            // pf_mode
    cmp x8, #1
    b.eq .Lfn_pure_lit
    cmp x8, #2
    b.eq .Lfn_pure_alt
    cmp x8, #3
    b.eq .Lfn_lit_pref
    cmp x8, #4
    b.eq .Lfn_multi
    cmp x8, #5
    b.eq .Lfn_anchored
    cmp x8, #6
    b.eq .Lfn_range
    cmp x8, #7
    b.eq .Lfn_flat_seq
    b .Lr_nfa_general

// --- Tier 5: Anchored ^... ---
.Lfn_anchored:
    cbnz x0, .Lfn_none
    stp x29, x30, [sp, #-16]!
    mov x0, #0
    mov x1, #0
    bl .Lr_nfa_anchored
    ldp x29, x30, [sp], #16
    cmp x0, #-1
    b.eq .Lfn_none
    mov x1, x0
    mov x0, #0
    ret

// --- Tier 1 & Tier 3: 16B NEON 1-byte / 2-byte (first+last) Literal Scan ---
// Used by BOTH PF_PURE_LIT (mode 1) and PF_LIT_PREFIX (mode 3)!
.Lfn_pure_lit:
.Lfn_lit_pref:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x20, x0                     // pos
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    add x23, x19, #3584             // lit0
    ldr x24, [x19, #3840]           // lit_len
    ldr x25, [x19, #3984]
    and x25, x25, #1                // icase
    ldr x26, [x19, #3992]           // mode (1 or 3)

    cmp x24, x22
    b.hi .Lfl_none
    sub x27, x22, x24               // max_start = text_len - lit_len
    cmp x20, x27
    b.hi .Lfl_none

    // Splat first byte -> v16 (and fold mask if icase & alpha -> w4=fold_first)
    ldrb w8, [x23, #0]
    mov w4, #0
    cbz x25, 1f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 1f
    orr w8, w8, #32
    mov w4, #1
1:  dup v16.16b, w8
    mov w9, #0x20
    dup v19.16b, w9
    // Splat last byte -> v17 (if lit_len >= 2)
    sub x14, x24, #1                // last_off
    ldrb w8, [x23, x14]
    mov w5, #0
    cbz x25, 2f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 2f
    orr w8, w8, #32
    mov w5, #1
2:  dup v17.16b, w8

    // Fast 16-byte NEON loop while pos + 15 <= max_start (safe: pos + 15 + last_off < text_len!)
.Lfl_vloop:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lfl_tail
    add x9, x21, x20
    ldr q0, [x9]
    cbz w4, 3f
    orr v0.16b, v0.16b, v19.16b
3:  cmeq v2.16b, v0.16b, v16.16b
    cbz x14, .Lfl_vchk
    add x10, x9, x14
    ldr q1, [x10]
    cbz w5, 4f
    orr v1.16b, v1.16b, v19.16b
4:  cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lfl_vchk:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfl_vhit
    add x20, x20, #16
    b .Lfl_vloop

.Lfl_vhit:
    // Check each matching lane in x11
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2                // lane 0..15
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13               // cand = pos + lane
    // Verify full literal (if len > 2, or len == 2 & icase)
    cmp x24, #2
    b.hi .Lfl_vcmp
    cbnz x25, .Lfl_vcmp
    b .Lfl_vok
.Lfl_vcmp:
    stp x4, x5, [sp, #-16]!
    stp x11, x14, [sp, #-16]!
    stp x16, xzr, [sp, #-16]!
    add x0, x21, x16
    mov x1, x23
    mov x2, x24
    mov x3, x25
    bl .Lr_lit_eq
    ldp x16, xzr, [sp], #16
    ldp x11, x14, [sp], #16
    ldp x4, x5, [sp], #16
    cbz w0, .Lfl_vnx
.Lfl_vok:
    cmp x26, #1
    b.eq .Lfl_pure_hit
    // Mode 3 (PF_LIT_PREFIX): run anchored NFA at x16 with budget 256!
    stp x4, x5, [sp, #-16]!
    stp x11, x14, [sp, #-16]!
    stp x16, xzr, [sp, #-16]!
    mov x0, x16
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x16, xzr, [sp], #16
    ldp x11, x14, [sp], #16
    ldp x4, x5, [sp], #16
    cmp x0, #-2
    b.eq .Lfl_fallback
    cmp x0, #-1
    b.ne .Lfl_nfa_hit
.Lfl_vnx:
    cbnz x11, .Lfl_vhit
    add x20, x20, #16
    b .Lfl_vloop

.Lfl_tail:
    cmp x20, x27
    b.hi .Lfl_none
    add x0, x21, x20
    mov x1, x23
    mov x2, x24
    mov x3, x25
    bl .Lr_lit_eq
    cbz w0, .Lfl_tnx
    mov x16, x20
    cmp x26, #1
    b.eq .Lfl_pure_hit
    mov x0, x16
    mov x1, #256
    bl .Lr_nfa_anchored
    mov x16, x20
    cmp x0, #-2
    b.eq .Lfl_fallback
    cmp x0, #-1
    b.ne .Lfl_nfa_hit
.Lfl_tnx:
    add x20, x20, #1
    b .Lfl_tail

.Lfl_pure_hit:
    mov x0, x16
    add x1, x16, x24
    b .Lfl_ret
.Lfl_nfa_hit:
    mov x1, x0
    mov x0, x16
    b .Lfl_ret
.Lfl_fallback:
    mov x0, x16
    bl .Lr_nfa_general
    b .Lfl_ret
.Lfl_none:
    mov x0, #-1
    mov x1, #-1
.Lfl_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 2: PF_PURE_ALT_LIT (16B NEON Parallel Multi-Literal Scan, e.g. ERROR|WARN|FATAL) ---
.Lfn_pure_alt:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x20, x0                     // pos
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    ldr x23, [x19, #4000]           // k (2..4)
    ldr x25, [x19, #3984]
    and x25, x25, #1                // icase
    // Load first byte of each branch into v16..v19 (and fold bitmask in w26)
    mov w26, #0
    mov w9, #0x20
    dup v20.16b, w9
    // Branch 0
    ldrb w8, [x19, #3584]
    cbz x25, 1f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 1f
    orr w8, w8, #32
    orr w26, w26, #1
1:  dup v16.16b, w8
    // Branch 1
    add x10, x19, #3648             // 3584 + 64
    ldrb w8, [x10]
    cbz x25, 2f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 2f
    orr w8, w8, #32
    orr w26, w26, #2
2:  dup v17.16b, w8
    // Branch 2 (if k >= 3)
    cmp x23, #3
    b.lo .Lfa_vloop
    add x10, x19, #3712             // 3584 + 128
    ldrb w8, [x10]
    cbz x25, 3f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 3f
    orr w8, w8, #32
    orr w26, w26, #4
3:  dup v18.16b, w8
    // Branch 3 (if k >= 4)
    cmp x23, #4
    b.lo .Lfa_vloop
    add x10, x19, #3776             // 3584 + 192
    ldrb w8, [x10]
    cbz x25, 4f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 4f
    orr w8, w8, #32
    orr w26, w26, #8
4:  dup v19.16b, w8

.Lfa_vloop:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfa_tail
    ldr q0, [x21, x20]
    orr v1.16b, v0.16b, v20.16b     // folded version
    // Branch 0
    tst w26, #1
    b.ne 1f
    cmeq v2.16b, v0.16b, v16.16b
    b 2f
1:  cmeq v2.16b, v1.16b, v16.16b
    // Branch 1
2:  tst w26, #2
    b.ne 3f
    cmeq v3.16b, v0.16b, v17.16b
    b 4f
3:  cmeq v3.16b, v1.16b, v17.16b
4:  orr v2.16b, v2.16b, v3.16b
    // Branch 2
    cmp x23, #3
    b.lo 7f
    tst w26, #4
    b.ne 5f
    cmeq v3.16b, v0.16b, v18.16b
    b 6f
5:  cmeq v3.16b, v1.16b, v18.16b
6:  orr v2.16b, v2.16b, v3.16b
    // Branch 3
    cmp x23, #4
    b.lo 7f
    tst w26, #8
    b.ne 8f
    cmeq v3.16b, v0.16b, v19.16b
    b 9f
8:  cmeq v3.16b, v1.16b, v19.16b
9:  orr v2.16b, v2.16b, v3.16b
7:  shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfa_vhit
    add x20, x20, #16
    b .Lfa_vloop

.Lfa_vhit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13               // cand = pos + lane
    // Try branches j = 0..k-1
    mov x27, #0
.Lfa_bl:
    cmp x27, x23
    b.hs .Lfa_vnx
    add x10, x19, #3840
    ldr x14, [x10, x27, lsl #3]     // blen
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lfa_bnx
    add x1, x19, #3584
    add x1, x1, x27, lsl #6         // lit_buf[j]
    add x0, x21, x24
    mov x2, x14
    mov x3, x25
    stp x11, x14, [sp, #-16]!
    bl .Lr_lit_eq
    ldp x11, x14, [sp], #16
    cbnz w0, .Lfa_hit
.Lfa_bnx:
    add x27, x27, #1
    b .Lfa_bl
.Lfa_vnx:
    cbnz x11, .Lfa_vhit
    add x20, x20, #16
    b .Lfa_vloop

.Lfa_tail:
    cmp x20, x22
    b.hs .Lfa_none
    mov x24, x20
    mov x27, #0
.Lfa_tl:
    cmp x27, x23
    b.hs .Lfa_tnx
    add x10, x19, #3840
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lfa_tbnx
    add x1, x19, #3584
    add x1, x1, x27, lsl #6
    add x0, x21, x24
    mov x2, x14
    mov x3, x25
    stp x14, xzr, [sp, #-16]!
    bl .Lr_lit_eq
    ldp x14, xzr, [sp], #16
    cbnz w0, .Lfa_hit
.Lfa_tbnx:
    add x27, x27, #1
    b .Lfa_tl
.Lfa_tnx:
    add x20, x20, #1
    b .Lfa_tail

.Lfa_hit:
    mov x0, x24
    add x1, x24, x14
    b .Lfa_ret
.Lfa_none:
    mov x0, #-1
    mov x1, #-1
.Lfa_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 4: PF_MULTI_FIRST (16B NEON 1..4 first-byte OR -> Anchored NFA) ---
.Lfn_multi:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #3920]
    ldr x22, [x19, #3960]
    ldr x23, [x19, #4000]           // k = 1..4
    add x10, x19, #3872
    ldrb w8, [x10, #0]
    dup v16.16b, w8
    ldrb w8, [x10, #1]
    dup v17.16b, w8
    ldrb w8, [x10, #2]
    dup v18.16b, w8
    ldrb w8, [x10, #3]
    dup v19.16b, w8
.Lfm_vl:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfm_tail
    ldr q0, [x21, x20]
    cmeq v2.16b, v0.16b, v16.16b
    cmp x23, #2
    b.lo 1f
    cmeq v3.16b, v0.16b, v17.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #3
    b.lo 1f
    cmeq v3.16b, v0.16b, v18.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #4
    b.lo 1f
    cmeq v3.16b, v0.16b, v19.16b
    orr v2.16b, v2.16b, v3.16b
1:  shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfm_hit
    add x20, x20, #16
    b .Lfm_vl
.Lfm_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    stp x11, xzr, [sp, #-16]!
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x11, xzr, [sp], #16
    cmp x0, #-2
    b.eq .Lfm_fb
    cmp x0, #-1
    b.ne .Lfm_ok
    cbnz x11, .Lfm_hit
    add x20, x20, #16
    b .Lfm_vl
.Lfm_tail:
    cmp x20, x22
    b.hs .Lfm_no
    ldrb w8, [x21, x20]
    add x10, x19, #3872
    mov x11, #0
2:  cmp x11, x23
    b.hs .Lfm_tnx
    ldrb w9, [x10, x11]
    cmp w8, w9
    b.eq 3f
    add x11, x11, #1
    b 2b
3:  mov x24, x20
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    cmp x0, #-2
    b.eq .Lfm_fb
    cmp x0, #-1
    b.ne .Lfm_ok
.Lfm_tnx:
    add x20, x20, #1
    b .Lfm_tail
.Lfm_ok:
    mov x1, x0
    mov x0, x24
    b .Lfm_ret
.Lfm_fb:
    mov x0, x24
    bl .Lr_nfa_general
    b .Lfm_ret
.Lfm_no:
    mov x0, #-1
    mov x1, #-1
.Lfm_ret:
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 6: PF_RANGE_FIRST (16B NEON unsigned range (c - lo) <= span -> Anchored NFA) ---
.Lfn_range:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #3920]
    ldr x22, [x19, #3960]
    add x10, x19, #3872
    ldrb w23, [x10, #0]             // lo
    ldrb w25, [x10, #1]             // span
    dup v16.16b, w23
    dup v17.16b, w25
.Lfr_vl:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfr_tail
    ldr q0, [x21, x20]
    sub v1.16b, v0.16b, v16.16b
    cmhs v2.16b, v17.16b, v1.16b    // span >= (c - lo) unsigned!
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfr_hit
    add x20, x20, #16
    b .Lfr_vl
.Lfr_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    stp x11, xzr, [sp, #-16]!
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x11, xzr, [sp], #16
    cmp x0, #-2
    b.eq .Lfr_fb
    cmp x0, #-1
    b.ne .Lfr_ok
    cbnz x11, .Lfr_hit
    add x20, x20, #16
    b .Lfr_vl
.Lfr_tail:
    cmp x20, x22
    b.hs .Lfr_no
    ldrb w8, [x21, x20]
    sub w8, w8, w23
    and w8, w8, #255
    cmp w8, w25
    b.hi .Lfr_tnx
    mov x24, x20
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    cmp x0, #-2
    b.eq .Lfr_fb
    cmp x0, #-1
    b.ne .Lfr_ok
.Lfr_tnx:
    add x20, x20, #1
    b .Lfr_tail
.Lfr_ok:
    mov x1, x0
    mov x0, x24
    b .Lfr_ret
.Lfr_fb:
    mov x0, x24
    bl .Lr_nfa_general
    b .Lfr_ret
.Lfr_no:
    mov x0, #-1
    mov x1, #-1
.Lfr_ret:
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.Lfn_none:
    mov x0, #-1
    mov x1, #-1
    ret

// --- Tier 7: PF_FLAT_SEQ (16B NEON 1/2 internal literal anchors -> inline flat sequence check!) ---
.Lfn_flat_seq:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x20, x0                     // pos
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    ldr x23, [x19, #3840]           // L = seq_len
    cmp x23, x22
    b.hi .Lfsq_no
    sub x27, x22, x23               // max_start = text_len - L
    cmp x20, x27
    b.hi .Lfsq_no
    add x10, x19, #3872
    ldrb w24, [x10, #0]             // a1_off
    ldrb w8, [x10, #1]              // a1_byte
    dup v16.16b, w8
    ldrb w25, [x10, #2]             // a2_off
    ldrb w8, [x10, #3]              // a2_byte
    dup v17.16b, w8
.Lfsq_vl:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lfsq_tl
    add x9, x21, x20
    ldr q0, [x9, x24]
    cmeq v2.16b, v0.16b, v16.16b
    cmp x24, x25
    b.eq .Lfsq_vc
    ldr q1, [x9, x25]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lfsq_vc:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfsq_vh
    add x20, x20, #16
    b .Lfsq_vl
.Lfsq_vh:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x26, x20, x13               // cand = pos + lane
    add x9, x21, x26                // text + cand
    mov x8, #0
.Lfsq_ck:
    cmp x8, x23
    b.hs .Lfsq_hit
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lfsq_ch
    // OP_CLASS
    ldrb w2, [x10, #1]
    add x3, x19, #1024
    add x3, x3, x2, lsl #5
    lsr w4, w0, #3
    and w5, w0, #7
    ldrb w6, [x3, x4]
    lsr w6, w6, w5
    tbz w6, #0, .Lfsq_vnx
    add x8, x8, #1
    b .Lfsq_ck
.Lfsq_ch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lfsq_vnx
    add x8, x8, #1
    b .Lfsq_ck
.Lfsq_vnx:
    cbnz x11, .Lfsq_vh
    add x20, x20, #16
    b .Lfsq_vl
.Lfsq_tl:
    cmp x20, x27
    b.hi .Lfsq_no
    add x9, x21, x20
    mov x8, #0
.Lfsq_tck:
    cmp x8, x23
    b.hs .Lfsq_thit
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lfsq_tch
    ldrb w2, [x10, #1]
    add x3, x19, #1024
    add x3, x3, x2, lsl #5
    lsr w4, w0, #3
    and w5, w0, #7
    ldrb w6, [x3, x4]
    lsr w6, w6, w5
    tbz w6, #0, .Lfsq_tnx
    add x8, x8, #1
    b .Lfsq_tck
.Lfsq_tch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lfsq_tnx
    add x8, x8, #1
    b .Lfsq_tck
.Lfsq_tnx:
    add x20, x20, #1
    b .Lfsq_tl
.Lfsq_thit:
    mov x26, x20
.Lfsq_hit:
    mov x0, x26
    add x1, x26, x23
    b .Lfsq_ret
.Lfsq_no:
    mov x0, #-1
    mov x1, #-1
.Lfsq_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Operations 0..7
// ============================================================================

// op 0: test(pat, text) -> bool
.Lr_op_test:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    cset x0, ne
    b .Lr_exit

// op 1: find(pat, text, out_opt) -> out_opt (str?)
.Lr_op_find:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_arg3
    mov x20, x0                     // m_start
    sub x21, x1, x0                 // m_len
    add x0, x21, #1
    ldr x8, [x19, #3936]            // alloc_fn
    blr x8
    mov x22, x0
    ldr x1, [x19, #3920]
    add x1, x1, x20
    mov x2, x21
    bl .Lr_memcpy
    strb wzr, [x22, x21]
    ldr x9, [x19, #3928]
    mov x8, #1
    stp x8, x22, [x9]
    mov x0, x9
    b .Lr_exit

// op 2: findIndex(pat, text, out_opt) -> out_opt (i64?)
.Lr_op_find_idx:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_arg3
    ldr x9, [x19, #3928]
    mov x8, #1
    stp x8, x0, [x9]
    mov x0, x9
    b .Lr_exit

// op 3: count(pat, text) -> i64
// Ultra-hot zero-overhead fast path for PF_PURE_LIT (1) & PF_PURE_ALT_LIT (2)!
.Lr_op_count:
    ldr x8, [x19, #3992]
    cmp x8, #1
    b.eq .Lrc_fast_lit
    cmp x8, #2
    b.eq .Lrc_fast_alt
    cmp x8, #3
    b.eq .Lrc_fast_pref
    cmp x8, #7
    b.eq .Lrc_fast_flatseq
    // General count loop (uses NEON prefilters for modes 3/4/6 too!)
    mov x20, #0                     // count
    mov x21, #0                     // pos
    ldr x22, [x19, #3960]           // text_len
.Lrc_gl:
    mov x0, x21
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lrc_gdone
    add x20, x20, #1
    cmp x1, x0
    b.hi .Lrc_gadv
    // Zero-length match: advance by 1 (stop if already at text_len)
    cmp x0, x22
    b.hs .Lrc_gdone
    add x21, x0, #1
    b .Lrc_gl
.Lrc_gadv:
    mov x21, x1
    b .Lrc_gl
.Lrc_gdone:
    mov x0, x20
    b .Lr_exit

// Ultra-hot NEON count loop for PF_PURE_LIT (case-sensitive 1B or 2B filter pinned in v16/v17!)
.Lrc_fast_lit:
    ldr x25, [x19, #3984]
    tbnz x25, #0, .Lrc_gen_entry    // icase uses general loop (still NEON!)
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    add x23, x19, #3584             // lit0
    ldr x24, [x19, #3840]           // lit_len
    cmp x24, x22
    b.hi .Lr_ret0
    sub x27, x22, x24               // max_start
    sub x14, x24, #1                // last_off
    ldrb w8, [x23, #0]
    dup v16.16b, w8
    ldrb w8, [x23, x14]
    dup v17.16b, w8
    mov x20, #0                     // pos
    mov x26, #0                     // count
.Lrc_fl_vl:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fl_tl
    add x9, x21, x20
    ldr q0, [x9]
    cmeq v2.16b, v0.16b, v16.16b
    cbz x14, .Lrc_fl_chk
    ldr q1, [x9, x14]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lrc_fl_chk:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fl_hit
    add x20, x20, #16
    b .Lrc_fl_vl
.Lrc_fl_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13               // cand
    cmp x24, #2
    b.ls .Lrc_fl_m
    // Inline verify bytes [1..lit_len-2]
    mov x8, #1
    add x9, x21, x16
1:  cmp x8, x14
    b.hs .Lrc_fl_m
    ldrb w0, [x9, x8]
    ldrb w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fl_nx
    add x8, x8, #1
    b 1b
.Lrc_fl_m:
    add x26, x26, #1
    add x20, x16, x24               // non-overlapping jump past match!
    b .Lrc_fl_vl
.Lrc_fl_nx:
    cbnz x11, .Lrc_fl_hit
    add x20, x20, #16
    b .Lrc_fl_vl
.Lrc_fl_tl:
    cmp x20, x27
    b.hi .Lrc_fl_done
    add x0, x21, x20
    mov x1, x23
    mov x2, x24
    mov x3, #0
    bl .Lr_lit_eq
    cbz w0, 2f
    add x26, x26, #1
    add x20, x20, x24
    b .Lrc_fl_tl
2:  add x20, x20, #1
    b .Lrc_fl_tl
.Lrc_fl_done:
    mov x0, x26
    b .Lr_exit

// Ultra-hot NEON 2-byte SIMD Teddy (tbl) + 32-bit addp bitmask count loop for PF_PURE_ALT_LIT!
// Works for ANY k = 2..4 literals (len >= 2) with 1 single fmov per 32 bytes & exact bucket dispatch!
.Lrc_fast_alt:
    ldr x25, [x19, #3984]
    tbnz x25, #0, .Lrc_gen_entry
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    ldr x23, [x19, #4000]           // k (2..4)
    cmp x23, #2
    b.lo .Lrc_fa_1byte
    cmp x23, #4
    b.hi .Lrc_fa_1byte
    // Check all k literals have len >= 2
    add x10, x19, #3840
    mov x8, #0
.Lrc_ft_cl:
    cmp x8, x23
    b.hs .Lrc_ft_build
    ldr x9, [x10, x8, lsl #3]
    cmp x9, #2
    b.lo .Lrc_fa_1byte
    add x8, x8, #1
    b .Lrc_ft_cl
.Lrc_ft_build:
    // Build 4 x 16B Teddy nibble tables on stack (64 bytes): lo0[0], hi0[16], lo1[32], hi1[48]
    sub sp, sp, #64
    movi v0.16b, #0
    stp q0, q0, [sp]
    stp q0, q0, [sp, #32]
    mov x8, #0                      // lit idx 0..k-1
.Lrc_ft_bl:
    cmp x8, x23
    b.hs .Lrc_ft_load
    mov w9, #1
    lsl w9, w9, w8                  // bitmask = 1 << i
    add x10, x19, #3584
    add x10, x10, x8, lsl #6        // lit[i] ptr
    ldrb w11, [x10, #0]             // b0
    and w12, w11, #15               // lo0
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    lsr w12, w11, #4                // hi0
    add x12, x12, #16
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    ldrb w11, [x10, #1]             // b1
    and w12, w11, #15               // lo1
    add x12, x12, #32
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    lsr w12, w11, #4                // hi1
    add x12, x12, #48
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    add x8, x8, #1
    b .Lrc_ft_bl
.Lrc_ft_load:
    ldp q16, q17, [sp]              // v16=lo0, v17=hi0
    ldp q18, q19, [sp, #32]         // v18=lo1, v19=hi1
    add sp, sp, #64
    mov w8, #15
    dup v20.16b, w8                 // v20 = 0x0F
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v21.2d, x8                  // v21 = {1,2,4,8,16,32,64,128} x 2
    mov x20, #0
    mov x26, #0
.Lrc_fa2_vl:
    add x8, x20, #33
    cmp x8, x22
    b.hi .Lrc_fa2_v16
    add x9, x21, x20
    ldp q0, q1, [x9]                // text[pos .. pos+31]
    add x10, x9, #1
    ldp q2, q3, [x10]               // text[pos+1 .. pos+32]
    // Low 16B Teddy
    and v4.16b, v0.16b, v20.16b
    ushr v5.16b, v0.16b, #4
    and v6.16b, v2.16b, v20.16b
    ushr v7.16b, v2.16b, #4
    tbl v4.16b, {v16.16b}, v4.16b
    tbl v5.16b, {v17.16b}, v5.16b
    tbl v6.16b, {v18.16b}, v6.16b
    tbl v7.16b, {v19.16b}, v7.16b
    and v4.16b, v4.16b, v5.16b
    and v6.16b, v6.16b, v7.16b
    and v4.16b, v4.16b, v6.16b
    // High 16B Teddy
    and v22.16b, v1.16b, v20.16b
    ushr v23.16b, v1.16b, #4
    and v24.16b, v3.16b, v20.16b
    ushr v25.16b, v3.16b, #4
    tbl v22.16b, {v16.16b}, v22.16b
    tbl v23.16b, {v17.16b}, v23.16b
    tbl v24.16b, {v18.16b}, v24.16b
    tbl v25.16b, {v19.16b}, v25.16b
    and v22.16b, v22.16b, v23.16b
    and v24.16b, v24.16b, v25.16b
    and v22.16b, v22.16b, v24.16b
    // Pack ALL 32 lanes (non-zero -> bit 1) into ONE 32-bit mask w11 via addp!
    cmtst v4.16b, v4.16b, v4.16b
    cmtst v22.16b, v22.16b, v22.16b
    and v4.16b, v4.16b, v21.16b
    and v22.16b, v22.16b, v21.16b
    addp v4.16b, v4.16b, v22.16b
    addp v4.16b, v4.16b, v4.16b
    addp v4.16b, v4.16b, v4.16b
    fmov w11, s4
    cbnz w11, .Lrc_fa2_hit
    add x20, x20, #32
    b .Lrc_fa2_vl
.Lrc_fa2_v16:
    add x8, x20, #17
    cmp x8, x22
    b.hi .Lrc_fa_tl
    add x9, x21, x20
    ldr q0, [x9]
    ldr q2, [x9, #1]
    and v4.16b, v0.16b, v20.16b
    ushr v5.16b, v0.16b, #4
    and v6.16b, v2.16b, v20.16b
    ushr v7.16b, v2.16b, #4
    tbl v4.16b, {v16.16b}, v4.16b
    tbl v5.16b, {v17.16b}, v5.16b
    tbl v6.16b, {v18.16b}, v6.16b
    tbl v7.16b, {v19.16b}, v7.16b
    and v4.16b, v4.16b, v5.16b
    and v6.16b, v6.16b, v7.16b
    and v4.16b, v4.16b, v6.16b
    cmtst v4.16b, v4.16b, v4.16b
    and v4.16b, v4.16b, v21.16b
    movi v22.16b, #0
    addp v4.16b, v4.16b, v22.16b
    addp v4.16b, v4.16b, v4.16b
    addp v4.16b, v4.16b, v4.16b
    fmov w11, s4
    cbnz w11, .Lrc_fa2_hit16
    add x20, x20, #16
    b .Lrc_fa2_vl
.Lrc_fa2_hit:
    rbit w12, w11
    clz w12, w12                    // lane 0..31
    sub w13, w11, #1
    and w11, w11, w13               // clear lowest set bit
    add x24, x20, x12               // cand
    mov x27, #0
.Lrc_fa2_bl:
    cmp x27, x23
    b.hs .Lrc_fa2_nx
    add x10, x19, #3840
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lrc_fa2_bnx
    add x9, x19, #3584
    add x9, x9, x27, lsl #6
    add x16, x21, x24
    cmp x14, #4
    b.lo .Lrc_fa2_bcmp
    cmp x14, #8
    b.hi .Lrc_fa2_bcmp
    ldr w0, [x16]
    ldr w1, [x9]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx
    cmp x14, #4
    b.eq .Lrc_fa2_m
    sub x8, x14, #4
    ldr w0, [x16, x8]
    ldr w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx
    b .Lrc_fa2_m
.Lrc_fa2_bcmp:
    mov x8, #0
21: cmp x8, x14
    b.hs .Lrc_fa2_m
    ldrb w0, [x16, x8]
    ldrb w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx
    add x8, x8, #1
    b 21b
.Lrc_fa2_m:
    add x26, x26, #1
    // Zero-reload mask reuse! If next non-overlapping offset is inside [x20..x20+31] and w11 has bits, keep going!
    add x8, x12, x14
    cmp x8, #32
    b.hs .Lrc_fa2_mjmp
    lsr w9, w11, w8
    cbz w9, .Lrc_fa2_adv32
    lsl w11, w9, w8
    b .Lrc_fa2_hit
.Lrc_fa2_mjmp:
    add x20, x24, x14
    b .Lrc_fa2_vl
.Lrc_fa2_bnx:
    add x27, x27, #1
    b .Lrc_fa2_bl
.Lrc_fa2_nx:
    cbnz w11, .Lrc_fa2_hit
.Lrc_fa2_adv32:
    add x20, x20, #32
    b .Lrc_fa2_vl

.Lrc_fa2_hit16:
    rbit w12, w11
    clz w12, w12
    sub w13, w11, #1
    and w11, w11, w13
    add x24, x20, x12
    mov x27, #0
.Lrc_fa2_bl16:
    cmp x27, x23
    b.hs .Lrc_fa2_nx16
    add x10, x19, #3840
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lrc_fa2_bnx16
    add x9, x19, #3584
    add x9, x9, x27, lsl #6
    add x16, x21, x24
    mov x8, #0
22: cmp x8, x14
    b.hs .Lrc_fa2_m16
    ldrb w0, [x16, x8]
    ldrb w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx16
    add x8, x8, #1
    b 22b
.Lrc_fa2_m16:
    add x26, x26, #1
    add x20, x24, x14
    b .Lrc_fa2_vl
.Lrc_fa2_bnx16:
    add x27, x27, #1
    b .Lrc_fa2_bl16
.Lrc_fa2_nx16:
    cbnz w11, .Lrc_fa2_hit16
    add x20, x20, #16
    b .Lrc_fa2_vl

.Lrc_fa_1byte:
    ldrb w8, [x19, #3584]
    dup v16.16b, w8
    add x10, x19, #3648
    ldrb w8, [x10]
    dup v17.16b, w8
    add x10, x19, #3712
    ldrb w8, [x10]
    dup v18.16b, w8
    add x10, x19, #3776
    ldrb w8, [x10]
    dup v19.16b, w8
    mov x20, #0                     // pos
    mov x26, #0                     // count
.Lrc_fa_vl:
    add x8, x20, #32
    cmp x8, x22
    b.hi .Lrc_fa_v16
    add x9, x21, x20
    ldp q0, q1, [x9]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v3.16b, v0.16b, v17.16b
    cmeq v4.16b, v1.16b, v16.16b
    cmeq v5.16b, v1.16b, v17.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    cmp x23, #3
    b.lo 11f
    cmeq v3.16b, v0.16b, v18.16b
    cmeq v5.16b, v1.16b, v18.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    cmp x23, #4
    b.lo 11f
    cmeq v3.16b, v0.16b, v19.16b
    cmeq v5.16b, v1.16b, v19.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
11: orr v6.16b, v2.16b, v4.16b
    shrn v6.8b, v6.8h, #4
    fmov x11, d6
    cbnz x11, .Lrc_fa_v32h
    add x20, x20, #32
    b .Lrc_fa_vl
.Lrc_fa_v32h:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    shrn v4.8b, v4.8h, #4
    fmov x11, d4
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    b .Lrc_fa_vl
.Lrc_fa_v16:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lrc_fa_tl
    ldr q0, [x21, x20]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v3.16b, v0.16b, v17.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #3
    b.lo 1f
    cmeq v3.16b, v0.16b, v18.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #4
    b.lo 1f
    cmeq v3.16b, v0.16b, v19.16b
    orr v2.16b, v2.16b, v3.16b
1:  shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    b .Lrc_fa_vl
.Lrc_fa_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13               // cand
    mov x27, #0
.Lrc_fa_bl:
    cmp x27, x23
    b.hs .Lrc_fa_nx
    add x10, x19, #3840
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lrc_fa_bnx
    add x9, x19, #3584
    add x9, x9, x27, lsl #6
    add x16, x21, x24
    mov x8, #0
2:  cmp x8, x14
    b.hs .Lrc_fa_m
    ldrb w0, [x16, x8]
    ldrb w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa_bnx
    add x8, x8, #1
    b 2b
.Lrc_fa_m:
    add x26, x26, #1
    add x20, x24, x14               // non-overlapping jump past match!
    b .Lrc_fa_vl
.Lrc_fa_bnx:
    add x27, x27, #1
    b .Lrc_fa_bl
.Lrc_fa_nx:
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    b .Lrc_fa_vl
.Lrc_fa_tl:
    cmp x20, x22
    b.hs .Lrc_fa_done
    mov x27, #0
.Lrc_fa_tbl:
    cmp x27, x23
    b.hs .Lrc_fa_tnx
    add x10, x19, #3840
    ldr x14, [x10, x27, lsl #3]
    add x15, x20, x14
    cmp x15, x22
    b.hi 3f
    add x1, x19, #3584
    add x1, x1, x27, lsl #6
    add x0, x21, x20
    mov x2, x14
    mov x3, #0
    stp x14, xzr, [sp, #-16]!
    bl .Lr_lit_eq
    ldp x14, xzr, [sp], #16
    cbz w0, 3f
    add x26, x26, #1
    add x20, x20, x14
    b .Lrc_fa_tl
3:  add x27, x27, #1
    b .Lrc_fa_tbl
.Lrc_fa_tnx:
    add x20, x20, #1
    b .Lrc_fa_tl
.Lrc_fa_done:
    mov x0, x26
    b .Lr_exit

.Lrc_gen_entry:
    mov x20, #0
    mov x21, #0
    ldr x22, [x19, #3960]
    b .Lrc_gl

// Ultra-hot pinned NEON count loop for Tier 3 PF_LIT_PREFIX (e.g. "ERROR [0-9]+")!
.Lrc_fast_pref:
    ldr x8, [x19, #3984]
    tbnz x8, #0, .Lrc_gen_entry     // icase -> general
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    add x23, x19, #3584             // lit0
    ldr x24, [x19, #3840]           // lit_len
    cmp x24, x22
    b.hi .Lr_ret0
    // Detect <literal><class>+ fast pattern (states[L]=OP_CLASS, [L+1]=SPLIT(L,L+2), [L+2]=OP_MATCH)!
    mov x25, #-1                    // fast class ptr (-1 = none)
    ldr x8, [x19, #3968]
    add x9, x24, #3
    cmp x8, x9
    b.ne .Lrc_fp_go
    add x10, x19, x24, lsl #3
    ldrb w11, [x10, #0]
    cmp w11, #3                     // OP_CLASS
    b.ne .Lrc_fp_go
    ldrb w11, [x10, #8]             // states[L+1].op
    cmp w11, #4                     // OP_SPLIT
    b.ne .Lrc_fp_go
    ldrh w12, [x10, #12]            // out1 == L
    cmp w12, w24
    b.ne .Lrc_fp_go
    ldrh w12, [x10, #14]            // out2 == L + 2
    add w13, w24, #2
    cmp w12, w13
    b.ne .Lrc_fp_go
    ldrb w11, [x10, #16]            // states[L+2].op == OP_MATCH
    cbnz w11, .Lrc_fp_go
    ldrb w12, [x10, #1]             // class_idx
    add x25, x19, #1024
    add x25, x25, x12, lsl #5       // x25 = direct pointer to 32B class bitmap!
.Lrc_fp_go:
    cmp x25, #-1
    b.eq .Lrc_gen_entry             // non-<class>+ prefix -> existing NEON loop
    sub x27, x22, x24               // max_start (need at least 1 char after prefix!)
    cbz x27, .Lr_ret0
    sub x27, x27, #1
    sub x14, x24, #1                // last_off
    ldrb w8, [x23, #0]
    dup v16.16b, w8
    ldrb w8, [x23, x14]
    dup v17.16b, w8
    // Detect pure [0-9] bitmap in x17 (1 = direct (c-'0')<=9, 0 = bitmap lookup!)
    mov x17, #0
    ldr x8, [x25, #0]
    movz x9, #0x03FF, lsl #48
    cmp x8, x9
    b.ne .Lrc_fp_nd
    ldr x9, [x25, #8]
    ldr x10, [x25, #16]
    ldr x11, [x25, #24]
    orr x9, x9, x10
    orr x9, x9, x11
    cbnz x9, .Lrc_fp_nd
    mov x17, #1
.Lrc_fp_nd:
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v20.2d, x8                  // v20 = 64B addp bitmask
    mov x20, #0                     // pos
    mov x26, #0                     // count
.Lrc_fp_vl:
    // 64B/iter NEON with ONE fmov per 64 bytes!
    add x8, x20, #63
    cmp x8, x27
    b.hi .Lrc_fp_v16
    add x9, x21, x20
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v1.16b, v1.16b, v16.16b
    cmeq v2.16b, v2.16b, v16.16b
    cmeq v3.16b, v3.16b, v16.16b
    cbz x14, .Lrc_fp_c64
    add x10, x9, x14
    ldp q4, q5, [x10]
    ldp q6, q7, [x10, #32]
    cmeq v4.16b, v4.16b, v17.16b
    cmeq v5.16b, v5.16b, v17.16b
    cmeq v6.16b, v6.16b, v17.16b
    cmeq v7.16b, v7.16b, v17.16b
    and v0.16b, v0.16b, v4.16b
    and v1.16b, v1.16b, v5.16b
    and v2.16b, v2.16b, v6.16b
    and v3.16b, v3.16b, v7.16b
.Lrc_fp_c64:
    and v0.16b, v0.16b, v20.16b
    and v1.16b, v1.16b, v20.16b
    and v2.16b, v2.16b, v20.16b
    and v3.16b, v3.16b, v20.16b
    addp v0.16b, v0.16b, v1.16b
    addp v2.16b, v2.16b, v3.16b
    addp v0.16b, v0.16b, v2.16b
    addp v0.16b, v0.16b, v0.16b
    fmov x11, d0
    cbnz x11, .Lrc_fp_hit64
    add x20, x20, #64
    b .Lrc_fp_vl
.Lrc_fp_hit64:
    rbit x12, x11
    clz x12, x12                    // lane 0..63
    sub x13, x11, #1
    and x11, x11, x13
    add x16, x20, x12               // cand
    add x9, x21, x16
    // Fast word compare for 4..8B prefix!
    cmp x24, #4
    b.lo .Lrc_fp_m64b
    cmp x24, #8
    b.hi .Lrc_fp_m64b
    ldr w0, [x9]
    ldr w1, [x23]
    cmp w0, w1
    b.ne .Lrc_fp_nx64
    cmp x24, #4
    b.eq .Lrc_fp_c64ok
    sub x8, x24, #4
    ldr w0, [x9, x8]
    ldr w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fp_nx64
    b .Lrc_fp_c64ok
.Lrc_fp_m64b:
    mov x8, #1
11: cmp x8, x14
    b.hs .Lrc_fp_c64ok
    ldrb w0, [x9, x8]
    ldrb w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fp_nx64
    add x8, x8, #1
    b 11b
.Lrc_fp_c64ok:
    add x8, x16, x24
    cbnz x17, .Lrc_fp_d64
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, .Lrc_fp_nx64
    add x26, x26, #1
    add x8, x8, #1
12: cmp x8, x22
    b.hs .Lrc_fp_m64done
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, .Lrc_fp_m64done
    add x8, x8, #1
    b 12b
.Lrc_fp_d64:
    ldrb w0, [x21, x8]
    sub w1, w0, #48
    cmp w1, #9
    b.hi .Lrc_fp_nx64
    add x26, x26, #1
    add x8, x8, #1
13: cmp x8, x22
    b.hs .Lrc_fp_m64done
    ldrb w0, [x21, x8]
    sub w1, w0, #48
    cmp w1, #9
    b.hi .Lrc_fp_m64done
    add x8, x8, #1
    b 13b
.Lrc_fp_m64done:
    // Zero-reload mask reuse inside [x20..x20+63]!
    sub x9, x8, x20
    cmp x9, #64
    b.hs .Lrc_fp_m64jmp
    lsr x10, x11, x9
    cbz x10, .Lrc_fp_adv64
    lsl x11, x10, x9
    b .Lrc_fp_hit64
.Lrc_fp_m64jmp:
    mov x20, x8
    b .Lrc_fp_vl
.Lrc_fp_nx64:
    cbnz x11, .Lrc_fp_hit64
.Lrc_fp_adv64:
    add x20, x20, #64
    b .Lrc_fp_vl
.Lrc_fp_v16:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fp_tl
    add x9, x21, x20
    ldr q0, [x9]
    cmeq v2.16b, v0.16b, v16.16b
    cbz x14, .Lrc_fp_chk
    ldr q1, [x9, x14]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lrc_fp_chk:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fp_hit
    add x20, x20, #16
    b .Lrc_fp_vl
.Lrc_fp_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13               // cand
    // Check middle prefix bytes [1..last_off-1]
    mov x8, #1
    add x9, x21, x16
1:  cmp x8, x14
    b.hs 2f
    ldrb w0, [x9, x8]
    ldrb w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fp_nx
    add x8, x8, #1
    b 1b
2:  // Check 1+ class chars starting at cand + lit_len
    add x8, x16, x24
    cbnz x17, .Lrc_fp_dig
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, .Lrc_fp_nx
    add x26, x26, #1
    add x8, x8, #1
3:  cmp x8, x22
    b.hs 4f
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, 4f
    add x8, x8, #1
    b 3b
4:  mov x20, x8
    b .Lrc_fp_vl
.Lrc_fp_dig:
    ldrb w0, [x21, x8]
    sub w1, w0, #48
    cmp w1, #9
    b.hi .Lrc_fp_nx
    add x26, x26, #1
    add x8, x8, #1
31: cmp x8, x22
    b.hs 4b
    ldrb w0, [x21, x8]
    sub w1, w0, #48
    cmp w1, #9
    b.hi 4b
    add x8, x8, #1
    b 31b
.Lrc_fp_nx:
    cbnz x11, .Lrc_fp_hit
    add x20, x20, #16
    b .Lrc_fp_vl
.Lrc_fp_tl:
    cmp x20, x27
    b.hi .Lrc_fp_done
    add x0, x21, x20
    mov x1, x23
    mov x2, x24
    mov x3, #0
    bl .Lr_lit_eq
    cbz w0, 6f
    add x8, x20, x24
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, 6f
    add x26, x26, #1
    add x8, x8, #1
5:  cmp x8, x22
    b.hs 7f
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, 7f
    add x8, x8, #1
    b 5b
7:  mov x20, x8
    b .Lrc_fp_tl
6:  add x20, x20, #1
    b .Lrc_fp_tl
.Lrc_fp_done:
    mov x0, x26
    b .Lr_exit

// Ultra-hot pinned NEON count loop for Tier 7 PF_FLAT_SEQ (e.g. "[0-9]{4}-[0-9]{2}-[0-9]{2}")!
.Lrc_fast_flatseq:
    ldr x21, [x19, #3920]           // text
    ldr x22, [x19, #3960]           // text_len
    ldr x23, [x19, #3840]           // L
    cmp x23, x22
    b.hi .Lr_ret0
    sub x27, x22, x23               // max_start
    add x10, x19, #3872
    ldrb w24, [x10, #0]             // a1_off
    ldrb w8, [x10, #1]
    dup v16.16b, w8
    ldrb w25, [x10, #2]             // a2_off
    ldrb w8, [x10, #3]
    dup v17.16b, w8
    // Pre-check if ALL OP_CLASS states in [0..L-1] are pure [0-9] (and L <= 64)!
    // If yes, set x17 = 1 (0 = general bitmap fallback), and use 3-instruction digit check!
    mov x17, #0
    cmp x23, #64
    b.hi .Lrc_fs_go
    movz x14, #0x03FF, lsl #48      // exact [0-9] bytes 0..7
    mov x8, #0
.Lrc_fs_pd:
    cmp x8, x23
    b.hs .Lrc_fs_pdy
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1                      // OP_LIT
    b.eq .Lrc_fs_pdn
    ldrb w2, [x10, #1]
    add x3, x19, #1024
    add x3, x3, x2, lsl #5
    ldr x4, [x3, #0]
    cmp x4, x14
    b.ne .Lrc_fs_go
    ldr x4, [x3, #8]
    ldr x5, [x3, #16]
    ldr x6, [x3, #24]
    orr x4, x4, x5
    orr x4, x4, x6
    cbnz x4, .Lrc_fs_go
.Lrc_fs_pdn:
    add x8, x8, #1
    b .Lrc_fs_pd
.Lrc_fs_pdy:
    mov x17, #1
    // Detect structural shape DDDD X DD Y DD (len=10, a1=4, a2=7) -> 10-instruction SWAR verifier!
    cmp x23, #10
    b.ne .Lrc_fs_go
    cmp x24, #4
    b.ne .Lrc_fs_go
    cmp x25, #7
    b.ne .Lrc_fs_go
    // Ensure positions 0,1,2,3,5,6,8,9 are ALL OP_CLASS (i.e. [0-9] since x17==1!)
    ldrb w1, [x19, #0]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #8]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #16]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #24]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #40]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #48]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #64]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #72]
    cmp w1, #3
    b.ne .Lrc_fs_go
    // Shape matched! Preload 4-byte ASCII-digit SWAR constants (w4..w6) + 64B addp mask (v20)!
    mov w4, #0x3030
    movk w4, #0x3030, lsl #16       // 0x30303030
    mov w5, #0x4646
    movk w5, #0x4646, lsl #16       // 0x46464646
    mov w6, #0x8080
    movk w6, #0x8080, lsl #16       // 0x80808080
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v20.2d, x8
    mov x20, #0
    mov x26, #0
.Lrc_fd_vl:
    // 64B/iter NEON with ONE fmov per 64 bytes + ZERO-RELOAD mask reuse!
    add x8, x20, #63
    cmp x8, x27
    b.hi .Lrc_fd_v16
    add x9, x21, x20
    add x10, x9, #4
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    add x10, x9, #7
    ldp q4, q5, [x10]
    ldp q6, q7, [x10, #32]
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v4.16b, v4.16b, v17.16b
    cmeq v1.16b, v1.16b, v16.16b
    cmeq v5.16b, v5.16b, v17.16b
    cmeq v2.16b, v2.16b, v16.16b
    cmeq v6.16b, v6.16b, v17.16b
    cmeq v3.16b, v3.16b, v16.16b
    cmeq v7.16b, v7.16b, v17.16b
    and v0.16b, v0.16b, v4.16b
    and v1.16b, v1.16b, v5.16b
    and v2.16b, v2.16b, v6.16b
    and v3.16b, v3.16b, v7.16b
    and v0.16b, v0.16b, v20.16b
    and v1.16b, v1.16b, v20.16b
    and v2.16b, v2.16b, v20.16b
    and v3.16b, v3.16b, v20.16b
    addp v0.16b, v0.16b, v1.16b
    addp v2.16b, v2.16b, v3.16b
    addp v0.16b, v0.16b, v2.16b
    addp v0.16b, v0.16b, v0.16b
    fmov x11, d0
    cbnz x11, .Lrc_fd_vh64
    add x20, x20, #64
    b .Lrc_fd_vl
.Lrc_fd_vh64:
    rbit x12, x11
    clz x12, x12                    // lane 0..63
    sub x13, x11, #1
    and x11, x11, x13
    add x16, x20, x12               // cand
    add x9, x21, x16
    // 10-instruction EXACT SWAR check for DDDD[a1]DD[a2]DD (a1 and a2 already matched by NEON!)
    ldr w0, [x9]                    // bytes 0..3
    sub w1, w0, w4
    add w2, w0, w5
    orr w1, w1, w2
    tst w1, w6
    b.ne .Lrc_fd_nx64
    ldrh w0, [x9, #5]               // bytes 5..6
    ldrh w3, [x9, #8]               // bytes 8..9
    orr w0, w0, w3, lsl #16
    sub w1, w0, w4
    add w2, w0, w5
    orr w1, w1, w2
    tst w1, w6
    b.ne .Lrc_fd_nx64
    add x26, x26, #1
    // Zero-reload mask reuse! Keep scanning remaining non-overlapping bits in x11!
    add x8, x12, #10
    cmp x8, #64
    b.hs .Lrc_fd_mjmp
    lsr x9, x11, x8
    cbz x9, .Lrc_fd_adv64
    lsl x11, x9, x8
    b .Lrc_fd_vh64
.Lrc_fd_mjmp:
    add x20, x16, #10
    b .Lrc_fd_vl
.Lrc_fd_nx64:
    cbnz x11, .Lrc_fd_vh64
.Lrc_fd_adv64:
    add x20, x20, #64
    b .Lrc_fd_vl
.Lrc_fd_v16:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fs_tl
    add x9, x21, x20
    ldr q0, [x9, #4]
    ldr q1, [x9, #7]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fd_vh
    add x20, x20, #16
    b .Lrc_fd_vl
.Lrc_fd_vh:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13               // cand
    add x9, x21, x16
    // 10-instruction EXACT SWAR check for DDDD[a1]DD[a2]DD (a1 and a2 already matched by NEON!)
    ldr w0, [x9]                    // bytes 0..3
    sub w1, w0, w4
    add w2, w0, w5
    orr w1, w1, w2
    tst w1, w6
    b.ne .Lrc_fd_nx
    ldrh w0, [x9, #5]               // bytes 5..6
    ldrh w3, [x9, #8]               // bytes 8..9
    orr w0, w0, w3, lsl #16
    sub w1, w0, w4
    add w2, w0, w5
    orr w1, w1, w2
    tst w1, w6
    b.ne .Lrc_fd_nx
    add x26, x26, #1
    add x20, x16, #10
    b .Lrc_fd_vl
.Lrc_fd_nx:
    cbnz x11, .Lrc_fd_vh
    add x20, x20, #16
    b .Lrc_fd_vl
.Lrc_fs_go:
    mov x20, #0                     // pos
    mov x26, #0                     // count
.Lrc_fs_vl:
    add x8, x20, #31
    cmp x8, x27
    b.hi .Lrc_fs_v16
    add x9, x21, x20
    add x10, x9, x24
    ldp q0, q4, [x10]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v5.16b, v4.16b, v16.16b
    cmp x24, x25
    b.eq .Lrc_fs_c32
    add x10, x9, x25
    ldp q1, q6, [x10]
    cmeq v3.16b, v1.16b, v17.16b
    cmeq v7.16b, v6.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
    and v5.16b, v5.16b, v7.16b
.Lrc_fs_c32:
    orr v6.16b, v2.16b, v5.16b
    shrn v6.8b, v6.8h, #4
    fmov x11, d6
    cbnz x11, .Lrc_fs_v32h
    add x20, x20, #32
    b .Lrc_fs_vl
.Lrc_fs_v32h:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    shrn v5.8b, v5.8h, #4
    fmov x11, d5
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    b .Lrc_fs_vl
.Lrc_fs_v16:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fs_tl
    add x9, x21, x20
    ldr q0, [x9, x24]
    cmeq v2.16b, v0.16b, v16.16b
    cmp x24, x25
    b.eq .Lrc_fs_vc
    ldr q1, [x9, x25]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lrc_fs_vc:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    b .Lrc_fs_vl
.Lrc_fs_vh:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13               // cand
    add x9, x21, x16
    mov x8, #0
    cbz x17, .Lrc_fs_ck
.Lrc_fs_dck:
    cmp x8, x23
    b.hs .Lrc_fs_m
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lrc_fs_dch
    sub w2, w0, #48
    cmp w2, #9
    b.hi .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_dck
.Lrc_fs_dch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_dck
.Lrc_fs_ck:
    cmp x8, x23
    b.hs .Lrc_fs_m
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lrc_fs_ch
    ldrb w2, [x10, #1]
    add x3, x19, #1024
    add x3, x3, x2, lsl #5
    lsr w4, w0, #3
    and w5, w0, #7
    ldrb w6, [x3, x4]
    lsr w6, w6, w5
    tbz w6, #0, .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_ck
.Lrc_fs_ch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_ck
.Lrc_fs_m:
    add x26, x26, #1
    add x20, x16, x23               // non-overlapping jump past match!
    b .Lrc_fs_vl
.Lrc_fs_nx:
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    b .Lrc_fs_vl
.Lrc_fs_tl:
    cmp x20, x27
    b.hi .Lrc_fs_done
    add x9, x21, x20
    mov x8, #0
.Lrc_fs_tck:
    cmp x8, x23
    b.hs .Lrc_fs_tm
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lrc_fs_tch
    ldrb w2, [x10, #1]
    add x3, x19, #1024
    add x3, x3, x2, lsl #5
    lsr w4, w0, #3
    and w5, w0, #7
    ldrb w6, [x3, x4]
    lsr w6, w6, w5
    tbz w6, #0, .Lrc_fs_tnx
    add x8, x8, #1
    b .Lrc_fs_tck
.Lrc_fs_tch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lrc_fs_tnx
    add x8, x8, #1
    b .Lrc_fs_tck
.Lrc_fs_tm:
    add x26, x26, #1
    add x20, x20, x23
    b .Lrc_fs_tl
.Lrc_fs_tnx:
    add x20, x20, #1
    b .Lrc_fs_tl
.Lrc_fs_done:
    mov x0, x26
    b .Lr_exit

// op 4: findAll(pat, text, out_vec) -> out_vec (Vec<str>)
.Lr_op_find_all:
    mov x20, #0                     // pos
    ldr x21, [x19, #3960]           // text_len
.Lrofa_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_arg3
    mov x22, x0                     // m_start
    mov x23, x1                     // m_end
    sub x24, x23, x22               // m_len
    add x0, x24, #1
    ldr x8, [x19, #3936]            // alloc_fn
    blr x8
    mov x25, x0
    ldr x1, [x19, #3920]
    add x1, x1, x22
    mov x2, x24
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    // Push slice str into out_vec: vec_push(out_vec, str_ptr, 8)
    ldr x0, [x19, #3928]
    mov x1, x25
    mov x2, #8
    ldr x8, [x19, #3944]            // vec_push_fn
    blr x8
    cmp x23, x22
    b.hi .Lrofa_adv
    cmp x22, x21
    b.hs .Lr_ret_arg3
    add x20, x22, #1
    b .Lrofa_l
.Lrofa_adv:
    mov x20, x23
    b .Lrofa_l

// op 5: replace(pat, text, repl) -> str
.Lr_op_replace:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_text               // zero-alloc O(1) when no match!
    mov x20, x0                     // m_start
    mov x21, x1                     // m_end
    ldr x0, [x19, #3928]            // repl
    bl .Lr_strlen
    mov x22, x0                     // repl_len
    ldr x23, [x19, #3960]           // text_len
    sub x8, x21, x20                // m_len
    sub x24, x23, x8
    add x24, x24, x22               // out_len = text_len - m_len + repl_len
    add x0, x24, #1
    ldr x8, [x19, #3936]
    blr x8
    mov x25, x0                     // out
    // Copy prefix [0..m_start)
    ldr x1, [x19, #3920]
    mov x2, x20
    bl .Lr_memcpy
    // Copy repl
    add x0, x25, x20
    ldr x1, [x19, #3928]
    mov x2, x22
    bl .Lr_memcpy
    // Copy suffix [m_end..text_len)
    add x0, x25, x20
    add x0, x0, x22
    ldr x1, [x19, #3920]
    add x1, x1, x21
    sub x2, x23, x21
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    mov x0, x25
    b .Lr_exit

// op 6: replaceAll(pat, text, repl) -> str (2-pass exact-size allocation!)
.Lr_op_replace_all:
    ldr x0, [x19, #3928]
    bl .Lr_strlen
    str x0, [x19, #4032]            // repl_len
    // Pass 1: count matches and total matched length
    mov x20, #0                     // pos
    ldr x21, [x19, #3960]           // text_len
    mov x22, #0                     // match_count
    mov x23, #0                     // total_mlen
.Lra1_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lra1_done
    add x22, x22, #1
    sub x8, x1, x0
    add x23, x23, x8
    cmp x1, x0
    b.hi .Lra1_adv
    cmp x0, x21
    b.hs .Lra1_done
    add x20, x0, #1
    b .Lra1_l
.Lra1_adv:
    mov x20, x1
    b .Lra1_l
.Lra1_done:
    cbz x22, .Lr_ret_text           // zero matches -> return original text!
    ldr x24, [x19, #4032]           // repl_len
    mul x8, x22, x24
    sub x25, x21, x23
    add x25, x25, x8                // out_len
    add x0, x25, #1
    ldr x8, [x19, #3936]
    blr x8
    str x0, [x19, #4040]            // out_buf
    mov x26, x0                     // dst cursor
    // Pass 2: write segments + repl
    mov x20, #0                     // search_pos
    mov x27, #0                     // prev_end
.Lra2_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lra2_tail
    mov x22, x0                     // m_start
    mov x23, x1                     // m_end
    // Copy gap [prev_end .. m_start)
    sub x2, x22, x27
    cbz x2, 1f
    mov x0, x26
    ldr x1, [x19, #3920]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x22, x27
    add x26, x26, x2
1:  // Copy repl
    cbz x24, 2f
    mov x0, x26
    ldr x1, [x19, #3928]
    mov x2, x24
    bl .Lr_memcpy
    add x26, x26, x24
2:  mov x27, x23
    cmp x23, x22
    b.hi .Lra2_adv
    cmp x22, x21
    b.hs .Lra2_tail
    add x20, x22, #1
    b .Lra2_l
.Lra2_adv:
    mov x20, x23
    b .Lra2_l
.Lra2_tail:
    sub x2, x21, x27
    cbz x2, 3f
    mov x0, x26
    ldr x1, [x19, #3920]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x21, x27
    add x26, x26, x2
3:  strb wzr, [x26]
    ldr x0, [x19, #4040]
    b .Lr_exit

// op 7: split(pat, text, out_vec) -> out_vec (Vec<str>)
.Lr_op_split:
    mov x20, #0                     // search_pos
    mov x27, #0                     // prev_end
    ldr x21, [x19, #3960]           // text_len
.Lros_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lros_tail
    mov x22, x0                     // m_start
    mov x23, x1                     // m_end
    // Zero-length match at prev_end: advance search_pos by 1 (avoid infinite empty split at start)
    cmp x22, x23
    b.ne .Lros_emit
    cmp x22, x27
    b.ne .Lros_emit
    cmp x22, x21
    b.hs .Lros_tail
    add x20, x22, #1
    b .Lros_l
.Lros_emit:
    // Push text[prev_end..m_start)
    sub x24, x22, x27
    add x0, x24, #1
    ldr x8, [x19, #3936]
    blr x8
    mov x25, x0
    ldr x1, [x19, #3920]
    add x1, x1, x27
    mov x2, x24
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    ldr x0, [x19, #3928]
    mov x1, x25
    mov x2, #8
    ldr x8, [x19, #3944]
    blr x8
    mov x27, x23
    cmp x23, x22
    b.hi .Lros_adv
    cmp x22, x21
    b.hs .Lros_tail
    add x20, x22, #1
    b .Lros_l
.Lros_adv:
    mov x20, x23
    b .Lros_l
.Lros_tail:
    // Push final segment text[prev_end..text_len)
    sub x24, x21, x27
    add x0, x24, #1
    ldr x8, [x19, #3936]
    blr x8
    mov x25, x0
    ldr x1, [x19, #3920]
    add x1, x1, x27
    mov x2, x24
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    ldr x0, [x19, #3928]
    mov x1, x25
    mov x2, #8
    ldr x8, [x19, #3944]
    blr x8
    b .Lr_ret_arg3
