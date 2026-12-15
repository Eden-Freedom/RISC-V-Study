typedef unsigned int u32;
#define REG32(address) (*(volatile u32 *)(address))

static void uart_putc(char value)
{
    /* 当前UART STATUS.bit0=TX_SPACE，等有空间才写TXDATA。 */
    while ((REG32(0x30000008u) & 1u) == 0u) {
    }
    REG32(0x30000000u) = (u32)(unsigned char)value;
}

static void uart_puts(const char *text)
{
    while (*text != '\0') {
        uart_putc(*text++);
    }
}

int main(void)
{
    for (;;) {
        uart_puts("hello world\r\n");
        /* 软件延时只降低打印频率，不用它声明精确秒数。 */
        for (volatile u32 delay = 0; delay < 200000u; ++delay) {
            __asm__ volatile ("nop");
        }
    }
}
