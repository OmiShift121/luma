# compiler/backend/x86_64/libc_ext/time.s
# Clocks through the vDSO, local time from TZif files or POSIX TZ rules, and
# strftime in the C locale. struct tm follows glibc: nine i32 fields, then
# tm_gmtoff (i64 at 40) and tm_zone (pointer at 48).
.equ TM_SEC, 0
.equ TM_MIN, 4
.equ TM_HOUR, 8
.equ TM_MDAY, 12
.equ TM_MON, 16
.equ TM_YEAR, 20
.equ TM_WDAY, 24
.equ TM_YDAY, 28
.equ TM_ISDST, 32
.equ TM_GMTOFF, 40
.equ TM_ZONE, 48

    .bss
    .p2align 4
    .globl lcb_tzready, lcb_tzhas, lcb_tzwide, lcb_vdso
lcb_vdso:    .skip 8            # 0 unknown, 1 unavailable, else the function
lcb_tzlock:  .skip 4
lcb_tzready: .skip 4
# POSIX rule: offsets are seconds east of UTC
lcb_tzstd:   .skip 8
lcb_tzdst:   .skip 8
lcb_tzhas:   .skip 4            # 1 standard only, 2 with daylight time, 0 no rule
             .skip 4
lcb_tzr1:    .skip 20           # kind, a, b, c, seconds
lcb_tzr2:    .skip 20
lcb_tzn1:    .skip 32
lcb_tzn2:    .skip 32
# TZif tables inside the mapped file
lcb_tzcount: .skip 8            # transitions
lcb_tzwide:  .skip 8            # bytes per transition, 0 when there is no file
lcb_tztimes: .skip 8
lcb_tzidx:   .skip 8
lcb_tztypes: .skip 8
lcb_tzntype: .skip 8
lcb_tzabbr:  .skip 8
lcb_tznchar: .skip 8

LCFN vdso
    push rbx; push r12; push r13; push r14; push r15
    mov r15d, 1
    mov rax, qword ptr [rip + lcb_stack0]
    test rax, rax
    jz 90f
    mov rcx, qword ptr [rax]
    lea rax, [rax + rcx * 8 + 16]
1:  add rax, 8                  # skip envp
    cmp qword ptr [rax - 8], 0
    jne 1b
2:  mov rcx, qword ptr [rax]    # auxv
    test rcx, rcx
    jz 90f
    add rax, 16
    cmp rcx, 33                 # AT_SYSINFO_EHDR
    jne 2b
    mov rbx, qword ptr [rax - 8]
    test rbx, rbx
    jz 90f
    mov rsi, qword ptr [rbx + 32]
    add rsi, rbx
    movzx ecx, word ptr [rbx + 56]
    xor edx, edx                # dynamic section
    mov r8, -1                  # load bias
3:  test ecx, ecx
    jz 5f
    cmp dword ptr [rsi], 2
    jne 4f
    mov rdx, qword ptr [rsi + 8]
    add rdx, rbx
4:  cmp dword ptr [rsi], 1
    jne 41f
    cmp r8, -1
    jne 41f
    mov r8, qword ptr [rsi + 8]
    sub r8, qword ptr [rsi + 16]
    add r8, rbx
41: add rsi, 56
    dec ecx
    jmp 3b
5:  test rdx, rdx
    jz 90f
    cmp r8, -1
    je 90f
    xor r12d, r12d              # symbols
    xor r13d, r13d              # strings
    xor r9d, r9d                # DT_HASH
    xor r10d, r10d              # DT_GNU_HASH
6:  mov rax, qword ptr [rdx]
    mov rcx, qword ptr [rdx + 8]
    add rcx, r8
    add rdx, 16
    test rax, rax
    jz 7f
    cmp rax, 5
    cmove r13, rcx
    cmp rax, 6
    cmove r12, rcx
    cmp rax, 4
    cmove r9, rcx
    cmp rax, 0x6FFFFEF5
    cmove r10, rcx
    jmp 6b
7:  test r12, r12
    jz 90f
    test r13, r13
    jz 90f
    mov rbx, r8
    test r9, r9
    jz 8f
    mov r14d, dword ptr [r9 + 4]
    jmp 11f
8:  test r10, r10
    jz 90f
    # The symbol count follows from the last GNU hash chain.
    mov ecx, dword ptr [r10]
    mov eax, dword ptr [r10 + 8]
    lea rdx, [r10 + rax * 8 + 16]
    xor r14d, r14d
9:  test ecx, ecx
    jz 10f
    mov eax, dword ptr [rdx]
    cmp eax, r14d
    cmova r14d, eax
    add rdx, 4
    dec ecx
    jmp 9b
10: mov eax, r14d
    sub eax, dword ptr [r10 + 4]
    jb 90f
    test dword ptr [rdx + rax * 4], 1
    lea r14d, [r14 + 1]
    jz 10b
11: test r14d, r14d
    jz 90f
    cmp word ptr [r12 + 6], 0
    je 12f
    mov edi, dword ptr [r12]
    add rdi, r13
    lea rsi, [rip + 99f]
    call lc_strcmp
    test eax, eax
    jnz 12f
    mov r15, qword ptr [r12 + 8]
    add r15, rbx
    jmp 90f
12: add r12, 24
    dec r14d
    jmp 11b
90: mov qword ptr [rip + lcb_vdso], r15
    mov rax, r15
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
99: .asciz "__vdso_clock_gettime"

LCFN clock_gettime
    push rbp
    mov rbp, rsp
    push rdi; push rsi
    and rsp, -16
    mov rax, qword ptr [rip + lcb_vdso]
    test rax, rax
    jz 3f
1:  mov rdi, qword ptr [rbp - 8]
    mov rsi, qword ptr [rbp - 16]
    test rsi, rsi
    jz 2f                       # the vDSO would fault; the kernel gives EFAULT
    cmp rax, 1
    je 2f
    call rax
    leave
    test eax, eax
    js 4f
    ret
2:  mov eax, 228
    syscall
    leave
    test eax, eax
    js 4f
    ret
3:  call lc_vdso
    jmp 1b
4:  movsxd rax, eax
    jmp lc_seterr

LCFN time
    push rbx
    sub rsp, 16
    mov rbx, rdi
    mov edi, 5                  # CLOCK_REALTIME_COARSE, as the kernel's time()
    mov rsi, rsp
    call lc_clock_gettime
    mov rax, qword ptr [rsp]
    test rbx, rbx
    jz 1f
    mov qword ptr [rbx], rax
1:  add rsp, 16
    pop rbx
    ret

# lc_civil(rdi = seconds, rsi = struct tm) -> eax 0, or -1 if the year does
# not fit. Fills the nine i32 fields with isdst = 0.
LCFN civil
    push rbx; push r12
    mov rax, rdi
    cqo
    mov ecx, 86400
    idiv rcx
    test rdx, rdx
    jns 1f
    add rdx, rcx
    dec rax
1:  mov r8, rax                 # days since 1970-01-01
    mov eax, edx
    xor edx, edx
    mov ecx, 3600
    div ecx
    mov dword ptr [rsi + TM_HOUR], eax
    mov eax, edx
    xor edx, edx
    mov ecx, 60
    div ecx
    mov dword ptr [rsi + TM_MIN], eax
    mov dword ptr [rsi + TM_SEC], edx
    lea rax, [r8 + 4]
    cqo
    mov ecx, 7
    idiv rcx
    lea eax, [edx + 7]
    test edx, edx
    cmovs edx, eax
    mov dword ptr [rsi + TM_WDAY], edx
    mov dword ptr [rsi + TM_ISDST], 0
    lea rax, [r8 + 719468]      # days since 0000-03-01
    cqo
    mov ecx, 146097
    idiv rcx
    test rdx, rdx
    jns 2f
    add rdx, rcx
    dec rax
2:  mov r9, rax                 # era
    mov r10d, edx               # day of era
    mov eax, r10d
    xor edx, edx
    mov ecx, 1460
    div ecx
    mov r11d, r10d
    sub r11d, eax
    mov eax, r10d
    xor edx, edx
    mov ecx, 36524
    div ecx
    add r11d, eax
    mov eax, r10d
    xor edx, edx
    mov ecx, 146096
    div ecx
    sub r11d, eax
    mov eax, r11d
    xor edx, edx
    mov ecx, 365
    div ecx
    mov ebx, eax                # year of era
    imul r9, r9, 400
    add r9, rbx
    imul ecx, ebx, 365
    mov eax, ebx
    shr eax, 2
    add ecx, eax
    mov eax, ebx
    xor edx, edx
    mov r8d, 100
    div r8d
    sub ecx, eax
    sub r10d, ecx               # day of March-based year
    lea eax, [r10 + r10 * 4 + 2]
    xor edx, edx
    mov ecx, 153
    div ecx
    mov r12d, eax               # March-based month
    imul eax, eax, 153
    add eax, 2
    xor edx, edx
    mov ecx, 5
    div ecx
    mov ecx, r10d
    sub ecx, eax
    inc ecx
    mov dword ptr [rsi + TM_MDAY], ecx
    cmp r12d, 10
    jae 3f
    add r12d, 2
    add r10d, 59
    test r9b, 3                 # leap year moves March and later by one
    jnz 4f
    mov rax, r9
    cqo
    mov ecx, 100
    idiv rcx
    test rdx, rdx
    jnz 31f
    test al, 3
    jnz 4f
31: inc r10d
    jmp 4f
3:  sub r12d, 10
    sub r10d, 306
    inc r9
4:  mov dword ptr [rsi + TM_MON], r12d
    mov dword ptr [rsi + TM_YDAY], r10d
    sub r9, 1900
    movsxd rax, r9d
    cmp rax, r9
    jne 5f
    mov dword ptr [rsi + TM_YEAR], r9d
    xor eax, eax
    pop r12; pop rbx
    ret
5:  or eax, -1
    pop r12; pop rbx
    ret

# lc_yeardays(rdi = year) -> rax = days from 1970-01-01 to January 1,
# ecx = 1 in a leap year
LCFN yeardays
    push rbx
    lea r8, [rdi - 1]
    mov rax, r8
    sar rax, 2
    lea rbx, [rax - 492]        # 1969 / 4
    mov rax, r8
    cqo
    mov ecx, 100
    idiv rcx
    test rdx, rdx
    jns 1f
    dec rax
1:  sub rbx, rax
    add rbx, 19
    sar rax, 2
    lea rbx, [rbx + rax - 4]
    lea rax, [rdi - 1970]
    imul rax, rax, 365
    add rax, rbx
    push rax
    xor ecx, ecx
    test dil, 3
    jnz 3f
    mov rax, rdi
    cqo
    mov r8d, 100
    idiv r8
    test rdx, rdx
    jnz 2f
    test al, 3
    jnz 3f
2:  mov ecx, 1
3:  pop rax
    pop rbx
    ret

# lc_tzwhen(rdi = year, rsi = rule) -> rax = local seconds since 1970
LCFN tzwhen
    push rbx
    mov rbx, rsi
    call lc_yeardays
    mov r8, rax                 # January 1
    mov edx, dword ptr [rbx + 4]
    mov eax, dword ptr [rbx]
    cmp eax, 1
    je 3f
    ja 4f
    dec edx                     # Jn: 1-365 without February 29
    cmp edx, 59
    jb 3f
    add edx, ecx
3:  movsxd rdx, edx
    add r8, rdx
    jmp 9f
4:  # Mm.w.d
    lea r9, [rip + 99f]
    movzx eax, word ptr [r9 + rdx * 2 - 2]
    movzx r10d, word ptr [r9 + rdx * 2]
    sub r10d, eax               # days in the month
    cmp edx, 2
    jb 6f
    jne 5f
    add r10d, ecx
    jmp 6f
5:  add eax, ecx
6:  add r8, rax                 # first of the month
    lea rax, [r8 + 4]
    cqo
    mov ecx, 7
    idiv rcx
    mov eax, dword ptr [rbx + 12]
    sub eax, edx
7:  test eax, eax
    jns 71f
    add eax, 7
    jmp 7b
71: cmp eax, 7
    jb 72f
    sub eax, 7
    jmp 71b
72: mov ecx, dword ptr [rbx + 8]
    lea ecx, [rcx * 8 - 8]
    sub ecx, dword ptr [rbx + 8]
    inc ecx
    add eax, ecx                # + 7 * (week - 1)
8:  cmp eax, r10d
    jb 81f
    sub eax, 7                  # week 5 means the last one
    jmp 8b
81: add r8, rax
9:  imul rax, r8, 86400
    movsxd rcx, dword ptr [rbx + 16]
    add rax, rcx
    pop rbx
    ret
99: .short 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 365

# lc_tzparse(rdi = POSIX TZ string) -> eax = 1 if valid. Fills the rule.
LCFN tzparse
    push rbx; push r12; push r13
    mov rbx, rdi
    mov dword ptr [rip + lcb_tzhas], 0
    lea rdi, [rip + lcb_tzn1]
    call 50f
    jc 90f
    call 60f
    jc 90f
    neg rax
    mov qword ptr [rip + lcb_tzstd], rax
    add rax, 3600
    mov qword ptr [rip + lcb_tzdst], rax
    mov r12d, 1
    cmp byte ptr [rbx], 0
    je 80f
    lea rdi, [rip + lcb_tzn2]
    call 50f
    jc 90f
    mov r12d, 2
    movzx eax, byte ptr [rbx]
    test eax, eax
    jz 2f
    cmp eax, ','
    je 3f
    call 60f
    jc 90f
    neg rax
    mov qword ptr [rip + lcb_tzdst], rax
    movzx eax, byte ptr [rbx]
    test eax, eax
    jz 2f
    cmp eax, ','
    je 3f
    jmp 90f
2:  lea rbx, [rip + 99f]
3:  inc rbx
    lea r13, [rip + lcb_tzr1]
    call 70f
    jc 90f
    cmp byte ptr [rbx], ','
    jne 90f
    inc rbx
    lea r13, [rip + lcb_tzr2]
    call 70f
    jc 90f
    cmp byte ptr [rbx], 0
    jne 90f
80: mov dword ptr [rip + lcb_tzhas], r12d
    mov eax, 1
    jmp 91f
90: xor eax, eax
91: pop r13; pop r12; pop rbx
    ret
    # Name: letters, or <letters, digits, + and ->. At least three characters.
50: xor ecx, ecx
    xor edx, edx
    cmp byte ptr [rbx], '<'
    jne 51f
    inc rbx
    mov edx, 1
51: movzx eax, byte ptr [rbx]
    mov r8d, eax
    or r8d, 32
    sub r8d, 'a'
    cmp r8d, 26
    jb 53f
    test edx, edx
    jz 54f
    cmp eax, '>'
    je 52f
    cmp eax, '+'
    je 53f
    cmp eax, '-'
    je 53f
    lea r8d, [rax - '0']
    cmp r8d, 10
    jb 53f
    stc
    ret
52: inc rbx
    jmp 54f
53: cmp ecx, 31
    jae 55f
    mov byte ptr [rdi + rcx], al
    inc ecx
    inc rbx
    jmp 51b
54: mov byte ptr [rdi + rcx], 0
    cmp ecx, 3                  # carry set when shorter
    ret
55: stc
    ret
    # [+-]hh[:mm[:ss]] -> rax seconds
60: xor r9d, r9d
    movzx eax, byte ptr [rbx]
    cmp eax, '+'
    je 61f
    cmp eax, '-'
    jne 62f
    inc r9d
61: inc rbx
62: call 65f
    jc 64f
    cmp eax, 167
    ja 63f
    imul r10d, eax, 3600
    cmp byte ptr [rbx], ':'
    jne 68f
    inc rbx
    call 65f
    jc 64f
    cmp eax, 59
    ja 63f
    imul eax, eax, 60
    add r10d, eax
    cmp byte ptr [rbx], ':'
    jne 68f
    inc rbx
    call 65f
    jc 64f
    cmp eax, 59
    ja 63f
    add r10d, eax
68: mov eax, r10d
    test r9d, r9d
    jz 69f
    neg rax
69: clc
    ret
63: stc
64: ret
    # Unsigned decimal of at most five digits -> eax, edx = digits
65: xor eax, eax
    xor edx, edx
66: movzx ecx, byte ptr [rbx]
    sub ecx, '0'
    cmp ecx, 10
    jae 67f
    lea eax, [rax + rax * 4]
    lea eax, [rcx + rax * 2]
    inc rbx
    inc edx
    cmp edx, 5
    jbe 66b
    stc
    ret
67: cmp edx, 1                  # carry set when there were none
    ret
    # Date rule -> r13
70: mov dword ptr [r13 + 16], 7200
    movzx eax, byte ptr [rbx]
    cmp eax, 'M'
    je 73f
    xor r8d, r8d
    cmp eax, 'J'
    je 71f
    inc r8d                     # kind 1: day 0-365
    dec rbx
71: inc rbx
    mov dword ptr [r13], r8d
    call 65b
    jc 64b
    mov dword ptr [r13 + 4], eax
    cmp eax, 365
    ja 63b
    add eax, r8d
    jz 63b                      # J0
    jmp 75f
73: mov dword ptr [r13], 2
    inc rbx
    call 65b
    jc 64b
    mov dword ptr [r13 + 4], eax
    dec eax
    cmp eax, 12
    jae 63b
    cmp byte ptr [rbx], '.'
    jne 63b
    inc rbx
    call 65b
    jc 64b
    mov dword ptr [r13 + 8], eax
    dec eax
    cmp eax, 5
    jae 63b
    cmp byte ptr [rbx], '.'
    jne 63b
    inc rbx
    call 65b
    jc 64b
    mov dword ptr [r13 + 12], eax
    cmp eax, 7
    jae 63b
75: cmp byte ptr [rbx], '/'
    jne 69b
    inc rbx
    call 60b
    jc 64b
    mov dword ptr [r13 + 16], eax
    clc
    ret
99: .asciz ",M3.2.0,M11.1.0"

# lc_tzfile(rdi = path) -> eax = 1 if it is a usable TZif file. The mapping is
# kept: tm_zone points into it.
LCFN tzfile
    push rbx; push r12; push r13; push r14; push r15
    call lc_readfile
    test rax, rax
    jz 90f
    mov rbx, rax
    mov r12, rdx                # length
    mov r15, r8                 # mapping size
    mov r13, rax                # header
    mov r14d, 4
1:  lea rax, [rbx + r12]
    sub rax, r13
    cmp rax, 44
    jb 80f
    cmp dword ptr [r13], 0x66695A54         # "TZif"
    jne 80f
    # Sizes are u32 counts times small factors, so 64-bit sums cannot wrap.
    mov eax, dword ptr [r13 + 32]
    bswap eax
    mov r8d, eax                # transitions
    lea r11, [r14 + 1]
    imul r11, r8
    mov eax, dword ptr [r13 + 36]
    bswap eax
    mov r9d, eax                # types
    lea rax, [r9 + r9 * 2]
    lea r11, [r11 + rax * 2]
    mov eax, dword ptr [r13 + 40]
    bswap eax
    mov r10d, eax               # abbreviation characters
    add r11, r10
    mov eax, dword ptr [r13 + 28]
    bswap eax
    lea rcx, [r14 + 4]
    imul rax, rcx
    add r11, rax
    mov eax, dword ptr [r13 + 24]
    bswap eax
    add r11, rax
    mov eax, dword ptr [r13 + 20]
    bswap eax
    add r11, rax
    lea rdx, [r13 + 44]         # tables
    lea rax, [rbx + r12]
    sub rax, rdx
    cmp r11, rax
    ja 80f
    cmp r14d, 8
    je 2f
    cmp byte ptr [r13 + 4], '2'
    jb 2f
    lea r13, [rdx + r11]        # version 2 and later repeat it with i64 times
    mov r14d, 8
    jmp 1b
2:  test r9d, r9d
    jz 80f
    test r10d, r10d
    jz 80f
    mov qword ptr [rip + lcb_tzcount], r8
    mov qword ptr [rip + lcb_tzntype], r9
    mov qword ptr [rip + lcb_tznchar], r10
    mov qword ptr [rip + lcb_tztimes], rdx
    mov rax, r8
    imul rax, r14
    add rax, rdx
    mov qword ptr [rip + lcb_tzidx], rax
    add rax, r8
    mov qword ptr [rip + lcb_tztypes], rax
    lea rcx, [r9 + r9 * 2]
    lea rax, [rax + rcx * 2]
    mov qword ptr [rip + lcb_tzabbr], rax
    mov qword ptr [rip + lcb_tzwide], r14
    cmp r14d, 8
    jne 9f
    lea rdi, [rdx + r11]        # "\n" rule "\n"
    lea rcx, [rbx + r12]
    cmp rdi, rcx
    jae 9f
    cmp byte ptr [rdi], 10
    jne 9f
    inc rdi
    mov rax, rdi
3:  cmp rax, rcx
    jae 9f
    cmp byte ptr [rax], 10
    je 4f
    inc rax
    jmp 3b
4:  mov byte ptr [rax], 0
    cmp rax, rdi
    je 9f
    call lc_tzparse
9:  mov eax, 1
    jmp 91f
80: mov rdi, rbx
    mov rsi, r15
    mov eax, 11
    syscall
90: xor eax, eax
91: pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# Load the zone once: TZ, then /etc/localtime, then UTC.
LCFN tzload
    push rbx
    sub rsp, 288
    lea rdi, [rip + lcb_tzlock]
    call lc_lock
    cmp dword ptr [rip + lcb_tzready], 0
    jne 9f
    lea rdi, [rip + 90f]
    mov esi, 2
    call lc_getenv
    test rax, rax
    jz 5f
    cmp byte ptr [rax], ':'
    jne 1f
    inc rax
1:  mov rbx, rax
    cmp byte ptr [rax], 0
    je 7f
    cmp byte ptr [rax], '/'
    je 3f
    # Relative names live under the zoneinfo directory.
    lea rsi, [rip + 92f]
    mov rdi, rsp
    mov ecx, 20
    rep movsb
    mov ecx, 256
2:  mov al, byte ptr [rbx]
    mov byte ptr [rdi], al
    test al, al
    jz 21f
    inc rbx
    inc rdi
    dec ecx
    jnz 2b
    jmp 7f
21: mov rdi, rsp
    call lc_tzfile
    test eax, eax
    jnz 8f
    lea rdi, [rsp + 20]
    call lc_tzparse
    test eax, eax
    jnz 8f
    jmp 7f
3:  mov rdi, rbx
    jmp 6f
5:  lea rdi, [rip + 91f]
6:  call lc_tzfile
    test eax, eax
    jnz 8f
7:  lea rdi, [rip + 93f]
    call lc_tzparse
8:  mov dword ptr [rip + lcb_tzready], 1
9:  lea rdi, [rip + lcb_tzlock]
    call lc_unlock
    add rsp, 288
    pop rbx
    ret
90: .ascii "TZ"
91: .asciz "/etc/localtime"
92: .ascii "/usr/share/zoneinfo/"
93: .asciz "UTC0"

LCFN localtime_r
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 64
    mov rbx, qword ptr [rdi]
    mov r12, rsi
    cmp dword ptr [rip + lcb_tzready], 0
    jne 1f
    call lc_tzload
1:  mov r13, qword ptr [rip + lcb_tzwide]
    test r13, r13
    jz 20f
    mov r14, qword ptr [rip + lcb_tzcount]
    test r14, r14
    jz 15f
    mov r15, qword ptr [rip + lcb_tztimes]
    lea rdi, [r14 - 1]
    call 50f
    cmp rbx, rax
    jge 15f
    xor edi, edi
    call 50f
    cmp rbx, rax
    jl 10f
    # times[lo] <= t < times[hi]
    xor ecx, ecx
    lea r8, [r14 - 1]
2:  lea rdi, [rcx + r8]
    shr rdi, 1
    cmp rdi, rcx
    je 3f
    call 50f
    cmp rbx, rax
    cmovge rcx, rdi
    cmovl r8, rdi
    jmp 2b
3:  mov rax, qword ptr [rip + lcb_tzidx]
    movzx ecx, byte ptr [rax + rcx]
    jmp 12f
10: # Before the first transition: the first standard type.
    xor ecx, ecx
    mov rdx, qword ptr [rip + lcb_tztypes]
11: cmp byte ptr [rdx + 4], 0
    je 12f
    add rdx, 6
    inc ecx
    cmp rcx, qword ptr [rip + lcb_tzntype]
    jb 11b
    xor ecx, ecx
12: cmp rcx, qword ptr [rip + lcb_tzntype]
    jb 13f
    xor ecx, ecx
13: lea rcx, [rcx + rcx * 2]
    mov rdx, qword ptr [rip + lcb_tztypes]
    lea rdx, [rdx + rcx * 2]
    mov eax, dword ptr [rdx]
    bswap eax
    movsxd r13, eax             # offset
    movzx r14d, byte ptr [rdx + 4]
    movzx eax, byte ptr [rdx + 5]
    cmp rax, qword ptr [rip + lcb_tznchar]
    jb 14f
    xor eax, eax
14: add rax, qword ptr [rip + lcb_tzabbr]
    mov r15, rax
    jmp 30f
15: # After the last transition the file's rule applies, if it has one.
    cmp dword ptr [rip + lcb_tzhas], 0
    jne 20f
    test r14, r14
    jz 10b
    mov rax, qword ptr [rip + lcb_tzidx]
    movzx ecx, byte ptr [rax + r14 - 1]
    jmp 12b
20: mov r13, qword ptr [rip + lcb_tzstd]
    xor r14d, r14d
    lea r15, [rip + lcb_tzn1]
    cmp dword ptr [rip + lcb_tzhas], 2
    jne 30f
    mov rdi, rbx
    add rdi, r13
    jo 90f
    mov rsi, rsp
    call lc_civil
    test eax, eax
    jnz 90f
    movsxd rdi, dword ptr [rsp + TM_YEAR]
    add rdi, 1900
    mov qword ptr [rsp + 48], rdi
    lea rsi, [rip + lcb_tzr1]
    call lc_tzwhen
    sub rax, r13                # start, in UTC
    mov qword ptr [rsp + 56], rax
    mov rdi, qword ptr [rsp + 48]
    lea rsi, [rip + lcb_tzr2]
    call lc_tzwhen
    sub rax, qword ptr [rip + lcb_tzdst]
    mov rcx, qword ptr [rsp + 56]
    cmp rcx, rax
    jg 21f
    cmp rbx, rcx                # northern: start <= t < end
    jl 30f
    cmp rbx, rax
    jge 30f
    jmp 22f
21: cmp rbx, rax                # southern: not (end <= t < start)
    jl 22f
    cmp rbx, rcx
    jl 30f
22: mov r13, qword ptr [rip + lcb_tzdst]
    mov r14d, 1
    lea r15, [rip + lcb_tzn2]
30: mov rdi, rbx
    add rdi, r13
    jo 90f
    mov rsi, r12
    call lc_civil
    test eax, eax
    jnz 90f
    mov dword ptr [r12 + TM_ISDST], r14d
    mov dword ptr [r12 + 36], 0
    mov qword ptr [r12 + TM_GMTOFF], r13
    mov qword ptr [r12 + TM_ZONE], r15
    mov rax, r12
    jmp 91f
90: mov eax, -75                # EOVERFLOW
    call lc_seterr
    xor eax, eax
91: add rsp, 64
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
50: cmp r13d, 4                 # transition rdi -> rax
    je 51f
    mov rax, qword ptr [r15 + rdi * 8]
    bswap rax
    ret
51: mov eax, dword ptr [r15 + rdi * 4]
    bswap eax
    cdqe
    ret

LCFN strftime
    push rbx
    mov rbx, rdi
    test rsi, rsi
    jz 9f
    xor r8d, r8d
    call lc_strf
    test rax, rax
    js 8f
    mov byte ptr [rbx + rax], 0
    pop rbx
    ret
8:  mov eax, -34                # ERANGE, as glibc 2.41 and POSIX 2024
    call lc_seterr
9:  xor eax, eax
    pop rbx
    ret

# lc_strf(rdi = out, rsi = capacity, rdx = format, rcx = tm, r8d = uppercase)
# -> rax = bytes written, always below the capacity, or -1
.equ F_WIDTH, -48
.equ F_PAD,   -52               # 0, '_', '-' or '0'
.equ F_UPPER, -56
.equ F_LOWER, -60
.equ F_PCT,   -72               # start of this directive
.equ F_UPIN,  -76
.equ F_NUM,   -80               # end of the 32-byte number buffer
LCFN strf
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 88
    mov rbx, rdi
    mov r15, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov dword ptr [rbp + F_UPIN], r8d
.Lsf_next:
    movzx eax, byte ptr [r13]
    test eax, eax
    jz .Lsf_done
    cmp eax, '%'
    je .Lsf_dir
    cmp r12, 1
    jbe .Lsf_full
    mov byte ptr [rbx], al
    inc rbx
    dec r12
    inc r13
    jmp .Lsf_next
.Lsf_done:
    mov rax, rbx
    sub rax, r15
    jmp .Lsf_ret
.Lsf_full:
    mov rax, -1
.Lsf_ret:
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    pop rbp
    ret
.Lsf_dir:
    mov qword ptr [rbp + F_PCT], r13
    xor ecx, ecx
    mov dword ptr [rbp + F_WIDTH], ecx
    mov dword ptr [rbp + F_PAD], ecx
    mov dword ptr [rbp + F_LOWER], ecx
    mov ecx, dword ptr [rbp + F_UPIN]
    mov dword ptr [rbp + F_UPPER], ecx
    xor edx, edx                # '#' seen
1:  inc r13
    movzx eax, byte ptr [r13]
    cmp eax, '_'
    je 2f
    cmp eax, '-'
    je 2f
    cmp eax, '0'
    je 2f
    cmp eax, '^'
    je 3f
    cmp eax, '#'
    jne 4f
    mov edx, 1
    jmp 1b
2:  mov dword ptr [rbp + F_PAD], eax
    jmp 1b
3:  mov dword ptr [rbp + F_UPPER], 1
    jmp 1b
4:  lea ecx, [rax - '0']
    cmp ecx, 10
    jae 6f
    mov eax, dword ptr [rbp + F_WIDTH]
    cmp eax, 100000000
    jae 5f
    lea eax, [rax + rax * 4]
    lea eax, [rcx + rax * 2]
    mov dword ptr [rbp + F_WIDTH], eax
5:  inc r13
    movzx eax, byte ptr [r13]
    jmp 4b
6:  cmp eax, 'E'
    je 7f
    cmp eax, 'O'
    jne 8f
7:  mov esi, eax
    inc r13
    movzx eax, byte ptr [r13]
    # glibc accepts each modifier only where POSIX or an era could apply.
    lea ecx, [rax - 'A']
    cmp ecx, 58
    jae 8f
    lea rdi, [rip + .Lsf_noE]
    cmp esi, 'E'
    je 71f
    add rdi, 8
71: bt qword ptr [rdi], rcx
    jc .Lsf_bad
8:  lea ecx, [rax - '%']
    cmp ecx, 'z' - '%'
    ja .Lsf_bad
    lea rdi, [rip + .Lsf_table]
    movsxd rcx, dword ptr [rdi + rcx * 4]
    add rcx, rdi
    inc r13
    jmp rcx

.Lsf_bad:                       # copy an unknown directive unchanged
    movzx eax, byte ptr [r13]
    cmp eax, 1
    sbb r13, -1                 # step over it unless it is the NUL
    mov rsi, qword ptr [rbp + F_PCT]
    mov rdx, r13
    sub rdx, rsi
    jmp .Lsf_text
.Lsf_pct:
    mov rcx, r13                # only a plain "%%" is an escape
    sub rcx, 2
    cmp rcx, qword ptr [rbp + F_PCT]
    jne .Lsf_pct2
    lea rsi, [r13 - 1]
    mov edx, 1
    jmp .Lsf_text
.Lsf_pct2:
    dec r13
    jmp .Lsf_bad
.Lsf_nl:
    mov al, 10
    jmp 1f
.Lsf_tab:
    mov al, 9
1:  mov byte ptr [rbp + F_NUM - 1], al
    lea rsi, [rbp + F_NUM - 1]
    mov edx, 1
    # Text rsi, length rdx: pad to the width, then copy with case mapping.
.Lsf_text:
    mov ecx, dword ptr [rbp + F_WIDTH]
    sub rcx, rdx
    jg 1f
    xor ecx, ecx
1:  lea rax, [rcx + rdx]
    cmp rax, r12
    jae .Lsf_full
    sub r12, rax
    mov eax, ' '
    cmp dword ptr [rbp + F_PAD], '0'
    cmove eax, dword ptr [rbp + F_PAD]
    mov rdi, rbx
    rep stosb
    mov rcx, rdx
2:  test rcx, rcx
    jz 5f
    movzx eax, byte ptr [rsi]
    cmp dword ptr [rbp + F_LOWER], 0
    je 3f
    lea edx, [rax - 'A']
    cmp edx, 26
    jae 4f
    add eax, 32
    jmp 4f
3:  cmp dword ptr [rbp + F_UPPER], 0
    je 4f
    lea edx, [rax - 'a']
    cmp edx, 26
    jae 4f
    sub eax, 32
4:  mov byte ptr [rdi], al
    inc rdi
    inc rsi
    dec rcx
    jmp 2b
5:  mov rbx, rdi
    jmp .Lsf_next

    # Number rax with at least ecx digits
.Lsf_spc:
    cmp dword ptr [rbp + F_PAD], 0
    jne .Lsf_num
    mov dword ptr [rbp + F_PAD], '_'
.Lsf_num:
    xor r9d, r9d
    test rax, rax
    jns 1f
    neg rax
    inc r9d
1:  lea rsi, [rbp + F_NUM]
    mov r8d, 10
2:  xor edx, edx
    div r8
    add edx, '0'
    dec rsi
    mov byte ptr [rsi], dl
    test rax, rax
    jnz 2b
    lea rdx, [rbp + F_NUM]
    sub rdx, rsi
    add edx, r9d
    mov eax, dword ptr [rbp + F_PAD]
    cmp eax, '-'
    je 6f
    test eax, eax
    jnz 21f
    mov eax, '0'                # an explicit width extends the zeros
21: test ecx, ecx               # %s: padded as text, even before the sign
    jz 6f
    cmp ecx, dword ptr [rbp + F_WIDTH]
    jge 22f
    cmp eax, '0'
    jne 22f
    mov ecx, dword ptr [rbp + F_WIDTH]
    lea r8d, [rcx + 1]          # too wide for the buffer: pad the output
    cmp r8d, 31
    ja .Lsf_wide
22: sub ecx, edx
    jle 6f
    cmp eax, '_'
    je 4f
3:  dec rsi
    mov byte ptr [rsi], '0'
    dec ecx
    jnz 3b
    jmp 6f
4:  mov eax, ecx                # spaces go before the sign and use up width
    cmp rax, r12
    jae .Lsf_full
    sub r12, rax
    sub dword ptr [rbp + F_WIDTH], ecx
    jns 5f
    mov dword ptr [rbp + F_WIDTH], 0
5:  mov byte ptr [rbx], ' '
    inc rbx
    dec ecx
    jnz 5b
6:  test r9d, r9d
    jz 7f
    dec rsi
    mov byte ptr [rsi], '-'
7:  lea rdx, [rbp + F_NUM]
    sub rdx, rsi
    jmp .Lsf_text

.Lsf_wide:
    sub ecx, edx                # zeros between the sign and the digits
    jle 6b
    lea r8, [rcx + rdx]
    cmp r8, r12
    jae .Lsf_full
    sub r12, rcx
    mov dword ptr [rbp + F_WIDTH], 0
    test r9d, r9d
    jz 1f
    mov byte ptr [rbx], '-'
    inc rbx
    dec r12
    xor r9d, r9d
1:  mov rdi, rbx
    mov al, '0'
    rep stosb
    mov rbx, rdi
    jmp 7b

    # Nested format at rsi
.Lsf_sub:
    mov rdi, rbx
    mov rdx, rsi
    mov rsi, r12
    mov rcx, r14
    mov r8d, dword ptr [rbp + F_UPPER]
    call lc_strf
    test rax, rax
    js .Lsf_full
    mov ecx, dword ptr [rbp + F_WIDTH]
    mov rdx, rax
    sub rcx, rax
    jle 2f
    lea rax, [rcx + rdx]
    cmp rax, r12
    jae .Lsf_full
    sub r12, rax
    mov r8d, ' '
    cmp dword ptr [rbp + F_PAD], '0'
    cmove r8d, dword ptr [rbp + F_PAD]
    lea rsi, [rbx + rdx - 1]
    lea rdi, [rsi + rcx]
    xchg rcx, rdx
    std
    rep movsb
    cld
    mov rcx, rdx
    mov rdi, rbx
    add rbx, rax
    mov eax, r8d
    rep stosb
    jmp .Lsf_next
2:  add rbx, rax
    sub r12, rax
    jmp .Lsf_next

.Lsf_a: lea rsi, [rip + .Lsf_days]
    mov eax, dword ptr [r14 + TM_WDAY]
    mov ecx, 7
    mov r8d, 3
    jmp .Lsf_name
.Lsf_A: lea rsi, [rip + .Lsf_days]
    mov eax, dword ptr [r14 + TM_WDAY]
    mov ecx, 7
    xor r8d, r8d
    jmp .Lsf_name
.Lsf_b: lea rsi, [rip + .Lsf_months]
    mov eax, dword ptr [r14 + TM_MON]
    mov ecx, 12
    mov r8d, 3
    jmp .Lsf_name
.Lsf_B: lea rsi, [rip + .Lsf_months]
    mov eax, dword ptr [r14 + TM_MON]
    mov ecx, 12
    xor r8d, r8d
.Lsf_name:
    or dword ptr [rbp + F_UPPER], edx
    cmp eax, ecx
    jae 4f
1:  test eax, eax
    jz 2f
    movzx ecx, byte ptr [rsi]
    lea rsi, [rsi + rcx + 1]
    dec eax
    jmp 1b
2:  movzx edx, byte ptr [rsi]
    inc rsi
    test r8d, r8d
    cmovnz edx, r8d
    jmp .Lsf_text
4:  lea rsi, [rip + .Lsf_q]
    mov edx, 1
    jmp .Lsf_text
.Lsf_c: lea rsi, [rip + .Lsf_fc]
    jmp .Lsf_sub
.Lsf_D: lea rsi, [rip + .Lsf_fD]
    jmp .Lsf_sub
.Lsf_F: lea rsi, [rip + .Lsf_fF]
    jmp .Lsf_sub
.Lsf_R: lea rsi, [rip + .Lsf_fR]
    jmp .Lsf_sub
.Lsf_r: lea rsi, [rip + .Lsf_fr]
    jmp .Lsf_sub
.Lsf_T: lea rsi, [rip + .Lsf_fT]
    jmp .Lsf_sub
.Lsf_C: movsxd rax, dword ptr [r14 + TM_YEAR]
    add rax, 1900
    cqo
    mov ecx, 100
    idiv rcx
    sar rdx, 63                 # round towards minus infinity
    add rax, rdx
    mov ecx, 1                  # glibc does not pad centuries below 10
    jmp .Lsf_num
.Lsf_y: movsxd rax, dword ptr [r14 + TM_YEAR]
    jmp 1f
.Lsf_g: call .Lsf_iso
1:  cqo
    mov ecx, 100
    idiv rcx
    mov rax, rdx
    test rax, rax
    jns 2f
    add rax, 100
2:  mov ecx, 2
    jmp .Lsf_num
.Lsf_G: call .Lsf_iso
    mov ecx, 1
    jmp .Lsf_num
.Lsf_Y: movsxd rax, dword ptr [r14 + TM_YEAR]
    add rax, 1900
    mov ecx, 1
    jmp .Lsf_num
.Lsf_V: call .Lsf_iso
    movsxd rax, ecx
    mov ecx, 2
    jmp .Lsf_num
.Lsf_d: movsxd rax, dword ptr [r14 + TM_MDAY]
    mov ecx, 2
    jmp .Lsf_num
.Lsf_e: movsxd rax, dword ptr [r14 + TM_MDAY]
    mov ecx, 2
    jmp .Lsf_spc
.Lsf_H: movsxd rax, dword ptr [r14 + TM_HOUR]
    mov ecx, 2
    jmp .Lsf_num
.Lsf_k: movsxd rax, dword ptr [r14 + TM_HOUR]
    mov ecx, 2
    jmp .Lsf_spc
.Lsf_I: call .Lsf_h12
    jmp .Lsf_num
.Lsf_l: call .Lsf_h12
    jmp .Lsf_spc
.Lsf_j: movsxd rax, dword ptr [r14 + TM_YDAY]
    inc rax
    mov ecx, 3
    jmp .Lsf_num
.Lsf_M: movsxd rax, dword ptr [r14 + TM_MIN]
    mov ecx, 2
    jmp .Lsf_num
.Lsf_m: movsxd rax, dword ptr [r14 + TM_MON]
    inc rax
    mov ecx, 2
    jmp .Lsf_num
.Lsf_S: movsxd rax, dword ptr [r14 + TM_SEC]
    mov ecx, 2
    jmp .Lsf_num
.Lsf_P: mov edx, 1
.Lsf_p: lea rsi, [rip + .Lsf_ampm]
    mov dword ptr [rbp + F_LOWER], edx
    cmp dword ptr [r14 + TM_HOUR], 12
    jl 1f
    add rsi, 2
1:  mov edx, 2
    jmp .Lsf_text
.Lsf_s: movsxd rdi, dword ptr [r14 + TM_YEAR]
    add rdi, 1900
    call lc_yeardays
    movsxd rcx, dword ptr [r14 + TM_YDAY]
    add rax, rcx
    imul rax, rax, 86400
    movsxd rcx, dword ptr [r14 + TM_HOUR]
    imul rcx, rcx, 3600
    add rax, rcx
    movsxd rcx, dword ptr [r14 + TM_MIN]
    imul rcx, rcx, 60
    add rax, rcx
    movsxd rcx, dword ptr [r14 + TM_SEC]
    add rax, rcx
    sub rax, qword ptr [r14 + TM_GMTOFF]
    xor ecx, ecx
    jmp .Lsf_spc
.Lsf_u: movsxd rax, dword ptr [r14 + TM_WDAY]
    mov ecx, 1
    test eax, eax
    jnz .Lsf_num
    mov eax, 7
    jmp .Lsf_num
.Lsf_w: movsxd rax, dword ptr [r14 + TM_WDAY]
    mov ecx, 1
    jmp .Lsf_num
.Lsf_U: mov eax, dword ptr [r14 + TM_YDAY]
    sub eax, dword ptr [r14 + TM_WDAY]
    jmp 1f
.Lsf_W: mov eax, dword ptr [r14 + TM_WDAY]
    add eax, 6
    xor edx, edx
    mov ecx, 7
    div ecx
    mov eax, dword ptr [r14 + TM_YDAY]
    sub eax, edx
1:  add eax, 7
    cdq
    mov ecx, 7
    idiv ecx
    cdqe
    mov ecx, 2
    jmp .Lsf_num
.Lsf_Z: mov dword ptr [rbp + F_LOWER], edx
    mov rsi, qword ptr [r14 + TM_ZONE]
    xor edx, edx
    test rsi, rsi
    jz .Lsf_text
    push rsi; push rsi
    mov rdi, rsi
    call lc_strlen
    pop rsi; pop rsi
    mov rdx, rax
    jmp .Lsf_text
.Lsf_z: cmp dword ptr [r14 + TM_ISDST], 0
    jl .Lsf_next
    mov rax, qword ptr [r14 + TM_GMTOFF]
    mov dl, '+'
    test rax, rax
    jns 1f
    neg rax
    mov dl, '-'
1:  # The sign is a field of its own and takes the padding width.
    mov ecx, dword ptr [rbp + F_WIDTH]
    dec ecx
    jg 2f
    xor ecx, ecx
2:  lea r8, [rcx + 1]
    cmp r8, r12
    jae .Lsf_full
    sub r12, r8
    push rax
    mov eax, ' '
    cmp dword ptr [rbp + F_PAD], '0'
    cmove eax, dword ptr [rbp + F_PAD]
    mov rdi, rbx
    rep stosb
    mov byte ptr [rdi], dl
    lea rbx, [rdi + 1]
    pop rax
    xor edx, edx
    mov ecx, 60
    div rcx
    xor edx, edx
    div rcx
    imul rax, rax, 100
    add rax, rdx
    mov ecx, 4
    jmp .Lsf_num

.Lsf_h12:
    movsxd rax, dword ptr [r14 + TM_HOUR]
    mov ecx, 2
    cmp eax, 12
    jle 1f
    sub eax, 12
1:  test eax, eax
    jnz 2f
    mov eax, 12
2:  cdqe
    ret

    # ISO 8601 -> rax = year, ecx = week
.Lsf_iso:
    movsxd r8, dword ptr [r14 + TM_YEAR]
    add r8, 1900
    mov r9d, dword ptr [r14 + TM_WDAY]
    mov r10d, dword ptr [r14 + TM_YDAY]
    mov eax, r9d
    add eax, 6
    xor edx, edx
    mov ecx, 7
    div ecx                     # edx = days since Monday
    mov r11d, r10d
    sub r11d, edx
    add r11d, 3                 # this week's Thursday as a day of the year
    js 2f
    push r8; push r11
    mov rdi, r8
    call lc_yeardays
    add ecx, 365
    pop r11; pop r8
    cmp r11d, ecx
    jl 1f
    sub r11d, ecx
    inc r8
1:  mov eax, r11d
    xor edx, edx
    mov ecx, 7
    div ecx
    lea ecx, [rax + 1]
    mov rax, r8
    ret
2:  dec r8
    push r8; push r11
    mov rdi, r8
    call lc_yeardays
    pop r11; pop r8
    lea r11d, [r11 + rcx + 365]
    jmp 1b

    .p2align 3
.Lsf_noE: .quad 0x401edb007411eb              # aAbhBDdeFHIkljMmSUVgGWw
    .quad 0x80000501800029              # aAcxDFXY
.macro SFT l
    .long .Lsf_\l - .Lsf_table
.endm
.Lsf_table:
    SFT pct
    .rept 'A' - '%' - 1
    SFT bad
    .endr
    SFT A; SFT B; SFT C; SFT D; SFT bad; SFT F; SFT G; SFT H; SFT I; SFT bad
    SFT bad; SFT bad; SFT M; SFT bad; SFT bad; SFT P; SFT bad; SFT R; SFT S; SFT T
    SFT U; SFT V; SFT W; SFT T; SFT Y; SFT Z
    .rept 6
    SFT bad
    .endr
    SFT a; SFT b; SFT c; SFT d; SFT e; SFT bad; SFT g; SFT b; SFT bad; SFT j
    SFT k; SFT l; SFT m; SFT nl; SFT bad; SFT p; SFT bad; SFT r; SFT s; SFT tab
    SFT u; SFT bad; SFT w; SFT D; SFT y; SFT z
.Lsf_days:
    .ascii "\006Sunday\006Monday\007Tuesday\011Wednesday\010Thursday\006Friday\010Saturday"
.Lsf_months:
    .ascii "\007January\010February\005March\005April\003May\004June\004July\006August"
    .ascii "\011September\007October\010November\010December"
.Lsf_ampm: .ascii "AMPM"
.Lsf_q:  .ascii "?"
.Lsf_fc: .asciz "%a %b %e %H:%M:%S %Y"
.Lsf_fD: .asciz "%m/%d/%y"
.Lsf_fF: .asciz "%Y-%m-%d"
.Lsf_fR: .asciz "%H:%M"
.Lsf_fr: .asciz "%I:%M:%S %p"
.Lsf_fT: .asciz "%H:%M:%S"
