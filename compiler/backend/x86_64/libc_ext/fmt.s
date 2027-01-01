# compiler/backend/x86_64/libc_ext/fmt.s - bounded printf-style formatting.
#
# luma_snprintf(out, size, format, args, count) -> i32
#   args points to `count` 64-bit slots, one for each value the format uses.
#   Returns the full length, as C's snprintf does; out always ends in a NUL if
#   size > 0. %d %i %u %o %x %X %c %s %p %% with the flags - 0 + space #, width,
#   precision, * and the length prefixes hh h l ll z j t.
#   Returns -1 for any other conversion (floating point and %n included), for
#   too few arguments, and for a length over 2147483647. errno is not touched.

.equ FM_LEFT,  1
.equ FM_ZERO,  2
.equ FM_PLUS,  4
.equ FM_SPACE, 8
.equ FM_ALT,   16

.equ FM_WIDTH, -56
.equ FM_PREC,  -64
.equ FM_FLAGS, -72
.equ FM_COUNT, -80
.equ FM_PRE,   -88              # prefix bytes, then their number at -84
.equ FM_ZEROS, -96
.equ FM_END,   -96              # digits are written downwards from here
.equ FM_FRAME, 104

LCFN luma_snprintf
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, FM_FRAME
    mov rbx, rdi                # out
    mov r12, rsi                # size
    xor r13d, r13d              # length so far
    mov r14, rdx                # format
    mov r15, rcx                # next argument
    mov qword ptr [rbp + FM_COUNT], r8
    test r14, r14
    jz .Lfm_bad
.Lfm_next:
    mov rsi, r14                # literal text up to the next %
1:  movzx eax, byte ptr [r14]
    test eax, eax
    jz 2f
    cmp eax, '%'
    je 2f
    inc r14
    jmp 1b
2:  mov rcx, r14
    sub rcx, rsi
    jz 3f
    push rax; push rax
    call .Lfm_copy
    pop rax; pop rax
3:  test eax, eax
    jz .Lfm_done
    inc r14

    xor r8d, r8d                # flags
4:  movzx eax, byte ptr [r14]
    mov ecx, FM_LEFT
    cmp eax, '-'
    je 5f
    mov ecx, FM_ZERO
    cmp eax, '0'
    je 5f
    mov ecx, FM_PLUS
    cmp eax, '+'
    je 5f
    mov ecx, FM_SPACE
    cmp eax, ' '
    je 5f
    mov ecx, FM_ALT
    cmp eax, '#'
    jne 6f
5:  or r8d, ecx
    inc r14
    jmp 4b
6:  call .Lfm_number
    test rax, rax
    jns 7f
    neg rax                     # a negative * width means left-justified
    or r8d, FM_LEFT
7:  mov qword ptr [rbp + FM_WIDTH], rax
    mov rax, -1
    cmp byte ptr [r14], '.'
    jne 8f
    inc r14
    call .Lfm_number
8:  mov qword ptr [rbp + FM_PREC], rax      # negative: none given

    mov r9d, 4                  # bytes in an integer argument
9:  movzx eax, byte ptr [r14]
    cmp eax, 'h'
    jne 10f
    shr r9d, 1
    jz .Lfm_bad
    inc r14
    jmp 9b
10: cmp eax, 'l'
    je 11f
    cmp eax, 'z'
    je 12f
    cmp eax, 'j'
    je 12f
    cmp eax, 't'
    jne 13f
    jmp 12f
11: cmp byte ptr [r14 + 1], 'l'
    jne 12f
    inc r14
12: cmp r9d, 4
    jne .Lfm_bad
    mov r9d, 8
    inc r14
    movzx eax, byte ptr [r14]
13: inc r14
    mov dword ptr [rbp + FM_FLAGS], r8d
    mov dword ptr [rbp + FM_PRE + 4], 0
    cmp eax, '%'
    jne 14f
    lea rsi, [r14 - 1]
    mov ecx, 1
    call .Lfm_copy
    jmp .Lfm_next
14: sub qword ptr [rbp + FM_COUNT], 1
    jc .Lfm_bad
    mov rdi, qword ptr [r15]
    add r15, 8
    cmp eax, 'd'
    je .Lfm_signed
    cmp eax, 'i'
    je .Lfm_signed
    mov ecx, 10
    cmp eax, 'u'
    je .Lfm_unsigned
    mov ecx, 16
    cmp eax, 'x'
    je .Lfm_unsigned
    cmp eax, 'X'
    je .Lfm_unsigned
    mov ecx, 8
    cmp eax, 'o'
    je .Lfm_unsigned
    cmp eax, 'c'
    je .Lfm_char
    cmp eax, 's'
    je .Lfm_str
    cmp eax, 'p'
    jne .Lfm_bad
    lea rsi, [rip + .Lfm_nil]
    test rdi, rdi
    jz .Lfm_cstr
    mov r9d, 8
    mov ecx, 16
    mov eax, 'x'
    or dword ptr [rbp + FM_FLAGS], FM_ALT
    jmp .Lfm_unsigned

.Lfm_char:
    lea rsi, [rbp + FM_END - 1]
    mov byte ptr [rsi], dil
    mov ecx, 1
    jmp .Lfm_field
.Lfm_str:
    mov rsi, rdi
    test rsi, rsi
    jnz 1f
    lea rsi, [rip + .Lfm_null]
    cmp qword ptr [rbp + FM_PREC], 6
    jae .Lfm_cstr               # unsigned: no precision counts as large
    xor ecx, ecx                # "(null)" is never cut short
    jmp .Lfm_field
1:  mov rdi, rsi                # reads no further than the precision allows
    push rsi; push rsi
    mov rsi, qword ptr [rbp + FM_PREC]
    call lc_strnlen
    pop rsi; pop rsi
    mov rcx, rax
    jmp .Lfm_field
.Lfm_cstr:
    xor ecx, ecx
1:  cmp byte ptr [rsi + rcx], 0
    je .Lfm_field
    inc ecx
    jmp 1b

    # Text rsi, rcx bytes, padded with spaces to the width
.Lfm_field:
    mov qword ptr [rbp + FM_ZEROS], 0
    jmp .Lfm_emit

.Lfm_signed:
    cmp r9d, 8
    je 3f
    cmp r9d, 4
    je 2f
    cmp r9d, 2
    je 1f
    movsx rdi, dil
    jmp 3f
1:  movsx rdi, di
    jmp 3f
2:  movsxd rdi, edi
3:  mov ecx, 10
    mov eax, '-'
    test rdi, rdi
    jns 4f
    neg rdi
    jmp 5f
4:  mov eax, '+'
    test byte ptr [rbp + FM_FLAGS], FM_PLUS
    jnz 5f
    mov eax, ' '
    test byte ptr [rbp + FM_FLAGS], FM_SPACE
    jz 6f
5:  mov dword ptr [rbp + FM_PRE], eax
    mov dword ptr [rbp + FM_PRE + 4], 1
6:  xor r10d, r10d
    jmp .Lfm_digits
.Lfm_unsigned:                  # rdi = value, ecx = base, eax = conversion
    mov r10d, eax
    cmp r9d, 8
    je .Lfm_digits
    cmp r9d, 4
    je 2f
    cmp r9d, 2
    je 1f
    movzx edi, dil
    jmp .Lfm_digits
1:  movzx edi, di
    jmp .Lfm_digits
2:  mov edi, edi
.Lfm_digits:
    lea rsi, [rbp + FM_END]
    mov rax, rdi
    lea r11, [rip + .Lfm_hex]
    cmp r10d, 'X'
    jne 1f
    add r11, 16
1:  test rax, rax
    jz 2f
    xor edx, edx
    div rcx
    movzx edx, byte ptr [r11 + rdx]
    dec rsi
    mov byte ptr [rsi], dl
    jmp 1b
2:  lea rcx, [rbp + FM_END]
    sub rcx, rsi                # digits; none yet for zero
    mov rax, qword ptr [rbp + FM_PREC]
    test rax, rax
    jns 3f
    mov eax, 1
3:  mov edx, dword ptr [rbp + FM_FLAGS]
    sub rax, rcx                # zeros the precision asks for
    jns 4f
    xor eax, eax
4:  test dl, FM_ALT
    jz 6f
    cmp r10d, 'o'
    jne 5f
    test rax, rax
    jnz 6f
    inc eax                     # octal # makes the first digit a 0
    jmp 6f
5:  test rdi, rdi
    jz 6f
    cmp r10d, 'x'
    je 51f
    cmp r10d, 'X'
    jne 6f
51: mov byte ptr [rbp + FM_PRE], '0'
    mov byte ptr [rbp + FM_PRE + 1], r10b
    mov dword ptr [rbp + FM_PRE + 4], 2
6:  and edx, FM_ZERO | FM_LEFT
    cmp edx, FM_ZERO
    jne 7f
    cmp qword ptr [rbp + FM_PREC], 0
    jge 7f
    mov rdx, qword ptr [rbp + FM_WIDTH]
    sub rdx, rcx
    mov r8d, dword ptr [rbp + FM_PRE + 4]
    sub rdx, r8
    cmp rdx, rax
    cmovg rax, rdx
7:  mov qword ptr [rbp + FM_ZEROS], rax

    # [spaces] prefix zeros text(rsi, rcx) [spaces]
.Lfm_emit:
    mov rdx, qword ptr [rbp + FM_WIDTH]
    sub rdx, rcx
    mov eax, dword ptr [rbp + FM_PRE + 4]
    sub rdx, rax
    sub rdx, qword ptr [rbp + FM_ZEROS]
    jns 1f
    xor edx, edx
1:  push rdx; push rcx; push rsi; push rsi
    test byte ptr [rbp + FM_FLAGS], FM_LEFT
    jnz 2f
    mov rcx, rdx
    mov eax, ' '
    call .Lfm_fill
2:  lea rsi, [rbp + FM_PRE]
    mov ecx, dword ptr [rbp + FM_PRE + 4]
    call .Lfm_copy
    mov rcx, qword ptr [rbp + FM_ZEROS]
    mov eax, '0'
    call .Lfm_fill
    pop rsi; pop rsi; pop rcx
    call .Lfm_copy
    pop rcx
    test byte ptr [rbp + FM_FLAGS], FM_LEFT
    jz 3f
    mov eax, ' '
    call .Lfm_fill
3:  cmp r13, 0x7FFFFFFF
    jbe .Lfm_next
.Lfm_bad:
    mov r13, -1
    xor ecx, ecx                # the output is an empty string
    jmp 1f
.Lfm_done:
    cmp r13, 0x7FFFFFFF
    ja .Lfm_bad
    mov rcx, r13
1:  test r12, r12
    jz 3f
    cmp rcx, r12
    jb 2f
    lea rcx, [r12 - 1]
2:  mov byte ptr [rbx + rcx], 0
3:  mov eax, r13d
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    pop rbp
    ret

    # rax = digits at r14 or a * argument. At most 2^31 - 1, else fails.
.Lfm_number:
    cmp byte ptr [r14], '*'
    je 3f
    xor eax, eax
1:  movzx ecx, byte ptr [r14]
    sub ecx, '0'
    cmp ecx, 9
    ja 2f
    lea rax, [rax + rax * 4]
    lea rax, [rcx + rax * 2]
    cmp rax, 0x7FFFFFFF
    ja .Lfm_bad                 # rsp is restored there
    inc r14
    jmp 1b
2:  ret
3:  sub qword ptr [rbp + FM_COUNT], 1
    jc .Lfm_bad
    movsxd rax, dword ptr [r15]
    add r15, 8
    inc r14
    ret

    # Append rcx bytes: from rsi, or all equal to al. Only what fits is stored.
.Lfm_copy:
    call .Lfm_room
    rep movsb
    ret
.Lfm_fill:
    call .Lfm_room
    rep stosb
    ret
.Lfm_room:                      # rdi = target, rcx = bytes that fit
    lea rdi, [rbx + r13]
    lea rdx, [r13 + 1]          # one byte stays free for the NUL
    add r13, rcx
    mov r8, r12
    sub r8, rdx
    ja 1f
    xor ecx, ecx
    ret
1:  cmp rcx, r8
    cmova rcx, r8
    ret
.Lfm_hex: .ascii "0123456789abcdef0123456789ABCDEF"
.Lfm_null: .asciz "(null)"
.Lfm_nil: .asciz "(nil)"
