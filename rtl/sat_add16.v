//==============================================================================
// sat_add16.v
//
// 16-bit signed saturating adder.
//
//   y    = saturate(a + b) into the signed 16-bit range [-32768, +32767]
//   sat  = 1 when the mathematical sum was outside that range (a saturation
//          event occurred on this addition)
//
// Implementation uses only a 16-bit adder plus the standard two's-complement
// signed-overflow detection; there is no multiplier and no latch.
//
//   positive overflow: a[15]=0, b[15]=0, wrapped sum[15]=1
//   negative overflow: a[15]=1, b[15]=1, wrapped sum[15]=0
//==============================================================================
`timescale 1ns/1ps

module sat_add16 (
    input  wire [15:0] a,
    input  wire [15:0] b,
    output wire [15:0] y,
    output wire        sat
);

    wire [15:0] sum = a + b;  // wrapped 16-bit two's-complement sum

    wire pos_ov = (~a[15]) & (~b[15]) & ( sum[15]);
    wire neg_ov = ( a[15]) & ( b[15]) & (~sum[15]);

    assign sat = pos_ov | neg_ov;

    assign y    = pos_ov ? 16'h7FFF :   // +32767
                  neg_ov ? 16'h8000 :   // -32768
                           sum;

endmodule
