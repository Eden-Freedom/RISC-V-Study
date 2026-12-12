OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    ROM (rx)  : ORIGIN = 0x00000000, LENGTH = 64K
    RAM (rw)  : ORIGIN = 0x10000000, LENGTH = 32K
}

SECTIONS
{
    .text :
    {
        KEEP(*(.init))
        *(.text .text.*)
        . = ALIGN(4);
    } > ROM

    .rodata :
    {
        *(.rodata .rodata.*)
        *(.srodata .srodata.*)
        . = ALIGN(4);
    } > ROM

    /* VMA在RAM，LMA在ROM：启动代码必须用LW从ROM读回初值。 */
    .data :
    {
        . = ALIGN(4);
        _sdata = .;
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        _edata = .;
    } > RAM AT> ROM
    _sidata = LOADADDR(.data);
    _rom_image_end = LOADADDR(.data) + SIZEOF(.data);

    .bss (NOLOAD) :
    {
        . = ALIGN(4);
        _sbss = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > RAM

    _stack_top = ORIGIN(RAM) + LENGTH(RAM);
    _stack_size = 4096;
    _stack_limit = _stack_top - _stack_size;
    ASSERT(_ebss <= _stack_limit, "RAM data overlaps reserved stack")
    ASSERT(_rom_image_end <= ORIGIN(ROM) + LENGTH(ROM), "ROM image too large")
    ASSERT((_stack_top & 15) == 0, "Stack must be 16-byte aligned")
    /DISCARD/ : { *(.comment) *(.eh_frame*) *(.note*) }
}