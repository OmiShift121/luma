# compiler/backend/riscv/modules/runtime.inc — RV64 Linux runtime helpers & rodata
# --- RV64 Runtime Helpers (Linux RV64 ecall syscalls: write=64, exit_group=94, clock_gettime=113) ---
rv_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    sub rsp, 16
    mov dword ptr [rbp - 4], -1                # allocation size overflow
    mov dword ptr [rbp - 8], -1                # failed mmap
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # Transitive dependencies
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 7f
    bts rbx, HELPER_STR_ALLOC
7:
    bt rbx, HELPER_MAP_SET; jnc 4f
    bts rbx, HELPER_VEC_PUSH
4:  bt rbx, HELPER_STR_SPLIT; jnc 5f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
5:  bt rbx, HELPER_SB_APPEND; jnc 6f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
6:  bt rbx, HELPER_VEC_PUSH; jnc 3f
    bts rbx, HELPER_VEC_GROW
3:  bt rbx, HELPER_VEC_GROW; jc 1f
    bt rbx, HELPER_SB_TO_STR; jc 1f
    bt rbx, HELPER_STR_SLICE; jc 1f
    bt rbx, HELPER_STR_TRIM; jc 1f
    bt rbx, HELPER_STR_CONCAT; jc 1f
    bt rbx, HELPER_I64_TO_STR; jnc 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  mov qword ptr [rip + g_used_helpers], rbx

    # Push one element by copying its complete value. Scalars and aggregates
    # have the same interface: a0=descriptor, a1=source, a2=byte stride.
    bt rbx, HELPER_VEC_PUSH; jnc .Lrvh_set
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_PUSH * 8], rax
    RV64_LD RV_T0, RV_A0, 8
    RV64_LD RV_T1, RV_A0, 16
    mov edi, 6; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax
    RV64_ADDI RV_SP, RV_SP, -48
    RV64_SD RV_RA, RV_SP, 40
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_SD RV_A2, RV_SP, 16
    RV64_ADD RV_T1, RV_T1, RV_T1
    RV64_B 5, RV_T1, RV_ZERO, 8
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV64_B 1, RV_T1, RV_ZERO, 8
    RV64_ADDI RV_T1, RV_ZERO, 8
    RV64_SD RV_T1, RV_SP, 24
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, RV_T2; mov r8d, RV_T1; mov r9d, RV_A2; call rv_r # mulhu
    RV64_B 0, RV_T2, RV_ZERO, 8
    lea rdi, [rbp - 4]; call riscv_link_exit
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_T1; mov r9d, RV_A2; call rv_r
    mov edi, HELPER_VEC_GROW; call rv_emit_call_helper
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_A1, RV_SP, 8
    RV64_LD RV_A2, RV_SP, 16
    RV64_LD RV_T1, RV_SP, 24
    RV64_LD RV_RA, RV_SP, 40
    RV64_ADDI RV_SP, RV_SP, 48
    RV64_LD RV_T2, RV_T0, 0
    RV64_SD RV_A0, RV_T0, 0
    RV64_SD RV_T1, RV_T0, 16
    RV64_LD RV_T3, RV_T0, 8
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_T3; mov r8d, RV_T3; mov r9d, RV_A2; call rv_r
    RV64_COPY RV_A0, RV_T2, RV_T3
    RV64_ADDI RV_A0, RV_T0, 0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV64_LD RV_T0, RV_A0, 8
    RV64_LD RV_T1, RV_A0, 0
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_T2; mov r8d, RV_T0; mov r9d, RV_A2; call rv_r
    RV64_ADD RV_T1, RV_T1, RV_T2
    RV64_COPY RV_T1, RV_A1, RV_A2
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_SD RV_T0, RV_A0, 8
    mov edi, 0x00008067; call rv_emit32

.Lrvh_set:
    # Set.add checks an existing key by value, including the bytes of str
    # keys. Distinct keys are appended to the same 8-byte element storage.
    bt rbx, HELPER_MAP_SET; jnc .Lrvh_set_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_MAP_SET * 8], rax
    RV64_LD RV_T0, RV_A0, 0
    RV64_LD RV_T1, RV_A0, 8
    RV64_B 0, RV_T1, RV_ZERO, 68    # insert
    RV64_LD RV_T2, RV_T0, 0
    RV64_B 0, RV_T2, RV_A1, 52    # duplicate
    RV64_B 0, RV_A2, RV_ZERO, 36    # next key
    RV64_ADDI RV_T3, RV_A1, 0
    RV64_LBU RV_T4, RV_T2, 0
    RV64_LBU RV_T5, RV_T3, 0
    RV64_B 1, RV_T4, RV_T5, 20    # next key
    RV64_B 0, RV_T4, RV_ZERO, 28    # duplicate
    RV64_ADDI RV_T2, RV_T2, 1
    RV64_ADDI RV_T3, RV_T3, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -24    # compare key
    RV64_ADDI RV_T0, RV_T0, 8
    RV64_ADDI RV_T1, RV_T1, -1
    RV64_B 0, RV_ZERO, RV_ZERO, -56    # find key
    RV64_ADDI RV_A0, RV_ZERO, 0
    mov edi, 0x00008067; call rv_emit32
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_SD RV_RA, RV_SP, 8
    RV64_SD RV_A1, RV_SP, 0
    RV64_ADDI RV_A1, RV_SP, 0
    RV64_ADDI RV_A2, RV_ZERO, 8
    mov edi, HELPER_VEC_PUSH; call rv_emit_call_helper
    RV64_LD RV_RA, RV_SP, 8
    RV64_ADDI RV_SP, RV_SP, 16
    RV64_ADDI RV_A0, RV_ZERO, 1
    mov edi, 0x00008067; call rv_emit32
.Lrvh_set_done:

    # T.parse(str). a1/a2 hold the target integer bounds, a3 the result.
    bt rbx, HELPER_STR_PARSE_INT; jnc .Lrvh_parse_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_PARSE_INT * 8], rax
    lea rdi, [rip + .Lrv_bad_int]; mov esi, 15; call rv_add_rodata
    mov edi, RV_A4; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    lea rdi, [rip + .Lrv_int_ovf]; mov esi, 16; call rv_add_rodata
    mov edi, RV_A5; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    mov edi, RV_T5; mov rsi, 1844674407370955161; call rv_li  # u64.MAX / 10
    RV64_ADDI RV_T0, RV_ZERO, 0
    RV64_ADDI RV_T1, RV_ZERO, 0
    RV64_ADDI RV_T2, RV_ZERO, 10
    RV64_LBU RV_T3, RV_A0, 0
    RV64_ADDI RV_T4, RV_ZERO, 45
    RV64_B 1, RV_T3, RV_T4, 20    # check plus
    RV64_B 0, RV_A1, RV_ZERO, 92    # invalid
    RV64_SUB RV_A2, RV_ZERO, RV_A1
    RV64_ADDI RV_T1, RV_ZERO, 1
    RV64_B 0, RV_ZERO, RV_ZERO, 12    # skip sign
    RV64_ADDI RV_T4, RV_ZERO, 43
    RV64_B 1, RV_T3, RV_T4, 12    # digit
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_LBU RV_T3, RV_A0, 0
    RV64_ADDI RV_T3, RV_T3, -48
    RV64_B 7, RV_T3, RV_T2, 56    # invalid
    RV64_B 6, RV_T5, RV_T0, 48    # overflow
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T2; call rv_r
    RV64_ADD RV_T0, RV_T0, RV_T3
    RV64_B 6, RV_T0, RV_T3, 36    # overflow
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_LBU RV_T3, RV_A0, 0
    RV64_B 1, RV_T3, RV_ZERO, -32    # digit
    RV64_B 6, RV_A2, RV_T0, 20    # overflow
    RV64_B 0, RV_T1, RV_ZERO, 8
    RV64_SUB RV_T0, RV_ZERO, RV_T0
    RV64_SD RV_ZERO, RV_A3, 0
    RV64_B 0, RV_ZERO, RV_ZERO, 20    # done
    RV64_ADDI RV_A4, RV_A5, 0
    RV64_ADDI RV_T0, RV_A4, 0
    RV64_ADDI RV_T1, RV_ZERO, 1
    RV64_SD RV_T1, RV_A3, 0
    RV64_SD RV_T0, RV_A3, 8
    RV64_ADDI RV_A0, RV_A3, 0
    mov edi, 0x00008067; call rv_emit32
.Lrvh_parse_done:

    # A split of n bytes yields at most n+1 pointers and 2n+1 bytes of
    # NUL-terminated fields. Keep the output in one checked allocation.
    bt rbx, HELPER_STR_SPLIT; jnc .Lrvh_split_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SPLIT * 8], rax
    RV64_ADDI RV_SP, RV_SP, -48
    RV64_SD RV_RA, RV_SP, 40
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_SD RV_A2, RV_SP, 16
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_SD RV_A0, RV_SP, 24
    RV64_ADDI RV_T1, RV_ZERO, 10
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_T1; call rv_r
    RV64_B 0, RV_T2, RV_ZERO, 8
    lea rdi, [rbp - 4]; call riscv_link_exit
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_T1; call rv_r
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_SP, 8
    RV64_LD RV_T2, RV_SP, 16
    RV64_LD RV_T3, RV_SP, 24
    RV64_LD RV_RA, RV_SP, 40
    RV64_ADDI RV_SP, RV_SP, 48
    RV64_SD RV_A0, RV_T2, 0
    RV64_SD RV_T3, RV_T2, 16
    mov edi, 0x13; mov esi, 1; mov edx, RV_T3; mov ecx, RV_T3; mov r8d, 3; call rv_i
    RV64_ADD RV_T3, RV_T3, RV_A0               # field bytes
    RV64_ADDI RV_T4, RV_A0, 0                  # output pointers
    RV64_LBU RV_T5, RV_T1, 0
    RV64_B 1, RV_T5, RV_ZERO, 40    # start field
    RV64_LBU RV_T5, RV_T0, 0
    RV64_B 0, RV_T5, RV_ZERO, 120    # split done
    RV64_SD RV_T3, RV_T4, 0
    RV64_ADDI RV_T4, RV_T4, 8
    RV64_SB RV_T5, RV_T3, 0
    RV64_SB RV_ZERO, RV_T3, 1
    RV64_ADDI RV_T3, RV_T3, 2
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -32    # single byte
    RV64_SD RV_T3, RV_T4, 0
    RV64_ADDI RV_T4, RV_T4, 8
    RV64_LBU RV_T5, RV_T0, 0
    RV64_B 0, RV_T5, RV_ZERO, 72    # final field
    RV64_ADDI RV_A1, RV_T1, 0
    RV64_ADDI RV_A2, RV_T0, 0
    RV64_LBU RV_A3, RV_A1, 0
    RV64_B 0, RV_A3, RV_ZERO, 40    # matched
    RV64_LBU RV_A4, RV_A2, 0
    RV64_B 1, RV_A3, RV_A4, 16    # copy byte
    RV64_ADDI RV_A1, RV_A1, 1
    RV64_ADDI RV_A2, RV_A2, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -24    # delimiter
    RV64_SB RV_T5, RV_T3, 0
    RV64_ADDI RV_T3, RV_T3, 1
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -56    # next byte
    RV64_ADDI RV_T0, RV_A2, 0
    RV64_SB RV_ZERO, RV_T3, 0
    RV64_ADDI RV_T3, RV_T3, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -80    # start field
    RV64_SB RV_ZERO, RV_T3, 0
    RV64_SUB RV_T4, RV_T4, RV_A0
    mov edi, 0x13; mov esi, 5; mov edx, RV_T4; mov ecx, RV_T4; mov r8d, 3; call rv_i
    RV64_SD RV_T4, RV_T2, 8
    RV64_ADDI RV_A0, RV_T2, 0
    mov edi, 0x00008067; call rv_emit32
.Lrvh_split_done:

    # StringBuilder stores a buffer, byte count and capacity. Reuse it on
    # clear and grow geometrically. The trailing NUL occupies one byte.
    bt rbx, HELPER_SB_APPEND; jnc .Lrvh_str_snapshot
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    RV64_ADDI RV_SP, RV_SP, -48
    RV64_SD RV_RA, RV_SP, 40
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_B 0, RV_A2, RV_ZERO, 20                # append(str)
    RV64_SB RV_A1, RV_SP, 32                    # appendByte(u8)
    RV64_ADDI RV_A1, RV_SP, 32
    RV64_SD RV_A1, RV_SP, 8
    RV64_B 0, RV_ZERO, RV_ZERO, 20
    RV64_ADDI RV_A0, RV_A1, 0
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    RV64_ADDI RV_A2, RV_A0, 0
    RV64_SD RV_A2, RV_SP, 16
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_T0, 8
    RV64_ADD RV_T2, RV_T1, RV_A2
    RV64_ADDI RV_T2, RV_T2, 1
    RV64_B 4, RV_ZERO, RV_T2, 8
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV64_LD RV_T3, RV_T0, 16
    mov edi, 7; mov esi, RV_T3; mov edx, RV_T2; call rv_emit_b_long; push rax
    RV64_ADD RV_A0, RV_T3, RV_T3
    RV64_B 1, RV_A0, RV_ZERO, 8
    RV64_ADDI RV_A0, RV_ZERO, 64
    RV64_B 5, RV_A0, RV_T2, 8                 # use exact size if doubling overflows
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_SD RV_A0, RV_SP, 24
    mov edi, HELPER_VEC_GROW; call rv_emit_call_helper
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_T0, 8
    RV64_LD RV_T2, RV_T0, 0
    RV64_LD RV_T3, RV_SP, 24
    RV64_SD RV_T3, RV_T0, 16
    RV64_SD RV_A0, RV_T0, 0
    RV64_COPY RV_A0, RV_T2, RV_T1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV64_LD RV_T1, RV_T0, 8
    RV64_LD RV_T2, RV_T0, 0
    RV64_ADD RV_T2, RV_T2, RV_T1
    RV64_LD RV_A1, RV_SP, 8
    RV64_LD RV_A2, RV_SP, 16
    RV64_ADD RV_T1, RV_T1, RV_A2
    RV64_SD RV_T1, RV_T0, 8
    RV64_COPY RV_T2, RV_A1, RV_A2
    RV64_SB RV_ZERO, RV_T2, 0
    RV64_LD RV_RA, RV_SP, 40
    RV64_ADDI RV_SP, RV_SP, 48
    mov edi, 0x00008067; call rv_emit32

    # Snapshots, slices and trims share the same length-delimited copy.
.Lrvh_str_snapshot:
    mov r13d, -1
    bt rbx, HELPER_SB_TO_STR; jnc .Lrvh_str_slice
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    RV64_LD RV_A1, RV_A0, 8
    RV64_LD RV_A0, RV_A0, 0
    call rv_emit_j_ph; mov r13, rax
.Lrvh_str_slice:
    mov r14d, -1
    bt rbx, HELPER_STR_SLICE; jnc .Lrvh_str_trim
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    # Require 0 <= start <= end and stop at the first NUL. A null
    # result causes an index trap at the caller's source location.
    RV64_B 6, RV_A2, RV_A1, 36
    RV64_ADDI RV_T0, RV_A0, 0
    RV64_ADDI RV_T1, RV_ZERO, 0
    RV64_B 0, RV_T1, RV_A2, 32
    RV64_LBU RV_T2, RV_T0, 0
    RV64_B 0, RV_T2, RV_ZERO, 16
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_ADDI RV_T1, RV_T1, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -20
    RV64_ADDI RV_A0, RV_ZERO, 0
    mov edi, 0x00008067; call rv_emit32
    RV64_ADD RV_A0, RV_A0, RV_A1
    RV64_SUB RV_A1, RV_A2, RV_A1
    call rv_emit_j_ph; mov r14, rax
.Lrvh_str_trim:
    bt rbx, HELPER_STR_TRIM; jnc .Lrvh_str_copy
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    # Track the first byte and the byte after the last non-whitespace byte.
    RV64_ADDI RV_T0, RV_A0, 0
    RV64_ADDI RV_A1, RV_A0, 0
    RV64_LBU RV_T1, RV_T0, 0
    RV64_B 0, RV_T1, RV_ZERO, 64
    RV64_ADDI RV_T2, RV_ZERO, 32
    RV64_B 0, RV_T1, RV_T2, 36
    RV64_ADDI RV_T2, RV_ZERO, 9
    RV64_B 0, RV_T1, RV_T2, 28
    RV64_ADDI RV_T2, RV_ZERO, 10
    RV64_B 0, RV_T1, RV_T2, 20
    RV64_ADDI RV_T2, RV_ZERO, 13
    RV64_B 0, RV_T1, RV_T2, 12
    RV64_ADDI RV_A1, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, 16
    RV64_B 1, RV_T0, RV_A0, 12
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_ADDI RV_A1, RV_A0, 0
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -64
    RV64_SUB RV_A1, RV_A1, RV_A0
.Lrvh_str_copy:
    cmp r13d, -1; jne 1f
    cmp r14d, -1; jne 2f
    bt rbx, HELPER_STR_TRIM; jnc .Lrvh_str_done
    jmp 3f
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    cmp r14d, -1; je 3f
2:  mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
3:  RV64_ADDI RV_SP, RV_SP, -32
    RV64_SD RV_RA, RV_SP, 24
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_ADDI RV_A0, RV_A1, 1
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_SP, 8
    RV64_ADDI RV_T2, RV_A0, 0
    RV64_COPY RV_T2, RV_T0, RV_T1
    RV64_SB RV_ZERO, RV_T2, 0
    RV64_LD RV_RA, RV_SP, 24
    RV64_ADDI RV_SP, RV_SP, 32
    mov edi, 0x00008067; call rv_emit32
.Lrvh_str_done:

    # nanosleep accepts a timespec. Retry EINTR with the remaining time.
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lrvh_sleep_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    RV64_B 4, RV_ZERO, RV_A0, 8
    mov edi, 0x00008067; call rv_emit32
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_ADDI RV_T0, RV_ZERO, 1000
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    mov edi, RV_T0; mov esi, 1000000; call rv_li
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    RV64_SD RV_T1, RV_SP, 0
    RV64_SD RV_T2, RV_SP, 8
    RV64_ADDI RV_A7, RV_ZERO, 101
    RV64_ADDI RV_A1, RV_SP, 0
    RV64_ADDI RV_T0, RV_ZERO, -4
    RV64_ADDI RV_A0, RV_SP, 0
    mov edi, 0x00000073; call rv_emit32
    RV64_B 0, RV_A0, RV_T0, -8
    RV64_ADDI RV_SP, RV_SP, 16
    mov edi, 0x00008067; call rv_emit32
.Lrvh_sleep_done:
    test ebx, HBIT_STR_STARTS | HBIT_STR_ENDS
    jz 1f
    call riscv_emit_str_affixes
1:
    # HELPER_PRINT_STR(a0=cstr)
    bt rbx, HELPER_PRINT_STR; jnc .Lrvh_nl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # a1 = s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i   # a2 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A1; mov r9d, RV_A2; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i   # lbu t1, 0(t0)
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short      # beq t1, x0, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i     # fd = 1
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i    # SYS_write
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_NL()
.Lrvh_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lrvh_i64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_SP; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 16; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_I64(a0=val)
.Lrvh_i64:
    bt rbx, HELPER_PRINT_I64; jnc .Lrvh_u64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 32; call rv_i  # cursor = sp+32
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i   # neg = 0
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i    # base = 10
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short      # bge a0, 0, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r # divu
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r # remu
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0; mov esi, RV_T3; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 45; call rv_i    # '-'
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_A2; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_U64(a0=val)
.Lrvh_u64:
    bt rbx, HELPER_PRINT_U64; jnc .Lrvh_bool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_A2; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_BOOL(a0=b)
.Lrvh_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lrvh_f64
    lea rdi, [rip + .Lrv_s_true];  mov esi, 4; call rv_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lrv_s_false]; mov esi, 5; call rv_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; mov r13, rax
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 4; call rv_i
    call rv_emit_j_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r15d; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 5; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_F64(a0=f64_bits): exact IEEE-754 parity with x86_64/ARM64
    # Handles NaN, +/-Infinity, -0 -> 0, scientific notation (>=1e15 or <1e-4), 6-digit rounding
.Lrvh_f64:
    bt rbx, HELPER_PRINT_F64; jnc .Lrvh_panic
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_F64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -128; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 72; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 80; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S2; mov r8d, 88; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S3; mov r8d, 96; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S4; mov r8d, 104; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S5; mov r8d, 112; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_SP; xor r8d, r8d; call rv_i # s1 = out cursor
    # Check exp == 0x7FF (NaN / Inf)
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 52; call rv_i # srli t0, a0, 52
    mov edi, 0x13; mov esi, 7; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 0x7FF; call rv_i
    mov edi, RV_T1; mov esi, 0x7FF; call rv_li
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax # bne not_special
    mov edi, 0x13; mov esi, 1; mov edx, RV_T2; mov ecx, RV_A0; mov r8d, 12; call rv_i # slli t2, a0, 12
    mov edi, 0; mov esi, RV_T2; mov edx, RV_ZERO; call rv_emit_b_long; push rax # beq is_inf
    # NaN
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 78; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 97; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 1; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 78; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 2; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 3; call rv_i
    call rv_emit_j_ph; mov r14, rax # r14 = j write (NaN)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # is_inf
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short # bge a0, 0, +16
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 45; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    # "Infinity"
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 73; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 110; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 1; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 102; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 2; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 105; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 3; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 110; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 4; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 105; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 5; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 116; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 6; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 121; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 7; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 8; call rv_i
    call rv_emit_j_ph; mov r13, rax # r13 = j write (Inf)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # not_special
    # Check +/-0.0: (a0 << 1) == 0 -> emit '0' and write
    mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bne not_zero
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 48; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov r15, rax # r15 = j write (Zero)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # not_zero
    # Negative sign
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 24; call rv_emit_b_short # bge a0, 0, +24
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 45; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    # fa0 = |x|; s2 = use_sci = 0; s3 = exp10 = 0
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; xor ecx, ecx; xor r8d, r8d; call rv_i
    # Scientific notation if fa0 >= 1e15 or fa0 < 1e-4
    mov edi, RV_T0; mov rsi, 0x430C6BF526340000; call rv_li # 1e15
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 11; mov r9d, 10; call rv_r # fle fa1<=fa0
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bne do_sci
    mov edi, RV_T0; mov rsi, 0x3F1A36E2EB1C432D; call rv_li # 1e-4
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 10; mov r9d, 11; call rv_r # flt fa0<fa1
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # beq skip_sci
    # do_sci: patch first branch here
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; xor ecx, ecx; mov r8d, 1; call rv_i # use_sci = 1
    mov edi, RV_T0; mov rsi, 0x4024000000000000; call rv_li # 10.0 -> fa1
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, RV_T0; mov rsi, 0x3FF0000000000000; call rv_li # 1.0 -> fa2
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 12; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, RV_T0; mov rsi, 0x4197D78400000000; call rv_li # 1e8 -> fa3
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 13; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, RV_T0; mov rsi, 0x3E45798EE2308C3A; call rv_li # 1e-8 -> fa4
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 14; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    push r13; push r14; push r15
    # while fa0 >= 1e8: fa0 /= 1e8; s3 += 8
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 13; mov r9d, 10; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x0D; mov ecx, 10; mov r8d, 10; mov r9d, 13; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 8; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 >= 10.0: fa0 /= 10.0; s3 += 1
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 11; mov r9d, 10; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x0D; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 < 1e-8: fa0 *= 1e8; s3 -= 8
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 10; mov r9d, 14; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x09; mov ecx, 10; mov r8d, 10; mov r9d, 13; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, -8; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 < 1.0: fa0 *= 10.0; s3 -= 1
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 10; mov r9d, 12; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x09; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, -1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r15; pop r14; pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # skip_sci
    pop rax
    # Split fa0 -> s4 = floor(fa0), s5 = round((fa0 - s4) * 1e6)
    mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_S4; mov r8d, 10; mov r9d, 3; call rv_r # fcvt.lu.d
    mov edi, 0x53; xor esi, esi; mov edx, 0x69; mov ecx, 11; mov r8d, RV_S4; mov r9d, 3; call rv_r # fcvt.d.lu
    mov edi, 0x53; xor esi, esi; mov edx, 0x05; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r # fsub.d
    mov edi, RV_T0; mov rsi, 0x412E848000000000; call rv_li # 1e6
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x09; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r # fmul.d
    mov edi, RV_T0; mov rsi, 0x3FE0000000000000; call rv_li # 0.5
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x01; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r # fadd.d
    mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_S5; mov r8d, 10; mov r9d, 3; call rv_r # fcvt.lu.d
    # Carry if s5 >= 1000000
    mov edi, RV_T0; mov esi, 1000000; call rv_li
    mov edi, 4; mov esi, RV_S5; mov edx, RV_T0; call rv_emit_b_long; push rax # blt no_carry
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_S5; mov r8d, RV_S5; mov r9d, RV_T0; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_S4; mov r8d, 1; call rv_i
    mov edi, 0; mov esi, RV_S2; mov edx, RV_ZERO; call rv_emit_b_long; push rax # beq not_sci_carry
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 4; mov esi, RV_S4; mov edx, RV_T1; call rv_emit_b_long; push rax # blt s4<10
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S5; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 1; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # Format s4 (int_part) into [sp+32..sp+64), copy to s1
    push r13; push r14; push r15
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S4; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S4; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_S4; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T2; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    # If s5 (frac_part) != 0, append '.' + trimmed 6 digits
    mov edi, 0; mov esi, RV_S5; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 46; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; xor ecx, ecx; mov r8d, 6; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S5; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S5; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S5; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, -1; call rv_i
    mov edi, 1; mov esi, RV_T2; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_T2; mov r8d, -1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 48; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, -1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T2; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # If s2 (use_sci) != 0, append 'e' + sign + exp10 (zero-padded to >=2 digits)
    mov edi, 0; mov esi, RV_S2; mov edx, RV_ZERO; call rv_emit_b_long; mov r15, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 101; call rv_i # 'e'
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 5; mov esi, RV_S3; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bge pos_exp
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 45; call rv_i # '-'
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_S3; mov r8d, RV_ZERO; mov r9d, RV_S3; call rv_r
    call rv_emit_j_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 43; call rv_i # '+'
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 5; mov esi, RV_S3; mov edx, RV_T0; mov ecx, 16; call rv_emit_b_short # bge s3, 10, +16
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 48; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S3; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S3; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_S3; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T2; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r15; pop r14; pop r13
    # Patch NaN / Inf / Zero jumps to write syscall
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_S1; mov r9d, RV_SP; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 72; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 80; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S2; mov ecx, RV_SP; mov r8d, 88; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S3; mov ecx, RV_SP; mov r8d, 96; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S4; mov ecx, RV_SP; mov r8d, 104; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S5; mov ecx, RV_SP; mov r8d, 112; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 128; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PANIC(a0=msg): prints "error: panic: <msg>\n" to stderr, exits 101
.Lrvh_panic:
    bt rbx, HELPER_PANIC; jnc .Lrvh_trap
    lea rdi, [rip + .Lrv_s_panic]; mov esi, 14; call rv_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # s1 = msg
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 14; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    # strlen(s1)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_A2; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_SP; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 101; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32

    # HELPER_TRAP(a0=packed_code): prints error message to stderr, exits 101
.Lrvh_trap:
    bt rbx, HELPER_TRAP; jnc .Lrvh_streq
    lea rdi, [rip + .Lrv_t_ovf]; mov esi, 24; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_idx]; mov esi, 27; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_div]; mov esi, 24; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_shf]; mov esi, 33; call rv_add_rodata; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    # kind = (a0 >> 30) & 3 -> 0=ovf, 1=idx, 2=div0, 3=shf
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 30; call rv_i
    mov edi, 0x13; mov esi, 7; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 3; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax  # [0]=ovf
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1;   call rv_emit_b_long; push rax  # [1]=idx
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1;   call rv_emit_b_long; push rax  # [2]=div
    # shf
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 33; call rv_i
    call rv_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # div
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 24; call rv_i
    call rv_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # idx
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 27; call rv_i
    call rv_emit_j_ph; mov r13, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # ovf
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 24; call rv_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    add rsp, 32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 101; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32

    # HELPER_STR_EQ(a0=s1, a1=s2) -> a0 (0/1)
.Lrvh_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lrvh_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, 28; call rv_emit_b_short # bne -> ret 0
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short # beq 0 -> ret 1
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x00008067; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_scope:
    # The mark saves the allocation cursor, remaining bytes, slab head and
    # previous mark. Preserve a0 in case this runs at a function return.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .Lrvh_no_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    RV64_ADDI RV_T6, RV_A0, 0
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    RV64_LD RV_T1, RV_SP, 16
    RV64_LD RV_T2, RV_T0, 16
    RV64_B 0, RV_T2, RV_T1, 28
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_LD RV_A1, RV_T2, 8
    RV64_LD RV_T2, RV_T2, 0
    RV64_ADDI RV_A7, RV_ZERO, 215              # munmap
    mov edi, 0x00000073; call rv_emit32
    RV64_B 0, RV_ZERO, RV_ZERO, -24
    RV64_SD RV_T1, RV_T0, 16
    RV64_LD RV_T2, RV_SP, 0
    RV64_SD RV_T2, RV_T0, 0
    RV64_LD RV_T2, RV_SP, 8
    RV64_SD RV_T2, RV_T0, 8
    RV64_LD RV_T2, RV_SP, 24
    RV64_SD RV_T2, RV_T0, 24
    RV64_ADDI RV_SP, RV_SP, 32
    RV64_ADDI RV_A0, RV_T6, 0
    mov edi, 0x00008067; call rv_emit32
.Lrvh_no_scope:

    # HELPER_STR_ALLOC(a0=size): use the original BSS slab, then map fresh
    # storage. Returned strings can outlive the function that created them.
.Lrvh_salloc:
    bt rbx, HELPER_STR_ALLOC; jnc .Lrvh_slen
    cmp qword ptr [rip + g_bss_size], 0x60000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_GROW * 8], rax
    # Buffers owned outside the loop must survive rewinds. a3 is either
    # zero or a descriptor address, preserved by Set.add and str.len.
    # Route their capacity growth through a second, persistent cursor.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 1f
    bt rbx, HELPER_VEC_GROW; jnc 1f
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    RV64_LD RV_T1, RV_T0, 24
    RV64_B 0, RV_T1, RV_ZERO, 12
    RV64_B 6, RV_A3, RV_T1, 8
    RV64_ADDI RV_T0, RV_T0, 32
    call rv_emit_j_ph; push rax
    jmp 3f
1:  push -1
3:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    pop rdi; cmp rdi, -1; je 4f
    mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
4:  # Include alignment padding and the slab header in the signed size.
    RV64_ADDI RV_T4, RV_ZERO, -48
    mov edi, 0x13; mov esi, 5; mov edx, RV_T4; mov ecx, RV_T4; mov r8d, 1; call rv_i # srli: INT64_MAX - 23
    RV64_B 7, RV_T4, RV_A0, 8
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV64_ADDI RV_T1, RV_A0, 7
    mov edi, 0x13; mov esi, 7; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, -8; call rv_i
    RV64_LD RV_T2, RV_T0, 0                      # next byte
    RV64_LD RV_T3, RV_T0, 8                      # remaining bytes
    mov edi, 1; mov esi, RV_T2; xor edx, edx; call rv_emit_b_long; push rax
    mov edi, 0x13; mov esi, 7; mov edx, RV_T4; mov ecx, RV_T0; mov r8d, 32; call rv_i
    mov edi, 1; mov esi, RV_T4; xor edx, edx; call rv_emit_b_long; push rax
    RV64_ADDI RV_T2, RV_T0, 64
    mov edi, RV_T3; mov esi, 0x4ffc0; call rv_li
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 7; mov esi, RV_T3; mov edx, RV_T1; call rv_emit_b_long; push rax
    # mmap(NULL, max(aligned_size, 64 KiB), READ|WRITE, PRIVATE|ANON, -1, 0)
    mov edi, RV_T3; mov esi, 65536; call rv_li
    RV64_B 7, RV_T3, RV_T1, 8
    RV64_ADDI RV_T3, RV_T1, 0
    RV64_ADDI RV_A0, RV_ZERO, 0
    RV64_ADDI RV_A1, RV_T3, 16                 # previous slab and mapping size
    RV64_ADDI RV_A2, RV_ZERO, 3
    RV64_ADDI RV_A3, RV_ZERO, 34
    RV64_ADDI RV_A4, RV_ZERO, -1
    RV64_ADDI RV_A5, RV_ZERO, 0
    RV64_ADDI RV_A7, RV_ZERO, 222
    mov edi, 0x00000073; call rv_emit32
    RV64_B 4, RV_ZERO, RV_A0, 8
    lea rdi, [rbp - 8]; call riscv_link_exit
    RV64_LD RV_T4, RV_T0, 16
    RV64_SD RV_T4, RV_A0, 0
    RV64_SD RV_A1, RV_A0, 8
    RV64_SD RV_A0, RV_T0, 16
    RV64_ADDI RV_T2, RV_A0, 16
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_ADD RV_T2, RV_T2, RV_T1
    RV64_SUB RV_T3, RV_T3, RV_T1
    RV64_SD RV_T2, RV_T0, 0
    RV64_SD RV_T3, RV_T0, 8
    mov edi, 0x00008067; call rv_emit32

    # HELPER_STR_LEN(a0=s) -> a0=len
.Lrvh_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lrvh_scat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T2; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_STR_CONCAT(a0=s1, a1=s2) -> a0=new str
.Lrvh_scat:
    bt rbx, HELPER_STR_CONCAT; jnc .Lrvh_i2s
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 40; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 32; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S2; mov r8d, 24; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S3; mov r8d, 16; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S4; mov r8d, 8;  call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    # len1 in s3, len2 in s4
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_S3; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S2; mov r9d, RV_S4; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_S4; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_S3; mov r9d, RV_S4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_i # dst cursor
    # Copy s1 (s3 bytes)
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_T3; mov edx, RV_S3; mov ecx, 28; call rv_emit_b_short
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_T3; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_T3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    # Copy s2 (s4 bytes)
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_T3; mov edx, RV_S4; mov ecx, 28; call rv_emit_b_short
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S2; mov r9d, RV_T3; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_T3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_ZERO; xor r8d, r8d; call rv_s
    mov edi, 0x03; mov esi, 3; mov edx, RV_S4; mov ecx, RV_SP; mov r8d, 8;  call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S3; mov ecx, RV_SP; mov r8d, 16; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S2; mov ecx, RV_SP; mov r8d, 24; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 40; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_I64_TO_STR(a0=n, a1=unsigned) -> a0=str
.Lrvh_i2s:
    bt rbx, HELPER_I64_TO_STR; jnc .Lrvh_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 40; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 32; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 32; call rv_i
    RV64_SD RV_A1, RV_SP, 24
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    RV64_LD RV_T5, RV_SP, 24
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_i # dst
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 32; call rv_i # tmp end
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i
    RV64_B 1, RV_T5, RV_ZERO, 16
    mov edi, 5; mov esi, RV_S1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_S1; mov r8d, RV_ZERO; mov r9d, RV_S1; call rv_r
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S1; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_S1; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0; mov esi, RV_T3; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 45; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T3; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_ZERO; xor r8d, r8d; call rv_s
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 40; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_ARGC() -> a0
.Lrvh_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lrvh_os_nm
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_NOW_MS() -> a0
.Lrvh_os_nm:
    bt rbx, HELPER_OS_NOW_MS; jnc .Lrvh_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 113; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_SP; mov r8d, 8; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, RV_T2; mov rsi, 1000; call rv_li
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T2; call rv_r
    mov edi, RV_T2; mov rsi, 1000000; call rv_li
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_T1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_ARG(a0=idx) -> a0=argv[idx] or ""
.Lrvh_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lrvh_fs_raw
    lea rdi, [rip + .Lrv_empty_s]; xor esi, esi; call rv_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i # argc
    mov edi, 5; mov esi, RV_A0; mov edx, RV_T1; call rv_emit_b_long; push rax
    mov edi, 0x03; mov esi, 3; mov edx, RV_T2; mov ecx, RV_T0; mov r8d, 8; call rv_i   # argv
    mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 3; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_A0; call rv_r
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fs_raw:
    mov edi, 3; call riscv_emit_fs_helpers

.Lrvh_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lrvh_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 40; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # s1 = cmd
    # clone(SIGCHLD=17, 0, 0, 0, 0)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 17; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A4; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 220; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [1] err
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [2] parent
    # child: argv at [sp+0..24] = {"/bin/sh", "-c", cmd, NULL}
    lea rdi, [rip + .Lrv_s_sh]; mov esi, 7; call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_A0; mov r8d, 0; call rv_s
    lea rdi, [rip + .Lrv_s_dashc]; mov esi, 2; call rv_add_rodata
    mov edi, RV_T0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_T0; mov r8d, 8; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 16; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_ZERO; mov r8d, 24; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 221; call rv_i # execve
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 127; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [2]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 260; call rv_i # wait4
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x03; mov esi, 2; mov edx, RV_A0; mov ecx, RV_SP; xor r8d, r8d; call rv_i # lw a0, 0(sp)
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i   # srli a0, a0, 8
    mov edi, 0x13; mov esi, 7; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0xFF; call rv_i
    call rv_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [1]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -1; call rv_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 40; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_done:
    # Safety checks and mmap failures share one Linux stderr/exit_group
    # path. No return through a partially initialized descriptor.
    bt rbx, HELPER_STR_ALLOC; jnc .Lrvh_cleanup
    mov edi, dword ptr [rbp - 4]; call riscv_patch_exits
    lea rdi, [rip + .Lrv_alloc_ovf]; mov esi, 32; call rv_add_rodata
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    RV64_ADDI RV_A2, RV_ZERO, 32
    call rv_emit_j_ph; push rax
    mov edi, dword ptr [rbp - 8]; call riscv_patch_exits
    lea rdi, [rip + .Lrv_alloc_fail]; mov esi, 25; call rv_add_rodata
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    RV64_ADDI RV_A2, RV_ZERO, 25
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV64_ADDI RV_A0, RV_ZERO, 2
    RV64_ADDI RV_A7, RV_ZERO, 64
    mov edi, 0x00000073; call rv_emit32
    RV64_ADDI RV_A0, RV_ZERO, 101
    RV64_ADDI RV_A7, RV_ZERO, 94
    mov edi, 0x00000073; call rv_emit32
.Lrvh_cleanup:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

SEC_RODATA
.Lrv_size_log: .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3
.Lrv_main:     .asciz "main"
.Lrv_empty_s:  .asciz ""
.Lrv_s_sh:     .asciz "/bin/sh"
.Lrv_s_dashc:  .asciz "-c"
.Lrv_no_main:  .asciz "error: no 'main' function found in program\n"
.Lrv_s_true:   .ascii "true"
.Lrv_alloc_ovf:  .ascii "error: allocation size overflow\n"
.Lrv_alloc_fail: .ascii "error: allocation failed\n"
.Lrv_bad_int:  .ascii "invalid integer"
.Lrv_int_ovf:  .ascii "integer overflow"
.Lrv_s_false:  .ascii "false"
.Lrv_s_panic:  .ascii "error: panic: "
.Lrv_s_assert: .ascii "assertion failed"
.Lrv_t_ovf:    .ascii "error: integer overflow\n"
.Lrv_t_idx:    .ascii "error: index out of bounds\n"
.Lrv_t_div:    .ascii "error: division by zero\n"
.Lrv_t_shf:    .ascii "error: shift amount out of range\n"
.Lrv_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for RISC-V\n"
.Lrv_jump_err: .asciz "error[E0501]: RISC-V jump exceeds the signed 21-bit range of jal\n"
.Lrva_s_nop:   .asciz "nop"
.Lrva_s_wfi:   .asciz "wfi"
.Lrva_s_ebrk:  .asciz "ebreak"
.Lrva_s_ecall: .asciz "ecall"
.Lrva_s_fence: .asciz "fence"
.Lrva_s_ret:   .asciz "ret"
SEC_RELRO
.p2align 3
.Lasm_rv_tab:
    .quad .Lrva_s_nop;   .long 0x00000013, 0
    .quad .Lrva_s_wfi;   .long 0x10500073, 0
    .quad .Lrva_s_ebrk;  .long 0x00100073, 0
    .quad .Lrva_s_ecall; .long 0x00000073, 0
    .quad .Lrva_s_fence; .long 0x0FF0000F, 0
    .quad .Lrva_s_ret;   .long 0x00008067, 0
    .quad 0, 0
