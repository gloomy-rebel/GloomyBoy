@ Benchmark: mode 0 with four 512x512 BGs and 128 sprites, CPU in a busy loop.
    .syntax unified
    .arm
    .text
_start:
    @ fill tile data and palettes with a pattern
    mov r0, #0x06000000
    ldr r1, =0x12345678
    ldr r2, =0x18000 / 4
1:  str r1, [r0], #4
    add r1, r1, r1, ror #7
    subs r2, r2, #1
    bne 1b
    mov r0, #0x05000000
    mov r1, #0
    mov r2, #512
2:  strh r1, [r0], #2
    add r1, r1, #97
    subs r2, r2, #1
    bne 2b
    @ 128 sprites, 64x64, spread across the screen
    mov r0, #0x07000000
    mov r2, #0
3:  and r1, r2, #0x7F
    orr r1, r1, #0x0000              @ y
    strh r1, [r0]
    mov r1, r2, lsl #1
    orr r1, r1, #0xC000              @ size 64x64
    strh r1, [r0, #2]
    mov r1, #0
    strh r1, [r0, #4]
    add r0, r0, #8
    add r2, r2, #1
    cmp r2, #128
    bne 3b
    mov r0, #0x04000000
    ldr r1, =0xC000                  @ 512x512, char base 0
    strh r1, [r0, #8]
    strh r1, [r0, #10]
    strh r1, [r0, #12]
    strh r1, [r0, #14]
    ldr r1, =0x1F40                  @ mode 0, all BGs + OBJ
    strh r1, [r0]
    mov r3, #0
spin:
    add r3, r3, #1
    ldr r4, [r0, #6]
    b spin
    .pool
