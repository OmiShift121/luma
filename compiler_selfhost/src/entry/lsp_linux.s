# SPDX-License-Identifier: GPL-3.0-or-later
# Linux x86-64. Replace this process with the sibling full compiler's LSP.
# No PATH, shell, workspace paths or user-controlled command arguments.
# On failure fall through to Luma to report an error on stderr.
.intel_syntax noprefix
.text
    sub rsp, 4416
    mov eax, 89                     # readlink("/proc/self/exe", path, PATH_MAX)
    lea rdi, [rip + .Lself]
    mov rsi, rsp
    mov edx, 4096
    syscall
    test rax, rax
    jle .Lfailed
    cmp rax, 4096
    jae .Lfailed
    cmp byte ptr [rsp], '/'
    jne .Lfailed
.Lscan:
    dec rax
    cmp byte ptr [rsp + rax], '/'
    jne .Lscan
    mov dword ptr [rsp + rax + 1], 0x616d756c   # "luma"
    mov byte ptr [rsp + rax + 5], 0

    # Detect a renamed compiler, symlink or hard link back to ourselves.
    mov eax, 4                      # stat("/proc/self/exe", &self)
    lea rdi, [rip + .Lself]
    lea rsi, [rsp + 4112]
    syscall
    test rax, rax
    jnz .Lfailed
    mov eax, 4                      # stat(path, &candidate)
    mov rdi, rsp
    lea rsi, [rsp + 4272]
    syscall
    test rax, rax
    jnz .Lfailed
    mov rax, [rsp + 4112]
    cmp rax, [rsp + 4272]           # st_dev
    jne .Lexec
    mov rax, [rsp + 4120]
    cmp rax, [rsp + 4280]           # st_ino
    je .Lfailed

.Lexec:
    mov rdi, rsp
    lea rsi, [rsp + 4112]
    mov [rsi], rdi
    lea rax, [rip + .Lcommand]
    mov [rsi + 8], rax
    mov qword ptr [rsi + 16], 0
    xor edx, edx
    mov eax, 59                     # execve(path, [path, "lsp"], NULL)
    syscall
    jmp .Lfailed
.Lself:
    .asciz "/proc/self/exe"
.Lcommand:
    .asciz "lsp"
.Lfailed:
    add rsp, 4416
