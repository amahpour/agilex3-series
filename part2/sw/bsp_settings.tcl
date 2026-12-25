# Everything goes in SDRAM: the HAL needs the heap and the stack in one memory.
# The first 32 bytes of SDRAM hold the reset vector.
foreach r [get_current_memory_regions] { delete_memory_region [lindex $r 0] }
foreach m [get_current_section_mappings] { delete_section_mapping [lindex $m 0] }
add_memory_region ram   ram   0  262144
add_memory_region reset sdram 0  32
add_memory_region sdram sdram 32 67108832
foreach s {.text .exceptions .rodata .rwdata .bss .heap .stack} { add_section_mapping $s sdram }
set_setting hal.linker.allow_code_at_reset true
set_setting hal.stdout jtag_uart
set_setting hal.stderr jtag_uart
set_setting hal.stdin  jtag_uart
set_setting hal.sys_clk_timer cpu
set_setting hal.timestamp_timer cpu
set_setting hal.make.cflags_optimization -O2
