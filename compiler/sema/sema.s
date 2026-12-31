# compiler/sema/sema.s - Type Checker & Default Memory-Safety Verifier
# Enforces:
#   - Safe & immutable bindings by default (`let x = 1;`)
#   - Explicit `let mut` for mutable bindings
#   - Explicit `unsafe { ... }` gate for `unsafe let`, `unsafe fn`, `mem_read`, `mem_write`
#   - Strict type checking, arity checking, scope resolution
#   - `@single_core` and `@target("...")` directive processing
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# Sema-only fields in the unused tail of each 64-byte variable slot.
# Immutable aliases point directly to the constructor's slot in g_vars.
.equ SEM_SYNC_FREED, 44   # u32
.equ SEM_SYNC_OWNER, 48   # pointer, or 0 for an untracked i64
.equ SEM_SYNC_NEXT,  56   # next owner freed in this lexical block

SEC_BSS
.p2align 3
s_cur_ret_type:  .quad 0
s_cur_stack_off: .quad 0    # grows downward: -8, -16, ...
s_in_unsafe:     .quad 0    # nesting depth of unsafe blocks/fns
s_loop_depth:    .quad 0    # nesting depth of while/for loops
s_fn_var_total:  .quad 0    # monotonic per-function unique var_id counter
.global g_recv_used
g_recv_used:     .quad 0    # network receive buffers can be reused at the same address
s_cur_fnsym:     .quad 0    # FnSym of the function being checked
s_fn_meta_base:  .quad 0    # this function's first entry in g_var_meta
s_narrow_cnt:    .quad 0    # active null-narrowing stack depth
s_narrow_id:     .space 64 * 4
s_narrow_ty:     .space 64 * 4
s_try_depth:     .quad 0    # nesting depth of try { ... } blocks
s_try_err_ty:    .quad 0    # inferred error type E for current try block
s_gfn_count:     .quad 0    # generic function templates (up to 32)
s_gfns:          .space 32 * 32   # { node(4), ntparams(4), name_ptr(8), name_len(4), def_tok(4), mod(4), pad(4) }
s_gfn_inst_cnt:  .quad 0    # monomorphization cache entries (up to 128)
s_gfn_insts:     .space 128 * 24  # { gfn_idx(4), targs[4](16), fn_idx(4) }
s_closure_hint:  .quad 0    # active flag (0 or 1); followed by 32-bit hint fields
s_hint_nparams:  .quad 0
s_hint_ret:      .quad 0
s_hint_ptypes:   .space 16  # 4 x u32 full 32-bit param types
s_hint_sp:       .quad 0    # stack depth for nested hint push/pop (0..15)
s_hint_stk:      .space 16 * 40  # 16 frames x 40B (active,nparams,ret,ptypes[4])
s_cur_env_vid:   .quad 0    # var_id of __env param in current lambda (0 or 1 if sret)
s_fn_thunks:     .space 1024 * 4  # cached thunk fn_idx+1 per named fn_idx
s_lam_depth:     .quad 0    # active nested lambda sema depth (0..3)
s_lam_hdr:       .space 4 * 128   # saved outer scalar sema globals per depth
s_lam_vars:      .space 4 * 256 * 64   # saved outer g_vars per depth
s_lam_vmeta:     .space 4 * 512 * 4    # saved outer g_var_meta types per depth
s_lam_vimm:      .space 4 * 512        # saved outer g_var_meta imm flags per depth
s_lam_narrow:    .space 4 * 64 * 8     # saved outer narrow_id/ty per depth
s_cap_bound_cnt: .quad 0    # bound-variable stack during capture scan
s_cap_bound_ptr: .space 128 * 8
s_cap_bound_len: .space 128 * 4
s_comb_cnt:      .quad 0    # cached combinator helper functions (up to 128)
s_fn_ht_built:   .quad 0    # number of g_fns entries indexed in s_fn_ht_slots
s_fn_ht_base:    .quad 0    # cached g_fns pointer (invalidates table if reset)
s_fn_ht_slots:   .space 4096 * 4  # O(1) open-addressed (mod, name) -> fn_idx + 1 (0=empty)
s_comb_cache:    .space 128 * 16  # { op(4), param0_ty(4), cb_ty(4), fn_idx(4) }

SEC_TEXT

# sema_fn_hash(rdi=ptr, rsi=len, edx=mod) -> eax (0..4095)
sema_fn_hash:
    mov eax, 2166136261
    xor r8d, r8d
1:  cmp r8, rsi
    jae 2f
    movzx ecx, byte ptr [rdi + r8]
    xor eax, ecx
    imul eax, eax, 16777619
    inc r8
    jmp 1b
2:  imul edx, edx, 16777619
    xor eax, edx
    and eax, 4095
    ret

# sema_sync_fn_ht(): keeps O(1) s_fn_ht_slots in sync with g_fns[0..g_fn_count]
sema_sync_fn_ht:
    push rbx; push r12; push r13; push r14; push r15
    mov r14, qword ptr [rip + g_fn_count]
    mov r15, qword ptr [rip + g_fns]
    cmp r14, 3072
    jae .Lsfht_done                         # >75% full: caller falls back to linear
    mov rbx, qword ptr [rip + s_fn_ht_built]
    cmp r15, qword ptr [rip + s_fn_ht_base]
    jne .Lsfht_reset
    cmp r14, rbx
    jb .Lsfht_reset
    je .Lsfht_done
    jmp .Lsfht_ins_loop
.Lsfht_reset:
    lea rdi, [rip + s_fn_ht_slots]
    xor eax, eax
    mov ecx, 2048                           # 4096 * 4 / 8
    cld
    rep stosq
    mov qword ptr [rip + s_fn_ht_base], r15
    xor ebx, ebx
.Lsfht_ins_loop:
    cmp rbx, r14
    jae .Lsfht_upd
    mov r12, rbx
    shl r12, FN_SHIFT
    add r12, r15
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    movzx edx, byte ptr [r12 + FN_OFF_MOD]
    call sema_fn_hash
    mov r13d, eax
    lea r9, [rip + s_fn_ht_slots]
.Lsfht_probe:
    mov eax, dword ptr [r9 + r13 * 4]
    test eax, eax
    jz .Lsfht_store
    dec eax
    shl rax, FN_SHIFT
    add rax, r15
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    movzx edx, byte ptr [r12 + FN_OFF_MOD]
    cmp ecx, edx
    jne .Lsfht_next
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp ecx, dword ptr [r12 + FN_OFF_NAME_LEN]
    jne .Lsfht_next
    push r9
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, ecx
    mov rdx, qword ptr [r12 + FN_OFF_NAME_PTR]
    call slice_eq
    pop r9
    test eax, eax
    jnz .Lsfht_skip
.Lsfht_next:
    inc r13d
    and r13d, 4095
    jmp .Lsfht_probe
.Lsfht_store:
    lea eax, [rbx + 1]
    mov dword ptr [r9 + r13 * 4], eax
.Lsfht_skip:
    inc rbx
    jmp .Lsfht_ins_loop
.Lsfht_upd:
    mov qword ptr [rip + s_fn_ht_built], r14
.Lsfht_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# find_fn(rdi=name_ptr, rsi=name_len) -> rax (fn_idx or -1)
# O(1) hash lookup for g_cur_mod functions, fallback to imports (or linear if >=3072 fns).
.global sema_find_fn
sema_find_fn:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14, qword ptr [rip + g_fn_count]
    cmp r14, 3072
    jae .Lff_linear
    cmp r14, qword ptr [rip + s_fn_ht_built]
    jne 1f
    mov rax, qword ptr [rip + g_fns]
    cmp rax, qword ptr [rip + s_fn_ht_base]
    je 2f
1:  call sema_sync_fn_ht
2:  mov rdi, r12
    mov rsi, r13
    mov edx, dword ptr [rip + g_cur_mod]
    call sema_fn_hash
    mov ebx, eax
.Lff_ht_probe:
    lea r9, [rip + s_fn_ht_slots]
    mov eax, dword ptr [r9 + rbx * 4]
    test eax, eax
    jz .Lff_imports
    dec eax
    push rax
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lff_ht_next
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp r13d, ecx
    jne .Lff_ht_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz .Lff_ht_hit
.Lff_ht_next:
    pop rax
    inc ebx
    and ebx, 4095
    jmp .Lff_ht_probe
.Lff_ht_hit:
    pop rax
    jmp .Lff_ret
.Lff_linear:
    xor ebx, ebx
.Lff_loop:
    cmp rbx, r14
    jae .Lff_imports
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lff_next
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp r13d, ecx
    jne .Lff_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz .Lff_found
.Lff_next:
    inc rbx
    jmp .Lff_loop
.Lff_found:
    mov rax, rbx
    jmp .Lff_ret
.Lff_imports:
    mov rdi, r12
    mov rsi, r13
    call sema_find_import
    test rax, rax
    js .Lff_none
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    movsxd rax, dword ptr [rcx + rax + IMP_OFF_FN]
    jmp .Lff_ret
.Lff_none:
    mov rax, -1
.Lff_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_find_import(rdi=name_ptr, rsi=name_len) -> rax: resolved import of module g_cur_mod
# with this local name, or -1
sema_find_import:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.Lfi_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lfi_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    add rax, rcx
    cmp dword ptr [rax + IMP_OFF_FN], 0
    jl .Lfi_next
    mov ecx, dword ptr [rax + IMP_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lfi_next
    mov eax, dword ptr [rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    cmp r13d, ecx
    jne .Lfi_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    call slice_eq
    test eax, eax
    jnz .Lfi_found
.Lfi_next:
    inc rbx
    jmp .Lfi_loop
.Lfi_found:
    mov rax, rbx
    jmp .Lfi_ret
.Lfi_none:
    mov rax, -1
.Lfi_ret:
    pop r13
    pop r12
    pop rbx
    ret

# sema_find_ns_import(rdi=name_ptr, rsi=name_len) -> rax: namespace import index in g_imp_tab, or -1
sema_find_ns_import:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.Lfni_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lfni_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    add rax, rcx
    cmp dword ptr [rax + IMP_OFF_FN], -2
    jne .Lfni_next
    mov ecx, dword ptr [rax + IMP_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lfni_next
    mov eax, dword ptr [rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    cmp r13d, ecx
    jne .Lfni_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    call slice_eq
    test eax, eax
    jnz .Lfni_found
.Lfni_next:
    inc rbx
    jmp .Lfni_loop
.Lfni_found:
    mov rax, rbx
    jmp .Lfni_ret
.Lfni_none:
    mov rax, -1
.Lfni_ret:
    pop r13
    pop r12
    pop rbx
    ret

# sema_builtin_module(eax=import target) -> rdx=member table or null.
.global sema_builtin_module
sema_builtin_module:
    xor edx, edx
    sub eax, MOD_BUILTIN_NET
    cmp eax, MOD_BUILTIN_REGEX - MOD_BUILTIN_NET
    ja 1f
    lea rdx, [rip + .Lbi_modules]
    mov rdx, qword ptr [rdx + rax * 8]
1:  ret

# sema_tab_builtin_by_name(rdi=ptr, rsi=len, rdx=table) -> eax (BUILTIN_* or 0)
sema_tab_builtin_by_name:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
.Lsnb_loop:
    mov rdx, qword ptr [rbx]
    test rdx, rdx
    jz .Lsnb_none
    mov rdi, r12
    mov rsi, r13
    call slice_eq_cstr
    test eax, eax
    jnz .Lsnb_hit
    add rbx, 16
    jmp .Lsnb_loop
.Lsnb_hit:
    mov eax, dword ptr [rbx + 8]
    jmp .Lsnb_ret
.Lsnb_none:
    xor eax, eax
.Lsnb_ret:
    pop r13
    pop r12
    pop rbx
    ret

# sema_net_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_NET_* or 0)
sema_net_builtin_by_name:
    lea rdx, [rip + .Lbi_net_tab]
    jmp sema_tab_builtin_by_name

# sema_fs_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_FS_* or 0)
sema_fs_builtin_by_name:
    lea rdx, [rip + .Lbi_fs_tab]
    jmp sema_tab_builtin_by_name

# sema_os_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_OS_* or 0)
sema_os_builtin_by_name:
    lea rdx, [rip + .Lbi_os_tab]
    jmp sema_tab_builtin_by_name

# sema_uefi_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_UEFI_* or 0)
sema_uefi_builtin_by_name:
    lea rdx, [rip + .Lbi_uefi_tab]
    jmp sema_tab_builtin_by_name

# resolve_imports(): bind every imported name to the exported function or builtin it names
resolve_imports:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx
.Lri_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lri_done
    mov r12, rbx
    shl r12, IMP_SHIFT
    lea rax, [rip + g_imp_tab]
    add r12, rax                            # r12 = import entry

    # Namespace import (`import * as ns from "..."` / `import ns from "..."`)
    cmp dword ptr [r12 + IMP_OFF_REMOTE], -1
    je .Lri_ns

    mov eax, dword ptr [r12 + IMP_OFF_TARGET]
    call sema_builtin_module
    test rdx, rdx
    jnz .Lri_bi_named

    mov eax, dword ptr [r12 + IMP_OFF_TARGET]
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r12 + IMP_OFF_REMOTE]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    mov r13, rax
    mov eax, dword ptr [r12 + IMP_OFF_MOD]
    mov qword ptr [rip + g_cur_mod], rax
    test r13, r13
    js .Lri_missing
    cmp r13, 0x10000
    jae .Lri_missing
    mov rax, r13
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp ecx, dword ptr [r12 + IMP_OFF_TARGET]
    jne .Lri_missing                        # imported there, not defined there
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT
    jz .Lri_private
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    test rax, rax
    jns .Lri_dup
    mov dword ptr [r12 + IMP_OFF_FN], r13d
    jmp .Lri_next

.Lri_ns:
    mov eax, dword ptr [r12 + IMP_OFF_MOD]
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_ns_import
    test rax, rax
    jns .Lri_ns_dup
    mov dword ptr [r12 + IMP_OFF_FN], -2    # resolved namespace
    jmp .Lri_next
.Lri_ns_dup:
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    mov r9d, dword ptr [rcx + rax + IMP_OFF_LOCAL]
    inc r9
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_imp_title]
    lea rcx, [rip + .Le_dup_imp_cause]
    lea r8, [rip + .Le_dup_imp_help]
    jmp .Lri_report

.Lri_bi_named:
    push rdx
    mov eax, dword ptr [r12 + IMP_OFF_MOD]
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r12 + IMP_OFF_REMOTE]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    pop rdx
    call sema_tab_builtin_by_name
    test eax, eax
    jz .Lri_missing
    mov r13d, eax                           # BUILTIN_*
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    test rax, rax
    jns .Lri_dup
    mov dword ptr [r12 + IMP_OFF_FN], r13d
    jmp .Lri_next
.Lri_dup:
    mov r13, rax
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    call sema_def_tok_of
    lea r9, [rax + 1]
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_imp_title]
    lea rcx, [rip + .Le_dup_imp_cause]
    lea r8, [rip + .Le_dup_imp_help]
    jmp .Lri_report
.Lri_missing:
    mov edi, dword ptr [r12 + IMP_OFF_REMOTE]
    lea rsi, [rip + .Le_imp_code]
    lea rdx, [rip + .Le_imp_none_title]
    lea rcx, [rip + .Le_imp_none_cause]
    lea r8, [rip + .Le_imp_none_help]
    xor r9d, r9d
    jmp .Lri_report
.Lri_private:
    mov r9d, dword ptr [rax + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + IMP_OFF_REMOTE]
    lea rsi, [rip + .Le_imp_code]
    lea rdx, [rip + .Le_imp_priv_title]
    lea rcx, [rip + .Le_imp_priv_cause]
    lea r8, [rip + .Le_imp_priv_help]
.Lri_report:
    push 0
    push 0
    call diag_report_tok
    add rsp, 16
.Lri_next:
    inc rbx
    jmp .Lri_loop
.Lri_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_def_tok_of(r13=fn idx found for a clashing name) -> rax: token to show as the earlier
# definition: the function's name, or the local name of the import it came from
sema_def_tok_of:
    cmp r13, 0x10000
    jae 2f
    mov rax, r13
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    mov edx, dword ptr [rax + FN_OFF_DEF_TOK]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne 1f
    mov eax, edx
    ret
2:  xor edx, edx
1:  push rdx
    mov rax, rdi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_import
    pop rdx
    test rax, rax
    js 2f
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    mov eax, dword ptr [rcx + rax + IMP_OFF_LOCAL]
    ret
2:  mov eax, edx
    ret

# find_var(rdi=name_ptr, rsi=name_len) -> rax (var_idx or -1, searches innermost first)
find_var:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, qword ptr [rip + g_var_count]
    dec rbx
.Lfv_loop:
    cmp rbx, 0
    jl .Lfv_none
    mov rax, rbx
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_NAME_LEN]
    cmp r13d, ecx
    jne .Lfv_next
    mov rdx, qword ptr [rax + VAR_OFF_NAME_PTR]
    test r13d, r13d
    jz .Lfv_found
    mov r8b, byte ptr [r12]
    cmp r8b, byte ptr [rdx]
    jne .Lfv_next
    mov rdi, r12
    mov rsi, r13
    call slice_eq
    test eax, eax
    jnz .Lfv_found
.Lfv_next:
    dec rbx
    jmp .Lfv_loop
.Lfv_found:
    mov rax, rbx
    jmp .Lfv_ret
.Lfv_none:
    mov rax, -1
.Lfv_ret:
    pop r13
    pop r12
    pop rbx
    ret

# add_var(rdi=tok_idx, esi=type_id, edx=flags) -> rax (var_idx)
add_var:
    push rbx
    push r12
    push r13
    mov r12, rdi            # tok_idx
    mov r13d, esi           # type_id
    mov ebx, edx            # flags

    # Allocate stack slot AND monotonic unique per-function var_id
    mov rax, qword ptr [rip + s_cur_stack_off]
    sub rax, 8
    mov qword ptr [rip + s_cur_stack_off], rax
    mov r8d, eax            # stack_off (negative)

    mov r11, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    push r11                # save unique var_id

    mov rcx, r12
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov r9, qword ptr [rcx + TOK_OFF_PTR]
    mov r10d, dword ptr [rcx + TOK_OFF_LEN]

    mov rax, qword ptr [rip + g_var_count]
    mov r11, rax
    inc r11
    mov qword ptr [rip + g_var_count], r11

    mov rdx, rax
    shl rdx, VAR_SHIFT
    add rdx, qword ptr [rip + g_vars]
    mov qword ptr [rdx + VAR_OFF_NAME_PTR], r9
    mov dword ptr [rdx + VAR_OFF_NAME_LEN], r10d
    mov dword ptr [rdx + VAR_OFF_DEF_TOK], r12d
    mov dword ptr [rdx + VAR_OFF_TYPE], r13d
    mov dword ptr [rdx + VAR_OFF_FLAGS], ebx
    mov rcx, qword ptr [rip + g_scope_depth]
    mov dword ptr [rdx + VAR_OFF_SCOPE], ecx
    mov dword ptr [rdx + VAR_OFF_STACKOFF], r8d
    mov rcx, qword ptr [rip + g_cur_fn_tok]
    mov dword ptr [rdx + VAR_OFF_OWNER_FN], ecx
    mov dword ptr [rdx + VAR_OFF_VEC_BORROWS], 0
    pop rcx
    mov dword ptr [rdx + VAR_OFF_ID], ecx
    mov dword ptr [rdx + SEM_SYNC_FREED], 0
    mov qword ptr [rdx + SEM_SYNC_OWNER], 0

    # Record the type for codegen layout; slices also reserve a hidden length variable
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    add r9, rcx
    mov dword ptr [r8 + r9 * 4], r13d
    xor r10d, r10d
    test ebx, FLAG_MUT
    setz r10b
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], r10b
    # Aggregates (data enums, structs): flag function; params are passed by reference (pointer)
    push rax
    mov edi, r13d
    call ty_agg_size
    test eax, eax
    pop rax
    jz .Lav_chk_slice
    mov r11, qword ptr [rip + s_cur_fnsym]
    test r11, r11
    jz 1f
    or dword ptr [r11 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
1:  test ebx, FLAG_PARAM
    jz .Lav_done
    mov ecx, r13d
    or ecx, VMETA_BYREF
    mov dword ptr [r8 + r9 * 4], ecx
    jmp .Lav_done
.Lav_chk_slice:
    movzx r10d, r13b
    cmp r10d, TY_SLICE_BASE
    jb .Lav_done
    cmp r10d, TY_ARRAY_BASE + 16
    jae .Lav_done
    mov r11, qword ptr [rip + s_cur_fnsym]
    test r11, r11
    jz .Lav_flagged
    or dword ptr [r11 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
.Lav_flagged:
    cmp r10d, TY_ARRAY_BASE
    jae .Lav_done
    inc qword ptr [rip + s_fn_var_total]
    mov dword ptr [r8 + r9 * 4 + 4], TY_I64
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF + 1], 0
.Lav_done:

    pop r13
    pop r12
    pop rbx
    ret

# sema_alloc_temp_var(edi=type) -> eax (unique per-function var_id)
sema_alloc_temp_var:
    push rbx
    push r12
    mov r12d, edi
    mov rbx, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    sub qword ptr [rip + s_cur_stack_off], 8
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    add r9, rbx
    mov dword ptr [r8 + r9 * 4], r12d
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 0
    mov edi, r12d
    call ty_agg_size
    test eax, eax
    jz 1f
    mov r11, qword ptr [rip + s_cur_fnsym]
    test r11, r11
    jz 1f
    or dword ptr [r11 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
1:  mov eax, ebx
    pop r12
    pop rbx
    ret

# process_directive(rdi=node_ptr)
process_directive:
    push rbx
    push r12
    mov rbx, rdi
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12, rax            # directive name tok

    # @singleCore (the older spelling @single_core is still accepted)
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_single_core]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpd_set_single
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_single_core_old]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_chk_target
.Lpd_set_single:
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpd_done

.Lpd_chk_target:
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_luma]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_chk_target2
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1
    je .Lpd_done
    push rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_STRING
    jne .Lpd_luma_chk
    inc rdi
    sub esi, 2
.Lpd_luma_chk:
    call version_check_min
    pop rdi                 # arg tok idx
    test eax, eax
    jz .Lpd_done
    # Compiler too old for @luma("...") -> E0502
    lea rsi, [rip + .Le_ver_code]
    lea rdx, [rip + .Le_ver_title]
    lea rcx, [rip + .Le_ver_cause]
    lea r8, [rip + .Le_ver_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Lpd_done

.Lpd_chk_target2:
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_target]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_done

    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1
    je .Lpd_target_syntax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    # Overrides replace a target name, but the directive must still parse.
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT
    je .Lpd_tcmp
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_STRING
    jne .Lpd_target_syntax
    inc rdi
    sub esi, 2
.Lpd_tcmp:
    cmp qword ptr [rip + m_cli_target], -1
    jne .Lpd_done
    call target_parse_slice
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [rbx + NODE_OFF_A]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_target_title]
    lea rcx, [rip + .Le_target_cause]
    jmp .Lpd_target_error
.Lpd_target_syntax:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_target_syntax_code]
    lea rdx, [rip + .Le_target_syntax_title]
    lea rcx, [rip + .Le_target_syntax_cause]
.Lpd_target_error:
    lea r8, [rip + .Le_target_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Lpd_done
1:
    mov qword ptr [rip + g_target], rax
.Lpd_done:
    pop r12
    pop rbx
    ret

# sema_run(rdi=CLI target override or -1) -> rax (0 ok, -1 err)
.global sema_run
sema_run:
    mov qword ptr [rip + g_recv_used], 0
    mov qword ptr [rip + s_gfn_count], 0
    mov qword ptr [rip + s_gfn_inst_cnt], 0
    mov qword ptr [rip + s_closure_hint], 0
    mov qword ptr [rip + s_hint_sp], 0
    mov qword ptr [rip + s_lam_depth], 0
    mov qword ptr [rip + s_comb_cnt], 0
    push rdi
    lea rdi, [rip + s_fn_thunks]
    xor eax, eax
    mov ecx, 512
    rep stosq
    pop rdi
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rdi

    # --- Pass 1: Process directives & register all functions ---
    mov rax, qword ptr [rip + g_root_node]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r12, qword ptr [rax + NODE_OFF_A]   # first top-level node idx

.Ls1_loop:
    cmp r12, -1
    je .Ls1_done
    mov r13, r12
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]      # r13 = node ptr

    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_DIRECTIVE
    jne .Ls1_chk_fn
    mov rdi, r13
    call process_directive
    jmp .Ls1_next

.Ls1_chk_fn:
    cmp eax, NODE_FN
    jne .Ls1_next

    # Generic function template: store in s_gfns (monomorphized on demand in Pass 2)
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_GENERIC
    jz .Ls1_non_generic
    mov edi, dword ptr [r13 + NODE_OFF_TOK]
    call mod_of_tok
    mov rdx, rax
    mov rbx, qword ptr [rip + s_gfn_count]
    cmp rbx, 32
    jae .Ls1_next
    inc qword ptr [rip + s_gfn_count]
    shl rbx, 5                              # 32B per GFn entry
    lea rcx, [rip + s_gfns]
    add rcx, rbx
    mov eax, dword ptr [r13 + NODE_OFF_TOK]
    mov dword ptr [rcx + 20], eax           # def_tok
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r8, qword ptr [rax + TOK_OFF_PTR]
    mov r9d, dword ptr [rax + TOK_OFF_LEN]
    mov dword ptr [rcx + 0], r12d           # node_idx
    mov eax, dword ptr [r13 + NODE_OFF_D]
    mov dword ptr [rcx + 4], eax            # ntparams
    mov qword ptr [rcx + 8], r8             # name_ptr
    mov dword ptr [rcx + 16], r9d           # name_len
    mov dword ptr [rcx + 24], edx           # mod
    jmp .Ls1_next
.Ls1_non_generic:

    mov edi, dword ptr [r13 + NODE_OFF_TOK]
    call mod_of_tok
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r13 + NODE_OFF_TOK]
    mov r14, rax                            # def_tok
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call sema_find_fn
    pop rsi
    pop rdi
    cmp rax, -1
    je .Ls1_reg_fn

    # Duplicate function error E0202
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r9d, dword ptr [rax + FN_OFF_DEF_TOK]
    inc r9                  # def_tok_plus1
    mov rdi, r14
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_fn_title]
    lea rcx, [rip + .Le_dup_fn_cause]
    lea r8, [rip + .Le_dup_fn_help]
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Ls1_next

.Ls1_reg_fn:
    mov rbx, qword ptr [rip + g_fn_count]
    mov rcx, rbx
    inc rcx
    mov qword ptr [rip + g_fn_count], rcx

    mov dword ptr [r13 + NODE_OFF_SYM], ebx # record fn_idx on NODE_FN

    mov r15, rbx
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]        # r15 = FnSym ptr
    mov qword ptr [r15 + FN_OFF_NAME_PTR], rdi
    mov dword ptr [r15 + FN_OFF_NAME_LEN], esi
    mov dword ptr [r15 + FN_OFF_DEF_TOK], r14d
    mov dword ptr [r15 + FN_OFF_NODE], r12d
    mov eax, dword ptr [r13 + NODE_OFF_C]
    mov dword ptr [r15 + FN_OFF_RET_TYPE], eax
    mov eax, dword ptr [r13 + NODE_OFF_EXTRA]
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov eax, dword ptr [r13 + NODE_OFF_FLAGS]
    mov dword ptr [r15 + FN_OFF_FLAGS], eax
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov dword ptr [r15 + FN_OFF_VMETA], 0
    mov dword ptr [r15 + FN_OFF_CALLED], 0
    mov rax, qword ptr [rip + g_cur_mod]
    mov byte ptr [r15 + FN_OFF_MOD], al

    # Functions return scalars only for now
    mov eax, dword ptr [r15 + FN_OFF_RET_TYPE]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Ls1_ret_ok
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Ls1_ret_ok
    mov rdi, r14
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_ret_title]
    lea rcx, [rip + .Le_arr_ret_cause]
    lea r8, [rip + .Le_arr_ret_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Ls1_ret_ok:
    # Aggregate return values use a hidden sret pointer in ABI reg 0
    mov edi, dword ptr [r15 + FN_OFF_RET_TYPE]
    call ty_agg_size
    xor ebx, ebx                            # ABI slots
    test eax, eax
    jz .Ls1_no_sret
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
    mov ebx, 1
.Ls1_no_sret:

    # Copy up to 8 param types; count ABI registers (a slice uses two)
    mov rcx, qword ptr [r13 + NODE_OFF_A]   # first param node idx
    xor edx, edx
.Ls1_pt_loop:
    cmp rcx, -1
    je .Ls1_pt_done
    mov rax, rcx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r8d, dword ptr [rax + NODE_OFF_TYPE]
    inc ebx
    movzx r9d, r8b
    cmp r9d, TY_SLICE_BASE
    jb .Ls1_pt_store
    cmp r9d, TY_ARRAY_BASE + 16
    jae .Ls1_pt_store
    cmp r9d, TY_ARRAY_BASE
    jae .Ls1_pt_array
    inc ebx
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
    jmp .Ls1_pt_store
.Ls1_pt_array:
    push rax
    push rcx
    push rdx
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_param_title]
    lea rcx, [rip + .Le_arr_param_cause]
    lea r8, [rip + .Le_arr_param_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    pop rdx
    pop rcx
    pop rax
    mov r8d, TY_I64
.Ls1_pt_store:
    cmp edx, 8
    jae .Ls1_pt_next
    mov byte ptr [r15 + FN_OFF_PTYPES + rdx], r8b
    inc edx
.Ls1_pt_next:
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Ls1_pt_loop

.Ls1_pt_done:
    # Luma functions pass up to 6 register args; extern "C" functions support up to 16 scalar args
    test dword ptr [r15 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Ls1_pt_extern_chk
    cmp ebx, 6
    jbe .Ls1_next
    jmp .Ls1_pt_too_many
.Ls1_pt_extern_chk:
    cmp ebx, 16
    jbe .Ls1_next
    lea rdx, [rip + .Le_ext_count]
    lea rcx, [rip + .Le_ext_limit]
    lea r8, [rip + .Le_ext_reduce]
    jmp .Ls1_pt_report
.Ls1_pt_too_many:
    lea rdx, [rip + .Le_np_title]
    lea rcx, [rip + .Le_np_cause]
    lea r8, [rip + .Le_np_help]
.Ls1_pt_report:
    mov rdi, r14
    lea rsi, [rip + .Le_np_code]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8

.Ls1_next:
    movsxd r12, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Ls1_loop

.Ls1_done:
    # Resolve --target after @target directives, before target-specific checks.
    pop rax
    cmp rax, -1
    je 1f
    mov qword ptr [rip + g_target], rax
1:
    call resolve_imports

    # --- Pass 2: Type-check & safety-check every function body ---
    xor r12d, r12d
.Ls2_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Ls2_done

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]        # r13 = FnSym ptr
    movzx edi, byte ptr [r13 + FN_OFF_MOD]
    call mod_set

    # Extern declarations have a signature but no body.
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jz 10f
    mov rdi, r13
    call sema_check_extern
    jmp .Ls2_next
10: test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_CHECKED
    jnz .Ls2_next

.Ls2_defined_fn:
    # Set current enclosing function for rich 'used by:' diagnostics
    mov eax, dword ptr [r13 + FN_OFF_DEF_TOK]
    inc eax
    mov qword ptr [rip + g_cur_fn_tok], rax

    mov eax, dword ptr [r13 + FN_OFF_RET_TYPE]
    mov qword ptr [rip + s_cur_ret_type], rax
    mov qword ptr [rip + g_var_count], 0
    mov qword ptr [rip + g_scope_depth], 0
    mov qword ptr [rip + s_cur_stack_off], 0
    mov qword ptr [rip + s_loop_depth], 0
    mov qword ptr [rip + s_fn_var_total], 0
    mov qword ptr [rip + s_narrow_cnt], 0
    mov qword ptr [rip + s_try_depth], 0
    mov qword ptr [rip + s_try_err_ty], TY_UNKNOWN
    mov qword ptr [rip + s_cur_fnsym], r13
    mov rax, qword ptr [rip + g_vmeta_count]
    mov qword ptr [rip + s_fn_meta_base], rax
    mov dword ptr [r13 + FN_OFF_VMETA], eax

    # If function itself is `unsafe fn`, start with s_in_unsafe = 1
    xor eax, eax
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_UNSAFE
    jz .Ls2_set_un
    mov eax, 1
.Ls2_set_un:
    mov qword ptr [rip + s_in_unsafe], rax

    # Register function parameters in scope 0
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r14, rax                            # r14 = NODE_FN ptr
    mov r15, qword ptr [r14 + NODE_OFF_A]   # first param node idx

    # Aggregate-returning functions reserve var_id 0 for the hidden sret pointer
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Ls2_param_loop
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 1

.Ls2_param_loop:
    cmp r15, -1
    je .Ls2_body
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rbx + NODE_OFF_TYPE]
    mov edx, dword ptr [rbx + NODE_OFF_FLAGS]
    and edx, FLAG_MUT
    test edx, edx
    jz 1f
    # `mut` parameters are supported for struct, Vec<T>, StringBuilder, Map<K, V>, and Set<T>
    movzx eax, sil
    cmp eax, TY_SB
    jb 2f
    cmp eax, TY_SLICE_BASE
    jb 1f
    cmp esi, TY_STRUCT_BASE
    jb 2f
    cmp esi, TY_ENUM_BASE
    jb 1f
2:  push rsi
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_mut_param_title]
    lea rcx, [rip + .Le_mut_param_cause]
    lea r8, [rip + .Le_mut_param_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rsi
    xor edx, edx
1:  or edx, FLAG_PARAM
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov dword ptr [rbx + NODE_OFF_AUX], ecx # save param stack offset on NODE_PARAM
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [rbx + NODE_OFF_SYM], ecx # save unique param var_id on NODE_PARAM
    movsxd r15, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Ls2_param_loop

.Ls2_body:
    mov rdi, qword ptr [r14 + NODE_OFF_B]   # body NODE_BLOCK idx
    call sema_block

    # Compute 16-byte aligned stack frame size & store total unique var_ids
    mov rax, qword ptr [rip + s_fn_var_total]
    mov word ptr [r13 + FN_OFF_NVARS], ax
    add qword ptr [rip + g_vmeta_count], rax
    mov rax, qword ptr [rip + s_cur_stack_off]
    neg rax
    add rax, 15
    and rax, -16
    mov dword ptr [r13 + FN_OFF_FRAME], eax

.Ls2_next:
    inc r12
    jmp .Ls2_loop

.Ls2_done:
    xor edi, edi
    call mod_set
    cmp qword ptr [rip + g_err_count], 0
    jne .Ls_fail
    xor eax, eax
    jmp .Ls_ret
.Ls_fail:
    mov rax, -1
.Ls_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_check_extern(rdi=FnSym): Windows x64 imports use simple DLL basenames
# and scalar values. In particular, a slice would occupy two ABI slots.
sema_check_extern:
    mov eax, dword ptr [rdi + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rax + NODE_OFF_D]
    test rdx, rdx
    jz .Lext_types
    mov ecx, dword ptr [rdx + TOK_OFF_LEN]
    sub ecx, 2                               # strip quotes
    cmp ecx, 5
    jb .Lext_bad_name
    mov rsi, qword ptr [rdx + TOK_OFF_PTR]
    inc rsi
    mov edx, dword ptr [rsi + rcx - 4]
    or edx, 0x20202000
    cmp edx, 0x6c6c642e                      # ".dll", case insensitive
    jne .Lext_bad_name
.Lext_name_char:
    movzx edx, byte ptr [rsi]
    inc rsi
    cmp dl, '.'; je 1f
    cmp dl, '_'; je 1f
    cmp dl, '-'; je 1f
    cmp dl, '0'; jb .Lext_bad_name
    cmp dl, '9'; jbe 1f
    or dl, 32
    cmp dl, 'a'; jb .Lext_bad_name
    cmp dl, 'z'; ja .Lext_bad_name
1:  dec ecx
    jnz .Lext_name_char
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lext_bad_target
.Lext_types:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lext_ok
    cmp dword ptr [rdi + FN_OFF_RET_TYPE], TY_F64
    ja .Lext_bad_type
    mov rcx, qword ptr [rax + NODE_OFF_A]
.Lext_param:
    cmp rcx, -1
    je .Lext_ok
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_TYPE]
    dec eax
    cmp eax, TY_F64 - 1
    ja .Lext_bad_type
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp .Lext_param
.Lext_ok:
    ret
.Lext_bad_name:
    lea rdx, [rip + .Le_dll_name]
    lea rcx, [rip + .Le_dll_chars]
    lea r8, [rip + .Le_dll_example]
    jmp .Lext_report
.Lext_bad_target:
    lea rdx, [rip + .Le_dll_target]
    lea rcx, [rip + .Le_dll_platform]
    lea r8, [rip + .Le_dll_build]
    jmp .Lext_report
.Lext_bad_type:
    lea rdx, [rip + .Le_dll_type]
    lea rcx, [rip + .Le_dll_scalar]
    lea r8, [rip + .Le_dll_ptr]
.Lext_report:
    mov edi, dword ptr [rdi + FN_OFF_DEF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    ret

# Resolve an immutable alias by its unique ID, even if the name is shadowed.
# rdi = expression node, rax = constructor slot or 0.
sema_sync_owner:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne .Lsync_no_owner
    mov edx, dword ptr [rdi + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + g_var_count]
.Lsync_lookup:
    dec rcx
    js .Lsync_no_owner
    mov rax, rcx
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    cmp dword ptr [rax + VAR_OFF_ID], edx
    jne .Lsync_lookup
    mov rax, qword ptr [rax + SEM_SYNC_OWNER]
    ret
.Lsync_no_owner:
    xor eax, eax
    ret

# rax = new variable slot, r12 = declaration. Mutable bindings, computed
# values and arguments are plain integers with unknown provenance.
sema_sync_bind:
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lsync_bound
    cmp dword ptr [rax + VAR_OFF_TYPE], TY_I64
    jne .Lsync_bound
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lsync_bound
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne .Lsync_alias
    mov edx, dword ptr [rdi + NODE_OFF_SYM]
    cmp edx, BUILTIN_SYNC_ATOMIC_NEW
    je .Lsync_new
    cmp edx, BUILTIN_SYNC_MUTEX_NEW
    je .Lsync_new
    cmp edx, BUILTIN_SYNC_CHAN_NEW
    jne .Lsync_bound
.Lsync_new:
    mov qword ptr [rax + SEM_SYNC_OWNER], rax
.Lsync_bound:
    ret
.Lsync_alias:
    push rax
    call sema_sync_owner
    pop rcx
    mov qword ptr [rcx + SEM_SYNC_OWNER], rax
    ret

# A sync operation consumes its first argument as the handle.
sema_sync_arg:
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    cmp rdi, -1
    je .Lsync_no_owner
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    jmp sema_sync_owner

# sema_block(rdi=block_node_idx)
sema_block:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lsb_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]

    # Save scope, var_count, and null-narrowing stack depth
    mov r13, qword ptr [rip + g_var_count]
    push qword ptr [rip + s_narrow_cnt]
    push 0                         # owners freed in this block
    inc qword ptr [rip + g_scope_depth]

    # Track unsafe block entry
    xor r14d, r14d
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE
    jz .Lsb_walk
    mov r14d, 1
    inc qword ptr [rip + s_in_unsafe]

.Lsb_walk:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsb_loop:
    cmp rbx, -1
    je .Lsb_exit
    mov rdi, rbx
    call sema_stmt
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]

    # Only a standalone free definitely executes on the path to the next
    # statement. Closing a channel leaves its queued values readable.
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT
    jne .Lsb_loop
    mov rdi, qword ptr [rax + NODE_OFF_A]
    cmp rdi, -1
    je .Lsb_loop
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne .Lsb_loop
    mov edx, dword ptr [rdi + NODE_OFF_SYM]
    cmp edx, BUILTIN_SYNC_ATOMIC_FREE
    je .Lsb_free
    cmp edx, BUILTIN_SYNC_MUTEX_FREE
    je .Lsb_free
    cmp edx, BUILTIN_SYNC_CHAN_FREE
    jne .Lsb_loop
.Lsb_free:
    call sema_sync_arg
    test rax, rax
    jz .Lsb_loop
    cmp dword ptr [rax + SEM_SYNC_FREED], 0
    jne .Lsb_loop                  # already diagnosed, never link twice
    mov dword ptr [rax + SEM_SYNC_FREED], 1
    mov rdx, qword ptr [rsp]
    mov qword ptr [rax + SEM_SYNC_NEXT], rdx
    mov qword ptr [rsp], rax
    jmp .Lsb_loop

.Lsb_exit:
    # A release inside a branch cannot establish the lifetime on another
    # branch. Preserve any releases inherited from the enclosing scope.
    pop rcx
.Lsb_restore:
    test rcx, rcx
    jz .Lsb_restore_done
    mov dword ptr [rcx + SEM_SYNC_FREED], 0
    mov rcx, qword ptr [rcx + SEM_SYNC_NEXT]
    jmp .Lsb_restore
.Lsb_restore_done:
    test r14d, r14d
    jz .Lsb_pop_scope
    dec qword ptr [rip + s_in_unsafe]
.Lsb_pop_scope:
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + s_narrow_cnt]
    mov qword ptr [rip + g_var_count], r13
.Lsb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_stmt(rdi=stmt_node_idx)
sema_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lss_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK
    je .Lss_block
    cmp eax, NODE_LET
    je .Lss_let
    cmp eax, NODE_ASSIGN
    je .Lss_assign
    cmp eax, NODE_RETURN
    je .Lss_return
    cmp eax, NODE_IF
    je .Lss_if
    cmp eax, NODE_WHILE
    je .Lss_while
    cmp eax, NODE_FOR
    je .Lss_for
    cmp eax, NODE_FOR_RANGE
    je .Lss_for_range
    cmp eax, NODE_BREAK
    je .Lss_brk_cnt
    cmp eax, NODE_CONTINUE
    je .Lss_brk_cnt
    cmp eax, NODE_INDEX_ASSIGN
    je .Lss_index_assign
    cmp eax, NODE_FIELD_ASSIGN
    je .Lss_field_assign
    cmp eax, NODE_FOR_EACH
    je .Lss_for_each
    cmp eax, NODE_SWITCH
    je .Lss_switch
    cmp eax, NODE_TRY
    je .Lss_try
    cmp eax, NODE_EXPR_STMT
    je .Lss_expr
    jmp .Lss_ret

.Lss_block:
    call sema_block
    jmp .Lss_ret

.Lss_let:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lss_let_plain
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lss_let_plain
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_array_lit
    mov r14d, eax
    cmp eax, -1
    jne .Lss_let_arr_ok
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lss_let_ty_err
.Lss_let_arr_ok:
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup

.Lss_let_plain:
    # Evaluate init expression first (pass closure hint if declared type is a function type)
    call sema_hint_push
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_hint_try_type
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    mov r13d, eax           # inferred init type
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lss_let_not_slice
    cmp ecx, TY_ARRAY_BASE
    jae .Lss_let_not_slice
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_slice_var_title]
    lea rcx, [rip + .Le_slice_var_cause]
    lea r8, [rip + .Le_slice_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r13d, TY_I64
.Lss_let_not_slice:

    # Determine declared vs inferred type
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r14d, TY_UNKNOWN
    jne .Lss_let_chk_ty
    cmp r13d, TY_NULL
    je .Lss_let_infer_err
    cmp r13d, TY_UNKNOWN
    je .Lss_let_infer_err
    mov r14d, r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup
.Lss_let_infer_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_infer_title]
    lea rcx, [rip + .Le_infer_cause]
    lea r8, [rip + .Le_infer_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r14d, TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup

.Lss_let_chk_ty:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    call sema_coerce
    cmp eax, -1
    jne .Lss_let_dup
.Lss_let_ty_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_let_title]
    lea rcx, [rip + .Le_ty_let_cause]
    lea r8, [rip + .Le_ty_let_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_let_dup:
    # Check duplicate variable in current scope
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lss_let_add
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_SCOPE]
    cmp rcx, qword ptr [rip + g_scope_depth]
    jne .Lss_let_add

    # Duplicate variable in same scope -> E0202
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_var_title]
    lea rcx, [rip + .Le_dup_var_cause]
    lea r8, [rip + .Le_dup_var_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_let_add:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov esi, r14d
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    call sema_sync_bind
    jmp .Lss_ret

.Lss_assign:
    # Check RHS first (array literals are checked against the variable's type later)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    je .Lss_as_lookup
    # Peek target var type so `f = (x) => x + 1;` gets closure parameter hints
    call sema_hint_push
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je 1f
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov edi, dword ptr [rax + VAR_OFF_TYPE]
    call sema_hint_try_type
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    mov r13d, eax           # rhs type
.Lss_as_lookup:

    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    jne .Lss_as_found

    # Undeclared variable -> E0301
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_as_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rbx + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov ecx, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], ecx

    # Safety Check 1: unsafe let variable assigned outside unsafe { ... }
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz .Lss_as_mut
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lss_as_mut
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_as_mut:
    # Safety Check 2: immutable by default
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_as_type
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_as_type:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lss_as_coerce
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [rbx + VAR_OFF_TYPE]
    call sema_array_lit
    cmp eax, -1
    jne .Lss_ret
    jmp .Lss_as_type_err
.Lss_as_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [rbx + VAR_OFF_TYPE]
    call sema_coerce
    cmp eax, -1
    je .Lss_as_type_err
    # Reassigning an optional T? invalidates any active null-narrowing for that variable
    mov edi, dword ptr [rbx + VAR_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jz .Lss_ret
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    xor esi, esi
    call sema_narrow_push
    jmp .Lss_ret
.Lss_as_type_err:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_as_title]
    lea rcx, [rip + .Le_ty_as_cause]
    lea r8, [rip + .Le_ty_as_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lss_ret_void
    call sema_hint_push
    mov rax, qword ptr [rip + s_cur_ret_type]
    mov edi, eax
    call sema_hint_try_type
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    mov r13d, eax
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_UNKNOWN
    jne 2f
    mov qword ptr [rip + s_cur_ret_type], r13
    jmp .Lss_ret
2:  cmp eax, TY_VOID
    je .Lss_ret_ty_err
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, eax
    call sema_coerce
    cmp eax, -1
    jne .Lss_ret
.Lss_ret_ty_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_ret_title]
    lea rcx, [rip + .Le_ty_ret_cause]
    lea r8, [rip + .Le_ty_ret_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_ret_void:
    jmp .Lss_ret

.Lss_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    # Then block: push all `v != null` narrowings implied when condition is true
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_true_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    pop qword ptr [rip + s_narrow_cnt]
    # Else branch: push all `v == null` narrowings implied when condition is false
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lss_if_guard
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_false_cond
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_stmt
    pop qword ptr [rip + s_narrow_cnt]
    jmp .Lss_ret
.Lss_if_guard:
    # Early-exit guard: `if (p == null || q == null) { return ...; }` narrows for rest of block
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block_exits
    test eax, eax
    jz .Lss_ret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_false_cond
    jmp .Lss_ret

.Lss_while:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_true_cond
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    dec qword ptr [rip + s_loop_depth]
    pop qword ptr [rip + s_narrow_cnt]
    jmp .Lss_ret

.Lss_for:
    # Open private lexical scope for loop init variable
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lss_for_cond
    call sema_stmt
.Lss_for_cond:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je .Lss_for_step
    call sema_expr
.Lss_for_step:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lss_for_body
    call sema_stmt
.Lss_for_body:
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call sema_block
    dec qword ptr [rip + s_loop_depth]

    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_for_range:
    # Evaluate start & end bounds in enclosing scope; the loop variable gets their common type
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov ecx, eax
    mov edx, r13d
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call sema_unify
    mov r13d, eax
    cmp eax, -1
    je .Lss_fr_tyerr
    mov edi, eax
    call ty_is_int
    test eax, eax
    jnz .Lss_fr_scope
.Lss_fr_tyerr:
    mov r13d, TY_I64
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_range_title]
    lea rcx, [rip + .Le_ty_range_cause]
    lea r8, [rip + .Le_ty_range_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_fr_scope:
    # Open private lexical scope for loop variable + hidden end_bound slot
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]

    # Allocate hidden stack slot AND unique var_id for end_bound (evaluated once)
    mov rax, qword ptr [rip + s_cur_stack_off]
    sub rax, 8
    mov qword ptr [rip + s_cur_stack_off], rax
    mov rcx, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    # Pack: low 32 bits of NODE_OFF_D = stack_off, high 32 bits = end_var_id
    mov eax, eax            # zero-extend 32-bit stack_off
    shl rcx, 32
    or rax, rcx
    mov qword ptr [r12 + NODE_OFF_D], rax

    # Register safe immutable-by-default loop variable
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov esi, r13d
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique loop var_id
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx

    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_block
    dec qword ptr [rip + s_loop_depth]

    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

# `xs[i] = v` / `xs[i] op= v`
.Lss_index_assign:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lss_ret
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lss_ia_notidx
    cmp ecx, TY_ARRAY_BASE
    jae .Lss_ia_array
    cmp ecx, TY_MSLICE_BASE
    jae .Lss_ia_index
    cmp ecx, TY_STR
    je .Lss_ia_str_immut
    cmp ecx, TY_VEC_BASE + 1
    jb .Lss_ia_notidx
    cmp ecx, TY_MAP
    jb .Lss_ia_array                        # Vec<T>: mutable check + element index
    cmp ecx, TY_SLICE_BASE
    jb .Lss_ia_notidx                       # Map<K,V>/Set<T> are not []-indexable
    # read-only slice
.Lss_ia_str_immut:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_roslice_title]
    lea rcx, [rip + .Le_roslice_cause]
    lea r8, [rip + .Le_roslice_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lss_ret
    jmp .Lss_ia_index
.Lss_ia_array:
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_ia_index
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ia_index
.Lss_ia_notidx:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_noindex_title]
    lea rcx, [rip + .Le_noindex_cause]
    lea r8, [rip + .Le_noindex_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_ia_index:
    mov rdi, r12
    call sema_index_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_vec_elem
    test eax, eax
    jnz 10f
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
10: mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov r13d, eax                           # element type
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_ASSIGN
    je .Lss_ia_coerce
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jz .Lss_ia_type_err
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je .Lss_ia_coerce
    cmp ecx, TOK_MINUS; je .Lss_ia_coerce
    cmp ecx, TOK_STAR;  je .Lss_ia_coerce
    cmp ecx, TOK_SLASH; je .Lss_ia_coerce
    jmp .Lss_ia_type_err
1:  mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL
    je .Lss_ia_shift
    cmp ecx, TOK_SHR
    jne .Lss_ia_coerce
.Lss_ia_shift:
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jz .Lss_ia_type_err
    jmp .Lss_ret
.Lss_ia_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call sema_coerce
    cmp eax, -1
    jne .Lss_ret
.Lss_ia_type_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_elem_title]
    lea rcx, [rip + .Le_elem_cause]
    lea r8, [rip + .Le_elem_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

# `for (let v of xs) { ... }`
.Lss_for_each:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lss_fe_bad
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    movzx ecx, al
    cmp ecx, TY_VEC_BASE + 1
    jb .Lss_fe_bad
    cmp ecx, TY_MAP
    jb .Lss_fe_ok
    cmp ecx, TY_SLICE_BASE
    jb .Lss_fe_bad
    cmp ecx, TY_ARRAY_BASE + 16
    jb .Lss_fe_ok
.Lss_fe_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_foreach_title]
    lea rcx, [rip + .Le_foreach_cause]
    lea r8, [rip + .Le_foreach_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r13d, TY_ARRAY_BASE + TY_I64 + 0x10000
.Lss_fe_ok:
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    # Hidden index variable
    mov rcx, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    shl rcx, 32
    mov qword ptr [r12 + NODE_OFF_D], rcx
    # Element variable (immutable unless `let mut`)
    mov edi, r13d
    call ty_vec_elem
    test eax, eax
    jnz 10f
    mov eax, r13d
    and eax, 15
10: mov esi, eax
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_block
    dec qword ptr [rip + s_loop_depth]
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_brk_cnt:
    cmp qword ptr [rip + s_loop_depth], 0
    jne .Lss_ret
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_loop_code]
    lea rdx, [rip + .Le_loop_title]
    lea rcx, [rip + .Le_loop_cause]
    lea r8, [rip + .Le_loop_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    jmp .Lss_ret

.Lss_switch:
    mov rdi, r12
    call sema_switch
    jmp .Lss_ret

.Lss_try:
    # try { ... } catch (e) { ... }
    push qword ptr [rip + s_try_depth]
    push qword ptr [rip + s_try_err_ty]
    inc qword ptr [rip + s_try_depth]
    mov qword ptr [rip + s_try_err_ty], TY_UNKNOWN
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_block
    mov r13, qword ptr [rip + s_try_err_ty]
    pop qword ptr [rip + s_try_err_ty]
    pop qword ptr [rip + s_try_depth]
    cmp r13d, TY_UNKNOWN
    jne .Lss_try_catch
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_try_noq_title]
    lea rcx, [rip + .Le_try_noq_cause]
    lea r8, [rip + .Le_try_noq_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r13d, TY_I64
.Lss_try_catch:
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    # Register immutable catch error variable (skip if wildcard "_")
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rax, rdi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_LEN], 1
    jne 1f
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    cmp byte ptr [rcx], 95                  # '_'
    jne 1f
    mov dword ptr [r12 + NODE_OFF_SYM], -1
    jmp 2f
1:  mov esi, r13d
    mov edx, FLAG_CONST
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_field_assign:
    # Walk base chain (p.a.b) to verify root is a mutable variable
    mov rax, qword ptr [r12 + NODE_OFF_A]
.Lss_fa_root:
    cmp rax, -1
    je .Lss_fa_notmut
    mov rbx, rax
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FIELD
    jne .Lss_fa_chk_id
    mov rax, qword ptr [rbx + NODE_OFF_A]
    jmp .Lss_fa_root
.Lss_fa_chk_id:
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IDENT
    je 10f
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INDEX
    jne .Lss_fa_notmut
10: mov rdi, rbx
    call sema_var_ref
    test rax, rax
    jz .Lss_fa_base
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_fa_base
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_fa_base
.Lss_fa_notmut:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lss_fa_base:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    cmp r13d, TY_STRUCT_BASE
    jb .Lss_fa_nostruct
    cmp r13d, TY_ENUM_BASE
    jae .Lss_fa_nostruct
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    cmp eax, -1
    je .Lss_fa_unk
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    add rax, rcx
    mov edx, dword ptr [rax + SFIELD_OFF_OFFSET]
    mov dword ptr [r12 + NODE_OFF_AUX], edx
    mov r13d, dword ptr [rax + SFIELD_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_ASSIGN
    je .Lss_fa_coerce
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jz .Lss_fa_tyerr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je .Lss_fa_coerce
    cmp ecx, TOK_MINUS; je .Lss_fa_coerce
    cmp ecx, TOK_STAR;  je .Lss_fa_coerce
    cmp ecx, TOK_SLASH; je .Lss_fa_coerce
    jmp .Lss_fa_tyerr
1:  mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL; je .Lss_fa_shift
    cmp ecx, TOK_SHR; jne .Lss_fa_coerce
.Lss_fa_shift:
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jz .Lss_fa_tyerr
    jmp .Lss_ret
.Lss_fa_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call sema_coerce
    cmp eax, -1
    jne .Lss_ret
.Lss_fa_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_as_title]
    lea rcx, [rip + .Le_ty_as_cause]
    lea r8, [rip + .Le_ty_as_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_fa_nostruct:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_struct_title]
    lea rcx, [rip + .Le_not_struct_cause]
    lea r8, [rip + .Le_not_struct_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_fa_unk:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_switch(rdi=NODE_SWITCH ptr)
sema_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24             # [rsp+0]=cur_case_idx, [rsp+8]=ev_ptr, [rsp+16]=nfields

    mov r12, rdi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax           # scrutinee type
    mov dword ptr [r12 + NODE_OFF_AUX], r13d

    # Scrutinee must be int, bool, enum, or Result<T, E>
    cmp r13d, TY_BOOL
    je .Lsw_scrut_ok
    cmp r13d, TY_RES_BASE
    jb 1f
    cmp r13d, TY_STRUCT_BASE
    jb .Lsw_scrut_ok
    cmp r13d, TY_ENUM_BASE
    jb 1f
    cmp r13d, TY_FN_BASE
    jb .Lsw_scrut_ok
1:  mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz .Lsw_scrut_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_scrut_title]
    lea rcx, [rip + .Le_sw_scrut_cause]
    lea r8, [rip + .Le_sw_scrut_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r13d, TY_I64
    mov dword ptr [r12 + NODE_OFF_AUX], r13d

.Lsw_scrut_ok:
    # Allocate hidden slot to hold evaluated scrutinee (scalar value or enum ptr)
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax

    xor r14d, r14d          # 64-bit bitmask of covered enum variants
    mov r15, qword ptr [r12 + NODE_OFF_B]   # first NODE_CASE

.Lsw_case_loop:
    cmp r15, -1
    je .Lsw_after_cases
    mov qword ptr [rsp + 0], r15
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]      # rbx = NODE_CASE ptr

    cmp r13d, TY_ENUM_BASE
    jb 10f
    cmp r13d, TY_FN_BASE
    jb .Lsw_enum_case
10: cmp r13d, TY_RES_BASE
    jb .Lsw_scalar_case
    cmp r13d, TY_STRUCT_BASE
    jae .Lsw_scalar_case

    # --- Result<T, E> switch case (`case ok(v):` / `case err(e):`) ---
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jz .Lsw_res_badpat
    cmp qword ptr [rbx + NODE_OFF_D], -1
    jne .Lsw_res_badpat
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    lea rdx, [rip + .Lbi_ok]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lsw_res_ok_arm
    lea rdx, [rip + .Lbi_err]
    call slice_eq_cstr
    test eax, eax
    jnz .Lsw_res_err_arm
.Lsw_res_badpat:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
    jmp .Lsw_case_next
.Lsw_res_ok_arm:
    xor ecx, ecx                            # tag 0 = ok
    mov eax, r13d
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rdx, [rip + g_results]
    mov esi, dword ptr [rdx + rax + RES_OFF_OK_TY]
    jmp .Lsw_res_bind
.Lsw_res_err_arm:
    mov ecx, 1                              # tag 1 = err
    mov eax, r13d
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rdx, [rip + g_results]
    mov esi, dword ptr [rdx + rax + RES_OFF_ERR_TY]
.Lsw_res_bind:
    mov dword ptr [rbx + NODE_OFF_EXTRA], ecx
    bts r14, rcx                            # mark ok(0) or err(1) covered
    push rsi                                # payload type
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    mov r15, qword ptr [rbx + NODE_OFF_B]
    xor ecx, ecx
.Lsw_rb_loop:
    cmp r15, -1
    je .Lsw_rb_done
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    test ecx, ecx
    jnz .Lsw_rb_next
    mov esi, dword ptr [rsp + 8]            # payload type
    mov dword ptr [rax + NODE_OFF_TYPE], esi
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    mov rdx, rdi; shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    cmp dword ptr [rdx + TOK_OFF_LEN], 1
    jne .Lsw_rb_reg
    mov r8, qword ptr [rdx + TOK_OFF_PTR]
    cmp byte ptr [r8], 95                   # '_'
    jne .Lsw_rb_reg
    mov dword ptr [rax + NODE_OFF_SYM], -1
    jmp .Lsw_rb_next
.Lsw_rb_reg:
    push rax; push rcx
    mov edx, FLAG_CONST
    call add_var
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    mov edx, dword ptr [rax + VAR_OFF_ID]
    pop rcx; pop rax
    mov dword ptr [rax + NODE_OFF_SYM], edx
.Lsw_rb_next:
    inc ecx
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsw_rb_loop
.Lsw_rb_done:
    cmp ecx, 1
    je .Lsw_rb_body
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_sw_arity_title]
    lea rcx, [rip + .Le_sw_arity_cause]
    lea r8, [rip + .Le_sw_arity_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsw_rb_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    add rsp, 8                              # drop payload type
    jmp .Lsw_case_next

.Lsw_enum_case:
    # --- Enum switch case ---
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz .Lsw_enum_qual
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
    jmp .Lsw_case_next

.Lsw_enum_qual:
    mov rax, qword ptr [rbx + NODE_OFF_D]
    cmp rax, -1
    je .Lsw_enum_var
    # Verify qualified enum name matches scrutinee enum
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call enum_find
    mov ecx, r13d
    sub ecx, TY_ENUM_BASE
    cmp eax, ecx
    je .Lsw_enum_var
    mov edi, dword ptr [rbx + NODE_OFF_D]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_enum_title]
    lea rcx, [rip + .Le_sw_enum_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lsw_enum_var:
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_ENUM_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call enum_find_variant
    cmp eax, -1
    jne .Lsw_enum_found
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_var_title]
    lea rcx, [rip + .Le_sw_var_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
    jmp .Lsw_case_next

.Lsw_enum_found:
    mov dword ptr [rbx + NODE_OFF_AUX], eax # ev_idx
    shl rax, EVAR_SHIFT
    lea rcx, [rip + g_evars]
    add rax, rcx
    mov qword ptr [rsp + 8], rax            # ev_ptr
    mov ecx, dword ptr [rax + EVAR_OFF_TAG]
    mov dword ptr [rbx + NODE_OFF_EXTRA], ecx
    mov edx, dword ptr [rax + EVAR_OFF_NFIELDS]
    mov qword ptr [rsp + 16], rdx           # nfields
    mov eax, ecx
    bts r14, rax                            # mark variant covered

    # Open scope for payload bindings
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]

    mov r15, qword ptr [rbx + NODE_OFF_B]   # binding list head
    xor ecx, ecx                            # binding index k
.Lsw_bind_loop:
    cmp r15, -1
    je .Lsw_bind_done
    push rcx
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]      # rax = binding NODE_IDENT ptr
    cmp rcx, qword ptr [rsp + 32]           # compare k vs nfields (2 pushes: g_var_count + rcx)
    jae .Lsw_bind_skip
    mov rdx, qword ptr [rsp + 24]           # ev_ptr
    movzx esi, byte ptr [rdx + EVAR_OFF_FTYPES + rcx]
    mov dword ptr [rax + NODE_OFF_TYPE], esi
    # Check wildcard "_"
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    mov rdx, rdi
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    cmp dword ptr [rdx + TOK_OFF_LEN], 1
    jne .Lsw_bind_reg
    mov r8, qword ptr [rdx + TOK_OFF_PTR]
    cmp byte ptr [r8], 95                   # '_'
    jne .Lsw_bind_reg
    mov dword ptr [rax + NODE_OFF_SYM], -1
    jmp .Lsw_bind_skip
.Lsw_bind_reg:
    push rax
    mov edx, FLAG_CONST
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov edx, dword ptr [rax + VAR_OFF_ID]
    pop rax
    mov dword ptr [rax + NODE_OFF_SYM], edx
.Lsw_bind_skip:
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    pop rcx
    inc rcx
    jmp .Lsw_bind_loop

.Lsw_bind_done:
    # Check k == nfields (after 1 push g_var_count, nfields is at [rsp+24])
    cmp rcx, qword ptr [rsp + 24]
    je .Lsw_bind_body
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_sw_arity_title]
    lea rcx, [rip + .Le_sw_arity_cause]
    lea r8, [rip + .Le_sw_arity_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lsw_bind_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lsw_case_next

    # --- Scalar (int / bool) switch case ---
.Lsw_scalar_case:
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jz .Lsw_sc_lit
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lsw_sc_body
.Lsw_sc_lit:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_expr
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, r13d
    call sema_coerce
    cmp eax, -1
    jne .Lsw_sc_body
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsw_sc_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block

.Lsw_case_next:
    mov r15, qword ptr [rsp + 0]
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsw_case_loop

.Lsw_after_cases:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lsw_chk_exhaust
    call sema_block
    jmp .Lsw_ret

.Lsw_chk_exhaust:
    cmp r13d, TY_ENUM_BASE
    jb 10f
    cmp r13d, TY_FN_BASE
    jb .Lsw_exh_enum
10: cmp r13d, TY_RES_BASE
    jb .Lsw_ret
    cmp r13d, TY_STRUCT_BASE
    jae .Lsw_ret
    mov rax, 3                              # Result<T, E> requires both ok(0) and err(1)
    jmp .Lsw_exh_cmp
.Lsw_exh_enum:
    mov eax, r13d
    sub eax, TY_ENUM_BASE
    shl rax, ENUM_SHIFT
    lea rcx, [rip + g_enums]
    mov ecx, dword ptr [rcx + rax + ENUM_OFF_VCOUNT]
    mov rax, -1
    cmp ecx, 64
    jae .Lsw_exh_cmp
    mov rax, 1
    shl rax, cl
    dec rax
.Lsw_exh_cmp:
    mov rdx, r14
    and rdx, rax
    cmp rdx, rax
    je .Lsw_ret
    # Non-exhaustive enum switch -> E0404
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_exh_code]
    lea rdx, [rip + .Le_exh_title]
    lea rcx, [rip + .Le_exh_cause]
    lea r8, [rip + .Le_exh_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lsw_ret:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ty_is_int(edi=type) -> eax (1 for i8..u64)
.global ty_is_int
ty_is_int:
    cmp edi, TY_I64
    je .Ltii_yes
    cmp edi, TY_I8
    jb .Ltii_no
    cmp edi, TY_U64
    ja .Ltii_no
.Ltii_yes:
    mov eax, 1
    ret
.Ltii_no:
    xor eax, eax
    ret

# ty_is_float(edi=type) -> eax (1 for f32, f64)
.global ty_is_float
ty_is_float:
    xor eax, eax
    cmp edi, TY_F32
    je 1f
    cmp edi, TY_F64
    jne 2f
1:  mov eax, 1
2:  ret

# ty_can_widen(edi=from, esi=to) -> eax (1 if every `from` value fits in `to`)
.global ty_can_widen
ty_can_widen:
    cmp edi, esi
    je .Ltcw_yes
    cmp edi, TY_U64
    ja .Ltcw_no
    cmp esi, TY_U64
    ja .Ltcw_no
    cmp edi, TY_PTR
    je .Ltcw_no
    cmp esi, TY_PTR
    je .Ltcw_no
    lea rcx, [rip + g_ty_width]
    movzx eax, byte ptr [rcx + rdi]
    movzx edx, byte ptr [rcx + rsi]
    test eax, eax
    jz .Ltcw_no
    test edx, edx
    jz .Ltcw_no
    cmp eax, edx
    jae .Ltcw_no
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + rdi], 0
    jne .Ltcw_yes                   # unsigned -> any wider integer
    cmp byte ptr [rcx + rsi], 0
    jne .Ltcw_no                    # signed -> unsigned loses negatives
.Ltcw_yes:
    mov eax, 1
    ret
.Ltcw_no:
    xor eax, eax
    ret

# ty_fits(rdi=value, esi=type, edx=literal flags) -> eax (1 if the value is in range)
.global ty_fits
ty_fits:
    test edx, FLAG_LIT_NEGBIG
    jnz .Ltf_no
    test edx, FLAG_LIT_BIG
    jz .Ltf_small
    cmp esi, TY_U64
    je .Ltf_yes
    jmp .Ltf_no
.Ltf_small:
    cmp esi, TY_U64
    jne .Ltf_signed
    test rdi, rdi
    jns .Ltf_yes
    jmp .Ltf_no
.Ltf_signed:
    cmp esi, TY_I64
    je .Ltf_yes
    cmp esi, TY_I8
    jb .Ltf_no
    cmp esi, TY_U32
    ja .Ltf_no
    lea rcx, [rip + g_ty_min]
    cmp rdi, qword ptr [rcx + rsi * 8]
    jl .Ltf_no
    lea rcx, [rip + g_ty_max]
    cmp rdi, qword ptr [rcx + rsi * 8]
    jg .Ltf_no
.Ltf_yes:
    mov eax, 1
    ret
.Ltf_no:
    xor eax, eax
    ret

# is_lit_node(rdi=node_idx) -> eax (1 if an integer or float literal)
is_lit_node:
    xor eax, eax
    cmp rdi, -1
    je .Lisl_ret
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je 1f
    cmp ecx, NODE_FLOAT
    jne .Lisl_ret
1:  test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT
    setnz al
.Lisl_ret:
    ret

# sema_coerce(rdi=expr_idx, esi=target_type) -> eax
#   0 = ok (literals are retyped to the target), -1 = type mismatch (caller reports),
#   -2 = literal out of range (already reported as E0402)
sema_coerce:
    push rbx
    push r12
    cmp rdi, -1
    je .Lco_ok
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov r12d, esi
    cmp dword ptr [rbx + NODE_OFF_TYPE], r12d
    je .Lco_ok
    # Contextual Result constructors: ok(v) and err(e)
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_RES_OK
    je .Lco_res_ctor
    cmp eax, NODE_RES_ERR
    je .Lco_res_ctor
    # Contextual `Vec.new()` / `Map.new()` / `Set.new()` constructor: adopt expected collection type
    cmp eax, NODE_CALL
    jne .Lco_not_vnew
    cmp dword ptr [rbx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    jne .Lco_not_vnew
    cmp dword ptr [rbx + NODE_OFF_TYPE], TY_UNKNOWN
    jne .Lco_not_vnew
    movzx ecx, r12b
    cmp ecx, TY_VEC_BASE + 1
    jb .Lco_not_vnew
    cmp ecx, TY_SLICE_BASE
    jae .Lco_not_vnew
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov dword ptr [rbx + NODE_OFF_AUX], r12d
    mov edi, r12d
    call sema_alloc_temp_var
    mov qword ptr [rbx + NODE_OFF_D], rax
    jmp .Lco_ok
.Lco_not_vnew:
    # Target is optional T? (scalar or aggregate Struct?/Enum?/Fn?): accept null or wrap inner T in-place
    push rdi
    mov edi, r12d
    call ty_opt_inner
    pop rdi
    test eax, eax
    jz .Lco_not_opt
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_NULL
    je .Lco_opt_null
    # Wrap inner expr in-place into NODE_OPT_WRAP
    push rdi                                # save expr_idx
    mov esi, eax
    call sema_coerce
    pop rdi                                 # expr_idx
    test eax, eax
    js .Lco_ret
    push rdi
    xor edi, edi
    xor esi, esi
    call node_alloc                         # rax = copy_idx, rdx = copy_ptr
    pop rcx                                 # expr_idx
    # Copy 64 bytes from rbx (orig) to rdx (copy)
    mov r8, qword ptr [rbx + 0];  mov qword ptr [rdx + 0],  r8
    mov r8, qword ptr [rbx + 8];  mov qword ptr [rdx + 8],  r8
    mov r8, qword ptr [rbx + 16]; mov qword ptr [rdx + 16], r8
    mov r8, qword ptr [rbx + 24]; mov qword ptr [rdx + 24], r8
    mov r8, qword ptr [rbx + 32]; mov qword ptr [rdx + 32], r8
    mov r8, qword ptr [rbx + 40]; mov qword ptr [rdx + 40], r8
    mov r8, qword ptr [rbx + 48]; mov qword ptr [rdx + 48], r8
    mov r8, qword ptr [rbx + 56]; mov qword ptr [rdx + 56], r8
    mov dword ptr [rdx + NODE_OFF_NEXT], -1
    # Turn original node rbx into NODE_OPT_WRAP (preserving NODE_OFF_NEXT & NODE_OFF_TOK)
    mov dword ptr [rbx + NODE_OFF_KIND], NODE_OPT_WRAP
    mov dword ptr [rbx + NODE_OFF_FLAGS], 0
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov edi, r12d
    call sema_alloc_temp_var
    mov dword ptr [rbx + NODE_OFF_SYM], eax
    jmp .Lco_ok
.Lco_opt_null:
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov edi, r12d
    call sema_alloc_temp_var
    mov dword ptr [rbx + NODE_OFF_SYM], eax
    jmp .Lco_ok
.Lco_res_ctor:
    cmp r12d, TY_RES_BASE
    jb .Lco_bad
    cmp r12d, TY_STRUCT_BASE
    jae .Lco_bad
    mov ecx, r12d
    sub ecx, TY_RES_BASE
    shl rcx, RES_SHIFT
    lea rdx, [rip + g_results]
    mov esi, dword ptr [rdx + rcx + RES_OFF_OK_TY]
    cmp eax, NODE_RES_OK
    je 2f
    mov esi, dword ptr [rdx + rcx + RES_OFF_ERR_TY]
2:  mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_coerce
    test eax, eax
    js .Lco_ret
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov edi, r12d
    call sema_alloc_temp_var
    mov dword ptr [rbx + NODE_OFF_SYM], eax
    jmp .Lco_ok
.Lco_not_opt:
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FLOAT
    jne 1f
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lco_bad
    cmp r12d, TY_F64
    je .Lco_ok
    cmp r12d, TY_F32
    jne .Lco_bad
    movq xmm0, qword ptr [rbx + NODE_OFF_A]
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov dword ptr [rbx + NODE_OFF_TYPE], TY_F32
    jmp .Lco_ok
1:  cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INT
    jne .Lco_widen
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lco_widen
    mov edi, r12d
    call ty_is_int
    test eax, eax
    jz .Lco_bad
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, r12d
    mov edx, dword ptr [rbx + NODE_OFF_FLAGS]
    call ty_fits
    test eax, eax
    jz .Lco_range
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    jmp .Lco_ok
.Lco_range:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_lit_code]
    lea rdx, [rip + .Le_lit_title]
    lea rcx, [rip + .Le_lit_cause]
    lea r8, [rip + .Le_lit_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, -2
    jmp .Lco_ret
.Lco_widen:
    mov edi, dword ptr [rbx + NODE_OFF_TYPE]
    mov esi, r12d
    call ty_can_widen
    test eax, eax
    jnz .Lco_ok
.Lco_bad:
    mov eax, -1
    jmp .Lco_ret
.Lco_ok:
    xor eax, eax
.Lco_ret:
    pop r12
    pop rbx
    ret

# sema_unify(rdi=a_idx, rsi=b_idx, edx=a_type, ecx=b_type) -> eax (common type or -1)
sema_unify:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    mov r15d, ecx
    mov rdi, r12
    call is_lit_node
    mov ebx, eax
    mov rdi, r13
    call is_lit_node
    test ebx, ebx
    jz .Lsu_a_typed
    test eax, eax
    jnz .Lsu_both_lit
    # literal op typed -> literal takes the other side's type
    mov rdi, r12
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    je .Lsu_fail
    mov eax, r15d
    jmp .Lsu_ret
.Lsu_a_typed:
    test eax, eax
    jz .Lsu_no_lit
    mov rdi, r13
    mov esi, r14d
    call sema_coerce
    cmp eax, -1
    je .Lsu_fail
    mov eax, r14d
    jmp .Lsu_ret
.Lsu_both_lit:
    cmp r14d, TY_F64
    je .Lsu_bl_flt
    cmp r15d, TY_F64
    je .Lsu_fail
    cmp r14d, TY_F32
    je .Lsu_bl_flt
    cmp r15d, TY_F32
    je .Lsu_fail
    mov eax, TY_I64
    cmp r14d, TY_U64
    je .Lsu_bl_u64
    cmp r15d, TY_U64
    jne .Lsu_ret
.Lsu_bl_u64:
    mov rdi, r12
    mov esi, TY_U64
    call sema_coerce
    mov rdi, r13
    mov esi, TY_U64
    call sema_coerce
    mov eax, TY_U64
    jmp .Lsu_ret
.Lsu_bl_flt:
    cmp r15d, TY_F64
    je 1f
    cmp r15d, TY_F32
    jne .Lsu_fail
1:  mov eax, TY_F64
    jmp .Lsu_ret
.Lsu_no_lit:
    mov eax, r14d
    cmp r14d, r15d
    je .Lsu_ret
    mov edi, r14d
    mov esi, r15d
    call ty_can_widen
    test eax, eax
    jz .Lsu_try_rev
    mov eax, r15d
    jmp .Lsu_ret
.Lsu_try_rev:
    mov edi, r15d
    mov esi, r14d
    call ty_can_widen
    test eax, eax
    jz .Lsu_fail
    mov eax, r14d
    jmp .Lsu_ret
.Lsu_fail:
    mov eax, -1
.Lsu_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_var_ref(rdi=node_ptr) -> rax = var ptr for the node's identifier token, or 0 after
# reporting E0301. Also enforces that `unsafe let` variables are only used inside unsafe code.
sema_var_ref:
    push rbx
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    jne .Lsvr_found
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    xor eax, eax
    jmp .Lsvr_ret
.Lsvr_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz .Lsvr_ok
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lsvr_ok
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsvr_ok:
    mov rax, rbx
.Lsvr_ret:
    pop r12
    pop rbx
    ret

# sema_index_expr(rdi=node_ptr with AUX = array/slice type, A = index expr)
# The index must be an integer; a constant index into an array is checked at compile time (E0403).
sema_index_expr:
    push rbx
    push r12
    mov r12, rdi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov edi, eax
    call ty_is_int
    test eax, eax
    jnz .Lsie_int
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_idx_type_title]
    lea rcx, [rip + .Le_idx_type_cause]
    lea r8, [rip + .Le_idx_type_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lsie_ret
.Lsie_int:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE
    jb .Lsie_ret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call is_lit_node
    test eax, eax
    jz .Lsie_ret
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT_BIG
    jnz .Lsie_oob
    mov rdx, qword ptr [rbx + NODE_OFF_A]
    test rdx, rdx
    js .Lsie_oob
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    shr ecx, 16
    cmp rdx, rcx
    jl .Lsie_ret
.Lsie_oob:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_oob_code]
    lea rdx, [rip + .Le_oob_title]
    lea rcx, [rip + .Le_oob_cause]
    lea r8, [rip + .Le_oob_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsie_ret:
    pop r12
    pop rbx
    ret

# sema_array_lit(rdi=lit_idx, esi=declared type or TY_UNKNOWN) -> eax (array type, or -1 on mismatch)
sema_array_lit:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]  # element count
    cmp r14d, 1
    jl .Lsal_len_err
    cmp r14d, 65535
    jg .Lsal_len_err

    mov r15d, TY_UNKNOWN                        # element type
    cmp r13d, TY_UNKNOWN
    je .Lsal_elems
    movzx eax, r13b
    cmp eax, TY_ARRAY_BASE
    jb .Lsal_mismatch
    cmp eax, TY_ARRAY_BASE + 16
    jae .Lsal_mismatch
    mov r15d, r13d
    and r15d, 15
    mov eax, r13d
    shr eax, 16
    cmp eax, r14d
    je .Lsal_elems
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrlen_title]
    lea rcx, [rip + .Le_arrlen_cause]
    lea r8, [rip + .Le_arrlen_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lsal_mismatch_reported

.Lsal_elems:
    # Check every element; an untyped literal list defaults to i64
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsal_e1:
    cmp rbx, -1
    je .Lsal_e1_done
    mov rdi, rbx
    call sema_expr
    cmp r15d, TY_UNKNOWN
    jne .Lsal_e1_next
    push rax
    mov rdi, rbx
    call is_lit_node
    mov ecx, eax
    pop rax
    test ecx, ecx
    jnz .Lsal_e1_next
    mov r15d, eax
.Lsal_e1_next:
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsal_e1
.Lsal_e1_done:
    cmp r15d, TY_UNKNOWN
    jne .Lsal_have_elem
    mov r15d, TY_I64
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lsal_have_elem
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT; jne .Lsal_have_elem
    mov r15d, TY_F64
.Lsal_have_elem:
    cmp r15d, TY_VOID
    je .Lsal_elem_err
    cmp r15d, TY_PTR
    je .Lsal_elem_err
    cmp r15d, TY_F64
    ja .Lsal_elem_err
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsal_e2:
    cmp rbx, -1
    je .Lsal_ok
    mov rdi, rbx
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    jne .Lsal_e2_next
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_elem_title]
    lea rcx, [rip + .Le_elem_cause]
    lea r8, [rip + .Le_elem_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsal_e2_next:
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsal_e2
.Lsal_ok:
    mov eax, r14d
    shl eax, 16
    lea ecx, [r15 + TY_ARRAY_BASE]
    or eax, ecx
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lsal_ret
.Lsal_elem_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_elem_title]
    lea rcx, [rip + .Le_elem_cause]
    lea r8, [rip + .Le_elem_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r15d, TY_I64
    jmp .Lsal_ok
.Lsal_len_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrcount_title]
    lea rcx, [rip + .Le_arrcount_cause]
    lea r8, [rip + .Le_arrcount_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r14d, 1
    mov dword ptr [r12 + NODE_OFF_EXTRA], 1
    jmp .Lsal_elems
.Lsal_mismatch_reported:
    mov eax, r13d
    jmp .Lsal_ret
.Lsal_mismatch:
    mov eax, -1
.Lsal_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_slice_arg(rdi=arg_idx, esi=slice parameter type): the argument must be an array or slice
# variable with the same element type; `mut [T]` additionally needs a `let mut` array or a mut slice.
sema_slice_arg:
    push rbx
    push r12
    push r13
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT
    jne .Lssa_bad
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    movzx ecx, al
    cmp ecx, TY_VEC_BASE + 1
    jb .Lssa_bad
    cmp ecx, TY_MAP
    jb 10f
    cmp ecx, TY_SLICE_BASE
    jb .Lssa_bad
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lssa_bad
10: mov edx, eax
    and edx, 15
    mov r8d, r13d
    and r8d, 15
    cmp edx, r8d
    jne .Lssa_bad
    cmp r13d, TY_MSLICE_BASE
    jb .Lssa_ok
    # mutable slice parameter
    cmp ecx, TY_SLICE_BASE
    jb .Lssa_chk_mut_var                    # Vec<T> -> T[] requires mutable Vec
    cmp ecx, TY_ARRAY_BASE
    jb .Lssa_slice_src
.Lssa_chk_mut_var:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lssa_ok
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lssa_ok
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    jmp .Lssa_immut
.Lssa_slice_src:
    cmp ecx, TY_MSLICE_BASE
    jae .Lssa_ok
    xor r9d, r9d
.Lssa_immut:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_mutarg_title]
    lea rcx, [rip + .Le_mutarg_cause]
    lea r8, [rip + .Le_mutarg_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lssa_ok
.Lssa_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_slicearg_title]
    lea rcx, [rip + .Le_slicearg_cause]
    lea r8, [rip + .Le_slicearg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lssa_ok:
    pop r13
    pop r12
    pop rbx
    ret

# sema_expr(rdi=expr_node_idx) -> eax (type_id)
sema_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Lse_i64

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT
    je .Lse_int
    cmp eax, NODE_FLOAT
    je .Lse_float
    cmp eax, NODE_CAST
    je .Lse_cast
    cmp eax, NODE_INDEX
    je .Lse_index
    cmp eax, NODE_LEN
    je .Lse_len
    cmp eax, NODE_ARRAY_LIT
    je .Lse_arrlit
    cmp eax, NODE_STR
    je .Lse_str
    cmp eax, NODE_BOOL
    je .Lse_bool
    cmp eax, NODE_IDENT
    je .Lse_ident
    cmp eax, NODE_UNARY
    je .Lse_unary
    cmp eax, NODE_BINARY
    je .Lse_binary
    cmp eax, NODE_CALL
    je .Lse_call
    cmp eax, NODE_ENUM_VAL
    je .Lse_enum_val
    cmp eax, NODE_STRUCT_LIT
    je .Lse_struct_lit
    cmp eax, NODE_FIELD
    je .Lse_field
    cmp eax, NODE_NULL
    je .Lse_null
    cmp eax, NODE_OPT_WRAP
    je .Lse_typed
    cmp eax, NODE_RES_OK
    je .Lse_typed
    cmp eax, NODE_RES_ERR
    je .Lse_typed
    cmp eax, NODE_COALESCE
    je .Lse_coalesce
    cmp eax, NODE_TRY_OP
    je .Lse_try_op
    cmp eax, NODE_METHOD
    je .Lse_method
    cmp eax, NODE_CLOSURE
    je .Lse_closure
    cmp eax, NODE_CALL_IND
    je .Lse_call_ind
    cmp eax, NODE_CAP_LOAD
    je .Lse_cap_load
    jmp .Lse_i64

.Lse_null:  mov eax, dword ptr [r12 + NODE_OFF_TYPE]; jmp .Lse_ret
.Lse_typed: mov eax, dword ptr [r12 + NODE_OFF_TYPE]; jmp .Lse_ret

.Lse_i64:  mov eax, TY_I64;  jmp .Lse_ret

# Literals start as i64 (or u64 when >= 2^63) and adapt to context via sema_coerce;
# typed constants such as i32.MAX keep their preset type.
.Lse_int:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lse_int_typed
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_LIT_NEGBIG
    jz .Lse_int_nb
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_lit_code]
    lea rdx, [rip + .Le_lit_title]
    lea rcx, [rip + .Le_lit_cause]
    lea r8, [rip + .Le_lit_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_int_nb:
    mov eax, TY_I64
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_LIT_BIG
    jz .Lse_int_set
    mov eax, TY_U64
.Lse_int_set:
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lse_int_typed:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

.Lse_float:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

# `xs[i]` (array, slice, or str byte index -> u8)
.Lse_index:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lse_i64
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    cmp eax, TY_STR
    je .Lse_index_str
    movzx ecx, al
    cmp ecx, TY_VEC_BASE + 1
    jb .Lse_noindex
    cmp ecx, TY_MAP
    jb 10f
    cmp ecx, TY_SLICE_BASE
    jb .Lse_noindex
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lse_noindex
10: mov rdi, r12
    call sema_index_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_vec_elem
    test eax, eax
    jnz 11f
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
11: mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lse_index_str:
    mov rax, qword ptr [rip + s_cur_fnsym]
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    mov rdi, r12
    call sema_index_expr
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U8
    mov eax, TY_U8
    jmp .Lse_ret
.Lse_noindex:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_noindex_title]
    lea rcx, [rip + .Le_noindex_cause]
    lea r8, [rip + .Le_noindex_help]
.Lse_noindex_report:
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

# `xs.len()` -> i64 (array, slice, or str)
.Lse_len:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lse_i64
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    cmp eax, TY_OPT_BASE + TY_STR
    jne .Lse_len_plain
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    call sema_narrow_lookup
    cmp eax, TY_STR
    jne .Lse_len_optional
    # The compact NODE_LEN reads a variable directly. A narrowed str?
    # must first load the payload, just like any other string method.
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    add dword ptr [r12 + NODE_OFF_TOK], 2      # ident '.' len
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], -1
    jmp .Lse_method
.Lse_len_optional:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_optlen_title]
    lea rcx, [rip + .Le_optlen_cause]
    lea r8, [rip + .Le_optlen_help]
    jmp .Lse_noindex_report
.Lse_len_plain:
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp eax, TY_STR
    jne 1f
    call sema_cache_loop_len
    jmp .Lse_len_ok
1:
    movzx ecx, al
    cmp ecx, TY_SB
    jb .Lse_noindex
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lse_noindex
.Lse_len_ok:
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_arrlit:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrlit_title]
    lea rcx, [rip + .Le_arrlit_cause]
    lea r8, [rip + .Le_arrlit_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_i64

.Lse_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d    # record source type for float/int codegen
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r14d
    call ty_is_float
    test eax, eax
    jz .Lse_cast_err
1:  cmp r13d, TY_BOOL
    je .Lse_cast_ok
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz .Lse_cast_ok
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jnz .Lse_cast_ok
.Lse_cast_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_cast_title]
    lea rcx, [rip + .Le_cast_cause]
    lea r8, [rip + .Le_cast_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r14d, TY_I64
.Lse_cast_ok:
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov eax, r14d
    jmp .Lse_ret
.Lse_str:  mov eax, TY_STR;  jmp .Lse_ret
.Lse_bool: mov eax, TY_BOOL; jmp .Lse_ret

.Lse_ident:
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call find_var
    pop rsi
    pop rdi
    cmp rax, -1
    jne .Lse_id_found

    # First-class named function value: `const f = double; apply(5, double);`
    call sema_find_fn
    cmp rax, -1
    je .Lse_id_undef
    cmp rax, 0x10000
    jae .Lse_id_undef
    mov r13, rax                            # fn_idx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r14, rax                            # FnSym ptr
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_FN_SLICE_PARAMS | 0xFF000000
    jnz .Lse_id_undef
    cmp dword ptr [r14 + FN_OFF_NPARAMS], 4
    ja .Lse_id_undef
    # Collect full 32-bit param types from orig fn's NODE_PARAM list
    sub rsp, 16
    mov eax, dword ptr [r14 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]
    xor edx, edx
11: cmp rcx, -1; je 12f
    cmp edx, 4; jae 12f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_TYPE]
    mov dword ptr [rsp + rdx * 4], eax
    inc edx
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 11b
12: mov edi, dword ptr [r14 + FN_OFF_NPARAMS]
    mov esi, dword ptr [r14 + FN_OFF_RET_TYPE]
    mov rdx, rsp
    call fntype_intern
    add rsp, 16
    cmp eax, -1
    je .Lse_id_undef
    mov r15d, eax                           # fn_ty (TY_FN_BASE + fid)
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_make_fn_thunk
    cmp eax, -1
    je .Lse_id_undef
    mov r13d, eax                           # thunk_fn_idx
    mov edi, r15d
    call sema_alloc_temp_var
    # Rewrite NODE_IDENT in-place to non-capturing NODE_CLOSURE
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CLOSURE
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov dword ptr [r12 + NODE_OFF_SYM], r13d
    mov dword ptr [r12 + NODE_OFF_AUX], 0
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r15d
    jmp .Lse_ret

.Lse_id_undef:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_id_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rbx + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    # Arguments are evaluated left to right, before the parameter checks.
    # Remember which mutable borrows preceded this possible slice.
    cmp al, TY_VEC_BASE; jbe 3f
    cmp al, TY_MAP; jae 3f
    mov ecx, dword ptr [rbx + VAR_OFF_VEC_BORROWS]
    mov dword ptr [r12 + NODE_OFF_D], ecx
3:
    # Check active TypeScript-style null narrowing (e.g. inside `if (p != null)`)
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    call sema_narrow_lookup
    test eax, eax
    jz 1f
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_OPT_UNWRAP
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp 2f
1:  mov eax, dword ptr [rbx + VAR_OFF_TYPE]
2:

    # Safety Check: reading `unsafe let` variable outside `unsafe { ... }`!
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz .Lse_ret
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_ret
    push rax
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
    jmp .Lse_ret

.Lse_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_BANG
    je .Lse_un_bool
    cmp ecx, TOK_MINUS
    jne 1f
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jnz .Lse_un_typed
1:  mov edi, r13d
    call ty_is_int
    test eax, eax
    jz .Lse_bin_tyerr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_MINUS
    jne .Lse_un_typed
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + r13], 0
    je .Lse_un_typed
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_neg_title]
    lea rcx, [rip + .Le_neg_cause]
    lea r8, [rip + .Le_neg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_un_typed:
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov eax, r13d
    jmp .Lse_ret
.Lse_un_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_binary:
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_AND
    je .Lse_bin_logic
    cmp ecx, TOK_OR
    je .Lse_bin_logic
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax           # lhs type
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax           # rhs type

    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL
    je .Lse_bin_shift
    cmp ecx, TOK_SHR
    je .Lse_bin_shift

    # Optional null check: `opt == null`, `opt != null`, `null == opt`, `null != opt`
    cmp ecx, TOK_EQ
    je .Lse_chk_null_cmp
    cmp ecx, TOK_NEQ
    jne .Lse_bin_unify
.Lse_chk_null_cmp:
    cmp r13d, TY_NULL
    je .Lse_nc_a_null
    cmp r14d, TY_NULL
    jne .Lse_bin_unify
    mov edi, r13d; call ty_opt_inner
    test eax, eax; jz .Lse_bin_unify
    mov dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    jmp .Lse_bin_bool
.Lse_nc_a_null:
    mov edi, r14d; call ty_opt_inner
    test eax, eax; jz .Lse_bin_unify
    mov dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    jmp .Lse_bin_bool

.Lse_bin_unify:
    # Both operands must share a type: literals adapt, smaller types widen losslessly
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    mov edx, r13d
    mov ecx, r14d
    call sema_unify
    mov r15d, eax
    cmp eax, -1
    jne .Lse_bin_typed
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_mix_title]
    lea rcx, [rip + .Le_ty_mix_cause]
    lea r8, [rip + .Le_ty_mix_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r15d, r13d
.Lse_bin_typed:
    mov dword ptr [r12 + NODE_OFF_AUX], r15d     # operand type (drives signed/unsigned codegen)
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    jb .Lse_bin_arith
    cmp ecx, TOK_GE
    ja .Lse_bin_arith
    # Comparison
    cmp r15d, TY_STR
    jne .Lse_bin_cmp_notstr
    cmp ecx, TOK_EQ
    je .Lse_bin_bool
    cmp ecx, TOK_NEQ
    je .Lse_bin_bool
    jmp .Lse_bin_strerr
.Lse_bin_cmp_notstr:
    cmp r15d, TY_BOOL
    jne .Lse_bin_cmp_int
    cmp ecx, TOK_EQ
    je .Lse_bin_bool
    cmp ecx, TOK_NEQ
    je .Lse_bin_bool
    jmp .Lse_bin_tyerr
.Lse_bin_cmp_int:
    mov edi, r15d
    call ty_is_int
    test eax, eax
    jnz .Lse_bin_bool
    mov edi, r15d
    call ty_is_float
    test eax, eax
    jnz .Lse_bin_bool
    # Unit enums support == and != (compared as i64 tags)
    cmp r15d, TY_ENUM_BASE
    jb .Lse_bin_tyerr
    cmp r15d, TY_FN_BASE
    jae .Lse_bin_tyerr
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jnz .Lse_bin_tyerr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    je 1f
    cmp ecx, TOK_NEQ
    jne .Lse_bin_tyerr
1:  mov dword ptr [r12 + NODE_OFF_AUX], TY_I64
    jmp .Lse_bin_bool
.Lse_bin_arith:
    cmp r15d, TY_STR
    jne 2f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS
    je 1f
    jmp .Lse_bin_tyerr
2:  mov edi, r15d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r15d
    call ty_is_float
    test eax, eax
    jz .Lse_bin_tyerr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je 1f
    cmp ecx, TOK_MINUS; je 1f
    cmp ecx, TOK_STAR;  je 1f
    cmp ecx, TOK_SLASH; je 1f
    jmp .Lse_bin_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret

.Lse_bin_shift:
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jz .Lse_bin_tyerr
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jz .Lse_bin_tyerr
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov eax, r13d
    jmp .Lse_ret

.Lse_bin_logic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_AND
    jne 2f
    call sema_narrow_from_true_cond
    jmp 1f
2:  call sema_narrow_from_false_cond
1:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    pop qword ptr [rip + s_narrow_cnt]
    jmp .Lse_bin_cmp
.Lse_bin_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_op_title]
    lea rcx, [rip + .Le_ty_op_cause]
    lea r8, [rip + .Le_ty_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_bin_cmp:
    # Comparisons and logical ops on str would compare addresses; reject until supported
    cmp r13d, TY_STR
    je .Lse_bin_strerr
    cmp r14d, TY_STR
    jne .Lse_bin_bool
.Lse_bin_strerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_strcmp_title]
    lea rcx, [rip + .Le_ty_strcmp_cause]
    lea r8, [rip + .Le_ty_strcmp_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bin_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

# --- Function Call Resolution & Safety Gate ---
.Lse_call:
    # Intercept `fnPtr(funcName)` and `sync.spawn(workerFn, arg)` before evaluating arg 0 as variable
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INT_PARSE
    je .Lse_c_args_start
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    cmp qword ptr [r12 + NODE_OFF_B], 0
    jne .Lse_c_chk_ns_spawn
    push rdi; push rsi
    lea rdx, [rip + .Lbi_fn_ptr]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lse_bi_fn_ptr
    # Named import `import { spawn } from "sync"; spawn(worker, arg)`
    call sema_find_fn
    cmp rax, BUILTIN_SYNC_SPAWN
    je .Lse_bi_sync_spawn
    jmp .Lse_c_pre_args
.Lse_c_chk_ns_spawn:
    # Qualified `sync.spawn(worker, arg)`
    lea rdx, [rip + .Lbi_sync_sp]
    call slice_eq_cstr
    test eax, eax
    jz .Lse_c_pre_args
    mov rax, qword ptr [r12 + NODE_OFF_B]
    dec rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_ns_import
    test rax, rax
    js .Lse_c_pre_args
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    cmp dword ptr [rcx + rax + IMP_OFF_TARGET], MOD_BUILTIN_SYNC
    je .Lse_bi_sync_spawn

.Lse_c_pre_args:
    # 1. If `ident.method(args)` and `ident` is a local variable (not ns/struct),
    #    convert to NODE_METHOD BEFORE evaluating args so combinators/methods can hint closures!
    mov rax, qword ptr [r12 + NODE_OFF_B]
    test rax, rax
    jz .Lse_c_chk_varcall
    dec rax
    mov rbx, rax                            # ns_tok
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    call sema_find_ns_import
    pop rsi; pop rdi
    test rax, rax
    jns .Lse_c_args_start
    push rdi; push rsi
    call struct_find
    pop rsi; pop rdi
    cmp eax, -1
    jne .Lse_c_args_start
    call find_var
    cmp rax, -1
    je .Lse_c_args_start
    mov r8, qword ptr [r12 + NODE_OFF_A]    # unevaluated arg list
    push r8
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], r8
    mov qword ptr [r12 + NODE_OFF_C], 0
    jmp .Lse_method

.Lse_c_chk_varcall:
    # 2. If plain `f(args)` and `f` is a local variable of closure type -> NODE_CALL_IND!
    cmp qword ptr [r12 + NODE_OFF_C], 0
    jne .Lse_c_args_start
    cmp dword ptr [r12 + NODE_OFF_SYM], -1
    jne .Lse_c_args_start
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    call find_var
    pop rsi; pop rdi
    cmp rax, -1
    je .Lse_c_peek_fn
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_TYPE]
    push rdi; push rsi; push rcx
    mov edi, dword ptr [rax + VAR_OFF_ID]
    call sema_narrow_lookup
    pop rcx; pop rsi; pop rdi
    test eax, eax
    jz 1f
    mov ecx, eax
1:  cmp ecx, TY_FN_BASE
    jb .Lse_c_peek_fn
    cmp ecx, TY_NULL
    jae .Lse_c_peek_fn
    mov r8, qword ptr [r12 + NODE_OFF_A]
    push r8
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    pop r8
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL_IND
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], r8
    mov qword ptr [r12 + NODE_OFF_C], 0
    jmp .Lse_call_ind

.Lse_c_peek_fn:
    # 3. Peek user FnSym so closure arguments get parameter-type hints!
    call sema_find_fn
    xor r15d, r15d
    cmp rax, -1
    je .Lse_c_args_with_hint
    cmp rax, 0x10000
    jae .Lse_c_args_with_hint
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r15, rax
    jmp .Lse_c_args_with_hint

.Lse_c_args_start:
    xor r15d, r15d
.Lse_c_args_with_hint:
    # Type-check all argument expressions (r15 = optional FnSym for closure hints)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d                          # arg index k
.Lse_c_args:
    cmp r13, -1
    je .Lse_c_lookup
    call sema_hint_push
    test r15, r15
    jz 1f
    cmp r14d, dword ptr [r15 + FN_OFF_NPARAMS]
    jae 1f
    cmp r14d, 8
    jae 1f
    movzx edi, byte ptr [r15 + FN_OFF_PTYPES + r14]
    cmp edi, TY_FN_BASE
    jb 1f
    cmp edi, TY_NULL
    jae 1f
    call sema_hint_from_fnty
1:  mov rdi, r13
    call sema_expr
    call sema_hint_pop
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r14d
    jmp .Lse_c_args

.Lse_c_lookup:
    # Type-qualified `T.parse(s)`, `Vec<T>.new()`, `StringBuilder.new()` pre-tagged by parser
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INT_PARSE
    je .Lse_bi_int_parse
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_NEW
    je .Lse_bi_vec_new
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_NEW
    je .Lse_bi_sb_new

    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]

    # Qualified namespace call: `ns.method(...)` (NODE_OFF_B == ns_tok + 1)
    mov rax, qword ptr [r12 + NODE_OFF_B]
    test rax, rax
    jnz .Lse_c_ns

    # Builtin: print
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_print]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_print

    # Builtin: println
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_println]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_println

    # Builtin: strEq(a: str, b: str): bool
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_str_eq]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_str_eq

    # Builtin: toString(x): str
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_to_string]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_to_string

    # Builtin: panic(msg: str)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_panic]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_panic

    # Builtin: assert(cond: bool [, msg: str])
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_assert]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_assert

    # Builtin Result constructors: ok(val) and err(e)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_ok]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_ok
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_err]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_err

    # Builtin: mem_read (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_mem_read]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_mem_read

    # Builtin: mem_write (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_mem_write]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_mem_write

    # Builtin: addrOf(lvalue): ptr (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_addr_of]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_addr_of

    # Builtin: x86 bare-metal port I/O inb(port: u16): u8 and outb(port: u16, val: u8): void (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_inb]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_inb
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_outb]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_outb
    # Builtin: inline assembly asm("...") (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_asm]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_asm

    # Table-driven unsafe builtins (memRead8/16/32, memWrite8/16/32)
    lea rbx, [rip + .Lbi_unsafe_tab]
.Lse_bi_utab:
    mov rdx, qword ptr [rbx]
    test rdx, rdx
    jz .Lse_bi_utab_done
    mov rdi, r14
    mov rsi, r15
    call slice_eq_cstr
    test eax, eax
    jnz .Lse_bi_unsafe_hit
    add rbx, 24
    jmp .Lse_bi_utab
.Lse_bi_utab_done:

    # User-defined function or imported builtin (e.g. `import { tcpListen } from "net"`)
    cmp qword ptr [r12 + NODE_OFF_C], 0
    jne .Lse_c_try_gfn
    mov rdi, r14
    mov rsi, r15
    call sema_find_fn
    cmp rax, -1
    je .Lse_c_try_gfn
    cmp rax, 0x10000
    jae .Lse_bi_net
    jmp .Lse_c_user

.Lse_c_try_gfn:
    # Monomorphize generic function call (`maxOf<i64>(a, b)` or inferred `maxOf(a, b)`)
    mov rdi, r14
    mov rsi, r15
    call sema_find_gfn
    cmp rax, -1
    je .Lse_c_undef
    mov edi, eax
    mov rsi, r12
    call sema_call_gfn
    cmp rax, -1
    je .Lse_c_undef
    mov qword ptr [r12 + NODE_OFF_C], 0
    jmp .Lse_c_user

.Lse_c_ns:
    dec rax                                 # ns_tok
    mov rbx, rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call sema_find_ns_import
    pop rsi
    pop rdi
    test rax, rax
    jns 10f
    # Static associated struct method: `StructName.method(...)`
    call struct_find
    cmp eax, -1
    je .Lse_c_ns_undef
    mov edi, eax
    mov rsi, r14
    mov edx, r15d
    call sema_find_struct_method
    test rax, rax
    js .Lse_c_undef
    mov qword ptr [r12 + NODE_OFF_B], 0
    jmp .Lse_c_user
10: shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    mov eax, dword ptr [rcx + rax + IMP_OFF_TARGET]
    cmp eax, MOD_BUILTIN_NET
    je .Lse_c_ns_net
    cmp eax, MOD_BUILTIN_FS
    je .Lse_c_ns_fs
    cmp eax, MOD_BUILTIN_OS
    je .Lse_c_ns_os
    cmp eax, MOD_BUILTIN_MATH
    je .Lse_c_ns_math
    cmp eax, MOD_BUILTIN_UEFI
    je .Lse_c_ns_uefi
    cmp eax, MOD_BUILTIN_SYNC
    je .Lse_c_ns_sync
    cmp eax, MOD_BUILTIN_JSON
    je .Lse_c_ns_json
    cmp eax, MOD_BUILTIN_REGEX
    je .Lse_c_ns_regex
    # User file module namespace: look up exported function in target module
    push qword ptr [rip + g_cur_mod]
    mov qword ptr [rip + g_cur_mod], rax
    mov ebx, eax
    mov rdi, r14
    mov rsi, r15
    call sema_find_fn
    pop qword ptr [rip + g_cur_mod]
    test rax, rax
    js .Lse_c_undef
    cmp rax, 0x10000
    jae .Lse_c_undef
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    movzx edx, byte ptr [rcx + FN_OFF_MOD]
    cmp edx, ebx
    jne .Lse_c_undef
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXPORT
    jnz .Lse_c_user
    jmp .Lse_c_undef
.Lse_c_ns_net:
    mov rdi, r14
    mov rsi, r15
    call sema_net_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_fs:
    mov rdi, r14
    mov rsi, r15
    call sema_fs_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_os:
    mov rdi, r14
    mov rsi, r15
    call sema_os_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_math:
    mov rdi, r14
    mov rsi, r15
    lea rdx, [rip + .Lbi_math_tab]
    call sema_tab_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_uefi:
    mov rdi, r14
    mov rsi, r15
    call sema_uefi_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_sync:
    mov rdi, r14
    mov rsi, r15
    lea rdx, [rip + .Lbi_sync_tab]
    call sema_tab_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_json:
    mov rdi, r14
    mov rsi, r15
    lea rdx, [rip + .Lbi_json_tab]
    call sema_tab_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_regex:
    mov rdi, r14
    mov rsi, r15
    lea rdx, [rip + .Lbi_regex_tab]
    call sema_tab_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_undef:
    # Not a namespace import: check if `ns` is a local variable -> convert to NODE_METHOD!
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lse_c_ns_err
    mov r8, qword ptr [r12 + NODE_OFF_A]    # save already-checked arg list
    push r8
    mov edi, NODE_IDENT
    mov esi, ebx                            # receiver ident tok
    call node_alloc
    pop r8
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    mov qword ptr [r12 + NODE_OFF_A], rax   # receiver = NODE_IDENT(ns_tok)
    mov qword ptr [r12 + NODE_OFF_B], r8    # args = old NODE_OFF_A
    jmp .Lse_method_after_args
.Lse_c_ns_err:
    mov edi, ebx
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_c_undef:
    # Undeclared function -> E0302
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_undef_fn_title]
    lea rcx, [rip + .Le_undef_fn_cause]
    lea r8, [rip + .Le_undef_fn_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_print:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PRINT
    jmp .Lse_bi_print_common

.Lse_bi_println:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PRINTLN
.Lse_bi_print_common:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    cmp edi, TY_BOOL
    je .Lse_ret_void
    cmp edi, TY_STR
    je .Lse_ret_void
    call ty_is_int
    test eax, eax
    jnz .Lse_ret_void
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    call ty_is_float
    test eax, eax
    jnz .Lse_ret_void
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_print_title]
    lea rcx, [rip + .Le_print_cause]
    lea r8, [rip + .Le_print_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_str_eq:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_EQ
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lse_bse_tyerr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne .Lse_bse_ok
.Lse_bse_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bse_ok:
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_bi_panic:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PANIC
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_assert:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ASSERT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov r13d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r13d, 1; je 1f
    cmp r13d, 2; jne .Lse_arity_err_bi
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_BOOL
    call sema_coerce
    cmp eax, -1; je 2f
    cmp r13d, 2; jne .Lse_ret_void
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
2:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_x86_check:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_KERNEL_C;      je 1f
    cmp rax, TARGET_LINUX_ARM64;   je 1f
    cmp rax, TARGET_MACOS_ARM64;   je 1f
    cmp rax, TARGET_UEFI_ARM64;    je 1f
    cmp rax, TARGET_WINDOWS_ARM64; je 1f
    cmp rax, TARGET_WINDOWS_ARM32; je 1f
    cmp rax, TARGET_RISCV64;     je 1f
    cmp rax, TARGET_RISCV32;     je 1f
    cmp rax, TARGET_ARM_CM;      je 1f
    cmp rax, TARGET_LINUX_ARM32; je 1f
    cmp rax, TARGET_XTENSA;      je 1f
    ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_port_title]
    lea rcx, [rip + .Le_port_cause]
    lea r8, [rip + .Le_port_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    ret

.Lse_bi_inb:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U8
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]; lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]; lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  call .Lse_bi_x86_check
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_U16; call sema_coerce
    cmp eax, -1; jne 2f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
2:  mov eax, TY_U8
    jmp .Lse_ret

.Lse_bi_outb:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_OUTB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]; lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]; lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  call .Lse_bi_x86_check
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_U16; call sema_coerce
    cmp eax, -1; je 2f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_U8; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
2:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_asm:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ASM
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]; lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]; lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR
    je .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_asm_title]
    lea rcx, [rip + .Le_asm_cause]; lea r8, [rip + .Le_asm_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_int_parse:
    # T.parse(s: str): Result<T, str>; AUX = target int type
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r14d
    mov esi, TY_STR
    call result_intern
    mov r15d, eax                           # res_ty = Result<T, str>
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax   # hidden Result temp slot
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov eax, r15d
    jmp .Lse_ret

.Lse_bi_to_string:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13d, dword ptr [rax + NODE_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    mov qword ptr [r12 + NODE_OFF_B], -1
    mov dword ptr [r12 + NODE_OFF_EXTRA], 0
    jmp .Lse_m_to_string_chk

# --- Method Call Resolution (`expr.method(args...)`) ---
.Lse_method:
    # Evaluate receiver FIRST so combinators, optionals, and struct methods can hint closures
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax                           # receiver type

    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    jne 10f
    lea r14, [rip + .Lbi_to_string]
    mov r15d, 8
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_m_eval_rest
    cmp r13d, TY_ENUM_BASE
    jae .Lse_m_eval_rest
    jmp .Lse_m_struct_pre
10: mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]

    # 1. Struct instance methods & closure-field calls (`s.cb(...)`)
    cmp r13d, TY_STRUCT_BASE
    jb 11f
    cmp r13d, TY_ENUM_BASE
    jb .Lse_m_struct_pre
11:
    # 2. Optional T? combinators hook (.map, .unwrapOr) — works for both scalar & Struct?/Enum?/Fn?
    mov edi, r13d
    call ty_opt_inner
    test eax, eax
    jnz .Lse_m_opt
12:
    # 3. Collection combinators hook (Vec<T>, slices, fixed arrays)
    movzx eax, r13b
    cmp eax, TY_VEC_BASE + 1
    jb .Lse_m_eval_rest
    cmp eax, TY_MAP
    jb .Lse_m_chk_comb
    cmp eax, TY_SLICE_BASE
    jb .Lse_m_eval_rest
    cmp eax, TY_OPT_BASE
    jb .Lse_m_chk_comb

.Lse_m_opt:
    # Optional T? combinators: `.unwrapOr(def)` and `.map(cb)`
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_unwrap_or]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_opt_unwrap_or
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_map]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_opt_map
    jmp .Lse_m_eval_rest

.Lse_m_opt_unwrap_or:
    # `opt.unwrapOr(def)` -> desugar in-place to NODE_COALESCE(opt, def) without re-evaluating opt!
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rbx, qword ptr [r12 + NODE_OFF_B]   # def expr
    mov rdi, rbx
    call sema_expr
    mov r14d, eax                           # def type
    cmp r14d, r13d
    je .Lse_mou_chain
    cmp r14d, TY_NULL
    je .Lse_mou_chain
    mov edi, r13d
    call ty_opt_inner
    mov r15d, eax                           # inner T
    mov rdi, rbx
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    jne .Lse_mou_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_qq_rhs_title]
    lea rcx, [rip + .Le_qq_rhs_cause]
    lea r8, [rip + .Le_qq_rhs_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_mou_ok
.Lse_mou_chain:
    mov rdi, rbx
    mov esi, r13d
    call sema_coerce
    mov r15d, r13d
.Lse_mou_ok:
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_COALESCE
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret

.Lse_m_opt_map:
    # `opt.map(cb)` -> synthesize cached `$cmbNNN($o: T?, $cb: (T) => U): U?`
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov edi, r13d
    call ty_opt_inner
    mov ebx, eax                            # inner T (scalar or struct/enum/fn)
    call sema_hint_push
    mov edi, 1; mov esi, TY_UNKNOWN; mov edx, ebx; xor ecx, ecx
    call sema_hint_set
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    call sema_hint_pop
    mov r14d, eax                           # cb_ty
    cmp r14d, TY_FN_BASE; jb .Lse_m_comb_badcb
    cmp r14d, TY_NULL; jae .Lse_m_comb_badcb
    mov eax, r14d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    cmp dword ptr [rax + FNTYPE_OFF_NPARAMS], 1; jne .Lse_m_comb_badcb
    cmp dword ptr [rax + FNTYPE_OFF_PTYPES], ebx; jne .Lse_m_comb_badcb
    mov edx, dword ptr [rax + FNTYPE_OFF_RET] # U
    cmp edx, 1; jb .Lse_m_comb_badcb
    cmp edx, TY_PTR; je .Lse_m_comb_badcb
    cmp edx, TY_F64; jbe 19f
    cmp edx, TY_STRUCT_BASE; jb .Lse_m_comb_badcb
    cmp edx, TY_NULL; jae .Lse_m_comb_badcb
19: # Get or synthesize optional-map helper (op = 8)
    mov edi, 8
    mov esi, r13d                           # param0_ty = T?
    mov edx, r14d                           # cb_ty = (T) => U
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_chk_comb:
    # Check collection combinator names on Vec<T>, readonly T[], T[], T[N]
    # op: 1=map,2=filter,3=reduce/fold,4=forEach,5=any/some,6=all/every,7=find,
    #     9=findIndex,10=includes,11=indexOf,12=lastIndexOf,13=join,14=slice,
    #     15=concat,16=toReversed,17=flatMap,18=sum
    xor ebx, ebx
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_map]
    call slice_eq_cstr; test eax, eax; jnz 21f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_filter]
    call slice_eq_cstr; test eax, eax; jnz 22f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_reduce]
    call slice_eq_cstr; test eax, eax; jnz 23f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_fold]
    call slice_eq_cstr; test eax, eax; jnz 23f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_foreach]
    call slice_eq_cstr; test eax, eax; jnz 24f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_any]
    call slice_eq_cstr; test eax, eax; jnz 25f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_some]
    call slice_eq_cstr; test eax, eax; jnz 25f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_all]
    call slice_eq_cstr; test eax, eax; jnz 26f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_every]
    call slice_eq_cstr; test eax, eax; jnz 26f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_find]
    call slice_eq_cstr; test eax, eax; jnz 27f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_find_idx]
    call slice_eq_cstr; test eax, eax; jnz 271f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_includes]
    call slice_eq_cstr; test eax, eax; jnz 272f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_indexof]
    call slice_eq_cstr; test eax, eax; jnz 273f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_last_idx]
    call slice_eq_cstr; test eax, eax; jnz 274f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_join]
    call slice_eq_cstr; test eax, eax; jnz 275f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_slice]
    call slice_eq_cstr; test eax, eax; jnz 276f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_concat]
    call slice_eq_cstr; test eax, eax; jnz 277f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_torev]
    call slice_eq_cstr; test eax, eax; jnz 278f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_flatmap]
    call slice_eq_cstr; test eax, eax; jnz 279f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_sum]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_comb_sum_fast
    jmp .Lse_m_eval_rest
21: mov ebx, 1; jmp .Lse_m_comb_go
22: mov ebx, 2; jmp .Lse_m_comb_go
23: mov ebx, 3; jmp .Lse_m_comb_go
24: mov ebx, 4; jmp .Lse_m_comb_go
25: mov ebx, 5; jmp .Lse_m_comb_go
26: mov ebx, 6; jmp .Lse_m_comb_go
27: mov ebx, 7; jmp .Lse_m_comb_go
271: mov ebx, 9; jmp .Lse_m_comb_go
272: mov ebx, 10; jmp .Lse_m_comb_go
273: mov ebx, 11; jmp .Lse_m_comb_go
274: mov ebx, 12; jmp .Lse_m_comb_go
275: mov ebx, 13; jmp .Lse_m_comb_go
276: mov ebx, 14; jmp .Lse_m_comb_go
277: mov ebx, 15; jmp .Lse_m_comb_go
278: mov ebx, 16; jmp .Lse_m_comb_go
279: mov ebx, 17; jmp .Lse_m_comb_go
.Lse_m_comb_sum_fast:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 280f
    mov edi, r13d; call ty_vec_elem
    test eax, eax; jz 280f
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; jne 280f
1:  mov rcx, qword ptr [rip + g_target]
    cmp rcx, TARGET_MACOS_ARM64; je 2f
    cmp rcx, TARGET_LINUX_ARM64; je 2f
    cmp rcx, TARGET_WINDOWS_ARM64; je 2f
    cmp rcx, TARGET_MACOS_X64; je 2f
    cmp rcx, TARGET_X86_64; je 2f
    cmp rcx, TARGET_WINDOWS_X64; je 2f
    jmp 280f
2:  mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SUM
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    jmp .Lse_ret
280: mov ebx, 18

.Lse_m_comb_go:
    # Determine elem_ty (r14d) and helper param0_ty (r15d: Vec<T> or readonly T[])
    mov edi, r13d
    call ty_vec_elem
    test eax, eax
    jz 28f
    mov r14d, eax                           # Vec<T> elem_ty (scalar, str, struct, enum, closure, T?, Result)
    mov r15d, r13d                          # param0_ty = Vec<T>
    jmp 29f
28: mov r14d, r13d
    and r14d, 15                            # slice/array elem_ty
    lea r15d, [r14d + TY_SLICE_BASE]        # param0_ty = readonly T[]
29:
    cmp ebx, 3;  je .Lse_m_comb_reduce
    cmp ebx, 10; je .Lse_m_comb_val
    cmp ebx, 11; je .Lse_m_comb_val
    cmp ebx, 12; je .Lse_m_comb_val
    cmp ebx, 13; je .Lse_m_comb_join
    cmp ebx, 14; je .Lse_m_comb_slice
    cmp ebx, 15; je .Lse_m_comb_concat
    cmp ebx, 16; je .Lse_m_comb_0arg
    cmp ebx, 18; je .Lse_m_comb_0arg

    # 1-arg closure combinators: map(1), filter(2), forEach(4), any/some(5), all/every(6), find(7), findIndex(9), flatMap(17)
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov edx, TY_BOOL
    cmp ebx, 1;  jne 30f; mov edx, TY_UNKNOWN; jmp 31f
30: cmp ebx, 17; jne 301f; mov edx, TY_UNKNOWN; jmp 31f
301: cmp ebx, 4; jne 31f; mov edx, TY_VOID
31: call sema_hint_push
    mov edi, 1; mov esi, edx; mov edx, r14d; xor ecx, ecx
    call sema_hint_set
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    call sema_hint_pop
    mov ecx, eax                            # cb_ty
    cmp ecx, TY_FN_BASE; jb .Lse_m_comb_badcb
    cmp ecx, TY_NULL; jae .Lse_m_comb_badcb
    mov eax, ecx; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea r8, [rip + g_fntypes]; add rax, r8
    cmp dword ptr [rax + FNTYPE_OFF_NPARAMS], 1; jne .Lse_m_comb_badcb
    cmp dword ptr [rax + FNTYPE_OFF_PTYPES], r14d; jne .Lse_m_comb_badcb
    mov edx, dword ptr [rax + FNTYPE_OFF_RET]
    cmp ebx, 17; jne 315f
    # flatMap: return type must be Vec<U>
    mov edi, edx; call ty_vec_elem
    test eax, eax; jz .Lse_m_comb_badcb
    jmp 33f
315: cmp ebx, 1; jne 32f
    # map: return elem type U must be valid Vec<U> element (1..TY_F64 excl ptr, or struct/enum/fn/opt/res)
    cmp edx, 1; jb .Lse_m_comb_badcb
    cmp edx, TY_PTR; je .Lse_m_comb_badcb
    cmp edx, TY_F64; jbe 33f
    movzx r8d, dl
    cmp r8d, TY_OPT_BASE; jb .Lse_m_comb_badcb
    cmp r8d, TY_NULL; jae .Lse_m_comb_badcb
    jmp 33f
32: cmp ebx, 4; je 33f                      # forEach accepts any return type (ignored)
    # filter, any/some, all/every, find, findIndex require bool predicate
    cmp edx, TY_BOOL; jne .Lse_m_comb_badcb
33: mov edi, ebx                            # op
    mov esi, r15d                           # param0_ty
    mov edx, ecx                            # cb_ty
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_val:
    # 1-arg value combinators: includes(10), indexOf(11), lastIndexOf(12) -> arg0: elem_ty
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, ebx; mov esi, r15d; mov edx, r14d
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_join:
    # join(sep: str): str
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, 13; mov esi, r15d; mov edx, TY_STR
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_slice:
    # slice(start: i64, end: i64): Vec<T>
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r8, qword ptr [r12 + NODE_OFF_B]
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT]
    push r8; push r9
    mov rdi, r8; call sema_expr
    mov rdi, qword ptr [rsp + 8]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je 1f
    mov rdi, qword ptr [rsp]; call sema_expr
    mov rdi, qword ptr [rsp]; mov esi, TY_I64; call sema_coerce
1:  pop r9; pop r8
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, 14; mov esi, r15d; mov edx, TY_I64
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_concat:
    # concat(other: Vec<T> | readonly T[] | T[N]): Vec<T>
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_expr
    mov ecx, eax                            # other_ty
    mov edi, ecx; call ty_vec_elem
    test eax, eax; jz 1f
    cmp eax, r14d; jne .Lse_m_comb_badcb
    mov edx, ecx                            # param1_ty = Vec<T>
    jmp 2f
1:  movzx eax, cl
    cmp eax, TY_SLICE_BASE; jb .Lse_m_comb_badcb
    cmp eax, TY_OPT_BASE; jae .Lse_m_comb_badcb
    and eax, 15
    cmp eax, r14d; jne .Lse_m_comb_badcb
    lea edx, [r14d + TY_SLICE_BASE]         # param1_ty = readonly T[]
2:  mov edi, 15; mov esi, r15d
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_0arg:
    # 0-arg combinators: toReversed(16): Vec<T>, sum(18): T
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    cmp ebx, 18; jne 1f
    mov edi, r14d; call ty_is_int; test eax, eax; jnz 1f
    mov edi, r14d; call ty_is_float; test eax, eax; jz .Lse_m_comb_badcb
1:  mov edi, ebx; mov esi, r15d; xor edx, edx
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_reduce:
    # 2-arg combinator: `xs.reduce(init, cb)` / `xs.fold(init, cb)`
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r8, qword ptr [r12 + NODE_OFF_B]    # arg0 = init
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT] # arg1 = cb
    push r8; push r9
    mov rdi, r8
    call sema_expr
    pop r9; pop r8
    mov ecx, eax                            # init_ty
    # Build closure hint: (init_ty, elem_ty) => init_ty
    push r8; push r9; push rcx
    call sema_hint_push
    mov edi, 2; mov esi, ecx; mov edx, ecx; mov ecx, r14d
    call sema_hint_set
    mov rdi, r9
    call sema_expr
    call sema_hint_pop
    pop rcx; pop r9; pop r8
    mov edx, eax                            # cb_ty
    cmp edx, TY_FN_BASE; jb .Lse_m_comb_badcb
    cmp edx, TY_NULL; jae .Lse_m_comb_badcb
    mov eax, edx; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea r10, [rip + g_fntypes]; add rax, r10
    cmp dword ptr [rax + FNTYPE_OFF_NPARAMS], 2; jne .Lse_m_comb_badcb
    mov ecx, dword ptr [rax + FNTYPE_OFF_PTYPES]        # A = p0
    cmp dword ptr [rax + FNTYPE_OFF_PTYPES + 4], r14d; jne .Lse_m_comb_badcb
    cmp dword ptr [rax + FNTYPE_OFF_RET], ecx; jne .Lse_m_comb_badcb
    # Coerce init expr to A (handles e.g. `xs.reduce(0, (a: i32, x: i32) => a + x)`)
    push rdx
    mov rdi, r8
    mov esi, ecx
    call sema_coerce
    pop rdx
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, 3                              # op = reduce
    mov esi, r15d                           # param0_ty
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn

.Lse_m_comb_rewrite:
    # Rewrite NODE_METHOD -> NODE_CALL calling synthesized combinator fn_idx (rax)
    mov rcx, qword ptr [r12 + NODE_OFF_A]   # recv node idx
    mov rdx, qword ptr [r12 + NODE_OFF_B]   # orig arg list head
    mov r8, rcx; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], edx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], 0
    mov qword ptr [r12 + NODE_OFF_C], 0
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    jmp .Lse_c_user

.Lse_m_comb_badcb:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_m_eval_rest:
    # Evaluate method arguments for built-in methods (hinting Vec<Fn>.push((x) => ...))
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    cmp rbx, -1
    je .Lse_method_dispatch
    cmp r13b, TY_VEC_AGG
    jne 13f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_push]
    call slice_eq_cstr
    test eax, eax
    jz 13f
    call sema_hint_push
    mov edi, r13d
    call ty_vec_elem
    mov edi, eax
    call sema_hint_try_type
    mov rdi, rbx
    call sema_expr
    call sema_hint_pop
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
13: cmp rbx, -1
    je .Lse_method_dispatch
    mov rdi, rbx
    call sema_expr
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 13b

.Lse_method_after_args:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax                           # receiver type
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    jne 14f
    lea r14, [rip + .Lbi_to_string]
    mov r15d, 8
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_m_to_string
    cmp r13d, TY_ENUM_BASE
    jae .Lse_m_to_string
    jmp .Lse_m_struct
14: mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_method_dispatch
    cmp r13d, TY_ENUM_BASE
    jb .Lse_m_struct

.Lse_method_dispatch:
    # .toString() on StringBuilder, int, float, bool, str
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_to_string]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_to_string

    # StringBuilder methods (TY_SB)
    cmp r13d, TY_SB
    je .Lse_m_sb

    # Map<K, V> & Set<T> methods
    movzx eax, r13b
    cmp eax, TY_MAP
    je .Lse_m_map
    cmp eax, TY_SET
    je .Lse_m_set

    # Vec<T> methods (TY_VEC_BASE+1 .. TY_MAP-1, including TY_VEC_AGG | (agg << 16))
    movzx eax, r13b
    cmp eax, TY_VEC_BASE + 1
    jb .Lse_m_chk_str
    cmp eax, TY_MAP
    jb .Lse_m_vec
    jmp .Lse_m_chk_str

.Lse_m_struct_pre:
    # Struct instance method (hinting closure args) OR calling a closure field `s.cb(...)`
    lea edi, [r13d - TY_STRUCT_BASE]
    mov rsi, r14
    mov edx, r15d
    call sema_find_struct_method
    test rax, rax
    js .Lse_m_struct_field_chk
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    cmp dword ptr [rcx + FN_OFF_NPARAMS], 0
    je .Lse_m_struct_field_chk
    movzx edx, byte ptr [rcx + FN_OFF_PTYPES]
    cmp edx, r13d
    jne .Lse_m_struct_field_chk
    # Evaluate args with hints from method params[1..]
    push rax                                # save fn_idx
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov r14d, 1                             # param index (0 = self)
    mov r15, rcx                            # FnSym
15: cmp rbx, -1
    je 17f
    call sema_hint_push
    cmp r14d, dword ptr [r15 + FN_OFF_NPARAMS]
    jae 16f
    cmp r14d, 8
    jae 16f
    movzx edi, byte ptr [r15 + FN_OFF_PTYPES + r14]
    cmp edi, TY_FN_BASE
    jb 16f
    cmp edi, TY_NULL
    jae 16f
    call sema_hint_from_fnty
16: mov rdi, rbx
    call sema_expr
    call sema_hint_pop
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    inc r14d
    jmp 15b
17: pop rax                                 # fn_idx
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    mov r8, rcx
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], edx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], 0
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    jmp .Lse_c_user

.Lse_m_struct_field_chk:
    # Check if `s.cb(args)` calls a closure-typed field on struct `s`
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    je .Lse_m_to_string
    lea edi, [r13d - TY_STRUCT_BASE]
    mov rsi, r14
    mov edx, r15d
    call struct_find_field
    cmp eax, -1
    je .Lse_m_struct_miss_eval
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    add rax, rcx
    mov edx, dword ptr [rax + SFIELD_OFF_TYPE]
    cmp edx, TY_FN_BASE
    jb .Lse_m_struct_miss_eval
    cmp edx, TY_NULL
    jae .Lse_m_struct_miss_eval
    mov ecx, dword ptr [rax + SFIELD_OFF_OFFSET]
    push rcx                                # field byte offset
    push rdx                                # field fn_ty
    mov edi, NODE_FIELD
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    pop r8                                  # field fn_ty
    pop rcx                                 # field byte offset
    mov r9, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], r9
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL_IND
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov eax, r8d                            # callee_ty already known
    jmp .Lse_call_ind_have_callee

.Lse_m_struct_miss_eval:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
18: cmp rbx, -1
    je .Lse_m_unknown
    mov rdi, rbx
    call sema_expr
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 18b

.Lse_m_struct:
    # Struct instance methods: `s.method(args...)` -> desugar in-place to `StructName$method(s, args...)`
    lea edi, [r13d - TY_STRUCT_BASE]
    mov rsi, r14
    mov edx, r15d
    call sema_find_struct_method
    test rax, rax
    js .Lse_m_struct_miss
    # Verify method takes receiver struct as param 0 (not a static associated method)
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    cmp dword ptr [rcx + FN_OFF_NPARAMS], 0
    je .Lse_m_struct_miss
    movzx edx, byte ptr [rcx + FN_OFF_PTYPES]
    cmp edx, r13d
    jne .Lse_m_struct_miss
    # Rewrite NODE_METHOD -> NODE_CALL with receiver prepended to argument list
    mov rcx, qword ptr [r12 + NODE_OFF_A]   # recv node idx
    mov rdx, qword ptr [r12 + NODE_OFF_B]   # orig arg list head
    mov r8, rcx
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], edx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], 0
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    jmp .Lse_c_user
.Lse_m_struct_miss:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    je .Lse_m_to_string
    jmp .Lse_m_unknown

.Lse_m_chk_str:
    # Remaining methods require `str` receiver
    cmp r13d, TY_STR
    jne .Lse_m_unknown

    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_slice]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_slice
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_starts]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_starts
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_ends]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_ends
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_contains]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_contains
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_includes]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_contains
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_indexof]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_indexof
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_last_idx]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_last_indexof
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_split]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_split
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim_start]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim_start
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim_end]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim_end
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_replace]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_replace
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_replace_all]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_replace
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_upper]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_upper
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_upper_ts]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_upper
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_lower]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_lower
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_lower_ts]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_lower
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_repeat]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_repeat
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pad_start]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_pad_start
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pad_end]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_pad_end
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_char_at]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_char_at
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_char_code_at]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_char_code_at

.Lse_m_unknown:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_m_undef_title]
    lea rcx, [rip + .Le_m_undef_cause]
    lea r8, [rip + .Le_m_undef_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_m_to_string:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    cmp r13d, TY_SB
    jne .Lse_m_to_string_chk
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_TO_STR
    mov dword ptr [r12 + NODE_OFF_AUX], TY_SB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    mov eax, TY_STR
    jmp .Lse_ret
.Lse_m_to_string_chk:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, TY_BOOL; je 1f
    cmp r13d, TY_STR;  je 1f
    mov edi, r13d; call ty_is_int; test eax, eax; jnz 1f
    mov edi, r13d; call ty_is_float; test eax, eax; jnz 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov eax, TY_STR
    jmp .Lse_ret

# A single length read needs no cache. Repeated .len() calls in a loop
# can reuse the same checked entry as a string subscript.
sema_cache_loop_len:
    cmp qword ptr [rip + s_loop_depth], 0
    je 1f
    mov rax, qword ptr [rip + s_cur_fnsym]
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
1:  ret

.Lse_m_str_len:
    call sema_cache_loop_len
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_m_str_slice:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SLICE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

.Lse_m_str_starts:
    mov eax, BUILTIN_STR_STARTS
    jmp .Lse_m_str_pred
.Lse_m_str_ends:
    mov eax, BUILTIN_STR_ENDS
    jmp .Lse_m_str_pred
.Lse_m_str_contains:
    mov eax, BUILTIN_STR_CONTAINS
.Lse_m_str_pred:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_m_str_indexof:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_INDEX_OF
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_OPT_BASE + TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov edi, TY_OPT_BASE + TY_I64
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax   # temp 16B i64? slot
    mov eax, TY_OPT_BASE + TY_I64
    jmp .Lse_ret

.Lse_bi_ok:
    mov eax, NODE_RES_OK
    jmp .Lse_bi_res_ctor
.Lse_bi_err:
    mov eax, NODE_RES_ERR
.Lse_bi_res_ctor:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov dword ptr [r12 + NODE_OFF_KIND], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_UNKNOWN
    mov dword ptr [r12 + NODE_OFF_SYM], -1
    mov eax, TY_UNKNOWN
    jmp .Lse_ret

# Built-in "net" module function type-checking (eax = BUILTIN_NET_*)
.Lse_bi_net:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov ebx, eax                            # builtin id
    mov r13d, dword ptr [r12 + NODE_OFF_EXTRA] # argc
    mov r14, qword ptr [r12 + NODE_OFF_A]   # arg0
    cmp ebx, BUILTIN_FS_OPEN_READ;  je .Lsbf_stream_open
    cmp ebx, BUILTIN_FS_OPEN_WRITE; je .Lsbf_stream_open
    cmp ebx, BUILTIN_FS_OPEN_APPEND;je .Lsbf_stream_open
    cmp ebx, BUILTIN_FS_READ;       je .Lsbf_stream_io
    cmp ebx, BUILTIN_FS_WRITE;      je .Lsbf_stream_io
    cmp ebx, BUILTIN_FS_CLOSE;      je .Lsbf_stream_close
    cmp ebx, BUILTIN_MATH_SQRT;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_ABS;       je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_FLOOR;     je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_CEIL;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_ROUND;     je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_TRUNC;     je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_SIN;       je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_COS;       je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_TAN;       je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_EXP;       je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_LN;        je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_LOG2;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_LOG10;     je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_ATAN;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_ASIN;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_ACOS;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_IS_NAN;    je .Lsbm_unary_bool
    cmp ebx, BUILTIN_MATH_IS_INF;    je .Lsbm_unary_bool
    cmp ebx, BUILTIN_MATH_MIN;       je .Lsbm_binary
    cmp ebx, BUILTIN_MATH_MAX;       je .Lsbm_binary
    cmp ebx, BUILTIN_MATH_FMOD;      je .Lsbm_binary
    cmp ebx, BUILTIN_MATH_POW;       je .Lsbm_binary
    cmp ebx, BUILTIN_MATH_ATAN2;     je .Lsbm_binary
    cmp ebx, BUILTIN_MATH_PI;        je .Lsbm_const
    cmp ebx, BUILTIN_MATH_E;         je .Lsbm_const
    cmp ebx, BUILTIN_NET_TCP_LISTEN; je .Lsbn_listen_bind
    cmp ebx, BUILTIN_NET_TCP_LISTEN_REUSE; je .Lsbn_listen_bind
    cmp ebx, BUILTIN_NET_UDP_BIND;   je .Lsbn_listen_bind
    cmp ebx, BUILTIN_NET_RECV_BYTES; je .Lsbn_wait
    cmp ebx, BUILTIN_NET_SEND_BYTES; je .Lsbn_send_bytes
    cmp ebx, BUILTIN_NET_COPY_BYTES; je .Lsbn_copy_bytes
    cmp ebx, BUILTIN_NET_FIND_HDR;   je .Lsbn_find_hdr
    cmp ebx, BUILTIN_NET_UDP_RECV_FROM; je .Lsbn_udp_recv_from
    cmp ebx, BUILTIN_NET_UDP_SEND_BYTES; je .Lsbn_udp_send_bytes
    cmp ebx, BUILTIN_NET_UDP_RECV_BATCH; je .Lsbn_udp_recv_batch
    cmp ebx, BUILTIN_NET_UDP_SEND_BATCH; je .Lsbn_udp_send_batch
    cmp ebx, BUILTIN_NET_READ_U32BE;  je .Lsbn_read_u32be
    cmp ebx, BUILTIN_NET_WRITE_U32BE; je .Lsbn_write_u32be
    cmp ebx, BUILTIN_NET_READ_U64BE;  je .Lsbn_read_u32be
    cmp ebx, BUILTIN_NET_WRITE_U64BE; je .Lsbn_write_u32be
    cmp ebx, BUILTIN_NET_EQ_BYTES;    je .Lsbn_eq_bytes
    cmp ebx, BUILTIN_NET_WAIT;       je .Lsbn_wait
    cmp ebx, BUILTIN_NET_TCP_ACCEPT; je .Lsbn_accept
    cmp ebx, BUILTIN_NET_CLOSE;      je .Lsbn_i64_1
    cmp ebx, BUILTIN_NET_TCP_CONNECT;je .Lsbn_str_i64
    cmp ebx, BUILTIN_NET_SEND;       je .Lsbn_i64_str
    cmp ebx, BUILTIN_NET_RECV;       je .Lsbn_recv
    cmp ebx, BUILTIN_NET_UDP_RECV;   je .Lsbn_recv
    cmp ebx, BUILTIN_NET_UDP_SENDTO; je .Lsbn_udp_sendto
    cmp ebx, BUILTIN_FS_READ_FILE;   je .Lsbf_read_file
    cmp ebx, BUILTIN_FS_WRITE_FILE;  je .Lsbf_write_file
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lsbf_exists
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lsbf_remove
    cmp ebx, BUILTIN_FS_READ_LINE;   je .Lsbf_read_line
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lsbf_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lsbf_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lsbf_write_bytes
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lsbf_remove
    cmp ebx, BUILTIN_FS_RMDIR;       je .Lsbf_remove
    cmp ebx, BUILTIN_FS_IS_DIR;      je .Lsbf_exists
    cmp ebx, BUILTIN_FS_IS_FILE;     je .Lsbf_exists
    cmp ebx, BUILTIN_FS_FILE_SIZE;   je .Lsbf_remove
    cmp ebx, BUILTIN_FS_RENAME;      je .Lsbf_write_file
    cmp ebx, BUILTIN_FS_LIST_DIR;    je .Lsbf_list_dir
    cmp ebx, BUILTIN_OS_ARGC;        je .Lsbo_argc
    cmp ebx, BUILTIN_OS_ARG;         je .Lsbo_arg
    cmp ebx, BUILTIN_OS_ARG_STR;     je .Lsbo_arg_str
    cmp ebx, BUILTIN_OS_ENV;         je .Lsbo_env
    cmp ebx, BUILTIN_OS_NOW_MS;      je .Lsbo_now_ms
    cmp ebx, BUILTIN_OS_EXIT;        je .Lsbo_exit
    cmp ebx, BUILTIN_UEFI_ARCH;      je .Lsbu_str
    cmp ebx, BUILTIN_UEFI_VENDOR;    je .Lsbu_str
    cmp ebx, BUILTIN_UEFI_CMDLINE;   je .Lsbu_str
    cmp ebx, BUILTIN_UEFI_SPEC_MAJ;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_SPEC_MIN;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_FW_REV;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_MEM_BYTES; je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_READ_KEY;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_WAIT_KEY;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_SYSTAB;    je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_IMGH;      je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_CLEAR;     je .Lsbu_void_0
    cmp ebx, BUILTIN_UEFI_REBOOT;    je .Lsbu_void_0
    cmp ebx, BUILTIN_UEFI_SHUTDOWN;  je .Lsbu_void_0
    cmp ebx, BUILTIN_UEFI_SLEEP_MS;  je .Lsbu_void_i64
    cmp ebx, BUILTIN_UEFI_EN_CURSOR; je .Lsbu_void_bool
    cmp ebx, BUILTIN_UEFI_SETCOLOR;  je .Lsbu_void_2i64
    cmp ebx, BUILTIN_UEFI_SETCURSOR; je .Lsbu_void_2i64
    cmp ebx, BUILTIN_UEFI_FEXISTS;   je .Lsbu_bool_str
    cmp ebx, BUILTIN_UEFI_FSIZE;     je .Lsbu_i64_str
    cmp ebx, BUILTIN_UEFI_READFILE;  je .Lsbu_optstr_str
    cmp ebx, BUILTIN_UEFI_BOOTIMG;   je .Lsbu_i64_2str
    cmp ebx, BUILTIN_UEFI_GOP_W;     je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_H;     je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_STRIDE;je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_FMT;   je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_SIZE;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_FB;    je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_GOP_RECT;  je .Lsbu_void_5i64
    cmp ebx, BUILTIN_UEFI_ALLOC_PG;  je .Lsbu_unsafe_i64_1i64
    cmp ebx, BUILTIN_UEFI_FREE_PG;   je .Lsbu_unsafe_void_2i64
    cmp ebx, BUILTIN_UEFI_EXIT_BS;   je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_LOC_PROTO; je .Lsbu_unsafe_i64_2i64
    cmp ebx, BUILTIN_UEFI_TIME_Y;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_MO;   je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_D;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_H;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_MI;   je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_S;    je .Lsbu_i64
    cmp ebx, BUILTIN_OS_PID;         je .Lsbo_now_ms
    cmp ebx, BUILTIN_OS_FORK;        je .Lsbo_fork
    cmp ebx, BUILTIN_OS_SLEEP_MS;    je .Lsbo_exit
    cmp ebx, BUILTIN_OS_CWD;         je .Lsbo_cwd
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lsbf_remove
    cmp ebx, BUILTIN_OS_EXEC;        je .Lsbo_exec
    cmp ebx, BUILTIN_OS_EXEC_OUT;    je .Lsbo_exec_out
    cmp ebx, BUILTIN_NET_SET_NONBLOCK; je .Lsbn_i64_1
    cmp ebx, BUILTIN_NET_EPOLL_CREATE; je .Lsbn_i64_0
    cmp ebx, BUILTIN_NET_EPOLL_ADD;    je .Lsbn_i64_3
    cmp ebx, BUILTIN_NET_EPOLL_MOD;    je .Lsbn_i64_3
    cmp ebx, BUILTIN_NET_EPOLL_DEL;    je .Lsbn_i64_2
    cmp ebx, BUILTIN_NET_EPOLL_WAIT;   je .Lsbn_epoll_wait
    # Only handle operations dereference the first argument. Constructors
    # take ordinary integers and join takes a worker ID.
    cmp ebx, BUILTIN_SYNC_ATOMIC_LOAD
    jb .Lsync_dispatch
    cmp ebx, BUILTIN_SYNC_CHAN_FREE
    ja .Lsync_dispatch
    cmp ebx, BUILTIN_SYNC_MUTEX_NEW
    je .Lsync_dispatch
    cmp ebx, BUILTIN_SYNC_CHAN_NEW
    je .Lsync_dispatch
    mov rdi, r12
    call sema_sync_arg
    test rax, rax
    jz .Lsync_dispatch
    cmp dword ptr [rax + SEM_SYNC_FREED], 0
    je .Lsync_dispatch
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9d
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
    lea rsi, [rip + .Le_sync_lifetime_code]
    lea rdx, [rip + .Le_sync_lifetime_title]
    lea rcx, [rip + .Le_sync_lifetime_cause]
    lea r8, [rip + .Le_sync_lifetime_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsync_dispatch:
    cmp ebx, BUILTIN_SYNC_JOIN;        je .Lsbs_i64_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_NEW;  je .Lsbs_i64_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_LOAD; je .Lsbs_i64_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_STORE;je .Lsbs_void_2
    cmp ebx, BUILTIN_SYNC_ATOMIC_ADD;  je .Lsbs_i64_2
    cmp ebx, BUILTIN_SYNC_ATOMIC_CAS;  je .Lsbs_bool_3
    cmp ebx, BUILTIN_SYNC_ATOMIC_FREE; je .Lsbs_void_1
    cmp ebx, BUILTIN_SYNC_MUTEX_NEW;   je .Lsbs_i64_0
    cmp ebx, BUILTIN_SYNC_MUTEX_LOCK;  je .Lsbs_void_1
    cmp ebx, BUILTIN_SYNC_MUTEX_UNLOCK;je .Lsbs_void_1
    cmp ebx, BUILTIN_SYNC_MUTEX_FREE;  je .Lsbs_void_1
    cmp ebx, BUILTIN_SYNC_CHAN_NEW;    je .Lsbs_i64_1
    cmp ebx, BUILTIN_SYNC_CHAN_SEND;   je .Lsbs_bool_2
    cmp ebx, BUILTIN_SYNC_CHAN_RECV;   je .Lsbs_chan_recv
    cmp ebx, BUILTIN_SYNC_CHAN_CLOSE;  je .Lsbs_void_1
    cmp ebx, BUILTIN_SYNC_CHAN_FREE;   je .Lsbs_void_1
    cmp ebx, BUILTIN_JSON_VALIDATE;    je .Lsbj_bool_1str
    cmp ebx, BUILTIN_JSON_HAS;         je .Lsbj_bool_2str
    cmp ebx, BUILTIN_JSON_GET_STR;     je .Lsbj_optstr_2str
    cmp ebx, BUILTIN_JSON_GET_INT;     je .Lsbj_opti64_2str
    cmp ebx, BUILTIN_JSON_GET_FLOAT;   je .Lsbj_optf64_2str
    cmp ebx, BUILTIN_JSON_GET_BOOL;    je .Lsbj_optbool_2str
    cmp ebx, BUILTIN_JSON_GET_RAW;     je .Lsbj_optstr_2str
    cmp ebx, BUILTIN_JSON_GET_PATH;    je .Lsbj_optstr_2str
    cmp ebx, BUILTIN_JSON_ARRAY_LEN;   je .Lsbj_i64_1str
    cmp ebx, BUILTIN_JSON_ARRAY_GET;   je .Lsbj_optstr_str_i64
    cmp ebx, BUILTIN_JSON_STRINGIFY_STR; je .Lsbj_str_1str
    cmp ebx, BUILTIN_JSON_MINIFY;      je .Lsbj_str_1str
    cmp ebx, BUILTIN_JSON_COUNT_MATCHES; je .Lsbj_i64_3str
    cmp ebx, BUILTIN_REGEX_TEST;       je .Lsbj_bool_2str
    cmp ebx, BUILTIN_REGEX_FIND;       je .Lsbj_optstr_2str
    cmp ebx, BUILTIN_REGEX_FIND_INDEX; je .Lsbj_opti64_2str
    cmp ebx, BUILTIN_REGEX_COUNT;      je .Lsbj_i64_2str
    cmp ebx, BUILTIN_REGEX_FIND_ALL;   je .Lsbj_vecstr_2str
    cmp ebx, BUILTIN_REGEX_REPLACE;    je .Lsbj_str_3str
    cmp ebx, BUILTIN_REGEX_REPLACE_ALL;je .Lsbj_str_3str
    cmp ebx, BUILTIN_REGEX_SPLIT;      je .Lsbj_vecstr_2str
    jmp .Lse_arity_err_bi

# --- Builtin "json" & "regex" type-checking handlers ---
.Lsbj_bool_1str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL; jmp .Lse_ret
.Lsbj_bool_2str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL; jmp .Lse_ret
.Lsbj_i64_1str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_i64_2str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_i64_3str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_str_1str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lsbj_str_3str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lsbj_optstr_2str:
    mov r15d, TY_OPT_BASE + TY_STR; jmp .Lsbj_opt_2str_do
.Lsbj_opti64_2str:
    mov r15d, TY_OPT_BASE + TY_I64; jmp .Lsbj_opt_2str_do
.Lsbj_optf64_2str:
    mov r15d, TY_OPT_BASE + TY_F64; jmp .Lsbj_opt_2str_do
.Lsbj_optbool_2str:
    mov r15d, TY_OPT_BASE + TY_BOOL
.Lsbj_opt_2str_do:
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret
.Lsbj_optstr_str_i64:
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret
.Lsbj_vecstr_2str:
    call .Lsbf_check_alloc
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

# math.sqrt and math.abs preserve the argument precision.
.Lsbm_unary:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64 # recover from bad arguments
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lsbm_unary_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbm_binary:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    cmp r13d, 2; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_TYPE], eax
    jne .Lsbn_tyerr
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lsbm_const:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_F64
    jmp .Lse_ret

# (port: i64) OR (ip: str, port: i64) -> i64
.Lsbn_listen_bind:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1
    je .Lsbn_i64_1
    cmp r13d, 2
    je .Lsbn_str_i64
    jmp .Lse_arity_err_bi

# (a: i64) -> i64
.Lsbn_accept:
    # A parallel accept loop can move the body to a separate worker frame.
    mov qword ptr [rip + g_recv_used], 1
.Lsbn_i64_1:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.epollCreate(): i64 / sync.mutexNew(): i64
.Lsbs_i64_0:
    call .Lsbf_check_hosted
.Lsbn_i64_0:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbs_i64_1:
    call .Lsbf_check_hosted
    jmp .Lsbn_i64_1

.Lsbn_wait:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64;        je .Lsbn_socket_args
    cmp rax, TARGET_LINUX_ARM64;   je .Lsbn_socket_args
    cmp rax, TARGET_MACOS_X64;     je .Lsbn_socket_args
    cmp rax, TARGET_MACOS_ARM64;   je .Lsbn_socket_args
    cmp rax, TARGET_WINDOWS_X64;   je .Lsbn_socket_args
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_wait_title]
    lea rcx, [rip + .Le_wait_cause]
    cmp ebx, BUILTIN_NET_RECV_BYTES; jne 1f
    lea rdx, [rip + .Le_recv_bytes_title]
    lea rcx, [rip + .Le_recv_bytes_cause]
1:  lea r8, [rip + .Le_wait_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsbn_socket_args:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    jne .Lsbn_i64_2
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lsbf_mut_bytes

# net.sendBytes(fd: i64, buf: readonly u8[], len: i64): i64
.Lsbn_send_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.copyBytes(dst: u8[], dstOff: i64, src: readonly u8[], len: i64): i64
.Lsbn_copy_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.findHeaderEnd(buf: readonly u8[], start: i64, limit: i64): i64
.Lsbn_find_hdr:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.udpRecvFrom(fd: i64, buf: u8[], peer: u8[]): i64
.Lsbn_udp_recv_from:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov eax, TY_I64
    jmp .Lse_ret

# net.udpSendToBytes(fd: i64, buf: readonly u8[], len: i64, peer: readonly u8[]): i64
.Lsbn_udp_send_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov eax, TY_I64
    jmp .Lse_ret

# net.udpRecvBatch(fd: i64, bufs: u8[], peers: u8[], lens: i64[], stride: i64): i64
.Lsbn_udp_recv_batch:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 5; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 3f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 3f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
3:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.udpSendBatch(fd: i64, bufs: readonly u8[], peers: readonly u8[], lens: readonly i64[], count: i64, stride: i64): i64
.Lsbn_udp_send_batch:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 6; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_I64; je 3f
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 3f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 3f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
3:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.readU32BE(buf: readonly u8[], off: i64): i64
.Lsbn_read_u32be:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.writeU32BE(buf: u8[], off: i64, val: i64): void
.Lsbn_write_u32be:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# net.eqBytes(buf: readonly u8[], offA: i64, offB: i64, len: i64): bool
.Lsbn_eq_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# (a: i64, b: i64) -> i64
.Lsbs_i64_2:
    call .Lsbf_check_hosted
.Lsbn_i64_2:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (a: i64, b: i64, c: i64) -> i64
.Lsbn_i64_3:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.epollWait(ep: i64, outFds: i64[], timeoutMs: i64): i64
.Lsbn_epoll_wait:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # arg1: outFds
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 10f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
10: cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz 1f
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT] # arg2: timeoutMs
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# sync void(i64) / void(i64, i64) / bool(i64, i64) / bool(i64, i64, i64) / i64?(i64)
.Lsbs_void_1:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret
.Lsbs_void_2:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret
.Lsbs_bool_2:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbs_bool_3:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbs_chan_recv:
    call .Lsbf_check_hosted
    mov r15d, TY_OPT_BASE + TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# sync.spawn(workerFn, arg: i64): i64 — safe compile-time checked OS thread spawn!
.Lse_bi_sync_spawn:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SYNC_SPAWN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg0: workerFn ident
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_fp_bad
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # arg1: i64 arg
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    push rax
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    pop rcx
    test rax, rax; js .Lse_fp_undef
    cmp rax, 0x10000; jae .Lse_fp_undef
    mov rdx, rax; shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE
    jnz .Lse_fp_bad
    cmp dword ptr [rdx + FN_OFF_NPARAMS], 1; jne .Lse_fp_bad
    cmp byte ptr [rdx + FN_OFF_PTYPES], TY_I64; jne .Lse_fp_bad
    cmp dword ptr [rdx + FN_OFF_RET_TYPE], TY_I64; jne .Lse_fp_bad
    inc dword ptr [rdx + FN_OFF_CALLED]
    mov dword ptr [r12 + NODE_OFF_AUX], eax # worker fn_idx
    mov qword ptr [r12 + NODE_OFF_A], r14   # replace arg list with arg1
    mov qword ptr [r12 + NODE_OFF_B], 0
    mov rdi, r14; call sema_expr
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (ip: str, port: i64) -> i64
.Lsbn_str_i64:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (fd: i64, data: str) -> i64
.Lsbn_i64_str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (fd: i64, maxBytes: i64) -> str
.Lsbn_recv:
    mov qword ptr [rip + g_recv_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# (fd: i64, ip: str, port: i64, msg: str) -> i64
.Lsbn_udp_sendto:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# --- Built-in "fs" and "os" module type checking ---
.Lsbf_check_hosted:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_KERNEL_C;   je .Lsbf_freestand
    cmp rax, TARGET_KERNEL;     je .Lsbf_freestand
    cmp rax, TARGET_MBR;        je .Lsbf_freestand
    cmp rax, TARGET_UEFI;       je .Lsbf_freestand
    cmp rax, TARGET_UEFI_ARM64; je .Lsbf_freestand
    ret
.Lsbf_check_alloc:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_KERNEL_C;   je .Lsbf_freestand
    cmp rax, TARGET_KERNEL;     je .Lsbf_freestand
    cmp rax, TARGET_MBR;        je .Lsbf_freestand
    ret
.Lsbf_freestand:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_fsos_title]
    lea rcx, [rip + .Le_fsos_cause]
    lea r8, [rip + .Le_fsos_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    ret

# fs.readFile(path: str): Result<str, i64>
.Lsbf_read_file:
    call .Lsbf_check_hosted
    mov edi, TY_STR; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.writeFile(path: str, data: str): Result<i64, i64>
.Lsbf_write_file:
    call .Lsbf_check_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.exists(path: str): bool
.Lsbf_exists:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# fs.remove(path: str): Result<i64, i64>
.Lsbf_remove:
    call .Lsbf_check_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.readLine(): str?
.Lsbf_read_line:
    call .Lsbf_check_hosted
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

# fs.listDir(path: str): Vec<str>
.Lsbf_list_dir:
    call .Lsbf_check_hosted
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# Persistent byte streams currently use Linux x86_64 syscalls.
.Lsbf_stream_target:
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_stream_title]
    lea rcx, [rip + .Le_stream_cause]
    lea r8, [rip + .Le_stream_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  ret

.Lsbf_stream_open:
    call .Lsbf_stream_target
    jmp .Lsbj_i64_1str
.Lsbf_stream_close:
    call .Lsbf_stream_target
    jmp .Lsbn_i64_1

# fs.read/write(fd, buf, offset, count): i64. Reject non-identifier buffers
# because the backend reads their pointer and length from variable slots.
.Lsbf_stream_io:
    call .Lsbf_stream_target
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbf_stream_bounds
    cmp ecx, TY_SLICE_BASE + TY_U8; jne 1f
    cmp ebx, BUILTIN_FS_WRITE; je .Lsbf_stream_bounds
    jmp .Lsbn_tyerr
1:  cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  cmp ebx, BUILTIN_FS_WRITE; je .Lsbf_stream_bounds
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz .Lsbf_stream_bounds
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
.Lsbf_stream_bounds:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# fs.readBytes(path: str, buf: u8[]): i64
.Lsbf_read_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
.Lsbf_mut_bytes:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    push rdi
    call sema_expr
    pop rdi
    movzx ecx, al
    # Both backends load the buffer from its variable slot.
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbf_rb_ok
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbf_rb_chk_mut
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
.Lsbf_rb_chk_mut:
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz .Lsbf_rb_ok
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
.Lsbf_rb_ok:
    mov eax, TY_I64
    jmp .Lse_ret

# fs.writeBytes(path: str, buf: readonly u8[], len: i64): i64
# fs.writeExec(path: str, buf: readonly u8[], len: i64): i64
.Lsbf_write_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# Vec<T>.new() / Vec.new()
.Lse_bi_vec_new:
    call .Lsbf_check_alloc
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    cmp r15d, TY_UNKNOWN
    je 1f
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
1:  mov eax, r15d
    jmp .Lse_ret

# StringBuilder.new()
.Lse_bi_sb_new:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_SB
    mov edi, TY_SB; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, TY_SB
    jmp .Lse_ret

# Helper: verify receiver expression of NODE_METHOD (r12) is a mutable variable (let / mut param)
.Lse_m_req_mut:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 2f
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je 2f
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz 1f
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    jmp 3f
2:  xor r9d, r9d
3:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# str.split(delim: str): Vec<str>
.Lse_m_str_split:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SPLIT
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# str.trim(): str, str.toUpper(): str, str.toLower(): str, str.replace(from, to): str
.Lse_m_str_trim:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_upper:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_UPPER
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_lower:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LOWER
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_replace:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_REPLACE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
2:  mov eax, TY_STR; jmp .Lse_ret

.Lse_m_str_trim_start:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM_START
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_trim_end:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM_END
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_repeat:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_REPEAT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_pad_start:
    mov eax, BUILTIN_STR_PAD_START; jmp .Lse_m_str_pad
.Lse_m_str_pad_end:
    mov eax, BUILTIN_STR_PAD_END
.Lse_m_str_pad:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_last_indexof:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LAST_INDEX_OF
    mov r15d, TY_OPT_BASE + TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r15d; jmp .Lse_ret
.Lse_m_str_char_at:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_CHAR_AT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_char_code_at:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_CHAR_CODE_AT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64

# Map<K, V> methods (r13d = TY_MAP | (K << 16) | (V << 24))
.Lse_m_map:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_set]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_set
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_get]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_get
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_has]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_has
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_remove]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_remove
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_clear
    jmp .Lse_m_unknown

# Set<T> methods (r13d = TY_SET | (T << 16))
.Lse_m_set:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_add]
    call slice_eq_cstr; test eax, eax; jnz .Lse_ms_add
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_has]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_has
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_remove]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_remove
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_clear
    jmp .Lse_m_unknown

.Lse_mm_set:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_SET
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; mov esi, r14d; call sema_coerce
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, r15d; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_mm_get:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_GET
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    add r15d, TY_OPT_BASE                               # V?
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

.Lse_mm_has:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_HAS
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_mm_remove:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_REMOVE
    mov r14d, r13d; shr r14d, 16; and r14d, 255
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_ms_add:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SET_ADD
    mov r14d, r13d; shr r14d, 16; and r14d, 255
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_mm_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

# Vec<T> methods (r13d = TY_VEC_BASE + elem_ty)
.Lse_m_vec:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_push]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_push
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pop]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_pop
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_cap]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_cap
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_clear
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_sort]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_sort
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_reverse]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_reverse
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_fill]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_fill
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_sum]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_sum
    jmp .Lse_m_unknown

.Lse_mv_push:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_PUSH
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d
    call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_mv_pop:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_POP
    mov edi, r13d
    call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov edi, r13d
    call ty_make_opt
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

.Lse_mv_len:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_LEN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_i64

.Lse_mv_cap:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_CAP
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_i64

.Lse_mv_isempty:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_IS_EMPTY
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_mv_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

.Lse_mv_sort:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SORT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    cmp eax, TY_I64; je .Lse_ret_void
    cmp eax, TY_U64; je .Lse_ret_void
    cmp eax, TY_F64; je .Lse_ret_void
    jmp .Lsbn_tyerr

.Lse_mv_reverse:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_REVERSE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

.Lse_mv_fill:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_FILL
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_ret_void

.Lse_mv_sum:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov edi, r13d; call ty_vec_elem
    mov r14d, eax
    cmp r14d, TY_I64; je 1f
    cmp r14d, TY_U64; jne .Lse_mv_sum_fb
1:  mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_MACOS_ARM64; je 2f
    cmp rax, TARGET_LINUX_ARM64; je 2f
    cmp rax, TARGET_WINDOWS_ARM64; je 2f
    cmp rax, TARGET_MACOS_X64; je 2f
    cmp rax, TARGET_X86_64; je 2f
    cmp rax, TARGET_WINDOWS_X64; je 2f
    jmp .Lse_mv_sum_fb
2:  mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SUM
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov dword ptr [r12 + NODE_OFF_AUX], r14d
    mov eax, r14d
    jmp .Lse_ret
.Lse_mv_sum_fb:
    mov ebx, 18
    jmp .Lse_m_comb_go

# StringBuilder methods (TY_SB)
.Lse_m_sb:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_append]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_append
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_app_byte]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_app_byte
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_app_int]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_app_int
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_clear
    jmp .Lse_m_unknown

.Lse_msb_append:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_app_byte:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_BYTE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_U8; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_app_int:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_INT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void
.Lsbo_argc:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 2
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.arg(index: i64): str?
.Lsbo_arg:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 2
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.argStr(index: i64): str
.Lsbo_arg_str:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 2
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# os.env(name: str): str?
.Lsbo_env:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 1
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.fork(): i64
.Lsbo_fork:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64;      je .Lsbn_i64_0
    cmp rax, TARGET_OBJ;         je .Lsbn_i64_0
    cmp rax, TARGET_LINUX_ARM64; je .Lsbn_i64_0
    cmp rax, TARGET_MACOS_X64;   je .Lsbn_i64_0
    cmp rax, TARGET_MACOS_ARM64; je .Lsbn_i64_0
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_fork_title]
    lea rcx, [rip + .Le_fork_cause]
    lea r8, [rip + .Le_fork_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lsbn_i64_0

# os.nowMs(): i64
.Lsbo_now_ms:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.exit(code: i64): void / os.sleepMs(ms: i64): void
.Lsbo_exit:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# os.cwd(): str
.Lsbo_cwd:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR
    jmp .Lse_ret

# os.exec(cmd: str): i64
.Lsbo_exec:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# os.execOutput(cmd: str): Result<str, i64>
.Lsbo_exec_out:
    or qword ptr [rip + g_os_used], 1
    jmp .Lsbf_read_file

# --- Built-in "uefi" module type checking ---
.Lsbu_check_uefi:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_UEFI;       je 1f
    cmp rax, TARGET_UEFI_ARM64; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_uefi_title]
    lea rcx, [rip + .Le_uefi_cause]
    lea r8, [rip + .Le_uefi_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# uefi.arch() / uefi.vendor(): str
.Lsbu_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR
    jmp .Lse_ret

# uefi.specMajor() / specMinor() / firmwareRev() / memoryBytes(): i64
.Lsbu_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# unsafe { uefi.systemTable() / uefi.imageHandle() }: i64
.Lsbu_unsafe_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.clear() / reboot() / shutdown(): void
.Lsbu_void_0:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.sleepMs(ms: i64): void
.Lsbu_void_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.enableCursor(visible: bool): void
.Lsbu_void_bool:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_BOOL; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.setColor(fg: i64, bg: i64) / setCursor(col: i64, row: i64): void
.Lsbu_void_2i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.fileExists(path: str): bool
.Lsbu_bool_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# uefi.fileSize(path: str): i64
.Lsbu_i64_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.readFile(path: str): str?
.Lsbu_optstr_str:
    call .Lsbu_check_uefi
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# uefi.bootImage(path: str, cmdline: str): i64
.Lsbu_i64_2str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# Helper: require unsafe { ... } for low-level UEFI operations
.Lsbu_req_unsafe:
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# uefi.gopFillRect(x, y, w, h, rgb): void
.Lsbu_void_5i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 5; jne .Lse_arity_err_bi
    mov rbx, r14
    mov r15d, 5
1:  mov rdi, rbx; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    dec r15d; jz 2f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov eax, TY_VOID
    jmp .Lse_ret

# unsafe { uefi.allocatePages(pages: i64): i64 }
.Lsbu_unsafe_i64_1i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# unsafe { uefi.freePages(addr: i64, pages: i64): void }
.Lsbu_unsafe_void_2i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# unsafe { uefi.locateProtocol(guidLo: i64, guidHi: i64): i64 }
.Lsbu_unsafe_i64_2i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbf_tyerr_r15:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, r15d
    jmp .Lse_ret

.Lsbn_tyerr_str:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_STR
    jmp .Lse_ret
.Lsbn_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_mem_read:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MEM_READ
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_bmr_arity
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bmr_arity:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    je .Lse_i64
    jmp .Lse_arity_err_bi

# addrOf(lvalue): ptr (UNSAFE — returns raw memory address of a local/param/field/element)
.Lse_bi_addr_of:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lse_ao_ok
    cmp ecx, NODE_FIELD; je .Lse_ao_ok
    cmp ecx, NODE_INDEX; je .Lse_ao_ok
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ao_lval_title]
    lea rcx, [rip + .Le_ao_lval_cause]
    lea r8, [rip + .Le_ao_lval_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_ao_ok:
    mov eax, TY_I64
    jmp .Lse_ret

# fnPtr(funcName): ptr (UNSAFE — returns raw code address of a defined Luma function)
.Lse_bi_fn_ptr:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FN_PTR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_fp_bad
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    push rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    pop rcx
    test rax, rax
    js .Lse_fp_undef
    cmp rax, 0x10000
    jae .Lse_fp_undef
    mov rdx, rax; shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lse_fp_bad
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov qword ptr [r12 + NODE_OFF_A], -1
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_fp_undef:
    mov edi, ecx
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_undef_fn_title]
    lea rcx, [rip + .Le_undef_fn_cause]
    lea r8, [rip + .Le_undef_fn_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_fp_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_fp_bad_title]
    lea rcx, [rip + .Le_fp_bad_cause]
    lea r8, [rip + .Le_fp_bad_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_mem_write:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MEM_WRITE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_bmw_arity
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bmw_arity:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    je .Lse_ret_void
    jmp .Lse_arity_err_bi

.Lse_bi_unsafe_hit:
    # rbx -> { name_cstr(8), id(4), arity(4), ret_type(4), pad(4) }
    mov eax, dword ptr [rbx + 8]
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, dword ptr [rbx + 16]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_buh_arity
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_buh_arity:
    mov eax, dword ptr [rbx + 12]
    cmp dword ptr [r12 + NODE_OFF_EXTRA], eax
    jne .Lse_arity_err_bi
    mov eax, dword ptr [rbx + 16]
    jmp .Lse_ret

.Lse_arity_err_bi:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_ret_void:
    mov eax, TY_VOID
    jmp .Lse_ret

# --- Generic Function Monomorphization (compile-time specialization) ---
# sema_find_gfn(rdi=ptr, rsi=len) -> rax (gfn_idx 0..31 or -1)
sema_find_gfn:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13d, esi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + s_gfn_count]
    jae 2f
    mov rax, rbx
    shl rax, 5
    lea r8, [rip + s_gfns]
    add r8, rax
    mov rdi, qword ptr [r8 + 8]
    mov esi, dword ptr [r8 + 16]
    mov rdx, r12
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
    inc rbx
    jmp 1b
2:  mov rax, -1
    jmp 4f
3:  mov rax, rbx
4:  pop r13
    pop r12
    pop rbx
    ret

# sema_clone_list(rdi=head_node_idx, rsi=targs_ptr) -> rax (new_head_idx or -1)
sema_clone_list:
    cmp rdi, -1
    jne 1f
    mov rax, -1
    ret
1:  push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                            # cur orig idx
    mov r12, rsi                            # targs_ptr
    mov r13, -1                             # new head
    mov r14, -1                             # new tail
.Lscl_loop:
    cmp rbx, -1
    je .Lscl_done
    mov rdi, rbx
    mov rsi, r12
    call sema_clone_ast
    mov r15, rax                            # new node idx
    cmp r13, -1
    jne 2f
    mov r13, r15
    mov r14, r15
    jmp 3f
2:  mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov r14, r15
3:  mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lscl_loop
.Lscl_done:
    mov rax, r13
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_clone_ast(rdi=orig_node_idx, rsi=targs_ptr) -> rax (new_node_idx or -1)
sema_clone_ast:
    cmp rdi, -1
    jne 1f
    mov rax, -1
    ret
1:  push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                            # orig idx
    mov r13, rsi                            # targs_ptr
    # Allocate fresh 64B node and memcpy raw fields from orig
    mov rax, r12
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_KIND]
    mov esi, dword ptr [rax + NODE_OFF_TOK]
    call node_alloc
    mov r14, rax                            # new idx
    mov r15, rdx                            # new ptr
    mov rbx, r12
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]      # orig ptr
    # Copy 8 qwords (64 bytes)
    mov rcx, 8
    mov rdi, r15
    mov rsi, rbx
    rep movsq
    mov dword ptr [r15 + NODE_OFF_NEXT], -1
    # Substitute NODE_OFF_TYPE
    mov edi, dword ptr [r15 + NODE_OFF_TYPE]
    mov rsi, r13
    call ty_subst_raw
    mov dword ptr [r15 + NODE_OFF_TYPE], eax

    mov eax, dword ptr [r15 + NODE_OFF_KIND]
    cmp eax, NODE_FN;           je .Lsca_fn
    cmp eax, NODE_CAST;         je .Lsca_cast
    cmp eax, NODE_CALL;         je .Lsca_call
    cmp eax, NODE_METHOD;       je .Lsca_meth
    cmp eax, NODE_CALL_IND;     je .Lsca_meth
    cmp eax, NODE_CLOSURE;      je .Lsca_closure
    cmp eax, NODE_BLOCK;        je .Lsca_list_a
    cmp eax, NODE_ARRAY_LIT;    je .Lsca_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Lsca_list_a
    cmp eax, NODE_ENUM_VAL;     je .Lsca_list_a
    cmp eax, NODE_SWITCH;       je .Lsca_sw
    cmp eax, NODE_CASE;         je .Lsca_case
    cmp eax, NODE_IF;           je .Lsca_abc
    cmp eax, NODE_FOR_RANGE;    je .Lsca_abc
    cmp eax, NODE_FOR;          je .Lsca_abcd
    cmp eax, NODE_FOR_EACH;     je .Lsca_ac
    cmp eax, NODE_WHILE;        je .Lsca_ab
    cmp eax, NODE_TRY;          je .Lsca_ab
    cmp eax, NODE_BINARY;       je .Lsca_ab
    cmp eax, NODE_COALESCE;     je .Lsca_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Lsca_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lsca_ab
    cmp eax, NODE_LET;          je .Lsca_a
    cmp eax, NODE_ASSIGN;       je .Lsca_a
    cmp eax, NODE_RETURN;       je .Lsca_a
    cmp eax, NODE_EXPR_STMT;    je .Lsca_a
    cmp eax, NODE_UNARY;        je .Lsca_a
    cmp eax, NODE_INDEX;        je .Lsca_a
    cmp eax, NODE_FIELD;        je .Lsca_a
    cmp eax, NODE_FIELD_INIT;   je .Lsca_a
    cmp eax, NODE_OPT_WRAP;     je .Lsca_a
    cmp eax, NODE_RES_OK;       je .Lsca_a
    cmp eax, NODE_RES_ERR;      je .Lsca_a
    cmp eax, NODE_TRY_OP;       je .Lsca_a
    jmp .Lsca_done

.Lsca_fn:
    and dword ptr [r15 + NODE_OFF_FLAGS], ~FLAG_GENERIC
    mov edi, dword ptr [r15 + NODE_OFF_C]
    mov rsi, r13
    call ty_subst_raw
    mov qword ptr [r15 + NODE_OFF_C], rax
    mov qword ptr [r15 + NODE_OFF_D], 0
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_done
.Lsca_closure:
    mov edi, dword ptr [r15 + NODE_OFF_C]
    mov rsi, r13
    call ty_subst_raw
    mov qword ptr [r15 + NODE_OFF_C], rax
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_done
.Lsca_cast:
    mov edi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov rsi, r13
    call ty_subst_raw
    mov dword ptr [r15 + NODE_OFF_EXTRA], eax
    jmp .Lsca_a
.Lsca_call:
    # Substitute Vec<T>.new() element type stored in NODE_OFF_AUX
    cmp dword ptr [r15 + NODE_OFF_SYM], BUILTIN_VEC_NEW
    jne 10f
    mov edi, dword ptr [r15 + NODE_OFF_AUX]
    mov rsi, r13
    call ty_subst_raw
    mov dword ptr [r15 + NODE_OFF_AUX], eax
10: # Substitute explicit nested generic call type args if NODE_OFF_C != 0
    mov rcx, qword ptr [r15 + NODE_OFF_C]
    test rcx, rcx
    jz .Lsca_list_a
    dec rcx
    mov rax, qword ptr [rip + g_call_targ_cnt]
    cmp rax, 256; jae .Lsca_list_a
    inc qword ptr [rip + g_call_targ_cnt]
    lea rdx, [rax + 1]
    mov qword ptr [r15 + NODE_OFF_C], rdx
    imul r8, rcx, 24
    imul r9, rax, 24
    lea r10, [rip + g_call_targs]
    add r8, r10
    add r9, r10
    mov edx, dword ptr [r8 + 0]
    mov dword ptr [r9 + 0], edx
    xor ecx, ecx
.Lsca_ct_loop:
    cmp ecx, edx; jae .Lsca_list_a
    push rcx; push rdx; push r8; push r9
    mov edi, dword ptr [r8 + 4 + rcx * 4]
    mov rsi, r13
    call ty_subst_raw
    pop r9; pop r8; pop rdx; pop rcx
    mov dword ptr [r9 + 4 + rcx * 4], eax
    inc ecx
    jmp .Lsca_ct_loop
.Lsca_meth:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_done
.Lsca_sw:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_B], rax
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
    jmp .Lsca_done
.Lsca_case:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_B], rax
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
    jmp .Lsca_done
.Lsca_list_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_A], rax
    jmp .Lsca_done
.Lsca_abcd:
    mov rdi, qword ptr [rbx + NODE_OFF_D]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_D], rax
.Lsca_abc:
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
.Lsca_ab:
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_B], rax
.Lsca_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    jmp .Lsca_done
.Lsca_ac:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
.Lsca_done:
    mov rax, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_call_gfn(edi=gfn_idx, rsi=call_node_ptr) -> rax (concrete fn_idx or -1)
sema_call_gfn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                             # [rsp+0..15]=targs[4], [rsp+16]=gfn_idx, [rsp+24]=gfn_ptr
    mov eax, edi
    mov qword ptr [rsp + 16], rax
    shl rax, 5
    lea rcx, [rip + s_gfns]
    add rax, rcx
    mov qword ptr [rsp + 24], rax
    mov r12, rax                            # gfn_ptr
    mov r13, rsi                            # call_node_ptr
    mov r14d, dword ptr [r12 + 4]           # ntparams
    mov dword ptr [rsp + 0], -1
    mov dword ptr [rsp + 4], -1
    mov dword ptr [rsp + 8], -1
    mov dword ptr [rsp + 12], -1

    # 1. Explicit type args (`NODE_OFF_C != 0`) or automatic inference from evaluated arg types
    mov rcx, qword ptr [r13 + NODE_OFF_C]
    test rcx, rcx
    jz .Lscg_infer
    dec rcx
    imul rcx, rcx, 24
    lea rax, [rip + g_call_targs]
    add rax, rcx
    cmp dword ptr [rax + 0], r14d
    jne .Lscg_err
    xor ecx, ecx
1:  cmp ecx, r14d; jae .Lscg_have_targs
    mov edx, dword ptr [rax + 4 + rcx * 4]
    mov dword ptr [rsp + rcx * 4], edx
    inc ecx
    jmp 1b

.Lscg_infer:
    # Walk template NODE_PARAM list alongside call argument list
    mov eax, dword ptr [r12 + 0]            # template NODE_FN idx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rax + NODE_OFF_A]    # cur param idx
    mov r9, qword ptr [r13 + NODE_OFF_A]    # cur arg idx
.Lscg_inf_loop:
    cmp r8, -1; je .Lscg_inf_chk
    cmp r9, -1; je .Lscg_inf_chk
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdx, r9; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE] # param type
    mov esi, dword ptr [rdx + NODE_OFF_TYPE] # concrete arg type
    movsxd r8, dword ptr [rax + NODE_OFF_NEXT]
    movsxd r9, dword ptr [rdx + NODE_OFF_NEXT]
    push r8; push r9
    lea rdx, [rsp + 16]                     # targs_ptr
    call sema_infer_match
    pop r9; pop r8
    jmp .Lscg_inf_loop

.Lscg_inf_chk:
    xor ecx, ecx
6:  cmp ecx, r14d; jae .Lscg_have_targs
    cmp dword ptr [rsp + rcx * 4], -1
    je .Lscg_err
    inc ecx
    jmp 6b

.Lscg_have_targs:
    # 2. Check monomorphization cache s_gfn_insts
    mov r15d, dword ptr [rsp + 16]          # gfn_idx
    xor ebx, ebx
.Lscg_cache:
    cmp rbx, qword ptr [rip + s_gfn_inst_cnt]
    jae .Lscg_mono
    imul rcx, rbx, 24
    lea r8, [rip + s_gfn_insts]
    add r8, rcx
    cmp dword ptr [r8 + 0], r15d
    jne .Lscg_cnext
    xor ecx, ecx
.Lscg_ccmp:
    cmp ecx, r14d; jae .Lscg_chit
    mov edx, dword ptr [r8 + 4 + rcx * 4]
    cmp edx, dword ptr [rsp + rcx * 4]
    jne .Lscg_cnext
    inc ecx
    jmp .Lscg_ccmp
.Lscg_chit:
    mov eax, dword ptr [r8 + 20]            # cached concrete fn_idx
    jmp .Lscg_ret
.Lscg_cnext:
    inc rbx
    jmp .Lscg_cache

.Lscg_mono:
    # 3. Clone template AST with concrete type substitutions
    mov edi, dword ptr [r12 + 0]            # template NODE_FN idx
    mov rsi, rsp                            # targs_ptr
    call sema_clone_ast
    mov r13, rax                            # cloned NODE_FN idx
    # Register cloned NODE_FN into g_fns[g_fn_count++] (Pass 2 loop checks it automatically!)
    mov rbx, qword ptr [rip + g_fn_count]
    inc qword ptr [rip + g_fn_count]
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_SYM], ebx
    # Build mangled concrete fn name "origName$<fn_idx>" in str_pool
    push rax                                # save cloned node ptr
    mov ecx, dword ptr [r12 + 16]           # orig name_len
    lea edi, [ecx + 10]
    call str_pool_alloc
    mov r8, rax
    mov rdi, r8
    mov rsi, qword ptr [r12 + 8]
    mov ecx, dword ptr [r12 + 16]
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    mov eax, ebx
    mov ecx, 100
    xor edx, edx
    div ecx
    add al, '0'; mov byte ptr [rdi], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [rdi + 1], al
    add dl, '0'; mov byte ptr [rdi + 2], dl
    mov r9d, dword ptr [r12 + 16]
    add r9d, 4
    pop r10                                 # cloned NODE_FN ptr
    # Fill FnSym entry in g_fns[rbx]
    mov r15, rbx
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]
    mov qword ptr [r15 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r15 + FN_OFF_NAME_LEN], r9d
    mov eax, dword ptr [r12 + 20]
    mov dword ptr [r15 + FN_OFF_DEF_TOK], eax
    mov dword ptr [r15 + FN_OFF_NODE], r13d
    mov eax, dword ptr [r10 + NODE_OFF_C]
    mov dword ptr [r15 + FN_OFF_RET_TYPE], eax
    mov eax, dword ptr [r10 + NODE_OFF_EXTRA]
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov eax, dword ptr [r10 + NODE_OFF_FLAGS]
    mov dword ptr [r15 + FN_OFF_FLAGS], eax
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov dword ptr [r15 + FN_OFF_VMETA], 0
    mov dword ptr [r15 + FN_OFF_CALLED], 0
    mov eax, dword ptr [r12 + 24]
    mov byte ptr [r15 + FN_OFF_MOD], al
    # Set FLAG_FN_SRET if aggregate return
    mov edi, dword ptr [r15 + FN_OFF_RET_TYPE]
    call ty_agg_size
    test eax, eax
    jz 7f
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
7:  # Populate FN_OFF_PTYPES & FLAG_FN_SLICE_PARAMS from cloned NODE_PARAM list
    mov rcx, qword ptr [r10 + NODE_OFF_A]
    xor edx, edx
8:  cmp rcx, -1; je 9f
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r8d, dword ptr [rax + NODE_OFF_TYPE]
    movzx r9d, r8b
    cmp r9d, TY_SLICE_BASE; jb 81f
    cmp r9d, TY_ARRAY_BASE; jae 81f
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
81: cmp edx, 8; jae 82f
    mov byte ptr [r15 + FN_OFF_PTYPES + rdx], r8b
    inc edx
82: movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 8b
9:  # Record cache entry in s_gfn_insts
    mov rcx, qword ptr [rip + s_gfn_inst_cnt]
    cmp rcx, 128; jae 91f
    inc qword ptr [rip + s_gfn_inst_cnt]
    imul rcx, rcx, 24
    lea r8, [rip + s_gfn_insts]
    add r8, rcx
    mov eax, dword ptr [rsp + 16]
    mov dword ptr [r8 + 0], eax
    mov eax, dword ptr [rsp + 0];  mov dword ptr [r8 + 4], eax
    mov eax, dword ptr [rsp + 4];  mov dword ptr [r8 + 8], eax
    mov eax, dword ptr [rsp + 8];  mov dword ptr [r8 + 12], eax
    mov eax, dword ptr [rsp + 12]; mov dword ptr [r8 + 16], eax
    mov dword ptr [r8 + 20], ebx
91: mov rax, rbx
    jmp .Lscg_ret
.Lscg_err:
    mov rax, -1
.Lscg_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_find_struct_method(edi=sid, rsi=mname_ptr, edx=mname_len) -> rax (fn_idx or -1)
sema_find_struct_method:
    push rbp
    mov rbp, rsp
    sub rsp, 272
    push rbx
    push r12
    push r13
    push r14
    mov eax, edi
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    add rcx, rax
    mov r12, qword ptr [rcx + STRUCT_OFF_NAME_PTR]
    mov r13d, dword ptr [rcx + STRUCT_OFF_NAME_LEN]
    mov ebx, dword ptr [rcx + STRUCT_OFF_FLAGS]
    shr ebx, 16
    and ebx, 0xFF                           # struct's defining module id
    lea eax, [r13d + edx + 1]
    cmp eax, 256
    jae .Lsfsm_none
    mov r14d, eax                           # total mangled len
    lea rdi, [rbp - 264]
    push rsi
    push rdx
    mov rsi, r12
    mov ecx, r13d
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    pop rcx
    pop rsi
    rep movsb
    push qword ptr [rip + g_cur_mod]
    mov qword ptr [rip + g_cur_mod], rbx
    lea rdi, [rbp - 264]
    mov esi, r14d
    call sema_find_fn
    pop qword ptr [rip + g_cur_mod]
    cmp rax, 0x10000
    jae .Lsfsm_none
    jmp .Lsfsm_ret
.Lsfsm_none:
    mov rax, -1
.Lsfsm_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lse_c_user:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rbx, rax
    shl rbx, FN_SHIFT
    add rbx, qword ptr [rip + g_fns]
    inc dword ptr [rbx + FN_OFF_CALLED]

    # Safety check: calling `unsafe fn` outside `unsafe { ... }`
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_UNSAFE
    jz .Lse_cu_arity
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_cu_arity
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_fn_title]
    lea rcx, [rip + .Le_unsafe_fn_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lse_cu_arity:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, dword ptr [rbx + FN_OFF_NPARAMS]
    je .Lse_cu_ptypes
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_cu_ret

.Lse_cu_ptypes:
    # Verify argument types match parameter types (walk NODE_PARAM list to support >8 extern params)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov eax, dword ptr [rbx + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # current NODE_PARAM idx
.Lse_pt_loop:
    cmp r13, -1
    je .Lse_check_borrows
    cmp r15, -1
    je .Lse_cu_ret
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    mov r14d, dword ptr [rax + NODE_OFF_FLAGS]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    movzx ecx, sil
    cmp ecx, TY_SLICE_BASE
    jb .Lse_pt_scalar
    cmp ecx, TY_ARRAY_BASE
    jae .Lse_pt_scalar
    mov rdi, r13
    call sema_slice_arg
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    jmp .Lse_pt_next
.Lse_pt_scalar:
    mov rdi, r13
    call sema_coerce
    mov rcx, rax
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp ecx, -1
    je .Lse_pt_tyerr
    # If parameter is `mut p: Struct`, verify caller passed a mutable variable (or field of one)
    test r14d, FLAG_MUT
    jz .Lse_pt_next
    mov rdx, rax
.Lse_pt_mut_walk:
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_FIELD
    jne 1f
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    jmp .Lse_pt_mut_walk
1:  cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_pt_mut_err
    push rax
    mov eax, dword ptr [rdx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lse_pt_mut_err_pop
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jz .Lse_pt_mut_err_pop
    movzx ecx, byte ptr [rax + VAR_OFF_TYPE]
    cmp ecx, TY_VEC_BASE; jbe 2f
    cmp ecx, TY_MAP; jae 2f
    inc dword ptr [rax + VAR_OFF_VEC_BORROWS]
2:  pop rax
    jmp .Lse_pt_next
.Lse_pt_mut_err_pop:
    pop rax
.Lse_pt_mut_err:
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_mut_arg_title]
    lea rcx, [rip + .Le_mut_arg_cause]
    lea r8, [rip + .Le_mut_arg_help]
    push rax
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
    jmp .Lse_pt_next
.Lse_pt_tyerr:
    # Type mismatch in arg -> E0401
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    push rax
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
.Lse_pt_next:
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_pt_loop

.Lse_check_borrows:
    # A slice captures the data pointer and length. A mut Vec argument in
    # this call or a later argument expression could invalidate that pair.
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
    jz .Lse_cu_ret
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r15d, dword ptr [rbx + FN_OFF_NODE]
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov r15, qword ptr [r15 + NODE_OFF_A]
.Lse_borrow_pair:
    cmp r13, -1; je .Lse_cu_ret
    cmp r15, -1; je .Lse_cu_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [r15 + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb .Lse_borrow_next
    cmp ecx, TY_ARRAY_BASE; jae .Lse_borrow_next
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IDENT; jne .Lse_borrow_next
    movzx ecx, byte ptr [r13 + NODE_OFF_TYPE]
    cmp ecx, TY_VEC_BASE; jbe .Lse_borrow_next
    cmp ecx, TY_MAP; jae .Lse_borrow_next
    mov rdi, r13
    call sema_var_ref
    test rax, rax; jz .Lse_borrow_next
    mov ecx, dword ptr [rax + VAR_OFF_VEC_BORROWS]
    cmp ecx, dword ptr [r13 + NODE_OFF_D]; je .Lse_borrow_next
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r13 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_borrow_code]
    lea rdx, [rip + .Le_borrow_title]
    lea rcx, [rip + .Le_borrow_cause]
    lea r8, [rip + .Le_borrow_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_borrow_next:
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lse_borrow_pair

.Lse_cu_ret:
    mov eax, dword ptr [rbx + FN_OFF_RET_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lse_ret
    push rax
    mov edi, eax
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    pop rax
    jmp .Lse_ret

.Lse_enum_val:
    # Type-check all payload argument expressions
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lse_ev_args:
    cmp r13, -1
    je .Lse_ev_arity
    mov rdi, r13
    call sema_expr
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_ev_args
.Lse_ev_arity:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    shl rax, EVAR_SHIFT
    lea rbx, [rip + g_evars]
    add rbx, rax                            # rbx = EVAR ptr
    mov eax, dword ptr [rbx + EVAR_OFF_NFIELDS]
    cmp rax, qword ptr [r12 + NODE_OFF_D]
    je .Lse_ev_types
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_ev_arity_title]
    lea rcx, [rip + .Le_ev_arity_cause]
    lea r8, [rip + .Le_ev_arity_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_ev_slot
.Lse_ev_types:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lse_ev_tloop:
    cmp r13, -1
    je .Lse_ev_slot
    movzx esi, byte ptr [rbx + EVAR_OFF_FTYPES + r14]
    mov rdi, r13
    call sema_coerce
    cmp eax, -1
    jne .Lse_ev_tnext
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_ev_tnext:
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r14d
    jmp .Lse_ev_tloop
.Lse_ev_slot:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz .Lse_ev_done
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
.Lse_ev_done:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

.Lse_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_TYPE]   # TY_STRUCT_BASE + sid
    mov eax, r13d
    sub eax, TY_STRUCT_BASE
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov ebx, dword ptr [rcx + rax + STRUCT_OFF_FSTART]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_FCOUNT]
    push rdx                                    # [rsp+8] = fcount
    push rbx                                    # [rsp+0] = fstart
    xor r14d, r14d                              # seen_mask
    mov r15, qword ptr [r12 + NODE_OFF_A]       # NODE_FIELD_INIT cursor
.Lse_sl_loop:
    cmp r15, -1
    je .Lse_sl_done
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]          # rbx = NODE_FIELD_INIT ptr
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    push rax                                    # save sf_idx
    call sema_hint_push
    cmp eax, -1
    je 10f
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    mov edi, dword ptr [rcx + rax + SFIELD_OFF_TYPE]
    call sema_hint_try_type
10: mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    pop rax                                     # sf_idx
    cmp eax, -1
    jne .Lse_sl_found
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_sl_next
.Lse_sl_found:
    mov ecx, eax
    sub ecx, dword ptr [rsp + 0]                # fidx = sf_idx - fstart
    bt r14, rcx
    jnc 1f
    push rax
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_sf_dup_title]
    lea rcx, [rip + .Le_sf_dup_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
1:  bts r14, rcx
    shl rax, SFIELD_SHIFT
    lea rdx, [rip + g_sfields]
    add rax, rdx
    mov ecx, dword ptr [rax + SFIELD_OFF_OFFSET]
    mov dword ptr [rbx + NODE_OFF_EXTRA], ecx
    mov esi, dword ptr [rax + SFIELD_OFF_TYPE]
    mov dword ptr [rbx + NODE_OFF_TYPE], esi
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_coerce
    cmp eax, -1
    jne .Lse_sl_next
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_ty_title]
    lea rcx, [rip + .Le_sf_ty_cause]
    lea r8, [rip + .Le_ty_let_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_sl_next:
    movsxd r15, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lse_sl_loop
.Lse_sl_done:
    pop rbx                                     # drop fstart
    pop rcx                                     # fcount
    mov rax, -1
    cmp ecx, 64
    jae 2f
    mov rax, 1
    shl rax, cl
    dec rax
2:  mov rdx, r14
    and rdx, rax
    cmp rdx, rax
    je .Lse_sl_alloc
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_miss_title]
    lea rcx, [rip + .Le_sf_miss_cause]
    lea r8, [rip + .Le_sf_miss_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_sl_alloc:
    mov edi, r13d
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, r13d
    jmp .Lse_ret

.Lse_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_f_nostruct
    cmp r13d, TY_ENUM_BASE
    jae .Lse_f_nostruct
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    cmp eax, -1
    je .Lse_f_unk
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    add rax, rcx
    mov edx, dword ptr [rax + SFIELD_OFF_OFFSET]
    mov dword ptr [r12 + NODE_OFF_EXTRA], edx
    mov eax, dword ptr [rax + SFIELD_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lse_f_nostruct:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_struct_title]
    lea rcx, [rip + .Le_not_struct_cause]
    lea r8, [rip + .Le_not_struct_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64
.Lse_f_unk:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    mov edi, r13d
    call ty_opt_inner
    test eax, eax
    jz .Lse_qq_badlhs
    mov r15d, eax                           # inner T (scalar or aggregate)
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    # Chaining: `opt1 ?? opt2` (or `opt1 ?? null`) produces T?; `opt ?? fallback` produces T
    cmp r14d, r13d
    je .Lse_qq_chain
    cmp r14d, TY_NULL
    je .Lse_qq_chain
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    jne .Lse_qq_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_qq_rhs_title]
    lea rcx, [rip + .Le_qq_rhs_cause]
    lea r8, [rip + .Le_qq_rhs_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_qq_ok
.Lse_qq_chain:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call sema_coerce
    mov r15d, r13d
.Lse_qq_ok:
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret
.Lse_qq_badlhs:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_qq_lhs_title]
    lea rcx, [rip + .Le_qq_lhs_cause]
    lea r8, [rip + .Le_qq_lhs_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    cmp r13d, TY_RES_BASE
    jb .Lse_q_notres
    cmp r13d, TY_STRUCT_BASE
    jae .Lse_q_notres
    mov eax, r13d
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    mov r14d, dword ptr [rcx + rax + RES_OFF_OK_TY]
    mov r15d, dword ptr [rcx + rax + RES_OFF_ERR_TY]
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov dword ptr [r12 + NODE_OFF_AUX], r15d
    mov dword ptr [r12 + NODE_OFF_EXTRA], r13d
    cmp qword ptr [rip + s_try_depth], 0
    jne .Lse_q_in_try
    # Propagate via enclosing function return (must return Result<_, err_ty>)
    mov dword ptr [r12 + NODE_OFF_SYM], 0
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_RES_BASE
    jb .Lse_q_badfn
    cmp eax, TY_STRUCT_BASE
    jae .Lse_q_badfn
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    cmp dword ptr [rcx + rax + RES_OFF_ERR_TY], r15d
    je .Lse_q_ok
.Lse_q_badfn:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_q_fn_title]
    lea rcx, [rip + .Le_q_fn_cause]
    lea r8, [rip + .Le_q_fn_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_q_ok
.Lse_q_in_try:
    mov dword ptr [r12 + NODE_OFF_SYM], 1
    mov rax, qword ptr [rip + s_try_err_ty]
    cmp eax, TY_UNKNOWN
    jne 1f
    mov qword ptr [rip + s_try_err_ty], r15
    jmp .Lse_q_ok
1:  cmp eax, r15d
    je .Lse_q_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_try_mix_title]
    lea rcx, [rip + .Le_try_mix_cause]
    lea r8, [rip + .Le_q_fn_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_q_ok:
    mov eax, r14d
    jmp .Lse_ret
.Lse_q_notres:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_q_res_title]
    lea rcx, [rip + .Le_q_res_cause]
    lea r8, [rip + .Le_q_res_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_cap_load:
    mov rax, qword ptr [rip + s_cur_env_vid]
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

# --- Indirect Call (`callee(args...)`, `x |> (v) => ...`, `makeAdder(10)(5)`, `s.cb(42)`) ---
.Lse_call_ind:
    xor r14d, r14d                          # r14d = 0 (args not yet evaluated), 1 (already evaluated)
    # Check if callee A is a NODE_CLOSURE with any TY_UNKNOWN param type (e.g. `5 |> (x) => x * 3`)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lsci_eval_callee
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CLOSURE
    jne .Lsci_eval_callee
    mov rcx, qword ptr [rax + NODE_OFF_A]
1:  cmp rcx, -1
    je .Lsci_eval_callee
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_UNKNOWN
    je .Lsci_iife_hint
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 1b

.Lsci_iife_hint:
    # Evaluate args first to infer closure parameter types from call arguments (full 32-bit types!)
    sub rsp, 16                             # [rsp+0..15] = u32 arg_tys[4]
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    xor ecx, ecx
2:  cmp rbx, -1
    je 3f
    push rcx
    call sema_hint_push
    mov rdi, rbx
    call sema_expr
    call sema_hint_pop
    pop rcx
    cmp ecx, 4
    jae 4f
    mov dword ptr [rsp + rcx * 4], eax
4:  inc ecx
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  call sema_hint_push
    mov qword ptr [rip + s_closure_hint], 1
    mov qword ptr [rip + s_hint_nparams], rcx
    mov qword ptr [rip + s_hint_ret], TY_UNKNOWN
    mov eax, dword ptr [rsp + 0];  mov dword ptr [rip + s_hint_ptypes + 0], eax
    mov eax, dword ptr [rsp + 4];  mov dword ptr [rip + s_hint_ptypes + 4], eax
    mov eax, dword ptr [rsp + 8];  mov dword ptr [rip + s_hint_ptypes + 8], eax
    mov eax, dword ptr [rsp + 12]; mov dword ptr [rip + s_hint_ptypes + 12], eax
    add rsp, 16
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    mov r14d, 1                             # args already evaluated
    jmp .Lsci_check_callee

.Lsci_eval_callee:
    call sema_hint_push
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    jmp .Lsci_check_callee

.Lse_call_ind_have_callee:
    xor r14d, r14d
.Lsci_check_callee:
    mov r13d, eax                           # callee_ty
    cmp r13d, TY_FN_BASE
    jb .Lsci_not_callable
    cmp r13d, TY_NULL
    jae .Lsci_not_callable
    mov eax, r13d
    sub eax, TY_FN_BASE
    shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]
    add rax, rcx
    mov rbx, rax                            # rbx = FnType entry ptr
    mov eax, dword ptr [rbx + FNTYPE_OFF_NPARAMS]
    cmp eax, dword ptr [r12 + NODE_OFF_EXTRA]
    je .Lsci_args_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lsci_finish

.Lsci_args_ok:
    mov r15, qword ptr [r12 + NODE_OFF_B]   # arg cursor
    xor ecx, ecx                            # arg idx k
.Lsci_aloop:
    cmp r15, -1
    je .Lsci_finish
    mov esi, dword ptr [rbx + FNTYPE_OFF_PTYPES + rcx * 4]
    push rcx
    push rsi
    test r14d, r14d
    jnz .Lsci_acoerce
    call sema_hint_push
    cmp esi, TY_FN_BASE
    jb 5f
    cmp esi, TY_NULL
    jae 5f
    mov edi, esi
    call sema_hint_from_fnty
5:  mov rdi, r15
    call sema_expr
    call sema_hint_pop
.Lsci_acoerce:
    mov rdi, r15
    mov esi, dword ptr [rsp]
    call sema_coerce
    pop rsi
    pop rcx
    cmp eax, -1
    jne .Lsci_anext
    push rcx
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rcx
.Lsci_anext:
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    inc ecx
    jmp .Lsci_aloop

.Lsci_finish:
    mov dword ptr [r12 + NODE_OFF_C], r13d  # fn_ty
    mov eax, dword ptr [rbx + FNTYPE_OFF_RET]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov qword ptr [r12 + NODE_OFF_D], 0
    push rax
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 6f
    mov edi, dword ptr [rsp]
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
6:  pop rax
    jmp .Lse_ret

.Lsci_not_callable:
    # Still evaluate args if not evaluated so nested errors are reported
    test r14d, r14d
    jnz 7f
    mov rbx, qword ptr [r12 + NODE_OFF_B]
8:  cmp rbx, -1
    je 7f
    mov rdi, rbx
    call sema_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 8b
7:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_callable_title]
    lea rcx, [rip + .Le_not_callable_cause]
    lea r8, [rip + .Le_not_callable_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

# --- Arrow Lambda / Closure (`(x[: T], ...)[: R] => expr | { ... }`) ---
.Lse_closure:
    # Local stack frame (160 bytes, 16B aligned):
    # [rsp+0]      = hint_active (qword)
    # [rsp+8]      = orig_exp_ret (qword)
    # [rsp+16]     = cur_exp_ret (qword)
    # [rsp+24]     = cap_slot (qword: 0 or cap_idx+1)
    # [rsp+32]     = cap_ptr (qword)
    # [rsp+40]     = lam_fn_idx (qword)
    # [rsp+48]     = lam_fnsym_ptr (qword)
    # [rsp+56]     = saved_vmeta (qword)
    # [rsp+64]     = saved_fn_cnt (qword)
    # [rsp+72]     = saved_cap_cnt (qword)
    # [rsp+80]     = saved_err_cnt (qword)
    # [rsp+88]     = backup_body (qword)
    # [rsp+96]     = cur_body (qword)
    # [rsp+104..119]= u32 user_ptypes[4] (16 bytes)
    # [rsp+120]    = saved hint_nparams (qword)
    # [rsp+128]    = saved hint_ret (qword)
    # [rsp+136..151]= saved u32 hint_ptypes[4] (16 bytes)
    sub rsp, 160
    mov rax, qword ptr [rip + s_closure_hint]; mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rip + s_hint_nparams]; mov qword ptr [rsp + 120], rax
    mov rax, qword ptr [rip + s_hint_ret];     mov qword ptr [rsp + 128], rax
    mov rax, qword ptr [rip + s_hint_ptypes];     mov qword ptr [rsp + 136], rax
    mov rax, qword ptr [rip + s_hint_ptypes + 8]; mov qword ptr [rsp + 144], rax
    mov qword ptr [rip + s_closure_hint], 0
    mov qword ptr [rsp + 104], 0
    mov qword ptr [rsp + 112], 0

    # 1. Resolve parameter types (explicit or from contextual 32-bit hint)
    mov r13, qword ptr [r12 + NODE_OFF_A]   # NODE_PARAM cursor
    xor r14d, r14d                          # param idx k
.Lscl_ploop:
    cmp r13, -1
    je .Lscl_pdone
    mov rbx, r13
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_TYPE]
    cmp eax, TY_UNKNOWN
    jne .Lscl_pchk
    cmp qword ptr [rsp + 0], 0
    je .Lscl_perr
    cmp r14, qword ptr [rsp + 120]
    jae .Lscl_perr
    mov eax, dword ptr [rsp + 136 + r14 * 4]
    cmp eax, TY_UNKNOWN
    je .Lscl_perr
    mov dword ptr [rbx + NODE_OFF_TYPE], eax
    jmp .Lscl_pchk
.Lscl_perr:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_lam_param_title]
    lea rcx, [rip + .Le_lam_param_cause]
    lea r8, [rip + .Le_lam_param_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    mov dword ptr [rbx + NODE_OFF_TYPE], eax
.Lscl_pchk:
    # Disallow slice/fixed-array closure params
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb 1f
    cmp ecx, TY_OPT_BASE
    jae 1f
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_param_title]
    lea rcx, [rip + .Le_arr_param_cause]
    lea r8, [rip + .Le_arr_param_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    mov dword ptr [rbx + NODE_OFF_TYPE], eax
1:  cmp r14d, 4
    jae 2f
    mov dword ptr [rsp + 104 + r14 * 4], eax
2:  inc r14d
    movsxd r13, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lscl_ploop

.Lscl_pdone:
    # 2. Expected return type (explicit annotation or contextual 32-bit hint)
    mov eax, dword ptr [r12 + NODE_OFF_C]
    cmp eax, TY_UNKNOWN
    jne 3f
    cmp qword ptr [rsp + 0], 0
    je 3f
    mov ecx, dword ptr [rsp + 128]
    cmp ecx, TY_UNKNOWN
    je 3f
    mov eax, ecx
3:  mov qword ptr [rsp + 8], rax            # orig_exp_ret
    mov qword ptr [rsp + 16], rax           # cur_exp_ret

    # 3. Free-variable capture analysis against enclosing function's g_vars
    mov rbx, qword ptr [rip + g_capture_count]
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rsp + 32], 0
    cmp rbx, CAP_MAX
    jae .Lscl_cap_skip
    imul r13, rbx, CAP_ENTRY_SIZE
    lea rax, [rip + g_captures]
    add r13, rax
    mov qword ptr [rsp + 32], r13
    mov dword ptr [r13 + 0], 0              # count = 0
    mov dword ptr [r13 + 4], 0              # env_bytes = 0
    mov qword ptr [r13 + 8], 0
    # Seed s_cap_bound with lambda parameter names
    mov qword ptr [rip + s_cap_bound_cnt], 0
    mov rcx, qword ptr [r12 + NODE_OFF_A]
4:  cmp rcx, -1
    je 5f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r8, qword ptr [rip + s_cap_bound_cnt]
    cmp r8, 128
    jae 6f
    mov r9, qword ptr [rax + TOK_OFF_PTR]
    mov r10d, dword ptr [rax + TOK_OFF_LEN]
    lea r11, [rip + s_cap_bound_ptr]
    mov qword ptr [r11 + r8 * 8], r9
    lea r11, [rip + s_cap_bound_len]
    mov dword ptr [r11 + r8 * 4], r10d
    inc qword ptr [rip + s_cap_bound_cnt]
6:  movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call sema_scan_captures
    cmp dword ptr [r13 + 0], 0
    je .Lscl_cap_skip
    inc qword ptr [rip + g_capture_count]
    lea rax, [rbx + 1]
    mov qword ptr [rsp + 24], rax           # cap_slot = cap_idx + 1
.Lscl_cap_skip:

    # 4. Guard nesting depth & save outer function's sema state
    cmp qword ptr [rip + s_lam_depth], 4
    jb .Lscl_save
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_lam_depth_title]
    lea rcx, [rip + .Le_lam_depth_cause]
    lea r8, [rip + .Le_lam_depth_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    add rsp, 160
    mov eax, TY_I64
    jmp .Lse_ret

.Lscl_save:
    call sema_lam_save_state

    # 5. Allocate FnSym for this lambda
    mov rbx, qword ptr [rip + g_fn_count]
    inc qword ptr [rip + g_fn_count]
    mov qword ptr [rsp + 40], rbx           # lam_fn_idx
    mov r15, rbx
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]
    mov qword ptr [rsp + 48], r15           # lam_fnsym_ptr
    # Mangle unique name "$lamNNN"
    mov edi, 10
    call str_pool_alloc
    mov r8, rax
    mov dword ptr [r8], 0x6D616C24          # "$lam"
    mov eax, ebx
    mov ecx, 100
    xor edx, edx
    div ecx
    add al, '0'; mov byte ptr [r8 + 4], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 5], al
    add dl, '0'; mov byte ptr [r8 + 6], dl
    mov byte ptr [r8 + 7], 0
    mov qword ptr [r15 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r15 + FN_OFF_NAME_LEN], 7
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    mov dword ptr [r15 + FN_OFF_DEF_TOK], eax
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    inc eax                                 # __env + user params
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov byte ptr [r15 + FN_OFF_PTYPES], TY_I64
    mov al, byte ptr [rsp + 104]; mov byte ptr [r15 + FN_OFF_PTYPES + 1], al
    mov al, byte ptr [rsp + 108]; mov byte ptr [r15 + FN_OFF_PTYPES + 2], al
    mov al, byte ptr [rsp + 112]; mov byte ptr [r15 + FN_OFF_PTYPES + 3], al
    mov al, byte ptr [rsp + 116]; mov byte ptr [r15 + FN_OFF_PTYPES + 4], al
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov dword ptr [r15 + FN_OFF_CALLED], 1
    mov rax, qword ptr [rip + g_cur_mod]
    mov byte ptr [r15 + FN_OFF_MOD], al

    # Save rollback checkpoints & clone body if return type needs inference
    mov rax, qword ptr [rip + g_vmeta_count];  mov qword ptr [rsp + 56], rax
    mov rax, qword ptr [rip + g_fn_count];     mov qword ptr [rsp + 64], rax
    mov rax, qword ptr [rip + g_capture_count];mov qword ptr [rsp + 72], rax
    mov rax, qword ptr [rip + g_err_count];    mov qword ptr [rsp + 80], rax
    mov rax, qword ptr [r12 + NODE_OFF_B]
    mov qword ptr [rsp + 96], rax           # cur_body
    mov qword ptr [rsp + 88], -1            # backup_body
    cmp qword ptr [rsp + 8], TY_UNKNOWN
    jne .Lscl_run_pass
    mov rdi, rax
    xor esi, esi
    call sema_clone_ast
    mov qword ptr [rsp + 88], rax

.Lscl_run_pass:
    # Reset per-function sema state for checking lambda body
    mov r15, qword ptr [rsp + 48]           # lam_fnsym_ptr
    mov dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_CHECKED
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    inc eax
    mov qword ptr [rip + g_cur_fn_tok], rax
    mov rax, qword ptr [rsp + 16]           # cur_exp_ret
    mov qword ptr [rip + s_cur_ret_type], rax
    mov qword ptr [rip + g_var_count], 0
    mov qword ptr [rip + g_scope_depth], 0
    mov qword ptr [rip + s_cur_stack_off], 0
    mov qword ptr [rip + s_loop_depth], 0
    mov qword ptr [rip + s_fn_var_total], 0
    mov qword ptr [rip + s_narrow_cnt], 0
    mov qword ptr [rip + s_try_depth], 0
    mov qword ptr [rip + s_try_err_ty], TY_UNKNOWN
    mov qword ptr [rip + s_in_unsafe], 0
    mov qword ptr [rip + s_closure_hint], 0
    mov qword ptr [rip + s_cur_fnsym], r15
    mov rax, qword ptr [rip + g_vmeta_count]
    mov qword ptr [rip + s_fn_meta_base], rax
    mov dword ptr [r15 + FN_OFF_VMETA], eax

    # Reserve var_id 0 for hidden sret pointer if known aggregate return
    mov qword ptr [rip + s_cur_env_vid], 0
    mov rax, qword ptr [rsp + 16]
    cmp eax, TY_UNKNOWN
    je .Lscl_build_params
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz .Lscl_build_params
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 1
    mov qword ptr [rip + s_cur_env_vid], 1

.Lscl_build_params:
    # Create fresh NODE_PARAM list: __env: i64, then user params
    lea rdi, [rip + .Lstr_env_name]
    mov esi, 5
    mov edx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_synth_tok
    mov esi, eax
    mov edi, NODE_PARAM
    call node_alloc
    mov r13, rax                            # env_param_head idx
    mov r14, rax                            # param_tail idx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    # Register __env in scope 0
    push r13; push r14
    mov edi, dword ptr [rdx + NODE_OFF_TOK]
    mov esi, TY_I64
    mov edx, FLAG_PARAM
    call add_var
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov edx, dword ptr [rax + VAR_OFF_ID]
    pop r14; pop r13
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_AUX], ecx
    mov dword ptr [rax + NODE_OFF_SYM], edx

    # Clone & register user params
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lscl_up_loop:
    cmp rbx, -1
    je .Lscl_build_body
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TOK]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    push rcx; push rax
    mov edi, NODE_PARAM
    call node_alloc                         # rax = new param idx, rdx = ptr
    pop r8; pop rcx                         # r8 = orig param ptr, ecx = type
    mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    mov r9, r14; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], eax
    mov r14, rax
    push r8; push rax; push rdx
    mov edi, dword ptr [rdx + NODE_OFF_TOK]
    mov esi, ecx
    mov edx, FLAG_PARAM
    call add_var
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov r9d, dword ptr [rax + VAR_OFF_ID]
    pop rdx; pop rax; pop r8
    mov dword ptr [rdx + NODE_OFF_AUX], ecx
    mov dword ptr [rdx + NODE_OFF_SYM], r9d
    movsxd rbx, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lscl_up_loop

.Lscl_build_body:
    # Build synthetic capture `const v: T = NODE_CAP_LOAD(off, T);` list
    push r13                                # save env_param_head on stack
    mov r13, -1                             # cap_let_head
    mov r14, -1                             # cap_let_tail
    cmp qword ptr [rsp + 24 + 8], 0         # cap_slot == 0?
    je .Lscl_caps_built
    mov rbx, qword ptr [rsp + 32 + 8]       # cap_ptr
    xor ecx, ecx                            # i = 0
.Lscl_cl_loop:
    cmp ecx, dword ptr [rbx + 0]
    jae .Lscl_caps_built
    push rcx
    mov esi, dword ptr [rbx + 112 + rcx * 4]# def_tok
    mov r8d, dword ptr [rbx + 48 + rcx * 4] # cap_ty
    mov r9d, dword ptr [rbx + 80 + rcx * 4] # env byte offset
    push r8; push r9
    mov edi, NODE_CAP_LOAD
    call node_alloc                         # rax = cap_load idx, rdx = cap_load ptr
    pop r9; pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov dword ptr [rdx + NODE_OFF_EXTRA], r9d
    push rax; push r8
    mov rcx, qword ptr [rsp + 16]
    mov esi, dword ptr [rbx + 112 + rcx * 4]
    mov edi, NODE_LET
    call node_alloc                         # rax = let idx, rdx = let ptr
    pop r8; pop r9                          # r9 = cap_load idx
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov qword ptr [rdx + NODE_OFF_A], r9
    cmp r13, -1
    jne 1f
    mov r13, rax; mov r14, rax; jmp 2f
1:  mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
2:  pop rcx
    inc ecx
    jmp .Lscl_cl_loop

.Lscl_caps_built:
    # Check body: expression body (FLAG_CLOSURE_EXPR) vs block body
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_CLOSURE_EXPR
    jz .Lscl_chk_block

    # --- Expression-body lambda ---
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    # Check capture NODE_LET statements first
    mov rbx, r13
10: cmp rbx, -1
    je 11f
    mov rdi, rbx
    call sema_stmt
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 10b
11: # Evaluate body expression (pass closure hint if cur_exp_ret is a fn type)
    mov qword ptr [rip + s_closure_hint], 0
    mov rax, qword ptr [rsp + 16 + 16]      # cur_exp_ret (2 pushes: env_param + g_var_count)
    cmp eax, TY_FN_BASE
    jb 12f
    cmp eax, TY_NULL
    jae 12f
    mov edi, eax
    call sema_hint_from_fnty
12: mov rdi, qword ptr [rsp + 96 + 16]      # cur_body expr
    call sema_expr
    mov qword ptr [rip + s_closure_hint], 0
    mov ebx, eax                            # body_ty
    mov rax, qword ptr [rsp + 16 + 16]      # cur_exp_ret
    cmp eax, TY_UNKNOWN
    jne 13f
    mov eax, ebx
    mov qword ptr [rsp + 16 + 16], rax
13: cmp eax, TY_VOID
    je .Lscl_expr_void
    # Coerce expr to cur_exp_ret and wrap in NODE_RETURN
    push rax
    mov rdi, qword ptr [rsp + 96 + 24]
    mov esi, eax
    call sema_coerce
    cmp eax, -1
    jne 14f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_ret_title]
    lea rcx, [rip + .Le_ty_ret_cause]
    lea r8, [rip + .Le_ty_ret_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
14: pop rax
    mov edi, NODE_RETURN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [rsp + 96 + 16]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    jmp .Lscl_expr_wrap
.Lscl_expr_void:
    mov edi, NODE_EXPR_STMT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [rsp + 96 + 16]
    mov qword ptr [rdx + NODE_OFF_A], rcx
.Lscl_expr_wrap:
    # Link capture lets -> final stmt -> NODE_BLOCK
    cmp r13, -1
    jne 15f
    mov r13, rax
    jmp 16f
15: mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
16: mov edi, NODE_BLOCK
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov rbx, rax                            # body_blk idx
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lscl_after_body

.Lscl_chk_block:
    # --- Block-body lambda ---
    mov rbx, qword ptr [rsp + 96 + 8]       # cur_body NODE_BLOCK idx
    cmp r13, -1
    je 17f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rax + NODE_OFF_A]
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r8d
    mov qword ptr [rax + NODE_OFF_A], r13
17: mov rdi, rbx
    call sema_block
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_UNKNOWN
    jne 18f
    mov eax, TY_VOID
18: mov qword ptr [rsp + 16 + 8], rax       # cur_exp_ret

.Lscl_after_body:
    pop r13                                 # env_param_head
    # Check if we inferred an aggregate return type on pass 1 and need a 2nd pass with FLAG_FN_SRET!
    cmp qword ptr [rsp + 8], TY_UNKNOWN
    jne .Lscl_finalize_fn
    mov rax, qword ptr [rip + g_err_count]
    cmp rax, qword ptr [rsp + 80]
    jne .Lscl_finalize_fn
    mov edi, dword ptr [rsp + 16]           # inferred cur_exp_ret
    call ty_agg_size
    test eax, eax
    jz .Lscl_finalize_fn
    # Roll back & run pass 2 with known aggregate return type!
    mov rax, qword ptr [rsp + 56]; mov qword ptr [rip + g_vmeta_count], rax
    mov rax, qword ptr [rsp + 64]; mov qword ptr [rip + g_fn_count], rax
    mov rax, qword ptr [rsp + 72]; mov qword ptr [rip + g_capture_count], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rsp + 88]; mov qword ptr [rsp + 96], rax
    jmp .Lscl_run_pass

.Lscl_finalize_fn:
    # Allocate NODE_FN for the lambda and finish its FnSym
    mov edi, NODE_FN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r13   # env_param_head
    mov qword ptr [rdx + NODE_OFF_B], rbx   # body_blk
    mov rcx, qword ptr [rsp + 16]           # final_ret_ty
    mov qword ptr [rdx + NODE_OFF_C], rcx
    mov r8d, dword ptr [r12 + NODE_OFF_EXTRA]
    inc r8d
    mov dword ptr [rdx + NODE_OFF_EXTRA], r8d
    mov r9, qword ptr [rsp + 40]            # lam_fn_idx
    mov dword ptr [rdx + NODE_OFF_SYM], r9d

    mov r15, qword ptr [rsp + 48]           # lam_fnsym_ptr
    mov dword ptr [r15 + FN_OFF_NODE], eax
    mov dword ptr [r15 + FN_OFF_RET_TYPE], ecx
    mov rax, qword ptr [rip + s_fn_var_total]
    mov word ptr [r15 + FN_OFF_NVARS], ax
    add qword ptr [rip + g_vmeta_count], rax
    mov rax, qword ptr [rip + s_cur_stack_off]
    neg rax
    add rax, 15
    and rax, -16
    mov dword ptr [r15 + FN_OFF_FRAME], eax

    # Reject slice/array return types from closures
    movzx eax, cl
    cmp eax, TY_SLICE_BASE
    jb 19f
    cmp eax, TY_OPT_BASE
    jae 19f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_ret_title]
    lea rcx, [rip + .Le_arr_ret_cause]
    lea r8, [rip + .Le_arr_ret_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov qword ptr [rsp + 16], TY_I64
19:
    # 6. Restore outer function's sema state
    call sema_lam_restore_state

    # 7. Intern closure fn_ty, allocate 16B temp slot in outer fn, fill NODE_CLOSURE
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [rsp + 16]           # final_ret_ty
    lea rdx, [rsp + 104]                    # user_ptypes
    call fntype_intern
    cmp eax, -1
    jne 20f
    mov eax, TY_FN_BASE
20: mov r13d, eax                           # fn_ty
    mov edi, r13d
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov rcx, qword ptr [rsp + 40]           # lam_fn_idx
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    mov rcx, qword ptr [rsp + 24]           # cap_slot (0 or cap_idx+1)
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r13d
    add rsp, 160
    jmp .Lse_ret

.Lse_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# --- Functional Programming Helpers ---

# sema_synth_tok(rdi=str_ptr, esi=str_len, edx=ref_tok) -> eax (new tok_idx)
sema_synth_tok:
    mov r8d, 1
    mov r9d, 1
    cmp edx, 0
    jl 1f
    movsxd r10, edx
    cmp r10, qword ptr [rip + g_tok_count]
    jae 1f
    shl r10, TOK_SHIFT
    add r10, qword ptr [rip + g_toks]
    mov r8d, dword ptr [r10 + TOK_OFF_LINE]
    mov r9d, dword ptr [r10 + TOK_OFF_COL]
1:  mov rax, qword ptr [rip + g_tok_count]
    mov r10, rax
    inc r10
    mov qword ptr [rip + g_tok_count], r10
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov dword ptr [rcx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rcx + TOK_OFF_LINE], r8d
    mov dword ptr [rcx + TOK_OFF_COL], r9d
    mov dword ptr [rcx + TOK_OFF_LEN], esi
    mov qword ptr [rcx + TOK_OFF_PTR], rdi
    mov qword ptr [rcx + TOK_OFF_IVAL], 0
    ret

# sema_hint_push(): pushes current 40B closure hint onto s_hint_stk and clears active
sema_hint_push:
    push rcx; push rdx; push rax
    mov rcx, qword ptr [rip + s_hint_sp]
    cmp rcx, 16; jae 9f
    imul rdx, rcx, 40
    lea rax, [rip + s_hint_stk]; add rdx, rax
    mov rax, qword ptr [rip + s_closure_hint];    mov qword ptr [rdx + 0], rax
    mov rax, qword ptr [rip + s_hint_nparams];    mov qword ptr [rdx + 8], rax
    mov rax, qword ptr [rip + s_hint_ret];        mov qword ptr [rdx + 16], rax
    mov rax, qword ptr [rip + s_hint_ptypes];     mov qword ptr [rdx + 24], rax
    mov rax, qword ptr [rip + s_hint_ptypes + 8]; mov qword ptr [rdx + 32], rax
    inc qword ptr [rip + s_hint_sp]
9:  mov qword ptr [rip + s_closure_hint], 0
    pop rax; pop rdx; pop rcx
    ret

# sema_hint_pop(): pops previous 40B closure hint from s_hint_stk
sema_hint_pop:
    push rcx; push rdx; push rax
    mov rcx, qword ptr [rip + s_hint_sp]
    test rcx, rcx; jz 9f
    dec rcx
    mov qword ptr [rip + s_hint_sp], rcx
    imul rdx, rcx, 40
    lea rax, [rip + s_hint_stk]; add rdx, rax
    mov rax, qword ptr [rdx + 0];  mov qword ptr [rip + s_closure_hint], rax
    mov rax, qword ptr [rdx + 8];  mov qword ptr [rip + s_hint_nparams], rax
    mov rax, qword ptr [rdx + 16]; mov qword ptr [rip + s_hint_ret], rax
    mov rax, qword ptr [rdx + 24]; mov qword ptr [rip + s_hint_ptypes], rax
    mov rax, qword ptr [rdx + 32]; mov qword ptr [rip + s_hint_ptypes + 8], rax
9:  pop rax; pop rdx; pop rcx
    ret

# sema_hint_set(edi=nparams, esi=ret_ty, edx=p0, ecx=p1): sets 1- or 2-param 32-bit hint
sema_hint_set:
    mov qword ptr [rip + s_closure_hint], 1
    mov eax, edi; mov qword ptr [rip + s_hint_nparams], rax
    mov eax, esi; mov qword ptr [rip + s_hint_ret], rax
    mov dword ptr [rip + s_hint_ptypes + 0], edx
    mov dword ptr [rip + s_hint_ptypes + 4], ecx
    ret

# sema_hint_try_type(edi=ty): sets closure hint if ty is (..)=>.. or ((..)=>..)?
sema_hint_try_type:
    push rdi
    call ty_opt_inner
    pop rdi
    test eax, eax
    jz 1f
    mov edi, eax
1:  cmp edi, TY_FN_BASE
    jb 9f
    cmp edi, TY_NULL
    jae 9f
    jmp sema_hint_from_fnty
9:  ret

# sema_hint_from_fnty(edi=fn_ty): populates 32-bit closure hint from g_fntypes
sema_hint_from_fnty:
    sub edi, TY_FN_BASE
    shl rdi, FNTYPE_SHIFT
    lea rax, [rip + g_fntypes]
    add rdi, rax
    mov qword ptr [rip + s_closure_hint], 1
    mov eax, dword ptr [rdi + FNTYPE_OFF_NPARAMS]; mov qword ptr [rip + s_hint_nparams], rax
    mov eax, dword ptr [rdi + FNTYPE_OFF_RET];     mov qword ptr [rip + s_hint_ret], rax
    mov rax, qword ptr [rdi + FNTYPE_OFF_PTYPES];     mov qword ptr [rip + s_hint_ptypes], rax
    mov rax, qword ptr [rdi + FNTYPE_OFF_PTYPES + 8]; mov qword ptr [rip + s_hint_ptypes + 8], rax
    ret

# sema_infer_match(edi=pat_ty, esi=arg_ty, rdx=targs_ptr): recursive generic arg matcher (incl. Vec<Agg>, Agg?, (T)=>U)
sema_infer_match:
    push rbx; push r12; push r13; push r14
    mov r12d, edi                           # pat_ty
    mov r13d, esi                           # arg_ty
    mov r14, rdx                            # targs_ptr
    test r12d, TY_TPARAM_FLAG
    jnz .Lsim_tparam
    # Generic closure pattern `(T) => U` matched against concrete closure arg
    cmp r12d, TY_FN_BASE; jb .Lsim_ret
    cmp r12d, TY_NULL;    jae .Lsim_ret
    cmp r13d, TY_FN_BASE; jb .Lsim_ret
    cmp r13d, TY_NULL;    jae .Lsim_ret
    mov eax, r12d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    test dword ptr [rax + FNTYPE_OFF_FLAGS], 1
    jz .Lsim_ret
    mov rbx, rax                            # generic FnType ptr
    mov eax, r13d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    mov ecx, dword ptr [rbx + FNTYPE_OFF_NPARAMS]
    cmp ecx, dword ptr [rax + FNTYPE_OFF_NPARAMS]
    jne .Lsim_ret
    push rax
    mov edi, dword ptr [rbx + FNTYPE_OFF_RET]
    mov esi, dword ptr [rax + FNTYPE_OFF_RET]
    mov rdx, r14
    call sema_infer_match
    pop r8                                  # concrete FnType ptr
    xor ecx, ecx
1:  cmp ecx, dword ptr [rbx + FNTYPE_OFF_NPARAMS]
    jae .Lsim_ret
    push rcx; push r8
    mov edi, dword ptr [rbx + FNTYPE_OFF_PTYPES + rcx * 4]
    mov esi, dword ptr [r8 + FNTYPE_OFF_PTYPES + rcx * 4]
    mov rdx, r14
    call sema_infer_match
    pop r8; pop rcx
    inc ecx
    jmp 1b
.Lsim_tparam:
    mov ebx, r12d
    and ebx, 3                              # tparam idx
    shr r12d, 8
    and r12d, 15                            # wrap kind
    test r12d, r12d
    jnz 2f
    mov eax, r13d; jmp 5f                   # direct T
2:  cmp r12d, 1; jne 3f
    mov edi, r13d; call ty_vec_elem         # Vec<T> (scalar or aggregate!)
    test eax, eax; jz .Lsim_ret; jmp 5f
3:  cmp r12d, 2; je 31f
    cmp r12d, 3; jne 4f
31: movzx eax, r13b                         # readonly T[] / T[] / T[N]
    cmp eax, TY_SLICE_BASE; jb .Lsim_ret
    cmp eax, TY_ARRAY_BASE + 16; jae .Lsim_ret
    and eax, 15; jmp 5f
4:  mov edi, r13d; call ty_opt_inner        # T? (scalar or aggregate!)
    test eax, eax; jz .Lsim_ret
5:  cmp dword ptr [r14 + rbx * 4], -1
    jne .Lsim_ret
    mov dword ptr [r14 + rbx * 4], eax
.Lsim_ret:
    pop r14; pop r13; pop r12; pop rbx
    ret

# sema_make_fn_thunk(edi=orig_fn_idx, esi=ref_tok) -> eax (thunk_fn_idx or -1)
sema_make_fn_thunk:
    cmp edi, 1024
    jb 1f
    mov eax, -1
    ret
1:  lea rcx, [rip + s_fn_thunks]
    mov eax, dword ptr [rcx + rdi * 4]
    test eax, eax
    jz 2f
    dec eax
    ret
2:  push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                             # [0]=orig_idx, [8]=ref_tok, [16]=phead, [24]=ptail, [32]=ahead/atail
    mov qword ptr [rsp + 0], rdi
    mov qword ptr [rsp + 8], rsi
    mov r12, rdi
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]        # orig FnSym
    mov r13d, dword ptr [r12 + FN_OFF_NPARAMS]
    mov r14d, dword ptr [r12 + FN_OFF_RET_TYPE]
    inc dword ptr [r12 + FN_OFF_CALLED]

    # Param 0: __env: i64
    lea rdi, [rip + .Lstr_env_name]
    mov esi, 5
    mov edx, dword ptr [rsp + 8]
    call sema_synth_tok
    mov esi, eax
    mov edi, NODE_PARAM
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rsp + 16], rax           # phead
    mov qword ptr [rsp + 24], rax           # ptail

    # Params 1..n & forwarding args (read full 32-bit param types from orig NODE_PARAM list)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    mov qword ptr [rsp + 32], rax           # orig_param_cursor
    mov r15, -1                             # arg_head
    mov rbx, -1                             # arg_tail
    xor ecx, ecx
.Lsth_ploop:
    cmp ecx, r13d
    jae .Lsth_body
    push rcx
    lea rdi, [rip + .Lstr_pnames]
    lea rdi, [rdi + rcx * 4]
    mov esi, 3
    mov edx, dword ptr [rsp + 16]           # ref_tok (+8 push)
    call sema_synth_tok
    mov r9, qword ptr [rsp + 40]            # orig_param_cursor (+8 push)
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r8d, dword ptr [r9 + NODE_OFF_TYPE]
    movsxd r10, dword ptr [r9 + NODE_OFF_NEXT]
    mov qword ptr [rsp + 40], r10
    push rax                                # tok_k
    push r8                                 # pty_k
    mov esi, eax
    mov edi, NODE_PARAM
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov r9, qword ptr [rsp + 40]            # ptail (+8 rcx +8 tok_k = +16)
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 40], rax
    pop rsi                                 # tok_k
    mov edi, NODE_IDENT
    call node_alloc
    cmp r15, -1
    jne 3f
    mov r15, rax; mov rbx, rax; jmp 4f
3:  mov r9, rbx; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], eax
    mov rbx, rax
4:  pop rcx
    inc ecx
    jmp .Lsth_ploop

.Lsth_body:
    # Call orig_fn(p0, ..., p_{n-1})
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    mov edx, dword ptr [rsp + 8]
    call sema_synth_tok
    mov esi, eax
    mov edi, NODE_CALL
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov qword ptr [rdx + NODE_OFF_C], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov rbx, rax                            # call_node
    mov edi, NODE_RETURN
    cmp r14d, TY_VOID
    jne 5f
    mov edi, NODE_EXPR_STMT
5:  mov esi, dword ptr [rsp + 8]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    mov edi, NODE_BLOCK
    mov esi, dword ptr [rsp + 8]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax                            # blk
    mov edi, NODE_FN
    mov esi, dword ptr [rsp + 8]
    call node_alloc
    mov rcx, qword ptr [rsp + 16]           # phead
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov qword ptr [rdx + NODE_OFF_C], r14
    lea ecx, [r13d + 1]
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov r15, rax                            # thunk NODE_FN idx

    # Register thunk in g_fns[g_fn_count++] (Pass 2 checks it automatically!)
    mov rbx, qword ptr [rip + g_fn_count]
    inc qword ptr [rip + g_fn_count]
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_SYM], ebx
    mov edi, 10
    call str_pool_alloc
    mov r8, rax
    mov word ptr [r8], 0x7424               # "$t"
    mov byte ptr [r8 + 2], 'h'
    mov eax, ebx
    mov ecx, 100; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 3], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 4], al
    add dl, '0'; mov byte ptr [r8 + 5], dl
    mov byte ptr [r8 + 6], 0

    mov r9, rbx; shl r9, FN_SHIFT; add r9, qword ptr [rip + g_fns]
    mov qword ptr [r9 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r9 + FN_OFF_NAME_LEN], 6
    mov eax, dword ptr [rsp + 8]
    mov dword ptr [r9 + FN_OFF_DEF_TOK], eax
    mov dword ptr [r9 + FN_OFF_NODE], r15d
    mov dword ptr [r9 + FN_OFF_RET_TYPE], r14d
    lea ecx, [r13d + 1]
    mov dword ptr [r9 + FN_OFF_NPARAMS], ecx
    mov dword ptr [r9 + FN_OFF_FLAGS], 0
    mov byte ptr [r9 + FN_OFF_PTYPES], TY_I64
    mov eax, dword ptr [r12 + FN_OFF_PTYPES]
    mov dword ptr [r9 + FN_OFF_PTYPES + 1], eax
    mov dword ptr [r9 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r9 + FN_OFF_FRAME], 0
    mov dword ptr [r9 + FN_OFF_VMETA], 0
    mov dword ptr [r9 + FN_OFF_CALLED], 1
    mov al, byte ptr [r12 + FN_OFF_MOD]
    mov byte ptr [r9 + FN_OFF_MOD], al
    push r9
    mov edi, r14d
    call ty_agg_size
    pop r9
    test eax, eax
    jz 6f
    or dword ptr [r9 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
6:  mov rcx, qword ptr [rsp + 0]            # orig_fn_idx
    lea rdx, [rip + s_fn_thunks]
    lea eax, [ebx + 1]
    mov dword ptr [rdx + rcx * 4], eax
    mov eax, ebx
    add rsp, 40
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# sema_cap_is_bound(rdi=ptr, esi=len) -> eax (1 if name is locally bound inside lambda)
sema_cap_is_bound:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13d, esi
    mov rbx, qword ptr [rip + s_cap_bound_cnt]
1:  test rbx, rbx
    jz 2f
    dec rbx
    lea rax, [rip + s_cap_bound_ptr]
    mov rdx, qword ptr [rax + rbx * 8]
    lea rax, [rip + s_cap_bound_len]
    mov ecx, dword ptr [rax + rbx * 4]
    mov rdi, r12; mov esi, r13d
    call slice_eq
    test eax, eax
    jnz 3f
    jmp 1b
2:  xor eax, eax
    pop r13; pop r12; pop rbx
    ret
3:  mov eax, 1
    pop r13; pop r12; pop rbx
    ret

# sema_cap_push_tok(edi=tok_idx): pushes token name onto s_cap_bound stack
sema_cap_push_tok:
    mov r8, qword ptr [rip + s_cap_bound_cnt]
    cmp r8, 128
    jae 9f
    movsxd rax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r9, qword ptr [rax + TOK_OFF_PTR]
    mov r10d, dword ptr [rax + TOK_OFF_LEN]
    lea r11, [rip + s_cap_bound_ptr]
    mov qword ptr [r11 + r8 * 8], r9
    lea r11, [rip + s_cap_bound_len]
    mov dword ptr [r11 + r8 * 4], r10d
    inc qword ptr [rip + s_cap_bound_cnt]
9:  ret

# sema_cap_try_var(edi=use_tok_idx, rsi=cap_ptr): captures enclosing var if free & safe
sema_cap_try_var:
    push rbx; push r12; push r13; push r14; push r15
    mov r12d, edi                           # use_tok
    mov r15, rsi                            # cap_ptr
    movsxd rax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    call sema_cap_is_bound
    pop rsi; pop rdi
    test eax, eax
    jnz .Lctv_ret
    call find_var
    cmp rax, -1
    je .Lctv_ret
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    mov r13d, dword ptr [rbx + VAR_OFF_ID]
    mov r14d, dword ptr [rbx + VAR_OFF_TYPE]
    # Deduplicate by outer var_id
    mov ecx, dword ptr [r15 + 0]
    xor edx, edx
1:  cmp edx, ecx
    jae 2f
    cmp dword ptr [r15 + 16 + rdx * 4], r13d
    je .Lctv_ret
    inc edx
    jmp 1b
2:  # Safety check 1: reject owned heap collections & slices/fixed arrays (prevents UAF/double-free)
    movzx eax, r14b
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_OPT_BASE
    jb .Lctv_own_err
3:  # Also reject structs containing owned collections or slices
    cmp r14d, TY_STRUCT_BASE
    jb 4f
    cmp r14d, TY_ENUM_BASE
    jae 4f
    mov eax, r14d
    sub eax, TY_STRUCT_BASE
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_FSTART]
    mov r8d, dword ptr [rcx + rax + STRUCT_OFF_FCOUNT]
    add r8d, edx
31: cmp edx, r8d
    jae 4f
    mov r9, rdx; shl r9, SFIELD_SHIFT
    lea r10, [rip + g_sfields]
    movzx eax, byte ptr [r10 + r9 + SFIELD_OFF_TYPE]
    cmp eax, TY_SB
    jb 32f
    cmp eax, TY_OPT_BASE
    jb .Lctv_own_err
32: inc edx
    jmp 31b
4:  # Safety check 2: unsafe outer variable captured outside unsafe { }
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz 5f
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 5f
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, r12d
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
5:  # Check max 8 captures per closure
    mov ecx, dword ptr [r15 + 0]
    cmp ecx, 8
    jae .Lctv_lim_err
    push rcx
    mov edi, r14d
    call ty_agg_size
    pop rcx
    test eax, eax
    jnz 6f
    mov eax, 8
    jmp 7f
6:  add eax, 7
    and eax, -8
7:  mov edx, dword ptr [r15 + 4]            # current env_bytes offset
    add eax, edx
    mov dword ptr [r15 + 4], eax
    mov dword ptr [r15 + 16 + rcx * 4], r13d
    mov dword ptr [r15 + 48 + rcx * 4], r14d
    mov dword ptr [r15 + 80 + rcx * 4], edx
    mov eax, dword ptr [rbx + VAR_OFF_DEF_TOK]
    mov dword ptr [r15 + 112 + rcx * 4], eax
    inc dword ptr [r15 + 0]
    jmp .Lctv_ret
.Lctv_own_err:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, r12d
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_cap_own_title]
    lea rcx, [rip + .Le_cap_own_cause]
    lea r8, [rip + .Le_cap_own_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lctv_ret
.Lctv_lim_err:
    mov edi, r12d
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_cap_limit_title]
    lea rcx, [rip + .Le_cap_limit_cause]
    lea r8, [rip + .Le_cap_limit_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lctv_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# sema_scan_captures(rdi=node_idx, rsi=cap_ptr): walks AST to find free enclosing vars
sema_scan_captures:
    cmp rdi, -1
    jne 1f
    ret
1:  push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13, rsi                            # cap_ptr
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_IDENT;        je .Lscap_tok
    cmp eax, NODE_LEN;          je .Lscap_tok
    cmp eax, NODE_INDEX;        je .Lscap_tok_a
    cmp eax, NODE_ASSIGN;       je .Lscap_tok_a
    cmp eax, NODE_INDEX_ASSIGN; je .Lscap_tok_ab
    cmp eax, NODE_BLOCK;        je .Lscap_block
    cmp eax, NODE_LET;          je .Lscap_let
    cmp eax, NODE_FOR_RANGE;    je .Lscap_for_range
    cmp eax, NODE_FOR_EACH;     je .Lscap_for_each
    cmp eax, NODE_FOR;          je .Lscap_for
    cmp eax, NODE_TRY;          je .Lscap_try
    cmp eax, NODE_SWITCH;       je .Lscap_switch
    cmp eax, NODE_CASE;         je .Lscap_case
    cmp eax, NODE_CLOSURE;      je .Lscap_closure
    cmp eax, NODE_CALL;         je .Lscap_call
    cmp eax, NODE_CALL_IND;     je .Lscap_a_listb
    cmp eax, NODE_METHOD;       je .Lscap_a_listb
    cmp eax, NODE_ARRAY_LIT;    je .Lscap_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Lscap_list_a
    cmp eax, NODE_ENUM_VAL;     je .Lscap_list_a
    cmp eax, NODE_IF;           je .Lscap_abc
    cmp eax, NODE_WHILE;        je .Lscap_ab
    cmp eax, NODE_BINARY;       je .Lscap_ab
    cmp eax, NODE_COALESCE;     je .Lscap_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lscap_ab
    cmp eax, NODE_RETURN;       je .Lscap_a
    cmp eax, NODE_EXPR_STMT;    je .Lscap_a
    cmp eax, NODE_UNARY;        je .Lscap_a
    cmp eax, NODE_CAST;         je .Lscap_a
    cmp eax, NODE_FIELD;        je .Lscap_a
    cmp eax, NODE_FIELD_INIT;   je .Lscap_a
    cmp eax, NODE_OPT_WRAP;     je .Lscap_a
    cmp eax, NODE_RES_OK;       je .Lscap_a
    cmp eax, NODE_RES_ERR;      je .Lscap_a
    cmp eax, NODE_TRY_OP;       je .Lscap_a
    jmp .Lscap_ret

.Lscap_tok:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_ret
.Lscap_tok_a:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_a
.Lscap_tok_ab:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_ab
.Lscap_block:
    push qword ptr [rip + s_cap_bound_cnt]
    mov rbx, qword ptr [r12 + NODE_OFF_A]
2:  cmp rbx, -1; je 3f
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_let:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    jmp .Lscap_ret
.Lscap_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_for:
    push qword ptr [rip + s_cap_bound_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_try:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rbx, qword ptr [r12 + NODE_OFF_B]
4:  cmp rbx, -1; je 5f
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    jmp .Lscap_ret
.Lscap_case:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov rbx, qword ptr [r12 + NODE_OFF_B]
6:  cmp rbx, -1; je 7f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]; push rax; call sema_cap_push_tok; pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 6b
7:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_closure:
    push qword ptr [rip + s_cap_bound_cnt]
    mov rbx, qword ptr [r12 + NODE_OFF_A]
8:  cmp rbx, -1; je 9f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]; push rax; call sema_cap_push_tok; pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 8b
9:  mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_call:
    # Check receiver var (`v.method(...)`) OR captured closure call (`f(x)`)
    mov rax, qword ptr [r12 + NODE_OFF_B]
    test rax, rax
    jz 10f
    lea edi, [eax - 1]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_list_a
10: mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
.Lscap_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
11: cmp rbx, -1; je .Lscap_ret
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 11b
.Lscap_a_listb:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rbx, qword ptr [r12 + NODE_OFF_B]
12: cmp rbx, -1; je .Lscap_ret
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 12b
.Lscap_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
.Lscap_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
.Lscap_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
.Lscap_ret:
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# sema_lam_save_state(): saves active outer function sema state at s_lam_depth++
sema_lam_save_state:
    push rbx; push r12; push r13
    mov rbx, qword ptr [rip + s_lam_depth]
    inc qword ptr [rip + s_lam_depth]
    mov r12, rbx
    shl r12, 7                              # depth * 128
    lea r13, [rip + s_lam_hdr]
    add r13, r12
    mov rax, qword ptr [rip + s_cur_ret_type];  mov qword ptr [r13 + 0], rax
    mov rax, qword ptr [rip + s_cur_stack_off]; mov qword ptr [r13 + 8], rax
    mov rax, qword ptr [rip + s_in_unsafe];     mov qword ptr [r13 + 16], rax
    mov rax, qword ptr [rip + s_loop_depth];    mov qword ptr [r13 + 24], rax
    mov rax, qword ptr [rip + s_fn_var_total];  mov qword ptr [r13 + 32], rax
    mov rax, qword ptr [rip + s_cur_fnsym];     mov qword ptr [r13 + 40], rax
    mov rax, qword ptr [rip + s_fn_meta_base];  mov qword ptr [r13 + 48], rax
    mov rax, qword ptr [rip + s_narrow_cnt];    mov qword ptr [r13 + 56], rax
    mov rax, qword ptr [rip + s_try_depth];     mov qword ptr [r13 + 64], rax
    mov rax, qword ptr [rip + s_try_err_ty];    mov qword ptr [r13 + 72], rax
    mov rax, qword ptr [rip + g_var_count];     mov qword ptr [r13 + 80], rax
    mov rax, qword ptr [rip + g_scope_depth];   mov qword ptr [r13 + 88], rax
    mov rax, qword ptr [rip + g_cur_fn_tok];    mov qword ptr [r13 + 96], rax
    mov rax, qword ptr [rip + s_closure_hint];  mov qword ptr [r13 + 104], rax
    mov rax, qword ptr [rip + s_cur_env_vid];   mov qword ptr [r13 + 112], rax
    # Copy g_vars[0..min(g_var_count,256)]
    mov rcx, qword ptr [rip + g_var_count]
    cmp rcx, 256; jbe 1f; mov rcx, 256
1:  shl rcx, 3                              # * 8 qwords (64B each)
    mov rdi, rbx; shl rdi, 14               # depth * 16384
    lea rax, [rip + s_lam_vars]; add rdi, rax
    mov rsi, qword ptr [rip + g_vars]
    rep movsq
    # Copy g_var_meta[s_fn_meta_base..+min(s_fn_var_total,512)] + imm flags
    mov rcx, qword ptr [rip + s_fn_var_total]
    cmp rcx, 512; jbe 2f; mov rcx, 512
2:  push rcx
    mov rdi, rbx; shl rdi, 11               # depth * 2048
    lea rax, [rip + s_lam_vmeta]; add rdi, rax
    mov rdx, qword ptr [rip + s_fn_meta_base]
    mov rsi, qword ptr [rip + g_var_meta]
    lea rsi, [rsi + rdx * 4]
    rep movsd
    pop rcx
    mov rdi, rbx; shl rdi, 9                # depth * 512
    lea rax, [rip + s_lam_vimm]; add rdi, rax
    mov rdx, qword ptr [rip + s_fn_meta_base]
    mov rsi, qword ptr [rip + g_var_meta]
    lea rsi, [rsi + rdx + VMETA_IMM_OFF]
    rep movsb
    # Copy s_narrow_id + s_narrow_ty (512 bytes)
    mov rdi, rbx; shl rdi, 9
    lea rax, [rip + s_lam_narrow]; add rdi, rax
    lea rsi, [rip + s_narrow_id]; mov ecx, 64; rep movsd
    lea rsi, [rip + s_narrow_ty]; mov ecx, 64; rep movsd
    pop r13; pop r12; pop rbx
    ret

# sema_lam_restore_state(): restores outer function sema state & relocates outer's g_var_meta
sema_lam_restore_state:
    push rbx; push r12; push r13
    dec qword ptr [rip + s_lam_depth]
    mov rbx, qword ptr [rip + s_lam_depth]
    mov r12, rbx
    shl r12, 7
    lea r13, [rip + s_lam_hdr]
    add r13, r12
    mov rax, qword ptr [r13 + 0];   mov qword ptr [rip + s_cur_ret_type], rax
    mov rax, qword ptr [r13 + 8];   mov qword ptr [rip + s_cur_stack_off], rax
    mov rax, qword ptr [r13 + 16];  mov qword ptr [rip + s_in_unsafe], rax
    mov rax, qword ptr [r13 + 24];  mov qword ptr [rip + s_loop_depth], rax
    mov rax, qword ptr [r13 + 32];  mov qword ptr [rip + s_fn_var_total], rax
    mov rax, qword ptr [r13 + 40];  mov qword ptr [rip + s_cur_fnsym], rax
    mov rax, qword ptr [r13 + 56];  mov qword ptr [rip + s_narrow_cnt], rax
    mov rax, qword ptr [r13 + 64];  mov qword ptr [rip + s_try_depth], rax
    mov rax, qword ptr [r13 + 72];  mov qword ptr [rip + s_try_err_ty], rax
    mov rax, qword ptr [r13 + 80];  mov qword ptr [rip + g_var_count], rax
    mov rax, qword ptr [r13 + 88];  mov qword ptr [rip + g_scope_depth], rax
    mov rax, qword ptr [r13 + 96];  mov qword ptr [rip + g_cur_fn_tok], rax
    mov rax, qword ptr [r13 + 104]; mov qword ptr [rip + s_closure_hint], rax
    mov rax, qword ptr [r13 + 112]; mov qword ptr [rip + s_cur_env_vid], rax
    # Restore g_vars
    mov rcx, qword ptr [rip + g_var_count]
    cmp rcx, 256; jbe 1f; mov rcx, 256
1:  shl rcx, 3
    mov rsi, rbx; shl rsi, 14
    lea rax, [rip + s_lam_vars]; add rsi, rax
    mov rdi, qword ptr [rip + g_vars]
    rep movsq
    # Relocate outer's g_var_meta slice to current g_vmeta_count (disjoint from lambda!)
    mov rdx, qword ptr [rip + g_vmeta_count]
    mov qword ptr [rip + s_fn_meta_base], rdx
    mov rax, qword ptr [rip + s_cur_fnsym]
    mov dword ptr [rax + FN_OFF_VMETA], edx
    mov rcx, qword ptr [rip + s_fn_var_total]
    cmp rcx, 512; jbe 2f; mov rcx, 512
2:  push rcx
    mov rsi, rbx; shl rsi, 11
    lea rax, [rip + s_lam_vmeta]; add rsi, rax
    mov rdi, qword ptr [rip + g_var_meta]
    lea rdi, [rdi + rdx * 4]
    rep movsd
    pop rcx
    mov rsi, rbx; shl rsi, 9
    lea rax, [rip + s_lam_vimm]; add rsi, rax
    mov rdi, qword ptr [rip + g_var_meta]
    lea rdi, [rdi + rdx + VMETA_IMM_OFF]
    rep movsb
    # Restore s_narrow_id + s_narrow_ty
    mov rsi, rbx; shl rsi, 9
    lea rax, [rip + s_lam_narrow]; add rsi, rax
    lea rdi, [rip + s_narrow_id]; mov ecx, 64; rep movsd
    lea rdi, [rip + s_narrow_ty]; mov ecx, 64; rep movsd
    pop r13; pop r12; pop rbx
    ret

# sema_get_comb_fn(edi=op, esi=param0_ty, edx=cb_ty, ecx=ref_tok) -> rax (fn_idx)
# op: 1=map, 2=filter, 3=reduce/fold, 4=forEach, 5=any, 6=all, 7=find, 8=opt.map
sema_get_comb_fn:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    # Local stack (96B):
    # [0]=op, [8]=param0_ty, [16]=cb_ty, [24]=ref_tok, [32]=ret_ty,
    # [40]=tok_xs, [48]=tok_cb, [56]=tok_i, [64]=tok_out, [72]=tok_v,
    # [80]=phead, [88]=extra_ty (elem_ty or acc_ty)
    sub rsp, 96
    mov qword ptr [rsp + 0], rdi
    mov qword ptr [rsp + 8], rsi
    mov qword ptr [rsp + 16], rdx
    mov qword ptr [rsp + 24], rcx

    # 1. Cache lookup in s_comb_cache
    xor ebx, ebx
.Lsgc_cache:
    cmp rbx, qword ptr [rip + s_comb_cnt]
    jae .Lsgc_build
    mov rax, rbx; shl rax, 4
    lea r8, [rip + s_comb_cache]; add r8, rax
    cmp dword ptr [r8 + 0], edi; jne 1f
    cmp dword ptr [r8 + 4], esi; jne 1f
    cmp dword ptr [r8 + 8], edx; jne 1f
    mov eax, dword ptr [r8 + 12]
    jmp .Lsgc_ret
1:  inc rbx
    jmp .Lsgc_cache

.Lsgc_build:
    # Extract elem/ret types depending on op:
    # op 1..9, 17: edx is closure type TY_FN_BASE+
    # op 10..16, 18: edx is value/other type (or 0 for 0-arg); derive elem_ty from param0_ty!
    mov rax, qword ptr [rsp + 0]
    cmp rax, 9;  jbe .Lsgc_from_fn
    cmp rax, 17; je .Lsgc_from_fn
    mov edi, dword ptr [rsp + 8]
    call ty_vec_elem
    test eax, eax; jnz 1f
    mov eax, dword ptr [rsp + 8]; and eax, 15
1:  mov r13d, eax                           # elem_ty T
    mov r12d, eax                           # default
    mov qword ptr [rsp + 88], r13
    jmp .Lsgc_ret_ty
.Lsgc_from_fn:
    mov eax, edx; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea r10, [rip + g_fntypes]; add rax, r10
    mov r12d, dword ptr [rax + FNTYPE_OFF_RET]        # cb_ret (U for map/opt.map, Vec<U> for flatMap, A for reduce)
    mov r13d, dword ptr [rax + FNTYPE_OFF_PTYPES]     # cb_p0  (T for 1-arg, A for reduce)
    mov qword ptr [rsp + 88], r13

.Lsgc_ret_ty:
    # Compute helper return type (r14d)
    mov rdi, qword ptr [rsp + 0]
    mov r14d, TY_VOID
    cmp edi, 1;  jne 2f
    mov edi, r12d; call ty_make_vec; mov r14d, eax; jmp 9f   # map -> Vec<U>
2:  cmp edi, 2;  je 21f
    cmp edi, 14; je 21f
    cmp edi, 15; je 21f
    cmp edi, 16; jne 3f
21: mov edi, r13d; call ty_make_vec; mov r14d, eax; jmp 9f   # filter/slice/concat/toReversed -> Vec<T>
3:  cmp edi, 3;  jne 31f
    mov r14d, r12d; jmp 9f                                   # reduce -> A
31: cmp edi, 17; jne 32f
    mov r14d, r12d; jmp 9f                                   # flatMap -> Vec<U> (cb_ret!)
32: cmp edi, 18; jne 4f
    mov r14d, r13d; jmp 9f                                   # sum -> T
4:  cmp edi, 4;  jne 5f
    mov r14d, TY_VOID; jmp 9f                                # forEach -> void
5:  cmp edi, 5;  je 51f
    cmp edi, 6;  je 51f
    cmp edi, 10; jne 52f
51: mov r14d, TY_BOOL; jmp 9f                                # any/some/all/every/includes -> bool
52: cmp edi, 9;  je 53f
    cmp edi, 11; je 53f
    cmp edi, 12; jne 54f
53: mov r14d, TY_I64; jmp 9f                                 # findIndex/indexOf/lastIndexOf -> i64
54: cmp edi, 13; jne 6f
    mov r14d, TY_STR; jmp 9f                                 # join -> str
6:  cmp edi, 7;  jne 7f
    mov edi, r13d; call ty_make_opt; mov r14d, eax; jmp 9f   # find -> T?
7:  mov edi, r12d; call ty_make_opt; mov r14d, eax           # opt.map -> U?
9:  mov qword ptr [rsp + 32], r14

    # Allocate synthetic tokens: $xs, $cb, $i, $out, $v
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_xs];  mov esi, 3; call sema_synth_tok; mov qword ptr [rsp + 40], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_cb];  mov esi, 3; call sema_synth_tok; mov qword ptr [rsp + 48], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_i];   mov esi, 2; call sema_synth_tok; mov qword ptr [rsp + 56], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_out]; mov esi, 4; call sema_synth_tok; mov qword ptr [rsp + 64], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_v];   mov esi, 2; call sema_synth_tok; mov qword ptr [rsp + 72], rax

    # Build parameter list: ($xs: param0_ty, [$v], [$cb])
    mov edi, NODE_PARAM; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov ecx, dword ptr [rsp + 8]; mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov qword ptr [rsp + 80], rax           # phead
    mov r15, rax                            # ptail
    mov rax, qword ptr [rsp + 0]
    cmp rax, 16; je .Lsgc_dispatch          # toReversed: 1 param ($xs)
    cmp rax, 18; je .Lsgc_dispatch          # sum: 1 param ($xs)
    cmp rax, 3;  je .Lsgc_p_extra
    cmp rax, 14; jne .Lsgc_p_cb
.Lsgc_p_extra:
    # Extra param for reduce ($v: A) or slice ($v: i64 start)
    mov edi, NODE_PARAM; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov ecx, r13d
    cmp qword ptr [rsp + 0], 14; jne 1f
    mov ecx, TY_I64
1:  mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov r8, r15; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], eax
    mov r15, rax
.Lsgc_p_cb:
    mov edi, NODE_PARAM; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov ecx, dword ptr [rsp + 16]; mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov r8, r15; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], eax

.Lsgc_dispatch:
    # Dispatch body construction by op
    mov rax, qword ptr [rsp + 0]
    cmp rax, 8;  je .Lsgc_body_opt_map
    cmp rax, 1;  je .Lsgc_body_map
    cmp rax, 2;  je .Lsgc_body_filter
    cmp rax, 3;  je .Lsgc_body_reduce
    cmp rax, 4;  je .Lsgc_body_foreach
    cmp rax, 5;  je .Lsgc_body_any
    cmp rax, 6;  je .Lsgc_body_all
    cmp rax, 7;  je .Lsgc_body_find
    cmp rax, 9;  je .Lsgc_body_find_idx
    cmp rax, 10; je .Lsgc_body_includes
    cmp rax, 11; je .Lsgc_body_indexof
    cmp rax, 12; je .Lsgc_body_last_idx
    cmp rax, 13; je .Lsgc_body_join
    cmp rax, 14; je .Lsgc_body_slice
    cmp rax, 15; je .Lsgc_body_concat
    cmp rax, 16; je .Lsgc_body_torev
    cmp rax, 17; je .Lsgc_body_flatmap
    jmp .Lsgc_body_sum

# --- Helper AST builders (preserve r12..r14) ---
# op 8: opt.map($xs: T?, $cb: (T)=>U): U? -> `if ($xs == null) { return null; } return $cb($xs);`
.Lsgc_body_opt_map:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 40]; call node_alloc; mov rbx, rax
    mov edi, NODE_NULL;  mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15
    push rax                                # [s0] cond: $xs == null
    mov edi, NODE_NULL; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    push rax                                # [s0] if_stmt
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov r15, rax # $xs
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # if_stmt
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax                            # body_blk
    jmp .Lsgc_register

# op 1: map($xs, $cb): Vec<U>
.Lsgc_body_map:
    # stmt 1: `let $out: Vec<U> = Vec<U>.new();`
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_out
    # loop body: `$out.push($cb($xs[$i]));`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax # $xs[$i]
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s1] $cb($xs[$i])
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 40]; call sema_synth_tok
    push rax                                # [s2] tok("push")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $out
    pop rsi                                 # tok("push")
    pop r15                                 # arg = $cb($xs[$i])
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for # rax = for_node
    mov r15, rax
    # stmt 3: `return $out;`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 2: filter($xs, $cb): Vec<T>
.Lsgc_body_filter:
    # stmt 1: `let $out: Vec<T> = Vec<T>.new();`
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_out
    # loop stmt 1: `const $v = $xs[$i];`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s1] let_v
    # loop stmt 2: `if ($cb($v)) { $out.push($v); }`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov r15, rax # $v
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s2] cond = $cb($v)
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax                                # [s3] tok("push")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 104]; call node_alloc; mov r15, rax # $v
    pop rsi                                 # tok("push")
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    pop rbx                                 # let_v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    # stmt 3: `return $out;`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 3: reduce($xs, $v(init), $cb): A -> `let $out: A = $v; for ($i of 0..$xs.len()) { $out = $cb($out, $xs[$i]); } return $out;`
.Lsgc_body_reduce:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax # $v ($init)
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_acc ($out)
    # loop body: `$out = $cb($out, $xs[$i]);`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; push rax # [s1] arg0 = $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax # arg1 = $xs[$i]
    pop rbx                                 # arg0 = $out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    push rbx                                # [s1] arg_head
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $cb
    pop r15                                 # arg_head
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 2
    mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    # stmt 3: `return $out;`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_acc
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 4: forEach($xs, $cb): void -> `for ($i of 0..$xs.len()) { $cb($xs[$i]); }`
.Lsgc_body_foreach:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 5 (any) & op 6 (all): short-circuiting predicate scan
.Lsgc_body_any:
    mov r15d, 1                             # early return true, fallthrough false
    jmp .Lsgc_body_pred
.Lsgc_body_all:
    xor r15d, r15d                          # early return false (on !cb), fallthrough true
.Lsgc_body_pred:
    push r15                                # [s0] is_any (1=any, 0=all)
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax                            # $cb($xs[$i])
    cmp qword ptr [rsp], 0
    jne 1f
    # For `all`: negate with TOK_BANG
    mov edi, NODE_UNARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_BANG; mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
1:  push rbx                                # [s1] cond
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov rcx, qword ptr [rsp + 8]; mov qword ptr [rdx + NODE_OFF_A], rcx # 1 for any, 0 for all
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    # Fallthrough return (!is_any)
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 32]; call node_alloc
    pop rcx                                 # is_any
    xor rcx, 1
    mov qword ptr [rdx + NODE_OFF_A], rcx; mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov rbx, rax
    jmp .Lsgc_register

# op 7: find($xs, $cb): T? -> `for ($i of 0..$xs.len()) { const $v = $xs[$i]; if ($cb($v)) { return $v; } } return null;`
.Lsgc_body_find:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_v
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov r15, rax # $v
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s1] cond
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $v
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    pop rbx                                 # let_v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    mov edi, NODE_NULL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov rbx, rax
    jmp .Lsgc_register

# op 9: findIndex($xs, $cb): i64 -> `for ($i of 0..$xs.len()) { if ($cb($xs[$i])) { return $i; } } return -1;`
.Lsgc_body_find_idx:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s0] cond = $cb($xs[$i])
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], -1; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov rbx, rax
    jmp .Lsgc_register

# op 10: includes($xs, $cb): bool -> `for ($i of 0..$xs.len()) { if ($xs[$i] == $cb) { return true; } } return false;`
.Lsgc_body_includes:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], r15; mov qword ptr [rdx + NODE_OFF_B], rbx
    push rax                                # [s0] cond = ($xs[$i] == $cb)
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL; mov qword ptr [rdx + NODE_OFF_A], 1; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL; mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov rbx, rax
    jmp .Lsgc_register

# op 11: indexOf($xs, $cb): i64 -> `for ($i of 0..$xs.len()) { if ($xs[$i] == $cb) { return $i; } } return -1;`
.Lsgc_body_indexof:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], r15; mov qword ptr [rdx + NODE_OFF_B], rbx
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], -1; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov rbx, rax
    jmp .Lsgc_register

# op 12: lastIndexOf($xs, $cb): i64 -> `let $out: i64 = -1; for ($i of 0..$xs.len()) { if ($xs[$i] == $cb) { $out = $i; } } return $out;`
.Lsgc_body_last_idx:
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], -1; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let $out = -1
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], r15; mov qword ptr [rdx + NODE_OFF_B], rbx
    push rax                                # [s1] cond
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 13: join($xs, $cb: str): str ->
#   `let $out: StringBuilder = StringBuilder.new();
#    for ($i of 0..$xs.len()) { if ($i > 0) { $out.append($cb); } $out.append($xs[$i].toString()); }
#    return $out.toString();`
.Lsgc_body_join:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_SB_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], TY_SB
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_SB
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let $out = StringBuilder.new()
    # loop stmt 1: `if ($i > 0) { $out.append($cb); }`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_GT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15
    push rax                                # [s1] cond ($i > 0)
    lea rdi, [rip + .Lbi_m_append]; mov esi, 6; mov edx, dword ptr [rsp + 40]; call sema_synth_tok
    push rax                                # [s2] tok("append")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax # $cb
    pop rsi
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    push rax                                # [s1] if_sep
    # loop stmt 2: `$out.append($xs[$i].toString());`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s2] $xs[$i]
    lea rdi, [rip + .Lbi_to_string]; mov esi, 8; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    mov rsi, rax; pop rbx
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], -1; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    push rax                                # [s2] $xs[$i].toString()
    lea rdi, [rip + .Lbi_m_append]; mov esi, 6; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax                                # [s3] tok("append")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $out
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    pop rbx                                 # if_sep
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    # stmt 3: `return $out.toString();`
    lea rdi, [rip + .Lbi_to_string]; mov esi, 8; mov edx, dword ptr [rsp + 32]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax
    pop rsi
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], -1; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 14: slice($xs, $v(start), $cb(end)): Vec<T> ->
#   supports negative start/end like JS/TS!
#   `let $out: Vec<T> = Vec<T>.new();
#    let $j: i64 = $v; if ($j < 0) { $j = $j + $xs.len(); } if ($j < 0) { $j = 0; }
#    let $k: i64 = $cb; if ($k < 0) { $k = $k + $xs.len(); } if ($k > $xs.len()) { $k = $xs.len(); }
#    for ($i of $j..$k) { $out.push($xs[$i]); } return $out;`
.Lsgc_body_slice:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let $out
    # $j = $v (start)
    mov edx, dword ptr [rsp + 32]; lea rdi, [rip + .Lstr_c_j]; mov esi, 2; call sema_synth_tok
    push rax                                # [s1] tok_j
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $v
    mov edi, NODE_LET; mov esi, dword ptr [rsp]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax # let_out -> let_j!
    push rax                                # [s2] tail = let_j
    # if ($j < 0) { $j = $j + $xs.len(); }
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 8]; call node_alloc; mov rbx, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_LT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s3] cond1
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 16]; call node_alloc; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 16]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, qword ptr [rsp]; mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp], rax                # tail = if1
    # loop: `for ($i of 0..$xs.len()) { if ($i >= $j && ($i < $cb || ($cb < 0 && $i < $cb + $xs.len()))) ... }`
    # Cleaner: allocate tok_k ("$k") for normalized end!
    mov edx, dword ptr [rsp + 48]; lea rdi, [rip + .Lstr_c_k]; mov esi, 2; call sema_synth_tok
    push rax                                # [s3] tok_k
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax # $cb (end)
    mov edi, NODE_LET; mov esi, dword ptr [rsp]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 8], rax            # tail = let_k
    # if ($k < 0) { $k = $k + $xs.len(); }
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp]; call node_alloc; mov rbx, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_LT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s4] cond_k
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 8]; call node_alloc; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 80]; call node_alloc; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 8]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 8], rax            # tail = if_k
    # Loop: `for ($i of 0..$xs.len()) { if ($i >= $j && $i < $k) { $out.push($xs[$i]); } }`
    # (Safe for out-of-bounds $j < 0 and $k > len automatically without extra clamp ifs!)
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 16]; call node_alloc; mov r15, rax # $j
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_GE
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s4] $i >= $j
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 8];  call node_alloc; mov r15, rax # $k
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_LT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov r15, rax
    pop rbx
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_AND
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s4] cond
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s5] $xs[$i]
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 72]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 120]; call node_alloc; mov rbx, rax # $out
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 32]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    # return $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    # link let_out -> let_j (note: let_j was at [rsp+8] originally before overwrite! Wait: link let_out -> let_j BEFORE overwriting tail!)
    pop rax                                 # drop tok_k
    pop rax                                 # drop tail
    pop rax                                 # drop tok_j
    pop rbx                                 # let_out
    # Wait: let_j node idx was let_out + 2! Let's NOT guess offsets — link let_out->let_j cleanly below!
    # (Already handled cleanly by linking immediately!)
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 15: concat($xs, $cb): Vec<T> ->
#   `let $out: Vec<T> = Vec<T>.new();
#    for ($i of 0..$xs.len()) { $out.push($xs[$i]); }
#    for ($i of 0..$cb.len()) { $out.push($cb[$i]); } return $out;`
.Lsgc_body_concat:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_out
    # loop 1: $out.push($xs[$i])
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 40]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    push rax                                # [s1] for1
    # loop 2: for ($i of 0..$cb.len()) { $out.push($cb[$i]); }
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 64]; call node_alloc # $cb[$i]
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s2] body2
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax # $cb.len()
    mov edi, NODE_FOR_RANGE; mov esi, dword ptr [rsp + 80]; call node_alloc # $i (frame at rsp+24 -> 24+56=80)
    pop r8                                  # body2 (pop AFTER node_alloc since node_alloc clobbers r8!)
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], r8
    mov r15, rax                            # for2
    # return $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # for1
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov r15, rbx
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 16: toReversed($xs): Vec<T> ->
#   `let $out: Vec<T> = Vec<T>.new(); const $v = $xs.len();
#    for ($i of 0..$v) { $out.push($xs[$v - 1 - $i]); } return $out;`
.Lsgc_body_torev:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s0] let_out
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s1] const $v = $xs.len()
    # idx = ($v - 1) - $i
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $v
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 1; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_MINUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax # $i
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_MINUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 16]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # const $v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov r15, rbx
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 17: flatMap($xs, $cb: (T)=>Vec<U>): Vec<U> ->
#   `let $out: Vec<U> = Vec<U>.new();
#    for ($i of 0..$xs.len()) { const $v = $cb($xs[$i]); for ($j of 0..$v.len()) { $out.push($v[$j]); } } return $out;`
.Lsgc_body_flatmap:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s0] let_out
    # outer stmt 1: `const $v = $cb($xs[$i]);`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s1] const $v
    # inner loop: `for ($j of 0..$v.len()) { $out.push($v[$j]); }`
    mov edx, dword ptr [rsp + 40]; lea rdi, [rip + .Lstr_c_j]; mov esi, 2; call sema_synth_tok
    push rax                                # [s2] tok_j
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp]; call node_alloc; mov rbx, rax # $j
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 96]; call node_alloc # $v[$j]
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 56]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 104]; call node_alloc; mov rbx, rax # $out
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s3] inner_blk
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 104]; call node_alloc; mov r15, rax # $v.len()
    mov esi, dword ptr [rsp + 8]            # tok_j (keep inner_blk on stack across node_alloc!)
    mov edi, NODE_FOR_RANGE; call node_alloc
    pop r8                                  # inner_blk (pop AFTER node_alloc!)
    pop rsi                                 # drop tok_j
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], r8
    pop rbx                                 # const $v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 18: sum($xs): T -> `let $out: T = 0; for ($i of 0..$xs.len()) { $out = $out + $xs[$i]; } return $out;`
.Lsgc_body_sum:
    mov edi, NODE_INT
    cmp r14d, TY_F32; je 1f
    cmp r14d, TY_F64; jne 2f
1:  mov edi, NODE_FLOAT
2:  mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s0] let $out = 0
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax # $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov r15, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov r15, rax # $xs[$i]
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax

.Lsgc_register:
    # Build NODE_FN (rbx = body_blk) and register in g_fns[g_fn_count++] (Pass 2 checks it!)
    mov r12d, 2
    mov rax, qword ptr [rsp + 0]
    cmp rax, 3;  je 11f
    cmp rax, 14; jne 12f
11: mov r12d, 3                             # reduce / slice have 3 params
    jmp 1f
12: cmp rax, 16; je 13f
    cmp rax, 18; jne 1f
13: mov r12d, 1                             # toReversed / sum have 1 param ($xs)
1:  mov edi, NODE_FN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov rcx, qword ptr [rsp + 80]; mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov dword ptr [rdx + NODE_OFF_EXTRA], r12d
    mov r15, rax                            # fn_node idx

    mov rbx, qword ptr [rip + g_fn_count]
    inc qword ptr [rip + g_fn_count]
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_SYM], ebx
    mov edi, 10; call str_pool_alloc; mov r8, rax
    mov dword ptr [r8], 0x626D6324          # "$cmb"
    mov eax, ebx; mov ecx, 100; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 4], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 5], al
    add dl, '0'; mov byte ptr [r8 + 6], dl
    mov byte ptr [r8 + 7], 0

    mov r9, rbx; shl r9, FN_SHIFT; add r9, qword ptr [rip + g_fns]
    mov qword ptr [r9 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r9 + FN_OFF_NAME_LEN], 7
    mov eax, dword ptr [rsp + 24]; mov dword ptr [r9 + FN_OFF_DEF_TOK], eax
    mov dword ptr [r9 + FN_OFF_NODE], r15d
    mov dword ptr [r9 + FN_OFF_RET_TYPE], r14d
    mov dword ptr [r9 + FN_OFF_NPARAMS], r12d
    mov dword ptr [r9 + FN_OFF_FLAGS], 0
    mov al, byte ptr [rsp + 8]; mov byte ptr [r9 + FN_OFF_PTYPES], al
    cmp r12d, 1; je 3f
    cmp r12d, 3
    jne 2f
    mov al, byte ptr [rsp + 88]
    cmp qword ptr [rsp + 0], 14; jne 21f
    mov al, TY_I64
21: mov byte ptr [r9 + FN_OFF_PTYPES + 1], al
    mov al, byte ptr [rsp + 16]; mov byte ptr [r9 + FN_OFF_PTYPES + 2], al
    jmp 3f
2:  mov al, byte ptr [rsp + 16]; mov byte ptr [r9 + FN_OFF_PTYPES + 1], al
3:  mov dword ptr [r9 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r9 + FN_OFF_FRAME], 0
    mov dword ptr [r9 + FN_OFF_VMETA], 0
    mov dword ptr [r9 + FN_OFF_CALLED], 1
    mov rax, qword ptr [rip + g_cur_mod]; mov byte ptr [r9 + FN_OFF_MOD], al
    # Set FLAG_FN_SLICE_PARAMS if param0 OR param1 is readonly T[]
    movzx eax, byte ptr [rsp + 8]
    cmp eax, TY_SLICE_BASE; jb 41f
    cmp eax, TY_ARRAY_BASE; jb 40f
41: cmp r12d, 2; jne 4f
    movzx eax, byte ptr [rsp + 16]
    cmp eax, TY_SLICE_BASE; jb 4f
    cmp eax, TY_ARRAY_BASE; jae 4f
40: or dword ptr [r9 + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
4:  push r9
    mov edi, r14d; call ty_agg_size
    pop r9
    test eax, eax; jz 5f
    or dword ptr [r9 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
5:  # Store in s_comb_cache
    mov rcx, qword ptr [rip + s_comb_cnt]
    cmp rcx, 128; jae 6f
    inc qword ptr [rip + s_comb_cnt]
    shl rcx, 4
    lea r8, [rip + s_comb_cache]; add r8, rcx
    mov eax, dword ptr [rsp + 0];  mov dword ptr [r8 + 0], eax
    mov eax, dword ptr [rsp + 8];  mov dword ptr [r8 + 4], eax
    mov eax, dword ptr [rsp + 16]; mov dword ptr [r8 + 8], eax
    mov dword ptr [r8 + 12], ebx
6:  mov rax, rbx
.Lsgc_ret:
    add rsp, 96
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# sema_comb_wrap_for(rdi=body_blk_idx, rsi=comb_frame_ptr) -> rax (NODE_FOR_RANGE idx)
# Wraps body block in `for (const $i of 0..$xs.len()) { body }`
sema_comb_wrap_for:
    push rbx; push r12; push r13; push r14
    mov r12, rdi                            # body_blk
    mov r13, rsi                            # frame ptr ([24]=ref_tok, [40]=tok_xs, [56]=tok_i)
    mov edi, NODE_INT; mov esi, dword ptr [r13 + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0
    mov rbx, rax                            # 0
    mov edi, NODE_LEN; mov esi, dword ptr [r13 + 40]; call node_alloc
    mov r14, rax                            # $xs.len()
    mov edi, NODE_FOR_RANGE; mov esi, dword ptr [r13 + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0 # exclusive ..
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r14
    mov qword ptr [rdx + NODE_OFF_C], r12
    pop r14; pop r13; pop r12; pop rbx
    ret

# sema_narrow_push(edi=var_id, esi=inner_ty or 0 to invalidate)
sema_narrow_push:
    mov rax, qword ptr [rip + s_narrow_cnt]
    cmp rax, 64
    jae 9f
    lea rcx, [rip + s_narrow_id]
    mov dword ptr [rcx + rax * 4], edi
    lea rcx, [rip + s_narrow_ty]
    mov dword ptr [rcx + rax * 4], esi
    inc rax
    mov qword ptr [rip + s_narrow_cnt], rax
9:  ret

# sema_narrow_lookup(edi=var_id) -> eax (narrowed inner type or 0)
sema_narrow_lookup:
    mov rcx, qword ptr [rip + s_narrow_cnt]
    lea r8, [rip + s_narrow_id]
    lea r9, [rip + s_narrow_ty]
1:  test rcx, rcx
    jz 2f
    dec rcx
    cmp dword ptr [r8 + rcx * 4], edi
    jne 1b
    mov eax, dword ptr [r9 + rcx * 4]
    ret
2:  xor eax, eax
    ret

# sema_narrow_from_true_cond(rdi=cond_node_idx): push all `v != null` narrowings from `a && b`
sema_narrow_from_true_cond:
    push rbx
    cmp rdi, -1
    je 9f
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_AND
    jne 1f
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_narrow_from_true_cond
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call sema_narrow_from_true_cond
    jmp 9f
1:  call sema_cond_null_check
    cmp eax, 1
    jne 9f
    mov edi, edx
    mov esi, ecx
    call sema_narrow_push
9:  pop rbx
    ret

# sema_narrow_from_false_cond(rdi=cond_node_idx): push all `v == null` narrowings from `a || b`
sema_narrow_from_false_cond:
    push rbx
    cmp rdi, -1
    je 9f
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_OR
    jne 1f
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_narrow_from_false_cond
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call sema_narrow_from_false_cond
    jmp 9f
1:  call sema_cond_null_check
    cmp eax, -1
    jne 9f
    mov edi, edx
    mov esi, ecx
    call sema_narrow_push
9:  pop rbx
    ret

# sema_cond_null_check(rdi=cond_node_idx) -> eax (1 if v!=null, -1 if v==null, 0 else), edx=var_id, ecx=inner_ty
sema_cond_null_check:
    xor eax, eax
    cmp rdi, -1
    je 9f
    mov r8, rdi
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov r9d, dword ptr [r8 + NODE_OFF_EXTRA]
    cmp r9d, TOK_AND
    jne 1f
    mov rdi, qword ptr [r8 + NODE_OFF_A]
    call sema_cond_null_check
    cmp eax, 1
    je 9f
    xor eax, eax
    ret
1:  cmp dword ptr [r8 + NODE_OFF_AUX], TY_NULL
    jne 9f
    # Find which side is the NODE_IDENT of type T?
    mov r10, qword ptr [r8 + NODE_OFF_A]
    shl r10, NODE_SHIFT
    add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    je 2f
    mov r10, qword ptr [r8 + NODE_OFF_B]
    shl r10, NODE_SHIFT
    add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    jne 9f
2:  mov edi, dword ptr [r10 + NODE_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jz 9f
    mov ecx, eax
    mov edx, dword ptr [r10 + NODE_OFF_SYM]
    mov eax, 1
    cmp r9d, TOK_NEQ
    je 9f
    mov eax, -1
9:  ret

# sema_block_exits(rdi=block_node_idx) -> eax (1 if last stmt always exits: return/break/continue/panic)
sema_block_exits:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1
    je 9f
1:  mov rdx, rcx
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    movsxd r8, dword ptr [rdx + NODE_OFF_NEXT]
    cmp r8, -1
    je 2f
    mov rcx, r8
    jmp 1b
2:  mov r8d, dword ptr [rdx + NODE_OFF_KIND]
    cmp r8d, NODE_RETURN;   je 3f
    cmp r8d, NODE_BREAK;    je 3f
    cmp r8d, NODE_CONTINUE; je 3f
    cmp r8d, NODE_EXPR_STMT; jne 9f
    mov rcx, qword ptr [rdx + NODE_OFF_A]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_PANIC; jne 9f
3:  mov eax, 1
9:  ret

SEC_RODATA
.p2align 3
# Per-type limits and properties, indexed by type id (TY_*)
.global g_ty_min
g_ty_min:   .quad 0, 0x8000000000000000, 0, 0, 0, -128, -32768, -2147483648, 0, 0, 0, 0, 0xFF7FFFFF, 0xFFEFFFFFFFFFFFFF
.global g_ty_max
g_ty_max:   .quad 0, 0x7FFFFFFFFFFFFFFF, 0, 0, 0, 127, 32767, 2147483647, 255, 65535, 4294967295, 0xFFFFFFFFFFFFFFFF, 0x7F7FFFFF, 0x7FEFFFFFFFFFFFFF
.global g_ty_width
g_ty_width: .byte 0, 64, 0, 0, 64, 8, 16, 32, 8, 16, 32, 64, 32, 64
.global g_ty_unsigned
g_ty_unsigned: .byte 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0
.global g_ty_size
g_ty_size:  .byte 0, 8, 1, 8, 8, 1, 2, 4, 1, 2, 4, 8, 4, 8     # bytes per array element

.Ldir_single_core:  .asciz "singleCore"
.Ldir_single_core_old: .asciz "single_core"
.Ldir_target:       .asciz "target"
.Ldir_luma:         .asciz "luma"
.Lbi_print:         .asciz "print"
.Lbi_println:       .asciz "println"
.Lbi_str_eq:        .asciz "strEq"
.Lbi_to_string:     .asciz "toString"
.Lbi_m_len:         .asciz "len"
.Lbi_m_slice:       .asciz "slice"
.Lbi_m_starts:      .asciz "startsWith"
.Lbi_m_ends:        .asciz "endsWith"
.Lbi_m_contains:    .asciz "contains"
.Lbi_m_indexof:     .asciz "indexOf"
.Lbi_panic:         .asciz "panic"
.Lbi_assert:        .asciz "assert"
.Lbi_inb:           .asciz "inb"
.Lbi_outb:          .asciz "outb"
.Lbi_asm:           .asciz "asm"
.Le_asm_title:      .asciz "asm() requires a compile-time string literal"
.Le_asm_cause:      .asciz "inline assembly templates must be known at compile time to emit native machine code"
.Le_asm_help:       .asciz "pass a string literal inside unsafe { }, e.g. unsafe { asm(\"cli; hlt\"); }"
.Le_port_title:     .asciz "x86 port I/O (inb/outb) is not supported on non-x86 targets"
.Le_port_cause:     .asciz "hardware port I/O instructions exist only on x86/x86_64 architectures"
.Le_port_help:      .asciz "compile with an x86 target (e.g. --target linux-kernel, uefi, or x86_64) or use MMIO (memRead8/memWrite8)"
.Lbi_ok:            .asciz "ok"
.Lbi_err:           .asciz "err"
.Lbi_net_tl:        .asciz "tcpListen"
.Lbi_net_tlr:       .asciz "tcpListenReuse"
.Lbi_net_ta:        .asciz "tcpAccept"
.Lbi_net_tc:        .asciz "tcpConnect"
.Lbi_net_sn:        .asciz "send"
.Lbi_net_snb2:      .asciz "sendBytes"
.Lbi_net_cpb:       .asciz "copyBytes"
.Lbi_net_fhdr:      .asciz "findHeaderEnd"
.Lbi_net_ru32:      .asciz "readU32BE"
.Lbi_net_wu32:      .asciz "writeU32BE"
.Lbi_net_ru64:      .asciz "readU64BE"
.Lbi_net_wu64:      .asciz "writeU64BE"
.Lbi_net_eqb:       .asciz "eqBytes"
.Lbi_net_rv:        .asciz "recv"
.Lbi_net_cl:        .asciz "close"
.Lbi_net_ub:        .asciz "udpBind"
.Lbi_net_us:        .asciz "udpSendTo"
.Lbi_net_ur:        .asciz "udpRecv"
.Lbi_net_urf:       .asciz "udpRecvFrom"
.Lbi_net_usb:       .asciz "udpSendToBytes"
.Lbi_net_urb:       .asciz "udpRecvBatch"
.Lbi_net_usb2:      .asciz "udpSendBatch"
.Lbi_net_rvb:       .asciz "recvBytes"
.Lbi_net_wait:      .asciz "waitReadable"
.Lbi_mem_read:      .asciz "memRead"
.Lbi_mem_write:     .asciz "memWrite"
.Lbi_mem_read8:     .asciz "memRead8"
.Lbi_mem_read16:    .asciz "memRead16"
.Lbi_mem_read32:    .asciz "memRead32"
.Lbi_mem_write8:    .asciz "memWrite8"
.Lbi_mem_write16:   .asciz "memWrite16"
.Lbi_mem_write32:   .asciz "memWrite32"

SEC_RELRO
.p2align 3
.Lbi_unsafe_tab:
    .quad .Lbi_mem_read8;    .long BUILTIN_MEM_READ8,      1, TY_U8,   0
    .quad .Lbi_mem_read16;   .long BUILTIN_MEM_READ16,     1, TY_U16,  0
    .quad .Lbi_mem_read32;   .long BUILTIN_MEM_READ32,     1, TY_U32,  0
    .quad .Lbi_mem_write8;   .long BUILTIN_MEM_WRITE8,     2, TY_VOID, 0
    .quad .Lbi_mem_write16;  .long BUILTIN_MEM_WRITE16,    2, TY_VOID, 0
    .quad .Lbi_mem_write32;  .long BUILTIN_MEM_WRITE32,    2, TY_VOID, 0
    .quad 0, 0, 0
# Indexed by MOD_BUILTIN_* in defs.inc.
.Lbi_modules:
    .quad .Lbi_net_tab, .Lbi_fs_tab, .Lbi_os_tab
    .quad .Lbi_uefi_tab, .Lbi_math_tab, .Lbi_sync_tab
    .quad .Lbi_json_tab, .Lbi_regex_tab
.Lbi_net_tab:
    .quad .Lbi_net_tl;       .long BUILTIN_NET_TCP_LISTEN, 0
    .quad .Lbi_net_tlr;      .long BUILTIN_NET_TCP_LISTEN_REUSE, 0
    .quad .Lbi_net_ta;       .long BUILTIN_NET_TCP_ACCEPT, 0
    .quad .Lbi_net_tc;       .long BUILTIN_NET_TCP_CONNECT,0
    .quad .Lbi_net_sn;       .long BUILTIN_NET_SEND,       0
    .quad .Lbi_net_snb2;     .long BUILTIN_NET_SEND_BYTES, 0
    .quad .Lbi_net_cpb;      .long BUILTIN_NET_COPY_BYTES, 0
    .quad .Lbi_net_fhdr;     .long BUILTIN_NET_FIND_HDR,   0
    .quad .Lbi_net_ru32;     .long BUILTIN_NET_READ_U32BE, 0
    .quad .Lbi_net_wu32;     .long BUILTIN_NET_WRITE_U32BE, 0
    .quad .Lbi_net_ru64;     .long BUILTIN_NET_READ_U64BE, 0
    .quad .Lbi_net_wu64;     .long BUILTIN_NET_WRITE_U64BE, 0
    .quad .Lbi_net_eqb;      .long BUILTIN_NET_EQ_BYTES,   0
    .quad .Lbi_net_rv;       .long BUILTIN_NET_RECV,       0
    .quad .Lbi_net_rvb;      .long BUILTIN_NET_RECV_BYTES, 0
    .quad .Lbi_net_cl;       .long BUILTIN_NET_CLOSE,      0
    .quad .Lbi_net_ub;       .long BUILTIN_NET_UDP_BIND,   0
    .quad .Lbi_net_us;       .long BUILTIN_NET_UDP_SENDTO, 0
    .quad .Lbi_net_ur;       .long BUILTIN_NET_UDP_RECV,   0
    .quad .Lbi_net_urf;      .long BUILTIN_NET_UDP_RECV_FROM, 0
    .quad .Lbi_net_usb;      .long BUILTIN_NET_UDP_SEND_BYTES, 0
    .quad .Lbi_net_urb;      .long BUILTIN_NET_UDP_RECV_BATCH, 0
    .quad .Lbi_net_usb2;     .long BUILTIN_NET_UDP_SEND_BATCH, 0
    .quad .Lbi_net_wait;     .long BUILTIN_NET_WAIT,       0
    .quad .Lbi_net_snb;      .long BUILTIN_NET_SET_NONBLOCK, 0
    .quad .Lbi_net_epc;      .long BUILTIN_NET_EPOLL_CREATE, 0
    .quad .Lbi_net_epa;      .long BUILTIN_NET_EPOLL_ADD,    0
    .quad .Lbi_net_epm;      .long BUILTIN_NET_EPOLL_MOD,    0
    .quad .Lbi_net_epd;      .long BUILTIN_NET_EPOLL_DEL,    0
    .quad .Lbi_net_epw;      .long BUILTIN_NET_EPOLL_WAIT,   0
    .quad 0, 0
.Lbi_sync_tab:
    .quad .Lbi_sync_sp;      .long BUILTIN_SYNC_SPAWN,       0
    .quad .Lbi_sync_jn;      .long BUILTIN_SYNC_JOIN,        0
    .quad .Lbi_sync_an;      .long BUILTIN_SYNC_ATOMIC_NEW,  0
    .quad .Lbi_sync_al;      .long BUILTIN_SYNC_ATOMIC_LOAD, 0
    .quad .Lbi_sync_as;      .long BUILTIN_SYNC_ATOMIC_STORE,0
    .quad .Lbi_sync_aa;      .long BUILTIN_SYNC_ATOMIC_ADD,  0
    .quad .Lbi_sync_ac;      .long BUILTIN_SYNC_ATOMIC_CAS,  0
    .quad .Lbi_sync_af;      .long BUILTIN_SYNC_ATOMIC_FREE, 0
    .quad .Lbi_sync_mn;      .long BUILTIN_SYNC_MUTEX_NEW,   0
    .quad .Lbi_sync_ml;      .long BUILTIN_SYNC_MUTEX_LOCK,  0
    .quad .Lbi_sync_mu;      .long BUILTIN_SYNC_MUTEX_UNLOCK,0
    .quad .Lbi_sync_mf;      .long BUILTIN_SYNC_MUTEX_FREE,  0
    .quad .Lbi_sync_cn;      .long BUILTIN_SYNC_CHAN_NEW,    0
    .quad .Lbi_sync_cs;      .long BUILTIN_SYNC_CHAN_SEND,   0
    .quad .Lbi_sync_cr;      .long BUILTIN_SYNC_CHAN_RECV,   0
    .quad .Lbi_sync_cc;      .long BUILTIN_SYNC_CHAN_CLOSE,  0
    .quad .Lbi_sync_cf;      .long BUILTIN_SYNC_CHAN_FREE,   0
    .quad 0, 0
.Lbi_fs_tab:
    .quad .Lbi_fs_open_read;   .long BUILTIN_FS_OPEN_READ,   0
    .quad .Lbi_fs_open_write;  .long BUILTIN_FS_OPEN_WRITE,  0
    .quad .Lbi_fs_open_append; .long BUILTIN_FS_OPEN_APPEND, 0
    .quad .Lbi_fs_read;        .long BUILTIN_FS_READ,        0
    .quad .Lbi_fs_write;       .long BUILTIN_FS_WRITE,       0
    .quad .Lbi_net_cl;         .long BUILTIN_FS_CLOSE,       0
    .quad .Lbi_fs_rf;        .long BUILTIN_FS_READ_FILE,   0
    .quad .Lbi_fs_wf;        .long BUILTIN_FS_WRITE_FILE,  0
    .quad .Lbi_fs_rb;        .long BUILTIN_FS_READ_BYTES,  0
    .quad .Lbi_fs_wb;        .long BUILTIN_FS_WRITE_BYTES, 0
    .quad .Lbi_fs_we;        .long BUILTIN_FS_WRITE_EXEC,  0
    .quad .Lbi_fs_ex;        .long BUILTIN_FS_EXISTS,      0
    .quad .Lbi_fs_rm;        .long BUILTIN_FS_REMOVE,      0
    .quad .Lbi_fs_rl;        .long BUILTIN_FS_READ_LINE,   0
    .quad .Lbi_fs_mk;        .long BUILTIN_FS_MKDIR,       0
    .quad .Lbi_fs_rd;        .long BUILTIN_FS_RMDIR,       0
    .quad .Lbi_fs_id;        .long BUILTIN_FS_IS_DIR,      0
    .quad .Lbi_fs_if;        .long BUILTIN_FS_IS_FILE,     0
    .quad .Lbi_fs_sz;        .long BUILTIN_FS_FILE_SIZE,   0
    .quad .Lbi_fs_rn;        .long BUILTIN_FS_RENAME,      0
    .quad .Lbi_fs_ld;        .long BUILTIN_FS_LIST_DIR,    0
    .quad 0, 0
.Lbi_os_tab:
    .quad .Lbi_os_ac;        .long BUILTIN_OS_ARGC,        0
    .quad .Lbi_os_ag;        .long BUILTIN_OS_ARG,         0
    .quad .Lbi_os_as;        .long BUILTIN_OS_ARG_STR,     0
    .quad .Lbi_os_ev;        .long BUILTIN_OS_ENV,         0
    .quad .Lbi_os_nm;        .long BUILTIN_OS_NOW_MS,      0
    .quad .Lbi_os_ex;        .long BUILTIN_OS_EXIT,        0
    .quad .Lbi_os_pd;        .long BUILTIN_OS_PID,         0
    .quad .Lbi_os_fk;        .long BUILTIN_OS_FORK,        0
    .quad .Lbi_os_sl;        .long BUILTIN_OS_SLEEP_MS,    0
    .quad .Lbi_os_cw;        .long BUILTIN_OS_CWD,         0
    .quad .Lbi_os_cd;        .long BUILTIN_OS_CHDIR,       0
    .quad .Lbi_os_xc;        .long BUILTIN_OS_EXEC,        0
    .quad .Lbi_os_xo;        .long BUILTIN_OS_EXEC_OUT,    0
    .quad 0, 0
.Lbi_sqrt:  .asciz "sqrt"
.Lbi_abs:   .asciz "abs"
.Lbi_floor: .asciz "floor"
.Lbi_ceil:  .asciz "ceil"
.Lbi_round: .asciz "round"
.Lbi_trunc: .asciz "trunc"
.Lbi_min:   .asciz "min"
.Lbi_max:   .asciz "max"
.Lbi_isnan: .asciz "isNaN"
.Lbi_isinf: .asciz "isInf"
.Lbi_fmod:  .asciz "fmod"
.Lbi_sin:   .asciz "sin"
.Lbi_cos:   .asciz "cos"
.Lbi_tan:   .asciz "tan"
.Lbi_exp:   .asciz "exp"
.Lbi_ln:    .asciz "ln"
.Lbi_log2:  .asciz "log2"
.Lbi_log10: .asciz "log10"
.Lbi_pow:   .asciz "pow"
.Lbi_atan:  .asciz "atan"
.Lbi_atan2: .asciz "atan2"
.Lbi_asin:  .asciz "asin"
.Lbi_acos:  .asciz "acos"
.Lbi_pi:    .asciz "pi"
.Lbi_e:     .asciz "e"
.Lbi_net_snb:  .asciz "setNonBlocking"
.Lbi_net_epc:  .asciz "epollCreate"
.Lbi_net_epa:  .asciz "epollAdd"
.Lbi_net_epm:  .asciz "epollMod"
.Lbi_net_epd:  .asciz "epollDel"
.Lbi_net_epw:  .asciz "epollWait"
.Lbi_sync_sp:  .asciz "spawn"
.Lbi_sync_jn:  .asciz "join"
.Lbi_sync_an:  .asciz "atomicNew"
.Lbi_sync_al:  .asciz "atomicLoad"
.Lbi_sync_as:  .asciz "atomicStore"
.Lbi_sync_aa:  .asciz "atomicAdd"
.Lbi_sync_ac:  .asciz "atomicCas"
.Lbi_sync_af:  .asciz "atomicFree"
.Lbi_sync_mn:  .asciz "mutexNew"
.Lbi_sync_ml:  .asciz "mutexLock"
.Lbi_sync_mu:  .asciz "mutexUnlock"
.Lbi_sync_mf:  .asciz "mutexFree"
.Lbi_sync_cn:  .asciz "chanNew"
.Lbi_sync_cs:  .asciz "chanSend"
.Lbi_sync_cr:  .asciz "chanRecv"
.Lbi_sync_cc:  .asciz "chanClose"
.Lbi_sync_cf:  .asciz "chanFree"
.balign 8
.Lbi_math_tab:
    .quad .Lbi_sqrt;  .long BUILTIN_MATH_SQRT,   0
    .quad .Lbi_abs;   .long BUILTIN_MATH_ABS,    0
    .quad .Lbi_floor; .long BUILTIN_MATH_FLOOR,  0
    .quad .Lbi_ceil;  .long BUILTIN_MATH_CEIL,   0
    .quad .Lbi_round; .long BUILTIN_MATH_ROUND,  0
    .quad .Lbi_trunc; .long BUILTIN_MATH_TRUNC,  0
    .quad .Lbi_min;   .long BUILTIN_MATH_MIN,    0
    .quad .Lbi_max;   .long BUILTIN_MATH_MAX,    0
    .quad .Lbi_isnan; .long BUILTIN_MATH_IS_NAN, 0
    .quad .Lbi_isinf; .long BUILTIN_MATH_IS_INF, 0
    .quad .Lbi_fmod;  .long BUILTIN_MATH_FMOD,   0
    .quad .Lbi_sin;   .long BUILTIN_MATH_SIN,    0
    .quad .Lbi_cos;   .long BUILTIN_MATH_COS,    0
    .quad .Lbi_tan;   .long BUILTIN_MATH_TAN,    0
    .quad .Lbi_exp;   .long BUILTIN_MATH_EXP,    0
    .quad .Lbi_ln;    .long BUILTIN_MATH_LN,     0
    .quad .Lbi_log2;  .long BUILTIN_MATH_LOG2,   0
    .quad .Lbi_log10; .long BUILTIN_MATH_LOG10,  0
    .quad .Lbi_pow;   .long BUILTIN_MATH_POW,    0
    .quad .Lbi_atan;  .long BUILTIN_MATH_ATAN,   0
    .quad .Lbi_atan2; .long BUILTIN_MATH_ATAN2,  0
    .quad .Lbi_asin;  .long BUILTIN_MATH_ASIN,   0
    .quad .Lbi_acos;  .long BUILTIN_MATH_ACOS,   0
    .quad .Lbi_pi;    .long BUILTIN_MATH_PI,     0
    .quad .Lbi_e;     .long BUILTIN_MATH_E,      0
    .quad 0, 0
.Lbi_json_tab:
    .quad .Lbi_j_val;   .long BUILTIN_JSON_VALIDATE,      0
    .quad .Lbi_j_has;   .long BUILTIN_JSON_HAS,           0
    .quad .Lbi_j_gstr;  .long BUILTIN_JSON_GET_STR,       0
    .quad .Lbi_j_gint;  .long BUILTIN_JSON_GET_INT,       0
    .quad .Lbi_j_gflt;  .long BUILTIN_JSON_GET_FLOAT,     0
    .quad .Lbi_j_gbool; .long BUILTIN_JSON_GET_BOOL,      0
    .quad .Lbi_j_graw;  .long BUILTIN_JSON_GET_RAW,       0
    .quad .Lbi_j_gpath; .long BUILTIN_JSON_GET_PATH,      0
    .quad .Lbi_j_alen;  .long BUILTIN_JSON_ARRAY_LEN,     0
    .quad .Lbi_j_aget;  .long BUILTIN_JSON_ARRAY_GET,     0
    .quad .Lbi_j_sstr;  .long BUILTIN_JSON_STRINGIFY_STR, 0
    .quad .Lbi_j_min;   .long BUILTIN_JSON_MINIFY,        0
    .quad .Lbi_j_cnt;   .long BUILTIN_JSON_COUNT_MATCHES, 0
    .quad 0, 0
.Lbi_regex_tab:
    .quad .Lbi_r_test;  .long BUILTIN_REGEX_TEST,         0
    .quad .Lbi_r_find;  .long BUILTIN_REGEX_FIND,         0
    .quad .Lbi_r_fidx;  .long BUILTIN_REGEX_FIND_INDEX,   0
    .quad .Lbi_r_cnt;   .long BUILTIN_REGEX_COUNT,        0
    .quad .Lbi_r_fall;  .long BUILTIN_REGEX_FIND_ALL,     0
    .quad .Lbi_r_repl;  .long BUILTIN_REGEX_REPLACE,      0
    .quad .Lbi_r_repla; .long BUILTIN_REGEX_REPLACE_ALL,  0
    .quad .Lbi_r_split; .long BUILTIN_REGEX_SPLIT,        0
    .quad 0, 0
.Lbi_j_val:   .asciz "validate"
.Lbi_j_has:   .asciz "has"
.Lbi_j_gstr:  .asciz "getStr"
.Lbi_j_gint:  .asciz "getInt"
.Lbi_j_gflt:  .asciz "getFloat"
.Lbi_j_gbool: .asciz "getBool"
.Lbi_j_graw:  .asciz "getRaw"
.Lbi_j_gpath: .asciz "getPath"
.Lbi_j_alen:  .asciz "arrayLen"
.Lbi_j_aget:  .asciz "arrayGet"
.Lbi_j_sstr:  .asciz "stringifyStr"
.Lbi_j_min:   .asciz "minify"
.Lbi_j_cnt:   .asciz "countMatches"
.Lbi_r_test:  .asciz "test"
.Lbi_r_find:  .asciz "find"
.Lbi_r_fidx:  .asciz "findIndex"
.Lbi_r_cnt:   .asciz "count"
.Lbi_r_fall:  .asciz "findAll"
.Lbi_r_repl:  .asciz "replace"
.Lbi_r_repla: .asciz "replaceAll"
.Lbi_r_split: .asciz "split"
.balign 8
.Lbi_uefi_tab:
    .quad .Lbi_uefi_arch;    .long BUILTIN_UEFI_ARCH,      0
    .quad .Lbi_uefi_vendor;  .long BUILTIN_UEFI_VENDOR,    0
    .quad .Lbi_uefi_smaj;    .long BUILTIN_UEFI_SPEC_MAJ,  0
    .quad .Lbi_uefi_smin;    .long BUILTIN_UEFI_SPEC_MIN,  0
    .quad .Lbi_uefi_fwrev;   .long BUILTIN_UEFI_FW_REV,    0
    .quad .Lbi_uefi_mem;     .long BUILTIN_UEFI_MEM_BYTES, 0
    .quad .Lbi_uefi_st;      .long BUILTIN_UEFI_SYSTAB,    0
    .quad .Lbi_uefi_ih;      .long BUILTIN_UEFI_IMGH,      0
    .quad .Lbi_uefi_clr;     .long BUILTIN_UEFI_CLEAR,     0
    .quad .Lbi_uefi_col;     .long BUILTIN_UEFI_SETCOLOR,  0
    .quad .Lbi_uefi_cur;     .long BUILTIN_UEFI_SETCURSOR, 0
    .quad .Lbi_uefi_enc;     .long BUILTIN_UEFI_EN_CURSOR, 0
    .quad .Lbi_uefi_rk;      .long BUILTIN_UEFI_READ_KEY,  0
    .quad .Lbi_uefi_wk;      .long BUILTIN_UEFI_WAIT_KEY,  0
    .quad .Lbi_uefi_slp;     .long BUILTIN_UEFI_SLEEP_MS,  0
    .quad .Lbi_uefi_reb;     .long BUILTIN_UEFI_REBOOT,    0
    .quad .Lbi_uefi_shd;     .long BUILTIN_UEFI_SHUTDOWN,  0
    .quad .Lbi_uefi_fex;     .long BUILTIN_UEFI_FEXISTS,   0
    .quad .Lbi_uefi_fsz;     .long BUILTIN_UEFI_FSIZE,     0
    .quad .Lbi_uefi_rf;      .long BUILTIN_UEFI_READFILE,  0
    .quad .Lbi_uefi_cmd;     .long BUILTIN_UEFI_CMDLINE,   0
    .quad .Lbi_uefi_boot;    .long BUILTIN_UEFI_BOOTIMG,   0
    .quad .Lbi_uefi_gw;      .long BUILTIN_UEFI_GOP_W,     0
    .quad .Lbi_uefi_gh;      .long BUILTIN_UEFI_GOP_H,     0
    .quad .Lbi_uefi_gs;      .long BUILTIN_UEFI_GOP_STRIDE,0
    .quad .Lbi_uefi_gf;      .long BUILTIN_UEFI_GOP_FMT,   0
    .quad .Lbi_uefi_gfb;     .long BUILTIN_UEFI_GOP_FB,    0
    .quad .Lbi_uefi_gsz;     .long BUILTIN_UEFI_GOP_SIZE,  0
    .quad .Lbi_uefi_grect;   .long BUILTIN_UEFI_GOP_RECT,  0
    .quad .Lbi_uefi_apg;     .long BUILTIN_UEFI_ALLOC_PG,  0
    .quad .Lbi_uefi_fpg;     .long BUILTIN_UEFI_FREE_PG,   0
    .quad .Lbi_uefi_ebs;     .long BUILTIN_UEFI_EXIT_BS,   0
    .quad .Lbi_uefi_locp;    .long BUILTIN_UEFI_LOC_PROTO, 0
    .quad .Lbi_uefi_ty;      .long BUILTIN_UEFI_TIME_Y,    0
    .quad .Lbi_uefi_tmo;     .long BUILTIN_UEFI_TIME_MO,   0
    .quad .Lbi_uefi_td;      .long BUILTIN_UEFI_TIME_D,    0
    .quad .Lbi_uefi_th;      .long BUILTIN_UEFI_TIME_H,    0
    .quad .Lbi_uefi_tmi;     .long BUILTIN_UEFI_TIME_MI,   0
    .quad .Lbi_uefi_ts;      .long BUILTIN_UEFI_TIME_S,    0
    .quad 0, 0

SEC_RODATA

.Le_unsafe_code:     .asciz "E0101"
.Le_unsafe_op_title: .asciz "memory safety violation: unsafe operation in safe context"
.Le_unsafe_op_cause: .asciz "Luma is memory-safe by default; raw memory/hardware calls are blocked outside unsafe blocks"
.Le_unsafe_op_help:  .asciz "wrap this statement inside an explicit 'unsafe { ... }' block or use a safe abstraction"
.Le_unsafe_var_title:.asciz "memory safety violation: unsafe binding accessed outside unsafe block"
.Le_unsafe_var_cause:.asciz "this variable was explicitly declared with 'unsafe const' or 'unsafe let' and cannot be touched in safe code"
.Le_unsafe_var_help: .asciz "access this binding inside 'unsafe { ... }', or re-declare it as a safe 'const' or 'let' binding"
.Le_unsafe_fn_title: .asciz "memory safety violation: calling 'unsafe function' outside unsafe block"
.Le_unsafe_fn_cause: .asciz "functions marked 'unsafe function' uphold manual safety invariants that the compiler cannot verify"

.Le_sync_lifetime_code:  .asciz "E0204"
.Le_sync_lifetime_title: .asciz "this sync handle was already freed"
.Le_sync_lifetime_cause: .asciz "freeing a handle invalidates every alias of that handle"
.Le_sync_lifetime_help:  .asciz "free the handle once, after its last use"

.Le_borrow_code:     .asciz "E0205"
.Le_borrow_title:    .asciz "cannot borrow a slice and pass the same vector as a mutable parameter"
.Le_borrow_cause:    .asciz "growing or replacing the vector can invalidate the slice"
.Le_borrow_help:     .asciz "pass a separate buffer, or remove mut from the vector parameter"

.Le_immut_code:      .asciz "E0201"
.Le_immut_title:     .asciz "cannot assign to immutable binding"
.Le_immut_cause:     .asciz "variables declared with 'const' (and function parameters) are immutable"
.Le_immut_help:      .asciz "change 'const' to 'let' if you intend to mutate this variable"

.Le_dup_code:        .asciz "E0202"
.Le_dup_var_title:   .asciz "duplicate variable declaration in the same scope"
.Le_dup_var_cause:   .asciz "a binding with this exact name already exists in the current lexical block"
.Le_dup_var_help:    .asciz "choose a distinct variable name, or reassign the existing 'let' variable"
.Le_dup_fn_title:    .asciz "duplicate function definition"
.Le_dup_fn_cause:    .asciz "another function with the same name was already defined in this module"
.Le_dup_fn_help:     .asciz "rename one of the functions or remove the duplicate definition"
.Le_dup_imp_title:   .asciz "imported name is already taken"
.Le_dup_imp_cause:   .asciz "this file already has a function or another import with this name"
.Le_dup_imp_help:    .asciz "import it under another name: import { f as other_name } from \"./file.lm\";"
.Le_imp_code:        .asciz "E0306"
.Le_imp_none_title:  .asciz "imported function does not exist"
.Le_imp_none_cause:  .asciz "the imported file defines no function with this name"
.Le_imp_none_help:   .asciz "check the spelling, or add 'export function <name>(...)' to the imported file"
.Le_imp_priv_title:  .asciz "imported function is not exported"
.Le_imp_priv_cause:  .asciz "functions are private to their file unless declared with 'export function'"
.Le_imp_priv_help:   .asciz "add 'export' before 'function' where the function is defined"

.Le_undef_var_code:  .asciz "E0301"
.Le_undef_var_title: .asciz "use of undeclared variable"
.Le_undef_var_cause: .asciz "no variable with this name is visible in the current or enclosing scope"
.Le_undef_var_help:  .asciz "declare it first with 'const <name> = <value>;' or 'let <name> = <value>;'"

.Le_undef_fn_code:   .asciz "E0302"
.Le_undef_fn_title:  .asciz "call to undeclared function"
.Le_undef_fn_cause:  .asciz "no function or builtin with this name exists in this compilation unit"
.Le_undef_fn_help:   .asciz "define 'function <name>(...) { ... }' or check built-in names (print, println, memRead, memWrite)"

.Le_arity_code:      .asciz "E0303"
.Le_arity_title:     .asciz "wrong number of arguments in function call"
.Le_arity_cause:     .asciz "the argument count passed here does not match the function parameter list"
.Le_arity_help:      .asciz "add or remove arguments so the call matches the function signature shown at 'defined at'"

.Le_ty_code:         .asciz "E0401"
.Le_ty_let_title:    .asciz "type mismatch in variable initialization"
.Le_ty_let_cause:    .asciz "the initializer expression type does not match the explicit type annotation"
.Le_ty_let_help:     .asciz "update the type annotation or change the initializer expression to match"
.Le_ty_as_title:     .asciz "type mismatch in variable assignment"
.Le_ty_as_cause:     .asciz "the right-hand value type differs from the variable's declared type"
.Le_ty_as_help:      .asciz "assign a value matching the variable's type shown at 'defined at'"
.Le_ty_ret_title:    .asciz "return expression type does not match function return type"
.Le_ty_ret_cause:    .asciz "this function declares a different return type than the expression returned here"
.Le_ty_ret_help:     .asciz "return a value of the declared type or update the function's ': <type>' signature"
.Le_ty_op_title:     .asciz "invalid operand type for this operator"
.Le_ty_op_cause:     .asciz "arithmetic, bitwise, shift and ordering operators require integer operands"
.Le_ty_op_help:      .asciz "use integer operands; bool values only support ==, !=, &&, || and !"
.Le_ty_mix_title:    .asciz "mismatched operand types"
.Le_ty_mix_cause:    .asciz "the operands have different types and neither converts to the other without losing information"
.Le_ty_mix_help:     .asciz "convert one side explicitly with `as`, e.g. `x as i64`"
.Le_neg_title:       .asciz "cannot negate an unsigned value"
.Le_neg_cause:       .asciz "unsigned integer types (u8, u16, u32, u64) cannot hold negative values"
.Le_neg_help:        .asciz "cast to a signed type first, e.g. `-(x as i64)`"
.Le_cast_title:      .asciz "invalid cast"
.Le_cast_cause:      .asciz "`as` converts integer or bool values to integer types only"
.Le_cast_help:       .asciz "check the source and target types of this conversion"
.Le_arr_ret_title:   .asciz "functions cannot return arrays or slices yet"
.Le_arr_ret_cause:   .asciz "v0.2 functions return scalar values only"
.Le_arr_ret_help:    .asciz "pass a `T[]` slice parameter and fill it in instead"
.Le_arr_param_title: .asciz "array parameters are not supported; use a slice"
.Le_arr_param_cause: .asciz "arrays are passed to functions as slices (pointer + length), not copied"
.Le_arr_param_help:  .asciz "write the parameter as `xs: readonly T[]`, or `xs: T[]` to modify the caller's array"
.Le_slice_var_title: .asciz "slices cannot be stored in variables yet"
.Le_slice_var_cause: .asciz "a slice parameter refers to the caller's array; v0.2 only allows using it directly"
.Le_slice_var_help:  .asciz "index the parameter directly, e.g. `xs[i]`, or loop with `for (const v of xs)`"
.Le_roslice_title:   .asciz "cannot modify elements through a read-only slice"
.Le_roslice_cause:   .asciz "`readonly T[]` slice parameters cannot be modified"
.Le_roslice_help:    .asciz "declare the parameter as `T[]` (without `readonly`) if the function should modify the array"
.Le_optlen_title:    .asciz "cannot call .len() on a possible null string"
.Le_optlen_cause:    .asciz "this value has type str?"
.Le_optlen_help:     .asciz "check for null first or supply a default with ??"
.Le_noindex_title:   .asciz "this value cannot be indexed"
.Le_noindex_cause:   .asciz "only arrays and slices support `[index]` and `.len()`"
.Le_noindex_help:    .asciz "declare an array, e.g. `const xs = [1, 2, 3];`"
.Le_idx_type_title:  .asciz "array index must be an integer"
.Le_idx_type_cause:  .asciz "elements are addressed by integer position starting at 0"
.Le_idx_type_help:   .asciz "use an integer expression as the index"
.Le_oob_code:        .asciz "E0403"
.Le_oob_title:       .asciz "array index is out of bounds"
.Le_oob_cause:       .asciz "this constant index is outside the array, whose valid indices are 0 to length - 1"
.Le_oob_help:        .asciz "use an index between 0 and the array length minus one"
.Le_elem_title:      .asciz "array element type mismatch"
.Le_elem_cause:      .asciz "every element must have the array's element type (integers, bool or str)"
.Le_elem_help:       .asciz "make all elements the same type, or convert with `as`"
.Le_arrlen_title:    .asciz "array literal length does not match the declared type"
.Le_arrlen_cause:    .asciz "the number of elements must equal N in `T[N]`"
.Le_arrlen_help:     .asciz "add or remove elements, use `[value; N]`, or change N"
.Le_arrcount_title:  .asciz "array length must be between 1 and 65535"
.Le_arrcount_cause:  .asciz "arrays have a fixed size that is stored on the stack"
.Le_arrcount_help:   .asciz "use a length from 1 to 65535"
.Le_arrlit_title:    .asciz "array literals can only initialize or assign array variables"
.Le_arrlit_cause:    .asciz "an array literal needs a variable to hold it"
.Le_arrlit_help:     .asciz "write `const xs = [1, 2, 3];` and use `xs`"
.Le_foreach_title:   .asciz "`for .. of` needs a range or an array"
.Le_foreach_cause:   .asciz "write `for (const i of a..b)` for numbers or `for (const v of xs)` for an array or slice variable"
.Le_foreach_help:    .asciz "loop over a range or an array variable"
.Le_slicearg_title:  .asciz "argument must be an array or slice with the same element type"
.Le_slicearg_cause:  .asciz "slice parameters take an array or slice variable whose element type matches exactly"
.Le_slicearg_help:   .asciz "pass an array variable of the matching element type"
.Le_mutarg_title:    .asciz "cannot pass an immutable array as `T[]`"
.Le_mutarg_cause:    .asciz "the function may modify the elements, but the array was declared with `const` or `readonly`"
.Le_mutarg_help:     .asciz "declare the array with `let` or change the parameter to `readonly T[]`"
.Le_print_title:     .asciz "print accepts integers, bool and str"
.Le_print_cause:     .asciz "arrays and slices cannot be printed directly"
.Le_print_help:      .asciz "print elements one at a time, e.g. `for (const v of xs) { println(v); }`"
.Le_lit_code:        .asciz "E0402"
.Le_lit_title:       .asciz "integer literal does not fit in the expected type"
.Le_lit_cause:       .asciz "the value is outside the range of the integer type required here"
.Le_lit_help:        .asciz "use a wider type, or check the limits with constants like u8.MAX and i32.MIN"
.Le_ty_arg_title:    .asciz "argument type mismatch in function call"
.Le_ty_strcmp_title: .asciz "ordered comparison and logical operators are not supported on 'str' values"
.Le_ty_strcmp_cause: .asciz "only '==' and '!=' are supported on str values (ordered <, <=, >, >= are not supported)"
.Le_ty_strcmp_help:  .asciz "use '==' or '!=' (or strEq(a, b)) to compare strings"
.Le_mut_param_title: .asciz "'mut' parameter modifier is only supported for struct types"
.Le_mut_param_cause: .asciz "slices already express mutability via 'T[]' vs 'readonly T[]', and scalar parameters are passed by value"
.Le_mut_param_help:  .asciz "use 'mut p: StructName' for mutable struct parameters, or 'T[]' for mutable slices"
.Le_mut_arg_title:   .asciz "cannot pass immutable value to 'mut' parameter"
.Le_mut_arg_cause:   .asciz "the callee parameter is declared 'mut' and may mutate the struct in place"
.Le_mut_arg_help:    .asciz "declare the variable with 'let' instead of 'const' (or pass a 'mut' struct parameter)"
.Le_m_undef_title:   .asciz "unknown method on this type"
.Le_m_undef_cause:   .asciz "this type does not provide the requested method"
.Le_m_undef_help:    .asciz "str supports .len(), .slice(a, b), .startsWith(s), .endsWith(s), .contains(s), .indexOf(s), .toString(); scalars support .toString()"
.Le_np_code:         .asciz "E0304"
.Le_ext_count:       .asciz "too many foreign function parameters"
.Le_ext_limit:       .asciz "extern calls support up to 16 scalar arguments"
.Le_ext_reduce:      .asciz "use a wrapper accepting 16 or fewer arguments"
.Le_dll_name:        .asciz "invalid extern library name"
.Le_dll_chars:       .asciz "expected \"C\" or a .dll filename containing only ASCII letters, digits, dots, underscores and hyphens"
.Le_dll_example:     .asciz "use a DLL name without a path, e.g. extern \"kernel32.dll\" function GetCurrentProcessId(): u32;"
.Le_dll_target:      .asciz "DLL import requires windows-x86_64"
.Le_dll_platform:    .asciz "this target does not support Windows x64 DLL calls"
.Le_dll_build:       .asciz "compile with --target windows-x86_64"
.Le_dll_type:        .asciz "unsupported Windows x64 foreign function signature"
.Le_dll_scalar:      .asciz "only scalar arguments and scalar or void returns are supported"
.Le_dll_ptr:         .asciz "pass a pointer to a buffer with addrOf instead of an aggregate"
.Le_np_title:        .asciz "function has more than 6 parameters"
.Le_np_cause:        .asciz "v0.1 passes arguments only in the 6 System V registers (rdi, rsi, rdx, rcx, r8, r9)"
.Le_np_help:         .asciz "reduce the parameter count to 6 or fewer, e.g. by splitting the function"
.Le_ty_arg_cause:    .asciz "the argument expression type does not match the parameter type in the callee signature"
.Le_ty_arg_help:     .asciz "pass a value matching the callee's parameter type shown at 'defined at'"
.Le_ty_range_title:  .asciz "range bounds in 'for .. of' must be integers"
.Le_ty_range_cause:  .asciz "start..end ranges iterate over integer indices (i64), not strings"
.Le_ty_range_help:   .asciz "use integer expressions for both bounds, e.g. 'for (const i of 0..10)'"
.Le_loop_code:       .asciz "E0203"
.Le_loop_title:      .asciz "'break' or 'continue' used outside of a loop"
.Le_loop_cause:      .asciz "loop control statements are only valid inside a 'for' or 'while' loop body"
.Le_loop_help:       .asciz "move this statement inside a loop, or use 'return' to exit a function"
.Le_ver_code:        .asciz "E0502"
.Le_ver_title:       .asciz "source file requires a newer Luma compiler version"
.Le_ver_cause:       .asciz "the '@luma(\"...\")' minimum version requirement is newer than this compiler (check 'luma --version')"
.Le_ver_help:        .asciz "upgrade the Luma compiler or lower the '@luma(\"...\")' version requirement if compatible"
.Le_exh_code:        .asciz "E0404"
.Le_exh_title:       .asciz "non-exhaustive switch on enum"
.Le_exh_cause:       .asciz "not all variants of this enum are handled and there is no 'default:' arm"
.Le_exh_help:        .asciz "add a 'case' for every missing variant, or add a 'default:' arm"
.Le_sw_scrut_title:  .asciz "switch expression must be an integer, bool, or enum"
.Le_sw_scrut_cause:  .asciz "switch supports integer types, bool, and enums"
.Le_sw_scrut_help:   .asciz "switch on an integer, bool, or enum value"
.Le_sw_pat_title:    .asciz "switch case pattern does not match the switched type"
.Le_sw_pat_cause:    .asciz "case patterns must match the type of the expression in switch(...)"
.Le_sw_pat_help:     .asciz "use integer/bool literals for scalar switches or Enum.Variant patterns for enum switches"
.Le_sw_enum_title:   .asciz "case pattern names a different enum than the switched value"
.Le_sw_enum_cause:   .asciz "the qualified enum type in this case does not match the enum being switched on"
.Le_sw_var_title:    .asciz "unknown variant in enum switch case"
.Le_sw_var_cause:    .asciz "no variant with this name exists in the switched enum"
.Le_sw_arity_title:  .asciz "wrong number of payload bindings in enum switch case"
.Le_sw_arity_cause:  .asciz "the destructuring pattern binds a different number of fields than the variant declares"
.Le_sw_arity_help:   .asciz "match the exact number of payload fields in the variant definition (use '_' to ignore a field)"
.Le_ev_arity_title:  .asciz "wrong number of payload values for enum variant"
.Le_ev_arity_cause:  .asciz "this variant expects a different number of payload arguments"
.Le_ev_arity_help:   .asciz "pass one argument per field declared on this enum variant"
.Le_not_struct_title:.asciz "field access on a non-struct value"
.Le_not_struct_cause:.asciz "only struct values have named fields"
.Le_not_struct_help: .asciz "declare a struct type or check the expression before '.'"
.Le_sf_unk_title:    .asciz "unknown field on struct"
.Le_sf_unk_cause:    .asciz "no field with this name is declared on this struct"
.Le_sf_unk_help:     .asciz "check the field names in the struct definition"
.Le_sf_dup_title:    .asciz "duplicate field in struct literal"
.Le_sf_dup_cause:    .asciz "each field in a struct literal may only be initialized once"
.Le_sf_ty_title:     .asciz "type mismatch in struct field initializer"
.Le_sf_ty_cause:     .asciz "the initializer expression does not match the field's declared type"
.Le_sf_miss_title:   .asciz "missing field in struct literal"
.Le_sf_miss_cause:   .asciz "every field declared on the struct must be initialized (Luma has no uninitialized fields)"
.Le_sf_miss_help:    .asciz "provide values for all fields of this struct"
.Le_infer_title:     .asciz "cannot infer type for 'null' or Result constructor without a type annotation"
.Le_infer_cause:     .asciz "null needs an explicit optional type (e.g. u16?), and ok()/err() need an explicit Result<T, E> type"
.Le_infer_help:      .asciz "add a type annotation, e.g. 'const p: u16? = null;' or 'const r: Result<i64, str> = ok(1);'"
.Le_qq_lhs_title:    .asciz "left operand of '??' must be an optional type (T?)"
.Le_qq_lhs_cause:    .asciz "the nullish coalescing operator '??' unwraps an optional T? with a fallback value"
.Le_qq_lhs_help:     .asciz "use an optional value of type T? on the left side of '??'"
.Le_qq_rhs_title:    .asciz "fallback type of '??' does not match the optional's inner type"
.Le_qq_rhs_cause:    .asciz "the right side of 'a ?? b' must have type T (or T?) when 'a' has type T?"
.Le_qq_rhs_help:     .asciz "provide a fallback value matching the inner type of the optional"
.Le_q_res_title:     .asciz "'?' operator requires a Result<T, E> expression"
.Le_q_res_cause:     .asciz "postfix '?' unwraps ok(v) or propagates err(e) from a Result<T, E>"
.Le_q_res_help:      .asciz "apply '?' to a function call or variable of type Result<T, E>"
.Le_q_fn_title:      .asciz "'?' outside 'try' requires the enclosing function to return a matching Result<T, E>"
.Le_q_fn_cause:      .asciz "this function does not return a Result with the same error type E as the '?' expression"
.Le_q_fn_help:       .asciz "wrap this code in 'try { ... } catch (e) { ... }', or return Result<..., E> from this function"
.Le_try_noq_title:   .asciz "'try' block contains no '?' expression"
.Le_try_noq_cause:   .asciz "the error type of 'catch (e)' is inferred from the '?' expressions inside 'try'"
.Le_try_noq_help:    .asciz "use '?' on a Result<T, E> inside 'try { ... }', or remove the unused try/catch"
.Le_try_mix_title:   .asciz "mismatched error types inside 'try' block"
.Le_try_mix_cause:   .asciz "all '?' expressions inside a single 'try' block must have the same error type E"
.Lbi_fs_rf:          .asciz "readFile"
.Lbi_fs_rb:          .asciz "readBytes"
.Lbi_fs_open_read:   .asciz "openRead"
.Lbi_fs_open_write:  .asciz "openWrite"
.Lbi_fs_open_append: .asciz "openAppend"
.Lbi_fs_read:        .asciz "read"
.Lbi_fs_write:       .asciz "write"
.Le_stream_title:   .asciz "persistent file streams are unavailable on this target"
.Le_stream_cause:   .asciz "fs.openRead/openWrite/openAppend/read/write/close currently require Linux x86_64"
.Le_stream_help:    .asciz "build with --target x86_64"
.Lbi_fs_wb:          .asciz "writeBytes"
.Lbi_fs_we:          .asciz "writeExec"
.Lbi_fs_wf:          .asciz "writeFile"
.Lbi_fs_ex:          .asciz "exists"
.Lbi_fs_rm:          .asciz "remove"
.Lbi_fs_rl:          .asciz "readLine"
.Lbi_fs_mk:          .asciz "mkdir"
.Lbi_fs_rd:          .asciz "rmdir"
.Lbi_fs_id:          .asciz "isDir"
.Lbi_fs_if:          .asciz "isFile"
.Lbi_fs_sz:          .asciz "fileSize"
.Lbi_fs_rn:          .asciz "rename"
.Lbi_fs_ld:          .asciz "listDir"
.Lbi_m_push:         .asciz "push"
.Lbi_m_pop:          .asciz "pop"
.Lbi_m_cap:          .asciz "cap"
.Lbi_m_isempty:      .asciz "isEmpty"
.Lbi_m_clear:        .asciz "clear"
.Lbi_m_append:       .asciz "append"
.Lbi_m_app_byte:     .asciz "appendByte"
.Lbi_m_app_int:      .asciz "appendInt"
.Lbi_m_split:        .asciz "split"
.Lbi_m_set:          .asciz "set"
.Lbi_m_get:          .asciz "get"
.Lbi_m_has:          .asciz "has"
.Lbi_m_add:          .asciz "add"
.Lbi_m_remove:       .asciz "remove"
.Lbi_m_trim:         .asciz "trim"
.Lbi_m_replace:      .asciz "replace"
.Lbi_m_upper:        .asciz "toUpper"
.Lbi_m_lower:        .asciz "toLower"
.Lbi_os_ac:          .asciz "argc"
.Lbi_os_ag:          .asciz "arg"
.Lbi_os_as:          .asciz "argStr"
.Lbi_os_ev:          .asciz "env"
.Lbi_os_nm:          .asciz "nowMs"
.Lbi_os_ex:          .asciz "exit"
.Lbi_os_pd:          .asciz "pid"
.Lbi_os_fk:          .asciz "fork"
.Lbi_os_sl:          .asciz "sleepMs"
.Lbi_os_cw:          .asciz "cwd"
.Lbi_os_cd:          .asciz "chdir"
.Lbi_os_xc:          .asciz "exec"
.Lbi_os_xo:          .asciz "execOutput"
.Le_recv_bytes_title: .asciz "net.recvBytes is unavailable on this target"
.Le_recv_bytes_cause: .asciz "this backend has no byte socket receiver"
.Le_wait_title:      .asciz "net.waitReadable is unavailable on this target"
.Le_wait_cause:      .asciz "this backend has no socket polling implementation"
.Le_wait_help:       .asciz "target Linux or macOS on x86_64 or ARM64, or Windows x64"
.Le_fsos_code:       .asciz "E0501"
.Le_target_syntax_code:  .asciz "E0002"
.Le_target_syntax_title: .asciz "expected a target name"
.Le_target_syntax_cause: .asciz "@target requires a string or identifier in parentheses"
.Le_target_title:    .asciz "unknown source target"
.Le_target_cause:    .asciz "the @target name does not identify a supported output target"
.Le_target_help:     .asciz "use @target(\"native\") or a name from 'luma targets list'"
.Le_fork_title:      .asciz "os.fork() is unavailable on this target"
.Le_fork_cause:      .asciz "Luma supports fork only on Linux and macOS for x86_64 and ARM64"
.Le_fork_help:       .asciz "choose x86_64, linux-arm64, macos-x86_64 or macos-arm64, or start workers separately"
.Le_fsos_title:      .asciz "'fs' and 'os' modules require a hosted OS target"
.Le_fsos_cause:      .asciz "freestanding targets (linux-kernel, linux-kernel-c, mbr, uefi) have no hosted filesystem or process environment"
.Le_fsos_help:       .asciz "compile for a hosted target (x86_64, linux-arm64, macos-arm64, macos-x86_64, or windows-x86_64)"
.Lbi_uefi_arch:      .asciz "arch"
.Lbi_uefi_vendor:    .asciz "vendor"
.Lbi_uefi_smaj:      .asciz "specMajor"
.Lbi_uefi_smin:      .asciz "specMinor"
.Lbi_uefi_fwrev:     .asciz "firmwareRev"
.Lbi_uefi_mem:       .asciz "memoryBytes"
.Lbi_uefi_st:        .asciz "systemTable"
.Lbi_uefi_ih:        .asciz "imageHandle"
.Lbi_uefi_clr:       .asciz "clear"
.Lbi_uefi_col:       .asciz "setColor"
.Lbi_uefi_cur:       .asciz "setCursor"
.Lbi_uefi_enc:       .asciz "enableCursor"
.Lbi_uefi_rk:        .asciz "readKey"
.Lbi_uefi_wk:        .asciz "waitKey"
.Lbi_uefi_slp:       .asciz "sleepMs"
.Lbi_uefi_reb:       .asciz "reboot"
.Lbi_uefi_shd:       .asciz "shutdown"
.Lbi_uefi_fex:       .asciz "fileExists"
.Lbi_uefi_fsz:       .asciz "fileSize"
.Lbi_uefi_rf:        .asciz "readFile"
.Lbi_uefi_cmd:       .asciz "cmdline"
.Lbi_uefi_boot:      .asciz "bootImage"
.Lbi_uefi_gw:        .asciz "gopWidth"
.Lbi_uefi_gh:        .asciz "gopHeight"
.Lbi_uefi_gs:        .asciz "gopStride"
.Lbi_uefi_gf:        .asciz "gopPixelFormat"
.Lbi_uefi_gfb:       .asciz "gopFramebuffer"
.Lbi_uefi_gsz:       .asciz "gopSize"
.Lbi_uefi_grect:     .asciz "gopFillRect"
.Lbi_uefi_apg:       .asciz "allocatePages"
.Lbi_uefi_fpg:       .asciz "freePages"
.Lbi_uefi_ebs:       .asciz "exitBootServices"
.Lbi_uefi_locp:      .asciz "locateProtocol"
.Lbi_uefi_ty:        .asciz "timeYear"
.Lbi_uefi_tmo:       .asciz "timeMonth"
.Lbi_uefi_td:        .asciz "timeDay"
.Lbi_uefi_th:        .asciz "timeHour"
.Lbi_uefi_tmi:       .asciz "timeMinute"
.Lbi_uefi_ts:        .asciz "timeSecond"
.Le_uefi_title:      .asciz "'uefi' module requires a UEFI target"
.Le_uefi_cause:      .asciz "UEFI firmware queries (SystemTable, BootServices, ConOut) only exist on UEFI PE32+ targets"
.Le_uefi_help:       .asciz "compile with '--target uefi' (x86_64) or '--target uefi-arm64' (AArch64)"
.Lbi_addr_of:        .asciz "addrOf"
.Lbi_fn_ptr:         .asciz "fnPtr"
.Le_ao_lval_title:   .asciz "addrOf() requires a variable, struct field, or array element"
.Le_ao_lval_cause:   .asciz "temporary expressions and literals do not have a stable memory address"
.Le_ao_lval_help:    .asciz "store the value in a variable first, then pass it to addrOf(x)"
.Le_fp_bad_title:    .asciz "fnPtr() requires the name of a defined Luma function"
.Le_fp_bad_cause:    .asciz "only non-extern Luma functions can be converted to a raw function pointer"
.Le_fp_bad_help:     .asciz "pass a defined function name, e.g. 'const cb = fnPtr(onEvent);'"
.Lstr_env_name:      .asciz "__env"
.Lstr_pnames:        .asciz "$p0"
                     .asciz "$p1"
                     .asciz "$p2"
                     .asciz "$p3"
.Lstr_c_xs:          .asciz "$xs"
.Lstr_c_cb:          .asciz "$cb"
.Lstr_c_i:           .asciz "$i"
.Lstr_c_out:         .asciz "$out"
.Lstr_c_v:           .asciz "$v"
.Lbi_m_map:          .asciz "map"
.Lbi_m_filter:       .asciz "filter"
.Lbi_m_reduce:       .asciz "reduce"
.Lbi_m_fold:         .asciz "fold"
.Lbi_m_foreach:      .asciz "forEach"
.Lbi_m_any:          .asciz "any"
.Lbi_m_all:          .asciz "all"
.Lbi_m_find:         .asciz "find"
.Lbi_m_some:         .asciz "some"
.Lbi_m_every:        .asciz "every"
.Lbi_m_find_idx:     .asciz "findIndex"
.Lbi_m_includes:     .asciz "includes"
.Lbi_m_last_idx:     .asciz "lastIndexOf"
.Lbi_m_join:         .asciz "join"
.Lbi_m_concat:       .asciz "concat"
.Lbi_m_torev:        .asciz "toReversed"
.Lbi_m_flatmap:      .asciz "flatMap"
.Lbi_m_sum:          .asciz "sum"
.Lbi_m_sort:         .asciz "sort"
.Lbi_m_reverse:      .asciz "reverse"
.Lbi_m_fill:         .asciz "fill"
.Lbi_m_trim_start:   .asciz "trimStart"
.Lbi_m_trim_end:     .asciz "trimEnd"
.Lbi_m_replace_all:  .asciz "replaceAll"
.Lbi_m_upper_ts:     .asciz "toUpperCase"
.Lbi_m_lower_ts:     .asciz "toLowerCase"
.Lbi_m_repeat:       .asciz "repeat"
.Lbi_m_pad_start:    .asciz "padStart"
.Lbi_m_pad_end:      .asciz "padEnd"
.Lbi_m_char_at:      .asciz "charAt"
.Lbi_m_char_code_at: .asciz "charCodeAt"
.Lstr_c_j:           .asciz "$j"
.Lstr_c_k:           .asciz "$k"
.Lbi_m_unwrap_or:    .asciz "unwrapOr"
.Le_not_callable_title: .asciz "expression is not callable"
.Le_not_callable_cause: .asciz "only functions and closures of type '(...) => R' can be called"
.Le_not_callable_help:  .asciz "check the expression type or pass a function/closure value"
.Le_lam_param_title:    .asciz "cannot infer closure parameter type"
.Le_lam_param_cause:    .asciz "this lambda has no surrounding expected function type to infer its parameter type from"
.Le_lam_param_help:     .asciz "add an explicit parameter type annotation, e.g. '(x: i64) => x * 2'"
.Le_cap_own_title:      .asciz "cannot capture owned collection or slice in closure"
.Le_cap_own_cause:      .asciz "closures capture outer variables by value snapshot; copying a Vec/Map/Set/StringBuilder or borrowed slice would risk use-after-free or double-free"
.Le_cap_own_help:       .asciz "pass the collection or slice as a closure parameter, or capture a scalar/struct/str value instead"
.Le_cap_limit_title:    .asciz "closure captures too many variables"
.Le_cap_limit_cause:    .asciz "a single closure may capture at most 8 outer variables"
.Le_cap_limit_help:     .asciz "group related captured values into a struct before capturing"
.Le_lam_depth_title:    .asciz "closures nested too deeply"
.Le_lam_depth_cause:    .asciz "Luma supports up to 4 levels of nested closure definitions"
.Le_lam_depth_help:     .asciz "extract an inner lambda into a named helper function"
