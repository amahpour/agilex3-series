create_clock -name CLOCK0_50 -period 20.000 [get_ports CLOCK0_50]
# the PLL's 100 MHz output clock is constrained by the PLL IP's own SDC
derive_clock_uncertainty
set_false_path -from [get_ports {KEY[*] SW[*]}]
set_false_path -to   [get_ports {LED[*]}]
