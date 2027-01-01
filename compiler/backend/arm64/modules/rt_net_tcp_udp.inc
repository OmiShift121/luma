# compiler/backend/arm64/modules/rt_net_tcp_udp.inc — Runtime: str_eq & TCP/UDP sockets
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 11f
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
    jmp 12f
11: mov edi, 73; mov esi, 209; call a64_emit_syscall_checked # FreeBSD SYS_poll = 209
12: mov edi, 0x79400FE9; call a64_emit32    # ldrh w9, [sp, #6]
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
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
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # FreeBSD MSG_NOSIGNAL
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked # FreeBSD sendto
    jmp 11f
10: mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # Linux MSG_NOSIGNAL
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
1:  mov edi, 206; mov esi, 4; call a64_emit_syscall_checked  # Linux sendto / Darwin write
11: mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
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
    jz 861f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
861: bt r13, STDLIB_EXT_BIT
    jnc 862f
    bts rbx, HELPER_STR_ALLOC
862: bt r13, UEFI_FS_RW_BIT
    jnc 87f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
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
    bt rbx, HELPER_STR_CONCAT;   jc 3f
    bt rbx, HELPER_I64_TO_STR;   jc 3f
    bt rbx, HELPER_U64_TO_STR;   jc 3f
    bt rbx, HELPER_STR_ENDS;     jc 3f
    bt rbx, HELPER_FS_WRITE_FILE;jnc 4f
3:  bts rbx, HELPER_STR_LEN
4:  mov qword ptr [rip + g_used_helpers], rbx

    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz .Lash_alloc
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_FREE
    bt qword ptr [rip + g_used_helpers2], STR_EVAC_BIT
    jnc 5f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
5:  mov qword ptr [rip + g_used_helpers], rbx

    # Pop slabs allocated since the mark. The first word of each Vec
    # header is its mapping size, the second links to the prior slab.
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SCOPE * 8], r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r15d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xF9400BEA; call a64_emit32    # ldr x10, [sp, #16] (mark_slab)
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]  (cur_slab)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    xor edi, edi; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF85F812A; call a64_emit32    # ldur x10, [x9, #-8]
    mov edi, 0xF900090A; call a64_emit32    # str x10, [x8, #16]
    # Forget the saved lengths of input strings that lie in this slab.
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 7f
    mov edi, 0xF85F012B; call a64_emit32    # ldur x11, [x9, #-16] (size)
    mov edi, 0x91414110; call a64_emit32    # add x16, x8, #0x50, lsl #12 (bss+0x60000)
    mov edi, 0x91040210; call a64_emit32    # add x16, x16, #0x100 (bss+0x60100)
    .irp off, 0x80, 0x90
    mov edi, 0xF940020A | (\off << 7); call a64_emit32 # ldr x10, [x16, #off]
    mov edi, 0xCB09014A; call a64_emit32    # sub x10, x10, x9
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 0x54000042; call a64_emit32    # b.hs +8
    mov edi, 0xF900021F | (\off << 7); call a64_emit32 # str xzr, [x16, #off]
    .endr
7:
    # Keep up to 16 blocks of 1 MiB for the next refill, so that a loop that builds
    # strings does not get the same memory from the system again and again.
    mov edi, 0xF85F012B; call a64_emit32    # ldur x11, [x9, #-16] (size)
    mov edi, 0xF144017F; call a64_emit32    # cmp x11, #0x100, lsl #12
    mov edi, 0x54000101; call a64_emit32    # b.ne +32
    mov edi, 0xA942AD0A; call a64_emit32    # ldp x10, x11, [x8, #40] (first kept block, number of them)
    mov edi, 0xF100417F; call a64_emit32    # cmp x11, #16
    mov edi, 0x540000A2; call a64_emit32    # b.hs +20
    mov edi, 0xF81F812A; call a64_emit32    # stur x10, [x9, #-8]
    mov edi, 0x9100056B; call a64_emit32    # add x11, x11, #1
    mov edi, 0xA902AD09; call a64_emit32    # stp x9, x11, [x8, #40]
    call a64_emit_b_ph
    mov rdi, rax; mov rsi, r13; call a64_patch_b26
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
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 6f
    mov edi, 0x91414110; call a64_emit32    # add x16, x8, #0x50, lsl #12 (bss+0x60000)
    mov edi, 0x91040210; call a64_emit32    # add x16, x16, #0x100 (bss+0x60100)
    .irp off, 0x40, 0x50, 0x60, 0x70, 0xA0, 0xB0
    mov edi, 0xF900021F | (\off << 7)       # str xzr, [x16, #off]
    call a64_emit32
    .endr
    # An input string keeps its length unless it lies in the memory to be reused.
    # A mark of zero comes from before the first string and says nothing about that.
    .irp off, 0x80, 0x90
    mov edi, 0xF940020B | (\off << 7); call a64_emit32 # ldr x11, [x16, #off]
    mov edi, 0xCB09016B; call a64_emit32    # sub x11, x11, x9
    mov edi, 0xEB0A017F; call a64_emit32    # cmp x11, x10
    mov edi, 0xFA402924; call a64_emit32    # ccmp x9, #0, #4, hs
    mov edi, 0x54000041; call a64_emit32    # b.ne +8
    mov edi, 0xF900021F | (\off << 7); call a64_emit32 # str xzr, [x16, #off]
    .endr
6:  mov edi, 0xD65F03C0; call a64_emit32    # ret

    # --- HELPER_STR_EVAC(x0=&ptrs[0], x1=cnt(1..4), x2=&mark[32B]) ---
    # Fast-path O(1) threshold check; compacts live outer str vars & reclaims all arena garbage + slabs!
    bt qword ptr [rip + g_used_helpers2], STR_EVAC_BIT
    jnc .Lash_alloc
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EVAC * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]  (cur_slab)
    mov edi, 0xF940084A; call a64_emit32    # ldr x10, [x2, #16] (mark_slab)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 1; call a64_emit_bcond_ph; push rax # [0] b.ne check_spill
    mov edi, 0xF9400449; call a64_emit32    # ldr x9, [x2, #8]   (mark_rem)
    mov edi, 0xF940050A; call a64_emit32    # ldr x10, [x8, #8]  (cur_rem)
    mov edi, 0xCB0A0129; call a64_emit32    # sub x9, x9, x10    (used)
    mov edi, 0xF9400C4A; call a64_emit32    # ldr x10, [x2, #24] (thresh)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.hs slow
    mov edi, 0xD65F03C0; call a64_emit32    # ret (fast path!)
    # check_spill: if thresh < 524288 -> slow; else if [cur_slab-8] != mark_slab -> slow; else ret
    pop r15                                 # [1] slow
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [0] check_spill
    mov edi, 0xF9400C4B; call a64_emit32    # ldr x11, [x2, #24] (thresh)
    mov edi, 0xD353FD6B; call a64_emit32    # lsr x11, x11, #19  (>= 524288?)
    mov edi, 11; call a64_emit_cbz_ph; push rax # [2] cbz x11, slow
    mov edi, 0xF85F812B; call a64_emit32    # ldur x11, [x9, #-8] (prev_slab)
    mov edi, 0xEB0A017F; call a64_emit32    # cmp x11, x10
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne slow
    mov edi, 0xD65F03C0; call a64_emit32    # ret (giant 1-slab fast path!)
    # slow:
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [3]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [2]
    mov edi, r15d; mov rsi, r14; call a64_patch_b19 # [1]
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0x910003FD; call a64_emit32    # mov x29, sp
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!  (-16)
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!  (-32)
    mov edi, 0xA9BF63F7; call a64_emit32    # stp x23, x24, [sp, #-16]!  (-48)
    mov edi, 0xA9BF6BF9; call a64_emit32    # stp x25, x26, [sp, #-16]!  (-64)
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64  (-128: [x29-96..x29-65]=lens[4], [x29-128..x29-105]=tmp_vec)
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &ptrs
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = cnt
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = &mark
    mov edi, 0xD2800016; call a64_emit32    # x22 = total_bytes = 0
    mov edi, 0xD2800019; call a64_emit32    # x25 = j = 0
    # Loop 1: measure all non-null strings -> lens[j] at [x29 - 96 + j*8]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB14033F; call a64_emit32    # cmp x25, x20
    mov edi, 2; call a64_emit_bcond_ph; push rax # [L1_end] b.hs
    mov edi, 0xF8797A60; call a64_emit32    # ldr x0, [x19, x25, lsl #3]
    mov edi, 0; call a64_emit_cbz_ph; push rax # [L1_null] cbz x0
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD10183A9; call a64_emit32    # sub x9, x29, #96
    mov edi, 0xF8397920; call a64_emit32    # str x0, [x9, x25, lsl #3]
    mov edi, 0x91002009; call a64_emit32    # add x9, x0, #8 (len + 1 + 7)
    mov edi, 0x927DF129; call a64_emit32    # and x9, x9, #-8
    mov edi, 0x8B0902D6; call a64_emit32    # add x22, x22, x9
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [L1_null]
    mov edi, 0x91000739; call a64_emit32    # add x25, x25, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [L1_end]
    # Allocate staging buffer: x23 = stage_ptr, x24 = is_heap (0/1)
    mov edi, 0xD2800017; call a64_emit32    # x23 = 0
    mov edi, 0xD2800018; call a64_emit32    # x24 = 0
    mov edi, 22; call a64_emit_cbz_ph; push rax # [stage_none] cbz x22
    mov edi, 0xF14006DF; call a64_emit32    # cmp x22, #4096
    mov edi, 8; call a64_emit_bcond_ph; push rax # [stage_heap] b.hi
    mov edi, 0x91003EC9; call a64_emit32    # add x9, x22, #15
    mov edi, 0x927CED29; call a64_emit32    # and x9, x9, #-16
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
    mov edi, 0x910003F7; call a64_emit32    # mov x23, sp
    call a64_emit_b_ph; push rax            # [stage_ready] b copy_in
    # stage_heap:
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [stage_heap]
    mov edi, 0xD10203A0; call a64_emit32    # sub x0, x29, #128 (&tmp_vec)
    mov edi, 0xA9007C1F; call a64_emit32    # stp xzr, xzr, [x0]
    mov edi, 0xF900081F; call a64_emit32    # str xzr, [x0, #16]
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF85803B7; call a64_emit32    # ldur x23, [x29, #-128] (ptr)
    mov edi, 0xD2800038; call a64_emit32    # x24 = 1 (heap)
    # copy_in: copy all non-null strings to staging buffer (x26 = cursor)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [stage_ready]
    add rsp, 8                              # discard [stage_heap]
    mov edi, 0xAA1703FA; call a64_emit32    # x26 = x23 (cursor)
    mov edi, 0xD2800019; call a64_emit32    # x25 = 0 (j)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB14033F; call a64_emit32    # cmp x25, x20
    mov edi, 2; call a64_emit_bcond_ph; push rax # [L2_end] b.hs
    mov edi, 0xF8797A61; call a64_emit32    # ldr x1, [x19, x25, lsl #3] (src)
    mov edi, 1; call a64_emit_cbz_ph; push rax # [L2_null] cbz x1
    mov edi, 0xD10183A9; call a64_emit32    # sub x9, x29, #96
    mov edi, 0xF8797922; call a64_emit32    # ldr x2, [x9, x25, lsl #3] (len)
    mov edi, 0x91000442; call a64_emit32    # add x2, x2, #1 (sz)
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26 (dst)
    mov edi, 0x91001C49; call a64_emit32    # add x9, x2, #7
    mov edi, 0x927DF129; call a64_emit32    # and x9, x9, #-8
    mov edi, 0x8B09035A; call a64_emit32    # add x26, x26, x9
    call a64_emit_memcpy_x0_x1_x2
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [L2_null]
    mov edi, 0x91000739; call a64_emit32    # add x25, x25, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [L2_end]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [stage_none]
    # Rewind string arena to mark (x21)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xF9400AAA; call a64_emit32    # ldr x10, [x21, #16] (mark_slab)
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]   (cur_slab)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    xor edi, edi; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF85F812A; call a64_emit32    # ldur x10, [x9, #-8]
    mov edi, 0xF900090A; call a64_emit32    # str x10, [x8, #16]
    mov edi, 0xF81E0FE9; call a64_emit32    # str x9, [sp, #-32]!
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    call a64_emit_b_ph; mov rdi, rax; mov rsi, r13; call a64_patch_b26
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9402AA9; call a64_emit32    # ldp x9, x10, [x21]
    mov edi, 0xA9002909; call a64_emit32    # stp x9, x10, [x8]
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 7f
    mov edi, 0x91414109; call a64_emit32    # add x9, x8, #0x50, lsl #12 (bss+0x60000)
    mov edi, 0x91040129; call a64_emit32    # add x9, x9, #0x100 (bss+0x60100)
    .irp off, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xA0, 0xB0
    mov edi, 0xF900013F | (\off << 7)       # str xzr, [x9, #off]
    call a64_emit32
    .endr
7:  # Loop 3: re-allocate & copy back from staging buffer (x26 = cursor)
    mov edi, 22; call a64_emit_cbz_ph; push rax # [copy_back_skip] cbz x22
    mov edi, 0xAA1703FA; call a64_emit32    # x26 = x23
    mov edi, 0xD2800019; call a64_emit32    # x25 = 0 (j)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB14033F; call a64_emit32    # cmp x25, x20
    mov edi, 2; call a64_emit_bcond_ph; push rax # [L3_end] b.hs
    mov edi, 0xF8797A69; call a64_emit32    # ldr x9, [x19, x25, lsl #3]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [L3_null] cbz x9
    mov edi, 0xD10183A9; call a64_emit32    # sub x9, x29, #96
    mov edi, 0xF8797920; call a64_emit32    # ldr x0, [x9, x25, lsl #3] (len)
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1 (sz)
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF8397A60; call a64_emit32    # str x0, [x19, x25, lsl #3] (update ptr!)
    mov edi, 0xD10183A9; call a64_emit32    # sub x9, x29, #96
    mov edi, 0xF8797922; call a64_emit32    # ldr x2, [x9, x25, lsl #3]
    mov edi, 0x91000442; call a64_emit32    # add x2, x2, #1 (sz)
    mov edi, 0xAA1A03E1; call a64_emit32    # mov x1, x26 (src)
    mov edi, 0x91001C49; call a64_emit32    # add x9, x2, #7
    mov edi, 0x927DF129; call a64_emit32    # and x9, x9, #-8
    mov edi, 0x8B09035A; call a64_emit32    # add x26, x26, x9
    call a64_emit_memcpy_x0_x1_x2
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [L3_null]
    mov edi, 0x91000739; call a64_emit32    # add x25, x25, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [L3_end]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [copy_back_skip]
    # Free heap staging buffer if x24 != 0
    mov edi, 24; call a64_emit_cbz_ph; push rax # [no_free_stage]
    mov edi, 0xD10203A0; call a64_emit32    # sub x0, x29, #128
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [no_free_stage]
    # Update [mark + 24] = max(16384, total_bytes * 2)
    mov edi, 0xD37FFAC9; call a64_emit32    # lsl x9, x22, #1
    mov edi, 0xD288000A; call a64_emit32    # movz x10, #16384
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 0x9A8A2129; call a64_emit32    # csel x9, x9, x10, hs
    mov edi, 0xF9000EA9; call a64_emit32    # str x9, [x21, #24]
    # Epilogue
    mov edi, 0xD10103BF; call a64_emit32    # sub sp, x29, #64
    mov edi, 0xA8C16BF9; call a64_emit32    # ldp x25, x26, [sp], #16
    mov edi, 0xA8C163F7; call a64_emit32    # ldp x23, x24, [sp], #16
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

