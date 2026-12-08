#!/usr/bin/env bash
# Run all simulation checks: directed waveform scenario, saturating-adder
# unit sweep, and randomized stress runs. Produces VCD + logs under waves/.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p build waves

echo "=========================================================="
echo " [1/4] Compile directed/self-checking testbench"
echo "=========================================================="
iverilog -g2005 -Wall -o build/tb_top.out \
    rtl/sat_add16.v rtl/two_ch_sat_acc.v tb/tb_two_ch_sat_acc.v \
    2> waves/compile_top.log
echo "compile OK (warnings: $(grep -c -i warning waves/compile_top.log || true))"
if grep -i error waves/compile_top.log; then exit 1; fi

echo "=========================================================="
echo " [2/4] Directed waveform scenario (dumps waves/directed.vcd)"
echo "=========================================================="
vvp build/tb_top.out +DUMP 2>&1 | tee waves/directed_sim.log
grep -q "TEST_RESULT PASS" waves/directed_sim.log

echo "=========================================================="
echo " [3/4] sat_add16 exhaustive-boundary + random unit check"
echo "=========================================================="
iverilog -g2005 -Wall -o build/tb_sat.out \
    rtl/sat_add16.v tb/tb_sat_add16.v \
    2> waves/compile_sat.log
vvp build/tb_sat.out 2>&1 | tee waves/sat_add_unit.log
grep -q "TEST_RESULT PASS tb_sat_add16" waves/sat_add_unit.log

echo "=========================================================="
echo " [4/4] Randomized interleaved stress (several seeds)"
echo "=========================================================="
for SEED in 1 2 42 777 2026; do
    echo "--- stress seed=$SEED ---"
    vvp build/tb_top.out +STRESS +N=3000 +SEED=${SEED} 2>&1 | tee waves/stress_${SEED}.log
    grep -q "TEST_RESULT PASS" waves/stress_${SEED}.log
done

echo "=========================================================="
echo " Render waveform SVG"
echo "=========================================================="
python3 -I scripts/render_wave.py waves/directed.vcd waves/waveform.svg \
    --report waves/waveform_report.md \
    --log waves/directed_sim.log

echo
echo "ALL SIMULATION CHECKS PASSED"
echo "Artifacts: waves/directed.vcd  waves/waveform.svg  waves/waveform_report.md"
