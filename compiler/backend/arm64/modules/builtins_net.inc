# compiler/backend/arm64/modules/builtins_net.inc — Builtins: net (TCP/UDP/bytes/peer)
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

