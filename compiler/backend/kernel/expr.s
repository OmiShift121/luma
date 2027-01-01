# Integer expressions for the freestanding GNU C output used by Kbuild.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.macro KCX_TEXT label
    lea rdi, [rip + \label]
    call kc_puts
.endm

SEC_TEXT
.global kc_expr_prelude
kc_expr_prelude:
    lea rdi, [rip + .Lchecked]
    cmp qword ptr [rip + g_no_ovf_checks], 0
    je 1f
    lea rdi, [rip + .Lunchecked]
1:  sub rsp, 8
    call kc_puts
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    jne 2f
    KCX_TEXT .Ls3_prelude
2:
    add rsp, 8
    lea rdi, [rip + .Lhelpers]
    jmp kc_puts

# kc_expr(rdi = node index). r12 holds the index for diagnostics and temporary
# names, r13 the node, r14d the result type and ebx the operator or callee.
.global kc_expr
kc_expr:
    mov edx, 1
    jmp .Lexpr

.global kc_store
kc_store:
    mov edx, 2
    jmp .Lexpr

# Nested operands must produce values. Raw memory builtins accept loosely
# typed arguments, so reject void subexpressions before emitting invalid C.
.global kc_value
kc_value:
    xor edx, edx
.Lexpr:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    cmp rdi, qword ptr [rip + g_node_count]
    jae .Lbad
    mov r13, rdi
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]
    cmp r14d, TY_U64; ja .Lbad
    cmp r14d, TY_STR; je .Lbad
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    mov ebx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp edx, 2; je .Lstore
    cmp r14d, TY_VOID; jne 1f
    test edx, edx; jz .Lbad
    cmp eax, NODE_CALL; jne .Lbad
1:  cmp eax, NODE_CALL; je .Lcall
    cmp eax, NODE_IDENT; je .Lvar
    cmp eax, NODE_LEN; je .Llength
    cmp eax, NODE_INDEX; je .Lindex
    cmp eax, NODE_BINARY; je .Lbinary
    cmp eax, NODE_UNARY; je .Lunary
    cmp eax, NODE_INT; je .Lliteral
    cmp eax, NODE_BOOL; je .Lliteral
    cmp eax, NODE_CAST; jne .Lbad
    call .Lcast
    KCX_TEXT .Lopen
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call kc_value
    KCX_TEXT .Lclose2
    jmp .Ldone

.Lvar:
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_UNWRAP_OPT
    jnz .Lbad
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    call kc_var
    jmp .Ldone

.Llength:
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov rsi, r12
    call kc_length
    jmp .Ldone
.Lindex:
    call .Lelement
    jmp .Ldone
.Lelement:
    sub rsp, 8
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    call kc_var
    KCX_TEXT .Lindex_begin
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov rsi, r12
    call kc_length
    KCX_TEXT .Lcomma
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call kc_value
    add rsp, 8
    lea rdi, [rip + .Lindex_end]
    jmp kc_puts

# Evaluate and check the index before running the RHS. In a compound
# assignment the RHS may modify the same element, so read it afterwards.
.Lstore:
    KCX_TEXT .Ldest
    call .Lelement
    KCX_TEXT .Lrhs
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call kc_value
    KCX_TEXT .Lstore_begin
    cmp ebx, TOK_ASSIGN; je .Lstore_plain
    mov r15d, r14d
    jmp .Loperator
.Lstore_plain:
    KCX_TEXT .Lstore_end
    jmp .Ldone

.Lliteral:
    # A u64 occupying the upper half of its range is printed as a signed
    # bit pattern and converted back to u64 by this cast. The magnitude of
    # INT64_MIN is too large for a signed decimal token in C.
    call .Lcast
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    mov rax, 0x8000000000000000
    cmp rdi, rax; je .Lminimum
    call kc_num
    KCX_TEXT .Lliteral_end
    jmp .Ldone
.Lminimum:
    KCX_TEXT .Lliteral_min
    jmp .Ldone

.Lcast:
    sub rsp, 8
    KCX_TEXT .Lopen2
    mov edi, r14d
    call kc_type
    add rsp, 8
    lea rdi, [rip + .Lclose]
    jmp kc_puts

.Lunary:
    cmp ebx, TOK_MINUS; je .Lneg
    cmp ebx, TOK_BANG; je .Lnot
    cmp ebx, TOK_TILDE; jne .Lbad
    call .Lcast
    KCX_TEXT .Linvert
    jmp .Lunary_arg
.Lnot:
    KCX_TEXT .Lbang
.Lunary_arg:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call kc_value
    KCX_TEXT .Lclose2
    jmp .Ldone
.Lneg:
    KCX_TEXT .Lsub
    mov edi, r14d
    call kc_type
    call .Lid
    KCX_TEXT .Lzero
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call kc_value
    jmp .Lclose_expr

.Lbinary:
    # Preserve C's conditional evaluation of the RHS for && and ||.
    cmp ebx, TOK_AND; je .Llogic
    cmp ebx, TOK_OR; je .Llogic
    mov r15d, dword ptr [r13 + NODE_OFF_AUX]
    cmp r15d, TY_U64; ja .Lbad
    cmp r15d, TY_VOID; je .Lbad
    cmp r15d, TY_STR; je .Lbad
.Loperator:
    cmp ebx, TOK_SLASH; je .Ldivmod
    cmp ebx, TOK_PERCENT; je .Ldivmod
    cmp ebx, TOK_PLUS; jb .Lbad
    cmp ebx, TOK_STAR_SAT; ja .Lbad
    cmp ebx, TOK_PLUS_SAT; jb .Lgeneral_op
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    jne .Lgeneral_op
    cmp r15d, TY_I8; je .Ls3_narrow
    cmp r15d, TY_I16; jne .Lgeneral_op
.Ls3_narrow:
    lea rax, [rip + .Ls3_operators]
    mov rdi, qword ptr [rax + rbx * 8 - TOK_PLUS_SAT * 8]
    call kc_puts
    jmp .Loperands
.Lgeneral_op:
    lea rax, [rip + .Loperators]
    mov rdi, qword ptr [rax + rbx * 8 - TOK_PLUS * 8]
    test rdi, rdi; jz .Lbad
    call kc_puts
    jmp .Loperands
.Ldivmod:
    lea rax, [rip + g_ty_unsigned]
    lea rdi, [rip + .Lsdiv]
    cmp byte ptr [rax + r15], 0; je 1f
    lea rdi, [rip + .Ludiv]
1:  call kc_puts
    xor edi, edi
    cmp ebx, TOK_PERCENT
    sete dil
    call kc_num
    KCX_TEXT .Lcomma
.Loperands:
    mov edi, r15d
    call kc_type
    call .Lid
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN
    je .Lstore_operands
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call kc_value
    KCX_TEXT .Lcomma
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call kc_value
    jmp .Lclose_expr
.Lstore_operands:
    KCX_TEXT .Lcompound_end
    jmp .Ldone

.Llogic:
    KCX_TEXT .Llogic_begin
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call kc_value
    lea rdi, [rip + .Land]
    cmp ebx, TOK_AND; je 1f
    lea rdi, [rip + .Lor]
1:  call kc_puts
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call kc_value
    KCX_TEXT .Lclose2
    jmp .Ldone

# Add a node-id macro argument so nested expressions have disjoint names.
.Lid:
    sub rsp, 8
    KCX_TEXT .Lcomma
    mov rdi, r12
    call kc_num
    add rsp, 8
    lea rdi, [rip + .Lcomma]
    jmp kc_puts

.Lcall:
    mov ebx, dword ptr [r13 + NODE_OFF_SYM]
    mov r15, qword ptr [r13 + NODE_OFF_A]
    cmp rbx, qword ptr [rip + g_fn_count]; jb .Ldirect
    cmp ebx, BUILTIN_ASSERT; je .Lassert
    cmp ebx, BUILTIN_PANIC; je .Lpanic
    cmp ebx, BUILTIN_ADDR_OF; je .Laddress
    cmp ebx, BUILTIN_FN_PTR; je .Lfn_ptr
    cmp ebx, BUILTIN_MEM_READ; jb .Lbad
    cmp ebx, BUILTIN_MEM_WRITE32; ja .Lbad
    lea rax, [rip + .Lmemops]
    sub ebx, BUILTIN_MEM_READ
    mov rdi, qword ptr [rax + rbx * 8]
    call kc_puts
    cmp r14d, TY_VOID; jne .Lread
    call .Lid
    mov rdi, r15
    call kc_value
    KCX_TEXT .Lcomma
    call .Lnext
.Lread:
    mov rdi, r15
    call kc_value
    jmp .Lclose_expr

.Lfn_ptr:
    # Sema resolves a defined function into AUX and removes the argument.
    # Cast through the target pointer width just as for addrOf.
    KCX_TEXT .Laddr
    mov edi, dword ptr [r13 + NODE_OFF_AUX]
    call kc_func
    KCX_TEXT .Lclose2
    jmp .Ldone

.Laddress:
    KCX_TEXT .Laddr
    mov rdi, r15
    call kc_value
    KCX_TEXT .Lclose2
    jmp .Ldone

.Lassert:
    KCX_TEXT .Lassert_begin
    mov rdi, r15
    call kc_value
    KCX_TEXT .Lassert_end
    cmp dword ptr [r13 + NODE_OFF_EXTRA], 1
    je .Ldone
    call .Lnext
    jmp .Lmessage
.Lpanic:
    KCX_TEXT .Ltrap
.Lmessage:
    # Kernel traps have no message channel. Only a string literal can
    # safely be discarded here without losing evaluation or side effects.
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR
    jne .Lbad
    jmp .Ldone

.Ldirect:
    # C argument evaluation order is unspecified. Bind arguments one by
    # one in the checked AST's order before making the actual function call.
    KCX_TEXT .Lstmt
.Lbind:
    cmp r15, -1; je .Linvoke
    KCX_TEXT .Lauto
    call .Larg_name
    KCX_TEXT .Lassign
    call .Lbuffer_arg
    jnc 1f
    call kc_var
    jmp 2f
1:
    mov rdi, r15
    call kc_value
2:  KCX_TEXT .Lsemi
    call .Lnext
    jmp .Lbind
.Linvoke:
    mov edi, ebx
    call kc_func
    KCX_TEXT .Lopen
    mov r15, qword ptr [r13 + NODE_OFF_A]
    cmp r15, -1; je .Linvoked
.Largs:
    call .Larg_name
    call .Lbuffer_arg
    jnc 1f
    push rdi
    KCX_TEXT .Lcomma
    pop rdi
    mov rsi, r15
    call kc_length
1:
    call .Lnext
    cmp r15, -1; je .Linvoked
    KCX_TEXT .Lcomma
    jmp .Largs
.Linvoked:
    KCX_TEXT .Lstmt_end
    jmp .Ldone
.Larg_name:
    sub rsp, 8
    KCX_TEXT .Larg
    add rsp, 8
    mov rdi, r15
    jmp kc_num
# A buffer argument is a variable reference. Look up the original type
# because sema may have converted a fixed array to a readonly slice.
.Lbuffer_arg:
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi
    call kc_meta
    pop rdi
    cmp al, TY_SLICE_BASE; jb 1f
    cmp al, TY_ARRAY_BASE + 16
    ret
1:  clc
    ret
.Lnext:
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]
    ret

.Lclose_expr:
    KCX_TEXT .Lclose
    jmp .Ldone
.Lbad:
    mov rdi, r12
    call kc_error
.Ldone:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_RELRO
.p2align 3
.Loperators:
    .quad .Ladd, .Lsub, .Lmul, 0, 0
    .quad .Leq, .Lne, .Llt, .Lle, .Lgt, .Lge
    .zero (TOK_AMP - TOK_GE - 1) * 8
    .quad .Lamp, .Lpipe, .Lxor, 0, .Lshl, .Lshr
    .zero (TOK_PLUS_WRAP - TOK_SHR - 1) * 8
    .quad .Laddw, .Lsubw, .Lmulw, .Ladds, .Lsubs, .Lmuls
.Ls3_operators:
    .quad .Ls3_add, .Ls3_sub, .Ls3_mul
.Lmemops:
    .quad .Lr64, .Lw64, .Lr8, .Lr16, .Lr32, .Lw8, .Lw16, .Lw32

SEC_RODATA
.Lopen:         .asciz "("
.Lopen2:        .asciz "(("
.Lclose:        .asciz ")"
.Lclose2:       .asciz "))"
.Lcomma:        .asciz ", "
.Lzero:         .asciz "0, "
.Lliteral_end:  .asciz "LL)"
.Lliteral_min:  .asciz "(-9223372036854775807LL - 1))"
.Linvert:       .asciz "~("
.Lbang:         .asciz "(!("
.Llogic_begin:  .asciz "((lm_bool)("
.Land:          .asciz ") && (lm_bool)("
.Lor:           .asciz ") || (lm_bool)("
.Lstmt:         .asciz "({ "
.Lauto:         .asciz "__auto_type "
.Larg:          .asciz "lm_tmp_arg"
.Lassign:       .asciz " = "
.Lsemi:         .asciz "; "
.Lstmt_end:     .asciz "); })"
.Laddr:         .asciz "((lm_i64)(lm_ptr)&("
.Lassert_begin: .asciz "((void)(("
.Lassert_end:   .asciz ") ? (void)0 : lm_tmp_trap()))"
.Ltrap:         .asciz "lm_tmp_trap()"
.Lindex_begin:  .asciz "[lm_tmp_index("
.Lindex_end:    .asciz ")]"
.Ldest:         .asciz "({ __auto_type lm_tmp_dst = &"
.Lrhs:          .asciz "; __auto_type lm_tmp_rhs = "
.Lstore_begin:  .asciz "; *lm_tmp_dst = "
.Lstore_end:    .asciz "lm_tmp_rhs; })"
.Lcompound_end: .asciz "*lm_tmp_dst, lm_tmp_rhs); })"

.Ladd:  .asciz "lm_tmp_math(add, "
.Lsub:  .asciz "lm_tmp_math(sub, "
.Lmul:  .asciz "lm_tmp_math(mul, "
.Laddw: .asciz "lm_tmp_wrap(+, "
.Lsubw: .asciz "lm_tmp_wrap(-, "
.Lmulw: .asciz "lm_tmp_wrap(*, "
.Ladds: .asciz "lm_tmp_sat(add, "
.Lsubs: .asciz "lm_tmp_sat(sub, "
.Lmuls: .asciz "lm_tmp_sat(mul, "
.Lsdiv: .asciz "lm_tmp_sdiv("
.Ludiv: .asciz "lm_tmp_udiv("
.Leq:   .asciz "lm_tmp_op(==, "
.Lne:   .asciz "lm_tmp_op(!=, "
.Llt:   .asciz "lm_tmp_op(<, "
.Lle:   .asciz "lm_tmp_op(<=, "
.Lgt:   .asciz "lm_tmp_op(>, "
.Lge:   .asciz "lm_tmp_op(>=, "
.Lamp:  .asciz "lm_tmp_op(&, "
.Lpipe: .asciz "lm_tmp_op(|, "
.Lxor:  .asciz "lm_tmp_op(^, "
.Lshl:  .asciz "lm_tmp_shift(<<, lm_tmp_wide, "
.Lshr:  .asciz "lm_tmp_shift(>>, __typeof__, "
.Lr64:  .asciz "lm_tmp_read(lm_i64, "
.Lr8:   .asciz "lm_tmp_read(lm_u8, "
.Lr16:  .asciz "lm_tmp_read(lm_u16, "
.Lr32:  .asciz "lm_tmp_read(lm_u32, "
.Lw64:  .asciz "lm_tmp_write(lm_i64"
.Lw8:   .asciz "lm_tmp_write(lm_u8"
.Lw16:  .asciz "lm_tmp_write(lm_u16"
.Lw32:  .asciz "lm_tmp_write(lm_u32"

.Lchecked:   .asciz "#define lm_tmp_checks 1\n"
.Lunchecked: .asciz "#define lm_tmp_checks 0\n"
# Every signed 8/16-bit sum, difference and product fits in i32. Evaluate
# operands in order and saturate once with the S3's CLAMPS instruction.
# Keep the portable implementation available for host-side component tests.
.Ls3_add: .asciz "lm_tmp_s3_sat(add, +, "
.Ls3_sub: .asciz "lm_tmp_s3_sat(sub, -, "
.Ls3_mul: .asciz "lm_tmp_s3_sat(mul, *, "
.Ls3_prelude:
    .ascii "#if defined(__XTENSA__)\n"
    .ascii "#define lm_tmp_s3_sat(NAME,OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); "
    .ascii "lm_i32 lm_tmp_x##N = (lm_i32)lm_tmp_a##N OP (lm_i32)lm_tmp_b##N; "
    .ascii "__asm__(\"clamps %0, %1, %2\" : \"=a\"(lm_tmp_x##N) : \"a\"(lm_tmp_x##N), \"i\"(8 * sizeof(T) - 1)); "
    # GCC sees opaque assembly. Describe the instruction's exact output
    # range to avoid redundant sign extension between saturated operations.
    .ascii "if (lm_tmp_x##N < lm_tmp_min(T) || lm_tmp_x##N > lm_tmp_max(T)) __builtin_unreachable(); "
    .ascii "(T)lm_tmp_x##N; })\n"
    .ascii "#else\n#define lm_tmp_s3_sat(NAME,OP,T,N,A,B) lm_tmp_sat(NAME,T,N,A,B)\n"
    .asciz "#endif\n"
.Lhelpers:
    # Keep private symbols disjoint from all legal export names even at -O0.
    .ascii "static inline void lm_tmp_trap(void) __asm__(LM_PREFIX \"lm.trap\");\n"
    .ascii "static inline lm_u64 lm_tmp_div(lm_u64, lm_u64, lm_bool) __asm__(LM_PREFIX \"lm.div\");\n"
    .ascii "static inline lm_ptr lm_tmp_addr(lm_u64) __asm__(LM_PREFIX \"lm.addr\");\n"
    # GCC can implement __builtin_trap with abort on OpenRISC and SuperH.
    # Linux exports abort. Standalone freestanding builds have no such
    # symbol, so use an illegal instruction on these two targets.
    .ascii "static inline __attribute__((unused, noreturn, always_inline)) void lm_tmp_trap(void)\n{\n"
    .ascii "#if !defined(__KERNEL__) && defined(__or1k__)\n\t__asm__ __volatile__(\".long 0xffffffff\" ::: \"memory\");\n"
    .ascii "#elif !defined(__KERNEL__) && defined(__sh__)\n\t__asm__ __volatile__(\".short 0x0000\" ::: \"memory\");\n"
    .ascii "#else\n\t__builtin_trap();\n#endif\n\t__builtin_unreachable();\n}\n"
    # Compare before converting the subscript to the target's pointer width.
    .ascii "static inline __attribute__((unused)) lm_ptr lm_tmp_index(lm_i64 n, lm_u64 i)\n{\n"
    .ascii "\tif (i >= (lm_u64)n) lm_tmp_trap();\n\treturn (lm_ptr)i;\n}\n"
    .ascii "#define lm_tmp_fill(V,X) do { __typeof__((V)[0]) lm_init = (X); "
    .ascii "for (lm_ptr lm_j=0; lm_j<sizeof(V)/sizeof((V)[0]); ++lm_j) (V)[lm_j]=lm_init; } while(0)\n"
    .ascii "#define lm_tmp_vals(T,N,A,B) T lm_tmp_a##N = (A); T lm_tmp_b##N = (B)\n"
    .ascii "#define lm_tmp_op(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); (lm_tmp_a##N OP lm_tmp_b##N); })\n"
    .ascii "#define lm_tmp_wrap(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); (T)((lm_u64)lm_tmp_a##N OP (lm_u64)lm_tmp_b##N); })\n"
    .ascii "#define lm_tmp_overflow(OP,N) __builtin_##OP##_overflow(lm_tmp_a##N, lm_tmp_b##N, &lm_tmp_v##N)\n"
    .ascii "#define lm_tmp_math(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); T lm_tmp_v##N; "
    .ascii "if (lm_tmp_overflow(OP,N) && lm_tmp_checks) lm_tmp_trap(); lm_tmp_v##N; })\n"
    .ascii "#define lm_tmp_sign(T) ((lm_u64)1 << (sizeof(T) * 8 - 1))\n"
    .ascii "#define lm_tmp_max(T) ((T)((T)-1 > (T)0 ? (lm_u64)-1 : lm_tmp_sign(T) - 1))\n"
    .ascii "#define lm_tmp_min(T) ((T)~lm_tmp_max(T))\n"
    .ascii "#define lm_tmp_low_add(N) ((lm_u64)lm_tmp_a##N >> 63)\n"
    .ascii "#define lm_tmp_low_sub(N) ((lm_i64)lm_tmp_b##N > 0)\n"
    .ascii "#define lm_tmp_low_mul(N) (((lm_u64)lm_tmp_a##N ^ (lm_u64)lm_tmp_b##N) >> 63)\n"
    .ascii "#define lm_tmp_usub_add 0\n#define lm_tmp_usub_sub 1\n#define lm_tmp_usub_mul 0\n"
    .ascii "#define lm_tmp_sat(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); T lm_tmp_v##N; "
    .ascii "if (lm_tmp_overflow(OP,N)) lm_tmp_v##N = ((T)-1 > (T)0 ? lm_tmp_usub_##OP : lm_tmp_low_##OP(N)) ? lm_tmp_min(T) : lm_tmp_max(T); lm_tmp_v##N; })\n"
    .ascii "#define lm_tmp_wide(T) lm_u64\n"
    .ascii "#define lm_tmp_shift(OP,L,T,N,A,B) ({ T lm_tmp_a##N = (A); lm_u64 lm_tmp_b##N = (lm_u64)(B); "
    .ascii "if (lm_tmp_b##N >= 8 * sizeof(T)) lm_tmp_trap(); (T)((L(T))lm_tmp_a##N OP lm_tmp_b##N); })\n"

    # No libgcc 64-bit division helpers on a 32-bit kernel. Shift one bit
    # at a time, keeping the remainder smaller than the divisor each step.
    .ascii "static inline __attribute__((unused)) lm_u64 lm_tmp_div(lm_u64 a, lm_u64 b, lm_bool rem)\n{\n"
    .ascii "\tif (!b) lm_tmp_trap();\n#if __SIZEOF_POINTER__ >= 8\n"
    .ascii "\treturn rem ? a % b : a / b;\n#else\n"
    .ascii "\tlm_u64 q = 0, r = 0;\n\tfor (lm_u32 i = 0; i < 64; i++) {\n"
    .ascii "\t\tr = (r << 1) | (a >> 63);\n\t\ta <<= 1;\n\t\tq <<= 1;\n"
    .ascii "\t\tif (r >= b) { r -= b; q++; }\n\t}\n\treturn rem ? r : q;\n#endif\n}\n"
    .ascii "#define lm_tmp_udiv(R,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); (T)lm_tmp_div(lm_tmp_a##N, lm_tmp_b##N, R); })\n"
    .ascii "#define lm_tmp_abs(X) ((X) < 0 ? -(lm_u64)(X) : (lm_u64)(X))\n"
    .ascii "#define lm_tmp_sdiv(R,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); lm_u64 lm_tmp_d##N; "
    .ascii "if (lm_tmp_checks && !(R) && lm_tmp_a##N == lm_tmp_min(T) && lm_tmp_b##N == -1) lm_tmp_trap(); "
    .ascii "lm_tmp_d##N = lm_tmp_div(lm_tmp_abs(lm_tmp_a##N), lm_tmp_abs(lm_tmp_b##N), R); "
    .ascii "(T)(((lm_tmp_a##N < 0) != (!(R) && lm_tmp_b##N < 0)) ? -lm_tmp_d##N : lm_tmp_d##N); })\n"

    # Raw memory operations use native byte order, allow unaligned pointers
    # and never silently truncate a Luma address to a narrower kernel pointer.
    .ascii "static inline __attribute__((unused)) lm_ptr lm_tmp_addr(lm_u64 p)\n{\n"
    .ascii "\tif ((lm_u64)(lm_ptr)p != p) lm_tmp_trap();\n\treturn (lm_ptr)p;\n}\n"
    .ascii "#define lm_tmp_read(T,P) (((volatile struct __attribute__((packed, may_alias)) { T v; } *)lm_tmp_addr(P))->v)\n"
    .ascii "#define lm_tmp_write(T,N,P,V) ({ lm_ptr lm_tmp_p##N = lm_tmp_addr(P); "
    .asciz "lm_tmp_read(T,lm_tmp_p##N) = (T)(V); (void)0; })\n\n"
