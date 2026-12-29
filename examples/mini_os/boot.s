.intel_syntax noprefix
.section .boot, "ax"
.code16
.global _start
_start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7c00
    sti
    push dx
    mov ax, 3                              # VGA 80x25 text mode
    int 0x10
    pop dx                                 # BIOS boot drive
    mov si, offset disk_packet
    mov ah, 0x42                           # read sectors 1..16
    int 0x13
    jc disk_error
    cli
    cld

    # Use three page tables below the boot sector. Identity map 0..2 MiB.
    xor ax, ax
    mov es, ax
    mov ds, ax
    mov di, 0x1000
    mov cx, 0x1800
    rep stosw
    mov word ptr [0x1000], 0x2003
    mov word ptr [0x2000], 0x3003
    mov word ptr [0x3000], 0x0083
    lgdt [descriptor]
    mov eax, cr4
    or eax, 1 << 5                         # PAE
    mov cr4, eax
    mov eax, 0x1000
    mov cr3, eax
    mov ecx, 0xc0000080
    rdmsr
    or eax, 1 << 8                         # EFER.LME
    wrmsr
    mov eax, cr0
    or eax, 0x80000001                     # paging + protected mode
    mov cr0, eax
    jmp 0x08:long_mode

disk_error:
    mov ax, 0x0e45                         # BIOS teletype 'E'
    xor bx, bx
    int 0x10
    cli
1:  hlt
    jmp 1b

.balign 8
disk_packet:
    .byte 16, 0
    .word 16, 0x7e00, 0
    .quad 1
gdt:
    .quad 0
    .quad 0x00af9a000000ffff
    .quad 0x00cf92000000ffff
descriptor:
    .word descriptor - gdt - 1
    .long gdt

.code64
long_mode:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x70000
    mov edi, offset bss_start
    mov ecx, offset bss_end
    sub ecx, edi
    xor eax, eax
    rep stosb

    # 256 interrupt gates, each 16 bytes. All entry points are in this
    # boot sector, below 64 KiB, so only the low offset word is nonzero.
    mov edi, 0x4000
    mov ecx, 256
    movabs rax, 0x00008e0000080000
    mov ax, offset fatal
1:  mov [rdi], rax
    mov qword ptr [rdi+8], 0
    add edi, 16
    loop 1b
    mov word ptr [0x4000 + 32 * 16], offset timer
    lidt [idt]
    mov qword ptr [0x5000], 0
    call main
    cmp qword ptr [0x5000], 0
    je fatal
    sti
idle:
    hlt
    jmp idle

timer:
    # The CPU aligns RSP and pushes five words. Save the nine volatile
    # integer registers to align the stack for the SysV call. IRQ0 only
    # interrupts the idle loop, which has no floating-point state.
    cld
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    call onTick
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    iretq

fatal:
    cli
    mov dx, 0x3f8
    mov al, '!'
    out dx, al
1:  hlt
    jmp 1b

idt:
    .word 4095
    .quad 0x4000

.org 510
.word 0xaa55
.section .note.GNU-stack, "", @progbits
