# compiler/frontend/parser.s - Recursive-Descent Luma Parser (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_BSS
.p2align 3
p_pos:      .quad 0         # current token index
p_items:    .quad 0, 0      # head and tail of top-level items (directives + functions) of all files
p_stmts:    .quad 0, 0      # head and tail of the main file's top-level script statements
p_mod:      .quad 0         # module being parsed
p_method_sid:   .quad 0     # active struct_id + 1 when parsing struct/impl methods (0 = none)
p_method_flags: .quad 0     # inherited flags (e.g. FLAG_EXPORT) for struct/impl methods
p_extra_head:   .quad 0     # extra top-level NODE_FN list emitted by struct/impl
p_extra_tail:   .quad 0
# Active generic type parameter scope (<T, U, ...>, up to 4)
p_tparam_cnt:   .quad 0
p_tparam_ptrs:  .space 32   # 4 x u64
p_tparam_lens:  .space 16   # 4 x u32
# Generic struct templates (up to 16) + concrete instantiation cache (up to 64)
# GStruct entry (256B = 1<<8):
#   0:name_ptr(8), 8:name_len(4), 12:def_tok(4), 16:ntparams(4), 20:fcount(4), 24:flags(4), 28:mod(4)
#   32:field_toks[16](64B), 96:field_tys[16](64B)
.global g_gstruct_count, g_call_targs, g_call_targ_cnt
g_gstruct_count:    .quad 0
g_gstructs:         .space 16 * 256
g_gstruct_inst_cnt: .quad 0
g_gstruct_insts:    .space 64 * 24      # { gsid(4), targs[4](16), sid(4) }
g_call_targ_cnt:    .quad 0
g_call_targs:       .space 256 * 24     # { ntargs(4), targs[4](16), pad(4) }
p_msg_buf:  .space 4200

SEC_TEXT

# peek_kind() -> eax (kind of token at p_pos)
peek_kind:
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    ret

# peek_kind_n(rdi=offset) -> eax
peek_kind_n:
    mov rax, qword ptr [rip + p_pos]
    add rax, rdi
    cmp rax, qword ptr [rip + g_tok_count]
    jae .Lpkn_eof
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    ret
.Lpkn_eof:
    xor eax, eax
    ret

# advance() -> eax (previous token index)
advance:
    mov rax, qword ptr [rip + p_pos]
    mov rcx, rax
    inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]
    jae .Ladv_ret
    mov qword ptr [rip + p_pos], rcx
.Ladv_ret:
    ret

# expect(edi=kind, rsi=expected_msg_cstr) -> eax (tok_idx or -1)
expect:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    call peek_kind
    cmp eax, ebx
    je .Lexp_ok
    # Emit rich E0002 diagnostic
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    mov rdx, r12
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d            # def_tok = 0
    push 0                  # used_fn = 0
    call diag_report_tok
    add rsp, 8
    mov eax, -1
    jmp .Lexp_ret
.Lexp_ok:
    call advance
.Lexp_ret:
    pop r12
    pop rbx
    ret

# type_from_slice(rdi=ptr, rsi=len) -> eax (type id, or -1 if not a type name)
.global type_from_slice
type_from_slice:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    lea rbx, [rip + .Lty_tab]
.Ltfs_loop:
    mov rdx, qword ptr [rbx]
    test rdx, rdx
    jz .Ltfs_none
    mov rdi, r12
    mov rsi, r13
    call slice_eq_cstr
    test eax, eax
    jnz .Ltfs_found
    add rbx, 16
    jmp .Ltfs_loop
.Ltfs_found:
    mov eax, dword ptr [rbx + 8]
    jmp .Ltfs_ret
.Ltfs_none:
    mov rdi, r12
    mov rsi, r13
    call enum_find
    cmp eax, -1
    je .Ltfs_try_struct
    add eax, TY_ENUM_BASE
    jmp .Ltfs_ret
.Ltfs_try_struct:
    mov rdi, r12
    mov rsi, r13
    call struct_find
    cmp eax, -1
    je .Ltfs_ret
    add eax, TY_STRUCT_BASE
.Ltfs_ret:
    pop r13
    pop r12
    pop rbx
    ret

# parse_type_name() -> eax (type id; TypeScript-style T, T[N], T[], readonly T[])
parse_type_name:
    push rbx
    push r12
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpt_fn_type
    cmp eax, TOK_READONLY
    je .Lpt_readonly
    cmp eax, TOK_IDENT
    jne .Lpt_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_result]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_result
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_vec
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_map
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_set
    # Active generic type parameter? (e.g. T -> TY_TPARAM_FLAG | idx)
    push rdi
    push rsi
    call p_tparam_find
    pop rsi
    pop rdi
    cmp eax, -1
    je 10f
    or eax, TY_TPARAM_FLAG
    jmp .Lpt_after_base
10: push rdi
    push rsi
    call type_from_slice
    pop rsi
    pop rdi
    cmp eax, -1
    jne .Lpt_after_base
    # Generic struct instantiation: Pair<i64, str>
    call gstruct_find
    cmp eax, -1
    jne .Lpt_gstruct
    dec qword ptr [rip + p_pos]     # point the diagnostic at the bad name
.Lpt_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_type_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
.Lpt_ret:
    pop r12
    pop rbx
    ret

# Check for trailing `?` (optional T?), `[]` (mutable slice), or `[N]` (fixed array)
.Lpt_after_base:
    mov ebx, eax
    call peek_kind
    cmp eax, TOK_QUESTION
    je .Lpt_opt
    cmp eax, TOK_LBRACKET
    jne .Lpt_ret_base
    call pt_check_elem
    call advance                    # consume '['
    call peek_kind
    cmp eax, TOK_RBRACKET
    jne .Lpt_arr_len
    call advance                    # consume ']'
    test ebx, TY_TPARAM_FLAG
    jz 1f
    lea eax, [rbx + 0x300]          # T[] generic placeholder
    jmp .Lpt_ret
1:  lea eax, [rbx + TY_MSLICE_BASE] # T[] = mutable slice
    jmp .Lpt_ret
.Lpt_opt:
    # Allow optional on scalars, type params, structs, enums, and closures (`Point?`, `((i64) => i64)?`)
    test ebx, TY_TPARAM_FLAG
    jnz 2f
    cmp ebx, TY_F64
    jbe 1f
    cmp ebx, TY_STRUCT_BASE
    jb 1f
    cmp ebx, TY_NULL
    jb 2f
1:  call pt_check_elem
2:  call advance                    # consume '?'
    test ebx, TY_TPARAM_FLAG
    jz 3f
    lea eax, [rbx + 0x400]          # T? generic placeholder
    jmp .Lpt_ret
3:  mov edi, ebx
    call ty_make_opt
    jmp .Lpt_ret
.Lpt_gstruct:
    # Pair<A, B> -> instantiate concrete struct TY_STRUCT_BASE + sid
    mov ebx, eax                    # gsid
    sub rsp, 32                     # [rsp+0..15] = targs[4]
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_gs_err
    xor r12d, r12d                  # ntargs
1:  cmp r12d, 4
    jae .Lpt_gs_err
    call parse_type_name
    mov dword ptr [rsp + r12 * 4], eax
    inc r12d
    call peek_kind
    cmp eax, TOK_COMMA
    jne 2f
    call advance
    jmp 1b
2:  call expect_gt
    mov edi, ebx
    mov rsi, rsp
    mov edx, r12d
    call gstruct_instantiate
    add rsp, 32
    cmp eax, -1
    je .Lpt_err
    jmp .Lpt_after_base
.Lpt_gs_err:
    add rsp, 32
    jmp .Lpt_err
.Lpt_fn_type:
    # Function / closure type: `(T1, T2) => R` or `() => R` (full 32-bit param/ret types incl. T/Struct?/Vec<Struct>)
    call advance                    # consume '('
    sub rsp, 32                     # [rsp+0..15] = u32 ptypes[4]
    xor ebx, ebx                    # nparams
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpt_ft_close
.Lpt_ft_loop:
    cmp ebx, 4
    jae .Lpt_ft_err
    call parse_type_name
    mov dword ptr [rsp + rbx * 4], eax
    inc ebx
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpt_ft_close
    call advance
    jmp .Lpt_ft_loop
.Lpt_ft_close:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    cmp eax, -1; je .Lpt_ft_err
    # Parenthesized type `(T)` (e.g. `((i64) => i64)?`) when 1 element and not followed by `=>`
    cmp ebx, 1
    jne 1f
    call peek_kind
    cmp eax, TOK_FAT_ARROW
    je 1f
    mov eax, dword ptr [rsp]
    add rsp, 32
    jmp .Lpt_after_base
1:  mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    cmp eax, -1; je .Lpt_ft_err
    call parse_type_name
    mov esi, eax                    # ret_ty
    mov edi, ebx                    # nparams
    mov rdx, rsp                    # &u32 ptypes
    call fntype_intern
    add rsp, 32
    cmp eax, -1
    je .Lpt_err
    jmp .Lpt_after_base
.Lpt_ft_err:
    add rsp, 32
    jmp .Lpt_err
.Lpt_result:
    # Result<T, E>
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax                    # ok_ty
    mov edi, TOK_COMMA
    lea rsi, [rip + .Lerr_exp_comma]
    call expect
    call parse_type_name
    mov r12d, eax                   # err_ty
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    mov edi, ebx
    mov esi, r12d
    call result_intern
    cmp eax, -1
    jne .Lpt_ret
    jmp .Lpt_err
.Lpt_vec:
    # Vec<T> (supports scalars, str, structs, enums, closures, optionals, Results, and generic T)
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax
    call pt_check_vec_elem
    call expect_gt
    test ebx, TY_TPARAM_FLAG
    jz 1f
    lea eax, [rbx + 0x100]          # Vec<T> generic placeholder
    jmp .Lpt_ret
1:  mov edi, ebx
    call ty_make_vec
    jmp .Lpt_ret

# pt_check_vec_elem(ebx=elem_ty): accepts scalars, str, type params, structs, enums, closures, T?, Result
pt_check_vec_elem:
    test ebx, TY_TPARAM_FLAG
    jnz 9f
    cmp ebx, TY_VOID; je 8f
    cmp ebx, TY_PTR;  je 8f
    cmp ebx, TY_F64;  jbe 9f
    cmp ebx, 65536;   jae 8f
    movzx eax, bl
    cmp eax, TY_OPT_BASE; jb 8f
    cmp eax, TY_NULL;     jb 9f
8:  jmp pt_check_elem
9:  ret
.Lpt_map:
    # Map<K, V> -> TY_MAP | (K << 16) | (V << 24)
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax
    call pt_check_elem
    mov r12d, ebx                   # K
    mov edi, TOK_COMMA
    lea rsi, [rip + .Lerr_exp_comma]
    call expect
    call parse_type_name
    mov ebx, eax
    call pt_check_elem              # V in ebx
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    shl r12d, 16
    shl ebx, 24
    mov eax, TY_MAP
    or eax, r12d
    or eax, ebx
    jmp .Lpt_ret
.Lpt_set:
    # Set<T> -> TY_SET | (T << 16)
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax
    call pt_check_elem
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    shl ebx, 16
    mov eax, TY_SET
    or eax, ebx
    jmp .Lpt_ret
.Lpt_ret_base:
    mov eax, ebx
    jmp .Lpt_ret

# `readonly T[]`
.Lpt_readonly:
    call advance                    # consume 'readonly'
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lpt_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call p_tparam_find
    pop rsi
    pop rdi
    cmp eax, -1
    je 10f
    or eax, TY_TPARAM_FLAG
    jmp 1f
10: call type_from_slice
    cmp eax, -1
    jne 1f
    dec qword ptr [rip + p_pos]
    jmp .Lpt_err
1:  mov ebx, eax
    call pt_check_elem
    mov edi, TOK_LBRACKET
    lea rsi, [rip + .Lerr_exp_lbrack]
    call expect
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    test ebx, TY_TPARAM_FLAG
    jz 2f
    lea eax, [rbx + 0x200]          # readonly T[] generic placeholder
    jmp .Lpt_ret
2:  lea eax, [rbx + TY_SLICE_BASE]  # readonly T[] = read-only slice
    jmp .Lpt_ret

# `T[N]` (after consuming `T` and `[`)
.Lpt_arr_len:
    call peek_kind
    cmp eax, TOK_INT
    jne .Lpt_len_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12, qword ptr [rax + TOK_OFF_IVAL]
    cmp r12, 1
    jl .Lpt_len_err_prev
    cmp r12, 65535
    jg .Lpt_len_err_prev
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov eax, r12d
    shl eax, 16
    lea ecx, [rbx + TY_ARRAY_BASE]
    or eax, ecx
    jmp .Lpt_ret
.Lpt_len_err_prev:
    dec qword ptr [rip + p_pos]
.Lpt_len_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_len]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_len_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    lea eax, [rbx + TY_ARRAY_BASE]
    or eax, 0x10000
    jmp .Lpt_ret

# pt_check_elem(ebx = element type): array/slice elements must be integers, bool or str
pt_check_elem:
    test ebx, TY_TPARAM_FLAG
    jnz 1f
    cmp ebx, TY_VOID
    je .Lpce_bad
    cmp ebx, TY_PTR
    je .Lpce_bad
    cmp ebx, TY_F64
    ja .Lpce_bad
1:  ret
.Lpce_bad:
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_elem]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_elem_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov ebx, TY_I64
    ret

# decode_string_tok(rdi=tok_idx) -> rax=decoded_ptr, rdx=decoded_len
decode_string_tok:
    push rbx
    push r12
    push r13
    push r14

    mov rbx, rdi
    shl rbx, TOK_SHIFT
    add rbx, qword ptr [rip + g_toks]
    mov r12, qword ptr [rbx + TOK_OFF_PTR]
    mov r13d, dword ptr [rbx + TOK_OFF_LEN]
    inc r12                 # skip opening ", `, or }
    sub r13, 2              # exclude opening + closing char
    mov eax, dword ptr [rbx + TOK_OFF_KIND]
    cmp eax, TOK_TPL_HEAD; je 1f
    cmp eax, TOK_TPL_MID;  jne 2f
1:  dec r13                 # exclude extra '$' before '{'
2:

    mov rdi, r13
    call str_pool_alloc
    mov r14, rax            # dst ptr

    xor ecx, ecx            # src idx
    xor edx, edx            # dst idx
.Lds_loop:
    cmp rcx, r13
    jae .Lds_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, 92                          # '\\'
    jne .Lds_store
    inc rcx
    cmp rcx, r13
    jae .Lds_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, 'n';  je .Lds_n
    cmp al, 'r';  je .Lds_r
    cmp al, 't';  je .Lds_t
    cmp al, '0';  je .Lds_0
    cmp al, 'b';  je .Lds_b
    cmp al, 'f';  je .Lds_f
    cmp al, 'v';  je .Lds_v
    cmp al, 'e';  je .Lds_e
    cmp al, 'x';  je .Lds_x
    jmp .Lds_store
.Lds_n: mov al, 10; jmp .Lds_store
.Lds_r: mov al, 13; jmp .Lds_store
.Lds_t: mov al, 9;  jmp .Lds_store
.Lds_0: xor al, al; jmp .Lds_store
.Lds_b: mov al, 8;  jmp .Lds_store
.Lds_f: mov al, 12; jmp .Lds_store
.Lds_v: mov al, 11; jmp .Lds_store
.Lds_e: mov al, 27; jmp .Lds_store
.Lds_x:
    lea r8, [rcx + 2]
    cmp r8, r13
    jae .Lds_store
    movzx r9d, byte ptr [r12 + rcx + 1]
    call .Lds_hex_nib
    test r10d, r10d
    js .Lds_store
    mov r11d, r10d
    movzx r9d, byte ptr [r12 + rcx + 2]
    call .Lds_hex_nib
    test r10d, r10d
    js .Lds_store
    shl r11d, 4
    or r11d, r10d
    mov eax, r11d
    add rcx, 2
.Lds_store:
    mov byte ptr [r14 + rdx], al
    inc rcx
    inc rdx
    jmp .Lds_loop
.Lds_hex_nib:
    mov r10d, -1
    cmp r9d, '0'; jb 1f
    cmp r9d, '9'; ja 2f
    lea r10d, [r9d - '0']; ret
2:  cmp r9d, 'a'; jb 3f
    cmp r9d, 'f'; ja 1f
    lea r10d, [r9d - 'a' + 10]; ret
3:  cmp r9d, 'A'; jb 1f
    cmp r9d, 'F'; ja 1f
    lea r10d, [r9d - 'A' + 10]
1:  ret
.Lds_done:
    mov byte ptr [r14 + rdx], 0
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parser_begin(): allocate the program root; each file is then added by parser_module
.global parser_begin
parser_begin:
    mov edi, NODE_PROGRAM
    xor esi, esi
    call node_alloc
    mov qword ptr [rip + g_root_node], rax
    mov rax, -1
    mov qword ptr [rip + p_items], rax
    mov qword ptr [rip + p_items + 8], rax
    mov qword ptr [rip + p_stmts], rax
    mov qword ptr [rip + p_stmts + 8], rax
    mov qword ptr [rip + p_method_sid], 0
    mov qword ptr [rip + p_method_flags], 0
    mov qword ptr [rip + p_extra_head], rax
    mov qword ptr [rip + p_extra_tail], rax
    mov qword ptr [rip + p_tparam_cnt], 0
    mov qword ptr [rip + g_gstruct_count], 0
    mov qword ptr [rip + g_gstruct_inst_cnt], 0
    mov qword ptr [rip + g_call_targ_cnt], 0
    mov qword ptr [rip + g_fntype_count], 0
    mov qword ptr [rip + g_capture_count], 0
    ret

# expect_gt(): consumes `>`, or splits `>>` (TOK_SHR) into two `>` tokens (C++11/Rust/TS style)
expect_gt:
    call peek_kind
    cmp eax, TOK_GT
    jne 1f
    jmp advance
1:  cmp eax, TOK_SHR
    jne 2f
    # Mutate current TOK_SHR in-place to TOK_GT (second `>` stays at p_pos for outer generic)
    mov rax, qword ptr [rip + p_pos]
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov dword ptr [rcx + TOK_OFF_KIND], TOK_GT
    mov dword ptr [rcx + TOK_OFF_LEN], 1
    inc qword ptr [rcx + TOK_OFF_PTR]
    inc dword ptr [rcx + TOK_OFF_COL]
    ret
2:  mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    jmp expect

# p_tparam_find(rdi=ptr, rsi=len) -> eax (0..3 or -1)
p_tparam_find:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13d, esi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + p_tparam_cnt]
    jae 2f
    lea rcx, [rip + p_tparam_ptrs]
    mov rdi, qword ptr [rcx + rbx * 8]
    lea rdx, [rip + p_tparam_lens]
    mov esi, dword ptr [rdx + rbx * 4]
    mov rdx, r12
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
    inc rbx
    jmp 1b
2:  mov eax, -1
    jmp 4f
3:  mov eax, ebx
4:  pop r13
    pop r12
    pop rbx
    ret

# p_parse_tparams() -> eax (count 1..4 or -1 on error): consumes `<T, U, ...>` into p_tparam_*
p_parse_tparams:
    push rbx
    push r12
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1; je .Lptp_err
    xor ebx, ebx
1:  cmp ebx, 4; jae .Lptp_err
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lptp_err
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    lea r8, [rip + p_tparam_ptrs]
    mov qword ptr [r8 + rbx * 8], rcx
    lea r8, [rip + p_tparam_lens]
    mov dword ptr [r8 + rbx * 4], edx
    inc ebx
    call peek_kind
    cmp eax, TOK_COMMA
    jne 2f
    call advance
    jmp 1b
2:  mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    cmp eax, -1; je .Lptp_err
    mov qword ptr [rip + p_tparam_cnt], rbx
    mov eax, ebx
    jmp .Lptp_ret
.Lptp_err:
    mov qword ptr [rip + p_tparam_cnt], 0
    mov eax, -1
.Lptp_ret:
    pop r12
    pop rbx
    ret

# gstruct_find(rdi=ptr, rsi=len) -> eax (gsid 0..15 or -1)
gstruct_find:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13d, esi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_gstruct_count]
    jae 2f
    mov rax, rbx
    shl rax, 8
    lea r8, [rip + g_gstructs]
    add r8, rax
    mov rdi, qword ptr [r8 + 0]
    mov esi, dword ptr [r8 + 8]
    mov rdx, r12
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
    inc rbx
    jmp 1b
2:  mov eax, -1
    jmp 4f
3:  mov eax, ebx
4:  pop r13
    pop r12
    pop rbx
    ret

# ty_subst_raw(edi=ty, rsi=targs_ptr) -> eax=concrete type
.global ty_subst_raw
ty_subst_raw:
    test edi, TY_TPARAM_FLAG
    jnz 1f
    # Also substitute generic closure types `(T) => U`
    cmp edi, TY_FN_BASE; jb 0f
    cmp edi, TY_NULL;    jae 0f
    mov eax, edi; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]; add rcx, rax
    test dword ptr [rcx + FNTYPE_OFF_FLAGS], 1
    jz 0f
    push rbx; push r12; push r13; push r14
    sub rsp, 32                             # [rsp+0..15] = concrete u32 ptypes[4]
    mov r12, rcx                            # generic FnType ptr
    mov r13, rsi                            # targs_ptr
    mov r14d, dword ptr [r12 + FNTYPE_OFF_NPARAMS]
    mov edi, dword ptr [r12 + FNTYPE_OFF_RET]
    mov rsi, r13
    call ty_subst_raw
    mov ebx, eax                            # concrete ret_ty
    xor ecx, ecx
.Ltsr_fn_pl:
    cmp ecx, r14d; jae .Ltsr_fn_int
    push rcx
    mov edi, dword ptr [r12 + FNTYPE_OFF_PTYPES + rcx * 4]
    mov rsi, r13
    call ty_subst_raw
    pop rcx
    mov dword ptr [rsp + rcx * 4], eax
    inc ecx
    jmp .Ltsr_fn_pl
.Ltsr_fn_int:
    mov edi, r14d
    mov esi, ebx
    mov rdx, rsp
    call fntype_intern
    add rsp, 32
    pop r14; pop r13; pop r12; pop rbx
    ret
0:  mov eax, edi
    ret
1:  mov eax, edi
    and eax, 3
    mov ecx, dword ptr [rsi + rax * 4]      # concrete T
    mov edx, edi
    shr edx, 8
    and edx, 15
    test edx, edx
    jnz 2f
    mov eax, ecx
    ret
2:  cmp edx, 1; jne 3f
    mov edi, ecx; jmp ty_make_vec
3:  cmp edx, 2; jne 4f
    lea eax, [rcx + TY_SLICE_BASE]; ret
4:  cmp edx, 3; jne 5f
    lea eax, [rcx + TY_MSLICE_BASE]; ret
5:  mov edi, ecx; jmp ty_make_opt

# gstruct_instantiate(edi=gsid, rsi=targs_ptr, edx=ntargs) -> eax (TY_STRUCT_BASE+sid or -1)
gstruct_instantiate:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov eax, edi
    mov qword ptr [rsp + 0], rax
    mov qword ptr [rsp + 8], rsi
    shl rax, 8
    lea rcx, [rip + g_gstructs]
    add rax, rcx
    mov qword ptr [rsp + 40], rax
    cmp edx, dword ptr [rax + 16]
    jne .Lgsi_err
    xor ebx, ebx
.Lgsi_cache:
    cmp rbx, qword ptr [rip + g_gstruct_inst_cnt]
    jae .Lgsi_new
    imul rcx, rbx, 24
    lea r8, [rip + g_gstruct_insts]
    add r8, rcx
    cmp dword ptr [r8 + 0], edi
    jne .Lgsi_cnext
    xor ecx, ecx
.Lgsi_ccmp:
    cmp ecx, edx
    jae .Lgsi_chit
    mov r9d, dword ptr [r8 + 4 + rcx * 4]
    cmp r9d, dword ptr [rsi + rcx * 4]
    jne .Lgsi_cnext
    inc ecx
    jmp .Lgsi_ccmp
.Lgsi_chit:
    mov eax, dword ptr [r8 + 20]
    add eax, TY_STRUCT_BASE
    jmp .Lgsi_ret
.Lgsi_cnext:
    inc rbx
    jmp .Lgsi_cache

.Lgsi_new:
    mov rbx, qword ptr [rip + g_struct_count]
    cmp rbx, STRUCT_MAX
    jae .Lgsi_err
    mov qword ptr [rsp + 32], rbx
    inc qword ptr [rip + g_struct_count]
    mov r12, qword ptr [rsp + 40]
    mov r13d, dword ptr [r12 + 8]
    lea edi, [r13d + 8]
    call str_pool_alloc
    mov r14, rax
    mov rdi, r14
    mov rsi, qword ptr [r12 + 0]
    mov ecx, r13d
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    mov eax, ebx
    mov ecx, 10
    xor edx, edx
    div ecx
    add al, '0'
    mov byte ptr [rdi], al
    add dl, '0'
    mov byte ptr [rdi + 1], dl
    lea r15d, [r13d + 3]
    mov rcx, rbx
    shl rcx, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    add rcx, rax
    mov qword ptr [rcx + STRUCT_OFF_NAME_PTR], r14
    mov dword ptr [rcx + STRUCT_OFF_NAME_LEN], r15d
    mov eax, dword ptr [r12 + 12]
    mov dword ptr [rcx + STRUCT_OFF_DEF_TOK], eax
    mov rax, qword ptr [rip + g_sfield_count]
    mov dword ptr [rcx + STRUCT_OFF_FSTART], eax
    mov eax, dword ptr [r12 + 20]
    mov dword ptr [rcx + STRUCT_OFF_FCOUNT], eax
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 1
    xor r13d, r13d
.Lgsi_floop:
    cmp r13d, dword ptr [r12 + 20]
    jae .Lgsi_fdone
    mov edi, dword ptr [r12 + 96 + r13 * 4]
    mov rsi, qword ptr [rsp + 8]
    call ty_subst_raw
    mov r14d, eax
    cmp r14d, TY_F64
    ja .Lgsi_fagg
    lea rax, [rip + g_ty_size]
    movzx ecx, byte ptr [rax + r14]
    mov edx, ecx
    jmp .Lgsi_fsize
.Lgsi_fagg:
    cmp r14d, TY_STRUCT_BASE
    jb .Lgsi_fother
    cmp r14d, TY_ENUM_BASE
    jae .Lgsi_fother
    lea eax, [r14d - TY_STRUCT_BASE]
    shl rax, STRUCT_SHIFT
    lea r8, [rip + g_structs]
    mov edx, dword ptr [r8 + rax + STRUCT_OFF_FLAGS]
    shr edx, 8
    and edx, 0xFF
    mov ecx, dword ptr [r8 + rax + STRUCT_OFF_SIZE]
    jmp .Lgsi_fsize
.Lgsi_fother:
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 1f
    mov eax, 8
1:  mov ecx, eax
    mov edx, 8
.Lgsi_fsize:
    test dword ptr [r12 + 24], FLAG_STRUCT_PACKED
    jz 2f
    mov edx, 1
2:  cmp rdx, qword ptr [rsp + 24]
    jbe 3f
    mov qword ptr [rsp + 24], rdx
3:  mov rax, qword ptr [rsp + 16]
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
    mov r15, rax
    add rax, rcx
    mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rip + g_sfield_count]
    cmp rax, SFIELD_MAX
    jae .Lgsi_err
    inc qword ptr [rip + g_sfield_count]
    shl rax, SFIELD_SHIFT
    lea rdx, [rip + g_sfields]
    add rax, rdx
    mov r8d, dword ptr [r12 + 32 + r13 * 4]
    mov r9, r8
    shl r9, TOK_SHIFT
    add r9, qword ptr [rip + g_toks]
    mov r10, qword ptr [r9 + TOK_OFF_PTR]
    mov r11d, dword ptr [r9 + TOK_OFF_LEN]
    mov qword ptr [rax + SFIELD_OFF_NAME_PTR], r10
    mov dword ptr [rax + SFIELD_OFF_NAME_LEN], r11d
    mov dword ptr [rax + SFIELD_OFF_OFFSET], r15d
    mov dword ptr [rax + SFIELD_OFF_TYPE], r14d
    mov dword ptr [rax + SFIELD_OFF_DEF_TOK], r8d
    mov r8d, dword ptr [rsp + 32]
    mov dword ptr [rax + SFIELD_OFF_STRUCT], r8d
    inc r13d
    jmp .Lgsi_floop
.Lgsi_fdone:
    mov rbx, qword ptr [rsp + 32]
    mov rcx, rbx
    shl rcx, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    add rcx, rax
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    test dword ptr [r12 + 24], FLAG_STRUCT_PACKED
    jnz 4f
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
4:  mov dword ptr [rcx + STRUCT_OFF_SIZE], eax
    mov r8d, dword ptr [r12 + 24]
    mov eax, edx
    shl eax, 8
    or r8d, eax
    mov eax, dword ptr [r12 + 28]
    shl eax, 16
    or r8d, eax
    mov dword ptr [rcx + STRUCT_OFF_FLAGS], r8d
    mov rcx, qword ptr [rip + g_gstruct_inst_cnt]
    cmp rcx, 64
    jae 5f
    inc qword ptr [rip + g_gstruct_inst_cnt]
    imul rcx, rcx, 24
    lea r8, [rip + g_gstruct_insts]
    add r8, rcx
    mov eax, dword ptr [rsp + 0]
    mov dword ptr [r8 + 0], eax
    mov rsi, qword ptr [rsp + 8]
    mov eax, dword ptr [rsi + 0];  mov dword ptr [r8 + 4], eax
    mov eax, dword ptr [rsi + 4];  mov dword ptr [r8 + 8], eax
    mov eax, dword ptr [rsi + 8];  mov dword ptr [r8 + 12], eax
    mov eax, dword ptr [rsi + 12]; mov dword ptr [r8 + 16], eax
    mov dword ptr [r8 + 20], ebx
5:  lea eax, [ebx + TY_STRUCT_BASE]
    jmp .Lgsi_ret
.Lgsi_err:
    mov eax, -1
.Lgsi_ret:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# p_is_generic_call() -> eax (1 if `<type, ...>(` starts at p_pos, 0 otherwise; no side effects)
p_is_generic_call:
    mov rcx, qword ptr [rip + p_pos]
    xor edx, edx
1:  cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_LT
    jne 2f
    inc edx
    jmp 8f
2:  cmp eax, TOK_GT
    jne 21f
    dec edx
    jz 7f
    js 9f
    jmp 8f
21: cmp eax, TOK_SHR
    jne 3f
    sub edx, 2
    jz 7f
    js 9f
    jmp 8f
3:  cmp eax, TOK_IDENT; je 8f
    cmp eax, TOK_READONLY; je 8f
    cmp eax, TOK_COMMA; je 8f
    cmp eax, TOK_LBRACKET; je 8f
    cmp eax, TOK_RBRACKET; je 8f
    cmp eax, TOK_INT; je 8f
    cmp eax, TOK_QUESTION; je 8f
    jmp 9f
7:  inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_LPAREN
    jne 9f
    mov eax, 1
    ret
8:  inc rcx
    jmp 1b
9:  xor eax, eax
    ret

# parser_module(edi=first token, esi=module id): parse one file's top-level items
# Lists kept in registers while parsing:
#   r12 = head of top-level items (-1 if empty), r13 = tail
#   r14 = head of top-level script statements (-1 if empty), r15 = tail
.global parser_module
parser_module:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov eax, edi
    mov qword ptr [rip + p_pos], rax
    mov eax, esi
    mov qword ptr [rip + p_mod], rax
    mov r12, qword ptr [rip + p_items]
    mov r13, qword ptr [rip + p_items + 8]
    mov r14, qword ptr [rip + p_stmts]
    mov r15, qword ptr [rip + p_stmts + 8]

.Ltop_loop:
    call peek_kind
    cmp eax, TOK_EOF
    je .Ltop_mod_done

    # Directive: @name or @name(arg), or `@packed [export] struct ...`
    cmp eax, TOK_AT
    je .Ltop_at

    cmp eax, TOK_IMPORT
    jne 1f
    call parse_import
    test eax, eax
    jz .Ltop_loop
    jmp .Ltop_sync
1:

    # Top-level enum / struct: [export] enum/struct Name { ... }
    cmp eax, TOK_ENUM
    je .Ltop_enum
    cmp eax, TOK_STRUCT
    je .Ltop_struct

    # Top-level `impl StructName { ... }` (contextual keyword)
    cmp eax, TOK_IDENT
    jne 10f
    mov edi, 1; call peek_kind_n
    cmp eax, TOK_IDENT; jne 10f
    mov edi, 2; call peek_kind_n
    cmp eax, TOK_LBRACE; jne 10f
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_impl]
    call slice_eq_cstr
    test eax, eax; jnz .Ltop_impl
10:
    # Function: [extern ["C"] | export ["C"]] [unsafe] fn ...
    cmp eax, TOK_FN
    je .Ltop_fn
    cmp eax, TOK_EXPORT
    jne 2f
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_ENUM
    je .Ltop_export_enum
    cmp eax, TOK_STRUCT
    je .Ltop_export_struct
    cmp eax, TOK_IDENT
    jne .Ltop_fn
    mov edi, 2; call peek_kind_n
    cmp eax, TOK_IDENT; jne .Ltop_fn
    mov edi, 3; call peek_kind_n
    cmp eax, TOK_LBRACE; jne .Ltop_fn
    mov rax, qword ptr [rip + p_pos]
    inc rax; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_impl]
    call slice_eq_cstr
    test eax, eax; jnz .Ltop_export_impl
    jmp .Ltop_fn
2:
    cmp eax, TOK_EXTERN
    je .Ltop_fn
    cmp eax, TOK_UNSAFE
    jne .Ltop_stmt
    # Check if next token is TOK_FN (otherwise unsafe let / unsafe { } script stmt)
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_FN
    je .Ltop_fn
    jmp .Ltop_stmt

.Ltop_at:
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Ltop_directive
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    push rax
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_packed]
    call slice_eq_cstr
    pop rcx
    test eax, eax
    jnz .Ltop_at_packed
    mov rdi, qword ptr [rcx + TOK_OFF_PTR]
    mov esi, dword ptr [rcx + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_test]
    call slice_eq_cstr
    test eax, eax
    jz .Ltop_directive
    call advance            # consume '@'
    call advance            # consume 'test'
    call parse_fn
    cmp rax, -1
    je .Ltop_sync
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    or dword ptr [rcx + NODE_OFF_FLAGS], FLAG_TEST
    jmp .Ltop_append_item
.Ltop_at_packed:
    call advance            # consume '@'
    call advance            # consume 'packed'
    mov qword ptr [rip + p_method_flags], 0
    call peek_kind
    cmp eax, TOK_EXPORT
    jne 3f
    call advance            # consume 'export'
    mov qword ptr [rip + p_method_flags], FLAG_EXPORT
3:  mov edi, FLAG_STRUCT_PACKED
    call parse_struct
    mov qword ptr [rip + p_method_flags], 0
    test eax, eax
    jz .Ltop_splice_extra
    jmp .Ltop_sync

.Ltop_export_enum:
    call advance            # consume 'export'
.Ltop_enum:
    call parse_enum
    test eax, eax
    jz .Ltop_loop
    jmp .Ltop_sync

.Ltop_export_struct:
    call advance            # consume 'export'
    mov qword ptr [rip + p_method_flags], FLAG_EXPORT
    jmp .Ltop_struct_go
.Ltop_struct:
    mov qword ptr [rip + p_method_flags], 0
.Ltop_struct_go:
    xor edi, edi
    call parse_struct
    mov qword ptr [rip + p_method_flags], 0
    test eax, eax
    jz .Ltop_splice_extra
    jmp .Ltop_sync

.Ltop_export_impl:
    call advance            # consume 'export'
    mov qword ptr [rip + p_method_flags], FLAG_EXPORT
    jmp .Ltop_impl_go
.Ltop_impl:
    mov qword ptr [rip + p_method_flags], 0
.Ltop_impl_go:
    call parse_impl
    mov qword ptr [rip + p_method_flags], 0
    test eax, eax
    jz .Ltop_splice_extra
    jmp .Ltop_sync

.Ltop_splice_extra:
    mov rax, qword ptr [rip + p_extra_head]
    cmp rax, -1
    je .Ltop_loop
    mov rdx, qword ptr [rip + p_extra_tail]
    mov qword ptr [rip + p_extra_head], -1
    mov qword ptr [rip + p_extra_tail], -1
    cmp r12, -1
    jne 1f
    mov r12, rax
    mov r13, rdx
    jmp .Ltop_loop
1:  mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rdx
    jmp .Ltop_loop

.Ltop_directive:
    call parse_directive
    jmp .Ltop_append_item

.Ltop_fn:
    call parse_fn
    jmp .Ltop_append_item

.Ltop_append_item:
    cmp rax, -1
    je .Ltop_sync
    cmp r12, -1
    jne .Ltop_ai_tail
    mov r12, rax
    mov r13, rax
    jmp .Ltop_loop
.Ltop_ai_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    jmp .Ltop_loop

.Ltop_stmt:
    cmp qword ptr [rip + p_mod], 0
    jne .Ltop_stmt_lib
    call parse_stmt
    cmp rax, -1
    je .Ltop_sync
    cmp r14, -1
    jne .Ltop_as_tail
    mov r14, rax
    mov r15, rax
    jmp .Ltop_loop
.Ltop_as_tail:
    mov rcx, r15
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r15, rax
    jmp .Ltop_loop

.Ltop_stmt_lib:
    push qword ptr [rip + p_pos]
    push qword ptr [rip + g_err_count]
    call parse_stmt
    pop rcx
    pop rdi
    cmp rax, -1
    je .Ltop_sync
    cmp rcx, qword ptr [rip + g_err_count]
    jne .Ltop_loop
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_lib_stmt]
    lea rcx, [rip + .Lerr_lib_stmt_cause]
    lea r8, [rip + .Lerr_lib_stmt_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Ltop_loop

.Ltop_sync:
    # Advance at least one token on error to guarantee termination
    call peek_kind
    cmp eax, TOK_EOF
    je .Ltop_mod_done
    call advance
    jmp .Ltop_loop

.Ltop_mod_done:
    mov qword ptr [rip + p_items], r12
    mov qword ptr [rip + p_items + 8], r13
    mov qword ptr [rip + p_stmts], r14
    mov qword ptr [rip + p_stmts + 8], r15
    jmp .Lpar_ret

# parser_finish() -> rax (0 ok, -1 on error): add the implicit main of a script and link the items
.global parser_finish
parser_finish:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, qword ptr [rip + p_items]
    mov r13, qword ptr [rip + p_items + 8]
    mov r14, qword ptr [rip + p_stmts]
    mov r15, qword ptr [rip + p_stmts + 8]

.Ltop_done:
    # If there were top-level script statements (r14 != -1), synthesize an implicit fn main()
    cmp r14, -1
    je .Ltop_finish

    # Synthesize a fake token for "main" at end of g_toks
    mov rbx, qword ptr [rip + g_tok_count]
    mov rcx, rbx
    inc rcx
    mov qword ptr [rip + g_tok_count], rcx
    mov rdx, rbx
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    mov dword ptr [rdx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rdx + TOK_OFF_LINE], 1
    mov dword ptr [rdx + TOK_OFF_COL], 1
    mov dword ptr [rdx + TOK_OFF_LEN], 4
    lea rax, [rip + .Lstr_main]
    mov qword ptr [rdx + TOK_OFF_PTR], rax
    mov qword ptr [rdx + TOK_OFF_IVAL], 0

    # Create NODE_BLOCK holding r14
    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov r15, rax            # body block idx

    # Create NODE_FN for implicit main()
    mov edi, NODE_FN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], -1      # no params
    mov qword ptr [rdx + NODE_OFF_B], r15     # body block
    mov qword ptr [rdx + NODE_OFF_C], TY_VOID # ret type
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0   # 0 params

    # Append synthetic main to top-level list
    cmp r12, -1
    jne .Ltop_add_main
    mov r12, rax
    jmp .Ltop_finish
.Ltop_add_main:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax

.Ltop_finish:
    mov rax, qword ptr [rip + g_root_node]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov qword ptr [rax + NODE_OFF_A], r12

    cmp qword ptr [rip + g_err_count], 0
    jne .Lpar_fail
    xor eax, eax
    jmp .Lpar_ret
.Lpar_fail:
    mov rax, -1
.Lpar_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_import() -> eax (0 ok, -1 on error):
#   import { a, b as c } from "./path";
#   import * as ns from "net";
#   import ns from "net";
parse_import:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call advance                            # 'import'
    mov r12, qword ptr [rip + g_imp_count]  # first entry of this import
    call peek_kind
    cmp eax, TOK_STAR
    je .Lpi_star
    cmp eax, TOK_IDENT
    je .Lpi_default
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpi_fail
    jmp .Lpi_name

# `import * as ns from "...";`
.Lpi_star:
    call advance                            # consume '*'
    mov edi, TOK_AS
    lea rsi, [rip + .Lerr_exp_as]
    call expect
    cmp eax, -1
    je .Lpi_fail
# `import ns from "...";`
.Lpi_default:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov r13d, eax                           # local namespace name tok
    mov rax, qword ptr [rip + g_imp_count]
    cmp rax, IMP_MAX
    jb 1f
    mov edi, TOK_EOF
    lea rsi, [rip + .Lerr_imp_max]
    call expect
    jmp .Lpi_fail
1:  shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    add rax, rcx
    mov rcx, qword ptr [rip + p_mod]
    mov dword ptr [rax + IMP_OFF_MOD], ecx
    mov dword ptr [rax + IMP_OFF_LOCAL], r13d
    mov dword ptr [rax + IMP_OFF_REMOTE], -1 # -1 = namespace import
    mov dword ptr [rax + IMP_OFF_FN], -1
    inc qword ptr [rip + g_imp_count]
    jmp .Lpi_after_spec

.Lpi_name:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpi_close
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov ebx, eax                            # imported name
    mov r13d, eax                           # local name
    call peek_kind
    cmp eax, TOK_AS
    jne 1f
    call advance
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov r13d, eax
1:  mov rax, qword ptr [rip + g_imp_count]
    cmp rax, IMP_MAX
    jb 1f
    mov edi, TOK_EOF
    lea rsi, [rip + .Lerr_imp_max]
    call expect
    jmp .Lpi_fail
1:
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    add rax, rcx
    mov rcx, qword ptr [rip + p_mod]
    mov dword ptr [rax + IMP_OFF_MOD], ecx
    mov dword ptr [rax + IMP_OFF_LOCAL], r13d
    mov dword ptr [rax + IMP_OFF_REMOTE], ebx
    mov dword ptr [rax + IMP_OFF_FN], -1
    inc qword ptr [rip + g_imp_count]
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpi_close
    call advance
    jmp .Lpi_name
.Lpi_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpi_fail
.Lpi_after_spec:
    call peek_kind                          # `from` is only a keyword here
    cmp eax, TOK_IDENT
    jne .Lpi_from
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_from]
    call slice_eq_cstr
    test eax, eax
    jz .Lpi_from
    call advance
    mov edi, TOK_STRING
    lea rsi, [rip + .Lerr_exp_path]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov r14d, eax                           # path token
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov rax, r14
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    inc rsi
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    sub edx, 2
    mov rdi, qword ptr [rip + p_mod]
    call mod_import
    test rax, rax
    js .Lpi_missing
    mov rcx, r12                            # every name of this import comes from that module
    shl rcx, IMP_SHIFT
    lea rdx, [rip + g_imp_tab]
    add rcx, rdx
    mov rdx, qword ptr [rip + g_imp_count]
    shl rdx, IMP_SHIFT
    lea r8, [rip + g_imp_tab]
    add rdx, r8
2:  cmp rcx, rdx
    jae 3f
    mov dword ptr [rcx + IMP_OFF_TARGET], eax
    add rcx, 1 << IMP_SHIFT
    jmp 2b
3:  xor eax, eax
    jmp .Lpi_ret
.Lpi_missing:
    mov qword ptr [rip + g_imp_count], r12
    lea rdi, [rip + p_msg_buf]
    lea rsi, [rip + .Lerr_mod_cause]
    mov rdx, qword ptr [rip + g_mod_last_path]
    call cstr_concat
    mov rdi, r14
    lea rsi, [rip + .Lerr_mod_code]
    lea rdx, [rip + .Lerr_mod_title]
    lea rcx, [rip + p_msg_buf]
    lea r8, [rip + .Lerr_mod_help]
    cmp qword ptr [rip + g_pkg_error], 0
    je 1f
    lea rdx, [rip + .Lerr_pkg_title]
    mov rcx, qword ptr [rip + g_mod_last_path]
    mov r8, qword ptr [rip + g_pkg_error]
1:
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    xor eax, eax
    jmp .Lpi_ret
.Lpi_from:
    mov edi, TOK_EOF                        # report "expected 'from'" at this token
    lea rsi, [rip + .Lerr_exp_from]
    call expect
.Lpi_fail:                                  # skip the rest of the import
    call peek_kind
    cmp eax, TOK_EOF
    je 1f
    call advance
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx + TOK_OFF_KIND], TOK_SEMI
    jne .Lpi_fail
1:  xor eax, eax
.Lpi_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parse_directive() -> rax (node idx)
parse_directive:
    push rbx
    push r12
    push r13
    call advance            # consume '@'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpd_err
    mov rbx, rax            # directive name tok idx
    mov r12, -1             # optional arg tok idx

    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpd_make
    call advance            # consume '('
    call advance            # consume arg token (string or ident)
    mov r12, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect

.Lpd_make:
    mov edi, NODE_DIRECTIVE
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpd_ret
.Lpd_err:
    mov rax, -1
.Lpd_ret:
    pop r13
    pop r12
    pop rbx
    ret

# parse_enum() -> eax (0 ok, -1 on error)
# Syntax: enum Name { Variant, Variant2(T0, T1), ... }
parse_enum:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24             # [rsp+0]=enum_id, [rsp+8]=vcount, [rsp+16]=max_fields

    call advance            # consume 'enum'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpe_err
    mov r12, rax            # enum name tok

    # Check duplicate enum name
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov rdi, r13
    mov rsi, r14
    call enum_find
    cmp eax, -1
    jne .Lpe_dup
    mov rdi, r13
    mov rsi, r14
    call struct_find
    cmp eax, -1
    jne .Lpe_dup

    mov rbx, qword ptr [rip + g_enum_count]
    cmp rbx, ENUM_MAX
    jae .Lpe_err
    mov qword ptr [rsp + 0], rbx
    mov qword ptr [rsp + 8], 0
    mov qword ptr [rsp + 16], 0

    mov r15, rbx
    shl r15, ENUM_SHIFT
    lea rax, [rip + g_enums]
    add r15, rax
    mov qword ptr [r15 + ENUM_OFF_NAME_PTR], r13
    mov dword ptr [r15 + ENUM_OFF_NAME_LEN], r14d
    mov dword ptr [r15 + ENUM_OFF_DEF_TOK], r12d
    mov rax, qword ptr [rip + g_evar_count]
    mov dword ptr [r15 + ENUM_OFF_VSTART], eax
    mov dword ptr [r15 + ENUM_OFF_VCOUNT], 0
    mov dword ptr [r15 + ENUM_OFF_MAX_FIELDS], 0
    mov rax, qword ptr [rip + p_mod]
    mov dword ptr [r15 + ENUM_OFF_MOD], eax
    inc qword ptr [rip + g_enum_count]

    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpe_err

.Lpe_vloop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpe_close
    cmp eax, TOK_EOF
    je .Lpe_close
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpe_err
    mov r12, rax            # variant name tok

    # Check duplicate variant name in this enum & variant limit (<= 64)
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov edi, dword ptr [rsp + 0]
    mov rsi, r13
    mov rdx, r14
    call enum_find_variant
    cmp eax, -1
    jne .Lpe_dup_var
    cmp qword ptr [rsp + 8], 64
    jae .Lpe_err
    mov rax, qword ptr [rip + g_evar_count]
    cmp rax, EVAR_MAX
    jae .Lpe_err

    # Populate EVAR entry
    mov rbx, rax
    inc qword ptr [rip + g_evar_count]
    shl rbx, EVAR_SHIFT
    lea rcx, [rip + g_evars]
    add rbx, rcx
    mov qword ptr [rbx + EVAR_OFF_NAME_PTR], r13
    mov dword ptr [rbx + EVAR_OFF_NAME_LEN], r14d
    mov eax, dword ptr [rsp + 8]
    mov dword ptr [rbx + EVAR_OFF_TAG], eax
    mov dword ptr [rbx + EVAR_OFF_NFIELDS], 0
    mov dword ptr [rbx + EVAR_OFF_FTYPES], 0
    mov dword ptr [rbx + EVAR_OFF_DEF_TOK], r12d
    mov eax, dword ptr [rsp + 0]
    mov dword ptr [rbx + EVAR_OFF_ENUM], eax
    inc qword ptr [rsp + 8]
    mov eax, dword ptr [rsp + 8]
    mov dword ptr [r15 + ENUM_OFF_VCOUNT], eax

    # Optional payload types: Variant(T0, T1, ...)
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpe_after_v
    call advance            # consume '('
    xor r13d, r13d          # field count (0..4)
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpe_v_rparen
.Lpe_floop:
    call parse_type_name
    mov r14d, eax
    # Payload fields must be 8-byte scalars (ints, floats, bool, str, or unit enums)
    cmp r14d, TY_VOID; je .Lpe_bad_field
    cmp r14d, TY_PTR; je .Lpe_bad_field
    cmp r14d, TY_F64; jbe .Lpe_field_ok
    cmp r14d, TY_ENUM_BASE; jb .Lpe_bad_field
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jz .Lpe_field_ok
.Lpe_bad_field:
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_field]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_field_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov r14d, TY_I64
.Lpe_field_ok:
    cmp r13d, 4
    jae .Lpe_too_many_fields
    mov byte ptr [rbx + EVAR_OFF_FTYPES + r13], r14b
    inc r13d
    jmp .Lpe_fnext
.Lpe_too_many_fields:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_maxf]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_field_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpe_fnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpe_v_rparen
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpe_v_rparen
    jmp .Lpe_floop
.Lpe_v_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov dword ptr [rbx + EVAR_OFF_NFIELDS], r13d
    cmp r13, qword ptr [rsp + 16]
    jbe .Lpe_after_v
    mov qword ptr [rsp + 16], r13
    mov dword ptr [r15 + ENUM_OFF_MAX_FIELDS], r13d

.Lpe_after_v:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpe_close
    call advance
    jmp .Lpe_vloop

.Lpe_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpe_err
    cmp qword ptr [rsp + 8], 0
    jne .Lpe_ok
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_empty]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_field_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpe_ok:
    xor eax, eax
    jmp .Lpe_ret

.Lpe_dup:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Lpe_err
.Lpe_dup_var:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_var]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpe_err:
    mov eax, -1
.Lpe_ret:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_struct(edi=flags: FLAG_STRUCT_PACKED or 0) -> eax (0 ok, -1 on error)
# Syntax: [@packed] [export] struct Name { field: Type, ... } (commas or semicolons accepted)
parse_struct:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    # [rsp+0]  = struct_id
    # [rsp+8]  = flags (packed bit)
    # [rsp+16] = cur_byte_offset
    # [rsp+24] = max_align
    # [rsp+32] = fcount

    mov eax, edi
    mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 1
    mov qword ptr [rsp + 32], 0

    mov edi, TOK_STRUCT
    lea rsi, [rip + .Lerr_exp_struct]
    call expect
    cmp eax, -1
    je .Lpst_err

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpst_err
    mov r12, rax            # struct name tok

    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov rdi, r13
    mov rsi, r14
    call struct_find
    cmp eax, -1
    jne .Lpst_dup
    mov rdi, r13
    mov rsi, r14
    call enum_find
    cmp eax, -1
    jne .Lpst_dup

    # Generic struct template: `struct Pair<A, B> { first: A, second: B }`
    call peek_kind
    cmp eax, TOK_LT
    je .Lpst_generic

    mov rbx, qword ptr [rip + g_struct_count]
    cmp rbx, STRUCT_MAX
    jae .Lpst_err
    mov qword ptr [rsp + 0], rbx

    mov r15, rbx
    shl r15, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    add r15, rax
    mov qword ptr [r15 + STRUCT_OFF_NAME_PTR], r13
    mov dword ptr [r15 + STRUCT_OFF_NAME_LEN], r14d
    mov dword ptr [r15 + STRUCT_OFF_DEF_TOK], r12d
    mov rax, qword ptr [rip + g_sfield_count]
    mov dword ptr [r15 + STRUCT_OFF_FSTART], eax
    mov dword ptr [r15 + STRUCT_OFF_FCOUNT], 0
    mov dword ptr [r15 + STRUCT_OFF_SIZE], 0
    mov dword ptr [r15 + STRUCT_OFF_FLAGS], 0
    inc qword ptr [rip + g_struct_count]

    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpst_err

.Lpst_floop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpst_close
    cmp eax, TOK_EOF
    je .Lpst_close
    cmp eax, TOK_FN
    je .Lpst_methods
    cmp eax, TOK_EXPORT
    je .Lpst_methods
    cmp eax, TOK_UNSAFE
    je .Lpst_methods

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpst_err
    mov r12, rax            # field name tok

    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov r14d, eax           # field type

    # Compute field size (ecx) and alignment (edx); reject void, ptr, slices, arrays, self
    cmp r14d, TY_VOID; je .Lpst_bad_field
    cmp r14d, TY_PTR;  je .Lpst_bad_field
    cmp r14d, TY_F64
    ja .Lpst_chk_agg
    lea rax, [rip + g_ty_size]
    movzx ecx, byte ptr [rax + r14]
    mov edx, ecx
    jmp .Lpst_size_ok
.Lpst_chk_agg:
    movzx eax, r14b
    cmp eax, TY_OPT_BASE
    jb .Lpst_bad_field
    cmp eax, TY_NULL
    jae .Lpst_bad_field
    cmp eax, TY_OPT_AGG
    jne 1f
    # Disallow self-recursive optional field `struct Node { next: Node? }` (infinite size)
    mov eax, r14d; shr eax, 16
    cmp eax, TY_STRUCT_BASE; jb .Lpst_f_enum
    cmp eax, TY_ENUM_BASE; jae .Lpst_f_enum
    sub eax, TY_STRUCT_BASE
    cmp rax, qword ptr [rsp + 0]
    je .Lpst_bad_field
    jmp .Lpst_f_enum
1:  cmp r14d, TY_STRUCT_BASE
    jb .Lpst_f_enum
    cmp r14d, TY_ENUM_BASE
    jae .Lpst_f_enum
    # Nested struct: disallow direct self-recursion (sid == current struct_id)
    mov eax, r14d
    sub eax, TY_STRUCT_BASE
    cmp rax, qword ptr [rsp + 0]
    je .Lpst_bad_field
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_FLAGS]
    shr edx, 8
    and edx, 0xFF           # inner alignment
    mov ecx, dword ptr [rcx + rax + STRUCT_OFF_SIZE]
    jmp .Lpst_size_ok
.Lpst_f_enum:
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 1f
    mov eax, 8              # unit enum = 8-byte i64 tag
1:  mov ecx, eax
    mov edx, 8
    jmp .Lpst_size_ok
.Lpst_bad_field:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_field]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_struct_field_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov r14d, TY_I64
    mov ecx, 8
    mov edx, 8

.Lpst_size_ok:
    # If @packed, alignment is 1
    test qword ptr [rsp + 8], FLAG_STRUCT_PACKED
    jz 2f
    mov edx, 1
2:  cmp rdx, qword ptr [rsp + 24]
    jbe 3f
    mov qword ptr [rsp + 24], rdx
3:  # Align current offset: off = (off + align - 1) & ~(align - 1)
    mov rax, qword ptr [rsp + 16]
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
    mov rbx, rax            # field byte offset
    add rax, rcx
    mov qword ptr [rsp + 16], rax

    # Check duplicate field name
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    push rcx
    push rbx
    mov edi, dword ptr [rsp + 16]           # struct_id ([rsp+0] + 2 pushes)
    mov rsi, r13
    mov edx, ecx
    call struct_find_field
    pop rbx
    pop rcx
    cmp eax, -1
    jne .Lpst_dup_field

    cmp qword ptr [rsp + 32], 64
    jae .Lpst_err
    mov rax, qword ptr [rip + g_sfield_count]
    cmp rax, SFIELD_MAX
    jae .Lpst_err
    inc qword ptr [rip + g_sfield_count]
    shl rax, SFIELD_SHIFT
    lea rdx, [rip + g_sfields]
    add rax, rdx
    mov qword ptr [rax + SFIELD_OFF_NAME_PTR], r13
    mov dword ptr [rax + SFIELD_OFF_NAME_LEN], ecx
    mov dword ptr [rax + SFIELD_OFF_OFFSET], ebx
    mov dword ptr [rax + SFIELD_OFF_TYPE], r14d
    mov dword ptr [rax + SFIELD_OFF_DEF_TOK], r12d
    mov edx, dword ptr [rsp + 0]
    mov dword ptr [rax + SFIELD_OFF_STRUCT], edx
    inc qword ptr [rsp + 32]
    mov edx, dword ptr [rsp + 32]
    mov dword ptr [r15 + STRUCT_OFF_FCOUNT], edx

    # Accept optional `,` or `;` separator between fields
    call peek_kind
    cmp eax, TOK_COMMA
    je 4f
    cmp eax, TOK_SEMI
    je 4f
    cmp eax, TOK_FN
    je .Lpst_methods
    cmp eax, TOK_EXPORT
    je .Lpst_methods
    cmp eax, TOK_UNSAFE
    je .Lpst_methods
    jmp .Lpst_close
4:  call advance
    jmp .Lpst_floop

.Lpst_methods:
    # Finalize struct byte size/flags before parsing inline methods so `self` knows layout
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    test qword ptr [rsp + 8], FLAG_STRUCT_PACKED
    jnz 61f
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
61: mov dword ptr [r15 + STRUCT_OFF_SIZE], eax
    mov ecx, dword ptr [rsp + 8]
    mov eax, edx
    shl eax, 8
    or ecx, eax
    mov rax, qword ptr [rip + p_mod]
    shl eax, 16
    or ecx, eax
    mov dword ptr [r15 + STRUCT_OFF_FLAGS], ecx
    mov rax, qword ptr [rsp + 0]
    inc rax
    mov qword ptr [rip + p_method_sid], rax
.Lpst_mloop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpst_mdone
    cmp eax, TOK_EOF
    je .Lpst_mdone
    call parse_fn
    cmp rax, -1
    je .Lpst_merr
    mov rdi, rax
    call parser_extra_push
    jmp .Lpst_mloop
.Lpst_merr:
    mov qword ptr [rip + p_method_sid], 0
    jmp .Lpst_err
.Lpst_mdone:
    mov qword ptr [rip + p_method_sid], 0
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpst_err
    xor eax, eax
    jmp .Lpst_ret

.Lpst_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpst_err
    cmp qword ptr [rsp + 32], 0
    jne 5f
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_empty]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_struct_field_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
5:  # Round total size to max_align (unless @packed)
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    test qword ptr [rsp + 8], FLAG_STRUCT_PACKED
    jnz 6f
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
6:  mov dword ptr [r15 + STRUCT_OFF_SIZE], eax
    mov ecx, dword ptr [rsp + 8]            # packed bit
    mov eax, edx                            # max_align
    shl eax, 8
    or ecx, eax
    mov rax, qword ptr [rip + p_mod]
    shl eax, 16
    or ecx, eax
    mov dword ptr [r15 + STRUCT_OFF_FLAGS], ecx
    xor eax, eax
    jmp .Lpst_ret

.Lpst_dup:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Lpst_err
.Lpst_dup_field:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_field]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpst_err:
    mov eax, -1
.Lpst_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lpst_generic:
    call p_parse_tparams
    cmp eax, -1
    je .Lpst_err
    mov ebx, eax                            # ntparams
    mov rax, qword ptr [rip + g_gstruct_count]
    cmp rax, 16
    jae .Lpst_g_err
    inc qword ptr [rip + g_gstruct_count]
    shl rax, 8
    lea r15, [rip + g_gstructs]
    add r15, rax                            # r15 = GStruct entry
    mov qword ptr [r15 + 0], r13            # name_ptr
    mov dword ptr [r15 + 8], r14d           # name_len
    mov dword ptr [r15 + 12], r12d          # def_tok
    mov dword ptr [r15 + 16], ebx           # ntparams
    mov dword ptr [r15 + 20], 0             # fcount
    mov eax, dword ptr [rsp + 8]            # flags
    mov dword ptr [r15 + 24], eax
    mov eax, dword ptr [rip + p_mod]
    mov dword ptr [r15 + 28], eax
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpst_g_err
    xor ebx, ebx                            # field count
.Lpst_g_floop:
    call peek_kind
    cmp eax, TOK_RBRACE; je .Lpst_g_close
    cmp eax, TOK_EOF; je .Lpst_g_close
    cmp ebx, 16; jae .Lpst_g_err
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpst_g_err
    mov dword ptr [r15 + 32 + rbx * 4], eax # field_tok
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov dword ptr [r15 + 96 + rbx * 4], eax # raw field ty
    inc ebx
    mov dword ptr [r15 + 20], ebx
    call peek_kind
    cmp eax, TOK_COMMA; je 1f
    cmp eax, TOK_SEMI; jne .Lpst_g_close
1:  call advance
    jmp .Lpst_g_floop
.Lpst_g_close:
    mov qword ptr [rip + p_tparam_cnt], 0
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1; je .Lpst_err
    xor eax, eax
    jmp .Lpst_ret
.Lpst_g_err:
    mov qword ptr [rip + p_tparam_cnt], 0
    jmp .Lpst_err

# parser_extra_push(rdi=fn_node_idx): append to (p_extra_head, p_extra_tail)
parser_extra_push:
    mov rax, qword ptr [rip + p_extra_head]
    cmp rax, -1
    jne 1f
    mov qword ptr [rip + p_extra_head], rdi
    mov qword ptr [rip + p_extra_tail], rdi
    ret
1:  mov rcx, qword ptr [rip + p_extra_tail]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], edi
    mov qword ptr [rip + p_extra_tail], rdi
    ret

# parser_make_mangled_tok(edi=orig_tok, rsi=prefix_ptr, edx=prefix_len) -> eax=new_tok
# Builds "Prefix$orig_name" in str_pool and appends a synthetic TOK_IDENT preserving line/col.
parser_make_mangled_tok:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi                           # orig_tok
    mov r13, rsi                            # prefix_ptr
    mov r14d, edx                           # prefix_len
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r15, qword ptr [rax + TOK_OFF_PTR]  # orig_ptr
    mov ebx, dword ptr [rax + TOK_OFF_LEN]  # orig_len
    lea edi, [r14d + ebx + 1]
    call str_pool_alloc                     # rax = dst
    push rax
    mov rdi, rax
    mov rsi, r13
    mov ecx, r14d
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    mov rsi, r15
    mov ecx, ebx
    rep movsb
    pop r8                                  # dst ptr
    lea r9d, [r14d + ebx + 1]               # dst len
    mov rcx, r12
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov r10d, dword ptr [rcx + TOK_OFF_LINE]
    mov r11d, dword ptr [rcx + TOK_OFF_COL]
    mov rax, qword ptr [rip + g_tok_count]
    inc qword ptr [rip + g_tok_count]
    # Keep current module's [TOK0, TOK1) range covering synthetic method tokens
    mov rdx, qword ptr [rip + p_mod]
    shl rdx, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rsi, qword ptr [rip + g_tok_count]
    mov dword ptr [rcx + rdx + MOD_OFF_TOK1], esi
    mov rdx, rax
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    mov dword ptr [rdx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rdx + TOK_OFF_LINE], r10d
    mov dword ptr [rdx + TOK_OFF_COL], r11d
    mov dword ptr [rdx + TOK_OFF_LEN], r9d
    mov qword ptr [rdx + TOK_OFF_PTR], r8
    mov qword ptr [rdx + TOK_OFF_IVAL], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parse_impl() -> eax (0 ok, -1 on error): `impl StructName { function m(self, ...) ... }`
parse_impl:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    call advance                            # consume 'impl'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpim_err
    mov r12, rax
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call struct_find
    cmp eax, -1; je .Lpim_bad_struct
    mov ebx, eax
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1; je .Lpim_err
    lea rax, [rbx + 1]
    mov qword ptr [rip + p_method_sid], rax
.Lpim_loop:
    call peek_kind
    cmp eax, TOK_RBRACE; je .Lpim_close
    cmp eax, TOK_EOF; je .Lpim_close
    call parse_fn
    cmp rax, -1; je .Lpim_merr
    mov rdi, rax
    call parser_extra_push
    jmp .Lpim_loop
.Lpim_merr:
    mov qword ptr [rip + p_method_sid], 0
    jmp .Lpim_err
.Lpim_close:
    mov qword ptr [rip + p_method_sid], 0
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1; je .Lpim_err
    xor eax, eax
    jmp .Lpim_ret
.Lpim_bad_struct:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_ident]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_struct_field_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpim_err:
    mov eax, -1
.Lpim_ret:
    pop r12
    pop rbx
    leave
    ret

# parse_fn() -> rax (node idx)
parse_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push 0                  # optional DLL name token (zero for the default C ABI)

    xor r12d, r12d          # flags
    call peek_kind
    cmp eax, TOK_EXTERN
    je .Lpfn_extern
    cmp eax, TOK_EXPORT
    jne .Lpfn_chk_unsafe
    or r12d, FLAG_EXPORT
    call advance
    call peek_kind
    cmp eax, TOK_STRING
    jne .Lpfn_chk_unsafe
    or r12d, FLAG_EXPORT_C
    call advance            # optional ABI string, e.g. export "C" fn ...
    call peek_kind
    jmp .Lpfn_chk_unsafe
.Lpfn_extern:
    or r12d, FLAG_EXTERN | FLAG_UNSAFE
    call advance
    call peek_kind
    cmp eax, TOK_STRING
    jne .Lpfn_chk_unsafe
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_LEN], 3
    jne 1f
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    cmp byte ptr [rcx + 1], 'C'
    je 2f
1:  mov qword ptr [rsp], rax
2:
    call peek_kind
.Lpfn_chk_unsafe:
    cmp eax, TOK_UNSAFE
    jne .Lpfn_kw
    or r12d, FLAG_UNSAFE
    call advance
.Lpfn_kw:
    mov edi, TOK_FN
    lea rsi, [rip + .Lerr_exp_fn]
    call expect
    cmp eax, -1
    je .Lpfn_err

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpfn_err
    mov rbx, rax            # fn name tok idx

    # Inside struct/impl method: mangle name to `StructName$methodName` and inherit export flag
    mov rax, qword ptr [rip + p_method_sid]
    test rax, rax
    jz 10f
    or r12d, dword ptr [rip + p_method_flags]
    dec rax
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov rsi, qword ptr [rcx + rax + STRUCT_OFF_NAME_PTR]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_NAME_LEN]
    mov edi, ebx
    call parser_make_mangled_tok
    mov ebx, eax
10:
    # Optional generic type parameter list: `function maxOf<T, U>(...)`
    call peek_kind
    cmp eax, TOK_LT
    jne 11f
    call p_parse_tparams
    cmp eax, -1
    je .Lpfn_err
    or r12d, FLAG_GENERIC
    mov qword ptr [rsp], rax                # store ntparams in NODE_OFF_D
11:

    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect

    # Parse parameter list: name: type, ...
    mov r13, -1             # param head
    mov r14, -1             # param tail
    xor r15d, r15d          # param count
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpfn_end_params

.Lpfn_param_loop:
    xor eax, eax
    push rax                # [rsp] = param flags (0 or FLAG_MUT)
    call peek_kind
    cmp eax, TOK_IDENT
    jne 1f
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne 1f
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_mut_old]
    call slice_eq_cstr
    test eax, eax
    jz 1f
    call advance
    mov qword ptr [rsp], FLAG_MUT
1:  mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    jne 2f
    pop rcx
    jmp .Lpfn_end_params
2:  push rax                # [rsp] = param name tok, [rsp+8] = flags
    # Support shorthand `self` or `mut self` as first parameter of struct/impl method
    mov rcx, qword ptr [rip + p_method_sid]
    test rcx, rcx
    jz 21f
    test r15d, r15d
    jnz 21f
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_self]
    call slice_eq_cstr
    test eax, eax
    jz 21f
    call peek_kind
    cmp eax, TOK_COLON
    je 21f
    mov r8, qword ptr [rip + p_method_sid]
    dec r8
    add r8d, TY_STRUCT_BASE
    jmp 22f
21: mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov r8d, eax            # type_id
22: pop rsi                 # param name tok
    pop r9                  # param flags
    push r8
    push r9
    mov edi, NODE_PARAM
    call node_alloc
    pop r9
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov dword ptr [rdx + NODE_OFF_FLAGS], r9d
    inc r15d
    cmp r13, -1
    jne .Lpfn_ptail
    mov r13, rax
    mov r14, rax
    jmp .Lpfn_pnext
.Lpfn_ptail:
    mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
.Lpfn_pnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpfn_end_params
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpfn_end_params     # allow trailing comma in parameter list
    jmp .Lpfn_param_loop

.Lpfn_end_params:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect

    # Optional return type ': type'
    mov r14d, TY_VOID
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lpfn_body
    call advance
    call parse_type_name
    mov r14d, eax

.Lpfn_body:
    test r12d, FLAG_EXTERN
    jnz .Lpfn_extern_semi
    push r14                # save ret type
    xor edi, edi            # block flags = 0
    call parse_block
    pop r14
    cmp rax, -1
    je .Lpfn_err
    mov r8, rax             # body block idx
    jmp .Lpfn_make_node
.Lpfn_extern_semi:
    push r14
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    pop r14
    cmp eax, -1
    je .Lpfn_err
    mov r8, -1              # no body for extern declarations
.Lpfn_make_node:
    push r8
    mov edi, NODE_FN
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov rcx, qword ptr [rsp]
    mov qword ptr [rdx + NODE_OFF_D], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    jmp .Lpfn_ret

.Lpfn_err:
    mov rax, -1
.Lpfn_ret:
    mov qword ptr [rip + p_tparam_cnt], 0
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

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

# parse_stmt() -> rax (node idx or -1)
parse_stmt:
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
    mov edi, eax
    call is_assign_op
    test eax, eax
    jnz .Lps_assign
    jmp .Lps_expr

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

# Expression precedence (low -> high), Rust-style:
#   ??  ||  &&  == !=  < <= > >=  |  ^  &  << >>  + - +% -% +| -|  * / % *% *|  as  unary
parse_expr:
    jmp parse_pipe

# Pipe operator `lhs |> rhs` (left-associative):
#   x |> f       -> f(x)
#   x |> f(a, b) -> f(x, a, b)
#   x |> expr    -> expr(x) (NODE_CALL_IND)
parse_pipe:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    call parse_coalesce
    mov r12, rax
.Lppipe_loop:
    call peek_kind
    cmp eax, TOK_PIPE_GT
    jne .Lppipe_done
    call advance
    mov rbx, rax                            # '|>' tok
    call parse_coalesce
    cmp rax, -1; je .Lppipe_done
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rcx + NODE_OFF_KIND]
    cmp edx, NODE_IDENT
    je .Lppipe_ident
    cmp edx, NODE_CALL
    je .Lppipe_call
    # General callee expression (e.g. lambda or expression returning closure): NODE_CALL_IND(rhs, [lhs])
    push rax
    mov edi, NODE_CALL_IND
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov r12, rax
    jmp .Lppipe_loop
.Lppipe_ident:
    # Desugar `x |> name` into `NODE_CALL(name, [x])` (sema resolves both named fns AND closure vars!)
    mov esi, dword ptr [rcx + NODE_OFF_TOK]
    mov edi, NODE_CALL
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov qword ptr [rdx + NODE_OFF_C], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov r12, rax
    jmp .Lppipe_loop
.Lppipe_call:
    # Desugar `x |> f(a, b)` into `f(x, a, b)` (prepend lhs as arg 0!)
    mov r8, qword ptr [rcx + NODE_OFF_A]
    mov r9, r12
    shl r9, NODE_SHIFT
    add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], r8d
    mov qword ptr [rcx + NODE_OFF_A], r12
    inc dword ptr [rcx + NODE_OFF_EXTRA]
    mov r12, rax
    jmp .Lppipe_loop
.Lppipe_done:
    mov rax, r12
    pop r12
    pop rbx
    leave
    ret

parse_coalesce:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    call parse_or
    mov r12, rax
.Lpqq_loop:
    call peek_kind
    cmp eax, TOK_QQ
    jne .Lpqq_done
    call advance
    mov rbx, rax            # '??' tok
    call parse_or
    push rax
    mov edi, NODE_COALESCE
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], rcx
    mov r12, rax
    jmp .Lpqq_loop
.Lpqq_done:
    mov rax, r12
    pop r12
    pop rbx
    leave
    ret

parse_or:
    lea rdi, [rip + parse_and]
    lea rsi, [rip + .Lops_or]
    jmp parse_level
parse_and:
    lea rdi, [rip + parse_equality]
    lea rsi, [rip + .Lops_and]
    jmp parse_level
parse_equality:
    lea rdi, [rip + parse_comparison]
    lea rsi, [rip + .Lops_eq]
    jmp parse_level
parse_comparison:
    lea rdi, [rip + parse_bitor]
    lea rsi, [rip + .Lops_cmp]
    jmp parse_level
parse_bitor:
    lea rdi, [rip + parse_bitxor]
    lea rsi, [rip + .Lops_bitor]
    jmp parse_level
parse_bitxor:
    lea rdi, [rip + parse_bitand]
    lea rsi, [rip + .Lops_bitxor]
    jmp parse_level
parse_bitand:
    lea rdi, [rip + parse_shift]
    lea rsi, [rip + .Lops_bitand]
    jmp parse_level
parse_shift:
    lea rdi, [rip + parse_term]
    lea rsi, [rip + .Lops_shift]
    jmp parse_level
parse_term:
    lea rdi, [rip + parse_factor]
    lea rsi, [rip + .Lops_term]
    jmp parse_level
parse_factor:
    lea rdi, [rip + parse_cast]
    lea rsi, [rip + .Lops_factor]
    jmp parse_level

# parse_level(rdi=operand_parser, rsi=zero-terminated byte list of operator tokens)
# Left-associative binary level.
parse_level:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    mov r15, rsi
    call r14
    mov r12, rax
.Lpl_loop:
    call peek_kind
    mov rcx, r15
.Lpl_scan:
    movzx edx, byte ptr [rcx]
    test edx, edx
    jz .Lpl_done
    cmp eax, edx
    je .Lpl_match
    inc rcx
    jmp .Lpl_scan
.Lpl_match:
    mov r13d, eax
    call advance
    mov rbx, rax                # operator token
    call r14
    push rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    pop rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], rcx
    mov r12, rax
    jmp .Lpl_loop
.Lpl_done:
    mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_cast: unary { `as` type }
parse_cast:
    push rbx
    push r12
    push r13
    call parse_unary
    mov r12, rax
.Lpc_loop:
    call peek_kind
    cmp eax, TOK_AS
    jne .Lpc_done
    call advance
    mov rbx, rax
    call parse_type_name
    mov r13d, eax
    mov edi, NODE_CAST
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov r12, rax
    jmp .Lpc_loop
.Lpc_done:
    mov rax, r12
    pop r13
    pop r12
    pop rbx
    ret

# parse_unary: (- | ! | ~) unary | primary. `-` applied to an integer literal is folded
# into the literal so that e.g. `-128` is a valid i8 literal.
parse_unary:
    push rbx
    push r12
    call peek_kind
    cmp eax, TOK_MINUS
    je .Lpu_op
    cmp eax, TOK_BANG
    je .Lpu_op
    cmp eax, TOK_TILDE
    je .Lpu_op
    pop r12
    pop rbx
    jmp parse_primary
.Lpu_op:
    mov r12d, eax
    call advance
    mov rbx, rax
    call parse_unary
    cmp rax, -1
    je .Lpu_ret
    cmp r12d, TOK_MINUS
    jne .Lpu_make
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_FLOAT
    jne 1f
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lpu_make
    btc qword ptr [rcx + NODE_OFF_A], 63
    jmp .Lpu_ret
1:  cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Lpu_make
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lpu_make
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG
    jz .Lpu_neg_plain
    mov rdx, 0x8000000000000000
    cmp qword ptr [rcx + NODE_OFF_A], rdx
    jne .Lpu_negbig
    and dword ptr [rcx + NODE_OFF_FLAGS], ~FLAG_LIT_BIG     # -9223372036854775808 == i64.MIN
    jmp .Lpu_ret
.Lpu_negbig:
    or dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_NEGBIG
    jmp .Lpu_ret
.Lpu_neg_plain:
    neg qword ptr [rcx + NODE_OFF_A]
    jmp .Lpu_ret
.Lpu_make:
    push rax
    mov edi, NODE_UNARY
    mov esi, ebx
    call node_alloc
    pop rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r12d
    mov qword ptr [rdx + NODE_OFF_A], rcx
.Lpu_ret:
    pop r12
    pop rbx
    ret

parse_primary:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor r15d, r15d          # namespace tok + 1 for qualified calls (0 = bare call)

    call peek_kind
    cmp eax, TOK_INT
    je .Lpp_int
    cmp eax, TOK_FLOAT
    je .Lpp_float
    cmp eax, TOK_STRING
    je .Lpp_str
    cmp eax, TOK_TPL_STR
    je .Lpp_str
    cmp eax, TOK_TPL_HEAD
    je .Lpp_tpl
    cmp eax, TOK_TRUE
    je .Lpp_true
    cmp eax, TOK_FALSE
    je .Lpp_false
    cmp eax, TOK_NULL
    je .Lpp_null
    cmp eax, TOK_IDENT
    je .Lpp_ident
    cmp eax, TOK_LPAREN
    je .Lpp_paren
    cmp eax, TOK_LBRACKET
    je .Lpp_array

    # Unexpected expression token -> E0002
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_expr]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_expr_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lpp_ret

.Lpp_int:
    call advance
    mov rbx, rax
    mov r12, rax
    shl r12, TOK_SHIFT
    add r12, qword ptr [rip + g_toks]
    mov r13, qword ptr [r12 + TOK_OFF_IVAL]
    mov edi, NODE_INT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov ecx, FLAG_LIT
    test r13, r13
    jns .Lpp_int_flags
    or ecx, FLAG_LIT_BIG        # >= 2^63: only fits u64
.Lpp_int_flags:
    mov dword ptr [rdx + NODE_OFF_FLAGS], ecx
    jmp .Lpp_ret

.Lpp_float:
    call advance
    mov rbx, rax
    mov r12, rax
    shl r12, TOK_SHIFT
    add r12, qword ptr [rip + g_toks]
    mov r13, qword ptr [r12 + TOK_OFF_IVAL]
    mov edi, NODE_FLOAT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_F64
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    jmp .Lpp_ret

.Lpp_str:
    call advance
    mov rbx, rax
    mov rdi, rbx
    call decode_string_tok
    mov r12, rax            # decoded ptr
    mov r13, rdx            # decoded len
    mov edi, NODE_STR
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    jmp .Lpp_postfix

.Lpp_tpl:
    # Desugar `a${e1}b${e2}c` -> left-associated str + e.toString() chain
    call advance
    mov rbx, rax                            # head tok
    mov rdi, rbx
    call decode_string_tok                  # rax=ptr, rdx=len
    mov r14, -1                             # acc node (-1 if empty prefix)
    test rdx, rdx
    jz .Lpp_tpl_loop
    mov r12, rax
    mov r13, rdx
    mov edi, NODE_STR
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r14, rax
.Lpp_tpl_loop:
    mov r15, qword ptr [rip + p_pos]        # expr start tok
    call parse_expr
    cmp rax, -1
    je .Lpp_ret
    mov r12, rax                            # expr node
    # Wrap expr in synthetic NODE_METHOD(BUILTIN_TO_STRING)
    mov edi, NODE_METHOD
    mov esi, r15d
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], -1
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_TO_STRING
    mov r12, rax
    cmp r14, -1
    jne 1f
    mov r14, r12
    jmp 2f
1:  mov edi, NODE_BINARY
    mov esi, r15d
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov r14, rax
2:  call peek_kind
    cmp eax, TOK_TPL_MID;  je 3f
    cmp eax, TOK_TPL_TAIL; je 3f
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_expr]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_expr_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lpp_ret
3:  mov r15d, eax                           # kind (MID or TAIL)
    call advance
    mov rbx, rax
    mov rdi, rbx
    call decode_string_tok                  # rax=ptr, rdx=len
    test rdx, rdx
    jz 4f
    mov r12, rax
    mov r13, rdx
    mov edi, NODE_STR
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov r14, rax
4:  cmp r15d, TOK_TPL_MID
    je .Lpp_tpl_loop
    mov rax, r14
    jmp .Lpp_postfix

.Lpp_true:
    call advance
    mov edi, NODE_BOOL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov qword ptr [rdx + NODE_OFF_A], 1
    jmp .Lpp_postfix

.Lpp_false:
    call advance
    mov edi, NODE_BOOL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov qword ptr [rdx + NODE_OFF_A], 0
    jmp .Lpp_postfix

.Lpp_null:
    call advance
    mov edi, NODE_NULL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL
    mov dword ptr [rdx + NODE_OFF_SYM], -1
    jmp .Lpp_ret

.Lpp_ident:
    call advance
    mov rbx, rax            # ident tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpp_call
    cmp eax, TOK_LBRACKET
    je .Lpp_index
    cmp eax, TOK_LBRACE
    je .Lpp_try_struct_lit
    cmp eax, TOK_LT
    je .Lpp_try_vec_ctor
    cmp eax, TOK_DOT
    jne .Lpp_plain_ident
    # `StringBuilder.new()`, `Vec.new()`, `T.MIN`/`T.MAX`/`T.parse`, `Struct.SIZE`, or `Enum.Variant`
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_inferred_ctor
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_inferred_ctor
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_inferred_ctor
    call type_from_slice
    cmp eax, -1
    je .Lpp_dot_prop
    cmp eax, TY_SB
    je .Lpp_sb_ctor
    cmp eax, TY_ENUM_BASE
    jae .Lpp_enum_val
    cmp eax, TY_STRUCT_BASE
    jae .Lpp_struct_size
    cmp eax, TY_I64
    je .Lpp_limit
    cmp eax, TY_I8
    jb .Lpp_dot_prop
    cmp eax, TY_F64
    ja .Lpp_dot_prop
.Lpp_limit:
    mov r14d, eax           # type
    call advance            # consume '.'
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lpp_limit_err
    call advance
    mov r12, rax
    shl r12, TOK_SHIFT
    add r12, qword ptr [rip + g_toks]
    lea rcx, [rip + g_ty_max]
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_max]
    call slice_eq_cstr
    lea r13, [rip + g_ty_max]
    test eax, eax
    jnz .Lpp_limit_make
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_min]
    call slice_eq_cstr
    lea r13, [rip + g_ty_min]
    test eax, eax
    jnz .Lpp_limit_make
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_parse]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpp_int_parse
    dec qword ptr [rip + p_pos]
.Lpp_limit_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_limit]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_limit_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lpp_ret
.Lpp_limit_make:
    mov r13, qword ptr [r13 + r14 * 8]
    mov edi, NODE_INT
    cmp r14d, TY_F32
    jb 1f
    mov edi, NODE_FLOAT
1:  mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpp_ret

# `i64.parse(s)` / `u16.parse(s)` -> NODE_CALL with SYM=BUILTIN_INT_PARSE, AUX=target int type
.Lpp_int_parse:
    cmp r14d, TY_F32
    je .Lpp_limit_err
    cmp r14d, TY_F64
    je .Lpp_limit_err
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_INT_PARSE
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    jmp .Lpp_postfix

# `Vec<T>.new()`, `Map<K, V>.new()`, `Set<T>.new()` -> NODE_CALL(SYM=BUILTIN_VEC_NEW, AUX=type)
.Lpp_try_vec_ctor:
    mov rax, rbx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lpp_do_vec_ctor
    push rdi; push rsi
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lpp_do_map_ctor
    push rdi; push rsi
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lpp_do_set_ctor
    # Generic struct literal: `Pair<i64, str> { first: 1, second: "ok" }`
    push rdi; push rsi
    call gstruct_find
    pop rsi; pop rdi
    cmp eax, -1
    jne .Lpp_do_gstruct_lit
    # Explicit generic function call: `maxOf<i64>(a, b)`
    call p_is_generic_call
    test eax, eax
    jnz .Lpp_do_gfn_call
    jmp .Lpp_plain_ident
.Lpp_do_gstruct_lit:
    mov r14d, eax                           # gsid
    sub rsp, 32
    call advance                            # consume '<'
    xor r12d, r12d
1:  cmp r12d, 4; jae 2f
    call parse_type_name
    mov dword ptr [rsp + r12 * 4], eax
    inc r12d
    call peek_kind
    cmp eax, TOK_COMMA; jne 2f
    call advance; jmp 1b
2:  call expect_gt
    mov edi, r14d
    mov rsi, rsp
    mov edx, r12d
    call gstruct_instantiate
    add rsp, 32
    cmp eax, -1; je .Lpp_ev_err
    mov r14d, eax                           # concrete TY_STRUCT_BASE + sid
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1; je .Lpp_ev_err
    jmp .Lpp_sl_body
.Lpp_do_gfn_call:
    call advance                            # consume '<'
    mov rax, qword ptr [rip + g_call_targ_cnt]
    cmp rax, 256; jae .Lpp_ev_err
    inc qword ptr [rip + g_call_targ_cnt]
    push rax                                # [rsp] = targ_slot_idx
    imul r12, rax, 24
    lea rax, [rip + g_call_targs]
    add r12, rax
    xor r13d, r13d
1:  cmp r13d, 4; jae 2f
    call parse_type_name
    mov dword ptr [r12 + 4 + r13 * 4], eax
    inc r13d
    call peek_kind
    cmp eax, TOK_COMMA; jne 2f
    call advance; jmp 1b
2:  mov dword ptr [r12 + 0], r13d           # ntargs
    call expect_gt
    pop rax
    inc rax                                 # slot_idx + 1 (0 = no explicit targs)
    push rax
    jmp .Lpp_call_args
.Lpp_do_vec_ctor:
    call advance            # consume '<'
    call parse_type_name
    push rbx                # preserve ident tok idx
    mov ebx, eax
    call pt_check_vec_elem
    mov r14d, ebx
    pop rbx
    call expect_gt
    test r14d, TY_TPARAM_FLAG
    jz 1f
    add r14d, 0x100         # Vec<T> generic placeholder
    jmp 2f
1:  mov edi, r14d
    call ty_make_vec
    mov r14d, eax
2:  mov edi, TOK_DOT
    lea rsi, [rip + .Lerr_exp_dot]
    call expect
    jmp .Lpp_vec_new_finish
.Lpp_do_map_ctor:
    call advance            # consume '<'
    call parse_type_name
    push rbx
    mov ebx, eax
    call pt_check_elem
    mov r14d, ebx           # K
    mov edi, TOK_COMMA
    lea rsi, [rip + .Lerr_exp_comma]
    call expect
    call parse_type_name
    mov ebx, eax
    call pt_check_elem      # V in ebx
    shl r14d, 16
    shl ebx, 24
    or r14d, ebx
    or r14d, TY_MAP
    pop rbx
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    mov edi, TOK_DOT
    lea rsi, [rip + .Lerr_exp_dot]
    call expect
    jmp .Lpp_vec_new_finish
.Lpp_do_set_ctor:
    call advance            # consume '<'
    call parse_type_name
    push rbx
    mov ebx, eax
    call pt_check_elem
    mov r14d, ebx
    shl r14d, 16
    or r14d, TY_SET
    pop rbx
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    mov edi, TOK_DOT
    lea rsi, [rip + .Lerr_exp_dot]
    call expect
    jmp .Lpp_vec_new_finish

.Lpp_vec_inferred_ctor:
    mov r14d, TY_UNKNOWN    # inferred from `let v: Vec<T> = Vec.new();`
    call advance            # consume '.'
    jmp .Lpp_vec_new_finish

.Lpp_sb_ctor:
    mov r14d, TY_SB
    call advance            # consume '.'
.Lpp_vec_new_finish:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], -1
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov ecx, BUILTIN_VEC_NEW
    cmp r14d, TY_SB
    jne 1f
    mov ecx, BUILTIN_SB_NEW
1:  mov dword ptr [rdx + NODE_OFF_SYM], ecx
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    jmp .Lpp_postfix

# `EnumName.Variant` or `EnumName.Variant(arg0, arg1, ...)`
.Lpp_enum_val:
    mov r14d, eax           # TY_ENUM_BASE + eid
    call advance            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpp_ev_err
    mov rbx, rax            # variant name tok
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r14d
    sub edi, TY_ENUM_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call enum_find_variant
    cmp eax, -1
    je .Lpp_ev_unknown
    mov r15d, eax           # ev_idx
    mov r12, -1             # arg head
    mov r13, -1             # arg tail
    xor ecx, ecx            # argc
    push rcx
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpp_ev_make
    call advance            # consume '('
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_ev_rparen
.Lpp_ev_arg_loop:
    call parse_expr
    cmp rax, -1
    je .Lpp_ev_rparen
    inc qword ptr [rsp]
    cmp r12, -1
    jne .Lpp_ev_arg_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpp_ev_arg_next
.Lpp_ev_arg_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpp_ev_arg_next:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_ev_rparen
    call advance
    jmp .Lpp_ev_arg_loop
.Lpp_ev_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
.Lpp_ev_make:
    pop r8                  # argc
    push r8
    mov edi, NODE_ENUM_VAL
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_D], r8
    mov rcx, r15
    shl rcx, EVAR_SHIFT
    lea r9, [rip + g_evars]
    mov ecx, dword ptr [r9 + rcx + EVAR_OFF_TAG]
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov dword ptr [rdx + NODE_OFF_AUX], r15d
    jmp .Lpp_ret
.Lpp_ev_unknown:
    mov rdi, rbx
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_var]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_var_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpp_ev_err:
    mov rax, -1
    jmp .Lpp_ret

# `StructName.SIZE` -> compile-time byte size (i64 literal)
.Lpp_struct_size:
    mov r14d, eax           # TY_STRUCT_BASE + sid
    call advance            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpp_ev_err
    mov r12, rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_size]
    call slice_eq_cstr
    test eax, eax
    jnz 10f
    # Static associated struct method: `StructName.method(args...)`
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpp_prop_bad
    lea r15, [rbx + 1]      # namespace tok + 1 = StructName
    mov rbx, r12            # method name tok
    jmp .Lpp_call
10: sub r14d, TY_STRUCT_BASE
    shl r14, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov r13d, dword ptr [rcx + r14 + STRUCT_OFF_SIZE]
    mov edi, NODE_INT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpp_ret

# `StructName { field: expr, ... }` (only when ident is a declared struct type name)
.Lpp_try_struct_lit:
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call struct_find
    cmp eax, -1
    je .Lpp_plain_ident
    add eax, TY_STRUCT_BASE
    mov r14d, eax           # TY_STRUCT_BASE + sid
    call advance            # consume '{'
.Lpp_sl_body:
    mov r12, -1             # field init head
    mov r13, -1             # field init tail
    xor ecx, ecx
    push rcx                # [rsp] = init count
.Lpp_sl_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpp_sl_close
    cmp eax, TOK_EOF
    je .Lpp_sl_close
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpp_sl_close
    push rax                # field name tok
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_expr
    mov r8, rax             # val expr
    pop rsi                 # field name tok
    push r8
    mov edi, NODE_FIELD_INIT
    call node_alloc
    pop r8
    mov qword ptr [rdx + NODE_OFF_A], r8
    inc qword ptr [rsp]
    cmp r12, -1
    jne .Lpp_sl_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpp_sl_next
.Lpp_sl_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpp_sl_next:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_sl_close
    call advance
    jmp .Lpp_sl_loop
.Lpp_sl_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    pop r8                  # init count
    push r8
    mov edi, NODE_STRUCT_LIT
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_D], r8
    jmp .Lpp_postfix

# `xs[index]`
.Lpp_index:
    call advance            # '['
    call parse_expr
    mov r12, rax
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_INDEX
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpp_postfix

# `xs.len()`, `ns.method(args...)`, or `ident.field[.field2...]`
.Lpp_dot_prop:
    call advance            # '.'
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lpp_prop_err
    call advance
    mov r14, rax            # member ident tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpp_field_from_ident
    # Has '(' -> either `xs.len()` or `ns.method(args...)`
    mov rax, r14
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_len]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpp_len_ok
    # Qualified namespace call: `ns.method(args...)`
    lea r15, [rbx + 1]      # ns_tok + 1
    mov rbx, r14            # method tok idx
    jmp .Lpp_call
.Lpp_field_from_ident:
    # Build NODE_FIELD(NODE_IDENT(rbx), field_tok=r14), then allow chained `.field`
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    push rax
    mov edi, NODE_FIELD
    mov esi, r14d
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    jmp .Lpp_postfix
.Lpp_prop_bad:
    dec qword ptr [rip + p_pos]
.Lpp_prop_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_prop]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_prop_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lpp_ret
.Lpp_len_ok:
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_LEN
    mov esi, ebx
    call node_alloc
    jmp .Lpp_postfix

# `[a, b, c]` or `[value; count]`
.Lpp_array:
    call advance
    mov rbx, rax
    call peek_kind
    cmp eax, TOK_RBRACKET
    je .Lpp_arr_empty
    call parse_expr
    mov r12, rax            # head
    mov r13, rax            # tail
    mov r14d, 1             # count
    call peek_kind
    cmp eax, TOK_SEMI
    je .Lpp_arr_repeat
.Lpp_arr_loop:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_arr_close
    call advance
    call peek_kind
    cmp eax, TOK_RBRACKET   # trailing comma
    je .Lpp_arr_close
    call parse_expr
    cmp rax, -1
    je .Lpp_arr_close
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    inc r14d
    jmp .Lpp_arr_loop
.Lpp_arr_close:
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_ARRAY_LIT
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_ret
.Lpp_arr_repeat:
    call advance            # ';'
    call peek_kind
    cmp eax, TOK_INT
    jne .Lpp_arr_len_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_IVAL]
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_ARRAY_LIT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_ret
.Lpp_arr_len_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_len]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_len_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lpp_ret
.Lpp_arr_empty:
    mov rdi, rbx
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_empty]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_len_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    call advance
    mov rax, -1
    jmp .Lpp_ret

.Lpp_plain_ident:
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    jmp .Lpp_postfix

.Lpp_call:
    push 0                  # [rsp] = explicit generic call_targs slot + 1 (0 = none)
.Lpp_call_args:
    call advance            # consume '('
    mov r12, -1             # arg head
    mov r13, -1             # arg tail
    xor r14d, r14d          # arg count
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_call_end
.Lpp_arg_loop:
    call parse_expr
    cmp rax, -1
    je .Lpp_call_end
    inc r14d
    cmp r12, -1
    jne .Lpp_arg_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpp_arg_next
.Lpp_arg_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpp_arg_next:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_call_end
    call advance
    jmp .Lpp_arg_loop
.Lpp_call_end:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r15
    mov qword ptr [rdx + NODE_OFF_C], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_postfix

# p_is_lambda() -> eax (1 if `(...) =>` or `(...): T =>` starts at p_pos == '('; zero side effects)
p_is_lambda:
    mov rcx, qword ptr [rip + p_pos]
    inc rcx                                 # skip opening '('
    mov edx, 1                              # paren depth
1:  cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_LPAREN; jne 2f
    inc edx; jmp 8f
2:  cmp eax, TOK_RPAREN; jne 8f
    dec edx
    jz 3f
8:  inc rcx
    jmp 1b
3:  inc rcx                                 # token immediately after matching ')'
    cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_FAT_ARROW; je 7f
    cmp eax, TOK_COLON; jne 9f
    # Optional explicit return type `: Type =>`: scan ahead up to 16 tokens for `=>` before `;`/`{`/`}`/`,`/EOF
    xor r8d, r8d
4:  inc rcx
    inc r8d
    cmp r8d, 16; ja 9f
    cmp rcx, qword ptr [rip + g_tok_count]; jae 9f
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_FAT_ARROW; je 7f
    cmp eax, TOK_SEMI; je 9f
    cmp eax, TOK_LBRACE; je 9f
    cmp eax, TOK_RBRACE; je 9f
    cmp eax, TOK_EOF; je 9f
    jmp 4b
7:  mov eax, 1
    ret
9:  xor eax, eax
    ret

.Lpp_paren:
    call p_is_lambda
    test eax, eax
    jnz .Lpp_lambda
    call advance            # consume '('
    call parse_expr
    mov rbx, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov rax, rbx
    jmp .Lpp_postfix

.Lpp_lambda:
    # Arrow lambda: `(x[: T], ...)[: R] => expr | { ... }`
    call advance                            # consume '('
    mov rbx, rax                            # start tok
    mov r12, -1                             # param head
    mov r13, -1                             # param tail
    xor r14d, r14d                          # nparams
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_lam_endp
.Lpp_lam_ploop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpp_lam_endp
    push rax                                # param name tok
    mov r8d, TY_UNKNOWN
    call peek_kind
    cmp eax, TOK_COLON
    jne 1f
    call advance
    call parse_type_name
    mov r8d, eax
1:  pop rsi                                 # param name tok
    push r8
    mov edi, NODE_PARAM
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    inc r14d
    cmp r12, -1
    jne 2f
    mov r12, rax
    mov r13, rax
    jmp 3f
2:  mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
3:  call peek_kind
    cmp eax, TOK_COMMA; jne .Lpp_lam_endp
    call advance
    cmp r14d, 4; jb .Lpp_lam_ploop
.Lpp_lam_endp:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov r15d, TY_UNKNOWN                    # optional explicit return type
    call peek_kind
    cmp eax, TOK_COLON
    jne 4f
    call advance
    call parse_type_name
    mov r15d, eax
4:  mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    # Body: either `{ block }` or single expression
    call peek_kind
    cmp eax, TOK_LBRACE
    je .Lpp_lam_block
    call parse_expr
    mov r8, rax                             # expr body
    mov r9d, FLAG_CLOSURE_EXPR
    jmp .Lpp_lam_make
.Lpp_lam_block:
    xor edi, edi
    call parse_block
    mov r8, rax                             # block body
    xor r9d, r9d
.Lpp_lam_make:
    push r8
    push r9
    mov edi, NODE_CLOSURE
    mov esi, ebx
    call node_alloc
    pop r9
    pop r8
    mov dword ptr [rdx + NODE_OFF_FLAGS], r9d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov qword ptr [rdx + NODE_OFF_C], r15
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_postfix

# Postfix `.field` and `?` chaining on calls, struct literals, field accesses, idents, parens
.Lpp_postfix:
    mov rbx, rax
.Lpp_pf_loop:
    call peek_kind
    cmp eax, TOK_DOT
    je .Lpp_pf_dot
    cmp eax, TOK_LPAREN
    je .Lpp_pf_call
    cmp eax, TOK_QUESTION
    jne .Lpp_pf_done
    call advance            # consume '?'
    mov esi, eax
    mov edi, NODE_TRY_OP
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_call:
    # Indirect call chaining: `makeAdder(10)(5)`, `((x: i64) => x + 1)(5)`, `obj.cb(42)`
    call advance            # consume '('
    push rax                # lparen tok
    mov r12, -1
    mov r13, -1
    xor r15d, r15d
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_pfc_close
.Lpp_pfc_loop:
    call parse_expr
    cmp rax, -1; je .Lpp_pfc_close
    inc r15d
    cmp r12, -1; jne 1f
    mov r12, rax; mov r13, rax; jmp 2f
1:  mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
2:  call peek_kind
    cmp eax, TOK_COMMA; jne .Lpp_pfc_close
    call advance
    jmp .Lpp_pfc_loop
.Lpp_pfc_close:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    pop rsi                 # lparen tok
    mov edi, NODE_CALL_IND
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_dot:
    call advance            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpp_pf_done
    mov r14, rax            # member tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpp_pf_method
    mov esi, r14d
    mov edi, NODE_FIELD
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_method:
    call advance            # consume '('
    mov r12, -1             # arg head
    mov r13, -1             # arg tail
    xor r15d, r15d          # argc
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_pf_mclose
.Lpp_pf_mloop:
    call parse_expr
    cmp rax, -1
    je .Lpp_pf_mclose
    inc r15d
    cmp r12, -1
    jne .Lpp_pf_mtail
    mov r12, rax
    mov r13, rax
    jmp .Lpp_pf_mnext
.Lpp_pf_mtail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpp_pf_mnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_pf_mclose
    call advance
    jmp .Lpp_pf_mloop
.Lpp_pf_mclose:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_METHOD
    mov esi, r14d
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_done:
    mov rax, rbx

.Lpp_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_case_body() -> rax (NODE_BLOCK idx)
# Parses statements inside a `case:` or `default:` arm until the next `case`, `default`, or `}`.
# Supports both braced `{ ... }` and unbraced statement lists; a trailing `break;` ends the case.
parse_case_body:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov rbx, qword ptr [rip + p_pos]
    call peek_kind
    cmp eax, TOK_LBRACE
    jne .Lpcb_stmts
    xor edi, edi
    call parse_block
    mov r12, rax
    # Allow optional trailing `break;` right after `{ ... }`
    call peek_kind
    cmp eax, TOK_BREAK
    jne .Lpcb_chk_inner_brk
    call advance
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
.Lpcb_chk_inner_brk:
    mov rax, r12
    jmp .Lpcb_ret

.Lpcb_stmts:
    mov r12, -1             # head
    mov r13, -1             # tail
.Lpcb_loop:
    call peek_kind
    cmp eax, TOK_CASE
    je .Lpcb_done
    cmp eax, TOK_DEFAULT
    je .Lpcb_done
    cmp eax, TOK_RBRACE
    je .Lpcb_done
    cmp eax, TOK_EOF
    je .Lpcb_done
    cmp eax, TOK_BREAK
    jne .Lpcb_one
    # Top-level `break;` exits this switch arm (does not break an enclosing loop)
    call advance
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    jmp .Lpcb_done
.Lpcb_one:
    call parse_stmt
    cmp rax, -1
    je .Lpcb_sync
    cmp r12, -1
    jne .Lpcb_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpcb_loop
.Lpcb_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    jmp .Lpcb_loop
.Lpcb_sync:
    call advance
    jmp .Lpcb_loop

.Lpcb_done:
    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
.Lpcb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_switch() -> rax (NODE_SWITCH idx or -1)
parse_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    # [rsp+0]  = switch tok
    # [rsp+8]  = scrutinee expr node idx
    # [rsp+16] = case head (-1)
    # [rsp+24] = case tail (-1)
    # [rsp+32] = default block idx (-1)

    call advance            # consume 'switch'
    mov qword ptr [rsp + 0], rax
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov qword ptr [rsp + 8], rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpsw_err

    mov qword ptr [rsp + 16], -1
    mov qword ptr [rsp + 24], -1
    mov qword ptr [rsp + 32], -1

.Lpsw_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpsw_close
    cmp eax, TOK_EOF
    je .Lpsw_close
    cmp eax, TOK_CASE
    je .Lpsw_case
    cmp eax, TOK_DEFAULT
    je .Lpsw_default
    # Unexpected token inside switch
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_case]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_case_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    call advance
    jmp .Lpsw_loop

.Lpsw_default:
    call advance            # consume 'default'
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon_case]
    call expect
    call parse_case_body
    mov qword ptr [rsp + 32], rax
    jmp .Lpsw_loop

.Lpsw_case:
    call advance            # consume 'case'
    # Pattern can be:
    #   - int literal or -int literal
    #   - true / false
    #   - EnumName.Variant[(b0, b1, ...)]
    #   - Variant[(b0, b1, ...)]
    call peek_kind
    cmp eax, TOK_INT
    je .Lpsw_lit
    cmp eax, TOK_MINUS
    je .Lpsw_lit
    cmp eax, TOK_TRUE
    je .Lpsw_lit
    cmp eax, TOK_FALSE
    je .Lpsw_lit
    cmp eax, TOK_IDENT
    je .Lpsw_enum_pat
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_case_pat]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_case_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    call advance
    jmp .Lpsw_loop

.Lpsw_lit:
    mov rbx, qword ptr [rip + p_pos]
    call parse_unary        # parses int, -int, true, false
    mov r12, rax            # literal expr node
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon_case]
    call expect
    call parse_case_body
    mov r13, rax            # body block
    mov edi, NODE_CASE
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], -1
    mov qword ptr [rdx + NODE_OFF_C], r13
    mov qword ptr [rdx + NODE_OFF_D], -1
    jmp .Lpsw_append

.Lpsw_enum_pat:
    call advance
    mov rbx, rax            # first ident tok (either Variant or EnumName)
    mov r14, -1             # qual enum tok (-1 if shorthand)
    call peek_kind
    cmp eax, TOK_DOT
    jne .Lpsw_ep_args
    mov r14, rbx            # qualified: EnumName.Variant
    call advance            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpsw_err
    mov rbx, rax            # variant tok
.Lpsw_ep_args:
    mov r12, -1             # binding head
    mov r13, -1             # binding tail
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpsw_ep_colon
    call advance            # consume '('
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpsw_ep_rparen
.Lpsw_ep_bloop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpsw_ep_rparen
    mov esi, eax
    mov edi, NODE_IDENT
    call node_alloc
    cmp r12, -1
    jne .Lpsw_ep_btail
    mov r12, rax
    mov r13, rax
    jmp .Lpsw_ep_bnext
.Lpsw_ep_btail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpsw_ep_bnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpsw_ep_rparen
    call advance
    jmp .Lpsw_ep_bloop
.Lpsw_ep_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
.Lpsw_ep_colon:
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon_case]
    call expect
    call parse_case_body
    mov r15, rax            # body block
    mov edi, NODE_CASE
    mov esi, ebx            # variant tok
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    mov qword ptr [rdx + NODE_OFF_A], -1
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov qword ptr [rdx + NODE_OFF_C], r15
    mov qword ptr [rdx + NODE_OFF_D], r14

.Lpsw_append:
    cmp qword ptr [rsp + 16], -1
    jne .Lpsw_app_tail
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], rax
    jmp .Lpsw_loop
.Lpsw_app_tail:
    mov rcx, qword ptr [rsp + 24]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 24], rax
    jmp .Lpsw_loop

.Lpsw_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    mov edi, NODE_SWITCH
    mov esi, dword ptr [rsp + 0]
    call node_alloc
    mov rax, qword ptr [rsp + 8]
    mov qword ptr [rdx + NODE_OFF_A], rax
    mov rax, qword ptr [rsp + 16]
    mov qword ptr [rdx + NODE_OFF_B], rax
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [rdx + NODE_OFF_C], rax
    # Return node idx of NODE_SWITCH
    sub rdx, qword ptr [rip + g_nodes]
    shr rdx, NODE_SHIFT
    mov rax, rdx
    jmp .Lpsw_ret

.Lpsw_err:
    mov rax, -1
.Lpsw_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lstr_main:     .asciz "main"
.Lstr_from:     .asciz "from"
.Lstr_max:      .asciz "MAX"
.Lstr_len:      .asciz "len"
.Lstr_min:      .asciz "MIN"
.Lstr_size:     .asciz "SIZE"
.Lstr_impl:     .asciz "impl"
.Lstr_self:     .asciz "self"
.Lstr_packed:   .asciz "packed"
.Lstr_test:     .asciz "test"
.Lstr_result:   .asciz "Result"
.Lstr_vec:      .asciz "Vec"
.Lstr_parse:    .asciz "parse"
.Lty_sb:        .asciz "StringBuilder"
.Lerr_exp_dot:  .asciz "expected '.' after Vec<T>"
.Lty_isize:     .asciz "isize"
.Lty_usize:     .asciz "usize"

SEC_RELRO
.p2align 3
.Lty_tab:
    .quad .Lty_i64,   TY_I64
    .quad .Lty_i32,   TY_I32
    .quad .Lty_i16,   TY_I16
    .quad .Lty_i8,    TY_I8
    .quad .Lty_u64,   TY_U64
    .quad .Lty_u32,   TY_U32
    .quad .Lty_u16,   TY_U16
    .quad .Lty_u8,    TY_U8
    .quad .Lty_f32,   TY_F32
    .quad .Lty_f64,   TY_F64
    .quad .Lty_sb,    TY_SB
    .quad .Lty_isize, TY_I64
    .quad .Lty_usize, TY_U64
    .quad .Lty_ptr,   TY_I64
    .quad .Lty_bool,  TY_BOOL
    .quad .Lty_str,   TY_STR
    .quad .Lty_void,  TY_VOID
    .quad 0, 0

SEC_RODATA

.Lops_or:     .byte TOK_OR, 0
.Lops_and:    .byte TOK_AND, 0
.Lops_eq:     .byte TOK_EQ, TOK_NEQ, 0
.Lops_cmp:    .byte TOK_LT, TOK_LE, TOK_GT, TOK_GE, 0
.Lops_bitor:  .byte TOK_PIPE, 0
.Lops_bitxor: .byte TOK_CARET, 0
.Lops_bitand: .byte TOK_AMP, 0
.Lops_shift:  .byte TOK_SHL, TOK_SHR, 0
.Lops_term:   .byte TOK_PLUS, TOK_MINUS, TOK_PLUS_WRAP, TOK_MINUS_WRAP, TOK_PLUS_SAT, TOK_MINUS_SAT, 0
.Lops_factor: .byte TOK_STAR, TOK_SLASH, TOK_PERCENT, TOK_STAR_WRAP, TOK_STAR_SAT, 0

.Lcompound_tab:
    .byte TOK_PLUSEQ, TOK_PLUS, TOK_MINUSEQ, TOK_MINUS, TOK_STAREQ, TOK_STAR, TOK_SLASHEQ, TOK_SLASH
    .byte TOK_PERCENTEQ, TOK_PERCENT, TOK_AMPEQ, TOK_AMP, TOK_PIPEEQ, TOK_PIPE, TOK_CARETEQ, TOK_CARET
    .byte TOK_SHLEQ, TOK_SHL, TOK_SHREQ, TOK_SHR, 0, 0
.Lkw_of:        .asciz "of"
.Lkw_mut_old:   .asciz "mut"
.Lty_i64:       .asciz "i64"
.Lty_i32:       .asciz "i32"
.Lty_i16:       .asciz "i16"
.Lty_i8:        .asciz "i8"
.Lty_u64:       .asciz "u64"
.Lty_u32:       .asciz "u32"
.Lty_u16:       .asciz "u16"
.Lty_u8:        .asciz "u8"
.Lty_f32:       .asciz "f32"
.Lty_f64:       .asciz "f64"
.Lty_bool:      .asciz "bool"
.Lty_str:       .asciz "str"
.Lty_void:      .asciz "void"
.Lty_ptr:       .asciz "ptr"

.Lerr_p_code:           .asciz "E0002"
.Lerr_p_cause:          .asciz "syntax did not match the expected Luma grammar rule"
.Lerr_p_help:           .asciz "insert or fix the missing punctuation or keyword at the highlighted position"
.Lerr_exp_ident:        .asciz "expected an identifier"
.Lerr_exp_as:           .asciz "expected 'as' after '*' in namespace import"
.Lerr_exp_from:         .asciz "expected 'from' after the imported names"
.Lerr_imp_max:          .asciz "too many imported names in one program (the limit is 4096)"
.Lerr_exp_path:         .asciz "expected a file path in double quotes"
.Lerr_lib_stmt:         .asciz "statement outside a function in an imported file"
.Lerr_lib_stmt_cause:   .asciz "only the main file may have top-level statements"
.Lerr_lib_stmt_help:    .asciz "move this code into a function; an imported file holds functions, imports and directives"
.Lerr_mod_code:         .asciz "E0305"
.Lerr_pkg_title:        .asciz "cannot resolve local package"
.Lerr_mod_title:        .asciz "cannot find the imported file"
.Lerr_mod_cause:        .asciz "could not read "
.Lerr_mod_help:         .asciz "import paths are relative to the importing file, e.g. import { f } from \"./util.lm\";"
.Lerr_exp_fn:           .asciz "expected 'function' (or 'fn') keyword"
.Lerr_exp_lparen:       .asciz "expected '('"
.Lerr_exp_rparen:       .asciz "expected ')'"
.Lerr_exp_lbrace:       .asciz "expected '{'"
.Lerr_exp_rbrace:       .asciz "expected '}'"
.Lerr_exp_colon:        .asciz "expected ':' before type annotation"
.Lerr_exp_assign:       .asciz "expected '=' in variable declaration"
.Lerr_exp_semi:         .asciz "expected ';' at end of statement"
.Lerr_exp_type:         .asciz "expected a valid type name"
.Lerr_type_help:        .asciz "use a built-in type (i8..u64, isize, usize, bool, str, void) or TypeScript array/slice syntax: T[N], T[], readonly T[]"
.Lerr_exp_limit:        .asciz "expected MIN or MAX after an integer type name"
.Lerr_exp_lbrack:       .asciz "expected '['"
.Lerr_exp_rbrack:       .asciz "expected ']'"
.Lerr_arr_elem:         .asciz "array and slice elements must be integers, bool or str"
.Lerr_arr_elem_help:    .asciz "use an element type such as i64, u8, bool or str (nested arrays are not supported yet)"
.Lerr_arr_len:          .asciz "expected an array length between 1 and 65535"
.Lerr_arr_len_help:     .asciz "write a fixed size, e.g. i64[8] or [0; 8]"
.Lerr_arr_empty:        .asciz "array literals need at least one element"
.Lerr_prop:             .asciz "unknown property"
.Lerr_prop_help:        .asciz "arrays and slices support .len(); integer types support .MIN and .MAX"
.Lerr_bad_target:       .asciz "can only assign to a variable or an array element"
.Lerr_bad_target_help:  .asciz "write `name = value;` or `name[index] = value;`"
.Lerr_limit_help:       .asciz "write e.g. i32.MAX or u8.MIN"
.Lerr_exp_unsafe_body:  .asciz "expected '{', 'const', or 'let' after 'unsafe'"
.Lerr_unsafe_help:      .asciz "write 'unsafe { ... }' for an unsafe block, or 'unsafe const/let x = ...;' for an unsafe binding"
.Lerr_old_mut:          .asciz "'let mut' is no longer used in Luma"
.Lerr_old_mut_cause:    .asciz "Luma uses TypeScript mutability: 'let' is mutable and 'const' is immutable"
.Lerr_old_mut_help:     .asciz "remove 'mut' (use 'let x = ...;' for mutable variables or 'const x = ...;' for immutable ones)"
.Lerr_exp_expr:         .asciz "expected an expression"
.Lerr_expr_help:        .asciz "provide a literal, variable name, function call, or parenthesized expression"
.Lerr_exp_range:        .asciz "expected '..' or '..=' in range for-loop"
.Lerr_range_help:       .asciz "write 'for (const i of 0..10)' (exclusive) or 'for (const i of 0..=10)' (inclusive)"
.Lerr_dup_type:         .asciz "duplicate type name"
.Lerr_dup_var:          .asciz "duplicate enum variant name"
.Lerr_enum_empty:       .asciz "enum must declare at least one variant"
.Lerr_enum_field:       .asciz "enum payload field must be a scalar type (integer, float, bool, str, or unit enum)"
.Lerr_enum_maxf:        .asciz "enum variant can have at most 4 payload fields"
.Lerr_enum_field_help:  .asciz "use scalar types such as i64, f64, bool, or str (up to 4 fields per variant)"
.Lerr_enum_var:         .asciz "unknown variant on enum"
.Lerr_enum_var_help:    .asciz "check the spelling against the variants declared in the enum definition"
.Lerr_exp_case:         .asciz "expected 'case' or 'default' inside switch block"
.Lerr_exp_case_pat:     .asciz "expected a literal or enum variant pattern after 'case'"
.Lerr_exp_colon_case:   .asciz "expected ':' after switch case pattern"
.Lerr_case_help:        .asciz "write 'case 1: ...' or 'case Shape.Circle(r): ...' or 'default: ...'"
.Lerr_exp_struct:       .asciz "expected 'struct' keyword"
.Lerr_dup_field:        .asciz "duplicate field name in struct"
.Lerr_struct_empty:     .asciz "struct must declare at least one field"
.Lerr_struct_field:     .asciz "struct field must be a scalar, enum, or previously declared struct type"
.Lerr_struct_field_help:.asciz "use a numeric, bool, str, enum, or struct type for struct fields"
.Lerr_exp_lt:           .asciz "expected '<' after 'Result'"
.Lerr_exp_gt:           .asciz "expected '>' to close Result<T, E>"
.Lerr_exp_comma:        .asciz "expected ',' between Result ok and error types"
.Lerr_exp_catch:        .asciz "expected 'catch' after 'try { ... }' block"
.Lstr_map:              .asciz "Map"
.Lstr_set:              .asciz "Set"
