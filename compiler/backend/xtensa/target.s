# compiler/backend/xtensa/target.s - Xtensa LX6/LX7 (ESP32) Target
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT
.global xtensa_target_report_status
xtensa_target_report_status:
    mov edi, TEXT_ERR_XTENSA
    call text_err
    ret
