# compiler/backend/xtensa/target.s - Xtensa LX6/LX7 (ESP32) Target
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT
.global xtensa_target_report_status
xtensa_target_report_status:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lxt_msg]
    call write_cstr
    ret

SEC_RODATA
.Lxt_msg:
    .asciz "error[E0501]: direct Xtensa code generation is unavailable\n  caused by: Luma has no LX6 or LX7 code generator for ESP32, ESP32-S2 or ESP32-S3\n  help / what you can do: use '--target esp32s3-c' for an ESP-IDF component on ESP32-S3\n"
