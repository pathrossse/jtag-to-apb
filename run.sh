#!/bin/sh
set -eu
cd "$(dirname "$0")"
iverilog -g2012 -s tb_jtag_apb -o sim.vvp \
    rtl/*.v tb/tb_jtag_apb.sv
vvp sim.vvp
