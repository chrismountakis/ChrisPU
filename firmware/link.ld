/* Boot image for the Zynq BootROM: it loads this ELF into the on-chip RAM and runs it. Lower 192 KB of OCM. */
OUTPUT_ARCH(arm)
ENTRY(_start)
MEMORY { OCM (rwx) : ORIGIN = 0x00000000, LENGTH = 0x00030000 }
SECTIONS
{
  .text   : { KEEP(*(.vectors)) *(.text .text.*) } > OCM
  .rodata : { *(.rodata .rodata.*) } > OCM
  .data   : { *(.data .data.*) } > OCM
  . = ALIGN(8);
  __bss_start = .;
  .bss    : { *(.bss .bss.*) *(COMMON) } > OCM
  . = ALIGN(8);
  __bss_end = .;
  _stack_top = ORIGIN(OCM) + LENGTH(OCM) - 16;
}
