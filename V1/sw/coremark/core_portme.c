#include <stdio.h>
#include <stdlib.h>
#include "coremark.h"
#include "xprintf.h"

#define REG32(addr) (*(volatile unsigned int *)(addr))

#define TIMER_CTRL      REG32(0x20000000u)
#define TIMER_LIMIT     REG32(0x20000004u)
#define TIMER_COUNT     REG32(0x20000008u)
#define TIMER_PRESCALE  REG32(0x2000000Cu)

#if VALIDATION_RUN
	volatile ee_s32 seed1_volatile=0x3415;
	volatile ee_s32 seed2_volatile=0x3415;
	volatile ee_s32 seed3_volatile=0x66;
#endif

#if PERFORMANCE_RUN
	volatile ee_s32 seed1_volatile=0x0;
	volatile ee_s32 seed2_volatile=0x0;
	volatile ee_s32 seed3_volatile=0x66;
#endif

#if PROFILE_RUN
	volatile ee_s32 seed1_volatile=0x8;
	volatile ee_s32 seed2_volatile=0x8;
	volatile ee_s32 seed3_volatile=0x8;
#endif

volatile ee_s32 seed4_volatile=ITERATIONS;
volatile ee_s32 seed5_volatile=0;

static CORE_TICKS t0, t1;

void start_time(void)
{
    TIMER_CTRL = 0u;             /* 停止，关闭中断 */
    TIMER_LIMIT = 0xFFFFFFFFu;   /* 最大计数上限 */
    TIMER_PRESCALE = 50u;        /* 每个tick为1微秒 */
    TIMER_CTRL = 1u;             /* 启动单次计数，自动从0开始 */

    t0 = TIMER_COUNT;
}

void stop_time(void)
{
    t1 = TIMER_COUNT;
    TIMER_CTRL = 0u;
}

CORE_TICKS get_time(void)
{
    return t1 - t0;
}

secs_ret time_in_secs(CORE_TICKS ticks)
{
    /* 当前HAS_FLOAT=0，返回整数秒。精确得分用原始ticks计算。 */
    return (secs_ret)(ticks / 1000000u);
}

static void uart_putc(unsigned char ch)
{
    /* bit0为0：没有空间，继续等待。 */
    while ((REG32(0x30000008u) & 1u) == 0u) {
    }

    /* 有空间后，将字符写入TXDATA。 */
    REG32(0x30000000u) = ch;
}

void portable_init(core_portable *p, int *argc, char *argv[])
{
    (void)argc;
    (void)argv;

    REG32(0x3000000Cu) = 3u;  /* UART发送和接收使能 */
    xdev_out(uart_putc);      /* 绑定xprintf的字符输出函数 */

    *p = 1;
}


