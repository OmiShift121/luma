# compiler/backend/riscv/rv32_modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

# Compare with x0
r32_branch_zero:
    xor edx, edx
    jmp r32_emit_b_long

r32_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp r32_emit_expr
