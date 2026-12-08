//==============================================================================
// tb_two_ch_sat_acc.v
//
// Self-checking testbench for two_ch_sat_acc.
//
//   Default (directed) run:
//     - P1: interleaved samples on BOTH channels while both batches are open
//           (ch0 -> 300, ch1 -> 120), then ch0 commits {0,300,sat=0}.
//     - P2: ch0 drives the +32767 rail twice (saturation flag set), then
//           CANCELs -> live accumulator restored to last committed 300;
//           ch1's open batch (120) is untouched.
//     - P3: ch1 runs four committed batches (150/0, 145/0, 32767/sat,
//           -32768/sat) while the output is held blocked: the 2-slot buffer
//           fills and the third commit is backpressured on s_ready.
//     - P4: output recovers; all five results pop exactly once, in order,
//           with no duplicates; stall stability is checked cycle by cycle.
//
//   +STRESS [+N=<commands>] [+SEED=<n>]: randomized interleaved
//     samples/commit/cancel with random output ready and stall bursts,
//     checked against an independent integer golden model.
//
//   +DUMP : write waves/directed.vcd (run vvp from the repository root).
//
// The TB maintains a golden per-channel model (32-bit integer saturation
// arithmetic, an independent formulation from the RTL bit-overflow
// detector), an expected-result FIFO, output-vs-expected checking,
// stall-stability checking, per-sample datapath cross-checks against the
// DUT's combinational saturating adder, and a 1-cycle/beat throughput check
// for adjacent sample commands.
//==============================================================================
`timescale 1ns/1ps

module tb_two_ch_sat_acc;

    //--------------------------------------------------------------------------
    // Clock / reset
    //--------------------------------------------------------------------------
    reg clk = 1'b0;
    always #5 clk = ~clk;          // 10 ns period, posedges at 5,15,25,...

    reg rst;

    //--------------------------------------------------------------------------
    // DUT interfaces
    //--------------------------------------------------------------------------
    reg         s_valid;
    wire        s_ready;
    reg         s_ch;
    reg [15:0]  s_data;
    reg [1:0]   s_cmd;

    wire        m_valid;
    reg         m_ready;
    wire        m_ch;
    wire [15:0] m_acc;
    wire        m_sat;

    two_ch_sat_acc dut (
        .clk    (clk),
        .rst    (rst),
        .s_valid(s_valid),
        .s_ready(s_ready),
        .s_ch   (s_ch),
        .s_data (s_data),
        .s_cmd  (s_cmd),
        .m_valid(m_valid),
        .m_ready(m_ready),
        .m_ch   (m_ch),
        .m_acc  (m_acc),
        .m_sat  (m_sat)
    );

    // Waveform probes: Icarus does not emit unpacked memory-array words as
    // VCD variables, so mirror the two channels' transactional state into
    // scalar wires for the rendered waveform.
    wire signed [15:0] dbg_acc0  = dut.acc[0];
    wire signed [15:0] dbg_acc1  = dut.acc[1];
    wire signed [15:0] dbg_com0  = dut.committed[0];
    wire signed [15:0] dbg_com1  = dut.committed[1];
    wire               dbg_sat0  = dut.sat_seen[0];
    wire               dbg_sat1  = dut.sat_seen[1];
    wire [1:0]         dbg_occ   = {dut.q0_v, dut.q1_v};

    //--------------------------------------------------------------------------
    // Command script storage (the shared entry is driven from this queue)
    //--------------------------------------------------------------------------
    localparam MAXC = 16384;
    localparam [1:0] CMD_SAMPLE = 2'b00;
    localparam [1:0] CMD_COMMIT = 2'b01;
    localparam [1:0] CMD_CANCEL = 2'b10;

    localparam [3:0] PH_INIT = 4'd0;
    localparam [3:0] PH_P1   = 4'd1; // both channels open / interleaved
    localparam [3:0] PH_P2   = 4'd2; // ch0 saturate + cancel/restore
    localparam [3:0] PH_P3   = 4'd3; // ch1 commits under output block
    localparam [3:0] PH_P4   = 4'd4; // recovery / drain
    localparam [3:0] PH_DONE = 4'd5;

    localparam [3:0] CP_NONE       = 4'd0;
    localparam [3:0] CP_BOTH_OPEN  = 4'd1;
    localparam [3:0] CP_CH0_SAT    = 4'd2;
    localparam [3:0] CP_CH0_RESTORED = 4'd3;

    localparam [2:0] EV_NONE  = 3'd0;
    localparam [2:0] EV_STALL = 3'd1; // request a long output stall

    reg [1:0]  q_cmd [0:MAXC-1];
    reg        q_ch  [0:MAXC-1];
    reg [15:0] q_dat [0:MAXC-1];
    reg [3:0]  q_ph  [0:MAXC-1];
    reg [3:0]  q_cp  [0:MAXC-1];
    reg [2:0]  q_ev  [0:MAXC-1];

    integer cmd_n;
    integer drv_idx;        // next script command to drive / accepted index
    reg     drv_active;
    reg [3:0] phase;        // visible in the VCD for phase bands

    //--------------------------------------------------------------------------
    // Golden model (independent integer formulation) + expected output FIFO
    //--------------------------------------------------------------------------
    integer g_acc   [0:1];  // live provisional value, clamped 16-bit range
    integer g_com   [0:1];  // last committed value
    reg     g_sat   [0:1];  // sticky batch saturation

    integer e_ch  [0:MAXC-1];
    integer e_val [0:MAXC-1];
    reg     e_sat [0:MAXC-1];
    integer e_head, e_tail; // [e_head, e_tail)
    integer out_count;

    integer errors;
    integer cyc;
    always @(posedge clk) cyc <= cyc + 1;

    //--------------------------------------------------------------------------
    // Misc TB bookkeeping
    //--------------------------------------------------------------------------
    reg        stall_pulse;  // one-cycle event from acceptance block
    reg [3:0]  cp_req;       // checkpoint code for the delayed checker
    reg        saw_commit_block;
    reg        saw_out_stall;
    integer    bp_commit_cycles;
    integer    out_stall_cycles;
    integer    last_acc_time;
    integer    stress_mode;
    integer    n_cmd;
    integer    seed;

    // pending per-sample register-state check
    reg        chk_smp_v;
    reg        chk_smp_ch;
    reg [15:0] chk_smp_exp;

    function integer sat_clamp;
        input integer t;
        begin
            if (t > 32767)
                sat_clamp = 32767;
            else if (t < -32768)
                sat_clamp = -32768;
            else
                sat_clamp = t;
        end
    endfunction

    //--------------------------------------------------------------------------
    // Script builder helpers
    //--------------------------------------------------------------------------
    task add_sample;
        input        ch;
        input [15:0] d;
        input [3:0]  ph;
        input [3:0]  cp;
        input [2:0]  ev;
        begin
            q_cmd[cmd_n] = CMD_SAMPLE;
            q_ch[cmd_n]  = ch;
            q_dat[cmd_n] = d;
            q_ph[cmd_n]  = ph;
            q_cp[cmd_n]  = cp;
            q_ev[cmd_n]  = ev;
            cmd_n = cmd_n + 1;
        end
    endtask

    task add_commit;
        input        ch;
        input [3:0]  ph;
        input [3:0]  cp;
        input [2:0]  ev;
        begin
            q_cmd[cmd_n] = CMD_COMMIT;
            q_ch[cmd_n]  = ch;
            q_dat[cmd_n] = 16'd0;
            q_ph[cmd_n]  = ph;
            q_cp[cmd_n]  = cp;
            q_ev[cmd_n]  = ev;
            cmd_n = cmd_n + 1;
        end
    endtask

    task add_cancel;
        input        ch;
        input [3:0]  ph;
        input [3:0]  cp;
        input [2:0]  ev;
        begin
            q_cmd[cmd_n] = CMD_CANCEL;
            q_ch[cmd_n]  = ch;
            q_dat[cmd_n] = 16'd0;
            q_ph[cmd_n]  = ph;
            q_cp[cmd_n]  = cp;
            q_ev[cmd_n]  = ev;
            cmd_n = cmd_n + 1;
        end
    endtask

    //--------------------------------------------------------------------------
    // Directed scenario — exact golden values are listed in the README and
    // checked by the scoreboard; this script is the waveform scenario.
    //--------------------------------------------------------------------------
    task build_directed;
        begin
            cmd_n = 0;
            // ---- P1: interleaved samples, both channels open ----
            add_sample(1'b0, 16'd100,  PH_P1, CP_NONE,         EV_NONE); // ch0 100
            add_sample(1'b1, 16'd50,  PH_P1, CP_NONE,         EV_NONE); // ch1  50
            add_sample(1'b0, 16'd200, PH_P1, CP_NONE,         EV_NONE); // ch0 300
            add_sample(1'b1, 16'd70,  PH_P1, CP_BOTH_OPEN,    EV_NONE); // ch1 120
            add_commit (1'b0,        PH_P1, CP_NONE,         EV_NONE); // R_A {0,300,0}

            // ---- P2: ch0 saturates on the positive rail then cancels ----
            add_sample(1'b0, 16'h7FFF, PH_P2, CP_NONE,          EV_NONE); // 300+32767 -> sat 32767
            add_sample(1'b0, 16'd1000, PH_P2, CP_CH0_SAT,       EV_NONE); // stays railed, sat sticky
            add_cancel (1'b0,          PH_P2, CP_CH0_RESTORED,   EV_NONE); // restore ch0 -> 300

            // ---- P3: ch1 continuous batches; stall the output first ----
            add_sample(1'b1, 16'd10,   PH_P3, CP_NONE, EV_STALL); // ch1 120+10=130, arm stall
            add_sample(1'b1, 16'd20,   PH_P3, CP_NONE, EV_NONE);  // 150
            add_commit (1'b1,          PH_P3, CP_NONE, EV_NONE);  // R_B {1,150,0}  -> q0 blocked
            add_sample(1'b1, -16'd5,   PH_P3, CP_NONE, EV_NONE);  // 145
            add_commit (1'b1,          PH_P3, CP_NONE, EV_NONE);  // R_C {1,145,0}  -> q1 full
            add_sample(1'b1, 16'h7FFF, PH_P3, CP_NONE, EV_NONE);   // 145+32767 -> sat +32767
            add_commit (1'b1,          PH_P3, CP_NONE, EV_NONE);   // R_D {1,32767,1} blocked on s_ready

            // ---- P4: recovery; ch1 finishes with negative-rail saturation ----
            add_sample(1'b1, 16'h8000, PH_P4, CP_NONE, EV_NONE);  // 32767-32768 = -1
            add_sample(1'b1, 16'h8000, PH_P4, CP_NONE, EV_NONE);  // -1-32768 -> sat -32768
            add_commit (1'b1,          PH_P4, CP_NONE, EV_NONE);  // R_E {1,-32768,1}
        end
    endtask

    //--------------------------------------------------------------------------
    // Random stress script with an independent integer golden model updated
    // by the acceptance block exactly as for the directed run.
    //--------------------------------------------------------------------------
    task build_random;
        integer i;
        integer r;
        reg [15:0] dv;
        begin
            cmd_n = 0;
            if (!$value$plusargs("N=%d", n_cmd)) n_cmd = 2000;
            if (!$value$plusargs("SEED=%d", seed)) seed = 12345;
            for (i = 0; i < n_cmd; i = i + 1) begin
                r = $random(seed) & 32'h0000_FFFF;
                q_ch[cmd_n] = r[0];
                // ~70% samples, ~15% commit, ~15% cancel
                if ((r & 16'h000F) < 11) begin
                    // biased boundary-heavy data
                    case ($random(seed) & 7)
                        3'd0: dv = 16'h7FFF;
                        3'd1: dv = 16'h8000;
                        3'd2: dv = 16'h0001;
                        3'd3: dv = 16'hFFFF;
                        3'd4: dv = 16'h7FFE;
                        3'd5: dv = 16'h8001;
                        default: dv = $random(seed) & 16'hFFFF;
                    endcase
                    q_cmd[cmd_n] = CMD_SAMPLE;
                    q_dat[cmd_n] = dv;
                end else if ((r & 16'h000F) < 15) begin
                    q_cmd[cmd_n] = CMD_COMMIT;
                    q_dat[cmd_n] = 16'd0;
                end else begin
                    q_cmd[cmd_n] = CMD_CANCEL;
                    q_dat[cmd_n] = 16'd0;
                end
                q_ph[cmd_n] = PH_DONE;
                q_cp[cmd_n] = CP_NONE;
                q_ev[cmd_n] = EV_NONE;
                cmd_n = cmd_n + 1;
            end
        end
    endtask

    //--------------------------------------------------------------------------
    // Shared-entry driver: update on negedge so driven values are stable
    // well before each posedge handshake.  One script command per cycle.
    //--------------------------------------------------------------------------
    always @(negedge clk) begin
        if (rst) begin
            s_valid <= 1'b0;
            s_cmd   <= CMD_SAMPLE;
            s_ch    <= 1'b0;
            s_data  <= 16'd0;
        end else if (drv_active && (drv_idx < cmd_n)) begin
            s_valid <= 1'b1;
            s_cmd   <= q_cmd[drv_idx];
            s_ch    <= q_ch[drv_idx];
            s_data  <= q_dat[drv_idx];
            phase   <= q_ph[drv_idx];
        end else begin
            s_valid <= 1'b0;
        end
    end

    //--------------------------------------------------------------------------
    // Output ready policy:
    //   directed : long deterministic stall after EV_STALL, then stay ready
    //   stress   : random ready with occasional long stall bursts
    //--------------------------------------------------------------------------
    localparam R_RDY   = 1'b0;
    localparam R_STALL = 1'b1;
    reg       rstate;
    reg [5:0] rcnt;
    reg [4:0] stall_left;

    always @(posedge clk) begin
        if (rst) begin
            m_ready     <= 1'b1;
            rstate      <= R_RDY;
            rcnt        <= 6'd0;
            stall_left  <= 5'd0;
        end else if (stress_mode) begin
            if (stall_left > 5'd0) begin
                m_ready    <= 1'b0;
                stall_left <= stall_left - 1'b1;
            end else begin
                m_ready <= (($random & 3) != 0);   // ~75% ready
                if (($random & 7) == 3'd0)
                    stall_left <= 5'd5 + ($random & 5'd15); // 5..20 cycle block
            end
        end else begin
            case (rstate)
                R_RDY: begin
                    m_ready <= 1'b1;
                    if (stall_pulse) begin
                        rstate <= R_STALL;
                        rcnt   <= 6'd30;
                    end
                end
                R_STALL: begin
                    m_ready <= 1'b0;
                    if (rcnt == 6'd0) begin
                        rstate <= R_RDY;
                        m_ready <= 1'b1;
                    end else begin
                        rcnt <= rcnt - 6'd1;
                    end
                end
                default: begin
                    rstate <= R_RDY;
                    m_ready <= 1'b1;
                end
            endcase
        end
    end

    //--------------------------------------------------------------------------
    // Acceptance bookkeeping + golden model update (once per handshake)
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        stall_pulse <= 1'b0;

        if (rst) begin
            drv_idx <= 0;
        end else if (s_valid && s_ready) begin
            // Throughput check: adjacent SAMPLE script commands must be
            // accepted exactly one clock (10 ns) apart.
            if ((q_cmd[drv_idx] == CMD_SAMPLE) && (drv_idx > 0) &&
                (q_cmd[drv_idx-1] == CMD_SAMPLE) && (last_acc_time >= 0)) begin
                if (($time - last_acc_time) != 10) begin
                    errors = errors + 1;
                    $display("ERROR [throughput] sample accepted %0t ns after previous (expected 10)",
                             $time - last_acc_time);
                end
            end
            last_acc_time = $time;

            case (q_cmd[drv_idx])
                CMD_SAMPLE: begin
                    begin : golden_sample
                        integer ch;
                        integer t;
                        integer ev;
                        integer ct;
                        ch = q_ch[drv_idx];
                        t  = g_acc[ch] + $signed(q_dat[drv_idx]);
                        ev = ((t > 32767) || (t < -32768)) ? 1 : 0;
                        ct = sat_clamp(t);

                        // Cross-check the RTL combinational saturating adder
                        // against the independent integer reference.
                        if (dut.next_acc !== ct[15:0]) begin
                            errors = errors + 1;
                            $display("ERROR [sat_add] next_acc mismatch ch=%0d a=%0d b=%0d rtl=%h ref=%h @%0t",
                                     ch, $signed(dut.acc[ch]), $signed(q_dat[drv_idx]),
                                     dut.next_acc, ct[15:0], $time);
                        end
                        if (dut.add_sat !== ev[0]) begin
                            errors = errors + 1;
                            $display("ERROR [sat_add] sat flag mismatch ch=%0d a=%0d b=%0d rtl=%b ref=%b @%0t",
                                     ch, $signed(dut.acc[ch]), $signed(q_dat[drv_idx]),
                                     dut.add_sat, ev, $time);
                        end

                        g_acc[ch]  = ct;
                        g_sat[ch]  = g_sat[ch] | (ev !== 0);

                        // Deferred register-state check (after NBA settle).
                        chk_smp_v   = 1'b1;
                        chk_smp_ch  = ch[0];
                        chk_smp_exp = ct[15:0];
                    end
                    $display("ACC  @%0t idx=%0d SAMPLE ch=%0d data=%0d (%h) -> acc%0d=%0d sat=%b",
                             $time, drv_idx, q_ch[drv_idx],
                             $signed(q_dat[drv_idx]), q_dat[drv_idx],
                             q_ch[drv_idx], g_acc[q_ch[drv_idx]], g_sat[q_ch[drv_idx]]);
                end

                CMD_COMMIT: begin
                    begin : golden_commit
                        integer ch;
                        ch = q_ch[drv_idx];
                        g_com[ch] = g_acc[ch];
                        e_ch[e_tail]  = ch;
                        e_val[e_tail] = g_acc[ch];
                        e_sat[e_tail] = g_sat[ch];
                        e_tail = e_tail + 1;
                        $display("ACC  @%0t idx=%0d COMMIT ch=%0d result={ch=%0d acc=%0d (%h) sat=%b} queued#%0d",
                                 $time, drv_idx, ch, ch, g_acc[ch], g_acc[ch][15:0],
                                 g_sat[ch], e_tail - 1);
                        g_sat[ch] = 1'b0;
                    end
                end

                CMD_CANCEL: begin
                    begin : golden_cancel
                        integer ch;
                        ch = q_ch[drv_idx];
                        g_acc[ch] = g_com[ch];
                        g_sat[ch] = 1'b0;
                        $display("ACC  @%0t idx=%0d CANCEL ch=%0d -> restored acc%0d=%0d",
                                 $time, drv_idx, ch, ch, g_acc[ch]);
                    end
                end

                default: begin
                    errors = errors + 1;
                    $display("ERROR unknown command %0d at idx=%0d", q_cmd[drv_idx], drv_idx);
                end
            endcase

            if (q_cp[drv_idx] != CP_NONE)
                cp_req = q_cp[drv_idx];

            // Event tag is attached to a script command (here the first P3
            // sample) and arms the directed output-stall FSM.
            if (q_ev[drv_idx] == EV_STALL)
                stall_pulse <= 1'b1;

            drv_idx <= drv_idx + 1;
        end
    end

    //--------------------------------------------------------------------------
    // Deferred checks: sample register state + directed checkpoints.
    // Runs 1 ns after each posedge so DUT nonblocking updates have settled.
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        #1;
        if (chk_smp_v) begin
            if (dut.acc[chk_smp_ch] !== chk_smp_exp) begin
                errors = errors + 1;
                $display("ERROR [state] dut.acc[%0d]=%h expected %h @%0t",
                         chk_smp_ch, dut.acc[chk_smp_ch], chk_smp_exp, $time);
            end
            if (dut.sat_seen[chk_smp_ch] !== g_sat[chk_smp_ch]) begin
                errors = errors + 1;
                $display("ERROR [state] dut.sat_seen[%0d]=%b expected %b @%0t",
                         chk_smp_ch, dut.sat_seen[chk_smp_ch], g_sat[chk_smp_ch], $time);
            end
            chk_smp_v = 1'b0;
        end

        if (cp_req != CP_NONE) begin
            case (cp_req)
                CP_BOTH_OPEN: begin
                    if (($signed(dut.acc[0]) !== 300) ||
                        ($signed(dut.acc[1]) !== 120) ||
                        ($signed(dut.committed[0]) !== 0) ||
                        ($signed(dut.committed[1]) !== 0) ||
                        (dut.sat_seen[0] !== 1'b0) ||
                        (dut.sat_seen[1] !== 1'b0)) begin
                        errors = errors + 1;
                        $display("CHECKPOINT P1 FAIL: acc0=%0d acc1=%0d com0=%0d com1=%0d sat0=%b sat1=%b",
                                 $signed(dut.acc[0]), $signed(dut.acc[1]),
                                 $signed(dut.committed[0]), $signed(dut.committed[1]),
                                 dut.sat_seen[0], dut.sat_seen[1]);
                    end else begin
                        $display("CHECKPOINT [P1] PASS @%0t: both channels hold open uncommitted batches: acc0=300 acc1=120, committed=(0,0)",
                                 $time);
                    end
                end

                CP_CH0_SAT: begin
                    if (($signed(dut.acc[0]) !== 32767) || (dut.sat_seen[0] !== 1'b1)) begin
                        errors = errors + 1;
                        $display("CHECKPOINT P2-SAT FAIL: acc0=%0d sat_seen0=%b",
                                 $signed(dut.acc[0]), dut.sat_seen[0]);
                    end else begin
                        $display("CHECKPOINT [P2] PASS @%0t: ch0 touched +32767 rail, acc0=32767 sat_seen0=1",
                                 $time);
                    end
                end

                CP_CH0_RESTORED: begin
                    if (($signed(dut.acc[0]) !== 300) ||
                        ($signed(dut.committed[0]) !== 300) ||
                        (dut.sat_seen[0] !== 1'b0) ||
                        ($signed(dut.acc[1]) !== 120) ||
                        (dut.sat_seen[1] !== 1'b0)) begin
                        errors = errors + 1;
                        $display("CHECKPOINT P2-CANCEL FAIL: acc0=%0d com0=%0d sat0=%b acc1=%0d sat1=%b",
                                 $signed(dut.acc[0]), $signed(dut.committed[0]), dut.sat_seen[0],
                                 $signed(dut.acc[1]), dut.sat_seen[1]);
                    end else begin
                        $display("CHECKPOINT [P2] PASS @%0t: ch0 cancel restored acc0=committed0=300; ch1 still open acc1=120",
                                 $time);
                    end
                end

                default: ;
            endcase
            cp_req = CP_NONE;
        end
    end

    //--------------------------------------------------------------------------
    // Output monitor: expected-result comparison + stall stability
    //--------------------------------------------------------------------------
    reg        h_v, h_r;
    reg        h_ch;
    reg [15:0] h_acc;
    reg        h_sat;

    always @(posedge clk) begin
        if (rst) begin
            h_v    <= 1'b0;
            h_r    <= 1'b0;
            h_ch   <= 1'b0;
            h_acc  <= 16'd0;
            h_sat  <= 1'b0;
        end else begin
            // Transfer at this edge (signals sampled in the active region).
            if (m_valid && m_ready) begin
                out_count = out_count + 1;
                if (e_head == e_tail) begin
                    errors = errors + 1;
                    $display("ERROR [output] unexpected result #%0d: ch=%0d acc=%0d sat=%b @%0t",
                             out_count, m_ch, $signed(m_acc), m_sat, $time);
                end else if ((m_ch !== e_ch[e_head]) ||
                             ($signed(m_acc) !== e_val[e_head]) ||
                             (m_sat !== e_sat[e_head])) begin
                    errors = errors + 1;
                    $display("ERROR [output] mismatch #%0d @%0t: got ch=%0d acc=%0d (%h) sat=%b | exp ch=%0d acc=%0d sat=%b",
                             out_count, $time, m_ch, $signed(m_acc), m_acc, m_sat,
                             e_ch[e_head], e_val[e_head], e_sat[e_head]);
                end else begin
                    $display("OUT  #%0d @%0t: ch=%0d acc=%0d (%h) sat=%b  MATCH",
                             out_count, $time, m_ch, $signed(m_acc), m_acc, m_sat);
                end
                e_head = e_head + 1;
            end

            // The cycle whose history is h_* was stalled; the current
            // payload must be identical (result held while blocked).
            if (h_v && !h_r) begin
                if ((m_ch !== h_ch) || (m_acc !== h_acc) || (m_sat !== h_sat)) begin
                    errors = errors + 1;
                    $display("ERROR [stall] output payload changed while blocked @%0t: was ch=%0d acc=%0d sat=%b -> ch=%0d acc=%0d sat=%b",
                             $time, h_ch, $signed(h_acc), h_sat,
                             m_ch, $signed(m_acc), m_sat);
                end
            end

            h_v   <= m_valid;
            h_r   <= m_ready;
            h_ch  <= m_ch;
            h_acc <= m_acc;
            h_sat <= m_sat;
        end
    end

    //--------------------------------------------------------------------------
    // Backpressure / stall observers for the waveform narrative
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            saw_commit_block <= 1'b0;
            saw_out_stall    <= 1'b0;
            bp_commit_cycles <= 0;
            out_stall_cycles <= 0;
        end else begin
            if (s_valid && !s_ready && (s_cmd == CMD_COMMIT)) begin
                bp_commit_cycles = bp_commit_cycles + 1;
                if (!saw_commit_block) begin
                    saw_commit_block <= 1'b1;
                    $display("[P3] @%0t INPUT BACKPRESSURE: COMMIT held because result buffer is full (q0_v=%b q1_v=%b, m_ready=%b)",
                             $time, dut.q0_v, dut.q1_v, m_ready);
                end
            end
            if (m_valid && !m_ready) begin
                out_stall_cycles = out_stall_cycles + 1;
                if (!saw_out_stall) begin
                    saw_out_stall <= 1'b1;
                    $display("[P3] @%0t OUTPUT STALL: result ch=%0d acc=%0d sat=%b held on m_*",
                             $time, m_ch, $signed(m_acc), m_sat);
                end
            end
        end
    end

    //--------------------------------------------------------------------------
    // Watchdog
    //--------------------------------------------------------------------------
    initial begin
        #2_000_000;
        $display("ERROR [watchdog] simulation timeout");
        errors = errors + 1;
        $display("TEST_RESULT FAIL (watchdog)");
        $finish;
    end

    //--------------------------------------------------------------------------
    // Main sequence
    //--------------------------------------------------------------------------
    initial begin
        // state init
        rst           = 1'b1;
        s_valid       = 1'b0;
        s_ch          = 1'b0;
        s_data        = 16'd0;
        s_cmd         = CMD_SAMPLE;
        m_ready       = 1'b1;
        errors        = 0;
        cyc           = 0;
        cmd_n         = 0;
        drv_idx       = 0;
        drv_active    = 1'b0;
        phase         = PH_INIT;
        e_head        = 0;
        e_tail        = 0;
        out_count     = 0;
        g_acc[0]      = 0; g_acc[1] = 0;
        g_com[0]      = 0; g_com[1] = 0;
        g_sat[0]      = 1'b0; g_sat[1] = 1'b0;
        stall_pulse   = 1'b0;
        cp_req        = CP_NONE;
        saw_commit_block = 1'b0;
        saw_out_stall    = 1'b0;
        bp_commit_cycles = 0;
        out_stall_cycles = 0;
        last_acc_time = -1;
        chk_smp_v     = 1'b0;
        stress_mode   = $test$plusargs("STRESS") ? 1 : 0;
        n_cmd         = 2000;
        seed          = 12345;

        if ($test$plusargs("DUMP")) begin
            $dumpfile("waves/directed.vcd");
            $dumpvars(0, tb_two_ch_sat_acc);
        end

        if (stress_mode)
            build_random;
        else
            build_directed;

        $display("TB start: mode=%0s commands=%0d", stress_mode ? "STRESS" : "DIRECTED", cmd_n);

        // synchronous-ish reset released at a negedge (clean relative to edges)
        repeat (6) @(negedge clk);
        rst = 1'b0;
        repeat (2) @(negedge clk);

        phase      = PH_P1;
        drv_active = 1'b1;

        // Wait for every script command to be accepted ...
        wait (drv_idx == cmd_n);
        // ... and every expected result to be popped by the monitor.
        wait (e_head == e_tail);

        // Guard window: no extra/duplicate outputs may appear after drain.
        repeat (40) @(posedge clk);

        phase = PH_DONE;
        repeat (2) @(posedge clk);

        // Final structural / count checks
        if (m_valid !== 1'b0) begin
            errors = errors + 1;
            $display("ERROR [final] m_valid still asserted after drain");
        end
        if (out_count != e_tail) begin
            errors = errors + 1;
            $display("ERROR [final] output count %0d != commit count %0d (possible duplicate/missing)",
                     out_count, e_tail);
        end
        if (!stress_mode) begin
            if (!saw_out_stall) begin
                errors = errors + 1;
                $display("ERROR [scenario] required output-stall window was never observed");
            end
            if (!saw_commit_block) begin
                errors = errors + 1;
                $display("ERROR [scenario] required COMMIT backpressure (buffer full) was never observed");
            end
            if (out_count != 5) begin
                errors = errors + 1;
                $display("ERROR [scenario] expected exactly 5 directed outputs, got %0d", out_count);
            end
        end else begin
            $display("STRESS stats: commands=%0d outputs=%0d commit-hold cycles=%0d output-stall cycles=%0d",
                     cmd_n, out_count, bp_commit_cycles, out_stall_cycles);
        end

        if (errors == 0) begin
            $display("==================================================");
            $display("TEST_RESULT PASS: %0d commands, %0d results checked, 0 errors", cmd_n, out_count);
            $display("==================================================");
        end else begin
            $display("==================================================");
            $display("TEST_RESULT FAIL: %0d errors", errors);
            $display("==================================================");
        end
        $finish;
    end

endmodule
