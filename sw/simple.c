/* Adapted from TinyRISCV tests/example/simple/main.c.
 * Keep arithmetic visible and report the result via the simulation registers. */
volatile int mul = 3;
volatile int div = 3;

int main(void)
{
    int sum = 0;
    mul = 6;
    for (int i = 0; i <= 100; ++i)
        sum += i;
    for (int i = 0; i <= 50; ++i)
        sum -= i;
    sum = sum * mul / div;

    __asm__ volatile ("mv a0, %0\n"
                      "mv s11, %1\n"
                      "li s10, 1\n"
                      "1: j 1b" :: "r"(sum), "r"(sum == 7550) : "a0", "s10", "s11");
    __builtin_unreachable();
}
