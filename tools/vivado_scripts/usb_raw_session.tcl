# One-shot raw USB line capture from batch Vivado, on a build that is ALREADY loaded (DEBUG_USB_ILA). Written with an AI assistant.
#   vivado.bat -mode batch -source tools/vivado_scripts/usb_raw_session.tcl -tclargs <file.ltx> <arm proc> <port> <tag> [minutes]
# <arm proc> is one of capture_usb_ila.tcl's usb_arm_* (e.g. usb_arm_device); port 0 = MOUSE connector, 1 = KBD.
# Arms, waits up to [minutes] (default 10) for the capture to finish, then writes ila_<tag>.csv.
set ltx  [lindex $argv 0]
set arm  [lindex $argv 1]
set port [lindex $argv 2]
set tag  [lindex $argv 3]
set mins [expr {[llength $argv] > 4 ? [lindex $argv 4] : 10}]
source [file join [file dirname [info script]] capture_usb_ila.tcl]

open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set dev [lindex [get_hw_devices xc7a100t*] 0]
current_hw_device $dev
set_property PROBES.FILE $ltx $dev
set_property FULL_PROBES.FILE $ltx $dev
refresh_hw_device $dev

$arm $port
usb_run
puts "ARMED"
set t0 [clock seconds]
while {1} {
    after 2000
    set st [usb_status]
    if {[string match -nocase "*FULL*" $st]} break
    if {[clock seconds] - $t0 > $mins * 60} { puts "TIMEOUT: still '$st' after $mins min"; close_hw_target; exit 1 }
}
set d [upload_hw_ila_data [_uila]]
write_hw_ila_data -csv_file [file normalize "C:/Users/wottle/Documents/Development/LisaFPGA/ila_${tag}.csv"] -force $d
puts "CAPTURED ila_${tag}.csv"
close_hw_target
close_hw_manager
