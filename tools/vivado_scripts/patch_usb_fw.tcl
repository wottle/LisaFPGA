# Swap new USB soft-CPU firmware into an already routed build, without re-running synthesis. Written with an AI assistant.
#   awk -f tools/vivado_scripts/usb_fw_mem2init.awk LisaFPGA.srcs/sources_1/new/usb_host_fw.mem > <init.txt>
#   vivado.bat -mode batch -source tools/vivado_scripts/patch_usb_fw.tcl -tclargs <routed.dcp> <init.txt> <out.bit> [drive mA]
# [drive mA] also changes the output drive of the four USB data pins (experiments only: the XDC is the real place).
# The .ltx of the original build still applies. Timing is unchanged: only block RAM contents differ.
lassign $argv dcp init out drive
open_checkpoint $dcp
set f [open $init r]; set lines [split [string trim [read $f]] "\n"]; close $f
if {[llength $lines] != 1024} { error "expected 1024 INIT lines, got [llength $lines]" }
set changed 0
foreach l $lines {
    lassign [string trim $l] cell prop val
    set c [get_cells g_usb_softcpu.usb_host/ram_reg_$cell]
    if {[llength $c] != 1} { error "firmware RAM cell $cell not found" }
    if {![string equal -nocase [get_property $prop $c] $val]} { set_property $prop $val $c; incr changed }
}
set bad 0
foreach l $lines {
    lassign [string trim $l] cell prop val
    if {![string equal -nocase [get_property $prop [get_cells g_usb_softcpu.usb_host/ram_reg_$cell]] $val]} { incr bad }
}
puts "PATCH: $changed INIT strings changed, $bad wrong after writing"
if {$bad} { error "firmware patch did not take" }
if {$drive ne ""} {
    set usb [get_ports {MOUSE_DP MOUSE_DN KBD_DP KBD_DN}]
    set_property DRIVE $drive $usb
    puts "PATCH: USB drive now [get_property DRIVE $usb]"
}
write_bitstream -force $out
puts "PATCH_OK $out"
