# SPDX-License-Identifier: GPL-3.0-or-later
# rcx = signed index, rdx = length. Called only on a failing scalar
# access. Build the message backwards and issue a single write to stderr.
    mov r8, rcx
    mov rax, rdx
    mov rsi, rsp
    sub rsp, 96
    mov word ptr [rsi-2], 0x0a29
    sub rsi, 2
    mov ecx, 10
    call .Lbounds_decimal
    lea rdi, [rip+.Lbounds_length]
    mov edx, offset .Llength_size
    call .Lbounds_prepend
    mov rax, r8
    test rax, rax
    jns 1f
    neg rax                  # unsigned magnitude, including INT64_MIN
1:  call .Lbounds_decimal
    test r8, r8
    jns 2f
    dec rsi
    mov byte ptr [rsi], '-'
2:  lea rdi, [rip+.Lbounds_prefix]
    mov edx, offset .Lprefix_size
    call .Lbounds_prepend
    lea rdx, [rsp+96]
    sub rdx, rsi
    mov edi, 2
    mov eax, 1
    syscall
    mov edi, 101
    mov eax, 231
    syscall
    ud2
.Lbounds_decimal:
    xor edx, edx
    div rcx
    add dl, '0'
    dec rsi
    mov [rsi], dl
    test rax, rax
    jnz .Lbounds_decimal
    ret
.Lbounds_prepend:
    dec rdx
    dec rsi
    mov al, [rdi+rdx]
    mov [rsi], al
    test rdx, rdx
    jnz .Lbounds_prepend
    ret
.Lbounds_prefix:
    .ascii "error: index out of bounds (index "
.Lbounds_length:
    .ascii ", length "
.Lbounds_end:
.set .Llength_size, .Lbounds_end-.Lbounds_length
.set .Lprefix_size, .Lbounds_length-.Lbounds_prefix
