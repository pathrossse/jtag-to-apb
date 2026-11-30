#!/bin/sh
set -eu
cd "$(dirname "$0")"
iverilog -g2012 -s tb_jtag_apb -o sim.vvp \
    jtag_tap.v apb_master_cdc.v apb_regfile.v jtag_apb_top.v tb_jtag_apb.sv
vvp sim.vvp
