# 1. Save as build/final10/release.tcl. Use the production RTL list and board XDC.
set out [file dirname [file normalize [info script]]]
set root [file normalize [file join $out ../..]]
cd $root
set bit [file join $out soc_v2.bit]
if {[file exists $bit]} {
    error "Use a fresh output directory for a new candidate"
}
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
    puts "V2 $step REQP-1839=$n"
    if {$n != 0} {
        error "Check async reset path"
    }
}

# 3. Implement. Inspect timing.rpt, route.rpt and drc.rpt separately.
check_memory $out synth
report_timing_summary -file [file join $out timing_synth.rpt]
opt_design
place_design
route_design
check_memory $out routed
report_timing_summary -file [file join $out timing.rpt]
report_route_status -file [file join $out route.rpt]
report_drc -file [file join $out drc.rpt]

# 4. Reject failing internal timing and incomplete routing before bit generation.
foreach kind {max min} {
    set path [get_timing_paths -delay_type $kind -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0.0} {
        error "Missing or failing timing path: $kind"
    }
}
set chan [open [file join $out timing.rpt] r]
set summary [read $chan]
close $chan
if {![regexp {unconstrained_internal_endpoints \(0\)} $summary] ||
    ![regexp {All user specified timing constraints are met} $summary]} {
    error "Inspect timing.rpt"
}
set chan [open [file join $out route.rpt] r]
set routing [read $chan]
close $chan
if {![regexp {of routable nets\.+ : +([0-9]+)} $routing -> total] ||
    ![regexp {of fully routed nets\.+ : +([0-9]+)} $routing -> done] ||
    ![regexp {of nets with routing errors\.+ : +0 +:} $routing] ||
    $done != $total || $total == 0} {
    error "Inspect route.rpt"
}

# 5. Keep default DRC severity. Do not connect to a board.
write_bitstream $bit
puts "V2 BITSTREAM READY $bit"
