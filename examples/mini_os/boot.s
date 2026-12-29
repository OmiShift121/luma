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
    call main
1:  hlt
    jmp 1b

.org 510
.word 0xaa55
.section .note.GNU-stack, "", @progbits
