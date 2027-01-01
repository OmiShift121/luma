# Freestanding GNU C output. Kbuild owns the ABI, instrumentation and object
# format. Emit from the checked AST before native optimizer transformations.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.macro KC_TEXT label
    lea rdi, [rip + \label]
    call kc_puts
.endm

SEC_BSS
.p2align 3
kc_current: .quad 0
kc_vmeta:   .quad 0

SEC_TEXT
.global kernel_c_emit
kernel_c_emit:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword ptr [rip + g_out_len], 0
    mov qword ptr [rip + kc_current], 0
    KC_TEXT .Ltypes
    call kc_expr_prelude

    # Emit prototypes first, including externs, for forward and recursive calls.
    xor r15d, r15d
.Lpass:
    xor ebx, ebx
.Lfunction:
    cmp qword ptr [rip + g_err_count], 0
    jne .Lfailed
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lend_pass
    mov r12, rbx
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    mov qword ptr [rip + kc_current], rax
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_GENERIC | FLAG_FN_CHECKED
    jnz .Lbad_fn
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Ldefined
    test r15d, r15d
    jnz .Lnext_fn
    KC_TEXT .Lextern
    jmp .Lsignature
.Ldefined:
    mov rdi, r12
    call eo_is_global
    test eax, eax
    jnz .Lsignature
    KC_TEXT .Lstatic
.Lsignature:
    mov edi, dword ptr [r12 + FN_OFF_RET_TYPE]
    call kc_type
    KC_TEXT .Lspace
    mov edi, ebx
    call kc_func
    KC_TEXT .Lopen
    mov r14, qword ptr [r13 + NODE_OFF_A]
    cmp r14, -1
    jne .Lparam
    KC_TEXT .Lvoid
    jmp .Lend_params
.Lcomma:
    KC_TEXT .Lsep
.Lparam:
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]
    cmp edi, TY_SLICE_BASE
    jb .Lscalar_param
    cmp edi, TY_ARRAY_BASE
    jae .Lbad_fn
    # Keep the C boundary scalar. An internal slice always originates in
    # a fixed array and carries its element count through every call.
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lbad_fn
    mov rdi, r12
    call eo_is_global
    test eax, eax
    jnz .Lbad_fn
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]
    cmp edi, TY_MSLICE_BASE
    jae 2f
    KC_TEXT .Lconst
2:  mov edi, dword ptr [r14 + NODE_OFF_TYPE]
    and edi, 15
    call kc_type
    KC_TEXT .Lstar
    test r15d, r15d
    jz 2f
    KC_TEXT .Lunused
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    call kc_var
2:  KC_TEXT .Lslice_size
    test r15d, r15d
    jz 1f
    KC_TEXT .Lunused
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    call kc_length_name
    jmp 1f
.Lscalar_param:
    call kc_type
    test r15d, r15d
    jz 1f
    KC_TEXT .Lunused
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    call kc_var
1:  movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    cmp r14, -1
    jne .Lcomma
.Lend_params:
    KC_TEXT .Lclose
    test r15d, r15d
    jnz .Lbody

    # Only C ABI symbols and entry-module exports retain their source names.
    # An asm label keeps even C keywords out of the generated identifier space.
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lsymbol
    mov rdi, r12
    call eo_is_global
    test eax, eax
    jnz .Lsymbol
    # A public function may itself be named lm_f1. Give private functions
    # assembler names that cannot be spelled by a Luma source identifier.
    KC_TEXT .Lasm_start
    KC_TEXT .Lprivate_name
    mov edi, ebx
    call kc_num
    jmp .Lend_symbol
.Lsymbol:
    KC_TEXT .Lasm_start
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    xor ecx, ecx
.Lcheck_name:
    cmp ecx, esi
    jae .Lname_ok
    mov al, byte ptr [rdi + rcx]
    cmp al, '_'; je 1f
    cmp al, '0'; jb .Lbad_fn
    cmp al, '9'; jbe 1f
    or al, 32
    cmp al, 'a'; jb .Lbad_fn
    cmp al, 'z'; ja .Lbad_fn
1:  inc ecx
    jmp .Lcheck_name
.Lname_ok:
    call kc_append
.Lend_symbol:
    KC_TEXT .Lasm_end
    KC_TEXT .Lsemi
    jmp .Lnext_fn
.Lbody:
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov qword ptr [rip + kc_vmeta], rax
    KC_TEXT .Lbrace
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call kc_stmt
    # Native functions return zero on fallthrough.
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_VOID
    je 1f
    KC_TEXT .Lzero_return
1:  KC_TEXT .Lendbrace
.Lnext_fn:
    inc rbx
    jmp .Lfunction
.Lend_pass:
    inc r15d
    cmp r15d, 2
    jb .Lpass
    xor eax, eax
    jmp .Ldone
.Lbad_fn:
    mov rdi, qword ptr [rip + kc_current]
    call kc_error
.Lfailed:
    mov qword ptr [rip + g_out_len], 0
    mov rax, -1
.Ldone:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Statement nodes share a NEXT link. Only a block walks its complete list.
kc_stmt:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    cmp rdi, qword ptr [rip + g_node_count]
    jae .Lbad_stmt
    mov qword ptr [rip + kc_current], rdi
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    SWITCH_SMALL eax
    CASE eax, NODE_BLOCK, .Lblock
    CASE eax, NODE_LET, .Llet
    CASE eax, NODE_INDEX_ASSIGN, .Lsimple
    CASE eax, NODE_ASSIGN, .Lsimple
    CASE eax, NODE_EXPR_STMT, .Lsimple
    CASE eax, NODE_IF, .Lif
    CASE eax, NODE_WHILE, .Lwhile
    CASE eax, NODE_FOR, .Lfor
    CASE eax, NODE_FOR_RANGE, .Lrange
    CASE eax, NODE_BREAK, .Lbreak
    CASE eax, NODE_CONTINUE, .Lcontinue
    SWITCH_END
    cmp eax, NODE_RETURN; jne .Lbad_stmt
    KC_TEXT .Lreturn_text
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lterminal
    call kc_value
    jmp .Lterminal
.Lbreak:
    KC_TEXT .Lbreak_text
    jmp .Lterminal
.Lcontinue:
    KC_TEXT .Lcontinue_text
    jmp .Lterminal
.Llet:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call kc_meta
    cmp al, TY_ARRAY_BASE
    jb .Lsimple
    cmp al, TY_ARRAY_BASE + 16
    jae .Lsimple
    mov rdi, r12
    mov esi, eax
    call kc_array_init
    jmp .Lterminal
.Lsimple:
    mov rdi, rbx
    call kc_simple
.Lterminal:
    KC_TEXT .Lsemi
    jmp .Lstmt_done
.Lblock:
    KC_TEXT .Lbrace
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lstmts:
    cmp r13, -1
    je .Lend_block
    cmp qword ptr [rip + g_err_count], 0
    jne .Lstmt_done
    mov rdi, r13
    call kc_stmt
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Lstmts
.Lend_block:
    KC_TEXT .Lendbrace
    jmp .Lstmt_done
.Lwhile:
    KC_TEXT .Lwhile_text
    jmp .Lcond
.Lif:
    KC_TEXT .Lif_text
.Lcond:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call kc_value
    KC_TEXT .Lclose
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call kc_stmt
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF
    jne .Lstmt_done
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Lstmt_done
    KC_TEXT .Lelse_text
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call kc_stmt
    jmp .Lstmt_done
.Lrange:
    # The upper bound has a private slot, evaluated once after the start.
    KC_TEXT .Lrange_text
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call kc_local_type
    KC_TEXT .Lsep
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call kc_var
    KC_TEXT .Lsep
    mov edi, dword ptr [r12 + NODE_OFF_D + 4]
    call kc_var
    lea rdi, [rip + .Lexclusive]
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    je 1f
    lea rdi, [rip + .Linclusive]
1:  call kc_puts
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call kc_value
    KC_TEXT .Lsep
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call kc_value
    KC_TEXT .Lclose
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call kc_stmt
    jmp .Lstmt_done
.Lfor:
    KC_TEXT .Lfor_text
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call kc_simple
    KC_TEXT .Lsemi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je 1f
    call kc_value
1:  KC_TEXT .Lsemi
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call kc_simple
    KC_TEXT .Lclose
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call kc_stmt
    jmp .Lstmt_done
.Lbad_stmt:
    mov rdi, rbx
    call kc_error
.Lstmt_done:
    pop r13
    pop r12
    pop rbx
    ret

# Declarations, assignments and expression statements, including for clauses.
kc_simple:
    cmp rdi, -1
    je 2f
    push rbx
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_INDEX_ASSIGN
    je .Lstore
    cmp eax, NODE_EXPR_STMT
    je .Lexpr_stmt
    cmp eax, NODE_ASSIGN
    je .Lassign
    cmp eax, NODE_LET
    jne .Lbad_simple
    mov edi, dword ptr [rbx + NODE_OFF_SYM]
    call kc_local_type
    KC_TEXT .Lunused
.Lassign:
    mov edi, dword ptr [rbx + NODE_OFF_SYM]
    call kc_var
    KC_TEXT .Leq
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    pop rbx
    jmp kc_value
.Lexpr_stmt:
    KC_TEXT .Ldiscard
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    pop rbx
    jmp kc_expr
.Lstore:
    pop rbx
    jmp kc_store
.Lbad_simple:
    pop rbx
    jmp kc_error
2:  ret

# kc_array_init(rdi = declaration, esi = full array type)
# Emit each element as a separate statement. C initializer lists do not
# specify evaluation order and an element may call a stateful function.
kc_array_init:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov r12, qword ptr [rdi + NODE_OFF_A]
    cmp r12, qword ptr [rip + g_node_count]
    jae .Lbad_init
    mov r13, r12
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lbad_init
    mov r14d, esi
    shr r14d, 16
    cmp r14d, dword ptr [r13 + NODE_OFF_EXTRA]
    jne .Lbad_init
    mov edi, esi
    and edi, 15
    call kc_type
    KC_TEXT .Lunused
    mov edi, ebx
    call kc_var
    KC_TEXT .Lbracket
    mov edi, r14d
    call kc_num
    KC_TEXT .Ldecl_end
    mov r12, qword ptr [r13 + NODE_OFF_A]
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jz .Lelements
    KC_TEXT .Lfill
    mov edi, ebx
    call kc_var
    KC_TEXT .Lsep
    mov rdi, r12
    call kc_value
    KC_TEXT .Lclose
    jmp .Larray_done
.Lelements:
    xor r15d, r15d
.Larray_next:
    cmp r12, qword ptr [rip + g_node_count]
    jae .Lbad_init
    mov edi, ebx
    call kc_var
    KC_TEXT .Lbracket
    mov edi, r15d
    call kc_num
    KC_TEXT .Lset
    mov rdi, r12
    call kc_value
    inc r15d
    cmp r15d, r14d
    jae .Larray_done
    KC_TEXT .Lsemi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    movsxd r12, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Larray_next
.Lbad_init:
    mov rdi, r12
    call kc_error
.Larray_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

kc_length_name:
    push rdi
    KC_TEXT .Llength
    pop rdi
    jmp kc_num

# kc_length(edi = variable id, rsi = node index). Keep the result a Luma
# i64 even on a target with 32-bit size_t.
.global kc_length
kc_length:
    push rdi
    call kc_meta
    pop rdi
    cmp al, TY_SLICE_BASE
    jb .Lbad_len
    cmp al, TY_ARRAY_BASE
    jb kc_length_name
    cmp al, TY_ARRAY_BASE + 16
    jae .Lbad_len
    shr eax, 16
    push rax
    KC_TEXT .Llong
    pop rdi
    jmp kc_num
.Lbad_len:
    mov rdi, rsi
    jmp kc_error

.global kc_meta
kc_meta:
    add rdi, qword ptr [rip + kc_vmeta]
    mov rcx, qword ptr [rip + g_var_meta]
    mov eax, dword ptr [rcx + rdi * 4]
    ret

kc_local_type:
    call kc_meta
    mov edi, eax
    test edi, edi
    jz .Ltype_error
.global kc_type
kc_type:
    cmp edi, TY_U64
    ja .Ltype_error
    cmp edi, TY_STR
    je .Ltype_error
    # Eight bytes per spelling, indexed by the scalar type id.
    lea rax, [rip + .Ltype_names]
    lea rdi, [rax + rdi * 8]
    jmp kc_puts
.Ltype_error:
    mov rdi, qword ptr [rip + kc_current]
    jmp kc_error

.global kc_var
kc_var:
    push rdi
    KC_TEXT .Lvar_name
    pop rdi
    jmp kc_num

.global kc_func
kc_func:
    push rdi
    KC_TEXT .Lfn_name
    pop rdi
    jmp kc_num

# Format the unsigned magnitude, including that of INT64_MIN.
.global kc_num
kc_num:
    sub rsp, 32
    mov rax, rdi
    test rax, rax
    jns 1f
    neg rax
1:  lea rsi, [rsp + 32]
    mov ecx, 10
2:  xor edx, edx
    div rcx
    add dl, '0'
    dec rsi
    mov byte ptr [rsi], dl
    test rax, rax
    jnz 2b
    test rdi, rdi
    jns 3f
    dec rsi
    mov byte ptr [rsi], '-'
3:  mov rdi, rsi
    lea rsi, [rsp + 32]
    sub rsi, rdi
    sub rsp, 8
    call kc_append
    add rsp, 40
    ret

.global kc_puts
kc_puts:
    push rdi
    call cstr_len
    mov rsi, rax
    pop rdi
kc_append:
    mov rax, qword ptr [rip + g_out_len]
    mov rcx, rsi
    add rsi, rax
    cmp rsi, OUT_BUF_CAP
    ja .Loverflow
    mov qword ptr [rip + g_out_len], rsi
    mov rsi, rdi
    mov rdi, qword ptr [rip + g_out_buf]
    add rdi, rax
    rep movsb
    ret
.Loverflow:
    cmp qword ptr [rip + g_err_count], 0
    jne 1f
    inc qword ptr [rip + g_err_count]
    mov edi, STDERR_FD
    lea rsi, [rip + .Lsize_error]
    jmp write_cstr
1:  ret

.global kc_error
kc_error:
    cmp qword ptr [rip + g_err_count], 0
    jne 3f
    xor eax, eax
    cmp rdi, qword ptr [rip + g_node_count]
    jae 1f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_TOK]
1:  xor edi, edi
    cmp rax, qword ptr [rip + g_tok_count]
    cmovb rdi, rax
    lea rsi, [rip + .Lcode]
    lea rdx, [rip + .Ltitle]
    lea rcx, [rip + .Lcause]
    lea r8, [rip + .Lhelp]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
3:  ret

SEC_RODATA
.Ltypes:
    .ascii "/* Generated by Luma for the target's freestanding C compiler. */\n"
    .ascii "typedef __INT8_TYPE__ lm_i8;\ntypedef __UINT8_TYPE__ lm_u8;\n"
    .ascii "typedef __INT16_TYPE__ lm_i16;\ntypedef __UINT16_TYPE__ lm_u16;\n"
    .ascii "typedef __INT32_TYPE__ lm_i32;\ntypedef __UINT32_TYPE__ lm_u32;\n"
    .ascii "typedef __INT64_TYPE__ lm_i64;\ntypedef __UINT64_TYPE__ lm_u64;\n"
    .ascii "typedef __UINTPTR_TYPE__ lm_ptr;\ntypedef _Bool lm_bool;\n"
    .ascii "#define LM_STRINGIFY_(x) #x\n#define LM_STRINGIFY(x) LM_STRINGIFY_(x)\n"
    .ascii "#define LM_PREFIX LM_STRINGIFY(__USER_LABEL_PREFIX__)\n"
    # Avoid incrementing a maximum inclusive bound, even on continue.
    .ascii "#define lm_tmp_range(T,V,E,OP,A,B) for (T V=(A), E=(B), lm_more##V=1; "
    .asciz "lm_more##V && V OP E; lm_more##V=(V<E), V+=lm_more##V)\n"
.Lrange_text:    .asciz "lm_tmp_range("
.Lexclusive:     .asciz ", <, "
.Linclusive:     .asciz ", <=, "
.Ltype_names:
.Lvoid: .ascii "void\0\0\0\0"
    .ascii "lm_i64\0\0"
    .ascii "lm_bool\0"
    .ascii "\0\0\0\0\0\0\0\0"
    .ascii "lm_ptr\0\0"
    .ascii "lm_i8\0\0\0"
    .ascii "lm_i16\0\0"
    .ascii "lm_i32\0\0"
    .ascii "lm_u8\0\0\0"
    .ascii "lm_u16\0\0"
    .ascii "lm_u32\0\0"
    .ascii "lm_u64\0\0"
.Lextern:        .asciz "extern "
.Lstatic:        .asciz "static __attribute__((unused)) "
.Lunused:        .asciz " __attribute__((unused)) "
.Lvar_name:      .asciz "lm_v"
.Lbracket:  .asciz "["
.Ldecl_end: .asciz "];\n"
.Lset:      .asciz "] = "
.Lfill:     .asciz "lm_tmp_fill("
.Llength:   .asciz "lm_n"
.Llong:     .asciz "(lm_i64)"
.Lconst:         .asciz "const "
.Lstar:          .asciz " *"
.Lslice_size:    .asciz ", lm_i64"
.Lfn_name:       .asciz "lm_f"
.Lprivate_name:  .asciz "lm.private."
.Lspace:         .asciz " "
.Lopen:          .asciz "("
.Lclose:         .asciz ")"
.Lzero_return:   .asciz "return 0;\n"
.Lsep:           .asciz ", "
.Lsemi:          .asciz ";\n"
.Lbrace:         .asciz "{\n"
.Lendbrace:      .asciz "}\n"
.Lasm_start:     .asciz " __asm__(LM_PREFIX \""
.Lasm_end:       .asciz "\")"
.Lif_text:       .asciz "if ("
.Lwhile_text:    .asciz "while ("
.Lfor_text:      .asciz "for ("
.Lelse_text:     .asciz "else "
.Lbreak_text:    .asciz "break"
.Lcontinue_text: .asciz "continue"
.Lreturn_text:   .asciz "return "
.Leq:            .asciz " = "
.Ldiscard:       .asciz "(void)"
.Lcode:          .asciz "E0501"
.Ltitle:         .asciz "unsupported code for linux-kernel-c"
.Lcause:         .asciz "this target supports scalar functions, local arrays and internal slice parameters"
.Lhelp:          .asciz "use integers and booleans at the C boundary and keep platform services behind extern \"C\" functions"
.Lsize_error:    .asciz "error[E0501]: generated C exceeds the output buffer for linux-kernel-c\n"
