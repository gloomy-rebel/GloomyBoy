@ Fills the screen in mode 3 with red, draws a green band, then spins.
    .syntax unified
    .arm
    .text
_start:
    mov r0, #0x04000000
    ldr r1, =0x0403          @ mode 3, BG2 on
    strh r1, [r0]
    mov r2, #0x06000000
    ldr r3, =0x001F          @ red
    ldr r4, =38400
fill:
    strh r3, [r2], #2
    subs r4, r4, #1
    bne fill
    @ green band on lines 70-89 via a Thumb routine
    adr r0, band + 1
    bx r0
    .thumb
band:
    ldr r2, =0x06000000 + 70 * 480
    ldr r3, =0x03E0
    ldr r4, =240 * 20
1:  strh r3, [r2]
    adds r2, #2
    subs r4, #1
    bne 1b
spin:
    b spin
    .pool
