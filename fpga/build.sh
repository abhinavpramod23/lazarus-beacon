#!/bin/sh
# Builds the FPGA image. Needs: pip install yowasp-yosys yowasp-nextpnr-ice40
set -e
cd "$(dirname "$0")"
yowasp-yosys -q -p "read_verilog -sv rtl/lazarus.sv rtl/wake.sv rtl/diary.sv rtl/ring.sv rtl/i2c.sv rtl/spi.sv; synth_ice40 -top lazarus -json lazarus.json"
yowasp-nextpnr-ice40 --hx1k --package tq144 --json lazarus.json --pcf lazarus.pcf --freq 12 --asc lazarus.asc
yowasp-icepack lazarus.asc lazarus.bin
