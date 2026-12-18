#!/bin/sh
# Simulates big_desktop + big_view (native 1440x720) in xsim at a 74.25 MHz and a 148.5 MHz pixel clock.
# Run from anywhere (Git Bash on the Windows machine); scratch files go to a temp folder. Prints PASS/FAIL per speed.
# Covers: the four registers and the signature, the RAM-size rule, the off rules (write 0, boot ROM, offer withdrawn,
# reset), snoop + scrub coherence after a full scrub pass with snooped writes running, and the HDMI-side mapping
# (the smoothed rows -- A, A+B, B -- bit order, offsets 0/240/480, the look-ahead across line and frame ends) pixel by pixel. Written with an AI assistant.
set -e
V=${VIVADO_BIN:-/c/AMDDesignTools/2026.1/Vivado/bin}
HERE=$(cd "$(dirname "$0")" && pwd -W 2>/dev/null || pwd)
SRC="$HERE/../../../LisaFPGA.srcs/sources_1/new/big_desktop.sv"
W=$(mktemp -d)
cd "$W"
"$V/xvlog.bat" -sv "$SRC" "$HERE/tb_big.sv" "$HERE/tb_fast.sv" > /dev/null
"$V/xelab.bat" -L xpm -debug off tb_big -s slow > /dev/null
"$V/xelab.bat" -L xpm -debug off tb_fast -s fast > /dev/null
for s in slow fast; do "$V/xsim.bat" $s -runall | grep -E "FAIL|PASS"; done
