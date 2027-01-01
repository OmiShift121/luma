# compiler/backend/arm32/modules/runtime.inc — Linux ARM32 EABI runtime helpers & rodata
# ==============================================================================
# Runtime Helpers (Linux ARM32 EABI svc #0)
# ==============================================================================
# Z = success, r1 = value or errno, r3 = Result*. Clear upper words.
a32_emit_fs_result:
    mov edi, 0x13A00001; call a32_emit32            # movne r0, #1
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0
    mov edi, 0xE5830000; call a32_emit32            # str r0, [r3]
    mov edi, 0xE5832004; call a32_emit32            # str r2, [r3, #4]
    mov edi, 0xE5831008; call a32_emit32            # str r1, [r3, #8]
    mov edi, 0xE583200C; call a32_emit32            # str r2, [r3, #12]
    mov edi, 0xE1A00003; call a32_emit32            # mov r0, r3
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}
    ret

a32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz 1f
    bts rbx, A32_HELPER_DIVMOD64
1:
    bt rbx, HELPER_SB_APPEND; jc 4f
    bt rbx, HELPER_SB_APPEND_BYTE; jc 4f
    bt rbx, HELPER_SB_APPEND_INT; jc 4f
    bt rbx, HELPER_VEC_FREE; jnc 1f
4:
    bts rbx, HELPER_TRAP
1:  bt rbx, HELPER_SB_APPEND_INT; jnc 2f
    bts rbx, A32_HELPER_DIVMOD64
2:  bt rbx, HELPER_SB_APPEND; jnc 3f
    bts rbx, HELPER_STR_LEN
3:  bt rbx, HELPER_I64_TO_STR; jnc 4f
    bts rbx, A32_HELPER_DIVMOD64
    jmp 1f
4:  bt rbx, HELPER_SB_TO_STR; jc 1f
    test ebx, HBIT_STR_CONCAT | HBIT_STR_SLICE; jnz 1f
    bt rbx, HELPER_STR_TRIM; jc 1f
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 2f
1:  bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_TRAP
    cmp qword ptr [rip + g_bss_size], 65552; jae 2f
    mov qword ptr [rip + g_bss_size], 65552
2:  bt rbx, HELPER_FS_WRITE_FILE; jnc 1f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_FS_RAW_IO
1:  bt rbx, HELPER_PRINT_I64; jc 5f
    bt rbx, HELPER_PRINT_U64; jnc 6f
5:  bts rbx, A32_HELPER_DIVMOD64
6:  bt rbx, A32_HELPER_MUL64; jc 7f
    bt rbx, A32_HELPER_DIVMOD64; jnc 8f
7:  bts rbx, HELPER_TRAP
8:  mov qword ptr [rip + g_used_helpers], rbx
    lea r12, [rip + g_helper_offs]

    # --- A32_HELPER_DIVMOD: Universal ARM32 32-bit divmod(r0=num, r1=den, r2=is_unsigned) -> r0=quot, r1=rem ---
    bt rbx, A32_HELPER_DIVMOD; jnc .La32h_mul64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_DIVMOD * 8], rax
    # push {r4, r5, r6, lr} (0xE92D4070)
    mov edi, 0xE92D4070; call a32_emit32
    mov edi, 0xE3A04000; call a32_emit32            # r4 = q_neg = 0
    mov edi, 0xE3A05000; call a32_emit32            # r5 = r_neg = 0
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0 (unsigned?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] unsigned -> skip sign
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xB2600000; call a32_emit32            # rsblt r0, r0, #0
    mov edi, 0xB2244001; call a32_emit32            # eorlt r4, r4, #1
    mov edi, 0xB3A05001; call a32_emit32            # movlt r5, #1
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, 0xB2611000; call a32_emit32            # rsblt r1, r1, #0
    mov edi, 0xB2244001; call a32_emit32            # eorlt r4, r4, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Binary restoring unsigned division with O(1) early-exit & branchless leading-zero skip (ARMv4/5/6/7 safe!)
    mov edi, 0xE1500001; call a32_emit32            # cmp r0, r1
    mov edi, 0x33A02000; call a32_emit32            # movlo r2, #0
    mov edi, 0x31A03000; call a32_emit32            # movlo r3, r0
    mov edi, 3; call a32_emit_b_ph; push rax        # [2] blo done
    mov edi, 0x03A02001; call a32_emit32            # moveq r2, #1
    mov edi, 0x03A03000; call a32_emit32            # moveq r3, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # [3] beq done
    mov edi, 0xE3A02000; call a32_emit32            # r2 = 0 (quot)
    mov edi, 0xE3A06020; call a32_emit32            # r6 = 32
    # Branchless leading-zero skip (4-bit granularity): cuts 32 iters -> 4..8 iters on small/medium ints!
    mov edi, 0xE1A03820; call a32_emit32            # mov r3, r0, lsr #16
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, 0x01A00800; call a32_emit32            # moveq r0, r0, lsl #16
    mov edi, 0x02466010; call a32_emit32            # subeq r6, r6, #16
    mov edi, 0xE1A03C20; call a32_emit32            # mov r3, r0, lsr #24
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, 0x01A00400; call a32_emit32            # moveq r0, r0, lsl #8
    mov edi, 0x02466008; call a32_emit32            # subeq r6, r6, #8
    mov edi, 0xE1A03E20; call a32_emit32            # mov r3, r0, lsr #28
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, 0x01A00200; call a32_emit32            # moveq r0, r0, lsl #4
    mov edi, 0x02466004; call a32_emit32            # subeq r6, r6, #4
    mov edi, 0xE3A03000; call a32_emit32            # r3 = 0 (rem)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1B00080; call a32_emit32            # lsls r0, r0, #1 (C = top bit of num)
    mov edi, 0xE0A33003; call a32_emit32            # adc r3, r3, r3 (rem = (rem<<1) | C)
    mov edi, 0xE1A02082; call a32_emit32            # lsl r2, r2, #1
    mov edi, 0xE1530001; call a32_emit32            # cmp r3, r1
    mov edi, 0x20433001; call a32_emit32            # subhs r3, r3, r1
    mov edi, 0x22822001; call a32_emit32            # addhs r2, r2, #1
    mov edi, 0xE2566001; call a32_emit32            # subs r6, r6, #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    mov edi, 0xE1A00002; call a32_emit32            # r0 = quot
    mov edi, 0xE1A01003; call a32_emit32            # r1 = rem
    mov edi, 0xE3540000; call a32_emit32            # cmp r4, #0
    mov edi, 0x12600000; call a32_emit32            # rsbne r0, r0, #0
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, 0x12611000; call a32_emit32            # rsbne r1, r1, #0
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # --- A32_HELPER_MUL64(r1:r0=a, r3:r2=b, r12=mode: 0=signed,1=unsigned,2=wrap,bit3=saturate) -> r1:r0 ---
.La32h_mul64:
    bt rbx, A32_HELPER_MUL64; jnc .La32h_divmod64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_MUL64 * 8], rax
    mov edi, 0xE92D41F0; call a32_emit32            # push {r4, r5, r6, r7, r8, lr}
    mov edi, 0xE1A0800C; call a32_emit32            # mov r8, r12 (mode)
    mov edi, 0xE3180003; call a32_emit32            # tst r8, #3 (signed?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] not signed
    mov edi, 0xE0217003; call a32_emit32            # eor r7, r1, r3 (bit31 = sign)
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE2700000; call a32_emit32            # rsbs r0, r0, #0
    mov edi, 0xE2E11000; call a32_emit32            # rsc r1, r1, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE2722000; call a32_emit32            # rsbs r2, r2, #0
    mov edi, 0xE2E33000; call a32_emit32            # rsc r3, r3, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Mark signed mode via bit 0=0, bit 1=0, bit 31=neg_sign, bit 2=1 (signed flag)
    mov edi, 0xE2077102; call a32_emit32            # and r7, r7, #0x80000000
    mov edi, 0xE1888007; call a32_emit32            # orr r8, r8, r7
    mov edi, 0xE3888004; call a32_emit32            # orr r8, r8, #4 (signed flag)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Unsigned 64x64 -> lo64 in r5:r4, overflow-nonzero flag in r7
    mov edi, 0xE0854290; call a32_emit32            # umull r4, r5, r0, r2
    mov edi, 0xE0876390; call a32_emit32            # umull r6, r7, r0, r3
    mov edi, 0xE0955006; call a32_emit32            # adds r5, r5, r6
    mov edi, 0xE2A77000; call a32_emit32            # adc r7, r7, #0
    mov edi, 0xE08C6291; call a32_emit32            # umull r6, r12, r1, r2
    mov edi, 0xE0955006; call a32_emit32            # adds r5, r5, r6
    mov edi, 0xE2ACC000; call a32_emit32            # adc r12, r12, #0
    mov edi, 0xE187700C; call a32_emit32            # orr r7, r7, r12
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, 0x11877003; call a32_emit32            # orrne r7, r7, r3
    # Wrapping (r8 == 2)?
    mov edi, 0xE3580002; call a32_emit32            # cmp r8, #2
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # [2] wrap done
    # Checked (unsigned r8==1 or signed r8&4): trap if r7 != 0
    mov edi, 0xE3570000; call a32_emit32            # cmp r7, #0
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [3] trap
    mov edi, 0xE3180004; call a32_emit32            # tst r8, #4 (signed?)
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # [4] unsigned done
    # Signed: check neg_sign (bit 31 of r8)
    mov edi, 0xE3580000; call a32_emit32            # cmp r8, #0
    mov edi, CC_MI; call a32_emit_b_ph; push rax    # [5] negative result
    # Positive signed result: r5 must be < 0x80000000 (non-negative)
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, CC_MI; call a32_emit_b_ph; push rax    # [6] trap
    mov edi, CC_AL; call a32_emit_b_ph; push rax    # [7] done
    # [5] Negative signed result: negate r5:r4; valid iff r5 < 0 || (r4|r5) == 0
    pop r15                                         # [7]
    pop r14                                         # [6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [5]
    mov edi, 0xE2744000; call a32_emit32            # rsbs r4, r4, #0
    mov edi, 0xE2E55000; call a32_emit32            # rsc r5, r5, #0
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, CC_MI; call a32_emit_b_ph; push rax    # [8] done
    mov edi, 0xE194C005; call a32_emit32            # orrs r12, r4, r5
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # [9] done (0)
    # Trap path
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [6]
    mov rax, qword ptr [rsp + 24]                   # [3] (under [9],[8],[4])
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3180008; call a32_emit32            # tst r8, #8
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, HELPER_TRAP; call a32_emit_bl_helper
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE1E04FC8; call a32_emit32            # mvn r4, r8, asr #31
    mov edi, 0xE2245102; call a32_emit32            # eor r5, r4, #0x80000000
    mov edi, 0xE3180001; call a32_emit32            # tst r8, #1 (unsigned?)
    mov edi, 0x13E05000; call a32_emit32            # mvnne r5, #0
    # Done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [8]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [7]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [4]
    pop rdi                                         # discard [3] (already patched)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    mov edi, 0xE1A00004; call a32_emit32            # mov r0, r4
    mov edi, 0xE1A01005; call a32_emit32            # mov r1, r5
    mov edi, 0xE8BD81F0; call a32_emit32            # pop {r4, r5, r6, r7, r8, pc}

    # --- A32_HELPER_DIVMOD64(r1:r0=a, r3:r2=b, r12=flags) -> r1:r0=q/r (also r3:r2=urem when quot) ---
    # flags: bit0=unsigned, bit1=want_rem, bit2=no_ovf
.La32h_divmod64:
    bt rbx, A32_HELPER_DIVMOD64; jnc .La32h_sh64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_DIVMOD64 * 8], rax
    mov edi, 0xE92D47F0; call a32_emit32            # push {r4, r5, r6, r7, r8, r9, r10, lr}
    mov edi, 0xE1A0800C; call a32_emit32            # mov r8, r12 (flags)
    mov edi, 0xE1924003; call a32_emit32            # orrs r4, r2, r3
    mov edi, CC_EQ; call a32_emit_b_ph; mov r14, rax # [trap1: div0]
    mov edi, 0xE3A09000; call a32_emit32            # r9 = q_neg = 0
    mov edi, 0xE3A0A000; call a32_emit32            # r10 = r_neg = 0
    mov edi, 0xE3180001; call a32_emit32            # tst r8, #1 (unsigned?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] unsigned
    # Signed: check i64.MIN / -1 when !(flags & 6)
    mov edi, 0xE3180006; call a32_emit32            # tst r8, #6
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1b] skip min check
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0x03510102; call a32_emit32            # cmpeq r1, #0x80000000
    mov edi, 0x03720001; call a32_emit32            # cmneq r2, #1
    mov edi, 0x03730001; call a32_emit32            # cmneq r3, #1
    mov edi, CC_EQ; call a32_emit_b_ph; mov r15, rax # [trap2: min/-1]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1b]
    # Negate a if negative
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE2700000; call a32_emit32            # rsbs r0, r0, #0
    mov edi, 0xE2E11000; call a32_emit32            # rsc r1, r1, #0
    mov edi, 0xE2299001; call a32_emit32            # eor r9, r9, #1
    mov edi, 0xE3A0A001; call a32_emit32            # mov r10, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Negate b if negative
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE2722000; call a32_emit32            # rsbs r2, r2, #0
    mov edi, 0xE2E33000; call a32_emit32            # rsc r3, r3, #0
    mov edi, 0xE2299001; call a32_emit32            # eor r9, r9, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Unsigned 64-step restoring division: r5:r4 = rem, r1:r0 = dividend->quot
    mov edi, 0xE3A04000; call a32_emit32            # mov r4, #0
    mov edi, 0xE3A05000; call a32_emit32            # mov r5, #0
    mov edi, 0xE3A07040; call a32_emit32            # mov r7, #64
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE0900000; call a32_emit32            # adds r0, r0, r0
    mov edi, 0xE0B11001; call a32_emit32            # adcs r1, r1, r1
    mov edi, 0xE0B44004; call a32_emit32            # adcs r4, r4, r4
    mov edi, 0xE0B55005; call a32_emit32            # adcs r5, r5, r5
    mov edi, 0xE3A06000; call a32_emit32            # mov r6, #0
    mov edi, 0xE2A66000; call a32_emit32            # adc r6, r6, #0
    mov edi, 0xE054C002; call a32_emit32            # subs r12, r4, r2
    mov edi, 0xE0D5C003; call a32_emit32            # sbcs r12, r5, r3
    mov edi, 0xE2D6C000; call a32_emit32            # sbcs r12, r6, #0
    mov edi, CC_CC; call a32_emit_b_ph; push rax    # skip if rem < b
    mov edi, 0xE0544002; call a32_emit32            # subs r4, r4, r2
    mov edi, 0xE0C55003; call a32_emit32            # sbc r5, r5, r3
    mov edi, 0xE3800001; call a32_emit32            # orr r0, r0, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2577001; call a32_emit32            # subs r7, r7, #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    # Select quot vs rem
    mov edi, 0xE3180002; call a32_emit32            # tst r8, #2 (want_rem?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [2] want_rem
    # Return quot in r1:r0 and unsigned rem in r3:r2
    mov edi, 0xE1A02004; call a32_emit32            # mov r2, r4
    mov edi, 0xE1A03005; call a32_emit32            # mov r3, r5
    mov edi, 0xE3590000; call a32_emit32            # cmp r9, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # [3] done
    mov edi, 0xE2700000; call a32_emit32            # rsbs r0, r0, #0
    mov edi, 0xE2E11000; call a32_emit32            # rsc r1, r1, #0
    mov edi, CC_AL; call a32_emit_b_ph; push rax    # [4] done
    # [2] want_rem
    pop r13                                         # [4]
    pop rax; push rax                               # keep [3]
    mov rdi, qword ptr [rsp + 8]                    # [2]
    mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE1A00004; call a32_emit32            # mov r0, r4
    mov edi, 0xE1A01005; call a32_emit32            # mov r1, r5
    mov edi, 0xE35A0000; call a32_emit32            # cmp r10, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # [5] done
    mov edi, 0xE2700000; call a32_emit32            # rsbs r0, r0, #0
    mov edi, 0xE2E11000; call a32_emit32            # rsc r1, r1, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [5]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [3]
    pop rdi                                         # discard [2]
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [4]
    mov edi, 0xE8BD87F0; call a32_emit32            # pop {r4..r10, pc}
    # Trap target for div0 and i64.MIN / -1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, HELPER_TRAP; call a32_emit_bl_helper

    # --- A32_HELPER_SH64(r1:r0=val, r2=cnt 0..63, r12=mode: 0=shl,1=sar,2=shr) -> r1:r0 ---
.La32h_sh64:
    bt rbx, A32_HELPER_SH64; jnc .La32h_pnl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_SH64 * 8], rax
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x012FFF1E; call a32_emit32            # bxeq lr
    mov edi, 0xE35C0000; call a32_emit32            # cmp r12, #0 (shl?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] not shl
    mov edi, 0xE2723020; call a32_emit32            # rsbs r3, r2, #32
    mov edi, CC_LE; call a32_emit_b_ph; push rax    # cnt >= 32
    mov edi, 0xE1A01211; call a32_emit32            # lsl r1, r1, r2
    mov edi, 0xE1811330; call a32_emit32            # orr r1, r1, r0, lsr r3
    mov edi, 0xE1A00210; call a32_emit32            # lsl r0, r0, r2
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2423020; call a32_emit32            # sub r3, r2, #32
    mov edi, 0xE1A01310; call a32_emit32            # lsl r1, r0, r3
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    mov edi, 0xE35C0002; call a32_emit32            # cmp r12, #2 (unsigned shr?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [2] signed sar
    mov edi, 0xE2723020; call a32_emit32            # rsbs r3, r2, #32
    mov edi, CC_LE; call a32_emit_b_ph; push rax
    mov edi, 0xE1A00230; call a32_emit32            # lsr r0, r0, r2
    mov edi, 0xE1800311; call a32_emit32            # orr r0, r0, r1, lsl r3
    mov edi, 0xE1A01231; call a32_emit32            # lsr r1, r1, r2
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2423020; call a32_emit32            # sub r3, r2, #32
    mov edi, 0xE1A00331; call a32_emit32            # lsr r0, r1, r3
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    # signed sar
    mov edi, 0xE2723020; call a32_emit32            # rsbs r3, r2, #32
    mov edi, CC_LE; call a32_emit_b_ph; push rax
    mov edi, 0xE1A00230; call a32_emit32            # lsr r0, r0, r2
    mov edi, 0xE1800311; call a32_emit32            # orr r0, r0, r1, lsl r3
    mov edi, 0xE1A01251; call a32_emit32            # asr r1, r1, r2
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2423020; call a32_emit32            # sub r3, r2, #32
    mov edi, 0xE1A00351; call a32_emit32            # asr r0, r1, r3
    mov edi, 0xE1A01FC1; call a32_emit32            # asr r1, r1, #31
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr

    # --- HELPER_PRINT_NL ---
.La32h_pnl:
    bt rbx, HELPER_PRINT_NL; jnc .La32h_pstr
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE3A0000A; call a32_emit32            # mov r0, #10
    xor edi, edi; call a32_push
    mov edi, 0xE3A00001; call a32_emit32            # r0 = 1 (stdout)
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp
    mov edi, 0xE3A02001; call a32_emit32            # r2 = 1
    mov edi, 0xE3A07004; call a32_emit32            # r7 = 4 (SYS_write)
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE28DD004; call a32_emit32
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

    # --- HELPER_PRINT_STR (r0 = cstr) ---
.La32h_pstr:
    bt rbx, HELPER_PRINT_STR; jnc .La32h_pint
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE1A01000; call a32_emit32            # r1 = ptr
    mov edi, 0xE3A02000; call a32_emit32            # r2 = len = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE7D13002; call a32_emit32            # ldrb r3, [r1, r2]
    mov edi, 0xE3530000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE2822001; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3520000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE8BD8080; call a32_emit32

    # --- HELPER_PRINT_I64 & HELPER_PRINT_U64 (r1:r0 = 64-bit integer) ---
.La32h_pint:
    bt rbx, HELPER_PRINT_I64; jc 1f
    bt rbx, HELPER_PRINT_U64; jnc .La32h_pbool
1:  bt rbx, HELPER_PRINT_I64; jnc 2f
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0 (signed)
    bt rbx, HELPER_PRINT_U64; jnc 3f
    mov edi, CC_AL; call a32_emit_b_ph; push rax
2:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0xE3A02001; call a32_emit32            # mov r2, #1 (unsigned)
    bt rbx, HELPER_PRINT_I64; jnc 3f
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
3:  mov edi, 0xE92D40F0; call a32_emit32            # push {r4, r5, r6, r7, lr}
    mov edi, 0xE24DD020; call a32_emit32            # sub sp, sp, #32
    mov edi, 0xE28D4020; call a32_emit32            # r4 = sp + 32 (cursor)
    mov edi, 0xE3A05000; call a32_emit32            # r5 = neg = 0
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0 (signed?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE2700000; call a32_emit32            # rsbs r0, r0, #0
    mov edi, 0xE2E11000; call a32_emit32            # rsc r1, r1, #0
    mov edi, 0xE3A05001; call a32_emit32            # mov r5, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE3A0200A; call a32_emit32            # r2 = 10
    mov edi, 0xE3A03000; call a32_emit32            # r3 = 0
    mov edi, 0xE3A0C001; call a32_emit32            # r12 = 1 (unsigned quot, rem in r3:r2)
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    mov edi, 0xE2822030; call a32_emit32            # add r2, r2, #'0'
    mov edi, 0xE5642001; call a32_emit32            # strb r2, [r4, #-1]!
    mov edi, 0xE190C001; call a32_emit32            # orrs r12, r0, r1
    mov edi, CC_NE; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3550000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE3A0102D; call a32_emit32            # '-'
    mov edi, 0xE5641001; call a32_emit32            # strb r1, [r4, #-1]!
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE28D2020; call a32_emit32            # r2 = sp + 32
    mov edi, 0xE0422004; call a32_emit32            # r2 = len = (sp+32) - r4
    mov edi, 0xE1A01004; call a32_emit32            # r1 = r4
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE28DD020; call a32_emit32
    mov edi, 0xE8BD80F0; call a32_emit32

    # --- HELPER_PRINT_BOOL (r0 = b) ---
.La32h_pbool:
    bt rbx, HELPER_PRINT_BOOL; jnc .La32h_trap
    lea rdi, [rip + .La32_s_true];  mov esi, 4; call a32_add_rodata; mov r13d, eax
    lea rdi, [rip + .La32_s_false]; mov esi, 5; call a32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0xE92D4080; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call a32_mov_abs
    mov edi, 0xE3A02004; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r14d; call a32_mov_abs
    mov edi, 0xE3A02005; call a32_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE8BD8080; call a32_emit32

    # --- HELPER_TRAP ---
.La32h_trap:
    bt rbx, HELPER_TRAP; jnc .La32h_streq
    lea rdi, [rip + .La32_s_trap]; mov esi, 14; call a32_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 0xE3A00002; call a32_emit32            # stderr
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call a32_mov_abs
    mov edi, 0xE3A0200E; call a32_emit32            # len = 14
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3A00065; call a32_emit32            # exit 101
    mov edi, 0xE3A070F8; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32

    # --- HELPER_STR_EQ (r0 = s1, r1 = s2) -> r0 (0/1) ---
.La32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .La32h_ends
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D02001; call a32_emit32            # ldrb r2, [r0], #1
    mov edi, 0xE4D13001; call a32_emit32            # ldrb r3, [r1], #1
    mov edi, 0xE1520003; call a32_emit32            # cmp r2, r3
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE3520000; call a32_emit32
    mov edi, CC_NE; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0xE12FFF1E; call a32_emit32

    # A suffix must fit before we can align it. Check both strings while
    # counting its bytes, then advance the receiver until the ends match.
.La32h_ends:
    bt rbx, HELPER_STR_ENDS; jc .La32h_align
    bt rbx, HELPER_STR_STARTS; jc .La32h_starts
    jmp .La32h_slen
.La32h_align:
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE7D13002; call a32_emit32            # ldrb r3, [r1, r2]
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE7D03002; call a32_emit32            # ldrb r3, [r0, r2]
    mov edi, 0xE3530000; call a32_emit32
    mov edi, 0x03A00000; call a32_emit32            # moveq r0, #0
    mov edi, 0x012FFF1E; call a32_emit32            # bxeq lr
    mov edi, 0xE2822001; call a32_emit32            # add r2, r2, #1
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE7D03002; call a32_emit32            # ldrb r3, [r0, r2]
    mov edi, 0xE3530000; call a32_emit32
    mov edi, 0x12800001; call a32_emit32            # addne r0, r0, #1
    mov edi, CC_NE; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b

    # Both paths compare bytes up to the pattern's terminator.
.La32h_starts:
    mov r13, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_STARTS * 8], r13
    mov edi, 0xE4D13001; call a32_emit32            # ldrb r3, [r1], #1
    mov edi, 0xE3530000; call a32_emit32
    mov edi, 0x03A00001; call a32_emit32            # moveq r0, #1
    mov edi, 0x012FFF1E; call a32_emit32            # bxeq lr
    mov edi, 0xE4D02001; call a32_emit32            # ldrb r2, [r0], #1
    mov edi, 0xE1520003; call a32_emit32            # cmp r2, r3
    mov edi, CC_EQ; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr

    # --- HELPER_STR_LEN (r0 = s) -> r0 ---
.La32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .La32h_builder
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0xE1A01000; call a32_emit32            # r1 = s
    mov edi, 0xE3A00000; call a32_emit32            # r0 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE7D12000; call a32_emit32            # ldrb r2, [r1, r0]
    mov edi, 0xE3520000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE2800001; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0 (i64 hi)
    mov edi, 0xE12FFF1E; call a32_emit32

    # Builders own separate mappings. They can live across an arena rewind.
.La32h_builder:
    bt rbx, HELPER_VEC_FREE; jnc .La32h_sb_append
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_FREE * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE5901010; call a32_emit32            # ldr r1, [r0, #16]
    mov edi, 0xE5900000; call a32_emit32            # ldr r0, [r0]
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0x08BD8080; call a32_emit32            # popeq {r7, pc}
    mov edi, 0xE3A0705B; call a32_emit32            # mov r7, #91
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

.La32h_sb_append:
    bt rbx, HELPER_SB_APPEND; jnc .La32h_sb_byte
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    mov edi, 0xE92D4007; call a32_emit32            # push {r0, r1, r2, lr}
    mov edi, 0xE1A00001; call a32_emit32            # mov r0, r1
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1A02000; call a32_emit32            # mov r2, r0
    mov edi, 0xE8BD0003; call a32_emit32            # pop {r0, r1}
    mov edi, HELPER_VEC_PUSH; call a32_emit_bl_helper
    mov edi, 0xE8BD8004; call a32_emit32            # pop {r2, pc}

.La32h_sb_byte:
    bt rbx, HELPER_SB_APPEND_BYTE; jnc .La32h_sb_int
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND_BYTE * 8], rax
    mov edi, 0xE92D4002; call a32_emit32            # push {r1, lr}
    mov edi, 0xE1A0100D; call a32_emit32            # mov r1, sp
    mov edi, 0xE3A02001; call a32_emit32            # mov r2, #1
    mov edi, HELPER_VEC_PUSH; call a32_emit_bl_helper
    mov edi, 0xE8BD8002; call a32_emit32            # pop {r1, pc}

    # appendInt(r0=sb, r3:r2=val) and toString(r1:r0=val, r2=unsigned) share 64-bit decimal conversion.
    # r6 holds the builder address or zero for an immutable arena result.
.La32h_sb_int:
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_i2s
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND_INT * 8], rax
    mov edi, 0xE92D4070; call a32_emit32            # push {r4, r5, r6, lr}
    mov edi, 0xE1A06000; call a32_emit32            # mov r6, r0
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2 (val lo)
    mov edi, 0xE1A01003; call a32_emit32            # mov r1, r3 (val hi)
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0 (signed)
    bt rbx, HELPER_I64_TO_STR; jnc .La32h_decimal
    mov edi, CC_AL; call a32_emit_b_ph; push rax
.La32h_i2s:
    bt rbx, HELPER_I64_TO_STR; jnc .La32h_sb_write
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    mov edi, 0xE92D4070; call a32_emit32            # push {r4, r5, r6, lr}
    mov edi, 0xE3A06000; call a32_emit32            # mov r6, #0
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_decimal
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32h_decimal:
    mov edi, 0xE24DD020; call a32_emit32            # sub sp, sp, #32
    mov edi, 0xE28D4020; call a32_emit32            # add r4, sp, #32
    mov edi, 0xE3A05000; call a32_emit32            # mov r5, #0 (neg)
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0 (signed?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE2700000; call a32_emit32            # rsbs r0, r0, #0
    mov edi, 0xE2E11000; call a32_emit32            # rsc r1, r1, #0
    mov edi, 0xE3A05001; call a32_emit32            # mov r5, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE3A0200A; call a32_emit32            # mov r2, #10
    mov edi, 0xE3A03000; call a32_emit32            # mov r3, #0
    mov edi, 0xE3A0C001; call a32_emit32            # mov r12, #1 (unsigned quot, rem in r3:r2)
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    mov edi, 0xE2822030; call a32_emit32            # add r2, r2, #48
    mov edi, 0xE5642001; call a32_emit32            # strb r2, [r4, #-1]!
    mov edi, 0xE190C001; call a32_emit32            # orrs r12, r0, r1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, 0x13A0102D; call a32_emit32            # movne r1, #45
    mov edi, 0x15641001; call a32_emit32            # strbne r1, [r4, #-1]!
    mov edi, 0xE28D2020; call a32_emit32            # add r2, sp, #32
    mov edi, 0xE0422004; call a32_emit32            # sub r2, r2, r4
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_decimal_str
    bt rbx, HELPER_I64_TO_STR; jnc 1f
    mov edi, 0xE3560000; call a32_emit32            # cmp r6, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
1:
    mov edi, 0xE1A00006; call a32_emit32            # mov r0, r6
    mov edi, 0xE1A01004; call a32_emit32            # mov r1, r4
    mov edi, HELPER_VEC_PUSH; call a32_emit_bl_helper
    bt rbx, HELPER_I64_TO_STR; jnc .La32h_decimal_done
    mov edi, CC_AL; call a32_emit_b_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32h_decimal_str:
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
    mov edi, HELPER_STR_ALLOC; call a32_emit_bl_helper
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    mov edi, 0xE28D2020; call a32_emit32            # add r2, sp, #32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D43001; call a32_emit32            # ldrb r3, [r4], #1
    mov edi, 0xE4C13001; call a32_emit32            # strb r3, [r1], #1
    mov edi, 0xE1540002; call a32_emit32            # cmp r4, r2
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_decimal_done
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32h_decimal_done:
    mov edi, 0xE28DD020; call a32_emit32            # add sp, sp, #32
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # VEC_PUSH appends r2 bytes from r1 to the builder in r0. Capacity
    # doubles until that would exceed INT_MAX, then grows by the exact need.
.La32h_sb_write:
    bt qword ptr [rip + g_used_helpers], HELPER_VEC_PUSH; jnc .La32h_alloc
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_PUSH * 8], rax
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x012FFF1E; call a32_emit32            # bxeq lr
    mov edi, 0xE92D47F0; call a32_emit32            # push {r4, r5, r6, r7, r8, r9, r10, lr}
    mov edi, 0xE1A08000; call a32_emit32            # mov r8, r0
    mov edi, 0xE1A09001; call a32_emit32            # mov r9, r1
    mov edi, 0xE1A0A002; call a32_emit32            # mov r10, r2
    mov edi, 0xE5986008; call a32_emit32            # ldr r6, [r8, #8]
    mov edi, 0xE096C00A; call a32_emit32            # adds r12, r6, r10
    mov edi, CC_CS; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, CC_MI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE5980000; call a32_emit32            # ldr r0, [r8]
    mov edi, 0xE5981010; call a32_emit32            # ldr r1, [r8, #16]
    mov edi, 0xE151000C; call a32_emit32            # cmp r1, r12
    mov edi, CC_CS; call a32_emit_b_ph; push rax
    mov edi, 0xE1A02081; call a32_emit32            # mov r2, r1, lsl #1
    mov edi, 0xE3520A01; call a32_emit32            # cmp r2, #4096
    mov edi, 0x33A02A01; call a32_emit32            # movlo r2, #4096
    mov edi, 0xE152000C; call a32_emit32            # cmp r2, r12
    mov edi, 0x31A0200C; call a32_emit32            # movlo r2, r12
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x41A0200C; call a32_emit32            # movmi r2, r12
    mov edi, 0xE1A06002; call a32_emit32            # mov r6, r2
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE1A01006; call a32_emit32            # mov r1, r6
    mov edi, 0xE3A02003; call a32_emit32            # mov r2, #3
    mov edi, 0xE3A03022; call a32_emit32            # mov r3, #34
    mov edi, 0xE3E04000; call a32_emit32            # mvn r4, #0
    mov edi, 0xE3A05000; call a32_emit32            # mov r5, #0
    mov edi, 0xE3A070C0; call a32_emit32            # mov r7, #192
    mov edi, CC_AL; call a32_emit_b_ph; push rax
    pop r14
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A03001; call a32_emit32            # MREMAP_MAYMOVE
    mov edi, 0xE3A070A3; call a32_emit32            # SYS_mremap = 163
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3700A01; call a32_emit32            # cmn r0, #4096
    mov edi, CC_CS; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_EQ; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE5880000; call a32_emit32            # str r0, [r8]
    mov edi, 0xE5886010; call a32_emit32            # str r6, [r8, #16]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE5981008; call a32_emit32            # ldr r1, [r8, #8]
    mov edi, 0xE0800001; call a32_emit32            # add r0, r0, r1
    mov edi, 0xE081100A; call a32_emit32            # add r1, r1, r10
    mov edi, 0xE5881008; call a32_emit32            # str r1, [r8, #8]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D92001; call a32_emit32            # ldrb r2, [r9], #1
    mov edi, 0xE4C02001; call a32_emit32            # strb r2, [r0], #1
    mov edi, 0xE25AA001; call a32_emit32            # subs r10, r10, #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE8BD87F0; call a32_emit32            # pop {r4, r5, r6, r7, r8, r9, r10, pc}

    # Allocate a NUL-terminated string of r0 bytes. The first 64 KiB are in
    # BSS, preceded by {head, cursor, available, reserved}. Additional slabs
    # form a linked list with {previous, mapped bytes} before each payload.
    # Keep escaping strings valid for the process lifetime.
.La32h_alloc:
    bt rbx, HELPER_STR_ALLOC; jnc .La32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, 0xE92D41F0; call a32_emit32            # push {r4, r5, r6, r7, r8, lr}
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_MI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE2908009; call a32_emit32            # adds r8, r0, #9
    mov edi, CC_MI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE2488008; call a32_emit32            # sub r8, r8, #8
    mov edi, 6; mov esi, PATCH_BSS; xor edx, edx; call a32_mov_abs
    mov edi, 0xE5962004; call a32_emit32            # ldr r2, [r6, #4]
    mov edi, 0xE5963008; call a32_emit32            # ldr r3, [r6, #8]
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x02862010; call a32_emit32            # addeq r2, r6, #16
    mov edi, 0x03A03801; call a32_emit32            # moveq r3, #65536
    mov edi, 0xE1530008; call a32_emit32            # cmp r3, r8
    mov edi, CC_CS; call a32_emit_b_ph; push rax
    # mmap2(NULL, max(65536, bytes + 8), PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0)
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, 0xE2881008; call a32_emit32            # add r1, r8, #8
    mov edi, 0xE3510801; call a32_emit32            # cmp r1, #65536
    mov edi, 0x33A01801; call a32_emit32            # movlo r1, #65536
    mov edi, 0xE3A02003; call a32_emit32            # mov r2, #3
    mov edi, 0xE3A03022; call a32_emit32            # mov r3, #34
    mov edi, 0xE3E04000; call a32_emit32            # mvn r4, #0
    mov edi, 0xE3A05000; call a32_emit32            # mov r5, #0
    mov edi, 0xE3A070C0; call a32_emit32            # mov r7, #192
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3700A01; call a32_emit32            # cmn r0, #4096
    mov edi, CC_CS; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_EQ; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE5962000; call a32_emit32            # ldr r2, [r6]
    mov edi, 0xE5802000; call a32_emit32            # str r2, [r0]
    mov edi, 0xE5801004; call a32_emit32            # str r1, [r0, #4]
    mov edi, 0xE5860000; call a32_emit32            # str r0, [r6]
    mov edi, 0xE2802008; call a32_emit32            # add r2, r0, #8
    mov edi, 0xE2413008; call a32_emit32            # sub r3, r1, #8
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
    mov edi, 0xE0822008; call a32_emit32            # add r2, r2, r8
    mov edi, 0xE0433008; call a32_emit32            # sub r3, r3, r8
    mov edi, 0xE5862004; call a32_emit32            # str r2, [r6, #4]
    mov edi, 0xE5863008; call a32_emit32            # str r3, [r6, #8]
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    mov edi, 0xE5421001; call a32_emit32            # strb r1, [r2, #-1]
    mov edi, 0xE8BD81F0; call a32_emit32            # pop {r4, r5, r6, r7, r8, pc}

    # Rewind to the mark at sp. Unmap only slabs created after that mark.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .La32h_concat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    mov edi, 0xE92D4083; call a32_emit32            # push {r0, r1, r7, lr}
    mov edi, 0xE59D301C; call a32_emit32            # ldr r3, [sp, #28]
    mov edi, 0xE5930000; call a32_emit32            # ldr r0, [r3]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE59D1010; call a32_emit32            # ldr r1, [sp, #16]
    mov edi, 0xE1500001; call a32_emit32            # cmp r0, r1
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE5902000; call a32_emit32            # ldr r2, [r0]
    mov edi, 0xE5901004; call a32_emit32            # ldr r1, [r0, #4]
    mov edi, 0xE3A0705B; call a32_emit32            # mov r7, #91
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
    mov edi, CC_AL; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE28DC010; call a32_emit32            # add r12, sp, #16
    mov edi, 0xE89C0007; call a32_emit32            # ldm r12, {r0, r1, r2}
    mov edi, 0xE8830007; call a32_emit32            # stm r3, {r0, r1, r2}
    mov edi, 0xE8BD8083; call a32_emit32            # pop {r0, r1, r7, pc}

.La32h_concat:
    bt rbx, HELPER_STR_CONCAT; jnc .La32h_slice
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    mov edi, 0xE92D4070; call a32_emit32            # push {r4, r5, r6, lr}
    mov edi, 0xE1A04000; call a32_emit32            # mov r4, r0
    mov edi, 0xE1A05001; call a32_emit32            # mov r5, r1
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1A06000; call a32_emit32            # mov r6, r0
    mov edi, 0xE1A00005; call a32_emit32            # mov r0, r5
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE0900006; call a32_emit32            # adds r0, r0, r6
    mov edi, CC_CS; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, HELPER_STR_ALLOC; call a32_emit_bl_helper
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D42001; call a32_emit32            # ldrb r2, [r4], #1
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x14C12001; call a32_emit32            # strbne r2, [r1], #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D52001; call a32_emit32            # ldrb r2, [r5], #1
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x14C12001; call a32_emit32            # strbne r2, [r1], #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # slice(s, start, end) checks unsigned start <= end <= s.len().
.La32h_slice:
    bt rbx, HELPER_STR_SLICE; jnc .La32h_trim
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    mov edi, 0xE92D4070; call a32_emit32            # push {r4, r5, r6, lr}
    mov edi, 0xE1510002; call a32_emit32            # cmp r1, r2
    mov edi, CC_HI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE0804001; call a32_emit32            # add r4, r0, r1
    mov edi, 0xE0425001; call a32_emit32            # sub r5, r2, r1
    mov edi, 0xE1A06002; call a32_emit32            # mov r6, r2
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1560000; call a32_emit32            # cmp r6, r0
    mov edi, CC_HI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, CC_AL; call a32_emit_b_ph; mov r14, rax
.La32h_trim:
    bt rbx, HELPER_STR_TRIM; jnc .La32h_copy_str
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    mov edi, 0xE92D4070; call a32_emit32            # push {r4, r5, r6, lr}
    mov edi, 0xE1A04000; call a32_emit32            # mov r4, r0
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1A05000; call a32_emit32            # mov r5, r0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE5D41000; call a32_emit32            # ldrb r1, [r4]
    mov edi, 0xE3510020; call a32_emit32            # cmp r1, #32
    mov edi, 0x13510009; call a32_emit32            # cmpne r1, #9
    mov edi, 0x1351000A; call a32_emit32            # cmpne r1, #10
    mov edi, 0x1351000D; call a32_emit32            # cmpne r1, #13
    mov edi, 0x02844001; call a32_emit32            # addeq r4, r4, #1
    mov edi, 0x02455001; call a32_emit32            # subeq r5, r5, #1
    mov edi, CC_EQ; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE2451001; call a32_emit32            # sub r1, r5, #1
    mov edi, 0xE7D41001; call a32_emit32            # ldrb r1, [r4, r1]
    mov edi, 0xE3510020; call a32_emit32            # cmp r1, #32
    mov edi, 0x13510009; call a32_emit32            # cmpne r1, #9
    mov edi, 0x1351000A; call a32_emit32            # cmpne r1, #10
    mov edi, 0x1351000D; call a32_emit32            # cmpne r1, #13
    mov edi, 0x02455001; call a32_emit32            # subeq r5, r5, #1
    mov edi, CC_EQ; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b

    # Slice, trim and builder snapshots copy r5 bytes from r4.
.La32h_copy_str:
    bt rbx, HELPER_STR_SLICE; jc 1f
    bt rbx, HELPER_STR_TRIM; jc 1f
    bt rbx, HELPER_SB_TO_STR; jnc .La32h_os_ac
1:  bt rbx, HELPER_SB_TO_STR; jnc 3f
    mov edi, CC_AL; call a32_emit_b_ph; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    mov edi, 0xE92D4070; call a32_emit32            # push {r4, r5, r6, lr}
    mov edi, 0xE5904000; call a32_emit32            # ldr r4, [r0]
    mov edi, 0xE5905008; call a32_emit32            # ldr r5, [r0, #8]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
3:  bt rbx, HELPER_STR_SLICE; jnc 2f
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
2:
    mov edi, 0xE1A00005; call a32_emit32            # mov r0, r5
    mov edi, HELPER_STR_ALLOC; call a32_emit_bl_helper
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, 0x08BD8070; call a32_emit32            # popeq {r4, r5, r6, pc}
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D42001; call a32_emit32            # ldrb r2, [r4], #1
    mov edi, 0xE4C12001; call a32_emit32            # strb r2, [r1], #1
    mov edi, 0xE2555001; call a32_emit32            # subs r5, r5, #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # --- HELPER_OS_ARGC() -> r1:r0 ---
.La32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .La32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    mov edi, 0xE5900000; call a32_emit32
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_OS_ARG(r1:r0 = idx) -> r0 (cstr or "") ---
.La32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .La32h_os_now_ms
    lea rdi, [rip + .La32_s_empty]; xor esi, esi; call a32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax
    mov edi, 1; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    mov edi, 0xE5912000; call a32_emit32            # r2 = argc
    mov edi, 0xE1500002; call a32_emit32
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE5912004; call a32_emit32            # r2 = argv
    mov edi, 0xE7920100; call a32_emit32            # ldr r0, [r2, r0, lsl #2]
    mov edi, 0xE12FFF1E; call a32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call a32_mov_abs
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_OS_NOW_MS() -> r1:r0 (64-bit Unix ms, Y2038-safe) ---
.La32h_os_now_ms:
    bt rbx, HELPER_OS_NOW_MS; jnc .La32h_fs_write
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    mov edi, 0xE92D40F0; call a32_emit32            # push {r4, r5, r6, r7, lr}
    mov edi, 0xE24DD010; call a32_emit32            # sub sp, sp, #16
    mov edi, 0xE3A00000; call a32_emit32            # CLOCK_REALTIME = 0
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp (&timespec64)
    mov edi, 7; mov esi, 403; call a32_mov_imm32    # SYS_clock_gettime64 = 403
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] fallback to 32-bit clock_gettime
    mov edi, 0xE59D4000; call a32_emit32            # ldr r4, [sp, #0] (sec_lo)
    mov edi, 0xE59D5004; call a32_emit32            # ldr r5, [sp, #4] (sec_hi)
    mov edi, 0xE59D0008; call a32_emit32            # ldr r0, [sp, #8] (nsec)
    mov edi, CC_AL; call a32_emit_b_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    mov edi, 0xE3A00000; call a32_emit32            # CLOCK_REALTIME = 0
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp (&timespec32)
    mov edi, 7; mov esi, 263; call a32_mov_imm32    # SYS_clock_gettime = 263
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE59D4000; call a32_emit32            # ldr r4, [sp, #0] (sec32)
    mov edi, 0xE1A05FC4; call a32_emit32            # asr r5, r4, #31 (sec_hi)
    mov edi, 0xE59D0004; call a32_emit32            # ldr r0, [sp, #4] (nsec)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # r2 = nsec / 1_000_000 via umull with ceil(2^50 / 1_000_000) = 0x431BDE83
    mov edi, 1; mov esi, 0x431BDE83; call a32_mov_imm32
    mov edi, 0xE0832190; call a32_emit32            # umull r2, r3, r0, r1
    mov edi, 0xE1A02923; call a32_emit32            # lsr r2, r3, #18
    # r1:r0 = (r5:r4) * 1000 + r2
    mov edi, 0xE3A06FFA; call a32_emit32            # mov r6, #1000
    mov edi, 0xE0830694; call a32_emit32            # umull r0, r3, r4, r6
    mov edi, 0xE0213695; call a32_emit32            # mla r1, r5, r6, r3
    mov edi, 0xE0900002; call a32_emit32            # adds r0, r0, r2
    mov edi, 0xE2A11000; call a32_emit32            # adc r1, r1, #0
    mov edi, 0xE28DD010; call a32_emit32            # add sp, sp, #16
    mov edi, 0xE8BD80F0; call a32_emit32            # pop {r4, r5, r6, r7, pc}

    # writeFile(r0=path, r1=data, r2=Result*) uses the same write loop as
    # writeBytes. Keep the output pointer across strlen and the file I/O.
.La32h_fs_write:
    bt rbx, HELPER_FS_WRITE_FILE; jnc .La32h_fs_raw
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE92D000F; call a32_emit32            # push {r0, r1, r2, r3}
    mov edi, 0xE1A00001; call a32_emit32            # mov r0, r1
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1A02000; call a32_emit32            # mov r2, r0
    mov edi, 0xE8BD0003; call a32_emit32            # pop {r0, r1}
    mov edi, 3; mov esi, 0644; call a32_mov_imm32
    mov edi, HELPER_FS_RAW_IO; call a32_emit_bl_helper
    mov edi, 0xE8BD1008; call a32_emit32            # pop {r3, r12}
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xA1A01000; call a32_emit32            # movge r1, r0
    mov edi, 0xA3A00000; call a32_emit32            # movge r0, #0
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    call a32_emit_fs_result

    # rawIO(r0=path, r1=ptr, r2=len, r3=0 for read or file mode for write)
    # returns bytes transferred or -1 with positive errno in r1.
.La32h_fs_raw:
    bt rbx, HELPER_FS_RAW_IO; jnc .La32h_fsex
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    mov edi, 0xE92D47F0; call a32_emit32            # push {r4, r5, r6, r7, r8, r9, r10, lr}
    mov edi, 0xE1A04000; call a32_emit32            # mov r4, r0
    mov edi, 0xE1A05001; call a32_emit32            # mov r5, r1
    mov edi, 0xE1A06002; call a32_emit32            # mov r6, r2
    mov edi, 0xE1A08003; call a32_emit32            # mov r8, r3
    mov edi, 0xE3580000; call a32_emit32            # cmp r8, #0
    mov edi, 0x03A09003; call a32_emit32            # moveq r9, #3
    mov edi, 0x13A09004; call a32_emit32            # movne r9, #4
    mov edi, 0x03A0A000; call a32_emit32            # moveq r10, #0
    mov edi, 0x1300A241; call a32_emit32            # movwne r10, #0x241
    # Retry open and read/write on EINTR.
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1A00004; call a32_emit32            # mov r0, r4
    mov edi, 0xE1A0100A; call a32_emit32            # mov r1, r10
    mov edi, 0xE1A02008; call a32_emit32            # mov r2, r8
    mov edi, 0xE3A07005; call a32_emit32            # mov r7, #5
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3700004; call a32_emit32            # cmn r0, #4
    mov edi, CC_EQ; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_LT; call a32_emit_b_ph; mov r14, rax    # open failed
    mov edi, 0xE1A04000; call a32_emit32            # r4 = fd
    mov edi, 0xE3A08000; call a32_emit32            # r8 = total
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1580006; call a32_emit32            # cmp r8, r6
    mov edi, CC_CS; call a32_emit_b_ph; mov r15, rax    # done
    mov edi, 0xE1A00004; call a32_emit32            # mov r0, r4
    mov edi, 0xE0851008; call a32_emit32            # add r1, r5, r8
    mov edi, 0xE0462008; call a32_emit32            # sub r2, r6, r8
    mov edi, 0xE1A07009; call a32_emit32            # mov r7, r9
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3700004; call a32_emit32            # cmn r0, #4
    mov edi, CC_EQ; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xC0888000; call a32_emit32            # addgt r8, r8, r0
    mov edi, CC_GT; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    # A zero-byte read signals EOF. A zero-byte write with data left is EIO.
    mov edi, 0xB1A08000; call a32_emit32            # movlt r8, r0
    mov edi, 0x03590004; call a32_emit32            # cmpeq r9, #4
    mov edi, 0x03E08004; call a32_emit32            # mvneq r8, #4
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Always close an opened fd once and retain the first error.
    mov edi, 0xE1A00004; call a32_emit32            # mov r0, r4
    mov edi, 0xE3A07006; call a32_emit32            # mov r7, #6
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3580000; call a32_emit32            # cmp r8, #0
    mov edi, 0xB1A00008; call a32_emit32            # movlt r0, r8
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xA1A00008; call a32_emit32            # movge r0, r8
    mov edi, 0xA8BD87F0; call a32_emit32            # popge {r4, r5, r6, r7, r8, r9, r10, pc}
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2601000; call a32_emit32            # rsb r1, r0, #0
    mov edi, 0xE3E00000; call a32_emit32            # mvn r0, #0
    mov edi, 0xE8BD87F0; call a32_emit32            # pop {r4, r5, r6, r7, r8, r9, r10, pc}

    # --- HELPER_FS_EXISTS(r0=path) -> r0=0/1 ---
.La32h_fsex:
    bt rbx, HELPER_FS_EXISTS; jnc .La32h_fsstat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE3A01000; call a32_emit32            # r1 = 0 (F_OK)
    mov edi, 0xE3A07021; call a32_emit32            # SYS_access = 33
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0x03A00001; call a32_emit32            # moveq r0, #1
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

    # stat64 follows symlinks. ARM EABI st_mode is at 16, st_size at 48.
    # r0 = path, r2 = S_IFREG/S_IFDIR or zero for fileSize, r3 = Result*
.La32h_fsstat:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP; jz .La32h_fspath
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE24DD068; call a32_emit32            # sub sp, sp, #104
    mov edi, 0xE1A0100D; call a32_emit32            # mov r1, sp
    mov edi, 0xE3A070C3; call a32_emit32            # mov r7, #195
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax    # fileSize
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0x059D1010; call a32_emit32            # ldreq r1, [sp, #16]
    mov edi, 0x02011A0F; call a32_emit32            # andeq r1, r1, #0xf000
    mov edi, 0x01510002; call a32_emit32            # cmpeq r1, r2
    mov edi, 0x03A00001; call a32_emit32            # moveq r0, #1
    mov edi, 0x13A00000; call a32_emit32            # movne r0, #0
    mov edi, 0xE28DD068; call a32_emit32            # add sp, sp, #104
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Full 64-bit st_size on success, or positive errno on failure.
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # error
    mov edi, 0xE59D1030; call a32_emit32            # ldr r1, [sp, #48] (st_size lo)
    mov edi, 0xE59D2034; call a32_emit32            # ldr r2, [sp, #52] (st_size hi)
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0 (Ok tag)
    mov edi, CC_AL; call a32_emit_b_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2601000; call a32_emit32            # rsb r1, r0, #0 (errno)
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0
    mov edi, 0xE3A00001; call a32_emit32            # mov r0, #1 (Err tag)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE28DD068; call a32_emit32            # add sp, sp, #104
    mov edi, 0xE3A0C000; call a32_emit32            # mov r12, #0
    mov edi, 0xE5830000; call a32_emit32            # str r0, [r3]
    mov edi, 0xE583C004; call a32_emit32            # str r12, [r3, #4]
    mov edi, 0xE5831008; call a32_emit32            # str r1, [r3, #8]
    mov edi, 0xE583200C; call a32_emit32            # str r2, [r3, #12]
    mov edi, 0xE1A00003; call a32_emit32            # mov r0, r3
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

    # r0 = path, r1 = mode or new path, r2 = syscall number, r3 = Result*
.La32h_fspath:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz .La32h_sleep
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE1A07002; call a32_emit32            # mov r7, r2
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xE2601000; call a32_emit32            # rsb r1, r0, #0
    call a32_emit_fs_result

    # 64-bit sleepMs(r1:r0 = ms) using clock_nanosleep_time64 with nanosleep fallback.
.La32h_sleep:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .La32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, 0xB12FFF1E; call a32_emit32            # bxlt lr
    mov edi, 0x03500000; call a32_emit32            # cmpeq r0, #0
    mov edi, 0x012FFF1E; call a32_emit32            # bxeq lr
    mov edi, 0xE92D4090; call a32_emit32            # push {r4, r7, lr}
    mov edi, 0xE3A02FFA; call a32_emit32            # mov r2, #1000
    mov edi, 0xE3A03000; call a32_emit32            # mov r3, #0
    mov edi, 0xE3A0C001; call a32_emit32            # mov r12, #1 (unsigned quot, rem in r3:r2)
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    mov edi, 4; mov esi, 1000000; call a32_mov_imm32
    mov edi, 0xE0020294; call a32_emit32            # mul r2, r4, r2 (nsec = rem_ms * 1e6)
    mov edi, 0xE3A03000; call a32_emit32            # mov r3, #0 (nsec hi)
    mov edi, 0xE92D000F; call a32_emit32            # push {r0, r1, r2, r3} (timespec64)
    mov edi, 7; mov esi, 407; call a32_mov_imm32    # SYS_clock_nanosleep_time64 = 407
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE3A00000; call a32_emit32            # CLOCK_REALTIME = 0
    mov edi, 0xE3A01000; call a32_emit32            # flags = 0
    mov edi, 0xE1A0200D; call a32_emit32            # req = sp
    mov edi, 0xE1A0300D; call a32_emit32            # rem = sp
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3700004; call a32_emit32            # cmn r0, #4 (-EINTR)
    mov edi, CC_EQ; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3700026; call a32_emit32            # cmn r0, #38 (-ENOSYS)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # done
    # Fallback to 32-bit SYS_nanosleep (162): pack {sec_lo, nsec_lo} at [sp, sp+4]
    mov edi, 0xE59D2008; call a32_emit32            # ldr r2, [sp, #8] (nsec)
    mov edi, 0xE58D2004; call a32_emit32            # str r2, [sp, #4]
    mov edi, 0xE3A070A2; call a32_emit32            # SYS_nanosleep = 162
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1A0000D; call a32_emit32            # req = sp
    mov edi, 0xE1A0100D; call a32_emit32            # rem = sp
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    mov edi, 0xE3700004; call a32_emit32            # cmn r0, #4 (-EINTR)
    mov edi, CC_EQ; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE28DD010; call a32_emit32            # add sp, sp, #16
    mov edi, 0xE8BD8090; call a32_emit32            # pop {r4, r7, pc}

    # --- HELPER_OS_EXEC(r0=cmd) -> r0=exit_code ---
.La32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .La32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    mov edi, 0xE92D4090; call a32_emit32            # push {r4, r7, lr}
    mov edi, 0xE1A04000; call a32_emit32            # r4 = cmd
    mov edi, 0xE3A07002; call a32_emit32            # SYS_fork = 2
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax    # [1] err
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [2] parent
    # child: argv on stack = {"/bin/sh", "-c", cmd, NULL}
    mov edi, 0xE24DD010; call a32_emit32            # sub sp, sp, #16
    lea rdi, [rip + .La32_s_sh]; mov esi, 7; call a32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs
    mov edi, 0xE58D0000; call a32_emit32            # [sp+0] = "/bin/sh"
    lea rdi, [rip + .La32_s_dashc]; mov esi, 2; call a32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs
    mov edi, 0xE58D1004; call a32_emit32            # [sp+4] = "-c"
    mov edi, 0xE58D4008; call a32_emit32            # [sp+8] = cmd
    mov edi, 0xE3A02000; call a32_emit32            # r2 = 0
    mov edi, 0xE58D200C; call a32_emit32            # [sp+12] = NULL
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp (argv)
    mov edi, 0xE3A0700B; call a32_emit32            # SYS_execve = 11
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3A0007F; call a32_emit32            # exit(127)
    mov edi, 0xE3A070F8; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    mov edi, 0xE24DD008; call a32_emit32            # sub sp, sp, #8
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp (&status)
    mov edi, 0xE3A02000; call a32_emit32
    mov edi, 0xE3A03000; call a32_emit32
    mov edi, 0xE3A07072; call a32_emit32            # SYS_wait4 = 114
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE59D0000; call a32_emit32            # r0 = status
    mov edi, 0xE28DD008; call a32_emit32
    mov edi, 0xE1A00420; call a32_emit32            # lsr r0, r0, #8
    mov edi, 0xE20000FF; call a32_emit32            # and r0, r0, #0xFF
    mov edi, CC_AL; call a32_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    mov edi, 0xE3E00000; call a32_emit32            # mov r0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE8BD8090; call a32_emit32

.La32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.La32_s_main:   .asciz "main"
.La32_bools:
.La32_s_true:   .asciz "true"
.La32_s_false:  .asciz "false"
.La32_s_empty:  .asciz ""
.La32_s_sh:     .asciz "/bin/sh"
.La32_s_dashc:  .asciz "-c"
.La32_s_trap:   .asciz "runtime error\n"
.La32_s_nop:    .asciz "nop"
.La32_s_wfi:    .asciz "wfi"
.La32_s_dmb:    .asciz "dmb"
.La32_e_nomain: .asciz "error[E0501]: no 'main' function found for ARM 32-bit target\n"
.La32_ty_size:
    .byte 0, 8, 1, 4, 4, 1, 2, 4, 1, 2, 4, 8, 4, 4, 0, 0
