# compiler/backend/arm64/modules/expr.inc — Expressions, closures, methods & calls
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
    cmp eax, NODE_MATCH;      je .Lae_match
    cmp eax, NODE_AWAIT;      je .Lae_await
.Lae_zero:
    mov edi, 0xD2800000; call a64_emit32
    jmp .Lae_ret

.Lae_match:
    mov rdi, r12
    call a64_emit_switch
    jmp .Lae_ret

.Lae_await:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lae_ret                            # fused direct call: result already in x0!
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (handle)
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1 (op=1: join)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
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
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_emit_fn_addr                   # x0 = target_fn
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
    # Link pending error branches through the word reserved for each B.
    mov eax, dword ptr [rip + g_code_len]
    mov edi, dword ptr [r15 + 24]
    mov dword ptr [r15 + 24], eax
    call a64_emit32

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
    jne .Lae_bin_chk_klen
    push qword ptr [rax + NODE_OFF_A]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    pop rsi
    mov edi, 1
    call a64_mov_imm64                      # x1 = rhs imm
    jmp .Lae_bin_have_ops
.Lae_bin_chk_klen:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_klen_off
    test eax, eax; jz .Lae_bin_chk_lhs_reg
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    pop rax
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF84003A1; or edi, eax        # ldur x1, [x29, #-klen_off] (0 calls, 0 spills!)
    call a64_emit32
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
    # Zero-spill scratch register stack (x6, x7) for nested call-free integer/memRead exprs
    mov rcx, qword ptr [rip + a64_x67_depth]
    cmp rcx, 2; jae .Lae_bin_do_push
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_F32; je .Lae_bin_do_push
    cmp eax, TY_F64; je .Lae_bin_do_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_x67_safe
    test eax, eax; jz .Lae_bin_do_push
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    mov rcx, qword ptr [rip + a64_x67_depth]
    lea r14d, [ecx + 6]                     # x6 (depth 0) or x7 (depth 1)
    inc rcx
    mov qword ptr [rip + a64_x67_depth], rcx
    push r14
    mov edi, r14d; xor esi, esi; call a64_mov_rr # mov x6/x7, x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    pop r14
    dec qword ptr [rip + a64_x67_depth]
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_rr # mov x0, x6/x7
    jmp .Lae_bin_have_ops
.Lae_bin_do_push:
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
    mov rcx, qword ptr [rip + a64_tre_return]
    test rcx, rcx; jz 1f
    mov rax, qword ptr [rcx + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp rax, r12; jne 1f
    mov rdi, rcx
1:  call a64_set_loc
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
    # text + integer.toString(): the helper for the integer also copies the text
    cmp ebx, TOK_PLUS; jne .Lae_str_two
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_METHOD; jne .Lae_str_two
    cmp dword ptr [r14 + NODE_OFF_SYM], BUILTIN_TO_STRING; jne .Lae_str_two
    mov eax, dword ptr [r14 + NODE_OFF_AUX]
    cmp eax, TY_STR;  je .Lae_str_two
    cmp eax, TY_BOOL; je .Lae_str_two
    cmp eax, TY_F32;  je .Lae_str_two
    cmp eax, TY_F64;  je .Lae_str_two
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_STR; jne 2f
    mov rdi, qword ptr [r13 + NODE_OFF_A]   # a zero byte would end the text early
    mov rcx, qword ptr [r13 + NODE_OFF_B]
1:  dec rcx; js 1f
    cmp byte ptr [rdi + rcx], 0; jne 1b
    jmp 2f
1:  mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    mov rsi, qword ptr [r13 + NODE_OFF_B]
    call a64_add_rodata
    mov edi, 1; mov esi, eax; call a64_emit_adr_rodata # adr x1, text
    mov rsi, qword ptr [r13 + NODE_OFF_B]
    mov edi, 2; call a64_mov_imm64          # x2 = length
    jmp 4f
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jl 3f
    mov r13d, eax
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 1; mov esi, r13d; call a64_mov_rr
    mov edi, 0x92800002; call a64_emit32    # mov x2, #-1 (length not known)
    jmp 4f
3:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_push_x0
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 1; call a64_pop                # x1 = text
    mov edi, 0x92800002; call a64_emit32    # mov x2, #-1
4:  mov edi, HELPER_I64_TO_STR
    cmp dword ptr [r14 + NODE_OFF_AUX], TY_U64; jne 5f
    mov edi, HELPER_U64_TO_STR
5:  xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lae_str_two:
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

# a64_try_klen_off(rdi=node_idx) -> eax = stack offset (>0) if node is `v.len()` or `(v.len() as i64/u64)` for known-len str var v
a64_try_klen_off:
    cmp rdi, -1; je .Latko_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST
    jne 1f
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_I64; je 2f
    cmp ecx, TY_U64; jne .Latko_no
2:  mov rdi, qword ptr [rax + NODE_OFF_A]
    cmp rdi, -1; je .Latko_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
1:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN
    jne 3f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Latko_no
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    jmp 4f
3:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_METHOD; jne .Latko_no
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .Latko_no
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Latko_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Latko_no
    cmp byte ptr [rdx + NODE_OFF_TYPE], TY_STR; jne .Latko_no
    mov ecx, dword ptr [rdx + NODE_OFF_SYM]
4:  cmp ecx, A64_MAX_VARS; jae .Latko_no
    mov r8, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [r8 + rcx * 4]
    ret
.Latko_no:
    xor eax, eax
    ret

.Lam_str_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lam_str_len_slow
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lam_str_len_slow
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS; jae .Lam_str_len_slow
    mov r8, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [r8 + rcx * 4]
    test eax, eax; jz .Lam_str_len_slow
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF84003A0; or edi, eax        # ldur x0, [x29, #-klen_off]
    call a64_emit32
    jmp .Lae_ret
.Lam_str_len_slow:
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
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0 (no text in front)
    mov edi, HELPER_I64_TO_STR; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lam_ts_u64:
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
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
    mov rcx, qword ptr [rip + a64_var_loc]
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
    mov rcx, qword ptr [rip + a64_var_loc]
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
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS; jae 10f
    mov r8, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [r8 + rcx * 4]
    test eax, eax; jz 10f
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF84003A0; or edi, eax        # ldur x0, [x29, #-klen_off] (0 calls!)
    call a64_emit32
    jmp .Lae_ret
10: mov edi, dword ptr [r12 + NODE_OFF_SYM]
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
    cmp ebx, BUILTIN_VEC_ZEROED;      je .Lac_vec_zeroed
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
    cmp ebx, BUILTIN_UEFI_WRITEFILE;  je .Lac_uefi_writefile
    cmp ebx, BUILTIN_UEFI_REMOVEFILE; je .Lac_uefi_removefile
    cmp ebx, BUILTIN_UEFI_MKDIR;      je .Lac_uefi_mkdir
    cmp ebx, BUILTIN_UEFI_LISTDIR;    je .Lac_uefi_listdir
    cmp ebx, BUILTIN_UEFI_READ_BYTES; je .Lac_uefi_read_bytes
    cmp ebx, BUILTIN_UEFI_WRITE_BYTES;je .Lac_uefi_write_bytes
    cmp ebx, BUILTIN_UEFI_CON_COLS;   je .Lac_uefi_con_cols
    cmp ebx, BUILTIN_UEFI_CON_ROWS;   je .Lac_uefi_con_rows
    cmp ebx, BUILTIN_UEFI_GOP_MCNT;   je .Lac_uefi_gop_mcnt
    cmp ebx, BUILTIN_UEFI_GOP_MODE;   je .Lac_uefi_gop_mode
    cmp ebx, BUILTIN_UEFI_GOP_MW;     je .Lac_uefi_gop_mw
    cmp ebx, BUILTIN_UEFI_GOP_MH;     je .Lac_uefi_gop_mh
    cmp ebx, BUILTIN_UEFI_GOP_SETM;   je .Lac_uefi_gop_setm
    cmp ebx, BUILTIN_UEFI_GETVAR;     je .Lac_uefi_getvar
    cmp ebx, BUILTIN_UEFI_SETVAR;     je .Lac_uefi_setvar
    cmp ebx, BUILTIN_UEFI_DELVAR;     je .Lac_uefi_delvar
    cmp ebx, BUILTIN_UEFI_SECBOOT;    je .Lac_uefi_secboot
    cmp ebx, BUILTIN_UEFI_CFGTAB;     je .Lac_uefi_cfgtab
    cmp ebx, BUILTIN_UEFI_WATCHDOG;   je .Lac_uefi_watchdog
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
    cmp ebx, BUILTIN_OS_STR_ALLOC;    je .Lac_os_str_alloc
    cmp ebx, BUILTIN_OS_PTR_TO_STR;   je .Lac_os_ptr_to_str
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
    cmp ebx, BUILTIN_NET_SHUTDOWN;    je .Lac_net_shutdown
    cmp ebx, BUILTIN_OS_CPU_COUNT;    je .Lac_os_cpu_count
    cmp ebx, BUILTIN_OS_PLATFORM;     je .Lac_os_platform
    cmp ebx, BUILTIN_OS_ARCH;         je .Lac_os_arch
    cmp ebx, BUILTIN_OS_KILL;         je .Lac_os_kill
    cmp ebx, BUILTIN_OS_TEMP_DIR;     je .Lac_os_temp_dir
    cmp ebx, BUILTIN_CRYPTO_SHA256;   je .Lac_se_1arg
    cmp ebx, BUILTIN_CRYPTO_SHA256_B; je .Lac_se_buf_len
    cmp ebx, BUILTIN_CRYPTO_MD5;      je .Lac_se_1arg
    cmp ebx, BUILTIN_CRYPTO_MD5_B;    je .Lac_se_buf_len
    cmp ebx, BUILTIN_CRYPTO_HMAC256;  je .Lac_se_2arg
    cmp ebx, BUILTIN_CRYPTO_RAND_B;   je .Lac_se_buf_len
    cmp ebx, BUILTIN_ENC_B64_ENC;     je .Lac_se_1arg
    cmp ebx, BUILTIN_ENC_B64_DEC;     je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_ENC_HEX_ENC;     je .Lac_se_1arg
    cmp ebx, BUILTIN_ENC_HEX_DEC;     je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_TIME_NOW_NS;     je .Lac_time_now_ns
    cmp ebx, BUILTIN_TIME_UNIX_MS;    je .Lac_se_0arg
    cmp ebx, BUILTIN_TIME_UNIX_SEC;   je .Lac_se_0arg
    cmp ebx, BUILTIN_TIME_SLEEP_US;   je .Lac_se_1arg
    cmp ebx, BUILTIN_RAND_SEED;       je .Lac_se_1arg
    cmp ebx, BUILTIN_RAND_U64;        je .Lac_se_0arg
    cmp ebx, BUILTIN_RAND_I64;        je .Lac_se_0arg
    cmp ebx, BUILTIN_RAND_RANGE;      je .Lac_se_2arg
    cmp ebx, BUILTIN_RAND_F64;        je .Lac_se_0arg
    cmp ebx, BUILTIN_RAND_SECURE_U64; je .Lac_se_0arg
    cmp ebx, BUILTIN_PATH_JOIN;       je .Lac_se_2arg
    cmp ebx, BUILTIN_PATH_BASENAME;   je .Lac_se_1arg
    cmp ebx, BUILTIN_PATH_DIRNAME;    je .Lac_se_1arg
    cmp ebx, BUILTIN_PATH_EXT;        je .Lac_se_1arg
    cmp ebx, BUILTIN_BITS_POPCOUNT;   jb .Lac_chk_prod
    cmp ebx, BUILTIN_BITS_IS_POW2;    jbe .Lac_bits_ext
.Lac_chk_prod:
    cmp ebx, BUILTIN_ENC_B64U_DEC;    je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_ENC_BASE32_DEC;  je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_ENC_URL_DEC;     je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_PROD_BASE;       jb .Lac_not_jr
    cmp ebx, BUILTIN_PROD_LAST;       jbe .Lac_prod_ext
.Lac_not_jr:

    # User function call (native AAPCS64 d0..d6 for f64, zero-push direct args)
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lac_extern_err
    # Non-fused call to `async function`: spawn concurrent OS task -> Future<T> handle!
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz .Lac_sync_user_call
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    jnz .Lac_sync_user_call
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA] # argc
    cmp r14d, 0; je .Lac_as_0
    cmp r14d, 1; je .Lac_as_1
    # Multi-arg (2..6 args): pack into 48B stack buffer, pass x3 = sp
    mov edi, 0xD100C3FF; call a64_emit32    # sub sp, sp, #48
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
.Lac_as_mloop:
    cmp r13, -1; je .Lac_as_mgo
    cmp r15d, 6; jae .Lac_as_mgo
    mov rdi, r13; call a64_emit_expr
    mov edi, r15d; shl edi, 10; or edi, 0xF90003E0; call a64_emit32 # str x0, [sp, #k*8]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r15d
    jmp .Lac_as_mloop
.Lac_as_mgo:
    mov edi, 0xF94003E2; call a64_emit32    # ldr x2, [sp, #0]
    mov edi, 0x910003E3; call a64_emit32    # mov x3, sp
    jmp .Lac_as_do
.Lac_as_0:
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp .Lac_as_do
.Lac_as_1:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
.Lac_as_do:
    mov edi, 1; mov esi, ebx; call a64_emit_fn_addr # x1 = async_fn
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    cmp r14d, 2; jb .Lae_ret
    mov edi, 0x9100C3FF; call a64_emit32    # add sp, sp, #48
    jmp .Lae_ret

.Lac_sync_user_call:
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

