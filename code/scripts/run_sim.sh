#!/usr/bin/env bash
# =============================================================================
# run_sim.sh  -  RTL simulation of the whole P5 chip with Icarus Verilog
#     bash scripts/run_sim.sh
# Expected last line: TEST PASSED
# Waveform: sim/tb_soc.vcd  (open with: gtkwave sim/tb_soc.vcd)
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p sim
iverilog -g2005 -Wall -o sim/rtl_sim.out tb/tb_soc.v tb/amba_checker.v src/*.v
cd sim && vvp -n rtl_sim.out
