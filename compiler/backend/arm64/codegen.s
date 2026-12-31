# compiler/backend/arm64/codegen.s - Pure x86_64 ASM -> Native ARM64 (AArch64) Code Generator
# Emits direct ARM64 machine code for:
#   - TARGET_LINUX_ARM64 (Linux AArch64 static ELF64, svc #0, x8 = syscall)
#   - TARGET_MACOS_ARM64 (macOS Apple Silicon Mach-O 64-bit, svc #0x80, x16 = syscall)
#   - TARGET_UEFI_ARM64  (UEFI AArch64 PE32+ .efi, AAPCS64, ConOut->OutputString)
# Enforces all Luma runtime safety checks (overflow, div0, shift range, array/slice bounds)
# with identical output and exit-101 error formatting as the x86_64 backend.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ A64_MAX_VARS,          256
.equ A64_MAX_JUMPS,         256
.equ A64_MAX_TRAPS,         2048

SEC_BSS
.p2align 3
a64_var_off:        .space A64_MAX_VARS * 4     # i32 positive byte offset below x29
a64_str_cache_off:  .quad 0                     # offset below x29, or zero
a64_frame_sz:       .quad 0
a64_cur_fn_has_drop:.quad 0
a64_cur_vmeta:      .quad 0
a64_cur_fn_idx:     .quad 0
a64_fn_loc:         .quad 0
a64_trap_loc:       .quad 0
a64_arr_elem:       .quad 0
a64_loop_depth:     .quad 0
a64_str_active:     .quad 0         # number of 32-byte string marks on the guest stack
a64_brk_cnt:        .quad 0
a64_cnt_cnt:        .quad 0
a64_brk_offs:       .space A64_MAX_JUMPS * 4
a64_brk_depths:     .space A64_MAX_JUMPS * 4
a64_cnt_offs:       .space A64_MAX_JUMPS * 4
a64_cnt_depths:     .space A64_MAX_JUMPS * 4
a64_try_frame:      .quad 0
a64_mod_trap:       .space MOD_MAX * 4          # code_off + 1 of module trap trampoline
# Safe string-index loop: while inside `for (i of 0..s.len())`, s[i] needs no bounds check
# Encoded as var_id + 1 (0 = no active fast path) so the BSS starts zero-initialized.
a64_safe_str_var:   .quad 0                     # var id + 1 of the string whose length bounds the loop
a64_safe_idx_var:   .quad 0                     # loop variable id + 1 matching that length
# Per-function cold trap stubs: { branch_off(4), code(4), is_idx(4), stub_off(4) } = 16B
a64_trap_cnt:       .quad 0
a64_trap_tab:       .space A64_MAX_TRAPS * 16
a64_fn_reach:       .space 2048             # 1 byte per function: reachable from main/@test
a64_dce_stack:      .space 2048 * 4         # worklist for transitive DCE

.include "compiler/backend/arm64/opt_emit.inc"
.include "compiler/backend/arm64/turbo_opt.inc"
.include "compiler/backend/arm64/loop_opt.inc"

SEC_TEXT

# --- Low-level ARM64 instruction emitters ---

# a64_emit32(edi=insn)
.global a64_emit32
a64_emit32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

# a64_add_rodata(rdi=ptr, rsi=len) -> rax (offset in g_rodata_buf, NUL-terminated)
.global a64_add_rodata
a64_add_rodata:
    push rbx
    push r12
    mov rbx, qword ptr [rip + g_rodata_len]
    mov r12, rsi
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdx, [rax + rbx]
    mov rsi, rdi
    mov rdi, rdx
    mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r12
    pop rbx
    ret

# a64_patch_b26(edi=insn_off, esi=target_off): patch B or BL imm26
.global a64_patch_b26
a64_patch_b26:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi
    sub ecx, edi
    sar ecx, 2
    and ecx, 0x03FFFFFF
    mov edx, dword ptr [rax + rdi]
    and edx, 0xFC000000
    or edx, ecx
    mov dword ptr [rax + rdi], edx
    ret

# a64_patch_b19(edi=insn_off, esi=target_off): patch B.cond / CBZ / CBNZ imm19
.global a64_patch_b19
a64_patch_b19:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi
    sub ecx, edi
    sar ecx, 2
    and ecx, 0x7FFFF
    shl ecx, 5
    mov edx, dword ptr [rax + rdi]
    and edx, 0xFF00001F
    or edx, ecx
    mov dword ptr [rax + rdi], edx
    ret

# a64_emit_b_ph() -> eax = insn_off of `b .`
.global a64_emit_b_ph
a64_emit_b_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x14000000
    call a64_emit32
    pop rax
    ret

# a64_emit_bcond_ph(edi=cond 0..15) -> eax = insn_off of `b.cond .`
.global a64_emit_bcond_ph
a64_emit_bcond_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 15
    or edi, 0x54000000
    call a64_emit32
    pop rax
    ret

# a64_emit_cbz_ph(edi=reg) -> eax = insn_off of `cbz xreg, .`
.global a64_emit_cbz_ph
a64_emit_cbz_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 31
    or edi, 0xB4000000
    call a64_emit32
    pop rax
    ret

# a64_emit_cbnz_ph(edi=reg) -> eax = insn_off of `cbnz xreg, .`
.global a64_emit_cbnz_ph
a64_emit_cbnz_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 31
    or edi, 0xB5000000
    call a64_emit32
    pop rax
    ret

# a64_emit_bl_helper(edi=helper_id, esi=helper_bit)
.global a64_emit_bl_helper
a64_emit_bl_helper:
    mov eax, edi
    bts qword ptr [rip + g_used_helpers], rax
    or qword ptr [rip + g_used_helpers], rsi
    push rdi
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    pop rdx
    mov edi, r8d
    mov esi, PATCH_HELPER
    xor ecx, ecx
    call patch_add
    ret

# a64_emit_bl_helper2(edi=helper_id >= 64, esi=HBIT2_*)
a64_emit_bl_helper2:
    or qword ptr [rip + g_used_helpers2], rsi
    push rbx
    push rdi
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    pop rdx
    mov edi, ebx
    mov esi, PATCH_HELPER
    xor ecx, ecx
    call patch_add
    pop rbx
    ret

# a64_emit_adr_rodata(edi=rd, esi=ro_off): emits `adr x<rd>, <rodata>` (patched at end)
.global a64_emit_adr_rodata
a64_emit_adr_rodata:
    push rsi
    mov r8, qword ptr [rip + g_code_len]
    and edi, 31
    or edi, 0x10000000                      # adr xd, #0
    call a64_emit32
    pop rdx
    mov edi, r8d
    mov esi, PATCH_RODATA
    xor ecx, ecx
    call patch_add
    ret

# a64_mov_rr(edi=rd, esi=rm): mov xd, xm (orr xd, xzr, xm)
a64_mov_rr:
    and edi, 31
    and esi, 31
    shl esi, 16
    or edi, esi
    or edi, 0xAA0003E0
    jmp a64_emit32

# a64_push_x0(): str x0, [sp, #-16]!
a64_push_x0:
    mov edi, 0xF81F0FE0
    jmp a64_emit32

# a64_pop(edi=rt): ldr x<rt>, [sp], #16
a64_pop:
    and edi, 31
    or edi, 0xF84107E0
    jmp a64_emit32

# a64_mov_imm64(edi=rd, rsi=val): load arbitrary 64-bit immediate into x<rd>
.global a64_mov_imm64
a64_mov_imm64:
    push rbx
    push r12
    push r13
    mov ebx, edi
    and ebx, 31
    mov r12, rsi

    test r12, r12
    jnz .Lam_nz
    # movz xd, #0
    mov edi, 0xD2800000
    or edi, ebx
    call a64_emit32
    jmp .Lam_ret

.Lam_nz:
    # Check loop-invariant hoisted 64-bit constant cache (x16/x17) -> 1-insn mov!
    mov rcx, qword ptr [rip + a64_hc_cnt]
    test rcx, rcx
    jz .Lam_no_hc
    xor eax, eax
.Lam_hc_lp:
    cmp rax, rcx
    jae .Lam_no_hc
    lea rdx, [rip + a64_hc_val]
    cmp qword ptr [rdx + rax * 8], r12
    jne .Lam_hc_nx
    lea rdx, [rip + a64_hc_reg]
    mov esi, dword ptr [rdx + rax * 4]
    mov edi, ebx
    call a64_mov_rr
    jmp .Lam_ret
.Lam_hc_nx:
    inc rax
    jmp .Lam_hc_lp
.Lam_no_hc:
    # Check if negative with upper 48 bits all 1s -> single movn
    mov rax, r12
    not rax
    cmp rax, 0xFFFF
    ja .Lam_chunks
    shl eax, 5
    or eax, 0x92800000                      # movn xd, #(~val)
    or eax, ebx
    mov edi, eax
    call a64_emit32
    jmp .Lam_ret

.Lam_chunks:
    xor r13d, r13d                          # emitted_first = 0
    xor ecx, ecx                            # hw = 0..3
.Lam_loop:
    mov rax, r12
    mov edx, ecx
    shl edx, 4
    push rcx
    mov cl, dl
    shr rax, cl
    pop rcx
    and eax, 0xFFFF
    test eax, eax
    jz .Lam_next
    shl eax, 5
    mov edx, ecx
    shl edx, 21
    or eax, edx
    or eax, ebx
    test r13d, r13d
    jnz .Lam_movk
    or eax, 0xD2800000                      # movz
    mov r13d, 1
    jmp .Lam_emit
.Lam_movk:
    or eax, 0xF2800000                      # movk
.Lam_emit:
    push rcx
    mov edi, eax
    call a64_emit32
    pop rcx
.Lam_next:
    inc ecx
    cmp ecx, 4
    jb .Lam_loop

.Lam_ret:
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_syscall(edi=linux_num, esi=macos_num): load syscall reg and emit svc
a64_emit_syscall:
    push rbx
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laes_mac
    # Linux ARM64: movz x8, #linux_num; svc #0
    mov ebx, edi
    shl ebx, 5
    or ebx, 0xD2800008
    mov edi, ebx
    call a64_emit32
    mov edi, 0xD4000001                     # svc #0
    call a64_emit32
    pop rbx
    ret
.Laes_mac:
    # macOS ARM64: upgrade hot I/O & net syscalls to XNU *_nocancel fast-path (skips pthread cancel lock!)
    mov ebx, esi
    cmp ebx, 3;   jne 10f; mov ebx, 396; jmp 19f   # SYS_read      -> SYS_read_nocancel
10: cmp ebx, 4;   jne 11f; mov ebx, 397; jmp 19f   # SYS_write     -> SYS_write_nocancel
11: cmp ebx, 5;   jne 12f; mov ebx, 398; jmp 19f   # SYS_open      -> SYS_open_nocancel
12: cmp ebx, 6;   jne 13f; mov ebx, 399; jmp 19f   # SYS_close     -> SYS_close_nocancel
13: cmp ebx, 29;  jne 14f; mov ebx, 403; jmp 19f   # SYS_recvfrom  -> SYS_recvfrom_nocancel
14: cmp ebx, 30;  jne 15f; mov ebx, 404; jmp 19f   # SYS_accept    -> SYS_accept_nocancel
15: cmp ebx, 133; jne 19f; mov ebx, 413            # SYS_sendto    -> SYS_sendto_nocancel
19: # movz x16, #macos_num; svc #0x80
    shl ebx, 5
    or ebx, 0xD2800010
    mov edi, ebx
    call a64_emit32
    mov edi, 0xD4001001                     # svc #0x80
    call a64_emit32
    pop rbx
    ret

# a64_emit_syscall_checked(edi=linux_num, esi=macos_num): syscall returning -errno on error
a64_emit_syscall_checked:
    call a64_emit_syscall
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov edi, 0x54000043                     # b.cc +8 (CF=0 => ok)
    call a64_emit32
    mov edi, 0xCB0003E0                     # neg x0, x0
    call a64_emit32
1:  ret

# a64_emit_pack_sa(): pack sockaddr_in at [sp] from x20=port, x21=ip_net
a64_emit_pack_sa:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xD2800049                     # movz x9, #2 (Linux AF_INET)
    jmp 2f
1:  mov edi, 0xD2804209                     # movz x9, #0x0210 (macOS sin_len=16, AF_INET=2)
2:  call a64_emit32
    mov edi, 0x790003E9; call a64_emit32    # strh w9, [sp, #0]
    mov edi, 0x5AC00689; call a64_emit32    # rev16 w9, w20 (htons(port))
    mov edi, 0x790007E9; call a64_emit32    # strh w9, [sp, #2]
    mov edi, 0xB90007F5; call a64_emit32    # str w21, [sp, #4]
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8]
    ret

# a64_emit_net_pro(): save x29,x30,x19..x22 + reserve 32B scratch at [sp]
.global a64_emit_net_pro
a64_emit_net_pro:
    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    ret

# a64_emit_net_epi(): release 32B scratch, restore x19..x22,x29,x30, ret
.global a64_emit_net_epi
a64_emit_net_epi:
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    ret

# a64_var_type(edi=var_id) -> eax
a64_var_type:
    mov rax, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

# a64_lea_var(edi=var_id, esi=dst_reg): compute address [x29 - off] into x<dst_reg>
a64_lea_var:
    cmp edi, dword ptr [rip + a64_nrvo_var]
    jne 0f
    xor edi, edi
    jmp a64_load_var                        # NRVO var lives directly at sret_ptr (var 0)!
0:  push rbx
    push r12
    lea rcx, [rip + a64_var_off]
    mov ebx, dword ptr [rcx + rdi * 4]      # positive offset below x29
    mov r12d, esi
    and r12d, 31
    cmp ebx, 4095
    ja .Lalv_big
    # sub xd, x29, #off
    mov edi, ebx
    shl edi, 10
    or edi, 0xD10003A0
    or edi, r12d
    call a64_emit32
    pop r12
    pop rbx
    ret
.Lalv_big:
    mov edi, r12d
    mov rsi, rbx
    call a64_mov_imm64
    # sub xd, x29, xd
    mov edi, r12d
    shl edi, 16
    or edi, 0xCB0003A0
    or edi, r12d
    call a64_emit32
    pop r12
    pop rbx
    ret

# a64_load_var(edi=var_id, esi=dst_reg): load 64-bit variable into x<dst_reg> (handles xReg, dReg, stack)
a64_load_var:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    and r12d, 31
    cmp ebx, A64_MAX_VARS
    jae .Lald_stk
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0
    jl .Lald_stk
    cmp eax, 32
    jge .Lald_freg
    cmp eax, r12d
    je .Lald_ret
    mov edi, r12d
    mov esi, eax
    call a64_mov_rr
    jmp .Lald_ret
.Lald_freg:
    sub eax, 32
    shl eax, 5
    or eax, 0x9E660000                      # fmov x<dst>, d<src>
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lald_ret
.Lald_stk:
    lea rcx, [rip + a64_var_off]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 255
    ja .Lald_big
    # ldur xd, [x29, #-off]
    neg eax
    and eax, 0x1FF
    shl eax, 12
    or eax, 0xF84003A0
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lald_ret
.Lald_big:
    mov edi, ebx
    mov esi, 9                              # x9 = addr
    call a64_lea_var
    # ldr xd, [x9]
    mov edi, 0xF9400120
    or edi, r12d
    call a64_emit32
.Lald_ret:
    pop r12
    pop rbx
    ret

# a64_store_var(edi=var_id, esi=src_reg): store 64-bit x<src_reg> into variable (handles xReg, dReg, stack)
a64_store_var:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    and r12d, 31
    cmp ebx, A64_MAX_VARS
    jae .Last_stk
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0
    jl .Last_stk
    cmp eax, 32
    jge .Last_freg
    cmp eax, r12d
    je .Last_ret
    mov edi, eax
    mov esi, r12d
    call a64_mov_rr
    jmp .Last_ret
.Last_freg:
    sub eax, 32
    mov edi, r12d
    shl edi, 5
    or edi, 0x9E670000                      # fmov d<dst>, x<src>
    or edi, eax
    call a64_emit32
    jmp .Last_ret
.Last_stk:
    lea rcx, [rip + a64_var_off]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 255
    ja .Last_big
    # stur xs, [x29, #-off]
    neg eax
    and eax, 0x1FF
    shl eax, 12
    or eax, 0xF80003A0
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Last_ret
.Last_big:
    mov edi, ebx
    mov esi, 9                              # x9 = addr
    call a64_lea_var
    # str xs, [x9]
    mov edi, 0xF9000120
    or edi, r12d
    call a64_emit32
.Last_ret:
    pop r12
    pop rbx
    ret

# a64_set_loc(rdi=node_ptr) / a64_set_loc_tok(edi=tok_idx)
a64_set_loc:
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
a64_set_loc_tok:
    mov eax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LINE]
    mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp ecx, TRAP_LINE_MAX
    jbe 1f
    mov ecx, TRAP_LINE_MAX
1:  cmp edx, 4095
    jbe 2f
    mov edx, 4095
2:  shl ecx, 12
    or ecx, edx
    mov dword ptr [rip + a64_trap_loc], ecx
    ret

# a64_record_trap(edi=branch_off, esi=trap_kind)
# Records a pending branch (b.cond/cbz/cbnz) to be patched to a cold trap stub at function end.
a64_record_trap:
    mov rax, qword ptr [rip + a64_trap_cnt]
    cmp rax, A64_MAX_TRAPS
    jae 9f
    mov r8, rax
    inc rax
    mov qword ptr [rip + a64_trap_cnt], rax
    shl r8, 4
    lea r9, [rip + a64_trap_tab]
    add r9, r8
    mov dword ptr [r9 + 0], edi             # branch_off
    lea eax, [esi - 1]
    shl eax, TRAP_KIND_SHIFT
    cmp qword ptr [rip + g_release], 0
    je 1f
    or eax, TRAP_REL_FLAG
    or eax, dword ptr [rip + a64_fn_loc]
    jmp 2f
1:  or eax, dword ptr [rip + a64_trap_loc]
2:  mov dword ptr [r9 + 4], eax             # packed trap code
    xor ecx, ecx
    cmp esi, TRAP_INDEX
    sete cl
    mov dword ptr [r9 + 8], ecx             # is_idx
    mov rax, qword ptr [rip + a64_trap_cnt]
    dec rax
    lea rcx, [rip + a64_trap_reg]
    mov dword ptr [rcx + rax * 4], 0
9:  ret

# a64_emit_bcond_trap(edi=fail_cond, esi=trap_kind)
a64_emit_bcond_trap:
    push rsi
    call a64_emit_bcond_ph
    pop rsi
    mov edi, eax
    jmp a64_record_trap

# a64_flush_traps(): emit cold trap stubs at function end and patch every recorded branch
a64_flush_traps:
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword ptr [rip + a64_trap_cnt]
    test r12, r12
    jz .Laft_done

    # For --release, load function name rodata offset once if needed
    mov r15d, -1                            # fn_name rodata offset
    cmp qword ptr [rip + g_release], 0
    je .Laft_start
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, dword ptr [rax + FN_OFF_NAME_LEN]
    call a64_add_rodata
    mov r15d, eax

.Laft_start:
    xor ebx, ebx
.Laft_loop:
    cmp rbx, r12
    jae .Laft_reset
    mov rax, rbx
    shl rax, 4
    lea r13, [rip + a64_trap_tab]
    add r13, rax

    # In --release mode, deduplicate identical cold trap stubs within this function!
    cmp qword ptr [rip + g_release], 0
    je .Laft_emit_new
    mov eax, dword ptr [r13 + 4]            # packed trap code
    lea rcx, [rip + a64_trap_reg]
    mov r14d, dword ptr [rcx + rbx * 4]     # reg fixup descriptor
    lea rcx, [rip + a64_trap_clen]
    mov r11d, dword ptr [rcx + rbx * 4]     # const len
    xor r8d, r8d
.Laft_dedup:
    cmp r8, rbx
    jae .Laft_emit_new
    mov r9, r8; shl r9, 4
    lea r10, [rip + a64_trap_tab]
    cmp dword ptr [r10 + r9 + 4], eax
    jne .Laft_dedup_next
    lea rcx, [rip + a64_trap_reg]
    cmp dword ptr [rcx + r8 * 4], r14d
    jne .Laft_dedup_next
    test r14d, r14d
    jz .Laft_reuse
    lea rcx, [rip + a64_trap_clen]
    cmp dword ptr [rcx + r8 * 4], r11d
    je .Laft_reuse
.Laft_dedup_next:
    inc r8
    jmp .Laft_dedup
.Laft_reuse:
    mov edi, dword ptr [r13 + 0]
    mov esi, dword ptr [r10 + r9 + 12]      # existing stub code offset
    call a64_patch_b19
    mov dword ptr [r13 + 12], esi
    jmp .Laft_next

.Laft_emit_new:
    # Patch branch at [r13 + 0] to current g_code_len and record stub offset
    mov edi, dword ptr [r13 + 0]
    mov rsi, qword ptr [rip + g_code_len]
    mov dword ptr [r13 + 12], esi
    call a64_patch_b19

    # Emit cold register moves for fast bounds-check traps (zero hot-path overhead!)
    lea rcx, [rip + a64_trap_reg]
    mov r14d, dword ptr [rcx + rbx * 4]
    test r14d, r14d
    jz .Laft_no_regfix
    mov ecx, r14d; shr ecx, 8; and ecx, 0xFF # len_reg (0..31 or 0xFF=const)
    mov eax, r14d; and eax, 0xFF             # idx_reg (0..31 or 0xFE=already x1)
    # If len_reg == 1, copy x1 -> x2 BEFORE overwriting x1!
    cmp ecx, 1; jne 50f
    push rax
    mov edi, 2; mov esi, 1; call a64_mov_rr
    pop rax
    mov ecx, 2
50: cmp eax, 1; je 51f
    cmp eax, 0xFE; je 51f
    push rcx
    mov edi, 1; mov esi, eax; call a64_mov_rr # mov x1, x<idx_reg>
    pop rcx
51: cmp ecx, 0xFF; jne 52f
    lea rdx, [rip + a64_trap_clen]
    mov esi, dword ptr [rdx + rbx * 4]
    mov edi, 2; call a64_mov_imm64          # mov x2, #const_len
    jmp .Laft_no_regfix
52: cmp ecx, 2; je .Laft_no_regfix
    mov edi, 2; mov esi, ecx; call a64_mov_rr # mov x2, x<len_reg>
.Laft_no_regfix:

    # x0 = packed trap code
    xor edi, edi
    mov esi, dword ptr [r13 + 4]
    call a64_mov_imm64

    # In --release mode, x3 = function name ptr
    cmp r15d, -1
    je .Laft_call
    mov edi, 3
    mov esi, r15d
    call a64_emit_adr_rodata

.Laft_call:
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Laft_call_single
    or qword ptr [rip + g_used_helpers], HBIT_TRAP
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx r14d, byte ptr [rax + FN_OFF_MOD]
    lea rcx, [rip + a64_mod_trap]
    mov dword ptr [rcx + r14 * 4], 1
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000                     # bl <mod_trap>
    call a64_emit32
    mov edi, r8d
    mov esi, PATCH_TRAP_MOD
    mov edx, r14d
    xor ecx, ecx
    call patch_add
    jmp .Laft_next

.Laft_call_single:
    mov edi, HELPER_TRAP
    mov esi, HBIT_TRAP
    call a64_emit_bl_helper

.Laft_next:
    inc rbx
    jmp .Laft_loop

.Laft_reset:
    mov qword ptr [rip + a64_trap_cnt], 0
.Laft_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_wrap(edi=type): truncate/extend x0 to narrow type width
a64_emit_wrap:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_U16; je 5f
    cmp edi, TY_U32; je 6f
    ret
1:  mov edi, 0x93401C00; jmp a64_emit32     # sxtb x0, w0
2:  mov edi, 0x93403C00; jmp a64_emit32     # sxth x0, w0
3:  mov edi, 0x93407C00; jmp a64_emit32     # sxtw x0, w0
4:  mov edi, 0x92401C00; jmp a64_emit32     # and x0, x0, #0xFF
5:  mov edi, 0x92403C00; jmp a64_emit32     # and x0, x0, #0xFFFF
6:  mov edi, 0x2A0003E0; jmp a64_emit32     # mov w0, w0

# a64_emit_norm_check(edi=type): for narrow types, trap TRAP_OVERFLOW unless x0 is in range
a64_emit_norm_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne a64_emit_wrap
    cmp edi, TY_I8
    jb 9f
    cmp edi, TY_U32
    ja 9f
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_U16; je 5f
    # TY_U32: mov w2, w0
    mov edi, 0x2A0003E2
    jmp 7f
1:  mov edi, 0x93401C02; jmp 7f             # sxtb x2, w0
2:  mov edi, 0x93403C02; jmp 7f             # sxth x2, w0
3:  mov edi, 0x93407C02; jmp 7f             # sxtw x2, w0
4:  mov edi, 0x92401C02; jmp 7f             # and x2, x0, #0xFF
5:  mov edi, 0x92403C02                     # and x2, x0, #0xFFFF
7:  call a64_emit32
    mov edi, 0xEB02001F                     # cmp x0, x2
    call a64_emit32
    mov edi, 1                              # b.ne
    mov esi, TRAP_OVERFLOW
    jmp a64_emit_bcond_trap
9:  ret

# a64_emit_clamp(edi=type): clamp x0 to [MIN, MAX] of narrow type
a64_emit_clamp:
    push rbx
    mov ebx, edi
    mov edi, 2
    lea rax, [rip + g_ty_max]
    mov rsi, qword ptr [rax + rbx * 8]
    call a64_mov_imm64
    mov edi, 0xEB02001F                     # cmp x0, x2
    call a64_emit32
    mov edi, 0x9A80C040                     # csel x0, x2, x0, gt
    call a64_emit32
    mov edi, 2
    lea rax, [rip + g_ty_min]
    mov rsi, qword ptr [rax + rbx * 8]
    call a64_mov_imm64
    mov edi, 0xEB02001F                     # cmp x0, x2
    call a64_emit32
    mov edi, 0x9A80B040                     # csel x0, x2, x0, lt
    call a64_emit32
    pop rbx
    ret

# a64_try_const_divmod(rdi=lhs_idx, rsi=imm, edx=op_tok, ecx=aux_ty, r8d=dst_xreg) -> eax=1 emitted
# Checked x<dst> = lhs / imm or lhs % imm for constant power-of-two divisors (i64/u64).
# A power-of-two divisor >= 1 cannot trap: it is never zero and never -1.
a64_try_const_divmod:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    mov ebx, ecx
    mov r15d, r8d
    and r15d, 31
    cmp ebx, TY_I64
    je .Latcd_signed_chk
    cmp ebx, TY_U64
    jne .Latcd_no
    test r13, r13
    jz .Latcd_no
    jmp .Latcd_pow2
.Latcd_signed_chk:
    test r13, r13
    jle .Latcd_no
.Latcd_pow2:
    lea rax, [r13 - 1]
    test r13, rax
    jnz .Latcd_magic
    bsf rcx, r13
    cmp ebx, TY_I64
    jne 1f
    cmp ecx, 62
    ja .Latcd_no
1:
    mov rdi, r12
    call a64_try_ireg
    cmp eax, 0
    jge 2f
    mov rdi, r12
    call a64_emit_expr
    xor eax, eax
2:  mov r9d, eax
    bsf r10, r13
    test r10d, r10d
    jnz .Latcd_k_gt0
    cmp r14d, TOK_PERCENT
    je .Latcd_mod1
    cmp r9d, r15d
    je .Latcd_yes
    mov eax, r9d; shl eax, 16
    or eax, r15d
    or eax, 0xAA0003E0
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_magic:
    # Non-power-of-two positive constant i64 divisor d > 1 -> Granlund-Montgomery magic multiply!
    cmp ebx, TY_I64
    jne .Latcd_no
    cmp r13, 1
    jle .Latcd_no
    mov rdi, r12
    call a64_try_ireg
    cmp eax, 0
    jge 3f
    mov rdi, r12
    call a64_emit_expr
    xor eax, eax
3:  mov r9d, eax
    call a64_emit_const_divmod_magic
    jmp .Latcd_yes
.Latcd_mod1:
    mov eax, r15d
    or eax, 0xD2800000
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_k_gt0:
    cmp ebx, TY_U64
    je .Latcd_unsigned
    cmp r14d, TOK_SLASH
    je .Latcd_sdiv
    # Signed modulo by 2^k: q = (x + ((x >> 63) & (2^k - 1))) >> k; r = x - (q << k)
    cmp r10d, 1
    jne 1f
    # k == 1: add x2, xR, xR, lsr #63
    mov eax, r9d; shl eax, 16
    or eax, 0x8B40FC02                       # add x2, xR, xR, lsr #63
    mov edx, r9d; shl edx, 5
    or eax, edx
    mov edi, eax; call a64_emit32
    jmp 2f
1:  mov edi, 0x937FFC02                      # asr x2, xR, #63
    mov eax, r9d; shl eax, 5; or edi, eax
    call a64_emit32
    mov eax, r10d; dec eax; shl eax, 10      # and x2, x2, #(k-1 mask)  -- k <= 63
    or eax, 0x92400042
    mov edi, eax; call a64_emit32
    mov eax, r9d; shl eax, 5
    or eax, 0x8B020002                       # add x2, xR, x2
    mov edi, eax; call a64_emit32
2:  mov eax, r10d; shl eax, 16
    or eax, 0x9340FC42                       # asr x2, x2, #k
    mov edi, eax; call a64_emit32
    mov eax, 64; sub eax, r10d; and eax, 63; shl eax, 16
    mov ecx, 63; sub ecx, r10d; shl ecx, 10
    or eax, ecx; or eax, 0xD3400042          # lsl x2, x2, #k
    mov edi, eax; call a64_emit32
    mov eax, r9d; shl eax, 5
    or eax, r15d
    or eax, 0xCB020000                       # sub xDst, xR, x2
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_sdiv:
    # Signed division by 2^k using x2 scratch: (x + ((x >> 63) & (2^k - 1))) >> k
    cmp r10d, 1
    jne 1f
    mov eax, r9d; shl eax, 16
    mov edx, r9d; shl edx, 5
    or eax, edx
    or eax, 0x8B40FC02                       # add x2, xR, xR, lsr #63
    mov edi, eax; call a64_emit32
    jmp 2f
1:  mov edi, 0x937FFC02                      # asr x2, xR, #63
    mov eax, r9d; shl eax, 5; or edi, eax
    call a64_emit32
    mov eax, r10d; dec eax; shl eax, 10
    or eax, 0x92400042                       # and x2, x2, #(2^k - 1)
    mov edi, eax; call a64_emit32
    mov eax, r9d; shl eax, 5
    or eax, 0x8B020002                       # add x2, xR, x2
    mov edi, eax; call a64_emit32
2:  mov eax, r10d; shl eax, 16
    or eax, r15d
    or eax, 0x9340FC40                       # asr xDst, x2, #k (Rn=2)
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_unsigned:
    cmp r14d, TOK_SLASH
    je .Latcd_udiv
    mov eax, r10d; dec eax; shl eax, 10
    mov edx, r9d; shl edx, 5; or eax, edx
    or eax, r15d
    or eax, 0x92400000
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_udiv:
    mov eax, r10d; shl eax, 16
    mov edx, r9d; shl edx, 5; or eax, edx
    or eax, r15d
    or eax, 0xD340FC00
    mov edi, eax; call a64_emit32
.Latcd_yes:
    mov eax, 1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Latcd_no:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_binop(edi=op_tok, esi=operand_type): x0 = x0 <op> x1 with full runtime checks
a64_emit_binop:
    push rbx
    push r15
    mov ebx, edi
    mov r15d, esi

    cmp r15d, TY_F32;        je .Lab_float
    cmp r15d, TY_F64;        je .Lab_float
    cmp ebx, TOK_PLUS;       je .Lab_add
    cmp ebx, TOK_MINUS;      je .Lab_sub
    cmp ebx, TOK_STAR;       je .Lab_mul
    cmp ebx, TOK_SLASH;      je .Lab_div
    cmp ebx, TOK_PERCENT;    je .Lab_div
    cmp ebx, TOK_AMP;        je .Lab_and
    cmp ebx, TOK_PIPE;       je .Lab_or
    cmp ebx, TOK_CARET;      je .Lab_xor
    cmp ebx, TOK_SHL;        je .Lab_shift
    cmp ebx, TOK_SHR;        je .Lab_shift
    cmp ebx, TOK_PLUS_WRAP;  je .Lab_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lab_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lab_mulw
    cmp ebx, TOK_PLUS_SAT;   je .Lab_adds
    cmp ebx, TOK_MINUS_SAT;  je .Lab_subs
    cmp ebx, TOK_STAR_SAT;   je .Lab_muls
    jmp .Lab_ret

.Lab_add:
    mov edi, 0xAB010000                     # adds x0, x0, x1
    call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 2f
    cmp r15d, TY_I64
    jne 1f
    mov edi, 6                              # b.vs
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    jmp .Lab_ret
1:  cmp r15d, TY_U64
    jne 2f
    mov edi, 2                              # b.cs (carry = unsigned add overflow)
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    jmp .Lab_ret
2:  mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret

.Lab_sub:
    mov edi, 0xEB010000                     # subs x0, x0, x1
    call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 2f
    cmp r15d, TY_I64
    jne 1f
    mov edi, 6                              # b.vs
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    jmp .Lab_ret
1:  cmp r15d, TY_U64
    jne 2f
    mov edi, 3                              # b.cc (no carry = unsigned borrow/underflow)
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    jmp .Lab_ret
2:  mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret

.Lab_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lab_mul_unchecked
    cmp r15d, TY_I64
    je .Lab_mul_i64
    cmp r15d, TY_U64
    je .Lab_mul_u64
.Lab_mul_unchecked:
    mov edi, 0x9B017C00                     # mul x0, x0, x1
    call a64_emit32
    mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret
.Lab_mul_i64:
    mov edi, 0x9B017C02; call a64_emit32    # mul x2, x0, x1
    mov edi, 0x9B417C03; call a64_emit32    # smulh x3, x0, x1
    mov edi, 0xEB82FC7F; call a64_emit32    # cmp x3, x2, asr #63
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    mov edi, 1                              # b.ne
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    jmp .Lab_ret
.Lab_mul_u64:
    mov edi, 0x9B017C02; call a64_emit32    # mul x2, x0, x1
    mov edi, 0x9BC17C03; call a64_emit32    # umulh x3, x0, x1
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    mov edi, 3
    call a64_emit_cbnz_ph
    mov edi, eax
    mov esi, TRAP_OVERFLOW
    call a64_record_trap
    jmp .Lab_ret

.Lab_div:
    mov edi, 1
    call a64_emit_cbz_ph
    mov edi, eax
    mov esi, TRAP_DIV0
    call a64_record_trap
    cmp r15d, TY_U64
    je .Lab_udiv
    # For signed i64 div, also trap INT64_MIN / -1 as overflow
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lab_sdiv
    cmp r15d, TY_I64
    jne .Lab_sdiv
    cmp ebx, TOK_SLASH
    jne .Lab_sdiv
    mov edi, 0xB100043F; call a64_emit32    # cmn x1, #1 (x1 == -1?)
    mov edi, 1                              # b.ne skip
    call a64_emit_bcond_ph
    push rax
    mov edi, 2
    mov rsi, 0x8000000000000000
    call a64_mov_imm64
    mov edi, 0xEB02001F; call a64_emit32    # cmp x0, x2
    mov edi, 0                              # b.eq trap_ovf
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    pop rdi
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
.Lab_sdiv:
    mov edi, 0x9AC10C02; call a64_emit32    # sdiv x2, x0, x1
    jmp .Lab_div_fin
.Lab_udiv:
    mov edi, 0x9AC10802; call a64_emit32    # udiv x2, x0, x1
.Lab_div_fin:
    cmp ebx, TOK_PERCENT
    je .Lab_mod_fin
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret
.Lab_mod_fin:
    mov edi, 0x9B018040; call a64_emit32    # msub x0, x2, x1, x0
    jmp .Lab_ret

.Lab_and:
    mov edi, 0x8A010000; call a64_emit32; jmp .Lab_ret
.Lab_or:
    mov edi, 0xAA010000; call a64_emit32; jmp .Lab_ret
.Lab_xor:
    mov edi, 0xCA010000; call a64_emit32; jmp .Lab_ret

.Lab_shift:
    lea rax, [rip + g_ty_width]
    movzx edi, byte ptr [rax + r15]
    shl edi, 10
    or edi, 0xF100003F                      # cmp x1, #width
    call a64_emit32
    mov edi, 2                              # b.hs (unsigned >= width catches < 0 too)
    mov esi, TRAP_SHIFT
    call a64_emit_bcond_trap
    cmp ebx, TOK_SHR
    je .Lab_shr
    mov edi, 0x9AC12000; call a64_emit32    # lslv x0, x0, x1
    mov edi, r15d
    call a64_emit_wrap
    jmp .Lab_ret
.Lab_shr:
    lea rax, [rip + g_ty_unsigned]
    cmp byte ptr [rax + r15], 0
    jne 1f
    mov edi, 0x9AC12800; call a64_emit32    # asrv x0, x0, x1
    jmp .Lab_ret
1:  mov edi, 0x9AC12400; call a64_emit32    # lsrv x0, x0, x1
    jmp .Lab_ret

.Lab_addw:
    mov edi, 0x8B010000; call a64_emit32
    mov edi, r15d; call a64_emit_wrap; jmp .Lab_ret
.Lab_subw:
    mov edi, 0xCB010000; call a64_emit32
    mov edi, r15d; call a64_emit_wrap; jmp .Lab_ret
.Lab_mulw:
    mov edi, 0x9B017C00; call a64_emit32
    mov edi, r15d; call a64_emit_wrap; jmp .Lab_ret

.Lab_adds:
    mov edi, 0xAB010000; call a64_emit32    # adds x0, x0, x1
    cmp r15d, TY_U64; je .Lab_sat_u64_max
    cmp r15d, TY_I64; jne .Lab_sat_narrow
    # i64 overflow: result is MAX if x1 >= 0 else MIN (MAX ^ (x1 >> 63))
    mov edi, 7                              # b.vc ok
    call a64_emit_bcond_ph
    push rax
    mov edi, 2
    mov rsi, 0x7FFFFFFFFFFFFFFF
    call a64_mov_imm64
    mov edi, 0xCA81FC40; call a64_emit32    # eor x0, x2, x1, asr #63
    pop rdi
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    jmp .Lab_ret

.Lab_subs:
    mov edi, 0xEB010000; call a64_emit32    # subs x0, x0, x1
    cmp r15d, TY_U64; jne 1f
    # u64 underflow (cc): clamp to 0
    mov edi, 0x9A9F2000; call a64_emit32    # csel x0, x0, xzr, cs
    jmp .Lab_ret
1:  cmp r15d, TY_I64; jne .Lab_sat_narrow
    # i64 overflow: MAX if x1 < 0 else MIN -> MAX ^ ~(x1 >> 63) -> eon x0, x2, x1, asr #63
    mov edi, 7                              # b.vc ok
    call a64_emit_bcond_ph
    push rax
    mov edi, 2
    mov rsi, 0x7FFFFFFFFFFFFFFF
    call a64_mov_imm64
    mov edi, 0xCAA1FC40; call a64_emit32    # eon x0, x2, x1, asr #63
    pop rdi
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    jmp .Lab_ret

.Lab_muls:
    cmp r15d, TY_U64; jne 1f
    mov edi, 0x9B017C02; call a64_emit32    # mul x2, x0, x1
    mov edi, 0x9BC17C03; call a64_emit32    # umulh x3, x0, x1
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    mov edi, 0xF100007F; call a64_emit32    # cmp x3, #0
    mov edi, 0xDA9F0000; call a64_emit32    # csinv x0, x0, xzr, eq (~0 when x3 != 0)
    jmp .Lab_ret
1:  cmp r15d, TY_I64; jne .Lab_muls_narrow
    mov edi, 0xCA010004; call a64_emit32    # eor x4, x0, x1 (sign xor)
    mov edi, 0x9B017C02; call a64_emit32    # mul x2, x0, x1
    mov edi, 0x9B417C03; call a64_emit32    # smulh x3, x0, x1
    mov edi, 0xEB82FC7F; call a64_emit32    # cmp x3, x2, asr #63
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    mov edi, 0                              # b.eq ok
    call a64_emit_bcond_ph
    push rax
    mov edi, 2
    mov rsi, 0x7FFFFFFFFFFFFFFF
    call a64_mov_imm64
    mov edi, 0xCA84FC40; call a64_emit32    # eor x0, x2, x4, asr #63
    pop rdi
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    jmp .Lab_ret
.Lab_muls_narrow:
    mov edi, 0x9B017C00; call a64_emit32    # mul x0, x0, x1
    jmp .Lab_sat_narrow

.Lab_sat_u64_max:
    mov edi, 0xDA9F3000; call a64_emit32    # csinv x0, x0, xzr, cc (~0 when cs)
    jmp .Lab_ret

.Lab_sat_narrow:
    mov edi, r15d
    call a64_emit_clamp

.Lab_ret:
    pop r15
    pop rbx
    ret

.Lab_float:
    cmp r15d, TY_F32; je .Lab_f32
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x9E670021; call a64_emit32    # fmov d1, x1
    mov edi, 0x1E612800                     # fadd d0, d0, d1
    cmp ebx, TOK_PLUS;  je 1f
    mov edi, 0x1E613800                     # fsub
    cmp ebx, TOK_MINUS; je 1f
    mov edi, 0x1E610800                     # fmul
    cmp ebx, TOK_STAR;  je 1f
    mov edi, 0x1E611800                     # fdiv
1:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lab_ret
.Lab_f32:
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E270021; call a64_emit32    # fmov s1, w1
    mov edi, 0x1E212800                     # fadd s0, s0, s1
    cmp ebx, TOK_PLUS;  je 2f
    mov edi, 0x1E213800                     # fsub
    cmp ebx, TOK_MINUS; je 2f
    mov edi, 0x1E210800                     # fmul
    cmp ebx, TOK_STAR;  je 2f
    mov edi, 0x1E211800                     # fdiv
2:  call a64_emit32
    mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Lab_ret

# a64_emit_vec_ptr(edi=var_id, esi=dst_reg): sets x<dst_reg> = &vec (preserves x0 if dst_reg != 0)
a64_emit_vec_ptr:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    call a64_var_type
    test eax, VMETA_BYREF
    jnz 1f
    mov edi, ebx
    mov esi, r12d
    call a64_lea_var
    pop r12
    pop rbx
    ret
1:  mov edi, ebx
    mov esi, r12d
    call a64_load_var
    pop r12
    pop rbx
    ret

# a64_emit_elem_addr(edi=base var_id, esi=arr_or_slice_or_vec_type, edx=1 to bounds-check)
# Input: x0 = index. Output: x3 = element address. Clobbers x1, x2, x3, x9.
a64_emit_elem_addr:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    xor r13d, r13d
1:  movzx eax, r12b
    cmp eax, TY_SLICE_BASE
    jb .Laea_vec
    cmp eax, TY_ARRAY_BASE
    jb .Laea_slice

    # Fixed array [T; N]
    test r13d, r13d
    jz .Laea_arr_addr
    mov edi, 2
    mov esi, r12d
    shr esi, 16                             # N
    call a64_mov_imm64
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (index for trap)
    mov edi, 0xEB02001F; call a64_emit32    # cmp x0, x2
    mov edi, 2                              # b.hs trap_index
    mov esi, TRAP_INDEX
    call a64_emit_bcond_trap
.Laea_arr_addr:
    mov edi, ebx
    mov esi, 3                              # x3 = base addr
    call a64_lea_var
    jmp .Laea_scale

.Laea_vec:
    mov edi, ebx
    mov esi, 3
    call a64_emit_vec_ptr                   # x3 = &vec (x0 = index preserved)
    test r13d, r13d
    jz .Laea_vec_ptr
    mov edi, 0xF9400462; call a64_emit32    # ldr x2, [x3, #8] (len)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (index for trap)
    mov edi, 0xEB02001F; call a64_emit32    # cmp x0, x2
    mov edi, 2                              # b.hs trap_index
    mov esi, TRAP_INDEX
    call a64_emit_bcond_trap
.Laea_vec_ptr:
    mov edi, 0xF9400063; call a64_emit32    # ldr x3, [x3, #0] (data ptr)
    jmp .Laea_scale

.Laea_slice:
    test r13d, r13d
    jz .Laea_slice_ptr
    lea edi, [ebx + 1]                      # length variable
    mov esi, 2                              # x2 = len
    call a64_load_var
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (index for trap)
    mov edi, 0xEB02001F; call a64_emit32    # cmp x0, x2
    mov edi, 2                              # b.hs trap_index
    mov esi, TRAP_INDEX
    call a64_emit_bcond_trap
.Laea_slice_ptr:
    mov edi, ebx
    mov esi, 3                              # x3 = ptr
    call a64_load_var

.Laea_scale:
    # x3 = x3 + x0 * elem_size
    movzx eax, r12b
    cmp eax, TY_VEC_AGG
    je .Laea_agg_mul
    and eax, 15
    lea rcx, [rip + .La64_size_log]
    movzx eax, byte ptr [rcx + rax]
    shl eax, 10
    or eax, 0x8B000063                      # add x3, x3, x0, lsl #shift
    mov edi, eax
    call a64_emit32
    jmp .Laea_ret
.Laea_agg_mul:
    mov edi, r12d
    call ty_vec_elem
    mov edi, eax
    call ty_elem_stride
    mov esi, eax
    mov edi, 9                              # x9 = elem_sz
    call a64_mov_imm64
    mov edi, 0x9B090C03; call a64_emit32    # madd x3, x0, x9, x3
.Laea_ret:
    pop r13
    pop r12
    pop rbx
    ret

# a64_load_x3(edi=elem_type): x0 = [x3]
a64_load_x3:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_BOOL; je 4f
    cmp edi, TY_U16; je 5f
    cmp edi, TY_U32; je 6f
    cmp edi, TY_F32; je 6f
    mov edi, 0xF9400060; jmp a64_emit32     # ldr x0, [x3]
1:  mov edi, 0x39800060; jmp a64_emit32     # ldrsb x0, [x3]
2:  mov edi, 0x79800060; jmp a64_emit32     # ldrsh x0, [x3]
3:  mov edi, 0xB9800060; jmp a64_emit32     # ldrsw x0, [x3]
4:  mov edi, 0x39400060; jmp a64_emit32     # ldrb w0, [x3]
5:  mov edi, 0x79400060; jmp a64_emit32     # ldrh w0, [x3]
6:  mov edi, 0xB9400060; jmp a64_emit32     # ldr w0, [x3]

# a64_store_x3(edi=elem_type): [x3] = x0
a64_store_x3:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U32; je 3f
    cmp edi, TY_F32; je 3f
    mov edi, 0xF9000060; jmp a64_emit32     # str x0, [x3]
1:  mov edi, 0x39000060; jmp a64_emit32     # strb w0, [x3]
2:  mov edi, 0x79000060; jmp a64_emit32     # strh w0, [x3]
3:  mov edi, 0xB9000060; jmp a64_emit32     # str w0, [x3]

# a64_patch_loop_jumps(rdi=target_off, rsi=offs_arr, rdx=depths_arr, rcx=cnt_ptr)
a64_patch_loop_jumps:
    push rbx
    push r12
    push r13
    mov r12, qword ptr [rcx]
    mov r13, qword ptr [rip + a64_loop_depth]
    xor r8d, r8d
    xor r9d, r9d
.Laplj_loop:
    cmp r8, r12
    jae .Laplj_done
    mov eax, dword ptr [rdx + r8 * 4]
    cmp rax, r13
    jne .Laplj_keep
    push rdi
    push rsi
    push rdx
    push rcx
    push r8
    push r9
    mov ebx, dword ptr [rsi + r8 * 4]
    mov rsi, rdi
    mov edi, ebx
    call a64_patch_b26
    pop r9
    pop r8
    pop rcx
    pop rdx
    pop rsi
    pop rdi
    jmp .Laplj_next
.Laplj_keep:
    mov ebx, dword ptr [rsi + r8 * 4]
    mov dword ptr [rsi + r9 * 4], ebx
    mov dword ptr [rdx + r9 * 4], eax
    inc r9
.Laplj_next:
    inc r8
    jmp .Laplj_loop
.Laplj_done:
    mov qword ptr [rcx], r9
    pop r13
    pop r12
    pop rbx
    ret

# --- Top-Level Entrypoint: arm64_codegen() -> rax (0 ok, -1 err) ---
.global arm64_codegen
arm64_codegen:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    call cg_detect_prog_mt
    mov qword ptr [rip + a64_loop_depth], 0
    mov qword ptr [rip + a64_str_active], 0
    mov qword ptr [rip + a64_brk_cnt], 0
    mov qword ptr [rip + a64_cnt_cnt], 0
    mov qword ptr [rip + a64_try_frame], 0
    mov qword ptr [rip + a64_trap_cnt], 0
    mov qword ptr [rip + a64_f64_cnt], 0
    lea rdi, [rip + a64_mod_trap]
    mov esi, MOD_MAX * 4
    call mem_zero

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1
    jne .La64_has_main
    lea rdi, [rip + .La64_main]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    jne .La64_has_main

    mov edi, STDERR_FD
    lea rsi, [rip + .La64_no_main]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret

.La64_has_main:
    mov r12, rax

    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .La64_uefi_entry

    # If os.argc/arg/env is used (on POSIX), reserve [bss+0x60000..0x61000) and capture argc/argv/envp
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_skip_os_save
    cmp qword ptr [rip + g_os_used], 0
    je .La64_skip_os_save
    mov qword ptr [rip + g_bss_size], 0x61000
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, ebx; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .La64_os_save_mac
    # Linux ARM64 _start stack: [sp]=argc, sp+8=argv, argv+argc*8+8=envp
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0xF9000109; call a64_emit32    # str x9, [x8, #0]
    mov edi, 0x910023EA; call a64_emit32    # add x10, sp, #8
    mov edi, 0xF900050A; call a64_emit32    # str x10, [x8, #8]
    mov edi, 0x8B090D4B; call a64_emit32    # add x11, x10, x9, lsl #3
    mov edi, 0x9100216B; call a64_emit32    # add x11, x11, #8
    mov edi, 0xF900090B; call a64_emit32    # str x11, [x8, #16]
    jmp .La64_skip_os_save
.La64_os_save_mac:
    # macOS ARM64 LC_MAIN passes x0=argc, x1=argv, x2=envp
    mov edi, 0xF9000100; call a64_emit32    # str x0, [x8, #0]
    mov edi, 0xF9000501; call a64_emit32    # str x1, [x8, #8]
    mov edi, 0xF9000902; call a64_emit32    # str x2, [x8, #16]
.La64_skip_os_save:

    # _start: bl main -> exit(0 or x0)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000                     # bl main
    call a64_emit32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    xor ecx, ecx
    call patch_add

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 1f
    mov edi, 0xD2800000                     # movz x0, #0
    call a64_emit32
1:  cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_win_exit
    mov edi, 93                             # Linux SYS_exit_group / SYS_exit
    mov esi, 1                              # macOS SYS_exit
    call a64_emit_syscall
    jmp .La64_emit_fns
.La64_win_exit:
    mov edi, WIN_IAT_EXIT_PROCESS
    call a64_emit_win_call
    jmp .La64_emit_fns

.La64_uefi_entry:
    # UEFI AArch64 entry: EFI_STATUS efi_main(x0=ImageHandle, x1=SystemTable)
    # Save AAPCS64 callee-saved registers (x19..x30 = 96B, 16-byte aligned)
    mov edi, 0xA9BA7BFD; call a64_emit32    # stp x29, x30, [sp, #-96]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xA90573FB; call a64_emit32    # stp x27, x28, [sp, #80]
    mov edi, 0x910003FD; call a64_emit32    # mov x29, sp

    # Store ImageHandle, SystemTable, SystemTable->ConOut ([x1, #0x40]), and saved sp into .data
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9000100; call a64_emit32    # str x0, [x8, #0]   (UEFI_DATA_IMGH)
    mov edi, 0xF9000501; call a64_emit32    # str x1, [x8, #8]   (UEFI_DATA_SYSTAB)
    mov edi, 0xF9402029; call a64_emit32    # ldr x9, [x1, #64]  (SystemTable->ConOut)
    mov edi, 0xF9000909; call a64_emit32    # str x9, [x8, #16]  (UEFI_DATA_CONOUT)
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp
    mov edi, 0xF9000D0A; call a64_emit32    # str x10, [x8, #24] (UEFI_DATA_RSP)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000; call a64_emit32    # bl main
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, r12d; xor ecx, ecx; call patch_add

    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 2f
    mov edi, 0xD2800000; call a64_emit32    # movz x0, #0 (EFI_SUCCESS)
2:  call a64_emit_uefi_epilogue

.La64_emit_fns:
    # Transitive Dead Function Elimination (DCE) starting from main (r12) + any @test fns
    mov rdi, r12
    call a64_compute_reach
    # Emit only reachable functions
    xor r12d, r12d
.La64_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .La64_helpers
    lea rcx, [rip + a64_fn_reach]
    cmp byte ptr [rcx + r12], 0
    je .La64_fn_next
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .La64_fn_next
    mov rdi, r12
    call a64_emit_fn
.La64_fn_next:
    inc r12
    jmp .La64_fn_loop

.La64_helpers:
    call a64_emit_runtime_helpers

    # Apply all patches (PATCH_CALL_FN, PATCH_RODATA, PATCH_HELPER, PATCH_TRAP_MOD)
    xor r12d, r12d
    mov r13, qword ptr [rip + g_patch_count]
    mov r14, qword ptr [rip + g_code_buf]
    mov r15, qword ptr [rip + g_code_len]
.La64_ploop:
    cmp r12, r13
    jae .La64_ok
    mov rax, r12
    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov r8d, dword ptr [rax + PATCH_OFF_TARGET]

    cmp edx, PATCH_CALL_FN;  je .La64_p_fn
    cmp edx, PATCH_HELPER;   je .La64_p_helper
    cmp edx, PATCH_TRAP_MOD; je .La64_p_trap
    cmp edx, PATCH_RODATA;   je .La64_p_rodata
    cmp edx, PATCH_EXTERN;   je .La64_p_extern
    cmp edx, PATCH_DATA;     je .La64_p_bss
    cmp edx, PATCH_BSS;      je .La64_p_bss
    cmp edx, PATCH_IAT;      je .La64_p_iat
    jmp .La64_p_next

.La64_p_fn:
    mov rax, r8; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F000000
    cmp eax, 0x10000000
    je .La64_p_fn_adr
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next
.La64_p_fn_adr:
    mov rax, rsi
    sub rax, rcx
    mov edi, eax; and edi, 3; shl edi, 29
    mov esi, eax; sar esi, 2; and esi, 0x7FFFF; shl esi, 5
    or edi, esi
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F00001F
    or eax, edi
    mov dword ptr [r14 + rcx], eax
    jmp .La64_p_next

.La64_p_helper:
    lea r9, [rip + g_helper_offs]
    mov esi, dword ptr [r9 + r8 * 8]
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next

.La64_p_trap:
    lea r9, [rip + a64_mod_trap]
    mov esi, dword ptr [r9 + r8 * 4]
    dec esi
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next

.La64_p_rodata:
    # Patch `adr xd, delta` where delta = (code_len + ro_off) - insn_off
    lea rax, [r15 + r8]
    sub rax, rcx                            # delta
    mov edi, eax
    and edi, 3
    shl edi, 29                             # immlo
    mov esi, eax
    sar esi, 2
    and esi, 0x7FFFF
    shl esi, 5                              # immhi
    or edi, esi
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F00001F                     # preserve op + rd
    or eax, edi
    mov dword ptr [r14 + rcx], eax
    jmp .La64_p_next

.La64_p_extern:
    mov edi, STDERR_FD
    lea rsi, [rip + .La64_ext_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret

.La64_p_iat:
    # Patch `adrp x16, idata_page` for Windows ARM64 PE32+ (.idata RVA = data_rva + data_vsize)
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0xFFF
    and rax, -0x1000
    add rax, 0x1000                         # data_rva
    mov r9, qword ptr [rip + g_bss_size]
    add r9, 64 + 0xFFF
    and r9, -0x1000
    cmp r9, 0x1000
    jae 1f
    mov r9d, 0x1000
1:  add rax, r9                             # idata_rva
    lea r9, [rcx + 0x1000]                  # pc_rva
    jmp .La64_pb_enc

.La64_p_bss:
    # Patch `adrp xd, page_delta` to the 4 KiB-aligned RW .data/.bss base address
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .La64_pb_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_pb_uefi
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .La64_pb_mac
    # Linux ARM64 ELF64 (2 phdrs -> code at 0x400000 + 176, bss at 0x400000 + align_up_4k(176+code+ro))
    lea rax, [r15 + 176]
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0xFFF
    and rax, -0x1000
    add rax, 0x400000                       # bss_va
    lea r9, [rcx + 0x400000 + 176]          # pc_va
    jmp .La64_pb_enc
.La64_pb_uefi:
    # UEFI ARM64 PE32+: .text at RVA 0x1000, .data at RVA 0x1000 + align_up_4k(code+ro)
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0xFFF
    and rax, -0x1000
    add rax, 0x1000                         # data_rva
    lea r9, [rcx + 0x1000]                  # pc_rva
    jmp .La64_pb_enc
.La64_pb_mac:
    # macOS ARM64 Mach-O (__DATA -> code at 0x1000002C0, bss at 0x100000000 + align_up_16k(0x2C0+code+ro))
    lea rax, [r15 + 0x2C0]
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0x3FFF
    and rax, -0x4000
    mov r9, 0x100000000
    add rax, r9                             # bss_va
    lea r9, [r9 + rcx + 0x2C0]              # pc_va
.La64_pb_enc:
    shr rax, 12
    shr r9, 12
    sub rax, r9                             # page_delta (in 4 KiB pages)
    mov edi, eax
    and edi, 3
    shl edi, 29                             # immlo
    mov esi, eax
    sar esi, 2
    and esi, 0x7FFFF
    shl esi, 5                              # immhi
    or edi, esi
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F00001F
    or eax, edi
    mov dword ptr [r14 + rcx], eax
    jmp .La64_p_next

.La64_p_next:
    inc r12
    jmp .La64_ploop

.La64_ok:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0
    je .La64_ret
    mov rax, -1
.La64_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# --- Function Emitter ---
a64_emit_epilogue:
    # A scalar return can bypass several loop exits. Rewind the outer
    # mark before restoring the frame. The scope helper preserves x0/d0.
    mov rax, qword ptr [rip + a64_str_active]
    test eax, eax
    jz .Laepi_no_scope
    push rbx
    mov rbx, rax
1:  dec rbx
    jz 2f
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    jmp 1b
2:  call a64_rewind_loop_strings
    pop rbx
.Laepi_no_scope:
    cmp qword ptr [rip + a64_cur_fn_has_drop], 0
    je .Laepi_done
    push rbx
    push r12
    push r13
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov ebx, dword ptr [rax + FN_OFF_RET_TYPE]
    cmp ebx, TY_F64
    jne 5f
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    jmp 6f
5:  call a64_push_x0                        # preserve return value in x0
6:  mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx r12d, word ptr [rax + FN_OFF_NVARS]
    cmp r12d, A64_MAX_VARS
    jbe 1f
    mov r12d, A64_MAX_VARS
1:  xor r13d, r13d
2:  cmp r13d, r12d
    jae 4f
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + r13 * 4]
    test eax, VMETA_BYREF
    jnz 3f
    movzx eax, al
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_SLICE_BASE
    jae 3f
    mov edi, r13d
    xor esi, esi
    call a64_lea_var                        # x0 = &v
    mov edi, HELPER_VEC_FREE
    xor esi, esi
    call a64_emit_bl_helper
3:  inc r13d
    jmp 2b
4:  cmp ebx, TY_F64
    jne 41f
    mov edi, 0xFC4107E0; call a64_emit32    # ldr d0, [sp], #16
    jmp 42f
41: xor edi, edi
    call a64_pop                            # restore return value x0
42: pop r13
    pop r12
    pop rbx
.Laepi_done:
    cmp qword ptr [rip + a64_has_frame], 0
    jne 10f
    mov edi, 0xD65F03C0; call a64_emit32    # zero-frame leaf ret
    ret
10: push rbx
    mov rax, qword ptr [rip + a64_save_bytes]
    test eax, eax
    jnz 11f
    mov edi, 0x910003BF; call a64_emit32    # mov sp, x29
    jmp 12f
11: shl eax, 10
    or eax, 0xD10003BF                      # sub sp, x29, #save_bytes
    mov edi, eax
    call a64_emit32
12: # Pop callee-saved d8..d31 pairs in reverse (p = 11..0)
    mov ebx, 11
13: cmp ebx, 0
    jl 14f
    mov rax, qword ptr [rip + a64_used_fp_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 131f
    lea edx, [ecx + 8]                      # dA = 8 + 2*p
    lea edi, [edx + 1]                      # dB = dA + 1
    shl edi, 10
    or edi, edx
    or edi, 0x6CC103E0                      # ldp dA, dB, [sp], #16
    call a64_emit32
131:dec ebx
    jmp 13b
14: # Pop callee-saved x19..x28 pairs in reverse (p = 4..0)
    mov ebx, 4
15: cmp ebx, 0
    jl 16f
    mov rax, qword ptr [rip + a64_used_int_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 151f
    lea edx, [ecx + 19]                     # xA = 19 + 2*p
    lea edi, [edx + 1]                      # xB = xA + 1
    shl edi, 10
    or edi, edx
    or edi, 0xA8C103E0                      # ldp xA, xB, [sp], #16
    call a64_emit32
151:dec ebx
    jmp 15b
16: mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop rbx
    ret

# a64_compute_reach(rdi=main_idx): transitive Dead Function Elimination from main (+ @test fns)
a64_compute_reach:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    # Zero reach table
    mov rcx, qword ptr [rip + g_fn_count]
    cmp rcx, 2048; jbe 1f; mov ecx, 2048
1:  lea r8, [rip + a64_fn_reach]
    xor eax, eax
2:  cmp rax, rcx; jae 3f
    mov byte ptr [r8 + rax], 0
    inc rax; jmp 2b
3:
    xor r14d, r14d                          # r14 = worklist stack count
    # Seed main_idx
    cmp rdi, rcx; jae 4f
    mov byte ptr [r8 + rdi], 1
    lea r9, [rip + a64_dce_stack]
    mov dword ptr [r9], edi
    mov r14d, 1
4:  # Also seed any @test function
    xor ebx, ebx
5:  cmp rbx, rcx; jae 7f
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_TEST
    jz 6f
    cmp byte ptr [r8 + rbx], 0; jne 6f
    mov byte ptr [r8 + rbx], 1
    lea r9, [rip + a64_dce_stack]
    mov dword ptr [r9 + r14 * 4], ebx
    inc r14
6:  inc rbx; jmp 5b

7:  # Worklist loop
    test r14, r14; jz 9f
    dec r14
    lea r9, [rip + a64_dce_stack]
    mov ebx, dword ptr [r9 + r14 * 4]       # fn_idx
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz 7b
    mov eax, dword ptr [rax + FN_OFF_NODE]
    cmp eax, -1; je 7b
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]   # fn body node
    call a64_dce_walk
    jmp 7b
9:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_dce_mark(edi=fn_idx): mark fn reachable & push onto worklist (uses r14 as stack count)
a64_dce_mark:
    cmp rdi, qword ptr [rip + g_fn_count]; jae 1f
    cmp rdi, 2048; jae 1f
    lea r8, [rip + a64_fn_reach]
    cmp byte ptr [r8 + rdi], 0; jne 1f
    mov byte ptr [r8 + rdi], 1
    lea r9, [rip + a64_dce_stack]
    mov dword ptr [r9 + r14 * 4], edi
    inc r14
1:  ret

# a64_dce_walk(rdi=node_idx): walk AST node & siblings, marking called/referenced functions
a64_dce_walk:
    cmp rdi, 0; jle .Ladw_ret
    cmp rdi, qword ptr [rip + g_node_count]; jae .Ladw_ret
    push rbx; push r12
.Ladw_loop:
    cmp rdi, 0; jle .Ladw_done
    cmp rdi, qword ptr [rip + g_node_count]; jae .Ladw_done
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_KIND]

    cmp ebx, NODE_CALL; jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, BUILTIN_SYNC_SPAWN; je 10f
    cmp edi, BUILTIN_FN_PTR;     jne 11f
10: mov edi, dword ptr [r12 + NODE_OFF_AUX] # sync.spawn / fnPtr store target fn_idx in NODE_OFF_AUX
11: call a64_dce_mark
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    jmp .Ladw_next

1:  cmp ebx, NODE_CLOSURE; jne 2f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a64_dce_mark
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    jmp .Ladw_next

2:  # Single-child A only
    cmp ebx, NODE_ARRAY_LIT; je .Ladw_a
    cmp ebx, NODE_CAST; je .Ladw_a
    cmp ebx, NODE_UNARY; je .Ladw_a
    cmp ebx, NODE_RETURN; je .Ladw_a
    cmp ebx, NODE_EXPR_STMT; je .Ladw_a
    cmp ebx, NODE_BLOCK; je .Ladw_a
    cmp ebx, NODE_FIELD; je .Ladw_a
    cmp ebx, NODE_FIELD_INIT; je .Ladw_a
    cmp ebx, NODE_INDEX; je .Ladw_a
    cmp ebx, NODE_ENUM_VAL; je .Ladw_a
    cmp ebx, NODE_STRUCT_LIT; je .Ladw_a
    cmp ebx, NODE_OPT_WRAP; je .Ladw_a
    cmp ebx, NODE_RES_OK; je .Ladw_a
    cmp ebx, NODE_RES_ERR; je .Ladw_a
    cmp ebx, NODE_TRY_OP; je .Ladw_a
    cmp ebx, NODE_ASSIGN; je .Ladw_a
    cmp ebx, NODE_LET; je .Ladw_a

    # Two-child A + B (including NODE_CALL_IND where C is fn_ty, NOT a node!)
    cmp ebx, NODE_BINARY; je .Ladw_ab
    cmp ebx, NODE_WHILE; je .Ladw_ab
    cmp ebx, NODE_TRY; je .Ladw_ab
    cmp ebx, NODE_COALESCE; je .Ladw_ab
    cmp ebx, NODE_INDEX_ASSIGN; je .Ladw_ab
    cmp ebx, NODE_FIELD_ASSIGN; je .Ladw_ab
    cmp ebx, NODE_METHOD; je .Ladw_ab
    cmp ebx, NODE_CALL_IND; je .Ladw_ab

    # A + C (NODE_FOR_EACH)
    cmp ebx, NODE_FOR_EACH; jne 3f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_dce_walk
    jmp .Ladw_next

3:  # Three-child A + B + C (explicit whitelist only)
    cmp ebx, NODE_IF; je .Ladw_abc
    cmp ebx, NODE_FOR_RANGE; je .Ladw_abc
    cmp ebx, NODE_SWITCH; je .Ladw_abc
    cmp ebx, NODE_CASE; je .Ladw_abc

    # Four-child A + B + C + D (NODE_FOR: init, cond, step, body)
    cmp ebx, NODE_FOR; jne .Ladw_next
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call a64_dce_walk
    jmp .Ladw_next

.Ladw_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_dce_walk
    jmp .Ladw_next
.Ladw_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    jmp .Ladw_next
.Ladw_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk

.Ladw_next:
    movsxd rdi, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Ladw_loop
.Ladw_done:
    pop r12; pop rbx
.Ladw_ret:
    ret

# a64_emit_str_length() emits x0 = len(x0). The leaf helper uses only
# x0..x2. Cache a pointer and length in this invocation's own frame.
a64_emit_str_length:
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz .La64_len_slow
    push rbx
    shl edi, 10
    or edi, 0xD10003A3                      # sub x3, x29, #cache_off
    call a64_emit32
    mov edi, 0xF9400061; call a64_emit32    # ldr x1, [x3]
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 0x54000061; call a64_emit32    # b.ne miss
    mov edi, 0xF9400460; call a64_emit32    # ldr x0, [x3, #8]
    mov edi, 0x14000004; call a64_emit32    # b done
    mov edi, 0xF9000060; call a64_emit32    # miss: str x0, [x3]
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    pop rbx
    ret
.La64_len_slow:
    mov edi, HELPER_STR_LEN
    xor esi, esi
    jmp a64_emit_bl_helper

a64_emit_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + a64_cur_fn_idx], rdi
    mov r12, rdi
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]

    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + a64_cur_vmeta], rdx

    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]
    call a64_set_loc_tok
    mov eax, dword ptr [rip + a64_trap_loc]
    mov dword ptr [rip + a64_fn_loc], eax

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Pass 1: Pure Additive Recurrence Iterative Lowering (e.g. fib(n) -> O(n) checked loop!)
    call a64_try_emit_additive_rec
    test eax, eax
    jz .Laf_normal_fn
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
.Laf_normal_fn:
    # Analyze function: leaf detection, weighted int/FP register allocation, 3-pass stack layout
    mov qword ptr [rip + a64_inl_depth], 0
    mov qword ptr [rip + a64_inl_x_cur], 10
    mov qword ptr [rip + a64_inl_d_cur], 20
    mov qword ptr [rip + a64_inl_ret_active], 0
    mov qword ptr [rip + a64_inl_ret_cnt], 0
    mov qword ptr [rip + a64_inl_budget], 0
    mov qword ptr [rip + a64_fr_depth], 0
    mov qword ptr [rip + a64_hc_cnt], 0
    mov rdi, r12
    call a64_analyze_fn

    cmp qword ptr [rip + a64_has_frame], 0
    je .Laf_params                          # true zero-frame leaf: 0 prologue instructions!

    # Prologue: stp x29, x30, [sp, #-16]!; mov x29, sp
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0x910003FD; call a64_emit32

    # Save used callee-saved x19..x28 pairs (p = 0..4)
    xor ebx, ebx
.Laf_save_int:
    cmp ebx, 5
    jae .Laf_save_fp_init
    mov rax, qword ptr [rip + a64_used_int_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 1f
    lea edx, [ecx + 19]
    lea edi, [edx + 1]
    shl edi, 10
    or edi, edx
    or edi, 0xA9BF03E0                      # stp xA, xB, [sp, #-16]!
    call a64_emit32
1:  inc ebx
    jmp .Laf_save_int

.Laf_save_fp_init:
    # Save used callee-saved d8..d31 pairs (p = 0..11)
    xor ebx, ebx
.Laf_save_fp:
    cmp ebx, 12
    jae .Laf_sub_frame
    mov rax, qword ptr [rip + a64_used_fp_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 2f
    lea edx, [ecx + 8]
    lea edi, [edx + 1]
    shl edi, 10
    or edi, edx
    or edi, 0x6DBF03E0                      # stp dA, dB, [sp, #-16]!
    call a64_emit32
2:  inc ebx
    jmp .Laf_save_fp

.Laf_sub_frame:
    mov r9, qword ptr [rip + a64_frame_sz]
    test r9d, r9d
    jz .Laf_params
    cmp r9d, 4095
    ja .Laf_sub_big
    mov edi, r9d
    shl edi, 10
    or edi, 0xD10003FF                      # sub sp, sp, #frame_sz
    call a64_emit32
    jmp .Laf_params
.Laf_sub_big:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Laf_sub_big_plain
    # Windows ARM64 >4 KiB stack guard probe loop: step down 4096 bytes at a time
    mov edi, 9
    mov rsi, r9
    call a64_mov_imm64
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xF140053F; call a64_emit32    # cmp x9, #4096
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax # b.ls final
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    mov edi, 0xD1400529; call a64_emit32    # sub x9, x9, #4096
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    jmp .Laf_params
.Laf_sub_big_plain:
    mov edi, 9
    mov rsi, r9
    call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9 (uxtx)

.Laf_params:
    # Pass 3: Record tail-recursion loop entry right after prologue (before storing incoming params!)
    mov qword ptr [rip + a64_tre_eligible], 0
    mov qword ptr [rip + a64_tre_tail_stmt], -1
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_EXTERN
    jnz .Laf_tre_skip
    cmp qword ptr [rip + a64_cur_fn_has_drop], 0
    jne .Laf_tre_skip
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + a64_tre_top_off], rax
    mov qword ptr [rip + a64_tre_eligible], 1
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call a64_find_tail_stmt
    mov qword ptr [rip + a64_tre_tail_stmt], rax
.Laf_tre_skip:
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
1:
    # Store incoming AAPCS64 params (x0..x6 for int/ptr/sret, d0..d6 for f64) into local regs/slots
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov r14, qword ptr [r13 + NODE_OFF_A]   # param node idx
    xor ebx, ebx                            # xidx = 0..6
    xor r15d, r15d                          # fidx = 0..6
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Laf_ploop
    xor edi, edi
    xor esi, esi
    call a64_store_var                      # var_id 0 = x0 (sret_ptr)
    mov ebx, 1
.Laf_ploop:
    cmp r14, -1
    je .Laf_body
    mov rax, r14
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_F64
    je .Laf_pf64
    cmp ebx, 7
    jae .Laf_pnext
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, ebx
    call a64_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE
    jb .Laf_pnext
    cmp ecx, TY_ARRAY_BASE
    jae .Laf_pnext
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    mov esi, ebx
    call a64_store_var
    inc ebx
    jmp .Laf_pnext
.Laf_pf64:
    cmp r15d, 7
    jae .Laf_pnext
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, r15d
    call a64_store_fvar
    inc r15d
.Laf_pnext:
    pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laf_ploop

.Laf_body:
    # Zero-initialize owned local Vec<T>/StringBuilder slots so early returns are safe
    cmp qword ptr [rip + a64_cur_fn_has_drop], 0
    je .Laf_zvec_done
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    cmp r14d, A64_MAX_VARS
    jbe 1f
    mov r14d, A64_MAX_VARS
1:  xor ebx, ebx
2:  cmp ebx, r14d
    jae .Laf_zvec_done
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, VMETA_BYREF
    jnz 3f
    movzx eax, al
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_SLICE_BASE
    jae 3f
    mov edi, ebx
    mov esi, 9
    call a64_lea_var                        # x9 = &v
    mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    mov edi, 0xF900093F; call a64_emit32    # str xzr, [x9, #16]
3:  inc ebx
    jmp 2b
.Laf_zvec_done:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call a64_emit_block

    # Implicit return 0
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_F64
    jne 1f
    mov edi, 0x2F00E400; call a64_emit32    # movi d0, #0
    jmp 2f
1:  mov edi, 0xD2800000; call a64_emit32    # movz x0, #0
2:  call a64_emit_epilogue
    call a64_flush_traps

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Each non-escaping loop owns a 32-byte mark on the guest stack.
# A jump to an enclosing catch could bypass the stack adjustment.
# Only non-leaf functions save LR and keep locals out of caller registers.
a64_mark_loop_strings:
    push r14
    xor eax, eax
    cmp qword ptr [rip + a64_inl_depth], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_try_frame], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_fn_is_leaf], 0; jne .Lams_ret
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; jne .Lams_ret
1:  mov rdi, r12
    mov rsi, qword ptr [rip + a64_cur_fn_idx]
    mov rdx, qword ptr [rip + a64_cur_vmeta]
    call cg_check_str_loop
    test eax, eax
    jz .Lams_ret
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xA9402909; call a64_emit32    # ldp x9, x10, [x8]
    mov edi, 0xA9BE2BE9; call a64_emit32    # stp x9, x10, [sp, #-32]!
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]
    mov edi, 0xA90123E9; call a64_emit32    # stp x9, x8, [sp, #16]
    inc qword ptr [rip + a64_str_active]
    mov eax, 1
.Lams_ret:
    pop r14
    ret

# Reusing a string address also invalidates the frame's length cache.
a64_rewind_loop_strings:
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call a64_emit_bl_helper2
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
1:  ret

# a64_safe_str_set(r12=for_range node) -> sets a64_safe_str_var/a64_safe_idx_var if
# this is `for (const i of 0..s.len())` with immutable i and immutable str s.
# Safe because neither i nor s can change inside the loop, and 0 <= i < s.len() always.
a64_safe_str_set:
    push rbx
    push r13
    mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lasss_no      # inclusive: i+1 can reach len
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT; jnz .Lasss_no # `let i` may be reassigned
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INT; jne .Lasss_no
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lasss_no
    cmp qword ptr [rbx + NODE_OFF_A], 0; jne .Lasss_no
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LEN; jne .Lasss_no
    mov r13d, dword ptr [rbx + NODE_OFF_SYM]   # candidate string var id
    cmp r13d, A64_MAX_VARS; jae .Lasss_no
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + r13 * 4]
    and eax, 0x7FFFFFFF
    cmp eax, TY_STR; jne .Lasss_no
    # immutability byte: g_var_meta + VMETA_IMM_OFF + FN_OFF_VMETA + var_id
    mov rbx, qword ptr [rip + a64_cur_fn_idx]
    shl rbx, FN_SHIFT
    add rbx, qword ptr [rip + g_fns]
    mov ebx, dword ptr [rbx + FN_OFF_VMETA]    # base (in var units)
    lea r9, [rbx + VMETA_IMM_OFF]
    add r9, qword ptr [rip + g_var_meta]
    cmp byte ptr [r9 + r13], 0; je .Lasss_no
    # loop var must also be immutable and in a register
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, A64_MAX_VARS; jae .Lasss_no
    cmp byte ptr [r9 + rdx], 0; je .Lasss_no
    lea r10, [rip + a64_var_loc]
    mov eax, dword ptr [r10 + rdx * 4]
    cmp eax, 0; jl .Lasss_no
    cmp eax, 32; jge .Lasss_no
    inc r13
    mov qword ptr [rip + a64_safe_str_var], r13
    inc rdx
    mov qword ptr [rip + a64_safe_idx_var], rdx
    # Reject if the loop body could mutate the string: any call, method, unsafe
    # block, pointer write, or assignment through a non-index target.
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_safe_str_body_ok
    test eax, eax
    jnz .Lasss_no
    jmp .Lasss_done
.Lasss_no:
    mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
.Lasss_done:

    pop r13
    pop rbx
    ret

# a64_safe_str_body_ok(rdi=node_idx) -> eax=1 if body contains any construct that
# could mutate memory or call out (conservative), 0 if purely local arithmetic/indexing.
a64_safe_str_body_ok:
    cmp rdi, -1
    je .Lassb_ok
    push rbx
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK; je .Lassb_list
    cmp eax, NODE_LET; je .Lassb_a
    cmp eax, NODE_ASSIGN; je .Lassb_assign
    cmp eax, NODE_INDEX_ASSIGN; je .Lassb_bad
    cmp eax, NODE_FIELD_ASSIGN; je .Lassb_bad
    cmp eax, NODE_CALL; je .Lassb_bad
    cmp eax, NODE_METHOD; je .Lassb_bad
    cmp eax, NODE_CALL_IND; je .Lassb_bad
    cmp eax, NODE_IF; je .Lassb_if
    cmp eax, NODE_BINARY; je .Lassb_bin
    cmp eax, NODE_UNARY; je .Lassb_a
    cmp eax, NODE_CAST; je .Lassb_a
    cmp eax, NODE_FIELD; je .Lassb_a
    cmp eax, NODE_IDENT; je .Lassb_ok_pop
    cmp eax, NODE_INT; je .Lassb_ok_pop
    cmp eax, NODE_FLOAT; je .Lassb_ok_pop
    cmp eax, NODE_BOOL; je .Lassb_ok_pop
    cmp eax, NODE_STR; je .Lassb_ok_pop
    cmp eax, NODE_INDEX; je .Lassb_idx
    cmp eax, NODE_EXPR_STMT; je .Lassb_a
    cmp eax, NODE_RETURN; je .Lassb_a
    cmp eax, NODE_BREAK; je .Lassb_ok_pop
    cmp eax, NODE_CONTINUE; je .Lassb_ok_pop
    cmp eax, NODE_LEN; je .Lassb_ok_pop
    jmp .Lassb_bad
.Lassb_ok_pop:
    xor eax, eax
    pop rbx
    ret
.Lassb_ok:
    xor eax, eax
    ret
.Lassb_bad:
    mov eax, 1
    pop rbx
    ret
.Lassb_list:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rax, rbx
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
.Lassb_ret_ok:
    xor eax, eax
    pop rbx
    ret
.Lassb_ret_bad:
    mov eax, 1
    pop rbx
    ret
.Lassb_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok
.Lassb_assign:
    # assignment to a plain variable is fine (the loop accumulator); reject
    # anything that writes through memory (handled by INDEX/FIELD/INDEX_ASSIGN).
    jmp .Lassb_a
.Lassb_if:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok
.Lassb_bin:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok
.Lassb_idx:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok

# --- Statements ---
a64_emit_block:
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
a64_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1
    je 2f
    mov rdi, rbx
    call a64_try_fcsel_ret_chain
    cmp rax, -2
    je 10f
    mov rbx, rax
    jmp 1b
10: mov rdi, rbx
    call a64_try_peel_half_div
    cmp rax, -2
    je 101f
    mov rbx, rax
    jmp 1b
101:mov rdi, rbx
    call a64_try_peel_div1
    cmp rax, -2
    je 11f
    mov rbx, rax
    jmp 1b
11: mov rdi, rbx
    call a64_emit_stmt
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

a64_emit_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push 0                                  # [rbp - 48] this loop owns a mark

    cmp rdi, -1
    je .Las_ret
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;         je .Las_let
    cmp eax, NODE_ASSIGN;      je .Las_assign
    cmp eax, NODE_INDEX_ASSIGN;je .Las_idx_assign
    cmp eax, NODE_FIELD_ASSIGN;je .Las_field_assign
    cmp eax, NODE_IF;          je .Las_if
    cmp eax, NODE_WHILE;       je .Las_while
    cmp eax, NODE_FOR;         je .Las_for
    cmp eax, NODE_FOR_RANGE;   je .Las_for_range
    cmp eax, NODE_FOR_EACH;    je .Las_for_each
    cmp eax, NODE_SWITCH;      je .Las_switch
    cmp eax, NODE_TRY;         je .Las_try
    cmp eax, NODE_BREAK;       je .Las_break
    cmp eax, NODE_CONTINUE;    je .Las_continue
    cmp eax, NODE_RETURN;      je .Las_return
    cmp eax, NODE_EXPR_STMT;   je .Las_expr
    cmp eax, NODE_BLOCK;       je .Las_block
    jmp .Las_ret

.Las_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx
    call a64_var_type
    mov r14d, eax
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz .Las_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE
    jb .Las_let_scalar
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Las_let_scalar
    # Array initialization
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r14d
    call a64_emit_arr_init
    jmp .Las_ret
.Las_let_scalar:
    test r14d, VMETA_BYREF
    jnz .Las_let_int
    cmp r14b, TY_F64
    jne .Las_let_int
    cmp ebx, A64_MAX_VARS
    jae 1f
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 32
    jl 1f
    sub eax, 32
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, eax
    xor edx, edx
    call a64_emit_fexpr_into                # evaluate f64 directly into d<var>!
    jmp .Las_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    xor edx, edx
    call a64_emit_fexpr_into
    mov edi, ebx
    xor esi, esi
    call a64_store_fvar
    jmp .Las_ret
.Las_let_int:
    cmp ebx, A64_MAX_VARS; jae .Las_let_int_std
    lea rcx, [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rbx * 4]
    cmp r15d, 0; jl .Las_let_int_std
    cmp r15d, 32; jge .Las_let_int_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r15d
    mov edx, r14d
    call a64_emit_expr_into_xreg
    jmp .Las_ret
.Las_let_int_std:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, ebx
    xor esi, esi
    call a64_store_var
    jmp .Las_ret

.Las_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx
    call a64_var_type
    mov r14d, eax
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz .Las_agg_assign
    test r14d, VMETA_BYREF
    jnz .Las_byref_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE
    jb .Las_asg_scalar
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Las_asg_scalar
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r14d
    call a64_emit_arr_init
    jmp .Las_ret
# a64_vec_elem_size(edi=vec_or_sb_or_map_ty) -> eax
a64_vec_elem_size:
    movzx eax, dil
    cmp eax, TY_SB
    jne 1f
    mov eax, 1
    ret
1:  cmp eax, TY_VEC_AGG
    jne 15f
    call ty_vec_elem
    mov edi, eax
    jmp ty_elem_stride
15: cmp eax, TY_MAP
    jb 2f
    mov eax, 24
    ret
2:  and eax, 15
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    ret

# a64_rhs_is_byref_vec(rdi=rhs_node_idx) -> eax (1 if NODE_IDENT of VMETA_BYREF param)
a64_rhs_is_byref_vec:
    cmp rdi, -1
    je 9f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call a64_var_type
    test eax, VMETA_BYREF
    jz 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# a64_emit_vec_assign_body(edi=vec_ty, rsi=rhs_node_idx): transfers [x1] (&src) -> [x2] (&dst)
a64_emit_vec_assign_body:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    mov edi, 0xEB02003F; call a64_emit32    # cmp x1, x2
    xor edi, edi; call a64_emit_bcond_ph    # b.eq skip
    mov r13, rax
    mov edi, 0xA9BF0BE1; call a64_emit32    # stp x1, x2, [sp, #-16]!
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2 (&dst)
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C10BE1; call a64_emit32    # ldp x1, x2, [sp], #16
    mov rdi, r12
    call a64_rhs_is_byref_vec
    test eax, eax
    jnz .Lavab_clone
    # Move 24B [x1] -> [x2] and zero [x1]
    mov edi, 0xF9400023; call a64_emit32    # ldr x3, [x1, #0]
    mov edi, 0xF9000043; call a64_emit32    # str x3, [x2, #0]
    mov edi, 0xF9400423; call a64_emit32    # ldr x3, [x1, #8]
    mov edi, 0xF9000443; call a64_emit32    # str x3, [x2, #8]
    mov edi, 0xF9400823; call a64_emit32    # ldr x3, [x1, #16]
    mov edi, 0xF9000843; call a64_emit32    # str x3, [x2, #16]
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xF900083F; call a64_emit32    # str xzr, [x1, #16]
    jmp .Lavab_patch
.Lavab_clone:
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2 (&dst)
    mov edi, ebx; call a64_vec_elem_size
    mov esi, eax; mov edi, 2; call a64_mov_imm64 # x2 = elem_size
    mov edi, HELPER_VEC_CLONE; xor esi, esi; call a64_emit_bl_helper
.Lavab_patch:
    mov edi, r13d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    pop r13
    pop r12
    pop rbx
    ret

.Las_byref_assign:
    mov edi, r14d
    and edi, 0x7FFFFFFF
    call ty_agg_size
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = src aggregate ptr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, ebx
    mov esi, 2
    call a64_load_var                       # x2 = dst aggregate ptr (*p)
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_vec_assign_body
    jmp .Las_ret
1:  mov edi, r13d
    call a64_emit_agg_copy
    jmp .Las_ret
.Las_agg_assign:
    mov r13d, eax                           # byte size (multiple of 8)
    # Copy Elision for non-Vec/SB/Map structs:
    #   let v = sret_fn(...)    -> pass &v (or sret_ptr if NRVO!) directly!
    #   let v = Struct { ... }  -> construct fields directly into &v (or sret_ptr if NRVO)!
    #   v = Struct { ... }      -> construct directly into &v when RHS doesn't read v!
    movzx eax, r14b
    cmp eax, TY_SB; jb .Las_agg_elide_chk
    cmp eax, TY_SLICE_BASE; jb .Las_agg_std
.Las_agg_elide_chk:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Las_agg_std
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_STRUCT_LIT
    jne .Las_agg_elide_call
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    je .Las_agg_do_slit
    push rdi
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx
    call a64_node_uses_var
    pop rdi
    test eax, eax; jnz .Las_agg_std         # v = Struct { ... v ... } -> must use temp!
.Las_agg_do_slit:
    mov esi, ebx; xor edx, edx
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 10f
    xor esi, esi; mov edx, 1                # NRVO -> construct directly into sret_ptr (var 0)!
10: call a64_emit_struct_lit_into
    jmp .Las_ret
.Las_agg_elide_call:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    jne .Las_agg_std
    cmp eax, NODE_CALL; jne .Las_agg_std
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]; jae .Las_agg_std
    shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Las_agg_std
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Las_agg_std
    mov esi, ebx; xor edx, edx
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 11f
    xor esi, esi; mov edx, 1                # NRVO -> forward sret_ptr (var 0) directly!
11: call a64_emit_user_call
    jmp .Las_ret
.Las_agg_std:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = src aggregate ptr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, ebx
    mov esi, 2
    call a64_lea_var                        # x2 = &dst_slot
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_vec_assign_body
    jmp .Las_ret
1:  mov edi, r13d
    call a64_emit_agg_copy
    jmp .Las_ret
.Las_asg_scalar:
    test r14d, VMETA_BYREF
    jnz .Las_asg_int
    cmp r14b, TY_F64
    jne .Las_asg_int
    cmp ebx, A64_MAX_VARS
    jae 1f
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 32
    jl 1f
    sub eax, 32
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, eax
    xor edx, edx
    call a64_emit_fexpr_into
    jmp .Las_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    xor edx, edx
    call a64_emit_fexpr_into
    mov edi, ebx
    xor esi, esi
    call a64_store_fvar
    jmp .Las_ret
.Las_asg_int:
    cmp ebx, A64_MAX_VARS; jae .Las_asg_int_std
    lea rcx, [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rbx * 4]
    cmp r15d, 0; jl .Las_asg_int_std
    cmp r15d, 32; jge .Las_asg_int_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r15d
    mov edx, r14d
    call a64_emit_expr_into_xreg
    jmp .Las_ret
.Las_asg_int_std:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, ebx
    xor esi, esi
    call a64_store_var
    jmp .Las_ret

# a64_emit_expr_into_xreg(rdi=expr_idx, esi=dst_xreg(0..31), edx=target_ty):
# Evaluates expr directly into x<dst> without intermediate mov x<dst>, x0 or stack spills.
a64_emit_expr_into_xreg:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r13, rdi                            # expr_idx
    mov r14d, esi                           # dst_xreg
    mov r15d, edx                           # target_ty
    cmp r13, -1; je .Laer_fb
    mov r12, r13
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT; jne .Laer_chk_id
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_mov_imm64
    jmp .Laer_ret

.Laer_chk_id:
    cmp eax, NODE_IDENT; jne .Laer_chk_bin
    mov rdi, r13; call a64_try_ireg
    cmp eax, 0; jl .Laer_fb
    cmp eax, r14d; je .Laer_ret
    mov edi, r14d; mov esi, eax; call a64_mov_rr
    jmp .Laer_ret

.Laer_chk_bin:
    cmp eax, NODE_BINARY; jne .Laer_fb
    # Only specialize 64-bit i64/u64/ptr ops into 64-bit target types
    movzx eax, r15b
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; je 1f
    cmp eax, TY_PTR; jne .Laer_fb
1:  mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 2f
    cmp eax, TY_U64; je 2f
    cmp eax, TY_PTR; jne .Laer_fb
2:  mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]

    # Check if RHS is NODE_INT: +/- imm12, & mask, <</>> imm6
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Laer_bin_nonimm
    mov r8, qword ptr [rcx + NODE_OFF_A]    # imm64
    cmp ebx, TOK_PLUS;       je .Laer_imm_addsub
    cmp ebx, TOK_MINUS;      je .Laer_imm_addsub
    cmp ebx, TOK_PLUS_WRAP;  je .Laer_imm_addsub
    cmp ebx, TOK_MINUS_WRAP; je .Laer_imm_addsub
    cmp ebx, TOK_SLASH;      je .Laer_imm_divmod
    cmp ebx, TOK_PERCENT;    je .Laer_imm_divmod
    cmp ebx, TOK_STAR;       je .Laer_imm_mul
    cmp ebx, TOK_STAR_WRAP;  je .Laer_imm_mul
    cmp ebx, TOK_AMP;        je .Laer_imm_and
    cmp ebx, TOK_SHL;        je .Laer_imm_shl
    cmp ebx, TOK_SHR;        je .Laer_imm_shr
    jmp .Laer_fb

.Laer_imm_mul:
    push r8
    mov rdi, r12; call a64_set_loc
    pop r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r8
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov r8d, r14d
    call a64_try_const_mul
    test eax, eax
    jnz .Laer_ret
    jmp .Laer_fb

.Laer_imm_divmod:
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r8
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov r8d, r14d
    call a64_try_const_divmod
    pop r8
    test eax, eax
    jnz .Laer_ret
    jmp .Laer_fb

.Laer_imm_addsub:
    cmp r8, 4095; ja .Laer_fb
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov edi, r8d; shl edi, 10; or edi, eax; or edi, r14d
    cmp ebx, TOK_PLUS_WRAP;  je .Laer_ia_noovf
    cmp ebx, TOK_MINUS_WRAP; je .Laer_ia_noovf
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je .Laer_ia_noovf
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Laer_ia_noovf
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 2f
    or edi, 0xF1000000; call a64_emit32     # subs xDst, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 3f; mov edi, 3
3:  mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Laer_ret
2:  or edi, 0xB1000000; call a64_emit32     # adds xDst, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 4f; mov edi, 2
4:  mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Laer_ret
.Laer_ia_noovf:
    cmp ebx, TOK_PLUS; je 5f
    cmp ebx, TOK_PLUS_WRAP; je 5f
    or edi, 0xD1000000; call a64_emit32; jmp .Laer_ret # sub xDst, xRn, #imm12
5:  or edi, 0x91000000; call a64_emit32; jmp .Laer_ret # add xDst, xRn, #imm12

.Laer_imm_and:
    test r8, r8; jle .Laer_fb
    lea rax, [r8 + 1]; mov rcx, rax; dec rcx; test rax, rcx; jnz .Laer_fb
    bsf r8, rax; dec r8d
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov edi, r8d; shl edi, 10; or edi, eax; or edi, r14d; or edi, 0x92400000
    call a64_emit32
    jmp .Laer_ret

.Laer_imm_shl:
    cmp r8, 63; ja .Laer_fb
    test r8d, r8d; jz .Laer_fb
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov ecx, 64; sub ecx, r8d; and ecx, 63; shl ecx, 16
    mov edx, 63; sub edx, r8d; shl edx, 10
    mov edi, 0xD3400000; or edi, ecx; or edi, edx; or edi, eax; or edi, r14d
    call a64_emit32
    jmp .Laer_ret

.Laer_imm_shr:
    cmp r8, 63; ja .Laer_fb
    test r8d, r8d; jz .Laer_fb
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov ecx, r8d; shl ecx, 16
    mov edi, 0x9340FC00                     # asr xDst, xRn, #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 2f
    mov edi, 0xD340FC00                     # lsr xDst, xRn, #k
2:  or edi, ecx; or edi, eax; or edi, r14d
    call a64_emit32
    jmp .Laer_ret

.Laer_bin_nonimm:
    # Supported 3-op reg-reg / reg-expr ALU ops into x<dst>
    cmp ebx, TOK_AMP;        je 1f
    cmp ebx, TOK_PIPE;       je 1f
    cmp ebx, TOK_CARET;      je 1f
    cmp ebx, TOK_PLUS;       je 1f
    cmp ebx, TOK_MINUS;      je 1f
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    cmp ebx, TOK_MINUS_WRAP; je 1f
    cmp ebx, TOK_STAR_WRAP;  je 1f
    cmp ebx, TOK_STAR;       jne .Laer_fb
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Laer_fb
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg; mov r8d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg; mov r9d, eax
    cmp r8d, 0; jl .Laer_bn_chk_rhs
    cmp r9d, 0; jge .Laer_bn_emit           # BOTH in regs: xRn=r8d, xRm=r9d!
    # LHS in reg (r8d), RHS is complex -> eval RHS into x0, then xDst = x<r8d> op x0!
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    pop r8
    xor r9d, r9d                            # xRm = x0
    jmp .Laer_bn_emit
.Laer_bn_chk_rhs:
    cmp r9d, 0; jl .Laer_bn_chk_shift
    # LHS is complex, RHS in reg (r9d) -> eval LHS into x0, then xDst = x0 op x<r9d>!
    push r9
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    pop r9
    xor r8d, r8d                            # xRn = x0
    jmp .Laer_bn_emit
.Laer_bn_chk_shift:
    # Hardware shifted-register RHS: `dst = expr <op> (xRm <<|>> #k)` (ZERO stack ops, 1 insn!)
    cmp ebx, TOK_STAR; je .Laer_fb
    cmp ebx, TOK_STAR_WRAP; je .Laer_fb
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_shifted_ireg
    cmp eax, 0; jl .Laer_fb
    push rax                                # xRm
    push rcx                                # shift_field
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  pop rcx                                 # shift_field
    pop r9                                  # xRm
    mov edi, r9d; shl edi, 16
    shl eax, 5; or edi, eax; or edi, ecx; or edi, r14d
    cmp ebx, TOK_AMP;        jne 20f; or edi, 0x8A000000; call a64_emit32; jmp .Laer_ret
20: cmp ebx, TOK_PIPE;       jne 21f; or edi, 0xAA000000; call a64_emit32; jmp .Laer_ret
21: cmp ebx, TOK_CARET;      jne 22f; or edi, 0xCA000000; call a64_emit32; jmp .Laer_ret
22: cmp ebx, TOK_PLUS_WRAP;  je 25f
    cmp ebx, TOK_MINUS_WRAP; je 26f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 24f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 24f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 23f
    or edi, 0xEB000000; call a64_emit32     # subs xDst, xRn, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 231f; mov edi, 3
231: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Laer_ret
23: or edi, 0xAB000000; call a64_emit32     # adds xDst, xRn, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 232f; mov edi, 2
232: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Laer_ret
24: cmp ebx, TOK_PLUS; je 25f
26: or edi, 0xCB000000; call a64_emit32; jmp .Laer_ret
25: or edi, 0x8B000000; call a64_emit32; jmp .Laer_ret
.Laer_bn_emit:
    # Emit: op x<r14d>, x<r8d>, x<r9d>
    mov edi, r9d; shl edi, 16
    mov eax, r8d; shl eax, 5
    or edi, eax; or edi, r14d
    cmp ebx, TOK_AMP;       jne 10f; or edi, 0x8A000000; call a64_emit32; jmp .Laer_ret
10: cmp ebx, TOK_PIPE;      jne 11f; or edi, 0xAA000000; call a64_emit32; jmp .Laer_ret
11: cmp ebx, TOK_CARET;     jne 12f; or edi, 0xCA000000; call a64_emit32; jmp .Laer_ret
12: cmp ebx, TOK_STAR;      je 121f
    cmp ebx, TOK_STAR_WRAP; jne 13f
121: or edi, 0x9B007C00; call a64_emit32; jmp .Laer_ret
13: cmp ebx, TOK_PLUS_WRAP;  je 14f
    cmp ebx, TOK_MINUS_WRAP; je 15f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 131f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 131f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 132f
    or edi, 0xEB000000; call a64_emit32     # subs xDst, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 133f; mov edi, 3
133: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Laer_ret
132: or edi, 0xAB000000; call a64_emit32    # adds xDst, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 134f; mov edi, 2
134: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Laer_ret
131: cmp ebx, TOK_PLUS; je 14f
15: or edi, 0xCB000000; call a64_emit32; jmp .Laer_ret # sub xDst, xRn, xRm
14: or edi, 0x8B000000; call a64_emit32; jmp .Laer_ret # add xDst, xRn, xRm

.Laer_fb:
    mov rdi, r13; call a64_emit_expr
    mov edi, r14d; xor esi, esi; call a64_mov_rr
.Laer_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_try_shifted_ireg(rdi=node_idx) -> eax (xRm 0..31 if `xRm << k` or `xRm >> k`, else -1),
#                                       ecx = (shift_type << 22) | (k << 10)
a64_try_shifted_ireg:
    cmp rdi, -1; je .Latsi_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Latsi_no
    mov edx, dword ptr [rax + NODE_OFF_AUX]
    cmp edx, TY_I64; je 1f
    cmp edx, TY_U64; jne .Latsi_no
1:  mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL; je 2f
    cmp ecx, TOK_SHR; jne .Latsi_no
2:  mov r8, qword ptr [rax + NODE_OFF_B]
    cmp r8, -1; je .Latsi_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Latsi_no
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, 63; ja .Latsi_no
    push rcx; push rdx; push r9
    mov rdi, qword ptr [rax + NODE_OFF_A]; call a64_try_ireg
    pop r9; pop rdx; pop rcx
    cmp eax, 0; jl .Latsi_no
    # Encode shift_type: LSL=0, LSR=1 (u64 >>), ASR=2 (i64 >>)
    xor r8d, r8d
    cmp ecx, TOK_SHL; je 3f
    mov r8d, 2
    cmp edx, TY_U64; jne 3f
    mov r8d, 1
3:  shl r8d, 22
    mov ecx, r9d; shl ecx, 10
    or ecx, r8d
    ret
.Latsi_no:
    mov eax, -1
    ret

.Las_idx_assign:
    # Fast zero-stack path for scalar array/slice/vec assign & compound assign
    call a64_emit_fast_idx_assign
    test eax, eax
    jnz .Las_ret
    # A = index, B = rhs, SYM = base var, EXTRA = TOK_ASSIGN or op, AUX = arr/slice type, TYPE = elem type
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a64_emit_elem_addr                 # x3 = element address
    # Save x3 on stack (str x3, [sp, #-16]!)
    mov edi, 0xF81F0FE3; call a64_emit32
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r14d, TOK_ASSIGN
    jne .Las_idx_compound
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 3; call a64_pop                # x3 = addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Las_idx_agg
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x3
    jmp .Las_ret
.Las_idx_agg:
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (src)
    mov edi, 0xAA0303E2; call a64_emit32    # mov x2, x3 (dst)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_elem_stride
    mov edi, eax
    call a64_emit_agg_copy_bytes
    jmp .Las_ret
.Las_idx_compound:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (rhs)
    mov edi, 3; call a64_pop                # x3 = addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x3                        # x0 = old elem
    # Save x3 across binop (binop clobbers x2, x3, x4)
    mov edi, 0xF81F0FE3; call a64_emit32
    mov rdi, r12
    call a64_set_loc
    mov edi, r14d
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_binop
    mov edi, 3; call a64_pop                # x3 = addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x3
    jmp .Las_ret

.Las_if:
    mov rdi, r12
    call a64_try_if_fcsel
    test eax, eax
    jnz .Las_ret
    mov rdi, r12
    call a64_try_if_icsel
    test eax, eax
    jnz .Las_ret
    sub rsp, 72                             # [rsp+0..63]=u32 false_offs[16], [rsp+64]=cnt
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Las_if_noelse
    call a64_emit_b_ph
    mov r14, rax                            # b -> end
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 64]
    jae 2f
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r15
    call a64_patch_b19
    inc rbx
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_stmt
    mov edi, r14d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b26
    add rsp, 72
    jmp .Las_ret
.Las_if_noelse:
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
3:  cmp rbx, qword ptr [rsp + 64]
    jae 4f
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r15
    call a64_patch_b19
    inc rbx
    jmp 3b
4:  add rsp, 72
    jmp .Las_ret

.Las_while:
    call a64_try_while_opt
    test eax, eax
    jnz .Las_ret
    sub rsp, 72
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    test eax, eax
    jnz .Las_while_unrot

    # Rotated loop: 1 branch per iteration (`b .Lcond; .Lbody: body; .Lcond: cmp; b.true .Lbody`)
    call a64_emit_b_ph
    mov r14, rax                            # entry b -> .Lcond
    mov rbx, qword ptr [rip + g_code_len]   # .Lbody
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    mov r13, qword ptr [rip + g_code_len]   # .Lcond (continue target!)
    mov edi, r14d; mov rsi, r13; call a64_patch_b26
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    # If single branch at end of condition, invert it to branch directly back to .Lbody!
    cmp qword ptr [rsp + 64], 1
    jne .Las_while_rot_multi
    mov eax, dword ptr [rsp]
    lea rcx, [rax + 4]
    cmp rcx, qword ptr [rip + g_code_len]
    jne .Las_while_rot_multi
    mov rdx, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rdx + rax]
    mov esi, ecx
    and esi, 0xFF000010
    cmp esi, 0x54000000                     # b.cond?
    jne 10f
    xor ecx, 1                              # invert cond4!
    mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_while_rot_end
10: mov esi, ecx
    and esi, 0x7E000000
    cmp esi, 0x34000000                     # cbz/cbnz?
    jne .Las_while_rot_multi
    xor ecx, 0x01000000                     # invert cbz <-> cbnz!
    mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_while_rot_end
.Las_while_rot_multi:
    call a64_emit_b_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b26
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
11: cmp rbx, qword ptr [rsp + 64]; jae .Las_while_rot_done
    mov edi, dword ptr [rsp + rbx * 4]; mov rsi, r15; call a64_patch_b19
    inc rbx; jmp 11b
.Las_while_rot_end:
    mov r15, qword ptr [rip + g_code_len]
.Las_while_rot_done:
    add rsp, 72
    mov rdi, r13
    lea rsi, [rip + a64_cnt_offs]
    lea rdx, [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, r15
    lea rsi, [rip + a64_brk_offs]
    lea rdx, [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_while_unrot:
    mov r13, qword ptr [rip + g_code_len]   # continue target
    call a64_rewind_loop_strings
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    call a64_emit_b_ph
    mov edi, eax
    mov esi, r13d
    call a64_patch_b26
    mov r15, qword ptr [rip + g_code_len]   # end
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 64]
    jae 2f
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r15
    call a64_patch_b19
    inc rbx
    jmp 1b
2:  add rsp, 72
    mov rdi, r13
    lea rsi, [rip + a64_cnt_offs]
    lea rdx, [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, r15
    lea rsi, [rip + a64_brk_offs]
    lea rdx, [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
.Las_end_loop:
    cmp dword ptr [rbp - 48], 0; je 4f
    dec qword ptr [rip + a64_str_active]
    call a64_rewind_loop_strings            # break or condition false
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
4:  dec qword ptr [rip + a64_loop_depth]
    jmp .Las_ret

.Las_for:
    # A=init, B=cond, C=step, D=body
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je 1f
    call a64_emit_stmt
1:  sub rsp, 72
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    test eax, eax
    jnz .Las_for_unrot
    cmp qword ptr [r12 + NODE_OFF_B], -1
    je .Las_for_unrot

    # Rotated for loop: `b .Lcond; .Lbody: body; .Lstep: step; .Lcond: cmp; b.true .Lbody`
    call a64_emit_b_ph
    mov r14, rax                            # entry b -> .Lcond
    mov rbx, qword ptr [rip + g_code_len]   # .Lbody
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call a64_emit_block
    mov r15, qword ptr [rip + g_code_len]   # .Lstep (continue target!)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je 10f
    call a64_emit_stmt
10: mov r13, qword ptr [rip + g_code_len]   # .Lcond
    mov edi, r14d; mov rsi, r13; call a64_patch_b26
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    cmp qword ptr [rsp + 64], 1
    jne .Las_for_rot_multi
    mov eax, dword ptr [rsp]
    lea rcx, [rax + 4]
    cmp rcx, qword ptr [rip + g_code_len]
    jne .Las_for_rot_multi
    mov rdx, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rdx + rax]
    mov esi, ecx; and esi, 0xFF000010
    cmp esi, 0x54000000; jne 11f
    xor ecx, 1; mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_for_rot_end
11: mov esi, ecx; and esi, 0x7E000000
    cmp esi, 0x34000000; jne .Las_for_rot_multi
    xor ecx, 0x01000000; mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_for_rot_end
.Las_for_rot_multi:
    call a64_emit_b_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]
    xor r14d, r14d
12: cmp r14, qword ptr [rsp + 64]; jae .Las_for_rot_done
    mov edi, dword ptr [rsp + r14 * 4]; mov rsi, rbx; call a64_patch_b19
    inc r14; jmp 12b
.Las_for_rot_end:
    mov rbx, qword ptr [rip + g_code_len]
.Las_for_rot_done:
    add rsp, 72
    mov rdi, r15
    lea rsi, [rip + a64_cnt_offs]
    lea rdx, [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    lea rsi, [rip + a64_brk_offs]
    lea rdx, [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_for_unrot:
    mov r13, qword ptr [rip + g_code_len]   # cond top
    cmp dword ptr [rbp - 48], 0; jz 5f
    call a64_rewind_loop_strings
5:  mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je 2f
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
2:  mov rdi, qword ptr [r12 + NODE_OFF_D]
    call a64_emit_block
    mov r15, qword ptr [rip + g_code_len]   # step target (for continue)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je 3f
    call a64_emit_stmt
3:  call a64_emit_b_ph
    mov edi, eax
    mov esi, r13d
    call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]   # end (for break)
    xor r14d, r14d
4:  cmp r14, qword ptr [rsp + 64]
    jae 41f
    mov edi, dword ptr [rsp + r14 * 4]
    mov rsi, rbx
    call a64_patch_b19
    inc r14
    jmp 4b
41: add rsp, 72
    mov rdi, r15
    lea rsi, [rip + a64_cnt_offs]
    lea rdx, [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    lea rsi, [rip + a64_brk_offs]
    lea rdx, [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

# Emit x0 += sum(x1[0..x2]) in source order. The four-way unroll still
# checks each prefix, even if a later element would cancel an overflow.
# edi = trap condition (VS for i64, CS for u64).
a64_emit_vec_sum64:
    push r13
    push r14
    mov r13d, edi
    mov edi, 0xF100105F; call a64_emit32                # cmp x2, #4
    mov edi, 3; call a64_emit_bcond_ph; push rax        # [2] b.lo tail64
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xA8C11023; call a64_emit32                # ldp x3, x4, [x1], #16
    mov edi, 0xA8C11825; call a64_emit32                # ldp x5, x6, [x1], #16
    mov edi, 0xAB030000; call a64_emit32                # adds x0, x0, x3
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 4f
    mov edi, r13d; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
4:  mov edi, 0xAB040000; call a64_emit32                # adds x0, x0, x4
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 5f
    mov edi, r13d; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
5:  mov edi, 0xAB050000; call a64_emit32                # adds x0, x0, x5
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 6f
    mov edi, r13d; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
6:  mov edi, 0xAB060000; call a64_emit32                # adds x0, x0, x6
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 7f
    mov edi, r13d; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
7:  mov edi, 0xD1001042; call a64_emit32                # sub x2, x2, #4
    mov edi, 0xF100105F; call a64_emit32                # cmp x2, #4
    mov edi, 2; call a64_emit_bcond_ph                  # b.hs loop4
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2] tail64
    mov edi, 2; call a64_emit_cbz_ph; push rax          # [3] cbz x2, done
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xF8408423; call a64_emit32                # ldr x3, [x1], #8
    mov edi, 0xAB030000; call a64_emit32                # adds x0, x0, x3
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 8f
    mov edi, r13d; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
8:  mov edi, 0xF1000442; call a64_emit32                # subs x2, x2, #1
    mov edi, 1; call a64_emit_bcond_ph                  # b.ne tail64_loop
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    pop r14
    pop r13
    ret

# a64_try_vec_sum(rdi=r12 range node) -> eax=1 if specialized checked Vec<i64>/Vec<i32> sum emitted
a64_try_vec_sum:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lavs_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lavs_no
    mov r10, qword ptr [rip + g_nodes]
    # start must be NODE_INT(0)
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT; jne .Lavs_no
    test dword ptr [rsi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lavs_no
    cmp qword ptr [rsi + NODE_OFF_A], 0; jne .Lavs_no
    # end must be NODE_LEN of v_var
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_LEN; jne .Lavs_no
    mov r8d, dword ptr [rsi + NODE_OFF_SYM]             # r8d = v_var
    mov r9d, dword ptr [r12 + NODE_OFF_SYM]             # r9d = i_var
    cmp r8d, A64_MAX_VARS; jae .Lavs_no
    cmp r9d, A64_MAX_VARS; jae .Lavs_no
    # body must be a single NODE_ASSIGN statement
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lavs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lavs_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lavs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lavs_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Lavs_no
    mov edx, dword ptr [rax + NODE_OFF_SYM]             # edx = acc_var
    cmp edx, A64_MAX_VARS; jae .Lavs_no
    cmp edx, r9d; je .Lavs_no
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_I64; jne .Lavs_no
    # rhs must be NODE_BINARY(TOK_PLUS, TY_I64, NODE_IDENT(acc), v[i] or (v[i] as i64))
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lavs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lavs_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lavs_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lavs_no
    mov rsi, qword ptr [rax + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], edx; jne .Lavs_no
    mov rsi, qword ptr [rax + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    mov edi, TY_VEC_BASE + TY_I64
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_CAST; jne 1f
    cmp dword ptr [rsi + NODE_OFF_AUX], TY_I32; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_EXTRA], TY_I64; jne .Lavs_no
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    mov edi, TY_VEC_BASE + TY_I32
1:  mov r11d, dword ptr [rcx + r8 * 4]
    and r11d, ~VMETA_BYREF
    cmp r11d, edi; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INDEX; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_AUX], edi; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], r8d; jne .Lavs_no
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], r9d; jne .Lavs_no
    # Bail if any unsafe block exists in current function (avoid addrOf aliasing)
    push rdx; push rdi; push r8; push r9; push rax
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_UNSAFE
    pop rax; pop r9; pop r8; pop rdi; pop rdx
    jnz .Lavs_no

    push rbx
    push r13
    push r14
    push r15
    mov ebx, edx                                        # acc_var
    mov r13d, edi                                       # vec type (17=i64, 23=i32)
    push rax                                            # binary node ptr (for exact trap loc)
    # Load &vec into x2 -> x1 = data_ptr, x2 = len
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    test dword ptr [rcx + r8 * 4], VMETA_BYREF
    jnz 2f
    mov edi, r8d; mov esi, 2; call a64_lea_var
    jmp 3f
2:  mov edi, r8d; mov esi, 2; call a64_load_var
3:  mov edi, 0xF9400041; call a64_emit32                # ldr x1, [x2, #0] (data_ptr)
    mov edi, 0xF9400442; call a64_emit32                # ldr x2, [x2, #8] (len)
    pop rdi; call a64_set_loc                           # exact line:col for overflow traps
    mov edi, ebx; xor esi, esi; call a64_load_var       # x0 = sum
    mov edi, 2; call a64_emit_cbz_ph; push rax          # [1] cbz x2, done
    cmp r13d, TY_VEC_BASE + TY_I64; jne .Lavs_i32

    mov edi, 6                                          # b.vs for signed sums
    call a64_emit_vec_sum64
    jmp .Lavs_done

.Lavs_i32:
    # --- Vec<i32> -> i64: NEON 8x i32/iter when len in [8..2^30] and sum in [-2^62, 2^62-1] ---
    mov edi, 0xF100205F; call a64_emit32                # cmp x2, #8
    mov edi, 3; call a64_emit_bcond_ph; push rax        # [2] b.lo tail32
    mov edi, 3; mov rsi, 0x40000000; call a64_mov_imm64
    mov edi, 0xEB03005F; call a64_emit32                # cmp x2, #2^30
    mov edi, 8; call a64_emit_bcond_ph; push rax        # [3] b.hi tail32
    # Check sum in [-2^62, 2^62 - 1]: (sum + 2^62) <u 2^63 <=> sign bit of (sum + 2^62) is 0!
    mov edi, 3; mov rsi, 0x4000000000000000; call a64_mov_imm64
    mov edi, 0x8B030004; call a64_emit32                # add x4, x0, x3
    mov edi, 0xF100009F; call a64_emit32                # cmp x4, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax       # [4] b.lt tail32
    # NEON loop: zero v6, v7 (movi v6.2d, #0 = 0x6F00E406; movi v7.2d, #0 = 0x6F00E407)
    mov edi, 0x6F00E406; call a64_emit32                # movi v6.2d, #0
    mov edi, 0x6F00E407; call a64_emit32                # movi v7.2d, #0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xACC10420; call a64_emit32                # ldp q0, q1, [x1], #32
    mov edi, 0x0F20A402; call a64_emit32                # sxtl v2.2d, v0.2s
    mov edi, 0x4F20A403; call a64_emit32                # sxtl2 v3.2d, v0.4s
    mov edi, 0x0F20A424; call a64_emit32                # sxtl v4.2d, v1.2s
    mov edi, 0x4F20A425; call a64_emit32                # sxtl2 v5.2d, v1.4s
    mov edi, 0x4EE284C6; call a64_emit32                # add v6.2d, v6.2d, v2.2d
    mov edi, 0x4EE384E7; call a64_emit32                # add v7.2d, v7.2d, v3.2d
    mov edi, 0x4EE484C6; call a64_emit32                # add v6.2d, v6.2d, v4.2d
    mov edi, 0x4EE584E7; call a64_emit32                # add v7.2d, v7.2d, v5.2d
    mov edi, 0xD1002042; call a64_emit32                # sub x2, x2, #8
    mov edi, 0xF100205F; call a64_emit32                # cmp x2, #8
    mov edi, 2; call a64_emit_bcond_ph                  # b.hs neon32_loop
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0x4EE784C6; call a64_emit32                # add v6.2d, v6.2d, v7.2d
    mov edi, 0x5EF1B8C6; call a64_emit32                # addp d6, v6.2d
    mov edi, 0x9E6600C3; call a64_emit32                # fmov x3, d6
    mov edi, 0x8B030000; call a64_emit32                # add x0, x0, x3 (proven no overflow)
    mov r15, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r15; call a64_patch_b19           # [4]
    pop rdi; mov rsi, r15; call a64_patch_b19           # [3]
    pop rdi; mov rsi, r15; call a64_patch_b19           # [2]
    mov edi, 2; call a64_emit_cbz_ph; push rax          # [5] cbz x2, done
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xB8804423; call a64_emit32                # ldrsw x3, [x1], #4
    mov edi, 0xAB030000; call a64_emit32                # adds x0, x0, x3
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 9f
    mov edi, 6; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
9:  mov edi, 0xF1000442; call a64_emit32                # subs x2, x2, #1
    mov edi, 1; call a64_emit_bcond_ph                  # b.ne tail32_loop
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
.Lavs_done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, ebx; xor esi, esi; call a64_store_var
    pop r15; pop r14; pop r13; pop rbx
    mov eax, 1
    ret
.Lavs_no:
    xor eax, eax
    ret

.Las_for_range:
    # A=start, B=end, C=body, SYM=i_var, D>>32=end_var, EXTRA&1=inclusive
    call a64_try_vec_sum
    test eax, eax
    jnz .Las_ret
    call a64_try_for_range_opt
    test eax, eax
    jnz .Las_ret
    # Small constant-bound unroll with hoisted f64 constant in d6 (e.g. `for (const i of 0..12)` in sqrtF):
    mov rdi, r12
    call a64_can_unroll_range
    test eax, eax
    jz .Lafr_nounroll
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, eax
    call a64_emit_unrolled_body
    jmp .Las_ret
.Lafr_nounroll:
    # Fast path: i_var in xI (constant end <= 4095 or end_var in xEnd), exclusive and inclusive
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, A64_MAX_VARS; jae .Lafr_slow
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl .Lafr_slow
    cmp eax, 32; jge .Lafr_slow
    push rax                                # [rsp] = xI
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, ebx; xor esi, esi; call a64_store_var
    # Check if B is small non-negative NODE_INT (0..4095)
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lafr_fast_dyn
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 4095
    ja .Lafr_fast_dyn
    # Constant end in rcx (0..4095), xI at [rsp]
    pop rbx                                 # rbx = xI
    push rcx                                # [rsp] = end_imm
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    mov ecx, dword ptr [rsp]
    # Entry guard: cmp xI, #end; b.ge / b.gt exit
    mov edi, ecx; shl edi, 10
    mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF100001F         # cmp xI, #end
    call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 2f
    # switch entry guard from b.ge to b.gt (cond 12)
    mov rdx, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rdx + rax]
    xor ecx, 6                              # 10 (ge) xor 6 = 12 (gt)
    mov dword ptr [rdx + rax], ecx
2:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_hc_enter
    push rax                                # [rsp+0]=hc_owned, [rsp+8]=end_imm
    mov r13, qword ptr [rip + g_code_len]   # body top
    cmp dword ptr [rbp - 48], 0; je 1f
    call a64_rewind_loop_strings
1:  call a64_safe_str_set
    # Push constant range [lo, hi] onto BCE stack if start is NODE_INT
    xor r15d, r15d
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je 19f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 19f
    mov rsi, qword ptr [rax + NODE_OFF_A]
    mov rdx, qword ptr [rsp + 8]            # end_imm
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz 18f
    dec rdx
18: mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_fr_push
    mov r15d, 1
19: push r15
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block
    pop r15
    test r15d, r15d; jz 190f
    call a64_fr_pop
190: pop rcx                                # hc_owned
    test ecx, ecx; jz 191f
    mov qword ptr [rip + a64_hc_cnt], 0
191: mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
    mov r15, qword ptr [rip + g_code_len]   # step target (continue)
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Lafr_const_incl
    # add xI, xI, #1; cmp xI, #end; b.lt top
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400
    call a64_emit32
    pop rcx
    mov edi, ecx; shl edi, 10
    mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF100001F         # cmp xI, #end
    call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt top
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    jmp .Lafr_done
.Lafr_const_incl:
    # inclusive with constant end <= 4095: increment can never overflow i64
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400
    call a64_emit32
    pop rcx
    mov edi, ecx; shl edi, 10
    mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF100001F         # cmp xI, #end
    call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph     # b.le top
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    jmp .Lafr_done

.Lafr_fast_dyn:
    # Dynamic end: evaluate end into end_var; if end_var is in xEnd, emit tight register loop!
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax
    mov edi, eax; xor esi, esi; call a64_store_var
    pop rcx                                 # end_var_id
    pop rbx                                 # xI
    cmp ecx, A64_MAX_VARS; jae .Lafr_dyn_stk
    lea rdx, [rip + a64_var_loc]
    mov eax, dword ptr [rdx + rcx * 4]
    cmp eax, 0; jl .Lafr_dyn_stk
    cmp eax, 32; jge .Lafr_dyn_stk
    # Tight register loop: xI = rbx, xEnd = rax
    push rax                                # [rsp] = xEnd
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_hc_enter
    push rax                                # [rsp+0]=hc_owned, [rsp+8]=xEnd
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    mov eax, dword ptr [rsp + 8]
    mov edi, eax; shl edi, 16
    mov edx, ebx; shl edx, 5
    or edi, edx; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 2f
    mov rdx, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rdx + rax]
    xor ecx, 6                              # b.ge -> b.gt
    mov dword ptr [rdx + rax], ecx
2:
    mov r13, qword ptr [rip + g_code_len]   # body top
    cmp dword ptr [rbp - 48], 0; je 1f
    call a64_rewind_loop_strings
1:  call a64_safe_str_set
    # Push constant range [lo, hi] onto BCE stack if both start & end are NODE_INT (e.g. 0..32768!)
    xor r15d, r15d
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je 29f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 29f
    mov rsi, qword ptr [rax + NODE_OFF_A]
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je 29f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 29f
    mov rdx, qword ptr [rax + NODE_OFF_A]
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz 28f
    dec rdx
28: mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_fr_push
    mov r15d, 1
29: push r15
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block
    pop r15
    test r15d, r15d; jz 291f
    call a64_fr_pop
291: pop rcx                                # hc_owned
    test ecx, ecx; jz 292f
    mov qword ptr [rip + a64_hc_cnt], 0
292: mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
    mov r15, qword ptr [rip + g_code_len]   # continue target
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Lafr_dyn_incl
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400 # add xI, xI, #1
    call a64_emit32
    pop rax
    mov edi, eax; shl edi, 16
    mov edx, ebx; shl edx, 5
    or edi, edx; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt top
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    jmp .Lafr_done
.Lafr_dyn_incl:
    # Inclusive dynamic: cmp xI, xEnd; b.eq exit; add xI, #1; b top
    pop rax
    mov edi, eax; shl edi, 16
    mov edx, ebx; shl edx, 5
    or edi, edx; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph      # b.eq to exit
    push rax
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400 # add xI, xI, #1
    call a64_emit32
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]
    pop rdi
    mov rsi, rbx
    call a64_patch_b19
    jmp .Lafr_done

.Lafr_dyn_stk:
    # xI is in reg, end_var spilled: fall into standard loop body (already stored start & end!)
    jmp .Lafr_loop_entry

.Lafr_slow:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    xor esi, esi
    call a64_store_var

.Lafr_loop_entry:
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    mov r13, qword ptr [rip + g_code_len]   # top
    test eax, eax; jz 1f
    call a64_rewind_loop_strings
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = i
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    mov esi, 1
    call a64_load_var                       # x1 = end
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 10                             # b.ge (exclusive: i >= end -> exit)
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 1f
    mov edi, 12                             # b.gt (inclusive: i > end -> exit)
1:  call a64_emit_bcond_ph
    mov r14, rax                            # exit branch

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block

    mov r15, qword ptr [rip + g_code_len]   # step target (continue)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = i
    # If inclusive and i == end, exit without overflowing i64.MAX
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz .Lafr_inc
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    mov esi, 1
    call a64_load_var                       # x1 = end
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 0                              # b.eq exit
    call a64_emit_bcond_ph
    push rax
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    call a64_emit_b_ph
    mov edi, eax
    mov esi, r13d
    call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]
    pop rdi
    mov esi, ebx
    call a64_patch_b19
    jmp .Lafr_done
.Lafr_inc:
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    call a64_emit_b_ph
    mov edi, eax
    mov esi, r13d
    call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]
.Lafr_done:
    mov edi, r14d
    mov esi, ebx
    call a64_patch_b19
    mov rdi, r15
    lea rsi, [rip + a64_cnt_offs]
    lea rdx, [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    lea rsi, [rip + a64_brk_offs]
    lea rdx, [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_for_each:
    # A=array ident node, C=body, SYM=elem_var, D>>32=idx_var, AUX=elem_type
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM] # base array/slice var_id
    mov edi, ebx
    call a64_var_type
    push rax                                # [rsp] = arr_or_slice_type

    # idx_var = 0
    mov edi, 0xD2800000; call a64_emit32
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    xor esi, esi
    call a64_store_var

    inc qword ptr [rip + a64_loop_depth]
    mov r13, qword ptr [rip + g_code_len]   # loop top

    # x0 = idx
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    xor esi, esi
    call a64_load_var
    # x1 = len
    mov rax, qword ptr [rsp]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lafe_vlen
    cmp ecx, TY_ARRAY_BASE
    jb .Lafe_slen
    mov edi, 1
    mov esi, eax
    shr esi, 16
    call a64_mov_imm64
    jmp .Lafe_cmp
.Lafe_vlen:
    mov edi, ebx
    mov esi, 1
    call a64_emit_vec_ptr                   # x1 = &vec (x0 = idx preserved)
    mov edi, 0xF9400421; call a64_emit32    # ldr x1, [x1, #8]
    jmp .Lafe_cmp
.Lafe_slen:
    lea edi, [ebx + 1]
    mov esi, 1
    call a64_load_var
.Lafe_cmp:
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 10                             # b.ge exit
    call a64_emit_bcond_ph
    mov r14, rax

    # elem_var = arr[idx] (no bounds check needed: 0 <= idx < len)
    mov edi, ebx
    mov rsi, qword ptr [rsp]
    xor edx, edx
    call a64_emit_elem_addr
    mov edi, dword ptr [rsp]
    cmp dil, TY_VEC_AGG
    jne 1f
    shr edi, 16
    jmp 2f
1:  and edi, 15
2:  push rdi
    call ty_agg_size
    test eax, eax
    jnz .Lafe_agg
    pop rdi
    call a64_load_x3
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    jmp .Lafe_body
.Lafe_agg:
    mov edi, 0xAA0303E1; call a64_emit32    # mov x1, x3 (src)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 2
    call a64_lea_var                        # x2 = &elem_var (dst)
    pop rdi
    call ty_elem_stride
    mov edi, eax
    call a64_emit_agg_copy_bytes
.Lafe_body:

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block

    mov r15, qword ptr [rip + g_code_len]   # continue target
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    push rax
    mov edi, eax
    xor esi, esi
    call a64_load_var
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    pop rdi
    xor esi, esi
    call a64_store_var
    call a64_emit_b_ph
    mov edi, eax
    mov esi, r13d
    call a64_patch_b26

    pop rax                                 # discard arr_type
    mov rbx, qword ptr [rip + g_code_len]   # break/exit target
    mov edi, r14d
    mov esi, ebx
    call a64_patch_b19
    mov rdi, r15
    lea rsi, [rip + a64_cnt_offs]
    lea rdx, [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    lea rsi, [rip + a64_brk_offs]
    lea rdx, [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    dec qword ptr [rip + a64_loop_depth]
    jmp .Las_ret

.Las_break:
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_brk_cnt]
    cmp rcx, A64_MAX_JUMPS
    jae .Las_ret
    lea rdx, [rip + a64_brk_offs]
    mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + a64_brk_depths]
    mov r8, qword ptr [rip + a64_loop_depth]
    mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + a64_brk_cnt]
    jmp .Las_ret

.Las_continue:
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_cnt_cnt]
    cmp rcx, A64_MAX_JUMPS
    jae .Las_ret
    lea rdx, [rip + a64_cnt_offs]
    mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + a64_cnt_depths]
    mov r8, qword ptr [rip + a64_loop_depth]
    mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + a64_cnt_cnt]
    jmp .Las_ret

.Las_return:
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Las_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_F64
    je .Las_ret_f64
    cmp rdi, -1
    je 1f
    # Pass 3: Direct tail-recursion elimination for scalar `return self(...)`
    mov rcx, rdi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 10f
    push rdi
    mov rdi, rcx
    call a64_try_emit_tail_self_call
    pop rdi
    test eax, eax
    jnz .Las_ret
10: call a64_emit_expr
    jmp .Las_ret_finish
1:  mov edi, 0xD2800000; call a64_emit32
    jmp .Las_ret_finish
.Las_ret_f64:
    cmp rdi, -1
    je 2f
    xor esi, esi; xor edx, edx; call a64_emit_fexpr_into # native f64 return directly in d0!
    jmp .Las_ret_finish
2:  mov edi, 0x2F00E400; call a64_emit32    # movi d0, #0
.Las_ret_finish:
    cmp qword ptr [rip + a64_inl_ret_active], 0
    je 3f
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_inl_ret_cnt]
    cmp rcx, 64; jae .Las_ret
    lea rdx, [rip + a64_inl_ret_offs]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_inl_ret_cnt]
    jmp .Las_ret
3:  call a64_emit_epilogue
    jmp .Las_ret

.Las_ret_sret:
    mov r14d, dword ptr [rax + FN_OFF_RET_TYPE]
    mov edi, r14d
    call ty_agg_size
    mov r13d, eax
    # NRVO / Copy Elision for non-Vec/SB/Map returns:
    #   return Struct { ... } -> construct directly into sret_ptr (var 0)!
    #   return sret_fn(...)   -> forward our sret_ptr (var 0) directly!
    movzx eax, r14b
    cmp eax, TY_SB; jb .Las_rs_elide
    cmp eax, TY_SLICE_BASE; jb .Las_rs_std
.Las_rs_elide:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Las_rs_std
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_IDENT
    jne 20f
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + a64_nrvo_var]
    je .Las_rs_done                         # NRVO: result is ALREADY in caller's sret_ptr!
20: cmp eax, NODE_STRUCT_LIT
    jne .Las_rs_elide_call
    xor esi, esi; mov edx, 1
    call a64_emit_struct_lit_into
    jmp .Las_rs_done
.Las_rs_elide_call:
    cmp eax, NODE_CALL; jne .Las_rs_std
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]; jae .Las_rs_std
    shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Las_rs_std
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Las_rs_std
    xor esi, esi; mov edx, 1
    call a64_emit_user_call
    jmp .Las_rs_done
.Las_rs_std:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = src aggregate ptr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi
    mov esi, 2
    call a64_load_var                       # x2 = sret_ptr (var_id 0)
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_vec_assign_body
    jmp .Las_rs_done
1:  mov edi, r13d
    call a64_emit_agg_copy
.Las_rs_done:
    xor edi, edi
    xor esi, esi
    call a64_load_var                       # x0 = sret_ptr
    jmp .Las_ret_finish

.Las_switch:
    mov rdi, r12
    call a64_emit_switch
    jmp .Las_ret

.Las_try:
    mov rdi, r12
    call a64_emit_try
    jmp .Las_ret

.Las_field_assign:
    # Fast direct f64 field assignment (e.g. h.px = r.ox + r.dx * t) with zero stack push/pop
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    jne .Las_fa_std
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Las_fa_std
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into                # d0 = rhs
    # Compute base address (struct ptr in x0 or register/x29)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Las_fa_f64_cpx
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 10f
    xor ebx, ebx                            # NRVO -> store directly through sret_ptr (var 0)!
    jmp 11f
10: mov edi, ebx; call a64_var_type
    mov edi, eax; call ty_agg_size
    test eax, eax
    jnz .Las_fa_f64_local
11: # BYREF struct ptr: use register directly if allocated
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl 1f
    cmp eax, 32; jge 1f
    jmp 2f
1:  mov edi, ebx; mov esi, 9; call a64_load_var
    mov eax, 9
2:  mov edx, dword ptr [r12 + NODE_OFF_AUX]
    test edx, 7; jnz 3f
    cmp edx, 32760; ja 3f
    shr edx, 3; shl edx, 10
    shl eax, 5
    or eax, edx; or eax, 0xFD000000         # str d0, [xBase, #off]
    mov edi, eax; call a64_emit32
    jmp .Las_ret
3:  mov esi, eax; mov edi, 9; call a64_mov_rr
    mov edi, 9; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_add_reg_imm
    mov edi, 0xFD000120; call a64_emit32    # str d0, [x9]
    jmp .Las_ret
.Las_fa_f64_local:
    lea rcx, [rip + a64_var_off]
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    sub edx, dword ptr [rcx + rbx * 4]
    cmp edx, -256; jl 4f
    cmp edx, 255; jg 4f
    and edx, 0x1FF; shl edx, 12; or edx, 0xFC0003A0 # stur d0, [x29, #signed_off]
    mov edi, edx; call a64_emit32
    jmp .Las_ret
4:  mov edi, ebx; mov esi, 9; call a64_lea_var
    mov edi, 9; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_add_reg_imm
    mov edi, 0xFD000120; call a64_emit32
    jmp .Las_ret
.Las_fa_f64_cpx:
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_add_reg_imm
    mov edi, 0xFC4107E0; call a64_emit32    # ldr d0, [sp], #16
    mov edi, 0xFD000000; call a64_emit32    # str d0, [x0]
    jmp .Las_ret
.Las_fa_std:
    # Fast direct tagged-enum field assignment (e.g. `h.mat = Material.Metal(s.refl)`) - zero temp slot/copy!
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Las_fa_slow
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Las_fa_slow
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ENUM_VAL
    jne .Las_fa_slow
    mov r15, rax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax; jz .Las_fa_slow
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Las_fa_slow
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Las_fa_slow
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 12f
    xor ebx, ebx
    mov ecx, 1                              # NRVO -> is_ptr_var = 1 on var 0
    jmp 13f
12: mov edi, ebx; call a64_var_type
    mov edi, eax; call ty_agg_size
    xor ecx, ecx
    test eax, eax
    setz cl                                 # is_ptr_var = 1 if byref, 0 if local struct
13: mov rdi, r15
    mov esi, ebx
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call a64_emit_enum_val_into
    jmp .Las_ret
.Las_fa_slow:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = base struct ptr
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    call a64_add_reg_imm                    # x0 = &base.field
    call a64_push_x0                        # save field addr
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr                      # x0 = rhs value or agg ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Las_fa_agg
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r14d, TOK_ASSIGN
    jne .Las_fa_compound
    mov edi, 3; call a64_pop                # x3 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call a64_store_x3
    jmp .Las_ret
.Las_fa_compound:
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (rhs)
    mov edi, 3; call a64_pop                # x3 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x3                        # x0 = old value
    mov edi, 0xF81F0FE3; call a64_emit32    # str x3, [sp, #-16]!
    mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_binop                     # x0 = result
    mov edi, 3; call a64_pop                # x3 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x3
    jmp .Las_ret
.Las_fa_agg:
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (src agg ptr)
    mov edi, 2; call a64_pop                # x2 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_exact_size
    mov edi, eax
    call a64_emit_agg_copy_bytes
    jmp .Las_ret

.Las_expr:
    # Pass 3: Direct tail-recursion elimination for trailing void self-call (e.g. quickSort/partition!)
    mov rax, r12
    sub rax, qword ptr [rip + g_nodes]
    shr rax, NODE_SHIFT
    cmp rax, qword ptr [rip + a64_tre_tail_stmt]
    jne 1f
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je 1f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne 1f
    mov rdi, rcx
    call a64_try_emit_tail_self_call
    test eax, eax
    jnz .Las_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    jmp .Las_ret

.Las_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_stmts

.Las_ret:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_agg_copy(edi=byte_size multiple of 8): copies [x1] -> [x2] using x3, x4
# Unrolls <= 128 bytes into ldp/stp pairs (zero loop overhead for Vec3/Ray/Sphere/Hit!)
a64_emit_agg_copy:
    cmp edi, 128
    ja .Laac_loop
    push rbx
    push r12
    mov ebx, edi                            # remaining bytes
    xor r12d, r12d                          # current byte offset
.Laac_u16:
    cmp ebx, 16
    jb .Laac_u8
    mov edi, r12d
    shr edi, 3                              # imm7 = off / 8
    shl edi, 15
    or edi, 0xA9401023; call a64_emit32     # ldp x3, x4, [x1, #off]
    mov edi, r12d
    shr edi, 3
    shl edi, 15
    or edi, 0xA9001043; call a64_emit32     # stp x3, x4, [x2, #off]
    add r12d, 16
    sub ebx, 16
    jmp .Laac_u16
.Laac_u8:
    cmp ebx, 8
    jb .Laac_udone
    mov edi, r12d
    shr edi, 3
    shl edi, 10
    or edi, 0xF9400023; call a64_emit32     # ldr x3, [x1, #off]
    mov edi, r12d
    shr edi, 3
    shl edi, 10
    or edi, 0xF9000043; call a64_emit32     # str x3, [x2, #off]
.Laac_udone:
    pop r12; pop rbx; ret
.Laac_loop:
    shr edi, 3
    mov rsi, rdi
    mov edi, 3
    call a64_mov_imm64                      # x3 = qwords
    mov edi, 0xF8408424; call a64_emit32    # ldr x4, [x1], #8
    mov edi, 0xF8008444; call a64_emit32    # str x4, [x2], #8
    mov edi, 0xF1000463; call a64_emit32    # subs x3, x3, #1
    mov edi, 0x54FFFFA1; call a64_emit32    # b.ne -12
    ret

# a64_emit_agg_copy_bytes(edi=exact_byte_size): copies [x1] -> [x2] (uses ldp/stp when 8B-aligned!)
a64_emit_agg_copy_bytes:
    test edi, 7
    jz a64_emit_agg_copy
    mov esi, edi
    mov edi, 3
    call a64_mov_imm64                      # x3 = bytes
    mov edi, 0x38401424; call a64_emit32    # ldrb w4, [x1], #1
    mov edi, 0x38001444; call a64_emit32    # strb w4, [x2], #1
    mov edi, 0xF1000463; call a64_emit32    # subs x3, x3, #1
    mov edi, 0x54FFFFA1; call a64_emit32    # b.ne -12
    ret

# a64_add_reg_imm(edi=reg 0..30, esi=unsigned byte offset): x<reg> += offset
a64_add_reg_imm:
    test esi, esi
    jz 9f
    cmp esi, 4095
    ja 1f
    shl esi, 10
    mov eax, edi
    shl eax, 5
    or eax, edi
    or eax, esi
    or eax, 0x91000000                      # add x<r>, x<r>, #imm12
    mov edi, eax
    jmp a64_emit32
1:  push rdi
    mov edi, 9
    call a64_mov_imm64                      # x9 = offset
    pop rdi
    mov eax, edi
    shl eax, 5
    or eax, edi
    or eax, 0x8B090000                      # add x<r>, x<r>, x9
    mov edi, eax
    jmp a64_emit32
9:  ret

# a64_emit_switch(rdi=NODE_SWITCH ptr)
a64_emit_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 552
    # [rsp+0..511]=u32 end_offs[128], [rsp+512]=end_cnt, [rsp+520]=is_tagged_enum, [rsp+528]=skip_off
    mov r12, rdi
    mov qword ptr [rsp + 512], 0

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var

    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    xor ecx, ecx
    test eax, eax
    setnz cl
    mov qword ptr [rsp + 520], rcx

    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lasw_loop:
    cmp r14, -1
    je .Lasw_default
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]

    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = scrut value or ptr
    cmp qword ptr [rsp + 520], 0
    je .Lasw_val
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0] (tag)
.Lasw_val:
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz .Lasw_tag
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    jmp .Lasw_cmp
.Lasw_tag:
    mov esi, dword ptr [r15 + NODE_OFF_EXTRA]
.Lasw_cmp:
    mov edi, 1
    call a64_mov_imm64                      # x1 = expected
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 1                              # b.ne next_case
    call a64_emit_bcond_ph
    mov qword ptr [rsp + 528], rax

    # Destructure payload bindings for tagged enums
    cmp qword ptr [rsp + 520], 0
    je .Lasw_body
    mov rbx, qword ptr [r15 + NODE_OFF_B]
    mov r13d, 1                             # slot index 1..4 (offset = slot * 8)
.Lasw_bind_loop:
    cmp rbx, -1
    je .Lasw_body
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1
    je .Lasw_bind_next
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lasw_bind_agg
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = scrut_ptr
    mov edi, r13d
    shl edi, 10
    or edi, 0xF9400000                      # ldr x0, [x0, #8*slot]
    call a64_emit32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    jmp .Lasw_bind_next
.Lasw_bind_agg:
    push rax                                # [rsp] = agg_size, [rsp+8] = binding node ptr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 1
    call a64_load_var                       # x1 = scrut_ptr
    mov edi, 1
    mov esi, r13d
    shl esi, 3                              # byte offset = slot * 8
    call a64_add_reg_imm                    # x1 = scrut_ptr + slot * 8
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, 2
    call a64_lea_var                        # x2 = &binding_var
    pop rdi                                 # agg_size
    call a64_emit_agg_copy
.Lasw_bind_next:
    pop rax
    inc r13d
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lasw_bind_loop

.Lasw_body:
    mov rdi, qword ptr [r15 + NODE_OFF_C]
    call a64_emit_block
    call a64_emit_b_ph                      # b switch_end
    mov rcx, qword ptr [rsp + 512]
    cmp rcx, 128
    jae 1f
    mov dword ptr [rsp + rcx * 4], eax
    inc qword ptr [rsp + 512]
1:  mov edi, dword ptr [rsp + 528]
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19

    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lasw_loop

.Lasw_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lasw_patch
    call a64_emit_block

.Lasw_patch:
    mov r13, qword ptr [rip + g_code_len]
    xor rbx, rbx
.Lasw_ploop:
    cmp rbx, qword ptr [rsp + 512]
    jae .Lasw_done
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r13
    call a64_patch_b26
    inc rbx
    jmp .Lasw_ploop

.Lasw_done:
    add rsp, 552
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_try(rdi=NODE_TRY ptr)
a64_emit_try:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 312
    # [rsp+0]=prev a64_try_frame, [rsp+8]=err_var, [rsp+16]=err_ty,
    # [rsp+24]=patch_cnt, [rsp+32..287]=u32 patch_offs[64], [rsp+288]=end_b_off
    mov r12, rdi
    mov rax, qword ptr [rip + a64_try_frame]
    mov qword ptr [rsp + 0], rax
    movsxd rax, dword ptr [r12 + NODE_OFF_SYM]
    mov qword ptr [rsp + 8], rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rip + a64_try_frame], rsp

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_block

    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + a64_try_frame], rax

    call a64_emit_b_ph                      # b try_end
    mov qword ptr [rsp + 288], rax

    # Patch all `?` error jumps to catch handler
    mov r13, qword ptr [rip + g_code_len]
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 24]
    jae 2f
    mov edi, dword ptr [rsp + 32 + rbx * 4]
    mov rsi, r13
    call a64_patch_b26
    inc rbx
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block

    mov edi, dword ptr [rsp + 288]
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b26

    add rsp, 312
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_arr_init(rdi=rhs_node_idx, esi=dst_var_id, edx=arr_type)
a64_emit_arr_init:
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
    mov ebx, esi                            # dst var_id
    mov r13d, edx                           # arr_type
    movzx r14d, r13b
    and r14d, 15                            # elem_type
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_ARRAY_LIT;    je .Laai_arrlit
    cmp eax, NODE_IDENT;        je .Laai_copy
    jmp .Laai_ret

.Laai_arrlit:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jnz .Laai_rep
.Laai_lit:
    mov r15, qword ptr [r12 + NODE_OFF_A]   # elem node idx
    xor ecx, ecx                            # index
.Laai_lit_loop:
    cmp r15, -1
    je .Laai_ret
    push rcx
    mov rdi, r15
    call a64_emit_expr                      # x0 = val
    pop rcx
    push rcx
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (save val across lea)
    mov edi, ebx
    mov esi, 3
    call a64_lea_var                        # x3 = base
    pop rcx
    push rcx
    mov edi, 2
    lea rax, [rip + g_ty_size]
    movzx edx, byte ptr [rax + r14]
    mov rsi, rcx
    imul rsi, rdx
    call a64_mov_imm64                      # x2 = byte_off
    mov edi, 0x8B020063; call a64_emit32    # add x3, x3, x2
    mov edi, 0xAA0403E0; call a64_emit32    # mov x0, x4
    mov edi, r14d
    call a64_store_x3
    pop rcx
    inc rcx
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laai_lit_loop

.Laai_rep:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = fill value
    mov edi, ebx
    mov esi, 3
    call a64_lea_var                        # x3 = dst ptr
    mov eax, r13d
    shr eax, 16                             # eax = count N
    lea rcx, [rip + g_ty_size]
    movzx edx, byte ptr [rcx + r14]         # edx = elem_size (1, 2, 4, 8)
    imul rcx, rax, 1
    imul rcx, rdx                           # rcx = total_bytes = N * elem_size
    cmp rcx, 64
    jb .Laai_rep_scalar
    cmp edx, 1; je .Laai_rep_v1
    cmp edx, 4; je .Laai_rep_v4
    cmp edx, 8; je .Laai_rep_v8
    jmp .Laai_rep_scalar
.Laai_rep_v1:
    mov edi, 0x4E010C00; jmp .Laai_rep_vec  # dup v0.16b, w0
.Laai_rep_v4:
    mov edi, 0x4E040C00; jmp .Laai_rep_vec  # dup v0.4s, w0
.Laai_rep_v8:
    mov edi, 0x4E080C00                     # dup v0.2d, x0
.Laai_rep_vec:
    push rcx
    push rdx
    call a64_emit32                         # broadcast into v0
    pop rdx
    pop rcx
    # 64-byte NEON loop: stp q0,q0,[x3],#32 x2 (64x faster for u8[65535], 8x for i64[65535]!)
    push rcx
    push rdx
    mov rsi, rcx
    shr rsi, 6                              # q64 = total_bytes / 64
    mov edi, 2
    call a64_mov_imm64                      # x2 = q64
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xAC810060; call a64_emit32    # stp q0, q0, [x3], #32
    mov edi, 0xAC810060; call a64_emit32    # stp q0, q0, [x3], #32
    mov edi, 0xF1000442; call a64_emit32    # subs x2, x2, #1
    mov edi, 1; call a64_emit_bcond_ph      # b.ne loop
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    pop rdx
    pop rcx
    and rcx, 63                             # compile-time exact tail bytes (0..63)
    test rcx, 32
    jz 1f
    push rcx; push rdx
    mov edi, 0xAC810060; call a64_emit32    # stp q0, q0, [x3], #32
    pop rdx; pop rcx
1:  test rcx, 16
    jz 2f
    push rcx; push rdx
    mov edi, 0x3C810460; call a64_emit32    # str q0, [x3], #16
    pop rdx; pop rcx
2:  test rcx, 8
    jz 3f
    push rcx; push rdx
    mov edi, 0xFC008460; call a64_emit32    # str d0, [x3], #8
    pop rdx; pop rcx
3:  and rcx, 7
    test rcx, rcx
    jz .Laai_ret
    # Remaining 1..7 bytes (only happens when elem_size == 1 or 4 and N not multiple of 8/2)
    mov r15, rcx
4:  push r15
    push rdx
    mov edi, r14d; call a64_store_x3
    pop rdx
    push rdx
    mov edi, edx
    shl edi, 10
    or edi, 0x91000063                      # add x3, x3, #elem_size
    call a64_emit32
    pop rdx
    pop r15
    sub r15, rdx
    jg 4b
    jmp .Laai_ret
.Laai_rep_scalar:
    mov edi, 2
    mov esi, r13d
    shr esi, 16                             # x2 = count N
    call a64_mov_imm64
    mov r15, qword ptr [rip + g_code_len]   # fill loop top
    mov edi, r14d
    call a64_store_x3
    lea rax, [rip + g_ty_size]
    movzx edi, byte ptr [rax + r14]
    shl edi, 10
    or edi, 0x91000063                      # add x3, x3, #elem_size
    call a64_emit32
    mov edi, 0xF1000442; call a64_emit32    # subs x2, x2, #1
    mov edi, 1                              # b.ne loop
    call a64_emit_bcond_ph
    mov edi, eax
    mov esi, r15d
    call a64_patch_b19
    jmp .Laai_ret

.Laai_copy:
    # Copy N * elem_size bytes from src array var to dst array var
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 1                              # x1 = src
    call a64_lea_var
    mov edi, ebx
    mov esi, 3                              # x3 = dst
    call a64_lea_var
    mov eax, r13d
    shr eax, 16
    lea rcx, [rip + g_ty_size]
    movzx edx, byte ptr [rcx + r14]
    imul eax, edx                           # total bytes
    mov edi, 2
    mov esi, eax
    call a64_mov_imm64                      # x2 = byte count
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x38401420; call a64_emit32    # ldrb w0, [x1], #1
    mov edi, 0x38001460; call a64_emit32    # strb w0, [x3], #1
    mov edi, 0xF1000442; call a64_emit32    # subs x2, x2, #1
    mov edi, 1                              # b.ne loop
    call a64_emit_bcond_ph
    mov edi, eax
    mov esi, r15d
    call a64_patch_b19

.Laai_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# --- Expressions (result in x0) ---
a64_emit_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Lae_zero
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT;        je .Lae_int
    cmp eax, NODE_FLOAT;      je .Lae_int
    cmp eax, NODE_BOOL;       je .Lae_bool
    cmp eax, NODE_STR;        je .Lae_str
    cmp eax, NODE_IDENT;      je .Lae_ident
    cmp eax, NODE_UNARY;      je .Lae_unary
    cmp eax, NODE_CAST;       je .Lae_cast
    cmp eax, NODE_BINARY;     je .Lae_binary
    cmp eax, NODE_CALL;       je .Lae_call
    cmp eax, NODE_INDEX;      je .Lae_index
    cmp eax, NODE_LEN;        je .Lae_arr_len
    cmp eax, NODE_ENUM_VAL;   je .Lae_enum_val
    cmp eax, NODE_STRUCT_LIT; je .Lae_struct_lit
    cmp eax, NODE_FIELD;      je .Lae_field
    cmp eax, NODE_NULL;       je .Lae_null
    cmp eax, NODE_OPT_WRAP;   je .Lae_opt_wrap
    cmp eax, NODE_OPT_UNWRAP; je .Lae_opt_unwrap
    cmp eax, NODE_COALESCE;   je .Lae_coalesce
    cmp eax, NODE_RES_OK;     je .Lae_res_ctor
    cmp eax, NODE_RES_ERR;    je .Lae_res_ctor
    cmp eax, NODE_TRY_OP;     je .Lae_try_op
    cmp eax, NODE_METHOD;     je .Lae_method
    cmp eax, NODE_CLOSURE;    je .Lae_closure
    cmp eax, NODE_CAP_LOAD;   je .Lae_cap_load
    cmp eax, NODE_CALL_IND;   je .Lae_call_ind
.Lae_zero:
    mov edi, 0xD2800000; call a64_emit32
    jmp .Lae_ret

.Lae_int:
.Lae_bool:
    xor edi, edi
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_mov_imm64
    jmp .Lae_ret

.Lae_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_add_rodata
    xor edi, edi
    mov esi, eax
    call a64_emit_adr_rodata
    jmp .Lae_ret

.Lae_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz .Lae_ident_scalar
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_lea_var
    jmp .Lae_ret
.Lae_ident_scalar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var
    jmp .Lae_ret

.Lae_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lae_ev_agg
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_mov_imm64
    jmp .Lae_ret
.Lae_ev_agg:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM] # temp slot var_id
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_mov_imm64                      # x0 = tag
    mov edi, r13d
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    mov edi, 0xF9000060; call a64_emit32    # str x0, [x3, #0]
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov r15d, 1                             # slot 1..4
.Lae_ev_loop:
    cmp r14, -1
    je .Lae_ev_done
    mov rdi, r14
    call a64_emit_expr
    mov edi, r13d
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    mov edi, r15d
    shl edi, 10
    or edi, 0xF9000060                      # str x0, [x3, #8*slot]
    call a64_emit32
    inc r15d
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lae_ev_loop
.Lae_ev_done:
    mov edi, r13d
    xor esi, esi
    call a64_lea_var                        # return &temp_slot in x0
    jmp .Lae_ret

.Lae_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM] # temp slot var_id
    mov rdi, r12
    mov esi, r13d
    xor edx, edx
    call a64_emit_struct_lit_into
    mov edi, r13d
    xor esi, esi
    call a64_lea_var                        # return &temp_slot in x0
    jmp .Lae_ret

.Lae_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = struct ptr
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_add_reg_imm                    # x0 = &struct.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lae_ret                            # nested aggregate: return pointer in x0
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call a64_load_x3
    jmp .Lae_ret

.Lae_null:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    mov edi, 0xF900007F; call a64_emit32    # str xzr, [x3, #0]
    mov edi, 0xF900047F; call a64_emit32    # str xzr, [x3, #8]
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    jmp .Lae_ret

.Lae_opt_wrap:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = scalar val or agg ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_opt_inner
    mov ebx, eax
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jnz .Lae_ow_agg
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    mov edi, 0xD2800020; call a64_emit32    # movz x0, #1
    mov edi, 0xF9000060; call a64_emit32    # str x0, [x3, #0]
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    jmp .Lae_ret
.Lae_ow_agg:
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (src)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 2
    call a64_lea_var                        # x2 = &temp_slot
    mov edi, 0xD2800020; call a64_emit32    # movz x0, #1
    mov edi, 0xF9000040; call a64_emit32    # str x0, [x2, #0] (tag = 1)
    mov edi, 0x91002042; call a64_emit32    # add x2, x2, #8 (dst = &temp_slot.val)
    mov edi, ebx
    call ty_exact_size
    mov edi, eax
    call a64_emit_agg_copy_bytes
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_lea_var                        # x0 = &temp_slot
    jmp .Lae_ret

.Lae_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_lea_var                        # x0 = &local_opt
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = byref_opt_ptr
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 3f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret
3:  mov edi, 0x91002000; call a64_emit32    # add x0, x0, #8
    jmp .Lae_ret

# --- Closure Construction on ARM64 (`NODE_CLOSURE`: 16B `{ fn_ptr, env_ptr }`) ---
.Lae_closure:
    # adr x0, target_fn (patched via PATCH_CALL_FN)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x10000000; call a64_emit32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    xor ecx, ecx
    call patch_add
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 9
    call a64_lea_var                        # x9 = &closure_slot
    mov edi, 0xF9000120; call a64_emit32    # str x0, [x9, #0]

    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    test r14d, r14d
    jnz .Lae_cl_capturing
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    jmp .Lae_cl_ret

.Lae_cl_capturing:
    dec r14d
    imul r15, r14, CAP_ENTRY_SIZE
    lea rax, [rip + g_captures]
    add r15, rax
    xor edi, edi
    mov esi, dword ptr [r15 + 4]            # env_bytes
    call a64_mov_imm64
    mov edi, HELPER_STR_ALLOC
    xor esi, esi
    call a64_emit_bl_helper                 # x0 = env_ptr
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 9
    call a64_lea_var
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]

    xor ebx, ebx
.Lae_cl_loop:
    cmp ebx, dword ptr [r15 + 0]
    jae .Lae_cl_ret
    mov edi, dword ptr [r15 + 48 + rbx * 4] # cap_ty
    call ty_agg_size
    test eax, eax
    jnz .Lae_cl_agg
    # 8-byte scalar / f64 / f32 / str / bool / unit-enum capture
    mov edi, dword ptr [r15 + 16 + rbx * 4] # outer var_id (a64_load_var handles freg via fmov!)
    xor esi, esi
    call a64_load_var                       # x0 = captured value
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 9
    call a64_lea_var
    mov edi, 0xF9400529; call a64_emit32    # ldr x9, [x9, #8] (env_ptr)
    mov esi, dword ptr [r15 + 80 + rbx * 4] # env_off
    test esi, esi
    jz 1f
    mov edi, 9
    call a64_add_reg_imm
1:  mov edi, 0xF9000120; call a64_emit32    # str x0, [x9]
    jmp .Lae_cl_next
.Lae_cl_agg:
    push rax                                # agg_sz
    mov edi, dword ptr [r15 + 16 + rbx * 4]
    mov esi, 1
    call a64_emit_vec_ptr                   # x1 = src addr (handles VMETA_BYREF!)
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 2
    call a64_lea_var
    mov edi, 0xF9400442; call a64_emit32    # ldr x2, [x2, #8] (env_ptr)
    mov esi, dword ptr [r15 + 80 + rbx * 4]
    test esi, esi
    jz 2f
    mov edi, 2
    call a64_add_reg_imm
2:  pop rdi                                 # agg_sz
    call a64_emit_agg_copy_bytes
.Lae_cl_next:
    inc ebx
    jmp .Lae_cl_loop

.Lae_cl_ret:
    mov edi, dword ptr [r12 + NODE_OFF_D]
    xor esi, esi
    call a64_lea_var                        # x0 = &{fn_ptr, env_ptr}
    jmp .Lae_ret

# --- Captured Variable Load on ARM64 (`NODE_CAP_LOAD`) ---
.Lae_cap_load:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = env_ptr
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    test esi, esi
    jz 1f
    xor edi, edi
    call a64_add_reg_imm
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lae_ret                            # aggregate: return pointer in x0
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0]
    jmp .Lae_ret

# --- Indirect Closure Call on ARM64 (`NODE_CALL_IND`, native AAPCS64 d0..d3 for f64!) ---
.Lae_call_ind:
    sub rsp, 32                             # [0..15]=push_is_fp[16], [16..31]=push_reg[16]
    # Free previous temp Vec/SB/Map/Set slot if returning an owned container
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
1:  # Evaluate callee -> x0 = &{fn_ptr, env_ptr}
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    # Push fn_ptr: ldr x1, [x0, #0]; str x1, [sp, #-16]!
    mov edi, 0xF9400001; call a64_emit32
    mov edi, 0xF81F0FE1; call a64_emit32

    xor r14d, r14d                          # total pushed ABI args
    xor r15d, r15d                          # int reg index (ix)
    xor ebx, ebx                            # f64 reg index (fx)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 2f
    # Aggregate return: save env_ptr in x10, push &sret_temp (x0), then push env_ptr (x1)
    mov edi, 0xF940040A; call a64_emit32    # ldr x10, [x0, #8]
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    call a64_push_x0
    mov byte ptr [rsp + r14], 0
    mov byte ptr [rsp + 16 + r14], r15b
    inc r14d; inc r15d
    mov edi, 0xAA0A03E0; call a64_emit32    # mov x0, x10
    jmp 3f
2:  mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
3:  call a64_push_x0                        # push env_ptr
    mov byte ptr [rsp + r14], 0
    mov byte ptr [rsp + 16 + r14], r15b
    inc r14d; inc r15d

    # Look up FnType param types to route TY_F64 args into d0..d3
    mov eax, dword ptr [r12 + NODE_OFF_C]
    sub eax, TY_FN_BASE
    shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]
    add rax, rcx
    push rax                                # [rsp+0]=fnt_ptr (shifts stack by +8!)
    mov r13, qword ptr [r12 + NODE_OFF_B]   # arg cursor
    xor ecx, ecx                            # user arg idx k
4:  cmp r13, -1
    je 5f
    push rcx
    mov rdi, r13
    call a64_emit_expr
    call a64_push_x0
    pop rcx
    mov rax, qword ptr [rsp]                # fnt_ptr
    mov edx, dword ptr [rax + FNTYPE_OFF_PTYPES + rcx * 4]
    cmp edx, TY_F64
    je 41f
    mov byte ptr [rsp + 8 + r14], 0
    mov byte ptr [rsp + 24 + r14], r15b
    inc r15d
    jmp 42f
41: mov byte ptr [rsp + 8 + r14], 1
    mov byte ptr [rsp + 24 + r14], bl
    inc ebx
42: inc r14d
    inc ecx
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp 4b
5:  add rsp, 8                              # drop fnt_ptr

    # Pop args in reverse order into x0..x5 / d0..d3
    dec r14d
6:  cmp r14d, 0
    jl 7f
    cmp byte ptr [rsp + r14], 0
    jne 61f
    movzx edi, byte ptr [rsp + 16 + r14]
    call a64_pop
    jmp 62f
61: mov edi, 16
    call a64_pop                            # pop into x16
    movzx edi, byte ptr [rsp + 16 + r14]
    or edi, 0x9E670200                      # fmov d<reg>, x16
    call a64_emit32
62: dec r14d
    jmp 6b
7:  # Pop fn_ptr into x16 and blr x16
    mov edi, 16; call a64_pop
    mov edi, 0xD63F0200; call a64_emit32    # blr x16
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    jne 8f
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
8:  add rsp, 32
    jmp .Lae_ret

.Lae_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = opt_ptr
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0]
    mov edi, 1
    call a64_emit_cbz_ph                    # cbz x1, .fallback
    mov r13, rax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jnz 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 15f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp 2f
15: mov edi, 0x91002000; call a64_emit32    # add x0, x0, #8
2:  call a64_emit_b_ph                      # b .done
    mov r14, rax
    mov edi, r13d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, r14d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b26
    jmp .Lae_ret

.Lae_res_ctor:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    xor r14d, r14d                          # tag 0 = ok
    mov r15d, dword ptr [rcx + rax + RES_OFF_OK_TY]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_OK
    je 1f
    mov r14d, 1                             # tag 1 = err
    mov r15d, dword ptr [rcx + rax + RES_OFF_ERR_TY]
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jnz 2f
    mov edi, r13d
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    jmp 3f
2:  push rax                                # agg_size
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, r13d
    mov esi, 2
    call a64_lea_var                        # x2 = &temp_slot
    mov edi, 0x91002042; call a64_emit32    # add x2, x2, #8
    pop rdi
    call a64_emit_agg_copy
    mov edi, r13d
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
3:  xor edi, edi
    mov esi, r14d
    call a64_mov_imm64                      # x0 = tag
    mov edi, 0xF9000060; call a64_emit32    # str x0, [x3, #0]
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    jmp .Lae_ret

.Lae_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = res_ptr
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0]
    mov edi, 1
    call a64_emit_cbz_ph                    # cbz x1, .ok
    mov r13, rax

    mov r14d, dword ptr [r12 + NODE_OFF_AUX] # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lae_to_catch

    # Propagate via hidden sret_ptr (var_id 0)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi
    mov esi, 2
    call a64_load_var                       # x2 = sret_ptr
    mov edi, 0xD2800024; call a64_emit32    # movz x4, #1
    mov edi, 0xF9000044; call a64_emit32    # str x4, [x2, #0]
    mov edi, 0x91002021; call a64_emit32    # add x1, x1, #8
    mov edi, 0x91002042; call a64_emit32    # add x2, x2, #8
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 1f
    mov edi, 0xF9400024; call a64_emit32    # ldr x4, [x1, #0]
    mov edi, 0xF9000044; call a64_emit32    # str x4, [x2, #0]
    jmp 2f
1:  mov edi, eax
    call a64_emit_agg_copy
2:  xor edi, edi
    xor esi, esi
    call a64_load_var                       # x0 = sret_ptr
    call a64_emit_epilogue
    jmp .Lae_to_ok

.Lae_to_catch:
    mov r15, qword ptr [rip + a64_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1
    je .Lae_to_jmp
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 3f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    mov edi, ebx
    xor esi, esi
    call a64_store_var
    jmp .Lae_to_jmp
3:  push rax
    mov edi, 0x91002001; call a64_emit32    # add x1, x0, #8
    mov edi, ebx
    mov esi, 2
    call a64_lea_var                        # x2 = &catch_err_var
    pop rdi
    call a64_emit_agg_copy
.Lae_to_jmp:
    call a64_emit_b_ph                      # b catch_handler
    mov rcx, qword ptr [r15 + 24]
    cmp rcx, 64
    jae .Lae_to_ok
    mov dword ptr [r15 + 32 + rcx * 4], eax
    inc qword ptr [r15 + 24]

.Lae_to_ok:
    mov edi, r13d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 4f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret
4:  mov edi, 0x91002000; call a64_emit32    # add x0, x0, #8
    jmp .Lae_ret

.Lae_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_MINUS; je .Lae_neg
    cmp eax, TOK_BANG;  je .Lae_not
    cmp eax, TOK_TILDE; je .Lae_bnot
    jmp .Lae_ret
.Lae_neg:
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r14d, TY_F64; je .Lae_neg_f64
    cmp r14d, TY_F32; je .Lae_neg_f32
    cmp r14d, TY_I64
    jne 1f
    mov edi, 0xEB0003E0; call a64_emit32    # negs x0, x0
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lae_ret
    mov rdi, r12
    call a64_set_loc
    mov edi, 6                              # b.vs
    mov esi, TRAP_OVERFLOW
    call a64_emit_bcond_trap
    jmp .Lae_ret
.Lae_neg_f64:
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E614000; call a64_emit32    # fneg d0, d0
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret
.Lae_neg_f32:
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E214000; call a64_emit32    # fneg s0, s0
    mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Lae_ret
1:  mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov rdi, r12
    call a64_set_loc
    mov edi, r14d
    call a64_emit_norm_check
    jmp .Lae_ret
.Lae_not:
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq (csinc x0, xzr, xzr, ne)
    jmp .Lae_ret
.Lae_bnot:
    mov edi, 0xAA2003E0; call a64_emit32    # mvn x0, x0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_wrap
    jmp .Lae_ret

.Lae_cast:
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]   # src type
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]  # dst type
    cmp r13d, r14d
    jne 90f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    jmp .Lae_ret
90: cmp r13d, TY_F64
    jne 91f
    cmp r14d, TY_F32
    je 91f
    # Fast direct f64 -> int cast (zero fmov d0, x0!)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into
    cmp r14d, TY_U64; je 7f
    mov edi, 0x9E780000; call a64_emit32    # fcvtzs x0, d0
    mov edi, r14d; call a64_emit_wrap
    jmp .Lae_ret
91: mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    cmp r14d, TY_F32; je .Lae_cast_to_flt
    cmp r14d, TY_F64; je .Lae_cast_to_flt
    cmp r13d, TY_F32; je .Lae_cast_from_flt
    cmp r13d, TY_F64; je .Lae_cast_from_flt
    cmp r14d, TY_BOOL
    je 1f
    mov edi, r14d
    call a64_emit_wrap
    jmp .Lae_ret
1:  mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F07E0; call a64_emit32    # cset x0, ne
    jmp .Lae_ret
.Lae_cast_to_flt:
    cmp r13d, TY_F64; je .Lae_c_f64_f32
    cmp r13d, TY_F32; je .Lae_c_f32_f64
    cmp r14d, TY_F32; je .Lae_c_int_f32
    cmp r13d, TY_U64; je 2f
    mov edi, 0x9E620000; call a64_emit32    # scvtf d0, x0
    jmp 3f
2:  mov edi, 0x9E630000; call a64_emit32    # ucvtf d0, x0
3:  mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret
.Lae_c_int_f32:
    cmp r13d, TY_U64; je 4f
    mov edi, 0x9E220000; call a64_emit32    # scvtf s0, x0
    jmp 5f
4:  mov edi, 0x9E230000; call a64_emit32    # ucvtf s0, x0
5:  mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Lae_ret
.Lae_c_f64_f32:
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E624000; call a64_emit32    # fcvt s0, d0
    mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Lae_ret
.Lae_c_f32_f64:
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E22C000; call a64_emit32    # fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret
.Lae_cast_from_flt:
    cmp r13d, TY_F32; je 6f
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    cmp r14d, TY_U64; je 7f
    mov edi, 0x9E780000; call a64_emit32    # fcvtzs x0, d0
    mov edi, r14d; call a64_emit_wrap
    jmp .Lae_ret
7:  mov edi, 0x9E790000; call a64_emit32    # fcvtzu x0, d0
    jmp .Lae_ret
6:  mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    cmp r14d, TY_U64; je 8f
    mov edi, 0x9E380000; call a64_emit32    # fcvtzs x0, s0
    mov edi, r14d; call a64_emit_wrap
    jmp .Lae_ret
8:  mov edi, 0x9E390000; call a64_emit32    # fcvtzu x0, s0
    jmp .Lae_ret

.Lae_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lae_and
    cmp ebx, TOK_OR;  je .Lae_or
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    je .Lae_null_cmp
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lae_str_op

    # Native f64 path (zero stack push/pop, zero intermediate int<->FP fmov!)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_F64
    jne .Lae_bin_nonf64
    cmp ebx, TOK_EQ; jb .Lae_bin_f64_arith
    cmp ebx, TOK_GE; ja .Lae_bin_f64_arith
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_fcmp_pair
    jmp .Lae_fcmp_cc
.Lae_bin_f64_arith:
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret

.Lae_bin_nonf64:
    # Direct register-immediate & register-register ARM64 ALU (zero mov/stack glue!)
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je .Lae_bin_fast_chk
    cmp eax, TY_U64; je .Lae_bin_fast_chk
    cmp eax, TY_PTR; jne .Lae_bin_std
.Lae_bin_fast_chk:
    # Check if RHS is NODE_INT for direct ARM64 immediate instruction (add/sub/cmp/lsl/asr/lsr/and-mask)
    mov r14, qword ptr [r12 + NODE_OFF_B]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT
    jne .Lae_bin_try_rr
    mov r15, qword ptr [r14 + NODE_OFF_A]   # r15 = imm64
    # Fast +/- with 12-bit imm (0..4095)
    cmp ebx, TOK_PLUS;       je .Lae_bf_addsub_imm
    cmp ebx, TOK_MINUS;      je .Lae_bf_addsub_imm
    cmp ebx, TOK_PLUS_WRAP;  je .Lae_bf_addsub_imm
    cmp ebx, TOK_MINUS_WRAP; je .Lae_bf_addsub_imm
    # Fast cmp with 12-bit imm (0..4095)
    cmp ebx, TOK_EQ; jb .Lae_bf_chk_shift
    cmp ebx, TOK_GE; ja .Lae_bf_chk_shift
    cmp r15, 4095; ja .Lae_bin_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  shl eax, 5
    mov edi, r15d; shl edi, 10
    or edi, eax; or edi, 0xF100001F         # cmp xRn, #imm12
    call a64_emit32
    jmp .Lae_cmp_finish
.Lae_bf_addsub_imm:
    cmp r15, 4095; ja .Lae_bin_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  shl eax, 5
    mov edi, r15d; shl edi, 10; or edi, eax
    cmp ebx, TOK_PLUS_WRAP;  je 2f
    cmp ebx, TOK_MINUS_WRAP; je 2f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 2f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 3f
    or edi, 0xF1000000; call a64_emit32     # subs x0, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 4f; mov edi, 3
4:  mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
3:  or edi, 0xB1000000; call a64_emit32     # adds x0, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 5f; mov edi, 2
5:  mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
2:  cmp ebx, TOK_PLUS; je 6f
    cmp ebx, TOK_PLUS_WRAP; je 6f
    or edi, 0xD1000000; call a64_emit32; jmp .Lae_ret # sub x0, xRn, #imm12
6:  or edi, 0x91000000; call a64_emit32; jmp .Lae_ret # add x0, xRn, #imm12

.Lae_bf_chk_shift:
    cmp ebx, TOK_SLASH; je .Lae_bf_chk_div
    cmp ebx, TOK_PERCENT; je .Lae_bf_chk_div
    cmp ebx, TOK_STAR; je .Lae_bf_chk_mul
    cmp ebx, TOK_STAR_WRAP; je .Lae_bf_chk_mul
    cmp ebx, TOK_SHL; je .Lae_bf_shl_imm
    cmp ebx, TOK_SHR; je .Lae_bf_shr_imm
    cmp ebx, TOK_AMP; jne .Lae_bin_std
    jmp .Lae_bf_and_imm
.Lae_bf_chk_mul:
    mov rdi, r12; call a64_set_loc
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r15
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    xor r8d, r8d
    call a64_try_const_mul
    test eax, eax
    jnz .Lae_ret
    jmp .Lae_bin_std
.Lae_bf_chk_div:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_I64; je 1f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne .Lae_bin_std
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r15
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    xor r8d, r8d
    call a64_try_const_divmod
    test eax, eax
    jnz .Lae_ret
    jmp .Lae_bin_std
.Lae_bf_and_imm:
    # Fast `x & ((1<<bits)-1)` (1..63 bits: 0xFF, 0x7F, 0x3F, 0xFFFF, 0x7FFFFFFF, 0xFFFFFFFF!)
    test r15, r15; jle .Lae_bin_std
    lea rax, [r15 + 1]
    mov rcx, rax; dec rcx; test rax, rcx; jnz .Lae_bin_std
    bsf r15, rax                            # r15 = bits (1..63)
    dec r15d                                # imms = bits - 1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  shl eax, 5
    mov edi, r15d; shl edi, 10; or edi, eax; or edi, 0x92400000 # and x0, xRn, #mask
    call a64_emit32
    jmp .Lae_ret
.Lae_bf_shl_imm:
    cmp r15, 63; ja .Lae_bin_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  test r15d, r15d; jnz 2f
    test eax, eax; jz .Lae_ret
    xor edi, edi; mov esi, eax; call a64_mov_rr; jmp .Lae_ret
2:  shl eax, 5
    mov ecx, 64; sub ecx, r15d; and ecx, 63; shl ecx, 16 # immr
    mov edx, 63; sub edx, r15d; shl edx, 10              # imms
    mov edi, 0xD3400000; or edi, ecx; or edi, edx; or edi, eax # lsl x0, xRn, #k
    call a64_emit32
    jmp .Lae_ret
.Lae_bf_shr_imm:
    cmp r15, 63; ja .Lae_bin_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    xor eax, eax
1:  test r15d, r15d; jnz 2f
    test eax, eax; jz .Lae_ret
    xor edi, edi; mov esi, eax; call a64_mov_rr; jmp .Lae_ret
2:  shl eax, 5
    mov ecx, r15d; shl ecx, 16
    mov edi, 0x9340FC00                     # asr x0, xRn, #k (i64)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    jne 3f
    mov edi, 0xD340FC00                     # lsr x0, xRn, #k (u64)
3:  or edi, ecx; or edi, eax
    call a64_emit32
    jmp .Lae_ret

.Lae_bin_try_rr:
    # Fast reg-reg direct ALU when BOTH lhs and rhs live in registers (0 movs, 0 stack!)
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg; mov r14d, eax
    cmp r14d, 0; jl .Lae_bin_std
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg; mov r15d, eax
    cmp r15d, 0; jl .Lae_bin_std
    # Comparisons: cmp xRn, xRm
    cmp ebx, TOK_EQ; jb .Lae_bf_rr_alu
    cmp ebx, TOK_GE; ja .Lae_bf_rr_alu
    mov edi, r15d; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xRn, xRm
    call a64_emit32
    jmp .Lae_cmp_finish
.Lae_bf_rr_alu:
    mov edi, r15d; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax
    cmp ebx, TOK_AMP;        jne 1f; or edi, 0x8A000000; call a64_emit32; jmp .Lae_ret
1:  cmp ebx, TOK_PIPE;       jne 2f; or edi, 0xAA000000; call a64_emit32; jmp .Lae_ret
2:  cmp ebx, TOK_CARET;      jne 3f; or edi, 0xCA000000; call a64_emit32; jmp .Lae_ret
3:  cmp ebx, TOK_PLUS_WRAP;  jne 31f; or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret
31: cmp ebx, TOK_MINUS_WRAP; jne 32f; or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret
32: cmp ebx, TOK_STAR_WRAP;  jne 33f; or edi, 0x9B007C00; call a64_emit32; jmp .Lae_ret
33: cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 39f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 39f
    cmp ebx, TOK_PLUS;  je 34f
    cmp ebx, TOK_MINUS; jne .Lae_bin_std
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    or edi, 0xEB000000; call a64_emit32     # subs x0, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 35f; mov edi, 3
35: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
34: push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    or edi, 0xAB000000; call a64_emit32     # adds x0, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 36f; mov edi, 2
36: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
39: cmp ebx, TOK_PLUS;  jne 4f; or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret
4:  cmp ebx, TOK_MINUS; jne 5f; or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret
5:  cmp ebx, TOK_STAR;  jne .Lae_bin_std; or edi, 0x9B007C00; call a64_emit32; jmp .Lae_ret

.Lae_bin_std:
    # Standard fast integer/f32 binary path: skip push/pop if rhs OR lhs is register ident or int literal
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_ireg
    cmp eax, 0
    jl .Lae_bin_chk_imm
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    pop rsi
    mov edi, 1
    call a64_mov_rr                         # mov x1, x<rhs>
    jmp .Lae_bin_have_ops
.Lae_bin_chk_imm:
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lae_bin_chk_lhs_reg
    push qword ptr [rax + NODE_OFF_A]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    pop rsi
    mov edi, 1
    call a64_mov_imm64                      # x1 = rhs imm
    jmp .Lae_bin_have_ops
.Lae_bin_chk_lhs_reg:
    # Zero-stack fast path: `reg_lhs <op> complex_rhs`!
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_try_ireg
    cmp eax, 0
    jl .Lae_bin_chk_lhs_imm
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr                      # x0 = rhs
    pop r14                                 # r14d = x<lhs>
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 10f
    cmp eax, TY_U64; je 10f
    cmp eax, TY_PTR; jne 19f
10: cmp ebx, TOK_EQ; jb 11f
    cmp ebx, TOK_GE; ja 11f
    mov edi, r14d; shl edi, 5
    or edi, 0xEB00001F                      # cmp x<lhs>, x0
    call a64_emit32
    jmp .Lae_cmp_finish
11: mov edi, r14d; shl edi, 5
    cmp ebx, TOK_AMP;        jne 12f; or edi, 0x8A000000; call a64_emit32; jmp .Lae_ret
12: cmp ebx, TOK_PIPE;       jne 13f; or edi, 0xAA000000; call a64_emit32; jmp .Lae_ret
13: cmp ebx, TOK_CARET;      jne 14f; or edi, 0xCA000000; call a64_emit32; jmp .Lae_ret
14: cmp ebx, TOK_PLUS_WRAP;  je 161f
    cmp ebx, TOK_MINUS_WRAP; je 16f
    cmp ebx, TOK_PLUS;       je 15f
    cmp ebx, TOK_MINUS;      jne 19f
15: cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 160f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 160f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 151f
    or edi, 0xEB000000; call a64_emit32     # subs x0, x<lhs>, x0
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 152f; mov edi, 3
152: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
151: or edi, 0xAB000000; call a64_emit32    # adds x0, x<lhs>, x0
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 153f; mov edi, 2
153: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
160: cmp ebx, TOK_PLUS; je 161f
16: or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret # sub x0, x<lhs>, x0
161: or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret # add x0, x<lhs>, x0
19: mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_rr
    jmp .Lae_bin_have_ops
.Lae_bin_chk_lhs_imm:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lae_bin_chk_shift_rhs
    push qword ptr [rax + NODE_OFF_A]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    pop rsi
    xor edi, edi; call a64_mov_imm64        # x0 = lhs imm
    jmp .Lae_bin_have_ops
.Lae_bin_chk_shift_rhs:
    # Hardware shifted-register RHS: `expr <op> (xRm <<|>> #k)` (ZERO stack ops, 1 insn!)
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 30f
    cmp eax, TY_U64; je 30f
    cmp eax, TY_PTR; jne .Lae_bin_push
30: mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_shifted_ireg
    cmp eax, 0; jl .Lae_bin_push
    # Check op is supported by shifted-register instruction
    cmp ebx, TOK_AMP;        je 31f
    cmp ebx, TOK_PIPE;       je 31f
    cmp ebx, TOK_CARET;      je 31f
    cmp ebx, TOK_PLUS;       je 31f
    cmp ebx, TOK_MINUS;      je 31f
    cmp ebx, TOK_PLUS_WRAP;  je 31f
    cmp ebx, TOK_MINUS_WRAP; je 31f
    cmp ebx, TOK_EQ;  jb .Lae_bin_push
    cmp ebx, TOK_GE;  ja .Lae_bin_push
31: push rax; push rcx
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    pop rcx; pop r14                        # r14d = xRm, ecx = shift_field
    mov edi, r14d; shl edi, 16; or edi, ecx # Rn=x0(0), Rd=x0(0)
    cmp ebx, TOK_EQ; jb 32f
    cmp ebx, TOK_GE; ja 32f
    or edi, 0xEB00001F; call a64_emit32     # cmp x0, xRm, shift #k
    jmp .Lae_cmp_finish
32: cmp ebx, TOK_AMP;        jne 33f; or edi, 0x8A000000; call a64_emit32; jmp .Lae_ret
33: cmp ebx, TOK_PIPE;       jne 34f; or edi, 0xAA000000; call a64_emit32; jmp .Lae_ret
34: cmp ebx, TOK_CARET;      jne 35f; or edi, 0xCA000000; call a64_emit32; jmp .Lae_ret
35: cmp ebx, TOK_PLUS_WRAP;  je 38f
    cmp ebx, TOK_MINUS_WRAP; je 39f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 37f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 37f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 36f
    or edi, 0xEB000000; call a64_emit32     # subs x0, x0, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 361f; mov edi, 3
361: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
36: or edi, 0xAB000000; call a64_emit32     # adds x0, x0, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 362f; mov edi, 2
362: mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap; jmp .Lae_ret
37: cmp ebx, TOK_PLUS; je 38f
39: or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret
38: or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret
.Lae_bin_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi
    call a64_pop                            # x0 = lhs
.Lae_bin_have_ops:

    cmp ebx, TOK_EQ;  jb .Lae_arith
    cmp ebx, TOK_GE;  ja .Lae_arith

    # Comparison -> bool (0/1) in x0
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_F64; je .Lae_fcmp64
    cmp eax, TY_F32; je .Lae_fcmp32
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
.Lae_cmp_finish:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + rax], 0
    jne .Lae_cmp_u
    cmp ebx, TOK_EQ;  mov edx, 0;  je .Lae_cset
    cmp ebx, TOK_NEQ; mov edx, 1;  je .Lae_cset
    cmp ebx, TOK_LT;  mov edx, 11; je .Lae_cset
    cmp ebx, TOK_LE;  mov edx, 13; je .Lae_cset
    cmp ebx, TOK_GT;  mov edx, 12; je .Lae_cset
    mov edx, 10                             # ge
    jmp .Lae_cset
.Lae_fcmp64:
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x9E670021; call a64_emit32    # fmov d1, x1
    mov edi, 0x1E612000; call a64_emit32    # fcmp d0, d1
    jmp .Lae_fcmp_cc
.Lae_fcmp32:
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E270021; call a64_emit32    # fmov s1, w1
    mov edi, 0x1E212000; call a64_emit32    # fcmp s0, s1
.Lae_fcmp_cc:
    # ARM64 fcmp sets NZCV=0011 on NaN: eq(0)/ne(1)/mi(4)/ls(9)/gt(12)/ge(10) are all NaN-safe
    cmp ebx, TOK_EQ;  mov edx, 0;  je .Lae_cset
    cmp ebx, TOK_NEQ; mov edx, 1;  je .Lae_cset
    cmp ebx, TOK_LT;  mov edx, 4;  je .Lae_cset   # mi (N=1)
    cmp ebx, TOK_LE;  mov edx, 9;  je .Lae_cset   # ls (C=0 || Z=1)
    cmp ebx, TOK_GT;  mov edx, 12; je .Lae_cset   # gt (Z=0 && N==V)
    mov edx, 10                                    # ge (N==V)
    jmp .Lae_cset
.Lae_cmp_u:
    cmp ebx, TOK_EQ;  mov edx, 0;  je .Lae_cset
    cmp ebx, TOK_NEQ; mov edx, 1;  je .Lae_cset
    cmp ebx, TOK_LT;  mov edx, 3;  je .Lae_cset   # lo/cc
    cmp ebx, TOK_LE;  mov edx, 9;  je .Lae_cset   # ls
    cmp ebx, TOK_GT;  mov edx, 8;  je .Lae_cset   # hi
    mov edx, 2                                    # hs/cs
.Lae_cset:
    # cset x0, cond == csinc x0, xzr, xzr, invert(cond)
    xor edx, 1
    shl edx, 12
    or edx, 0x9A9F07E0
    mov edi, edx
    call a64_emit32
    jmp .Lae_ret

.Lae_arith:
    mov rdi, r12
    call a64_set_loc
    mov edi, ebx
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    call a64_emit_binop
    jmp .Lae_ret

.Lae_null_cmp:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, r13
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  call a64_emit_expr                      # x0 = opt_ptr
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0, #0]
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0                     # cset x0, eq (== null)
    cmp ebx, TOK_EQ
    je 2f
    mov edi, 0x9A9F07E0                     # cset x0, ne (!= null)
2:  call a64_emit32
    jmp .Lae_ret

.Lae_str_op:
    # Zero-stack fast paths when RHS is NODE_STR / xReg or LHS is xReg
    mov r14, qword ptr [r12 + NODE_OFF_B]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_STR
    jne .Lae_str_chk_rreg
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, qword ptr [r14 + NODE_OFF_B]
    call a64_add_rodata
    mov edi, 1; mov esi, eax; call a64_emit_adr_rodata # adr x1, ro_off
    jmp .Lae_str_have_ops
.Lae_str_chk_rreg:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg
    cmp eax, 0; jl .Lae_str_chk_lreg
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    pop rsi
    mov edi, 1; call a64_mov_rr
    jmp .Lae_str_have_ops
.Lae_str_chk_lreg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jl .Lae_str_push
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    pop rsi
    xor edi, edi; call a64_mov_rr
    jmp .Lae_str_have_ops
.Lae_str_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; call a64_pop              # pop x0
.Lae_str_have_ops:
    cmp ebx, TOK_PLUS
    je .Lae_str_concat
    mov edi, HELPER_STR_EQ; mov esi, HBIT_STR_EQ; call a64_emit_bl_helper
    cmp ebx, TOK_EQ
    je .Lae_ret
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    jmp .Lae_ret
.Lae_str_concat:
    mov edi, HELPER_STR_CONCAT; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lae_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_STR_LEN;      je .Lam_str_len
    cmp ebx, BUILTIN_STR_SLICE;    je .Lam_str_slice
    cmp ebx, BUILTIN_STR_STARTS;   je .Lam_str_starts
    cmp ebx, BUILTIN_STR_ENDS;     je .Lam_str_ends
    cmp ebx, BUILTIN_STR_CONTAINS; je .Lam_str_contains
    cmp ebx, BUILTIN_STR_INDEX_OF; je .Lam_str_indexof
    cmp ebx, BUILTIN_TO_STRING;    je .Lam_to_string
    cmp ebx, BUILTIN_STR_SPLIT;    je .Lam_str_split
    cmp ebx, BUILTIN_VEC_PUSH;     je .Lam_vec_push
    cmp ebx, BUILTIN_VEC_POP;      je .Lam_vec_pop
    cmp ebx, BUILTIN_VEC_LEN;      je .Lam_vec_len
    cmp ebx, BUILTIN_VEC_CAP;      je .Lam_vec_cap
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lam_vec_is_empty
    cmp ebx, BUILTIN_VEC_CLEAR;    je .Lam_vec_clear
    cmp ebx, BUILTIN_SB_APPEND;    je .Lam_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lam_sb_app_byte
    cmp ebx, BUILTIN_SB_APPEND_INT;  je .Lam_sb_app_int
    cmp ebx, BUILTIN_SB_CLEAR;     je .Lam_vec_clear
    cmp ebx, BUILTIN_SB_TO_STR;    je .Lam_sb_to_str
    cmp ebx, BUILTIN_MAP_SET;      je .Lam_map_set
    cmp ebx, BUILTIN_SET_ADD;      je .Lam_set_add
    cmp ebx, BUILTIN_MAP_GET;      je .Lam_map_get
    cmp ebx, BUILTIN_MAP_HAS;      je .Lam_map_has
    cmp ebx, BUILTIN_MAP_REMOVE;   je .Lam_map_rem
    cmp ebx, BUILTIN_MAP_CLEAR;    je .Lam_map_clear
    cmp ebx, BUILTIN_STR_TRIM;     je .Lam_str_trim
    cmp ebx, BUILTIN_STR_REPLACE;  je .Lam_str_replace
    cmp ebx, BUILTIN_STR_UPPER;    je .Lam_str_upper
    cmp ebx, BUILTIN_STR_LOWER;    je .Lam_str_lower
    cmp ebx, BUILTIN_VEC_SORT;     je .Lam_vec_sort
    cmp ebx, BUILTIN_VEC_REVERSE;  je .Lam_vec_reverse
    cmp ebx, BUILTIN_VEC_FILL;     je .Lam_vec_fill
    cmp ebx, BUILTIN_VEC_SUM;      je .Lam_vec_sum
    cmp ebx, BUILTIN_STR_TRIM_START
    jb .Lae_ret
    cmp ebx, BUILTIN_STR_CHAR_CODE_AT
    jbe .Lam_str_ext
    jmp .Lae_ret

.Lam_map_set:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0                        # push &map
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a64_emit_expr
    call a64_push_x0                        # push key
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (val)
    mov edi, 1; call a64_pop                # x1 = key
    xor edi, edi; call a64_pop              # x0 = &map
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_SET; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_set_add:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (key)
    xor edi, edi; call a64_pop              # x0 = &set
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_SET; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_map_get:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (key)
    xor edi, edi; call a64_pop              # x0 = &map
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var # x2 = &out_opt
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_GET; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_map_has:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32
    xor edi, edi; call a64_pop
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 -> returns bool
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_GET; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_map_rem:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32
    xor edi, edi; call a64_pop
    mov edi, 2; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_REMOVE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_map_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_str_trim:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, HELPER_STR_TRIM; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_str_upper:
    mov r14d, 1; jmp 1f
.Lam_str_lower:
    xor r14d, r14d
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 1; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_STR_CASE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_str_replace:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a64_emit_expr
    call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # x2 = to
    mov edi, 1; call a64_pop                # x1 = from
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, HELPER_STR_REPLACE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_vec_push:
    call a64_emit_inline_vec_push
    test eax, eax
    jnz .Lae_ret
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0                        # push &vec
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (val or &item)
    xor edi, edi; call a64_pop              # x0 = &vec
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lam_vec_push_agg
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov esi, eax
    mov edi, 2; call a64_mov_imm64          # x2 = elem_size
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_vec_push_agg:
    # x0 = &vec, x1 = &item; snapshot item on stack during cold grow (safe even for v.push(v[0])!)
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r13d, eax                           # elem_sz
    lea r14d, [r13d + 15]
    and r14d, -16                           # aligned_sz
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0xF940080A; call a64_emit32    # ldr x10, [x0, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph      # b.lo .fast
    mov r15, rax
    # Cold grow path: save &vec, allocate snapshot on stack, copy [x1] -> [sp]
    mov edi, 0xA9BF7FE0; call a64_emit32    # stp x0, xzr, [sp, #-16]!
    cmp r14d, 4095
    ja 11f
    mov edi, r14d; shl edi, 10; or edi, 0xD10003FF; call a64_emit32 # sub sp, sp, #aligned_sz
    jmp 12f
11: mov edi, 9; mov esi, r14d; call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
12: mov edi, 0x910003E2; call a64_emit32    # mov x2, sp (dst)
    mov edi, r13d; call a64_emit_agg_copy_bytes
    # Reload &vec into x0 from [sp + aligned_sz]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    xor edi, edi; mov esi, r14d; call a64_add_reg_imm
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0] (&vec)
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0x91000521; call a64_emit32    # add x1, x9, #1
    mov edi, 2; mov esi, r13d; call a64_mov_imm64 # x2 = elem_sz
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    # Reload &vec into x10, copy snapshot [sp] -> data + len * elem_sz
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp
    mov edi, 10; mov esi, r14d; call a64_add_reg_imm
    mov edi, 0xF940014A; call a64_emit32    # ldr x10, [x10] (&vec)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (src = snapshot)
    mov edi, 0xF9400142; call a64_emit32    # ldr x2, [x10, #0] (data)
    mov edi, 0xF9400549; call a64_emit32    # ldr x9, [x10, #8] (len)
    mov edi, 11; mov esi, r13d; call a64_mov_imm64
    mov edi, 0x9B0B0922; call a64_emit32    # madd x2, x9, x11, x2
    mov edi, r13d; call a64_emit_agg_copy_bytes
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000549; call a64_emit32    # str x9, [x10, #8]
    lea esi, [r14d + 16]
    cmp esi, 4095
    ja 13f
    mov edi, esi; shl edi, 10; or edi, 0x910003FF; call a64_emit32 # add sp, sp, #(aligned_sz+16)
    jmp 14f
13: mov edi, 9; call a64_mov_imm64
    mov edi, 0x8B2963FF; call a64_emit32    # add sp, sp, x9
14: call a64_emit_b_ph                      # b .done
    mov rbx, rax
    # Patch b.lo -> .fast
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Fast path (len < cap): x0 = &vec, x1 = &item, x9 = len
    mov edi, 0xAA0003EA; call a64_emit32    # mov x10, x0 (&vec)
    mov edi, 0xF9400142; call a64_emit32    # ldr x2, [x10, #0] (data)
    mov edi, 11; mov esi, r13d; call a64_mov_imm64
    mov edi, 0x9B0B0922; call a64_emit32    # madd x2, x9, x11, x2
    mov edi, r13d; call a64_emit_agg_copy_bytes
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000549; call a64_emit32    # str x9, [x10, #8]
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lam_vec_pop:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var # x1 = &out_opt
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lam_vec_pop_agg
    mov edi, 2; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64 # x2 = elem_ty
    mov edi, HELPER_VEC_POP; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_vec_pop_agg:
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r13d, eax
    mov edi, 0xAA0103EA; call a64_emit32    # mov x10, x1 (&out_opt)
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .none
    mov r14, rax
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0] (data)
    mov edi, 11; mov esi, r13d; call a64_mov_imm64
    mov edi, 0x9B0B0521; call a64_emit32    # madd x1, x9, x11, x1 (src)
    mov edi, 0xD280002B; call a64_emit32    # movz x11, #1
    mov edi, 0xF900014B; call a64_emit32    # str x11, [x10, #0] (tag = 1)
    mov edi, 0x91002142; call a64_emit32    # add x2, x10, #8 (dst = &out_opt.val)
    mov edi, r13d; call a64_emit_agg_copy_bytes
    mov edi, 0xAA0A03E0; call a64_emit32    # mov x0, x10 (&out_opt)
    call a64_emit_b_ph                      # b .done
    mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF900015F; call a64_emit32    # str xzr, [x10, #0] (tag = 0)
    mov edi, 0xAA0A03E0; call a64_emit32    # mov x0, x10 (&out_opt)
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lam_vec_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret

.Lam_vec_cap:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xF9400800; call a64_emit32    # ldr x0, [x0, #16]
    jmp .Lae_ret

.Lam_vec_is_empty:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    jmp .Lae_ret

.Lam_vec_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    jmp .Lae_ret

.Lam_sb_append:
    # Fast path: 1-byte string literal (e.g. sb.append(" "), sb.append("\n"), sb.append(";")) -> HELPER_SB_APPEND_BYTE!
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lam_sb_app_str
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR; jne .Lam_sb_app_str
    cmp qword ptr [rax + NODE_OFF_B], 1; jne .Lam_sb_app_str
    mov rax, qword ptr [rax + NODE_OFF_A]
    movzx r15d, byte ptr [rax]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 1; mov esi, r15d; call a64_mov_imm64
    mov edi, HELPER_SB_APPEND_BYTE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lam_sb_app_str:
    mov r14d, HELPER_SB_APPEND; jmp .Lam_sb_2arg
.Lam_sb_app_byte:
    mov r14d, HELPER_SB_APPEND_BYTE; jmp .Lam_sb_2arg
.Lam_sb_app_int:
    mov r14d, HELPER_SB_APPEND_INT
.Lam_sb_2arg:
    # Zero-push path when receiver is a StringBuilder NODE_IDENT (fixed frame addr or byref reg!)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lam_str_2arg
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lam_str_2arg
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr # x0 = &sb
    mov edi, r14d; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_sb_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_str_split:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (delim)
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var # x2 = &out_vec
    mov edi, HELPER_STR_SPLIT; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_str_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_emit_str_length
    jmp .Lae_ret

.Lam_str_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0                        # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a64_emit_expr
    call a64_push_x0                        # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (end)
    mov edi, 1; call a64_pop                # x1 = start
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, HELPER_STR_SLICE; xor esi, esi; call a64_emit_bl_helper
    mov rdi, r12; call a64_set_loc
    xor edi, edi; call a64_emit_cbz_ph      # cbz x0, trap_index (x1=bad_idx, x2=len)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    jmp .Lae_ret

.Lam_str_starts:
    mov r14d, HELPER_STR_STARTS
    jmp .Lam_str_2arg
.Lam_str_ends:
    mov r14d, HELPER_STR_ENDS
.Lam_str_2arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32
    xor edi, edi; call a64_pop
    mov edi, r14d; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lam_str_contains:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32
    xor edi, edi; call a64_pop
    mov edi, HELPER_STR_INDEX_OF; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FB7E0; call a64_emit32    # cset x0, ge
    jmp .Lae_ret

.Lam_str_indexof:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32
    xor edi, edi; call a64_pop
    mov edi, HELPER_STR_INDEX_OF; xor esi, esi; call a64_emit_bl_helper
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_opt_slot
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FB7E1; call a64_emit32    # cset x1, ge
    mov edi, 0xF9000061; call a64_emit32    # str x1, [x3, #0]
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    jmp .Lae_ret

.Lam_str_ext:
    # (x0=op 0..7, x1=s, x2=arg1, x3=arg2) -> HELPER_STR_EXT (wrapper sets x4=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_STR_TRIM_START        # op = 0..7
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    test r15d, r15d
    jnz .Lam_se_a1
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp .Lam_se_call
.Lam_se_a1:
    call a64_push_x0                        # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a64_emit_expr
    cmp r15d, 1
    jne .Lam_se_a2
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (arg1)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 1; call a64_pop                # x1 = s
    jmp .Lam_se_call
.Lam_se_a2:
    call a64_push_x0                        # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (arg2)
    mov edi, 2; call a64_pop                # x2 = arg1
    mov edi, 1; call a64_pop                # x1 = s
.Lam_se_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_STR_EXT; mov esi, HBIT2_STR_EXT; call a64_emit_bl_helper2
    cmp ebx, BUILTIN_STR_LAST_INDEX_OF
    jne .Lae_ret
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_opt_slot
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FB7E1; call a64_emit32    # cset x1, ge
    mov edi, 0xF9000061; call a64_emit32    # str x1, [x3, #0]
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    jmp .Lae_ret

.Lam_vec_sort:
    # (x0=&vec, x1=kind(0=i64,1=u64,2=f64), x2=0) -> HELPER_VEC_SORT
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    xor esi, esi
    cmp eax, TY_U64; jne 1f; mov esi, 1; jmp 2f
1:  cmp eax, TY_F64; jne 2f; mov esi, 2
2:  mov edi, 1; call a64_mov_imm64          # x1 = kind
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (op=sort)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_vec_reverse:
    # (x0=&vec, x1=elem_sz, x2=1) -> HELPER_VEC_SORT
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov esi, eax; mov edi, 1; call a64_mov_imm64 # x1 = elem_sz
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1 (op=reverse)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_vec_fill:
    # (x0=&vec, x1=val, x2=(elem_sz<<8)|2) -> HELPER_VEC_SORT
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = val
    xor edi, edi; call a64_pop              # x0 = &vec
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    shl eax, 8; or eax, 2
    mov esi, eax; mov edi, 2; call a64_mov_imm64
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_vec_sum:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lam_vec_sum_wrap
    mov rdi, r12; call a64_set_loc
    mov edi, 0xA9400801; call a64_emit32    # ldp x1, x2, [x0] (data, len)
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (sum)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 1f                      # b.vs for signed overflow
    mov edi, 2                              # b.cs for unsigned overflow
1:  call a64_emit_vec_sum64
    jmp .Lae_ret

.Lam_vec_sum_wrap:
    # The NEON reduction can reorder additions when overflow wraps.
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3 (op=sum)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_to_string:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR;  je .Lae_ret
    cmp r13d, TY_BOOL; je .Lam_ts_bool
    cmp r13d, TY_U64;  je .Lam_ts_u64
    cmp r13d, TY_F32;  je .Lam_ts_f32
    cmp r13d, TY_F64;  je .Lam_ts_f64
    mov edi, HELPER_I64_TO_STR; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lam_ts_u64:
    mov edi, HELPER_U64_TO_STR; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lam_ts_f32:
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E22C000; call a64_emit32    # fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
.Lam_ts_f64:
    mov edi, HELPER_F64_TO_STR; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lam_ts_bool:
    lea rdi, [rip + .La64_s_true];  mov esi, 4; call a64_add_rodata; mov r14d, eax
    lea rdi, [rip + .La64_s_false]; mov esi, 5; call a64_add_rodata; mov r15d, eax
    mov edi, 1; mov esi, r14d; call a64_emit_adr_rodata
    mov edi, 2; mov esi, r15d; call a64_emit_adr_rodata
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A821020; call a64_emit32    # csel x0, x1, x2, ne
    jmp .Lae_ret

.Lae_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    xor edi, edi
    call a64_emit_cbz_ph
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 0x9A9F07E0; call a64_emit32    # cset x0, ne
    mov edi, r13d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    jmp .Lae_ret

.Lae_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    xor edi, edi
    call a64_emit_cbnz_ph
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 0x9A9F07E0; call a64_emit32    # cset x0, ne
    call a64_emit_b_ph
    mov r14, rax
    mov edi, r13d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # movz x0, #1
    mov edi, r14d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b26
    jmp .Lae_ret

.Lae_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lae_idx_str
    # Bare-metal --fast direct constant-offset slice load: `slice[K]` -> 1 instruction `ldr(b) x0, [xPtr, #K*sz]`!
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lae_idx_std
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    movzx eax, cl
    cmp eax, TY_SLICE_BASE; jb .Lae_idx_std
    cmp eax, TY_ARRAY_BASE; jae .Lae_idx_std
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lae_idx_fast_reg
    mov r14, qword ptr [rax + NODE_OFF_A]
    cmp r14, 4095; ja .Lae_idx_std
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae .Lae_idx_std
    lea rcx, [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rdi * 4]
    cmp r15d, 0; jl .Lae_idx_std
    cmp r15d, 31; jge .Lae_idx_std
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_U8; jne 11f
    mov edi, r14d; shl edi, 10; shl r15d, 5; or edi, r15d; or edi, 0x39400000 # ldrb w0, [xRn, #K]
    call a64_emit32; jmp .Lae_ret
11: cmp eax, TY_I64; je 12f
    cmp eax, TY_U64; jne .Lae_idx_std
12: mov edi, r14d; shl edi, 10; shl r15d, 5; or edi, r15d; or edi, 0xF9400000 # ldr x0, [xRn, #K*8]
    call a64_emit32; jmp .Lae_ret
.Lae_idx_fast_reg:
    # Direct 1-instruction `slice[reg_idx]` -> `ldrb w0, [xRn, xRm]` / `ldr x0, [xRn, xRm, lsl #3]`!
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae .Lae_idx_std
    lea rcx, [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rdi * 4]
    cmp r15d, 0; jl .Lae_idx_std
    cmp r15d, 31; jge .Lae_idx_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jl .Lae_idx_std
    mov r14d, eax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_U8; jne 13f
    mov edi, r14d; shl edi, 16; shl r15d, 5; or edi, r15d; or edi, 0x38606800 # ldrb w0, [xRn, xRm]
    call a64_emit32; jmp .Lae_ret
13: cmp eax, TY_I64; je 14f
    cmp eax, TY_U64; jne .Lae_idx_std
14: mov edi, r14d; shl edi, 16; shl r15d, 5; or edi, r15d; or edi, 0xF8607800 # ldr x0, [xRn, xRm, lsl #3]
    call a64_emit32; jmp .Lae_ret
.Lae_idx_std:
    call a64_emit_fast_idx_load
    test eax, eax
    jnz .Lae_ret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = index
    mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a64_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 1f
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (agg elem ptr)
    jmp .Lae_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x3
    jmp .Lae_ret
.Lae_idx_str:
    # Safe indexing inside `for (i of 0..s.len())` on an immutable string param:
    # 0 <= i < s.len() is guaranteed, so skip the length lookup and trap branch.
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    inc rax
    cmp rax, qword ptr [rip + a64_safe_str_var]
    jne .Lae_idx_str_std
    mov r14, qword ptr [r12 + NODE_OFF_A]
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IDENT
    jne .Lae_idx_str_std
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    inc rdi
    cmp rdi, qword ptr [rip + a64_safe_idx_var]
    jne .Lae_idx_str_std
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    mov esi, 4
    call a64_load_var                       # x4 = i (x4 is scratch, never a var)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, 3
    call a64_load_var                       # x3 = s (x3 is scratch, never a var)
    mov edi, 0x38646860; call a64_emit32    # ldrb w0, [x3, x4]
    jmp .Lae_ret
.Lae_idx_str_std:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (idx)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, 3; call a64_load_var # x3 = s
    mov edi, 0x38616860; call a64_emit32    # ldrb w0, [x3, x1]
    jmp .Lae_ret
1:  call a64_push_x0                        # push idx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a64_load_var
    call a64_push_x0                        # push s
    call a64_emit_str_length
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (len)
    mov edi, 3; call a64_pop                # x3 = s
    mov edi, 1; call a64_pop                # x1 = idx
    mov edi, 0xEB02003F; call a64_emit32    # cmp x1, x2
    mov rdi, r12; call a64_set_loc
    mov edi, 2; mov esi, TRAP_INDEX; call a64_emit_bcond_trap # b.hs trap_index
    mov edi, 0x38616860; call a64_emit32    # ldrb w0, [x3, x1]
    jmp .Lae_ret

.Lae_arr_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR
    je .Lae_len_str
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lae_len_vec
    cmp ecx, TY_ARRAY_BASE
    jb 1f
    xor edi, edi
    mov esi, eax
    shr esi, 16
    call a64_mov_imm64
    jmp .Lae_ret
.Lae_len_vec:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_emit_vec_ptr
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret
.Lae_len_str:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var
    call a64_emit_str_length
    jmp .Lae_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    xor esi, esi
    call a64_load_var
    jmp .Lae_ret

# --- Calls & Builtins ---
.Lae_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;       je .Lac_print
    cmp ebx, BUILTIN_PRINTLN;     je .Lac_println
    cmp ebx, BUILTIN_PANIC;       je .Lac_panic
    cmp ebx, BUILTIN_ASSERT;      je .Lac_assert
    cmp ebx, BUILTIN_INT_PARSE;   je .Lac_int_parse
    cmp ebx, BUILTIN_MEM_READ;    je .Lac_mread64
    cmp ebx, BUILTIN_MEM_WRITE;   je .Lac_mwrite64
    cmp ebx, BUILTIN_MEM_READ8;   je .Lac_mread8
    cmp ebx, BUILTIN_MEM_READ16;  je .Lac_mread16
    cmp ebx, BUILTIN_MEM_READ32;  je .Lac_mread32
    cmp ebx, BUILTIN_MEM_WRITE8;  je .Lac_mwrite8
    cmp ebx, BUILTIN_MEM_WRITE16; je .Lac_mwrite16
    cmp ebx, BUILTIN_MEM_WRITE32; je .Lac_mwrite32
    cmp ebx, BUILTIN_STR_EQ;      je .Lac_str_eq
    cmp ebx, BUILTIN_NET_TCP_LISTEN;  je .Lac_net_listen
    cmp ebx, BUILTIN_NET_TCP_LISTEN_REUSE; je .Lac_net_listen_reuse
    cmp ebx, BUILTIN_NET_WAIT;       je .Lac_net_wait
    cmp ebx, BUILTIN_NET_TCP_ACCEPT;  je .Lac_net_accept
    cmp ebx, BUILTIN_NET_TCP_CONNECT; je .Lac_net_connect
    cmp ebx, BUILTIN_NET_SEND;        je .Lac_net_send
    cmp ebx, BUILTIN_NET_RECV;        je .Lac_net_recv
    cmp ebx, BUILTIN_NET_CLOSE;       je .Lac_net_close
    cmp ebx, BUILTIN_NET_UDP_BIND;    je .Lac_net_udp_bind
    cmp ebx, BUILTIN_NET_UDP_SENDTO;  je .Lac_net_udp_sendto
    cmp ebx, BUILTIN_NET_UDP_RECV;    je .Lac_net_recv
    cmp ebx, BUILTIN_FS_READ_FILE;    je .Lac_fs_read_file
    cmp ebx, BUILTIN_FS_WRITE_FILE;   je .Lac_fs_write_file
    cmp ebx, BUILTIN_FS_EXISTS;       je .Lac_fs_exists
    cmp ebx, BUILTIN_FS_REMOVE;       je .Lac_fs_remove
    cmp ebx, BUILTIN_FS_READ_LINE;    je .Lac_fs_read_line
    cmp ebx, BUILTIN_NET_RECV_BYTES; je .Lac_fs_read_bytes
    cmp ebx, BUILTIN_NET_SEND_BYTES; je .Lac_fs_write_bytes
    cmp ebx, BUILTIN_NET_COPY_BYTES; je .Lac_net_copy_bytes
    cmp ebx, BUILTIN_NET_FIND_HDR;   je .Lac_net_find_hdr
    cmp ebx, BUILTIN_NET_UDP_RECV_FROM; je .Lac_net_udp_recv_from
    cmp ebx, BUILTIN_NET_UDP_SEND_BYTES; je .Lac_net_udp_send_bytes
    cmp ebx, BUILTIN_NET_UDP_RECV_BATCH; je .Lac_net_udp_recv_batch
    cmp ebx, BUILTIN_NET_UDP_SEND_BATCH; je .Lac_net_udp_send_batch
    cmp ebx, BUILTIN_NET_READ_U32BE;  je .Lac_net_read_u32be
    cmp ebx, BUILTIN_NET_WRITE_U32BE; je .Lac_net_write_u32be
    cmp ebx, BUILTIN_NET_READ_U64BE;  je .Lac_net_read_u64be
    cmp ebx, BUILTIN_NET_WRITE_U64BE; je .Lac_net_write_u64be
    cmp ebx, BUILTIN_NET_EQ_BYTES;    je .Lac_net_eq_bytes
    cmp ebx, BUILTIN_FS_READ_BYTES;   je .Lac_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES;  je .Lac_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;   je .Lac_fs_write_exec
    cmp ebx, BUILTIN_VEC_NEW;         je .Lac_vec_new
    cmp ebx, BUILTIN_SB_NEW;          je .Lac_vec_new
    cmp ebx, BUILTIN_OS_ARGC;         je .Lac_os_argc
    cmp ebx, BUILTIN_OS_ARG;          je .Lac_os_arg
    cmp ebx, BUILTIN_OS_ARG_STR;      je .Lac_os_arg_str
    cmp ebx, BUILTIN_OS_ENV;          je .Lac_os_env
    cmp ebx, BUILTIN_OS_NOW_MS;       je .Lac_os_now_ms
    cmp ebx, BUILTIN_OS_EXIT;         je .Lac_os_exit
    cmp ebx, BUILTIN_UEFI_ARCH;       je .Lac_uefi_arch
    cmp ebx, BUILTIN_UEFI_VENDOR;     je .Lac_uefi_vendor
    cmp ebx, BUILTIN_UEFI_SPEC_MAJ;   je .Lac_uefi_spec_maj
    cmp ebx, BUILTIN_UEFI_SPEC_MIN;   je .Lac_uefi_spec_min
    cmp ebx, BUILTIN_UEFI_FW_REV;     je .Lac_uefi_fw_rev
    cmp ebx, BUILTIN_UEFI_MEM_BYTES;  je .Lac_uefi_mem_bytes
    cmp ebx, BUILTIN_UEFI_SYSTAB;     je .Lac_uefi_systab
    cmp ebx, BUILTIN_UEFI_IMGH;       je .Lac_uefi_imgh
    cmp ebx, BUILTIN_UEFI_CLEAR;      je .Lac_uefi_clear
    cmp ebx, BUILTIN_UEFI_SETCOLOR;   je .Lac_uefi_setcolor
    cmp ebx, BUILTIN_UEFI_SETCURSOR;  je .Lac_uefi_setcursor
    cmp ebx, BUILTIN_UEFI_EN_CURSOR;  je .Lac_uefi_en_cursor
    cmp ebx, BUILTIN_UEFI_READ_KEY;   je .Lac_uefi_read_key
    cmp ebx, BUILTIN_UEFI_WAIT_KEY;   je .Lac_uefi_wait_key
    cmp ebx, BUILTIN_UEFI_SLEEP_MS;   je .Lac_uefi_sleep_ms
    cmp ebx, BUILTIN_UEFI_REBOOT;     je .Lac_uefi_reboot
    cmp ebx, BUILTIN_UEFI_SHUTDOWN;   je .Lac_uefi_shutdown
    cmp ebx, BUILTIN_UEFI_FEXISTS;    je .Lac_uefi_fexists
    cmp ebx, BUILTIN_UEFI_FSIZE;      je .Lac_uefi_fsize
    cmp ebx, BUILTIN_UEFI_READFILE;   je .Lac_uefi_readfile
    cmp ebx, BUILTIN_UEFI_CMDLINE;    je .Lac_uefi_cmdline
    cmp ebx, BUILTIN_UEFI_BOOTIMG;    je .Lac_uefi_bootimg
    cmp ebx, BUILTIN_UEFI_GOP_W;      je .Lac_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_H;      je .Lac_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_STRIDE; je .Lac_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_FMT;    je .Lac_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_FB;     je .Lac_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_SIZE;   je .Lac_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_RECT;   je .Lac_uefi_gop_rect
    cmp ebx, BUILTIN_UEFI_ALLOC_PG;   je .Lac_uefi_alloc_pg
    cmp ebx, BUILTIN_UEFI_FREE_PG;    je .Lac_uefi_free_pg
    cmp ebx, BUILTIN_UEFI_EXIT_BS;    je .Lac_uefi_exit_bs
    cmp ebx, BUILTIN_UEFI_LOC_PROTO;  je .Lac_uefi_loc_proto
    cmp ebx, BUILTIN_UEFI_TIME_Y;     je .Lac_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_MO;    je .Lac_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_D;     je .Lac_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_H;     je .Lac_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_MI;    je .Lac_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_S;     je .Lac_uefi_time_q
    cmp ebx, BUILTIN_FS_MKDIR;        je .Lac_fs_mkdir
    cmp ebx, BUILTIN_FS_RMDIR;        je .Lac_fs_rmdir
    cmp ebx, BUILTIN_FS_IS_DIR;       je .Lac_fs_is_dir
    cmp ebx, BUILTIN_FS_IS_FILE;      je .Lac_fs_is_file
    cmp ebx, BUILTIN_FS_FILE_SIZE;    je .Lac_fs_file_size
    cmp ebx, BUILTIN_FS_RENAME;       je .Lac_fs_rename
    cmp ebx, BUILTIN_FS_LIST_DIR;     je .Lac_fs_list_dir
    cmp ebx, BUILTIN_MATH_SQRT;       je .Lac_math
    cmp ebx, BUILTIN_MATH_ABS;        je .Lac_math
    cmp ebx, BUILTIN_MATH_FLOOR;      je .Lac_math_rnd
    cmp ebx, BUILTIN_MATH_CEIL;       je .Lac_math_rnd
    cmp ebx, BUILTIN_MATH_ROUND;      je .Lac_math_rnd
    cmp ebx, BUILTIN_MATH_TRUNC;      je .Lac_math_rnd
    cmp ebx, BUILTIN_MATH_MIN;        je .Lac_math_minmax
    cmp ebx, BUILTIN_MATH_MAX;        je .Lac_math_minmax
    cmp ebx, BUILTIN_MATH_PI;         je .Lac_math_pi
    cmp ebx, BUILTIN_MATH_E;          je .Lac_math_e
    cmp ebx, BUILTIN_MATH_IS_NAN;     je .Lac_math_isnan
    cmp ebx, BUILTIN_MATH_IS_INF;     je .Lac_math_isinf
    cmp ebx, BUILTIN_MATH_SIN;        je .Lac_math_u
    cmp ebx, BUILTIN_MATH_COS;        je .Lac_math_u
    cmp ebx, BUILTIN_MATH_TAN;        je .Lac_math_u
    cmp ebx, BUILTIN_MATH_EXP;        je .Lac_math_u
    cmp ebx, BUILTIN_MATH_LN;         je .Lac_math_u
    cmp ebx, BUILTIN_MATH_LOG2;       je .Lac_math_u
    cmp ebx, BUILTIN_MATH_LOG10;      je .Lac_math_u
    cmp ebx, BUILTIN_MATH_ATAN;       je .Lac_math_u
    cmp ebx, BUILTIN_MATH_ASIN;       je .Lac_math_u
    cmp ebx, BUILTIN_MATH_ACOS;       je .Lac_math_u
    cmp ebx, BUILTIN_MATH_FMOD;       je .Lac_math_b
    cmp ebx, BUILTIN_MATH_POW;        je .Lac_math_b
    cmp ebx, BUILTIN_MATH_ATAN2;      je .Lac_math_b
    cmp ebx, BUILTIN_OS_PID;          je .Lac_os_pid
    cmp ebx, BUILTIN_OS_FORK;         je .Lac_os_fork
    cmp ebx, BUILTIN_OS_SLEEP_MS;     je .Lac_os_sleep_ms
    cmp ebx, BUILTIN_OS_CWD;          je .Lac_os_cwd
    cmp ebx, BUILTIN_OS_CHDIR;        je .Lac_os_chdir
    cmp ebx, BUILTIN_OS_EXEC;         je .Lac_os_exec
    cmp ebx, BUILTIN_OS_EXEC_OUT;     je .Lac_os_exec_out
    cmp ebx, BUILTIN_OS_STR_MARK;     je .Lac_os_str_mark
    cmp ebx, BUILTIN_OS_STR_REWIND;   je .Lac_os_str_rewind
    cmp ebx, BUILTIN_ADDR_OF;         je .Lac_addr_of
    cmp ebx, BUILTIN_FN_PTR;          je .Lac_fn_ptr
    cmp ebx, BUILTIN_ASM;             je .Lac_asm
    cmp ebx, BUILTIN_NET_SET_NONBLOCK; je .Lac_net_set_nb
    cmp ebx, BUILTIN_NET_PEER_IPV4;    je .Lac_net_peer_ipv4
    cmp ebx, BUILTIN_NET_EPOLL_CREATE; je .Lac_net_ep_create
    cmp ebx, BUILTIN_NET_EPOLL_ADD;    je .Lac_net_ep_add
    cmp ebx, BUILTIN_NET_EPOLL_MOD;    je .Lac_net_ep_mod
    cmp ebx, BUILTIN_NET_EPOLL_DEL;    je .Lac_net_ep_del
    cmp ebx, BUILTIN_NET_EPOLL_WAIT;   je .Lac_net_ep_wait
    cmp ebx, BUILTIN_SYNC_SPAWN;       je .Lac_sync_spawn
    cmp ebx, BUILTIN_SYNC_JOIN;        je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_NEW;  je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_LOAD; je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_STORE; je .Lac_sync_2
    cmp ebx, BUILTIN_SYNC_ATOMIC_ADD;  je .Lac_sync_2
    cmp ebx, BUILTIN_SYNC_ATOMIC_CAS;  je .Lac_sync_3
    cmp ebx, BUILTIN_SYNC_ATOMIC_FREE; je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_MUTEX_NEW;   je .Lac_sync_0
    cmp ebx, BUILTIN_SYNC_MUTEX_LOCK;  je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_MUTEX_UNLOCK; je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_MUTEX_FREE;  je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_CHAN_NEW;    je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_CHAN_SEND;   je .Lac_sync_2
    cmp ebx, BUILTIN_SYNC_CHAN_RECV;   je .Lac_sync_chan_recv
    cmp ebx, BUILTIN_SYNC_CHAN_CLOSE;  je .Lac_sync_1
    cmp ebx, BUILTIN_SYNC_CHAN_FREE;   je .Lac_sync_1
    cmp ebx, BUILTIN_JSON_VALIDATE
    jb .Lac_not_jr
    cmp ebx, BUILTIN_JSON_COUNT_MATCHES
    jbe .Lac_json_op
    cmp ebx, BUILTIN_REGEX_TEST
    jb .Lac_not_jr
    cmp ebx, BUILTIN_REGEX_SPLIT
    jbe .Lac_regex_op
.Lac_not_jr:

    # User function call (native AAPCS64 d0..d6 for f64, zero-push direct args)
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lac_extern_err
    push rax
    mov rdi, r12
    mov esi, -1
    xor edx, edx
    call a64_emit_user_call
    pop rax
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_F64
    jne .Lae_ret
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0 (expr expects int reg x0)
    jmp .Lae_ret

.Lac_extern_err:
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    mov edi, r8d
    mov esi, PATCH_EXTERN
    mov edx, ebx
    xor ecx, ecx
    call patch_add
    jmp .Lae_ret

.Lac_print:
    xor r14d, r14d
    jmp .Lac_do_print
.Lac_println:
    mov r14d, 1
.Lac_do_print:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1
    je .Lac_pr_nl
    mov rdi, r13
    call a64_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je .Lac_pr_str
    cmp eax, TY_BOOL; je .Lac_pr_bool
    cmp eax, TY_U64;  je .Lac_pr_u64
    cmp eax, TY_F64;  je .Lac_pr_f64
    cmp eax, TY_F32;  je .Lac_pr_f32
    mov edi, HELPER_PRINT_I64;  mov esi, HBIT_PRINT_I64;  call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_f32:
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E22C000; call a64_emit32    # fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
.Lac_pr_f64:
    mov edi, HELPER_PRINT_F64;  mov esi, HBIT_PRINT_F64;  call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_str:
    mov edi, HELPER_PRINT_STR;  mov esi, HBIT_PRINT_STR;  call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_bool:
    mov edi, HELPER_PRINT_BOOL; mov esi, HBIT_PRINT_BOOL; call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_u64:
    mov edi, HELPER_PRINT_U64;  mov esi, HBIT_PRINT_U64;  call a64_emit_bl_helper
.Lac_pr_nl:
    test r14d, r14d
    jz .Lae_ret
    mov edi, HELPER_PRINT_NL;   mov esi, HBIT_PRINT_NL;   call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, HELPER_PANIC
    mov esi, HBIT_PANIC
    call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    xor edi, edi
    call a64_emit_cbnz_ph
    mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    jmp 2f
1:  lea rdi, [rip + .La64_s_assert]; mov esi, 16; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
2:  mov edi, HELPER_PANIC; mov esi, HBIT_PANIC; call a64_emit_bl_helper
    mov edi, r13d
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    jmp .Lae_ret

.Lac_int_parse:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0                        # push s
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, 1; lea rax, [rip + g_ty_min]; mov rsi, qword ptr [rax + r13 * 8]; call a64_mov_imm64
    mov edi, 2; lea rax, [rip + g_ty_max]; mov rsi, qword ptr [rax + r13 * 8]; call a64_mov_imm64
    mov edi, 3; lea rax, [rip + g_ty_unsigned]; movzx esi, byte ptr [rax + r13]; call a64_mov_imm64
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 4; call a64_lea_var
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, HELPER_STR_PARSE_INT; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

# a64_unwrap_ptr64(rdi=node_idx) -> rax=unwrapped node_idx across no-op 64-bit casts (ptr/i64/u64)
a64_unwrap_ptr64:
    mov rax, rdi
1:  cmp rax, -1; je 9f
    mov rcx, rax; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CAST; jne 9f
    mov edx, dword ptr [rcx + NODE_OFF_TYPE]
    cmp edx, TY_PTR; je 2f
    cmp edx, TY_I64; je 2f
    cmp edx, TY_U64; jne 9f
2:  mov r10, qword ptr [rcx + NODE_OFF_A]
    cmp r10, -1; je 9f
    mov r11, r10; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r11 + NODE_OFF_TYPE]
    cmp edx, TY_PTR; je 3f
    cmp edx, TY_I64; je 3f
    cmp edx, TY_U64; jne 9f
3:  mov rax, r10
    jmp 1b
9:  ret

# a64_parse_mem_addr(rdi=addr_node_idx, esi=width_shift_0..3) ->
#   eax = mode (0=fallback, 1=[xBase, #pimm_scaled], 2=[xBase, xIdx]), r8d=base_reg, r9d=imm12_or_idx_reg
a64_parse_mem_addr:
    push rbx
    push r12
    mov ebx, esi                            # shift (0..3)
    call a64_unwrap_ptr64
    mov r12, rax
    cmp r12, -1; je .Lapma_no
    mov rdi, r12; call a64_try_ireg
    cmp eax, 0; jl .Lapma_chk_add
    mov r8d, eax; xor r9d, r9d; mov eax, 1  # [xBase, #0]
    pop r12; pop rbx; ret
.Lapma_chk_add:
    mov rcx, r12; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lapma_no
    mov edx, dword ptr [rcx + NODE_OFF_EXTRA]
    cmp edx, TOK_PLUS_WRAP; je 1f
    cmp edx, TOK_PLUS; jne .Lapma_no
    cmp dword ptr [rcx + NODE_OFF_AUX], TY_PTR; je 1f
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Lapma_no
1:  mov rdi, qword ptr [rcx + NODE_OFF_A]; push rcx; call a64_unwrap_ptr64; pop rcx; mov r10, rax
    mov rdi, qword ptr [rcx + NODE_OFF_B]; push r10; call a64_unwrap_ptr64; pop r10; mov r11, rax
    # Try LHS as xBase
    mov rdi, r10; push r10; push r11; call a64_try_ireg; pop r11; pop r10
    cmp eax, 0; jl .Lapma_try_swap
    mov r8d, eax
    mov rcx, r11; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lapma_try_idx
    mov rax, qword ptr [rcx + NODE_OFF_A]
    test rax, rax; js .Lapma_no
    mov ecx, ebx
    mov edx, 1; shl edx, cl; dec edx        # align mask = (1<<shift)-1
    test rax, rdx; jnz .Lapma_no
    shr rax, cl
    cmp rax, 4095; ja .Lapma_no
    mov r9d, eax; mov eax, 1                # [xBase, #imm]
    pop r12; pop rbx; ret
.Lapma_try_idx:
    mov rdi, r11; push r8; call a64_try_ireg; pop r8
    cmp eax, 0; jl .Lapma_no
    mov r9d, eax; mov eax, 2                # [xBase, xIdx]
    pop r12; pop rbx; ret
.Lapma_try_swap:
    # Commutative: imm + xBase
    mov rcx, r10; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lapma_no
    mov rdi, r11; push rcx; call a64_try_ireg; pop rcx
    cmp eax, 0; jl .Lapma_no
    mov r8d, eax
    mov rax, qword ptr [rcx + NODE_OFF_A]
    test rax, rax; js .Lapma_no
    mov ecx, ebx
    mov edx, 1; shl edx, cl; dec edx
    test rax, rdx; jnz .Lapma_no
    shr rax, cl
    cmp rax, 4095; ja .Lapma_no
    mov r9d, eax; mov eax, 1
    pop r12; pop rbx; ret
.Lapma_no:
    xor eax, eax
    pop r12; pop rbx; ret

.Lac_mread64:
    mov r14d, 3; jmp .Lac_mread_do
.Lac_mread8:
    xor r14d, r14d; jmp .Lac_mread_do
.Lac_mread16:
    mov r14d, 1; jmp .Lac_mread_do
.Lac_mread32:
    mov r14d, 2
.Lac_mread_do:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    call a64_parse_mem_addr
    mov edi, r14d; shl edi, 30
    cmp eax, 1; je .Lac_mr_uimm
    cmp eax, 2; je .Lac_mr_reg
    push rdi
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    pop rdi
    or edi, 0x39400000                      # ldr{b,h,w,x} x0, [x0]
    call a64_emit32
    jmp .Lae_ret
.Lac_mr_uimm:
    shl r9d, 10; shl r8d, 5
    or edi, 0x39400000; or edi, r9d; or edi, r8d
    call a64_emit32
    jmp .Lae_ret
.Lac_mr_reg:
    shl r9d, 16; shl r8d, 5
    or edi, 0x38606800; or edi, r9d; or edi, r8d
    call a64_emit32
    jmp .Lae_ret

.Lac_mwrite64:
    mov r14d, 3; jmp .Lac_mwrite_do
.Lac_mwrite8:
    xor r14d, r14d; jmp .Lac_mwrite_do
.Lac_mwrite16:
    mov r14d, 1; jmp .Lac_mwrite_do
.Lac_mwrite32:
    mov r14d, 2
.Lac_mwrite_do:
    mov r13, qword ptr [r12 + NODE_OFF_A]   # addr arg
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT] # val arg
    mov rdi, r13; mov esi, r14d
    call a64_parse_mem_addr
    test eax, eax
    jz .Lac_mw_complex_addr
    # Address lives purely in (eax=mode, r8d=base, r9d=imm12/idx): zero stack push/pop!
    push rax; push r8; push r9
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 1f
    cmp qword ptr [rcx + NODE_OFF_A], 0; jne 1f
    mov ebx, 31                             # xzr/wzr!
    jmp 2f
1:  mov rdi, r15; call a64_try_ireg
    cmp eax, 0; jl 11f
    mov ebx, eax
    jmp 2f
11: mov rdi, r15; call a64_emit_expr
    xor ebx, ebx                            # x0
2:  pop r9; pop r8; pop rax
    mov edi, r14d; shl edi, 30
    or edi, ebx
    shl r8d, 5; or edi, r8d
    cmp eax, 2; je 3f
    shl r9d, 10; or edi, r9d; or edi, 0x39000000 # str{b,h,w,x} Rt, [xBase, #imm]
    call a64_emit32
    jmp .Lae_ret
3:  shl r9d, 16; or edi, r9d; or edi, 0x38206800 # str{b,h,w,x} Rt, [xBase, xIdx]
    call a64_emit32
    jmp .Lae_ret

.Lac_mw_complex_addr:
    # Complex addr: still avoid push/pop if val is 0, xReg, or NODE_INT!
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 4f
    mov r8, qword ptr [rcx + NODE_OFF_A]
    push r8
    mov rdi, r13; call a64_emit_expr        # x0 = addr
    pop rsi
    test rsi, rsi; jnz 41f
    mov edi, r14d; shl edi, 30; or edi, 0x3900001F # str{b,h,w,x} xzr, [x0]
    call a64_emit32; jmp .Lae_ret
41: mov edi, 1; call a64_mov_imm64          # x1 = imm
    mov edi, r14d; shl edi, 30; or edi, 0x39000001 # str{b,h,w,x} x1, [x0]
    call a64_emit32; jmp .Lae_ret
4:  mov rdi, r15; call a64_try_ireg
    cmp eax, 0; jl 5f
    push rax
    mov rdi, r13; call a64_emit_expr        # x0 = addr
    pop rbx
    mov edi, r14d; shl edi, 30; or edi, 0x39000000; or edi, ebx # str{b,h,w,x} xVal, [x0]
    call a64_emit32; jmp .Lae_ret
5:  mov rdi, r13; call a64_emit_expr
    call a64_push_x0
    mov rdi, r15; call a64_emit_expr
    mov edi, 1; call a64_pop                # x1 = addr
    mov edi, r14d; shl edi, 30; or edi, 0x39000020 # str{b,h,w,x} x0, [x1]
    call a64_emit32
    jmp .Lae_ret

.Lac_str_eq:
    mov r14d, HELPER_STR_EQ; mov r15d, HBIT_STR_EQ
.Lac_net_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr
    call a64_push_x0                        # push arg0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; call a64_pop              # pop x0 (arg0)
    mov edi, r14d; mov esi, r15d
    cmp edi, HELPER_NET_WAIT; je 1f
    call a64_emit_bl_helper
    jmp .Lae_ret
1:  call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_wait:
    mov r14d, HELPER_NET_WAIT; mov r15d, HBIT2_NET_WAIT
    jmp .Lac_net_2arg
.Lac_net_listen:
    mov r14d, HELPER_NET_TCP_LISTEN; mov r15d, HBIT_NET_TCP_LISTEN
    jmp .Lac_net_lb
.Lac_net_listen_reuse:
    mov r14d, HELPER_NET_TCP_LISTEN; mov r15d, HBIT_NET_TCP_LISTEN
    jmp .Lac_net_lb
.Lac_net_udp_bind:
    mov r14d, HELPER_NET_UDP_BIND; mov r15d, HBIT_NET_UDP_BIND
.Lac_net_lb:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    je .Lac_net_lb_2arg
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_TCP_LISTEN_REUSE
    jne 1f
    mov edi, 0xB2700000; call a64_emit32    # orr x0, x0, #0x10000 (SO_REUSEPORT flag)
1:  mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (0.0.0.0)
    mov edi, r14d; mov esi, r15d; call a64_emit_bl_helper
    jmp .Lae_ret
.Lac_net_lb_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call a64_emit_bl_helper
    call a64_push_x0                        # push ip_net
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = port
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_TCP_LISTEN_REUSE
    jne 1f
    mov edi, 0xB2700000; call a64_emit32    # orr x0, x0, #0x10000 (SO_REUSEPORT flag)
1:  mov edi, 1; call a64_pop                # x1 = ip_net
    mov edi, r14d; mov esi, r15d; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_net_accept:
    mov r14d, HELPER_NET_TCP_ACCEPT; mov r15d, HBIT_NET_TCP_ACCEPT
    jmp .Lac_net_1arg
.Lac_net_close:
    mov r14d, HELPER_NET_CLOSE; mov r15d, HBIT_NET_CLOSE
.Lac_net_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, r14d; mov esi, r15d; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_net_connect:
    mov r14d, HELPER_NET_TCP_CONNECT; mov r15d, HBIT_NET_TCP_CONNECT
    jmp .Lac_net_2arg
.Lac_net_send:
    mov r14d, HELPER_NET_SEND; mov r15d, HBIT_NET_SEND
    jmp .Lac_net_2arg
.Lac_net_recv:
    mov r14d, HELPER_NET_RECV; mov r15d, HBIT_NET_RECV
    jmp .Lac_net_2arg

.Lac_net_udp_sendto:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0          # fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0          # ip
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0          # port
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32                        # mov x3, x0 (msg)
    mov edi, 2; call a64_pop                                    # x2 = port
    mov edi, 1; call a64_pop                                    # x1 = ip
    xor edi, edi; call a64_pop                                  # x0 = fd
    mov edi, HELPER_NET_UDP_SENDTO; mov esi, HBIT_NET_UDP_SENDTO; call a64_emit_bl_helper
    jmp .Lae_ret

# --- Built-in "fs" and "os" call emitters (ARM64) ---
.Lac_fs_read_file:
    mov r14d, HELPER_FS_READ_FILE; jmp .Lac_fo_1arg_sret
.Lac_fs_remove:
    mov r14d, HELPER_FS_REMOVE;    jmp .Lac_fo_1arg_sret
.Lac_fs_read_line:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &out_opt
    mov edi, HELPER_FS_READ_LINE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lac_vec_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    jmp .Lae_ret
.Lac_os_arg:
    mov r14d, HELPER_OS_ARG;       jmp .Lac_fo_1arg_sret
.Lac_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, HELPER_OS_ARG; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp, #0]
    mov edi, 0xF94007E0; call a64_emit32    # ldr x0, [sp, #8]
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    lea rdi, [rip + .La64_empty_s]; xor esi, esi; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    jmp .Lae_ret

.Lac_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # x0 = path / fd
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (preserved by .Lac_load_u8buf_x0_x1!)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_load_u8buf_x0_x1              # x0 = ptr, x1 = cap (zero stack pushes/pops!)
    mov edi, 0xAA0103E2; call a64_emit32    # mov x2, x1 (cap)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (path / fd)
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    je .Lac_net_recv_bytes
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_fs_read_win
    # Direct inline open+read+close fast path on macOS/Linux ARM64 (0 bl, 0 stp/ldp, 0 mode branch!)
    mov edi, 0xAA0103EB; call a64_emit32    # mov x11, x1 (buf)
    mov edi, 0xAA0203EC; call a64_emit32    # mov x12, x2 (cap)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 10f
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (O_RDONLY)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD28031D0; call a64_emit32    # movz x16, #398 (open_nocancel)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.cs err
    jmp 11f
10: mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (path)
    mov edi, 0x92800C60; call a64_emit32    # mov x0, #-100 (AT_FDCWD)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0 (O_RDONLY)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800708; call a64_emit32    # mov x8, #56 (openat)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err
11: mov edi, 0xAA0003ED; call a64_emit32    # mov x13, x0 (fd)
    mov edi, 0xD280000E; call a64_emit32    # mov x14, #0 (total)
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax # cbz x12, close
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    mov edi, 0x8B0E0161; call a64_emit32    # add x1, x11, x14
    mov edi, 0xCB0E0182; call a64_emit32    # sub x2, x12, x14
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 12f
    mov edi, 0xD2803190; call a64_emit32    # movz x16, #396 (read_nocancel)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 2; call a64_emit_bcond_ph; push rax # [2] b.cs close
    jmp 13f
12: mov edi, 0xD28007E8; call a64_emit32    # mov x8, #63 (read)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    xor eax, eax; push rax                  # [2] unused
13: mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r15, rax # b.le close
    mov edi, 0x8B0001CE; call a64_emit32    # add x14, x14, x0
    mov edi, 0xEB0C01DF; call a64_emit32    # cmp x14, x12
    mov edi, 3; call a64_emit_bcond_ph      # b.lo rd_loop (not taken on single-shot read!)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    pop rax
    test rax, rax; jz 14f
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
14: mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 15f
    mov edi, 0xD28031F0; call a64_emit32    # movz x16, #399 (close_nocancel)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    jmp 16f
15: mov edi, 0xD2800728; call a64_emit32    # mov x8, #57 (close)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
16: mov edi, 0xAA0E03E0; call a64_emit32    # mov x0, x14 (return total)
    mov edi, 0x14000002; call a64_emit32    # b +8 (skip mov x0, #-1)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    jmp .Lae_ret
.Lac_fs_read_win:
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (read)
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_net_recv_bytes:
    mov edi, 0xB5000062; call a64_emit32    # cbnz x2, check_fd
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 for empty buffers
    call a64_emit_b_ph; mov r13, rax
    mov edi, 0xD35FFC09; call a64_emit32    # lsr x9, x0, #31
    mov edi, 0xB4000069; call a64_emit32    # cbz x9, receive
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1 for invalid descriptors
    call a64_emit_b_ph; mov r14, rax
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked    # Linux/macOS read_nocancel(fd, buf, cap)
    mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lac_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    # Fast zero-stack path when req_len is a compile-time integer literal!
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne 2f
    push qword ptr [rax + NODE_OFF_A]       # save const req_len
    mov rdi, r13; call a64_emit_expr        # x0 = path / fd
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    pop rsi
    test rsi, rsi
    jns 3f
    xor esi, esi
3:  mov edi, 2; call a64_mov_imm64          # x2 = max(0, req_len)
    mov edi, 0xEB01005F; call a64_emit32    # cmp x2, x1
    mov edi, 0x9A813042; call a64_emit32    # csel x2, x2, x1, lo
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (path / fd)
    jmp 4f
2:  mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rdi, rbx; call a64_emit_expr        # x0 = req_len
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FA000; call a64_emit32    # csel x0, x0, xzr, ge
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (preserved by .Lac_load_u8buf_x0_x1!)
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    mov edi, 0xEB01005F; call a64_emit32    # cmp x2, x1
    mov edi, 0x9A813042; call a64_emit32    # csel x2, x2, x1, lo
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    xor edi, edi; call a64_pop              # x0 = path / fd
4:  cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_SEND_BYTES
    je .Lac_net_send_bytes
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_fs_write_win
    # Direct inline open+write+close fast path on macOS/Linux ARM64 (0 bl, 0 stp/ldp, 0 mode branch!)
    mov edi, 0xAA0103EB; call a64_emit32    # mov x11, x1 (buf)
    mov edi, 0xAA0203EC; call a64_emit32    # mov x12, x2 (len)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 20f
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64 # O_WRONLY|O_CREAT|O_TRUNC
    mov edi, 2; mov esi, r15d; call a64_mov_imm64  # mode (0644 or 0755)
    mov edi, 0xD28031D0; call a64_emit32    # movz x16, #398 (open_nocancel)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.cs err
    jmp 21f
20: mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (path)
    mov edi, 0x92800C60; call a64_emit32    # mov x0, #-100 (AT_FDCWD)
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 3; mov esi, r15d; call a64_mov_imm64
    mov edi, 0xD2800708; call a64_emit32    # mov x8, #56 (openat)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err
21: mov edi, 0xAA0003ED; call a64_emit32    # mov x13, x0 (fd)
    mov edi, 0xD280000E; call a64_emit32    # mov x14, #0 (total)
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax # cbz x12, wr_close
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    mov edi, 0x8B0E0161; call a64_emit32    # add x1, x11, x14
    mov edi, 0xCB0E0182; call a64_emit32    # sub x2, x12, x14
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 22f
    mov edi, 0xD28031B0; call a64_emit32    # movz x16, #397 (write_nocancel)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.cs wr_err
    jmp 23f
22: mov edi, 0xD2800808; call a64_emit32    # mov x8, #64 (write)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt wr_err
23: mov edi, 0x8B0001CE; call a64_emit32    # add x14, x14, x0
    mov edi, 0xEB0C01DF; call a64_emit32    # cmp x14, x12
    mov edi, 3; call a64_emit_bcond_ph      # b.lo wr_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 24f
    mov edi, 0xD28031F0; call a64_emit32    # movz x16, #399 (close_nocancel)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    jmp 25f
24: mov edi, 0xD2800728; call a64_emit32    # mov x8, #57 (close)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
25: mov edi, 0xAA0E03E0; call a64_emit32    # mov x0, x14
    call a64_emit_b_ph; push rax            # [2] b done
    # wr_err: close fd then return -1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0D03E0; call a64_emit32
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 26f
    mov edi, 0xD28031F0; call a64_emit32
    mov edi, 0xD4001001; call a64_emit32
    jmp 27f
26: mov edi, 0xD2800728; call a64_emit32
    mov edi, 0xD4000001; call a64_emit32
27: pop r14                                 # [2] done b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1] open err
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret
.Lac_fs_write_win:
    mov edi, 3; mov esi, r15d; call a64_mov_imm64
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_net_send_bytes:
    mov edi, 0xB5000062; call a64_emit32    # cbnz x2, check_fd
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 for empty write
    call a64_emit_b_ph; mov r13, rax
    mov edi, 0xD35FFC09; call a64_emit32    # lsr x9, x0, #31
    mov edi, 0xB4000069; call a64_emit32    # cbz x9, send
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1 for invalid fd
    call a64_emit_b_ph; mov r14, rax
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # MSG_NOSIGNAL
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
1:  mov edi, 206; mov esi, 4; call a64_emit_syscall_checked  # Linux sendto / macOS write
    mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_copy_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push dst_ptr, dst_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push dstOff
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push src_ptr, src_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0
    mov edi, 4; call a64_pop                # x4 = src_cap
    mov edi, 3; call a64_pop                # x3 = src_ptr
    mov edi, 2; call a64_pop                # x2 = dstOff
    mov edi, 1; call a64_pop                # x1 = dst_cap
    xor edi, edi; call a64_pop              # x0 = dst_ptr
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_find_hdr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = limit
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = start
    mov edi, 1; call a64_pop                # x1 = buf_cap
    xor edi, edi; call a64_pop              # x0 = buf_ptr
    mov edi, HELPER_NET_FIND_HDR; mov esi, HBIT2_NET_FIND_HDR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_udp_recv_from:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 5; call a64_pop                # x5 = peer_cap
    mov edi, 4; call a64_pop                # x4 = peer_ptr
    mov edi, 2; call a64_pop                # x2 = buf_cap
    mov edi, 1; call a64_pop                # x1 = buf_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xF10040BF; call a64_emit32    # cmp x5, #16
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ok
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0xD2800209; call a64_emit32    # mov x9, #16
    mov edi, 0xB90003E9; call a64_emit32    # str w9, [sp]
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (flags)
    mov edi, 0x910003E5; call a64_emit32    # mov x5, sp (&addrlen)
    mov edi, 207; mov esi, 29; call a64_emit_syscall_checked # recvfrom
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_udp_send_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push req_len
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 5; call a64_pop                # x5 = peer_cap
    mov edi, 4; call a64_pop                # x4 = peer_ptr
    mov edi, 3; call a64_pop                # x3 = req_len
    mov edi, 2; call a64_pop                # x2 = buf_cap
    mov edi, 1; call a64_pop                # x1 = buf_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xF10040BF; call a64_emit32    # cmp x5, #16
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ok
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100007F; call a64_emit32    # cmp x3, #0
    mov edi, 0x9A9FA063; call a64_emit32    # csel x3, x3, xzr, ge
    mov edi, 0xEB02007F; call a64_emit32    # cmp x3, x2
    mov edi, 0x9A823062; call a64_emit32    # csel x2, x3, x2, lo (clamped len)
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # MSG_NOSIGNAL
    jmp 2f
1:  mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
2:  mov edi, 0xD2800205; call a64_emit32    # mov x5, #16 (addrlen)
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked # sendto
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_udp_recv_batch:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push bufs_ptr, bufs_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push peers_ptr, peers_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push lens_ptr, lens_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = stride
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (stride)
    mov edi, 4; call a64_pop                # x4 = lens_cap
    mov edi, 3; call a64_pop                # x3 = lens_ptr
    mov edi, 10; call a64_pop               # x10 = peers_cap
    mov edi, 2; call a64_pop                # x2 = peers_ptr
    mov edi, 9; call a64_pop                # x9 = bufs_cap
    mov edi, 1; call a64_pop                # x1 = bufs_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    # Validate fd >= 0, stride > 0, clamp x4 = min(lens_cap, bufs_cap/stride, peers_cap>>4, 32)
    mov edi, 0xD35FFC0B; call a64_emit32    # lsr x11, x0, #31
    mov edi, 11; call a64_emit_cbnz_ph; mov r13, rax # cbnz x11, bad_fd
    mov edi, 0xF10000BF; call a64_emit32    # cmp x5, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r14, rax # b.le ret_zero
    mov edi, 0x9AC50929; call a64_emit32    # udiv x9, x9, x5 (bufs_cap / stride)
    mov edi, 0xD344FD4A; call a64_emit32    # lsr x10, x10, #4 (peers_cap / 16)
    mov edi, 0xEB09009F; call a64_emit32    # cmp x4, x9
    mov edi, 0x9A893084; call a64_emit32    # csel x4, x4, x9, lo
    mov edi, 0xEB0A009F; call a64_emit32    # cmp x4, x10
    mov edi, 0x9A8A3084; call a64_emit32    # csel x4, x4, x10, lo
    mov edi, 0xD280040B; call a64_emit32    # mov x11, #32
    mov edi, 0xF100809F; call a64_emit32    # cmp x4, #32
    mov edi, 0x9A8B3084; call a64_emit32    # csel x4, x4, x11, lo
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz x4, ret_zero
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call a64_emit_bl_helper2
    call a64_emit_b_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; push rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_udp_send_batch:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push bufs_ptr, bufs_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push peers_ptr, peers_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push lens_ptr, lens_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push req_count
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = stride
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (stride)
    mov edi, 12; call a64_pop               # x12 = req_count
    mov edi, 4; call a64_pop                # x4 = lens_cap
    mov edi, 3; call a64_pop                # x3 = lens_ptr
    mov edi, 10; call a64_pop               # x10 = peers_cap
    mov edi, 2; call a64_pop                # x2 = peers_ptr
    mov edi, 9; call a64_pop                # x9 = bufs_cap
    mov edi, 1; call a64_pop                # x1 = bufs_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xD35FFC0B; call a64_emit32    # lsr x11, x0, #31
    mov edi, 11; call a64_emit_cbnz_ph; mov r13, rax # cbnz x11, bad_fd
    mov edi, 0xF10000BF; call a64_emit32    # cmp x5, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r14, rax # b.le ret_zero
    mov edi, 0xF100019F; call a64_emit32    # cmp x12, #0
    mov edi, 13; call a64_emit_bcond_ph; push rax # b.le ret_zero
    mov edi, 0xEB0C009F; call a64_emit32    # cmp x4, x12
    mov edi, 0x9A8C3084; call a64_emit32    # csel x4, x4, x12, lo
    mov edi, 0x9AC50929; call a64_emit32    # udiv x9, x9, x5
    mov edi, 0xD344FD4A; call a64_emit32    # lsr x10, x10, #4
    mov edi, 0xEB09009F; call a64_emit32    # cmp x4, x9
    mov edi, 0x9A893084; call a64_emit32    # csel x4, x4, x9, lo
    mov edi, 0xEB0A009F; call a64_emit32    # cmp x4, x10
    mov edi, 0x9A8A3084; call a64_emit32    # csel x4, x4, x10, lo
    mov edi, 0xD280040B; call a64_emit32    # mov x11, #32
    mov edi, 0xF100809F; call a64_emit32    # cmp x4, #32
    mov edi, 0x9A8B3084; call a64_emit32    # csel x4, x4, x11, lo
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz x4, ret_zero
    mov edi, 0xB2600000; call a64_emit32    # orr x0, x0, #0x100000000 (send flag)
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call a64_emit_bl_helper2
    call a64_emit_b_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; push rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov rax, qword ptr [rsp + 16]; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    add rsp, 8
    jmp .Lae_ret

.Lac_net_read_u32be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xB8606800; or edi, eax; call a64_emit32 # ldr w0, [xRn, x0] (0 movs!)
    mov edi, 0x5AC00800; call a64_emit32    # rev w0, w0
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xB8626800; call a64_emit32    # ldr w0, [x0, x2]
    mov edi, 0x5AC00800; call a64_emit32    # rev w0, w0
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1 # x0 = buf_ptr, x1 = buf_cap (0 pushes!)
    mov edi, 0xF1001029; call a64_emit32    # subs x9, x1, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo oob
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax # b.hi oob
    mov edi, 0xB8626800; call a64_emit32    # ldr w0, [x0, x2]
    mov edi, 0x5AC00800; call a64_emit32    # rev w0, w0
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_write_u32be:
    mov r13, qword ptr [r12 + NODE_OFF_A]   # buf node
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # off node
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT] # val node
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lac_wu32_dyn
    # Constant val: compile-time bswap32 + 0 stack pushes!
    mov rdi, r14; call a64_emit_expr        # x0 = off
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_A]
    bswap esi
    mov edi, 3; call a64_mov_imm64          # x3 = bswap32(val)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xB8206803; or edi, eax; call a64_emit32 # str w3, [xRn, x0] (0 movs!)
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1001029; call a64_emit32    # subs x9, x1, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret
.Lac_wu32_dyn:
    mov rdi, r14; call a64_emit_expr; call a64_push_x0 # push off
    mov rdi, r15; call a64_emit_expr        # x0 = val
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0x5AC00863; call a64_emit32    # rev w3, w3
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    jmp .Lae_ret
1:  mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1001029; call a64_emit32    # subs x9, x1, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x5AC00863; call a64_emit32    # rev w3, w3
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret

.Lac_net_read_u64be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xF8606800; or edi, eax; call a64_emit32 # ldr x0, [xRn, x0] (0 movs!)
    mov edi, 0xDAC00C00; call a64_emit32    # rev x0, x0
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xF8626800; call a64_emit32    # ldr x0, [x0, x2]
    mov edi, 0xDAC00C00; call a64_emit32    # rev x0, x0
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap (0 pushes!)
    mov edi, 0xF1002029; call a64_emit32    # subs x9, x1, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo oob
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax # b.hi oob
    mov edi, 0xF8626800; call a64_emit32    # ldr x0, [x0, x2]
    mov edi, 0xDAC00C00; call a64_emit32    # rev x0, x0
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_write_u64be:
    mov r13, qword ptr [r12 + NODE_OFF_A]   # buf node
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # off node
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT] # val node
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lac_wu64_dyn
    # Constant val: compile-time bswap64 + 0 stack pushes!
    mov rdi, r14; call a64_emit_expr        # x0 = off
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    bswap rsi
    mov edi, 3; call a64_mov_imm64          # x3 = bswap64(val)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xF8206803; or edi, eax; call a64_emit32 # str x3, [xRn, x0] (0 movs!)
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1002029; call a64_emit32    # subs x9, x1, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret
.Lac_wu64_dyn:
    mov rdi, r14; call a64_emit_expr; call a64_push_x0 # push off
    mov rdi, r15; call a64_emit_expr        # x0 = val
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xDAC00C63; call a64_emit32    # rev x3, x3
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    jmp .Lae_ret
1:  mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1002029; call a64_emit32    # subs x9, x1, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xDAC00C63; call a64_emit32    # rev x3, x3
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret

.Lac_net_eq_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push offA
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push offB
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (len)
    mov edi, 3; call a64_pop                # x3 = offB
    mov edi, 2; call a64_pop                # x2 = offA
    mov edi, 1; call a64_pop                # x1 = buf_cap
    xor edi, edi; call a64_pop              # x0 = buf_ptr
    mov edi, HELPER_NET_EQ_BYTES; mov esi, HBIT2_NET_EQ_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lapub_arr
    cmp edx, TY_SLICE_BASE; jae .Lapub_slice
    # Vec<u8>
    mov edi, ebx; call a64_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; xor esi, esi; call a64_lea_var; jmp 2f
1:  mov edi, ebx; xor esi, esi; call a64_load_var
2:  mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0xF9400120; call a64_emit32; call a64_push_x0 # [x9+0]
    mov edi, 0xF9400520; call a64_emit32; call a64_push_x0 # [x9+8]
    pop r12; pop rbx; ret

# Zero-push buffer loader: loads buf_ptr -> x0 and buf_cap -> x1 without clobbering x2/x3!
.Lac_load_u8buf_x0_x1:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lalub_arr
    cmp edx, TY_SLICE_BASE; jae .Lalub_slice
    # Vec<u8>
    mov edi, ebx; call a64_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; mov esi, 9; call a64_lea_var; jmp 2f
1:  mov edi, ebx; mov esi, 9; call a64_load_var
2:  mov edi, 0xF9400120; call a64_emit32    # ldr x0, [x9, #0]
    mov edi, 0xF9400521; call a64_emit32    # ldr x1, [x9, #8]
    pop r12; pop rbx; ret
.Lalub_arr:
    push rcx
    mov edi, ebx; xor esi, esi; call a64_lea_var # x0 = &arr
    pop rcx; shr ecx, 16
    mov edi, 1; mov esi, ecx; call a64_mov_imm64 # x1 = cap
    pop r12; pop rbx; ret
.Lalub_slice:
    mov edi, ebx; xor esi, esi; call a64_load_var # x0 = ptr
    lea edi, [ebx + 1]; mov esi, 1; call a64_load_var # x1 = len
    pop r12; pop rbx; ret

# Return slice base register (1..30) if buf is a register-allocated slice, else -1
.Lac_try_slice_reg:
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb 9f
    cmp edx, TY_ARRAY_BASE; jae 9f
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, A64_MAX_VARS; jae 9f
    lea rcx, [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rdx * 4]
    cmp eax, 1; jl 9f
    cmp eax, 31; jge 9f
    ret
9:  mov eax, -1
    ret

# Load ONLY buf_ptr -> x0 (for --fast unchecked paths; skips unused cap load!)
.Lac_load_u8buf_ptr_x0:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae 3f
    cmp edx, TY_SLICE_BASE; jae 4f
    mov edi, ebx; call a64_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; mov esi, 9; call a64_lea_var; jmp 2f
1:  mov edi, ebx; mov esi, 9; call a64_load_var
2:  mov edi, 0xF9400120; call a64_emit32    # ldr x0, [x9, #0]
    pop r12; pop rbx; ret
3:  mov edi, ebx; xor esi, esi; call a64_lea_var
    pop r12; pop rbx; ret
4:  mov edi, ebx; xor esi, esi; call a64_load_var
    pop r12; pop rbx; ret
.Lapub_arr:
    push rcx
    mov edi, ebx; xor esi, esi; call a64_lea_var; call a64_push_x0
    pop rcx; shr ecx, 16
    xor edi, edi; mov esi, ecx; call a64_mov_imm64; call a64_push_x0
    pop r12; pop rbx; ret
.Lapub_slice:
    mov edi, ebx; xor esi, esi; call a64_load_var; call a64_push_x0
    lea edi, [ebx + 1]; xor esi, esi; call a64_load_var; call a64_push_x0
    pop r12; pop rbx; ret
.Lac_os_env:
    mov r14d, HELPER_OS_ENV
.Lac_fo_1arg_sret:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_slot
    mov edi, r14d; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32                                  # mov x1, x0 (data)
    xor edi, edi; call a64_pop                                            # pop x0 (path)
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var   # x2 = &out_slot
    mov edi, HELPER_FS_WRITE_FILE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_fs_exists:
    mov r14d, HELPER_FS_EXISTS; jmp .Lac_fo_1arg_plain
.Lac_os_exit:
    mov r14d, HELPER_OS_EXIT
.Lac_fo_1arg_plain:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, r14d; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_os_argc:
    mov edi, HELPER_OS_ARGC; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

# --- Built-in "uefi" module calls (AArch64) ---
.Lac_uefi_arch:
    lea rdi, [rip + .La64_s_aarch64]; mov esi, 7; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    jmp .Lae_ret

.Lac_uefi_vendor:
    mov edi, HELPER_UEFI_VENDOR; mov esi, HBIT2_UEFI_VENDOR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_mem_bytes:
    mov edi, HELPER_UEFI_MEM; mov esi, HBIT2_UEFI_MEM; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_imgh:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400100; call a64_emit32    # ldr x0, [x8, #0]
    jmp .Lae_ret

.Lac_uefi_systab:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400500; call a64_emit32    # ldr x0, [x8, #8]
    jmp .Lae_ret

.Lac_uefi_spec_maj:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 0xB9400920; call a64_emit32    # ldr w0, [x9, #8]
    mov edi, 0x53107C00; call a64_emit32    # lsr w0, w0, #16
    jmp .Lae_ret

.Lac_uefi_spec_min:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 0xB9400920; call a64_emit32    # ldr w0, [x9, #8]
    mov edi, 0x12003C00; call a64_emit32    # and w0, w0, #0xFFFF
    jmp .Lae_ret

.Lac_uefi_fw_rev:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 0xB9402120; call a64_emit32    # ldr w0, [x9, #32]
    jmp .Lae_ret

.Lac_uefi_clear:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_setcolor:
    mov r14d, 0xD2800020                    # mov x0, #1
    jmp .Lac_uefi_conctl_2arg
.Lac_uefi_setcursor:
    mov r14d, 0xD2800040                    # mov x0, #2
.Lac_uefi_conctl_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0
    mov edi, 1; call a64_pop                # pop x1
    mov edi, r14d; call a64_emit32          # mov x0, #op
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_en_cursor:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0xD2800060; call a64_emit32    # mov x0, #3
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_read_key:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_wait_key:
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, HELPER_UEFI_STALL; mov esi, HBIT2_UEFI_STALL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_reboot:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (EfiResetCold)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_shutdown:
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_fexists:
    mov r14d, 0xD2800002                    # mov x2, #0
    jmp .Lac_uefi_fs_1arg
.Lac_uefi_fsize:
    mov r14d, 0xD2800022                    # mov x2, #1
.Lac_uefi_fs_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, r14d; call a64_emit32
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_readfile:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_opt
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_cmdline:
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_bootimg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (cmdline)
    xor edi, edi; call a64_pop              # pop x0 (path)
    mov edi, HELPER_UEFI_BOOT; mov esi, HBIT2_UEFI_BOOT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_q:
    mov esi, ebx
    sub esi, BUILTIN_UEFI_GOP_W             # op = 0..5
    xor edi, edi; call a64_mov_imm64        # mov x0, #op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_rect:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push x
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push y
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push w
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push h
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (rgb)
    mov edi, 3; call a64_pop                # x3 = h
    mov edi, 2; call a64_pop                # x2 = w
    mov edi, 1; call a64_pop                # x1 = y
    xor edi, edi; call a64_pop              # x0 = x
    mov edi, HELPER_UEFI_BLT; mov esi, HBIT2_UEFI_BLT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_alloc_pg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_free_pg:
    mov r14d, 1
    jmp .Lac_uefi_sys_2arg
.Lac_uefi_loc_proto:
    mov r14d, 3
.Lac_uefi_sys_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; call a64_pop              # x0 = arg0
    mov edi, 2; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_exit_bs:
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_time_q:
    mov esi, ebx
    sub esi, BUILTIN_UEFI_TIME_Y            # field = 0..5
    xor edi, edi; call a64_mov_imm64        # mov x0, #field
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_mkdir:
    mov r14d, 0; jmp .Lac_fs_path_1arg
.Lac_fs_rmdir:
    mov r14d, 1; jmp .Lac_fs_path_1arg
.Lac_os_chdir:
    mov r14d, 3
.Lac_fs_path_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var   # x2 = &out_res
    mov edi, 3; mov esi, r14d; call a64_mov_imm64                         # x3 = op
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32                                  # mov x1, x0 (to)
    xor edi, edi; call a64_pop                                            # pop x0 (from)
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var   # x2 = &out_res
    mov edi, 0xD2800043; call a64_emit32                                  # mov x3, #2
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_is_dir:
    mov r14d, 0; jmp .Lac_fs_stat_bool
.Lac_fs_is_file:
    mov r14d, 1
.Lac_fs_stat_bool:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 2; mov esi, r14d; call a64_mov_imm64                         # x2 = op
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_file_size:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_res
    mov edi, 0xD2800042; call a64_emit32                                  # mov x2, #2
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_list_dir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_vec
    mov edi, HELPER_FS_LIST_DIR; mov esi, HBIT2_FS_LIST_DIR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_math:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E21C000                     # fsqrt s0, s0
    cmp ebx, BUILTIN_MATH_SQRT; je 1f
    mov edi, 0x1E20C000                     # fabs s0, s0
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret

.Lac_math_rnd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E254000                     # frintm (floor)
    cmp ebx, BUILTIN_MATH_FLOOR; je 1f
    mov edi, 0x1E24C000                     # frintp (ceil)
    cmp ebx, BUILTIN_MATH_CEIL;  je 1f
    mov edi, 0x1E264000                     # frinta (round)
    cmp ebx, BUILTIN_MATH_ROUND; je 1f
    mov edi, 0x1E25C000                     # frintz (trunc)
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_minmax:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    mov edi, 0xF81F0FE0; call a64_emit32    # str x0, [sp, #-16]!
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # x0 = b
    mov edi, 0xF84107E1; call a64_emit32    # ldr x1, [sp], #16 (a)
    mov edi, 0x9E670020; call a64_emit32    # fmov d0, x1 (a)
    mov edi, 0x9E670001; call a64_emit32    # fmov d1, x0 (b)
    mov edi, 0x1E215800                     # fmin s0, s0, s1
    cmp ebx, BUILTIN_MATH_MIN; je 1f
    mov edi, 0x1E214800                     # fmax s0, s0, s1
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_pi:
    xor edi, edi; movabs rsi, 0x400921FB54442D18; call a64_mov_imm64
    jmp .Lae_ret
.Lac_math_e:
    xor edi, edi; movabs rsi, 0x4005BF0A8B145769; call a64_mov_imm64
    jmp .Lae_ret

.Lac_math_isnan:
.Lac_math_isinf:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0x9240F800; call a64_emit32    # and x0, x0, #0x7fffffffffffffff
    mov edi, 9; movabs rsi, 0x7FF0000000000000; call a64_mov_imm64
    mov edi, 0xEB09001F; call a64_emit32    # cmp x0, x9
    jmp 2f
1:  mov edi, 0x12007800; call a64_emit32    # and w0, w0, #0x7fffffff
    mov edi, 9; mov esi, 0x7F800000; call a64_mov_imm64
    mov edi, 0x6B09001F; call a64_emit32    # cmp w0, w9
2:  mov edi, 0x9A9F97E0                     # cset x0, hi (isNaN)
    cmp ebx, BUILTIN_MATH_IS_NAN; je 3f
    mov edi, 0x9A9F17E0                     # cset x0, eq (isInf)
3:  call a64_emit32
    jmp .Lae_ret

.Lac_math_u:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E22C000; call a64_emit32    # fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32
1:  mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (a)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    call .Lac_math_op_id
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call a64_emit_bl_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lae_ret
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E624000; call a64_emit32    # fcvt s0, d0
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_b:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E22C000; call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
1:  mov edi, 0xF81F0FE0; call a64_emit32    # push a
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 2f
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E22C000; call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (b)
    mov edi, 0xF84107E1; call a64_emit32    # pop x1 (a)
    call .Lac_math_op_id
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call a64_emit_bl_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lae_ret
    mov edi, 0x9E670000; call a64_emit32
    mov edi, 0x1E624000; call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_op_id:
    mov eax, 4;  cmp ebx, BUILTIN_MATH_FMOD;  je 9f
    mov eax, 5;  cmp ebx, BUILTIN_MATH_SIN;   je 9f
    mov eax, 6;  cmp ebx, BUILTIN_MATH_COS;   je 9f
    mov eax, 7;  cmp ebx, BUILTIN_MATH_TAN;   je 9f
    mov eax, 8;  cmp ebx, BUILTIN_MATH_EXP;   je 9f
    mov eax, 9;  cmp ebx, BUILTIN_MATH_LN;    je 9f
    mov eax, 10; cmp ebx, BUILTIN_MATH_LOG2;  je 9f
    mov eax, 11; cmp ebx, BUILTIN_MATH_LOG10; je 9f
    mov eax, 12; cmp ebx, BUILTIN_MATH_POW;   je 9f
    mov eax, 13; cmp ebx, BUILTIN_MATH_ATAN;  je 9f
    mov eax, 14; cmp ebx, BUILTIN_MATH_ATAN2; je 9f
    mov eax, 15; cmp ebx, BUILTIN_MATH_ASIN;  je 9f
    mov eax, 16
9:  ret

.Lac_json_op:
    # HELPER_JSON_OP(x0=op 0..12, x1=s, x2=arg1, x3=arg2, x4=out_opt) -> x0 (wrapper sets x5=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_JSON_VALIDATE         # op = 0..12
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # s
    cmp r15d, 1
    jne .Lac_jo_a2
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = s
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    jmp .Lac_jo_opt
.Lac_jo_a2:
    call a64_push_x0                        # push s
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr        # arg1
    cmp r15d, 2
    jne .Lac_jo_a3
    mov edi, 0xAA0003E2; call a64_emit32    # x2 = arg1
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    mov edi, 1; call a64_pop                # x1 = s
    jmp .Lac_jo_opt
.Lac_jo_a3:
    call a64_push_x0                        # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # arg2
    mov edi, 0xAA0003E3; call a64_emit32    # x3 = arg2
    mov edi, 2; call a64_pop                # x2 = arg1
    mov edi, 1; call a64_pop                # x1 = s
.Lac_jo_opt:
    # Ops returning Optional<T> at NODE_OFF_D: 2,3,4,5,6,7,9 (mask = 0x02FC)
    mov eax, 1
    mov ecx, r14d
    shl eax, cl
    test eax, 0x02FC
    jz .Lac_jo_noopt
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 4
    call a64_lea_var                        # x4 = &temp_opt
    jmp .Lac_jo_call
.Lac_jo_noopt:
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
.Lac_jo_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_JSON_OP; mov esi, HBIT2_JSON_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_regex_op:
    # HELPER_REGEX_OP(x0=op 0..7, x1=pat, x2=text, x3=arg3) -> x0 (wrapper sets x4=alloc, x5=vec_push)
    mov r14d, ebx
    sub r14d, BUILTIN_REGEX_TEST            # op = 0..7
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # pat
    call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr        # text
    cmp r15d, 3
    jne .Lac_ro_2
    call a64_push_x0                        # push text
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # repl
    mov edi, 0xAA0003E3; call a64_emit32    # x3 = repl
    mov edi, 2; call a64_pop                # x2 = text
    mov edi, 1; call a64_pop                # x1 = pat
    jmp .Lac_ro_call
.Lac_ro_2:
    mov edi, 0xAA0003E2; call a64_emit32    # x2 = text
    mov edi, 1; call a64_pop                # x1 = pat
    # Ops using NODE_OFF_D (out_opt / out_vec): 1,2,4,7 (mask = 0x96)
    mov eax, 1
    mov ecx, r14d
    shl eax, cl
    test eax, 0x96
    jz .Lac_ro_noout
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 3
    call a64_lea_var                        # x3 = &temp_slot
    jmp .Lac_ro_call
.Lac_ro_noout:
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
.Lac_ro_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_REGEX_OP; mov esi, HBIT2_REGEX_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_pid:
    mov edi, 0xD2800001; call a64_emit32                                  # mov x1, #0
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_fork:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xD2800220; call a64_emit32    # mov x0, #17 (SIGCHLD)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 220; xor esi, esi; call a64_emit_syscall   # Linux SYS_clone
    jmp .Lae_ret
1:  xor edi, edi; mov esi, 2; call a64_emit_syscall     # Darwin SYS_fork
    mov edi, 0x54000063; call a64_emit32    # b.cc +12
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xB4000041; call a64_emit32    # cbz x1, +8
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (child)
    jmp .Lae_ret

.Lac_os_str_mark:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lac_load_u8buf_ptr_x0
    or qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xA9402909; call a64_emit32    # ldp x9, x10, [x8]
    mov edi, 0xA9002809; call a64_emit32    # stp x9, x10, [x0]
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]
    mov edi, 0xA9012009; call a64_emit32    # stp x9, x8, [x0, #16]
    jmp .Lae_ret

.Lac_os_str_rewind:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xA9402809; call a64_emit32    # ldp x9, x10, [x0]
    mov edi, 0xA9BE2BE9; call a64_emit32    # stp x9, x10, [sp, #-32]!
    mov edi, 0xA9412809; call a64_emit32    # ldp x9, x10, [x0, #16]
    mov edi, 0xA9012BE9; call a64_emit32    # stp x9, x10, [sp, #16]
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call a64_emit_bl_helper2
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
1:  jmp .Lae_ret

.Lac_os_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800021; call a64_emit32                                  # mov x1, #1
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_cwd:
    mov edi, 0xD2800041; call a64_emit32                                  # mov x1, #2
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD2800002; call a64_emit32                                  # mov x2, #0
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_exec_out:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_res
    mov edi, 0xD2800022; call a64_emit32                                  # mov x2, #1
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_FIELD; je .Lac_ao_field
    cmp eax, NODE_INDEX; je .Lac_ao_index
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    push rdi
    call a64_var_type
    pop rdi
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE + 16; jb .Lac_ao_lea
1:  test eax, VMETA_BYREF; jnz .Lac_ao_ld
    cmp ecx, TY_SLICE_BASE; jb .Lac_ao_lea
    cmp ecx, TY_ARRAY_BASE; jb .Lac_ao_ld
.Lac_ao_lea:
    xor esi, esi; call a64_lea_var
    jmp .Lae_ret
.Lac_ao_ld:
    xor esi, esi; call a64_load_var
    jmp .Lae_ret
.Lac_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr
    mov esi, dword ptr [r13 + NODE_OFF_EXTRA]
    test esi, esi; jz .Lae_ret
    mov edi, 9; call a64_mov_imm64
    mov edi, 0x8B090000; call a64_emit32    # add x0, x0, x9
    jmp .Lae_ret
.Lac_ao_index:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR; je 1f
    cmp cl, TY_VEC_AGG; jne .Lac_aoi_sc
    mov edi, ecx; call ty_vec_elem
    mov edi, eax; call ty_elem_stride
    mov esi, eax; mov edi, 9; call a64_mov_imm64
    mov edi, 0x9B097C00; call a64_emit32    # mul x0, x0, x9
    jmp 1f
.Lac_aoi_sc:
    and ecx, 15
    lea rdx, [rip + .La64_size_log]
    movzx ecx, byte ptr [rdx + rcx]
    test ecx, ecx; jz 1f
    mov edi, 9; mov esi, ecx; call a64_mov_imm64
    mov edi, 0x9AC92000; call a64_emit32    # lsl x0, x0, x9
1:  call a64_push_x0
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    movzx ecx, byte ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_VEC_BASE + 1; jb .Lac_aoi_ld
    cmp ecx, TY_SLICE_BASE; jb .Lac_aoi_vec
    cmp ecx, TY_ARRAY_BASE; jb .Lac_aoi_ld
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lac_aoi_ld
    xor esi, esi; call a64_lea_var; jmp 2f
.Lac_aoi_vec:
    xor esi, esi; call a64_emit_vec_ptr
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0, #0] (data ptr)
    jmp 2f
.Lac_aoi_ld:
    xor esi, esi; call a64_load_var
2:  mov edi, 9; call a64_pop
    mov edi, 0x8B090000; call a64_emit32    # add x0, x0, x9
    jmp .Lae_ret

.Lac_fn_ptr:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x10000000; call a64_emit32    # adr x0, delta (patched via PATCH_CALL_FN)
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; xor ecx, ecx
    call patch_add
    jmp .Lae_ret

# --- Non-blocking epoll networking builtins (ARM64) ---
.Lac_net_set_nb:
    xor r14d, r14d; jmp .Lac_ep_1
.Lac_net_peer_ipv4:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    jmp .Lae_ret
1:  mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x52800209; call a64_emit32    # mov w9, #16
    mov edi, 0xB90013E9; call a64_emit32    # str w9, [sp, #16]
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 205; mov esi, 31; call a64_emit_syscall_checked # getpeername(fd, &sa, &len)
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x5400006B; call a64_emit32    # b.lt +12 (err)
    mov edi, 0xB94007E0; call a64_emit32    # ldr w0, [sp, #4] (sin_addr.s_addr)
    mov edi, 0x14000002; call a64_emit32    # b +8 (done)
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    jmp .Lae_ret
.Lac_net_ep_create:
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_net_ep_del:
    mov r14d, 4; jmp .Lac_ep_2
.Lac_net_ep_add:
    mov r14d, 2; jmp .Lac_ep_3
.Lac_net_ep_mod:
    mov r14d, 3; jmp .Lac_ep_3
.Lac_ep_1:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_ep_2:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0
    mov edi, 1; call a64_pop                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_ep_3:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = a2
    mov edi, 1; call a64_pop                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_net_ep_wait:
    # (ep: i64, outFds: i64[], timeoutMs: i64) -> HELPER_NET_EPOLL(5, ep, ptr, len, timeoutMs)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lac_push_u8buf      # pushes ptr, then len
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (timeoutMs)
    mov edi, 3; call a64_pop                # x3 = len
    mov edi, 2; call a64_pop                # x2 = ptr
    mov edi, 1; call a64_pop                # x1 = ep
    mov edi, 0xD28000A0; call a64_emit32    # mov x0, #5
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret

# --- Concurrency ("sync") builtins (ARM64) -> HELPER_SYNC_OP(x0=op, x1=a1, x2=a2, x3=a3) ---
.Lac_sync_spawn:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (arg)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x10000000; call a64_emit32    # adr x0, worker_fn
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; xor ecx, ecx
    call patch_add
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (fn_ptr)
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_0:
    lea esi, [ebx - BUILTIN_SYNC_SPAWN]
    xor edi, edi; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_1:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_2:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0
    mov edi, 1; call a64_pop                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_3:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = a2
    mov edi, 1; call a64_pop                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_chan_recv:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ch)
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var # x2 = &out_opt
    mov edi, 0xD28001C0; call a64_emit32    # mov x0, #14
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]
    mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Laa_loop:
    cmp rbx, r15; jae .Lae_ret
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Laa_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Laa_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]
    mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    lea r13, [rip + .Lasm_a64_tab]
8:  mov rdx, qword ptr [r13]
    test rdx, rdx; jz 9f
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr
    test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov edi, dword ptr [r13 + 8]; call a64_emit32
    jmp .Laa_loop
9:  add rsp, 16
    mov edi, STDERR_FD; lea rsi, [rip + .La64_asm_err]; call write_cstr
    inc qword ptr [rip + g_err_count]
    jmp .Lae_ret

.Lae_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# --- ARM64 Runtime Helpers (emitted directly as ARM64 machine code) ---
a64_emit_runtime_helpers:
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # --- HELPER_PRINT_STR(x0=cstr) ---
    test rbx, HBIT_PRINT_STR
    jz .Larh_nl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38626823; call a64_emit32    # ldrb w3, [x1, x2]
    mov edi, 3; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0x91000442; call a64_emit32    # add x2, x2, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_stdout_write
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_nl:
    test rbx, HBIT_PRINT_NL
    jz .Larh_i64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0xD2800143; call a64_emit32    # mov x3, #10 ('\n')
    mov edi, 0xF81F0FE3; call a64_emit32    # str x3, [sp, #-16]!
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_stdout_write
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_i64:
    test rbx, HBIT_PRINT_I64
    jz .Larh_u64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    # sub sp, sp, #32; x1 = sp + 32 (cursor), x5 = 0 (neg flag), x6 = 10
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 0xD2800146; call a64_emit32    # mov x6, #10
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 10; call a64_emit_bcond_ph     # b.ge pos
    mov r14, rax
    mov edi, 0xD2800025; call a64_emit32    # mov x5, #1
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0 (unsigned magnitude works for i64.MIN too!)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Digit loop (do-while using udiv so 2^63 works for i64.MIN!)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9AC60803; call a64_emit32    # udiv x3, x0, x6
    mov edi, 0x9B068064; call a64_emit32    # msub x4, x3, x6, x0 (rem = x0 - x3*10)
    mov edi, 0x9100C084; call a64_emit32    # add x4, x4, #'0'
    mov edi, 0x381FFC24; call a64_emit32    # strb w4, [x1, #-1]!
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    mov edi, 0; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    # If x5 != 0, prepend '-'
    mov edi, 5; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0xD28005A4; call a64_emit32    # mov x4, #45 ('-')
    mov edi, 0x381FFC24; call a64_emit32    # strb w4, [x1, #-1]!
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # len = (sp + 32) - x1
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xCB010042; call a64_emit32    # sub x2, x2, x1
    call a64_emit_stdout_write
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_u64:
    test rbx, HBIT_PRINT_U64
    jz .Larh_f64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xD2800146; call a64_emit32    # mov x6, #10
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9AC60803; call a64_emit32    # udiv x3, x0, x6
    mov edi, 0x9B068064; call a64_emit32    # msub x4, x3, x6, x0
    mov edi, 0x9100C084; call a64_emit32    # add x4, x4, #'0'
    mov edi, 0x381FFC24; call a64_emit32    # strb w4, [x1, #-1]!
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    mov edi, 0; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xCB010042; call a64_emit32    # sub x2, x2, x1
    call a64_emit_stdout_write
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_f64:
    test rbx, HBIT_PRINT_F64
    jz .Larh_bool
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], rax
    mov edi, 0xD10183FF; call a64_emit32    # sub sp, sp, #96
    mov edi, 0x910003E9; call a64_emit32    # mov x9, sp
    mov edi, 0xAA0003EA; call a64_emit32    # mov x10, x0
    mov edi, 0xD374FD41; call a64_emit32    # lsr x1, x10, #52
    mov edi, 0x92402821; call a64_emit32    # and x1, x1, #0x7FF
    mov edi, 0xF11FFC3F; call a64_emit32    # cmp x1, #0x7FF
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xD374CD42; call a64_emit32    # lsl x2, x10, #12
    mov edi, 2; call a64_emit_cbz_ph; push rax
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x61; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100015F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 0x49; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x66; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x69; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x69; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x74; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x79; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov r13, rax
    pop r14
    pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD37FF942; call a64_emit32    # lsl x2, x10, #1
    mov edi, 2; call a64_emit_cbnz_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100015F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov rsi, 0x7FFFFFFFFFFFFFFF; call a64_mov_imm64
    mov edi, 0x8A01014A; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9E670140; call a64_emit32
    mov edi, 0xD280000B; call a64_emit32
    mov edi, 0xD280000C; call a64_emit32
    mov edi, 1; mov rsi, 0x430C6BF526340000; call a64_mov_imm64
    mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov rsi, 0x3F1A36E2EB1C432D; call a64_mov_imm64
    mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280002C; call a64_emit32
    mov edi, 1; mov rsi, 0x4024000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 2; mov rsi, 0x3FF0000000000000; call a64_mov_imm64; mov edi, 0x9E670042; call a64_emit32
    mov edi, 3; mov rsi, 0x4202A05F20000000; call a64_mov_imm64; mov edi, 0x9E670063; call a64_emit32
    mov edi, 4; mov rsi, 0x3DDB7CDFD9D7BDBB; call a64_mov_imm64; mov edi, 0x9E670084; call a64_emit32
    push r13; push r14; push r15
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E632000; call a64_emit32
    mov edi, 4; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E631800; call a64_emit32
    mov edi, 0x9100296B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 4; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E611800; call a64_emit32
    mov edi, 0x9100056B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E642000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E630800; call a64_emit32
    mov edi, 0xD100296B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E622000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 0xD100056B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax
    mov edi, 0x9E78000D; call a64_emit32
    mov edi, 0x9E6201A1; call a64_emit32
    mov edi, 0x1E613800; call a64_emit32
    mov edi, 1; mov rsi, 0x412E848000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 1; mov rsi, 0x3FE0000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612800; call a64_emit32
    mov edi, 0x9E78000E; call a64_emit32
    mov edi, 1; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0xEB0101DF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax
    mov edi, 0xCB0101CE; call a64_emit32
    mov edi, 0x910005AD; call a64_emit32
    mov edi, 12; call a64_emit_cbz_ph; push rax
    mov edi, 0xF10029BF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax
    mov edi, 0xD280002D; call a64_emit32
    mov edi, 0xD280000E; call a64_emit32
    mov edi, 0x9100056B; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    push r13; push r14; push r15
    mov edi, 0xD280014F; call a64_emit32
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF09A3; call a64_emit32
    mov edi, 0x9B0FB464; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303ED; call a64_emit32
    mov edi, 13; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x384014A1; call a64_emit32
    mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 14; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x2E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0x91001925; call a64_emit32
    mov edi, 0xD28000C6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF09C3; call a64_emit32
    mov edi, 0x9B0FB864; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303EE; call a64_emit32
    mov edi, 0xF10004C6; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x91001929; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x385FF121; call a64_emit32
    mov edi, 0xF100C03F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xD1000529; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 12; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x65; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0xF100017F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0xCB0B03EB; call a64_emit32
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 0x2B; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax
    mov edi, 0xF100297F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF0963; call a64_emit32
    mov edi, 0x9B0FAC64; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303EB; call a64_emit32
    mov edi, 11; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x384014A1; call a64_emit32
    mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xCB010122; call a64_emit32    # sub x2, x9, x1
    call a64_emit_stdout_write
    mov edi, 0x910183FF; call a64_emit32    # add sp, sp, #96
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_bool:
    test rbx, HBIT_PRINT_BOOL
    jz .Larh_panic
    lea rdi, [rip + .La64_s_true];  mov esi, 4; call a64_add_rodata; mov r13d, eax
    lea rdi, [rip + .La64_s_false]; mov esi, 5; call a64_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    xor edi, edi; call a64_emit_cbz_ph
    mov r15, rax
    mov edi, 1; mov esi, r13d; call a64_emit_adr_rodata
    mov edi, 0xD2800082; call a64_emit32    # mov x2, #4
    call a64_emit_b_ph
    push rax
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, r14d; call a64_emit_adr_rodata
    mov edi, 0xD28000A2; call a64_emit32    # mov x2, #5
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call a64_emit_stdout_write
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_panic:
    test rbx, HBIT_PANIC
    jz .Larh_trap
    lea rdi, [rip + .La64_t_panic]; mov esi, 14; call a64_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0xD10843FF; call a64_emit32    # sub sp, sp, #528
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (msg)
    mov edi, 11; mov esi, r13d; call a64_emit_adr_rodata
    mov r14, qword ptr [rip + g_code_len]   # loop 1: copy "error: panic: "
    mov edi, 0x3840156C; call a64_emit32    # ldrb w12, [x11], #1
    mov edi, 12; call a64_emit_cbz_ph
    mov r15, rax
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9107D3ED; call a64_emit32    # add x13, sp, #500
    mov r14, qword ptr [rip + g_code_len]   # loop 2: copy msg up to 500B
    mov edi, 0x3840152C; call a64_emit32    # ldrb w12, [x9], #1
    mov edi, 12; call a64_emit_cbz_ph
    push rax
    mov edi, 0xEB0D015F; call a64_emit32    # cmp x10, x13
    mov edi, 2; call a64_emit_bcond_ph      # b.hs done
    mov r15, rax
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r15d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280014C; call a64_emit32    # mov x12, #10 ('\n')
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xCB010142; call a64_emit32    # sub x2, x10, x1
    call a64_emit_stderr_abort

.Larh_trap:
    test rbx, HBIT_TRAP
    jz .Larh_uefi
    call a64_emit_trap_helper

.Larh_uefi:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne .Larh_done
    test qword ptr [rip + g_used_helpers], HBIT_UEFI_WRITE
    jz 1f
    call a64_emit_uefi_write_helper
1:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_VENDOR
    jz 2f
    call a64_emit_uefi_vendor_helper
2:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_MEM
    jz 3f
    call a64_emit_uefi_mem_helper
3:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_CONCTL
    jz 4f
    call a64_emit_uefi_conctl_helper
4:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_KEY
    jz 5f
    call a64_emit_uefi_key_helper
5:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_STALL
    jz 6f
    call a64_emit_uefi_stall_helper
6:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_RESET
    jz 7f
    call a64_emit_uefi_reset_helper
7:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jz 8f
    call a64_emit_uefi_fs_helper
8:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BOOT
    jz 9f
    call a64_emit_uefi_boot_helper
9:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_GOP
    jz 10f
    call a64_emit_uefi_gop_helper
10: test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_SYS
    jz 11f
    call a64_emit_uefi_sys_helper
11: test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_TIME
    jz 12f
    call a64_emit_uefi_time_helper
12: test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BLT
    jz .Larh_done
    call a64_emit_uefi_blt_helper

.Larh_done:
    call a64_emit_str_helpers
    call a64_emit_net_helpers
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_trap_helper(): emits __rt_trap(x0=code, x1=index, x2=len, x3=fn_name, x4=mod_path)
# Plus per-module trampolines if g_mod_count > 1.
a64_emit_trap_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96                             # rodata offsets for trap strings
    push rbx
    push r12
    push r13
    push r14
    push r15

    # Store all static trap strings in rodata
    lea rdi, [rip + .La64_t_err];  mov esi, 7;  call a64_add_rodata; mov dword ptr [rbp - 4],  eax
    lea rdi, [rip + .La64_t_ovf];  mov esi, 16; call a64_add_rodata; mov dword ptr [rbp - 8],  eax
    lea rdi, [rip + .La64_t_idx];  mov esi, 19; call a64_add_rodata; mov dword ptr [rbp - 12], eax
    lea rdi, [rip + .La64_t_div];  mov esi, 16; call a64_add_rodata; mov dword ptr [rbp - 16], eax
    lea rdi, [rip + .La64_t_shf];  mov esi, 25; call a64_add_rodata; mov dword ptr [rbp - 20], eax
    lea rdi, [rip + .La64_t_ix1];  mov esi, 8;  call a64_add_rodata; mov dword ptr [rbp - 24], eax
    lea rdi, [rip + .La64_t_ix2];  mov esi, 9;  call a64_add_rodata; mov dword ptr [rbp - 28], eax
    lea rdi, [rip + .La64_t_at];   mov esi, 4;  call a64_add_rodata; mov dword ptr [rbp - 32], eax
    lea rdi, [rip + .La64_t_fn];   mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 36], eax
    lea rdi, [rip + .La64_t_def];  mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 40], eax
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len
    mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call a64_add_rodata
    mov dword ptr [rbp - 44], eax           # default single-file path

    # Emit two tiny local sub-helpers:
    #   cat(x10=dst, x11=src_cstr) -> advances x10
    mov r12, qword ptr [rip + g_code_len]   # r12 = cat_off
    mov edi, 0x3840156C; call a64_emit32    # ldrb w12, [x11], #1
    mov edi, 12; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    #   num(x10=dst, x11=signed_val) -> appends decimal, advances x10 (uses x12..x15, sp-32)
    mov r13, qword ptr [rip + g_code_len]   # r13 = num_off
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x910083EC; call a64_emit32    # add x12, sp, #32 (rev cursor)
    mov edi, 0xD280014D; call a64_emit32    # mov x13, #10
    mov edi, 0xF100017F; call a64_emit32    # cmp x11, #0
    mov edi, 10; call a64_emit_bcond_ph     # b.ge pos
    mov r14, rax
    mov edi, 0xD28005AE; call a64_emit32    # mov x14, #45 ('-')
    mov edi, 0x3800154E; call a64_emit32    # strb w14, [x10], #1
    mov edi, 0xCB0B03EB; call a64_emit32    # neg x11, x11
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r15, qword ptr [rip + g_code_len]   # digit loop
    mov edi, 0x9ACD096E; call a64_emit32    # udiv x14, x11, x13
    mov edi, 0x9B0DADCF; call a64_emit32    # msub x15, x14, x13, x11
    mov edi, 0x9100C1EF; call a64_emit32    # add x15, x15, #'0'
    mov edi, 0x381FFD8F; call a64_emit32    # strb w15, [x12, #-1]!
    mov edi, 0xAA0E03EB; call a64_emit32    # mov x11, x14
    mov edi, 11; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    # Copy [x12 .. sp+32) into x10
    mov edi, 0x910083EE; call a64_emit32    # add x14, sp, #32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xEB0E019F; call a64_emit32    # cmp x12, x14
    mov edi, 10; call a64_emit_bcond_ph     # b.ge done
    mov r14, rax
    mov edi, 0x3840158F; call a64_emit32    # ldrb w15, [x12], #1
    mov edi, 0x3800154F; call a64_emit32    # strb w15, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # --- __rt_trap entry ---
    # Save x0..x4 into x19..x23; allocate 1024B stack buffer (sp); x10 = sp
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_TRAP * 8], rax
    mov qword ptr [rbp - 56], rax           # save __rt_trap entry offset

    mov edi, 0xD11003FF; call a64_emit32    # sub sp, sp, #1024
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (code)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (index)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (len)
    mov edi, 0xAA0303F6; call a64_emit32    # mov x22, x3 (fn_name)
    mov edi, 0xAA0403F7; call a64_emit32    # mov x23, x4 (mod_path)
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp

    # "error: "
    mov edi, 11; mov esi, dword ptr [rbp - 4]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26

    # Select kind string by (x19 >> 30) & 3 -> x9
    mov edi, 0xD35E7E69; call a64_emit32    # ubfx x9, x19, #30, #2
    mov edi, 11; mov esi, dword ptr [rbp - 8];  call a64_emit_adr_rodata   # ovf
    mov edi, 0xF100053F; call a64_emit32    # cmp x9, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 11; mov esi, dword ptr [rbp - 12]; call a64_emit_adr_rodata   # idx
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100093F; call a64_emit32    # cmp x9, #2
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 11; mov esi, dword ptr [rbp - 16]; call a64_emit_adr_rodata   # div
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF1000D3F; call a64_emit32    # cmp x9, #3
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 11; mov esi, dword ptr [rbp - 20]; call a64_emit_adr_rodata   # shf
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26

    # If kind == 1 (TRAP_INDEX - 1): append " (index <x20>, length <x21>)"
    mov edi, 0xF100053F; call a64_emit32    # cmp x9, #1
    mov edi, 1; call a64_emit_bcond_ph
    mov qword ptr [rbp - 64], rax
    mov edi, 11; mov esi, dword ptr [rbp - 24]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 0xAA1403EB; call a64_emit32    # mov x11, x20
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, 11; mov esi, dword ptr [rbp - 28]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 0xAA1503EB; call a64_emit32    # mov x11, x21
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, 0xD280052C; call a64_emit32    # mov x12, #41 (')')
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # Test TRAP_REL_FLAG (bit 29 of x19): tbz x19, #29, debug_loc
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x36E80013; call a64_emit32    # tbz w19, #29, .
    mov qword ptr [rbp - 64], rbx
    # Release: " in function '<x22>' (defined at "
    mov edi, 11; mov esi, dword ptr [rbp - 36]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 0xAA1603EB; call a64_emit32    # mov x11, x22
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 11; mov esi, dword ptr [rbp - 40]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    call a64_emit_b_ph
    mov qword ptr [rbp - 72], rax

    # Debug: " at "
    mov edi, dword ptr [rbp - 64]
    mov rsi, qword ptr [rip + g_code_len]
    # Patch tbz imm14
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    mov edi, 11; mov esi, dword ptr [rbp - 32]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26

    # Path: single-file uses rodata path, multi-file uses x23
    cmp qword ptr [rip + g_mod_count], 1
    ja 1f
    mov edi, 11; mov esi, dword ptr [rbp - 44]; call a64_emit_adr_rodata
    jmp 2f
1:  mov edi, 0xAA1703EB; call a64_emit32    # mov x11, x23
2:  mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26

    # ':' + line ((x19 >> 12) & 0x1FFFF)
    mov edi, 0xD280074C; call a64_emit32    # mov x12, #58 (':')
    mov edi, 0x3800154C; call a64_emit32
    mov edi, 0xD34C726B; call a64_emit32    # ubfx x11, x19, #12, #17
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26

    # If release -> ')' else ':' + col (x19 & 0xFFF)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x36E80013; call a64_emit32    # tbz w19, #29, debug_col
    mov qword ptr [rbp - 64], rbx
    mov edi, 0xD280052C; call a64_emit32    # ')'
    mov edi, 0x3800154C; call a64_emit32
    call a64_emit_b_ph
    mov qword ptr [rbp - 72], rax

    mov edi, dword ptr [rbp - 64]
    mov rsi, qword ptr [rip + g_code_len]
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    mov edi, 0xD280074C; call a64_emit32    # ':'
    mov edi, 0x3800154C; call a64_emit32
    mov edi, 0x92402E6B; call a64_emit32    # and x11, x19, #0xFFF
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26

    # '\n', write(2, sp, x10 - sp), exit(101) (or UEFI ConOut write + EFI_ABORTED)
    mov edi, 0xD280014C; call a64_emit32    # '\n'
    mov edi, 0x3800154C; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xCB010142; call a64_emit32    # sub x2, x10, x1
    call a64_emit_stderr_abort

    # Emit per-module trap trampolines if g_mod_count > 1
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Laeth_done
    xor ebx, ebx
.Laeth_mods:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Laeth_done
    lea rax, [rip + a64_mod_trap]
    cmp dword ptr [rax + rbx * 4], 0
    je .Laeth_mnext
    mov rcx, qword ptr [rip + g_code_len]
    lea ecx, [ecx + 1]
    mov dword ptr [rax + rbx * 4], ecx
    mov rax, rbx; shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    push rdi
    call cstr_len
    mov rsi, rax
    pop rdi
    call a64_add_rodata
    mov edi, 4                              # x4 = mod path
    mov esi, eax
    call a64_emit_adr_rodata
    call a64_emit_b_ph
    mov edi, eax
    mov esi, dword ptr [rbp - 56]           # b __rt_trap
    call a64_patch_b26
.Laeth_mnext:
    inc rbx
    jmp .Laeth_mods

.Laeth_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_epilogue(): restore AAPCS64 callee-saved x19..x30 and return to UEFI
a64_emit_uefi_epilogue:
    mov edi, 0xA94573FB; call a64_emit32    # ldp x27, x28, [sp, #80]
    mov edi, 0xA9446BF9; call a64_emit32    # ldp x25, x26, [sp, #64]
    mov edi, 0xA94363F7; call a64_emit32    # ldp x23, x24, [sp, #48]
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C67BFD; call a64_emit32    # ldp x29, x30, [sp], #96
    mov edi, 0xD65F03C0; jmp a64_emit32     # ret

# a64_emit_stdout_write(): emit write(1, x1, x2), Windows WriteFile, or UEFI ConOut write
a64_emit_stdout_write:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 2f
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1 (stdout)
    mov edi, 64; mov esi, 4; jmp a64_emit_syscall
1:  mov edi, 0xF81F0FFE; call a64_emit32    # str x30, [sp, #-16]!
    mov edi, HELPER_UEFI_WRITE
    mov esi, HBIT_UEFI_WRITE
    call a64_emit_bl_helper                 # bl __rt_uefi_write(x1=ptr, x2=len)
    mov edi, 0xF84107FE; jmp a64_emit32     # ldr x30, [sp], #16
2:  mov edi, -11
    jmp a64_emit_win_write_fd

# a64_emit_stderr_abort(): emit write(2, x1, x2) + exit(101), Windows, or UEFI abort
a64_emit_stderr_abort:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 2f
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (stderr)
    mov edi, 64; mov esi, 4; call a64_emit_syscall
    mov edi, 0xD2800CA0; call a64_emit32    # mov x0, #101
    mov edi, 94; mov esi, 1; jmp a64_emit_syscall
2:  mov edi, -12
    call a64_emit_win_write_fd
    mov edi, 0xD2800CA0; call a64_emit32    # mov x0, #101
    mov edi, WIN_IAT_EXIT_PROCESS
    jmp a64_emit_win_call
1:  push rbx
    mov edi, HELPER_UEFI_WRITE
    mov esi, HBIT_UEFI_WRITE
    call a64_emit_bl_helper                 # bl __rt_uefi_write(x1=ptr, x2=len)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400D09; call a64_emit32    # ldr x9, [x8, #24] (UEFI_DATA_RSP)
    mov edi, 0x9100013F; call a64_emit32    # mov sp, x9
    xor edi, edi
    mov rsi, 0x8000000000000015             # EFI_ABORTED
    call a64_mov_imm64
    pop rbx
    jmp a64_emit_uefi_epilogue

# a64_emit_uefi_write_helper(): emits __rt_uefi_write(x1=utf8_ptr, x2=byte_len)
# Converts UTF-8 (1/2/3-byte) to UTF-16LE CHAR16[128] chunks on stack, expanding bare '\n' to '\r\n',
# and calls SystemTable->ConOut->OutputString(ConOut, buf). Preserves x19..x30 and sp.
a64_emit_uefi_write_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_WRITE * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10403FF; call a64_emit32    # sub sp, sp, #256 (CHAR16[128])

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400913; call a64_emit32    # ldr x19, [x8, #16] (UEFI_DATA_CONOUT)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (cur)
    mov edi, 0x8B020035; call a64_emit32    # add x21, x1, x2 (end)
    mov edi, 0xD2800016; call a64_emit32    # mov x22, #0 (prev byte)

    # .Lchunk (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Ldone
    mov qword ptr [rbp - 16], rax
    mov edi, 0x910003E9; call a64_emit32    # mov x9, sp (dst)
    mov edi, 0x9103E3EA; call a64_emit32    # add x10, sp, #248 (limit: room for \r\n + NUL)

    # .Lfill (r13):
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lflush
    mov qword ptr [rbp - 24], rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lflush
    mov qword ptr [rbp - 32], rax
    mov edi, 0x3840168B; call a64_emit32    # ldrb w11, [x20], #1
    mov edi, 0x7100297F; call a64_emit32    # cmp w11, #10 ('\n')
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lnot_nl
    mov r14, rax
    mov edi, 0x710036DF; call a64_emit32    # cmp w22, #13 ('\r')
    mov edi, 0; call a64_emit_bcond_ph      # b.eq .Lemit_lf
    mov r15, rax
    mov edi, 0x528001AC; call a64_emit32    # mov w12, #13
    mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    # .Lemit_lf:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x5280014C; call a64_emit32    # mov w12, #10
    mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    mov edi, 0xD2800156; call a64_emit32    # mov x22, #10
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26

    # .Lnot_nl:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0B03F6; call a64_emit32    # mov x22, x11
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 40], rax           # tbz w11, #7, .Lstore
    mov edi, 0x3638000B; call a64_emit32

    # 2-byte UTF-8: 110xxxxx 10xxxxxx
    mov edi, 0x121B096C; call a64_emit32    # and w12, w11, #0xE0
    mov edi, 0x7103019F; call a64_emit32    # cmp w12, #0xC0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lchk_utf3
    mov r14, rax
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lqmark
    mov qword ptr [rbp - 64], rax
    mov edi, 0x1200116B; call a64_emit32    # and w11, w11, #0x1F
    mov edi, 0x531A656B; call a64_emit32    # lsl w11, w11, #6
    mov edi, 0x3840168C; call a64_emit32    # ldrb w12, [x20], #1
    mov edi, 0x1200158C; call a64_emit32    # and w12, w12, #0x3F
    mov edi, 0x2A0C016B; call a64_emit32    # orr w11, w11, w12
    call a64_emit_b_ph                      # b .Lstore
    mov qword ptr [rbp - 48], rax

    # .Lchk_utf3: 3-byte UTF-8: 1110xxxx 10xxxxxx 10xxxxxx
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x121C0D6C; call a64_emit32    # and w12, w11, #0xF0
    mov edi, 0x7103819F; call a64_emit32    # cmp w12, #0xE0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lchk_utf4
    mov r14, rax
    mov edi, 0x9100068D; call a64_emit32    # add x13, x20, #1
    mov edi, 0xEB1501BF; call a64_emit32    # cmp x13, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lqmark
    mov qword ptr [rbp - 72], rax
    mov edi, 0x12000D6B; call a64_emit32    # and w11, w11, #0x0F
    mov edi, 0x53144D6B; call a64_emit32    # lsl w11, w11, #12
    mov edi, 0x3840168C; call a64_emit32    # ldrb w12, [x20], #1
    mov edi, 0x1200158C; call a64_emit32    # and w12, w12, #0x3F
    mov edi, 0x2A0C196B; call a64_emit32    # orr w11, w11, w12, lsl #6
    mov edi, 0x3840168C; call a64_emit32    # ldrb w12, [x20], #1
    mov edi, 0x1200158C; call a64_emit32    # and w12, w12, #0x3F
    mov edi, 0x2A0C016B; call a64_emit32    # orr w11, w11, w12
    call a64_emit_b_ph                      # b .Lstore
    mov qword ptr [rbp - 56], rax

    # .Lchk_utf4: skip 3 continuation bytes of 4-byte UTF-8 and emit '?'
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x121D116C; call a64_emit32    # and w12, w11, #0xF8
    mov edi, 0x7103C19F; call a64_emit32    # cmp w12, #0xF0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lqmark
    mov qword ptr [rbp - 80], rax
    mov edi, 0x91000E8D; call a64_emit32    # add x13, x20, #3
    mov edi, 0xEB1501BF; call a64_emit32    # cmp x13, x21
    mov edi, 8; call a64_emit_bcond_ph      # b.hi .Lqmark
    mov qword ptr [rbp - 88], rax
    mov edi, 0xAA0D03F4; call a64_emit32    # mov x20, x13

    # .Lqmark:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19
    mov edi, 0x528007EB; call a64_emit32    # mov w11, #63 ('?')

    # .Lstore:
    mov rsi, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rbp - 40]           # patch tbz imm14
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, 0x7800252B; call a64_emit32    # strh w11, [x9], #2
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26

    # .Lflush:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9] (NUL terminator)
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (This = ConOut)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp  (String = buf)
    mov edi, 0xF9400668; call a64_emit32    # ldr x8, [x19, #8] (ConOut->OutputString)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, 0x910403FF; call a64_emit32    # add sp, sp, #256
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_vendor_helper(): emits __rt_uefi_vendor() -> x0 = UTF-8 cstr in .data+64
a64_emit_uefi_vendor_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_VENDOR * 8], rax

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91010100; call a64_emit32    # add x0, x8, #64 (UEFI_DATA_VENDOR)
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (UEFI_DATA_SYSTAB)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400D2A; call a64_emit32    # ldr x10, [x9, #24] (FirmwareVendor)
    mov edi, 10; call a64_emit_cbz_ph       # cbz x10, .Ldone
    mov qword ptr [rbp - 16], rax
    mov edi, 0xAA0003EB; call a64_emit32    # mov x11, x0 (dst)
    mov edi, 0x9101F00C; call a64_emit32    # add x12, x0, #124 (limit)

    # .Lloop (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x7840254D; call a64_emit32    # ldrh w13, [x10], #2
    mov edi, 13; call a64_emit_cbz_ph       # cbz x13, .Lend
    mov qword ptr [rbp - 24], rax
    mov edi, 0xEB0C017F; call a64_emit32    # cmp x11, x12
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lend
    mov qword ptr [rbp - 32], rax
    mov edi, 0x710201BF; call a64_emit32    # cmp w13, #0x80
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lu2
    mov r14, rax
    mov edi, 0x3800156D; call a64_emit32    # strb w13, [x11], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lu2:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x712001BF; call a64_emit32    # cmp w13, #0x800
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lu3
    mov r14, rax
    mov edi, 0x53067DAE; call a64_emit32    # lsr w14, w13, #6
    mov edi, 0x321A05CE; call a64_emit32    # orr w14, w14, #0xC0
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    mov edi, 0x120015AE; call a64_emit32    # and w14, w13, #0x3F
    mov edi, 0x321901CE; call a64_emit32    # orr w14, w14, #0x80
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lu3:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x530C7DAE; call a64_emit32    # lsr w14, w13, #12
    mov edi, 0x321B09CE; call a64_emit32    # orr w14, w14, #0xE0
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    mov edi, 0x53067DAE; call a64_emit32    # lsr w14, w13, #6
    mov edi, 0x120015CE; call a64_emit32    # and w14, w14, #0x3F
    mov edi, 0x321901CE; call a64_emit32    # orr w14, w14, #0x80
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    mov edi, 0x120015AE; call a64_emit32    # and w14, w13, #0x3F
    mov edi, 0x321901CE; call a64_emit32    # orr w14, w14, #0x80
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lend:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0x3900017F; call a64_emit32    # strb wzr, [x11]

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_mem_helper(): emits __rt_uefi_mem_bytes() -> x0 = total RAM bytes via GetMemoryMap
a64_emit_uefi_mem_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 80
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_MEM * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64 ([0]=mapSz,[8]=key,[16]=descSz,[24]=ver,[32]=buf)

    mov edi, 0xD2800015; call a64_emit32    # mov x21, #0 (totalPages)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9403133; call a64_emit32    # ldr x19, [x9, #0x60] (BootServices)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Ldone
    mov qword ptr [rbp - 16], rax

    # 1. Probe GetMemoryMap(&mapSize=0, NULL, &mapKey, &descSize, &descVer)
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xF90013FF; call a64_emit32    # str xzr, [sp, #32]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, 0xF9401E68; call a64_emit32    # ldr x8, [x19, #0x38]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8

    # 2. Add 4096 headroom and AllocatePool(EfiLoaderData=2, mapSize, &buf)
    mov edi, 0xF94003E1; call a64_emit32    # ldr x1, [sp, #0]
    mov edi, 1; call a64_emit_cbz_ph        # cbz x1, .Ldone
    mov qword ptr [rbp - 24], rax
    mov edi, 0x91400421; call a64_emit32    # add x1, x1, #4096
    mov edi, 0xF90003E1; call a64_emit32    # str x1, [sp, #0]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xF9402268; call a64_emit32    # ldr x8, [x19, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph     # cbnz x0, .Ldone
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF94013F4; call a64_emit32    # ldr x20, [sp, #32] (buf)
    mov edi, 20; call a64_emit_cbz_ph       # cbz x20, .Ldone
    mov qword ptr [rbp - 40], rax

    # 3. Real GetMemoryMap(&mapSize, buf, &mapKey, &descSize, &descVer)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, 0xF9401E68; call a64_emit32    # ldr x8, [x19, #0x38]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph     # cbnz x0, .Lfree
    mov qword ptr [rbp - 48], rax

    # 4. Sum RAM pages across types 1..7, 9..10
    mov edi, 0xF94003EA; call a64_emit32    # ldr x10, [sp, #0] (mapSize)
    mov edi, 0xF9400BEB; call a64_emit32    # ldr x11, [sp, #16] (descSize)
    mov edi, 11; call a64_emit_cbz_ph       # cbz x11, .Lfree
    mov qword ptr [rbp - 56], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0 (off)

    # .Lloop (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lfree
    mov qword ptr [rbp - 64], rax
    mov edi, 0xB8696A8C; call a64_emit32    # ldr w12, [x20, x9] (Type)
    mov edi, 0x7100059F; call a64_emit32    # cmp w12, #1
    mov edi, 3; call a64_emit_bcond_ph      # b.lo .Lnext
    mov r13, rax
    mov edi, 0x7100299F; call a64_emit32    # cmp w12, #10
    mov edi, 8; call a64_emit_bcond_ph      # b.hi .Lnext
    mov r14, rax
    mov edi, 0x7100219F; call a64_emit32    # cmp w12, #8
    mov edi, 0; call a64_emit_bcond_ph      # b.eq .Lnext
    mov r15, rax
    mov edi, 0x8B09028D; call a64_emit32    # add x13, x20, x9
    mov edi, 0xF9400DAE; call a64_emit32    # ldr x14, [x13, #24] (NumberOfPages)
    mov edi, 0x8B0E02B5; call a64_emit32    # add x21, x21, x14

    # .Lnext:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x8B0B0129; call a64_emit32    # add x9, x9, x11
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lfree:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (buf)
    mov edi, 0xF9402668; call a64_emit32    # ldr x8, [x19, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, 0xD374CEA0; call a64_emit32    # lsl x0, x21, #12 (pages * 4096)
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_conctl_helper(): __rt_uefi_conctl(x0=op, x1=a1, x2=a2)
a64_emit_uefi_conctl_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_CONCTL * 8], rax

    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16] (ConOut)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xAA0003EA; call a64_emit32    # mov x10, x0 (op)
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9  (This = ConOut)

    # op == 0: ClearScreen
    mov edi, 0xF100015F; call a64_emit32    # cmp x10, #0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop1
    mov r14, rax
    mov edi, 0xF9401928; call a64_emit32    # ldr x8, [x9, #0x30]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 16], rax

    # op == 1: SetAttribute
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100055F; call a64_emit32    # cmp x10, #1
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop2
    mov r14, rax
    mov edi, 0x92400C21; call a64_emit32    # and x1, x1, #15
    mov edi, 0x92400842; call a64_emit32    # and x2, x2, #7
    mov edi, 0xAA021021; call a64_emit32    # orr x1, x1, x2, lsl #4
    mov edi, 0xF9401528; call a64_emit32    # ldr x8, [x9, #0x28]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 24], rax

    # op == 2: SetCursorPosition
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop3
    mov r14, rax
    mov edi, 0xF9401D28; call a64_emit32    # ldr x8, [x9, #0x38]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 32], rax

    # op == 3: EnableCursor
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100003F; call a64_emit32    # cmp x1, #0
    mov edi, 0x9A9F07E1; call a64_emit32    # cset x1, ne
    mov edi, 0xF9402128; call a64_emit32    # ldr x8, [x9, #0x40]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_key_helper(): __rt_uefi_key(x0=blocking 0/1) -> x0 = UnicodeChar or (ScanCode << 16) or -1
a64_emit_uefi_key_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_KEY * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 ([0]=key, [8]=ev, [16]=idx)

    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (blocking)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Lnone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9401933; call a64_emit32    # ldr x19, [x9, #0x30] (ConIn)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Lnone
    mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403134; call a64_emit32    # ldr x20, [x9, #0x60] (BootServices)

    # .Lretry (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xF9400668; call a64_emit32    # ldr x8, [x19, #8] (ReadKeyStroke)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbz_ph      # cbz x0, .Lgot
    mov qword ptr [rbp - 40], rax
    mov edi, 21; call a64_emit_cbz_ph       # cbz x21, .Lnone
    mov qword ptr [rbp - 24], rax
    mov edi, 20; call a64_emit_cbz_ph       # cbz x20, .Lnone
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400A69; call a64_emit32    # ldr x9, [x19, #16] (WaitForKey)
    mov edi, 0xF90007E9; call a64_emit32    # str x9, [sp, #8]
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0x910023E1; call a64_emit32    # add x1, sp, #8
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF9403288; call a64_emit32    # ldr x8, [x20, #0x60] (WaitForEvent)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lgot:
    mov edi, dword ptr [rbp - 40]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x794007E0; call a64_emit32    # ldrh w0, [sp, #2] (UnicodeChar)
    xor edi, edi; call a64_emit_cbnz_ph     # cbnz x0, .Ldone
    mov qword ptr [rbp - 48], rax
    mov edi, 0x794003E0; call a64_emit32    # ldrh w0, [sp, #0] (ScanCode)
    mov edi, 0xD370BC00; call a64_emit32    # lsl x0, x0, #16
    call a64_emit_b_ph
    mov qword ptr [rbp - 56], rax

    # .Lnone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_stall_helper(): __rt_uefi_stall(x0=ms) -> BootServices->Stall(ms * 1000)
a64_emit_uefi_stall_helper:
    push rbx
    push r12
    push r13
    push r14

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_STALL * 8], rax

    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph     # b.le .Lret
    mov r12, rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xD2807D09; call a64_emit32    # mov x9, #1000
    mov edi, 0x9B097C00; call a64_emit32    # mul x0, x0, x9
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov r13, rax
    mov edi, 0xF940312A; call a64_emit32    # ldr x10, [x9, #0x60] (BootServices)
    mov edi, 10; call a64_emit_cbz_ph       # cbz x10, .Ldone
    mov r14, rax
    mov edi, 0xF9407D48; call a64_emit32    # ldr x8, [x10, #0xF8] (Stall)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_uefi_reset_helper(): __rt_uefi_reset(x0=resetType) -> RuntimeServices->ResetSystem
a64_emit_uefi_reset_helper:
    push rbx
    push r12
    push r13

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_RESET * 8], rax

    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov r12, rax
    mov edi, 0xF9402D2A; call a64_emit32    # ldr x10, [x9, #0x58] (RuntimeServices)
    mov edi, 10; call a64_emit_cbz_ph       # cbz x10, .Ldone
    mov r13, rax
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xF9403548; call a64_emit32    # ldr x8, [x10, #0x68] (ResetSystem)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_uefi_guid_sp(rdi=q0, rsi=q1): stores 16-byte GUID at [sp+0..15] using x9, x10
a64_emit_uefi_guid_sp:
    push rsi
    mov rsi, rdi
    mov edi, 9; call a64_mov_imm64
    pop rsi
    mov edi, 10; call a64_mov_imm64
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0]
    mov edi, 0xF90007EA; jmp a64_emit32     # str x10, [sp, #8]

# a64_emit_uefi_fs_helper(): __rt_uefi_fs(x0=path, x1=out_opt, x2=op)
#   op 0: fileExists, op 1: fileSize, op 2: readFile -> str?, op 3: cmdline -> str
a64_emit_uefi_fs_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 192
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_FS * 8], rax

    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD11203FF; call a64_emit32    # sub sp, sp, #1152

    mov edi, 0xAA0203F3; call a64_emit32    # mov x19, x2 (op)
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (path)
    mov edi, 0xAA0103F5; call a64_emit32    # mov x21, x1 (out_opt)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xAA1603E0; call a64_emit32    # mov x0, x22
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF9404EE8; call a64_emit32    # ldr x8, [x23, #0x98] (HandleProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (li)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax

    # op == 3: cmdline() from LoadedImage->LoadOptions
    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne .Lopen_vol
    mov edi, 0xB9403139; call a64_emit32    # ldr w25, [x9, #48] (LoadOptionsSize)
    mov edi, 0xF9401D3A; call a64_emit32    # ldr x26, [x9, #56] (LoadOptions)
    mov edi, 0xD341FF39; call a64_emit32    # lsr x25, x25, #1 (nchars)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x91000721; call a64_emit32    # add x1, x25, #1
    mov edi, 0x910063E2; call a64_emit32    # add x2, sp, #24
    mov edi, 0xF94022E8; call a64_emit32    # ldr x8, [x23, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 64], rax
    mov edi, 0xF9400FE0; call a64_emit32    # ldr x0, [sp, #24]
    xor edi, edi; call a64_emit_cbz_ph; mov qword ptr [rbp - 72], rax
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0xD280000A; call a64_emit32    # mov x10, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB19015F; call a64_emit32    # cmp x10, x25
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x786A7B4B; call a64_emit32    # ldrh w11, [x26, x10, lsl #1]
    mov edi, 11; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 0x3800152B; call a64_emit32    # strb w11, [x9], #1
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x3900013F; call a64_emit32    # strb wzr, [x9]
    call a64_emit_b_ph; mov qword ptr [rbp - 160], rax # b .Lret

    # .Lopen_vol:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400D38; call a64_emit32    # ldr x24, [x9, #24] (DeviceHandle)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 80], rax
    mov rdi, 0x11D26459964E5B22             # SFS_GUID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xAA1803E0; call a64_emit32    # mov x0, x24
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x910063E2; call a64_emit32    # add x2, sp, #24
    mov edi, 0xF9404EE8; call a64_emit32    # ldr x8, [x23, #0x98] (HandleProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 88], rax
    mov edi, 0xF9400FE9; call a64_emit32    # ldr x9, [sp, #24] (sfs)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 96], rax
    mov edi, 0xF90013FF; call a64_emit32    # str xzr, [sp, #32]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xF9400528; call a64_emit32    # ldr x8, [x9, #8] (OpenVolume)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 104], rax
    mov edi, 0xF94013F8; call a64_emit32    # ldr x24, [sp, #32] (root)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 112], rax

    # Convert path (x20) -> UTF-16LE at [sp + 64], '/' -> '\'
    mov edi, 0x910103E9; call a64_emit32    # add x9, sp, #64
    mov edi, 0x9107F92A; call a64_emit32    # add x10, x9, #510
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x3840168B; call a64_emit32    # ldrb w11, [x20], #1
    mov edi, 11; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7100BD7F; call a64_emit32    # cmp w11, #47 ('/')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x52800B8B; call a64_emit32    # mov w11, #92 ('\')
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7800252B; call a64_emit32    # strh w11, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]

    # root->Open(root, &file, path16, READ=1, 0)
    mov edi, 0xF90017FF; call a64_emit32    # str xzr, [sp, #40]
    mov edi, 0xAA1803E0; call a64_emit32    # mov x0, x24
    mov edi, 0x9100A3E1; call a64_emit32    # add x1, sp, #40
    mov edi, 0x910103E2; call a64_emit32    # add x2, sp, #64
    mov edi, 0xD2800023; call a64_emit32    # mov x3, #1
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xF9400708; call a64_emit32    # ldr x8, [x24, #8] (Open)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 120], rax
    mov edi, 0xF94017F9; call a64_emit32    # ldr x25, [sp, #40] (file)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 128], rax

    # op == 0: fileExists -> close file & root, return 1
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov qword ptr [rbp - 168], rax

    # GetInfo(file, EFI_FILE_INFO_ID, &infoSz=512, sp+576)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, 0x11D26D3F09576E92             # EFI_FILE_INFO_ID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xD2804009; call a64_emit32    # mov x9, #512
    mov edi, 0xF9001BE9; call a64_emit32    # str x9, [sp, #48]
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x9100C3E2; call a64_emit32    # add x2, sp, #48
    mov edi, 0x910903E3; call a64_emit32    # add x3, sp, #576
    mov edi, 0xF9402328; call a64_emit32    # ldr x8, [x25, #0x40] (GetInfo)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 136], rax
    mov edi, 0xF94127FA; call a64_emit32    # ldr x26, [sp, #584] (FileSize)

    # op == 1: fileSize -> close file & root, return x26
    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26
    call a64_emit_b_ph; mov qword ptr [rbp - 176], rax

    # op == 2: AllocatePool(2, x26 + 1, sp+56) & file->Read
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9001FFF; call a64_emit32    # str xzr, [sp, #56]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x91000741; call a64_emit32    # add x1, x26, #1
    mov edi, 0x9100E3E2; call a64_emit32    # add x2, sp, #56
    mov edi, 0xF94022E8; call a64_emit32    # ldr x8, [x23, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 144], rax
    mov edi, 0xF9401FF6; call a64_emit32    # ldr x22, [sp, #56] (str_buf)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 152], rax
    mov edi, 0xF9001BFA; call a64_emit32    # str x26, [sp, #48]
    mov edi, 26; call a64_emit_cbz_ph; mov r14, rax # if fsize == 0 skip Read
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25 (file)
    mov edi, 0x9100C3E1; call a64_emit32    # add x1, sp, #48
    mov edi, 0xAA1603E2; call a64_emit32    # mov x2, x22
    mov edi, 0xF9401328; call a64_emit32    # ldr x8, [x25, #0x20] (Read)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbz_ph; mov r15, rax # cbz x0, .Lread_ok
    mov edi, 0xAA1603E0; call a64_emit32; mov edi, 0xF94026E8; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32 # FreePool
    call a64_emit_b_ph; mov r12, rax        # b .Lclose_both_fail

    # .Lread_ok:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xF9401BE9; call a64_emit32    # ldr x9, [sp, #48]
    mov edi, 0x38296ADF; call a64_emit32    # strb wzr, [x22, x9]
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF90002A9; call a64_emit32    # str x9, [x21, #0]
    mov edi, 0xF90006B6; call a64_emit32    # str x22, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    call a64_emit_b_ph; mov qword ptr [rbp - 184], rax

    # .Lclose_both_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 136]; call a64_patch_b19
    mov edi, dword ptr [rbp - 144]; call a64_patch_b19
    mov edi, dword ptr [rbp - 152]; call a64_patch_b19
    mov edi, r12d; call a64_patch_b26
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32

    # .Lclose_root_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, dword ptr [rbp - 128]; call a64_patch_b19
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32

    # .Lfail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];   call a64_patch_b19
    mov edi, dword ptr [rbp - 16];  call a64_patch_b19
    mov edi, dword ptr [rbp - 24];  call a64_patch_b19
    mov edi, dword ptr [rbp - 32];  call a64_patch_b19
    mov edi, dword ptr [rbp - 40];  call a64_patch_b19
    mov edi, dword ptr [rbp - 48];  call a64_patch_b19
    mov edi, dword ptr [rbp - 56];  call a64_patch_b19
    mov edi, dword ptr [rbp - 64];  call a64_patch_b19
    mov edi, dword ptr [rbp - 72];  call a64_patch_b19
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 88];  call a64_patch_b19
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; mov r14, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x9103FD00; call a64_emit32    # add x0, x8, #255 (always NUL)
    call a64_emit_b_ph; mov r15, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90002BF; call a64_emit32    # str xzr, [x21, #0]
    mov edi, 0xF90006BF; call a64_emit32    # str xzr, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21

    # .Lret:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 160]; call a64_patch_b26
    mov edi, dword ptr [rbp - 168]; call a64_patch_b26
    mov edi, dword ptr [rbp - 176]; call a64_patch_b26
    mov edi, dword ptr [rbp - 184]; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r14d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x911203FF; call a64_emit32    # add sp, sp, #1152
    mov edi, 0xA9446BF9; call a64_emit32    # ldp x25, x26, [sp, #64]
    mov edi, 0xA94363F7; call a64_emit32    # ldp x23, x24, [sp, #48]
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C57BFD; call a64_emit32    # ldp x29, x30, [sp], #80
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_boot_helper(): __rt_uefi_boot(x0=path, x1=cmdline) -> x0 = EFI_STATUS
a64_emit_uefi_boot_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 128
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_BOOT * 8], rax

    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD10A03FF; call a64_emit32    # sub sp, sp, #640

    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (path)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (cmdline)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # 1. HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, sp+16) -> DeviceHandle
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0x910043E2; call a64_emit32
    mov edi, 0xF9404EE8; call a64_emit32    # HandleProtocol
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 64], rax # -> .Ldone
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (li)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400D38; call a64_emit32    # ldr x24, [x9, #24] (DeviceHandle)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax

    # 2. HandleProtocol(DeviceHandle, DEVPATH_GUID, sp+24) -> baseDp
    mov rdi, 0x11D26D3F09576E91             # DEVPATH_GUID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0x910063E2; call a64_emit32
    mov edi, 0xF9404EE8; call a64_emit32    # HandleProtocol
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 72], rax
    mov edi, 0xF9400FF8; call a64_emit32    # ldr x24, [sp, #24] (baseDp)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # 3. Walk baseDp (x24) -> x26 = baseLen
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696B0A; call a64_emit32    # ldrb w10, [x24, x9]
    mov edi, 0x7101FD5F; call a64_emit32    # cmp w10, #0x7F
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x9100052B; call a64_emit32    # add x11, x9, #1
    mov edi, 0x386B6B0A; call a64_emit32    # ldrb w10, [x24, x11]
    mov edi, 0x7103FD5F; call a64_emit32    # cmp w10, #0xFF
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq .Ldp_found
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9100092B; call a64_emit32    # add x11, x9, #2
    mov edi, 0x786B6B0A; call a64_emit32    # ldrh w10, [x24, x11]
    mov edi, 0x7100115F; call a64_emit32    # cmp w10, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r15, rax # b.lo .Ldp_found
    mov edi, 0x8B0A0129; call a64_emit32    # add x9, x9, x10
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xAA0903FA; call a64_emit32    # mov x26, x9 (baseLen)

    # 4. Convert path (x19) -> UTF-16LE at [sp + 64], '/' -> '\', x21 = pathBytes (incl. NUL)
    mov edi, 0x910103E9; call a64_emit32    # add x9, sp, #64
    mov edi, 0xAA0903EC; call a64_emit32    # mov x12, x9 (start)
    mov edi, 0x9107F92A; call a64_emit32    # add x10, x9, #510
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x3840166B; call a64_emit32    # ldrb w11, [x19], #1
    mov edi, 11; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7100BD7F; call a64_emit32    # cmp w11, #47 ('/')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x52800B8B; call a64_emit32    # mov w11, #92 ('\')
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7800252B; call a64_emit32    # strh w11, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]
    mov edi, 0xCB0C0135; call a64_emit32    # sub x21, x9, x12
    mov edi, 0x91000AB5; call a64_emit32    # add x21, x21, #2 (pathBytes)

    # 5. AllocatePool(2, x26 + x21 + 8, sp+32) -> x25 = dpBuf
    mov edi, 0xF90013FF; call a64_emit32    # str xzr, [sp, #32]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x8B150341; call a64_emit32    # add x1, x26, x21
    mov edi, 0x91002021; call a64_emit32    # add x1, x1, #8
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xF94022E8; call a64_emit32    # AllocatePool
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 80], rax
    mov edi, 0xF94013F9; call a64_emit32    # ldr x25, [sp, #32] (dpBuf)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 56], rax

    # Copy baseDp + MEDIA_FILEPATH_DP + End node
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24
    mov edi, 0xAA1A03E2; call a64_emit32    # mov x2, x26
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x8B1A0329; call a64_emit32    # add x9, x25, x26
    mov edi, 0x5280008A; call a64_emit32    # mov w10, #4
    mov edi, 0x3900012A; call a64_emit32    # strb w10, [x9, #0]
    mov edi, 0x3900052A; call a64_emit32    # strb w10, [x9, #1]
    mov edi, 0x110012AA; call a64_emit32    # add w10, w21, #4
    mov edi, 0x7900052A; call a64_emit32    # strh w10, [x9, #2]
    mov edi, 0x91001120; call a64_emit32    # add x0, x9, #4
    mov edi, 0x910103E1; call a64_emit32    # add x1, sp, #64
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x91001129; call a64_emit32    # add x9, x9, #4
    mov edi, 0x8B150129; call a64_emit32    # add x9, x9, x21
    mov edi, 0x52800FEA; call a64_emit32    # mov w10, #0x7F
    mov edi, 0x3900012A; call a64_emit32    # strb w10, [x9, #0]
    mov edi, 0x52801FEA; call a64_emit32    # mov w10, #0xFF
    mov edi, 0x3900052A; call a64_emit32    # strb w10, [x9, #1]
    mov edi, 0x5280008A; call a64_emit32    # mov w10, #4
    mov edi, 0x7900052A; call a64_emit32    # strh w10, [x9, #2]

    # 6. LoadImage(0, ImageHandle, dpBuf, NULL, 0, sp+40) & FreePool(dpBuf)
    mov edi, 0xF90017FF; call a64_emit32    # str xzr, [sp, #40]
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22
    mov edi, 0xAA1903E2; call a64_emit32    # mov x2, x25
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0x9100A3E5; call a64_emit32    # add x5, sp, #40
    mov edi, 0xF94066E8; call a64_emit32    # ldr x8, [x23, #0xC8] (LoadImage)
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (status)
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0xF94026E8; call a64_emit32    # FreePool
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 26; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax

    # 7. Optional LoadOptions from cmdline (x20)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94017F9; call a64_emit32    # ldr x25, [sp, #40] (childHandle)
    mov edi, 0xD2800018; call a64_emit32    # mov x24, #0 (optBuf = NULL)
    mov edi, 20; call a64_emit_cbz_ph; mov qword ptr [rbp - 96], rax
    mov edi, 0x39400289; call a64_emit32    # ldrb w9, [x20]
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 104], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696A8A; call a64_emit32    # ldrb w10, [x20, x9]
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9100053A; call a64_emit32    # add x26, x9, #1
    mov edi, 0xD37FFB5A; call a64_emit32    # lsl x26, x26, #1 (cmdBytes)
    mov edi, 0xF9001BFF; call a64_emit32    # str xzr, [sp, #48]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0xAA1A03E1; call a64_emit32    # mov x1, x26
    mov edi, 0x9100C3E2; call a64_emit32    # add x2, sp, #48
    mov edi, 0xF94022E8; call a64_emit32    # AllocatePool
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 112], rax
    mov edi, 0xF9401BF8; call a64_emit32    # ldr x24, [sp, #48] (optBuf)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 120], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696A8A; call a64_emit32    # ldrb w10, [x20, x9]
    mov edi, 0x78297B0A; call a64_emit32    # strh w10, [x24, x9, lsl #1]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 10; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r12d; call a64_patch_b19
    mov rdi, 0x11D295625B1B31A1             # LOADED_IMAGE_GUID
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9001FFF; call a64_emit32    # str xzr, [sp, #56]
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25 (childHandle)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x9100E3E2; call a64_emit32    # add x2, sp, #56
    mov edi, 0xF9404EE8; call a64_emit32    # HandleProtocol
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xF9401FE9; call a64_emit32    # ldr x9, [sp, #56]
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0xB900313A; call a64_emit32    # str w26, [x9, #48] (LoadOptionsSize)
    mov edi, 0xF9001D38; call a64_emit32    # str x24, [x9, #56] (LoadOptions)

    # 8. StartImage(childHandle, NULL, NULL)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xF9406AE8; call a64_emit32    # ldr x8, [x23, #0xD0] (StartImage)
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (status)
    mov edi, 24; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA1803E0; call a64_emit32    # mov x0, x24
    mov edi, 0xF94026E8; call a64_emit32    # FreePool
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26
    call a64_emit_b_ph; mov r15, rax

    # .Lerr:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x910A03FF; call a64_emit32    # add sp, sp, #640
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_gop_helper(): __rt_uefi_gop(x0=op: 0=w, 1=h, 2=stride, 3=fmt, 4=fb, 5=size) -> x0
a64_emit_uefi_gop_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 128
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_GOP * 8], rax

    mov edi, 0xA9BE7BFD; call a64_emit32    # stp x29, x30, [sp, #-32]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (op)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9403108; call a64_emit32    # ldr x8, [x8, #0x60] (BootServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    mov rdi, 0x4A3823DC9042A9DE
    mov rsi, 0x6A5180D0DE7AFB96
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16] (gop = NULL)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF940A109; call a64_emit32    # ldr x9, [x8, #0x140] (LocateProtocol)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 24], rax
    mov edi, 0xF9400BE8; call a64_emit32    # ldr x8, [sp, #16] (gop)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400D09; call a64_emit32    # ldr x9, [x8, #0x18] (mode)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF940052A; call a64_emit32    # ldr x10, [x9, #0x08] (info)
    mov edi, 10; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # op 0..5 dispatch
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400540; call a64_emit32    # ldr w0, [x10, #4] (width)
    call a64_emit_b_ph; mov qword ptr [rbp - 56], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400940; call a64_emit32    # ldr w0, [x10, #8] (height)
    call a64_emit_b_ph; mov qword ptr [rbp - 64], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000A7F; call a64_emit32    # cmp x19, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9402140; call a64_emit32    # ldr w0, [x10, #0x20] (stride)
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400D40; call a64_emit32    # ldr w0, [x10, #0x0C] (pixelFormat)
    call a64_emit_b_ph; mov qword ptr [rbp - 80], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100127F; call a64_emit32    # cmp x19, #4
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF9400D20; call a64_emit32    # ldr x0, [x9, #0x18] (FrameBufferBase)
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF9401120; call a64_emit32    # ldr x0, [x9, #0x20] (FrameBufferSize)
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax

    # .Lfail: return -1 if op==3 else 0
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, dword ptr [rbp - 64]; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, dword ptr [rbp - 80]; call a64_patch_b26
    mov edi, dword ptr [rbp - 88]; call a64_patch_b26
    mov edi, dword ptr [rbp - 96]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C27BFD; call a64_emit32    # ldp x29, x30, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_blt_helper(): __rt_uefi_blt(x0=x, x1=y, x2=w, x3=h, x4=rgb)
a64_emit_uefi_blt_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_BLT * 8], rax

    mov edi, 0xA9BC7BFD; call a64_emit32    # stp x29, x30, [sp, #-64]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64

    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (x)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (y)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (w)
    mov edi, 0xAA0303F6; call a64_emit32    # mov x22, x3 (h)
    mov edi, 0xAA0403F7; call a64_emit32    # mov x23, x4 (rgb)

    # Bounds guards: x < 0, y < 0, w <= 0, h <= 0 -> return
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax   # b.lt done
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax  # b.lt done
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax  # b.le done
    mov edi, 0xF10002DF; call a64_emit32    # cmp x22, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 32], rax  # b.le done

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF9403108; call a64_emit32    # ldr x8, [x8, #0x60] (BootServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    mov rdi, 0x4A3823DC9042A9DE
    mov rsi, 0x6A5180D0DE7AFB96
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF940A109; call a64_emit32    # ldr x9, [x8, #0x140] (LocateProtocol)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE8; call a64_emit32    # ldr x8, [sp, #16] (gop)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 64], rax

    # Call gop->Blt(gop, &pixel, EfiBltVideoFill=0, 0, 0, x, y, w, h, 0)
    mov edi, 0x12005EE9; call a64_emit32    # and w9, w23, #0x00FFFFFF
    mov edi, 0xB9001BE9; call a64_emit32    # str w9, [sp, #24]
    mov edi, 0xF90003F6; call a64_emit32    # str x22, [sp, #0] (Height)
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8] (Delta=0)
    mov edi, 0xAA0803E0; call a64_emit32    # mov x0, x8 (gop)
    mov edi, 0x910063E1; call a64_emit32    # add x1, sp, #24 (&pixel)
    mov edi, 0xAA1F03E2; call a64_emit32    # mov x2, xzr (EfiBltVideoFill)
    mov edi, 0xAA1F03E3; call a64_emit32    # mov x3, xzr (SourceX)
    mov edi, 0xAA1F03E4; call a64_emit32    # mov x4, xzr (SourceY)
    mov edi, 0xAA1303E5; call a64_emit32    # mov x5, x19 (DestX)
    mov edi, 0xAA1403E6; call a64_emit32    # mov x6, x20 (DestY)
    mov edi, 0xAA1503E7; call a64_emit32    # mov x7, x21 (Width)
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #0x10] (gop->Blt)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9

    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C47BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_sys_helper(): __rt_uefi_sys(x0=arg0, x1=arg1, x2=op)
#   0=allocatePages, 1=freePages, 2=exitBootServices, 3=locateProtocol
a64_emit_uefi_sys_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 128
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_SYS * 8], rax

    mov edi, 0xA9BC7BFD; call a64_emit32    # stp x29, x30, [sp, #-64]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64

    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (arg0)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (arg1)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (op)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 0xF9400517; call a64_emit32    # ldr x23, [x8, #8] (SystemTable)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF94032F8; call a64_emit32    # ldr x24, [x23, #0x60] (BootServices)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    # op == 0: allocatePages(pages=x19) -> physAddr | 0
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax  # b.le zero
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0] (physAddr)
    mov edi, 0xAA1F03E0; call a64_emit32    # mov x0, xzr (AllocateAnyPages=0)
    mov edi, 0xD2800041; call a64_emit32    # mov x1, #2 (EfiLoaderData)
    mov edi, 0xAA1303E2; call a64_emit32    # mov x2, x19 (pages)
    mov edi, 0x910003E3; call a64_emit32    # mov x3, sp (&physAddr)
    mov edi, 0xF9401708; call a64_emit32    # ldr x8, [x24, #0x28] (AllocatePages)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0]
    call a64_emit_b_ph; mov qword ptr [rbp - 64], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: freePages(addr=x19, pages=x20) -> 0
    mov edi, 0xF10006BF; call a64_emit32    # cmp x21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 19; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 48], rax
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0xF9401B08; call a64_emit32    # ldr x8, [x24, #0x30] (FreePages)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax  # jump to zero
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: exitBootServices() -> EFI_STATUS
    mov edi, 0xF1000ABF; call a64_emit32    # cmp x21, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0] (mapSize=0)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8 (&mapKey)
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16 (&descSize)
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24 (&descVer)
    mov edi, 0xF9401F08; call a64_emit32    # ldr x8, [x24, #0x38] (GetMemoryMap)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xF94003F3; call a64_emit32    # ldr x19, [sp, #0]
    mov edi, 0x91400673; call a64_emit32    # add x19, x19, #4096
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiLoaderData)
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32 (&mapBuf)
    mov edi, 0xF9402308; call a64_emit32    # ldr x8, [x24, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 80], rax  # err -> done
    mov edi, 0xF94013F4; call a64_emit32    # ldr x20, [sp, #32] (mapBuf)
    mov edi, 0xD2800055; call a64_emit32    # mov x21, #2 (attempts)
    mov r13, qword ptr [rip + g_code_len]   # .Lebs_loop:
    mov edi, 0xF90003F3; call a64_emit32    # str x19, [sp, #0]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, 0xF9401F08; call a64_emit32    # ldr x8, [x24, #0x38] (GetMemoryMap)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 88], rax  # err -> done
    mov edi, 0xAA1603E0; call a64_emit32    # mov x0, x22 (ImageHandle)
    mov edi, 0xF94007E1; call a64_emit32    # ldr x1, [sp, #8] (mapKey)
    mov edi, 0xF9407708; call a64_emit32    # ldr x8, [x24, #0xE8] (ExitBootServices)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbz_ph; mov qword ptr [rbp - 96], rax   # ok -> done
    mov edi, 0xF10006B5; call a64_emit32    # subs x21, x21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, r14d; mov rsi, r13; call a64_patch_b19
    call a64_emit_b_ph; mov qword ptr [rbp - 104], rax                  # done with x0
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 3: locateProtocol(guidLo=x19, guidHi=x20) -> ptr | 0
    mov edi, 0xF90003F3; call a64_emit32    # str x19, [sp, #0]
    mov edi, 0xF90007F4; call a64_emit32    # str x20, [sp, #8]
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF940A308; call a64_emit32    # ldr x8, [x24, #0x140] (LocateProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE0; call a64_emit32    # ldr x0, [sp, #16]
    call a64_emit_b_ph; mov qword ptr [rbp - 112], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64];  call a64_patch_b26
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 88];  call a64_patch_b19
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b26
    mov edi, dword ptr [rbp - 112]; call a64_patch_b26
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C47BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_time_helper(): __rt_uefi_time(x0=field: 0=Y,1=Mo,2=D,3=H,4=Mi,5=S) -> x0
a64_emit_uefi_time_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_TIME * 8], rax

    mov edi, 0xA9BE7BFD; call a64_emit32    # stp x29, x30, [sp, #-32]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (field)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9402D08; call a64_emit32    # ldr x8, [x8, #0x58] (RuntimeServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp (&time)
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr (Capabilities=NULL)
    mov edi, 0xF9400D09; call a64_emit32    # ldr x9, [x8, #0x18] (GetTime)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 24], rax

    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x794003E0; call a64_emit32    # ldrh w0, [sp, #0] (Year)
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x39400BE0; call a64_emit32    # ldrb w0, [sp, #2] (Month)
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000A7F; call a64_emit32    # cmp x19, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x39400FE0; call a64_emit32    # ldrb w0, [sp, #3] (Day)
    call a64_emit_b_ph; mov qword ptr [rbp - 48], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x394013E0; call a64_emit32    # ldrb w0, [sp, #4] (Hour)
    call a64_emit_b_ph; mov qword ptr [rbp - 56], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100127F; call a64_emit32    # cmp x19, #4
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x394017E0; call a64_emit32    # ldrb w0, [sp, #5] (Minute)
    call a64_emit_b_ph; mov qword ptr [rbp - 64], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0x39401BE0; call a64_emit32    # ldrb w0, [sp, #6] (Second)
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, dword ptr [rbp - 64]; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C27BFD; call a64_emit32    # ldp x29, x30, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# On Darwin a write after peer shutdown must report EPIPE to the
# application. Apply SO_NOSIGPIPE to each connected descriptor in x0.
a64_emit_no_sigpipe:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov edi, 0xA9BF7FE0; call a64_emit32    # stp x0, xzr, [sp, #-16]!
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB9000BE9; call a64_emit32    # str w9, [sp, #8]
    mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 2; mov esi, 0x1022; call a64_mov_imm64
    mov edi, 0x910023E3; call a64_emit32    # add x3, sp, #8
    mov edi, 0xD2800084; call a64_emit32    # mov x4, #4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, 0xA8C17FE0; call a64_emit32    # ldp x0, xzr, [sp], #16
1:  ret

# a64_emit_net_helpers(): emits strEq and POSIX TCP/UDP network helpers on demand
a64_emit_net_helpers:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # --- HELPER_STR_EQ(x0=s1, x1=s2) -> x0=0/1 ---
    bt rbx, HELPER_MAP_SET;    jc 20f
    bt rbx, HELPER_MAP_GET;    jc 20f
    bt rbx, HELPER_MAP_REMOVE; jnc 21f
20: bts rbx, HELPER_STR_EQ
    mov qword ptr [rip + g_used_helpers], rbx
21: test rbx, HBIT_STR_EQ
    jz .Larh_p4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, rax                            # loop start
    mov edi, 0x38401402; call a64_emit32    # ldrb w2, [x0], #1
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 0x6B03005F; call a64_emit32    # cmp w2, w3
    mov edi, 1; call a64_emit_bcond_ph      # b.ne neq
    mov r14, rax
    mov edi, 2; call a64_emit_cbnz_ph       # cbnz x2, loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_p4:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_WAIT
    jz .Larh_poll_done
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_WAIT * 8], rax
    # Both arguments must fit a nonnegative signed int.
    mov edi, 0xAA010009; call a64_emit32    # orr x9, x0, x1
    mov edi, 0xD35FFD29; call a64_emit32    # lsr x9, x9, #31
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xB81E0FE0; call a64_emit32    # str w0, [sp, #-32]!
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB90007E9; call a64_emit32    # str w9, [sp, #4]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA0103E2; call a64_emit32    # mov x2, x1
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    # Linux ppoll takes a timespec in seconds and nanoseconds.
    mov edi, 0xD2807D09; call a64_emit32    # mov x9, #1000
    mov edi, 0x9AC9084A; call a64_emit32    # udiv x10, x2, x9
    mov edi, 0x9B09894B; call a64_emit32    # msub x11, x10, x9, x2
    mov edi, 0x9B097D6B; call a64_emit32    # mul x11, x11, x9
    mov edi, 0x9B097D6B; call a64_emit32    # mul x11, x11, x9
    mov edi, 0xA900AFEA; call a64_emit32    # stp x10, x11, [sp, #8]
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800104; call a64_emit32    # mov x4, #8
1:  mov edi, 73; mov esi, 230; call a64_emit_syscall_checked
    mov edi, 0x79400FE9; call a64_emit32    # ldrh w9, [sp, #6]
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0x721B013F; call a64_emit32    # tst w9, #0x20
    mov edi, 0x54000040; call a64_emit32    # b.eq done (no POLLNVAL)
    mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
.Larh_poll_done:
    test rbx, HBIT_NET_TCP_CONNECT | HBIT_NET_UDP_SENDTO
    jz 1f
    or rbx, HBIT_NET_PARSE_IPV4
1:  test rbx, HBIT_NET_PARSE_IPV4
    jz .Larh_net_tl
    # --- HELPER_NET_PARSE_IPV4(x0=cstr) -> x0=u32_net_order ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_PARSE_IPV4 * 8], rax
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0 (res)
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (cur)
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0 (shift)
    mov edi, 0xD2800145; call a64_emit32    # x5 = 10
    mov r13, qword ptr [rip + g_code_len]   # loop
    mov edi, 0x38401404; call a64_emit32    # ldrb w4, [x0], #1
    mov edi, 4; call a64_emit_cbz_ph        # cbz x4, done
    mov r14, rax
    mov edi, 0xF100B89F; call a64_emit32    # cmp x4, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph      # b.ne not_dot
    mov r15, rax
    mov edi, 0x92401C42; call a64_emit32    # and x2, x2, #0xFF
    mov edi, 0x9AC32042; call a64_emit32    # lsl x2, x2, x3
    mov edi, 0xAA020021; call a64_emit32    # orr x1, x1, x2
    mov edi, 0x91002063; call a64_emit32    # add x3, x3, #8
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD100C084; call a64_emit32    # sub x4, x4, #'0'
    mov edi, 0xF100249F; call a64_emit32    # cmp x4, #9
    mov edi, 8; call a64_emit_bcond_ph      # b.hi loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x9B051042; call a64_emit32    # madd x2, x2, x5, x4
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92401C42; call a64_emit32    # and x2, x2, #0xFF
    mov edi, 0x9AC32042; call a64_emit32    # lsl x2, x2, x3
    mov edi, 0xAA020020; call a64_emit32    # orr x0, x1, x2
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_net_tl:
    test rbx, HBIT_NET_TCP_LISTEN
    jz .Larh_net_ta
    # --- HELPER_NET_TCP_LISTEN(x0=port, x1=ip_net) -> x0=fd ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_LISTEN * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (port)
    mov edi, 0xAA0103F5; call a64_emit32    # mov x21, x1 (ip_net)
    mov edi, 0xD2800040; call a64_emit32    # x0 = AF_INET (2)
    mov edi, 0xD2800021; call a64_emit32    # x1 = SOCK_STREAM (1)
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 198; mov esi, 97; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err1
    mov r13, rax
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (fd)
    # setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4)
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xB90013E9; call a64_emit32    # str w9, [sp, #16]
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xD2800021; call a64_emit32    # SOL_SOCKET = 1
    mov edi, 0xD2800042; call a64_emit32    # SO_REUSEADDR = 2
    jmp 2f
1:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 0xD2800082; call a64_emit32    # SO_REUSEADDR = 4
2:  mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0xD2800084; call a64_emit32    # x4 = 4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    # Optional SO_REUSEPORT when bit 16 of port (x20) is set
    mov edi, 0xF270029F; call a64_emit32    # tst x20, #0x10000
    xor edi, edi; call a64_emit_bcond_ph    # b.eq skip_reuseport
    mov r15, rax
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xD2800021; call a64_emit32    # SOL_SOCKET = 1
    mov edi, 0xD28001E2; call a64_emit32    # SO_REUSEPORT = 15
    jmp 4f
3:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 0xD2804002; call a64_emit32    # SO_REUSEPORT = 0x200
4:  mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0xD2800084; call a64_emit32    # x4 = 4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, 4) once on listening socket
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    mov edi, 0xD28000C1; call a64_emit32    # x1 = 6 (IPPROTO_TCP)
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1 (TCP_NODELAY)
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0xD2800084; call a64_emit32    # x4 = 4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    # bind(fd, sp, 16)
    call a64_emit_pack_sa
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xD2800202; call a64_emit32    # x2 = 16
    mov edi, 200; mov esi, 104; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err_close
    mov r14, rax
    # listen(fd, 4096)
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD2820001; call a64_emit32    # x1 = 4096
    mov edi, 201; mov esi, 106; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err_close
    mov r15, rax
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    call a64_emit_b_ph
    push rax                                # ok jump
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = err
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32    # x0 = err
    pop rax
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_net_epi

.Larh_net_ta:
    test rbx, HBIT_NET_TCP_ACCEPT
    jz .Larh_net_tc
    # --- HELPER_NET_TCP_ACCEPT(x0=srv) -> x0=cli (inherits TCP_NODELAY from listener) ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_ACCEPT * 8], rax
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 202; mov esi, 30; call a64_emit_syscall_checked
    call a64_emit_no_sigpipe
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_net_tc:
    test rbx, HBIT_NET_TCP_CONNECT
    jz .Larh_net_sn
    # --- HELPER_NET_TCP_CONNECT(x0=ip_str, x1=port) -> x0=fd ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_CONNECT * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (port)
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (ip_net)
    mov edi, 0xD2800040; call a64_emit32    # AF_INET
    mov edi, 0xD2800021; call a64_emit32    # SOCK_STREAM
    mov edi, 0xD2800002; call a64_emit32
    mov edi, 198; mov esi, 97; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err1
    mov r13, rax
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    call a64_emit_pack_sa
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0xD2800202; call a64_emit32
    mov edi, 203; mov esi, 98; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err_close
    mov r14, rax
    mov edi, 0xD2800029; call a64_emit32
    mov edi, 0xB90013E9; call a64_emit32
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD28000C1; call a64_emit32    # IPPROTO_TCP
    mov edi, 0xD2800022; call a64_emit32    # TCP_NODELAY
    mov edi, 0x910043E3; call a64_emit32
    mov edi, 0xD2800084; call a64_emit32
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_no_sigpipe
    call a64_emit_b_ph
    mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = err
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_net_epi

.Larh_net_sn:
    test rbx, HBIT_NET_SEND
    jz .Larh_net_rv
    # --- HELPER_NET_SEND(x0=fd, x1=cstr) -> x0=sent ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_SEND * 8], rax
    # Compact prologue (no unused 32B scratch frame)
    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = ptr
    mov edi, 0xD2800016; call a64_emit32    # x22 = 0 (total)
    # 16-byte NEON strlen via HELPER_STR_LEN!
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (len)
    mov edi, 21; call a64_emit_cbz_ph       # if len == 0 -> ret 0
    mov r15, rax
    mov r13, qword ptr [rip + g_code_len]   # write loop
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    mov edi, 0xAA1403E1; call a64_emit32    # x1 = ptr
    mov edi, 0xAA1503E2; call a64_emit32    # x2 = rem
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # MSG_NOSIGNAL
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
1:  mov edi, 206; mov esi, 4; call a64_emit_syscall_checked  # sendto / write
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph     # b.le wr_err
    mov r14, rax
    mov edi, 0x8B0002D6; call a64_emit32    # add x22, x22, x0
    mov edi, 0xCB0002B5; call a64_emit32    # sub x21, x21, x0
    mov edi, 21; call a64_emit_cbz_ph       # fast exit when full write succeeded!
    push rax
    mov edi, 0x8B000294; call a64_emit32    # add x20, x20, x0
    mov edi, r13d; call a64_emit_b_to
    pop rax
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1603E0; call a64_emit32    # x0 = total
    call a64_emit_b_ph
    push rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 22; call a64_emit_cbz_ph       # if total == 0, keep err in x0
    mov r13, rax
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_net_rv:
    test rbx, HBIT_NET_RECV
    jz .Larh_net_cl
    # --- HELPER_NET_RECV(x0=fd, x1=maxBytes) -> x0=cstr (uses 64 KiB RW .bss ring, leaf+branchless) ---
    cmp qword ptr [rip + g_bss_size], 0x10000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x10000
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_RECV * 8], rax
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9015BF5; call a64_emit32    # stp x21, x22, [sp, #16]
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 0x9A89A034; call a64_emit32    # csel x20, x1, x9, ge
    mov edi, 9; mov esi, 65500; call a64_mov_imm64
    mov edi, 0xEB09029F; call a64_emit32    # cmp x20, x9
    mov edi, 0x9A89D294; call a64_emit32    # csel x20, x20, x9, le
    # adrp x21, bss_page (patched with PATCH_BSS)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000015; call a64_emit32
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF94002B6; call a64_emit32    # ldr x22, [x21] (cursor)
    mov edi, 0x8B1402C9; call a64_emit32    # add x9, x22, x20
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 10; mov esi, 65520; call a64_mov_imm64
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 0x9A9F92D6; call a64_emit32    # csel x22, x22, xzr, ls
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    mov edi, 0x8B1602A1; call a64_emit32    # add x1, x21, x22
    mov edi, 0x91004021; call a64_emit32    # add x1, x1, #16
    mov edi, 0xAA1403E2; call a64_emit32    # x2 = maxBytes
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FA000; call a64_emit32    # csel x0, x0, xzr, ge
    mov edi, 0x8B1602A9; call a64_emit32    # add x9, x21, x22
    mov edi, 0x91004129; call a64_emit32    # add x9, x9, #16 (buf)
    mov edi, 0x3820693F; call a64_emit32    # strb wzr, [x9, x0]
    mov edi, 0x8B0002CA; call a64_emit32    # add x10, x22, x0
    mov edi, 0x9100214A; call a64_emit32    # add x10, x10, #8
    mov edi, 0x927DF14A; call a64_emit32    # and x10, x10, #-8 (1-insn align!)
    mov edi, 0xF90002AA; call a64_emit32    # str x10, [x21]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xA9415BF5; call a64_emit32    # ldp x21, x22, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_net_cl:
    test rbx, HBIT_NET_CLOSE
    jz .Larh_net_ub
    # --- HELPER_NET_CLOSE(x0=fd) -> x0 ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_CLOSE * 8], rax
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_net_ub:
    test rbx, HBIT_NET_UDP_BIND
    jz .Larh_net_us
    # --- HELPER_NET_UDP_BIND(x0=port, x1=ip_net) -> x0=fd ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_BIND * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = port
    mov edi, 0xAA0103F5; call a64_emit32    # x21 = ip_net
    mov edi, 0xD2800040; call a64_emit32    # AF_INET (2)
    mov edi, 0xD2800041; call a64_emit32    # SOCK_DGRAM (2)
    mov edi, 0xD2800002; call a64_emit32    # 0
    mov edi, 198; mov esi, 97; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err1
    mov r13, rax
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xD2800029; call a64_emit32
    mov edi, 0xB90013E9; call a64_emit32
    mov edi, 0xAA1303E0; call a64_emit32
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xD2800021; call a64_emit32
    mov edi, 0xD2800042; call a64_emit32
    jmp 2f
1:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 0xD2800082; call a64_emit32
2:  mov edi, 0x910043E3; call a64_emit32
    mov edi, 0xD2800084; call a64_emit32
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    # Raise UDP SO_RCVBUF (2 MiB) & SO_SNDBUF (1 MiB) for burst HTTP/3 batch throughput
    mov edi, 9; mov esi, 2097152; call a64_mov_imm64
    mov edi, 0xB90013E9; call a64_emit32    # str w9, [sp, #16]
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xD2800021; call a64_emit32    # SOL_SOCKET = 1
    mov edi, 0xD2800102; call a64_emit32    # SO_RCVBUF = 8
    jmp 4f
3:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 2; mov esi, 0x1002; call a64_mov_imm64 # SO_RCVBUF = 0x1002
4:  mov edi, 0x910043E3; call a64_emit32
    mov edi, 0xD2800084; call a64_emit32
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, 9; mov esi, 1048576; call a64_mov_imm64
    mov edi, 0xB90013E9; call a64_emit32    # str w9, [sp, #16]
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 5f
    mov edi, 0xD2800021; call a64_emit32    # SOL_SOCKET = 1
    mov edi, 0xD28000E2; call a64_emit32    # SO_SNDBUF = 7
    jmp 6f
5:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 2; mov esi, 0x1001; call a64_mov_imm64 # SO_SNDBUF = 0x1001
6:  mov edi, 0x910043E3; call a64_emit32
    mov edi, 0xD2800084; call a64_emit32
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    call a64_emit_pack_sa
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0xD2800202; call a64_emit32
    mov edi, 200; mov esi, 104; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph     # b.lt err_close
    mov r14, rax
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_b_ph
    mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0003F6; call a64_emit32
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_net_epi

.Larh_net_us:
    test rbx, HBIT_NET_UDP_SENDTO
    jz .Larh_net_end
    # --- HELPER_NET_UDP_SENDTO(x0=fd, x1=ip_str, x2=port, x3=msg_str) -> x0=sent ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_SENDTO * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xAA0203F4; call a64_emit32    # x20 = port
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = msg_str
    mov edi, 0xAA0103E0; call a64_emit32    # x0 = ip_str
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = ip_net
    call a64_emit_pack_sa
    # x2 = strlen(x22)
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38626AC9; call a64_emit32    # ldrb w9, [x22, x2]
    mov edi, 9; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0x91000442; call a64_emit32    # add x2, x2, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # x0 = fd
    mov edi, 0xAA1603E1; call a64_emit32    # x1 = msg_str
    mov edi, 0xD2800003; call a64_emit32    # x3 = flags (0)
    mov edi, 0x910003E4; call a64_emit32    # x4 = sp (&sa)
    mov edi, 0xD2800205; call a64_emit32    # x5 = 16
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked
    call a64_emit_net_epi

.Larh_net_end:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_str_helpers(): emits zero-syscall UTF-8 string, parse, and toString helpers on demand
a64_emit_str_helpers:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # Transitive dependencies from extended helpers (g_used_helpers2)
    mov r13, qword ptr [rip + g_used_helpers2]
    test r13, HBIT2_FS_LIST_DIR
    jz 81f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
81: test r13, HBIT2_OS_MISC
    jz 82f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
82: test r13, HBIT2_OS_EXEC
    jz 83f
    bts rbx, HELPER_SB_APPEND
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
    bts rbx, HELPER_STR_ALLOC
83: test r13, HBIT2_STR_EXT
    jz 84f
    bts rbx, HELPER_STR_ALLOC
84: test r13, HBIT2_JSON_OP
    jz 85f
    bts rbx, HELPER_STR_ALLOC
85: test r13, HBIT2_REGEX_OP
    jz 86f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
86: test r13d, HBIT2_VEC_SORT
    jz 87f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
87:
    # Transitive deps for Map/Set, Vec<T>, StringBuilder, str.split/trim/replace/case, fs.readLine, and strings
    bt rbx, HELPER_MAP_SET; jnc 9f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
9:  bt rbx, HELPER_NET_SEND;    jc 90f
    bt rbx, HELPER_STR_TRIM;    jc 91f
    bt rbx, HELPER_STR_REPLACE; jc 91f
    bt rbx, HELPER_STR_CASE;    jnc 92f
91: bts rbx, HELPER_STR_ALLOC
90: bts rbx, HELPER_STR_LEN
92: bt rbx, HELPER_FS_READ_LINE; jnc 10f
    bts rbx, HELPER_SB_APPEND_BYTE
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
10: bt rbx, HELPER_STR_SPLIT; jnc 11f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
11: bt rbx, HELPER_SB_APPEND_INT; jnc 12f
    bts rbx, HELPER_VEC_GROW
12: bt rbx, HELPER_SB_APPEND; jnc 13f
    bts rbx, HELPER_VEC_GROW
13: bt rbx, HELPER_SB_APPEND_BYTE; jc 14f
    bt rbx, HELPER_VEC_PUSH;       jc 14f
    bt rbx, HELPER_VEC_CLONE;      jnc 15f
14: bts rbx, HELPER_VEC_GROW
15: bt rbx, HELPER_SB_TO_STR; jnc 16f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_GROW
16: bt rbx, HELPER_STR_CONCAT; jc 1f
    bt rbx, HELPER_STR_SLICE;  jc 1f
    bt rbx, HELPER_I64_TO_STR; jc 1f
    bt rbx, HELPER_U64_TO_STR; jc 1f
    bt rbx, HELPER_F64_TO_STR;   jc 1f
    bt rbx, HELPER_FS_READ_FILE; jc 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 2f
    bt rbx, HELPER_OS_ARG; jc 1f
    bt rbx, HELPER_OS_ENV; jc 1f
    jmp 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  bt rbx, HELPER_STR_SLICE;    jc 3f
    bt rbx, HELPER_STR_ENDS;     jc 3f
    bt rbx, HELPER_FS_WRITE_FILE;jnc 4f
3:  bts rbx, HELPER_STR_LEN
4:  mov qword ptr [rip + g_used_helpers], rbx

    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz .Lash_alloc
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_FREE
    mov qword ptr [rip + g_used_helpers], rbx

    # Pop slabs allocated since the mark. The first word of each Vec
    # header is its mapping size, the second links to the prior slab.
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SCOPE * 8], r13
    mov edi, 0xA94123EA; call a64_emit32    # ldp x10, x8, [sp, #16]
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    xor edi, edi; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF85F812A; call a64_emit32    # ldur x10, [x9, #-8]
    mov edi, 0xF900090A; call a64_emit32    # str x10, [x8, #16]
    mov edi, 0xA9BF7BE0; call a64_emit32    # stp x0, x30, [sp, #-16]!
    mov edi, 0xF81E0FE9; call a64_emit32    # str x9, [sp, #-32]!
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA8C17BE0; call a64_emit32    # ldp x0, x30, [sp], #16
    call a64_emit_b_ph
    mov rdi, rax; mov rsi, r13; call a64_patch_b26
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9402BE9; call a64_emit32    # ldp x9, x10, [sp]
    mov edi, 0xA9002909; call a64_emit32    # stp x9, x10, [x8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Lash_alloc:
    # HELPER_STR_ALLOC(x0=size). The first slab is the existing BSS
    # reservation. Extend with fresh slabs so escaping strings stay valid.
    bt rbx, HELPER_STR_ALLOC
    jnc .Lash_len
    bts rbx, HELPER_VEC_GROW
    bts qword ptr [rip + g_used_helpers], HELPER_VEC_GROW
    cmp qword ptr [rip + g_bss_size], 0x60000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, 0x91001C00; call a64_emit32    # add x0, x0, #7
    mov edi, 0xD28000E9; call a64_emit32    # mov x9, #7
    mov edi, 0x8A290000; call a64_emit32    # bic x0, x0, x9
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x5400004C; call a64_emit32    # b.gt valid
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    # Programs with sync.spawn share this arena. cg_check_str_loop already
    # excludes them from rewinds. Hold the lock at +24 through both claim
    # and refill so no two workers receive the same bytes. Only x8..x10
    # are scratch registers in HELPER_STR_ALLOC.
    test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz .Lash_claim
    mov edi, 0x91006108; call a64_emit32    # add x8, x8, #24
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0x880A7D09; call a64_emit32    # stxr w10, w9, [x8]
    mov edi, 10; call a64_emit_cbz_ph; mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD1006108; call a64_emit32    # sub x8, x8, #24
.Lash_claim:
    mov edi, 0xA9402909; call a64_emit32    # ldp x9, x10, [x8] (cursor, remaining)
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax
    mov edi, 0x91010109; call a64_emit32    # add x9, x8, #64
    mov edi, 10; mov esi, 0x50000 - 64; call a64_mov_imm64
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xEB00015F; call a64_emit32    # cmp x10, x0
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax # b.lo extend
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xCB00014A; call a64_emit32    # sub x10, x10, x0
    mov edi, 0x8B000120; call a64_emit32    # add x0, x9, x0
    mov edi, 0xA9002900; call a64_emit32    # stp x0, x10, [x8]
    test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz .Lash_claimed
    mov edi, 0x91006108; call a64_emit32    # add x8, x8, #24
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
.Lash_claimed:
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # The fast path clobbers x8..x10. Keep the same contract on refill.
    mov edi, 0xA9BF7BE0; call a64_emit32    # stp x0, x30, [sp, #-16]!
    mov edi, 0xA9BF0BE1; call a64_emit32    # stp x1, x2, [sp, #-16]!
    mov edi, 0xA9BF13E3; call a64_emit32    # stp x3, x4, [sp, #-16]!
    mov edi, 0xA9BF1BE5; call a64_emit32    # stp x5, x6, [sp, #-16]!
    mov edi, 0xA9BF23E7; call a64_emit32    # stp x7, x8, [sp, #-16]!
    mov edi, 0xA9BF33EB; call a64_emit32    # stp x11, x12, [sp, #-16]!
    mov edi, 0xA9BF3BED; call a64_emit32    # stp x13, x14, [sp, #-16]!
    mov edi, 0xA9BF43EF; call a64_emit32    # stp x15, x16, [sp, #-16]!
    mov edi, 0xA9BF7FF1; call a64_emit32    # stp x17, xzr, [sp, #-16]!
    mov edi, 0xA9BE7FFF; call a64_emit32    # stp xzr, xzr, [sp, #-32]!
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 1; mov esi, 65536 - 16; call a64_mov_imm64
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 0x9A812001; call a64_emit32    # csel x1, x0, x1, hs
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9400BEA; call a64_emit32    # ldr x10, [sp, #16]
    mov edi, 0xA8C27FE9; call a64_emit32    # ldp x9, xzr, [sp], #32
    mov edi, 0xA8C17FF1; call a64_emit32    # ldp x17, xzr, [sp], #16
    mov edi, 0xA8C143EF; call a64_emit32    # ldp x15, x16, [sp], #16
    mov edi, 0xA8C13BED; call a64_emit32    # ldp x13, x14, [sp], #16
    mov edi, 0xA8C133EB; call a64_emit32    # ldp x11, x12, [sp], #16
    mov edi, 0xA8C123E7; call a64_emit32    # ldp x7, x8, [sp], #16
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz 1f
    mov edi, 0xF9400901; call a64_emit32    # ldr x1, [x8, #16]
    mov edi, 0xF81F8121; call a64_emit32    # stur x1, [x9, #-8]
    mov edi, 0xF9000909; call a64_emit32    # str x9, [x8, #16]
1:
    mov edi, 0xA8C11BE5; call a64_emit32    # ldp x5, x6, [sp], #16
    mov edi, 0xA8C113E3; call a64_emit32    # ldp x3, x4, [sp], #16
    mov edi, 0xA8C10BE1; call a64_emit32    # ldp x1, x2, [sp], #16
    mov edi, 0xA8C17BE0; call a64_emit32    # ldp x0, x30, [sp], #16
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26

.Lash_len:
    # --- HELPER_STR_LEN(x0=s) -> x0=len (16-byte page-safe NEON + branchless first-NUL) ---
    bt rbx, HELPER_STR_LEN
    jnc .Lash_concat
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    # Scalar prologue until x1 is 16-byte aligned (guarantees 16B load never crosses page boundary)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF2400C3F; call a64_emit32    # tst x1, #15
    mov edi, 0; call a64_emit_bcond_ph; push rax # [1] b.eq neon_loop
    mov edi, 0x39400022; call a64_emit32    # ldrb w2, [x1]
    mov edi, 2; call a64_emit_cbz_ph; push rax # [2] cbz x2, done
    mov edi, 0x91000421; call a64_emit32    # add x1, x1, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # 16-byte aligned NEON loop
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8]; mov rsi, r13; call a64_patch_b19 # [1]
    mov edi, 0x3DC00020; call a64_emit32    # ldr q0, [x1]
    mov edi, 0x6E31A801; call a64_emit32    # uminv b1, v0.16b
    mov edi, 0x0E013C22; call a64_emit32    # umov w2, v1.b[0]
    mov edi, 2; call a64_emit_cbz_ph; mov r14, rax # cbz x2, found_nul
    mov edi, 0x91004021; call a64_emit32    # add x1, x1, #16
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # found_nul: branchless exact first-NUL byte offset via 4-bit nibble mask
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x4E209800; call a64_emit32    # cmeq v0.16b, v0.16b, #0
    mov edi, 0x0F0C8400; call a64_emit32    # shrn v0.8b, v0.8h, #4
    mov edi, 0x9E660002; call a64_emit32    # fmov x2, d0
    mov edi, 0xDAC00042; call a64_emit32    # rbit x2, x2
    mov edi, 0xDAC01042; call a64_emit32    # clz x2, x2
    mov edi, 0x8B420821; call a64_emit32    # add x1, x1, x2, lsr #2
    # done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    add rsp, 8                              # discard [1]
    mov edi, 0xCB000020; call a64_emit32    # sub x0, x1, x0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Lash_concat:
    # --- HELPER_STR_CONCAT(x0=s1, x1=s2) -> x0=new_str ---
    bt rbx, HELPER_STR_CONCAT
    jnc .Lash_slice
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s1
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = s2
    mov edi, 0xD2800015; call a64_emit32    # x21 = 0 (len1)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38756A69; call a64_emit32    # ldrb w9, [x19, x21]
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x910006B5; call a64_emit32    # add x21, x21, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800016; call a64_emit32    # x22 = 0 (len2)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38766A89; call a64_emit32    # ldrb w9, [x20, x22]
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x910006D6; call a64_emit32    # add x22, x22, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x8B1602A0; call a64_emit32    # add x0, x21, x22
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = dst cursor (x0 saved as return)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38401669; call a64_emit32    # ldrb w9, [x19], #1
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x38001429; call a64_emit32    # strb w9, [x1], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38401689; call a64_emit32    # ldrb w9, [x20], #1
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x38001429; call a64_emit32    # strb w9, [x1], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x3900003F; call a64_emit32    # strb wzr, [x1]
    call a64_emit_net_epi

.Lash_slice:
    # --- HELPER_STR_SLICE(x0=s, x1=start, x2=end) -> x0=str (or 0 with x1=bad_idx, x2=len) ---
    bt rbx, HELPER_STR_SLICE
    jnc .Lash_starts
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = start
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = end
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = len
    mov edi, 0xEB16029F; call a64_emit32    # cmp x20, x22 (start > len?)
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi bad_start
    mov edi, 0xEB1602BF; call a64_emit32    # cmp x21, x22 (end > len?)
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi bad_end
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21 (start > end?)
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi bad_start
    mov edi, 0xCB1402B5; call a64_emit32    # sub x21, x21, x20 (slice_len)
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x8B140261; call a64_emit32    # add x1, x19, x20 (src)
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (dst cursor)
    mov edi, 21; call a64_emit_cbz_ph; mov r15, rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38401429; call a64_emit32    # ldrb w9, [x1], #1
    mov edi, 0x38001449; call a64_emit32    # strb w9, [x2], #1
    mov edi, 0xF10006B5; call a64_emit32    # subs x21, x21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x3900005F; call a64_emit32    # strb wzr, [x2]
    call a64_emit_b_ph; mov r14, rax        # b done
    # bad_start
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19
    pop r15                                 # save bad_end
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20 (start)
    mov edi, 0xAA1603E2; call a64_emit32    # mov x2, x22 (len)
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; push rax
    # bad_end
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21 (end)
    mov edi, 0xAA1603E2; call a64_emit32    # mov x2, x22 (len)
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call a64_emit_net_epi

.Lash_starts:
    # --- HELPER_STR_STARTS(x0=s, x1=pfx) -> x0=0/1 ---
    bt rbx, HELPER_STR_STARTS
    jnc .Lash_ends
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_STARTS * 8], rax
    mov r13, rax
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 3; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x38401402; call a64_emit32    # ldrb w2, [x0], #1
    mov edi, 0x6B03005F; call a64_emit32    # cmp w2, w3
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Lash_ends:
    # --- HELPER_STR_ENDS(x0=s, x1=sfx) -> x0=0/1 ---
    bt rbx, HELPER_STR_ENDS
    jnc .Lash_indexof
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = sfx
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = len(s)
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = sfx
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xEB15001F; call a64_emit32    # cmp x0, x21 (len(sfx) > len(s)?)
    mov edi, 8; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0xCB0002B5; call a64_emit32    # sub x21, x21, x0
    mov edi, 0x8B150260; call a64_emit32    # add x0, x19, x21
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 3; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x38401402; call a64_emit32    # ldrb w2, [x0], #1
    mov edi, 0x6B03005F; call a64_emit32    # cmp w2, w3
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; push rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call a64_emit_net_epi

.Lash_indexof:
    # Emitted via a64_emit_simd_str (16-byte NEON SIMD indexOf + str_ext + O(n) MSB Radix Sort)

.Lash_i2s:
    # --- HELPER_I64_TO_STR(x0=val) -> x0=str ---
    bt rbx, HELPER_I64_TO_STR
    jnc .Lash_u2s
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = val
    mov edi, 0xD2800300; call a64_emit32    # mov x0, #24
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = buf base (return)
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = dst cursor
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax # b.ge pos
    mov edi, 0xD28005A2; call a64_emit32    # mov x2, #45 ('-')
    mov edi, 0x38001422; call a64_emit32    # strb w2, [x1], #1
    mov edi, 0xCB1303F3; call a64_emit32    # neg x19, x19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32 (rev scratch cursor)
    mov edi, 0xD2800146; call a64_emit32    # mov x6, #10
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9AC60A63; call a64_emit32    # udiv x3, x19, x6
    mov edi, 0x9B06CC64; call a64_emit32    # msub x4, x3, x6, x19
    mov edi, 0x9100C084; call a64_emit32    # add x4, x4, #'0'
    mov edi, 0x381FFC44; call a64_emit32    # strb w4, [x2, #-1]!
    mov edi, 0xAA0303F3; call a64_emit32    # mov x19, x3
    mov edi, 19; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910083E5; call a64_emit32    # add x5, sp, #32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB05005F; call a64_emit32    # cmp x2, x5
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x38401444; call a64_emit32    # ldrb w4, [x2], #1
    mov edi, 0x38001424; call a64_emit32    # strb w4, [x1], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x3900003F; call a64_emit32    # strb wzr, [x1]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_net_epi

.Lash_u2s:
    # --- HELPER_U64_TO_STR(x0=val) -> x0=str ---
    bt rbx, HELPER_U64_TO_STR
    jnc .Lash_f2s
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_U64_TO_STR * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = val
    mov edi, 0xD2800300; call a64_emit32    # mov x0, #24
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = buf base
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = dst cursor
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xD2800146; call a64_emit32    # mov x6, #10
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9AC60A63; call a64_emit32    # udiv x3, x19, x6
    mov edi, 0x9B06CC64; call a64_emit32    # msub x4, x3, x6, x19
    mov edi, 0x9100C084; call a64_emit32    # add x4, x4, #'0'
    mov edi, 0x381FFC44; call a64_emit32    # strb w4, [x2, #-1]!
    mov edi, 0xAA0303F3; call a64_emit32    # mov x19, x3
    mov edi, 19; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910083E5; call a64_emit32    # add x5, sp, #32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB05005F; call a64_emit32    # cmp x2, x5
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x38401444; call a64_emit32    # ldrb w4, [x2], #1
    mov edi, 0x38001424; call a64_emit32    # strb w4, [x1], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x3900003F; call a64_emit32    # strb wzr, [x1]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_net_epi

.Lash_f2s:
    # --- HELPER_F64_TO_STR(x0=f64_bits) -> x0=str ---
    bt rbx, HELPER_F64_TO_STR
    jnc .Lash_parse_int
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_F64_TO_STR * 8], rax
    call a64_emit_net_pro                   # saves x19..x22 + 32B scratch; add extra 64B -> 96B
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64 (96B total at sp)
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = f64_bits
    mov edi, 0xD2800600; call a64_emit32    # mov x0, #48
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = str base (return)
    mov edi, 0xAA0003E9; call a64_emit32    # x9 = dst cursor (matches .Larh_f64!)
    mov edi, 0xAA1303EA; call a64_emit32    # x10 = f64_bits
    mov edi, 0xD374FD41; call a64_emit32    # lsr x1, x10, #52
    mov edi, 0x92402821; call a64_emit32    # and x1, x1, #0x7FF
    mov edi, 0xF11FFC3F; call a64_emit32    # cmp x1, #0x7FF
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xD374CD42; call a64_emit32
    mov edi, 2; call a64_emit_cbz_ph; push rax
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x61; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100015F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 0x49; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x66; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x69; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x69; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x74; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x79; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov r13, rax
    pop r14
    pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD37FF942; call a64_emit32
    mov edi, 2; call a64_emit_cbnz_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100015F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov rsi, 0x7FFFFFFFFFFFFFFF; call a64_mov_imm64
    mov edi, 0x8A01014A; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9E670140; call a64_emit32
    mov edi, 0xD280000B; call a64_emit32
    mov edi, 0xD280000C; call a64_emit32
    mov edi, 1; mov rsi, 0x430C6BF526340000; call a64_mov_imm64
    mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov rsi, 0x3F1A36E2EB1C432D; call a64_mov_imm64
    mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280002C; call a64_emit32
    mov edi, 1; mov rsi, 0x4024000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 2; mov rsi, 0x3FF0000000000000; call a64_mov_imm64; mov edi, 0x9E670042; call a64_emit32
    mov edi, 3; mov rsi, 0x4202A05F20000000; call a64_mov_imm64; mov edi, 0x9E670063; call a64_emit32
    mov edi, 4; mov rsi, 0x3DDB7CDFD9D7BDBB; call a64_mov_imm64; mov edi, 0x9E670084; call a64_emit32
    push r13; push r14; push r15
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E632000; call a64_emit32
    mov edi, 4; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E631800; call a64_emit32
    mov edi, 0x9100296B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 4; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E611800; call a64_emit32
    mov edi, 0x9100056B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E642000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E630800; call a64_emit32
    mov edi, 0xD100296B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E622000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 0xD100056B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax
    mov edi, 0x9E78000D; call a64_emit32
    mov edi, 0x9E6201A1; call a64_emit32
    mov edi, 0x1E613800; call a64_emit32
    mov edi, 1; mov rsi, 0x412E848000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 1; mov rsi, 0x3FE0000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612800; call a64_emit32
    mov edi, 0x9E78000E; call a64_emit32
    mov edi, 1; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0xEB0101DF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax
    mov edi, 0xCB0101CE; call a64_emit32
    mov edi, 0x910005AD; call a64_emit32
    mov edi, 12; call a64_emit_cbz_ph; push rax
    mov edi, 0xF10029BF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax
    mov edi, 0xD280002D; call a64_emit32
    mov edi, 0xD280000E; call a64_emit32
    mov edi, 0x9100056B; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    push r13; push r14; push r15
    mov edi, 0xD280014F; call a64_emit32
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF09A3; call a64_emit32
    mov edi, 0x9B0FB464; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303ED; call a64_emit32
    mov edi, 13; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x384014A1; call a64_emit32
    mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 14; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x2E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0x91001925; call a64_emit32
    mov edi, 0xD28000C6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF09C3; call a64_emit32
    mov edi, 0x9B0FB864; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303EE; call a64_emit32
    mov edi, 0xF10004C6; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x91001929; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x385FF121; call a64_emit32
    mov edi, 0xF100C03F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xD1000529; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 12; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x65; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0xF100017F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0xCB0B03EB; call a64_emit32
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 0x2B; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax
    mov edi, 0xF100297F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF0963; call a64_emit32
    mov edi, 0x9B0FAC64; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303EB; call a64_emit32
    mov edi, 11; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x384014A1; call a64_emit32
    mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x3900013F; call a64_emit32    # strb wzr, [x9]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    call a64_emit_net_epi

.Lash_parse_int:
    # --- HELPER_STR_PARSE_INT(x0=s, x1=min, x2=max, x3=is_u, x4=out_res) -> x0=out_res ---
    bt rbx, HELPER_STR_PARSE_INT
    jnc .Lash_end
    lea rdi, [rip + .La64_spi_inv]; mov esi, 15; call a64_add_rodata; mov r14d, eax
    lea rdi, [rip + .La64_spi_ovf]; mov esi, 16; call a64_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_PARSE_INT * 8], rax
    sub rsp, 72
    # [rbp-48..-96] = pending b_inv/b_ovf patch offsets (below saved rbx..r15 at rbp-8..-40)
    mov edi, 0xD2800009; call a64_emit32    # x9 = 0 (neg)
    mov edi, 0x3940000A; call a64_emit32    # ldrb w10, [x0]
    mov edi, 0xF100B55F; call a64_emit32    # cmp x10, #45 ('-')
    mov edi, 1; call a64_emit_bcond_ph; push rax # b.ne chk_plus
    mov edi, 3; call a64_emit_cbnz_ph; mov qword ptr [rbp - 48], rax # inv1 (minus on unsigned)
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    call a64_emit_b_ph; push rax            # b after_sign
    # chk_plus:
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100AD5F; call a64_emit32    # cmp x10, #43 ('+')
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax
    # Must have at least 1 digit
    mov edi, 0x3940000A; call a64_emit32    # ldrb w10, [x0]
    mov edi, 0xD100C14A; call a64_emit32    # sub x10, x10, #'0'
    mov edi, 0xF100255F; call a64_emit32    # cmp x10, #9
    mov edi, 8; call a64_emit_bcond_ph; mov qword ptr [rbp - 56], rax # inv2
    mov edi, 0xD280000B; call a64_emit32    # x11 = 0 (acc)
    mov edi, 12; mov rsi, 1844674407370955161; call a64_mov_imm64 # x12 = u64.MAX / 10
    mov edi, 0xD280014D; call a64_emit32    # x13 = 10
    mov r13, qword ptr [rip + g_code_len]   # digit loop
    mov edi, 0x3940000A; call a64_emit32    # ldrb w10, [x0]
    mov edi, 10; call a64_emit_cbz_ph; push rax # cbz x10, done_digits
    mov edi, 0xD100C14A; call a64_emit32    # sub x10, x10, #'0'
    mov edi, 0xF100255F; call a64_emit32    # cmp x10, #9
    mov edi, 8; call a64_emit_bcond_ph; mov qword ptr [rbp - 64], rax # inv3
    mov edi, 0xEB0C017F; call a64_emit32    # cmp x11, x12
    mov edi, 8; call a64_emit_bcond_ph; mov qword ptr [rbp - 72], rax # ovf1
    mov edi, 0x9B0D7D6B; call a64_emit32    # mul x11, x11, x13
    mov edi, 0xAB0A016B; call a64_emit32    # adds x11, x11, x10
    mov edi, 2; call a64_emit_bcond_ph; mov qword ptr [rbp - 80], rax # ovf2 (b.cs)
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # done_digits:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 3; call a64_emit_cbnz_ph; push rax # is_u -> chk_pos
    mov edi, 9; call a64_emit_cbnz_ph; push rax # neg -> chk_neg
    # chk_pos (both signed non-neg and unsigned compare acc <= max):
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xEB02017F; call a64_emit32    # cmp x11, x2 (acc > max?)
    mov edi, 8; call a64_emit_bcond_ph; mov qword ptr [rbp - 88], rax # ovf3
    mov edi, 0xAA0B03E0; call a64_emit32    # mov x0, x11
    call a64_emit_b_ph; mov r13, rax        # b ok
    # chk_neg:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax
    mov edi, 0xCB0103EC; call a64_emit32    # neg x12, x1 (unsigned |min|)
    mov edi, 0xEB0C017F; call a64_emit32    # cmp x11, x12
    mov edi, 8; call a64_emit_bcond_ph; mov qword ptr [rbp - 96], rax # ovf4
    mov edi, 0xCB0B03E0; call a64_emit32    # neg x0, x11
    # ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xF900009F; call a64_emit32    # str xzr, [x4, #0]
    mov edi, 0xF9000480; call a64_emit32    # str x0, [x4, #8]
    mov edi, 0xAA0403E0; call a64_emit32    # mov x0, x4
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # err_inv:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000089; call a64_emit32    # str x9, [x4, #0]
    mov edi, 9; mov esi, r14d; call a64_emit_adr_rodata
    mov edi, 0xF9000489; call a64_emit32    # str x9, [x4, #8]
    mov edi, 0xAA0403E0; call a64_emit32    # mov x0, x4
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # err_ovf:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 96]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000089; call a64_emit32    # str x9, [x4, #0]
    mov edi, 9; mov esi, r15d; call a64_emit_adr_rodata
    mov edi, 0xF9000489; call a64_emit32    # str x9, [x4, #8]
    mov edi, 0xAA0403E0; call a64_emit32    # mov x0, x4
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    add rsp, 72

.Lash_end:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lafo_posix_fsos
    mov rdi, rbx
    mov rsi, r12
    call a64_win_emit_fs_os_helpers
    jmp .Lavh_grow
.Lafo_posix_fsos:
    # --- ARM64 "fs" & "os" Runtime Helpers (Linux ARM64 & macOS ARM64) ---
    # HELPER_FS_READ_FILE(x0=path, x1=out_res) -> x0=out_res (Result<str, i64>)
    bt rbx, HELPER_FS_READ_FILE
    jnc .Lafo_wf
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_FILE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0103F3; call a64_emit32    # x19 = out_res
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    # Linux: openat(-100, path, 0, 0)
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = path
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (O_RDONLY)
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    jmp 2f
1:  mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err_neg
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = fd
    # Single-syscall fstat (replaces 2x lseek AND avoids over-allocation / 2nd EOF read!):
    mov edi, 0xD10283FF; call a64_emit32    # sub sp, sp, #160
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = fd
    mov edi, 0x910003E1; call a64_emit32    # x1 = sp (&stat)
    mov edi, 80; mov esi, 339; call a64_emit_syscall_checked # Linux fstat(80) / macOS fstat64(339)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 31f
    mov edi, 0xB94013E9; call a64_emit32    # ldr w9, [sp, #16] (Linux st_mode)
    mov edi, 0xF9401BF5; call a64_emit32    # ldr x21, [sp, #48] (Linux st_size)
    jmp 32f
31: mov edi, 0x79400BE9; call a64_emit32    # ldrh w9, [sp, #4] (macOS st_mode)
    mov edi, 0xF94033F5; call a64_emit32    # ldr x21, [sp, #96] (macOS st_size)
32: mov edi, 0x910283FF; call a64_emit32    # add sp, sp, #160
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax # b.lt stat_fallback
    # Check regular file: (w9 & 0xF000) == 0x8000 (else pipe/procfs -> 4096 fallback)
    mov edi, 0x530C3D29; call a64_emit32    # lsr w9, w9, #12 (top 4 bits of mode)
    mov edi, 0x7100213F; call a64_emit32    # cmp w9, #8 (S_IFREG >> 12)
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax  # b.eq stat_ok
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 21; mov esi, 4096; call a64_mov_imm64    # x21 = 4096 fallback
    call a64_emit_b_ph; mov r13, rax                  # b do_alloc
    # stat_ok:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 9; mov esi, 0xFF00; call a64_mov_imm64
    mov edi, 0xEB0902BF; call a64_emit32    # cmp x21, #0xFF00
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax  # b.ls do_alloc
    mov edi, 0xAA1403E0; call a64_emit32    # close(fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0; mov rsi, -27; call a64_mov_imm64
    call a64_emit_b_ph; push rax            # [2] b err_neg
    # do_alloc:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = buf
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    mov r13, qword ptr [rip + g_code_len]   # read loop
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp] (total)
    mov edi, 0xEB15013F; call a64_emit32    # cmp x9, x21
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax  # b.hs read_done
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = fd
    mov edi, 0x8B0902C1; call a64_emit32    # add x1, x22, x9
    mov edi, 0xCB0902A2; call a64_emit32    # sub x2, x21, x9
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r15, rax # b.le read_done
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0x8B000129; call a64_emit32    # add x9, x9, x0
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp]
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # read_done:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0x38296ADF; call a64_emit32    # strb wzr, [x22, x9]
    mov edi, 0xAA1403E0; call a64_emit32    # close(fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF9000676; call a64_emit32    # str x22, [x19, #8]
    call a64_emit_b_ph; mov r13, rax        # b rf_ret
    # err_neg:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26  # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19  # [1]
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    # rf_ret:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    call a64_emit_net_epi

    # HELPER_FS_WRITE_FILE(x0=path, x1=data, x2=out_res) -> x0=out_res (Result<i64, i64>)
.Lafo_wf:
    bt rbx, HELPER_FS_WRITE_FILE
    jnc .Lafo_ex
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0203F3; call a64_emit32    # x19 = out_res
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = path
    mov edi, 0xAA0103F5; call a64_emit32    # x21 = data
    mov edi, 0xAA0103E0; call a64_emit32    # x0 = data
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = len
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    # Linux: openat(-100, path, 0x241, 0644)
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1403E1; call a64_emit32    # x1 = path
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 3; mov esi, 0644; call a64_mov_imm64
    jmp 2f
1:  mov edi, 0xAA1403E0; call a64_emit32    # x0 = path
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64
    mov edi, 2; mov esi, 0644; call a64_mov_imm64
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err_open
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = fd
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp] (written)
    mov r13, qword ptr [rip + g_code_len]   # write loop
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0xEB16013F; call a64_emit32    # cmp x9, x22
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax  # b.hs wr_ok
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = fd
    mov edi, 0x8B0902A1; call a64_emit32    # add x1, x21, x9
    mov edi, 0xCB0902C2; call a64_emit32    # sub x2, x22, x9
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt wr_err
    mov edi, 0xF94003E9; call a64_emit32
    mov edi, 0x8B000129; call a64_emit32
    mov edi, 0xF90003E9; call a64_emit32
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # wr_ok:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF9000676; call a64_emit32    # str x22, [x19, #8]
    call a64_emit_b_ph; mov r13, rax        # b wf_ret
    # wr_err:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90007E0; call a64_emit32    # str x0, [sp, #8]
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF94007E0; call a64_emit32    # ldr x0, [sp, #8]
    # err_open:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    # wf_ret:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # HELPER_FS_EXISTS(x0=path) -> x0=0/1
.Lafo_ex:
    bt rbx, HELPER_FS_EXISTS
    jnc .Lafo_rm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = path
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (F_OK)
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    jmp 2f
1:  mov edi, 0xD2800001; call a64_emit32    # x1 = 0
2:  mov edi, 48; mov esi, 33; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_FS_REMOVE(x0=path, x1=out_res) -> x0=out_res
.Lafo_rm:
    bt rbx, HELPER_FS_REMOVE
    jnc .Lafo_ac
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    mov edi, 0xAA0103E9; call a64_emit32    # x9 = out_res (preserved across syscall)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = path
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
1:  mov edi, 35; mov esi, 10; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax  # b.lt err
    mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900012A; call a64_emit32    # str x10, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_ARGC() -> x0=argc
.Lafo_ac:
    bt rbx, HELPER_OS_ARGC
    jnc .Lafo_ag
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF9400100; call a64_emit32    # ldr x0, [x8, #0]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_ARG(x0=index, x1=out_opt) -> x0=out_opt (str?)
.Lafo_ag:
    bt rbx, HELPER_OS_ARG
    jnc .Lafo_ev
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax  # b.lt none
    mov edi, 0xF9400109; call a64_emit32    # ldr x9, [x8, #0] (argc)
    mov edi, 0xEB09001F; call a64_emit32    # cmp x0, x9
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax  # b.ge none
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (argv)
    mov edi, 0xF8607929; call a64_emit32    # ldr x9, [x9, x0, lsl #3]
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900002A; call a64_emit32    # str x10, [x1, #0]
    mov edi, 0xF9000429; call a64_emit32    # str x9, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_ENV(x0=name, x1=out_opt) -> x0=out_opt (str?)
.Lafo_ev:
    bt rbx, HELPER_OS_ENV
    jnc .Lafo_nm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ENV * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF9400908; call a64_emit32    # ldr x8, [x8, #16] (envp)
    mov edi, 8; call a64_emit_cbz_ph; push rax # [1] cbz envp, none
    mov r13, qword ptr [rip + g_code_len]   # outer loop
    mov edi, 0xF9400109; call a64_emit32    # ldr x9, [x8] (entry)
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] cbz entry, none
    mov edi, 0xD280000A; call a64_emit32    # mov x10, #0 (idx)
    mov r14, qword ptr [rip + g_code_len]   # inner loop
    mov edi, 0x386A680B; call a64_emit32    # ldrb w11, [x0, x10]
    mov edi, 11; call a64_emit_cbz_ph; mov r15, rax   # cbz w11, chk_eq
    mov edi, 0x386A692C; call a64_emit32    # ldrb w12, [x9, x10]
    mov edi, 0x6B0C017F; call a64_emit32    # cmp w11, w12
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne next_ent
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    # chk_eq:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x386A692C; call a64_emit32    # ldrb w12, [x9, x10]
    mov edi, 0x7100F59F; call a64_emit32    # cmp w12, #61 ('=')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax  # b.ne next_ent
    mov edi, 0x8B0A0129; call a64_emit32    # add x9, x9, x10
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900002A; call a64_emit32    # str x10, [x1, #0]
    mov edi, 0xF9000429; call a64_emit32    # str x9, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # next_ent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91002108; call a64_emit32    # add x8, x8, #8
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # none:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_NOW_MS() -> x0=ms
.Lafo_nm:
    bt rbx, HELPER_OS_NOW_MS
    jnc .Lafo_ex2
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Lafo_nm_mac
    # Linux ARM64: clock_gettime(0, sp) (syscall 113)
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0 (CLOCK_REALTIME)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 113; mov esi, 116; call a64_emit_syscall
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp, #0] (tv_sec)
    mov edi, 0xF94007EA; call a64_emit32    # ldr x10, [sp, #8] (tv_nsec)
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 11; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9B0B7D29; call a64_emit32    # mul x9, x9, x11
    mov edi, 11; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0x9ACB094A; call a64_emit32    # udiv x10, x10, x11
    mov edi, 0x8B0A0120; call a64_emit32    # add x0, x9, x10
    mov edi, 0xD65F03C0; call a64_emit32    # ret
.Lafo_nm_mac:
    # Darwin gettimeofday writes a 64-bit tv_sec and 32-bit tv_usec.
    mov edi, 0xA9BF7FFF; call a64_emit32    # stp xzr, xzr, [sp, #-16]!
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 113; mov esi, 116; call a64_emit_syscall
    mov edi, 0xB9400BE1; call a64_emit32    # ldr w1, [sp, #8]
    mov edi, 0xF84107E0; call a64_emit32    # ldr x0, [sp], #16
    mov edi, 11; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9B0B7C09; call a64_emit32    # mul x9, x0, x11
    mov edi, 0x9ACB082A; call a64_emit32    # udiv x10, x1, x11
    mov edi, 0x8B0A0120; call a64_emit32    # add x0, x9, x10
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_EXIT(x0=code)
.Lafo_ex2:
    bt rbx, HELPER_OS_EXIT
    jnc .Lavh_grow
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXIT * 8], rax
    mov edi, 94; mov esi, 1; call a64_emit_syscall

    # --- Zero-Libc Heap, Vec<T>, StringBuilder, str.split, fs.readLine Helpers (ARM64) ---

    # HELPER_VEC_GROW(x0=&vec, x1=min_cap, x2=elem_size)
.Lavh_grow:
    bt rbx, HELPER_VEC_GROW
    jnc .Lavh_free
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_GROW * 8], rax
    mov edi, 0xF9400809; call a64_emit32    # ldr x9, [x0, #16] (cap)
    mov edi, 0xEB01013F; call a64_emit32    # cmp x9, x1
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.hs ret
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xA9BF63F7; call a64_emit32    # stp x23, x24, [sp, #-16]!
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (&vec)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (elem_size)
    # new_cap = max(old_cap * 2, min_cap, 1)
    mov edi, 0xD37FF929; call a64_emit32    # lsl x9, x9, #1
    mov edi, 0xEB01013F; call a64_emit32    # cmp x9, x1
    mov edi, 0x9A812129; call a64_emit32    # csel x9, x9, x1, hs
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Check high half and page-rounding overflow before allocating.
    mov edi, 0x9BD47D2A; call a64_emit32    # umulh x10, x9, x20
    mov edi, 0xB400004A; call a64_emit32    # cbz x10, +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov edi, 0x9B147D29; call a64_emit32    # mul x9, x9, x20
    mov esi, 4111
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 70f
    mov esi, 16399                          # 16 KiB hardware page alignment on Apple Silicon!
70: mov edi, 10; call a64_mov_imm64
    mov edi, 0xAB0A0129; call a64_emit32    # adds x9, x9, x10
    mov edi, 0x54000043; call a64_emit32    # b.cc +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov esi, 4095
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 71f
    mov esi, 16383
71: mov edi, 10; call a64_mov_imm64
    mov edi, 0x8A2A0136; call a64_emit32    # bic x22, x9, x10 (mapped_bytes)
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_grow_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_grow_win
    # Linux & macOS ARM64: reserve bss+0x61000 for 1-slot atomic Vec recycling cache
    cmp qword ptr [rip + g_bss_size], 0x62000
    jae 10f
    mov qword ptr [rip + g_bss_size], 0x62000
10: mov edi, 0xF9400269; call a64_emit32    # ldr x9, [x19, #0] (old_ptr)
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] cbz x9, try_vcache
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je .Lavh_grow_mremap
    # macOS ARM64: no mremap -> b.al do_mmap for [3], never-taken placeholders [4],[5]
    mov edi, 14; call a64_emit_bcond_ph; push rax # [3] b.al do_mmap (patched via b19)
    mov edi, 15; call a64_emit_bcond_ph; push rax # [4] b.nv (never taken, safe to patch)
    call a64_emit_b_ph; push rax            # [5] b mremap_done (unreachable, safe to patch)
    jmp .Lavh_grow_vcache_enter
.Lavh_grow_mremap:
    # Fast path 1: full buffer (old_ptr != 0 && old_len == old_cap) -> SYS_mremap(216) zero-copy!
    mov edi, 0xF940066A; call a64_emit32    # ldr x10, [x19, #8] (old_len)
    mov edi, 0xF9400A6B; call a64_emit32    # ldr x11, [x19, #16] (old_cap)
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne do_mmap
    mov edi, 0xD1004120; call a64_emit32    # sub x0, x9, #16 (old_raw)
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0] (old_mapped)
    mov edi, 0xAA1603E2; call a64_emit32    # mov x2, x22 (new_mapped)
    mov edi, 0xD2800023; call a64_emit32    # mov x3, #1 (MREMAP_MAYMOVE)
    mov edi, 0xD2801B08; call a64_emit32    # mov x8, #216 (SYS_mremap)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; push rax # [4] b.le do_mmap
    mov edi, 0xF9000016; call a64_emit32    # str x22, [x0, #0]
    mov edi, 0x91004017; call a64_emit32    # add x23, x0, #16 (new_ptr)
    call a64_emit_b_ph; push rax            # [5] b mremap_done
.Lavh_grow_vcache_enter:
    # Fast path 2: old_ptr == 0 -> check 1-slot atomic recycled mapping cache at bss+0x61000
    mov r14, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r14; call a64_patch_b19 # [2] try_vcache
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]   # lock spin
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [6] acquired
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6] acquired
    mov edi, 0xF9400500; call a64_emit32    # ldr x0, [x8, #8] (cached_ptr)
    mov edi, 0; call a64_emit_cbz_ph; push rax # [7] miss
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16] (cached_sz)
    mov edi, 0xEB16013F; call a64_emit32    # cmp x9, x22
    mov edi, 3; call a64_emit_bcond_ph; push rax # [8] b.lo miss
    # For scalar Vec (elem_size <= 8), accept any cached_sz >= x22 (no zero-fill needed!)
    # For Map/struct (elem_size > 8), keep 4x cap so we don't zero-fill huge buffers.
    mov edi, 0xF100229F; call a64_emit32    # cmp x20, #8
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax # b.ls accept_any
    mov edi, 0xEB16093F; call a64_emit32    # cmp x9, x22, lsl #2
    mov edi, 8; call a64_emit_bcond_ph; push rax # [9] b.hi miss
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Hit! Claim slot, unlock, update x22 = cached_sz
    # Fast path: elem_size <= 8 (Vec<scalar> / StringBuilder) -> zero only byte 0!
    mov edi, 0xF900051F; call a64_emit32    # str xzr, [x8, #8]
    mov edi, 0xF900091F; call a64_emit32    # str xzr, [x8, #16]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov edi, 0xAA0903F6; call a64_emit32    # mov x22, x9
    mov edi, 0xF100229F; call a64_emit32    # cmp x20, #8
    mov edi, 8; call a64_emit_bcond_ph; mov r15, rax # b.hi full_zero
    mov edi, 0x3900401F; call a64_emit32    # strb wzr, [x0, #16]
    call a64_emit_b_ph; mov r14, rax        # b zero_done
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # full_zero:
    mov edi, 0x91004009; call a64_emit32    # add x9, x0, #16
    mov edi, 0x8B16000A; call a64_emit32    # add x10, x0, x22
    push r14
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xA8817D3F; call a64_emit32    # stp xzr, xzr, [x9], #16
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    pop r14
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # zero_done:
    call a64_emit_b_ph; push rax            # [10] b have_buf
    # miss: unlock and fall through to mmap
    mov r14, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r14; call a64_patch_b19 # [9]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r14; call a64_patch_b19 # [8]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r14; call a64_patch_b19 # [7]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov r14, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 40]; mov rsi, r14; call a64_patch_b19 # [4]
    mov rdi, qword ptr [rsp + 48]; mov rsi, r14; call a64_patch_b19 # [3]
    # Save [5] (mremap_done) and [10] (have_buf) across mmap
    pop r15                                 # [10] have_buf
    add rsp, 24                             # discard [9],[8],[7]
    pop r14                                 # [5] mremap_done
    add rsp, 24                             # discard [4],[3],[2]
    push r14                                # [A] mremap_done
    push r15                                # [B] have_buf
.Lavh_grow_mmap:
    # mmap(NULL, x22, 3, MAP_ANON, -1, 0)
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0
    mov edi, 0xAA1603E1; call a64_emit32    # x1 = mapped_bytes
    mov edi, 0xD2800062; call a64_emit32    # x2 = 3 (PROT_RW)
    mov esi, 0x22
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov esi, 0x1002
1:  mov edi, 3; call a64_mov_imm64          # x3 = MAP_PRIVATE | MAP_ANON
    mov edi, 0x92800004; call a64_emit32    # x4 = -1
    mov edi, 0xD2800005; call a64_emit32    # x5 = 0
    mov edi, 222; mov esi, 197; call a64_emit_syscall_checked
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 15f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne .Lavh_grow_have_buf
15: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [B] have_buf
    jmp .Lavh_grow_have_buf
.Lavh_grow_win:
    # Windows ARM64: VirtualAlloc(NULL, x22, MEM_COMMIT|MEM_RESERVE=0x3000, PAGE_READWRITE=4)
    mov edi, 0xD2800000; call a64_emit32    # x0 = NULL
    mov edi, 0xAA1603E1; call a64_emit32    # x1 = mapped_bytes
    mov edi, 0xD2860002; call a64_emit32    # x2 = 0x3000
    mov edi, 0xD2800083; call a64_emit32    # x3 = 4
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    jmp .Lavh_grow_have_buf
.Lavh_grow_uefi:
    # UEFI AArch64: BootServices->AllocatePool(EfiLoaderData=2, mapped_bytes, &buf) + zero-fill
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, r13d; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 0xF9403138; call a64_emit32    # ldr x24, [x9, #0x60] (BootServices)
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiLoaderData)
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22 (mapped_bytes)
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp (&new_raw)
    mov edi, 0xF9402308; call a64_emit32    # ldr x8, [x24, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xB4000040; call a64_emit32    # cbz x0, +8 (EFI_SUCCESS)
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp] (new_raw)
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0x8B16000A; call a64_emit32    # add x10, x0, x22
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF800853F; call a64_emit32    # str xzr, [x9], #8
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph      # b.lo zero_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
.Lavh_grow_have_buf:
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x5400004C; call a64_emit32    # b.gt +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov edi, 0xF9000016; call a64_emit32    # str x22, [x0, #0]
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    mov edi, 0x91004017; call a64_emit32    # add x23, x0, #16 (new_ptr)
    # Copy old buffer & munmap/FreePool if old_ptr != 0
    mov edi, 0xF9400275; call a64_emit32    # ldr x21, [x19, #0] (old_ptr)
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF9400662; call a64_emit32    # ldr x2, [x19, #8] (old_len)
    mov edi, 0x9B147C42; call a64_emit32    # mul x2, x2, x20 (copy_bytes)
    mov edi, 0xAA1703E0; call a64_emit32    # mov x0, x23 (dst)
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21 (src)
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xD10042A0; call a64_emit32    # sub x0, x21, #16 (old_raw)
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_grow_free_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_grow_free_win
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0] (old_mapped)
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    jmp .Lavh_grow_free_done
.Lavh_grow_free_win:
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2900002; call a64_emit32    # x2 = 0x8000 (MEM_RELEASE)
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    jmp .Lavh_grow_free_done
.Lavh_grow_free_uefi:
    mov edi, 0xF9402708; call a64_emit32    # ldr x8, [x24, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
.Lavh_grow_free_done:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 16f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 11f
16: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [A] mremap_done
11: # actual_cap = (mapped_bytes - 16) / elem_size
    mov edi, 0xD10042C9; call a64_emit32    # sub x9, x22, #16
    mov edi, 0x9AD40929; call a64_emit32    # udiv x9, x9, x20
    mov edi, 0xF9000277; call a64_emit32    # str x23, [x19, #0]
    mov edi, 0xF9000A69; call a64_emit32    # str x9, [x19, #16]
    mov edi, 0xA8C163F7; call a64_emit32    # ldp x23, x24, [sp], #16
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_VEC_FREE(x0=&vec)
.Lavh_free:
    bt rbx, HELPER_VEC_FREE
    jnc .Lavh_push
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_FREE * 8], rax
    mov edi, 0xF9400009; call a64_emit32    # ldr x9, [x0, #0] (ptr)
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF900001F; call a64_emit32    # str xzr, [x0, #0]
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    mov edi, 0xF900081F; call a64_emit32    # str xzr, [x0, #16]
    mov edi, 0xD1004120; call a64_emit32    # sub x0, x9, #16
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_free_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_free_win
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0]
    # Linux & macOS ARM64: stash <= 256 KiB mapping in 1-slot atomic BSS cache at bss+0x61000
    cmp qword ptr [rip + g_bss_size], 0x62000
    jae 12f
    mov qword ptr [rip + g_bss_size], 0x62000
12: mov edi, 9; mov esi, 4194304; call a64_mov_imm64
    mov edi, 0xEB09003F; call a64_emit32    # cmp x1, #4194304 (4 MiB 1-slot cache)
    mov edi, 8; call a64_emit_bcond_ph; push rax # [1] b.hi munmap
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [2] acquired
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2] acquired
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 9; call a64_emit_cbnz_ph; push rax # [3] full -> unlock & munmap
    mov edi, 0xF9000500; call a64_emit32    # str x0, [x8, #8]
    mov edi, 0xF9000901; call a64_emit32    # str x1, [x8, #16]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    call a64_emit_b_ph; push rax            # [4] b free_done
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [4]
    add rsp, 16                             # discard [3],[1]
    jmp .Lavh_free_done
.Lavh_free_win:
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2900002; call a64_emit32    # x2 = 0x8000
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    jmp .Lavh_free_done
.Lavh_free_uefi:
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, r14d; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 0xF940312A; call a64_emit32    # ldr x10, [x9, #0x60] (BootServices)
    mov edi, 0xF9402548; call a64_emit32    # ldr x8, [x10, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
.Lavh_free_done:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_VEC_PUSH(x0=&vec, x1=val, x2=elem_size)
.Lavh_push:
    bt rbx, HELPER_VEC_PUSH
    jnc .Lavh_pop
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_PUSH * 8], rax
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0xF940080A; call a64_emit32    # ldr x10, [x0, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo store
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2
    mov edi, 0x91000521; call a64_emit32    # add x1, x9, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8]
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000B; call a64_emit32    # ldr x11, [x0, #0] (ptr)
    mov edi, 0x9B027D2A; call a64_emit32    # mul x10, x9, x2 (byte_off)
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8
    mov edi, 0; call a64_emit_bcond_ph; push rax # [1] s8
    mov edi, 0xF100105F; call a64_emit32    # cmp x2, #4
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2] s4
    mov edi, 0xF100085F; call a64_emit32    # cmp x2, #2
    mov edi, 0; call a64_emit_bcond_ph; push rax # [3] s2
    mov edi, 0x382A6961; call a64_emit32    # strb w1, [x11, x10]
    call a64_emit_b_ph; push rax            # [4] done
    pop r15; pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0x782A6961; call a64_emit32    # strh w1, [x11, x10]
    call a64_emit_b_ph; push rax            # [5] done
    pop r14; pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xB82A6961; call a64_emit32    # str w1, [x11, x10]
    call a64_emit_b_ph; mov r13, rax        # [6] done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xF82A6961; call a64_emit32    # str x1, [x11, x10]
    # All store widths join at the length increment. a64_patch_b26 clobbers rax.
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_VEC_POP(x0=&vec, x1=&out_opt, x2=elem_ty) -> x0=&out_opt
.Lavh_pop:
    bt rbx, HELPER_VEC_POP
    jnc .Lavh_sba
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_POP * 8], rax
    mov edi, 0xF940040A; call a64_emit32    # ldr x10, [x0, #8] (len)
    mov edi, 10; call a64_emit_cbz_ph; push rax # [1] none
    mov edi, 0xD100054A; call a64_emit32    # sub x10, x10, #1
    mov edi, 0xF900040A; call a64_emit32    # str x10, [x0, #8]
    mov edi, 0xF9400009; call a64_emit32    # ldr x9, [x0, #0] (ptr)
    # Branch on elem_ty in x2
    mov edi, 0xF100145F; call a64_emit32    # cmp x2, #5 (TY_I8)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2]
    mov edi, 0xF100185F; call a64_emit32    # cmp x2, #6 (TY_I16)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [3]
    mov edi, 0xF1001C5F; call a64_emit32    # cmp x2, #7 (TY_I32)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [4]
    mov edi, 0xF100085F; call a64_emit32    # cmp x2, #2 (TY_BOOL)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [5]
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8 (TY_U8)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [6]
    mov edi, 0xF100245F; call a64_emit32    # cmp x2, #9 (TY_U16)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7]
    mov edi, 0xF100285F; call a64_emit32    # cmp x2, #10 (TY_U32)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [8]
    mov edi, 0xF100305F; call a64_emit32    # cmp x2, #12 (TY_F32)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [9]
    # 64-bit load
    mov edi, 0xF86A7923; call a64_emit32    # ldr x3, [x9, x10, lsl #3]
    call a64_emit_b_ph; push rax            # [10] some
    # u32/f32
    pop r15
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [8]
    mov edi, 0xB86A7923; call a64_emit32    # ldr w3, [x9, x10, lsl #2]
    call a64_emit_b_ph; push rax            # [s1]
    # u16
    pop r14
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [7]
    mov edi, 0x786A7923; call a64_emit32    # ldrh w3, [x9, x10, lsl #1]
    call a64_emit_b_ph; push rax            # [s2]
    # u8/bool
    pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 0x386A6923; call a64_emit32    # ldrb w3, [x9, x10]
    call a64_emit_b_ph; push rax            # [s3]
    # i32
    pop rdx; push r15; push r14; push r13; push rdx
    mov rax, qword ptr [rsp + 32]           # [4]
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB8AA7923; call a64_emit32    # ldrsw x3, [x9, x10, lsl #2]
    call a64_emit_b_ph; push rax            # [s4]
    # i16
    mov rax, qword ptr [rsp + 48]           # [3]
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x78AA7923; call a64_emit32    # ldrsh x3, [x9, x10, lsl #1]
    call a64_emit_b_ph; push rax            # [s5]
    # i8
    mov rax, qword ptr [rsp + 64]           # [2]
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x38AA6923; call a64_emit32    # ldrsb x3, [x9, x10]
    # some:
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s5]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s4]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s3]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s2]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s1]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [10]
    add rsp, 24                             # discard [4],[3],[2]
    mov edi, 0xD2800024; call a64_emit32    # mov x4, #1
    mov edi, 0xF9000024; call a64_emit32    # str x4, [x1, #0]
    mov edi, 0xF9000423; call a64_emit32    # str x3, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # none:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_SB_APPEND(x0=&sb, x1=s) - fast zero-spill path when cap suffices
.Lavh_sba:
    bt rbx, HELPER_SB_APPEND
    jnc .Lavh_sbb
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    # Inline strlen(x1) into x11
    mov edi, 0xD280000B; call a64_emit32    # mov x11, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x386B682C; call a64_emit32    # ldrb w12, [x1, x11]
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x9100056B; call a64_emit32    # add x11, x11, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 11; call a64_emit_cbnz_ph; push rax
    mov edi, 0xD65F03C0; call a64_emit32    # empty string: ret
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0x8B0B012A; call a64_emit32    # add x10, x9, x11
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1 (need)
    mov edi, 0xF940080C; call a64_emit32    # ldr x12, [x0, #16] (cap)
    mov edi, 0xEB0C015F; call a64_emit32    # cmp x10, x12
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls copy
    # Slow grow path
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = s
    mov edi, 0xAA0B03F5; call a64_emit32    # x21 = slen
    mov edi, 0xAA0A03E1; call a64_emit32    # x1 = need
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 0xAA1503EB; call a64_emit32    # x11 = slen
    mov edi, 0xF9400409; call a64_emit32    # x9 = len
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    # Fast copy: x0=&sb, x1=s, x9=len, x11=slen
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000C; call a64_emit32    # ldr x12, [x0, #0] (data)
    mov edi, 0x8B09018C; call a64_emit32    # add x12, x12, x9 (dst)
    mov edi, 0x8B0B0129; call a64_emit32    # add x9, x9, x11 (new len)
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x3840142D; call a64_emit32    # ldrb w13, [x1], #1
    mov edi, 0x3800158D; call a64_emit32    # strb w13, [x12], #1
    mov edi, 0xF100056B; call a64_emit32    # subs x11, x11, #1
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0x3900019F; call a64_emit32    # strb wzr, [x12]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_SB_APPEND_BYTE(x0=&sb, x1=u8)
.Lavh_sbb:
    bt rbx, HELPER_SB_APPEND_BYTE
    jnc .Lavh_sbi
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_BYTE * 8], rax
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8]
    mov edi, 0x9100092A; call a64_emit32    # add x10, x9, #2
    mov edi, 0xF940080B; call a64_emit32    # ldr x11, [x0, #16]
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls store
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = b
    mov edi, 0xAA0A03E1; call a64_emit32    # x1 = need
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 0xF9400409; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000B; call a64_emit32    # ldr x11, [x0, #0]
    mov edi, 0x8B09016B; call a64_emit32    # add x11, x11, x9
    mov edi, 0x39000161; call a64_emit32    # strb w1, [x11, #0]
    mov edi, 0x3900057F; call a64_emit32    # strb wzr, [x11, #1]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_SB_APPEND_INT(x0=&sb, x1=i64) - zero-alloc direct formatter with div-free 0..255 fast path
.Lavh_sbi:
    bt rbx, HELPER_SB_APPEND_INT
    jnc .Lavh_sbt
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_INT * 8], rax
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0x9100612A; call a64_emit32    # add x10, x9, #24 (need)
    mov edi, 0xF940080B; call a64_emit32    # ldr x11, [x0, #16] (cap)
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls fast
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = n
    mov edi, 0xAA0A03E1; call a64_emit32    # x1 = need
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 0xF9400409; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000A; call a64_emit32    # ldr x10, [x0, #0] (data)
    mov edi, 0x8B09014B; call a64_emit32    # add x11, x10, x9 (dst)
    # Fast div-free path for 0 <= n <= 255
    mov edi, 0xF103FC3F; call a64_emit32    # cmp x1, #255
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi general (unsigned -> rejects <0 and >255!)
    mov edi, 0xF100283F; call a64_emit32    # cmp x1, #10
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ge10
    # 0..9 (1 digit)
    mov edi, 0x1100C02C; call a64_emit32    # add w12, w1, #'0'
    mov edi, 0x3900016C; call a64_emit32    # strb w12, [x11, #0]
    mov edi, 0x3900057F; call a64_emit32    # strb wzr, [x11, #1]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # ge10:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF101903F; call a64_emit32    # cmp x1, #100
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ge100
    # 10..99 (2 digits: tens = (n * 205) >> 11)
    mov edi, 0xD28019AC; call a64_emit32    # mov x12, #205
    mov edi, 0x9B0C7C2D; call a64_emit32    # mul x13, x1, x12
    mov edi, 0xD34BFDAD; call a64_emit32    # lsr x13, x13, #11
    mov edi, 0xD280014E; call a64_emit32    # mov x14, #10
    mov edi, 0x9B0E85AE; call a64_emit32    # msub x14, x13, x14, x1
    mov edi, 0x1100C1AD; call a64_emit32    # add w13, w13, #'0'
    mov edi, 0x1100C1CE; call a64_emit32    # add w14, w14, #'0'
    mov edi, 0x3900016D; call a64_emit32    # strb w13, [x11, #0]
    mov edi, 0x3900056E; call a64_emit32    # strb w14, [x11, #1]
    mov edi, 0x3900097F; call a64_emit32    # strb wzr, [x11, #2]
    mov edi, 0x91000929; call a64_emit32    # add x9, x9, #2
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # ge100 (100..255: 3 digits)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280002C; call a64_emit32    # mov x12, #1
    mov edi, 0xD1019021; call a64_emit32    # sub x1, x1, #100
    mov edi, 0xF101903F; call a64_emit32    # cmp x1, #100
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax # b.lo lt200
    mov edi, 0xD280004C; call a64_emit32    # mov x12, #2
    mov edi, 0xD1019021; call a64_emit32    # sub x1, x1, #100
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x1100C18C; call a64_emit32    # add w12, w12, #'0'
    mov edi, 0x3900016C; call a64_emit32    # strb w12, [x11, #0]
    mov edi, 0xD28019AC; call a64_emit32    # mov x12, #205
    mov edi, 0x9B0C7C2D; call a64_emit32    # mul x13, x1, x12
    mov edi, 0xD34BFDAD; call a64_emit32    # lsr x13, x13, #11
    mov edi, 0xD280014E; call a64_emit32    # mov x14, #10
    mov edi, 0x9B0E85AE; call a64_emit32    # msub x14, x13, x14, x1
    mov edi, 0x1100C1AD; call a64_emit32    # add w13, w13, #'0'
    mov edi, 0x1100C1CE; call a64_emit32    # add w14, w14, #'0'
    mov edi, 0x3900056D; call a64_emit32    # strb w13, [x11, #1]
    mov edi, 0x3900096E; call a64_emit32    # strb w14, [x11, #2]
    mov edi, 0x39000D7F; call a64_emit32    # strb wzr, [x11, #3]
    mov edi, 0x91000D29; call a64_emit32    # add x9, x9, #3
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # general i64 (zero-alloc via 32B stack scratch)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xF100003F; call a64_emit32    # cmp x1, #0
    mov edi, 10; call a64_emit_bcond_ph; mov r13, rax # b.ge pos
    mov edi, 0xD28005AC; call a64_emit32    # mov x12, #45 ('-')
    mov edi, 0x3800156C; call a64_emit32    # strb w12, [x11], #1
    mov edi, 0xCB0103E1; call a64_emit32    # neg x1, x1
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083EC; call a64_emit32    # add x12, sp, #32
    mov edi, 0xD280014D; call a64_emit32    # mov x13, #10
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x9ACD082E; call a64_emit32    # udiv x14, x1, x13
    mov edi, 0x9B0D85CF; call a64_emit32    # msub x15, x14, x13, x1
    mov edi, 0x9100C1EF; call a64_emit32    # add x15, x15, #'0'
    mov edi, 0x381FFD8F; call a64_emit32    # strb w15, [x12, #-1]!
    mov edi, 0xAA0E03E1; call a64_emit32    # mov x1, x14
    mov edi, 1; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0x910083EE; call a64_emit32    # add x14, sp, #32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB0E019F; call a64_emit32    # cmp x12, x14
    mov edi, 10; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x3840158F; call a64_emit32    # ldrb w15, [x12], #1
    mov edi, 0x3800156F; call a64_emit32    # strb w15, [x11], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x3900017F; call a64_emit32    # strb wzr, [x11]
    mov edi, 0xCB0A0169; call a64_emit32    # sub x9, x11, x10
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_SB_TO_STR(x0=&sb) -> x0=NUL-terminated str
.Lavh_sbt:
    bt rbx, HELPER_SB_TO_STR
    jnc .Lavh_spl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xF9400674; call a64_emit32    # ldr x20, [x19, #8]
    mov edi, 0x91000680; call a64_emit32    # add x0, x20, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = dst
    mov edi, 0xF9400261; call a64_emit32    # ldr x1, [x19, #0]
    mov edi, 0xAA1403E2; call a64_emit32    # mov x2, x20
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_SPLIT(x0=s, x1=delim, x2=&out_vec) -> x0=&out_vec
.Lavh_spl:
    bt rbx, HELPER_STR_SPLIT
    jnc .Lavh_rl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SPLIT * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32    # x19=s, x20=delim
    mov edi, 0xA9BF5BF5; call a64_emit32    # x21=out_vec, x22=slen
    mov edi, 0xA9BF63F7; call a64_emit32    # x23=dlen, x24=start
    mov edi, 0xA9BF6BF9; call a64_emit32    # x25=pos, x26=max_pos
    mov edi, 0xAA0003F3; call a64_emit32
    mov edi, 0xAA0103F4; call a64_emit32
    mov edi, 0xAA0203F5; call a64_emit32
    mov edi, 0xAA1503E0; call a64_emit32    # free old out_vec
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = slen
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F7; call a64_emit32    # x23 = dlen
    mov edi, 23; call a64_emit_cbnz_ph; mov r13, rax # cbnz x23, nonempty
    # Empty delimiter: 1-byte pieces
    mov edi, 0xD2800018; call a64_emit32    # x24 = 0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB16031F; call a64_emit32    # cmp x24, x22
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.hs done
    mov edi, 0xD2800040; call a64_emit32    # x0 = 2
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x38786A69; call a64_emit32    # ldrb w9, [x19, x24]
    mov edi, 0x39000009; call a64_emit32    # strb w9, [x0, #0]
    mov edi, 0x3900041F; call a64_emit32    # strb wzr, [x0, #1]
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = piece
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = out_vec
    mov edi, 0xD2800102; call a64_emit32    # x2 = 8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x91000718; call a64_emit32    # add x24, x24, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    # Nonempty delimiter:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800018; call a64_emit32    # x24 = start = 0
    mov edi, 0xD2800019; call a64_emit32    # x25 = pos = 0
    mov edi, 0xCB1702DA; call a64_emit32    # sub x26, x22, x23 (max_pos)
    mov r13, qword ptr [rip + g_code_len]   # outer loop
    mov edi, 0xEB1A033F; call a64_emit32    # cmp x25, x26
    mov edi, 12; call a64_emit_bcond_ph; push rax # [2] b.gt final
    # Compare s[pos..+dlen] with delim[0..dlen]
    mov edi, 0x8B190269; call a64_emit32    # add x9, x19, x25
    mov edi, 0xD280000A; call a64_emit32    # x10 = 0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB17015F; call a64_emit32    # cmp x10, x23
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.hs matched
    mov edi, 0x386A692B; call a64_emit32    # ldrb w11, [x9, x10]
    mov edi, 0x386A6A8C; call a64_emit32    # ldrb w12, [x20, x10]
    mov edi, 0x6B0C017F; call a64_emit32    # cmp w11, w12
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne nomatch
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    # matched:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB180329; call a64_emit32    # sub x9, x25, x24 (part_len)
    mov edi, 0x91000520; call a64_emit32    # add x0, x9, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003E9; call a64_emit32    # x9 = piece (saved in x10? wait: push x0!)
    call a64_push_x0
    mov edi, 0x8B180261; call a64_emit32    # add x1, x19, x24
    mov edi, 0xCB180322; call a64_emit32    # sub x2, x25, x24
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 1; call a64_pop                # x1 = piece
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = out_vec
    mov edi, 0xD2800102; call a64_emit32    # x2 = 8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x8B170339; call a64_emit32    # add x25, x25, x23
    mov edi, 0xAA1903F8; call a64_emit32    # mov x24, x25
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # nomatch:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0x91000739; call a64_emit32    # add x25, x25, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # final piece:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xCB1802C9; call a64_emit32    # sub x9, x22, x24 (part_len)
    mov edi, 0x91000520; call a64_emit32    # add x0, x9, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    call a64_push_x0
    mov edi, 0x8B180261; call a64_emit32    # add x1, x19, x24
    mov edi, 0xCB1802C2; call a64_emit32    # sub x2, x22, x24
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 1; call a64_pop                # x1 = piece
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = out_vec
    mov edi, 0xD2800102; call a64_emit32    # x2 = 8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    # done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (out_vec)
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_FS_READ_LINE(x0=&out_opt) -> x0=&out_opt
.Lavh_rl:
    bt rbx, HELPER_FS_READ_LINE
    jnc .Lavh_cln
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lavh_rl_posix
    mov rdi, r12
    call a64_win_emit_fs_read_line
    jmp .Lavh_cln
.Lavh_rl_posix:
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne .Lavh_rl_mac
    # Linux ARM64: 4 KiB BSS-buffered fs.readLine() at bss+0x62000 (1 syscall / 4 KiB!)
    cmp qword ptr [rip + g_bss_size], 0x64000
    jae 13f
    mov qword ptr [rip + g_bss_size], 0x64000
13: mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]! (x19=&out_opt, x20=got_any)
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]! (x21=sb_used, x22=bss_buf)
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 ([sp..sp+23]=sb)
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &out_opt
    mov edi, 0xD2800014; call a64_emit32    # x20 = 0 (got_any)
    mov edi, 0xD2800015; call a64_emit32    # x21 = 0 (sb_used)
    mov edi, 0xF90003FF; call a64_emit32    # sb = {0, 0, 0}
    mov edi, 0xF90007FF; call a64_emit32
    mov edi, 0xF9000BFF; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000016; call a64_emit32    # adrp x22, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418AD6; call a64_emit32    # add x22, x22, #0x62, lsl #12
    # Main buffer loop
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF94002C9; call a64_emit32    # ldr x9, [x22, #0] (pos)
    mov edi, 0xF94006CA; call a64_emit32    # ldr x10, [x22, #8] (end)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; push rax # [1] b.lo have_bytes
    # Refill 4096 bytes from stdin
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0 (stdin)
    mov edi, 0x910042C1; call a64_emit32    # add x1, x22, #16
    mov edi, 0xD2820002; call a64_emit32    # mov x2, #4096
    mov edi, 0xD28007E8; call a64_emit32    # mov x8, #63 (SYS_read)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; push rax # [2] b.le eof
    mov edi, 0xD2800009; call a64_emit32    # x9 = 0
    mov edi, 0xAA0003EA; call a64_emit32    # x10 = bytes_read
    mov edi, 0xF90002DF; call a64_emit32    # str xzr, [x22, #0]
    mov edi, 0xF90006CA; call a64_emit32    # str x10, [x22, #8]
    # have_bytes: x9=pos, x10=end (x9 < x10)
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD2800034; call a64_emit32    # x20 = 1 (got_any)
    mov edi, 0x910042CB; call a64_emit32    # add x11, x22, #16 (buf_base)
    mov edi, 0xAA0903EC; call a64_emit32    # mov x12, x9 (scan)
    mov r14, qword ptr [rip + g_code_len]   # scan for '\n'
    mov edi, 0xEB0A019F; call a64_emit32    # cmp x12, x10
    mov edi, 2; call a64_emit_bcond_ph; push rax # [3] b.hs no_nl
    mov edi, 0x386C696D; call a64_emit32    # ldrb w13, [x11, x12]
    mov edi, 0x710029BF; call a64_emit32    # cmp w13, #10 ('\n')
    mov edi, 0; call a64_emit_bcond_ph; push rax # [4] b.eq found_nl
    mov edi, 0x9100058C; call a64_emit32    # add x12, x12, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    # found_nl: x9=pos, x12=nl_idx, x11=buf_base
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    mov edi, 0x9100058D; call a64_emit32    # add x13, x12, #1 (next_pos)
    mov edi, 0xF90002CD; call a64_emit32    # str x13, [x22, #0]
    mov edi, 0xCB09018E; call a64_emit32    # sub x14, x12, x9 (chunk_len)
    # Fast direct path when sb_used == 0: allocate exact line once, zero StringBuilder overhead!
    mov edi, 21; call a64_emit_cbnz_ph; push rax # [5] cbnz x21, append_sb_done
    mov edi, 14; call a64_emit_cbz_ph; push rax # [6] cbz x14, direct_alloc
    mov edi, 0xD100058F; call a64_emit32    # sub x15, x12, #1
    mov edi, 0x386F696D; call a64_emit32    # ldrb w13, [x11, x15]
    mov edi, 0x710035BF; call a64_emit32    # cmp w13, #13 ('\r')
    mov edi, 1; call a64_emit_bcond_ph; push rax # [7] b.ne direct_alloc
    mov edi, 0xD10005CE; call a64_emit32    # sub x14, x14, #1
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [7]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [6]
    # Save src (x11+x9) and len (x14) across HELPER_STR_ALLOC
    mov edi, 0x8B090161; call a64_emit32    # add x1, x11, x9
    mov edi, 0xA9BF3BE1; call a64_emit32    # stp x1, x14, [sp, #-16]!
    mov edi, 0x910005C0; call a64_emit32    # add x0, x14, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C13BE1; call a64_emit32    # ldp x1, x14, [sp], #16
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (saved ptr)
    mov edi, 0xAA0E03E2; call a64_emit32    # mov x2, x14
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900026A; call a64_emit32    # str x10, [x19, #0]
    mov edi, 0xF9000669; call a64_emit32    # str x9, [x19, #8]
    call a64_emit_b_ph; push rax            # [8] b exit
    # append_sb_done: sb was used, append final chunk x11+x9 (len x14), strip '\r', finish_sb
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 14; call a64_emit_cbz_ph; push rax # [9] cbz x14, strip_sb_cr
    mov edi, 0x8B090161; call a64_emit32    # add x1, x11, x9
    mov edi, 0xA9BF3BE1; call a64_emit32    # stp x1, x14, [sp, #-16]!
    mov edi, 0xF9400FE1; call a64_emit32    # ldr x1, [sp, #24] (sb.len, sp shifted +16)
    mov edi, 0x8B0E0021; call a64_emit32    # add x1, x1, x14
    mov edi, 0x910043E0; call a64_emit32    # add x0, sp, #16 (&sb)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C13BE1; call a64_emit32    # ldp x1, x14, [sp], #16
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0] (sb.ptr)
    mov edi, 0xF94007EA; call a64_emit32    # ldr x10, [sp, #8] (sb.len)
    mov edi, 0x8B0A0000; call a64_emit32    # add x0, x0, x10
    mov edi, 0x8B0E014A; call a64_emit32    # add x10, x10, x14
    mov edi, 0xF90007EA; call a64_emit32    # str x10, [sp, #8]
    mov edi, 0xAA0E03E2; call a64_emit32    # mov x2, x14
    call a64_emit_memcpy_x0_x1_x2
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9] strip_sb_cr
    mov edi, 0xF94007E9; call a64_emit32    # ldr x9, [sp, #8]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [10] finish_sb
    mov edi, 0xF94003EA; call a64_emit32    # ldr x10, [sp, #0]
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0x3869694B; call a64_emit32    # ldrb w11, [x10, x9]
    mov edi, 0x7100357F; call a64_emit32    # cmp w11, #13
    mov edi, 1; call a64_emit_bcond_ph; push rax # [11] finish_sb
    mov edi, 0xF90007E9; call a64_emit32    # str x9, [sp, #8]
    call a64_emit_b_ph; push rax            # [12] finish_sb
    # no_nl: bulk append buf[pos..end] to sb, set pos=end, set x21=1, loop back to r13
    mov rdi, qword ptr [rsp + 40]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0xF90002CA; call a64_emit32    # str x10, [x22, #0] (pos = end)
    mov edi, 0xD2800035; call a64_emit32    # x21 = 1 (sb_used)
    mov edi, 0xCB09014E; call a64_emit32    # sub x14, x10, x9 (chunk_len)
    mov edi, 0x8B090161; call a64_emit32    # add x1, x11, x9
    mov edi, 0xA9BF3BE1; call a64_emit32    # stp x1, x14, [sp, #-16]!
    mov edi, 0xF9400FE1; call a64_emit32    # ldr x1, [sp, #24]
    mov edi, 0x8B0E0021; call a64_emit32    # add x1, x1, x14
    mov edi, 0x910043E0; call a64_emit32    # add x0, sp, #16 (&sb)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C13BE1; call a64_emit32    # ldp x1, x14, [sp], #16
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0]
    mov edi, 0xF94007EA; call a64_emit32    # ldr x10, [sp, #8]
    mov edi, 0x8B0A0000; call a64_emit32    # add x0, x0, x10
    mov edi, 0x8B0E014A; call a64_emit32    # add x10, x10, x14
    mov edi, 0xF90007EA; call a64_emit32    # str x10, [sp, #8]
    mov edi, 0xAA0E03E2; call a64_emit32    # mov x2, x14
    call a64_emit_memcpy_x0_x1_x2
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # eof:
    mov rdi, qword ptr [rsp + 48]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 20; call a64_emit_cbnz_ph; push rax # [13] finish_sb
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF900067F; call a64_emit32    # str xzr, [x19, #8]
    call a64_emit_b_ph; mov r15, rax        # b exit
    # finish_sb:
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [13]
    pop rdi; mov rsi, r14; call a64_patch_b26 # [12]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [11]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [10]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    # exit:
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b26 # [8]
    mov edi, r15d; mov rsi, r14; call a64_patch_b26
    add rsp, 32                             # discard [5],[3],[2],[1]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    jmp .Lavh_cln
.Lavh_rl_mac:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32    # x19=&out_opt, x20=got_any
    mov edi, 0xD100C3FF; call a64_emit32    # sub sp, sp, #48 ([sp..sp+23]=sb, [sp+32]=ch)
    mov edi, 0xAA0003F3; call a64_emit32
    mov edi, 0xD2800014; call a64_emit32    # x20 = 0
    mov edi, 0xF90003FF; call a64_emit32    # sb = {0, 0, 0}
    mov edi, 0xF90007FF; call a64_emit32
    mov edi, 0xF9000BFF; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]   # read loop
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0 (stdin)
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, 63; mov esi, 3; call a64_emit_syscall
    xor r14d, r14d
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.cs eof (macOS)
1:  mov edi, 0xF100041F; call a64_emit32    # cmp x0, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax # [1] b.ne eof
    mov edi, 0xD2800034; call a64_emit32    # x20 = 1 (got_any)
    mov edi, 0x394083E1; call a64_emit32    # ldrb w1, [sp, #32]
    mov edi, 0x7100283F; call a64_emit32    # cmp w1, #10 ('\n')
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2] b.eq done_line
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp (&sb)
    mov edi, HELPER_SB_APPEND_BYTE; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # done_line: strip trailing '\r'
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xF94007E9; call a64_emit32    # ldr x9, [sp, #8] (sb.len)
    mov edi, 9; call a64_emit_cbz_ph; push rax # [3] finish
    mov edi, 0xF94003EA; call a64_emit32    # ldr x10, [sp, #0]
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0x3869694B; call a64_emit32    # ldrb w11, [x10, x9]
    mov edi, 0x7100357F; call a64_emit32    # cmp w11, #13 ('\r')
    mov edi, 1; call a64_emit_bcond_ph; push rax # [4] finish
    mov edi, 0xF90007E9; call a64_emit32    # str x9, [sp, #8]
    call a64_emit_b_ph; push rax            # [5] finish
    # Both syscall errors and zero-byte reads finish a pending line.
    # a64_patch_b19 replaces rax with the code buffer, so keep the
    # shared destination in r13 after emitting the loop back edge.
    mov r13, qword ptr [rip + g_code_len]
    test r14, r14; jz 2f
    mov edi, r14d; mov rsi, r13; call a64_patch_b19
2:  mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [1]
    mov edi, 20; call a64_emit_cbnz_ph; push rax # [6] finish
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF900067F; call a64_emit32    # str xzr, [x19, #8]
    call a64_emit_b_ph; mov r15, rax        # exit
    # finish:
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [6]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [5]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [4]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [3]
    add rsp, 8                              # discard [1]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    # exit:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x9100C3FF; call a64_emit32    # add sp, sp, #48
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_VEC_CLONE(x0=&dst, x1=&src, x2=elem_size)
.Lavh_cln:
    bt rbx, HELPER_VEC_CLONE
    jnc .Lavh_mset
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_CLONE * 8], rax
    mov edi, 0xF900001F; call a64_emit32    # str xzr, [x0, #0]
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    mov edi, 0xF900081F; call a64_emit32    # str xzr, [x0, #16]
    mov edi, 0xF9400429; call a64_emit32    # ldr x9, [x1, #8] (src.len)
    mov edi, 0xF100605F; call a64_emit32    # cmp x2, #24
    mov edi, 1; call a64_emit_bcond_ph; push rax # b.ne 1f
    mov edi, 0xF9400829; call a64_emit32    # ldr x9, [x1, #16] (src.cap for Map/Set)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &dst
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = &src
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = elem_size
    mov edi, 0xAA0903E1; call a64_emit32    # x1 = src.len or src.cap
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9400682; call a64_emit32    # ldr x2, [x20, #8]
    mov edi, 0xF9000662; call a64_emit32    # str x2, [x19, #8]
    mov edi, 0xF10062BF; call a64_emit32    # cmp x21, #24
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xF9400A82; call a64_emit32    # ldr x2, [x20, #16]
    mov edi, 0xF9000A62; call a64_emit32    # str x2, [x19, #16]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9B157C42; call a64_emit32    # mul x2, x2, x21
    mov edi, 0xF9400260; call a64_emit32    # ldr x0, [x19, #0]
    mov edi, 0xF9400281; call a64_emit32    # ldr x1, [x20, #0]
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_MAP_SET(x0=&map, x1=key, x2=val, x3=is_str_key) -> x0 (1=inserted, 0=updated)
.Lavh_mset:
    bt rbx, HELPER_MAP_SET
    jnc .Lavh_mget
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_SET * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xA9BF63F7; call a64_emit32    # stp x23, x24, [sp, #-16]!
    mov edi, 0xA9BF6BF9; call a64_emit32    # stp x25, x26, [sp, #-16]!
    mov edi, 0xA9BF73FB; call a64_emit32    # stp x27, x28, [sp, #-16]!
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 (tmp map at [sp+0..24))
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &map
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = key
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = val
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = is_str_key
    # Check grow: cap == 0 || (len + 1) * 4 > cap * 3
    mov edi, 0xF9400A78; call a64_emit32    # ldr x24, [x19, #16] (cap)
    mov edi, 24; call a64_emit_cbz_ph; push rax # [1] grow
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (len)
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xD37EF529; call a64_emit32    # lsl x9, x9, #2
    mov edi, 0x8B18070A; call a64_emit32    # add x10, x24, x24, lsl #1 (cap * 3)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 9; call a64_emit_bcond_ph; push rax # [2] b.ls do_ins
    # grow: new_cap (x25) = cap ? cap*2 : 16
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD37FF319; call a64_emit32    # lsl x25, x24, #1
    mov edi, 25; call a64_emit_cbnz_ph; push rax
    mov edi, 0xD2800219; call a64_emit32    # mov x25, #16
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8]
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1903E1; call a64_emit32    # mov x1, x25
    mov edi, 0xD2800302; call a64_emit32    # mov x2, #24
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9000BF9; call a64_emit32    # str x25, [sp, #16] (power-of-2 new_cap)
    # Rehash old entries
    mov edi, 0xF9400277; call a64_emit32    # ldr x23, [x19, #0] (old_ptr)
    mov edi, 23; call a64_emit_cbz_ph; push rax # [3] swap
    mov edi, 0xD280001A; call a64_emit32    # mov x26, #0 (i)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB18035F; call a64_emit32    # cmp x26, x24
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs free_old
    mov edi, 0xD280030B; call a64_emit32    # mov x11, #24
    mov edi, 0x9B0B7F4A; call a64_emit32    # mul x10, x26, x11
    mov edi, 0x8B0A02EA; call a64_emit32    # add x10, x23, x10 (&old[i])
    mov edi, 0xF940014B; call a64_emit32    # ldr x11, [x10, #0]
    mov edi, 0xF100057F; call a64_emit32    # cmp x11, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne rh_nx
    mov edi, 0xF940055B; call a64_emit32    # ldr x27, [x10, #8] (old_key)
    mov edi, 0xF940095C; call a64_emit32    # ldr x28, [x10, #16] (old_val)
    mov edi, 0xAA1B03E0; call a64_emit32    # mov x0, x27
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22
    call a64_emit_map_hash                  # -> x9 = hash
    mov edi, 0xD100072A; call a64_emit32    # sub x10, x25, #1 (mask)
    mov edi, 0x8A0A0129; call a64_emit32    # and x9, x9, x10
    mov edi, 0xF94003EC; call a64_emit32    # ldr x12, [sp, #0] (new_ptr)
    mov edi, 0xD280030D; call a64_emit32    # mov x13, #24
    push r13; push r14; push r15
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9B0D7D2E; call a64_emit32    # mul x14, x9, x13
    mov edi, 0x8B0E018E; call a64_emit32    # add x14, x12, x14
    mov edi, 0xF94001CF; call a64_emit32    # ldr x15, [x14, #0]
    mov edi, 15; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0x8A0A0129; call a64_emit32    # and x9, x9, x10
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    mov edi, 0xD280002F; call a64_emit32    # mov x15, #1
    mov edi, 0xF90001CF; call a64_emit32    # str x15, [x14, #0]
    mov edi, 0xF90005DB; call a64_emit32    # str x27, [x14, #8]
    mov edi, 0xF90009DC; call a64_emit32    # str x28, [x14, #16]
    mov edi, 0xF94007EF; call a64_emit32    # ldr x15, [sp, #8]
    mov edi, 0x910005EF; call a64_emit32    # add x15, x15, #1
    mov edi, 0xF90007EF; call a64_emit32    # str x15, [sp, #8]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9100075A; call a64_emit32    # add x26, x26, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3] swap
    mov edi, 0xF94003E9; call a64_emit32; mov edi, 0xF9000269; call a64_emit32
    mov edi, 0xF94007E9; call a64_emit32; mov edi, 0xF9000669; call a64_emit32
    mov edi, 0xF9400BE9; call a64_emit32; mov edi, 0xF9000A69; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2] do_ins
    pop rax
    # Probe & insert/update
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (key)
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22 (is_str)
    call a64_emit_map_hash                  # -> x9
    mov edi, 0xF9400A78; call a64_emit32    # ldr x24, [x19, #16] (cap / rem)
    mov edi, 0xD1000719; call a64_emit32    # sub x25, x24, #1 (mask)
    mov edi, 0x8A190137; call a64_emit32    # and x23, x9, x25 (idx)
    mov edi, 0x9280001A; call a64_emit32    # mov x26, #-1 (first_tomb)
    mov r13, qword ptr [rip + g_code_len]   # probe loop
    mov edi, 24; call a64_emit_cbz_ph; push rax # [A] put
    mov edi, 0xF940026B; call a64_emit32    # ldr x11, [x19, #0]
    mov edi, 0xD280030C; call a64_emit32    # mov x12, #24
    mov edi, 0x9B0C7EEB; call a64_emit32    # Wait: don't clobber x11! Use x10:
    sub qword ptr [rip + g_code_len], 4
    mov edi, 0x9B0C7EEA; call a64_emit32    # mul x10, x23, x12
    mov edi, 0x8B0A017B; call a64_emit32    # add x27, x11, x10 (&slot)
    mov edi, 0xF940036C; call a64_emit32    # ldr x12, [x27, #0] (state)
    mov edi, 12; call a64_emit_cbz_ph; push rax # [B] found_empty -> put
    mov edi, 0xF100099F; call a64_emit32    # cmp x12, #2
    mov edi, 1; call a64_emit_bcond_ph; push rax # [C] chk_eq
    mov edi, 0xB100075F; call a64_emit32    # cmn x26, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xAA1703FA; call a64_emit32    # mov x26, x23
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_b_ph; push rax            # [D] pnext
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [C]
    mov edi, 0xF9400760; call a64_emit32    # ldr x0, [x27, #8]
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [E] str_cmp
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 0; call a64_emit_bcond_ph; push rax # [F] upd
    call a64_emit_b_ph; push rax            # [G] pnext
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [E]
    mov edi, HELPER_STR_EQ; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0; call a64_emit_cbz_ph; push rax # [H] pnext
    # upd:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [F]
    mov edi, 0xF9000B75; call a64_emit32    # str x21, [x27, #16]
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; mov r14, rax        # j ret
    # pnext:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [H]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [G]
    pop rax; pop rax                        # [F],[E]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [D]
    pop rax                                 # [C]
    mov edi, 0x910006F7; call a64_emit32    # add x23, x23, #1
    mov edi, 0x8A1902F7; call a64_emit32    # and x23, x23, x25
    mov edi, 0xD1000718; call a64_emit32    # sub x24, x24, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # put:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [B]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [A]
    mov edi, 0xB100075F; call a64_emit32    # cmn x26, #1
    mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0xAA1A03F7; call a64_emit32    # mov x23, x26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940026B; call a64_emit32    # ldr x11, [x19, #0]
    mov edi, 0xD280030C; call a64_emit32    # mov x12, #24
    mov edi, 0x9B0C7EEA; call a64_emit32    # mul x10, x23, x12
    mov edi, 0x8B0A016A; call a64_emit32    # add x10, x11, x10
    mov edi, 0xD280002C; call a64_emit32    # mov x12, #1
    mov edi, 0xF900014C; call a64_emit32    # str x12, [x10, #0]
    mov edi, 0xF9000554; call a64_emit32    # str x20, [x10, #8]
    mov edi, 0xF9000955; call a64_emit32    # str x21, [x10, #16]
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000669; call a64_emit32    # str x9, [x19, #8]
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA8C173FB; call a64_emit32
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_MAP_GET(x0=&map, x1=key, x2=out_opt_or_0, x3=is_str_key) -> x0
.Lavh_mget:
    bt rbx, HELPER_MAP_GET
    jnc .Lavh_mrem
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_GET * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xA9BF63F7; call a64_emit32
    mov edi, 0xA9BF6BF9; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &map
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = key
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = out_opt
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = is_str
    mov edi, 0xF9400A78; call a64_emit32    # ldr x24, [x19, #16]
    mov edi, 24; call a64_emit_cbz_ph; push rax # [1] miss
    mov edi, 0xF9400269; call a64_emit32    # ldr x9, [x19, #0]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] miss
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 0xAA1603E1; call a64_emit32
    call a64_emit_map_hash
    mov edi, 0xD1000719; call a64_emit32    # sub x25, x24, #1
    mov edi, 0x8A190137; call a64_emit32    # and x23, x9, x25
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 24; call a64_emit_cbz_ph; push rax # [3] miss
    mov edi, 0xF940026B; call a64_emit32
    mov edi, 0xD280030C; call a64_emit32
    mov edi, 0x9B0C7EEA; call a64_emit32
    mov edi, 0x8B0A017A; call a64_emit32    # add x26, x11, x10 (&slot)
    mov edi, 0xF940034C; call a64_emit32    # ldr x12, [x26, #0]
    mov edi, 12; call a64_emit_cbz_ph; push rax # [4] miss
    mov edi, 0xF100059F; call a64_emit32    # cmp x12, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax # [5] pnext
    mov edi, 0xF9400740; call a64_emit32    # ldr x0, [x26, #8]
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [6] str_cmp
    mov edi, 0xEB01001F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7] hit
    call a64_emit_b_ph; push rax            # [8] pnext
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6]
    mov edi, HELPER_STR_EQ; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0; call a64_emit_cbz_ph; push rax # [9] pnext
    # hit:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [7]
    mov edi, 0xF9400B4A; call a64_emit32    # ldr x10, [x26, #16] (val)
    mov edi, 21; call a64_emit_cbz_ph; push rax
    mov edi, 0xD280002B; call a64_emit32
    mov edi, 0xF90002AB; call a64_emit32    # str #1, [x21, #0]
    mov edi, 0xF90006AA; call a64_emit32    # str x10, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    call a64_emit_b_ph; mov r14, rax        # j ret
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov r15, rax        # j ret
    # pnext:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [8]
    pop rax; pop rax                        # [7],[6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 0x910006F7; call a64_emit32
    mov edi, 0x8A1902F7; call a64_emit32
    mov edi, 0xD1000718; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # miss:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 21; call a64_emit_cbz_ph; push rax
    mov edi, 0xF90002BF; call a64_emit32    # str xzr, [x21, #0]
    mov edi, 0xF90006BF; call a64_emit32    # str xzr, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_MAP_REMOVE(x0=&map, x1=key, x2=is_str_key) -> x0 (0/1)
.Lavh_mrem:
    bt rbx, HELPER_MAP_REMOVE
    jnc .Lavh_strim
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_REMOVE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xA9BF63F7; call a64_emit32
    mov edi, 0xA9BF6BF9; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &map
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = key
    mov edi, 0xAA0203F6; call a64_emit32    # x22 = is_str
    mov edi, 0xF9400A78; call a64_emit32
    mov edi, 24; call a64_emit_cbz_ph; push rax # [1] miss
    mov edi, 0xF9400269; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] miss
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 0xAA1603E1; call a64_emit32
    call a64_emit_map_hash
    mov edi, 0xD1000719; call a64_emit32
    mov edi, 0x8A190137; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 24; call a64_emit_cbz_ph; push rax # [3] miss
    mov edi, 0xF940026B; call a64_emit32
    mov edi, 0xD280030C; call a64_emit32
    mov edi, 0x9B0C7EEA; call a64_emit32
    mov edi, 0x8B0A017A; call a64_emit32    # x26 = &slot
    mov edi, 0xF940034C; call a64_emit32
    mov edi, 12; call a64_emit_cbz_ph; push rax # [4] miss
    mov edi, 0xF100059F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; push rax # [5] pnext
    mov edi, 0xF9400740; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [6] str_cmp
    mov edi, 0xEB01001F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7] hit
    call a64_emit_b_ph; push rax            # [8] pnext
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6]
    mov edi, HELPER_STR_EQ; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0; call a64_emit_cbz_ph; push rax # [9] pnext
    # hit:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [7]
    mov edi, 0xD280004A; call a64_emit32    # mov x10, #2 (tombstone)
    mov edi, 0xF900034A; call a64_emit32    # str x10, [x26, #0]
    mov edi, 0xF9400669; call a64_emit32
    mov edi, 0xD1000529; call a64_emit32    # len--
    mov edi, 0xF9000669; call a64_emit32
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov r14, rax
    # pnext:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [8]
    pop rax; pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 0x910006F7; call a64_emit32
    mov edi, 0x8A1902F7; call a64_emit32
    mov edi, 0xD1000718; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # miss:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD2800000; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_TRIM(x0=s) -> x0
.Lavh_strim:
    bt rbx, HELPER_STR_TRIM
    jnc .Lavh_scase
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = end = len
    mov edi, 0xD2800014; call a64_emit32    # x20 = start = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph; push rax
    mov edi, 0x38746A69; call a64_emit32    # ldrb w9, [x19, x20]
    mov edi, 0x7100813F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax # ' '
    mov edi, 0x7100253F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax # '\t'
    mov edi, 0x7100293F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax # '\n'
    mov edi, 0x7100353F; call a64_emit32; mov edi, 1; call a64_emit_bcond_ph; push rax # != '\r' -> break
    mov rdi, qword ptr [rsp + 8];  mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000694; call a64_emit32    # start++
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax; pop rax; pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB1402BF; call a64_emit32    # cmp x21, x20
    mov edi, 9; call a64_emit_bcond_ph; push rax # b.ls done
    mov edi, 0xD10006AA; call a64_emit32    # sub x10, x21, #1
    mov edi, 0x386A6A69; call a64_emit32    # ldrb w9, [x19, x10]
    mov edi, 0x7100813F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0x7100253F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0x7100293F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0x7100353F; call a64_emit32; mov edi, 1; call a64_emit_bcond_ph; push rax
    mov rdi, qword ptr [rsp + 8];  mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10006B5; call a64_emit32    # end--
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax; pop rax; pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB1402B5; call a64_emit32    # sub x21, x21, x20 (out_len)
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # save out_ptr in x22 (wait: save x22? use x11? memcpy clobbers x0,x1,x2,x3 only! Save in x9!)
    sub qword ptr [rip + g_code_len], 4
    mov edi, 0xAA0003E9; call a64_emit32    # x9 = out_ptr
    mov edi, 0x8B140261; call a64_emit32    # add x1, x19, x20
    mov edi, 0xAA1503E2; call a64_emit32    # x2 = out_len
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_CASE(x0=s, x1=mode: 0=lower, 1=upper) -> x0 (16-byte NEON + branchless tail)
.Lavh_scase:
    bt rbx, HELPER_STR_CASE
    jnc .Lavh_srep
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CASE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = mode
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = len
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    # w9 = mode ? 97 ('a') : 65 ('A'); v1=dup(w9), v2=dup(26), v3=dup(32)
    mov edi, 0x52800829; call a64_emit32    # mov w9, #65
    mov edi, 0x52800C2A; call a64_emit32    # mov w10, #97
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 0x1A8A0129; call a64_emit32    # csel w9, w9, w10, eq
    mov edi, 0x4E010D21; call a64_emit32    # dup v1.16b, w9
    mov edi, 0x5280034A; call a64_emit32    # mov w10, #26
    mov edi, 0x4E010D42; call a64_emit32    # dup v2.16b, w10
    mov edi, 0x5280040B; call a64_emit32    # mov w11, #32
    mov edi, 0x4E010D63; call a64_emit32    # dup v3.16b, w11
    mov edi, 0xAA1303ED; call a64_emit32    # mov x13, x19 (src)
    mov edi, 0xAA0003EE; call a64_emit32    # mov x14, x0  (dst)
    mov edi, 0xAA1503EF; call a64_emit32    # mov x15, x21 (rem)
    # 16-byte NEON loop
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF10041FF; call a64_emit32    # cmp x15, #16
    mov edi, 3; call a64_emit_bcond_ph; push rax # [1] b.lo tail
    mov edi, 0x3CC105A0; call a64_emit32    # ldr q0, [x13], #16
    mov edi, 0x6E218404; call a64_emit32    # sub v4.16b, v0.16b, v1.16b
    mov edi, 0x6E243444; call a64_emit32    # cmhi v4.16b, v2.16b, v4.16b
    mov edi, 0x4E231C84; call a64_emit32    # and v4.16b, v4.16b, v3.16b
    mov edi, 0x6E241C00; call a64_emit32    # eor v0.16b, v0.16b, v4.16b
    mov edi, 0x3C8105C0; call a64_emit32    # str q0, [x14], #16
    mov edi, 0xD10041EF; call a64_emit32    # sub x15, x15, #16
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # Branchless scalar tail (0..15 bytes)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 15; call a64_emit_cbz_ph; push rax # [2] cbz x15, done
    mov edi, 0x52800410; call a64_emit32    # mov w16, #32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x384015AA; call a64_emit32    # ldrb w10, [x13], #1
    mov edi, 0x4B09014B; call a64_emit32    # sub w11, w10, w9
    mov edi, 0x12001D6B; call a64_emit32    # and w11, w11, #0xFF
    mov edi, 0x7100697F; call a64_emit32    # cmp w11, #26
    mov edi, 0x4A10014C; call a64_emit32    # eor w12, w10, w16
    mov edi, 0x1A8A318A; call a64_emit32    # csel w10, w12, w10, lo
    mov edi, 0x380015CA; call a64_emit32    # strb w10, [x14], #1
    mov edi, 0xF10005EF; call a64_emit32    # subs x15, x15, #1
    mov edi, 1; call a64_emit_bcond_ph      # b.ne tail_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0x390001DF; call a64_emit32    # strb wzr, [x14]
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_REPLACE(x0=s, x1=from, x2=to) -> x0
.Lavh_srep:
    bt rbx, HELPER_STR_REPLACE
    jnc .Lafo_fs_raw
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_REPLACE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xA9BF63F7; call a64_emit32
    mov edi, 0xA9BF6BF9; call a64_emit32
    mov edi, 0xA9BF73FB; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = from
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = to
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = s_len
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F7; call a64_emit32    # x23 = f_len
    mov edi, 0xAA1503E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F8; call a64_emit32    # x24 = t_len
    mov edi, 23; call a64_emit_cbnz_ph; push rax
    mov edi, 0xAA1303E0; call a64_emit32    # f_len == 0 -> return s
    call a64_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Pass 1: x25 = cnt = 0, x26 = i = 0
    mov edi, 0xD2800019; call a64_emit32
    mov edi, 0xD280001A; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x8B170349; call a64_emit32    # add x9, x26, x23
    mov edi, 0xEB16013F; call a64_emit32    # cmp x9, x22
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi alloc
    mov edi, 0xD280000A; call a64_emit32    # x10 = k = 0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB17015F; call a64_emit32    # cmp x10, x23
    mov edi, 2; call a64_emit_bcond_ph; push rax # hit1
    mov edi, 0x8B0A034B; call a64_emit32    # add x11, x26, x10
    mov edi, 0x386B6A6C; call a64_emit32    # ldrb w12, [x19, x11]
    mov edi, 0x386A6A8D; call a64_emit32    # ldrb w13, [x20, x10]
    mov edi, 0x6B0D019F; call a64_emit32    # cmp w12, w13
    mov edi, 1; call a64_emit_bcond_ph; push rax # nx1
    mov edi, 0x9100054A; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # hit1
    mov edi, 0x91000739; call a64_emit32    # cnt++
    mov edi, 0x8B17035A; call a64_emit32    # i += f_len
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # nx1
    pop rax
    mov edi, 0x9100075A; call a64_emit32    # i++
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # alloc
    mov edi, 0x9B187F20; call a64_emit32    # mul x0, x25, x24
    mov edi, 0x9B177F29; call a64_emit32    # mul x9, x25, x23
    mov edi, 0x8B160000; call a64_emit32    # add x0, x0, x22
    mov edi, 0xCB090000; call a64_emit32    # sub x0, x0, x9
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003FB; call a64_emit32    # x27 = out_ptr
    mov edi, 0xAA0003FC; call a64_emit32    # x28 = dst cursor
    mov edi, 0xD280001A; call a64_emit32    # x26 = i = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB16035F; call a64_emit32    # cmp x26, x22
    mov edi, 2; call a64_emit_bcond_ph; push rax # b.hs done
    mov edi, 0x8B170349; call a64_emit32
    mov edi, 0xEB16013F; call a64_emit32
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi copy1
    mov edi, 0xD280000A; call a64_emit32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB17015F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; push rax # hit2
    mov edi, 0x8B0A034B; call a64_emit32
    mov edi, 0x386B6A6C; call a64_emit32
    mov edi, 0x386A6A8D; call a64_emit32
    mov edi, 0x6B0D019F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; push rax # copy1
    mov edi, 0x9100054A; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # hit2
    mov edi, 0xAA1C03E0; call a64_emit32    # x0 = dst
    mov edi, 0xAA1503E1; call a64_emit32    # x1 = to
    mov edi, 0xAA1803E2; call a64_emit32    # x2 = t_len
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA0003FC; call a64_emit32    # dst = x0
    mov edi, 0x8B17035A; call a64_emit32    # i += f_len
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # copy1 from cmp
    pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # copy1 from bounds
    mov edi, 0x387A6A69; call a64_emit32    # ldrb w9, [x19, x26]
    mov edi, 0x38001789; call a64_emit32    # strb w9, [x28], #1
    mov edi, 0x9100075A; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # done
    mov edi, 0x3900039F; call a64_emit32    # strb wzr, [x28]
    mov edi, 0xAA1B03E0; call a64_emit32    # mov x0, x27
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA8C173FB; call a64_emit32
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_FS_RAW_IO(x0=path, x1=ptr, x2=len, x3=mode) -> x0 (bytes or -1)
.Lafo_fs_raw:
    bt rbx, HELPER_FS_RAW_IO
    jnc .Lafo_done
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lafo_raw_posix
    mov rdi, r12
    call a64_win_emit_fs_raw_io
    jmp .Lafo_done
.Lafo_raw_posix:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    # Leaf prologue: only save x19..x22 (no x29/x30, no 32B scratch frame)
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9015BF5; call a64_emit32    # stp x21, x22, [sp, #16]
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = path
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = ptr
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = len
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = mode
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [1] mode!=0 -> write
    # Read branch: openat(-100, path, 0, 0) / macOS open(path, 0, 0)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; je 1f
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
    mov edi, 0xD2800003; call a64_emit32; jmp 2f
1:  mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD2800001; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax # [2] b.lt err
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xD2800016; call a64_emit32    # x22 = total = 0
    mov edi, 21; call a64_emit_cbz_ph; mov r14, rax # cbz x21, rd_done
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x8B160281; call a64_emit32    # add x1, x20, x22
    mov edi, 0xCB1602A2; call a64_emit32    # sub x2, x21, x22
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r15, rax # b.le rd_done
    mov edi, 0x8B0002D6; call a64_emit32    # add x22, x22, x0
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 3; call a64_emit_bcond_ph      # b.lo rd_loop (zero taken branch on single-shot read!)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32
    call a64_emit_b_ph; push rax            # [3] b ret
    # Write branch
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; je 3f
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 0xAA1603E3; call a64_emit32; jmp 4f # x3 = mode
3:  mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64
    mov edi, 0xAA1603E2; call a64_emit32    # x2 = mode
4:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax # [4] b.lt err
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xD2800016; call a64_emit32    # x22 = total = 0
    mov edi, 21; call a64_emit_cbz_ph; mov r14, rax # cbz x21, wr_done
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x8B160281; call a64_emit32
    mov edi, 0xCB1602A2; call a64_emit32
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt wr_err
    mov edi, 0x8B0002D6; call a64_emit32
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 3; call a64_emit_bcond_ph      # b.lo wr_loop (zero taken branch on single-shot write!)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32
    call a64_emit_b_ph; mov r14, rax        # b ret
    # wr_err: close fd then err
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    # err:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    pop r15                                 # [3] rd ret b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rax                                 # [1] already patched
    mov edi, 0; mov rsi, -1; call a64_mov_imm64
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    # Leaf epilogue
    mov edi, 0xA9415BF5; call a64_emit32    # ldp x21, x22, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Lafo_done:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lafo_ext_posix
    call a64_win_emit_ext_fs_os
    jmp 5f
.Lafo_ext_posix:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP
    jz 1f
    call a64_emit_fs_path_op
1:  test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP
    jz 2f
    call a64_emit_fs_stat_op
2:  test qword ptr [rip + g_used_helpers2], HBIT2_FS_LIST_DIR
    jz 3f
    call a64_emit_fs_list_dir
3:  test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC
    jz 4f
    call a64_emit_os_misc
4:  test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC
    jz 41f
    call a64_emit_os_exec
41: test qword ptr [rip + g_used_helpers2], HBIT2_NET_EPOLL
    jz 42f
    call a64_emit_net_epoll
42: test qword ptr [rip + g_used_helpers2], HBIT2_NET_COPY_BYTES
    jz 43f
    call a64_emit_net_copy_bytes
43: test qword ptr [rip + g_used_helpers2], HBIT2_NET_FIND_HDR
    jz 431f
    call a64_emit_net_find_hdr
431: test qword ptr [rip + g_used_helpers2], HBIT2_NET_EQ_BYTES
    jz 432f
    call a64_emit_net_eq_bytes
432: test qword ptr [rip + g_used_helpers2], HBIT2_NET_UDP_BATCH
    jz 44f
    call a64_emit_net_udp_batch
44: test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz 45f
    call a64_emit_sync_op
45: test qword ptr [rip + g_used_helpers2], HBIT2_MATH_OP
    jz 46f
    call a64_emit_math_op
46: bt qword ptr [rip + g_used_helpers], HELPER_STR_INDEX_OF
    jc 461f
    test dword ptr [rip + g_used_helpers2], HBIT2_STR_EXT | HBIT2_VEC_SORT
    jz 47f
461: call a64_emit_simd_str
47: test qword ptr [rip + g_used_helpers2], HBIT2_JSON_OP
    jz 48f
    call a64_emit_json_op
48: test qword ptr [rip + g_used_helpers2], HBIT2_REGEX_OP
    jz 5f
    call a64_emit_regex_op
5:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_fs_path_op(): __rt_fs_path_op(x0=p1, x1=p2, x2=out_res, x3=op: 0=mkdir,1=rmdir,2=rename,3=chdir)
a64_emit_fs_path_op:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_FS_PATH_OP * 8], rax
    mov edi, 0xAA0203E9; call a64_emit32    # mov x9, x2 (out_res)
    mov edi, 0xAA0303EA; call a64_emit32    # mov x10, x3 (op)

    # op == 0: mkdir
    mov edi, 0xF100015F; call a64_emit32    # cmp x10, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 2; mov esi, 0755; call a64_mov_imm64
    jmp 2f
1:  mov edi, 1; mov esi, 0755; call a64_mov_imm64
2:  mov edi, 34; mov esi, 136; call a64_emit_syscall_checked
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: rmdir
    mov edi, 0xF100055F; call a64_emit32    # cmp x10, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 2; mov esi, 0x200; call a64_mov_imm64 # AT_REMOVEDIR
3:  mov edi, 35; mov esi, 137; call a64_emit_syscall_checked
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: rename
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    mov edi, 0xAA0103E3; call a64_emit32    # mov x3, x1 (to)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (from)
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 2; mov rsi, -100; call a64_mov_imm64
4:  mov edi, 38; mov esi, 128; call a64_emit_syscall_checked
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 3: chdir
    mov edi, 49; mov esi, 12; call a64_emit_syscall_checked

    # Result check
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax # b.lt err
    mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD280002B; call a64_emit32    # mov x11, #1
    mov edi, 0xF900012B; call a64_emit32    # str x11, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_fs_stat_op(): __rt_fs_stat_op(x0=path, x1=out_res, x2=op: 0=isDir,1=isFile,2=fileSize)
a64_emit_fs_stat_op:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_FS_STAT_OP * 8], rax
    mov edi, 0xD10283FF; call a64_emit32    # sub sp, sp, #160
    mov edi, 0xAA0103E9; call a64_emit32    # mov x9, x1 (out_res)
    mov edi, 0xAA0203EA; call a64_emit32    # mov x10, x2 (op)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (path)
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp 2f
1:  mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
2:  mov edi, 79; mov esi, 338; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r12, rax # b.lt err
    # op == 2: fileSize
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax # b.ne bool_op
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xF9401BE0; call a64_emit32    # ldr x0, [sp, #48] (Linux st_size)
    jmp 4f
3:  mov edi, 0xF94033E0; call a64_emit32    # ldr x0, [sp, #96] (macOS st_size)
4:  mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    # bool_op (0=isDir, 1=isFile)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 5f
    mov edi, 0xB94013E9; call a64_emit32    # ldr w9, [sp, #16] (Linux st_mode)
    jmp 6f
5:  mov edi, 0x79400BE9; call a64_emit32    # ldrh w9, [sp, #4] (macOS st_mode)
6:  mov edi, 0x12140D29; call a64_emit32    # and w9, w9, #0xF000
    mov edi, 0xF100015F; call a64_emit32    # cmp x10, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne chk_file
    mov edi, 0x7140113F; call a64_emit32    # cmp w9, #0x4000
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7140213F; call a64_emit32    # cmp w9, #0x8000
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    # err:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD280002B; call a64_emit32    # mov x11, #1
    mov edi, 0xF900012B; call a64_emit32    # str x11, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, 0x910283FF; call a64_emit32    # add sp, sp, #160
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_fs_list_dir(): __rt_fs_list_dir(x0=path, x1=out_vec) -> x0=out_vec (Vec<str>)
a64_emit_fs_list_dir:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14; push r15
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_FS_LIST_DIR * 8], rax
    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (path)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (out_vec)
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF900069F; call a64_emit32    # str xzr, [x20, #8]
    mov edi, 0xF9000A9F; call a64_emit32    # str xzr, [x20, #16]

    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, 2; mov esi, 0x4000; call a64_mov_imm64  # ARM64 Linux O_DIRECTORY
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp 2f
1:  mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64 # macOS O_DIRECTORY
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.lt done
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (fd)
    mov edi, 0xF90803FF; call a64_emit32    # str xzr, [sp, #4096] (basep=0)

    # read loop:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (fd)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xD2820002; call a64_emit32    # mov x2, #4096
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 3f
    mov edi, 0x914007E3; call a64_emit32    # add x3, sp, #4096 (&basep)
3:  mov edi, 61; mov esi, 344; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.le close_fd
    mov edi, 0xAA0003F6; call a64_emit32    # mov x22, x0 (nread)
    mov edi, 0xD2800017; call a64_emit32    # mov x23, #0 (pos)

    # ent loop:
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB1602FF; call a64_emit32    # cmp x23, x22
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs read_loop
    mov edi, r13d; mov rsi, rbx; call a64_patch_b19
    mov edi, 0x8B3763F8; call a64_emit32    # add x24, sp, x23
    mov edi, 0x79402309; call a64_emit32    # ldrh w9, [x24, #16] (d_reclen)
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, r13d; mov rsi, rbx; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    mov edi, 0x91004F19; call a64_emit32    # add x25, x24, #19 (Linux d_name)
    jmp 5f
4:  mov edi, 0x91005719; call a64_emit32    # add x25, x24, #21 (macOS d_name)
5:  mov edi, 0x8B0902F7; call a64_emit32    # add x23, x23, x9
    # Skip "." and ".."
    mov edi, 0x3940032A; call a64_emit32    # ldrb w10, [x25]
    mov edi, 0x7100B95F; call a64_emit32    # cmp w10, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne add_ent
    mov edi, 0x3940072A; call a64_emit32    # ldrb w10, [x25, #1]
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, r13d; mov rsi, r12; call a64_patch_b19
    mov edi, 0x7100B95F; call a64_emit32    # cmp w10, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne add_ent
    mov edi, 0x39400B2A; call a64_emit32    # ldrb w10, [x25, #2]
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, r13d; mov rsi, r12; call a64_patch_b19
    # add_ent:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (len)
    mov edi, 0x91000740; call a64_emit32    # add x0, x26, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F8; call a64_emit32    # mov x24, x0 (dst)
    mov edi, 0xAA1903E1; call a64_emit32    # mov x1, x25 (src)
    mov edi, 0x91000742; call a64_emit32    # add x2, x26, #1
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (&out_vec)
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24 (str)
    mov edi, 0xD2800102; call a64_emit32    # mov x2, #8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # close_fd:
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked

    # done:
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0x914007FF; call a64_emit32    # add sp, sp, #4096
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_os_misc(): __rt_os_misc(x0=arg0, x1=op: 0=pid, 1=sleepMs, 2=cwd)
a64_emit_os_misc:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_OS_MISC * 8], rax

    # op == 0: pid
    mov edi, 0xF100003F; call a64_emit32    # cmp x1, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 172; mov esi, 20; call a64_emit_syscall
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: sleepMs
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax # b.le ret
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 10; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9ACA0809; call a64_emit32    # udiv x9, x0, x10 (sec)
    mov edi, 0x9B0A812B; call a64_emit32    # msub x11, x9, x10, x0 (ms rem)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 12; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0x9B0C7D6B; call a64_emit32    # mul x11, x11, x12 (nsec)
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0]
    mov edi, 0xF90007EB; call a64_emit32    # str x11, [sp, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 101; mov esi, 93; call a64_emit_syscall
    jmp 2f
1:  mov edi, 12; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9B0C7D6B; call a64_emit32    # mul x11, x11, x12 (usec)
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0]
    mov edi, 0xB9000BEB; call a64_emit32    # str w11, [sp, #8]
    mov edi, 0xB9000FFF; call a64_emit32    # str wzr, [sp, #12]
    mov edi, 0xD2800000; call a64_emit32    # x0=0
    mov edi, 0xD2800001; call a64_emit32    # x1=0
    mov edi, 0xD2800002; call a64_emit32    # x2=0
    mov edi, 0xD2800003; call a64_emit32    # x3=0
    mov edi, 0x910003E4; call a64_emit32    # mov x4, sp
    mov edi, 101; mov esi, 93; call a64_emit_syscall
2:  mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: cwd()
    mov edi, 0xA9BE7BFD; call a64_emit32    # stp x29, x30, [sp, #-32]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xD11083FF; call a64_emit32    # sub sp, sp, #1056
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 1; mov esi, 1024; call a64_mov_imm64
    mov edi, 17; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.le empty
    mov qword ptr [rbp - 16], 0
    jmp 4f
3:  lea rdi, [rip + .La64_dot]; mov esi, 1; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (fd)
    mov edi, 0xD2800641; call a64_emit32    # mov x1, #50 (F_GETPATH)
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp
    mov edi, 25; mov esi, 92; call a64_emit_syscall_checked
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (rc)
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax
4:  mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (len)
    mov edi, 0x91000660; call a64_emit32    # add x0, x19, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (dst)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x91000662; call a64_emit32    # add x2, x19, #1
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov r14, rax
    # empty:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19
    mov edi, dword ptr [rbp - 16]
    test edi, edi; jz 5f
    call a64_patch_b19
5:  mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0x911083FF; call a64_emit32    # add sp, sp, #1056
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C27BFD; call a64_emit32    # ldp x29, x30, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_os_exec(): __rt_os_exec(x0=cmd, x1=out_res, x2=op: 0=exec, 1=execOutput)
a64_emit_os_exec:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx; push r12; push r13; push r14; push r15
    lea rdi, [rip + .La64_sh]; mov esi, 7; call a64_add_rodata; mov dword ptr [rbp - 80], eax
    lea rdi, [rip + .La64_dashc]; mov esi, 2; call a64_add_rodata; mov dword ptr [rbp - 84], eax
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_OS_EXEC * 8], rax

    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xD10203FF; call a64_emit32    # sub sp, sp, #128
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (cmd)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (out_res)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (op)
    mov edi, 0x910003F8; call a64_emit32    # mov x24, sp (4096B chunk)
    mov edi, 0x914007FA; call a64_emit32    # add x26, sp, #4096 (128B locals)

    # If op==1, zero sb and create pipe
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax # cbz x21, fork
    mov edi, 0xF9000B5F; call a64_emit32    # str xzr, [x26, #16]
    mov edi, 0xF9000F5F; call a64_emit32    # str xzr, [x26, #24]
    mov edi, 0xF900135F; call a64_emit32    # str xzr, [x26, #32]
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26 (&fds)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 59; mov esi, 42; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.lt err
    jmp 2f
1:  mov edi, 59; mov esi, 42; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xB9000340; call a64_emit32    # str w0, [x26, #0]
    mov edi, 0xB9000741; call a64_emit32    # str w1, [x26, #4]
2:  mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # fork / clone
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xD2800220; call a64_emit32    # mov x0, #17 (SIGCHLD)
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
    mov edi, 220; mov esi, 2; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.lt fork_fail
    xor edi, edi; call a64_emit_cbnz_ph; mov r12, rax # cbnz x0, parent
    jmp 4f
3:  mov edi, 220; mov esi, 2; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.lt fork_fail
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax # cbz x1, parent (macOS fork)
4:
    # Child: redirect stdout if op==1
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xB9400340; call a64_emit32    # ldr w0, [x26, #0] (rd_fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xB9400740; call a64_emit32    # ldr w0, [x26, #4] (wr_fd)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (stdout)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 24; mov esi, 90; call a64_emit_syscall_checked
    mov edi, 0xB9400740; call a64_emit32    # ldr w0, [x26, #4]
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # execve("/bin/sh", ["/bin/sh", "-c", cmd, NULL], envp)
    mov edi, 9;  mov esi, dword ptr [rbp - 80]; call a64_emit_adr_rodata
    mov edi, 10; mov esi, dword ptr [rbp - 84]; call a64_emit_adr_rodata
    mov edi, 0xF9001749; call a64_emit32    # str x9, [x26, #40]
    mov edi, 0xF9001B4A; call a64_emit32    # str x10, [x26, #48]
    mov edi, 0xF9001F53; call a64_emit32    # str x19, [x26, #56]
    mov edi, 0xF900235F; call a64_emit32    # str xzr, [x26, #64]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF9400902; call a64_emit32    # ldr x2, [x8, #16] (envp)
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9 ("/bin/sh")
    mov edi, 0x9100A341; call a64_emit32    # add x1, x26, #40 (&argv)
    mov edi, 221; mov esi, 59; call a64_emit_syscall
    mov edi, 0xD2800FE0; call a64_emit32    # mov x0, #127
    mov edi, 94; mov esi, 1; call a64_emit_syscall

    # Parent:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0003F6; call a64_emit32    # mov x22, x0 (child pid)
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax # cbz x21, wait
    mov edi, 0xB9400740; call a64_emit32    # close wr_fd
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov rbx, qword ptr [rip + g_code_len]   # read loop
    mov edi, 0xB9400340; call a64_emit32    # ldr w0, [x26, #0] (rd_fd)
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24 (buf)
    mov edi, 2; mov esi, 4095; call a64_mov_imm64
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax # b.le rd_done
    mov edi, 0x38206B1F; call a64_emit32    # strb wzr, [x24, x0]
    mov edi, 0x91004340; call a64_emit32    # add x0, x26, #16 (&sb)
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24
    mov edi, HELPER_SB_APPEND; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b26
    # rd_done:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400340; call a64_emit32    # close rd_fd
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked

    # wait4(pid, &wstatus, 0, 0)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1603E0; call a64_emit32    # mov x0, x22 (pid)
    mov edi, 0x91002341; call a64_emit32    # add x1, x26, #8 (&wstatus)
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    mov edi, 260; mov esi, 7; call a64_emit_syscall_checked
    mov edi, 0xB9400B40; call a64_emit32    # ldr w0, [x26, #8]
    mov edi, 0x12001809; call a64_emit32    # and w9, w0, #0x7F
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax
    mov edi, 0x53087C00; call a64_emit32    # lsr w0, w0, #8
    mov edi, 0x12001C00; call a64_emit32    # and w0, w0, #0xFF
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x11020120; call a64_emit32    # add w0, w9, #128
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26

    # If op==0, return exit code in x0
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax
    mov edi, 0xAA0003F9; call a64_emit32    # mov x25, x0 (exit code)
    mov edi, 25; call a64_emit_cbnz_ph; mov r14, rax # cbnz x25, out_err
    mov edi, 0x91004340; call a64_emit32    # add x0, x26, #16 (&sb)
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # mov x22, x0 (str)
    mov edi, 0x91004340; call a64_emit32
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF9000696; call a64_emit32    # str x22, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    # out_err:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91004340; call a64_emit32
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0]
    mov edi, 0xF9000699; call a64_emit32    # str x25, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax

    # fork_fail:
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xB9400340; call a64_emit32; mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xB9400740; call a64_emit32; mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # err:
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0]
    mov edi, 0xF9000680; call a64_emit32    # str x0, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20

    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 0x910203FF; call a64_emit32    # add sp, sp, #128
    mov edi, 0x914007FF; call a64_emit32    # add sp, sp, #4096
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# Local ARM64 branch/syscall emitters used by epoll & sync helpers
.global a64_emit_bl_to
a64_emit_bl_to:
    sub edi, dword ptr [rip + g_code_len]
    sar edi, 2
    and edi, 0x03FFFFFF
    or edi, 0x94000000
    jmp a64_emit32

.global a64_emit_b_to
a64_emit_b_to:
    sub edi, dword ptr [rip + g_code_len]
    sar edi, 2
    and edi, 0x03FFFFFF
    or edi, 0x14000000
    jmp a64_emit32

a64_emit_futex_sys:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laef_mac
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 98; xor esi, esi; jmp a64_emit_syscall
.Laef_mac:
    # Darwin XNU __ulock_wait(515) / __ulock_wake(516):
    # Input: x0=addr, x1=op (0=WAIT, 1=WAKE), x2=val_or_cnt
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (save addr)
    mov edi, 0xAA0103EA; call a64_emit32    # mov x10, x1 (save op)
    xor edi, edi; mov esi, 0x01000001; call a64_mov_imm64 # x0 = UL_COMPARE_AND_WAIT | ULF_NO_ERRNO
    mov edi, 0xAA0903E1; call a64_emit32    # mov x1, x9 (addr)
    mov edi, 10; call a64_emit_cbz_ph; push rax # [1] cbz x10, .do_wait
    # WAKE: if x2 > 1 -> orr x0, x0, #0x100 (ULF_WAKE_ALL); x2 = 0
    mov edi, 0xF100045F; call a64_emit32    # cmp x2, #1
    mov edi, 13; call a64_emit_bcond_ph; push rax # [2] b.le .wk1
    mov edi, 0xB2780000; call a64_emit32    # orr x0, x0, #0x100 (ULF_WAKE_ALL)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2804090; call a64_emit32    # movz x16, #516 (SYS_ulock_wake)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    call a64_emit_b_ph; push rax            # [3] b .done
    # .do_wait:
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (infinite timeout)
    mov edi, 0xD2804070; call a64_emit32    # movz x16, #515 (SYS_ulock_wait)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [3]
    add rsp, 8                              # pop [1]
    ret

a64_emit_mmap_anon:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3 (PROT_RW)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xD2800443; call a64_emit32    # mov x3, #0x22 (Linux MAP_PRIVATE | MAP_ANONYMOUS)
    jmp 2f
1:  mov edi, 3; mov esi, 0x1002; call a64_mov_imm64 # x3 = Darwin MAP_PRIVATE | MAP_ANON
2:  mov edi, 0x92800004; call a64_emit32    # mov x4, #-1
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 222; mov esi, 197; jmp a64_emit_syscall_checked

# --- Linux ARM64 Non-Blocking epoll Helper ---
# HELPER_NET_EPOLL(x0=op, x1=a1, x2=a2, x3=a3, x4=a4) -> x0
# Note: ARM64 Linux struct epoll_event is 16 bytes (NOT packed): [0..3]=u32 events, [8..15]=u64 data!
a64_emit_net_epoll:
    push rbp
    mov rbp, rsp
    sub rsp, 64                             # [rbp-8..-48] dispatch branch patch offsets
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_EPOLL * 8], rax

    # Dispatch on x0 = 0..5
    mov edi, 0xF100001F; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 8], eax
    mov edi, 0xF100041F; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 12], eax
    mov edi, 0xF100081F; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 16], eax
    mov edi, 0xF1000C1F; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 20], eax
    mov edi, 0xF100101F; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 24], eax
    mov edi, 0xF100141F; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 28], eax
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Lne_a64_macos

    # op 0: setNonBlocking(x1=fd)
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7FF3; call a64_emit32    # stp x19, xzr, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (fd)
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2800061; call a64_emit32    # mov x1, #3 (F_GETFL)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 25; xor esi, esi; call a64_emit_syscall
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r12, rax # b.lt done
    mov edi, 9; mov esi, 0x800; call a64_mov_imm64 # x9 = O_NONBLOCK
    mov edi, 0xAA090002; call a64_emit32    # orr x2, x0, x9
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2800081; call a64_emit32    # mov x1, #4 (F_SETFL)
    mov edi, 25; xor esi, esi; call a64_emit_syscall
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA8C17FF3; call a64_emit32    # ldp x19, xzr, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 1: epollCreate()
    mov edi, dword ptr [rbp - 12]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    xor edi, edi; mov esi, 0x80000; call a64_mov_imm64 # EPOLL_CLOEXEC
    mov edi, 20; xor esi, esi; call a64_emit_syscall   # SYS_epoll_create1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 2: epollAdd / op 3: epollMod (x1=epfd, x2=fd, x3=ev)
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1 (EPOLL_CTL_ADD)
    call a64_emit_b_ph; mov r12, rax
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800069; call a64_emit32    # mov x9, #3 (EPOLL_CTL_MOD)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16 (16B ARM64 struct epoll_event)
    mov edi, 3; call a64_emit_cbnz_ph; mov r12, rax
    mov edi, 0xD2800023; call a64_emit32    # mov x3, #1 (default EPOLLIN)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xB90003E3; call a64_emit32    # str w3, [sp, #0] (events)
    mov edi, 0xF90007E2; call a64_emit32    # str x2, [sp, #8] (data.u64 = fd)
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1 (epfd)
    mov edi, 0xAA0903E1; call a64_emit32    # mov x1, x9 (op)
    mov edi, 0x910003E3; call a64_emit32    # mov x3, sp (&ev)
    mov edi, 21; xor esi, esi; call a64_emit_syscall   # SYS_epoll_ctl
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 4: epollDel(x1=epfd, x2=fd)
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD2800041; call a64_emit32    # mov x1, #2 (EPOLL_CTL_DEL)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 21; xor esi, esi; call a64_emit_syscall
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 5: epollWait(x1=epfd, x2=out_fds_ptr, x3=out_len, x4=timeout_ms)
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9015BF5; call a64_emit32    # stp x21, x22, [sp, #16]
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096 (256 * 16B epoll_event)
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (epfd)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (out_fds_ptr)
    mov edi, 0xAA0303F5; call a64_emit32    # mov x21, x3 (out_len)
    mov edi, 0xAA0403F6; call a64_emit32    # mov x22, x4 (timeout_ms)
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax # b.le w_zero
    mov edi, 0xF10402BF; call a64_emit32    # cmp x21, #256
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax  # b.ls 1f
    mov edi, 0xD2802015; call a64_emit32    # mov x21, #256
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]   # .retry:
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (epfd)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&events)
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21 (maxevents)
    mov edi, 0xAA1603E3; call a64_emit32    # mov x3, x22 (timeout_ms)
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0 (sigmask=NULL)
    mov edi, 0xD2800105; call a64_emit32    # mov x5, #8 (sigsetsize)
    mov edi, 22; xor esi, esi; call a64_emit_syscall   # SYS_epoll_pwait
    mov edi, 0xB100101F; call a64_emit32    # cmn x0, #4 (-EINTR?)
    xor edi, edi; call a64_emit_bcond_ph    # b.eq .retry
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax # b.le w_ret
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0 (i)
    mov edi, 0x910003EB; call a64_emit32    # mov x11, sp
    mov r14, qword ptr [rip + g_code_len]   # .loop:
    mov edi, 0xEB00013F; call a64_emit32    # cmp x9, x0
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax  # b.hs w_ret
    mov edi, 0x8B09116A; call a64_emit32    # add x10, x11, x9, lsl #4 (&events[i])
    mov edi, 0xF940054A; call a64_emit32    # ldr x10, [x10, #8] (events[i].data)
    mov edi, 0xF8297A8A; call a64_emit32    # str x10, [x20, x9, lsl #3]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, r14d; call a64_emit_b_to
    # w_zero:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    # w_ret:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x914007FF; call a64_emit32    # add sp, sp, #4096
    mov edi, 0xA9415BF5; call a64_emit32    # ldp x21, x22, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    jmp .Lne_a64_done

    # --- macOS ARM64 kqueue implementation of HELPER_NET_EPOLL ---
.Lne_a64_macos:
    # op 0: setNonBlocking(x1=fd)
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7FF3; call a64_emit32
    mov edi, 0xAA0103F3; call a64_emit32
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD2800061; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
    xor edi, edi; mov esi, 92; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB27E0002; call a64_emit32    # orr x2, x0, #0x4 (Darwin O_NONBLOCK)
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD2800081; call a64_emit32
    xor edi, edi; mov esi, 92; call a64_emit_syscall_checked
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 1: epollCreate() -> kqueue()
    mov edi, dword ptr [rbp - 12]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    xor edi, edi; mov esi, 362; call a64_emit_syscall_checked
    mov edi, 0xD65F03C0; call a64_emit32

    # op 2/3: epollAdd/Mod -> kevent
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10083FF; call a64_emit32
    mov edi, 0xF90003E2; call a64_emit32
    mov edi, 0x92800009; call a64_emit32
    mov edi, 0xF100107F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x92800029; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x790013E9; call a64_emit32
    mov edi, 0xD28000A9; call a64_emit32
    mov edi, 0x7201007F; call a64_emit32
    xor edi, edi; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB27B0129; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x790017E9; call a64_emit32
    mov edi, 0xB9000FFF; call a64_emit32
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xF9000FE2; call a64_emit32
    mov edi, 0xAA0103E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0xD2800022; call a64_emit32
    mov edi, 0xD2800003; call a64_emit32
    mov edi, 0xD2800004; call a64_emit32
    mov edi, 0xD2800005; call a64_emit32
    xor edi, edi; mov esi, 363; call a64_emit_syscall_checked
    mov edi, 0x910083FF; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 4: epollDel -> kevent EV_DELETE
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10083FF; call a64_emit32
    mov edi, 0xF90003E2; call a64_emit32
    mov edi, 0x92800009; call a64_emit32
    mov edi, 0x790013E9; call a64_emit32
    mov edi, 0xD2800049; call a64_emit32
    mov edi, 0x790017E9; call a64_emit32
    mov edi, 0xB9000FFF; call a64_emit32
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xF9000FFF; call a64_emit32
    mov edi, 0xAA0103E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0xD2800022; call a64_emit32
    mov edi, 0xD2800003; call a64_emit32
    mov edi, 0xD2800004; call a64_emit32
    mov edi, 0xD2800005; call a64_emit32
    xor edi, edi; mov esi, 363; call a64_emit_syscall_checked
    mov edi, 0x910083FF; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 5: epollWait -> kevent (256 events)
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32
    mov edi, 0xA9015BF5; call a64_emit32
    mov edi, 0xD1400BFF; call a64_emit32
    mov edi, 0xD10043FF; call a64_emit32
    mov edi, 0xAA0103F3; call a64_emit32
    mov edi, 0xAA0203F4; call a64_emit32
    mov edi, 0xAA0303F5; call a64_emit32
    mov edi, 0xAA0403F6; call a64_emit32
    mov edi, 0xF10002BF; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF10402BF; call a64_emit32
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xD2802015; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF10002DF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xD2807D09; call a64_emit32
    mov edi, 0x9AC90ACA; call a64_emit32
    mov edi, 0x9B09D94B; call a64_emit32
    mov edi, 12; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0x9B0C7D6B; call a64_emit32
    mov edi, 0xF90003EA; call a64_emit32
    mov edi, 0xF90007EB; call a64_emit32
    mov edi, 0x910003F6; call a64_emit32
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800016; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD2800001; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
    mov edi, 0x910043E3; call a64_emit32
    mov edi, 0xAA1503E4; call a64_emit32
    mov edi, 0xAA1603E5; call a64_emit32
    xor edi, edi; mov esi, 363; call a64_emit_syscall_checked
    mov edi, 0xB100101F; call a64_emit32
    xor edi, edi; call a64_emit_bcond_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xD2800009; call a64_emit32
    mov edi, 0x910043EB; call a64_emit32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB00013F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x8B09156A; call a64_emit32
    mov edi, 0xF940014A; call a64_emit32
    mov edi, 0xF8297A8A; call a64_emit32
    mov edi, 0x91000529; call a64_emit32
    mov edi, r14d; call a64_emit_b_to
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x910043FF; call a64_emit32
    mov edi, 0x91400BFF; call a64_emit32
    mov edi, 0xA9415BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
.Lne_a64_done:

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 NEON Overlapping Safe Bulk Byte Copy ---
# HELPER_NET_COPY_BYTES(x0=dst_ptr, x1=dst_cap, x2=dstOff, x3=src_ptr, x4=src_cap, x5=len) -> x0=dstOff+copied
a64_emit_net_copy_bytes:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_COPY_BYTES * 8], rax

    mov edi, 0xF100005F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov dword ptr [rbp - 4], eax
    mov edi, 0xEB01005F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov dword ptr [rbp - 8], eax
    mov edi, 0xF10000BF; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov dword ptr [rbp - 12], eax
    mov edi, 0xCB020029; call a64_emit32
    mov edi, 0xEB0900BF; call a64_emit32
    mov edi, 0x9A8930A5; call a64_emit32
    mov edi, 0xEB0400BF; call a64_emit32
    mov edi, 0x9A8430A5; call a64_emit32
    mov edi, 0x8B050046; call a64_emit32
    mov edi, 0x8B020000; call a64_emit32
    # 16..32B overlapping NEON (zero loops, zero byte tail!)
    mov edi, 0xF10040BF; call a64_emit32
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF10080BF; call a64_emit32
    mov edi, 8; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x3DC00060; call a64_emit32
    mov edi, 0xD10040A9; call a64_emit32
    mov edi, 0x3CE96861; call a64_emit32
    mov edi, 0x3D800000; call a64_emit32
    mov edi, 0x3CA96801; call a64_emit32
    mov edi, 0xAA0603E0; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # 33..64B overlapping NEON (zero loops, zero byte tail!)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF10100BF; call a64_emit32
    mov edi, 8; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xAD400460; call a64_emit32
    mov edi, 0xD10080A9; call a64_emit32
    mov edi, 0x8B09006A; call a64_emit32
    mov edi, 0x8B09000B; call a64_emit32
    mov edi, 0xAD400D42; call a64_emit32
    mov edi, 0xAD000400; call a64_emit32
    mov edi, 0xAD000D62; call a64_emit32
    mov edi, 0xAA0603E0; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # 64B/iter NEON loop
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF10100BF; call a64_emit32
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xACC10460; call a64_emit32
    mov edi, 0xACC10C62; call a64_emit32
    mov edi, 0xAC810400; call a64_emit32
    mov edi, 0xAC810C02; call a64_emit32
    mov edi, 0xD10100A5; call a64_emit32
    mov edi, ebx; call a64_emit_b_to
    # 32B tail
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF10080BF; call a64_emit32
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xACC10460; call a64_emit32
    mov edi, 0xAC810400; call a64_emit32
    mov edi, 0xD10080A5; call a64_emit32
    # 16B tail
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF10040BF; call a64_emit32
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x3CC10460; call a64_emit32
    mov edi, 0x3C810400; call a64_emit32
    mov edi, 0xD10040A5; call a64_emit32
    # 8B tail
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xF10020BF; call a64_emit32
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF8408469; call a64_emit32
    mov edi, 0xF8008409; call a64_emit32
    mov edi, 0xD10020A5; call a64_emit32
    # 1B tail
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 5; call a64_emit_cbz_ph; mov r13, rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x38401469; call a64_emit32
    mov edi, 0x38001409; call a64_emit32
    mov edi, 0xD10004A5; call a64_emit32
    mov edi, 5; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0603E0; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 4]; call a64_patch_b19
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19
    mov edi, 0xAA0203E0; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 NEON 16-Byte SIMD "\r\n\r\n" Scanner ---
a64_emit_net_find_hdr:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_FIND_HDR * 8], rax

    mov edi, 0xF100005F; call a64_emit32
    mov edi, 0x9A9FA042; call a64_emit32
    mov edi, 0xEB01007F; call a64_emit32
    mov edi, 0x9A813063; call a64_emit32
    mov edi, 0xCB020069; call a64_emit32
    mov edi, 0xF100113F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov dword ptr [rbp - 4], eax
    mov edi, 0x8B030006; call a64_emit32
    mov edi, 0x8B020007; call a64_emit32
    mov edi, 0x91000CE7; call a64_emit32
    mov edi, 0x4F00E542; call a64_emit32
    mov edi, 0x528141AC; call a64_emit32
    mov edi, 0x72A141AC; call a64_emit32

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x910040E8; call a64_emit32
    mov edi, 0xEB06011F; call a64_emit32
    mov edi, 8; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x3DC000E0; call a64_emit32
    mov edi, 0x6E228C01; call a64_emit32
    mov edi, 0x0F0C8421; call a64_emit32
    mov edi, 0x9E660029; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xDAC0012A; call a64_emit32
    mov edi, 0xDAC0114A; call a64_emit32
    mov edi, 0xD342FD4A; call a64_emit32
    mov edi, 0x8B0A00EB; call a64_emit32
    mov edi, 0xB85FD16D; call a64_emit32
    mov edi, 0x6B0C01BF; call a64_emit32
    xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 8], eax
    mov edi, 0xD37EF54A; call a64_emit32
    mov edi, 0xD28001ED; call a64_emit32
    mov edi, 0x9ACA21AD; call a64_emit32
    mov edi, 0x8A2D0129; call a64_emit32
    mov edi, 9; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910040E7; call a64_emit32
    mov edi, ebx; call a64_emit_b_to

    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600FF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov dword ptr [rbp - 12], eax
    mov edi, 0x394000E9; call a64_emit32
    mov edi, 0x7100293F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xB85FD0ED; call a64_emit32
    mov edi, 0x6B0C01BF; call a64_emit32
    xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 16], eax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910004E7; call a64_emit32
    mov edi, ebx; call a64_emit_b_to

    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB000160; call a64_emit32
    mov edi, 0x91000400; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0000E0; call a64_emit32
    mov edi, 0x91000400; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 4]; call a64_patch_b19
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 NEON Overlapping Safe Byte-Range Equality ---
# HELPER_NET_EQ_BYTES(x0=buf_ptr, x1=buf_cap, x2=offA, x3=offB, x4=len) -> x0=1/0
a64_emit_net_eq_bytes:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_EQ_BYTES * 8], rax

    mov edi, 0xF100009F; call a64_emit32    # cmp x4, #0
    mov edi, 11; call a64_emit_bcond_ph; mov dword ptr [rbp - 4], eax  # b.lt ret_false
    xor edi, edi; call a64_emit_bcond_ph; mov dword ptr [rbp - 8], eax # b.eq ret_true
    mov edi, 0xF100005F; call a64_emit32    # cmp x2, #0
    mov edi, 11; call a64_emit_bcond_ph; mov dword ptr [rbp - 12], eax # b.lt ret_false
    mov edi, 0xF100007F; call a64_emit32    # cmp x3, #0
    mov edi, 11; call a64_emit_bcond_ph; mov dword ptr [rbp - 16], eax # b.lt ret_false
    mov edi, 0x8B040049; call a64_emit32    # add x9, x2, x4
    mov edi, 0xEB01013F; call a64_emit32    # cmp x9, x1
    mov edi, 8; call a64_emit_bcond_ph; mov dword ptr [rbp - 20], eax  # b.hi ret_false
    mov edi, 0x8B040069; call a64_emit32    # add x9, x3, x4
    mov edi, 0xEB01013F; call a64_emit32    # cmp x9, x1
    mov edi, 8; call a64_emit_bcond_ph; mov dword ptr [rbp - 24], eax  # b.hi ret_false
    mov edi, 0x8B020006; call a64_emit32    # add x6, x0, x2 (pA)
    mov edi, 0x8B030007; call a64_emit32    # add x7, x0, x3 (pB)
    # 16..32B NEON overlapping compare
    mov edi, 0xF100409F; call a64_emit32    # cmp x4, #16
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax # b.lo .L8
    mov edi, 0xF100809F; call a64_emit32    # cmp x4, #32
    mov edi, 8; call a64_emit_bcond_ph; mov r12, rax # b.hi .Lchk64
    mov edi, 0x3DC000C0; call a64_emit32    # ldr q0, [x6]
    mov edi, 0x3DC000E1; call a64_emit32    # ldr q1, [x7]
    mov edi, 0x6E211C00; call a64_emit32    # eor.16b v0, v0, v1
    mov edi, 0xD1004089; call a64_emit32    # sub x9, x4, #16
    mov edi, 0x3CE968C2; call a64_emit32    # ldr q2, [x6, x9]
    mov edi, 0x3CE968E3; call a64_emit32    # ldr q3, [x7, x9]
    mov edi, 0x6E231C42; call a64_emit32    # eor.16b v2, v2, v3
    mov edi, 0x4EA21C00; call a64_emit32    # orr.16b v0, v0, v2
    mov edi, 0x9E660009; call a64_emit32    # fmov x9, d0
    mov edi, 0x4E183C0A; call a64_emit32    # mov.d x10, v0[1]
    mov edi, 0xAA0A0129; call a64_emit32    # orr x9, x9, x10
    mov edi, 0xF100013F; call a64_emit32    # cmp x9, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # 33..64B NEON overlapping compare (covers 37..64B HTTP requests in ~2.5ns!)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF101009F; call a64_emit32    # cmp x4, #64
    mov edi, 8; call a64_emit_bcond_ph; mov r12, rax # b.hi .L32loop
    mov edi, 0xAD4004C0; call a64_emit32    # ldp q0, q1, [x6]
    mov edi, 0xAD400CE2; call a64_emit32    # ldp q2, q3, [x7]
    mov edi, 0x6E221C00; call a64_emit32    # eor.16b v0, v0, v2
    mov edi, 0x6E231C21; call a64_emit32    # eor.16b v1, v1, v3
    mov edi, 0x4EA11C00; call a64_emit32    # orr.16b v0, v0, v1
    mov edi, 0xD1008089; call a64_emit32    # sub x9, x4, #32
    mov edi, 0x8B0900CA; call a64_emit32    # add x10, x6, x9
    mov edi, 0x8B0900EB; call a64_emit32    # add x11, x7, x9
    mov edi, 0xAD400D42; call a64_emit32    # ldp q2, q3, [x10]
    mov edi, 0xAD401564; call a64_emit32    # ldp q4, q5, [x11]
    mov edi, 0x6E241C42; call a64_emit32    # eor.16b v2, v2, v4
    mov edi, 0x6E251C63; call a64_emit32    # eor.16b v3, v3, v5
    mov edi, 0x4EA21C00; call a64_emit32    # orr.16b v0, v0, v2
    mov edi, 0x4EA31C00; call a64_emit32    # orr.16b v0, v0, v3
    mov edi, 0x9E660009; call a64_emit32    # fmov x9, d0
    mov edi, 0x4E183C0A; call a64_emit32    # mov.d x10, v0[1]
    mov edi, 0xAA0A0129; call a64_emit32    # orr x9, x9, x10
    mov edi, 0xF100013F; call a64_emit32    # cmp x9, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # .L32loop:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF100809F; call a64_emit32    # cmp x4, #32
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax # b.lo .L8
    mov edi, 0xACC104C0; call a64_emit32    # ldp q0, q1, [x6], #32
    mov edi, 0xACC10CE2; call a64_emit32    # ldp q2, q3, [x7], #32
    mov edi, 0x6E221C00; call a64_emit32
    mov edi, 0x6E231C21; call a64_emit32
    mov edi, 0x4EA11C00; call a64_emit32
    mov edi, 0x9E660009; call a64_emit32
    mov edi, 0x4E183C0A; call a64_emit32
    mov edi, 0xAA0A0129; call a64_emit32
    mov edi, 9; call a64_emit_cbnz_ph; mov dword ptr [rbp - 28], eax # cbnz x9, ret_false
    mov edi, 0xD1008084; call a64_emit32    # sub x4, x4, #32
    mov edi, ebx; call a64_emit_b_to
    # .L8:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF100209F; call a64_emit32    # cmp x4, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax # b.lo .L1
    mov edi, 0xF84084C9; call a64_emit32    # ldr x9, [x6], #8
    mov edi, 0xF84084EA; call a64_emit32    # ldr x10, [x7], #8
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 1; call a64_emit_bcond_ph; mov dword ptr [rbp - 32], eax # b.ne ret_false
    mov edi, 0xD1002084; call a64_emit32    # sub x4, x4, #8
    mov edi, ebx; call a64_emit_b_to
    # .L1:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 4; call a64_emit_cbz_ph; mov r13, rax # cbz x4, ret_true
    mov edi, 0x384014C9; call a64_emit32    # ldrb w9, [x6], #1
    mov edi, 0x384014EA; call a64_emit32    # ldrb w10, [x7], #1
    mov edi, 0x6B0A013F; call a64_emit32    # cmp w9, w10
    mov edi, 1; call a64_emit_bcond_ph; mov dword ptr [rbp - 36], eax # b.ne ret_false
    mov edi, 0xD1000484; call a64_emit32    # sub x4, x4, #1
    mov edi, ebx; call a64_emit_b_to
    # ret_true:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # ret_false:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 4]; call a64_patch_b19
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 20]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 28]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 36]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 Native Batch UDP Helper (macOS recvmsg_x/sendmsg_x | Linux recvmmsg/sendmmsg) ---
# HELPER_NET_UDP_BATCH(x0=fd|(isSend<<32), x1=bufs_ptr, x2=peers_ptr, x3=lens_ptr, x4=count, x5=stride) -> x0
a64_emit_net_udp_batch:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_UDP_BATCH * 8], rax

    # Prologue: save x29,x30,x19..x24 (64B) + reserve 2560B (2048B msgs + 512B iovs)
    mov edi, 0xA9BC7BFD; call a64_emit32    # stp x29, x30, [sp, #-64]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xD12803FF; call a64_emit32    # sub sp, sp, #2560
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (fd | (isSend << 32))
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (bufs_ptr)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (peers_ptr)
    mov edi, 0xAA0303F6; call a64_emit32    # mov x22, x3 (lens_ptr)
    mov edi, 0xAA0403F7; call a64_emit32    # mov x23, x4 (count 1..32)
    mov edi, 0xAA0503F8; call a64_emit32    # mov x24, x5 (stride)

    # Populate msgs[0..count-1] & iovs[0..count-1] (hoisted constants + stp paired stores!)
    mov edi, 0x910003EC; call a64_emit32    # mov x12, sp (&msgs[0])
    mov edi, 0xD280000B; call a64_emit32    # mov x11, #0 (i = 0)
    mov edi, 0xD360FE69; call a64_emit32    # lsr x9, x19, #32 (isSend)
    mov edi, 0xD2800031; call a64_emit32    # mov x17, #1 (hoisted msg_iovlen = 1)
    mov rbx, qword ptr [rip + g_code_len]   # .Lsetup:
    mov edi, 0xEB17017F; call a64_emit32    # cmp x11, x23
    mov edi, 2; call a64_emit_bcond_ph; mov r12, rax # b.hs .Ldo_sys
    # Compute msg_ptr in x10: macOS 56B (msghdr_x), Linux 64B (mmsghdr)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0x8B0B198A; call a64_emit32    # add x10, x12, x11, lsl #6 (i * 64)
    jmp 2f
1:  mov edi, 0xD2800710; call a64_emit32    # mov x16, #56
    mov edi, 0x9B10316A; call a64_emit32    # madd x10, x11, x16, x12 (sp + i*56)
2:  mov edi, 0x9B18516D; call a64_emit32    # madd x13, x11, x24, x20 (bufs + i*stride)
    mov edi, 0x8B0B12AE; call a64_emit32    # add x14, x21, x11, lsl #4 (peers + i*16)
    mov edi, 0x912003EF; call a64_emit32    # add x15, sp, #2048
    mov edi, 0x8B0B11EF; call a64_emit32    # add x15, x15, x11, lsl #4 (&iovs[i])
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax # cbnz x9, .Lsend_len
    mov edi, 0xA90061ED; call a64_emit32    # stp x13, x24, [x15, #0] (iov_base, recv iov_len=stride)
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90001ED; call a64_emit32    # str x13, [x15, #0] (iov_base)
    mov edi, 0xF86B7AD0; call a64_emit32    # ldr x16, [x22, x11, lsl #3] (lens[i])
    mov edi, 0xF100021F; call a64_emit32    # cmp x16, #0
    mov edi, 0x9A9FA210; call a64_emit32    # csel x16, x16, xzr, ge
    mov edi, 0xEB18021F; call a64_emit32    # cmp x16, x24
    mov edi, 0x9A983210; call a64_emit32    # csel x16, x16, x24, lo
    mov edi, 0xF90005F0; call a64_emit32    # str x16, [x15, #8] (send iov_len = clamped lens[i])
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xD2800210; call a64_emit32    # mov x16, #16 (msg_namelen)
    mov edi, 0xA900414E; call a64_emit32    # stp x14, x16, [x10, #0]  (msg_name, msg_namelen)
    mov edi, 0xA901454F; call a64_emit32    # stp x15, x17, [x10, #16] (msg_iov, msg_iovlen=1)
    mov edi, 0xA9027D5F; call a64_emit32    # stp xzr, xzr, [x10, #32] (ctrl=0, ctrllen/flags=0)
    mov edi, 0xF900195F; call a64_emit32    # str xzr, [x10, #48] (datalen/pad=0)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xF9001D5F; call a64_emit32    # str xzr, [x10, #56] (Linux mmsghdr.msg_len=0)
3:  mov edi, 0x9100056B; call a64_emit32    # add x11, x11, #1
    mov edi, ebx; call a64_emit_b_to

    # .Ldo_sys:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92407A60; call a64_emit32    # and x0, x19, #0x7fffffff (fd)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&msgs[0])
    mov edi, 0xAA1703E2; call a64_emit32    # mov x2, x23 (count)
    mov edi, 0xD360FE69; call a64_emit32    # lsr x9, x19, #32 (isSend)
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax # cbnz x9, .Ldo_send

    # --- RECV BATCH ---
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    mov edi, 0xD2800803; call a64_emit32    # mov x3, #0x40 (Linux MSG_DONTWAIT)
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0 (timeout = NULL)
    mov edi, 243; xor esi, esi; call a64_emit_syscall_checked # SYS_recvmmsg
    jmp 5f
4:  mov edi, 0xD2801003; call a64_emit32    # mov x3, #0x80 (Darwin MSG_DONTWAIT)
    xor edi, edi; mov esi, 480; call a64_emit_syscall_checked # SYS_recvmsg_x
5:  mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax # b.le .Ldone
    # Copy received datagram lengths into lens[0..x0-1]
    mov edi, 0x910003EC; call a64_emit32    # mov x12, sp
    mov edi, 0xD280000B; call a64_emit32    # mov x11, #0
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xEB00017F; call a64_emit32    # cmp x11, x0
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs .Ldone
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 6f
    mov edi, 0x8B0B198A; call a64_emit32    # add x10, x12, x11, lsl #6
    mov edi, 0xB9403950; call a64_emit32    # ldr w16, [x10, #56] (Linux msg_len)
    jmp 7f
6:  mov edi, 0xD2800710; call a64_emit32    # mov x16, #56
    mov edi, 0x9B10316A; call a64_emit32    # madd x10, x11, x16, x12
    mov edi, 0xF9401950; call a64_emit32    # ldr x16, [x10, #48] (Darwin msg_datalen)
7:  mov edi, 0xF82B7AD0; call a64_emit32    # str x16, [x22, x11, lsl #3]
    mov edi, 0x9100056B; call a64_emit32    # add x11, x11, #1
    mov edi, ebx; call a64_emit_b_to

    # --- SEND BATCH ---
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 8f
    mov edi, 0xD2880003; call a64_emit32    # mov x3, #0x4000 (Linux MSG_NOSIGNAL)
    mov edi, 269; xor esi, esi; call a64_emit_syscall_checked # SYS_sendmmsg
    jmp 9f
8:  mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    xor edi, edi; mov esi, 481; call a64_emit_syscall_checked # SYS_sendmsg_x
9:
    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x912803FF; call a64_emit32    # add sp, sp, #2560
    mov edi, 0xA94363F7; call a64_emit32    # ldp x23, x24, [sp, #48]
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C47BFD; call a64_emit32    # ldp x29, x30, [sp], #64
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- Linux ARM64 Zero-Libc Concurrency Helper ("sync": clone/futex Threads, LL/SC Atomics, Mutex, MPMC Channel) ---
# HELPER_SYNC_OP(x0=op, x1=a1, x2=a2, x3=a3) -> x0
a64_emit_sync_op:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    jmp a64_win_emit_sync_op
1:  push rbp
    mov rbp, rsp
    sub rsp, 128                            # [rbp-4..-72]=17 dispatch patches, [rbp-80]=mlock_off, [rbp-84]=munlock_off
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], rax

    # Dispatch on x0 = 0..16
    xor ebx, ebx
.Laso_disp:
    cmp ebx, 17; jae .Laso_disp_def
    mov edi, ebx; shl edi, 10; or edi, 0xF100001F; call a64_emit32 # cmp x0, #ebx
    xor edi, edi; call a64_emit_bcond_ph    # b.eq op_k
    lea rcx, [rbp - 4]
    mov rdx, rbx; neg rdx
    mov dword ptr [rcx + rdx * 4], eax
    inc ebx; jmp .Laso_disp
.Laso_disp_def:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 0: spawn(x1=fn_ptr, x2=arg) -> x0=handle (1 MiB mmap TCB + stack)
    mov edi, dword ptr [rbp - 4]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9017BF5; call a64_emit32    # stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (fn_ptr)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (arg)
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax # b.le sp_fail
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (TCB)
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB9000269; call a64_emit32    # str w9, [x19, #0] (running / cleartid = 1)
    mov edi, 0xF9000674; call a64_emit32    # str x20, [x19, #8] (fn_ptr)
    mov edi, 0xF9000A75; call a64_emit32    # str x21, [x19, #16] (arg)
    mov edi, 0xF9000E7F; call a64_emit32    # str xzr, [x19, #24] (ret_val)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laso_sp_mac
    mov edi, 1; mov esi, 0x100000 - 16; call a64_mov_imm64
    mov edi, 0x8B010261; call a64_emit32    # add x1, x19, x1 (child_stack)
    mov edi, 0xF9000033; call a64_emit32    # str x19, [x1, #0] (TCB on child stack)
    xor edi, edi; mov esi, CLONE_PAR_FLAGS | 0x40000; call a64_mov_imm64 # x0 = flags (+ CLONE_SYSVSEM for Linux/QEMU)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0 (ptid)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (tls — ARM64 CONFIG_CLONE_BACKWARDS!)
    mov edi, 0xAA1303E4; call a64_emit32    # mov x4, x19 (ctid = &tcb.cleartid)
    mov edi, 220; xor esi, esi; call a64_emit_syscall  # SYS_clone
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax   # cbz x0, .child
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r14, rax  # b.lt sp_unmap
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (handle)
    mov edi, 0xA9417BF5; call a64_emit32    # ldp x21, x30, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # .child:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94003F3; call a64_emit32    # ldr x19, [sp, #0] (TCB)
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xF9400A60; call a64_emit32    # ldr x0, [x19, #16] (arg)
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (fn_ptr)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    mov edi, 0xF9000E60; call a64_emit32    # str x0, [x19, #24] (ret_val)
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 93; xor esi, esi; call a64_emit_syscall   # SYS_exit (thread only!)
    jmp .Laso_sp_common_fail
.Laso_sp_mac:
    # Darwin ARM64: zero-libc Mach thread_create_running (msgh_id=3412) via mach_msg2_trap (-47)
    # TCB[0]=running, [4]=thr_port, [8]=fn_ptr, [16]=arg, [24]=ret_val, [32..344]=312B Mach msg
    mov edi, 0x92800370; call a64_emit32    # movn x16, #27 (-28 = mach_task_self_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (task)
    mov edi, 0x92800330; call a64_emit32    # movn x16, #25 (-26 = mach_reply_port_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (reply)
    # Fill 312B thread_create_running request at [x19 + 32] (zeroed by mmap MAP_ANON)
    mov edi, 0x91008260; call a64_emit32    # add x0, x19, #32 (buf)
    mov edi, 9; mov esi, 0x1513; call a64_mov_imm64
    mov edi, 0xB9000009; call a64_emit32    # w[0] = 0x1513
    mov edi, 9; mov esi, 312; call a64_mov_imm64
    mov edi, 0xB9000409; call a64_emit32    # w[1] = 312
    mov edi, 0xB9000814; call a64_emit32    # w[2] = task
    mov edi, 0xB9000C15; call a64_emit32    # w[3] = reply
    mov edi, 9; mov esi, 3412; call a64_mov_imm64
    mov edi, 0xB9001409; call a64_emit32    # w[5] = 3412
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xB9001C09; call a64_emit32    # w[7] = 1 (NDR)
    mov edi, 0xD28000C9; call a64_emit32    # mov x9, #6 (ARM_THREAD_STATE64)
    mov edi, 0xB9002009; call a64_emit32    # w[8] = 6
    mov edi, 0xD2800889; call a64_emit32    # mov x9, #68 (ARM_THREAD_STATE64_COUNT)
    mov edi, 0xB9002409; call a64_emit32    # w[9] = 68
    # arm_thread_state64 at buf + 40: st[0]=tcb, st[31]=stack_top, st[32]=child_pc
    mov edi, 0xF9001413; call a64_emit32    # [buf+40] st[0] (x0) = x19 (tcb)
    mov edi, 9; mov esi, 0x100000 - 16; call a64_mov_imm64
    mov edi, 0x8B090269; call a64_emit32    # add x9, x19, x9 (stack_top)
    mov edi, 0xF9009009; call a64_emit32    # [buf+40+248=288] st[31] (sp) = x9
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x10000009; call a64_emit32    # adr x9, .mac_child (patched below)
    mov edi, 0xF9009409; call a64_emit32    # [buf+40+256=296] st[32] (pc) = x9
    # mach_msg2_trap(x0=buf, x1=0x200000003, x2=0x13800001513, x3=(reply<<32)|task, x4=0xD5400000000, x5=reply<<32, x6=48, x7=0)
    mov edi, 1; movabs rsi, 0x200000003; call a64_mov_imm64
    mov edi, 2; movabs rsi, 0x13800001513; call a64_mov_imm64
    mov edi, 0xAA158283; call a64_emit32    # orr x3, x20, x21, lsl #32
    mov edi, 4; movabs rsi, 0xD5400000000; call a64_mov_imm64
    mov edi, 0xD3607EA5; call a64_emit32    # lsl x5, x21, #32
    mov edi, 0xD2800606; call a64_emit32    # mov x6, #48
    mov edi, 0xD2800007; call a64_emit32    # mov x7, #0
    mov edi, 0x928005D0; call a64_emit32    # movn x16, #46 (-47 = mach_msg2_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xB9000660; call a64_emit32    # str w0, [x19, #4] (stash kr across deallocate)
    # Deallocate reply port: mach_port_deallocate(task, reply)
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21
    mov edi, 0x92800230; call a64_emit32    # movn x16, #17 (-18 = mach_port_deallocate_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (reload kr)
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax # cbnz x9, sp_unmap
    # Save returned thr_port from [x19 + 32 + 28 = x19 + 60] into [x19 + 4]
    mov edi, 0xB9403E69; call a64_emit32    # ldr w9, [x19, #60]
    mov edi, 0xB9000669; call a64_emit32    # str w9, [x19, #4]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (handle)
    mov edi, 0xA9417BF5; call a64_emit32    # ldp x21, x30, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # .mac_child(x0=tcb): patch adr x9 above!
    mov rdx, qword ptr [rip + g_code_len]
    sub edx, r13d                           # byte delta
    push r14
    mov r14, qword ptr [rip + g_code_buf]
    mov eax, edx
    and eax, 3; shl eax, 29                 # immlo
    mov ecx, edx
    shr ecx, 2; and ecx, 0x7FFFF; shl ecx, 5 # immhi
    or eax, ecx; or eax, 0x10000009         # adr x9, .mac_child
    mov dword ptr [r14 + r13], eax
    pop r14
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (tcb)
    mov edi, 0xF9400A60; call a64_emit32    # ldr x0, [x19, #16] (arg)
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (fn_ptr)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    mov edi, 0xF9000E60; call a64_emit32    # str x0, [x19, #24] (ret_val)
    mov edi, 0x889FFE7F; call a64_emit32    # stlr wzr, [x19, #0] (running = 0)
    # ulock_wake(UL_COMPARE_AND_WAIT | ULF_NO_ERRNO | ULF_WAKE_ALL, x19, 0)
    xor edi, edi; mov esi, 0x01000101; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2804090; call a64_emit32    # movz x16, #516 (SYS_ulock_wake)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    # Park in ulock_wait(x19, 0) until parent join() terminates this thread cleanly
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; mov esi, 0x01000001; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2804070; call a64_emit32    # movz x16, #515 (SYS_ulock_wait)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, r15d; call a64_emit_b_to
.Laso_sp_common_fail:
    # .sp_unmap:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall  # SYS_munmap
    # .sp_fail:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 1: join(x1=handle) -> x0=ret_val
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov rbx, qword ptr [rip + g_code_len]   # .jloop:
    mov edi, 0x88DFFE62; call a64_emit32    # ldar w2, [x19]
    mov edi, 2; call a64_emit_cbz_ph; mov r13, rax     # cbz x2, .jdone
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .jdone:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400E74; call a64_emit32    # ldr x20, [x19, #24] (ret_val)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne .Laso_jn_unmap
    # Darwin ARM64: thread_terminate(thr_port) BEFORE munmap so child is completely off stack!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xB9400676; call a64_emit32    # ldr w22, [x19, #4] (thr_port)
    mov edi, 0x92800330; call a64_emit32    # movn x16, #25 (-26 = mach_reply_port)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (reply)
    # Build 24B thread_terminate msg at [x19 + 32] (zero first 48B)
    mov edi, 0x91008260; call a64_emit32    # add x0, x19, #32
    mov edi, 0xA9007C1F; call a64_emit32    # stp xzr, xzr, [x0, #0]
    mov edi, 0xA9017C1F; call a64_emit32    # stp xzr, xzr, [x0, #16]
    mov edi, 0xA9027C1F; call a64_emit32    # stp xzr, xzr, [x0, #32]
    mov edi, 9; mov esi, 0x1511; call a64_mov_imm64
    mov edi, 0xB9000009; call a64_emit32    # w[0] = 0x1511
    mov edi, 0xD2800309; call a64_emit32    # mov x9, #24
    mov edi, 0xB9000409; call a64_emit32    # w[1] = 24
    mov edi, 0xB9000816; call a64_emit32    # w[2] = thr_port
    mov edi, 0xB9000C15; call a64_emit32    # w[3] = reply
    mov edi, 9; mov esi, 3600; call a64_mov_imm64
    mov edi, 0xB9001409; call a64_emit32    # w[5] = 3600 (thread_terminate)
    mov edi, 1; movabs rsi, 0x200000003; call a64_mov_imm64
    mov edi, 2; movabs rsi, 0x1800001511; call a64_mov_imm64
    mov edi, 0xAA1582C3; call a64_emit32    # orr x3, x22, x21, lsl #32
    mov edi, 4; movabs rsi, 0xE1000000000; call a64_mov_imm64
    mov edi, 0xD3607EA5; call a64_emit32    # lsl x5, x21, #32
    mov edi, 0xD2800586; call a64_emit32    # mov x6, #44
    mov edi, 0xD2800007; call a64_emit32    # mov x7, #0
    mov edi, 0x928005D0; call a64_emit32    # movn x16, #46 (-47 = mach_msg2_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    # Deallocate reply + thr_port
    mov edi, 0x92800370; call a64_emit32    # movn x16, #27 (-28 = mach_task_self)
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (task)
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21 (reply)
    mov edi, 0x92800230; call a64_emit32    # movn x16, #17 (-18 = mach_port_deallocate)
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0x92800370; call a64_emit32    # mach_task_self
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22 (thr_port)
    mov edi, 0x92800230; call a64_emit32    # mach_port_deallocate
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
.Laso_jn_unmap:
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall  # SYS_munmap
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 2: atomicNew(x1=init)
    mov edi, dword ptr [rbp - 12]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7FF3; call a64_emit32    # stp x19, xzr, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF9000013; call a64_emit32    # str x19, [x0]
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 3: atomicLoad(x1=a)
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xC8DFFC20; call a64_emit32    # ldar x0, [x1]
    mov edi, 0xD65F03C0; call a64_emit32

    # op 4: atomicStore(x1=a, x2=val)
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xC89FFC22; call a64_emit32    # stlr x2, [x1]
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xD65F03C0; call a64_emit32

    # op 5: atomicAdd(x1=a, x2=delta) -> old_val
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xC85FFC20; call a64_emit32    # ldaxr x0, [x1]
    mov edi, 0x8B02000B; call a64_emit32    # add x11, x0, x2
    mov edi, 0xC80AFC2B; call a64_emit32    # stlxr w10, x11, [x1]
    mov edi, 0x35FFFFAA; call a64_emit32    # cbnz w10, -12
    mov edi, 0xD65F03C0; call a64_emit32

    # op 6: atomicCas(x1=a, x2=exp, x3=des) -> bool
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xC85FFC29; call a64_emit32    # ldaxr x9, [x1]
    mov edi, 0xEB02013F; call a64_emit32    # cmp x9, x2
    mov edi, 0x540000A1; call a64_emit32    # b.ne +20 (fail -> clrex)
    mov edi, 0xC80AFC23; call a64_emit32    # stlxr w10, x3, [x1]
    mov edi, 0x35FFFF8A; call a64_emit32    # cbnz w10, -16
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, 0xD5033F5F; call a64_emit32    # clrex
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 7 & 11: atomicFree / mutexFree(x1=ptr)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 8: mutexNew()
    mov edi, dword ptr [rbp - 36]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xD65F03C0; call a64_emit32

    # op 9: mutexLock(x1=m) — Drepper 3-state futex mutex (saved at [rbp-80] for channel bl!)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 80], eax
    mov edi, dword ptr [rbp - 40]; mov rsi, rax; call a64_patch_b19
    mov edi, 0x885FFC29; call a64_emit32    # ldaxr w9, [x1]
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax # cbnz x9, slow
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov edi, 0x880AFC2B; call a64_emit32    # stlxr w10, w11, [x1]
    mov edi, 0x35FFFF8A; call a64_emit32    # cbnz w10, -16
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # slow path:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD5033F5F; call a64_emit32    # clrex
    mov edi, 0xA9BF7FF3; call a64_emit32    # stp x19, xzr, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, 0x7100093F; call a64_emit32    # cmp w9, #2
    xor edi, edi; call a64_emit_bcond_ph; mov r13, rax # b.eq fwait
    mov rbx, qword ptr [rip + g_code_len]   # .xchg:
    mov edi, 0x885FFE69; call a64_emit32    # ldaxr w9, [x19]
    mov edi, 0x5280004B; call a64_emit32    # mov w11, #2
    mov edi, 0x880AFE6B; call a64_emit32    # stlxr w10, w11, [x19]
    mov edi, 0x35FFFFAA; call a64_emit32    # cbnz w10, -12
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax     # cbz x9, got_lock
    # .fwait:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .got_lock:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 10: mutexUnlock(x1=m) (saved at [rbp-84] for channel bl!)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 84], eax
    mov edi, dword ptr [rbp - 44]; mov rsi, rax; call a64_patch_b19
    mov edi, 0x885FFC29; call a64_emit32    # ldaxr w9, [x1]
    mov edi, 0x5100052B; call a64_emit32    # sub w11, w9, #1
    mov edi, 0x880AFC2B; call a64_emit32    # stlxr w10, w11, [x1]
    mov edi, 0x35FFFFAA; call a64_emit32    # cbnz w10, -12
    mov edi, 0x7100053F; call a64_emit32    # cmp w9, #1
    xor edi, edi; call a64_emit_bcond_ph; mov r12, rax # b.eq fast_ret
    mov edi, 0x889FFC3F; call a64_emit32    # stlr wzr, [x1]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_futex_sys
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32

    # op 12: chanNew(x1=cap)
    mov edi, dword ptr [rbp - 52]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 10; call a64_emit_bcond_ph; mov r12, rax  # b.ge 1f
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (cap)
    # mapped = (cap * 8 + 64 + 4095) & -4096
    mov edi, 0xD37DF021; call a64_emit32    # lsl x1, x1, #3 (cap * 8)
    mov edi, 9; mov esi, 64 + 4095; call a64_mov_imm64
    mov edi, 0x8B090021; call a64_emit32    # add x1, x1, x9
    mov edi, 9; mov rsi, -4096; call a64_mov_imm64
    mov edi, 0x8A090021; call a64_emit32    # and x1, x1, x9
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (mapped)
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF9000813; call a64_emit32    # str x19, [x0, #16] (cap)
    mov edi, 0xF9001814; call a64_emit32    # str x20, [x0, #48] (mapped)
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 13: chanSend(x1=ch, x2=val) -> x0=1(sent)|0(closed)
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9017BF5; call a64_emit32    # stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (ch)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (val)
    mov rbx, qword ptr [rip + g_code_len]   # .cs_loop:
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (closed)
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax    # cbnz x9, cs_closed
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 0xF9400A6A; call a64_emit32    # ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax   # b.hs cs_full
    mov edi, 0xF9401669; call a64_emit32    # ldr x9, [x19, #40] (tail)
    mov edi, 0x9101026A; call a64_emit32    # add x10, x19, #64 (&ring[0])
    mov edi, 0xF8297954; call a64_emit32    # str x20, [x10, x9, lsl #3]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9400A6A; call a64_emit32    # ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax   # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9001669; call a64_emit32    # str x9, [x19, #40] (tail)
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000E69; call a64_emit32    # str x9, [x19, #24]
    mov edi, 0xB9400A69; call a64_emit32    # ldr w9, [x19, #8] (ne_seq)
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000A69; call a64_emit32    # str w9, [x19, #8]
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91002260; call a64_emit32    # add x0, x19, #8 (&ne_seq)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_futex_sys
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # .cs_full:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400E75; call a64_emit32    # ldr w21, [x19, #12] (nf_seq)
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91003260; call a64_emit32    # add x0, x19, #12 (&nf_seq)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .cs_closed:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 14: chanRecv(x1=ch, x2=&out_opt) -> x0=&out_opt
    mov edi, dword ptr [rbp - 60]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9017BF5; call a64_emit32    # stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (ch)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (&out_opt)
    mov rbx, qword ptr [rip + g_code_len]   # .cr_loop:
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax     # cbz x9, cr_empty
    mov edi, 0xF9401269; call a64_emit32    # ldr x9, [x19, #32] (head)
    mov edi, 0x9101026A; call a64_emit32    # add x10, x19, #64 (&ring[0])
    mov edi, 0xF8697955; call a64_emit32    # ldr x21, [x10, x9, lsl #3] (val)
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9400A6A; call a64_emit32    # ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax   # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9001269; call a64_emit32    # str x9, [x19, #32] (head)
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0xF9000E69; call a64_emit32    # str x9, [x19, #24]
    mov edi, 0xB9400E69; call a64_emit32    # ldr w9, [x19, #12] (nf_seq)
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000E69; call a64_emit32    # str w9, [x19, #12]
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91003260; call a64_emit32    # add x0, x19, #12 (&nf_seq)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_futex_sys
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0] (tag=1)
    mov edi, 0xF9000695; call a64_emit32    # str x21, [x20, #8] (val)
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # .cr_empty:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (closed)
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax    # cbnz x9, cr_closed
    mov edi, 0xB9400A75; call a64_emit32    # ldr w21, [x19, #8] (ne_seq)
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    mov edi, 0x91002260; call a64_emit32    # add x0, x19, #8 (&ne_seq)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .cr_closed:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF900069F; call a64_emit32    # str xzr, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 15: chanClose(x1=ch)
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7BF3; call a64_emit32    # stp x19, x30, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB9000669; call a64_emit32    # str w9, [x19, #4] (closed = 1)
    mov edi, 0xB9400A69; call a64_emit32    # ldr w9, [x19, #8]
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000A69; call a64_emit32    # str w9, [x19, #8]
    mov edi, 0xB9400E69; call a64_emit32    # ldr w9, [x19, #12]
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000E69; call a64_emit32    # str w9, [x19, #12]
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91002260; call a64_emit32    # add x0, x19, #8 (&ne_seq)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 2; mov esi, 0x7FFFFFFF; call a64_mov_imm64
    call a64_emit_futex_sys
    mov edi, 0x91003260; call a64_emit32    # add x0, x19, #12 (&nf_seq)
    mov edi, 0xD2800021; call a64_emit32
    mov edi, 2; mov esi, 0x7FFFFFFF; call a64_mov_imm64
    call a64_emit_futex_sys
    mov edi, 0xA8C17BF3; call a64_emit32    # ldp x19, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32

    # op 16: chanFree(x1=ch)
    mov edi, dword ptr [rbp - 68]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xF9401821; call a64_emit32    # ldr x1, [x1, #48] (mapped)
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_map_hash(): emits key hash (x0=key, x1=is_str) -> x9=hash; clobbers x10, x11, x12
a64_emit_map_hash:
    push rbx; push r12
    mov edi, 1; call a64_emit_cbnz_ph; mov rbx, rax # is_str -> FNV-1a
    # Integer SplitMix64
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0xCA497929; call a64_emit32    # eor x9, x9, x9, lsr #30
    mov edi, 10; movabs rsi, 0xBF58476D1CE4E5B9; call a64_mov_imm64
    mov edi, 0x9B0A7D29; call a64_emit32    # mul x9, x9, x10
    mov edi, 0xCA496D29; call a64_emit32    # eor x9, x9, x9, lsr #27
    mov edi, 10; movabs rsi, 0x94D049BB133111EB; call a64_mov_imm64
    mov edi, 0x9B0A7D29; call a64_emit32
    mov edi, 0xCA497D29; call a64_emit32    # eor x9, x9, x9, lsr #31
    call a64_emit_b_ph; mov r12, rax
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # String FNV-1a
    mov edi, 9;  movabs rsi, 0xCBF29CE484222325; call a64_mov_imm64
    mov edi, 10; movabs rsi, 0x100000001B3;      call a64_mov_imm64
    mov edi, 0xAA0003EC; call a64_emit32    # mov x12, x0
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x3840158B; call a64_emit32    # ldrb w11, [x12], #1
    mov edi, 11; call a64_emit_cbz_ph; push rax
    mov edi, 0xCA0B0129; call a64_emit32    # eor x9, x9, x11
    mov edi, 0x9B0A7D29; call a64_emit32    # mul x9, x9, x10
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop r12; pop rbx
    ret

# a64_emit_memcpy_x0_x1_x2(): emits byte copy [x1..x1+x2] -> [x0..x0+x2], advancing x0, x1
.global a64_emit_memcpy_x0_x1_x2
a64_emit_memcpy_x0_x1_x2:
    push rbx
    push r12
    # 8-byte word loop while x2 >= 8 (clobbers only x3, advances x0/x1, leaves x2=0, x0=dst+n)
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax # b.lo tail
    mov rbx, qword ptr [rip + g_code_len]   # word_loop:
    mov edi, 0xF8408423; call a64_emit32    # ldr x3, [x1], #8
    mov edi, 0xF8008403; call a64_emit32    # str x3, [x0], #8
    mov edi, 0xF1002042; call a64_emit32    # subs x2, x2, #8
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8
    mov edi, 2; call a64_emit_bcond_ph      # b.hs word_loop
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # tail:
    mov edi, 2; call a64_emit_cbz_ph
    mov rbx, rax
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 0x38001403; call a64_emit32    # strb w3, [x0], #1
    mov edi, 0xF1000442; call a64_emit32    # subs x2, x2, #1
    mov edi, 0x54FFFFA1; call a64_emit32    # b.ne -12
    mov edi, ebx
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    pop r12
    pop rbx
    ret

SEC_RODATA
.La64_size_log: .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3
.La64_main:     .asciz "main"
.La64_dot:      .asciz "."
.La64_sh:       .asciz "/bin/sh"
.La64_dashc:    .asciz "-c"
.La64_empty_s:  .asciz ""
.La64_no_main:  .asciz "error: no 'main' function found in program\n"
.La64_ext_err:  .asciz "error[E0501]: extern \"C\" calls require '--obj' (x86_64 relocatable .o) for now\n"
.La64_s_true:   .ascii "true"
.La64_s_aarch64:.ascii "aarch64"
.La64_s_false:  .ascii "false"
.La64_s_assert: .ascii "assertion failed"
.La64_t_err:    .ascii "error: "
.La64_t_ovf:    .ascii "integer overflow"
.La64_t_idx:    .ascii "index out of bounds"
.La64_t_div:    .ascii "division by zero"
.La64_t_shf:    .ascii "shift amount out of range"
.La64_t_ix1:    .ascii " (index "
.La64_t_ix2:    .ascii ", length "
.La64_t_at:     .ascii " at "
.La64_t_fn:     .ascii " in function '"
.La64_t_def:    .ascii "' (defined at "
.La64_t_panic:  .ascii "error: panic: "
.La64_spi_inv:  .ascii "invalid integer"
.La64_spi_ovf:  .ascii "integer overflow"
.La64_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for ARM64\n"
.Laa_s_nop:     .asciz "nop"
.Laa_s_wfi:     .asciz "wfi"
.Laa_s_wfe:     .asciz "wfe"
.Laa_s_sev:     .asciz "sev"
.Laa_s_yield:   .asciz "yield"
.Laa_s_isb:     .asciz "isb"
.Laa_s_dsb:     .asciz "dsb sy"
.Laa_s_dmb:     .asciz "dmb sy"
.Laa_s_brk:     .asciz "brk"
.Laa_s_ret:     .asciz "ret"
SEC_RELRO
.p2align 3
.Lasm_a64_tab:
    .quad .Laa_s_nop;   .long 0xD503201F, 0
    .quad .Laa_s_wfi;   .long 0xD503207F, 0
    .quad .Laa_s_wfe;   .long 0xD503205F, 0
    .quad .Laa_s_sev;   .long 0xD503209F, 0
    .quad .Laa_s_yield; .long 0xD503203F, 0
    .quad .Laa_s_isb;   .long 0xD5033FDF, 0
    .quad .Laa_s_dsb;   .long 0xD5033F9F, 0
    .quad .Laa_s_dmb;   .long 0xD5033FBF, 0
    .quad .Laa_s_brk;   .long 0xD4200000, 0
    .quad .Laa_s_ret;   .long 0xD65F03C0, 0
    .quad 0, 0

SEC_TEXT
# --- Zero-Libc Pure ARM64 FP Math Helper ("math": IEEE-754 double precision, source in math_blob.s) ---
# HELPER_MATH_OP(x0=op, x1=a_bits, x2=b_bits) -> x0=res_bits
a64_emit_math_op:
    push rbx; push r12
    test qword ptr [rip + g_code_len], 4
    jz 1f
    mov edi, 0xD503201F
    call a64_emit32                         # real ARM64 nop for 8-byte constant alignment
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_MATH_OP * 8], rax
    lea rbx, [rip + .La64_math_blob]
    lea r12, [rip + .La64_math_blob_end]
2:  cmp rbx, r12; jae 3f
    mov edi, dword ptr [rbx]
    call a64_emit32
    add rbx, 4
    jmp 2b
3:  pop r12; pop rbx
    ret

SEC_RODATA
.p2align 3
.La64_math_blob:
    .long 0x9E670020, 0x9E670041, 0xF100001F, 0x54000460, 0xF100041F, 0x54000480, 0xF100081F, 0x540004A0
    .long 0xF1000C1F, 0x540004C0, 0xF100101F, 0x540004E0, 0xF100141F, 0x54000B60, 0xF100181F, 0x54000BC0
    .long 0xF1001C1F, 0x54000C20, 0xF100201F, 0x540012A0, 0xF100241F, 0x54001A60, 0xF100281F, 0x54001AC0
    .long 0xF1002C1F, 0x54001B80, 0xF100301F, 0x54001C40, 0xF100341F, 0x54002620, 0xF100381F, 0x54002AE0
    .long 0xF1003C1F, 0x54002B40, 0xF100401F, 0x54002C20, 0x9E660000, 0xD65F03C0, 0x1E654000, 0x9E660000
    .long 0xD65F03C0, 0x1E64C000, 0x9E660000, 0xD65F03C0, 0x1E664000, 0x9E660000, 0xD65F03C0, 0x1E65C000
    .long 0x9E660000, 0xD65F03C0, 0x1E611802, 0x1E65C042, 0x1F418040, 0x9E660000, 0xD65F03C0, 0x10002C29
    .long 0xFD400122, 0x1E620802, 0x1E664042, 0x9E78004A, 0x10002B09, 0xFD400123, 0x10002B09, 0xFD400124
    .long 0x1F438040, 0x1F448040, 0x1E600802, 0x1E6E1005, 0x1E6E1003, 0x10002E69, 0x528000CB, 0xFC408524
    .long 0x1E620884, 0x1F439483, 0x7100056B, 0x54FFFF81, 0x1E600863, 0x1E6E1004, 0x10002EC9, 0x528000EB
    .long 0xFC408526, 0x1E6208C6, 0x1F4494C4, 0x7100056B, 0x54FFFF81, 0x9240054A, 0xF100015F, 0x54000100
    .long 0xF100055F, 0x54000120, 0xF100095F, 0x54000140, 0x1E614080, 0x1E604061, 0xD65F03C0, 0x1E604060
    .long 0x1E604081, 0xD65F03C0, 0x1E604080, 0x1E614061, 0xD65F03C0, 0x1E614060, 0x1E614081, 0xD65F03C0
    .long 0xF81F0FFE, 0x97FFFFCE, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFC9, 0x9E660020
    .long 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFC4, 0x1E611800, 0x9E660000, 0xF84107FE, 0xD65F03C0
    .long 0x10002649, 0xFD400122, 0x1E622000, 0x5400050C, 0x10002609, 0xFD400122, 0x1E622000, 0x540004EB
    .long 0x100023C9, 0xFD400122, 0x1E620802, 0x1E664042, 0x9E78004A, 0x100022A9, 0xFD400123, 0x100022A9
    .long 0xFD400124, 0x1F438040, 0x1F448040, 0x1E6E1005, 0x1E6E1002, 0x100028A9, 0x528001AB, 0xFC408523
    .long 0x1E600842, 0x1F431442, 0x7100056B, 0x54FFFF81, 0xB10FF95F, 0x540000CB, 0x910FFD4A, 0xD34C2D4A
    .long 0x9E670143, 0x1E630840, 0xD65F03C0, 0x9117FD4A, 0xD34C2D4A, 0x9E670143, 0x1E630842, 0x10002229
    .long 0xFD400123, 0x1E630840, 0xD65F03C0, 0x100021E9, 0xFD400120, 0xD65F03C0, 0x9E6703E0, 0xD65F03C0
    .long 0xF81F0FFE, 0x97FFFFCF, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x1E602008, 0x54000626, 0x5400060B
    .long 0x54000640, 0x9E660009, 0x1000200A, 0xF940014B, 0xEB0B013F, 0x54000600, 0xD374F92A, 0xD10FFD4A
    .long 0xB10FFD5F, 0x540000E1, 0x10001E8B, 0xFD400162, 0x1E620800, 0x9E660009, 0xD374F92A, 0xD110D54A
    .long 0xD2E7FE0B, 0x9240CD29, 0xAA0B0129, 0x9E670120, 0x10001C0B, 0xFD400162, 0x1E622000, 0x5400008D
    .long 0x1E6C1002, 0x1E620800, 0x9100054A, 0x1E6E1005, 0x1E653802, 0x1E652800, 0x1E601842, 0x1E620843
    .long 0x9E6703E4, 0x10002369, 0x528001CB, 0xFC408520, 0x1F430084, 0x7100056B, 0x54FFFFA1, 0x1E620884
    .long 0x1E601005, 0x1E650884, 0x9E620145, 0x100018A9, 0xFD400120, 0x1F4010A0, 0xD65F03C0, 0x10001AE9
    .long 0xFD400120, 0xD65F03C0, 0x10001A49, 0xFD400120, 0xD65F03C0, 0x100019A9, 0xFD400120, 0xD65F03C0
    .long 0xF81F0FFE, 0x97FFFFC4, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFBF, 0x100015E9
    .long 0xFD400122, 0x1E620800, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFB7, 0x10001569
    .long 0xFD400122, 0x1E620800, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x1E602028, 0x54000081, 0x1E6E1000
    .long 0x9E660000, 0xD65F03C0, 0x1E602008, 0x54000101, 0x1E602028, 0x5400008C, 0x10001589, 0xF9400120
    .long 0xD65F03C0, 0xAA1F03E0, 0xD65F03C0, 0xF81F0FFE, 0x1E602008, 0x540001CC, 0x1E65C022, 0x1E612040
    .long 0x54000221, 0x9E78002C, 0x1E614000, 0x97FFFF9A, 0x1E610800, 0x97FFFF63, 0x3600004C, 0x1E614000
    .long 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x97FFFF92, 0x1E610800, 0x97FFFF5B, 0x9E660000, 0xF84107FE
    .long 0xD65F03C0, 0x100012A9, 0xF9400120, 0xF84107FE, 0xD65F03C0, 0x5280000A, 0x1E602008, 0x5400006A
    .long 0x3200014A, 0x1E614000, 0x1E6E1005, 0x1E652000, 0x5400006D, 0x321F014A, 0x1E6018A0, 0x10000F29
    .long 0xFD400122, 0x1E622000, 0x5400010D, 0x321E014A, 0x10000E49, 0xFD400122, 0x1E620803, 0x1E653863
    .long 0x1E622800, 0x1E601860, 0x1E600802, 0x9E6703E3, 0x10001989, 0x5280016B, 0xFC408524, 0x1F421063
    .long 0x7100056B, 0x54FFFFA1, 0x1E630800, 0x3610008A, 0x100009C9, 0xFD400122, 0x1E622800, 0x3608008A
    .long 0x10000909, 0xFD400122, 0x1E603840, 0x3600004A, 0x1E614000, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFD6
    .long 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x1E602028, 0x540003E6, 0x540000EC, 0x5400010B, 0x1E602008
    .long 0x5400028C, 0x540002CB, 0x9E6703E0, 0xD65F03C0, 0x1E611800, 0x17FFFFC8, 0xF81F0FFE, 0x1E604006
    .long 0x1E611800, 0x97FFFFC4, 0x10000589, 0xFD400122, 0x1E6020C8, 0x5400008B, 0x1E622800, 0xF84107FE
    .long 0xD65F03C0, 0x1E623800, 0xF84107FE, 0xD65F03C0, 0x10000489, 0xFD400120, 0xD65F03C0, 0x10000429
    .long 0xFD400120, 0x1E614000, 0xD65F03C0, 0x10000869, 0xFD400120, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFDC
    .long 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x1E6E1005, 0x1E600802, 0x1E6238A2, 0x1E61C041
    .long 0x97FFFFD3, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x1E604001, 0x1E6E1005, 0x1E600802
    .long 0x1E6238A2, 0x1E61C040, 0x97FFFFC9, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x54442D18, 0x400921FB
    .long 0x54442D18, 0x3FF921FB, 0x382D7365, 0x3FE0C152, 0x54400000, 0x3FF921FB, 0x1A626331, 0x3DD0B461
    .long 0x6DC9C883, 0x3FE45F30, 0xFEFA0000, 0x3FE62E42, 0x00000000, 0x3D7CF780, 0x652B82FE, 0x3FF71547
    .long 0xFEFA39EF, 0x3FE62E42, 0x1526E50D, 0x3FDBCB7B, 0x667F3BCD, 0x3FF6A09E, 0xE8584CAA, 0x3FFBB67A
    .long 0x5E9ECD58, 0x3FD12614, 0xFEFA39EF, 0x40862E42, 0xD52D3052, 0xC0874910, 0x00000000, 0x43500000
    .long 0x00000000, 0x1FF00000, 0x00000000, 0x7FF00000, 0x00000000, 0xFFF00000, 0x00000000, 0x7FF80000
    .long 0x1A41A41A, 0x3F7A41A4, 0x29E4129E, 0x3F829E41, 0x1C71C71C, 0x3F8C71C7, 0x18618618, 0x3F986186
    .long 0x9999999A, 0x3FA99999, 0x55555555, 0x3FC55555, 0x16816817, 0x3F768168, 0xF07C1F08, 0x3F7F07C1
    .long 0x16C16C17, 0x3F86C16C, 0x92492492, 0x3F924924, 0x11111111, 0x3FA11111, 0x55555555, 0x3FB55555
    .long 0x00000000, 0x3FE00000, 0x13B13B14, 0x3FB3B13B, 0x55555555, 0x3FB55555, 0x745D1746, 0x3FB745D1
    .long 0x9999999A, 0x3FB99999, 0x1C71C71C, 0x3FBC71C7, 0x00000000, 0x3FC00000, 0x92492492, 0x3FC24924
    .long 0x55555555, 0x3FC55555, 0x9999999A, 0x3FC99999, 0x00000000, 0x3FD00000, 0x55555555, 0x3FD55555
    .long 0x00000000, 0x3FE00000, 0x00000000, 0x3FF00000, 0xBDA12F68, 0x3FA2F684, 0x47AE147B, 0x3FA47AE1
    .long 0x590B2164, 0x3FA642C8, 0x18618618, 0x3FA86186, 0xBCA1AF28, 0x3FAAF286, 0x1E1E1E1E, 0x3FAE1E1E
    .long 0x11111111, 0x3FB11111, 0x13B13B14, 0x3FB3B13B, 0x745D1746, 0x3FB745D1, 0x1C71C71C, 0x3FBC71C7
    .long 0x92492492, 0x3FC24924, 0x9999999A, 0x3FC99999, 0x55555555, 0x3FD55555, 0x00000000, 0x3FF00000
    .long 0x18618618, 0x3FA86186, 0xBCA1AF28, 0xBFAAF286, 0x1E1E1E1E, 0x3FAE1E1E, 0x11111111, 0xBFB11111
    .long 0x13B13B14, 0x3FB3B13B, 0x745D1746, 0xBFB745D1, 0x1C71C71C, 0x3FBC71C7, 0x92492492, 0xBFC24924
    .long 0x9999999A, 0x3FC99999, 0x55555555, 0xBFD55555, 0x00000000, 0x3FF00000
.La64_math_blob_end:

SEC_TEXT
# --- Pure ARM64 NEON SIMD String + TypeScript Str Ext + O(n) MSB Radix Sort (simd_str_blob.s) ---
a64_emit_simd_str:
    push rbx; push r12; push r13; push r14; push r15
    xor r13d, r13d                          # patch offset for wrap_strext -> blob+4 (0 if none)
    xor r14d, r14d                          # patch offset for wrap_vecsort -> blob+8 (0 if none)
    test dword ptr [rip + g_used_helpers2], HBIT2_STR_EXT
    jz 1f
    # Trampoline: b HELPER_STR_ALLOC (4B), then HELPER_STR_EXT wrapper: adr x4, -4; b blob+4
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_EXT * 8], rax
    mov edi, 0x10FFFFE4; call a64_emit32    # adr x4, -4 (&tramp_alloc)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b blob+4 (patched below!)
1:  test dword ptr [rip + g_used_helpers2], HBIT2_VEC_SORT
    jz 15f
    # Trampolines: b HELPER_VEC_GROW (-8), b HELPER_VEC_FREE (-4)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_GROW
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_FREE
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_VEC_SORT * 8], rax
    mov edi, 0x10FFFFC3; call a64_emit32    # adr x3, -8 (&tramp_vgrow)
    mov edi, 0x10FFFFC4; call a64_emit32    # adr x4, -8 (&tramp_vfree)
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b blob+8 (patched below!)
15: mov r15, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_INDEX_OF * 8], r15
    test r13, r13; jz 16f
    mov edi, r13d; lea esi, [r15d + 4]; call a64_patch_b26
16: test r14, r14; jz 17f
    mov edi, r14d; lea esi, [r15d + 8]; call a64_patch_b26
17: lea rbx, [rip + .La64_simd_str_blob]
    lea r12, [rip + .La64_simd_str_blob_end]
2:  cmp rbx, r12; jae 3f
    mov edi, dword ptr [rbx]; call a64_emit32
    add rbx, 4; jmp 2b
3:  pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# --- Pure ARM64 NEON SIMD RFC-8259 JSON Engine (json_blob.s) ---
a64_emit_json_op:
    push rbx; push r12
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_JSON_OP * 8], rax
    mov edi, 0x10FFFFE5; call a64_emit32    # adr x5, -4 (&tramp_alloc) -> falls into json_blob
    lea rbx, [rip + .La64_json_blob]
    lea r12, [rip + .La64_json_blob_end]
2:  cmp rbx, r12; jae 3f
    mov edi, dword ptr [rbx]; call a64_emit32
    add rbx, 4; jmp 2b
3:  pop r12; pop rbx
    ret

# --- Pure ARM64 NEON SIMD-Prefiltered Thompson NFA Regex Engine (regex_blob.s) ---
a64_emit_regex_op:
    push rbx; push r12
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC (+0)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_PUSH (+4)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_REGEX_OP * 8], rax
    mov edi, 0x10FFFFC4; call a64_emit32    # adr x4, -8 (&tramp_alloc)
    mov edi, 0x10FFFFC5; call a64_emit32    # adr x5, -8 (&tramp_vpush) -> falls into regex_blob
    lea rbx, [rip + .La64_regex_blob]
    lea r12, [rip + .La64_regex_blob_end]
2:  cmp rbx, r12; jae 3f
    mov edi, dword ptr [rbx]; call a64_emit32
    add rbx, 4; jmp 2b
3:  pop r12; pop rbx
    ret

SEC_RODATA
.p2align 3
.La64_simd_str_blob:
.include "compiler/backend/arm64/simd_str_blob.inc"
.La64_simd_str_blob_end:
.p2align 3
.La64_json_blob:
.include "compiler/backend/arm64/json_blob.inc"
.La64_json_blob_end:
.p2align 3
.La64_regex_blob:
.include "compiler/backend/arm64/regex_blob.inc"
.La64_regex_blob_end:
