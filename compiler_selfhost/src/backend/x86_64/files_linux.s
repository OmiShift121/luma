# SPDX-License-Identifier: GPL-3.0-or-later
# Adapt the Linux x86-64 file and clock helpers in rt_fs_os.inc.
# ecx selects the operation, rdi/rsi are arguments, rdx is caller storage.
# r11 = string allocator, r10 = push callback for Vec<str>.
    sub ecx, 64
    cmp ecx, 3
    jbe .Llin_fs_path_start
    cmp ecx, 5
    je .Lwrite
    mov rsi, rdx
    cmp ecx, 4
    je .Llin_fs_rm_start
    cmp ecx, 6
    je .Lread
    cmp ecx, 7
    je .Llist
    lea edx, [rcx-8]
    cmp edx, 2
    jbe .Llin_fs_stat_start
    cmp ecx, 14
    je .Llin_os_nm_start
    lea esi, [rcx-11]
    push rbp
    mov rbp, r11
    call .Llin_os_misc_start
    pop rbp
    ret
.Lwrite:
    xor ecx, ecx
1:  cmp byte ptr [rsi+rcx], 0
    je .Llin_fs_wf_start
    inc rcx
    jmp 1b
.Lread:
    xor edx, edx                            # use the string arena
    push rbp
    mov rbp, r11
    call .Llin_fs_rf_start
    pop rbp
    ret
.Llist:
    # The helper saves the allocator in [rbp] and the push callback
    # remains at [rbp+24] across getdents and vector growth.
    push r10
    push rbp
    mov rbp, r11
    call .Llin_fs_ld_start
    pop rbp
    pop r10
    ret
