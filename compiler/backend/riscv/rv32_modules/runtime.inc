# compiler/backend/riscv/rv32_modules/runtime.inc — RV32IM Linux runtime helpers & rodata
# --- RV32IM Runtime Helpers (Linux RV32 syscalls: write=64, exit_group=94) ---
r32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    bt rbx, HELPER_SB_APPEND; jc 1f
    bt rbx, HELPER_STR_CONCAT; jnc 2f
1:  bts rbx, HELPER_STR_LEN
    jmp 3f
2:  test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jnz 3f
    bt rbx, HELPER_SB_TO_STR; jc 3f
    bt rbx, HELPER_STR_SLICE; jc 3f
    bt rbx, HELPER_STR_TRIM; jc 3f
    bt rbx, HELPER_I64_TO_STR; jnc 4f
3:  bts rbx, HELPER_STR_ALLOC
4:  mov qword ptr [rip + g_used_helpers], rbx
    call r32_emit_strings

    test ebx, HBIT_STR_STARTS | HBIT_STR_ENDS
    jz 1f
    call riscv_emit_str_affixes
1:
    # HELPER_PRINT_STR(a0=cstr)
    bt rbx, HELPER_PRINT_STR; jnc .Lr32h_nl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A1; mov r9d, R32_A2; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T1; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_NL()
.Lr32h_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lr32h_i32
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, 10; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_SP; mov ecx, R32_T0; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 16; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_I64 (signed 32-bit decimal)
.Lr32h_i32:
    bt rbx, HELPER_PRINT_I64; jnc .Lr32h_u32
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T3; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T4; xor ecx, ecx; mov r8d, 10; call r32_i
    mov edi, 5; mov esi, R32_A0; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_T3; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A0; mov r8d, R32_ZERO; mov r9d, R32_A0; call r32_r
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r # divu
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r # remu
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; mov ecx, R32_T1; mov r8d, 48; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, -1; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A1; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0; mov esi, R32_T3; mov edx, R32_ZERO; mov ecx, 16; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; xor ecx, ecx; mov r8d, 45; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, -1; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A1; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A2; mov r8d, R32_A2; mov r9d, R32_A1; call r32_r
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_U64 (unsigned 32-bit decimal)
.Lr32h_u32:
    bt rbx, HELPER_PRINT_U64; jnc .Lr32h_bool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T4; xor ecx, ecx; mov r8d, 10; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T0; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T4; call r32_r
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; mov ecx, R32_T1; mov r8d, 48; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, -1; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_A1; mov ecx, R32_T1; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long
    mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_A2; mov r8d, R32_A2; mov r9d, R32_A1; call r32_r
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 32; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PRINT_BOOL
.Lr32h_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lr32h_panic
    lea rdi, [rip + .Lr32_s_true];  mov esi, 4; call r32_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lr32_s_false]; mov esi, 5; call r32_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; mov r13, rax
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 4; call r32_i
    call r32_emit_j_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r15d; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 5; call r32_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x00008067; call r32_emit32

    # HELPER_PANIC(a0=msg)
.Lr32h_panic:
    bt rbx, HELPER_PANIC; jnc .Lr32h_trap
    lea rdi, [rip + .Lr32_s_panic]; mov esi, 14; call r32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_S1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 14; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_S1; mov r9d, R32_A2; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T1; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_A2; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_S1; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -16; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, 10; call r32_i
    mov edi, 0x23; mov esi, 0; mov edx, R32_SP; mov ecx, R32_T0; xor r8d, r8d; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 101; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32

    # HELPER_TRAP(a0=packed_code) -> stderr + exit 101
.Lr32h_trap:
    bt rbx, HELPER_TRAP; jnc .Lr32h_streq
    lea rdi, [rip + .Lr32_t_ovf]; mov esi, 24; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_idx]; mov esi, 27; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_div]; mov esi, 24; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_shf]; mov esi, 33; call r32_add_rodata; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 0x13; mov esi, 5; mov edx, R32_T0; mov ecx, R32_A0; mov r8d, 30; call r32_i
    mov edi, 0x13; mov esi, 7; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 3; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0; mov esi, R32_T0; mov edx, R32_ZERO; call r32_emit_b_long; push rax
    mov edi, 0; mov esi, R32_T0; mov edx, R32_T1;   call r32_emit_b_long; push rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_T1; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0; mov esi, R32_T0; mov edx, R32_T1;   call r32_emit_b_long; push rax
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 33; call r32_i
    call r32_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 24; call r32_i
    call r32_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 27; call r32_i
    call r32_emit_j_ph; mov r13, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; mov r8d, 24; call r32_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    add rsp, 32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 2; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 64; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 101; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32

    # HELPER_STR_EQ(a0=s1, a1=s2) -> a0
.Lr32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lr32h_slen
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, R32_T0; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0x03; mov esi, 4; mov edx, R32_T1; mov ecx, R32_A1; xor r8d, r8d; call r32_i
    mov edi, 1; mov esi, R32_T0; mov edx, R32_T1; mov ecx, 28; call r32_emit_b_short
    mov edi, 0; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, 16; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 1; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i
    mov edi, 0x00008067; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_STR_LEN(a0=s) -> a0
.Lr32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lr32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, 0x03; mov esi, 4; mov edx, R32_T2; mov ecx, R32_T1; xor r8d, r8d; call r32_i
    mov edi, 0; mov esi, R32_T2; mov edx, R32_ZERO; mov ecx, 12; call r32_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, R32_T0; mov ecx, R32_T0; mov r8d, 1; call r32_i
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_OS_ARGC
.Lr32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lr32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32

    # HELPER_OS_ARG(a0=idx) -> a0=argv[idx] or ""
.Lr32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lr32h_fs_raw
    lea rdi, [rip + .Lr32_empty_s]; xor esi, esi; call r32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 4; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; push rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    mov edi, 0x03; mov esi, 2; mov edx, R32_T1; mov ecx, R32_T0; xor r8d, r8d; call r32_i
    mov edi, 5; mov esi, R32_A0; mov edx, R32_T1; call r32_emit_b_long; push rax
    mov edi, 0x03; mov esi, 2; mov edx, R32_T2; mov ecx, R32_T0; mov r8d, 4; call r32_i
    mov edi, 0x13; mov esi, 1; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 2; call r32_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_A0; call r32_r
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d; call r32_i
    mov edi, 0x00008067; call r32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x00008067; call r32_emit32

.Lr32h_fs_raw:
    mov edi, 2; call riscv_emit_fs_helpers

    # RV32 Linux uses clock_nanosleep_time64 with two 64-bit timespec fields.
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lr32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    RV32_B 4, R32_ZERO, R32_A0, 8
    mov edi, 0x00008067; call r32_emit32
    RV32_ADDI R32_SP, R32_SP, -16
    RV32_ADDI R32_T0, R32_ZERO, 1000
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, R32_T1; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, R32_T2; mov r8d, R32_A0; mov r9d, R32_T0; call r32_r
    mov edi, R32_T0; mov esi, 1000000; call r32_li
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, R32_T2; mov r8d, R32_T2; mov r9d, R32_T0; call r32_r
    RV32_SW R32_T1, R32_SP, 0
    RV32_SW R32_ZERO, R32_SP, 4
    RV32_SW R32_T2, R32_SP, 8
    RV32_SW R32_ZERO, R32_SP, 12
    RV32_ADDI R32_A7, R32_ZERO, 407
    RV32_ADDI R32_A1, R32_ZERO, 0
    RV32_ADDI R32_A2, R32_SP, 0
    RV32_ADDI R32_A3, R32_SP, 0             # reuse request for remaining time
    RV32_ADDI R32_T0, R32_ZERO, -4          # -EINTR
    RV32_ADDI R32_A0, R32_ZERO, 1           # CLOCK_MONOTONIC
    mov edi, 0x00000073; call r32_emit32
    RV32_B 0, R32_A0, R32_T0, -8
    RV32_ADDI R32_SP, R32_SP, 16
    mov edi, 0x00008067; call r32_emit32

.Lr32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lr32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, -160; call r32_i
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_S1; mov r8d, 144; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_S1; mov ecx, R32_A0; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 17; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A3; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A4; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 220; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 4; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; push rax # [1] err
    mov edi, 1; mov esi, R32_A0; mov edx, R32_ZERO; call r32_emit_b_long; push rax # [2] parent
    lea rdi, [rip + .Lr32_s_sh]; mov esi, 7; call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_A0; mov r8d, 0; call r32_s
    lea rdi, [rip + .Lr32_s_dashc]; mov esi, 2; call r32_add_rodata
    mov edi, R32_T0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_T0; mov r8d, 4; call r32_s
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_S1; mov r8d, 8; call r32_s
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_ZERO; mov r8d, 12; call r32_s
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; xor ecx, ecx; xor r8d, r8d; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 221; call r32_i
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 127; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 94; call r32_i
    mov edi, 0x00000073; call r32_emit32
    # parent: waitid(P_PID=1, pid=a0, &siginfo=sp, WEXITED=4, NULL) (syscall 95 on RV32)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [2]
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A0; xor r8d, r8d; call r32_i # a1 = pid
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, 1; call r32_i     # a0 = P_PID
    mov edi, 0x13; xor esi, esi; mov edx, R32_A2; mov ecx, R32_SP; xor r8d, r8d; call r32_i # a2 = &siginfo
    mov edi, 0x13; xor esi, esi; mov edx, R32_A3; xor ecx, ecx; mov r8d, 4; call r32_i     # a3 = WEXITED
    mov edi, 0x13; xor esi, esi; mov edx, R32_A4; xor ecx, ecx; xor r8d, r8d; call r32_i   # a4 = NULL
    mov edi, 0x13; xor esi, esi; mov edx, R32_A7; xor ecx, ecx; mov r8d, 95; call r32_i    # SYS_waitid
    mov edi, 0x00000073; call r32_emit32
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_SP; mov r8d, 20; call r32_i   # lw a0, 20(sp) (si_status)
    call r32_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [1]
    mov edi, 0x13; xor esi, esi; mov edx, R32_A0; xor ecx, ecx; mov r8d, -1; call r32_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 0x03; mov esi, 2; mov edx, R32_S1; mov ecx, R32_SP; mov r8d, 144; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 160; call r32_i
    mov edi, 0x00008067; call r32_emit32

.Lr32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lr32_size_log: .byte 0, 2, 0, 2, 2, 0, 1, 2, 0, 1, 2, 2, 2, 2
.Lr32_ty_size:  .byte 0, 4, 1, 4, 4, 1, 2, 4, 1, 2, 4, 4, 4, 4
.Lr32_main:     .asciz "main"
.Lr32_empty_s:  .asciz ""
.Lr32_s_sh:     .asciz "/bin/sh"
.Lr32_s_dashc:  .asciz "-c"
.Lr32_no_main:  .asciz "error: no 'main' function found in program\n"
.Lr32_s_true:   .ascii "true"
.Lr32_s_false:  .ascii "false"
.Lr32_s_panic:  .ascii "error: panic: "
.Lr32_s_assert: .ascii "assertion failed"
.Lr32_t_ovf:    .ascii "error: integer overflow\n"
.Lr32_t_idx:    .ascii "error: index out of bounds\n"
.Lr32_t_div:    .ascii "error: division by zero\n"
.Lr32_t_shf:    .ascii "error: shift count out of bounds\n"
.Lr32_unsup:    .asciz "error[E0501]: builtin or feature not yet supported on --target riscv32\n"
.Lr32_asm_err:  .asciz "error[E0501]: unsupported instruction in inline asm() for riscv32\n  help / what you can do: supported RV32 instructions are nop, wfi, ebreak, ecall, fence, ret\n"

.Lasm_r32_nop:    .asciz "nop"
.Lasm_r32_wfi:    .asciz "wfi"
.Lasm_r32_ebreak: .asciz "ebreak"
.Lasm_r32_ecall:  .asciz "ecall"
.Lasm_r32_fence:  .asciz "fence"
.Lasm_r32_ret:    .asciz "ret"

SEC_RELRO
.p2align 3
.Lasm_r32_tab:
    .quad .Lasm_r32_nop,    0x00000013
    .quad .Lasm_r32_wfi,    0x10500073
    .quad .Lasm_r32_ebreak, 0x00100073
    .quad .Lasm_r32_ecall,  0x00000073
    .quad .Lasm_r32_fence,  0x0FF0000F
    .quad .Lasm_r32_ret,    0x00008067
    .quad 0, 0
