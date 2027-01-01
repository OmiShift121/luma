// SPDX-License-Identifier: MIT
// x0 is the scalar result. Release this worker's private text slabs before
// the clone helper publishes the result and lets the parent unmap its stack.
.text
    mov x10, x0
    mrs x9, tpidr_el0
    add x9, x9, #2, lsl #12
    ldr x0, [x9, #16]
1:  cbz x0, 2f
    ldp x9, x1, [x0]        // previous slab, mapped length
    mov x8, #215            // munmap
    svc #0
    mov x0, x9
    b 1b
2:  mov x0, x10
    ret
