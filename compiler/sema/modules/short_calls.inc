# compiler/sema/modules/short_calls.inc - Calls with the arguments that occur most often
SEC_TEXT

sema_want_i64:
    mov esi, TY_I64
    jmp sema_coerce

sema_want_str:
    mov esi, TY_STR
    jmp sema_coerce

sema_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp sema_expr

sema_expr_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    jmp sema_expr

sema_temp_for:
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d
    jmp sema_alloc_temp_var

sema_r14_want_i64:
    mov rdi, r14
    jmp sema_want_i64

sema_r14_want_str:
    mov rdi, r14
    jmp sema_want_str
