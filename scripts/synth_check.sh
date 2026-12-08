#!/usr/bin/env bash
# Synthesis check with Yosys: elaborate + synth the top, write the gate
# netlist, and assert the final netlist contains neither multiplier cells
# nor latch cells.  (Yosys's PROC_DLATCH pass banner is normal pass chatter;
# the authoritative check is the mapped netlist / final stat cell table.)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p build waves

cat > build/synth.ys <<'EOF'
read_verilog rtl/sat_add16.v
read_verilog rtl/two_ch_sat_acc.v
hierarchy -top two_ch_sat_acc
check
synth -top two_ch_sat_acc
stat
write_verilog -noexpr build/synth_netlist.v
EOF

echo "== yosys synthesis =="
yosys -s build/synth.ys > waves/synth.log 2>&1

echo "== final mapped cell table =="
awk '/^   Number of cells:/{n++} n==2{print} n==2 && /^   Number of cells:/{show=1}' waves/synth.log | head -40
# The explicit `stat` after synth is the last statistics block; print it.
python3 -I - <<'PY'
import re
log = open('waves/synth.log').read().splitlines()
idxs = [i for i,l in enumerate(log) if 'Number of cells:' in l]
if idxs:
    start = idxs[-1] - 2  # include "Printing statistics." header area
    for l in log[max(0,start):start+60]:
        print(l)
PY

echo
echo "== forbidden-cell checks on mapped netlist =="
FAIL=0
if grep -En '\$mul|\$macc|\$mult|\$_MUL' build/synth_netlist.v; then
    echo "FAIL: multiplier cell in netlist"; FAIL=1
else
    echo "PASS: no multiplier (\$mul/\$macc/\$_MUL) cells in mapped netlist"
fi
if grep -En '\$dlatch|\$_DLATCH|DLATCH_' build/synth_netlist.v; then
    echo "FAIL: latch cell in netlist"; FAIL=1
else
    echo "PASS: no latch (\$dlatch/\$_DLATCH) cells in mapped netlist"
fi

# Cross-check the final stat table too (cell-type lines are indented).
if tail -n 80 waves/synth.log | grep -E '^\s+\$?(mul|macc|dlatch)' ; then
    echo "FAIL: forbidden cell in final stat table"; FAIL=1
else
    echo "PASS: final stat table lists only FFs/gates/muxes/add-derived logic"
fi

echo
echo "== flip-flop count (expected 104 state bits: 66 channel + 38 buffer) =="
grep -E '\$_SDFF' build/synth_netlist.v | wc -l | xargs echo "SDFF instances in netlist:"

if [ "$FAIL" -ne 0 ]; then
    echo "SYNTH CHECK FAILED"
    exit 1
fi
echo "SYNTH CHECK PASSED (no latches, no multipliers)"
