#!/bin/sh
# Full-board test. Needs Icarus Verilog. Takes 1 to 3 minutes.
set -e
cd "$(dirname "$0")"
iverilog -g2012 -s test6 -o board_test.vvp rtl/*.sv sim/*.sv
vvp board_test.vvp
