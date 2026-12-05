@ Interactive demo: D-pad moves a white square over a gradient (mode 3),
@ A plays a tone on sound channel 2. Uses VBlankIntrWait for timing.
    .syntax unified
    .arm
    .text
_start:
    ldr r0, =0x03007FFC
    adr r1, irq
    str r1, [r0]
    mov r0, #0x04000000
    ldr r1, =0x0403
    strh r1, [r0]                @ mode 3, BG2
    mov r1, #8
    strh r1, [r0, #4]            @ VBlank IRQ
    add r2, r0, #0x200
    mov r1, #1
    strh r1, [r2]                @ IE = VBlank
    @ sound on: master enable, ch2 both sides at full volume
    mov r1, #0x80
    strh r1, [r0, #0x84]
    ldr r1, =0x2277
    strh r1, [r0, #0x80]
    mov r1, #2
    strh r1, [r0, #0x82]         @ PSG 100%
    mov r8, #112                 @ x
    mov r9, #72                  @ y
    bl draw_background
frame:
    swi #0x050000                @ VBlankIntrWait
    bl erase_square
    mov r0, #0x04000000
    add r0, r0, #0x100
    ldrh r1, [r0, #0x30]         @ KEYINPUT (active low)
    tst r1, #0x10
    addeq r8, r8, #1             @ right
    tst r1, #0x20
    subeq r8, r8, #1             @ left
    tst r1, #0x40
    subeq r9, r9, #1             @ up
    tst r1, #0x80
    addeq r9, r9, #1             @ down
    tst r1, #0x01
    bleq beep
    @ clamp
    cmp r8, #0
    movlt r8, #0
    cmp r8, #224
    movgt r8, #224
    cmp r9, #0
    movlt r9, #0
    cmp r9, #144
    movgt r9, #144
    bl draw_square
    b frame

beep:
    mov r2, #0x04000000
    ldr r3, =0xF780              @ volume 15, 50% duty
    strh r3, [r2, #0x68]
    ldr r3, =0x8000 | 1750       @ restart, ~880 Hz
    strh r3, [r2, #0x6C]
    bx lr

draw_background:                 @ vertical gradient, rows of one color
    mov r0, #0x06000000
    mov r2, #0
1:  mov r3, r2, lsr #3           @ 0..19
    orr r3, r3, r3, lsl #10      @ red + blue ramp
    orr r3, r3, r3, lsl #16
    mov r4, #120                 @ 240 pixels = 120 words
2:  str r3, [r0], #4
    subs r4, r4, #1
    bne 2b
    add r2, r2, #1
    cmp r2, #160
    bne 1b
    bx lr

erase_square:                    @ repaint the gradient under the square
    mov r0, #0x06000000
    mov r1, #480
    mla r0, r9, r1, r0
    add r0, r0, r8, lsl #1
    mov r6, r9
    mov r2, #16
1:  mov r3, r6, lsr #3
    orr r3, r3, r3, lsl #10
    mov r4, #16
    mov r5, r0
2:  strh r3, [r5], #2
    subs r4, r4, #1
    bne 2b
    add r0, r0, #480
    add r6, r6, #1
    subs r2, r2, #1
    bne 1b
    bx lr

draw_square:                     @ 16x16 white square at (r8, r9)
    mov r0, #0x06000000
    mov r1, #480
    mla r0, r9, r1, r0
    add r0, r0, r8, lsl #1
    ldr r3, =0x7FFF
    mov r2, #16
1:  mov r4, #16
    mov r5, r0
2:  strh r3, [r5], #2
    subs r4, r4, #1
    bne 2b
    add r0, r0, #480
    subs r2, r2, #1
    bne 1b
    bx lr

irq:
    mov r0, #0x04000000
    add r0, r0, #0x200
    mov r1, #1
    strh r1, [r0, #2]
    ldr r1, =0x03007FF8
    ldrh r2, [r1]
    orr r2, r2, #1
    strh r2, [r1]
    bx lr
    .pool
