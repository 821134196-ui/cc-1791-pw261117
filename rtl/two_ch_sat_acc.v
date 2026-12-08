//==============================================================================
// two_ch_sat_acc.v
//
// Two-channel signed-sample saturation accumulator with a shared command
// entry and transactional per-channel batch commit/cancel.
//
// Shared input command stream (single valid/ready entry, one command per
// accepted cycle when s_valid & s_ready):
//
//   s_cmd        2'b00 CMD_SAMPLE : accumulate s_data (signed 16-bit) into
//                                  channel s_ch's open batch with 16-bit
//                                  signed saturation; sticky sat flag set if
//                                  this addition touches either rail.
//                2'b01 CMD_COMMIT: close channel s_ch's batch successfully:
//                                  last-committed value becomes the live
//                                  accumulator and a result beat
//                                  {m_ch, m_acc, m_sat} is pushed into the
//                                  2-entry result buffer.
//                2'b10 CMD_CANCEL: discard channel s_ch's open batch: the
//                                  live accumulator is restored to that
//                                  channel's last committed value and the
//                                  batch saturation flag is cleared.  No
//                                  result is produced; the other channel is
//                                  untouched and keeps accumulating.
//
// Result output stream (valid/ready, one beat per successful COMMIT):
//   m_valid/m_ready handshake; m_ch = channel id (0/1), m_acc = committed
//   saturated 16-bit value, m_sat = whether this batch ever touched
//   saturation.  The output head register IS result slot 0, so while
//   m_valid && !m_ready the presented result stays stable.
//
// Result buffer: exactly two storage slots (q0 = output head, q1 = back
// slot).  A COMMIT is accepted only when a slot is free after accounting
// for a pop in the same cycle; once both slots are full and the output is
// blocked, s_ready deasserts for the COMMIT (and hence for the shared
// stream) until space opens.
//
// Throughput: SAMPLE/CANCEL commands are always accepted (1 per cycle);
// COMMIT throughput is limited only by result-buffer space / output drain.
//
// Synthesis: clocked registers only (no latches), one 16-bit adder per
// saturating addition (no multiplier).  Verilog-2001.
//==============================================================================
`timescale 1ns/1ps

module two_ch_sat_acc (
    input  wire        clk,
    input  wire        rst,          // synchronous active-high reset

    // ---- shared command entry ----
    input  wire        s_valid,
    output wire        s_ready,
    input  wire        s_ch,         // channel select: 0 or 1
    input  wire [15:0] s_data,       // signed 16-bit sample (CMD_SAMPLE)
    input  wire [1:0]  s_cmd,        // see CMD_* localparams

    // ---- committed result output ----
    output wire        m_valid,
    input  wire        m_ready,
    output wire        m_ch,
    output wire [15:0] m_acc,        // signed 16-bit committed accumulator
    output wire        m_sat         // batch ever touched saturation
);

    localparam [1:0] CMD_SAMPLE = 2'b00;
    localparam [1:0] CMD_COMMIT = 2'b01;
    localparam [1:0] CMD_CANCEL = 2'b10;

    //--------------------------------------------------------------------------
    // Per-channel transactional state.
    //   acc[i]       : live accumulator for the currently open batch
    //                  (starts from / returns to committed[i])
    //   committed[i] : value of the last successful COMMIT (reset 0)
    //   sat_seen[i]  : sticky "this batch touched saturation" flag
    //--------------------------------------------------------------------------
    reg signed [15:0] acc       [0:1];
    reg signed [15:0] committed [0:1];
    reg               sat_seen  [0:1];

    //--------------------------------------------------------------------------
    // Exactly two result-buffer slots.  q0 drives the output directly.
    //--------------------------------------------------------------------------
    reg        q0_v;
    reg        q0_ch;
    reg [15:0] q0_acc;
    reg        q0_sat;

    reg        q1_v;
    reg        q1_ch;
    reg [15:0] q1_acc;
    reg        q1_sat;

    //--------------------------------------------------------------------------
    // Output / buffer handshake
    //--------------------------------------------------------------------------
    wire pop = m_valid & m_ready;

    assign m_valid = q0_v;
    assign m_ch    = q0_ch;
    assign m_acc   = q0_acc;
    assign m_sat   = q0_sat;

    //--------------------------------------------------------------------------
    // Saturating addition for the addressed channel's live accumulator.
    // One shared adder: only one command is accepted per cycle.
    //--------------------------------------------------------------------------
    wire [15:0] next_acc;
    wire        add_sat;

    sat_add16 u_sat_add (
        .a   (acc[s_ch]),
        .b   (s_data),
        .y   (next_acc),
        .sat (add_sat)
    );

    // COMMIT room: a push this cycle fits if the head is consumed this
    // cycle (pop) or at least one of the two slots is currently empty.
    wire commit_room = pop || !(q0_v && q1_v);

    // Samples and cancels never need result space.  Reset gates the entry.
    assign s_ready = rst          ? 1'b0 :
                     (s_cmd == CMD_COMMIT) ? commit_room : 1'b1;

    wire fire = s_valid & s_ready;
    wire push = fire & (s_cmd == CMD_COMMIT);

    //--------------------------------------------------------------------------
    // Sequential state + buffer update
    //--------------------------------------------------------------------------
    integer i;

    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < 2; i = i + 1) begin
                acc[i]       <= 16'sd0;
                committed[i] <= 16'sd0;
                sat_seen[i]  <= 1'b0;
            end
            q0_v   <= 1'b0; q1_v   <= 1'b0;
            q0_ch  <= 1'b0; q1_ch  <= 1'b0;
            q0_acc <= 16'd0; q1_acc <= 16'd0;
            q0_sat <= 1'b0; q1_sat <= 1'b0;
        end else begin

            //--------------------------------------------------------------
            // Per-channel batch state
            //--------------------------------------------------------------
            if (fire) begin
                case (s_cmd)
                    CMD_SAMPLE: begin
                        acc[s_ch]      <= next_acc;
                        sat_seen[s_ch] <= sat_seen[s_ch] | add_sat;
                    end

                    CMD_COMMIT: begin
                        // Publish current total as the channel's committed
                        // value; the open batch restarts from that value and
                        // the saturation sticky flag is reported/cleared via
                        // the pushed result payload (captured below from the
                        // pre-edge registers).
                        committed[s_ch] <= acc[s_ch];
                        sat_seen[s_ch]  <= 1'b0;
                    end

                    CMD_CANCEL: begin
                        // Roll the live accumulator back to the last
                        // committed value and start a clean new batch.
                        acc[s_ch]      <= committed[s_ch];
                        sat_seen[s_ch] <= 1'b0;
                    end

                    default: begin
                        // unknown command: hold state
                    end
                endcase
            end

            //--------------------------------------------------------------
            // 2-entry result buffer (FIFO with fall-through head)
            //--------------------------------------------------------------
            if (push) begin
                if (pop) begin
                    if (q1_v) begin
                        // Pop head q0, move q1 into q0, store the new
                        // result in q1: occupancy stays at two.
                        q0_v   <= 1'b1;
                        q0_ch  <= q1_ch;
                        q0_acc <= q1_acc;
                        q0_sat <= q1_sat;

                        q1_v   <= 1'b1;
                        q1_ch  <= s_ch;
                        q1_acc <= acc[s_ch];
                        q1_sat <= sat_seen[s_ch];
                    end else begin
                        // Only the head existed and is consumed; the new
                        // commit becomes the new head.
                        q0_v   <= 1'b1;
                        q0_ch  <= s_ch;
                        q0_acc <= acc[s_ch];
                        q0_sat <= sat_seen[s_ch];
                        q1_v   <= 1'b0;
                    end
                end else begin
                    if (!q0_v) begin
                        // buffer empty -> head slot
                        q0_v   <= 1'b1;
                        q0_ch  <= s_ch;
                        q0_acc <= acc[s_ch];
                        q0_sat <= sat_seen[s_ch];
                    end else if (!q1_v) begin
                        // head occupied -> back slot
                        q1_v   <= 1'b1;
                        q1_ch  <= s_ch;
                        q1_acc <= acc[s_ch];
                        q1_sat <= sat_seen[s_ch];
                    end else begin
                        // Both slots full with no pop: commit_room is low,
                        // so push cannot be asserted (defensive hold).
                    end
                end
            end else if (pop) begin
                if (q1_v) begin
                    // Consume head; promote back slot.
                    q0_v   <= 1'b1;
                    q0_ch  <= q1_ch;
                    q0_acc <= q1_acc;
                    q0_sat <= q1_sat;
                    q1_v   <= 1'b0;
                end else begin
                    // Consume the only entry.
                    q0_v   <= 1'b0;
                end
            end
            // else: no push and no pop -> all buffer registers hold.
        end
    end

endmodule
