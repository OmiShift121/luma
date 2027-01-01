# compiler/backend/x86_32/modules/emit_utils.inc — Low-level i386 encoders & var/array utils

# --- Low-Level i386 Byte Emitters ---

x32_u8:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rax], dil
    inc rax
    mov qword ptr [rip + g_code_len], rax
    ret

x32_u16:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    add rax, 2
    mov qword ptr [rip + g_code_len], rax
    ret

x32_u32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

x32_add_rodata:
    push rbx; push r12; push r13
    mov r13, rdi; mov r12, rsi
    mov rbx, qword ptr [rip + g_rodata_len]
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdi, [rax + rbx]
    mov rsi, r13; mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r13; pop r12; pop rbx
    ret

# x32_emit_jmp_ph() -> rax (offset of 4-byte disp32 to patch)
x32_emit_jmp_ph:
    mov edi, 0xE9; call x32_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    xor edi, edi; call x32_u32
    pop rax
    ret

# x32_emit_jcc_ph(edi=cc_0F: 0x84=je, 0x85=jne, 0x8C=jl, 0x8D=jge, 0x8E=jle, 0x8F=jg, 0x82=jb, 0x83=jae, 0x80=jo) -> rax (disp32 off)
x32_emit_jcc_ph:
    push rdi
    mov edi, 0x0F; call x32_u8
    pop rdi; call x32_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    xor edi, edi; call x32_u32
    pop rax
    ret

# x32_patch_rel32(edi=disp_off, esi=target_off)
x32_patch_rel32:
    lea eax, [edi + 4]
    sub esi, eax
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdi], esi
    ret

# x32_emit_call_helper(edi=helper_id)
x32_emit_call_helper:
    push rbx
    mov ebx, edi
    cmp ebx, 64; jae 1f
    mov rax, 1; mov ecx, ebx; shl rax, cl
    or qword ptr [rip + g_used_helpers], rax
    jmp 2f
1:  mov ecx, ebx; sub ecx, 64; mov rax, 1; shl rax, cl
    or qword ptr [rip + g_used_helpers2], rax
2:  mov edi, 0xE8; call x32_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi; call x32_u32
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; xor ecx, ecx
    call patch_add
    pop rbx
    ret

# x32_emit_mov_reg_imm32(edi=reg 0..7, esi=imm32)
x32_emit_mov_imm:
    push rsi
    add edi, 0xB8; call x32_u8
    pop rdi; call x32_u32
    ret

# x32_emit_mov_reg_abs(edi=reg 0..7, esi=PATCH_RODATA|PATCH_BSS, edx=target_off)
x32_emit_mov_abs:
    push rsi; push rdx
    add edi, 0xB8; call x32_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi; call x32_u32
    pop rdi; pop rdx; pop rsi
    xor ecx, ecx
    jmp patch_add

# x32_emit_call_iat(edi=WIN_IAT_* slot): emits `call dword ptr [iat_va32]` (FF 15 <abs32>)
x32_emit_call_iat:
    push rdi
    mov edi, 0xFF; call x32_u8
    mov edi, 0x15; call x32_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi; call x32_u32
    pop rdi; pop rdx
    mov esi, PATCH_IAT; xor ecx, ecx
    jmp patch_add

# x32_emit_jcc_trap(edi=cc_0F, esi=trap_code)
x32_emit_jcc_trap:
    push rbx
    mov ebx, esi
    call x32_emit_jcc_ph
    mov rcx, qword ptr [rip + x32_trap_cnt]
    mov rdx, qword ptr [rip + x32_trap_tab]
    shl rcx, 4
    mov dword ptr [rdx + rcx + 0], eax
    mov dword ptr [rdx + rcx + 4], ebx
    inc qword ptr [rip + x32_trap_cnt]
    cmp qword ptr [rip + x32_trap_cnt], X32_MAX_TRAPS
    jb 1f
    # Patch this batch before reusing the table. Normal execution skips it.
    call x32_emit_jmp_ph; push rax
    call x32_flush_traps
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
1:  pop rbx
    ret

x32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + x32_trap_cnt]
    test r12, r12; jz .Lx32ft_done
    xor r13d, r13d
.Lx32ft_loop:
    cmp r13, r12; jae .Lx32ft_done
    mov rbx, qword ptr [rip + x32_trap_tab]
    mov rax, r13; shl rax, 4
    mov edi, dword ptr [rbx + rax + 0]
    mov esi, dword ptr [rbx + rax + 4]
    push rsi
    mov rsi, qword ptr [rip + g_code_len]
    call x32_patch_rel32
    pop rsi
    xor edi, edi; call x32_emit_mov_imm             # mov eax, trap_code
    mov edi, HELPER_TRAP; call x32_emit_call_helper
    inc r13; jmp .Lx32ft_loop
.Lx32ft_done:
    mov qword ptr [rip + x32_trap_cnt], 0
    pop r13; pop r12; pop rbx
    ret

# --- Local Variable Access (below ebp) ---

x32_var_type:
    mov rax, qword ptr [rip + x32_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

x32_is_64:
    cmp edi, TY_I64; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# x32_load_var(edi=var_id) -> eax = [ebp - off]
x32_load_var:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8B; call x32_u8
    mov edi, 0x85; call x32_u8
    pop rdi; jmp x32_u32

# x32_load_var64(edi=var_id) -> edx:eax = [ebp - off .. +4]
x32_load_var64:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8B; call x32_u8
    mov edi, 0x85; call x32_u8
    mov edi, dword ptr [rsp]; call x32_u32
    mov edi, 0x8B; call x32_u8
    mov edi, 0x95; call x32_u8
    pop rdi; add edi, 4; jmp x32_u32

# x32_load_var_typed(edi=var_id) -> eax or edx:eax
x32_load_var_typed:
    push rbx; mov ebx, edi
    call x32_var_type
    mov edi, eax; call x32_is_64
    mov edi, ebx; pop rbx
    test eax, eax; jnz x32_load_var64
    jmp x32_load_var

# x32_load_var_edx(edi=var_id) -> edx = [ebp - off]
x32_load_var_edx:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8B; call x32_u8
    mov edi, 0x95; call x32_u8
    pop rdi; jmp x32_u32

# x32_load_var_ecx(edi=var_id) -> ecx = [ebp - off]
x32_load_var_ecx:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8B; call x32_u8
    mov edi, 0x8D; call x32_u8
    pop rdi; jmp x32_u32

# x32_store_var(edi=var_id) -> [ebp - off] = eax
x32_store_var:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x89; call x32_u8
    mov edi, 0x85; call x32_u8
    pop rdi; jmp x32_u32

# x32_store_var64(edi=var_id) -> [ebp - off] = eax, [ebp - off + 4] = edx
x32_store_var64:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x89; call x32_u8
    mov edi, 0x85; call x32_u8
    mov edi, dword ptr [rsp]; call x32_u32
    mov edi, 0x89; call x32_u8
    mov edi, 0x95; call x32_u8
    pop rdi; add edi, 4; jmp x32_u32

# x32_store_var_typed(edi=var_id) -> stores eax or edx:eax
x32_store_var_typed:
    push rbx; mov ebx, edi
    call x32_var_type
    mov edi, eax; call x32_is_64
    mov edi, ebx; pop rbx
    test eax, eax; jnz x32_store_var64
    jmp x32_store_var

# x32_lea_var(edi=var_id) -> eax = ebp - off
x32_lea_var:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8D; call x32_u8
    mov edi, 0x85; call x32_u8
    pop rdi; jmp x32_u32

# x32_lea_var_edx(edi=var_id) -> edx = ebp - off
x32_lea_var_edx:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8D; call x32_u8
    mov edi, 0x95; call x32_u8
    pop rdi; jmp x32_u32

# x32_lea_var_ecx(edi=var_id) -> ecx = ebp - off
x32_lea_var_ecx:
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8D; call x32_u8
    mov edi, 0x8D; call x32_u8
    pop rdi; jmp x32_u32

# x32_load_ecx(edi=elem_ty): eax (or edx:eax) = [ecx]
x32_load_ecx:
    cmp edi, TY_I64;  je 5f
    cmp edi, TY_U64;  je 5f
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    mov edi, 0x8B; call x32_u8; mov edi, 0x01; jmp x32_u8
1:  mov edi, 0x0F; call x32_u8; mov edi, 0xBE; call x32_u8; mov edi, 0x01; jmp x32_u8
2:  mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x01; jmp x32_u8
3:  mov edi, 0x0F; call x32_u8; mov edi, 0xBF; call x32_u8; mov edi, 0x01; jmp x32_u8
4:  mov edi, 0x0F; call x32_u8; mov edi, 0xB7; call x32_u8; mov edi, 0x01; jmp x32_u8
5:  mov edi, 0x8B; call x32_u8; mov edi, 0x01; call x32_u8         # mov eax, [ecx]
    mov edi, 0x8B; call x32_u8; mov edi, 0x51; call x32_u8; mov edi, 4; jmp x32_u8 # mov edx, [ecx+4]

# x32_store_ecx(edi=elem_ty): [ecx] = eax (or edx:eax)
x32_store_ecx:
    cmp edi, TY_I64;  je 3f
    cmp edi, TY_U64;  je 3f
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    mov edi, 0x89; call x32_u8; mov edi, 0x01; jmp x32_u8
1:  mov edi, 0x88; call x32_u8; mov edi, 0x01; jmp x32_u8
2:  mov edi, 0x66; call x32_u8; mov edi, 0x89; call x32_u8; mov edi, 0x01; jmp x32_u8
3:  mov edi, 0x89; call x32_u8; mov edi, 0x01; call x32_u8         # mov [ecx], eax
    mov edi, 0x89; call x32_u8; mov edi, 0x51; call x32_u8; mov edi, 4; jmp x32_u8 # mov [ecx+4], edx

x32_is_unsigned:
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    cmp edi, TY_U32; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# x32_emit_wrap(edi=ty): sign/zero-extend narrow type in eax
x32_emit_wrap:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    ret
1:  mov edi, 0x0F; call x32_u8; mov edi, 0xBE; call x32_u8; mov edi, 0xC0; jmp x32_u8
2:  mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; jmp x32_u8
3:  mov edi, 0x0F; call x32_u8; mov edi, 0xBF; call x32_u8; mov edi, 0xC0; jmp x32_u8
4:  mov edi, 0x0F; call x32_u8; mov edi, 0xB7; call x32_u8; mov edi, 0xC0; jmp x32_u8

# x32_emit_norm_check(edi=ty): wrap & trap if narrow value overflowed
x32_emit_norm_check:
    push rbx; mov ebx, edi
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 2f
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_U8;  je 1f
    cmp ebx, TY_I16; je 1f
    cmp ebx, TY_U16; je 1f
    pop rbx; ret
1:  mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, eax
    mov edi, ebx; call x32_emit_wrap
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x85; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap
    pop rbx; ret
2:  mov edi, ebx; call x32_emit_wrap
    pop rbx; ret

# x32_emit_elem_addr(edi=var_id, esi=arr_or_slice_ty, edx=check_bounds, ecx=idx_is_64)
# Input: eax (or edx:eax if idx_is_64) = index. Output: ecx = &base[index]
x32_emit_elem_addr:
    push rbx; push r12; push r13; push r14
    mov ebx, edi; mov r12d, esi; mov r13d, edx; mov r14d, ecx
    test r13d, r13d; jz 0f
    test r14d, r14d; jz 0f
    mov edi, 0x85; call x32_u8; mov edi, 0xD2; call x32_u8 # test edx, edx
    mov edi, 0x85; mov esi, TRAP_INDEX; call x32_emit_jcc_trap # jnz trap (neg or >= 2^32)
0:  movzx eax, r12b
    cmp eax, TY_ARRAY_BASE; jb .Lx32ea_slice
    # Fixed array: len = r12d >> 16, elem_ty = r12d & 15
    test r13d, r13d; jz 1f
    mov edi, 0x3D; call x32_u8                      # cmp eax, imm32
    mov edi, r12d; shr edi, 16; call x32_u32
    mov edi, 0x83; mov esi, TRAP_INDEX; call x32_emit_jcc_trap # jae trap
1:  mov edi, ebx; call x32_lea_var_ecx              # ecx = base
    jmp .Lx32ea_scale
.Lx32ea_slice:
    test r13d, r13d; jz 1f
    lea edi, [ebx + 1]; call x32_load_var_ecx       # ecx = len
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x83; mov esi, TRAP_INDEX; call x32_emit_jcc_trap # jae trap
1:  mov edi, ebx; call x32_load_var_ecx             # ecx = ptr
.Lx32ea_scale:
    mov eax, r12d; and eax, 15
    lea rdx, [rip + .Lx32_ty_size]
    movzx eax, byte ptr [rdx + rax]
    cmp eax, 1; je 3f
    cmp eax, 2; je 2f
    cmp eax, 8; je 4f
    # shl eax, 2 (C1 E0 02)
    mov edi, 0xC1; call x32_u8; mov edi, 0xE0; call x32_u8; mov edi, 2; call x32_u8
    jmp 3f
4:  # shl eax, 3 (C1 E0 03)
    mov edi, 0xC1; call x32_u8; mov edi, 0xE0; call x32_u8; mov edi, 3; call x32_u8
    jmp 3f
2:  # shl eax, 1 (D1 E0)
    mov edi, 0xD1; call x32_u8; mov edi, 0xE0; call x32_u8
3:  # add ecx, eax (01 C1)
    mov edi, 0x01; call x32_u8; mov edi, 0xC1; call x32_u8
    pop r14; pop r13; pop r12; pop rbx
    ret

# x32_emit_init_agg(rdi=init_node, esi=dst_var_id, edx=dst_type)
x32_emit_init_agg:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov ebx, esi; mov r13d, edx
    cmp r12, -1; je .Lx32ia_ret
    mov r14, r12; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp r13b, TY_SB; jne 1f
    test r13d, VMETA_BYREF; jnz .Lx32ia_bad_builder
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_CALL; jne .Lx32ia_bad_builder
    cmp dword ptr [r14 + NODE_OFF_SYM], BUILTIN_SB_NEW; jne .Lx32ia_bad_builder
    # A declaration in a loop starts empty and reuses this local's capacity.
    mov edi, ebx; call x32_lea_var
    mov edi, 0x40C7; call x32_u16; mov edi, 8; call x32_u8; xor edi, edi; call x32_u32
    jmp .Lx32ia_ret
.Lx32ia_bad_builder:
    mov rdi, r14; call backend_unsupported_expr
    jmp .Lx32ia_ret
1:  mov eax, dword ptr [r14 + NODE_OFF_KIND]
    cmp eax, NODE_ARRAY_LIT; jne 10f
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .Lx32ia_rep
    jmp .Lx32ia_lit
10:
    # Copy from expression returning pointer in eax
    mov rdi, r12; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC6; call x32_u8 # mov esi, eax
    mov edi, ebx; call x32_lea_var
    mov edi, 0x89; call x32_u8; mov edi, 0xC7; call x32_u8 # mov edi, eax
    movzx eax, r13b
    cmp eax, TY_ARRAY_BASE; jb 1f
    cmp eax, TY_ARRAY_BASE + 16; jae 1f
    and eax, 15
    lea rcx, [rip + .Lx32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    mov ecx, r13d; shr ecx, 16; imul eax, ecx; jmp 2f
1:  mov edi, r13d; call ty_agg_size
2:  mov edi, 1; mov esi, eax; call x32_emit_mov_imm # mov ecx, bytes
    mov edi, 0xF3; call x32_u8; mov edi, 0xA4; call x32_u8 # rep movsb
    jmp .Lx32ia_ret

.Lx32ia_lit:
    mov r15d, r13d; and r15d, 15                    # elem_ty
    lea rax, [rip + .Lx32_ty_size]
    movzx r13d, byte ptr [rax + r15]                # elem_sz
    mov r14, qword ptr [r14 + NODE_OFF_A]
    xor ecx, ecx
.Lx32ia_lloop:
    cmp r14, -1; je .Lx32ia_ret
    push rcx
    mov rdi, r14; call x32_emit_expr
    mov edi, ebx; call x32_lea_var_ecx
    pop rcx
    push rcx
    test ecx, ecx; jz 1f
    mov eax, ecx; imul eax, r13d
    push rax
    mov edi, 0x81; call x32_u8; mov edi, 0xC1; call x32_u8 # add ecx, imm32
    pop rdi; call x32_u32
1:  mov edi, r15d; call x32_store_ecx
    pop rcx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    inc ecx; jmp .Lx32ia_lloop

.Lx32ia_rep:
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x52; call x32_u8                      # push edx (fill_hi)
    mov edi, 0x50; call x32_u8                      # push eax (fill_lo)
    mov edi, 0x68; call x32_u8                      # push imm32 (count)
    mov edi, r13d; shr edi, 16; call x32_u32
    mov edi, ebx; call x32_lea_var_ecx              # ecx = base
    mov edi, 0x8B; call x32_u8; mov edi, 0x44; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 4; call x32_u8 # mov eax, [esp+4]
    mov edi, 0x8B; call x32_u8; mov edi, 0x54; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 8; call x32_u8 # mov edx, [esp+8]
    mov r15d, r13d; and r15d, 15
    lea rsi, [rip + .Lx32_ty_size]
    movzx r13d, byte ptr [rsi + r15]                # elem_sz
    mov r14, qword ptr [rip + g_code_len]           # loop_top
    mov edi, 0x83; call x32_u8; mov edi, 0x3C; call x32_u8; mov edi, 0x24; call x32_u8; xor edi, edi; call x32_u8 # cmp dword [esp], 0
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # je done
    mov edi, r15d; call x32_store_ecx               # [ecx] = eax (or edx:eax)
    mov edi, 0x83; call x32_u8; mov edi, 0xC1; call x32_u8; mov edi, r13d; call x32_u8 # add ecx, elem_sz
    mov edi, 0xFF; call x32_u8; mov edi, 0x0C; call x32_u8; mov edi, 0x24; call x32_u8 # dec dword [esp]
    call x32_emit_jmp_ph
    mov edi, eax; mov esi, r14d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x83; call x32_u8; mov edi, 0xC4; call x32_u8; mov edi, 12; call x32_u8 # add esp, 12
.Lx32ia_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

