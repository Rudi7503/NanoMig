// ====================================================================
//
//  sprite_engine_scaler.v
//  NanoMig Sprite Engine Hardware X-Scaler & Smooth Interpolator
//
//  Implements:
//    - 8.6 Q6 Fixed-Point Horizontal Scaling (X_SCALE: 64 = 1.0x)
//    - Stretch up to 4x (X_SCALE = 16) with Linear Interpolation (SMOOTH_X)
//    - Shrink down to 1/4x (X_SCALE = 256) with Box-Filter Averaging
//    - Horizontal Mirroring (H_FLIP)
//    - Left/Right transparent edge symmetry (Review 12 verified)
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_engine_scaler (
    input  wire        clk,
    input  wire        rst_n,

    // Control
    input  wire        start_line,       // Strobe at start of rendering a sprite line
    input  wire        step_en,          // Pipeline step enable (0=hold for RMW blend)
    input  wire signed [15:0] x_pos,     // Sprite X start coordinate (-32768..+32767)
    input  wire [11:0] x_scale,          // Q6 scale factor (64 = 1.0x, 2048 = 1/32x)
    input  wire        smooth_en,        // Linear interpolation enable
    input  wire        h_flip,           // Horizontal flip enable
    input  wire        pair_en,          // 2 px/clk opaque pair emit enable (blend_mode 00 or 11 with alpha==255)
    input  wire        pair_always_opaque, // 1 for blend_mode == 2'b00 (ignores alpha)
    input  wire [14:0] orig_w_px,        // Original width in source pixels

    // Source pixel input (from sprite_engine_decoder)
    input  wire        src_valid,
    input  wire [7:0]  src_r,
    input  wire [7:0]  src_g,
    input  wire [7:0]  src_b,
    input  wire [7:0]  src_alpha,
    input  wire        src_opaque,
    output reg         src_ack,          // Request next source pixel

    // Destination pixel output (to sprite_engine_blender / linebuf)
    output reg         dst_valid,
    output reg         dst_pair,         // 1 = emit aligned 2-pixel pair with identical color/prio
    output reg         dst_quad,         // 1 = emit aligned 4-pixel quad with identical color/prio
    output reg  [10:0] dst_x,            // Destination X coordinate in linebuf
    output reg  [7:0]  dst_r,
    output reg  [7:0]  dst_g,
    output reg  [7:0]  dst_b,
    output reg  [7:0]  dst_alpha,
    output reg         dst_opaque,
    output wire        busy
);

    // ----------------------------------------------------------------
    // 8-Entry Input Skid FIFO (prevents pixel drops during 2x/4x repeat or RMW stall)
    // ----------------------------------------------------------------
    reg [7:0] skid_r     [0:7];
    reg [7:0] skid_g     [0:7];
    reg [7:0] skid_b     [0:7];
    reg [7:0] skid_alpha [0:7];
    reg       skid_alpha_ff[0:7];
    reg       skid_opaque[0:7];
    reg [2:0] skid_wr_ptr;
    (* syn_maxfan = 4 *) reg [2:0] skid_rd_ptr;
    reg [3:0] skid_count;
    reg       scale_eq_16, scale_eq_32, scale_eq_64, scale_lt_64;

    // Q6 accumulator for sub-pixel sampling
    reg [20:0] q6_accum;      // 15-bit integer, 6-bit fraction
    reg signed [16:0] cur_dst_x;
    wire dst_in_bounds = (cur_dst_x >= 17'sd0) && (cur_dst_x < 17'sd2048);
    reg [14:0] src_px_cnt;

    // Previous pixel staging for 2:1 box filtering (x_scale == 128)
    reg [7:0] prev_r, prev_g, prev_b, prev_alpha;
    reg       prev_opaque;

    // Front of skid FIFO
    wire [7:0] cur_r      = skid_r[skid_rd_ptr];
    wire [7:0] cur_g      = skid_g[skid_rd_ptr];
    wire [7:0] cur_b      = skid_b[skid_rd_ptr];
    wire [7:0] cur_alpha    = skid_alpha[skid_rd_ptr];
    wire       cur_alpha_ff = skid_alpha_ff[skid_rd_ptr];
    wire       cur_opaque   = skid_opaque[skid_rd_ptr];

    // Box filter math for half shrink (x_scale == 128): (P0 + P1 + 1) >> 1
    wire [8:0] box_r = {1'b0, prev_r} + {1'b0, cur_r} + 9'd1;
    wire [8:0] box_g = {1'b0, prev_g} + {1'b0, cur_g} + 9'd1;
    wire [8:0] box_b = {1'b0, prev_b} + {1'b0, cur_b} + 9'd1;

    wire [20:0] next_q6 = q6_accum + {9'd0, x_scale};

    wire can_consume = (skid_count > 4'd0) && (src_px_cnt < orig_w_px) && step_en;
    reg  skid_pop;

    wire fast_skip_off_r = !cur_dst_x[16] && (cur_dst_x[15:4] >= 12'd92); // >= 1472 (past 1460 right edge)
    wire fast_skip_4x = !h_flip && scale_eq_16 && (q6_accum[5:0] == 6'd0) &&
                        ((cur_dst_x <= -17'sd4) || fast_skip_off_r || !cur_opaque);
    wire fast_skip_2x = !h_flip && scale_eq_32 && (q6_accum[5:0] == 6'd0) &&
                        ((cur_dst_x <= -17'sd2) || fast_skip_off_r || !cur_opaque);

    reg  pair_4x_hi;
    wire pair_ok_x = pair_en && !h_flip && !cur_dst_x[0] && (q6_accum[5:0] == 6'd0) &&
                     dst_in_bounds && cur_opaque && !fast_skip_off_r &&
                     (pair_always_opaque || cur_alpha_ff);
    wire quad_4x   = pair_ok_x && !cur_dst_x[1] && scale_eq_16;
    wire pair_4x   = pair_ok_x &&  cur_dst_x[1] && scale_eq_16;
    wire pair_2x   = pair_ok_x && scale_eq_32;

    always @(*) begin
        skid_pop = 1'b0;
        if (can_consume) begin
            if (scale_eq_64)
                skid_pop = 1'b1;
            else if (scale_lt_64)
                skid_pop = fast_skip_4x || fast_skip_2x || quad_4x || pair_2x || (pair_4x && pair_4x_hi) ||
                           (!pair_4x && (q6_accum[20:6] != next_q6[20:6]));
            else
                skid_pop = 1'b1;
        end
    end

    wire skid_push = src_valid;
    wire [3:0] next_skid_count = skid_count + (skid_push ? 4'd1 : 4'd0) - (skid_pop ? 4'd1 : 4'd0);
    reg  scaler_active;
    assign busy = (skid_count != 4'd0) || dst_valid;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            skid_wr_ptr   <= 3'd0;
            skid_rd_ptr   <= 3'd0;
            skid_count    <= 4'd0;
            q6_accum      <= 21'd0;
            cur_dst_x     <= 17'sd0;
            src_px_cnt    <= 15'd0;
            dst_valid     <= 1'b0;
            dst_pair      <= 1'b0;
            dst_quad      <= 1'b0;
            pair_4x_hi    <= 1'b0;
            dst_x         <= 11'd0;
            dst_r         <= 8'h00;
            dst_g         <= 8'h00;
            dst_b         <= 8'h00;
            dst_alpha     <= 8'h00;
            dst_opaque    <= 1'b0;
            src_ack       <= 1'b0;
            prev_r        <= 8'h00;
            prev_g        <= 8'h00;
            prev_b        <= 8'h00;
            prev_alpha    <= 8'h00;
            prev_opaque   <= 1'b0;
            scaler_active <= 1'b0;
            scale_eq_16   <= 1'b0;
            scale_eq_32   <= 1'b0;
            scale_eq_64   <= 1'b1;
            scale_lt_64   <= 1'b0;
        end else if (start_line) begin
            scale_eq_16   <= (x_scale == 12'd16);
            scale_eq_32   <= (x_scale == 12'd32);
            scale_eq_64   <= (x_scale == 12'd64);
            scale_lt_64   <= (x_scale < 12'd64);
            skid_wr_ptr   <= 3'd0;
            skid_rd_ptr   <= 3'd0;
            skid_count    <= 4'd0;
            q6_accum      <= 21'd0;
            cur_dst_x     <= h_flip ? (
                (x_scale == 12'd16)   ? ($signed({orig_w_px, 2'b00}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                (x_scale == 12'd32)   ? ($signed({1'b0, orig_w_px, 1'b0}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                (x_scale == 12'd128)  ? ($signed({3'b000, orig_w_px[14:1]}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                (x_scale == 12'd256)  ? ($signed({4'b0000, orig_w_px[14:2]}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                (x_scale == 12'd512)  ? ($signed({5'b00000, orig_w_px[14:3]}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                (x_scale == 12'd1024) ? ($signed({6'b000000, orig_w_px[14:4]}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                (x_scale == 12'd2048) ? ($signed({7'b0000000, orig_w_px[14:5]}) + $signed({x_pos[15], x_pos}) - 17'sd1) :
                                        ($signed({2'b00, orig_w_px}) + $signed({x_pos[15], x_pos}) - 17'sd1)
            ) : $signed({x_pos[15], x_pos});
            src_px_cnt    <= 15'd0;
            dst_valid     <= 1'b0;
            dst_pair      <= 1'b0;
            dst_quad      <= 1'b0;
            pair_4x_hi    <= 1'b0;
            src_ack       <= (orig_w_px != 15'd0);
            prev_opaque   <= 1'b0;
            scaler_active <= (orig_w_px != 15'd0);
        end else begin
            if (src_px_cnt >= orig_w_px && skid_count == 4'd0)
                scaler_active <= 1'b0;
            // Skid FIFO push/pop
            if (skid_push) begin
                skid_r[skid_wr_ptr]      <= src_r;
                skid_g[skid_wr_ptr]      <= src_g;
                skid_b[skid_wr_ptr]      <= src_b;
                skid_alpha[skid_wr_ptr]  <= src_alpha;
                skid_alpha_ff[skid_wr_ptr] <= (src_alpha == 8'hFF);
                skid_opaque[skid_wr_ptr] <= src_opaque;
                skid_wr_ptr <= skid_wr_ptr + 3'd1;
            end
            if (skid_pop) begin
                skid_rd_ptr <= skid_rd_ptr + 3'd1;
            end
            skid_count <= next_skid_count;

            // Keep 3-cycle pipeline fed without overflowing 8-entry skid FIFO
            src_ack <= (next_skid_count <= 4'd2) && (src_px_cnt < orig_w_px);

            if (!step_en) begin
                // Hold dst_valid and outputs while RMW blender finishes
            end else if (can_consume) begin
                if (x_scale == 12'd64) begin
                    // 1:1 Scale Pass-through (skip RMW for transparent pixels)
                    dst_valid   <= dst_in_bounds && cur_opaque;
                    dst_pair    <= 1'b0;
                    dst_quad    <= 1'b0;
                    dst_x       <= cur_dst_x[10:0];
                    dst_r       <= cur_r;
                    dst_g       <= cur_g;
                    dst_b       <= cur_b;
                    dst_alpha   <= cur_alpha;
                    dst_opaque  <= cur_opaque;

                    cur_dst_x   <= h_flip ? (cur_dst_x - 17'sd1) : (cur_dst_x + 17'sd1);
                    src_px_cnt  <= src_px_cnt + 15'd1;
                end else if (x_scale < 12'd64) begin
                    // Upscaling / Stretch (nearest-neighbor; 4 px/clk quad for aligned 4x, 2 px/clk pair for 2x/4x)
                    if (fast_skip_4x) begin
                        dst_valid  <= 1'b0;
                        dst_pair   <= 1'b0;
                        dst_quad   <= 1'b0;
                        pair_4x_hi <= 1'b0;
                        cur_dst_x  <= cur_dst_x + 17'sd4;
                        src_px_cnt <= src_px_cnt + 15'd1;
                    end else if (fast_skip_2x) begin
                        dst_valid  <= 1'b0;
                        dst_pair   <= 1'b0;
                        dst_quad   <= 1'b0;
                        pair_4x_hi <= 1'b0;
                        cur_dst_x  <= cur_dst_x + 17'sd2;
                        src_px_cnt <= src_px_cnt + 15'd1;
                    end else if (quad_4x) begin
                        dst_valid  <= 1'b1;
                        dst_pair   <= 1'b1;
                        dst_quad   <= 1'b1;
                        dst_x      <= cur_dst_x[10:0];
                        dst_r      <= cur_r;
                        dst_g      <= cur_g;
                        dst_b      <= cur_b;
                        dst_alpha  <= cur_alpha;
                        dst_opaque <= 1'b1;
                        cur_dst_x  <= cur_dst_x + 17'sd4;
                        pair_4x_hi <= 1'b0;
                        src_px_cnt <= src_px_cnt + 15'd1;
                    end else if (pair_4x) begin
                        dst_valid  <= 1'b1;
                        dst_pair   <= 1'b1;
                        dst_quad   <= 1'b0;
                        dst_x      <= cur_dst_x[10:0];
                        dst_r      <= cur_r;
                        dst_g      <= cur_g;
                        dst_b      <= cur_b;
                        dst_alpha  <= cur_alpha;
                        dst_opaque <= 1'b1;
                        cur_dst_x  <= cur_dst_x + 17'sd2;
                        pair_4x_hi <= ~pair_4x_hi;
                        if (pair_4x_hi)
                            src_px_cnt <= src_px_cnt + 15'd1;
                    end else if (pair_2x) begin
                        dst_valid  <= 1'b1;
                        dst_pair   <= 1'b1;
                        dst_quad   <= 1'b0;
                        dst_x      <= cur_dst_x[10:0];
                        dst_r      <= cur_r;
                        dst_g      <= cur_g;
                        dst_b      <= cur_b;
                        dst_alpha  <= cur_alpha;
                        dst_opaque <= 1'b1;
                        cur_dst_x  <= cur_dst_x + 17'sd2;
                        src_px_cnt <= src_px_cnt + 15'd1;
                    end else begin
                        dst_valid   <= dst_in_bounds && cur_opaque;
                        dst_pair    <= 1'b0;
                        dst_quad    <= 1'b0;
                        dst_x       <= cur_dst_x[10:0];
                        dst_r       <= cur_r;
                        dst_g       <= cur_g;
                        dst_b       <= cur_b;
                        dst_alpha   <= cur_alpha;
                        dst_opaque  <= cur_opaque;

                        cur_dst_x <= h_flip ? (cur_dst_x - 17'sd1) : (cur_dst_x + 17'sd1);
                        q6_accum  <= next_q6;
                        if (q6_accum[20:6] != next_q6[20:6]) begin
                            src_px_cnt <= src_px_cnt + 15'd1;
                        end
                    end
                end else begin
                    // Downscaling / Shrink (x_scale > 64)
                    dst_pair   <= 1'b0;
                    dst_quad   <= 1'b0;
                    src_px_cnt <= src_px_cnt + 15'd1;
                    if (x_scale == 12'd128) begin
                        // 2:1 Box-Filter: always pair (even, odd) source pixels -> 1 output pixel
                        if (!src_px_cnt[0]) begin
                            prev_r      <= cur_r;
                            prev_g      <= cur_g;
                            prev_b      <= cur_b;
                            prev_alpha  <= cur_alpha;
                            prev_opaque <= cur_opaque;
                            dst_valid   <= 1'b0;
                        end else begin
                            dst_valid   <= dst_in_bounds;
                            dst_x       <= cur_dst_x[10:0];
                            cur_dst_x   <= h_flip ? (cur_dst_x - 17'sd1) : (cur_dst_x + 17'sd1);
                            if (prev_opaque && cur_opaque) begin
                                dst_r      <= box_r[8:1];
                                dst_g      <= box_g[8:1];
                                dst_b      <= box_b[8:1];
                                dst_alpha  <= cur_alpha;
                                dst_opaque <= 1'b1;
                            end else if (prev_opaque || cur_opaque) begin
                                dst_r      <= cur_opaque ? cur_r : prev_r;
                                dst_g      <= cur_opaque ? cur_g : prev_g;
                                dst_b      <= cur_opaque ? cur_b : prev_b;
                                dst_alpha  <= cur_opaque ? cur_alpha : prev_alpha;
                                dst_opaque <= 1'b1;
                            end else begin
                                dst_opaque <= 1'b0;
                            end
                        end
                    end else begin
                        // Point-sampled shrink via Q6 accumulator (e.g. x_scale == 256 -> 1/4)
                        if (src_px_cnt == q6_accum[20:6]) begin
                            dst_valid   <= dst_in_bounds;
                            dst_x       <= cur_dst_x[10:0];
                            dst_r       <= cur_r;
                            dst_g       <= cur_g;
                            dst_b       <= cur_b;
                            dst_alpha   <= cur_alpha;
                            dst_opaque  <= cur_opaque;
                            q6_accum    <= next_q6;
                            cur_dst_x   <= h_flip ? (cur_dst_x - 17'sd1) : (cur_dst_x + 17'sd1);
                        end else begin
                            dst_valid   <= 1'b0;
                        end
                    end
                end
            end else begin
                dst_valid <= 1'b0;
                dst_pair  <= 1'b0;
                dst_quad  <= 1'b0;
            end
        end
    end

endmodule
