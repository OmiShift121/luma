# compiler/backend/arm32/modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

a32_word_b_eq:
    call a32_emit32
a32_b_eq:
    xor edi, edi
    jmp a32_emit_b_ph

a32_word_b_ne:
    call a32_emit32
a32_b_ne:
    mov edi, 1
    jmp a32_emit_b_ph

a32_word_b_hs:
    call a32_emit32
a32_b_hs:
    mov edi, 2
    jmp a32_emit_b_ph

a32_word_b_mi:
    call a32_emit32
    mov edi, 4
    jmp a32_emit_b_ph

a32_word_b_ge:
    call a32_emit32
    mov edi, 10
    jmp a32_emit_b_ph

a32_word_b_le:
    call a32_emit32
    mov edi, 13
    jmp a32_emit_b_ph

a32_word_b_al:
    call a32_emit32
a32_b_al:
    mov edi, 14
    jmp a32_emit_b_ph

a32_patch_b_r13:
    mov edi, eax
    mov esi, r13d
    jmp a32_patch_b

a32_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp a32_emit_expr
