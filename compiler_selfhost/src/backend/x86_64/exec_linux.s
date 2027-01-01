# SPDX-License-Identifier: GPL-3.0-or-later
# r10 points to argc/argv and r11 to the string allocator. Keep both
# above the full compiler's os.execOutput frame across fork and read.
    push r10
    push r11
    push 0                                  # first capture error
    mov rsi, rdx
    mov edx, 1
    call .Llin_os_exec_start
    add rsp, 24
    ret

# Retry interrupted reads and waits. Preserve an error even if the
# shell exits successfully after writing an incomplete result.
.LreadOutput:
    xor eax, eax
    syscall
    cmp rax, -4
    je .LreadOutput
    test rax, rax
    jns 1f
    mov qword ptr [rbp+16], -1
1:  ret
.LwaitOutput:
    mov eax, 61
    syscall
    cmp rax, -4
    je .LwaitOutput
    test rax, rax
    jns 1f
    mov qword ptr [rbp+16], -1
    mov dword ptr [rsi], 0
1:  ret

# The pipe reader passes the number of bytes read in rax. Grow a
# temporary mapping geometrically. On a failed allocation close the
# read end and report an error after reaping the child.
.Lappend:
    mov rcx, [rdi+8]
    lea r8, [rcx+rax]
    cmp r8, [rdi+16]
    jbe .Lcopy
    push rax
    push rsi
    push rdi
    mov rsi, [rdi+16]
    mov rdi, [rdi]
    lea rdx, [rsi+rsi]
    mov r9, rdx
    mov r10d, 1                             # MREMAP_MAYMOVE
    mov eax, 25
    test rsi, rsi
    jnz 1f
    mov esi, 4096
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                              # mmap
1:  syscall
    pop rdi
    test rax, rax
    js .Lalloc_fail
    mov [rdi], rax
    test r9, r9
    cmovz r9, rsi
    mov [rdi+16], r9
    pop rsi
    pop rax
.Lcopy:
    mov rcx, rax
    mov rax, [rdi+8]
    add [rdi+8], rcx
    add rax, [rdi]
    mov rdi, rax
    rep movsb
    ret
.Lalloc_fail:
    add rsp, 24
    mov qword ptr [rbp+16], -1
    jmp .Lloe_rd_done

.Lfree:
    mov rsi, [rdi+16]
    test rsi, rsi
    jz 1f
    mov rdi, [rdi]
    mov eax, 11
    syscall
1:  ret
