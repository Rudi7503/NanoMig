// ====================================================================
//
//  sprite_engine_decoder.v
//  NanoMig Sprite Engine HAM25 Accumulator Stage (Rev 5.0)
//
//  Universal 25-bit Pixel Interface (all format unpacking & palette
//  lookups happen upstream in the Unpacker):
//    - ham25[24] == 1 : Direct 24-bit RGB load ({R[7:0], G[7:0], B[7:0]})
//                       Used for CLUT0..8, HAM anchors, RGB565, ARGB32
//    - ham25[24] == 0 : 3 x 8-bit signed RGB deltas ({dr, dg, db})
//                       Added to acc_r/g/b with [0..255] saturation
//    - in_alpha / in_opaque pass through in parallel (1 cycle)
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_engine_decoder (
    input  wire        clk,
    input  wire        rst_n,

    // Control & HAM25 Input
    input  wire        in_valid,
    input  wire        clr_acc,
    input  wire [24:0] ham25,
    input  wire [7:0]  in_alpha,
    input  wire        in_opaque,

    // Decoded pixel output
    output reg         out_valid,
    output reg  [7:0]  out_r,
    output reg  [7:0]  out_g,
    output reg  [7:0]  out_b,
    output reg  [7:0]  out_alpha,
    output reg         out_opaque
);

    reg [7:0] acc_r;
    reg [7:0] acc_g;
    reg [7:0] acc_b;

    function [7:0] clamp_add;
        input [7:0]        cur;
        input signed [7:0] delta;
        reg   signed [9:0] sum;
        begin
            sum = $signed({2'b00, cur}) + $signed({{2{delta[7]}}, delta});
            if (sum < 10'sd0)
                clamp_add = 8'h00;
            else if (sum > 10'sd255)
                clamp_add = 8'hFF;
            else
                clamp_add = sum[7:0];
        end
    endfunction

    wire [7:0] next_r = ham25[24] ? ham25[23:16] : clamp_add(acc_r, $signed(ham25[23:16]));
    wire [7:0] next_g = ham25[24] ? ham25[15:8]  : clamp_add(acc_g, $signed(ham25[15:8]));
    wire [7:0] next_b = ham25[24] ? ham25[7:0]   : clamp_add(acc_b, $signed(ham25[7:0]));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_r      <= 8'd0;
            acc_g      <= 8'd0;
            acc_b      <= 8'd0;
            out_valid  <= 1'b0;
            out_r      <= 8'd0;
            out_g      <= 8'd0;
            out_b      <= 8'd0;
            out_alpha  <= 8'd0;
            out_opaque <= 1'b0;
        end else if (clr_acc) begin
            acc_r      <= 8'd0;
            acc_g      <= 8'd0;
            acc_b      <= 8'd0;
            out_valid  <= 1'b0;
            out_opaque <= 1'b0;
        end else if (in_valid) begin
            acc_r      <= next_r;
            acc_g      <= next_g;
            acc_b      <= next_b;
            out_valid  <= 1'b1;
            out_r      <= next_r;
            out_g      <= next_g;
            out_b      <= next_b;
            out_alpha  <= in_alpha;
            out_opaque <= in_opaque;
        end else begin
            out_valid  <= 1'b0;
        end
    end

endmodule
