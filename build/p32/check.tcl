# 1. Save as build/p32/check.tcl. Use the production RTL list and board XDC.
set out [file dirname [file normalize [info script]]]
set root [file normalize [file join $out ../..]]
cd $root
set sources [open sim/rtl.f r]
while {[gets $sources line] >= 0} {
    if {[string trim $line] ne ""} {
        read_verilog [string trim $line]
    }
}
close $sources
read_xdc fpga/constrs/board_full.xdc
synth_design -top board_top -part xc7a35tfgg484-2 -include_dirs [list [file join $root rtl core]]

# 2. Check the BRAM reset rule before and after implementation.
proc check_memory {out step} {
    report_utilization -file [file join $out util_$step.rpt]
    report_drc -checks [get_drc_checks REQP-1839] -file [file join $out bram_$step.rpt]
    set n [llength [get_drc_violations -quiet REQP-1839*]]
    puts "P32 $step REQP-1839=$n"
    if {$n != 0} {
        error "Check async reset path"
    }
}

# 3. Implement only. Inspect timing.rpt, route.rpt and drc.rpt separately.
check_memory $out synth
opt_design
place_design
route_design
check_memory $out routed
report_timing_summary -file [file join $out timing.rpt]
report_route_status -file [file join $out route.rpt]
report_drc -file [file join $out drc.rpt]
puts "P32 ROUTED"



