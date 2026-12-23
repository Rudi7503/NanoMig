set src_dir [file dirname [file normalize [info script]]]
open_project [file join $src_dir nanomig_tc138k_ddr3.gprj]
set_option -verilog_std sysv2017
set_option -vhdl_std vhd2008
set_option -top_module top
set_option -use_jtag_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_cpu_as_gpio 1
set_option -place_option 2
set_option -route_option 1
run all
exit
