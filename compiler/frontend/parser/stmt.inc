# compiler/frontend/parser/stmt.inc — Blocks, assignments & statements
# parse_block(edi=flags) -> rax (NODE_BLOCK idx)
parse_block:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r12d, edi           # block flags (e.g., FLAG_UNSAFE)
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpb_err
    mov rbx, rax            # '{' tok idx

    mov r13, -1             # head
    mov r14, -1             # tail

.Lpb_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpb_close
    cmp eax, TOK_EOF
    je .Lpb_close

    call parse_stmt
    cmp rax, -1
    je .Lpb_sync
    cmp r13, -1
    jne .Lpb_tail
    mov r13, rax
    mov r14, rax
    jmp .Lpb_loop
.Lpb_tail:
    mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
    jmp .Lpb_loop
.Lpb_sync:
    call advance
    jmp .Lpb_loop

.Lpb_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect

    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpb_ret
.Lpb_err:
    mov rax, -1
.Lpb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# peek_tok_is_of(rdi=offset) -> eax (1 if token at p_pos+offset is IDENT "of")
peek_tok_is_of:
    mov rax, qword ptr [rip + p_pos]
    add rax, rdi
    cmp rax, qword ptr [rip + g_tok_count]
    jae .Lptio_no
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT
    jne .Lptio_no
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_of]
    jmp slice_eq_cstr
.Lptio_no:
    xor eax, eax
    ret

# is_assign_op(edi=tok_kind) -> eax (1 if `=`, a compound assignment, `++`, or `--`)
is_assign_op:
    cmp edi, TOK_ASSIGN;     je .Liao_yes
    cmp edi, TOK_PLUSPLUS;   je .Liao_yes
    cmp edi, TOK_MINUSMINUS; je .Liao_yes
    call compound_to_binop
    test eax, eax
    jz .Liao_no
.Liao_yes:
    mov eax, 1
    ret
.Liao_no:
    xor eax, eax
    ret

# compound_to_binop(edi=tok_kind) -> eax (binary operator token, or 0)
compound_to_binop:
    lea rcx, [rip + .Lcompound_tab]
.Lctb_loop:
    movzx eax, byte ptr [rcx]
    test eax, eax
    jz .Lctb_none
    cmp eax, edi
    je .Lctb_found
    add rcx, 2
    jmp .Lctb_loop
.Lctb_found:
    movzx eax, byte ptr [rcx + 1]
    ret
.Lctb_none:
    xor eax, eax
    ret

# parse_assign_or_update(edi=expect_semi) -> rax (NODE_ASSIGN idx)
# Handles: x = e, x += e, x -= e, x *= e, x /= e, x++, x--
parse_assign_or_update:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r14d, edi           # expect_semi flag
    call advance
    mov rbx, rax            # target ident tok idx
    call peek_kind
    mov r13d, eax           # op kind
    call advance            # consume op (=, +=, -=, *=, /=, ++, --)
    mov r12, rax            # op tok idx

    cmp r13d, TOK_ASSIGN
    je .Lpau_plain
    cmp r13d, TOK_PLUSPLUS
    je .Lpau_pp
    cmp r13d, TOK_MINUSMINUS
    je .Lpau_mm

    # Compound assignment (+=, -=, ..., <<=): desugar to ident = ident <op> rhs
    mov edi, r13d
    call compound_to_binop
    mov r13d, eax           # binary operator for the desugared expression
    call parse_expr
    cmp rax, -1
    je .Lpau_err
    push rax                # rhs node
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    mov rcx, rax            # lhs NODE_IDENT
    pop r8                  # rhs node
    mov r9d, r13d
.Lpau_mkbin:
    push rcx
    push r8
    push r9
    mov edi, NODE_BINARY
    mov esi, r12d
    call node_alloc
    pop r9
    pop r8
    pop rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r9d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov r12, rax            # final rhs
    jmp .Lpau_finish

.Lpau_pp:
    mov r13d, TOK_PLUS
    jmp .Lpau_incdec
.Lpau_mm:
    mov r13d, TOK_MINUS
.Lpau_incdec:
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    push rax                # lhs ident node
    mov edi, NODE_INT
    mov esi, r12d
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 1
    push rax                # rhs 1 node
    mov edi, NODE_BINARY
    mov esi, r12d
    call node_alloc
    pop r8                  # 1
    pop rcx                 # ident
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov r12, rax
    jmp .Lpau_finish

.Lpau_plain:
    call parse_expr
    cmp rax, -1
    je .Lpau_err
    mov r12, rax

.Lpau_finish:
    test r14d, r14d
    jz .Lpau_alloc
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
.Lpau_alloc:
    mov edi, NODE_ASSIGN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpau_ret
.Lpau_err:
    mov rax, -1
.Lpau_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# A cleanup must fall through to the next cleanup or to the pending exit.
parse_check_defer_control:
    cmp qword ptr [rip + p_in_defer], 0
    je 1f
    lea rcx, [rip + .Lerr_defer_control]
parse_defer_error:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_defer]
    lea r8, [rip + .Lerr_defer_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
1:  ret

# parse_stmt() -> rax (node idx or -1)
parse_stmt:
    cmp rsp, qword ptr [rip + g_block_floor]
    jb .Lp_too_deep
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    call peek_kind
    cmp eax, TOK_LET
    je .Lps_let
    cmp eax, TOK_CONST
    je .Lps_const
    cmp eax, TOK_UNSAFE
    je .Lps_unsafe
    cmp eax, TOK_RETURN
    je .Lps_return
    cmp eax, TOK_IF
    je .Lps_if
    cmp eax, TOK_WHILE
    je .Lps_while
    cmp eax, TOK_FOR
    je .Lps_for
    cmp eax, TOK_SWITCH
    je .Lps_switch
    cmp eax, TOK_TRY
    je .Lps_try
    cmp eax, TOK_BREAK
    je .Lps_break
    cmp eax, TOK_CONTINUE
    je .Lps_continue
    cmp eax, TOK_LBRACE
    je .Lps_block

    # Assignment / compound update: IDENT (= | += | -= | *= | /= | ++ | --)
    cmp eax, TOK_IDENT
    jne .Lps_expr
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    je .Lps_maybe_defer
    cmp eax, TOK_LBRACE
    je .Lps_maybe_defer
    mov edi, eax
    call is_assign_op
    test eax, eax
    jnz .Lps_assign
    jmp .Lps_expr

# Contextual keyword so existing identifiers and calls named defer still work.
.Lps_maybe_defer:
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_defer]
    call slice_eq_cstr
    test eax, eax
    jz .Lps_expr
    call parse_check_defer_control
    call advance
    mov rbx, rax
    inc qword ptr [rip + p_in_defer]
    call peek_kind
    cmp eax, TOK_LBRACE
    jne .Lps_defer_call
    mov edi, FLAG_DEFER
    call parse_block
    dec qword ptr [rip + p_in_defer]
    jmp .Lps_ret
.Lps_defer_call:
    call parse_expr
    dec qword ptr [rip + p_in_defer]
    cmp rax, -1
    je .Lps_err
    mov r12, rax
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_KIND]
    cmp eax, NODE_CALL
    je .Lps_defer_wrap
    cmp eax, NODE_CALL_IND
    je .Lps_defer_wrap
    cmp eax, NODE_METHOD
    je .Lps_defer_wrap
    lea rcx, [rip + .Lerr_defer_expr]
    call parse_defer_error
.Lps_defer_wrap:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_EXPR_STMT
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov r12, rax
    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_DEFER
    jmp .Lps_ret

# --- unsafe { ... } OR unsafe const/let ... ---
.Lps_unsafe:
    call advance            # consume 'unsafe'
    call peek_kind
    cmp eax, TOK_LBRACE
    je .Lps_unsafe_block
    cmp eax, TOK_CONST
    je .Lps_unsafe_const
    cmp eax, TOK_LET
    je .Lps_unsafe_let
    # Unexpected after unsafe
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_unsafe_body]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_unsafe_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lps_ret

.Lps_unsafe_block:
    mov edi, FLAG_UNSAFE
    call parse_block
    jmp .Lps_ret

.Lps_unsafe_const:
    call advance            # consume 'const'
    mov r12d, FLAG_UNSAFE | FLAG_CONST
    jmp .Lps_let_after_kw

.Lps_unsafe_let:
    mov r12d, FLAG_UNSAFE | FLAG_MUT
    jmp .Lps_let_common

.Lps_const:
    call advance            # consume 'const'
    mov r12d, FLAG_CONST    # immutable, safe by default
    jmp .Lps_let_after_kw

.Lps_let:
    mov r12d, FLAG_MUT      # mutable, safe by default (TypeScript style)
.Lps_let_common:
    call advance            # consume 'let'
    # Helpful error if old Rust-style `let mut <name>` is written (still allows `let mut = 1;`)
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lps_let_after_kw
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lps_let_after_kw
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_mut_old]
    call slice_eq_cstr
    test eax, eax
    jz .Lps_let_after_kw
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_old_mut]
    lea rcx, [rip + .Lerr_old_mut_cause]
    lea r8, [rip + .Lerr_old_mut_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    call advance            # skip 'mut' to continue cleanly
.Lps_let_after_kw:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lps_err
    mov rbx, rax            # var name tok

    # Optional ': type'
    mov r13d, TY_UNKNOWN
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lps_let_eq
    call advance
    call parse_type_name
    mov r13d, eax
.Lps_let_eq:
    mov edi, TOK_ASSIGN
    lea rsi, [rip + .Lerr_exp_assign]
    call expect
    call parse_expr
    cmp rax, -1
    je .Lps_err
    mov r14, rax            # init expr node
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect

    mov edi, NODE_LET
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov qword ptr [rdx + NODE_OFF_A], r14
    jmp .Lps_ret

# --- Assignment / Compound Update ---
.Lps_assign:
    mov edi, 1              # expect trailing ';'
    call parse_assign_or_update
    jmp .Lps_ret

# --- Return ---
.Lps_return:
    call parse_check_defer_control
    call advance
    mov rbx, rax            # 'return' tok
    mov r12, -1
    call peek_kind
    cmp eax, TOK_SEMI
    je .Lps_ret_semi
    call parse_expr
    mov r12, rax
.Lps_ret_semi:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_RETURN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lps_ret

# --- If / Else ---
.Lps_if:
    call advance
    mov rbx, rax            # 'if' tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax            # cond
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    mov r13, rax            # then block
    mov r14, -1             # else node
    call peek_kind
    cmp eax, TOK_ELSE
    jne .Lps_if_make
    call advance            # consume 'else'
    call peek_kind
    cmp eax, TOK_IF
    je .Lps_else_if
    xor edi, edi
    call parse_block
    mov r14, rax
    jmp .Lps_if_make
.Lps_else_if:
    call parse_stmt
    mov r14, rax
.Lps_if_make:
    mov edi, NODE_IF
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov qword ptr [rdx + NODE_OFF_C], r14
    jmp .Lps_ret

# --- While ---
.Lps_while:
    call advance
    mov rbx, rax            # 'while' tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax            # cond
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    mov r13, rax            # body
    mov edi, NODE_WHILE
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    jmp .Lps_ret

# --- For Loop: both `for (const|let i of start..[=]end | arr)` AND `for (init; cond; step)` ---
.Lps_for:
    call advance
    mov rbx, rax            # 'for' tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect

    # Detect for..of form: `(const | let) ident of ...`
    call peek_kind
    cmp eax, TOK_CONST
    je .Lpf_chk_of
    cmp eax, TOK_LET
    jne .Lpf_classic
.Lpf_chk_of:
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpf_classic
    mov edi, 2
    call peek_tok_is_of
    test eax, eax
    jnz .Lpf_range
    jmp .Lpf_classic

# Classic TS `for (init; cond; step) { ... }`
.Lpf_classic:
    # 1. Init (optional)
    mov r12, -1
    call peek_kind
    cmp eax, TOK_SEMI
    jne .Lpf_c_init
    call advance            # consume ';'
    jmp .Lpf_c_cond
.Lpf_c_init:
    call parse_stmt         # handles `let mut i = 0;` or `i = 0;` (consumes ';')
    mov r12, rax

.Lpf_c_cond:
    # 2. Condition (optional)
    mov r13, -1
    call peek_kind
    cmp eax, TOK_SEMI
    je .Lpf_c_cond_semi
    call parse_expr
    mov r13, rax
.Lpf_c_cond_semi:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect

    # 3. Step (optional, NO trailing semicolon)
    mov r14, -1
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpf_c_rparen
    cmp eax, TOK_IDENT
    jne .Lpf_c_step_expr
    mov edi, 1
    call peek_kind_n
    mov edi, eax
    call is_assign_op
    test eax, eax
    jz .Lpf_c_step_expr
    xor edi, edi            # expect_semi = 0
    call parse_assign_or_update
    mov r14, rax
    jmp .Lpf_c_rparen
.Lpf_c_step_expr:
    mov rax, qword ptr [rip + p_pos]
    push rax
    call parse_expr
    pop rsi
    push rax
    mov edi, NODE_EXPR_STMT
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov r14, rax

.Lpf_c_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    push rax                # body block
    mov edi, NODE_FOR
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov qword ptr [rdx + NODE_OFF_D], rcx
    jmp .Lps_ret

# Safe range / element loop: `for (const|let i of start..[=]end | arr) { ... }`
.Lpf_range:
    call peek_kind
    mov r12d, FLAG_CONST    # const = immutable
    cmp eax, TOK_LET
    jne 1f
    mov r12d, FLAG_MUT      # let = mutable
1:  call advance            # consume 'const' or 'let'
.Lpf_r_ident:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    mov rbx, rax            # loop variable ident tok idx
    call advance            # consume contextual 'of'

    call parse_expr
    mov r13, rax            # start expr (or the array for `for (let v of xs)`)

    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpf_each

    xor r14d, r14d          # 0 = exclusive (..), 1 = inclusive (..=)
    call peek_kind
    cmp eax, TOK_DOTDOT
    je .Lpf_r_range_ok
    cmp eax, TOK_DOTDOTEQ
    jne .Lpf_r_range_err
    mov r14d, 1
.Lpf_r_range_ok:
    call advance            # consume '..' or '..='
    jmp .Lpf_r_end_expr
.Lpf_r_range_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_range]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_range_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpf_r_end_expr:
    call parse_expr
    push rax                # end expr
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    push rax                # body block

    mov edi, NODE_FOR_RANGE
    mov esi, ebx            # var ident tok
    call node_alloc
    pop r8                  # body
    pop r9                  # end
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], r9
    mov qword ptr [rdx + NODE_OFF_C], r8
    jmp .Lps_ret

# `for (let v of xs) { ... }`
.Lpf_each:
    call advance            # ')'
    xor edi, edi
    call parse_block
    push rax
    mov edi, NODE_FOR_EACH
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], -1
    mov qword ptr [rdx + NODE_OFF_C], r8
    jmp .Lps_ret

# --- Break / Continue ---
.Lps_break:
    call parse_check_defer_control
    call advance
    mov rbx, rax
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_BREAK
    mov esi, ebx
    call node_alloc
    jmp .Lps_ret

.Lps_continue:
    call parse_check_defer_control
    call advance
    mov rbx, rax
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_CONTINUE
    mov esi, ebx
    call node_alloc
    jmp .Lps_ret

.Lps_block:
    xor edi, edi
    call parse_block
    jmp .Lps_ret

# --- Switch Statement: `switch (expr) { case pat: ... [default: ...] }` ---
.Lps_switch:
    call parse_switch
    jmp .Lps_ret

# --- Try/Catch Statement: `try { ... } catch (e) { ... }` ---
.Lps_try:
    call advance            # consume 'try'
    xor edi, edi
    call parse_block
    mov r12, rax            # try block
    mov edi, TOK_CATCH
    lea rsi, [rip + .Lerr_exp_catch]
    call expect
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lps_err
    mov rbx, rax            # catch var ident tok
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    mov r13, rax            # catch block
    mov edi, NODE_TRY
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov dword ptr [rdx + NODE_OFF_SYM], -1
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    jmp .Lps_ret

# --- Expression Statement ---
.Lps_expr:
    mov rbx, qword ptr [rip + p_pos]
    call parse_expr
    cmp rax, -1
    je .Lps_err
    mov r12, rax
    call peek_kind
    mov edi, eax
    call is_assign_op
    test eax, eax
    jz .Lps_expr_semi
    mov rax, r12
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX
    je .Lps_ia_start
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FIELD
    jne .Lps_bad_target

.Lps_ia_start:
    # `xs[i] = v` / `p.f = v`, compound `op=`, `++`, `--`
    push qword ptr [rax + NODE_OFF_KIND]    # remember NODE_INDEX vs NODE_FIELD
    call peek_kind
    mov r13d, eax
    call advance
    mov r14, rax            # operator token
    cmp r13d, TOK_ASSIGN
    je .Lps_ia_rhs
    cmp r13d, TOK_PLUSPLUS
    je .Lps_ia_incdec
    cmp r13d, TOK_MINUSMINUS
    je .Lps_ia_incdec
    mov edi, r13d
    call compound_to_binop
    mov r13d, eax
.Lps_ia_rhs:
    call parse_expr
    mov r14, rax
    jmp .Lps_ia_make
.Lps_ia_incdec:
    mov eax, TOK_PLUS
    cmp r13d, TOK_PLUSPLUS
    je .Lps_ia_op
    mov eax, TOK_MINUS
.Lps_ia_op:
    mov r13d, eax
    mov edi, NODE_INT
    mov esi, r14d
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 1
    mov r14, rax
.Lps_ia_make:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    pop r8                  # original lhs kind (NODE_INDEX or NODE_FIELD)
    mov rax, r12
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TOK]
    mov r12, qword ptr [rax + NODE_OFF_A]
    mov edi, NODE_INDEX_ASSIGN
    cmp r8d, NODE_FIELD
    jne 1f
    mov edi, NODE_FIELD_ASSIGN
1:  call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r14
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    jmp .Lps_ret

.Lps_bad_target:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_bad_target]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_bad_target_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lps_ret

.Lps_expr_semi:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_EXPR_STMT
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lps_ret

.Lps_err:
    mov rax, -1
.Lps_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

