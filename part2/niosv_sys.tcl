# Part 2 system: Nios V/g + on-chip RAM + 64 MB SDRAM + JTAG UART + PIOs.
# Build: qsys-script --script=niosv_sys.tcl --quartus-project=top.qpf --search-path="sdram_axi/,ci_dot4/,\$"
# Add --cmd="set dot4 1" to give the CPU ci_dot4, the int8 dot-product custom
# instruction that sw/llm/ can use (build.sh dot4).
package require qsys
if {![info exists dot4]} { set dot4 0 }
create_system niosv_sys
set_project_property DEVICE_FAMILY "Agilex 3"
set_project_property DEVICE A3CZ135BB18AE7S

# Clocks and resets come in from the top level (PLL outputs)
add_instance cpu_clk altera_clock_bridge
set_instance_parameter_value cpu_clk EXPLICIT_CLOCK_RATE 100000000
add_instance cpu_rst altera_reset_bridge
add_instance sdram_clk altera_clock_bridge
set_instance_parameter_value sdram_clk EXPLICIT_CLOCK_RATE 75000000
add_instance sdram_rst altera_reset_bridge

# The CPU: Nios V/g with FPU, 16 KB caches, reset into SDRAM
add_instance cpu intel_niosv_g
set_instance_parameter_value cpu enableFPU true
set_instance_parameter_value cpu enableMulDiv true
set_instance_parameter_value cpu enableBranchPrediction true
set_instance_parameter_value cpu instCacheSize 16384
set_instance_parameter_value cpu dataCacheSize 16384
set_instance_parameter_value cpu peripheralRegionABase 0x04090000
set_instance_parameter_value cpu peripheralRegionASize 65536
set_instance_parameter_value cpu resetSlave Absolute
set_instance_parameter_value cpu resetOffset 0x08000000
if {$dot4} {
    # custom-0 opcode -> int8 dot4 unit
    set_instance_parameter_value cpu CUSTOM_OP {CUSTOM0}
    set_instance_parameter_value cpu SUB_OP {xxx}
    add_instance dot4 ci_dot4
}

add_instance ram intel_onchip_memory
set_instance_parameter_value ram memorySize 262144
set_instance_parameter_value ram initMemContent false

add_instance sdram core_sdram_axi4
set_instance_parameter_value sdram SDRAM_MHZ 75

add_instance jtag_uart altera_avalon_jtag_uart

add_instance led altera_avalon_pio
set_instance_parameter_value led width 4
set_instance_parameter_value led direction Output
add_instance sw altera_avalon_pio
set_instance_parameter_value sw width 2
set_instance_parameter_value sw direction Input
add_instance key altera_avalon_pio
set_instance_parameter_value key width 2
set_instance_parameter_value key direction Input

# Clocks / resets
foreach c {cpu.clk cpu_rst.clk ram.clk1 jtag_uart.clk led.clk sw.clk key.clk} { add_connection cpu_clk.out_clk $c }
foreach r {cpu.reset ram.reset1 jtag_uart.reset led.reset sw.reset key.reset} { add_connection cpu_rst.out_reset $r }
add_connection sdram_clk.out_clk sdram.clock_sink
add_connection sdram_clk.out_clk sdram.clock_sample_sink
add_connection sdram_clk.out_clk sdram_rst.clk
add_connection sdram_rst.out_reset sdram.reset_sink

# Memory map
proc both {slave base} {
    foreach m {cpu.instruction_manager cpu.data_manager} {
        add_connection $m $slave
        set_connection_parameter_value $m/$slave baseAddress $base
    }
}
proc data {slave base} {
    add_connection cpu.data_manager $slave
    set_connection_parameter_value cpu.data_manager/$slave baseAddress $base
}
both  ram.s1                    0x04000000
both  cpu.dm_agent              0x04080000
both  sdram.axi4_slave          0x08000000
data  cpu.timer_sw_agent        0x04090040
data  jtag_uart.avalon_jtag_slave 0x040900e0
data  led.s1                    0x04090100
data  sw.s1                     0x04090110
data  key.s1                    0x04090120
add_connection cpu.platform_irq_rx jtag_uart.irq
set_connection_parameter_value cpu.platform_irq_rx/jtag_uart.irq irqNumber 0
if {$dot4} { add_connection cpu.ci_custom0 dot4.ci }

# Exports
add_interface cpu_clk clock sink
set_interface_property cpu_clk EXPORT_OF cpu_clk.in_clk
add_interface cpu_reset reset sink
set_interface_property cpu_reset EXPORT_OF cpu_rst.in_reset
add_interface sdram_clk clock sink
set_interface_property sdram_clk EXPORT_OF sdram_clk.in_clk
add_interface sdram_reset reset sink
set_interface_property sdram_reset EXPORT_OF sdram_rst.in_reset
add_interface sdram conduit end
set_interface_property sdram EXPORT_OF sdram.sdram
add_interface led conduit end
set_interface_property led EXPORT_OF led.external_connection
add_interface sw conduit end
set_interface_property sw EXPORT_OF sw.external_connection
add_interface key conduit end
set_interface_property key EXPORT_OF key.external_connection

set_domain_assignment {$system} qsys_mm.clockCrossingAdapter FIFO
sync_sysinfo_parameters
validate_system
save_system niosv_sys.qsys
