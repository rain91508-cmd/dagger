/* DAGGER default linker script (ruling 38 symbols).
   Load base 0x10000 matches the Sail fixture base. Stack 1 MiB,
   descriptor stack 4 KiB, both NOLOAD above .bss. */
ENTRY(_start)
SECTIONS {
  . = 0x10000;
  .text : {
    *(.text .text.*)
  }
  .rodata : {
    *(.rodata .rodata.*)
  }
  .init_array : {
    __init_array_start = .;
    KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) SORT_BY_NAME(.init_array.*)))
    KEEP(*(.init_array))
    __init_array_end = .;
  }
  .data : {
    *(.data .data.*)
    *(.sdata .sdata.*)
  }
  .tdata : {
    *(.tdata .tdata.*)
  }
  .tbss (NOLOAD) : {
    *(.tbss .tbss.*)
  }
  .bss (NOLOAD) : {
    . = ALIGN(16);
    __bss_start = .;
    *(.bss .bss.*)
    *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  }
  .pfstack (NOLOAD) : {
    . = ALIGN(16);
    __pfstack_bottom = .;
    . += 4096;
    __pfstack_top = .;
  }
  .stack (NOLOAD) : {
    . = ALIGN(16);
    __stack_bottom = .;
    . += 1048576;
    __stack_top = .;
  }
  __heap_start = .;
  /DISCARD/ : {
    *(.eh_frame .eh_frame.*)
    *(.note.GNU-stack)
    *(.comment)
  }
}
