# compiler/backend/x86_64/regex_blob.s
# Pure-Assembly x86_64 SSE2 SIMD-Prefiltered Thompson NFA Regex Engine
# Zero libc, zero syscalls, zero heap during compilation, 100% PIC (0 relocations).
# NOTE: Uses Mach-O private labels (L*, no leading dot) so clang -arch x86_64 emits 0 relocations!
#
# Entry: _luma_x64_regex_start(rdi=op, rsi=pat, rdx=text, rcx=arg3, r8=alloc_fn, r9=vec_push_fn) -> rax
#   op 0: test(pat, text) -> bool (0|1)
#   op 1: find(pat, text, out_opt) -> out_opt (str?)
#   op 2: findIndex(pat, text, out_opt) -> out_opt (i64?)
#   op 3: count(pat, text) -> i64
#   op 4: findAll(pat, text, out_vec) -> out_vec (Vec<str>)
#   op 5: replace(pat, text, repl) -> str
#   op 6: replaceAll(pat, text, repl) -> str
#   op 7: split(pat, text, out_vec) -> out_vec (Vec<str>)
#
# Context layout at rbx (4096 bytes on stack):
#   +0    .. +1023 : states[128]     (8B each: +0 op, +1 arg1, +2 arg2, +3 pad, +4 u16 out1, +6 u16 out2)
#   +1024 .. +1535 : classes[16][32] (256-bit charclass bitmaps)
#   +1536 .. +2559 : start_cur[128]  (i64)
#   +2560 .. +3583 : start_nxt[128]  (i64)
#   +3584 .. +3839 : lit_buf[4][64]
#   +3840 .. +3871 : lit_lens[4]
#   +3872 .. +3903 : pf_bytes[4]
#   +3904 : op
#   +3912 : pat
#   +3920 : text
#   +3928 : arg3 (repl or out_ptr)
#   +3936 : alloc_fn
#   +3944 : vec_push_fn
#   +3952 : pat_len
#   +3960 : text_len
#   +3968 : nstates
#   +3976 : nclasses
#   +3984 : flags (bit0=icase, bit1=multiline, bit2=dotall, bit3=has_lazy)
#   +3992 : pf_mode (0=general, 1=pure_lit, 2=pure_alt_lit, 3=lit_prefix, 4=multi_first, 5=anchored, 6=range_first)
#   +4000 : pf_count
#   +4008 : pat_cur
#   +4016 : pat_end
#   +4024 : comp_err
#   +4032 : repl_len
#   +4040 : tmp0
#   +4048 : tmp1
#   +4056 : tmp2

.intel_syntax noprefix
.text
.globl _luma_x64_regex_start
_luma_x64_regex_start:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 4104                   # 4096 context + 8 alignment (5 pushes + rbp = even -> rsp aligned!)
    mov rbx, rsp
    mov qword ptr [rbx], 0          # probe page

    mov qword ptr [rbx + 3904], rdi # op
    mov qword ptr [rbx + 3912], rsi # pat
    mov qword ptr [rbx + 3920], rdx # text
    mov qword ptr [rbx + 3928], rcx # arg3
    mov qword ptr [rbx + 3936], r8  # alloc_fn
    mov qword ptr [rbx + 3944], r9  # vec_push_fn
    xor eax, eax
    mov qword ptr [rbx + 3968], rax # nstates
    mov qword ptr [rbx + 3976], rax # nclasses
    mov qword ptr [rbx + 3984], rax # flags
    mov qword ptr [rbx + 3992], rax # pf_mode
    mov qword ptr [rbx + 4000], rax # pf_count
    mov qword ptr [rbx + 4024], rax # comp_err

    mov rdi, rsi
    call Lr_strlen
    mov qword ptr [rbx + 3952], rax
    mov rsi, qword ptr [rbx + 3912]
    mov qword ptr [rbx + 4008], rsi
    add rsi, rax
    mov qword ptr [rbx + 4016], rsi

    mov rdi, qword ptr [rbx + 3920]
    call Lr_strlen
    mov qword ptr [rbx + 3960], rax

    # Pre-init out_opt / out_vec
    mov rax, qword ptr [rbx + 3904]
    cmp rax, 1; je Lr_init_opt
    cmp rax, 2; je Lr_init_opt
    cmp rax, 4; je Lr_init_vec
    cmp rax, 7; je Lr_init_vec
    jmp Lr_do_compile
Lr_init_opt:
    mov rdi, qword ptr [rbx + 3928]
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    jmp Lr_do_compile
Lr_init_vec:
    mov rdi, qword ptr [rbx + 3928]
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0

Lr_do_compile:
    call Lr_compile
    cmp qword ptr [rbx + 4024], 0
    jne Lr_comp_fail
    call Lr_analyze_pf

    mov rax, qword ptr [rbx + 3904]
    cmp rax, 0; je Lr_op_test
    cmp rax, 1; je Lr_op_find
    cmp rax, 2; je Lr_op_find_idx
    cmp rax, 3; je Lr_op_count
    cmp rax, 4; je Lr_op_find_all
    cmp rax, 5; je Lr_op_replace
    cmp rax, 6; je Lr_op_replace_all
    cmp rax, 7; je Lr_op_split
    jmp Lr_ret0

Lr_comp_fail:
    mov rax, qword ptr [rbx + 3904]
    cmp rax, 1; je Lr_ret_arg3
    cmp rax, 2; je Lr_ret_arg3
    cmp rax, 4; je Lr_ret_arg3
    cmp rax, 7; je Lr_ret_arg3
    cmp rax, 5; je Lr_ret_text
    cmp rax, 6; je Lr_ret_text
    jmp Lr_ret0

Lr_ret_text:
    mov rax, qword ptr [rbx + 3920]
    jmp Lr_exit
Lr_ret_arg3:
    mov rax, qword ptr [rbx + 3928]
    jmp Lr_exit
Lr_ret0:
    xor eax, eax
Lr_exit:
    add rsp, 4104
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# ============================================================================
# Helpers: SSE2 strlen, memcpy, hex_val, set_class_bit, fill_predef_class
# ============================================================================
Lr_strlen:
    test rdi, rdi
    jz Lrsl_z
    mov rax, rdi
    pxor xmm0, xmm0
Lrsl_a:
    test al, 15
    jz Lrsl_v
    cmp byte ptr [rax], 0
    je Lrsl_d
    inc rax
    jmp Lrsl_a
Lrsl_v:
    movdqa xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb ecx, xmm1
    test ecx, ecx
    jnz Lrsl_h
    add rax, 16
    jmp Lrsl_v
Lrsl_h:
    bsf ecx, ecx
    add rax, rcx
Lrsl_d:
    sub rax, rdi
    ret
Lrsl_z:
    xor eax, eax
    ret

# Lr_memcpy(rdi=dst, rsi=src, rdx=len)
Lr_memcpy:
    test rdx, rdx
    jz Lrmc_r
Lrmc_16:
    cmp rdx, 16
    jb Lrmc_1
    movdqu xmm0, xmmword ptr [rsi]
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 16; add rdi, 16; sub rdx, 16
    jmp Lrmc_16
Lrmc_1:
    mov rcx, rdx
    cld
    rep movsb
Lrmc_r:
    ret

# Lr_hex_val(edi=ch) -> eax=0..15 or -1
Lr_hex_val:
    lea eax, [rdi - 48]
    cmp eax, 10; jb Lrhv_ok
    mov eax, edi; or eax, 32; sub eax, 97
    cmp eax, 6; jb Lrhv_af
    mov eax, -1; ret
Lrhv_af:
    add eax, 10
Lrhv_ok:
    ret

# Lr_set_class_bit(rdi=class_ptr, esi=byte, edx=icase)
Lr_set_class_bit:
    and esi, 255
    mov eax, esi; shr eax, 3
    mov ecx, esi; and ecx, 7
    mov r8d, 1; shl r8d, cl
    or byte ptr [rdi + rax], r8b
    test edx, edx; jz Lrscb_r
    mov eax, esi; or eax, 32; sub eax, 97
    cmp eax, 26; jae Lrscb_r
    xor esi, 32
    mov eax, esi; shr eax, 3
    mov ecx, esi; and ecx, 7
    mov r8d, 1; shl r8d, cl
    or byte ptr [rdi + rax], r8b
Lrscb_r:
    ret

# Lr_fill_predef_class(rdi=class_ptr, esi=letter 'd','D','w','W','s','S')
Lr_fill_predef_class:
    xor r9d, r9d                    # negate
    cmp esi, 97; jae Lfpc_lc
    mov r9d, 1; or esi, 32
Lfpc_lc:
    xor r8d, r8d                    # c = 0..255
Lfpc_l:
    cmp esi, 100; je Lfpc_d
    cmp esi, 119; je Lfpc_w
    cmp r8d, 32; je Lfpc_y
    lea eax, [r8 - 9]; cmp eax, 5; jb Lfpc_y
    jmp Lfpc_n
Lfpc_d:
    lea eax, [r8 - 48]; cmp eax, 10; jb Lfpc_y
    jmp Lfpc_n
Lfpc_w:
    lea eax, [r8 - 48]; cmp eax, 10; jb Lfpc_y
    mov eax, r8d; or eax, 32; sub eax, 97; cmp eax, 26; jb Lfpc_y
    cmp r8d, 95; je Lfpc_y
Lfpc_n:
    test r9d, r9d; jnz Lfpc_set
    jmp Lfpc_nx
Lfpc_y:
    test r9d, r9d; jnz Lfpc_nx
Lfpc_set:
    mov eax, r8d; shr eax, 3
    mov ecx, r8d; and ecx, 7
    mov r10d, 1; shl r10d, cl
    or byte ptr [rdi + rax], r10b
Lfpc_nx:
    inc r8d; cmp r8d, 256; jb Lfpc_l
    ret

# ============================================================================
# Compiler: Lr_emit, Lr_shift_states, Lr_clone_states, Lr_compile
# ============================================================================
# Lr_emit(edi=op, esi=arg1, edx=arg2, ecx=out1, r8d=out2) -> eax=state_idx
Lr_emit:
    mov rax, qword ptr [rbx + 3968]
    cmp rax, 127; jae Lrem_full
    lea r9, [rbx + rax * 8]
    mov byte ptr [r9 + 0], dil
    mov byte ptr [r9 + 1], sil
    mov byte ptr [r9 + 2], dl
    mov byte ptr [r9 + 3], 0
    mov word ptr [r9 + 4], cx
    mov word ptr [r9 + 6], r8w
    lea r10, [rax + 1]
    mov qword ptr [rbx + 3968], r10
    ret
Lrem_full:
    mov qword ptr [rbx + 4024], 1
    mov eax, -1
    ret

# Lr_shift_states(rdi=a0, rsi=a1)
Lr_shift_states:
    mov r8, qword ptr [rbx + 3968]
    cmp r8, 127; jae Lrsh_err
    mov r9, rsi
Lrsh_l:
    cmp r9, rdi; jbe Lrsh_done
    dec r9
    mov rax, qword ptr [rbx + r9 * 8]
    # Relocate out1 (bits 32..47)
    mov rcx, rax; shr rcx, 32; and ecx, 0xFFFF
    cmp rcx, rdi; jb Lrsh_o2
    cmp rcx, rsi; ja Lrsh_o2
    inc rcx
    mov r10, 0xFFFF00000000; not r10; and rax, r10
    shl rcx, 32; or rax, rcx
Lrsh_o2:
    mov rcx, rax; shr rcx, 48
    cmp rcx, rdi; jb Lrsh_st
    cmp rcx, rsi; ja Lrsh_st
    inc rcx
    mov r10, 0x0000FFFFFFFFFFFF; and rax, r10
    shl rcx, 48; or rax, rcx
Lrsh_st:
    mov qword ptr [rbx + r9 * 8 + 8], rax
    jmp Lrsh_l
Lrsh_done:
    inc r8
    mov qword ptr [rbx + 3968], r8
    ret
Lrsh_err:
    mov qword ptr [rbx + 4024], 1
    ret

# Lr_clone_states(rdi=a0, rsi=a1) -> rax=new_start
Lr_clone_states:
    mov r8, qword ptr [rbx + 3968]  # dst_start
    mov r9, rsi; sub r9, rdi        # count
    lea r10, [r8 + r9]
    cmp r10, 127; jae Lrcl_err
    mov r11, r8; sub r11, rdi       # delta
    xor edx, edx
Lrcl_l:
    cmp rdx, r9; jae Lrcl_done
    lea rcx, [rdi + rdx]
    mov rax, qword ptr [rbx + rcx * 8]
    push r10
    mov rcx, rax; shr rcx, 32; and ecx, 0xFFFF
    cmp rcx, rdi; jb Lrcl_o2
    cmp rcx, rsi; ja Lrcl_o2
    add rcx, r11
    mov r10, 0xFFFF00000000; not r10; and rax, r10
    shl rcx, 32; or rax, rcx
Lrcl_o2:
    mov rcx, rax; shr rcx, 48
    cmp rcx, rdi; jb Lrcl_st
    cmp rcx, rsi; ja Lrcl_st
    add rcx, r11
    mov r10, 0x0000FFFFFFFFFFFF; and rax, r10
    shl rcx, 48; or rax, rcx
Lrcl_st:
    pop r10
    lea rcx, [r8 + rdx]
    mov qword ptr [rbx + rcx * 8], rax
    inc rdx
    jmp Lrcl_l
Lrcl_done:
    mov qword ptr [rbx + 3968], r10
    mov rax, r8
    ret
Lrcl_err:
    mov qword ptr [rbx + 4024], 1
    mov rax, r8
    ret

Lr_compile:
    mov r8, qword ptr [rbx + 4008]
    mov r9, qword ptr [rbx + 4016]
    mov rax, r9; sub rax, r8
    cmp rax, 3; jb Lrc_go
    cmp byte ptr [r8], 40; jne Lrc_go
    cmp byte ptr [r8 + 1], 63; jne Lrc_go
    lea r10, [r8 + 2]
    xor r11d, r11d
Lrc_fl:
    cmp r10, r9; jae Lrc_go
    movzx eax, byte ptr [r10]
    cmp al, 41; je Lrc_fl_ok
    cmp al, 105; je Lrc_fi
    cmp al, 109; je Lrc_fm
    cmp al, 115; je Lrc_fs
    jmp Lrc_go
Lrc_fi: or r11, 1; inc r10; jmp Lrc_fl
Lrc_fm: or r11, 2; inc r10; jmp Lrc_fl
Lrc_fs: or r11, 4; inc r10; jmp Lrc_fl
Lrc_fl_ok:
    mov qword ptr [rbx + 3984], r11
    inc r10
    mov qword ptr [rbx + 4008], r10
Lrc_go:
    call Lr_parse_expr
    cmp qword ptr [rbx + 4024], 0; jne Lrc_ret
    mov r8, qword ptr [rbx + 4008]
    cmp r8, qword ptr [rbx + 4016]; jne Lrc_err
    xor edi, edi; xor esi, esi; xor edx, edx
    mov ecx, 0xFFFF; mov r8d, 0xFFFF
    call Lr_emit
    ret
Lrc_err:
    mov qword ptr [rbx + 4024], 1
Lrc_ret:
    ret

Lr_parse_expr:
    push r12; push r13; push r14
    sub rsp, 128                    # end_jmps[16]
    mov r12, qword ptr [rbx + 3968] # b0
    call Lr_parse_branch
    cmp qword ptr [rbx + 4024], 0; jne Lrpe_ret
    mov r8, qword ptr [rbx + 4008]
    cmp r8, qword ptr [rbx + 4016]; jae Lrpe_ret
    cmp byte ptr [r8], 124; jne Lrpe_ret
    xor r13d, r13d                  # end_jmp count
Lrpe_alt:
    mov rdi, r12
    mov rsi, qword ptr [rbx + 3968]
    call Lr_shift_states
    cmp qword ptr [rbx + 4024], 0; jne Lrpe_ret
    mov edi, 5; xor esi, esi; xor edx, edx; mov ecx, 0xFFFF; mov r8d, 0xFFFF
    call Lr_emit
    cmp qword ptr [rbx + 4024], 0; jne Lrpe_ret
    cmp r13, 16; jae Lrpe_err
    mov qword ptr [rsp + r13 * 8], rax
    inc r13
    mov r14, qword ptr [rbx + 3968] # next_b0
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4       # OP_SPLIT
    mov byte ptr [r10 + 1], 0
    mov byte ptr [r10 + 2], 0
    mov byte ptr [r10 + 3], 0
    lea eax, [r12 + 1]
    mov word ptr [r10 + 4], ax
    mov word ptr [r10 + 6], r14w
    inc qword ptr [rbx + 4008]      # consume '|'
    mov r12, r14
    call Lr_parse_branch
    cmp qword ptr [rbx + 4024], 0; jne Lrpe_ret
    mov r8, qword ptr [rbx + 4008]
    cmp r8, qword ptr [rbx + 4016]; jae Lrpe_patch
    cmp byte ptr [r8], 124; je Lrpe_alt
Lrpe_patch:
    mov rax, qword ptr [rbx + 3968]
    xor ecx, ecx
Lrpe_pl:
    cmp rcx, r13; jae Lrpe_ret
    mov rdx, qword ptr [rsp + rcx * 8]
    mov word ptr [rbx + rdx * 8 + 4], ax
    inc rcx
    jmp Lrpe_pl
Lrpe_err:
    mov qword ptr [rbx + 4024], 1
Lrpe_ret:
    add rsp, 128
    pop r14; pop r13; pop r12
    ret

Lr_parse_branch:
Lrpb_l:
    cmp qword ptr [rbx + 4024], 0; jne Lrpb_r
    mov r8, qword ptr [rbx + 4008]
    cmp r8, qword ptr [rbx + 4016]; jae Lrpb_r
    movzx eax, byte ptr [r8]
    cmp al, 124; je Lrpb_r
    cmp al, 41; je Lrpb_r
    call Lr_parse_piece
    jmp Lrpb_l
Lrpb_r:
    ret

Lr_chk_lazy:
    mov r8, qword ptr [rbx + 4008]
    cmp r8, qword ptr [rbx + 4016]; jae Lrclz_0
    cmp byte ptr [r8], 63; jne Lrclz_0
    inc qword ptr [rbx + 4008]
    or qword ptr [rbx + 3984], 8
    mov eax, 1; ret
Lrclz_0:
    xor eax, eax; ret

Lr_parse_piece:
    push r12; push r13; push r14; push r15
    mov r12, qword ptr [rbx + 3968] # a0
    call Lr_parse_atom
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov r13, qword ptr [rbx + 3968] # a1
    cmp r12, r13; je Lrpp_ret
    mov r8, qword ptr [rbx + 4008]
    mov r9, qword ptr [rbx + 4016]
    cmp r8, r9; jae Lrpp_ret
    movzx eax, byte ptr [r8]
    cmp al, 42; je Lrpp_star
    cmp al, 43; je Lrpp_plus
    cmp al, 63; je Lrpp_quest
    cmp al, 123; je Lrpp_brace
    jmp Lrpp_ret

Lrpp_star:
    inc qword ptr [rbx + 4008]
    call Lr_chk_lazy; mov r14d, eax
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov edi, 5; xor esi, esi; xor edx, edx; mov ecx, r12d; mov r8d, 0xFFFF
    call Lr_emit
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 3968]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4
    mov byte ptr [r10 + 1], 0
    mov byte ptr [r10 + 2], r14b
    mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpp_slz
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpp_ret
Lrpp_slz:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpp_ret

Lrpp_plus:
    inc qword ptr [rbx + 4008]
    call Lr_chk_lazy; mov r14d, eax
    mov edi, 4; xor esi, esi; mov edx, r14d
    lea r10d, [r13 + 1]
    test r14d, r14d; jnz Lrpp_plz
    mov ecx, r12d; mov r8d, r10d; call Lr_emit; jmp Lrpp_ret
Lrpp_plz:
    mov ecx, r10d; mov r8d, r12d; call Lr_emit; jmp Lrpp_ret

Lrpp_quest:
    inc qword ptr [rbx + 4008]
    call Lr_chk_lazy; mov r14d, eax
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 3968]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4
    mov byte ptr [r10 + 1], 0
    mov byte ptr [r10 + 2], r14b
    mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpp_qlz
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpp_ret
Lrpp_qlz:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpp_ret

Lrpp_brace:
    lea r10, [r8 + 1]               # p
    xor r11d, r11d                  # min_n
    xor ecx, ecx                    # has_d1
Lrpb_n1:
    cmp r10, r9; jae Lrpp_ret
    movzx eax, byte ptr [r10]
    lea edx, [rax - 48]; cmp edx, 10; jae Lrpb_c1
    imul r11, r11, 10; add r11, rdx; mov ecx, 1; inc r10
    cmp r11, 64; ja Lrpp_err
    jmp Lrpb_n1
Lrpb_c1:
    test ecx, ecx; jz Lrpp_ret
    mov r15, r11                    # max_m = min_n
    cmp al, 125; je Lrpb_ok
    cmp al, 44; jne Lrpp_ret
    inc r10
    cmp r10, r9; jae Lrpp_ret
    movzx eax, byte ptr [r10]
    cmp al, 125; je Lrpb_unb
    xor r15d, r15d; xor ecx, ecx
Lrpb_n2:
    cmp r10, r9; jae Lrpp_ret
    movzx eax, byte ptr [r10]
    lea edx, [rax - 48]; cmp edx, 10; jae Lrpb_c2
    imul r15, r15, 10; add r15, rdx; mov ecx, 1; inc r10
    cmp r15, 64; ja Lrpp_err
    jmp Lrpb_n2
Lrpb_c2:
    test ecx, ecx; jz Lrpp_ret
    cmp al, 125; jne Lrpp_ret
    cmp r15, r11; jb Lrpp_err
    jmp Lrpb_ok
Lrpb_unb:
    mov r15, -1
Lrpb_ok:
    inc r10; mov qword ptr [rbx + 4008], r10
    push r11
    call Lr_chk_lazy; mov r14d, eax
    pop r11
    test r11, r11; jnz Lrpb_mpos
    test r15, r15; jz Lrpb_z0
    cmp r15, -1; je Lrpb_zstar
    # {0, m}: make [r12..r13) optional first, then (m-1) optional clones
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 3968]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4; mov byte ptr [r10 + 1], 0; mov byte ptr [r10 + 2], r14b; mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpb_z0l
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpb_z0n
Lrpb_z0l:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx
Lrpb_z0n:
    inc r12; inc r13
    lea r11, [r15 - 1]
    jmp Lrpb_opt_l
Lrpb_z0:
    mov qword ptr [rbx + 3968], r12; jmp Lrpp_ret
Lrpb_zstar:
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov edi, 5; xor esi, esi; xor edx, edx; mov ecx, r12d; mov r8d, 0xFFFF; call Lr_emit
    cmp qword ptr [rbx + 4024], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 3968]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4; mov byte ptr [r10 + 1], 0; mov byte ptr [r10 + 2], r14b; mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpb_zsl
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpp_ret
Lrpb_zsl:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpp_ret

Lrpb_mpos:
    # r11 = min_n >= 1, r15 = max_m (or -1). Keep last_copy_start on stack.
    push r11
    lea rcx, [r11 - 1]
    mov rax, r12                    # last_copy_start
Lrpb_reql:
    test rcx, rcx; jz Lrpb_reqd
    push rcx
    mov rdi, r12; mov rsi, r13; call Lr_clone_states
    pop rcx
    cmp qword ptr [rbx + 4024], 0; jne Lrpb_popr
    dec rcx
    jmp Lrpb_reql
Lrpb_reqd:
    pop r11
    cmp r15, -1; je Lrpb_unbt
    mov rcx, r15; sub rcx, r11      # opt_count
    mov r11, rcx
Lrpb_opt_l:
    test r11, r11; jz Lrpp_ret
    push r11
    mov edi, 4; xor esi, esi; mov edx, r14d; mov ecx, 0xFFFF; mov r8d, 0xFFFF
    call Lr_emit
    mov r9, rax                     # split_idx
    cmp qword ptr [rbx + 4024], 0; jne Lrpb_popr
    push r9
    mov rdi, r12; mov rsi, r13; call Lr_clone_states
    pop r9
    cmp qword ptr [rbx + 4024], 0; jne Lrpb_popr
    mov rcx, qword ptr [rbx + 3968]
    lea r10, [rbx + r9 * 8]
    test r14d, r14d; jnz Lrpb_oll
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpb_oln
Lrpb_oll:
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax
Lrpb_oln:
    pop r11; dec r11; jmp Lrpb_opt_l

Lrpb_unbt:
    # rax = last_copy_start
    mov r9, qword ptr [rbx + 3968]
    lea r10d, [r9 + 1]
    mov edi, 4; xor esi, esi; mov edx, r14d
    test r14d, r14d; jnz Lrpb_utl
    mov ecx, eax; mov r8d, r10d; call Lr_emit; jmp Lrpp_ret
Lrpb_utl:
    mov ecx, r10d; mov r8d, eax; call Lr_emit; jmp Lrpp_ret

Lrpb_popr:
    pop r11; jmp Lrpp_ret
Lrpp_err:
    mov qword ptr [rbx + 4024], 1
Lrpp_ret:
    pop r15; pop r14; pop r13; pop r12
    ret

Lr_parse_atom:
    push r12; push r13
    mov r8, qword ptr [rbx + 4008]
    mov r9, qword ptr [rbx + 4016]
    cmp r8, r9; jae Lrpa_err
    movzx r12d, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 4008], r8

    cmp r12d, 40; je Lrpa_grp
    cmp r12d, 91; je Lrpa_cls
    cmp r12d, 46; je Lrpa_any
    cmp r12d, 94; je Lrpa_bol
    cmp r12d, 36; je Lrpa_eol
    cmp r12d, 92; je Lrpa_esc
    cmp r12d, 42; je Lrpa_err
    cmp r12d, 43; je Lrpa_err
    cmp r12d, 63; je Lrpa_err

Lrpa_char:
    mov edx, dword ptr [rbx + 3984]; and edx, 1
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 1; mov esi, r12d; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_any:
    mov esi, dword ptr [rbx + 3984]; shr esi, 2; and esi, 1
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 2; xor edx, edx; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_bol:
    mov esi, dword ptr [rbx + 3984]; shr esi, 1; and esi, 1
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 6; xor edx, edx; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_eol:
    mov esi, dword ptr [rbx + 3984]; shr esi, 1; and esi, 1
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 7; xor edx, edx; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_grp:
    cmp r8, r9; jae Lrpa_err
    mov rax, r9; sub rax, r8; cmp rax, 2; jb Lrpa_gin
    cmp byte ptr [r8], 63; jne Lrpa_gin
    cmp byte ptr [r8 + 1], 58; jne Lrpa_gin
    add r8, 2; mov qword ptr [rbx + 4008], r8
Lrpa_gin:
    call Lr_parse_expr
    cmp qword ptr [rbx + 4024], 0; jne Lrpa_ret
    mov r8, qword ptr [rbx + 4008]
    cmp r8, qword ptr [rbx + 4016]; jae Lrpa_err
    cmp byte ptr [r8], 41; jne Lrpa_err
    inc qword ptr [rbx + 4008]
    jmp Lrpa_ret

Lrpa_esc:
    cmp r8, r9; jae Lrpa_err
    movzx r12d, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 4008], r8
    cmp r12d, 98; je Lrpa_wb
    cmp r12d, 66; je Lrpa_nwb
    cmp r12d, 100; je Lrpa_pcls
    cmp r12d, 68;  je Lrpa_pcls
    cmp r12d, 119; je Lrpa_pcls
    cmp r12d, 87;  je Lrpa_pcls
    cmp r12d, 115; je Lrpa_pcls
    cmp r12d, 83;  je Lrpa_pcls
    cmp r12d, 110; jne Lre1; mov r12d, 10; jmp Lrpa_char
Lre1: cmp r12d, 114; jne Lre2; mov r12d, 13; jmp Lrpa_char
Lre2: cmp r12d, 116; jne Lre3; mov r12d, 9;  jmp Lrpa_char
Lre3: cmp r12d, 102; jne Lre4; mov r12d, 12; jmp Lrpa_char
Lre4: cmp r12d, 118; jne Lre5; mov r12d, 11; jmp Lrpa_char
Lre5: cmp r12d, 120; jne Lrpa_char
    mov rax, r9; sub rax, r8; cmp rax, 2; jb Lrpa_err
    movzx edi, byte ptr [r8]; call Lr_hex_val; test eax, eax; js Lrpa_err
    shl eax, 4; mov r13d, eax
    mov r8, qword ptr [rbx + 4008]
    movzx edi, byte ptr [r8 + 1]; call Lr_hex_val; test eax, eax; js Lrpa_err
    or eax, r13d; mov r12d, eax
    add qword ptr [rbx + 4008], 2
    jmp Lrpa_char

Lrpa_wb:
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 8; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret
Lrpa_nwb:
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 9; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret

Lrpa_pcls:
    mov r13, qword ptr [rbx + 3976]
    cmp r13, 16; jae Lrpa_err
    inc qword ptr [rbx + 3976]
    mov rax, r13; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    xor eax, eax
    mov qword ptr [rdi], rax; mov qword ptr [rdi + 8], rax
    mov qword ptr [rdi + 16], rax; mov qword ptr [rdi + 24], rax
    mov esi, r12d; call Lr_fill_predef_class
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 3; mov esi, r13d; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret

Lrpa_cls:
    mov r12, qword ptr [rbx + 3976] # ci
    cmp r12, 16; jae Lrpa_err
    inc qword ptr [rbx + 3976]
    mov rax, r12; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    xor eax, eax
    mov qword ptr [rdi], rax; mov qword ptr [rdi + 8], rax
    mov qword ptr [rdi + 16], rax; mov qword ptr [rdi + 24], rax
    xor r13d, r13d                  # negate
    cmp r8, r9; jae Lrpa_err
    cmp byte ptr [r8], 94; jne Lrpa_clf
    mov r13d, 1; inc r8; mov qword ptr [rbx + 4008], r8
Lrpa_clf:
    cmp r8, r9; jae Lrpa_err
    cmp byte ptr [r8], 93; jne Lrpa_cll
    inc r8; mov qword ptr [rbx + 4008], r8
    mov rax, r12; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    mov esi, 93; xor edx, edx; call Lr_set_class_bit
Lrpa_cll:
    mov r8, qword ptr [rbx + 4008]
    mov r9, qword ptr [rbx + 4016]
    cmp r8, r9; jae Lrpa_err
    movzx esi, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 4008], r8
    cmp esi, 93; je Lrpa_cle
    cmp esi, 92; jne Lrpa_clc1
    cmp r8, r9; jae Lrpa_err
    movzx esi, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 4008], r8
    cmp esi, 100; je Lrpa_clpd
    cmp esi, 68;  je Lrpa_clpd
    cmp esi, 119; je Lrpa_clpd
    cmp esi, 87;  je Lrpa_clpd
    cmp esi, 115; je Lrpa_clpd
    cmp esi, 83;  je Lrpa_clpd
    cmp esi, 110; jne Lce1; mov esi, 10; jmp Lrpa_clc1
Lce1: cmp esi, 114; jne Lce2; mov esi, 13; jmp Lrpa_clc1
Lce2: cmp esi, 116; jne Lce3; mov esi, 9;  jmp Lrpa_clc1
Lce3: cmp esi, 102; jne Lce4; mov esi, 12; jmp Lrpa_clc1
Lce4: cmp esi, 118; jne Lrpa_clc1; mov esi, 11; jmp Lrpa_clc1
Lrpa_clpd:
    mov rax, r12; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    call Lr_fill_predef_class
    jmp Lrpa_cll
Lrpa_clc1:
    mov r8, qword ptr [rbx + 4008]
    mov r9, qword ptr [rbx + 4016]
    mov rax, r9; sub rax, r8; cmp rax, 2; jb Lrpa_cl1
    cmp byte ptr [r8], 45; jne Lrpa_cl1
    movzx r10d, byte ptr [r8 + 1]
    cmp r10d, 93; je Lrpa_cl1
    add r8, 2; mov qword ptr [rbx + 4008], r8
    cmp r10d, 92; jne Lrpa_clr
    cmp r8, r9; jae Lrpa_err
    movzx r10d, byte ptr [r8]; inc r8; mov qword ptr [rbx + 4008], r8
    cmp r10d, 110; jne Lcr1; mov r10d, 10; jmp Lrpa_clr
Lcr1: cmp r10d, 114; jne Lcr2; mov r10d, 13; jmp Lrpa_clr
Lcr2: cmp r10d, 116; jne Lrpa_clr; mov r10d, 9
Lrpa_clr:
    cmp esi, r10d; ja Lrpa_err
    mov rax, r12; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    mov edx, dword ptr [rbx + 3984]; and edx, 1
Lrpa_clrl:
    push rsi; push r10; push rdx; push rdi
    call Lr_set_class_bit
    pop rdi; pop rdx; pop r10; pop rsi
    cmp esi, r10d; je Lrpa_cll
    inc esi; jmp Lrpa_clrl
Lrpa_cl1:
    mov rax, r12; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    mov edx, dword ptr [rbx + 3984]; and edx, 1
    call Lr_set_class_bit
    jmp Lrpa_cll
Lrpa_cle:
    test r13d, r13d; jz Lrpa_clem
    mov rax, r12; shl rax, 5; lea rdi, [rbx + 1024 + rax]
    not qword ptr [rdi]; not qword ptr [rdi + 8]
    not qword ptr [rdi + 16]; not qword ptr [rdi + 24]
Lrpa_clem:
    mov ecx, dword ptr [rbx + 3968]; inc ecx
    mov edi, 3; mov esi, r12d; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret
Lrpa_err:
    mov qword ptr [rbx + 4024], 1
Lrpa_ret:
    pop r13; pop r12
    ret

# ============================================================================
# 6-Tier SIMD Prefilter Analyzer (Lr_analyze_pf)
# ============================================================================
Lr_analyze_pf:
    push r12; push r13; push r14; push r15
    mov r12, qword ptr [rbx + 3912] # p
    mov r13, r12; add r13, qword ptr [rbx + 3952] # pend
    # Skip leading (?ims)
    mov rax, r13; sub rax, r12; cmp rax, 3; jb Lra_cw
    cmp byte ptr [r12], 40; jne Lra_cw
    cmp byte ptr [r12 + 1], 63; jne Lra_cw
    lea r8, [r12 + 2]
Lra_fl:
    cmp r8, r13; jae Lra_cw
    movzx eax, byte ptr [r8]
    cmp al, 41; je Lra_fok
    cmp al, 105; je Lra_fnx
    cmp al, 109; je Lra_fnx
    cmp al, 115; je Lra_fnx
    jmp Lra_cw
Lra_fnx: inc r8; jmp Lra_fl
Lra_fok: lea r12, [r8 + 1]

Lra_cw:
    mov rax, r13; sub rax, r12; cmp rax, 3; jb Lra_ps
    cmp byte ptr [r12], 40; jne Lra_ps
    cmp byte ptr [r13 - 1], 41; jne Lra_ps
    lea r8, [r12 + 1]
    cmp byte ptr [r8], 63; jne Lra_cw2
    cmp byte ptr [r8 + 1], 58; jne Lra_ps
    add r8, 2
Lra_cw2:
    mov r12, r8; dec r13

Lra_ps:
    cmp r12, r13; jae Lra_cnfa
    xor r14d, r14d                  # k = 0
    lea r15, [rbx + 3584]           # dst = lit_buf[0]
    xor ecx, ecx                    # cur_len = 0
Lra_pl:
    cmp r12, r13; jae Lra_pe
    movzx eax, byte ptr [r12]; inc r12
    cmp al, 124; je Lra_pbar
    cmp al, 94;  je Lra_cnfa
    cmp al, 36;  je Lra_cnfa
    cmp al, 46;  je Lra_cnfa
    cmp al, 42;  je Lra_cnfa
    cmp al, 43;  je Lra_cnfa
    cmp al, 63;  je Lra_cnfa
    cmp al, 40;  je Lra_cnfa
    cmp al, 41;  je Lra_cnfa
    cmp al, 91;  je Lra_cnfa
    cmp al, 93;  je Lra_cnfa
    cmp al, 123; je Lra_cnfa
    cmp al, 125; je Lra_cnfa
    cmp al, 92;  jne Lra_pput
    cmp r12, r13; jae Lra_cnfa
    movzx eax, byte ptr [r12]; inc r12
    cmp al, 100; je Lra_cnfa
    cmp al, 68;  je Lra_cnfa
    cmp al, 119; je Lra_cnfa
    cmp al, 87;  je Lra_cnfa
    cmp al, 115; je Lra_cnfa
    cmp al, 83;  je Lra_cnfa
    cmp al, 98;  je Lra_cnfa
    cmp al, 66;  je Lra_cnfa
    cmp al, 120; je Lra_cnfa
    cmp al, 110; jne Lrp1; mov al, 10; jmp Lra_pput
Lrp1: cmp al, 114; jne Lrp2; mov al, 13; jmp Lra_pput
Lrp2: cmp al, 116; jne Lra_pput; mov al, 9
Lra_pput:
    cmp rcx, 64; jae Lra_cnfa
    mov byte ptr [r15 + rcx], al
    inc rcx; jmp Lra_pl
Lra_pbar:
    test rcx, rcx; jz Lra_cnfa
    mov qword ptr [rbx + 3840 + r14 * 8], rcx
    inc r14; cmp r14, 4; jae Lra_cnfa
    mov rax, r14; shl rax, 6; lea r15, [rbx + 3584 + rax]
    xor ecx, ecx; jmp Lra_pl
Lra_pe:
    test rcx, rcx; jz Lra_cnfa
    mov qword ptr [rbx + 3840 + r14 * 8], rcx
    inc r14
    mov qword ptr [rbx + 4000], r14
    cmp r14, 1; jne Lra_salt
    mov qword ptr [rbx + 3992], 1; jmp Lra_ret
Lra_salt:
    mov qword ptr [rbx + 3992], 2; jmp Lra_ret

Lra_cnfa:
    movzx eax, byte ptr [rbx + 0]
    cmp al, 6; jne Lra_cpref
    cmp byte ptr [rbx + 1], 0; jne Lra_cpref
    mov qword ptr [rbx + 3992], 5; jmp Lra_ret

Lra_cpref:
    xor r8d, r8d                    # s = 0
    xor ecx, ecx                    # len = 0
    lea r15, [rbx + 3584]
Lra_prl:
    cmp byte ptr [rbx + r8 * 8], 1; jne Lra_prd
    mov al, byte ptr [rbx + r8 * 8 + 1]
    mov byte ptr [r15 + rcx], al
    inc rcx; cmp rcx, 32; jae Lra_prd
    movzx r8d, word ptr [rbx + r8 * 8 + 4]
    jmp Lra_prl
Lra_prd:
    test rcx, rcx; jz Lra_ceps
    mov qword ptr [rbx + 3840], rcx
    mov qword ptr [rbx + 3992], 3; jmp Lra_ret

Lra_ceps:
    mov r12, 1; xor r13d, r13d
Lra_ecl:
    mov r14, r12; mov r15, r13
    xor r8d, r8d
    mov r9, qword ptr [rbx + 3968]
Lra_ecs:
    cmp r8, r9; jae Lra_ecn
    cmp r8, 64; jae Lra_ec1
    bt r12, r8; jnc Lra_eci; jmp Lra_ec2
Lra_ec1:
    lea rax, [r8 - 64]; bt r13, rax; jnc Lra_eci
Lra_ec2:
    movzx eax, byte ptr [rbx + r8 * 8]
    cmp al, 5; je Lra_ecj
    cmp al, 4; jne Lra_eci
    movzx ecx, word ptr [rbx + r8 * 8 + 6]
    cmp ecx, 64; jae Lra_ec3
    bts r12, rcx; jmp Lra_ecj
Lra_ec3:
    sub ecx, 64; bts r13, rcx
Lra_ecj:
    movzx ecx, word ptr [rbx + r8 * 8 + 4]
    cmp ecx, 64; jae Lra_ec4
    bts r12, rcx; jmp Lra_eci
Lra_ec4:
    sub ecx, 64; bts r13, rcx
Lra_eci:
    inc r8; jmp Lra_ecs
Lra_ecn:
    cmp r12, r14; jne Lra_ecl
    cmp r13, r15; jne Lra_ecl

    xor r8d, r8d
    mov r9, qword ptr [rbx + 3968]
    xor r10d, r10d                  # char_cnt
    xor r11d, r11d                  # class_cnt
    mov r14, -1                     # class_idx
    lea r15, [rbx + 3872]
Lra_ins:
    cmp r8, r9; jae Lra_insd
    cmp r8, 64; jae Lra_in1
    bt r12, r8; jnc Lra_innx; jmp Lra_in2
Lra_in1:
    lea rax, [r8 - 64]; bt r13, rax; jnc Lra_innx
Lra_in2:
    movzx eax, byte ptr [rbx + r8 * 8]
    cmp al, 4; je Lra_innx
    cmp al, 5; je Lra_innx
    cmp al, 1; je Lra_inch
    cmp al, 3; je Lra_incl
    jmp Lra_ret
Lra_inch:
    cmp byte ptr [rbx + r8 * 8 + 2], 0; jne Lra_ret
    movzx edx, byte ptr [rbx + r8 * 8 + 1]
    xor ecx, ecx
Lra_idd:
    cmp rcx, r10; jae Lra_ida
    cmp byte ptr [r15 + rcx], dl; je Lra_innx
    inc rcx; jmp Lra_idd
Lra_ida:
    cmp r10, 4; jae Lra_ret
    mov byte ptr [r15 + r10], dl; inc r10; jmp Lra_innx
Lra_incl:
    inc r11; movzx r14d, byte ptr [rbx + r8 * 8 + 1]
Lra_innx:
    inc r8; jmp Lra_ins

Lra_insd:
    test r11, r11; jnz Lra_irng
    test r10, r10; jz Lra_ret
    mov qword ptr [rbx + 4000], r10
    mov qword ptr [rbx + 3992], 4; jmp Lra_ret
Lra_irng:
    test r10, r10; jnz Lra_ret
    cmp r11, 1; jne Lra_ret
    shl r14, 5; lea rsi, [rbx + 1024 + r14]
    mov r8d, -1; mov r9d, -1; xor r10d, r10d; xor ecx, ecx
Lra_rl:
    mov eax, ecx; shr eax, 3
    mov edx, ecx; and edx, 7
    movzx r11d, byte ptr [rsi + rax]
    bt r11d, edx; jnc Lra_rnx
    cmp r8d, -1; jne Lra_r1; mov r8d, ecx
Lra_r1:
    mov r9d, ecx; inc r10d
Lra_rnx:
    inc ecx; cmp ecx, 256; jb Lra_rl
    test r10d, r10d; jz Lra_ret
    mov eax, r9d; sub eax, r8d
    lea edx, [rax + 1]; cmp edx, r10d; jne Lra_ret
    cmp r10d, 128; ja Lra_ret
    mov byte ptr [r15 + 0], r8b
    mov byte ptr [r15 + 1], al
    mov qword ptr [rbx + 3992], 6
Lra_ret:
    pop r15; pop r14; pop r13; pop r12
    ret

# ============================================================================
# Anchored Thompson NFA: Lr_nfa_anchored(rdi=start_pos, rsi=max_steps) -> rax=m_end|-1|-2
# ============================================================================
Lr_nfa_anchored:
    push r12; push r13; push r14; push r15
    sub rsp, 24                     # [rsp]=budget, [rsp+8]=steps, [rsp+16]=text_len
    mov r14, rdi                    # pos
    mov qword ptr [rsp], rsi        # budget
    mov qword ptr [rsp + 8], 0      # steps
    mov rax, qword ptr [rbx + 3960]
    mov qword ptr [rsp + 16], rax   # text_len
    mov r15, -1                     # best_end
    mov r12, 1                      # cur_lo
    xor r13d, r13d                  # cur_hi

Lna_loop:
    mov rdi, r12; mov rsi, r13; mov rdx, r14
    call Lr_eps_closure
    mov r12, rax; mov r13, rdx
    mov rcx, qword ptr [rbx + 3968]; dec rcx
    cmp rcx, 64; jae Lna_m1
    bt r12, rcx; jnc Lna_nom; jmp Lna_hit
Lna_m1:
    sub rcx, 64; bt r13, rcx; jnc Lna_nom
Lna_hit:
    mov r15, r14
    test qword ptr [rbx + 3984], 8; jnz Lna_done
Lna_nom:
    cmp r14, qword ptr [rsp + 16]; jae Lna_done
    mov rax, qword ptr [rsp]
    test rax, rax; jz Lna_step
    inc qword ptr [rsp + 8]
    cmp qword ptr [rsp + 8], rax; ja Lna_bud
Lna_step:
    mov r8, qword ptr [rbx + 3920]
    movzx r9d, byte ptr [r8 + r14]  # c
    xor edi, edi; xor esi, esi      # nxt_lo, nxt_hi
    mov r10, r12
Lna_b0:
    test r10, r10; jz Lna_b1i
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    call Lr_step_state
    jmp Lna_b0
Lna_b1i:
    mov r10, r13
Lna_b1:
    test r10, r10; jz Lna_nx
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    add r11, 64
    call Lr_step_state
    jmp Lna_b1
Lna_nx:
    mov r12, rdi; mov r13, rsi
    mov rax, r12; or rax, r13; jz Lna_done
    inc r14; jmp Lna_loop

Lna_bud:
    cmp r15, -1; jne Lna_done
    mov rax, -2; jmp Lna_ret
Lna_done:
    mov rax, r15
Lna_ret:
    add rsp, 24
    pop r15; pop r14; pop r13; pop r12
    ret

# Lr_step_state(r11=s, r9d=c, rdi=nxt_lo, rsi=nxt_hi) -> updates rdi, rsi
Lr_step_state:
    movzx eax, byte ptr [rbx + r11 * 8]
    cmp al, 1; je Lss_ch
    cmp al, 2; je Lss_any
    cmp al, 3; je Lss_cl
    ret
Lss_ch:
    movzx edx, byte ptr [rbx + r11 * 8 + 1]
    cmp r9d, edx; je Lss_add
    cmp byte ptr [rbx + r11 * 8 + 2], 0; je Lss_no
    mov eax, edx; or eax, 32; sub eax, 97; cmp eax, 26; jae Lss_no
    xor edx, 32; cmp r9d, edx; jne Lss_no
    jmp Lss_add
Lss_any:
    cmp byte ptr [rbx + r11 * 8 + 1], 0; jne Lss_add
    cmp r9d, 10; je Lss_no; jmp Lss_add
Lss_cl:
    movzx eax, byte ptr [rbx + r11 * 8 + 1]
    shl rax, 5; lea r8, [rbx + 1024 + rax]
    mov eax, r9d; shr eax, 3
    mov ecx, r9d; and ecx, 7
    movzx edx, byte ptr [r8 + rax]
    bt edx, ecx; jnc Lss_no
Lss_add:
    movzx ecx, word ptr [rbx + r11 * 8 + 4]
    cmp ecx, 64; jae Lss_a1
    bts rdi, rcx; ret
Lss_a1:
    sub ecx, 64; bts rsi, rcx
Lss_no:
    ret

# Lr_eps_closure(rdi=lo, rsi=hi, rdx=pos) -> (rax=lo, rdx=hi)
Lr_eps_closure:
    push r12; push r13; push r14; push r15
    mov r12, rdi; mov r13, rsi; mov r14, rdx
    mov r15, qword ptr [rbx + 3960] # text_len
Lec_out:
    mov r8, r12; mov r9, r13
    mov r10, r12
Lec_b0:
    test r10, r10; jz Lec_b1i
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    call Lec_one; jmp Lec_b0
Lec_b1i:
    mov r10, r13
Lec_b1:
    test r10, r10; jz Lec_chk
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    add r11, 64; call Lec_one; jmp Lec_b1
Lec_chk:
    cmp r12, r8; jne Lec_out
    cmp r13, r9; jne Lec_out
    mov rax, r12; mov rdx, r13
    pop r15; pop r14; pop r13; pop r12
    ret

Lec_one:
    movzx eax, byte ptr [rbx + r11 * 8]
    cmp al, 4; je Leco_sp
    cmp al, 5; je Leco_j1
    cmp al, 6; je Leco_bol
    cmp al, 7; je Leco_eol
    cmp al, 8; je Leco_wb
    cmp al, 9; je Leco_nwb
    ret
Leco_sp:
    movzx ecx, word ptr [rbx + r11 * 8 + 6]
    cmp ecx, 64; jae Leco_s1
    bts r12, rcx; jmp Leco_j1
Leco_s1: sub ecx, 64; bts r13, rcx
Leco_j1:
    movzx ecx, word ptr [rbx + r11 * 8 + 4]
    cmp ecx, 64; jae Leco_j2
    bts r12, rcx; ret
Leco_j2: sub ecx, 64; bts r13, rcx; ret
Leco_bol:
    test r14, r14; jz Leco_j1
    cmp byte ptr [rbx + r11 * 8 + 1], 0; je Leco_ret
    mov rax, qword ptr [rbx + 3920]
    cmp byte ptr [rax + r14 - 1], 10; je Leco_j1
    ret
Leco_eol:
    cmp r14, r15; je Leco_j1
    cmp byte ptr [rbx + r11 * 8 + 1], 0; je Leco_ret
    mov rax, qword ptr [rbx + 3920]
    cmp byte ptr [rax + r14], 10; je Leco_j1
    ret
Leco_wb:  mov edi, 1; jmp Leco_wbc
Leco_nwb: xor edi, edi
Leco_wbc:
    mov rsi, qword ptr [rbx + 3920]
    xor ecx, ecx
    test r14, r14; jz Leco_wbr
    movzx eax, byte ptr [rsi + r14 - 1]
    lea edx, [rax - 48]; cmp edx, 10; jb Leco_wl1
    mov edx, eax; or edx, 32; sub edx, 97; cmp edx, 26; jb Leco_wl1
    cmp al, 95; je Leco_wl1; jmp Leco_wbr
Leco_wl1: mov ecx, 1
Leco_wbr:
    xor edx, edx
    cmp r14, r15; jae Leco_wbm
    movzx eax, byte ptr [rsi + r14]
    push rcx
    lea ecx, [rax - 48]; cmp ecx, 10; jb Leco_wr1
    mov ecx, eax; or ecx, 32; sub ecx, 97; cmp ecx, 26; jb Leco_wr1
    cmp al, 95; je Leco_wr1; pop rcx; jmp Leco_wbm
Leco_wr1: pop rcx; mov edx, 1
Leco_wbm:
    xor ecx, edx; cmp ecx, edi; je Leco_j1
Leco_ret: ret

# ============================================================================
# Single-Pass Linear-Time Leftmost-First Thompson NFA (Lr_nfa_general)
# Input: rdi = search_pos -> Output: rax = m_start (-1), rdx = m_end
# ============================================================================
Lr_nfa_general:
    push r12; push r13; push r14; push r15
    sub rsp, 24                     # [rsp]=best_start, [rsp+8]=best_end, [rsp+16]=text_len
    mov r14, rdi                    # pos
    xor r12d, r12d                  # cur_lo
    xor r13d, r13d                  # cur_hi
    mov qword ptr [rsp], -1         # best_start
    mov qword ptr [rsp + 8], -1     # best_end
    mov rax, qword ptr [rbx + 3960]
    mov qword ptr [rsp + 16], rax   # text_len

Lng_loop:
    cmp qword ptr [rsp], -1; jne Lng_eps
    bt r12, 0; jc Lng_eps
    or r12, 1
    mov qword ptr [rbx + 1536], r14 # start_cur[0] = pos
Lng_eps:
    mov rdi, r12; mov rsi, r13; mov rdx, r14
    call Lr_eps_closure_st
    mov r12, rax; mov r13, rdx

    mov rcx, qword ptr [rbx + 3968]; dec rcx
    cmp rcx, 64; jae Lng_m1
    bt r12, rcx; jnc Lng_nom; jmp Lng_hit
Lng_m1:
    lea rax, [rcx - 64]; bt r13, rax; jnc Lng_nom
Lng_hit:
    mov rax, qword ptr [rbx + 1536 + rcx * 8] # st
    mov rdx, qword ptr [rsp]        # best_start
    cmp rdx, -1; je Lng_take
    cmp rax, rdx; jb Lng_take; ja Lng_nom
    test qword ptr [rbx + 3984], 8; jnz Lng_prune
    mov qword ptr [rsp + 8], r14
    jmp Lng_prune
Lng_take:
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], r14
Lng_prune:
    mov r15, qword ptr [rsp]        # best_start
    mov edi, dword ptr [rbx + 3984]; shr edi, 3; and edi, 1 # is_lazy
    xor r8d, r8d; xor r9d, r9d      # new_lo, new_hi
    mov r10, r12
Lng_p0:
    test r10, r10; jz Lng_p1i
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    mov rax, qword ptr [rbx + 1536 + r11 * 8]
    cmp rax, r15; ja Lng_p0; jb Lng_p0k
    test edi, edi; jnz Lng_p0
Lng_p0k: bts r8, r11; jmp Lng_p0
Lng_p1i:
    mov r10, r13
Lng_p1:
    test r10, r10; jz Lng_pd
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    lea rcx, [r11 + 64]
    mov rax, qword ptr [rbx + 1536 + rcx * 8]
    cmp rax, r15; ja Lng_p1; jb Lng_p1k
    test edi, edi; jnz Lng_p1
Lng_p1k: bts r9, r11; jmp Lng_p1
Lng_pd:
    mov r12, r8; mov r13, r9
    mov rax, r12; or rax, r13; jz Lng_done

Lng_nom:
    cmp r14, qword ptr [rsp + 16]; jae Lng_done
    mov r8, qword ptr [rbx + 3920]
    movzx r9d, byte ptr [r8 + r14]  # c
    xor edi, edi; xor esi, esi      # nxt_lo, nxt_hi
    mov r10, r12
Lng_s0:
    test r10, r10; jz Lng_s1i
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    call Lr_step_state_st; jmp Lng_s0
Lng_s1i:
    mov r10, r13
Lng_s1:
    test r10, r10; jz Lng_swap
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    add r11, 64; call Lr_step_state_st; jmp Lng_s1
Lng_swap:
    mov r12, rdi; mov r13, rsi
    mov r10, r12
Lng_c0:
    test r10, r10; jz Lng_c1i
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    mov rax, qword ptr [rbx + 2560 + r11 * 8]
    mov qword ptr [rbx + 1536 + r11 * 8], rax
    jmp Lng_c0
Lng_c1i:
    mov r10, r13
Lng_c1:
    test r10, r10; jz Lng_adv
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    lea rcx, [r11 + 64]
    mov rax, qword ptr [rbx + 2560 + rcx * 8]
    mov qword ptr [rbx + 1536 + rcx * 8], rax
    jmp Lng_c1
Lng_adv:
    cmp qword ptr [rsp], -1; je Lng_inc
    mov rax, r12; or rax, r13; jz Lng_done
Lng_inc:
    inc r14; jmp Lng_loop

Lng_done:
    mov rax, qword ptr [rsp]
    mov rdx, qword ptr [rsp + 8]
    add rsp, 24
    pop r15; pop r14; pop r13; pop r12
    ret

Lr_step_state_st:
    movzx eax, byte ptr [rbx + r11 * 8]
    cmp al, 1; je Lsss_ch
    cmp al, 2; je Lsss_any
    cmp al, 3; je Lsss_cl
    ret
Lsss_ch:
    movzx edx, byte ptr [rbx + r11 * 8 + 1]
    cmp r9d, edx; je Lsss_add
    cmp byte ptr [rbx + r11 * 8 + 2], 0; je Lsss_no
    mov eax, edx; or eax, 32; sub eax, 97; cmp eax, 26; jae Lsss_no
    xor edx, 32; cmp r9d, edx; jne Lsss_no; jmp Lsss_add
Lsss_any:
    cmp byte ptr [rbx + r11 * 8 + 1], 0; jne Lsss_add
    cmp r9d, 10; je Lsss_no; jmp Lsss_add
Lsss_cl:
    movzx eax, byte ptr [rbx + r11 * 8 + 1]
    shl rax, 5; lea r8, [rbx + 1024 + rax]
    mov eax, r9d; shr eax, 3; mov ecx, r9d; and ecx, 7
    movzx edx, byte ptr [r8 + rax]; bt edx, ecx; jnc Lsss_no
Lsss_add:
    mov r8, qword ptr [rbx + 1536 + r11 * 8] # src_start
    movzx ecx, word ptr [rbx + r11 * 8 + 4]  # dst
    cmp ecx, 64; jae Lsss_a1
    bt rdi, rcx; jnc Lsss_s0
    cmp r8, qword ptr [rbx + 2560 + rcx * 8]; jae Lsss_no
Lsss_s0: bts rdi, rcx; mov qword ptr [rbx + 2560 + rcx * 8], r8; ret
Lsss_a1:
    lea edx, [rcx - 64]
    bt rsi, rdx; jnc Lsss_s1
    cmp r8, qword ptr [rbx + 2560 + rcx * 8]; jae Lsss_no
Lsss_s1: bts rsi, rdx; mov qword ptr [rbx + 2560 + rcx * 8], r8
Lsss_no: ret

Lr_eps_closure_st:
    push r12; push r13; push r14; push r15
    mov r12, rdi; mov r13, rsi; mov r14, rdx
    mov r15, qword ptr [rbx + 3960]
Lecs_out:
    xor r8d, r8d                    # changed = 0
    mov r10, r12
Lecs_b0:
    test r10, r10; jz Lecs_b1i
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    call Lecs_one; jmp Lecs_b0
Lecs_b1i:
    mov r10, r13
Lecs_b1:
    test r10, r10; jz Lecs_chk
    bsf r11, r10; lea rax, [r10 - 1]; and r10, rax
    add r11, 64; call Lecs_one; jmp Lecs_b1
Lecs_chk:
    test r8d, r8d; jnz Lecs_out
    mov rax, r12; mov rdx, r13
    pop r15; pop r14; pop r13; pop r12
    ret

Lecs_add:
    # ecx = dst, r9 = src_start, sets r8d=1 on change
    cmp ecx, 64; jae Lecs_a1
    bt r12, rcx; jnc Lecs_s0
    cmp r9, qword ptr [rbx + 1536 + rcx * 8]; jae Lecs_an
Lecs_s0: bts r12, rcx; mov qword ptr [rbx + 1536 + rcx * 8], r9; mov r8d, 1; ret
Lecs_a1:
    lea edx, [rcx - 64]
    bt r13, rdx; jnc Lecs_s1
    cmp r9, qword ptr [rbx + 1536 + rcx * 8]; jae Lecs_an
Lecs_s1: bts r13, rdx; mov qword ptr [rbx + 1536 + rcx * 8], r9; mov r8d, 1
Lecs_an: ret

Lecs_one:
    movzx eax, byte ptr [rbx + r11 * 8]
    cmp al, 4; jb Lecso_r
    mov r9, qword ptr [rbx + 1536 + r11 * 8]
    cmp al, 4; je Lecso_sp
    cmp al, 5; je Lecso_j1
    cmp al, 6; je Lecso_bol
    cmp al, 7; je Lecso_eol
    cmp al, 8; je Lecso_wb
    cmp al, 9; je Lecso_nwb
    ret
Lecso_sp:
    movzx ecx, word ptr [rbx + r11 * 8 + 6]; call Lecs_add
    movzx ecx, word ptr [rbx + r11 * 8 + 4]; jmp Lecs_add
Lecso_j1:
    movzx ecx, word ptr [rbx + r11 * 8 + 4]; jmp Lecs_add
Lecso_bol:
    test r14, r14; jz Lecso_j1
    cmp byte ptr [rbx + r11 * 8 + 1], 0; je Lecso_r
    mov rax, qword ptr [rbx + 3920]
    cmp byte ptr [rax + r14 - 1], 10; je Lecso_j1
    ret
Lecso_eol:
    cmp r14, r15; je Lecso_j1
    cmp byte ptr [rbx + r11 * 8 + 1], 0; je Lecso_r
    mov rax, qword ptr [rbx + 3920]
    cmp byte ptr [rax + r14], 10; je Lecso_j1
    ret
Lecso_wb:  mov edi, 1; jmp Lecso_wbc
Lecso_nwb: xor edi, edi
Lecso_wbc:
    mov rsi, qword ptr [rbx + 3920]
    xor ecx, ecx
    test r14, r14; jz Lecso_wbr
    movzx eax, byte ptr [rsi + r14 - 1]
    lea edx, [rax - 48]; cmp edx, 10; jb Lecso_wl1
    mov edx, eax; or edx, 32; sub edx, 97; cmp edx, 26; jb Lecso_wl1
    cmp al, 95; je Lecso_wl1; jmp Lecso_wbr
Lecso_wl1: mov ecx, 1
Lecso_wbr:
    xor edx, edx
    cmp r14, r15; jae Lecso_wbm
    movzx eax, byte ptr [rsi + r14]
    push rcx
    lea ecx, [rax - 48]; cmp ecx, 10; jb Lecso_wr1
    mov ecx, eax; or ecx, 32; sub ecx, 97; cmp ecx, 26; jb Lecso_wr1
    cmp al, 95; je Lecso_wr1; pop rcx; jmp Lecso_wbm
Lecso_wr1: pop rcx; mov edx, 1
Lecso_wbm:
    xor ecx, edx; cmp ecx, edi; je Lecso_j1
Lecso_r: ret

# ============================================================================
# 6-Tier SSE2 SIMD Match Finder (Lr_find_next)
# Input: rdi = search_pos -> Output: rax = m_start (-1), rdx = m_end
# ============================================================================
# Lr_lit_eq(rdi=text_p, rsi=lit_p, rdx=len, rcx=icase) -> eax=0|1
Lr_lit_eq:
    xor r8d, r8d
    test rcx, rcx; jnz Lle_ic
Lle_cs:
    mov rax, rdx; sub rax, r8; cmp rax, 8; jb Lle_cs1
    mov r9, qword ptr [rdi + r8]; cmp r9, qword ptr [rsi + r8]; jne Lle_no
    add r8, 8; jmp Lle_cs
Lle_cs1:
    cmp r8, rdx; jae Lle_yes
    mov al, byte ptr [rdi + r8]; cmp al, byte ptr [rsi + r8]; jne Lle_no
    inc r8; jmp Lle_cs1
Lle_ic:
    cmp r8, rdx; jae Lle_yes
    movzx eax, byte ptr [rdi + r8]
    movzx r9d, byte ptr [rsi + r8]
    cmp eax, r9d; je Lle_icn
    mov r10d, r9d; or r10d, 32; sub r10d, 97; cmp r10d, 26; jae Lle_no
    xor r9d, 32; cmp eax, r9d; jne Lle_no
Lle_icn: inc r8; jmp Lle_ic
Lle_yes: mov eax, 1; ret
Lle_no:  xor eax, eax; ret

Lr_find_next:
    mov rax, qword ptr [rbx + 3992]
    cmp rax, 1; je Lfn_pure_lit
    cmp rax, 2; je Lfn_pure_alt
    cmp rax, 3; je Lfn_lit_pref
    cmp rax, 4; je Lfn_multi
    cmp rax, 5; je Lfn_anchored
    cmp rax, 6; je Lfn_range
    jmp Lr_nfa_general

Lfn_anchored:
    test rdi, rdi; jnz Lfn_none
    xor edi, edi; xor esi, esi; call Lr_nfa_anchored
    cmp rax, -1; je Lfn_none
    mov rdx, rax; xor eax, eax; ret

# --- Tier 1 & Tier 3: 16B SSE2 1-byte / 2-byte (first+last) Literal Scan ---
Lfn_pure_lit:
Lfn_lit_pref:
    push r12; push r13; push r14; push r15
    sub rsp, 32                     # [rsp]=max_start, [rsp+8]=icase, [rsp+16]=fold_flags, [rsp+24]=last_off
    mov r12, rdi                    # pos
    mov r13, qword ptr [rbx + 3920] # text
    mov r14, qword ptr [rbx + 3960] # text_len
    mov r15, qword ptr [rbx + 3840] # lit_len
    cmp r15, r14; ja Lfl_none
    mov rax, r14; sub rax, r15; mov qword ptr [rsp], rax # max_start
    cmp r12, rax; ja Lfl_none
    mov rax, qword ptr [rbx + 3984]; and rax, 1; mov qword ptr [rsp + 8], rax
    lea rcx, [r15 - 1]; mov qword ptr [rsp + 24], rcx    # last_off

    xor edx, edx                    # fold_flags: bit0=first, bit1=last
    mov eax, 0x20; movd xmm15, eax; punpcklbw xmm15, xmm15; punpcklwd xmm15, xmm15; pshufd xmm15, xmm15, 0
    movzx eax, byte ptr [rbx + 3584]
    cmp qword ptr [rsp + 8], 0; je Lfl_s0
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfl_s0
    or eax, 32; or edx, 1
Lfl_s0:
    movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3584 + rcx]
    cmp qword ptr [rsp + 8], 0; je Lfl_s1
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfl_s1
    or eax, 32; or edx, 2
Lfl_s1:
    movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    mov qword ptr [rsp + 16], rdx

Lfl_vl:
    lea rax, [r12 + 15]; cmp rax, qword ptr [rsp]; ja Lfl_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    test byte ptr [rsp + 16], 1; jz Lfl_c0
    por xmm0, xmm15
Lfl_c0:
    pcmpeqb xmm0, xmm13
    mov rcx, qword ptr [rsp + 24]
    test rcx, rcx; jz Lfl_chk
    lea r8, [r13 + r12]
    movdqu xmm1, xmmword ptr [r8 + rcx]
    test byte ptr [rsp + 16], 2; jz Lfl_c1
    por xmm1, xmm15
Lfl_c1:
    pcmpeqb xmm1, xmm14
    pand xmm0, xmm1
Lfl_chk:
    pmovmskb r9d, xmm0
    test r9d, r9d; jnz Lfl_vhit
    add r12, 16; jmp Lfl_vl

Lfl_vhit:
    bsf r10d, r9d
    lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]            # cand
    cmp r15, 2; ja Lfl_vcmp
    cmp qword ptr [rsp + 8], 0; jne Lfl_vcmp
    jmp Lfl_vok
Lfl_vcmp:
    push r9; push r11
    lea rdi, [r13 + r11]; lea rsi, [rbx + 3584]; mov rdx, r15; mov rcx, qword ptr [rsp + 24]
    call Lr_lit_eq
    pop r11; pop r9
    test eax, eax; jz Lfl_vnx
Lfl_vok:
    cmp qword ptr [rbx + 3992], 1; je Lfl_phit
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfl_fb
    cmp rax, -1; jne Lfl_nhit
Lfl_vnx:
    test r9d, r9d; jnz Lfl_vhit
    add r12, 16; jmp Lfl_vl

Lfl_tl:
    cmp r12, qword ptr [rsp]; ja Lfl_none
    lea rdi, [r13 + r12]; lea rsi, [rbx + 3584]; mov rdx, r15; mov rcx, qword ptr [rsp + 8]
    call Lr_lit_eq
    test eax, eax; jz Lfl_tnx
    mov r11, r12
    cmp qword ptr [rbx + 3992], 1; je Lfl_phit
    push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11
    cmp rax, -2; je Lfl_fb
    cmp rax, -1; jne Lfl_nhit
Lfl_tnx:
    inc r12; jmp Lfl_tl

Lfl_phit:
    mov rax, r11; lea rdx, [r11 + r15]; jmp Lfl_ret
Lfl_nhit:
    mov rdx, rax; mov rax, r11; jmp Lfl_ret
Lfl_fb:
    mov rdi, r11; call Lr_nfa_general; jmp Lfl_ret
Lfl_none:
    mov rax, -1; mov rdx, -1
Lfl_ret:
    add rsp, 32
    pop r15; pop r14; pop r13; pop r12
    ret

# --- Tier 2: PF_PURE_ALT_LIT (16B SSE2 Parallel Multi-Literal Scan) ---
Lfn_pure_alt:
    push r12; push r13; push r14; push r15
    sub rsp, 24                     # [rsp]=icase, [rsp+8]=fold_mask, [rsp+16]=k
    mov r12, rdi                    # pos
    mov r13, qword ptr [rbx + 3920] # text
    mov r14, qword ptr [rbx + 3960] # text_len
    mov r15, qword ptr [rbx + 4000] # k (2..4)
    mov qword ptr [rsp + 16], r15
    mov rax, qword ptr [rbx + 3984]; and rax, 1; mov qword ptr [rsp], rax
    xor edx, edx
    mov eax, 0x20; movd xmm15, eax; punpcklbw xmm15, xmm15; punpcklwd xmm15, xmm15; pshufd xmm15, xmm15, 0
    # Splat branch 0..3 first bytes into xmm11..xmm14
    movzx eax, byte ptr [rbx + 3584]
    cmp qword ptr [rsp], 0; je Lfa_s0
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s0; or eax, 32; or edx, 1
Lfa_s0: movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    movzx eax, byte ptr [rbx + 3648]
    cmp qword ptr [rsp], 0; je Lfa_s1
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s1; or eax, 32; or edx, 2
Lfa_s1: movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    cmp r15, 3; jb Lfa_sd
    movzx eax, byte ptr [rbx + 3712]
    cmp qword ptr [rsp], 0; je Lfa_s2
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s2; or eax, 32; or edx, 4
Lfa_s2: movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    cmp r15, 4; jb Lfa_sd
    movzx eax, byte ptr [rbx + 3776]
    cmp qword ptr [rsp], 0; je Lfa_s3
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s3; or eax, 32; or edx, 8
Lfa_s3: movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
Lfa_sd:
    mov qword ptr [rsp + 8], rdx

Lfa_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfa_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm1, xmm0; por xmm1, xmm15
    mov edx, dword ptr [rsp + 8]
    # Branch 0
    movdqa xmm2, xmm0; test edx, 1; jz Lfa_b0; movdqa xmm2, xmm1
Lfa_b0: pcmpeqb xmm2, xmm11
    # Branch 1
    movdqa xmm3, xmm0; test edx, 2; jz Lfa_b1; movdqa xmm3, xmm1
Lfa_b1: pcmpeqb xmm3, xmm12; por xmm2, xmm3
    cmp r15, 3; jb Lfa_chk
    movdqa xmm3, xmm0; test edx, 4; jz Lfa_b2; movdqa xmm3, xmm1
Lfa_b2: pcmpeqb xmm3, xmm13; por xmm2, xmm3
    cmp r15, 4; jb Lfa_chk
    movdqa xmm3, xmm0; test edx, 8; jz Lfa_b3; movdqa xmm3, xmm1
Lfa_b3: pcmpeqb xmm3, xmm14; por xmm2, xmm3
Lfa_chk:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lfa_vhit
    add r12, 16; jmp Lfa_vl

Lfa_vhit:
    bsf r10d, r9d
    lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]            # cand
    xor ecx, ecx                    # j = 0..k-1
Lfa_bl:
    cmp rcx, r15; jae Lfa_vnx
    mov rdx, qword ptr [rbx + 3840 + rcx * 8]
    lea rax, [r11 + rdx]; cmp rax, r14; ja Lfa_bnx
    push r9; push r11; push rcx; push rdx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3584 + rax]
    lea rdi, [r13 + r11]; mov rcx, qword ptr [rsp + 32]
    call Lr_lit_eq
    pop rdx; pop rcx; pop r11; pop r9
    test eax, eax; jnz Lfa_hit
Lfa_bnx:
    inc rcx; jmp Lfa_bl
Lfa_vnx:
    test r9d, r9d; jnz Lfa_vhit
    add r12, 16; jmp Lfa_vl

Lfa_tl:
    cmp r12, r14; jae Lfa_none
    mov r11, r12; xor ecx, ecx
Lfa_tbl:
    cmp rcx, r15; jae Lfa_tnx
    mov rdx, qword ptr [rbx + 3840 + rcx * 8]
    lea rax, [r11 + rdx]; cmp rax, r14; ja Lfa_tbnx
    push r11; push rcx; push rdx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3584 + rax]
    lea rdi, [r13 + r11]; mov rcx, qword ptr [rsp + 24]
    call Lr_lit_eq
    pop rdx; pop rcx; pop r11
    test eax, eax; jnz Lfa_hit
Lfa_tbnx:
    inc rcx; jmp Lfa_tbl
Lfa_tnx:
    inc r12; jmp Lfa_tl

Lfa_hit:
    mov rax, r11; add rdx, r11; jmp Lfa_ret
Lfa_none:
    mov rax, -1; mov rdx, -1
Lfa_ret:
    add rsp, 24
    pop r15; pop r14; pop r13; pop r12
    ret

# --- Tier 4: PF_MULTI_FIRST (16B SSE2 multi-byte OR -> Anchored NFA) ---
Lfn_multi:
    push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, qword ptr [rbx + 3920]
    mov r14, qword ptr [rbx + 3960]
    mov r15, qword ptr [rbx + 4000]
    movzx eax, byte ptr [rbx + 3872]; movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    movzx eax, byte ptr [rbx + 3873]; movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    movzx eax, byte ptr [rbx + 3874]; movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3875]; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
Lfm_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfm_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm11
    cmp r15, 2; jb Lfm_c
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm12; por xmm2, xmm3
    cmp r15, 3; jb Lfm_c
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm13; por xmm2, xmm3
    cmp r15, 4; jb Lfm_c
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm14; por xmm2, xmm3
Lfm_c:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lfm_hit
    add r12, 16; jmp Lfm_vl
Lfm_hit:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfm_fb
    cmp rax, -1; jne Lfm_ok
    test r9d, r9d; jnz Lfm_hit
    add r12, 16; jmp Lfm_vl
Lfm_tl:
    cmp r12, r14; jae Lfm_no
    mov al, byte ptr [r13 + r12]
    xor ecx, ecx
Lfm_tc:
    cmp rcx, r15; jae Lfm_tnx
    cmp al, byte ptr [rbx + 3872 + rcx]; je Lfm_tt
    inc rcx; jmp Lfm_tc
Lfm_tt:
    mov r11, r12
    push r11; mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored; pop r11
    cmp rax, -2; je Lfm_fb
    cmp rax, -1; jne Lfm_ok
Lfm_tnx: inc r12; jmp Lfm_tl
Lfm_ok: mov rdx, rax; mov rax, r11; jmp Lfm_r
Lfm_fb: mov rdi, r11; call Lr_nfa_general; jmp Lfm_r
Lfm_no: mov rax, -1; mov rdx, -1
Lfm_r:  pop r15; pop r14; pop r13; pop r12; ret

# --- Tier 6: PF_RANGE_FIRST (16B SSE2 unsigned range: (c - lo) <= span -> signed (c - lo - 128) <= (span - 128)) ---
Lfn_range:
    push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, qword ptr [rbx + 3920]
    mov r14, qword ptr [rbx + 3960]
    movzx eax, byte ptr [rbx + 3872] # lo
    movzx edx, byte ptr [rbx + 3873] # span (0..127)
    mov r15d, eax; shl r15d, 8; or r15d, edx
    # xmm11 = splat(lo + 128), xmm12 = splat(span - 127) -> pcmpgtb(xmm12, xmm0 - xmm11) means (c - lo) <= span!
    # Check: let u = (uint8_t)(c - lo), s = (int8_t)(u - 128) = (int8_t)(c - (lo + 128)).
    # We want u <= span (since span <= 127, span - 127 is in [-127, 0] and signed s < (int8_t)(span - 127) <=> u < span + 1 <=> u <= span!).
    # Wait: if span == 127, span - 127 = 0 -> s < 0 <=> u <= 127. Exact for span in [0..127]!
    lea ecx, [rax + 128]; and ecx, 255
    movd xmm11, ecx; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    lea ecx, [rdx - 127]; and ecx, 255
    movd xmm12, ecx; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
Lfr_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfr_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    psubb xmm0, xmm11
    movdqa xmm1, xmm12
    pcmpgtb xmm1, xmm0              # 0xFF where (c - lo) <= span!
    pmovmskb r9d, xmm1
    test r9d, r9d; jnz Lfr_hit
    add r12, 16; jmp Lfr_vl
Lfr_hit:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfr_fb
    cmp rax, -1; jne Lfr_ok
    test r9d, r9d; jnz Lfr_hit
    add r12, 16; jmp Lfr_vl
Lfr_tl:
    cmp r12, r14; jae Lfr_no
    movzx eax, byte ptr [r13 + r12]
    mov ecx, r15d; shr ecx, 8
    sub eax, ecx; and eax, 255
    mov edx, r15d; and edx, 255
    cmp eax, edx; ja Lfr_tnx
    mov r11, r12
    push r11; mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored; pop r11
    cmp rax, -2; je Lfr_fb
    cmp rax, -1; jne Lfr_ok
Lfr_tnx: inc r12; jmp Lfr_tl
Lfr_ok: mov rdx, rax; mov rax, r11; jmp Lfr_r
Lfr_fb: mov rdi, r11; call Lr_nfa_general; jmp Lfr_r
Lfr_no: mov rax, -1; mov rdx, -1
Lfr_r:  pop r15; pop r14; pop r13; pop r12; ret

Lfn_none:
    mov rax, -1; mov rdx, -1; ret

# ============================================================================
# Operations 0..7
# ============================================================================
Lr_op_test:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; setne al; movzx eax, al
    jmp Lr_exit

Lr_op_find:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; je Lr_ret_arg3
    mov r12, rax; mov r13, rdx; sub r13, rax # m_len
    lea rdi, [r13 + 1]; call qword ptr [rbx + 3936]
    mov r14, rax
    mov rdi, r14; mov rsi, qword ptr [rbx + 3920]; add rsi, r12; mov rdx, r13
    call Lr_memcpy
    mov byte ptr [r14 + r13], 0
    mov rdi, qword ptr [rbx + 3928]
    mov qword ptr [rdi], 1; mov qword ptr [rdi + 8], r14
    mov rax, rdi; jmp Lr_exit

Lr_op_find_idx:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; je Lr_ret_arg3
    mov rdi, qword ptr [rbx + 3928]
    mov qword ptr [rdi], 1; mov qword ptr [rdi + 8], rax
    mov rax, rdi; jmp Lr_exit

# op 3: count(pat, text) -> i64 (pinned SSE2 hot loops for pure_lit & pure_alt!)
Lr_op_count:
    mov rax, qword ptr [rbx + 3992]
    cmp rax, 1; je Lrc_flit
    cmp rax, 2; je Lrc_falt
Lrc_gen:
    xor r12d, r12d                  # count
    xor r13d, r13d                  # pos
    mov r14, qword ptr [rbx + 3960] # text_len
Lrc_gl:
    mov rdi, r13; call Lr_find_next
    cmp rax, -1; je Lrc_gd
    inc r12
    cmp rdx, rax; ja Lrc_ga
    cmp rax, r14; jae Lrc_gd
    lea r13, [rax + 1]; jmp Lrc_gl
Lrc_ga:
    mov r13, rdx; jmp Lrc_gl
Lrc_gd:
    mov rax, r12; jmp Lr_exit

Lrc_flit:
    test qword ptr [rbx + 3984], 1; jnz Lrc_gen
    mov r13, qword ptr [rbx + 3920] # text
    mov r14, qword ptr [rbx + 3960] # text_len
    mov r15, qword ptr [rbx + 3840] # lit_len
    cmp r15, r14; ja Lr_ret0
    mov r8, r14; sub r8, r15        # max_start
    lea rcx, [r15 - 1]              # last_off
    movzx eax, byte ptr [rbx + 3584]
    movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3584 + rcx]
    movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    xor r12d, r12d                  # pos
    xor esi, esi                    # count
Lrc_flvl:
    lea rax, [r12 + 15]; cmp rax, r8; ja Lrc_fltl
    movdqu xmm0, xmmword ptr [r13 + r12]
    pcmpeqb xmm0, xmm13
    test rcx, rcx; jz Lrc_flc
    lea rdi, [r13 + r12]
    movdqu xmm1, xmmword ptr [rdi + rcx]
    pcmpeqb xmm1, xmm14
    pand xmm0, xmm1
Lrc_flc:
    pmovmskb r9d, xmm0
    test r9d, r9d; jnz Lrc_flh
    add r12, 16; jmp Lrc_flvl
Lrc_flh:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    cmp r15, 2; jbe Lrc_flm
    mov rdx, 1
Lrc_flcmp:
    cmp rdx, rcx; jae Lrc_flm
    lea rdi, [r13 + r11]
    mov al, byte ptr [rdi + rdx]
    cmp al, byte ptr [rbx + 3584 + rdx]; jne Lrc_flnx
    inc rdx; jmp Lrc_flcmp
Lrc_flm:
    inc rsi; lea r12, [r11 + r15]; jmp Lrc_flvl
Lrc_flnx:
    test r9d, r9d; jnz Lrc_flh
    add r12, 16; jmp Lrc_flvl
Lrc_fltl:
    cmp r12, r8; ja Lrc_fld
    push rsi; push r8; push rcx
    lea rdi, [r13 + r12]; lea rsi, [rbx + 3584]; mov rdx, r15; xor ecx, ecx
    call Lr_lit_eq
    pop rcx; pop r8; pop rsi
    test eax, eax; jz Lrc_flti
    inc rsi; add r12, r15; jmp Lrc_fltl
Lrc_flti: inc r12; jmp Lrc_fltl
Lrc_fld:
    mov rax, rsi; jmp Lr_exit

Lrc_falt:
    test qword ptr [rbx + 3984], 1; jnz Lrc_gen
    mov r13, qword ptr [rbx + 3920]
    mov r14, qword ptr [rbx + 3960]
    mov r15, qword ptr [rbx + 4000] # k (2..4)
    movzx eax, byte ptr [rbx + 3584]; movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    movzx eax, byte ptr [rbx + 3648]; movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    movzx eax, byte ptr [rbx + 3712]; movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3776]; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    xor r12d, r12d                  # pos
    xor r8d, r8d                    # count
Lrc_favl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lrc_fatl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm11
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm12; por xmm2, xmm3
    cmp r15, 3; jb Lrc_fac
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm13; por xmm2, xmm3
    cmp r15, 4; jb Lrc_fac
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm14; por xmm2, xmm3
Lrc_fac:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lrc_fah
    add r12, 16; jmp Lrc_favl
Lrc_fah:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    xor ecx, ecx
Lrc_fabl:
    cmp rcx, r15; jae Lrc_fanx
    mov rdx, qword ptr [rbx + 3840 + rcx * 8]
    lea rax, [r11 + rdx]; cmp rax, r14; ja Lrc_fabnx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3584 + rax]
    lea rdi, [r13 + r11]
    xor eax, eax
Lrc_facmp:
    cmp rax, rdx; jae Lrc_fam
    mov r10b, byte ptr [rdi + rax]
    cmp r10b, byte ptr [rsi + rax]; jne Lrc_fabnx
    inc rax; jmp Lrc_facmp
Lrc_fam:
    inc r8; lea r12, [r11 + rdx]; jmp Lrc_favl
Lrc_fabnx: inc rcx; jmp Lrc_fabl
Lrc_fanx:
    test r9d, r9d; jnz Lrc_fah
    add r12, 16; jmp Lrc_favl
Lrc_fatl:
    cmp r12, r14; jae Lrc_fad
    xor ecx, ecx
Lrc_fatbl:
    cmp rcx, r15; jae Lrc_fati
    mov rdx, qword ptr [rbx + 3840 + rcx * 8]
    lea rax, [r12 + rdx]; cmp rax, r14; ja Lrc_fatbn
    push r8; push rcx; push rdx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3584 + rax]
    lea rdi, [r13 + r12]; xor ecx, ecx
    call Lr_lit_eq
    pop rdx; pop rcx; pop r8
    test eax, eax; jz Lrc_fatbn
    inc r8; add r12, rdx; jmp Lrc_fatl
Lrc_fatbn: inc rcx; jmp Lrc_fatbl
Lrc_fati: inc r12; jmp Lrc_fatl
Lrc_fad:
    mov rax, r8; jmp Lr_exit

# op 4: findAll(pat, text, out_vec)
Lr_op_find_all:
    xor r12d, r12d                  # pos
    mov r13, qword ptr [rbx + 3960] # text_len
Lrofa_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lr_ret_arg3
    mov r14, rax; mov r15, rdx      # m_start, m_end
    mov rdx, r15; sub rdx, r14      # m_len
    push rdx
    lea rdi, [rdx + 1]; call qword ptr [rbx + 3936]
    pop rdx
    mov r8, rax
    push r8; push rdx
    mov rdi, r8; mov rsi, qword ptr [rbx + 3920]; add rsi, r14
    call Lr_memcpy
    pop rdx; pop r8
    mov byte ptr [r8 + rdx], 0
    mov rdi, qword ptr [rbx + 3928]; mov rsi, r8; mov edx, 8
    call qword ptr [rbx + 3944]     # vec_push
    cmp r15, r14; ja Lrofa_a
    cmp r14, r13; jae Lr_ret_arg3
    lea r12, [r14 + 1]; jmp Lrofa_l
Lrofa_a:
    mov r12, r15; jmp Lrofa_l

# op 5: replace(pat, text, repl) -> str
Lr_op_replace:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; je Lr_ret_text
    mov r12, rax; mov r13, rdx      # m_start, m_end
    mov rdi, qword ptr [rbx + 3928]; call Lr_strlen
    mov r14, rax                    # repl_len
    mov r15, qword ptr [rbx + 3960] # text_len
    mov rax, r15; sub rax, r13; add rax, r12; add rax, r14 # out_len
    mov qword ptr [rbx + 4048], rax
    lea rdi, [rax + 1]; call qword ptr [rbx + 3936]
    mov qword ptr [rbx + 4040], rax # out
    mov rdi, rax; mov rsi, qword ptr [rbx + 3920]; mov rdx, r12; call Lr_memcpy
    mov rdi, qword ptr [rbx + 4040]; add rdi, r12; mov rsi, qword ptr [rbx + 3928]; mov rdx, r14; call Lr_memcpy
    mov rdi, qword ptr [rbx + 4040]; add rdi, r12; add rdi, r14
    mov rsi, qword ptr [rbx + 3920]; add rsi, r13
    mov rdx, r15; sub rdx, r13; call Lr_memcpy
    mov rax, qword ptr [rbx + 4040]
    mov rcx, qword ptr [rbx + 4048]
    mov byte ptr [rax + rcx], 0
    jmp Lr_exit

# op 6: replaceAll(pat, text, repl) -> str (2-pass exact-size!)
Lr_op_replace_all:
    mov rdi, qword ptr [rbx + 3928]; call Lr_strlen
    mov qword ptr [rbx + 4032], rax # repl_len
    xor r12d, r12d                  # pos
    mov r13, qword ptr [rbx + 3960] # text_len
    xor r14d, r14d                  # match_count
    xor r15d, r15d                  # total_mlen
Lra1_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lra1_d
    inc r14
    mov rcx, rdx; sub rcx, rax; add r15, rcx
    cmp rdx, rax; ja Lra1_a
    cmp rax, r13; jae Lra1_d
    lea r12, [rax + 1]; jmp Lra1_l
Lra1_a: mov r12, rdx; jmp Lra1_l
Lra1_d:
    test r14, r14; jz Lr_ret_text
    mov rax, r14; imul rax, qword ptr [rbx + 4032]
    add rax, r13; sub rax, r15      # out_len
    lea rdi, [rax + 1]; call qword ptr [rbx + 3936]
    mov qword ptr [rbx + 4040], rax # out_buf
    mov r14, rax                    # dst cursor
    xor r12d, r12d                  # search_pos
    xor r15d, r15d                  # prev_end
Lra2_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lra2_t
    push rax; push rdx
    mov rdx, rax; sub rdx, r15      # gap
    test rdx, rdx; jz Lra2_r
    push rdx
    mov rdi, r14; mov rsi, qword ptr [rbx + 3920]; add rsi, r15
    call Lr_memcpy
    pop rdx; add r14, rdx
Lra2_r:
    mov rdx, qword ptr [rbx + 4032]
    test rdx, rdx; jz Lra2_n
    push rdx
    mov rdi, r14; mov rsi, qword ptr [rbx + 3928]
    call Lr_memcpy
    pop rdx; add r14, rdx
Lra2_n:
    pop rdx; pop rax
    mov r15, rdx
    cmp rdx, rax; ja Lra2_a
    cmp rax, r13; jae Lra2_t
    lea r12, [rax + 1]; jmp Lra2_l
Lra2_a: mov r12, rdx; jmp Lra2_l
Lra2_t:
    mov rdx, r13; sub rdx, r15
    test rdx, rdx; jz Lra2_z
    push rdx
    mov rdi, r14; mov rsi, qword ptr [rbx + 3920]; add rsi, r15
    call Lr_memcpy
    pop rdx; add r14, rdx
Lra2_z:
    mov byte ptr [r14], 0
    mov rax, qword ptr [rbx + 4040]
    jmp Lr_exit

# op 7: split(pat, text, out_vec)
Lr_op_split:
    xor r12d, r12d                  # search_pos
    xor r15d, r15d                  # prev_end
    mov r13, qword ptr [rbx + 3960] # text_len
Lros_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lros_t
    cmp rax, rdx; jne Lros_em
    cmp rax, r15; jne Lros_em
    cmp rax, r13; jae Lros_t
    lea r12, [rax + 1]; jmp Lros_l
Lros_em:
    push rax; push rdx
    mov rdx, rax; sub rdx, r15
    push rdx
    lea rdi, [rdx + 1]; call qword ptr [rbx + 3936]
    pop rdx
    mov r8, rax
    push r8; push rdx
    mov rdi, r8; mov rsi, qword ptr [rbx + 3920]; add rsi, r15
    call Lr_memcpy
    pop rdx; pop r8
    mov byte ptr [r8 + rdx], 0
    mov rdi, qword ptr [rbx + 3928]; mov rsi, r8; mov edx, 8
    call qword ptr [rbx + 3944]
    pop rdx; pop rax
    mov r15, rdx
    cmp rdx, rax; ja Lros_a
    cmp rax, r13; jae Lros_t
    lea r12, [rax + 1]; jmp Lros_l
Lros_a: mov r12, rdx; jmp Lros_l
Lros_t:
    mov rdx, r13; sub rdx, r15
    push rdx
    lea rdi, [rdx + 1]; call qword ptr [rbx + 3936]
    pop rdx
    mov r8, rax
    push r8; push rdx
    mov rdi, r8; mov rsi, qword ptr [rbx + 3920]; add rsi, r15
    call Lr_memcpy
    pop rdx; pop r8
    mov byte ptr [r8 + rdx], 0
    mov rdi, qword ptr [rbx + 3928]; mov rsi, r8; mov edx, 8
    call qword ptr [rbx + 3944]
    jmp Lr_ret_arg3
