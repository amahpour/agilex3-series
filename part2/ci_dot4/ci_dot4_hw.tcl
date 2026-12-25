package require -exact qsys 16.1
set_module_property NAME ci_dot4
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "int8 dot4 custom instruction"
set_module_property GROUP "Custom Instruction Modules"
set_module_property EDITABLE false
add_fileset synth QUARTUS_SYNTH "" ""
set_fileset_property synth TOP_LEVEL ci_dot4
add_fileset_file ci_dot4.v VERILOG PATH ci_dot4.v TOP_LEVEL_FILE
add_interface ci niosv_custom_instruction end
foreach {p w d} {clk 1 Input reset 1 Input enable 1 Input ctrl 32 Input data0 32 Input data1 32 Input alu_result 32 Input result 32 Output done 1 Output} {
    add_interface_port ci $p $p $d $w
}
