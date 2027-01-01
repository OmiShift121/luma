# compiler/backend/x86_32/modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

x32_expr_a_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call x32_emit_expr
x32_push_eax:
    mov edi, 0x50
    jmp x32_u8

x32_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp x32_emit_expr

x32_jmp_to_r13:
    call x32_emit_jmp_ph
    mov edi, eax
    mov esi, r13d
    jmp x32_patch_rel32

x32_je:
    mov edi, 0x84
    jmp x32_emit_jcc_ph
