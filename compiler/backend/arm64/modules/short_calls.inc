# compiler/backend/arm64/modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

a64_word_b_eq:
    call a64_emit32
a64_b_eq:
    xor edi, edi
    jmp a64_emit_bcond_ph

a64_word_b_ne:
    call a64_emit32
a64_b_ne:
    mov edi, 1
    jmp a64_emit_bcond_ph

a64_word_b_hs:
    call a64_emit32
a64_b_hs:
    mov edi, 2
    jmp a64_emit_bcond_ph

a64_word_b_lo:
    call a64_emit32
a64_b_lo:
    mov edi, 3
    jmp a64_emit_bcond_ph

a64_word_b_mi:
    call a64_emit32
    mov edi, 4
    jmp a64_emit_bcond_ph

a64_word_b_hi:
    call a64_emit32
a64_b_hi:
    mov edi, 8
    jmp a64_emit_bcond_ph

a64_word_b_ls:
    call a64_emit32
a64_b_ls:
    mov edi, 9
    jmp a64_emit_bcond_ph

a64_word_b_ge:
    call a64_emit32
a64_b_ge:
    mov edi, 10
    jmp a64_emit_bcond_ph

a64_word_b_lt:
    call a64_emit32
a64_b_lt:
    mov edi, 11
    jmp a64_emit_bcond_ph

a64_word_b_gt:
    call a64_emit32
    mov edi, 12
    jmp a64_emit_bcond_ph

a64_word_b_le:
    call a64_emit32
a64_b_le:
    mov edi, 13
    jmp a64_emit_bcond_ph

a64_word_cbz_x0:
    call a64_emit32
a64_cbz_x0:
    xor edi, edi
    jmp a64_emit_cbz_ph

a64_word_cbz_x9:
    call a64_emit32
a64_cbz_x9:
    mov edi, 9
    jmp a64_emit_cbz_ph

a64_word_cbz_x10:
    call a64_emit32
    mov edi, 10
    jmp a64_emit_cbz_ph

a64_word_cbz_x12:
    call a64_emit32
a64_cbz_x12:
    mov edi, 12
    jmp a64_emit_cbz_ph

a64_word_cbz_x21:
    call a64_emit32
a64_cbz_x21:
    mov edi, 21
    jmp a64_emit_cbz_ph

a64_cbnz_x0:
    xor edi, edi
    jmp a64_emit_cbnz_ph

a64_word_cbnz_x9:
    call a64_emit32
a64_cbnz_x9:
    mov edi, 9
    jmp a64_emit_cbnz_ph

a64_word_b:
    call a64_emit32
    jmp a64_emit_b_ph

# Second operand to x1, the first one from the stack to x0
a64_binary_args:
    call a64_emit_expr
    mov edi, 0xAA0003E1
    call a64_emit32
    xor edi, edi
    jmp a64_pop

a64_expr_a_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    jmp a64_push_x0

a64_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp a64_emit_expr

a64_expr_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    jmp a64_emit_expr

a64_expr_r13_push:
    mov rdi, r13
    call a64_emit_expr
    jmp a64_push_x0

# The branch at eax goes to r13d
a64_patch_b26_r13:
    mov edi, eax
    mov esi, r13d
    jmp a64_patch_b26

# The branch at eax goes to r13d
a64_patch_b19_r13:
    mov edi, eax
    mov esi, r13d
    jmp a64_patch_b19

# The branch at eax goes to r14d
a64_patch_b26_r14:
    mov edi, eax
    mov esi, r14d
    jmp a64_patch_b26

# The branch at eax goes to r14d
a64_patch_b19_r14:
    mov edi, eax
    mov esi, r14d
    jmp a64_patch_b19

# The branch at eax goes to r12d
a64_patch_b26_r12:
    mov edi, eax
    mov esi, r12d
    jmp a64_patch_b26

a64_ret:
    mov edi, 0xD65F03C0
    jmp a64_emit32

a64_adrp_x8:
    mov edi, 0x90000008
    jmp a64_emit32

a64_mov_x1_x0:
    mov edi, 0xAA0003E1
    jmp a64_emit32

a64_zero_x0:
    mov edi, 0xD2800000
    jmp a64_emit32

a64_mov_x0_x19:
    mov edi, 0xAA1303E0
    jmp a64_emit32

a64_mov_x0_x20:
    mov edi, 0xAA1403E0
    jmp a64_emit32

a64_blr_x8:
    mov edi, 0xD63F0100
    jmp a64_emit32

a64_close:
    mov edi, 57
    mov esi, 6
    jmp a64_emit_syscall_checked

a64_trap_ne:
    mov esi, 1
    jmp a64_emit_bcond_trap

a64_helper_direct:
    xor esi, esi
    jmp a64_emit_bl_helper

a64_ireg_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp a64_try_ireg

a64_lea_var_x1:
    mov esi, 1
    jmp a64_lea_var

a64_load_var_x1:
    mov esi, 1
    jmp a64_load_var

a64_lea_var_x2:
    mov esi, 2
    jmp a64_lea_var

a64_load_var_x2:
    mov esi, 2
    jmp a64_load_var

a64_lea_var_x3:
    mov esi, 3
    jmp a64_lea_var

a64_load_var_x3:
    mov esi, 3
    jmp a64_load_var

a64_pop_x1:
    mov edi, 1
    jmp a64_pop

a64_pop_x2:
    mov edi, 2
    jmp a64_pop

# Constant to x1, then strb w1, [x9], #1
a64_mov_imm_store:
    call a64_mov_imm64
    mov edi, 0x38001521
    jmp a64_emit32

a64_bl_to:
    mov edi, 0x94000000
    call a64_emit32
    mov edi, ebx
    mov esi, r12d
    jmp a64_patch_b26

a64_word_b_to_r13:
    call a64_word_b
    jmp a64_patch_b26_r13

# System call, then a branch for a negative result
a64_syscall_or:
    call a64_emit_syscall_checked
    mov edi, 0xF100001F
    jmp a64_word_b_lt

a64_args_to_x1_x0:
    call a64_expr_a_push
    call a64_expr_b
    call a64_mov_x1_x0
    xor edi, edi
    jmp a64_pop

a64_sym_r13_push:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    jmp a64_expr_r13_push

# X0 = AT_FDCWD
a64_at_cwd:
    xor edi, edi
    mov rsi, -100
    jmp a64_mov_imm64

a64_patch_b19_here:
    mov rsi, qword ptr [rip + g_code_len]
    jmp a64_patch_b19

a64_patch_b26_here:
    mov rsi, qword ptr [rip + g_code_len]
    jmp a64_patch_b26

a64_mov_x2_x0:
    mov edi, 0xAA0003E2
    jmp a64_emit32
