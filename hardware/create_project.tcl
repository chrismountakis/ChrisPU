# Rebuilds the ChrisPU_Soc Vivado project (Vivado 2021.1, Zynq-7020 xc7z020clg484-1, PL clock 100 MHz).
#
# GUI:   Tools > Run Tcl Script... > create_project.tcl
# Batch: vivado -mode batch -source create_project.tcl
#
# Creates ChrisPU_Soc/ next to this script (in hardware/). Sources stay in rtl/ (referenced, not copied),
# so edits to rtl/ show up in the project. Re-running the script deletes and rebuilds ChrisPU_Soc/.

set root [file normalize [file dirname [info script]]]
set proj_name ChrisPU_Soc
set proj_dir  $root/$proj_name

create_project $proj_name $proj_dir -part xc7z020clg484-1 -force
set_property target_language Verilog [current_project]

# CPU sources: constants.sv first, since every other file imports the package
set rtl [list $root/rtl/constants.sv]
foreach dir {. frontend frontend/bpu rename issue exu lsu} {
    foreach f [lsort [glob -nocomplain $root/rtl/$dir/*.sv]] {
        if {[file tail $f] ne "constants.sv"} { lappend rtl $f }
    }
}
lappend rtl $root/rtl/ChrisPU_wrapper.v $root/rtl/video/video_out_adv7511.v $root/rtl/video/indexed_scaler.v $root/rtl/video/scaler_regs.v $root/rtl/video/scaler_core.v
add_files -norecurse -fileset sources_1 $rtl
update_compile_order -fileset sources_1
add_files -norecurse -fileset constrs_1 $root/constraints/zedboard_io.xdc

# Block design: Zynq PS (HP0 I-cache, HP1 data port, HP2 video), GPIO, VDMA, scaler, video timing controller, ADV7511 output, ChrisPU_wrapper
source $root/bd/system.tcl
regenerate_bd_layout
validate_bd_design
save_bd_design

set bd_file [get_files system.bd]
generate_target all $bd_file
set wrapper [make_wrapper -files $bd_file -top]
add_files -norecurse $wrapper
set_property top system_wrapper [current_fileset]
update_compile_order -fileset sources_1

# Run settings: defaults, plus retiming in synthesis
set_property STEPS.SYNTH_DESIGN.ARGS.RETIMING true [get_runs synth_1]

# Implementation: the strategy that closed timing at 100 MHz (WNS +0.003 ns). The margin is small, other strategies are not guaranteed to close
set_property strategy Performance_ExtraTimingOpt [get_runs impl_1]

puts "ChrisPU_Soc created in $proj_dir. Run synthesis/implementation from the Flow Navigator."
