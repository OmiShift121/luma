# compiler/backend/x86_64/modules/builtins_fs_os_netio.inc — Builtins: fs, os & net raw byte/UDP I/O
# --- Built-in "fs" and "os" call emitters ---
.Lcc_fs_read_file:
    mov r14d, HELPER_FS_READ_FILE
    jmp .Lcc_fo_1arg_sret
.Lcc_fs_remove:
    mov r14d, HELPER_FS_REMOVE
    jmp .Lcc_fo_1arg_sret
.Lcc_fs_read_line:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp  # rdi = &out_opt
    mov edi, HELPER_FS_READ_LINE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcc_vec_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov r13d, eax
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
    mov esi, r13d; xor edi, edi; call cg_emit_lea_rbp # rax = &temp_slot
    jmp .Lce_ret
.Lcc_vec_zeroed:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr # rax = len
    # clamp < 0 to 0: xor ecx, ecx; test rax, rax; cmovs rax, rcx
    movabs rdi, 0x480F48C08548C931; call emit_u64; mov edi, 0x50C1; call emit_u16  # push rax (len)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov r13d, eax
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
    mov edi, 0xF685485E; call emit_u32; mov edi, 0x840F; call emit_u16  # pop rsi (len) ; test rsi, rsi ; jz done
    mov r14, qword ptr [rip + g_code_len]; xor edi, edi; call emit_u32
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, 0x8778948; call emit_u32  # mov [rdi+8], rsi
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_vec_elem
    mov r15d, eax
    mov edi, r15d; call ty_agg_size
    test eax, eax
    jnz 1f
    mov edi, r15d; call ty_elem_stride
1:  mov r15d, eax; mov edi, 0xBA; call emit_u8; mov edi, r15d; call emit_u32 # mov edx, elem_size
    mov edi, HELPER_VEC_GROW; xor esi, esi; call emit_call_helper
    mov rax, qword ptr [rip + g_code_len]; sub rax, r14; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]; mov dword ptr [rcx + r14], eax
    mov esi, r13d; xor edi, edi; call cg_emit_lea_rbp # rax = &temp_slot
    jmp .Lce_ret
.Lcc_os_arg:
    mov r14d, HELPER_OS_ARG
    jmp .Lcc_fo_1arg_sret
.Lcc_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    movabs rdi, 0x4810EC8348C78948; call emit_u64; mov edi, 0xE689; call emit_u16
    mov edi, HELPER_OS_ARG; xor esi, esi; call emit_call_helper
    movabs rdi, 0x3C83480824448B48; call emit_u64; mov edi, 0x7750024; call emit_u32
    lea rdi, [rip + .Lcg_empty_cstr]; xor esi, esi; call add_rodata_cstr
    mov r13d, eax
    mov edi, 0x58D48; call emit_u32; xor edi, edi; call emit_u24
    mov rdi, qword ptr [rip + g_code_len]; sub rdi, 4
    mov esi, PATCH_RODATA; mov edx, r13d; xor ecx, ecx; call patch_add
    mov edi, 0x10C48348; call emit_u32
    jmp .Lce_ret

# Persistent Linux file descriptors. Templates have only local branches;
# copying them inline needs no relocation or runtime allocation.
.Lcc_stream_open:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC78948; call emit_u24  # mov rdi, rax
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcc_so_fbsd
    mov r14d, 0x80000                       # Linux O_RDONLY | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_READ; je 1f
    mov r14d, 0x80241                       # Linux O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_WRITE; je 1f
    mov r14d, 0x80441                       # Linux O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC
1:  mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32 # mov esi, flags
    lea rdi, [rip + .Lstream_open]; mov esi, .Lstream_open_end - .Lstream_open
    call emit_bytes
    jmp .Lce_ret
.Lcc_so_fbsd:
    mov r14d, 0x100000                      # FreeBSD O_RDONLY | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_READ; je 2f
    mov r14d, 0x100601                      # FreeBSD O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_WRITE; je 2f
    mov r14d, 0x100209                      # FreeBSD O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC
2:  mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32
    lea rdi, [rip + .Lfbsd_stream_open]; mov esi, .Lfbsd_stream_open_end - .Lfbsd_stream_open
    call emit_bytes
    jmp .Lce_ret

.Lcc_stream_close:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    lea rdi, [rip + .Lstream_close]; mov esi, .Lstream_close_end - .Lstream_close
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
    lea rdi, [rip + .Lfbsd_stream_close]; mov esi, .Lfbsd_stream_close_end - .Lfbsd_stream_close
1:  call emit_bytes
    jmp .Lce_ret

.Lcc_stream_io:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # named buffer
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push offset
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # count
    mov edi, 0x50; call emit_u8             # push count
    # Scalar argument calls can resize a Vec. Load its current storage only
    # after those calls, so bounds and pointer describe the same live buffer.
    mov rdi, r14; call .Lcc_push_u8buf      # push ptr, capacity
    mov edi, 0xB841; call emit_u16  # mov r8d, syscall
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcc_sio_fbsd
    xor edi, edi
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_READ; je 1f
    mov edi, 1
1:  call emit_u32
    lea rdi, [rip + .Lstream_io]; mov esi, .Lstream_io_end - .Lstream_io
    call emit_bytes
    jmp .Lce_ret
.Lcc_sio_fbsd:
    mov edi, 3                              # FreeBSD SYS_read
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_READ; je 2f
    mov edi, 4                              # FreeBSD SYS_write
2:  call emit_u32
    lea rdi, [rip + .Lfbsd_stream_io]; mov esi, .Lfbsd_stream_io_end - .Lfbsd_stream_io
    call emit_bytes
    jmp .Lce_ret

.Lcc_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lcc_push_u8buf
    mov edi, 0x5F5E5A; call emit_u24
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    je .Lcc_net_recv_bytes
    mov edi, 0xC931; call emit_u16
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

# Receive into the caller's mutable buffer. No trailing NUL or ring slot.
.Lcc_net_recv_bytes:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 1f
    lea rdi, [rip + .Llin_rvb]
    mov esi, .Llin_rvb_end - .Llin_rvb
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_rvb]
    mov esi, .Lfbsd_rvb_end - .Lfbsd_rvb
    jmp 2f
21: lea rdi, [rip + .Lmac_rvb]
    mov esi, .Lmac_rvb_end - .Lmac_rvb
2:  call emit_bytes
    jmp .Lce_ret
1:  or qword ptr [rip + g_used_helpers2], HBIT2_NET_RECV_BYTES
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lwin_rvb]
    mov esi, .Lwin_rvb_end - .Lwin_rvb
    call emit_bytes
    lea edi, [r13 + .Lwin_rvb_recv - .Lwin_rvb - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_RECV; xor ecx, ecx; call patch_add
    jmp .Lce_ret

.Lcc_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lcc_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lcc_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    movabs rdi, 0x5AC0310279C08548; call emit_u64
    movabs rdi, 0x5ED0420F48D03948; call emit_u64
    mov edi, 0x5F; call emit_u8
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_SEND_BYTES
    je .Lcc_net_send_bytes
    mov edi, 0xB9; call emit_u8; mov edi, r15d; call emit_u32
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_net_send_bytes:
    lea rdi, [rip + .Llin_snb]
    mov esi, .Llin_snb_end - .Llin_snb
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_snb]
    mov esi, .Lfbsd_snb_end - .Lfbsd_snb
    jmp 2f
21: lea rdi, [rip + .Lmac_snb]
    mov esi, .Lmac_snb_end - .Lmac_snb
2:  call emit_bytes
    jmp .Lce_ret

.Lcc_net_copy_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # push dst_ptr, dst_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push dstOff
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push src_ptr, src_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    movabs rdi, 0x5E5A595841C18949; call emit_u64  # mov r9, rax (len) ; pop r8 (src_cap) ; pop rcx (src_ptr) ; pop rdx (dstOff) ; pop rsi (dst_cap)
    mov edi, 0x5F; call emit_u8                                                           # pop rdi (dst_ptr)
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_find_hdr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5F5E; call emit_u16  # mov rcx, rax (limit) ; pop rdx (start) ; pop rsi (buf_cap) ; pop rdi (buf_ptr)
    mov edi, HELPER_NET_FIND_HDR; mov esi, HBIT2_NET_FIND_HDR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_udp_recv_from:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lcc_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 0x58415941; call emit_u32; mov edi, 0x5F5E5A; call emit_u24  # pop r9 (peer_cap) ; pop r8 (peer_ptr) ; pop rdx (buf_cap) ; pop rsi (buf_ptr) ; pop rdi (fd)
    lea rdi, [rip + .Llin_urf]
    mov esi, .Llin_urf_end - .Llin_urf
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_urf]
    mov esi, .Lfbsd_urf_end - .Lfbsd_urf
    jmp 2f
21: lea rdi, [rip + .Lmac_urf]
    mov esi, .Lmac_urf_end - .Lmac_urf
2:  call emit_bytes
    jmp .Lce_ret

.Lcc_net_udp_send_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push req_len
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lcc_push_u8buf                    # push peer_ptr, peer_cap
    movabs rdi, 0x5F5E5A5858415941; call emit_u64  # pop r9 (peer_cap) ; pop r8 (peer_ptr) ; pop rax (req_len) ; pop rdx (buf_cap) ; pop rsi (buf_ptr) ; pop rdi (fd)
    lea rdi, [rip + .Llin_usb]
    mov esi, .Llin_usb_end - .Llin_usb
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_usb]
    mov esi, .Lfbsd_usb_end - .Lfbsd_usb
    jmp 2f
21: lea rdi, [rip + .Lmac_usb]
    mov esi, .Lmac_usb_end - .Lmac_usb
2:  call emit_bytes
    jmp .Lce_ret

.Lcc_net_udp_recv_batch:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push bufs_ptr, bufs_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push peers_ptr, peers_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push lens_ptr, lens_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                       # rax = stride
    lea rdi, [rip + .Lx64_urb_pre]
    mov esi, .Lx64_urb_pre_end - .Lx64_urb_pre
    call emit_bytes
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_udp_send_batch:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push bufs_ptr, bufs_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push peers_ptr, peers_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lcc_push_u8buf      # push lens_ptr, lens_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push req_count
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                       # rax = stride
    lea rdi, [rip + .Lx64_usb_pre]
    mov esi, .Lx64_usb_pre_end - .Lx64_usb_pre
    call emit_bytes
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_read_u32be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5EC28948; call emit_u32; mov edi, 0x5F; call emit_u8  # mov rdx, rax (off) ; pop rsi (cap) ; pop rdi (ptr)
    lea rdi, [rip + .Lx64_ru32be]
    mov esi, .Lx64_ru32be_end - .Lx64_ru32be
    call emit_bytes
    jmp .Lce_ret

.Lcc_net_write_u32be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8 # push off
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5F5E; call emit_u16  # mov rcx, rax (val) ; pop rdx (off) ; pop rsi (cap) ; pop rdi (ptr)
    lea rdi, [rip + .Lx64_wu32be]
    mov esi, .Lx64_wu32be_end - .Lx64_wu32be
    call emit_bytes
    jmp .Lce_ret

.Lcc_net_read_u64be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5EC28948; call emit_u32; mov edi, 0x5F; call emit_u8  # mov rdx, rax ; pop rsi (cap) ; pop rdi (ptr)
    lea rdi, [rip + .Lx64_ru64be]
    mov esi, .Lx64_ru64be_end - .Lx64_ru64be
    call emit_bytes
    jmp .Lce_ret

.Lcc_net_write_u64be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8 # push off
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5F5E; call emit_u16  # mov rcx, rax (val) ; pop rdx (off) ; pop rsi (cap) ; pop rdi (ptr)
    lea rdi, [rip + .Lx64_wu64be]
    mov esi, .Lx64_wu64be_end - .Lx64_wu64be
    call emit_bytes
    jmp .Lce_ret

.Lcc_net_eq_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8 # push offA
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8 # push offB
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x59C08949; call emit_u32; mov edi, 0x5F5E5A; call emit_u24  # mov r8, rax (len) ; pop rcx (offB) ; pop rdx (offA) ; pop rsi (cap) ; pop rdi (ptr)
    mov edi, HELPER_NET_EQ_BYTES; mov esi, HBIT2_NET_EQ_BYTES; call emit_call_helper2
    jmp .Lce_ret

.Lcc_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lpub_arr
    cmp edx, TY_SLICE_BASE; jae .Lpub_slice
    mov edi, ebx; call cg_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; call cg_get_var_loc; mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
1:  mov edi, ebx; call cg_load_var_rax
2:  mov edi, 0x70FF30FF; call emit_u32; mov edi, 0x8; call emit_u8
    pop r12; pop rbx; ret
.Lpub_arr:
    shr ecx, 16
    mov r12d, ecx
    mov edi, ebx; call cg_get_var_loc; mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    mov edi, 0x50; call emit_u8
    mov edi, 0xB8; call emit_u8; mov edi, r12d; call emit_u32
    mov edi, 0x50; call emit_u8
    pop r12; pop rbx; ret
.Lpub_slice:
    mov edi, ebx; call cg_load_var_rax; mov edi, 0x50; call emit_u8
    lea edi, [ebx + 1]; call cg_load_var_rax; mov edi, 0x50; call emit_u8
    pop r12; pop rbx; ret
.Lcc_os_env:
    mov r14d, HELPER_OS_ENV
.Lcc_fo_1arg_sret:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC78948; call emit_u24  # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp  # rsi = &out_slot
    cmp r14d, HELPER_FS_READ_FILE
    jne 2f
    mov eax, dword ptr [r12 + NODE_OFF_D]
    cmp eax, CG_MAX_VARS; jae 1f
    lea rcx, [rip + cg_read_buf]
    mov esi, dword ptr [rcx + rax * 4]
    test esi, esi; jns 1f
    mov edi, 2; call cg_emit_lea_rbp         # rdx = &local buffer state
    mov edi, dword ptr [rip + cg_str_cache_off]
    test edi, edi
    je 2f
    # The address can stay the same while the first NUL changes.
    call cg_clear_length_cache
    jmp 2f
1:  mov edi, 0xD231; call emit_u16  # xor edx, edx
2:
    mov edi, r14d; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                     # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14
    call cg_emit_expr
    mov rdi, r14; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call cg_known_cstr_len
    test eax, eax
    js .Lcc_wf_scan
    mov r14d, eax
    mov edi, 0xB9C68948; call emit_u32  # mov rsi, rax (data)
    mov edi, r14d; call emit_u32                    # mov ecx, literal byte length
    jmp .Lcc_wf_ready
.Lcc_wf_scan:
    mov edi, 7; call cg_rax_take                    # mov rdi, rax
    xor esi, esi
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IDENT; jne 1f
    mov eax, dword ptr [r14 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    lea rcx, [rip + cg_local_len]
    mov esi, dword ptr [rcx + rax * 4]
1:  call cg_emit_str_length_at
    mov edi, 0x48C18948; call emit_u32; mov edi, 0xFE89; call emit_u16  # mov rcx, rax ; mov rsi, rdi
.Lcc_wf_ready:
    mov edi, 0x5F; call emit_u8                     # pop rdi (path)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp  # rdx = &out_slot
    mov edi, HELPER_FS_WRITE_FILE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_fs_exists:
    mov r14d, HELPER_FS_EXISTS
    jmp .Lcc_fo_1arg_plain
.Lcc_os_exit:
    mov r14d, HELPER_OS_EXIT
.Lcc_fo_1arg_plain:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC78948; call emit_u24  # mov rdi, rax
    mov edi, r14d; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_os_argc:
    mov edi, HELPER_OS_ARGC; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

