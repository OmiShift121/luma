# compiler/backend/x86_64/modules/libc_ext.inc - emission of C/POSIX builtins
# Sources are in x86_64/libc_ext/; tools/build_libc_ext.py packs them as
# sections with relocations. Only sections the program reaches are kept.

SEC_BSS
.p2align 3
cg_lx_off:      .space LX_NSEC * 4      # 0 unused, 1 wanted, 2 scanned, then the code offset
SEC_TEXT

# eax = 1 if builtins use the standalone startup and thread blocks, else 0.
cg_lx_standalone:
    xor eax, eax
    cmp qword ptr [rip + g_libc_used], 0
    je 1f
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne 1f
    mov eax, 1
1:  ret

# Called in _start: lc_start(initial rsp, program can start threads)
cg_lx_startup:
    call cg_lx_standalone
    test eax, eax
    jz 1f
    push rbx
    mov edi, 0xE78948; call emit_u24        # mov rdi, rsp
    mov edi, 0xBE; call emit_u8             # mov esi, imm32
    xor edi, edi
    cmp qword ptr [rip + cg_prog_is_mt], 0
    setne dil
    call emit_u32
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx
    mov esi, PATCH_HELPER
    mov edx, HELPER_LIBC_EXT
    xor ecx, ecx
    call patch_add
    pop rbx
1:  ret

# cg_lx_thread(edi = code offset of the clone flags, esi = code offset of the
# 10-byte tls slot, rdx = replacement): give new threads their own errno.
cg_lx_thread:
    push rdi
    push rsi
    push rdx
    call cg_lx_standalone
    pop rdx
    pop rsi
    pop rdi
    test eax, eax
    jz 1f
    mov eax, edi
    add rax, qword ptr [rip + g_code_buf]
    or dword ptr [rax], 0x80000             # CLONE_SETTLS
    mov eax, esi
    add rax, qword ptr [rip + g_code_buf]
    mov rcx, qword ptr [rdx]
    mov qword ptr [rax], rcx
    movzx ecx, word ptr [rdx + 8]
    mov word ptr [rax + 8], cx
1:  ret

# Emit the wanted sections and bind calls to them.
cg_lx_emit:
    cmp qword ptr [rip + g_libc_used], 0
    je .Lclx_ret0
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64
    je 1f
    cmp rax, TARGET_OBJ
    je 1f
.Lclx_ret0:
    ret
1:  push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    lea rdi, [rip + cg_lx_off]
    mov esi, LX_NSEC * 4
    call mem_zero
    lea rbx, [rip + cg_lx_off]
    call cg_lx_standalone
    test eax, eax
    jz 2f
    mov dword ptr [rbx + LX_START * 4], 1
2:  # Sections that calls refer to
    xor r12d, r12d
    xor r13d, r13d                          # number found
3:  cmp r12, qword ptr [rip + g_fn_count]
    jae 4f
    mov edi, r12d
    call cg_lx_section
    test eax, eax
    jz 31f
    dec eax
    mov dword ptr [rbx + rax * 4], 1
    inc r13d
31: inc r12d
    jmp 3b
4:  cmp dword ptr [rbx + LX_START * 4], 0
    jne 5f
    test r13d, r13d
    jz .Lclx_done
5:  # Close over the relocations
    xor r14d, r14d                          # changed
    xor r12d, r12d
6:  cmp r12d, LX_NSEC
    jae 9f
    cmp dword ptr [rbx + r12 * 4], 1
    jne 8f
    mov dword ptr [rbx + r12 * 4], 2
    call cg_lx_rels
7:  test ecx, ecx
    jz 8f
    mov eax, dword ptr [rdx + 4]
    add rdx, 8
    dec ecx
    test eax, eax
    js 7b
    call cg_lx_target
    cmp dword ptr [rbx + rax * 4], 0
    jne 7b
    mov dword ptr [rbx + rax * 4], 1
    mov r14d, 1
    jmp 7b
8:  inc r12d
    jmp 6b
9:  test r14d, r14d
    jnz 5b

    # Unpack everything, then slide the wanted sections together.
10: test qword ptr [rip + g_code_len], 15
    jz 11f
    mov edi, 0xCC
    call emit_u8
    jmp 10b
11: mov r14, qword ptr [rip + g_code_len]   # unpacked sections
    lea rdi, [rip + .Lx64_libc_ext_blob]
    mov esi, .Lx64_libc_ext_blob_end - .Lx64_libc_ext_blob
    call emit_lz_code
    mov r15, r14                            # next free offset
    xor r12d, r12d
12: cmp r12d, LX_NSEC
    jae 15f
    cmp dword ptr [rbx + r12 * 4], 0
    je 14f
    lea rdx, [rip + .Lx64_libc_ext_tab]
    mov rax, r12
    shl rax, 4
    add rdx, rax
    movzx ecx, word ptr [rdx + 6]           # alignment: 1 or 16
    dec ecx
    mov rsi, qword ptr [rip + g_code_buf]
32: test r15d, ecx
    jz 33f
    mov byte ptr [rsi + r15], 0xCC
    inc r15
    jmp 32b
33: mov dword ptr [rbx + r12 * 4], r15d
    mov esi, dword ptr [rdx]
    add rsi, r14
    movzx ecx, word ptr [rdx + 4]           # size; the packed section is padded to 16
    mov rdx, qword ptr [rip + g_code_buf]
    add rsi, rdx
    lea rdi, [rdx + r15]
    add r15, rcx
13: mov rax, qword ptr [rsi]
    mov rdx, qword ptr [rsi + 8]
    mov qword ptr [rdi], rax
    mov qword ptr [rdi + 8], rdx
    add rsi, 16
    add rdi, 16
    sub ecx, 16
    jg 13b
14: inc r12d
    jmp 12b
15: mov qword ptr [rip + g_code_len], r15

    # State block, then relocations
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    mov r14, rax
    add rax, LX_BSS
    mov qword ptr [rip + g_bss_size], rax
    xor r12d, r12d
16: cmp r12d, LX_NSEC
    jae 20f
    mov r13d, dword ptr [rbx + r12 * 4]
    test r13d, r13d
    jz 19f
    call cg_lx_rels
17: test ecx, ecx
    jz 19f
    mov edi, dword ptr [rdx]
    mov eax, dword ptr [rdx + 4]
    add rdx, 8
    dec ecx
    add edi, r13d                           # site
    test eax, eax
    js 18f
    call cg_lx_target
    mov eax, dword ptr [rbx + rax * 4]
    lea esi, [rdi + 4]
    sub eax, esi
    mov rsi, qword ptr [rip + g_code_buf]
    mov dword ptr [rsi + rdi], eax
    jmp 17b
18: and eax, 0x7FFFFFFF
    push rcx
    push rdx
    lea edx, [rax + r14]
    mov esi, PATCH_BSS
    xor ecx, ecx
    call patch_add
    pop rdx
    pop rcx
    jmp 17b
19: inc r12d
    jmp 16b

20: mov eax, dword ptr [rbx + LX_START * 4]
    mov qword ptr [rip + g_helper_offs + HELPER_LIBC_EXT * 8], rax
    # Calls become ordinary internal calls.
    xor r12d, r12d
21: cmp r12, qword ptr [rip + g_fn_count]
    jae 23f
    mov edi, r12d
    call cg_lx_section
    test eax, eax
    jz 22f
    dec eax
    mov ecx, dword ptr [rbx + rax * 4]
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov dword ptr [rax + FN_OFF_CODE_OFF], ecx
22: inc r12d
    jmp 21b
23: xor r12d, r12d
24: cmp r12, qword ptr [rip + g_patch_count]
    jae .Lclx_done
    mov r13, r12
    shl r13, PATCH_SHIFT
    add r13, qword ptr [rip + g_patches]
    cmp dword ptr [r13 + PATCH_OFF_KIND], PATCH_EXTERN
    jne 25f
    mov edi, dword ptr [r13 + PATCH_OFF_TARGET]
    call cg_lx_section
    test eax, eax
    jz 25f
    mov dword ptr [r13 + PATCH_OFF_KIND], PATCH_CALL_FN
25: inc r12d
    jmp 24b
.Lclx_done:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# edi = function index -> eax = section + 1 if this program calls the native
# code for it, otherwise 0. Clobbers rcx.
cg_lx_section:
    mov eax, edi
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz 1f
    mov ecx, dword ptr [rax + FN_OFF_FRAME]
    movzx eax, cl
    cmp qword ptr [rip + g_target], TARGET_OBJ
    jne 2f
    test ecx, 0x10000
    jnz 2f
1:  xor eax, eax
2:  ret

# rax = section a relocation names -> the one to use. LUMA_MALLOC_GUARD is for finding
# errors, so release builds have one small routine in place of that mode.
cg_lx_target:
    cmp qword ptr [rip + g_release], 0
    je 1f
    push rcx
    lea ecx, [rax - LX_GUARD_ON]
    cmp ecx, LX_GUARD_FREE - LX_GUARD_ON
    pop rcx
    ja 1f
    mov eax, LX_GUARD_OFF
1:  ret

# r12 = section -> rdx = its relocations, ecx = their number
cg_lx_rels:
    lea rdx, [rip + .Lx64_libc_ext_tab]
    mov rax, r12
    shl rax, 4
    add rax, rdx
    mov ecx, dword ptr [rax + 12]
    mov eax, dword ptr [rax + 8]
    lea rdx, [rdx + rax * 8 + LX_NSEC * 16]
    ret
