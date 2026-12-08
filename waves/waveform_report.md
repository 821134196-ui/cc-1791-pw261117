# Two-channel saturation accumulator — waveform verification report

Generated from `waves/directed.vcd` by `scripts/render_wave.py`. Open `waves/waveform.svg` for the timing diagram and `waves/directed.vcd` in GTKWave/Surfer for the full simulation.

## Scenario coverage (required waveforms)

| # | Required scenario | Observed evidence |
|---|--------------------|-------------------|
| 1 | Both channels simultaneously have uncommitted state | P1 checkpoint @126 ns: `dbg_acc0=300`, `dbg_acc1=120`, committed=(0,0); interleaved SAMPLE accepts at cycles 9–12, no COMMIT yet. |
| 2 | One side saturates first, then cancels | P2 checkpoint @156 ns: ch0 `acc=32767 sat_seen=1` after 300+32767 and +1000; CANCEL @165 ns; checkpoint @166 ns: `acc0=committed0=300`, sat cleared, ch1 still `acc1=120`. |
| 3 | The other channel keeps committing | ch1 commits R_B=150/0 @195 ns, R_C=145/0 @215 ns, R_D=32767/sat @235 ns (held), R_E=-32768/sat @535 ns; all five results MATCH the golden model. |
| 4 | After output recovery no duplicate results | Output blocked 205–505 ns with R_B held stable; buffer fills (q0=q1=1) and the third COMMIT is backpressured @235 ns; on recovery @505–545 ns exactly 5 results pop in order R_A..R_E; monitor count=5 == commit count, zero mismatches. |

## Narrative markers on the SVG

| Badge | Cycle | Time (ns) | Event |
|-------|-------|-----------|-------|
| 1 | 12 | 126 | P1: both channels have open uncommitted batches (acc0=300, acc1=120) |
| 2 | 14 | 145 | result #1 popped (MATCH) |
| 3 | 15 | 156 | P2: ch0 saturates +32767 (sat_seen=1) |
| 4 | 16 | 166 | P2: ch0 CANCEL restores last committed 300; ch1 stays at 120 |
| 5 | 20 | 205 | P3: output blocked — result R_B held on m_* |
| 6 | 23 | 235 | P3: 2-slot buffer full — third COMMIT backpressured on s_ready |
| 7 | 50 | 505 | result #2 popped (MATCH) |
| 8 | 51 | 515 | result #3 popped (MATCH) |
| 9 | 52 | 525 | result #4 popped (MATCH) |
| 10 | 54 | 545 | result #5 popped (MATCH) |

## Cycle-by-cycle decoded table (directed run, scenario window)

Handshake columns are sampled just before each posedge; `acc*` probes are sampled 2 ns after the edge (post-NBA). `cmd`: S=SAMPLE, C=COMMIT, X=CANCEL.

| cyc | t(ns) | s_v | s_rdy | ch | cmd | s_data | s_fire | m_v | m_rdy | m_ch | m_acc | m_sat | acc0 | acc1 | sat0 | sat1 | occ |
|----:|------:|----:|------:|---:|:---:|-------:|:------:|----:|------:|----:|------:|-----:|-----:|-----:|----:|----:|---:|
| 0 | 5 | 0 | 0 | 0 | S | 0 | 0 | 0 | 1 | x | - | x | 0 | 0 | 0 | 0 | 0 |
| 1 | 15 | 0 | 0 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 2 | 25 | 0 | 0 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 3 | 35 | 0 | 0 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 4 | 45 | 0 | 0 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 5 | 55 | 0 | 0 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 6 | 65 | 0 | 1 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 7 | 75 | 0 | 1 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 8 | 85 | 0 | 1 | 0 | S | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 9 | 95 | 1 | 1 | 0 | S | 100 | 1 | 0 | 1 | 0 | 0 | 0 | 100 | 0 | 0 | 0 | 0 |
| 10 | 105 | 1 | 1 | 1 | S | 50 | 1 | 0 | 1 | 0 | 0 | 0 | 100 | 50 | 0 | 0 | 0 |
| 11 | 115 | 1 | 1 | 0 | S | 200 | 1 | 0 | 1 | 0 | 0 | 0 | 300 | 50 | 0 | 0 | 0 |
| 12 | 125 | 1 | 1 | 1 | S | 70 | 1 | 0 | 1 | 0 | 0 | 0 | 300 | 120 | 0 | 0 | 0 |
| 13 | 135 | 1 | 1 | 0 | C | 0 | 1 | 0 | 1 | 0 | 0 | 0 | 300 | 120 | 0 | 0 | 2 |
| 14 | 145 | 1 | 1 | 0 | S | 32767 | 1 | 1 | 1 | 0 | 300 | 0 | 32767 | 120 | 1 | 0 | 0 |
| 15 | 155 | 1 | 1 | 0 | S | 1000 | 1 | 0 | 1 | 0 | 300 | 0 | 32767 | 120 | 1 | 0 | 0 |
| 16 | 165 | 1 | 1 | 0 | X | 0 | 1 | 0 | 1 | 0 | 300 | 0 | 300 | 120 | 0 | 0 | 0 |
| 17 | 175 | 1 | 1 | 1 | S | 10 | 1 | 0 | 1 | 0 | 300 | 0 | 300 | 130 | 0 | 0 | 0 |
| 18 | 185 | 1 | 1 | 1 | S | 20 | 1 | 0 | 1 | 0 | 300 | 0 | 300 | 150 | 0 | 0 | 0 |
| 19 | 195 | 1 | 1 | 1 | C | 0 | 1 | 0 | 1 | 0 | 300 | 0 | 300 | 150 | 0 | 0 | 2 |
| 20 | 205 | 1 | 1 | 1 | S | -5 | 1 | 1 | 0 | 1 | 150 | 0 | 300 | 145 | 0 | 0 | 2 |
| 21 | 215 | 1 | 1 | 1 | C | 0 | 1 | 1 | 0 | 1 | 150 | 0 | 300 | 145 | 0 | 0 | 3 |
| 22 | 225 | 1 | 1 | 1 | S | 32767 | 1 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 23 | 235 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 24 | 245 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 25 | 255 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 26 | 265 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 27 | 275 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 28 | 285 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 29 | 295 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 30 | 305 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 31 | 315 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 32 | 325 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 33 | 335 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 34 | 345 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 35 | 355 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 36 | 365 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 37 | 375 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 38 | 385 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 39 | 395 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 40 | 405 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 41 | 415 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 42 | 425 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 43 | 435 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 44 | 445 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 45 | 455 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 46 | 465 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 47 | 475 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 48 | 485 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 49 | 495 | 1 | 0 | 1 | C | 0 | 0 | 1 | 0 | 1 | 150 | 0 | 300 | 32767 | 0 | 1 | 3 |
| 50 | 505 | 1 | 1 | 1 | C | 0 | 1 | 1 | 1 | 1 | 150 | 0 | 300 | 32767 | 0 | 0 | 3 |
| 51 | 515 | 1 | 1 | 1 | S | -32768 | 1 | 1 | 1 | 1 | 145 | 0 | 300 | -1 | 0 | 0 | 2 |
| 52 | 525 | 1 | 1 | 1 | S | -32768 | 1 | 1 | 1 | 1 | 32767 | 1 | 300 | -32768 | 0 | 1 | 0 |
| 53 | 535 | 1 | 1 | 1 | C | 0 | 1 | 0 | 1 | 1 | 32767 | 1 | 300 | -32768 | 0 | 0 | 2 |
| 54 | 545 | 0 | 1 | 1 | C | 0 | 0 | 1 | 1 | 1 | -32768 | 1 | 300 | -32768 | 0 | 0 | 0 |
| 55 | 555 | 0 | 1 | 1 | C | 0 | 0 | 0 | 1 | 1 | -32768 | 1 | 300 | -32768 | 0 | 0 | 0 |
| 56 | 565 | 0 | 1 | 1 | C | 0 | 0 | 0 | 1 | 1 | -32768 | 1 | 300 | -32768 | 0 | 0 | 0 |
| 57 | 575 | 0 | 1 | 1 | C | 0 | 0 | 0 | 1 | 1 | -32768 | 1 | 300 | -32768 | 0 | 0 | 0 |

## Reproduce

```bash
bash scripts/run_sim.sh      # compile, directed VCD+checks, adder sweep, stress seeds, this report
bash scripts/synth_check.sh  # Yosys synth: no latches, no multipliers
```

