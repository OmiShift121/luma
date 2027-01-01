# compiler/backend/arm64/modules/builtins_net_epoll_sync.inc — Builtins: net epoll/kqueue & sync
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
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_emit_fn_addr # x0 = worker_fn
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (fn_ptr)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (single-arg spawn)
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
    cmp rbx, r15; jb 0f
    test qword ptr [rip + g_code_len], 3; jz .Lae_ret
    lea rsi, [rip + .La64_asm_part]; jmp .Laa_err
0:  movzx eax, byte ptr [r14 + rbx]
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
    call asm_dotbyte
    cmp eax, -1; je 70f
    test eax, eax; js 9f
    add rsp, 16
    mov edi, eax; call emit_u8
    jmp .Laa_loop
70: test qword ptr [rip + g_code_len], 3; jz 71f
    add rsp, 16
    lea rsi, [rip + .La64_asm_part]; jmp .Laa_err
71: lea r13, [rip + .Lasm_a64_tab]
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
    lea rsi, [rip + .La64_asm_err]
.Laa_err:
    mov edi, STDERR_FD; call write_cstr
    and qword ptr [rip + g_code_len], -4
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

