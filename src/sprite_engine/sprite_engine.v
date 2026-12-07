// ====================================================================
//
//  sprite_engine.v
//  NanoMig Sprite Engine Top-Level Controller (Revision 4.1 Specification)
//
//  Cyclone V FPGA Implementation for MiSTer / Minimig-AGA:
//    - Multi-Format Sprite & HighColor / TrueColor Overlay Engine
//    - 16-Byte Descriptor Fast-RAM List Traversal with Y-Sorting Contract
//    - Avalon-MM DDR3-BL8 Burst Master (256-Bit Bursts)
//    - 1-Cycle Hardware Zero-Word-Skip
//    - 64-Bit Big-Endian Sub-Pixel Stream Unpacker (CLUT1..8, RGB565, ARGB32, HAM)
//    - Dual Ping-Pong Line Buffer (2 x 2048 x 32-Bit) with Clear-on-Read
//    - Dedicated 256x24-Bit Palette RAM (Port A: CPU, Port B: Renderer)
//    - Universal 20-Format Decoder (CLUT 1..8, HAM, Direct, Pure Deltas)
//    - Q6 Hardware X-Scaler with Linear Interpolation & Box Filtering
//    - 4 Hardware Intra-Sprite Blend Modes (Opak, Additiv, 50/50, 8-Bit Alpha)
//    - 4 Denise Priority Layers (PRIO[7:6])
//    - 2-Cycle Video Delay Pipeline for Denise / Sprite Pixel Alignment
//    - 2048 x 24-Bit Diagnostic Scanline Raw Pixel Capture Buffer
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_engine (
    // Clocks and reset
    input  wire        clk_render,       // 114.75 MHz Memory/Render Domain
    input  wire        clk_sys,          // 28.375 MHz Amiga Bus Domain
    input  wire        clk_vid,          // Video Dot Clock Domain
    input  wire        rst_n,

    // Amiga Custom Register Bus Interface ($DFF820..$DFF83E)
    input  wire        reg_cs,           // Active when address matches $DFF820..$DFF83E
    input  wire        reg_we,
    input  wire [3:0]  reg_addr,         // 0..15 (word offsets)
    input  wire [15:0] reg_wdata,
    output reg  [15:0] reg_rdata,

    // Video Timing Inputs from Agnus/Denise
    input  wire        vblank_pulse,     // Vertical Blank strobe
    input  wire        line_swap_pulse,  // Scanline boundary toggle strobe
    input  wire signed [11:0] scanline_y,// Current scanline to render (-2048..+2047)
    input  wire [10:0] vid_x,            // Current video dot X coordinate (0..2047)
    input  wire        vid_read_en,      // Video active fetch
    input  wire [10:0] clip_xmax,        // Active line width limit

    // Denise Native Video Tap
    input  wire [23:0] amiga_rgb,
    input  wire        sprsel_aligned,
    input  wire        pf_front_opaque,
    input  wire        pf_any_opaque,
    input  wire        blank_n,

    // Avalon-MM DDR3 Memory Master Interface
    output wire [31:0] avm_address,
    output wire [3:0]  avm_burstcount,
    output wire        avm_read,
    input  wire        avm_waitrequest,
    input  wire [63:0] avm_readdata,
    input  wire        avm_readdatavalid,

    // Final Composited Video Output
    output wire [23:0] out_rgb
);

    // ----------------------------------------------------------------
    // Register Bus Decoding & Palette Interface
    // ----------------------------------------------------------------
    wire dma_engine_en;
    wire dma_cap_en;
    wire [3:0] dma_addr_mux = (reg_addr == 4'd6) ? 4'd3 : reg_addr;
    reg  pal_reg_we;

    reg [7:0]  pal_write_addr;
    reg [7:0]  pal_commit_addr;
    reg [23:0] pal_write_data;
    reg        reg_wr_d;
    wire       reg_wr_now   = reg_cs && reg_we;
    wire       reg_wr_pulse = reg_wr_now && !reg_wr_d;

    // CDC from clk_sys (28.57 MHz) -> clk_render (85.59 MHz) for DMA registers & video strobes
    reg [3:0]  dma_wr_addr_sys;
    reg [15:0] dma_wr_data_sys;
    reg        dma_wr_tgl_sys;
    (* syn_preserve = 1 *) reg dma_wr_s1, dma_wr_s2;
    reg        dma_wr_s3;
    (* syn_preserve = 1 *) reg vbl_s1, vbl_s2;
    reg        vbl_s3;
    (* syn_preserve = 1 *) reg sol_s1, sol_s2;
    reg        sol_s3, sol_s4;
    reg signed [11:0] scanline_y_latched_sys;
    reg signed [11:0] scanline_y_r1, scanline_y_r2;

    always @(posedge clk_sys or negedge rst_n) begin
        if (!rst_n) begin
            pal_write_addr         <= 8'h00;
            pal_commit_addr        <= 8'h00;
            pal_write_data         <= 24'h000000;
            pal_reg_we             <= 1'b0;
            reg_wr_d               <= 1'b0;
            dma_wr_addr_sys        <= 4'd0;
            dma_wr_data_sys        <= 16'd0;
            dma_wr_tgl_sys         <= 1'b0;
            scanline_y_latched_sys <= 12'sd0;
        end else begin
            reg_wr_d   <= reg_wr_now;
            pal_reg_we <= 1'b0;
            if (line_swap_pulse)
                scanline_y_latched_sys <= scanline_y;
            if (reg_wr_pulse) begin
                if (reg_addr <= 4'd2) begin
                    dma_wr_addr_sys <= reg_addr;
                    dma_wr_data_sys <= reg_wdata;
                    dma_wr_tgl_sys  <= ~dma_wr_tgl_sys;
                end else if (reg_addr == 4'd3) begin
                    pal_write_addr  <= reg_wdata[7:0];
                    pal_commit_addr <= reg_wdata[7:0];
                end else if (reg_addr == 4'd4) begin
                    pal_write_data[23:16] <= reg_wdata[7:0];
                end else if (reg_addr == 4'd5) begin
                    pal_write_data[15:0] <= reg_wdata;
                    pal_commit_addr      <= pal_write_addr;
                    pal_reg_we           <= 1'b1;
                    pal_write_addr       <= pal_write_addr + 8'd1;
                end
            end
        end
    end

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            dma_wr_s1     <= 1'b0;
            dma_wr_s2     <= 1'b0;
            dma_wr_s3     <= 1'b0;
            vbl_s1        <= 1'b0;
            vbl_s2        <= 1'b0;
            vbl_s3        <= 1'b0;
            sol_s1        <= 1'b0;
            sol_s2        <= 1'b0;
            sol_s3        <= 1'b0;
            sol_s4        <= 1'b0;
            scanline_y_r1 <= 12'sd0;
            scanline_y_r2 <= 12'sd0;
        end else begin
            dma_wr_s1     <= dma_wr_tgl_sys;
            dma_wr_s2     <= dma_wr_s1;
            dma_wr_s3     <= dma_wr_s2;
            vbl_s1        <= vblank_pulse;
            vbl_s2        <= vbl_s1;
            vbl_s3        <= vbl_s2;
            sol_s1        <= line_swap_pulse;
            sol_s2        <= sol_s1;
            sol_s3        <= sol_s2;
            sol_s4        <= sol_s3;
            scanline_y_r1 <= scanline_y_latched_sys;
            scanline_y_r2 <= scanline_y_r1;
        end
    end

    wire dma_reg_we_render = (dma_wr_s2 != dma_wr_s3);
    wire vbl_render        = vbl_s2 && !vbl_s3;
    wire sol_render        = sol_s3 && !sol_s4;

    wire [15:0] dma_reg_rdata;
    wire [15:0] cap_reg_rdata;
    wire        cap_done;

    always @(*) begin
        case (reg_addr)
            4'd0: reg_rdata = dma_reg_rdata;          // PTR_H
            4'd1: reg_rdata = dma_reg_rdata;          // PTR_L
            4'd2: reg_rdata = dma_reg_rdata;          // CTRL
            4'd3: reg_rdata = {8'h00, pal_write_addr};
            4'd4: reg_rdata = {8'h00, pal_qa[23:16]};
            4'd5: reg_rdata = pal_qa[15:0];
            4'd6: reg_rdata = dma_reg_rdata;          // STATUS (line_done)
            4'd7: reg_rdata = 16'h0000;
            4'd8: reg_rdata = 16'h0000;
            4'd9, 4'd10, 4'd11, 4'd12: reg_rdata = cap_reg_rdata;
            4'd13: reg_rdata = {15'd0, cap_done};
            default: reg_rdata = 16'h0000;
        endcase
    end

    // ----------------------------------------------------------------
    // Submodule 1: Dedicated Banked Sprite Palette (256 x 24)
    // ----------------------------------------------------------------
    wire [7:0]  dec_pal_addr;
    wire [23:0] dec_pal_data;
    wire [23:0] pal_qa;

    sprite_engine_palette u_palette (
        .clk_a   (clk_sys),
        .we_a    (pal_reg_we),
        .addr_a  (pal_commit_addr),
        .data_a  (pal_write_data),
        .q_a     (pal_qa),

        .clk_b   (clk_render),
        .addr_b  (dec_pal_addr),
        .q_b     (dec_pal_data)
    );

    // ----------------------------------------------------------------
    // Submodule 2: DMA Descriptor Scanner & DDR3 Burst Master
    // ----------------------------------------------------------------
    wire        sprite_active;
    wire signed [15:0] spr_x;
    wire [4:0]  spr_fmt;
    wire [7:0]  spr_prio;
    wire [7:0]  spr_alpha;
    wire [1:0]  spr_blend_mode;
    wire [8:0]  spr_x_scale;
    wire        spr_smooth;
    wire        spr_h_flip;
    wire [14:0] spr_w_px;
    wire [1:0]  spr_ham_alpha;
    wire        spr_start_line;

    wire [63:0] stream_word64;
    wire        stream_valid;
    wire        stream_ack;
    wire        line_done;

    reg         rmw_s1_valid, rmw_s2_valid, rmw_s3_valid;
    reg         blend_reg_we;
    wire        rmw_busy      = rmw_s1_valid || rmw_s2_valid || rmw_s3_valid || blend_reg_we;
    wire        pipeline_idle = (fifo_count == 3'd0) && !s0_valid && !dec_in_valid && !dec_out_valid && !scale_busy && !rmw_busy;

    wire        render_ready;

    sprite_engine_dma u_dma (
        .clk               (clk_render),
        .rst_n             (rst_n),

        .reg_we            (dma_reg_we_render),
        .reg_addr          (dma_reg_we_render ? dma_wr_addr_sys : dma_addr_mux),
        .reg_wdata         (dma_wr_data_sys),
        .reg_rdata         (dma_reg_rdata),

        .vblank_pulse      (vbl_render),
        .start_line        (sol_render),
        .cur_y             (scanline_y_r2),

        .avm_address       (avm_address),
        .avm_burstcount    (avm_burstcount),
        .avm_read          (avm_read),
        .avm_waitrequest   (avm_waitrequest),
        .avm_readdata      (avm_readdata),
        .avm_readdatavalid (avm_readdatavalid),

        .sprite_active     (sprite_active),
        .spr_x             (spr_x),
        .spr_fmt           (spr_fmt),
        .spr_prio          (spr_prio),
        .spr_alpha         (spr_alpha),
        .spr_blend_mode    (spr_blend_mode),
        .spr_x_scale       (spr_x_scale),
        .spr_smooth        (spr_smooth),
        .spr_h_flip        (spr_h_flip),
        .spr_w_px          (spr_w_px),
        .spr_ham_alpha     (spr_ham_alpha),
        .spr_start_line    (spr_start_line),

        .stream_word64     (stream_word64),
        .stream_valid      (stream_valid),
        .stream_ack        (stream_ack),
        .render_ready      (render_ready && pipeline_idle),
        .line_done         (line_done),
        .engine_en_out     (dma_engine_en),
        .cap_en_out        (dma_cap_en)
    );

    // ----------------------------------------------------------------
    // Submodule 2b: 64-Bit Burst FIFO & Pure 64-Bit Container Unpacker
    // ----------------------------------------------------------------
    reg [63:0] burst_fifo [0:3];
    reg [1:0]  fifo_wr_ptr;
    reg [1:0]  fifo_rd_ptr;
    reg [2:0]  fifo_count;

    (* syn_maxfan = 4 *) reg [2:0]  sub_px_cnt;
    reg [6:0]  word_px_rem;

    function [6:0] get_word64_px_unp(input [4:0] fmt, input [1:0] ham_alpha);
        case (fmt)
            5'd0:    get_word64_px_unp = 7'd64; // CLUT01
            5'd1:    get_word64_px_unp = 7'd32; // CLUT02
            5'd2:    get_word64_px_unp = 7'd21; // CLUT03
            5'd3:    get_word64_px_unp = 7'd16; // CLUT04
            5'd4:    get_word64_px_unp = 7'd12; // CLUT05
            5'd5:    get_word64_px_unp = 7'd10; // CLUT06
            5'd6:    get_word64_px_unp = 7'd9;  // CLUT07
            5'd7:    get_word64_px_unp = 7'd8;  // CLUT08
            5'd8: case (ham_alpha)              // HAM04
                2'd1:    get_word64_px_unp = 7'd10;
                2'd2:    get_word64_px_unp = 7'd9;
                2'd3:    get_word64_px_unp = 7'd8;
                default: get_word64_px_unp = 7'd16;
            endcase
            5'd9: case (ham_alpha)              // HAM06
                2'd1:    get_word64_px_unp = 7'd10;
                2'd2,
                2'd3:    get_word64_px_unp = 7'd8;
                default: get_word64_px_unp = 7'd16;
            endcase
            5'd10, 5'd11,
            5'd18, 5'd19: case (ham_alpha)      // HAM08 / HAM12_686 / D
                2'd1:    get_word64_px_unp = 7'd6;
                2'd2,
                2'd3:    get_word64_px_unp = 7'd5;
                default: get_word64_px_unp = 7'd8;
            endcase
            5'd12, 5'd17: case (ham_alpha)      // HAM12_5555 / 5D
                2'd1:    get_word64_px_unp = 7'd7;
                2'd2:    get_word64_px_unp = 7'd6;
                2'd3:    get_word64_px_unp = 7'd5;
                default: get_word64_px_unp = 7'd10;
            endcase
            5'd13: case (ham_alpha)             // HAM16_12x4
                2'd1,
                2'd2:    get_word64_px_unp = 7'd4;
                2'd3:    get_word64_px_unp = 7'd3;
                default: get_word64_px_unp = 7'd5;
            endcase
            5'd14:   get_word64_px_unp = (ham_alpha == 2'd0) ? 7'd4 : 7'd3; // HAM16 Direct
            5'd15:   get_word64_px_unp = 7'd4;  // RGB16 Direct
            5'd16:   get_word64_px_unp = 7'd2;  // ARGB32
            default: get_word64_px_unp = 7'd8;
        endcase
    endfunction

    reg [63:0] shreg_data;
    reg [5:0]  dec_bw;
    reg        s0_valid;
    reg [5:0]  s0_bw;
    reg [31:0] s0_raw_code;
    reg [1:0]  s0_alpha_mode;
    reg [3:0]  s0_alpha_raw;

    reg        dec_in_valid;
    reg [30:0] dec_ham31;
    reg [7:0]  dec_in_alpha;
    reg        dec_in_opaque;
    reg [1:0]  dec_in_alpha_mode;
    reg [3:0]  dec_in_alpha_raw;
    wire       scale_src_ack;

    function signed [9:0] ham_scale_s10;
        input signed [5:0] v;
        input [4:0]        m;
        reg   signed [9:0] v10;
        begin
            v10 = {{4{v[5]}}, v};
            case (m)
                5'd16:   ham_scale_s10 = v10 <<< 4;
                5'd8:    ham_scale_s10 = v10 <<< 3;
                5'd4:    ham_scale_s10 = v10 <<< 2;
                default: ham_scale_s10 = v10;
            endcase
        end
    endfunction

    function signed [5:0] ham_two_delta;
        input [1:0] code;
        begin
            case (code)
                2'b00: ham_two_delta = -6'sd2;
                2'b01: ham_two_delta = -6'sd1;
                2'b10: ham_two_delta =  6'sd1;
                2'b11: ham_two_delta =  6'sd2;
            endcase
        end
    endfunction

    function [4:0] ham_turbo_mult;
        input [1:0] code;
        begin
            case (code)
                2'b00: ham_turbo_mult = 5'd1;
                2'b01: ham_turbo_mult = 5'd4;
                2'b10: ham_turbo_mult = 5'd8;
                2'b11: ham_turbo_mult = 5'd16;
            endcase
        end
    endfunction

    always @(*) begin
        case (spr_fmt)
            5'd0:    dec_bw = 6'd1;  // 1-bit CLUT
            5'd1:    dec_bw = 6'd2;  // 2-bit CLUT
            5'd2:    dec_bw = 6'd3;  // 3-bit CLUT
            5'd3:    dec_bw = 6'd4;  // 4-bit CLUT
            5'd4:    dec_bw = 6'd5;  // 5-bit CLUT
            5'd5:    dec_bw = 6'd6;  // 6-bit CLUT
            5'd6:    dec_bw = 6'd7;  // 7-bit CLUT
            5'd7:    dec_bw = 6'd8;  // 8-bit CLUT
            5'd8:    dec_bw = 6'd4;  // HAM04
            5'd9: begin              // HAM06: 6, 3, 4, 3
                case (sub_px_cnt[1:0])
                    2'd0: dec_bw = 6'd6;
                    2'd1: dec_bw = 6'd3;
                    2'd2: dec_bw = 6'd4;
                    2'd3: dec_bw = 6'd3;
                endcase
            end
            5'd10:   dec_bw = 6'd8;  // HAM08
            5'd11, 5'd18: begin      // HAM12 12_686: 12, 6, 8, 6
                case (sub_px_cnt[1:0])
                    2'd0: dec_bw = 6'd12;
                    2'd1: dec_bw = 6'd6;
                    2'd2: dec_bw = 6'd8;
                    2'd3: dec_bw = 6'd6;
                endcase
            end
            5'd12, 5'd17: begin      // HAM12 12_5555: 12, 5, 5, 5, 5
                dec_bw = (sub_px_cnt == 3'd0) ? 6'd12 : 6'd5;
            end
            5'd13: begin             // HAM16 12x4: 16, 12, 12, 12, 12
                dec_bw = (sub_px_cnt == 3'd0) ? 6'd16 : 6'd12;
            end
            5'd14:   dec_bw = 6'd16; // HAM16 Direct
            5'd15:   dec_bw = 6'd16; // RGB16 (RGB565)
            5'd16:   dec_bw = 6'd32; // ARGB32
            5'd19:   dec_bw = 6'd8;  // HAM08_D
            default: dec_bw = 6'd8;  // HAM / default 8-bit
        endcase
    end

    // DMA flow control: leave 1-word headroom for registered stream_valid in flight
    assign stream_ack = (fifo_count < 3'd3) || spr_start_line;

    wire fifo_push   = stream_valid;
    wire fifo_pop    = (word_px_rem == 7'd0) && (fifo_count > 3'd0);
    wire shift_pixel = (word_px_rem > 7'd0) && scale_src_ack;

    wire is_ham_fmt = (spr_fmt >= 5'd8 && spr_fmt <= 5'd14) || (spr_fmt >= 5'd17 && spr_fmt <= 5'd19);
    wire [1:0] eff_ham_alpha = is_ham_fmt ? spr_ham_alpha : 2'd0;
    wire [2:0] ham_alpha_bit_cnt = (eff_ham_alpha == 2'd1) ? 3'd2 :
                                   (eff_ham_alpha == 2'd2) ? 3'd3 :
                                   (eff_ham_alpha == 2'd3) ? 3'd4 : 3'd0;
    wire [63:0] shreg_ham = (eff_ham_alpha == 2'd1) ? (shreg_data << 2) :
                            (eff_ham_alpha == 2'd2) ? (shreg_data << 3) :
                            (eff_ham_alpha == 2'd3) ? (shreg_data << 4) : shreg_data;

    reg [31:0] raw_code_comb;
    always @(*) begin
        case (dec_bw)
            6'd1:  raw_code_comb = {31'd0, shreg_ham[63]};
            6'd2:  raw_code_comb = {30'd0, shreg_ham[63:62]};
            6'd3:  raw_code_comb = {29'd0, shreg_ham[63:61]};
            6'd4:  raw_code_comb = {28'd0, shreg_ham[63:60]};
            6'd5:  raw_code_comb = {27'd0, shreg_ham[63:59]};
            6'd6:  raw_code_comb = {26'd0, shreg_ham[63:58]};
            6'd7:  raw_code_comb = {25'd0, shreg_ham[63:57]};
            6'd8:  raw_code_comb = {24'd0, shreg_ham[63:56]};
            6'd12: raw_code_comb = {20'd0, shreg_ham[63:52]};
            6'd16: raw_code_comb = {16'd0, shreg_ham[63:48]};
            6'd32: raw_code_comb = shreg_ham[63:32];
            default: raw_code_comb = {24'd0, shreg_ham[63:56]};
        endcase
    end

    // Stage 0 Palette Read (1-cycle BRAM latency aligns with s0_valid -> Stage 1 HAM25)
    assign dec_pal_addr = raw_code_comb[7:0];

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            fifo_wr_ptr   <= 2'd0;
            fifo_rd_ptr   <= 2'd0;
            fifo_count    <= 3'd0;
            shreg_data    <= 64'd0;
            sub_px_cnt    <= 3'd0;
            word_px_rem   <= 7'd0;
            s0_valid      <= 1'b0;
            s0_bw             <= 6'd8;
            s0_raw_code       <= 32'd0;
            s0_alpha_mode     <= 2'd0;
            s0_alpha_raw      <= 4'd0;
            dec_in_valid      <= 1'b0;
            dec_ham31         <= 31'd0;
            dec_in_alpha      <= 8'd0;
            dec_in_opaque     <= 1'b0;
            dec_in_alpha_mode <= 2'd0;
            dec_in_alpha_raw  <= 4'd0;
        end else if (spr_start_line) begin
            fifo_wr_ptr   <= 2'd0;
            fifo_rd_ptr   <= 2'd0;
            fifo_count    <= 3'd0;
            shreg_data    <= 64'd0;
            sub_px_cnt    <= 3'd0;
            word_px_rem   <= 7'd0;
            s0_valid          <= 1'b0;
            s0_bw             <= 6'd8;
            s0_raw_code       <= 32'd0;
            s0_alpha_mode     <= 2'd0;
            s0_alpha_raw      <= 4'd0;
            dec_in_valid      <= 1'b0;
            dec_ham31         <= 31'd0;
            dec_in_alpha      <= 8'd0;
            dec_in_opaque     <= 1'b0;
            dec_in_alpha_mode <= 2'd0;
            dec_in_alpha_raw  <= 4'd0;
        end else begin
            s0_valid     <= 1'b0;
            dec_in_valid <= 1'b0;

            // FIFO write
            if (fifo_push) begin
                burst_fifo[fifo_wr_ptr] <= stream_word64;
                fifo_wr_ptr <= fifo_wr_ptr + 2'd1;
            end

            // FIFO count tracking
            case ({fifo_push, fifo_pop})
                2'b10:   fifo_count <= fifo_count + 3'd1;
                2'b01:   fifo_count <= fifo_count - 3'd1;
                default: fifo_count <= fifo_count;
            endcase

            if (fifo_pop) begin
                // Load next self-contained 64-bit container (discards any trailing pad bits)
                shreg_data  <= burst_fifo[fifo_rd_ptr];
                word_px_rem <= get_word64_px_unp(spr_fmt, spr_ham_alpha);
                sub_px_cnt  <= 3'd0;
                fifo_rd_ptr <= fifo_rd_ptr + 2'd1;
            end else if (shift_pixel) begin
                s0_raw_code   <= raw_code_comb;
                s0_bw         <= dec_bw;
                s0_alpha_mode <= eff_ham_alpha;
                s0_alpha_raw  <= shreg_data[63:60];
                s0_valid      <= 1'b1;
                shreg_data    <= shreg_data << ({1'b0, dec_bw} + {4'd0, ham_alpha_bit_cnt});
                word_px_rem   <= word_px_rem - 7'd1;
                case (spr_fmt)
                    5'd9:         sub_px_cnt <= (sub_px_cnt == 3'd3) ? 3'd0 : (sub_px_cnt + 3'd1);
                    5'd11, 5'd18: sub_px_cnt <= (sub_px_cnt == 3'd3) ? 3'd0 : (sub_px_cnt + 3'd1);
                    5'd12, 5'd17: sub_px_cnt <= (sub_px_cnt == 3'd4) ? 3'd0 : (sub_px_cnt + 3'd1);
                    5'd13:        sub_px_cnt <= (sub_px_cnt == 3'd4) ? 3'd0 : (sub_px_cnt + 3'd1);
                    default:      sub_px_cnt <= 3'd0;
                endcase
            end

            // Stage 1: Pack all formats + Palette into universal HAM25 ({bit24, RGB24/3x8b-Delta})
            if (s0_valid) begin
                dec_in_valid      <= 1'b1;
                dec_in_alpha_mode <= s0_alpha_mode;
                dec_in_alpha_raw  <= s0_alpha_raw;
                if ((s0_alpha_mode == 2'd0) && (s0_raw_code == 32'h0)) begin
                    dec_ham31     <= {1'b1, 6'd0, 24'h000000};
                    dec_in_alpha  <= 8'h00;
                    dec_in_opaque <= 1'b0;
                end else case (spr_fmt)
                    5'd0, 5'd1, 5'd2, 5'd3,
                    5'd4, 5'd5, 5'd6, 5'd7: begin
                        dec_ham31     <= {1'b1, 6'd0, dec_pal_data};
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd16: begin // ARGB32
                        dec_ham31     <= {1'b1, 6'd0, s0_raw_code[23:0]};
                        dec_in_alpha  <= s0_raw_code[31:24];
                        dec_in_opaque <= (s0_raw_code[31:24] != 8'h00);
                    end
                    5'd15: begin // RGB16 (RGB565)
                        dec_ham31     <= {1'b1, 6'd0, s0_raw_code[15:11], 3'b000, s0_raw_code[10:5], 2'b00, s0_raw_code[4:0], 3'b000};
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd8: begin // HAM04
                        if (!s0_raw_code[3]) begin
                            dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                        end else begin
                            dec_ham31 <= {1'b0,
                                s0_raw_code[2] ? 10'sd8 : -10'sd8,
                                s0_raw_code[1] ? 10'sd8 : -10'sd8,
                                s0_raw_code[0] ? 10'sd8 : -10'sd8};
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd9: begin // HAM06 (6, 3, 4, 3)
                        if (s0_bw == 6'd6) begin
                            if (!s0_raw_code[5]) begin
                                dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                            end else begin
                                begin: h06_6_blk
                                    reg [4:0] m06;
                                    m06 = s0_raw_code[4] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10(s0_raw_code[3] ? 6'sd1 : -6'sd1, m06),
                                        ham_scale_s10(ham_two_delta(s0_raw_code[2:1]), m06),
                                        ham_scale_s10(s0_raw_code[0] ? 6'sd1 : -6'sd1, m06)};
                                end
                            end
                        end else if (s0_bw == 6'd3) begin
                            if (!s0_raw_code[2]) begin
                                dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                            end else begin
                                dec_ham31 <= {1'b0,
                                    s0_raw_code[1] ? 10'sd8 : -10'sd8,
                                    s0_raw_code[0] ? 10'sd8 : -10'sd8,
                                    s0_raw_code[1] ? 10'sd8 : -10'sd8};
                            end
                        end else begin
                            if (!s0_raw_code[3]) begin
                                dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                            end else begin
                                dec_ham31 <= {1'b0,
                                    s0_raw_code[2] ? 10'sd8 : -10'sd8,
                                    s0_raw_code[1] ? 10'sd8 : -10'sd8,
                                    s0_raw_code[0] ? 10'sd8 : -10'sd8};
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd10: begin // HAM08
                        if (!s0_raw_code[7]) begin
                            dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                        end else begin
                            begin: h08_blk
                                reg [4:0] m08;
                                m08 = s0_raw_code[6] ? 5'd16 : 5'd4;
                                dec_ham31 <= {1'b0,
                                    ham_scale_s10(ham_two_delta(s0_raw_code[5:4]), m08),
                                    ham_scale_s10(ham_two_delta(s0_raw_code[3:2]), m08),
                                    ham_scale_s10(ham_two_delta(s0_raw_code[1:0]), m08)};
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd11: begin // HAM12 (12-6-8-6)
                        if (s0_bw == 6'd12) begin
                            if (!s0_raw_code[11]) begin
                                dec_ham31 <= {1'b1, 6'd0,
                                    {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                    {s0_raw_code[6:3], 4'b0000},
                                    {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}};
                            end else begin
                                begin: h11_12_blk
                                    reg [4:0] m11;
                                    m11 = s0_raw_code[10] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10({{3{s0_raw_code[9]}}, s0_raw_code[9:7]}, m11),
                                        ham_scale_s10({{2{s0_raw_code[6]}}, s0_raw_code[6:3]}, m11),
                                        ham_scale_s10({{3{s0_raw_code[2]}}, s0_raw_code[2:0]}, m11)};
                                end
                            end
                        end else if (s0_bw == 6'd6) begin
                            if (!s0_raw_code[5]) begin
                                dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                            end else begin
                                begin: h11_6_blk
                                    reg [4:0] m11_6;
                                    m11_6 = s0_raw_code[4] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10(s0_raw_code[3] ? 6'sd1 : -6'sd1, m11_6),
                                        ham_scale_s10(ham_two_delta(s0_raw_code[2:1]), m11_6),
                                        ham_scale_s10(s0_raw_code[0] ? 6'sd1 : -6'sd1, m11_6)};
                                end
                            end
                        end else begin
                            if (!s0_raw_code[7]) begin
                                dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                            end else begin
                                begin: h11_8_blk
                                    reg [4:0] m11_8;
                                    m11_8 = s0_raw_code[6] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10(ham_two_delta(s0_raw_code[5:4]), m11_8),
                                        ham_scale_s10(ham_two_delta(s0_raw_code[3:2]), m11_8),
                                        ham_scale_s10(ham_two_delta(s0_raw_code[1:0]), m11_8)};
                                end
                            end
                        end
                        dec_in_alpha  <= 8'hFF;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd12: begin // HAM12 (12-5-5-5-5)
                        if (s0_bw == 6'd12) begin
                            if (!s0_raw_code[11]) begin
                                dec_ham31 <= {1'b1, 6'd0,
                                    {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                    {s0_raw_code[6:3], 4'b0000},
                                    {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}};
                            end else begin
                                begin: h12_12_blk
                                    reg [4:0] m12;
                                    m12 = s0_raw_code[10] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10({{3{s0_raw_code[9]}}, s0_raw_code[9:7]}, m12),
                                        ham_scale_s10({{2{s0_raw_code[6]}}, s0_raw_code[6:3]}, m12),
                                        ham_scale_s10({{3{s0_raw_code[2]}}, s0_raw_code[2:0]}, m12)};
                                end
                            end
                        end else begin
                            if (!s0_raw_code[4]) begin
                                dec_ham31 <= {1'b1, 6'd0, dec_pal_data};
                            end else begin
                                begin: h12_5_blk
                                    reg [4:0] m12_5;
                                    m12_5 = s0_raw_code[3] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10(s0_raw_code[2] ? 6'sd1 : -6'sd1, m12_5),
                                        ham_scale_s10(s0_raw_code[1] ? 6'sd1 : -6'sd1, m12_5),
                                        ham_scale_s10(s0_raw_code[0] ? 6'sd1 : -6'sd1, m12_5)};
                                end
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd13: begin // HAM16 (12x4)
                        if (s0_bw == 6'd16) begin
                            if (!s0_raw_code[15]) begin
                                dec_ham31 <= {1'b1, 6'd0, s0_raw_code[14:10], 3'b000, s0_raw_code[9:5], 3'b000, s0_raw_code[4:0], 3'b000};
                            end else begin
                                begin: h13_16_blk
                                    reg [4:0] m13_16;
                                    m13_16 = s0_raw_code[14] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10({{2{s0_raw_code[13]}}, s0_raw_code[13:10]}, m13_16),
                                        ham_scale_s10({s0_raw_code[9], s0_raw_code[9:5]}, m13_16),
                                        ham_scale_s10({s0_raw_code[4], s0_raw_code[4:0]}, m13_16)};
                                end
                            end
                        end else begin
                            if (!s0_raw_code[11]) begin
                                dec_ham31 <= {1'b1, 6'd0,
                                    {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                    {s0_raw_code[6:3], 4'b0000},
                                    {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}};
                            end else begin
                                begin: h13_12_blk
                                    reg [4:0] m13_12;
                                    m13_12 = s0_raw_code[10] ? 5'd16 : 5'd4;
                                    dec_ham31 <= {1'b0,
                                        ham_scale_s10({{3{s0_raw_code[9]}}, s0_raw_code[9:7]}, m13_12),
                                        ham_scale_s10({{2{s0_raw_code[6]}}, s0_raw_code[6:3]}, m13_12),
                                        ham_scale_s10({{3{s0_raw_code[2]}}, s0_raw_code[2:0]}, m13_12)};
                                end
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd14: begin // HAM16 Direct
                        if (!s0_raw_code[15]) begin
                            dec_ham31 <= {1'b1, 6'd0, s0_raw_code[14:10], 3'b000, s0_raw_code[9:5], 3'b000, s0_raw_code[4:0], 3'b000};
                        end else begin
                            begin: h14_blk
                                reg [4:0] m14;
                                m14 = s0_raw_code[14] ? 5'd16 : 5'd4;
                                dec_ham31 <= {1'b0,
                                    ham_scale_s10({{2{s0_raw_code[13]}}, s0_raw_code[13:10]}, m14),
                                    ham_scale_s10({s0_raw_code[9], s0_raw_code[9:5]}, m14),
                                    ham_scale_s10({s0_raw_code[4], s0_raw_code[4:0]}, m14)};
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd17: begin // HAM12_5D
                        if (s0_bw == 6'd12) begin
                            dec_ham31 <= {1'b1, 6'd0,
                                {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                {s0_raw_code[6:3], 4'b0000},
                                {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}};
                        end else begin
                            begin: h5d_blk
                                reg [4:0] m5;
                                m5 = s0_raw_code[4] ? 5'd16 : 5'd4;
                                dec_ham31 <= {1'b0,
                                    ham_scale_s10(s0_raw_code[3] ? 3'sd1 : -3'sd1, m5),
                                    ham_scale_s10(ham_two_delta(s0_raw_code[2:1]), m5),
                                    ham_scale_s10(s0_raw_code[0] ? 3'sd1 : -3'sd1, m5)};
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd18: begin // HAM12_686_D
                        if (s0_bw == 6'd12) begin
                            dec_ham31 <= {1'b1, 6'd0,
                                {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                {s0_raw_code[6:3], 4'b0000},
                                {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}};
                        end else if (s0_bw == 6'd6) begin
                            begin: h6d_blk
                                reg [4:0] m6;
                                m6 = ham_turbo_mult(s0_raw_code[5:4]);
                                dec_ham31 <= {1'b0,
                                    ham_scale_s10(s0_raw_code[3] ? 3'sd1 : -3'sd1, m6),
                                    ham_scale_s10(ham_two_delta(s0_raw_code[2:1]), m6),
                                    ham_scale_s10(s0_raw_code[0] ? 3'sd1 : -3'sd1, m6)};
                            end
                        end else begin
                            begin: h8d_blk
                                reg [4:0] m8;
                                m8 = ham_turbo_mult(s0_raw_code[7:6]);
                                dec_ham31 <= {1'b0,
                                    ham_scale_s10(ham_two_delta(s0_raw_code[5:4]), m8),
                                    ham_scale_s10(ham_two_delta(s0_raw_code[3:2]), m8),
                                    ham_scale_s10(ham_two_delta(s0_raw_code[1:0]), m8)};
                            end
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    5'd19: begin // HAM08_D
                        begin: h8p_blk
                            reg [4:0] m8p;
                            m8p = ham_turbo_mult(s0_raw_code[7:6]);
                            dec_ham31 <= {1'b0,
                                ham_scale_s10(ham_two_delta(s0_raw_code[5:4]), m8p),
                                ham_scale_s10(ham_two_delta(s0_raw_code[3:2]), m8p),
                                ham_scale_s10(ham_two_delta(s0_raw_code[1:0]), m8p)};
                        end
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= 1'b1;
                    end
                    default: begin
                        dec_ham31     <= {1'b1, 6'd0, dec_pal_data};
                        dec_in_alpha  <= spr_alpha;
                        dec_in_opaque <= (s0_raw_code[7:0] != 8'h00);
                    end
                endcase
            end
        end
    end

    // ----------------------------------------------------------------
    // Submodule 3: HAM25 Accumulator Stage
    // ----------------------------------------------------------------
    wire       dec_out_valid;
    wire [7:0] dec_r;
    wire [7:0] dec_g;
    wire [7:0] dec_b;
    wire [7:0] dec_alpha;
    wire       dec_opaque;

    sprite_engine_decoder u_decoder (
        .clk        (clk_render),
        .rst_n      (rst_n),

        .in_valid   (dec_in_valid),
        .clr_acc    (spr_start_line),
        .ham31      (dec_ham31),
        .in_alpha      (dec_in_alpha),
        .in_opaque     (dec_in_opaque),
        .in_alpha_mode (dec_in_alpha_mode),
        .in_alpha_raw  (dec_in_alpha_raw),

        .out_valid  (dec_out_valid),
        .out_r      (dec_r),
        .out_g      (dec_g),
        .out_b      (dec_b),
        .out_alpha  (dec_alpha),
        .out_opaque (dec_opaque)
    );

    // 4-Stage Streaming 1-Pixel/Clock RMW Pipeline for Blend Modes (85.59 MHz)
    // Stage 0: BRAM Port B Read + Same-X Hazard Check (only stalls on Shrink same-X collisions)
    // Stage 1: Capture BRAM/Forwarding old pixel
    // Stage 2: DSP 9x9 Multiply + Add
    // Stage 3: Finalize blend mux + clamp
    // Stage 4: Direct BRAM Port A Write (blend_reg_*)
    wire is_blend = (spr_blend_mode != 2'b00);

    reg [10:0] rmw_s1_x, rmw_s2_x, rmw_s3_x, blend_reg_x;
    reg [7:0]  rmw_s1_r, rmw_s1_g, rmw_s1_b, rmw_s1_alpha, rmw_s1_prio;
    reg [1:0]  rmw_s1_blend;
    reg [7:0]  rmw_s2_r, rmw_s2_g, rmw_s2_b, rmw_s2_alpha, rmw_s2_prio;
    reg [1:0]  rmw_s2_blend;
    reg [7:0]  rmw_s3_r, rmw_s3_g, rmw_s3_b, rmw_s3_alpha, rmw_s3_prio;
    reg [1:0]  rmw_s3_blend;

    reg [23:0] old_rgb_r, rmw_s3_old_rgb;
    reg [7:0]  old_prio_r, rmw_s3_old_prio;
    reg signed [16:0] blend_prod_r_r, blend_prod_g_r, blend_prod_b_r;
    reg [8:0]  blend_add_r_r, blend_add_g_r, blend_add_b_r;
    reg [7:0]  blend_reg_prio;
    reg [23:0] blend_reg_rgb;

    wire hazard_stall = is_blend && scale_dst_valid && scale_dst_opaque &&
                        ((rmw_s1_valid && (rmw_s1_x == scale_dst_x)) ||
                         (rmw_s2_valid && (rmw_s2_x == scale_dst_x)));
    wire rmw_s0_push  = is_blend && scale_dst_valid && scale_dst_opaque && !hazard_stall;

    // Stage 2 combinational (uses rmw_s2_* and old_rgb_r/old_prio_r)
    wire [7:0] s2_old_r_w = old_rgb_r[23:16];
    wire [7:0] s2_old_g_w = old_rgb_r[15:8];
    wire [7:0] s2_old_b_w = old_rgb_r[7:0];

    wire [7:0] s2_blend_sub_r_w = (old_prio_r == 8'h00) ? 8'h00 : s2_old_r_w;
    wire [7:0] s2_blend_sub_g_w = (old_prio_r == 8'h00) ? 8'h00 : s2_old_g_w;
    wire [7:0] s2_blend_sub_b_w = (old_prio_r == 8'h00) ? 8'h00 : s2_old_b_w;

    wire signed [8:0] diff_r_w = $signed({1'b0, rmw_s2_r}) - $signed({1'b0, s2_blend_sub_r_w});
    wire signed [8:0] diff_g_w = $signed({1'b0, rmw_s2_g}) - $signed({1'b0, s2_blend_sub_g_w});
    wire signed [8:0] diff_b_w = $signed({1'b0, rmw_s2_b}) - $signed({1'b0, s2_blend_sub_b_w});

    wire signed [16:0] prod_r_w = diff_r_w * $signed({1'b0, rmw_s2_alpha});
    wire signed [16:0] prod_g_w = diff_g_w * $signed({1'b0, rmw_s2_alpha});
    wire signed [16:0] prod_b_w = diff_b_w * $signed({1'b0, rmw_s2_alpha});

    wire [8:0] add_r_w = {1'b0, rmw_s2_r} + {1'b0, s2_old_r_w};
    wire [8:0] add_g_w = {1'b0, rmw_s2_g} + {1'b0, s2_old_g_w};
    wire [8:0] add_b_w = {1'b0, rmw_s2_b} + {1'b0, s2_old_b_w};

    // Stage 3 combinational (uses rmw_s3_*, rmw_s3_old_*, blend_prod_*_r, blend_add_*_r)
    wire [7:0] s3_old_r_w = rmw_s3_old_rgb[23:16];
    wire [7:0] s3_old_g_w = rmw_s3_old_rgb[15:8];
    wire [7:0] s3_old_b_w = rmw_s3_old_rgb[7:0];

    wire [7:0] s3_blend_sub_r_w = (rmw_s3_old_prio == 8'h00) ? 8'h00 : s3_old_r_w;
    wire [7:0] s3_blend_sub_g_w = (rmw_s3_old_prio == 8'h00) ? 8'h00 : s3_old_g_w;
    wire [7:0] s3_blend_sub_b_w = (rmw_s3_old_prio == 8'h00) ? 8'h00 : s3_old_b_w;

    wire [8:0] alpha_dest_r_w = $signed({1'b0, s3_blend_sub_r_w}) + (blend_prod_r_r >>> 8);
    wire [8:0] alpha_dest_g_w = $signed({1'b0, s3_blend_sub_g_w}) + (blend_prod_g_r >>> 8);
    wire [8:0] alpha_dest_b_w = $signed({1'b0, s3_blend_sub_b_w}) + (blend_prod_b_r >>> 8);

    reg        blend_comb_we;
    reg [7:0]  blend_comb_prio;
    reg [7:0]  blend_comb_r, blend_comb_g, blend_comb_b;

    always @(*) begin
        case (rmw_s3_blend)
            2'b00: begin
                blend_comb_we   = 1'b1;
                blend_comb_prio = rmw_s3_prio;
                blend_comb_r    = rmw_s3_r;
                blend_comb_g    = rmw_s3_g;
                blend_comb_b    = rmw_s3_b;
            end
            2'b01: begin
                blend_comb_we   = 1'b1;
                blend_comb_prio = (rmw_s3_old_prio != 8'h00) ? ((rmw_s3_prio > rmw_s3_old_prio) ? rmw_s3_prio : rmw_s3_old_prio) : rmw_s3_prio;
                if (rmw_s3_old_prio == 8'h00) begin
                    blend_comb_r = rmw_s3_r;
                    blend_comb_g = rmw_s3_g;
                    blend_comb_b = rmw_s3_b;
                end else begin
                    blend_comb_r = blend_add_r_r[8] ? 8'hFF : blend_add_r_r[7:0];
                    blend_comb_g = blend_add_g_r[8] ? 8'hFF : blend_add_g_r[7:0];
                    blend_comb_b = blend_add_b_r[8] ? 8'hFF : blend_add_b_r[7:0];
                end
            end
            2'b10: begin
                blend_comb_we   = 1'b1;
                blend_comb_prio = (rmw_s3_old_prio != 8'h00) ? ((rmw_s3_prio > rmw_s3_old_prio) ? rmw_s3_prio : rmw_s3_old_prio) : rmw_s3_prio;
                if (rmw_s3_old_prio == 8'h00) begin
                    blend_comb_r = rmw_s3_r;
                    blend_comb_g = rmw_s3_g;
                    blend_comb_b = rmw_s3_b;
                end else begin
                    blend_comb_r = blend_add_r_r[8:1];
                    blend_comb_g = blend_add_g_r[8:1];
                    blend_comb_b = blend_add_b_r[8:1];
                end
            end
            2'b11: begin
                if (rmw_s3_alpha == 8'h00) begin
                    blend_comb_we   = 1'b0;
                    blend_comb_prio = rmw_s3_old_prio;
                    blend_comb_r    = s3_old_r_w;
                    blend_comb_g    = s3_old_g_w;
                    blend_comb_b    = s3_old_b_w;
                end else if (rmw_s3_alpha == 8'hFF) begin
                    blend_comb_we   = 1'b1;
                    blend_comb_prio = (rmw_s3_prio > rmw_s3_old_prio) ? rmw_s3_prio : rmw_s3_old_prio;
                    blend_comb_r    = rmw_s3_r;
                    blend_comb_g    = rmw_s3_g;
                    blend_comb_b    = rmw_s3_b;
                end else begin
                    blend_comb_we   = 1'b1;
                    blend_comb_prio = (rmw_s3_old_prio == 8'h00) ? rmw_s3_prio : ((rmw_s3_prio > rmw_s3_old_prio) ? rmw_s3_prio : rmw_s3_old_prio);
                    blend_comb_r    = alpha_dest_r_w[8] ? 8'h00 : alpha_dest_r_w[7:0];
                    blend_comb_g    = alpha_dest_g_w[8] ? 8'h00 : alpha_dest_g_w[7:0];
                    blend_comb_b    = alpha_dest_b_w[8] ? 8'h00 : alpha_dest_b_w[7:0];
                end
            end
        endcase
    end

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            rmw_s1_valid     <= 1'b0;
            rmw_s2_valid     <= 1'b0;
            rmw_s3_valid     <= 1'b0;
            blend_reg_we     <= 1'b0;
            rmw_s1_x         <= 11'd0;
            rmw_s1_r         <= 8'd0;
            rmw_s1_g         <= 8'd0;
            rmw_s1_b         <= 8'd0;
            rmw_s1_alpha     <= 8'd0;
            rmw_s1_prio      <= 8'd0;
            rmw_s1_blend     <= 2'd0;
            rmw_s2_x         <= 11'd0;
            rmw_s2_r         <= 8'd0;
            rmw_s2_g         <= 8'd0;
            rmw_s2_b         <= 8'd0;
            rmw_s2_alpha     <= 8'd0;
            rmw_s2_prio      <= 8'd0;
            rmw_s2_blend     <= 2'd0;
            rmw_s3_x         <= 11'd0;
            rmw_s3_r         <= 8'd0;
            rmw_s3_g         <= 8'd0;
            rmw_s3_b         <= 8'd0;
            rmw_s3_alpha     <= 8'd0;
            rmw_s3_prio      <= 8'd0;
            rmw_s3_blend     <= 2'd0;
            old_rgb_r        <= 24'h000000;
            old_prio_r       <= 8'h00;
            rmw_s3_old_rgb   <= 24'h000000;
            rmw_s3_old_prio  <= 8'h00;
            blend_prod_r_r   <= 17'sd0;
            blend_prod_g_r   <= 17'sd0;
            blend_prod_b_r   <= 17'sd0;
            blend_add_r_r    <= 9'd0;
            blend_add_g_r    <= 9'd0;
            blend_add_b_r    <= 9'd0;
            blend_reg_x      <= 11'd0;
            blend_reg_prio   <= 8'h00;
            blend_reg_rgb    <= 24'h000000;
        end else begin
            // Stage 0 -> Stage 1
            rmw_s1_valid <= rmw_s0_push;
            if (rmw_s0_push) begin
                rmw_s1_x     <= scale_dst_x;
                rmw_s1_r     <= scale_dst_r;
                rmw_s1_g     <= scale_dst_g;
                rmw_s1_b     <= scale_dst_b;
                rmw_s1_alpha <= scale_dst_alpha;
                rmw_s1_prio  <= spr_prio;
                rmw_s1_blend <= spr_blend_mode;
            end

            // Stage 1 -> Stage 2 (latch BRAM/Forwarding old pixel)
            rmw_s2_valid <= rmw_s1_valid;
            if (rmw_s1_valid) begin
                old_rgb_r    <= eff_old_rgb;
                old_prio_r   <= eff_old_prio;
                rmw_s2_x     <= rmw_s1_x;
                rmw_s2_r     <= rmw_s1_r;
                rmw_s2_g     <= rmw_s1_g;
                rmw_s2_b     <= rmw_s1_b;
                rmw_s2_alpha <= rmw_s1_alpha;
                rmw_s2_prio  <= rmw_s1_prio;
                rmw_s2_blend <= rmw_s1_blend;
            end

            // Stage 2 -> Stage 3 (DSP multiply + add)
            rmw_s3_valid <= rmw_s2_valid;
            if (rmw_s2_valid) begin
                blend_prod_r_r  <= prod_r_w;
                blend_prod_g_r  <= prod_g_w;
                blend_prod_b_r  <= prod_b_w;
                blend_add_r_r   <= add_r_w;
                blend_add_g_r   <= add_g_w;
                blend_add_b_r   <= add_b_w;
                rmw_s3_x        <= rmw_s2_x;
                rmw_s3_r        <= rmw_s2_r;
                rmw_s3_g        <= rmw_s2_g;
                rmw_s3_b        <= rmw_s2_b;
                rmw_s3_alpha    <= rmw_s2_alpha;
                rmw_s3_prio     <= rmw_s2_prio;
                rmw_s3_blend    <= rmw_s2_blend;
                rmw_s3_old_rgb  <= old_rgb_r;
                rmw_s3_old_prio <= old_prio_r;
            end

            // Stage 3 -> Stage 4 (register writeback)
            blend_reg_we   <= rmw_s3_valid && blend_comb_we;
            blend_reg_x    <= rmw_s3_x;
            blend_reg_prio <= blend_comb_prio;
            blend_reg_rgb  <= {blend_comb_r, blend_comb_g, blend_comb_b};
        end
    end

    wire scale_step_en = !is_blend || !hazard_stall;
    wire render_wr_en  = is_blend ? blend_reg_we : (scale_dst_valid && scale_dst_opaque);

    // ----------------------------------------------------------------
    // Submodule 4: Q6 Hardware Scaler
    // ----------------------------------------------------------------
    wire        scale_dst_valid;
    wire [10:0] scale_dst_x;
    wire [7:0]  scale_dst_r;
    wire [7:0]  scale_dst_g;
    wire [7:0]  scale_dst_b;
    wire [7:0]  scale_dst_alpha;
    wire        scale_dst_opaque;
    wire        scale_busy;

    sprite_engine_scaler u_scaler (
        .clk        (clk_render),
        .rst_n      (rst_n),

        .start_line (spr_start_line),
        .step_en    (scale_step_en),
        .x_pos      (spr_x),
        .x_scale    (spr_x_scale),
        .smooth_en  (spr_smooth),
        .h_flip     (spr_h_flip),
        .orig_w_px  (spr_w_px),

        .src_valid  (dec_out_valid),
        .src_r      (dec_r),
        .src_g      (dec_g),
        .src_b      (dec_b),
        .src_alpha  (dec_alpha),
        .src_opaque (dec_opaque),
        .src_ack    (scale_src_ack),

        .dst_valid  (scale_dst_valid),
        .dst_x      (scale_dst_x),
        .dst_r      (scale_dst_r),
        .dst_g      (scale_dst_g),
        .dst_b      (scale_dst_b),
        .dst_alpha  (scale_dst_alpha),
        .dst_opaque (scale_dst_opaque),
        .busy       (scale_busy)
    );

    // ----------------------------------------------------------------
    // Submodule 5: Hardware Alpha-Blender (pipelined in RMW above)
    // ----------------------------------------------------------------
    wire [7:0]  eff_old_prio;
    wire [23:0] eff_old_rgb;

    // ----------------------------------------------------------------
    // Submodule 6: Dual Ping-Pong Scanline Buffer
    // ----------------------------------------------------------------
    wire [7:0]  vid_prio;
    wire [23:0] vid_rgb;

    reg [10:0] vid_x_counter;
    wire [10:0] eff_vid_x = (vid_x != 11'd0) ? vid_x : vid_x_counter;
    wire        eff_vid_read_en = vid_read_en;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            vid_x_counter <= 11'd0;
        end else if (line_swap_pulse) begin
            vid_x_counter <= 11'd0;
        end else if (eff_vid_read_en) begin
            vid_x_counter <= vid_x_counter + 11'd1;
        end
    end

    sprite_engine_linebuf u_linebuf (
        .rst_n           (rst_n),

        // Render Write Domain (clk_render)
        .clk_render      (clk_render),
        .line_swap_pulse (line_swap_pulse),
        .clip_xmax       (clip_xmax),

        .wr_en           (render_wr_en),
        .wr_x            (is_blend ? blend_reg_x    : scale_dst_x),
        .wr_prio         (is_blend ? blend_reg_prio : spr_prio),
        .wr_rgb          (is_blend ? blend_reg_rgb  : {scale_dst_r, scale_dst_g, scale_dst_b}),

        .rd_render_x     (scale_dst_x),
        .eff_old_prio    (eff_old_prio),
        .eff_old_rgb     (eff_old_rgb),
        .render_ready    (render_ready),

        // Video Read Domain (clk_vid)
        .clk_vid         (clk_vid),
        .vid_x           (eff_vid_x),
        .vid_read_en     (eff_vid_read_en),
        .vid_prio        (vid_prio),
        .vid_rgb         (vid_rgb)
    );

    // ----------------------------------------------------------------
    // 2-Cycle Pipeline Delay for Denise Video & Occlusion Tap
    // ----------------------------------------------------------------
    reg [23:0] amiga_rgb_d1, amiga_rgb_d2;
    reg        sprsel_d1, sprsel_d2;
    reg        pf_front_d1, pf_front_d2;
    reg        pf_any_d1, pf_any_d2;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            amiga_rgb_d1 <= 24'h000000;
            amiga_rgb_d2 <= 24'h000000;
            sprsel_d1    <= 1'b0;
            sprsel_d2    <= 1'b0;
            pf_front_d1  <= 1'b0;
            pf_front_d2  <= 1'b0;
            pf_any_d1    <= 1'b0;
            pf_any_d2    <= 1'b0;
        end else begin
            amiga_rgb_d1 <= amiga_rgb;
            amiga_rgb_d2 <= amiga_rgb_d1;
            sprsel_d1    <= sprsel_aligned;
            sprsel_d2    <= sprsel_d1;
            pf_front_d1  <= pf_front_opaque;
            pf_front_d2  <= pf_front_d1;
            pf_any_d1    <= pf_any_opaque;
            pf_any_d2    <= pf_any_d1;
        end
    end

    // ----------------------------------------------------------------
    // Submodule 7: Denise Video Output Compositor
    // ----------------------------------------------------------------
    wire [23:0] comp_out_rgb;

    sprite_engine_compositor u_compositor (
        .clk              (clk_vid),
        .rst_n            (rst_n),

        .amiga_rgb        (amiga_rgb_d2),
        .sprsel_aligned   (sprsel_d2),
        .pf_front_opaque  (pf_front_d2),
        .pf_any_opaque    (pf_any_d2),
        .blank_n          (blank_n),

        .sprite_rgb       (vid_rgb),
        .sprite_prio      (vid_prio),
        .sprite_engine_en (dma_engine_en),

        .out_rgb          (comp_out_rgb)
    );

    // ----------------------------------------------------------------
    // Submodule 8: Diagnostic Scanline Raw Pixel Capture Buffer
    // ----------------------------------------------------------------
    wire signed [11:0] cap_target_line;

    // 3-Cycle Pipeline Delay for Scanline Capture alignment with comp_out_rgb
    reg [10:0] cap_x_d1, cap_x_d2, cap_x_d3;
    reg        cap_read_en_d1, cap_read_en_d2, cap_read_en_d3;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            cap_x_d1       <= 11'd0;
            cap_x_d2       <= 11'd0;
            cap_x_d3       <= 11'd0;
            cap_read_en_d1 <= 1'b0;
            cap_read_en_d2 <= 1'b0;
            cap_read_en_d3 <= 1'b0;
        end else begin
            cap_x_d1       <= eff_vid_x;
            cap_x_d2       <= cap_x_d1;
            cap_x_d3       <= cap_x_d2;
            cap_read_en_d1 <= eff_vid_read_en;
            cap_read_en_d2 <= cap_read_en_d1;
            cap_read_en_d3 <= cap_read_en_d2;
        end
    end

    sprite_engine_capture u_capture (
        .rst_n           (rst_n),

        // Video Write Domain (clk_vid)
        .clk_vid         (clk_vid),
        .capture_en      (dma_cap_en),
        .cur_y           (scanline_y),
        .cap_y           (cap_target_line),
        .vid_x           (cap_x_d3),
        .vid_read_en     (cap_read_en_d3),
        .out_rgb         (comp_out_rgb),
        .cap_done        (cap_done),

        // CPU Read Domain (clk_sys)
        .clk_sys         (clk_sys),
        .reg_cs          (reg_cs),
        .reg_we          (reg_we),
        .reg_addr        (reg_addr),
        .reg_wdata       (reg_wdata),
        .reg_rdata       (cap_reg_rdata),
        .cap_target_line (cap_target_line)
    );

    assign out_rgb = comp_out_rgb;

endmodule
