OUTPUT_FORMAT(binary)
ENTRY(_start)
SECTIONS
{
    . = 0x7c00;
    .boot : { KEEP(*(.boot)) }
    ASSERT(SIZEOF(.boot) == 512, "boot sector must be 512 bytes")
    .text : { *(.text*) }
    .rodata : { *(.rodata*) }
    .data : { *(.data*) }
    ASSERT(. <= 0x7e00 + 16 * 512, "kernel exceeds BIOS read size")
    .bss (NOLOAD) : {
        bss_start = .;
        *(.bss*) *(COMMON)
        bss_end = .;
    }
    ASSERT(bss_end < 0x60000, "kernel overlaps reserved stack")
    /DISCARD/ : { *(.note*) *(.comment*) *(.eh_frame*) }
}
