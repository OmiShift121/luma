# compiler/backend/x86_64/libc_ext/alloc.s
# General-purpose allocator. Small blocks come from per-size quick lists, then
# from a two-level segregated fit (TLSF) over mmapped segments with boundary
# tags and immediate coalescing. Large blocks have their own mapping.
#
# Chunk p:  p+0 size of the previous chunk (valid only while that one is free)
#           p+8 size | flags      p+16 user data (always 16-byte aligned)
# User data extends over the next chunk's p+0, so the overhead is 8 bytes.
.equ M_USED,  1
.equ M_PUSED, 2                 # previous chunk is in use
.equ M_MAP,   4                 # separate mapping
.equ M_QUICK, 8                 # on a quick list (used chunks only)
.equ M_ZERO,  8                 # free chunk: bytes beyond links and footer are zero
.equ M_GONE,  63                # bit number, free chunk: pages already released
.equ QUICK_MAX,  1040
.equ QUICK_KEEP, 64
.equ MAP_MIN,    0x80000        # requests from 512 KiB use their own mapping
.equ SEG_HEAD,   32             # next, previous, size
.equ SEG_TAIL,   32             # sentinel chunk: header 0|USED, then segment base

    .bss
    .p2align 6
lcb_heap:    .skip 4            # lock
lcb_guard:   .skip 4            # 0 unknown, 1 off, 2 LUMA_MALLOC_GUARD=1
lcb_segs:    .skip 8
lcb_nseg:    .skip 8
lcb_empty:   .skip 8            # one cached segment with no live chunks
lcb_flmap:   .skip 8
lcb_slmap:   .skip 32 * 4
lcb_quickn:  .skip 66 * 4
lcb_quick:   .skip 66 * 8
lcb_bins:    .skip 32 * 16 * 8

# A corrupt heap cannot be trusted to continue: report it and abort.
LCFN heap_bad
    mov edi, 2
    lea rsi, [rip + 1f]
    mov edx, 62
    mov eax, 1
    syscall
    mov eax, 39                 # getpid
    syscall
    mov r12d, eax
    mov eax, 186                # gettid
    syscall
    mov edi, r12d
    mov esi, eax
    mov edx, 6                  # SIGABRT
    mov eax, 234                # tgkill
    syscall
    mov edi, 134
    mov eax, 231
    syscall
    ud2
1:  .ascii "luma: free(): invalid pointer, double free or heap corruption\n"

# rdi = size -> eax = first level, ecx = second level. Clobbers only those.
LCFN bin
    cmp rdi, 256
    jae 1f
    mov ecx, edi
    shr ecx, 4
    xor eax, eax
    ret
1:  bsr rcx, rdi
    mov eax, ecx
    sub ecx, 4
    push rdi
    shr rdi, cl
    and edi, 15
    mov ecx, edi
    pop rdi
    sub eax, 7
    ret

# rsi = free chunk. Header and footer are already written. Clobbers rax, rcx,
# rdi, r8, r9.
LCFN insert
    mov rdi, qword ptr [rsi + 8]
    shl rdi, 1; shr rdi, 1
    and rdi, -16
    call lc_bin
    lea r8, [rip + lcb_slmap]
    bts dword ptr [r8 + rax * 4], ecx
    bts dword ptr [rip + lcb_flmap], eax
    shl eax, 4
    add eax, ecx
    lea r8, [rip + lcb_bins]
    lea r8, [r8 + rax * 8]
    mov r9, qword ptr [r8]
    mov qword ptr [rsi + 16], r9
    mov qword ptr [rsi + 24], 0
    test r9, r9
    jz 1f
    mov qword ptr [r9 + 24], rsi
1:  mov qword ptr [r8], rsi
    ret

# rsi = free chunk. Clobbers rax, rcx, rdi, r8, r9.
LCFN unlink
    mov r8, qword ptr [rsi + 16]
    mov r9, qword ptr [rsi + 24]
    test r8, r8
    jz 1f
    cmp qword ptr [r8 + 24], rsi
    jne lc_heap_bad
    mov qword ptr [r8 + 24], r9
1:  test r9, r9
    jz 2f
    cmp qword ptr [r9 + 16], rsi
    jne lc_heap_bad
    mov qword ptr [r9 + 16], r8
    ret
2:  mov rdi, qword ptr [rsi + 8]
    shl rdi, 1; shr rdi, 1
    and rdi, -16
    call lc_bin
    mov edi, eax
    shl edi, 4
    add edi, ecx
    lea r9, [rip + lcb_bins]
    cmp qword ptr [r9 + rdi * 8], rsi
    jne lc_heap_bad
    mov qword ptr [r9 + rdi * 8], r8
    test r8, r8
    jnz 3f
    lea r9, [rip + lcb_slmap]
    btr dword ptr [r9 + rax * 4], ecx
    cmp dword ptr [r9 + rax * 4], 0
    jne 3f
    btr dword ptr [rip + lcb_flmap], eax
3:  ret

# lc_release(rsi = used chunk): coalesce and return it to a bin. Lock held.
LCFN release
    push rbx
    and qword ptr [rsi + 8], ~(M_USED | M_QUICK)
    mov rbx, qword ptr [rsi + 8]
    test bl, M_PUSED
    jnz 1f
    and rbx, -16
    mov rax, qword ptr [rsi]
    sub rsi, rax
    mov rcx, qword ptr [rsi + 8]
    shl rcx, 1; shr rcx, 1
    and rcx, -16
    cmp rcx, rax
    jne lc_heap_bad
    add rbx, rax
    call lc_unlink
1:  and rbx, -16
    lea rdx, [rsi + rbx]
    mov rcx, qword ptr [rdx + 8]
    test cl, M_USED
    jnz 2f
    shl rcx, 1; shr rcx, 1
    and rcx, -16
    add rbx, rcx
    push rsi
    mov rsi, rdx
    call lc_unlink
    pop rsi
    lea rdx, [rsi + rbx]
2:  mov qword ptr [rdx], rbx
    and qword ptr [rdx + 8], ~M_PUSED
    mov rax, rbx
    or rax, M_PUSED
    mov qword ptr [rsi + 8], rax
    # A sentinel has size zero. If this chunk also starts the segment, it is idle.
    cmp qword ptr [rdx + 8], 16
    jae 4f
    mov rax, qword ptr [rdx + 16]
    lea rcx, [rax + SEG_HEAD]
    cmp rcx, rsi
    jne 4f
    cmp qword ptr [rip + lcb_empty], 0
    jne 3f
    mov qword ptr [rip + lcb_empty], rcx
4:  pop rbx
    jmp lc_insert
3:  pop rbx
    # fall through to lc_unmap_seg by tail call
    mov rdi, rax
    jmp lc_unmap_seg

# rdi = segment base whose only chunk is in no bin
LCFN unmap_seg
    mov rax, qword ptr [rdi]
    mov rcx, qword ptr [rdi + 8]
    test rax, rax
    jz 1f
    mov qword ptr [rax + 8], rcx
1:  test rcx, rcx
    jz 2f
    mov qword ptr [rcx], rax
    jmp 3f
2:  mov qword ptr [rip + lcb_segs], rax
3:  dec qword ptr [rip + lcb_nseg]
    mov rsi, qword ptr [rdi + 16]
    mov eax, 11
    syscall
    ret

# Move every quick-list block back to the bins -> eax = 1 if there were any.
LCFN flush
    push rbx; push r12; push r13
    xor ebx, ebx
    xor r13d, r13d
1:  lea rax, [rip + lcb_quick]
    mov r12, qword ptr [rax + rbx * 8]
    mov qword ptr [rax + rbx * 8], 0
    lea rax, [rip + lcb_quickn]
    mov dword ptr [rax + rbx * 4], 0
2:  test r12, r12
    jz 3f
    mov r13d, 1
    mov rax, r12
    shr rax, 12
    lea rsi, [r12 - 16]
    xor rax, qword ptr [r12]
    mov r12, rax
    test al, 15
    jnz lc_heap_bad
    call lc_release
    jmp 2b
3:  inc ebx
    cmp ebx, 66
    jb 1b
    mov eax, r13d
    pop r13; pop r12; pop rbx
    ret

# Add a segment that can hold a chunk of rdi bytes -> eax = 1 or 0.
LCFN grow
    push rbx
    lea rbx, [rdi + SEG_HEAD + SEG_TAIL]
    mov rcx, qword ptr [rip + lcb_nseg]
    cmp ecx, 5
    jbe 1f
    mov ecx, 5
1:  mov esi, 0x100000
    shl rsi, cl                 # 1 MiB doubling to 32 MiB
2:  cmp rsi, rbx
    jae 3f
    add rsi, rsi
    jmp 2b
3:  mov rbx, rsi
    xor edi, edi
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    cmp rax, -4095
    jb 4f
    xor eax, eax
    pop rbx
    ret
4:  mov rcx, qword ptr [rip + lcb_segs]
    mov qword ptr [rax], rcx
    test rcx, rcx
    jz 5f
    mov qword ptr [rcx + 8], rax
5:  mov qword ptr [rax + 16], rbx
    mov qword ptr [rip + lcb_segs], rax
    inc qword ptr [rip + lcb_nseg]
    lea rdx, [rax + rbx - SEG_TAIL]
    lea rcx, [rbx - SEG_HEAD - SEG_TAIL]
    mov qword ptr [rdx], rcx
    mov qword ptr [rdx + 8], M_USED
    mov qword ptr [rdx + 16], rax
    lea rsi, [rax + SEG_HEAD]
    or rcx, M_PUSED | M_ZERO
    mov qword ptr [rsi + 8], rcx
    call lc_insert
    mov eax, 1
    pop rbx
    ret

# lc_take(rdi = chunk size) -> rax = user pointer or 0, edx = M_ZERO if the
# data is zero apart from its first 16 and last 8 usable bytes. Lock held.
LCFN take, 4
    cmp rdi, QUICK_MAX
    ja 2f
    mov ecx, edi
    shr ecx, 4
    lea r8, [rip + lcb_quick]
    mov rax, qword ptr [r8 + rcx * 8]
    test rax, rax
    jz 2f
    mov rdx, rax
    shr rdx, 12
    xor rdx, qword ptr [rax]
    test dl, 15
    jnz lc_heap_bad
    mov qword ptr [r8 + rcx * 8], rdx
    lea r8, [rip + lcb_quickn]
    dec dword ptr [r8 + rcx * 4]
    and qword ptr [rax - 8], ~M_QUICK
    xor edx, edx
    ret
2:  push rbx; push r12
    mov rbx, rdi
3:  # Round up so any chunk in the bin is large enough.
    mov rdi, rbx
    cmp rdi, 256
    jb 4f
    bsr rcx, rdi
    sub ecx, 4
    mov eax, 1
    shl rax, cl
    lea rdi, [rdi + rax - 1]
4:  call lc_bin
    lea r8, [rip + lcb_slmap]
    mov edx, dword ptr [r8 + rax * 4]
    shr edx, cl
    shl edx, cl
    test edx, edx
    jnz 5f
    lea ecx, [eax + 1]
    mov edx, dword ptr [rip + lcb_flmap]
    shr edx, cl
    shl edx, cl
    test edx, edx
    jz 8f
    bsf eax, edx
    mov edx, dword ptr [r8 + rax * 4]
5:  bsf ecx, edx
    shl eax, 4
    add eax, ecx
    lea r8, [rip + lcb_bins]
    mov rsi, qword ptr [r8 + rax * 8]
    call lc_unlink
    cmp qword ptr [rip + lcb_empty], rsi
    jne 6f
    mov qword ptr [rip + lcb_empty], 0
6:  mov r12, qword ptr [rsi + 8]
    mov rax, r12
    shl rax, 1; shr rax, 1
    and rax, -16
    lea rdi, [rsi + rax]        # next chunk
    sub rax, rbx
    jc lc_heap_bad
    cmp rax, 32
    jb 7f
    # Split. The remainder keeps the flags that describe its contents.
    lea rdx, [rsi + rbx]
    mov qword ptr [rdi], rax
    mov rcx, r12
    and ecx, M_ZERO
    or rax, rcx
    or rax, M_PUSED
    bt r12, M_GONE
    jnc 61f
    bts rax, M_GONE
61: mov qword ptr [rdx + 8], rax
    or rbx, M_USED | M_PUSED
    mov qword ptr [rsi + 8], rbx
    lea rbx, [rsi + 16]
    mov rsi, rdx
    call lc_insert
    mov rax, rbx
    jmp 9f
7:  or qword ptr [rdi + 8], M_PUSED
    add rax, rbx
    or rax, M_USED | M_PUSED
    mov qword ptr [rsi + 8], rax
    lea rax, [rsi + 16]
9:  mov edx, r12d
    and edx, M_ZERO
    pop r12; pop rbx
    ret
8:  call lc_flush
    test eax, eax
    jnz 3b
    mov rdi, rbx
    add rdi, rdi                # the rounded search must also succeed
    call lc_grow
    test eax, eax
    jnz 3b
    xor edx, edx
    pop r12; pop rbx
    ret

# lc_alloc(rdi = bytes) -> rax = pointer or 0 with ENOMEM, edx as in lc_take.
# A mapping of its own returns edx = M_MAP: every byte is zero.
LCFN alloc, 4
    cmp dword ptr [rip + lcb_guard], 1
    jne 8f
1:  cmp rdi, MAP_MIN
    jae 3f
    add rdi, 8 + 15
    and rdi, -16
    cmp rdi, 32
    jae 2f
    mov edi, 32
2:  cmp dword ptr [rip + lcb_mt], 0
    jne 5f
    call lc_take
    test rax, rax
    jz 9f
    ret
5:  push rbx
    mov rbx, rdi
    lea rdi, [rip + lcb_heap]
    call lc_lock
    mov rdi, rbx
    call lc_take
    mov rbx, rax
    push rdx
    lea rdi, [rip + lcb_heap]
    call lc_unlock
    pop rdx
    mov rax, rbx
    pop rbx
    test rax, rax
    jz 9f
    ret
3:  mov rax, 0x7FFFFFFF0000
    cmp rdi, rax
    ja 9f
    lea rsi, [rdi + 16 + 4095]
    and rsi, -4096
    xor edi, edi
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    cmp rax, -4095
    jae 9f
    mov qword ptr [rax], rsi
    or rsi, M_MAP | M_USED
    mov qword ptr [rax + 8], rsi
    add rax, 16
    mov edx, M_MAP
    ret
8:  call lc_guard_on
    test eax, eax
    jz 1b
    jmp lc_guard_alloc
9:  mov eax, -12
    call lc_seterr
    xor eax, eax
    ret

LCFN malloc, 4
    jmp lc_alloc

LCFN calloc, 4
    mov rax, rdi
    mul rsi
    jc 9f
    push rbx
    mov rbx, rax
    mov rdi, rax
    call lc_alloc
    test rax, rax
    jz 8f
    test edx, M_MAP
    jnz 8f
    test edx, M_ZERO
    jz 1f
    # Only the free-list links and the footer were ever written.
    xor edx, edx
    mov qword ptr [rax], rdx
    mov qword ptr [rax + 8], rdx
    mov rcx, qword ptr [rax - 8]
    and rcx, -16
    mov qword ptr [rax + rcx - 16], rdx
8:  pop rbx
    ret
1:  # Chunks hold at least 24 usable bytes.
    cmp rbx, 256
    jae 5f
    pxor xmm0, xmm0
    lea rcx, [rax + rbx]
    mov rdx, rax
    cmp rbx, 16
    jbe 4f
2:  lea r8, [rcx - 16]
3:  movdqu xmmword ptr [rdx], xmm0
    add rdx, 16
    cmp rdx, r8
    jb 3b
    movdqu xmmword ptr [r8], xmm0
    pop rbx
    ret
4:  movdqu xmmword ptr [rax], xmm0
    pop rbx
    ret
5:  mov rdi, rax
    mov rdx, rbx
    pop rbx
    jmp lc_zero
9:  mov eax, -12
    call lc_seterr
    xor eax, eax
    ret

LCFN free, 4
    test rdi, rdi
    jz 9f
    test dil, 15
    jnz lc_heap_bad
    cmp dword ptr [rip + lcb_guard], 1
    jne 8f
    mov rax, qword ptr [rdi - 8]
    mov ecx, eax
    and ecx, M_USED | M_QUICK | M_MAP
    cmp ecx, M_USED
    jne 5f
    and rax, -16
    cmp rax, 32
    jb lc_heap_bad
    cmp dword ptr [rip + lcb_mt], 0
    jne 3f
1:  # rdi = user pointer, rax = chunk size
    cmp rax, QUICK_MAX
    ja 2f
    mov ecx, eax
    shr ecx, 4
    lea r8, [rip + lcb_quickn]
    cmp dword ptr [r8 + rcx * 4], QUICK_KEEP
    jae 2f
    inc dword ptr [r8 + rcx * 4]
    or qword ptr [rdi - 8], M_QUICK
    lea r8, [rip + lcb_quick]
    mov rdx, rdi
    shr rdx, 12
    xor rdx, qword ptr [r8 + rcx * 8]
    mov qword ptr [rdi], rdx
    mov qword ptr [r8 + rcx * 8], rdi
9:  ret
2:  # The next chunk must agree that this one is in use.
    test qword ptr [rdi + rax - 8], M_PUSED
    jz lc_heap_bad
    lea rsi, [rdi - 16]
    jmp lc_release
3:  push rbx
    mov rbx, rdi
    lea rdi, [rip + lcb_heap]
    call lc_lock
    mov rdi, rbx
    # Read the header again: another thread may have freed it first.
    mov rax, qword ptr [rdi - 8]
    mov ecx, eax
    and ecx, M_USED | M_QUICK | M_MAP
    cmp ecx, M_USED
    jne lc_heap_bad
    and rax, -16
    call 1b
    lea rdi, [rip + lcb_heap]
    pop rbx
    jmp lc_unlock
5:  cmp ecx, M_USED | M_MAP
    jne lc_heap_bad
    sub rdi, 16
    test edi, 4095
    jnz lc_heap_bad
    mov rsi, qword ptr [rdi]
    and rax, -16
    cmp rax, rsi
    jne lc_heap_bad
    mov eax, 11
    syscall
    ret
8:  push rdi
    call lc_guard_on
    pop rdi
    test eax, eax
    jz lc_heap_bad              # nothing was ever allocated
    jmp lc_guard_free

LCFN realloc, 4
    test rdi, rdi
    jnz 1f
    mov rdi, rsi
    jmp lc_alloc
1:  test rsi, rsi
    jnz 2f
    call lc_free
    xor eax, eax
    ret
2:  push rbx; push r12; push r13; push r14
    mov rbx, rdi                # user pointer
    mov r12, rsi                # requested bytes
    test dil, 15
    jnz lc_heap_bad
    mov rax, 0x7FFFFFFF0000
    cmp rsi, rax
    ja 90f
    cmp dword ptr [rip + lcb_guard], 1
    jne 80f
    mov rax, qword ptr [rbx - 8]
    mov ecx, eax
    and ecx, M_USED | M_QUICK | M_MAP
    cmp ecx, M_USED | M_MAP
    je 60f
    cmp ecx, M_USED
    jne lc_heap_bad
    and rax, -16
    lea r13, [rax - 8]          # usable bytes now
    cmp r12, MAP_MIN
    jae 50f
    lea r14, [r12 + 8 + 15]
    and r14, -16
    cmp r14, 32
    jae 3f
    mov r14d, 32
3:  cmp r14, rax
    je 40f
    lea rdi, [rip + lcb_heap]
    call lc_lock
    mov rax, qword ptr [rbx - 8]
    and rax, -16
    cmp r14, rax
    jb 10f
    # Grow into a free neighbour when it is large enough.
    lea rsi, [rbx + rax - 16]
    mov rcx, qword ptr [rsi + 8]
    test cl, M_USED
    jnz 20f
    shl rcx, 1; shr rcx, 1
    and rcx, -16
    add rcx, rax
    cmp rcx, r14
    jb 20f
    push rcx
    call lc_unlink
    pop rax
    mov rcx, qword ptr [rbx - 8]
    and ecx, M_PUSED
    or rcx, rax
    or rcx, M_USED
    mov qword ptr [rbx - 8], rcx
    or qword ptr [rbx + rax - 8], M_PUSED
10: # rax = chunk size >= r14. Give back a tail that can stand alone.
    mov rdx, rax
    sub rdx, r14
    cmp rdx, 32
    jb 11f
    mov rcx, qword ptr [rbx - 8]
    and ecx, 15
    or rcx, r14
    mov qword ptr [rbx - 8], rcx
    lea rsi, [rbx + r14 - 16]
    or rdx, M_USED | M_PUSED
    mov qword ptr [rsi + 8], rdx
    call lc_release
11: lea rdi, [rip + lcb_heap]
    call lc_unlock
40: mov rax, rbx
    jmp 99f
20: lea rdi, [rip + lcb_heap]
    call lc_unlock
50: # Move. The old block stays valid if the allocation fails.
    mov rdi, r12
    call lc_alloc
    test rax, rax
    jz 99f
    mov r14, rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r13
    cmp rdx, r12
    jbe 51f
    mov rdx, r12
51: call lc_memcpy
    mov rdi, rbx
    call lc_free
    mov rax, r14
    jmp 99f
60: lea rdi, [rbx - 16]
    test edi, 4095
    jnz lc_heap_bad
    mov rsi, qword ptr [rdi]
    lea r13, [rsi - 16]
    cmp r12, MAP_MIN / 2
    jb 50b
    lea rdx, [r12 + 16 + 4095]
    and rdx, -4096
    cmp rdx, rsi
    je 40b
    mov r14, rdx
    mov r10d, 1                 # MREMAP_MAYMOVE
    mov eax, 25
    syscall
    cmp rax, -4095
    jae 90f
    mov qword ptr [rax], r14
    or r14, M_MAP | M_USED
    mov qword ptr [rax + 8], r14
    add rax, 16
    jmp 99f
80: call lc_guard_on
    test eax, eax
    jz lc_heap_bad
    mov rdi, rbx
    call lc_guard_size
    mov r13, rax
    jmp 50b
90: mov eax, -12
    call lc_seterr
    xor eax, eax
99: pop r14; pop r13; pop r12; pop rbx
    ret

# malloc_trim(keep): return free pages to the kernel, except for the first
# `keep` bytes found. 1 only if something was released.
LCFN malloc_trim
    push rbx; push r12; push r13; push r14; push r15; push rbp
    mov rbp, rdi                # bytes still to keep
    xor r15d, r15d              # result
    lea rdi, [rip + lcb_heap]
    call lc_lock
    call lc_flush
    mov r14, qword ptr [rip + lcb_segs]
1:  test r14, r14
    jz 9f
    lea rbx, [r14 + SEG_HEAD]
    mov r13, qword ptr [r14]    # next segment
2:  mov rax, qword ptr [rbx + 8]
    mov rcx, rax
    shl rcx, 1; shr rcx, 1
    and rcx, -16
    jz 8f                       # sentinel
    lea r12, [rbx + rcx]
    test al, M_USED
    jnz 7f
    cmp rbp, rcx
    jb 3f
    sub rbp, rcx
    jmp 7f
3:  # Idle segment: unmap it.
    lea rdx, [r14 + SEG_HEAD]
    cmp rdx, rbx
    jne 4f
    cmp qword ptr [r12 + 8], 16
    jae 4f
    test rbp, rbp
    jnz 4f
    mov rsi, rbx
    call lc_unlink
    cmp qword ptr [rip + lcb_empty], rbx
    jne 31f
    mov qword ptr [rip + lcb_empty], 0
31: mov rdi, r14
    call lc_unmap_seg
    mov r15d, 1
    jmp 8f
4:  bt rax, M_GONE
    jc 7f
    # Whole pages between the links and the footer, after the kept bytes.
    lea rdi, [rbx + rbp + 32 + 4095]
    and rdi, -4096
    mov rsi, r12
    and rsi, -4096
    mov rdx, rbp
    xor ebp, ebp
    sub rsi, rdi
    jbe 7f
    push rdx
    mov edx, 4                  # MADV_DONTNEED
    mov eax, 28
    syscall
    pop rdx
    test eax, eax
    jnz 7f
    mov r15d, 1
    test rdx, rdx
    jnz 7f
    bts qword ptr [rbx + 8], M_GONE
7:  mov rbx, r12
    jmp 2b
8:  mov r14, r13
    jmp 1b
9:  lea rdi, [rip + lcb_heap]
    call lc_unlock
    mov eax, r15d
    pop rbp; pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# --- Guard mode -------------------------------------------------------------
# LUMA_MALLOC_GUARD=1 puts an inaccessible page after every block and makes
# freed blocks inaccessible, so overruns and stale accesses fault immediately.
# Layout: [header page][data pages][PROT_NONE page], data ends at the guard.
LCFN guard_on
    mov eax, dword ptr [rip + lcb_guard]
    test eax, eax
    jnz 2f
    push rdi; push rsi
    lea rdi, [rip + 3f]
    mov esi, 17
    call lc_getenv
    mov ecx, 1
    test rax, rax
    jz 1f
    cmp word ptr [rax], '1'
    jne 1f
    mov ecx, 2
1:  mov dword ptr [rip + lcb_guard], ecx
    mov eax, ecx
    pop rsi; pop rdi
2:  dec eax
    ret
3:  .ascii "LUMA_MALLOC_GUARD"

# Release builds link this in place of the four other routines of the guard mode.
LCFN guard_off
    mov eax, 1
    mov dword ptr [rip + lcb_guard], eax
    dec eax
    ret

LCFN guard_alloc
    push rbx
    mov rbx, rdi
    mov rax, 0x7FFFFFFF0000
    cmp rdi, rax
    ja 9f
    test rdi, rdi
    jnz 1f
    inc edi
1:  lea rsi, [rdi + 8192 + 4095]
    and rsi, -4096
    xor edi, edi
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    cmp rax, -4095
    jae 9f
    mov r8, rax
    mov rcx, 0x4C756D6147756172
    mov qword ptr [r8], rcx
    mov qword ptr [r8 + 8], rbx
    mov qword ptr [r8 + 16], rsi
    lea rdi, [r8 + rsi - 4096]
    mov esi, 4096
    xor edx, edx
    mov eax, 10                 # mprotect
    syscall
    test eax, eax
    jnz 9f
    test rbx, rbx
    jnz 2f
    inc ebx
2:  mov rax, rbx
    add rax, 15
    and rax, -16
    mov rcx, rax
    mov rax, rdi
    sub rax, rcx
    # Mark the alignment slack, which the guard page cannot protect.
    add rbx, rax
3:  cmp rbx, rdi
    jae 4f
    mov byte ptr [rbx], 0xA5
    inc rbx
    jmp 3b
4:  mov edx, M_MAP
    pop rbx
    ret
9:  mov eax, -12
    call lc_seterr
    xor eax, eax
    pop rbx
    ret

# rdi = live user pointer -> rax = requested size, rsi = header
LCFN guard_size
    mov rsi, rdi
    and rsi, -4096
    sub rsi, 4096
    mov rcx, 0x4C756D6147756172
    cmp qword ptr [rsi], rcx
    jne lc_heap_bad
    mov rax, qword ptr [rsi + 8]
    ret

LCFN guard_free
    call lc_guard_size
    test rax, rax
    jnz 1f
    inc eax
1:  lea rcx, [rdi + rax]
    add rax, 15
    and rax, -16
    add rdi, rax
2:  cmp rcx, rdi
    jae 3f
    cmp byte ptr [rcx], 0xA5
    jne lc_heap_bad
    inc rcx
    jmp 2b
3:  mov qword ptr [rsi], 0      # a second free finds no magic
    lea rdi, [rsi + 4096]
    mov rsi, qword ptr [rsi + 16]
    sub rsi, 8192
    push rsi
    mov edx, 4
    mov eax, 28                 # madvise(MADV_DONTNEED)
    syscall
    pop rsi
    xor edx, edx
    mov eax, 10
    syscall
    ret
