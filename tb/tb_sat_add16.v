//==============================================================================
// tb_sat_add16.v
//
// Exhaustive-ish verification of rtl/sat_add16 against an independent
// 32-bit integer reference:
//   Stage A: every 16-bit value of `a` (65536) crossed with a curated set
//            of boundary/neighbor/extreme values of `b` (sign rails,
//            +/-1/2, rail neighbors, mid-scale).
//   Stage B: 400,000 deterministic pseudo-random pairs (seeded).
//
// The DUT is combinational; inputs are driven and sampled after #1 so the
// continuous assignments have settled (no zero-delay stale reads).
//==============================================================================
`timescale 1ns/1ps

module tb_sat_add16;

    reg  [15:0] a;
    reg  [15:0] b;
    wire [15:0] y;
    wire        sat;

    sat_add16 dut (.a(a), .b(b), .y(y), .sat(sat));

    integer errors;
    integer i, j, k;
    integer t;
    reg     exp_sat;
    reg [15:0] exp_y;
    integer seed;

    // Curated b vector: boundaries and their immediate neighbours plus a
    // few mid-scale values.
    reg [15:0] bvec [0:31];
    integer    nb;

    task check_vector;
        input [15:0] aa;
        input [15:0] bb;
        begin
            a = aa;
            b = bb;
            #1;
            t = $signed(aa) + $signed(bb);
            if (t > 32767) begin
                exp_sat = 1'b1;
                exp_y   = 16'h7FFF;
            end else if (t < -32768) begin
                exp_sat = 1'b1;
                exp_y   = 16'h8000;
            end else begin
                exp_sat = 1'b0;
                exp_y   = t[15:0];
            end
            if ((sat !== exp_sat) || (y !== exp_y)) begin
                errors = errors + 1;
                if (errors <= 20)
                    $display("MISMATCH a=%h (%0d) b=%h (%0d): rtl y=%h sat=%b | exp y=%h sat=%b (sum=%0d)",
                             aa, $signed(aa), bb, $signed(bb), y, sat, exp_y, exp_sat, t);
            end
        end
    endtask

    initial begin
        errors = 0;
        nb = 0;
        bvec[nb] = 16'h0000; nb = nb + 1; //   0
        bvec[nb] = 16'h0001; nb = nb + 1; //  +1
        bvec[nb] = 16'h0002; nb = nb + 1; //  +2
        bvec[nb] = 16'h007F; nb = nb + 1; // +127
        bvec[nb] = 16'h0080; nb = nb + 1; // +128
        bvec[nb] = 16'h4000; nb = nb + 1; // +16384
        bvec[nb] = 16'h7FFE; nb = nb + 1; // +32766
        bvec[nb] = 16'h7FFF; nb = nb + 1; // +32767
        bvec[nb] = 16'h8000; nb = nb + 1; // -32768
        bvec[nb] = 16'h8001; nb = nb + 1; // -32767
        bvec[nb] = 16'h8002; nb = nb + 1; // -32766
        bvec[nb] = 16'hC000; nb = nb + 1; // -16384
        bvec[nb] = 16'hFF80; nb = nb + 1; // -128
        bvec[nb] = 16'hFF7F; nb = nb + 1; // -129
        bvec[nb] = 16'hFFFE; nb = nb + 1; //  -2
        bvec[nb] = 16'hFFFF; nb = nb + 1; //  -1

        // Stage A: exhaustive a across all 65536 values x boundary b set.
        for (i = 0; i < 65536; i = i + 1) begin
            for (j = 0; j < nb; j = j + 1) begin
                check_vector(i[15:0], bvec[j]);
            end
        end
        $display("sat_add16 stage A done: %0d vectors, errors=%0d", 65536*nb, errors);

        // Stage B: deterministic random pairs.
        seed = 987654321;
        for (k = 0; k < 400000; k = k + 1) begin
            check_vector($random(seed) & 16'hFFFF, $random(seed) & 16'hFFFF);
        end
        $display("sat_add16 stage B done: 400000 random vectors, total errors=%0d", errors);

        if (errors == 0)
            $display("TEST_RESULT PASS tb_sat_add16: all saturation vectors match integer reference");
        else
            $display("TEST_RESULT FAIL tb_sat_add16: %0d mismatches", errors);
        $finish;
    end

endmodule
