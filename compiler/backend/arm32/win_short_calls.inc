# compiler/backend/arm32/win_short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

wa32_word_b_eq:
    call emit_word
    xor edi, edi
    jmp wa32_emit_b_ph

wa32_word_b_ne:
    call emit_word
wa32_b_ne:
    mov edi, 1
    jmp wa32_emit_b_ph

wa32_word_b_hs:
    call emit_word
    mov edi, 2
    jmp wa32_emit_b_ph

wa32_word_b_mi:
    call emit_word
    mov edi, 4
    jmp wa32_emit_b_ph

wa32_word_b_ge:
    call emit_word
    mov edi, 10
    jmp wa32_emit_b_ph

wa32_word_b_lt:
    call emit_word
    mov edi, 11
    jmp wa32_emit_b_ph

wa32_word_b_le:
    call emit_word
    mov edi, 13
    jmp wa32_emit_b_ph

wa32_word_b_al:
    call emit_word
wa32_b_al:
    mov edi, 14
    jmp wa32_emit_b_ph

wa32_zero_r1:
    mov edi, 1
wa32_movw_0:
    xor esi, esi
    jmp wa32_movw

wa32_movw_1:
    mov esi, 1
    jmp wa32_movw

wa32_trap_ne:
    mov esi, 1
    jmp wa32_emit_b_trap

wa32_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp wa32_emit_expr

wa32_patch_b_r13:
    mov edi, eax
    mov esi, r13d
    jmp wa32_patch_b
