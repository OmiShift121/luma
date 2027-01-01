# Detect the Linux CPU count for compiler options and generated programs.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

# multicore_detect() -> stores host logical CPU count in g_cpu_count
.global multicore_detect
multicore_detect:
    push rbp
    mov rbp, rsp
    sub rsp, 128            # 128-byte cpu_set_t mask (up to 1024 CPUs)

    # Zero mask buffer
    lea rdi, [rbp - 128]
    mov esi, 128
    call mem_zero

    # sched_getaffinity(pid=0, cpusetsize=128, mask)
    xor edi, edi
    mov esi, 128
    lea rdx, [rbp - 128]
    mov eax, SYS_SCHED_GETAFFINITY
    syscall
    test rax, rax
    jle .Lmc_fallback

    # Count set bits across rax returned bytes (portable loop, no popcnt ISA req)
    xor r8d, r8d            # cpu count
    xor ecx, ecx            # byte idx
.Lmc_byte_loop:
    cmp rcx, rax
    jae .Lmc_done
    movzx edx, byte ptr [rbp - 128 + rcx]
.Lmc_bit_loop:
    test edx, edx
    jz .Lmc_next_byte
    mov r9d, edx
    and r9d, 1
    add r8, r9
    shr edx, 1
    jmp .Lmc_bit_loop
.Lmc_next_byte:
    inc rcx
    jmp .Lmc_byte_loop

.Lmc_done:
    test r8, r8
    jz .Lmc_fallback
    mov qword ptr [rip + g_cpu_count], r8
    leave
    ret

.Lmc_fallback:
    mov qword ptr [rip + g_cpu_count], 1
    leave
    ret
