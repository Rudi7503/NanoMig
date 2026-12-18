// ====================================================================
//
//  sprite_engine_decoder.v
//  NanoMig Sprite Engine HAM25 Accumulator Stage (Rev 5.0)
//
//  Universal 31-bit Pixel Interface (all format unpacking & palette
//  lookups happen upstream in the Unpacker):
//    - ham31[30] == 1 : Direct 24-bit RGB load ({R[7:0], G[7:0], B[7:0]} in [23:0])
//                       Used for CLUT0..8, HAM anchors, RGB565, ARGB32
//    - ham31[30] == 0 : 3 x 10-bit signed RGB deltas ({dr[9:0], dg[9:0], db[9:0]})
//                       Added to acc_r/g/b with [0..255] saturation
//    - in_alpha / in_opaque pass through in parallel (1 cycle)
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_engine_decoder (
    input  wire        clk,
    input  wire        rst_n,

    // Control & HAM31 Input
    input  wire        in_valid,
    input  wire        clr_acc,
    input  wire [30:0] ham31,
    input  wire [7:0]  in_alpha,
    input  wire        in_opaque,
    input  wire [1:0]  in_alpha_mode, // 00=pass 8b, 01=2b, 10=3b, 11=4b HAM-Alpha
    input  wire [3:0]  in_alpha_raw,  // MSB-aligned raw alpha bits (2/3/4b)
    input  wire [7:0]  global_alpha,  // Global alpha (+$0D) for premultiplication
    input  wire        use_global_mul,// 1 for ARGB32 / HAM-Alpha (scales pixel alpha by global_alpha),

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
        input signed [9:0] delta;
        reg   signed [9:0] sum;
        begin
            sum = $signed({2'b00, cur}) + delta;
            if (sum < 10'sd0)
                clamp_add = 8'h00;
            else if (sum > 10'sd255)
                clamp_add = 8'hFF;
            else
                clamp_add = sum[7:0];
        end
    endfunction

    wire [7:0] next_r = ham31[30] ? ham31[23:16] : clamp_add(acc_r, $signed(ham31[29:20]));
    wire [7:0] next_g = ham31[30] ? ham31[15:8]  : clamp_add(acc_g, $signed(ham31[19:10]));
    wire [7:0] next_b = ham31[30] ? ham31[7:0]   : clamp_add(acc_b, $signed(ham31[9:0]));

    reg [7:0] eff_alpha;
    reg       eff_opaque;
    always @(*) begin
        case (in_alpha_mode)
            2'b01: begin // 2-bit alpha (0, 85, 170, 255)
                eff_alpha  = {4{in_alpha_raw[3:2]}};
                eff_opaque = (in_alpha_raw[3:2] != 2'd0);
            end
            2'b10: begin // 3-bit alpha (0, 36, 73, 109, 146, 182, 219, 255)
                eff_alpha  = {in_alpha_raw[3:1], in_alpha_raw[3:1], in_alpha_raw[3:2]};
                eff_opaque = (in_alpha_raw[3:1] != 3'd0);
            end
            2'b11: begin // 4-bit alpha (0, 17, 34, ..., 255)
                eff_alpha  = {in_alpha_raw, in_alpha_raw};
                eff_opaque = (in_alpha_raw != 4'd0);
            end
            default: begin // 00: Pass-through
                eff_alpha  = in_alpha;
                eff_opaque = in_opaque;
            end
        endcase
    end

    wire [16:0] mul_alpha_w = ({9'd0, global_alpha} + 17'd1) * {9'd0, eff_alpha};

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
            out_alpha  <= use_global_mul ? mul_alpha_w[15:8] : eff_alpha;
            out_opaque <= eff_opaque;
        end else begin
            out_valid  <= 1'b0;
        end
    end

endmodule
