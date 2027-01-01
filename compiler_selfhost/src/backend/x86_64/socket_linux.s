# SPDX-License-Identifier: GPL-3.0-or-later
# Linux x86-64. rdi/rsi/rcx/r8 are arguments, edx selects the operation,
# r11 points at the generated program's string allocator.
    cmp edx, 2
    jb .Lopen
    je .Laccept
    cmp edx, 3
    je .Lsend
    cmp edx, 4
    je .Lrecv
    cmp edx, 5
    je .Lclose
    cmp edx, 8
    je .Lopen
    cmp edx, 9
    je .Lsendto
    cmp edx, 10
    je .Lrecvbytes
    cmp edx, 11
    je .Lsendbytes

    # poll a single descriptor. Negative timeouts mean an infinite wait
    # to Linux, which isn't part of waitReadable's contract.
    cmp rsi, 0x7fffffff
    ja .Lerror
    cmp rdi, 0x7fffffff
    ja .Lerror
    push 0
    mov [rsp], edi
    mov word ptr [rsp+4], 1
    mov edx, esi
    mov rdi, rsp
    mov esi, 1
    mov eax, 7
    syscall
    pop rcx
    shr rcx, 48
    test cl, 32
    jnz .Lerror
    ret
.Laccept:
    xor esi, esi
    xor edx, edx
    mov eax, 43
    syscall
    ret
.Lclose:
    mov eax, 3
    syscall
    ret
.Lrecvbytes:
    mov rdx, rcx
.LrecvBuffer:
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 45
    syscall
    ret
.Lsendbytes:
    # Clamp the requested count to [0, capacity].
    xor edx, edx
    test r8, r8
    cmovns rdx, r8
    cmp rdx, rcx
    cmova rdx, rcx
    xor r8d, r8d
    xor r9d, r9d
    jmp .LsendPayload
.Lsend:
    xor r8d, r8d
    xor r9d, r9d
.LsendText:
    xor edx, edx
1:  cmp byte ptr [rsi+rdx], 0
    je .LsendPayload
    inc rdx
    jmp 1b
.LsendPayload:
    mov r10d, 0x4000                        # MSG_NOSIGNAL
    mov eax, 44
    syscall
    ret
.Lrecv:
    test rsi, rsi
    jle .Lempty
    cmp rsi, 0x7fffffff
    ja .Lempty
    push rdi
    push rsi
    lea rdi, [rsi+1]
    call r11
    pop rdx
    pop rdi
    test rax, rax
    jz .Lempty
    mov rsi, rax
    call .LrecvBuffer
    test rax, rax
    js .Lempty
    mov byte ptr [rsi+rax], 0
    mov rax, rsi
    ret
.Lempty:
    lea rax, [rip+.Lnul]
    ret
.Lnul:
    .byte 0
.Lerror:
    mov rax, -1
    ret
.Lsendto:
    # Save message and fd while parsing the address.
    mov r11, r8
    push rdi
    mov rdi, rsi
    mov rsi, rcx
    call .Lopen
    pop rcx
    ret
.Lopen:
    cmp rsi, 65535
    ja .Lerror
    # Strict dotted decimal. A null host is the one-argument listener.
    xor r8d, r8d
    test rdi, rdi
    jz .Laddress
    xor ecx, ecx
.Loctet:
    xor r9d, r9d
    xor r10d, r10d
.Ldigit:
    movzx eax, byte ptr [rdi]
    inc rdi
    sub eax, 48
    cmp eax, 9
    ja .Lsep
    inc r10d
    cmp r10d, 3
    ja .Lerror
    imul r9d, r9d, 10
    add r9d, eax
    cmp r9d, 255
    ja .Lerror
    jmp .Ldigit
.Lsep:
    test r10d, r10d
    jz .Lerror
    shl r9d, cl
    or r8d, r9d
    add ecx, 8
    cmp ecx, 32
    je .Lend
    cmp eax, -2
    jne .Lerror
    jmp .Loctet
.Lend:
    cmp eax, -48
    jne .Lerror
.Laddress:
    push rdx
    push 0
    push 2
    rol si, 8
    mov [rsp+2], si
    mov [rsp+4], r8d
    cmp edx, 9
    je .Ldatagram
    mov edi, 2
    mov esi, 1
    cmp edx, 8
    jne 1f
    inc esi                                 # SOCK_DGRAM
1:
    xor edx, edx
    mov eax, 41
    syscall
    test rax, rax
    js .Ldone
    mov rdi, rax
    cmp dword ptr [rsp+16], 1
    je .Lconnect
    cmp dword ptr [rsp+16], 8
    je .Lbind
    push 1
    mov r10, rsp
    mov r8d, 4
    mov esi, 1
    mov edx, 2
    mov eax, 54
    syscall
    add rsp, 8
.Lbind:
    mov rsi, rsp
    mov edx, 16
    mov eax, 49
    syscall
    test rax, rax
    js .Lfail
    cmp dword ptr [rsp+16], 8
    je .Lcheck
    mov esi, 128
    mov eax, 50
    syscall
    jmp .Lcheck
.Lconnect:
    mov rsi, rsp
    mov edx, 16
    mov eax, 42
    syscall
.Lcheck:
    test rax, rax
    js .Lfail
    mov rax, rdi
.Ldone:
    add rsp, 24
    ret
.Lfail:
    push rax
    call .Lclose
    pop rax
    jmp .Ldone

.Ldatagram:
    mov rdi, [rsp+32]                       # fd saved by .Lsendto
    mov rsi, r11
    mov r8, rsp
    mov r9d, 16
    call .LsendText
    jmp .Ldone
