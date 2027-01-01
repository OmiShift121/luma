# compiler/backend/x86_64/libc_ext/rt.s
# Native C/POSIX builtins for standalone Linux x86-64 programs: startup, errno,
# system calls, signals and shared helpers. Each LCFN gets its own section so
# the compiler can emit only the functions a program reaches.
#
# Every routine follows the System V AMD64 ABI. None relies on the caller's
# stack alignment. fs:0 points at the thread block: +0 self, +8 errno (i32).

.macro LCFN name, align=0
    .section .text.lc_\name,"ax",@progbits
    .p2align \align
    .globl lc_\name
lc_\name:
.endm

# The C test harness shares a process with glibc, which owns fs.
.ifdef LC_HARNESS
.macro SET_ERRNO reg
    mov dword ptr [rip + lcb_tcb + 8], \reg
.endm
.else
.macro SET_ERRNO reg
    mov dword ptr fs:[8], \reg
.endm
.endif

# eax = CPU feature bits (see lc_cpu). Clobbers only eax.
.macro CPU_FLAGS
    mov eax, dword ptr [rip + lcb_cpu]
    test eax, eax
    jnz 777f
    call lc_cpu
777:
.endm
.equ CPU_SSSE3, 2
.equ CPU_AVX2,  4
.equ CPU_SHA,   8

    .bss
    .p2align 6
    .globl lcb_tcb, lcb_stack0, lcb_mt, lcb_cpu
lcb_tcb:     .skip 16           # main thread block. Must stay first in .bss.
lcb_stack0:  .skip 8            # initial stack pointer: argc, argv, envp, auxv
lcb_mt:      .skip 4            # nonzero when the program can start threads
lcb_cpu:     .skip 4

# lc_start(rdi = initial rsp, esi = program can start threads)
LCFN start
    lea r8, [rip + lcb_tcb]
    mov qword ptr [r8], r8
    mov qword ptr [rip + lcb_stack0], rdi
    mov dword ptr [rip + lcb_mt], esi
    mov rsi, r8
    mov edi, 0x1002             # ARCH_SET_FS
    mov eax, 158
    syscall
    ret

LCFN __errno_location
.ifdef LC_HARNESS
    lea rax, [rip + lcb_tcb + 8]
.else
    mov rax, qword ptr fs:[0]
    add rax, 8
.endif
    ret

# Tail target for failed system calls: eax = -errno -> errno, rax = -1.
LCFN seterr
    neg eax
    SET_ERRNO eax
    or rax, -1
    ret

# cpuid is slow under virtualization, so the result is computed on demand.
LCFN cpu
    push rbx; push rcx; push rdx; push rsi
    xor eax, eax
    cpuid
    mov esi, eax                # highest basic leaf
    mov eax, 1
    cpuid
    push rcx
    mov eax, 1                  # initialized
    test ecx, 1 << 9; jz 9f
    or eax, CPU_SSSE3
9:  xchg eax, esi               # esi = flags, eax = highest leaf
    cmp eax, 7; jb 8f
    mov eax, 7
    xor ecx, ecx
    cpuid
    mov rcx, qword ptr [rsp]
    bt ebx, 29; jnc 1f          # SHA extensions also use pshufb and pblendw
    bt ecx, 19; jnc 1f
    bt ecx, 9;  jnc 1f
    or esi, CPU_SHA
1:  bt ebx, 5;  jnc 8f
    bt ecx, 27; jnc 8f          # OSXSAVE: the kernel preserves ymm registers
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6; jne 8f
    or esi, CPU_AVX2
8:  pop rcx
    mov eax, esi
    mov dword ptr [rip + lcb_cpu], eax
    pop rsi; pop rdx; pop rcx; pop rbx
    ret

# --- System calls with the C return convention ------------------------------
.macro SYSFN name, nr
LCFN \name
    mov eax, \nr
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret
.endm
.macro SYSFN4 name, nr
LCFN \name
    mov r10, rcx
    mov eax, \nr
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret
.endm

SYSFN  read,          0
SYSFN  write,         1
SYSFN  close,         3
SYSFN  lseek,         8
SYSFN4 pread,         17
SYSFN4 pwrite,        18
SYSFN  socket,        41
SYSFN  connect,       42
SYSFN  shutdown,      48
SYSFN  bind,          49
SYSFN  listen,        50
SYSFN  fsync,         74
SYSFN4 openat,        257
SYSFN  mkdirat,       258
SYSFN  unlinkat,      263
SYSFN4 accept4,       288
SYSFN4 epoll_wait,    232
SYSFN4 epoll_ctl,     233
SYSFN  epoll_create1, 291

LCFN send
    mov r10d, ecx
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 44                 # sendto
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret

LCFN recv
    mov r10d, ecx
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 45                 # recvfrom
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret

LCFN setsockopt
    mov r10, rcx
    mov r8d, r8d
    mov eax, 54
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret

LCFN getsockopt
    mov r10, rcx
    mov eax, 55
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret

# fstat and stat fill the kernel's struct stat, which matches glibc on x86-64.
SYSFN stat,  4
SYSFN fstat, 5

# --- Signals ----------------------------------------------------------------
# signal() has BSD semantics like glibc: the handler stays installed and
# interrupted system calls restart.
LCFN signal
    lea eax, [rdi - 1]
    cmp eax, 63
    ja 9f
    sub rsp, 72                 # two kernel sigactions: handler, flags, restorer, mask
    mov qword ptr [rsp], rsi
    mov qword ptr [rsp + 8], 0x14000000     # SA_RESTART | SA_RESTORER
    lea rax, [rip + 8f]
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], 0
    mov rsi, rsp
    lea rdx, [rsp + 32]
    mov r10d, 8
    mov eax, 13                 # rt_sigaction
    syscall
    mov rcx, qword ptr [rsp + 32]
    add rsp, 72
    test rax, rax
    js lc_seterr
    mov rax, rcx
    ret
9:  mov eax, -22
    jmp lc_seterr
    .p2align 4
    nop                         # unwinders look one byte before the restorer
8:  mov eax, 15                 # rt_sigreturn
    syscall

LCFN sigemptyset
    test rdi, rdi
    jz 9f
    pxor xmm0, xmm0
    xor eax, eax
1:  movdqu xmmword ptr [rdi + rax], xmm0
    add eax, 16
    cmp eax, 128                # sizeof(sigset_t)
    jb 1b
    xor eax, eax
    ret
9:  mov eax, -22
    jmp lc_seterr

LCFN sigaddset
    test rdi, rdi
    jz 9f
    dec esi
    cmp esi, 63
    ja 9f
    bts qword ptr [rdi], rsi
    xor eax, eax
    ret
9:  mov eax, -22
    jmp lc_seterr

LCFN sigprocmask
    mov r10d, 8
    mov eax, 14
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret

LCFN signalfd
    mov r10d, edx
    mov edx, 8
    mov eax, 289                # signalfd4
    syscall
    cmp rax, -4095
    jae lc_seterr
    ret

# --- Random bytes -----------------------------------------------------------
# lc_entropy(rdi = out, rsi = size) -> eax = 1 or 0. Never leaves partially
# random output looking like success and never touches errno.
LCFN entropy
    push rbx; push r12; push r13
    mov rbx, rdi
    mov r12, rsi
1:  test r12, r12
    jz 8f
    mov rdi, rbx
    mov rsi, r12
    xor edx, edx
    mov eax, 318                # getrandom
    syscall
    test rax, rax
    jle 2f
    add rbx, rax
    sub r12, rax
    jmp 1b
2:  cmp eax, -4                 # EINTR
    je 1b
    cmp eax, -38                # ENOSYS: kernel older than 3.17
    jne 9f
    lea rsi, [rip + 7f]
    mov edi, -100
    mov edx, 0x80000            # O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    mov eax, 257
    syscall
    test eax, eax
    js 9f
    mov r13d, eax
3:  test r12, r12
    jz 4f
    mov edi, r13d
    mov rsi, rbx
    mov rdx, r12
    xor eax, eax
    syscall
    cmp eax, -4
    je 3b
    test rax, rax
    jle 4f
    add rbx, rax
    sub r12, rax
    jmp 3b
4:  mov edi, r13d
    mov eax, 3
    syscall
    test r12, r12
    jnz 9f
8:  mov eax, 1
    jmp 5f
9:  xor eax, eax
5:  pop r13; pop r12; pop rbx
    ret
7:  .asciz "/dev/urandom"

LCFN RAND_bytes
    movsxd rsi, esi
    test rsi, rsi
    js 9f
    jz 8f
    test rdi, rdi
    jnz lc_entropy
9:  xor eax, eax
    ret
8:  mov eax, 1
    ret

# --- Internal helpers -------------------------------------------------------
# lc_lock/lc_unlock(rdi = &u32). Preserve rdi, rsi and rdx.
LCFN lock
    cmp dword ptr [rip + lcb_mt], 0
    je 9f
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rdi], ecx
    jne 1f
9:  ret
1:  push rsi; push rdx
2:  mov eax, 2                  # contended
    xchg dword ptr [rdi], eax
    test eax, eax
    jz 3f
    mov esi, 128                # FUTEX_WAIT | FUTEX_PRIVATE_FLAG
    mov edx, 2
    xor r10d, r10d
    mov eax, 202
    syscall
    jmp 2b
3:  pop rdx; pop rsi
    ret

LCFN unlock
    cmp dword ptr [rip + lcb_mt], 0
    je 9f
    xor eax, eax
    xchg dword ptr [rdi], eax
    cmp eax, 2
    jne 9f
    push rsi; push rdx
    mov esi, 129                # FUTEX_WAKE | FUTEX_PRIVATE_FLAG
    mov edx, 1
    mov eax, 202
    syscall
    pop rdx; pop rsi
9:  ret

# lc_getenv(rdi = name, rsi = length) -> rax = value or 0
LCFN getenv
    mov rdx, qword ptr [rip + lcb_stack0]
    xor eax, eax
    test rdx, rdx
    jz 9f
    mov rcx, qword ptr [rdx]
    lea rdx, [rdx + rcx * 8 + 16]           # envp
1:  mov rax, qword ptr [rdx]
    test rax, rax
    jz 9f
    add rdx, 8
    xor ecx, ecx
2:  cmp rcx, rsi
    je 3f
    mov r8b, byte ptr [rax + rcx]
    cmp r8b, byte ptr [rdi + rcx]
    jne 1b
    inc rcx
    jmp 2b
3:  cmp byte ptr [rax + rcx], '='
    jne 1b
    lea rax, [rax + rcx + 1]
9:  ret

# lc_readfile(rdi = path) -> rax = mmapped buffer with a trailing NUL or 0,
# rdx = length, r8 = mapping size. Regular files of up to 16 MiB only.
LCFN readfile
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 144
    mov rsi, rdi
    mov edi, -100
    mov edx, 0x80800            # O_RDONLY | O_NONBLOCK | O_CLOEXEC
    xor r10d, r10d
    mov eax, 257
    syscall
    xor r12d, r12d
    test eax, eax
    js 9f
    mov ebx, eax
    mov edi, eax
    mov rsi, rsp
    mov eax, 5                  # fstat
    syscall
    test eax, eax
    jnz 8f
    mov eax, dword ptr [rsp + 24]
    and eax, 0xF000
    cmp eax, 0x8000             # S_IFREG
    jne 8f
    mov r13, qword ptr [rsp + 48]
    cmp r13, 0x1000000
    ja 8f
    lea r14, [r13 + 4096 + 16]  # room for the NUL and for short overreads
    and r14, -4096
    xor edi, edi
    mov rsi, r14
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    cmp rax, -4095
    jae 8f
    mov r12, rax
    xor r15d, r15d
1:  mov rdx, r13
    sub rdx, r15
    jz 8f
    mov edi, ebx
    lea rsi, [r12 + r15]
    xor eax, eax
    syscall
    cmp eax, -4
    je 1b
    test rax, rax
    jle 8f
    add r15, rax
    jmp 1b
8:  mov edi, ebx
    mov eax, 3
    syscall
9:  mov rax, r12
    mov rdx, r15
    mov r8, r14
    add rsp, 144
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
