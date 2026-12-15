    .section .init, "ax"
    .globl _start
    .align 2
_start:
    /* 本轮不开中断。早期异常转到不依赖栈的停止入口。 */
    li t0, 8
    csrc mstatus, t0
    csrw mie, zero
    .option push
    .option norelax
    la sp, _stack_top
    la t0, trap_entry
    .option pop
    csrw mtvec, t0

    /* 从ROM的装载地址复制.data到RAM运行地址。 */
    la t0, _sidata
    la t1, _sdata
    la t2, _edata
1:
    beq t1, t2, 2f
    lw t3, 0(t0)
    sw t3, 0(t1)
    addi t0, t0, 4
    addi t1, t1, 4
    j 1b

    /* .bss不占bin空间，每次启动都由真实CPU逐字写0。 */
2:
    la t1, _sbss
    la t2, _ebss
3:
    beq t1, t2, 4f
    sw zero, 0(t1)
    addi t1, t1, 4
    j 3b
4:
    call main
5:
    j 5b

    /* 未链接完整trap.S时使用此弱入口；强符号由链接器优先选择。 */
    .weak trap_entry
    .align 2
trap_entry:
    /* 同步异常或意外中断停止；本轮没有MRET或中断现场恢复承诺。 */
    j trap_entry