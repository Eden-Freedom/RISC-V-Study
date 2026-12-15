OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY {
  ROM (rx) : ORIGIN = 0, LENGTH = 64K
  RAM (rw) : ORIGIN = 0x10000000, LENGTH = 32K
}
SECTIONS {
  .text : { *(.text.init) *(.text*) *(.rodata*) } > ROM
  .data : { *(.signature) *(.data*) *(.tohost) *(.bss*) } > RAM
}
