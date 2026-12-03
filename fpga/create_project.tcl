set root [file normalize [file join [file dirname [info script]] ..]]
create_project soc_v1 [file join $root build vivado] -part xc7a35tfgg484-2 -force
set f [open [file join $root sim rtl.f] r]
foreach line [split [read $f] "\n"] {
    if {[string trim $line] ne ""} {add_files [file join $root [string trim $line]]}
}
close $f
add_files [glob [file join $root rtl core *.vh]]
set_property include_dirs [list [file join $root rtl core]] [current_fileset]
set_property top board_top [current_fileset]
add_files -fileset constrs_1 [file join $root fpga constrs board_full.xdc]
add_files -fileset sim_1 [glob [file join $root tb *.v]]
set_property top tb_download_hold_s93c [get_filesets sim_1]
set_property include_dirs [list [file join $root rtl core]] [get_filesets sim_1]
set_property xsim.simulate.xsim.more_options [format {+VECTOR_DIR=%s} [file join $root sim vectors download_hold]] [get_filesets sim_1]
update_compile_order -fileset sources_1
puts "MINIMAL_PROJECT_READY"
