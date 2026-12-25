# =============================================================================
# VGA_GAME -- complete Vivado 2019.1 / 2020.2 batch build
# -----------------------------------------------------------------------------
# Usage (from the repository root or any directory):
#   vivado -mode batch -source vivado/build.tcl -nojournal -nolog
#
# Optional overrides:
#   vivado -mode batch -source vivado/build.tcl -tclargs -jobs 8
#
# The script creates build/vivado_project, runs synthesis and implementation
# through write_bitstream, writes reports to build/reports, and copies the
# finished bitstream to artifacts/vga_game.bit.
#
# No IP cores need to be generated: the canvas/mask memories and sprite ROMs
# are inferred from synthesizable RTL.  COE files are the canonical sprite
# images (tools/build_assets.py regenerates the ROM .v files from them).
# =============================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file dirname $script_dir]
set build_dir  [file join $root_dir build]
set proj_dir   [file join $build_dir vivado_project]
set report_dir [file join $build_dir reports]
set artifact_dir [file join $root_dir artifacts]

set jobs 4
if {[info exists argc] && $argc >= 1} {
    for {set i 0} {$i < $argc} {incr i} {
        if {[lindex $argv $i] eq "-jobs" && ($i + 1) < $argc} {
            set jobs [lindex $argv [expr {$i + 1}]]
        }
    }
}

file mkdir $build_dir
file mkdir $report_dir
file mkdir $artifact_dir

puts "VGA_GAME build: root=$root_dir jobs=$jobs"

create_project -force vga_game $proj_dir -part xc7a100tcsg324-1
set_property target_language Verilog [current_project]
set_property simulator_language Verilog [current_project]
set_property default_lib xil_defaultlib [current_project]

set rtl_files [list \
    [file join $root_dir rtl obj_rom_background.v] \
    [file join $root_dir rtl obj_rom_enemy.v] \
    [file join $root_dir rtl obj_rom_player.v] \
    [file join $root_dir rtl obj_rom_bullet.v] \
    [file join $root_dir rtl obj_rom_ebullet.v] \
    [file join $root_dir rtl obj_rom_powerup.v] \
    [file join $root_dir rtl obj_rom_boss.v] \
    [file join $root_dir rtl obj_rom_dart.v] \
    [file join $root_dir rtl boss_hud_rom.v] \
    [file join $root_dir rtl key_debounce.v] \
    [file join $root_dir rtl ps2_keyboard.v] \
    [file join $root_dir rtl hud_overlay.v] \
    [file join $root_dir rtl vga_driver.v] \
    [file join $root_dir rtl space_shooter_fsm.v] \
    [file join $root_dir rtl canvas_writer.v] \
    [file join $root_dir rtl bgm_audio.v] \
    [file join $root_dir rtl game_top.v] \
]

add_files -norecurse -fileset sources_1 $rtl_files
add_files -norecurse -fileset constrs_1 [list [file join $root_dir constraints nexys_a7.xdc]]
set_property top game_top [current_fileset]
set_property top_file [file join $root_dir rtl game_top.v] [current_fileset]
set_property -name {STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY} -value {rebuilt} -objects [get_runs synth_1]
update_compile_order -fileset sources_1

# Keep Vivado from opening the GUI on any command that may do so.
set_param general.maxThreads $jobs

puts "==> launch synth_1"
launch_runs synth_1 -jobs $jobs
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%" ||
    [get_property STATUS [get_runs synth_1]] ne "synth_design Complete!"} {
    error "synth_1 failed, see build/vivado_project/vga_game.runs/synth_1/runme.log"
}
open_run synth_1 -name synth_1
report_utilization -file [file join $report_dir post_synth_utilization.rpt]
report_utilization -hierarchical -file [file join $report_dir post_synth_utilization_hier.rpt]
report_timing_summary -delay_type max -max_paths 10 -report_unconstrained -file [file join $report_dir post_synth_timing.rpt]
close_design

puts "==> launch impl_1 through write_bitstream"
# Extra placement effort for timing plus exploratory routing.  We verify the
# resulting setup/hold slacks explicitly below before declaring success.
set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE ExtraTimingOpt [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%" ||
    [get_property STATUS [get_runs impl_1]] ne "write_bitstream Complete!"} {
    error "impl_1 failed, see build/vivado_project/vga_game.runs/impl_1/runme.log"
}

open_run impl_1 -name impl_1
set wns_ns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs_ns [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "==> Timing signoff: WNS=$wns_ns ns, WHS=$whs_ns ns"
if {$wns_ns < 0.0 || $whs_ns < 0.0} {
    # The routed design may miss setup by a few hundredths of a ns after
    # placement changes.  Run a post-route physical optimization and re-check.
    puts "==> Post-route phys_opt_design -directive AggressiveExplore"
    phys_opt_design -directive AggressiveExplore
    set wns_ns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    set whs_ns [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
    puts "==> Timing after post-route phys_opt: WNS=$wns_ns ns, WHS=$whs_ns ns"
}
if {$wns_ns < 0.0 || $whs_ns < 0.0} {
    error "Timing violation: WNS=$wns_ns ns or WHS=$whs_ns ns is negative"
}
report_utilization -file [file join $report_dir post_impl_utilization.rpt]
report_utilization -hierarchical -file [file join $report_dir post_impl_utilization_hier.rpt]
report_timing_summary -delay_type max -max_paths 10 -report_unconstrained -file [file join $report_dir post_impl_timing.rpt]
report_timing_summary -delay_type min -max_paths 10 -report_unconstrained -file [file join $report_dir post_impl_timing_min.rpt]
report_clock_utilization -file [file join $report_dir post_impl_clock_utilization.rpt]
report_power -file [file join $report_dir post_impl_power.rpt]
report_drc -file [file join $report_dir post_impl_drc.rpt]
report_methodology -file [file join $report_dir post_impl_methodology.rpt]
# Write from the in-memory implemented design so any post-route physical
# optimization above is included in the delivered bitstream.
write_bitstream -force [file join $artifact_dir vga_game.bit]
close_design

# Capture the key numbers in a small text summary for CI/log review.
set fh [open [file join $report_dir build_summary.txt] w]
puts $fh "VGA_GAME Vivado build summary"
puts $fh "part: xc7a100tcsg324-1"
puts $fh "synth status: [get_property STATUS [get_runs synth_1]]"
puts $fh "impl  status: [get_property STATUS [get_runs impl_1]]"
puts $fh "WNS(ns): $wns_ns"
puts $fh "WHS(ns): $whs_ns"
puts $fh "bitstream: artifacts/vga_game.bit"
close $fh

puts "==> BUILD COMPLETE"
puts "Bitstream: [file join $artifact_dir vga_game.bit]"
puts "Reports  : $report_dir"
exit 0
