OUTPUT_ARCH("riscv")
ENTRY(_start)
/* CORE_BASE and CORE_SIZE of software/common/boardmap.h */
MEMORY { RAM (rwx) : ORIGIN = 0x10000000, LENGTH = 128M }
SECTIONS
{
  .text   : { *(.text.init) *(.text) *(.text.*) } > RAM
  .rodata : { *(.rodata) *(.rodata.*) *(.srodata) *(.srodata.*) } > RAM
  . = ALIGN(4);
  .data   : { *(.data) *(.data.*) *(.sdata) *(.sdata.*) } > RAM
  . = ALIGN(4);
  __bss_start = .;
  .bss    : { *(.bss) *(.bss.*) *(.sbss) *(.sbss.*) *(COMMON) } > RAM
  . = ALIGN(16);
  __bss_end = .;
  end = .;
  _stack_top = ORIGIN(RAM) + LENGTH(RAM) - 16;
  _heap_limit = _stack_top - 0x100000;
}
