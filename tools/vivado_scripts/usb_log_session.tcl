# One-shot USB firmware-log capture from batch Vivado (a DEBUG_USB_ILA soft-CPU build). Written with an AI assistant.
#   vivado.bat -mode batch -source tools/vivado_scripts/usb_log_session.tcl -tclargs <file.bit> <file.ltx> <tag> [depth] [minutes]
# <file.bit> = "-" skips the load and re-arms a build that is already running.
# Loads the bitstream over JTAG (volatile), arms the log capture, then waits up to [minutes] (default 15) for
# the buffer to fill and writes ila_<tag>.txt. The Lisa comes up OFF: switch it on after "ARMED" appears
# (USB is held in reset until then), reproduce the problem, then wiggle a mouse until the buffer fills.
set bit   [lindex $argv 0]
set ltx   [lindex $argv 1]
set tag   [lindex $argv 2]
set depth [expr {[llength $argv] > 3 ? [lindex $argv 3] : 2048}]
set mins  [expr {[llength $argv] > 4 ? [lindex $argv 4] : 15}]
source [file join [file dirname [info script]] capture_usb_ila.tcl]

open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set dev [lindex [get_hw_devices xc7a100t*] 0]
current_hw_device $dev
set_property PROBES.FILE $ltx $dev
set_property FULL_PROBES.FILE $ltx $dev
if {$bit ne "-"} {                   ;# "-" = the build is already loaded: just re-arm
    set_property PROGRAM.FILE $bit $dev
    program_hw_devices $dev
}
puts "DONE pin: [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $dev]"
refresh_hw_device $dev

usb_arm_log $depth
usb_run
puts "ARMED"
set t0 [clock seconds]
while {1} {
    after 5000
    set st [usb_status]
    if {[string match -nocase "*FULL*" $st]} break
    if {[clock seconds] - $t0 > $mins * 60} { puts "TIMEOUT: still '$st' after $mins min"; close_hw_target; exit 1 }
}
usb_fetch_log $tag
close_hw_target
close_hw_manager
