# Compare an auto-seeded scalar draw with both one-iteration reductions.
# Keep the clock constant across calls and reproduce RDTSC's register writes.
.macro rdtsc
    mov eax, 123
    mov edx, 45
.endm
.include "compiler/backend/x86_64/stdlib_ext_blob.s"

.bss
.balign 64
state: .space 256
.text
.macro draw op
    lea r10, [rip + state]
    mov qword ptr [r10], 0
    mov edi, \op
    mov esi, 1
    mov edx, 17
    call _luma_x64_stdlib_ext_start
.endm

.global _start
_start:
    draw 13                          # scalar
    mov r12, rax
    draw 22                          # 17 ^ draw
    xor rax, 17
    mov edi, 22
    cmp rax, r12
    jne done
    draw 23                          # 17 + draw
    sub rax, 17
    mov edi, 23
    cmp rax, r12
    jne done
    xor edi, edi
done:
    mov eax, 60
    syscall
