# compiler/backend/riscv/modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

rv_j_to_r13:
    call rv_emit_j_ph
    mov edi, eax
    mov esi, r13d
    jmp rv_patch_j

rv_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp rv_emit_expr

# Compare with x0
rv_branch_zero:
    xor edx, edx
    jmp rv_emit_b_long
