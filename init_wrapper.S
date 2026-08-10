.section .text
.global _start
_start:
    ldr w1, [sp]
    add x1, x1, #1
    add x5, sp, x1, lsl #3
    sub sp, sp, #48
    adr x3, argv0_sh
    str x3, [sp]
    adr x4, script_path
    str x4, [sp, #8]
    str xzr, [sp, #16]
    adr x0, sh_path
    mov x1, sp
    mov x2, x5
    mov x8, #221
    svc #0
    str xzr, [sp, #8]
    adr x3, argv0_init
    str x3, [sp]
    adr x0, init_path
    mov x1, sp
    mov x2, x5
    mov x8, #221
    svc #0
    mov x0, #1
    mov x8, #93
    svc #0

argv0_sh:
    .asciz "sh"
sh_path:
    .asciz "/system/bin/sh"
script_path:
    .asciz "/dualboot_init.sh"
argv0_init:
    .asciz "/init"
init_path:
    .asciz "/system/bin/init.real"