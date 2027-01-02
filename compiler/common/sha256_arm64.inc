// sha256_rounds(x1=state, x2=data, x3=blocks, x4=round constants) -> x0=1. Needs the SHA-2
// instructions. Registers as in tools/x64_to_arm64.py; for code signatures.
sha256_rounds:
    ld1 {v0.4s, v1.4s}, [x1]
1:  cbz x3, 2f
    ld1 {v4.16b, v5.16b, v6.16b, v7.16b}, [x2], #64
    rev32 v4.16b, v4.16b
    rev32 v5.16b, v5.16b
    rev32 v6.16b, v6.16b
    rev32 v7.16b, v7.16b
    mov v2.16b, v0.16b
    mov v3.16b, v1.16b
    mov x9, x4
    .macro SHA256_FOUR w0, w1, w2, w3, last=0
    ld1 {v16.4s}, [x9], #16
    add v16.4s, v16.4s, \w0\().4s
    mov v17.16b, v0.16b
    sha256h q0, q1, v16.4s
    sha256h2 q1, q17, v16.4s
    .if \last == 0
    sha256su0 \w0\().4s, \w1\().4s
    sha256su1 \w0\().4s, \w2\().4s, \w3\().4s
    .endif
    .endm
    .rept 3
    SHA256_FOUR v4, v5, v6, v7
    SHA256_FOUR v5, v6, v7, v4
    SHA256_FOUR v6, v7, v4, v5
    SHA256_FOUR v7, v4, v5, v6
    .endr
    SHA256_FOUR v4, v5, v6, v7, 1
    SHA256_FOUR v5, v6, v7, v4, 1
    SHA256_FOUR v6, v7, v4, v5, 1
    SHA256_FOUR v7, v4, v5, v6, 1
    add v0.4s, v0.4s, v2.4s
    add v1.4s, v1.4s, v3.4s
    sub x3, x3, #1
    b 1b
2:  st1 {v0.4s, v1.4s}, [x1]
    mov x0, #1
    ret
