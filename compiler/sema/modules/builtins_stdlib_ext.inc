# compiler/sema/modules/builtins_stdlib_ext.inc — Builtins: crypto, encoding, time, rand, path & os/net extensions
.Lsbx_str_0:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret

.Lsbx_u64_0_hosted:
    call .Lsbf_check_hosted
.Lsbx_u64_0:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_U64; jmp .Lse_ret

.Lsbx_i64_0:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64; jmp .Lse_ret

.Lsbx_void_1i64:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID; jmp .Lse_ret

.Lsbx_i64_2:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64; jmp .Lse_ret

.Lsbx_str_2str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret

.Lsbx_optstr_1str:
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

# crypto.sha256Bytes / md5Bytes(buf: readonly u8[], len: i64): str
.Lsbx_str_u8buf_i64:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    # Both native emitters load the pointer and length from a variable slot.
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr_str
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr_str
1:  movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret

# crypto.randomBytes(buf: u8[], len: i64): i64
.Lsbx_i64_mu8buf_i64:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rdi, r14
    jmp .Lsbf_check_mut_bytes

# Table-driven typechecker for all 47 Phase 3 & Phase 4 Production Builtins (0x10120..0x1014E)
# Descriptor (8 bytes per op): { ret_ty, arity, arg0, arg1, arg2, arg3, arg4, arg5 }
# arg kind: 0=none, 1=str, 2=i64, 3=ro_u8_buf, 4=mut_u8_buf
.Lsbx_prod_ext:
    mov eax, ebx
    sub eax, BUILTIN_PROD_BASE
    lea r15, [rip + .Lprod_sema_tab]
    lea r15, [r15 + rax * 8]
    movzx ecx, byte ptr [r15 + 0]       # ret_ty
    mov dword ptr [r12 + NODE_OFF_TYPE], ecx
    movzx edx, byte ptr [r15 + 1]       # expected arity
    cmp r13d, edx
    jne .Lse_arity_err_bi
    # Walk args r14 (linked list) for i = 0..arity-1
    push r15
    xor ebx, ebx                        # i = 0
    mov r13, r14                        # cur arg node idx
.Lsbx_pe_loop:
    mov rax, qword ptr [rsp]
    movzx edx, byte ptr [rax + 1]
    cmp ebx, edx
    jae .Lsbx_pe_ok
    movzx edx, byte ptr [rax + 2 + rbx] # arg kind
    cmp edx, 1; je .Lsbx_pe_str
    cmp edx, 2; je .Lsbx_pe_i64
    cmp edx, 3; je .Lsbx_pe_ro8
    cmp edx, 4; je .Lsbx_pe_mu8
    jmp .Lsbx_pe_next
.Lsbx_pe_str:
    mov rdi, r13; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbx_pe_err
    jmp .Lsbx_pe_next
.Lsbx_pe_i64:
    mov rdi, r13; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbx_pe_err
    jmp .Lsbx_pe_next
.Lsbx_pe_ro8:
    mov rdi, r13; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_VEC_BASE + TY_U8; je .Lsbx_pe_next
    jmp .Lsbx_pe_err
.Lsbx_pe_mu8:
    mov rdi, r13; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_VEC_BASE + TY_U8; je .Lsbx_pe_next
    jmp .Lsbx_pe_err
.Lsbx_pe_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc ebx
    jmp .Lsbx_pe_loop
.Lsbx_pe_ok:
    pop r15
    movzx eax, byte ptr [r15 + 0]
    jmp .Lse_ret
.Lsbx_pe_err:
    pop r15
    movzx eax, byte ptr [r15 + 0]
    cmp eax, TY_STR; je .Lsbn_tyerr_str
    jmp .Lsbn_tyerr

SEC_RODATA
.p2align 3
.Lprod_sema_tab:
    # 0..6: hashes & KDFs
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 0:  crypto.sha1(str) -> str
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 1:  crypto.sha384(str) -> str
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 2:  crypto.sha512(str) -> str
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 3:  crypto.hmacSha384(str, str) -> str
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 4:  crypto.hmacSha512(str, str) -> str
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 5:  crypto.hkdfExtract(str, str) -> str
    .byte TY_STR,  3, 1, 1, 2, 0, 0, 0   # 6:  crypto.hkdfExpand(str, str, i64) -> str
    # 7..12: AEAD (key, nonce, aad, in, out)
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 7:  aes128GcmEncrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 8:  aes128GcmDecrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 9:  aes256GcmEncrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 10: aes256GcmDecrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 11: chacha20Poly1305Encrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 12: chacha20Poly1305Decrypt
    # 13..19: ECC (X25519, Ed25519, P-256)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 13: x25519Public(priv, outPub)
    .byte TY_I64,  3, 3, 3, 4, 0, 0, 0   # 14: x25519Shared(priv, peer, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 15: ed25519Public(seed, outPub)
    .byte TY_I64,  3, 3, 3, 4, 0, 0, 0   # 16: ed25519Sign(seed, msg, outSig)
    .byte TY_BOOL, 3, 3, 3, 3, 0, 0, 0   # 17: ed25519Verify(pub, msg, sig) -> bool
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 18: p256Public(priv, outPub)
    .byte TY_I64,  3, 3, 3, 4, 0, 0, 0   # 19: p256Shared(priv, peer, out)
    # 20..24: Gzip
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 20: gzip.compress(src, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 21: gzip.decompress(src, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 22: gzip.deflate(src, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 23: gzip.inflate(src, out)
    .byte TY_I64,  1, 3, 0, 0, 0, 0, 0   # 24: gzip.crc32(src)
    # 25..31: DNS & IPv6
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 25: net.resolve(host)
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 26: net.resolve6(host)
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 27: net.tcpListen6(addr, port)
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 28: net.tcpConnect6(host, port)
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 29: net.udpBind6(addr, port)
    .byte TY_I64,  5, 2, 3, 2, 1, 2, 0   # 30: net.udpSendTo6(fd, buf, len, host, port)
    .byte TY_I64,  2, 2, 4, 0, 0, 0, 0   # 31: net.udpRecvFrom6(fd, buf)
    # 32..46: TLS / SSL / DTLS
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 32: tls.connect(host, port)
    .byte TY_I64,  4, 1, 2, 2, 2, 0, 0   # 33: tls.connectVersion(host, port, minVer, maxVer)
    .byte TY_I64,  4, 1, 2, 1, 1, 0, 0   # 34: tls.listen(addr, port, certPem, keyPem)
    .byte TY_I64,  6, 1, 2, 1, 1, 2, 2   # 35: tls.listenVersion(addr, port, certPem, keyPem, minVer, maxVer)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 36: tls.accept(srv)
    .byte TY_I64,  2, 2, 1, 0, 0, 0, 0   # 37: tls.send(conn, data)
    .byte TY_I64,  3, 2, 3, 2, 0, 0, 0   # 38: tls.sendBytes(conn, buf, len)
    .byte TY_STR,  2, 2, 2, 0, 0, 0, 0   # 39: tls.recv(conn, maxLen)
    .byte TY_I64,  2, 2, 4, 0, 0, 0, 0   # 40: tls.recvBytes(conn, buf)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 41: tls.protocolVersion(conn)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 42: tls.close(conn)
    .byte TY_I64,  4, 1, 2, 2, 2, 0, 0   # 43: tls.dtlsConnect(host, port, minVer, maxVer)
    .byte TY_I64,  6, 1, 2, 1, 1, 2, 2   # 44: tls.dtlsListen(addr, port, certPem, keyPem, minVer, maxVer)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 45: tls.dtlsAccept(srv)
    .byte TY_I64,  6, 2, 2, 1, 1, 2, 2   # 46: tls.wrapFd(fd, isServer, hostOrCert, keyPem, minVer, maxVer)
SEC_TEXT
