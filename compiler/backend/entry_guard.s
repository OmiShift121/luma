# compiler/backend/entry_guard.s - Finds a base case that can run before the prologue
#
# Most calls of a recursive function end at once in `if (a <= b) { return c; }`.
# When a, b and c are i64 parameters or small constants, the backend can test
# and return before it saves any register. Tail calls jump past the prologue, so
# either they or the body must test again. The other form is
# `if (a > b) { ... } return c;`, which also returns c whenever a <= b.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_BSS
.p2align 3
# eg_op: TOK_EQ..TOK_GE. The left side is always an argument register.
# Each operand has a kind (1 = argument register number, 2 = constant) and a value.
# eg_if: the if statement, and which form it has (1 or 2, see entry_guard).
.global eg_op, eg_lhs, eg_rhs, eg_ret, eg_if
eg_op:      .quad 0
eg_lhs:     .quad 0, 0
eg_rhs:     .quad 0, 0
eg_ret:     .quad 0, 0
eg_if:      .quad 0, 0

SEC_TEXT

# entry_guard(rdi = function) -> eax = 1 or 2 and eg_* filled in, or 0.
# 1: the first if holds the return. 2: the return follows it.
.global entry_guard
entry_guard:
    push rbx
    push r12
    mov rbx, rdi
    cmp byte ptr [rbx + FN_OFF_SELF_REC], 0
    je .Leg_no
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_EXTERN
    jnz .Leg_no
    cmp dword ptr [rbx + FN_OFF_RET_TYPE], TY_I64
    jne .Leg_no
    mov eax, dword ptr [rbx + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rbx, rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]   # body
    call eg_node
    test rax, rax
    jz .Leg_no
    mov rdi, qword ptr [rax + NODE_OFF_A]   # first statement
    call eg_node
    test rax, rax
    jz .Leg_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IF
    jne .Leg_no
    cmp qword ptr [rax + NODE_OFF_C], -1    # no else
    jne .Leg_no
    mov r12, rax

    mov rdi, qword ptr [r12 + NODE_OFF_A]   # condition
    call eg_node
    test rax, rax
    jz .Leg_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    jne .Leg_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64
    jne .Leg_no
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    jb .Leg_no
    cmp ecx, TOK_GE
    ja .Leg_no
    mov qword ptr [rip + eg_op], rcx
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]
    lea rsi, [rip + eg_lhs]
    call eg_operand
    pop rax
    cmp qword ptr [rip + eg_lhs], 1
    jne .Leg_no
    mov rdi, qword ptr [rax + NODE_OFF_B]
    lea rsi, [rip + eg_rhs]
    call eg_operand
    cmp qword ptr [rip + eg_rhs], 0
    je .Leg_no

    mov rdi, qword ptr [r12 + NODE_OFF_B]   # the block of the if
    call eg_node
    test rax, rax
    jz .Leg_no
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call eg_return
    test eax, eax
    jnz .Leg_done
    movsxd rdi, dword ptr [r12 + NODE_OFF_NEXT]
    call eg_return
    test eax, eax
    jz .Leg_no
    mov rcx, qword ptr [rip + eg_op]        # returns when the condition is false
    lea rdx, [rip + .Leg_opposite]
    movzx ecx, byte ptr [rdx + rcx - TOK_EQ]
    mov qword ptr [rip + eg_op], rcx
    mov eax, 2
    jmp .Leg_done
.Leg_no:
    xor eax, eax
.Leg_done:
    mov qword ptr [rip + eg_if], r12
    mov qword ptr [rip + eg_if + 8], rax
    pop r12
    pop rbx
    ret

# rdi = index of a statement, rbx = function node -> eax = 1 when it is
# a simple `return c;`, with c in eg_ret
eg_return:
    call eg_node
    test rax, rax
    jz 9f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_RETURN
    jne 8f
    mov rdi, qword ptr [rax + NODE_OFF_A]
    lea rsi, [rip + eg_ret]
    call eg_operand
    xor eax, eax
    cmp qword ptr [rip + eg_ret], 0
    setne al
    ret
8:  xor eax, eax
9:  ret

SEC_RODATA
.Leg_opposite: .byte TOK_NEQ, TOK_EQ, TOK_GE, TOK_GT, TOK_LE, TOK_LT
SEC_TEXT

# rdi = node index -> rax = node, or 0 when there is none
eg_node:
    xor eax, eax
    cmp rdi, -1
    je 1f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
1:  ret

# rdi = node index, rsi = where to put kind and value, rbx = function node
eg_operand:
    mov qword ptr [rsi], 0
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_INT
    je 5f
    cmp eax, NODE_IDENT
    jne 9f
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_UNWRAP_OPT
    jnz 9f
    mov r8d, dword ptr [rdi + NODE_OFF_SYM]
    mov rax, qword ptr [rbx + NODE_OFF_A]   # parameters
    xor ecx, ecx                            # argument register
1:  cmp rax, -1
    je 9f
    cmp ecx, 6
    jae 9f
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    cmp edx, TY_F64
    je 9f                                   # floats use other registers
    cmp dword ptr [rax + NODE_OFF_SYM], r8d
    je 3f
    inc ecx
    movzx edx, dl
    cmp edx, TY_SLICE_BASE
    jb 2f
    cmp edx, TY_ARRAY_BASE
    jae 2f
    inc ecx                                 # a slice takes two
2:  movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
3:  cmp edx, TY_I64
    jne 9f
    mov qword ptr [rsi + 8], rcx
    mov qword ptr [rsi], 1
    ret
5:  mov rax, qword ptr [rdi + NODE_OFF_A]
    cmp rax, 127
    ja 9f
    mov qword ptr [rsi + 8], rax
    mov qword ptr [rsi], 2
9:  ret
