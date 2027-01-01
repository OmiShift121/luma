# compiler/backend/riscv/encode.inc - RISC-V instructions whose operands are all known here
# The assembler computes the 32-bit word, so each one costs a single constant and a call.
.macro RV_EMIT word
.if in_words
    .long \word
.else
    mov edi, \word
    call riscv_emit32
.endif
.endm
.macro RV_R op, f3, f7, rd, rs1, rs2
    RV_EMIT ((\op) | ((\f3) << 12) | ((\f7) << 25) | ((\rd) << 7) | ((\rs1) << 15) | ((\rs2) << 20))
.endm
.macro RV_I op, f3, rd, rs1, imm
    RV_EMIT ((\op) | ((\f3) << 12) | ((\rd) << 7) | ((\rs1) << 15) | (((\imm) & 0xFFF) << 20))
.endm
.macro RV_S op, f3, rs1, rs2, imm
    RV_EMIT ((\op) | ((\f3) << 12) | ((\rs1) << 15) | ((\rs2) << 20) | (((\imm) & 0x1F) << 7) | ((((\imm) >> 5) & 0x7F) << 25))
.endm
# Branch to this instruction plus offset bytes
.macro RV_B f3, rs1, rs2, offset
    RV_EMIT (0x63 | ((\f3) << 12) | ((\rs1) << 15) | ((\rs2) << 20) | ((((\offset) >> 12) & 1) << 31) | ((((\offset) >> 5) & 0x3F) << 25) | (((\offset) & 0x1E) << 7) | ((((\offset) >> 11) & 1) << 7))
.endm
