# compiler/backend/x86_64/modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

cg_expr_a_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
cg_expr_push:
    call cg_emit_expr
    mov edi, 0x50
    jmp emit_u8

# Mov rsi, rax; pop rdi
cg_expr_to_rsi:
    call cg_emit_expr
    mov edi, 0x5FC68948
    jmp emit_u32

cg_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp cg_emit_expr

cg_expr_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    jmp cg_emit_expr

cg_expr_r13:
    mov rdi, r13
    jmp cg_emit_expr

emit_push_rax:
    mov edi, 0x50
    jmp emit_u8

emit_mov_rdi_rax:
    mov edi, 0xC78948
    jmp emit_u24

emit_mov_rsi_rax:
    mov edi, 0xC68948
    jmp emit_u24

emit_mov_rdx_rax:
    mov edi, 0xC28948
    jmp emit_u24

# Mov [rbp + disp32], rax
emit_store_slot:
    mov edi, 0x858948
    jmp emit_u24

# Opcode, then r14d as its 32-bit operand
emit_op_r14:
    call emit_u8
    mov edi, r14d
    jmp emit_u32

emit_zero32:
    xor edi, edi
    jmp emit_u32

emit_jmp_op:
    mov edi, 0xE9
    jmp emit_u8

emit_je_op:
    mov edi, 0x840F
    jmp emit_u16

cg_lea_var_rdi:
    call cg_get_var_loc
    mov esi, eax
    mov edi, 7
    jmp cg_emit_lea_rbp

cg_lea_var_rsi:
    call cg_get_var_loc
    mov esi, eax
    mov edi, 6
    jmp cg_emit_lea_rbp

cg_lea_var_rdx:
    call cg_get_var_loc
    mov esi, eax
    mov edi, 2
    jmp cg_emit_lea_rbp

cg_jno_trap:
    mov edi, 0x71
    mov esi, 1
    jmp cg_emit_skip_trap

cg_helper_direct:
    xor esi, esi
    jmp emit_call_helper

cg_sym_loc:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    jmp cg_get_var_loc

emit_mov_ecx_op:
    mov edi, 185
    jmp emit_u8

emit_mov_edx_op:
    mov edi, 186
    jmp emit_u8

emit_and_eax_op:
    mov edi, 37
    jmp emit_u8

cg_first_arg_push:
    mov r13, qword ptr [r12 + NODE_OFF_A]
cg_expr_r13_push:
    call cg_expr_r13
    jmp emit_push_rax

# Mov rsi, rax; pop rdi
cg_args_to_rsi_rdi:
    call cg_expr_a_push
    call cg_expr_b
    mov edi, 0x5FC68948
    jmp emit_u32

cg_expr_a_to_rdi:
    call cg_expr_a
    jmp emit_mov_rdi_rax

cg_store_checked:
    call cg_set_loc
    jmp cg_jno_trap

emit_mov_edi_r14:
    mov edi, 0xBF
    jmp emit_op_r14
