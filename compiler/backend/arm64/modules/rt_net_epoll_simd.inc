# compiler/backend/arm64/modules/rt_net_epoll_simd.inc — Runtime: epoll/kqueue, NEON copy/hdr & UDP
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
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Lne_a64_fbsd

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
    jmp .Lne_a64_done

    # --- FreeBSD ARM64 kqueue implementation (64-byte struct kevent, SYS_kevent=560) ---
.Lne_a64_fbsd:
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
    mov edi, 0xB27E0002; call a64_emit32    # orr x2, x0, #0x4 (FreeBSD O_NONBLOCK)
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

    # op 2/3/4: add, modify or delete a descriptor. Each kevent filter is
    # independent. Update both so a mask change also removes stale interest.
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BA53F3; call a64_emit32    # stp x19, x20, [sp, #-96]!
    mov edi, 0xA9015BF5; call a64_emit32    # stp x21, x22, [sp, #16]
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1               kqueue
    mov edi, 0x2A0003F4; call a64_emit32    # mov w20, w0               operation
    mov edi, 0x7100007F; call a64_emit32    # cmp w3, #0
    mov edi, 0x1A9F1475; call a64_emit32    # csinc w21, w3, wzr, ne    A zero mask defaults to EPOLLIN.
    mov edi, 0x7100129F; call a64_emit32    # cmp w20, #4
    mov edi, 0x1A9503F5; call a64_emit32    # csel w21, wzr, w21, eq    epollDel removes both filters.
    mov edi, 0x52800036; call a64_emit32    # mov w22, #1               EPOLLIN, then EPOLLOUT
    mov edi, 0xF90013E2; call a64_emit32    # str x2, [sp, #32]         ident = fd
    mov edi, 0xB9002FFF; call a64_emit32    # str wzr, [sp, #44]        fflags
    mov edi, 0xA9037FFF; call a64_emit32    # stp xzr, xzr, [sp, #48]   data and udata
    mov edi, 0xA9047FFF; call a64_emit32    # stp xzr, xzr, [sp, #64]
    mov edi, 0xA9057FFF; call a64_emit32    # stp xzr, xzr, [sp, #80]
    mov rbx, qword ptr [rip + g_code_len] # filter loop
    mov edi, 0x710006DF; call a64_emit32    # cmp w22, #1
    mov edi, 0x1A9F07E9; call a64_emit32    # cset w9, ne
    mov edi, 0x2A2903E9; call a64_emit32    # mvn w9, w9                EVFILT_READ (-1) or EVFILT_WRITE (-2)
    mov edi, 0x790053E9; call a64_emit32    # strh w9, [sp, #40]
    mov edi, 0x528000A9; call a64_emit32    # mov w9, #5                EV_ADD | EV_ENABLE
    mov edi, 0x528004AA; call a64_emit32    # mov w10, #37              additionally EV_CLEAR for EPOLLET
    mov edi, 0x710002BF; call a64_emit32    # cmp w21, #0
    mov edi, 0x1A89B149; call a64_emit32    # csel w9, w10, w9, lt
    mov edi, 0x6A1602BF; call a64_emit32    # tst w21, w22
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax # b.ne apply
    mov edi, 0x71000A9F; call a64_emit32    # cmp w20, #2
    mov edi, 0; call a64_emit_bcond_ph; mov r13, rax # b.eq next
    mov edi, 0x52800049; call a64_emit32    # mov w9, #2                EV_DELETE
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x790057E9; call a64_emit32    # strh w9, [sp, #42]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32           changelist
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    xor edi, edi; mov esi, 560; call a64_emit_syscall_checked # FreeBSD SYS_kevent
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq next
    mov edi, 0x6A1602BF; call a64_emit32    # tst w21, w22
    mov edi, 0xBA420800; call a64_emit32    # ccmn x0, #2, #0, eq       Ignore ENOENT only when deleting.
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne done
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x710012DF; call a64_emit32    # cmp w22, #4
    mov edi, 0x52800096; call a64_emit32    # mov w22, #4
    mov edi, 1; call a64_emit_bcond_ph # b.ne filter loop
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9415BF5; call a64_emit32    # ldp x21, x22, [sp, #16]
    mov edi, 0xA8C653F3; call a64_emit32    # ldp x19, x20, [sp], #96
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 5: epollWait -> kevent (64 events * 64B = 4096B + 16B timespec)
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32
    mov edi, 0xA9015BF5; call a64_emit32
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0xAA0103F3; call a64_emit32    # x19 = kq
    mov edi, 0xAA0203F4; call a64_emit32    # x20 = out_fds
    mov edi, 0xAA0303F5; call a64_emit32    # x21 = out_len
    mov edi, 0xAA0403F6; call a64_emit32    # x22 = timeout_ms
    mov edi, 0xF10002BF; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF10102BF; call a64_emit32    # cmp x21, #64
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xD2800815; call a64_emit32    # mov x21, #64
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
    mov edi, 0x910043E3; call a64_emit32    # eventlist = sp + 16
    mov edi, 0xAA1503E4; call a64_emit32
    mov edi, 0xAA1603E5; call a64_emit32
    xor edi, edi; mov esi, 560; call a64_emit_syscall_checked
    mov edi, 0xB100101F; call a64_emit32    # cmn x0, #4 (-EINTR)
    xor edi, edi; call a64_emit_bcond_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xD2800009; call a64_emit32
    mov edi, 0x910043EB; call a64_emit32    # x11 = sp + 16
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB00013F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x8B09196A; call a64_emit32    # add x10, x11, x9, lsl #6 (64B stride)
    mov edi, 0xF940014A; call a64_emit32    # ldr x10, [x10, #0] (ident)
    mov edi, 0xF8297A8A; call a64_emit32    # str x10, [x20, x9, lsl #3]
    mov edi, 0x91000529; call a64_emit32
    mov edi, r14d; call a64_emit_b_to
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x910043FF; call a64_emit32
    mov edi, 0x914007FF; call a64_emit32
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

    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Lnub_a64_fbsd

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
    jmp .Lnub_a64_ret

    # --- FreeBSD ARM64 Batch UDP (recvfrom/sendto loop) ---
.Lnub_a64_fbsd:
    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16 (socklen_t)
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd | (isSend << 32)
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = bufs
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = peers
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = lens
    mov edi, 0xAA0403F7; call a64_emit32    # x23 = cnt
    mov edi, 0xAA0503F8; call a64_emit32    # x24 = stride
    mov edi, 0xD2800019; call a64_emit32    # x25 = 0 (i)
    mov edi, 0xD360FE7A; call a64_emit32    # lsr x26, x19, #32 (isSend)
    mov rbx, qword ptr [rip + g_code_len]   # .loop:
    mov edi, 0xEB17033F; call a64_emit32    # cmp x25, x23
    mov edi, 2; call a64_emit_bcond_ph; mov r12, rax # b.hs done_cnt
    mov edi, 0x12007A60; call a64_emit32    # and w0, w19, #0x7fffffff (fd)
    mov edi, 0x9B185321; call a64_emit32    # madd x1, x25, x24, x20 (buf_i)
    mov edi, 0x8B1912A4; call a64_emit32    # add x4, x21, x25, lsl #4 (peer_i)
    mov edi, 26; call a64_emit_cbnz_ph; mov r13, rax # cbnz x26, do_send
    # recvfrom(fd, buf_i, stride, 0, peer_i, &addrlen)
    mov edi, 0xD2800202; call a64_emit32    # mov x2, #16
    mov edi, 0xB90003E2; call a64_emit32    # str w2, [sp]
    mov edi, 0xAA1803E2; call a64_emit32    # mov x2, x24 (stride)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0x910003E5; call a64_emit32    # mov x5, sp (&addrlen)
    xor edi, edi; mov esi, 29; call a64_emit_syscall_checked # FreeBSD SYS_recvfrom
    call a64_emit_b_ph; mov r14, rax
    # do_send: sendto(fd, buf_i, clamped_len, MSG_NOSIGNAL=0x20000, peer_i, 16)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF8797AC2; call a64_emit32    # ldr x2, [x22, x25, lsl #3]
    mov edi, 0xF100005F; call a64_emit32    # cmp x2, #0
    mov edi, 0x9A9FA042; call a64_emit32    # csel x2, x2, xzr, ge
    mov edi, 0xEB18005F; call a64_emit32    # cmp x2, x24
    mov edi, 0x9A983042; call a64_emit32    # csel x2, x2, x24, lo
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # MSG_NOSIGNAL
    mov edi, 0xD2800205; call a64_emit32    # mov x5, #16
    xor edi, edi; mov esi, 133; call a64_emit_syscall_checked # FreeBSD SYS_sendto
    # check result
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt err
    mov edi, 0xF8397AC0; call a64_emit32    # str x0, [x22, x25, lsl #3]
    mov edi, 0x91000739; call a64_emit32    # add x25, x25, #1
    mov edi, ebx; call a64_emit_b_to
    # err: if i > 0 return i, else keep negative errno in x0
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 25; call a64_emit_cbz_ph; mov r14, rax
    # done_cnt:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
.Lnub_a64_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

