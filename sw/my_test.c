typedef unsigned int u32;
#define REG32(addr) (*(volatile u32 *)(addr))

static void uart_puts(const char *s)
{
    while (*s) {
        while ((REG32(0x30000008u) & 1u) == 0u) {
            /* Wait for space in the UART transmit queue. */
        }
        REG32(0x30000000u) = (unsigned char)*s++;
    }
}

int main(void)
{
    volatile u32 limit = 10;  /* Keep the loop in the compiled program. */
    u32 sum = 0;
    for (u32 i = 1; i <= limit; ++i)
        sum += i;

    uart_puts(sum == 55 ? "sum=55 PASS\r\n" : "sum FAIL\r\n");
    for (;;) { }
}
