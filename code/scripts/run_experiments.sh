#!/usr/bin/env bash
# =============================================================================
# run_experiments.sh  -  run the testbench once per experiment switch
# -----------------------------------------------------------------------------
#     bash scripts/run_experiments.sh
# Each switch is passed with -D (the same as removing the // in front of its
# `define line in tb/tb_soc.v). -DNO_VCD keeps your sim/tb_soc.vcd untouched.
# Prints one line per experiment: CPI, the lost cycles, the bus error
# responses, the protocol errors found by the checker, and the result.
# =============================================================================
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p sim

printf "%-18s %8s %7s %6s %6s %7s %6s  %s\n" \
       "Experiment" "CPI" "freeze" "flush" "stall" "errResp" "proto" "Result"
printf '%.0s-' {1..80}; echo

for exp in "none" "NO_FORWARDING" "APB_WAIT" "AXI_WAIT" "APB_WAIT+AXI_WAIT"; do
    defs="-DNO_VCD"
    if [ "$exp" != "none" ]; then
        for d in ${exp//+/ }; do defs="$defs -D$d"; done
    fi
    iverilog -g2005 $defs -o sim/exp.out tb/tb_soc.v tb/amba_checker.v src/*.v || exit 1
    out=$(cd sim && vvp -n exp.out)

    cpi=$(echo "$out"    | sed -n 's/.*CPI = \([0-9.]*\).*/\1/p')
    freeze=$(echo "$out" | sed -n 's/^Lost cycles: \([0-9]*\) bus wait.*/\1/p')
    flush=$(echo "$out"  | sed -n 's/.* \([0-9]*\) branch flush.*/\1/p')
    stall=$(echo "$out"  | sed -n 's/.* \([0-9]*\) hazard stall.*/\1/p')
    errs=$(echo "$out"   | sed -n 's/.* \([0-9]*\) error responses.*/\1/p')
    proto=$(echo "$out"  | sed -n 's/^AXI4-Lite check.* \([0-9]*\) protocol errors.*/\1/p')
    result=$(echo "$out" | grep -E "TEST (PASSED|FAILED)")

    printf "%-18s %8s %7s %6s %6s %7s %6s  %s\n" \
           "$exp" "$cpi" "$freeze" "$flush" "$stall" "$errs" "$proto" "$result"
done
