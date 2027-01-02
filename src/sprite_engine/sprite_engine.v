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
`ifdef SPR_USE_DDR3
    // Optional Option-B Upload Write Port ($DFF83C addr, $DFF83E 16-bit BE data)
    input  wire        ext_wr_cap,
    input  wire        ext_wr_busy,
    input  wire        ext_wr_done_pulse,
    input  wire        ext_wr_pll_lock,
    input  wire        ext_wr_calib,
    output wire        ext_wr_req,
    output wire [29:0] ext_wr_byte_addr,
    output wire [63:0] ext_wr_data,
    // Phase 2: Sprite palette write mirror for 720p CLUT8 framebuffer
    output wire        pal_wr_en_out,
    output wire [7:0]  pal_wr_addr_out,
    output wire [23:0] pal_wr_data_out,
`endif

    // Final Composited Video Output
    output wire [23:0] out_rgb
);

    // ----------------------------------------------------------------
    // Register Bus Decoding & Palette Interface
    // ----------------------------------------------------------------
    wire dma_engine_en;
    wire dma_cap_en;
    wire [3:0] dma_addr_mux =
        (reg_addr == 4'd6) ? 4'd3 :
        (reg_addr == 4'd7) ? 4'd4 :
        (reg_addr == 4'd8) ? 4'd5 :
        reg_addr;
    reg  pal_reg_we;

    reg [7:0]  pal_write_addr;
    reg [7:0]  pal_commit_addr;
    reg [23:0] pal_write_data;
    reg        reg_wr_d;
    wire       reg_wr_now   = reg_cs && reg_we;
    wire       reg_wr_pulse = reg_wr_now && !reg_wr_d;
`ifdef SPR_USE_DDR3
    reg        reg_rd_d;
    wire       reg_rd_now   = reg_cs && !reg_we;
    wire       reg_rd_pulse = reg_rd_now && !reg_rd_d;
    reg [29:0] ul_addr;
    reg        ul_phase;
    reg [63:0] ul_buf;
    reg [29:0] ul_wr_addr_sys;
    reg [63:0] ul_wr_data_sys;
    reg        ul_wr_tgl_sys;
    reg        ul_busy_sys;
    reg        ul_done_sys;
    reg        ul_ack_tgl_render;
    reg        ul_wr_pending;
    (* syn_preserve = 1 *) reg ul_wr_s1, ul_wr_s2;
    reg        ul_wr_s3;
    (* syn_preserve = 1 *) reg ul_ack_s1, ul_ack_s2;
    reg        ul_ack_s3;
    (* syn_preserve = 1 *) reg ul_busy_s1, ul_busy_s2;
    (* syn_preserve = 1 *) reg ul_lock_s1, ul_lock_s2;
    (* syn_preserve = 1 *) reg ul_calib_s1, ul_calib_s2;
    wire       ul_busy_comb = ul_busy_sys || ul_busy_s2;
    assign ext_wr_req       = ul_wr_pending;
    assign ext_wr_byte_addr = ul_wr_addr_sys;
    assign ext_wr_data      = ul_wr_data_sys;
    assign pal_wr_en_out    = pal_reg_we;
    assign pal_wr_addr_out  = pal_commit_addr;
    assign pal_wr_data_out  = pal_write_data;
`endif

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
    reg signed [11:0] scanline_y_latched_vid;
    reg signed [11:0] scanline_y_r1, scanline_y_r2;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n)
            scanline_y_latched_vid <= 12'sd0;
        else if (line_swap_pulse)
            scanline_y_latched_vid <= scanline_y;
    end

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
`ifdef SPR_USE_DDR3
            reg_rd_d               <= 1'b0;
            ul_addr                <= 30'd0;
            ul_phase               <= 1'b0;
            ul_buf                 <= 64'd0;
            ul_wr_addr_sys         <= 30'd0;
            ul_wr_data_sys         <= 64'd0;
            ul_wr_tgl_sys          <= 1'b0;
            ul_busy_sys            <= 1'b0;
            ul_done_sys            <= 1'b0;
            ul_ack_s1              <= 1'b0;
            ul_ack_s2              <= 1'b0;
            ul_ack_s3              <= 1'b0;
            ul_busy_s1             <= 1'b0;
            ul_busy_s2             <= 1'b0;
            ul_lock_s1             <= 1'b0;
            ul_lock_s2             <= 1'b0;
            ul_calib_s1            <= 1'b0;
            ul_calib_s2            <= 1'b0;
`endif
        end else begin
            reg_wr_d   <= reg_wr_now;
            pal_reg_we <= 1'b0;
`ifdef SPR_USE_DDR3
            reg_rd_d   <= reg_rd_now;
            ul_ack_s1  <= ul_ack_tgl_render;
            ul_ack_s2  <= ul_ack_s1;
            ul_ack_s3  <= ul_ack_s2;
            ul_busy_s1 <= ext_wr_busy;
            ul_busy_s2 <= ul_busy_s1;
            ul_lock_s1 <= ext_wr_pll_lock;
            ul_lock_s2 <= ul_lock_s1;
            ul_calib_s1 <= ext_wr_calib;
            ul_calib_s2 <= ul_calib_s1;
            if (ul_ack_s2 != ul_ack_s3) begin
                ul_busy_sys <= 1'b0;
                ul_done_sys <= 1'b1;
            end
            if (reg_rd_pulse && reg_addr == 4'd14) begin
                ul_phase <= 1'b0;
            end
`endif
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
`ifdef SPR_USE_DDR3
                end else if (reg_addr == 4'd14) begin
                    if (!ul_phase) begin
                        ul_addr[29:16] <= reg_wdata[13:0];
                        ul_phase       <= 1'b1;
                    end else begin
                        ul_addr[15:0]  <= reg_wdata;
                        ul_phase       <= 1'b0;
                        ul_buf         <= 64'd0;
                    end
                end else if (reg_addr == 4'd15) begin
                    case (ul_addr[2:1])
                        2'd0: ul_buf[63:48] <= reg_wdata;
                        2'd1: ul_buf[47:32] <= reg_wdata;
                        2'd2: ul_buf[31:16] <= reg_wdata;
                        2'd3: begin
                            ul_buf[15:0]   <= reg_wdata;
                            ul_wr_addr_sys <= {ul_addr[29:3], 3'b000};
                            ul_wr_data_sys <= {ul_buf[63:16], reg_wdata};
                            ul_wr_tgl_sys  <= ~ul_wr_tgl_sys;
                            ul_busy_sys    <= 1'b1;
                            ul_done_sys    <= 1'b0;
                        end
                    endcase
                    ul_addr <= ul_addr + 30'd2;
`endif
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
`ifdef SPR_USE_DDR3
            ul_wr_s1          <= 1'b0;
            ul_wr_s2          <= 1'b0;
            ul_wr_s3          <= 1'b0;
            ul_wr_pending     <= 1'b0;
            ul_ack_tgl_render <= 1'b0;
`endif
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
            scanline_y_r1 <= scanline_y_latched_vid;
            scanline_y_r2 <= scanline_y_r1;
`ifdef SPR_USE_DDR3
            ul_wr_s1      <= ul_wr_tgl_sys;
            ul_wr_s2      <= ul_wr_s1;
            ul_wr_s3      <= ul_wr_s2;
            if (ext_wr_done_pulse) begin
                ul_wr_pending     <= 1'b0;
                ul_ack_tgl_render <= ~ul_ack_tgl_render;
            end else if (ul_wr_s2 != ul_wr_s3) begin
                ul_wr_pending     <= 1'b1;
            end
`endif
        end
    end

    wire dma_reg_we_render = (dma_wr_s2 != dma_wr_s3);
    wire vbl_render        = vbl_s2 && !vbl_s3;
    wire sol_render        = sol_s3 && !sol_s4;

    wire [15:0] dma_reg_rdata;
`ifdef SPR_ENABLE_CAPTURE
    wire [15:0] cap_reg_rdata;
    wire        cap_done;
`else
    wire [15:0] cap_reg_rdata = 16'h0000;
    wire        cap_done      = 1'b0;
`endif

    always @(*) begin
        case (reg_addr)
            4'd0: reg_rdata = dma_reg_rdata;          // PTR_H
            4'd1: reg_rdata = dma_reg_rdata;          // PTR_L
            4'd2: reg_rdata = dma_reg_rdata;          // CTRL
            4'd3: reg_rdata = {8'h00, pal_write_addr};
            4'd4: reg_rdata = {8'h00, pal_qa[23:16]};
            4'd5: reg_rdata = pal_qa[15:0];
`ifdef SPR_USE_DDR3
            4'd6: reg_rdata = {dma_reg_rdata[15:5], ul_done_sys, ul_busy_comb, ext_wr_cap, dma_reg_rdata[1:0]};
`else
            4'd6: reg_rdata = dma_reg_rdata;          // STATUS (line_done, frame_overflow, overrun_cnt)
`endif
            4'd7: reg_rdata = dma_reg_rdata;          // PERF_SPR (max_spr_per_line latched at VBlank)
            4'd8: reg_rdata = dma_reg_rdata;          // PERF_CYC (max_line_cyc latched at VBlank)
            4'd9, 4'd10, 4'd11, 4'd12: reg_rdata = cap_reg_rdata;
            4'd13: reg_rdata = {15'd0, cap_done};
`ifdef SPR_USE_DDR3
            4'd14: reg_rdata = ul_addr[15:0];
            4'd15: reg_rdata = {11'd0, ul_calib_s2, ul_lock_s2, ul_done_sys, ul_busy_comb, ext_wr_cap};
`endif
            default: reg_rdata = 16'h0000;
        endcase
    end

    // ----------------------------------------------------------------
    // Submodule 1: Dedicated Banked Sprite Palette (4 x 256 x 24)
    // ----------------------------------------------------------------
    wire [7:0]  dec_pal_addr;
    wire [23:0] dec_pal_data;
    wire [7:0]  dec_pal_addr1, dec_pal_addr2, dec_pal_addr3;
    wire [23:0] dec_pal_data1, dec_pal_data2, dec_pal_data3;
    wire [23:0] pal_qa;

    sprite_engine_palette u_palette (
        .clk_a   (clk_sys),
        .we_a    (pal_reg_we),
        .addr_a  (pal_commit_addr),
        .data_a  (pal_write_data),
        .q_a     (pal_qa),

        .clk_b   (clk_render),
        .addr_b  (dec_pal_addr),
        .q_b     (dec_pal_data),
        .addr_b1 (dec_pal_addr1),
        .q_b1    (dec_pal_data1),
        .addr_b2 (dec_pal_addr2),
        .q_b2    (dec_pal_data2),
        .addr_b3 (dec_pal_addr3),
        .q_b3    (dec_pal_data3)
    );

    // ----------------------------------------------------------------
    // Submodule 2: DMA Descriptor Scanner & DDR3 Burst Master
    // ----------------------------------------------------------------
    wire        sprite_active;
    wire signed [15:0] spr_x;
    wire [5:0]  spr_fmt;
    wire [7:0]  spr_prio;
    wire [7:0]  spr_alpha;
    wire [1:0]  spr_blend_mode;
    wire [11:0] spr_x_scale;
    wire        spr_smooth;
    wire        spr_h_flip;
    wire [14:0] spr_w_px;
    wire        spr_start_line;

    wire [63:0] stream_word64;
    wire        stream_valid;
    wire        stream_ack;
    wire        line_done;

    (* syn_maxfan = 8 *) reg rmw_s1_valid, rmw_s2_valid;
    reg         rmw_s3_valid;
    reg         blend_reg_we;
    wire        rmw_busy      = rmw_s1_valid || rmw_s2_valid || rmw_s3_valid || blend_reg_we;
    wire        pipeline_idle = (fifo_count == 3'd0) && !s0_valid && !dec_in_valid && !dec_out_valid && !scale_busy && !q1_valid && !q2_valid;
    reg         pipeline_idle_r;
    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n)              pipeline_idle_r <= 1'b1;
        else if (spr_start_line) pipeline_idle_r <= 1'b0;
        else                     pipeline_idle_r <= pipeline_idle;
    end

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
`ifdef SPR_USE_DDR3
        .y_mode_720p       (clip_xmax == 11'd1280),
`endif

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
        .spr_start_line    (spr_start_line),

        .stream_word64     (stream_word64),
        .stream_valid      (stream_valid),
        .stream_ack        (stream_ack),
        .render_ready      (render_ready && pipeline_idle_r),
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

    function [6:0] get_word64_px_unp(input [5:0] fmt);
        case (fmt)
            6'd0:         get_word64_px_unp = 7'd64; // CLUT1
            6'd1:         get_word64_px_unp = 7'd32; // CLUT2
            6'd2:         get_word64_px_unp = 7'd21; // CLUT3
            6'd3:         get_word64_px_unp = 7'd16; // CLUT4
            6'd4:         get_word64_px_unp = 7'd12; // CLUT5
            6'd5:         get_word64_px_unp = 7'd10; // CLUT6
            6'd6:         get_word64_px_unp = 7'd9;  // CLUT7
            6'd7:         get_word64_px_unp = 7'd8;  // CLUT8
            6'd8:         get_word64_px_unp = 7'd4;  // RGB565
            6'd9:         get_word64_px_unp = 7'd2;  // ARGB32
            6'd16, 6'd17: get_word64_px_unp = 7'd16; // HAM_32BIT_53535353, HAM_32BIT_63436343
            6'd18, 6'd19: get_word64_px_unp = 7'd14; // HAM_32BIT_5454545, HAM_32BIT_6454544
            6'd20, 6'd21: get_word64_px_unp = 7'd12; // HAM_32BIT_655655, HAM_32BIT_646565
            6'd22, 6'd23,
            6'd32:        get_word64_px_unp = 7'd10; // HAM_32BIT_85865, HAM_32BIT_86666, HAM_Alpha_2_63535
            6'd24, 6'd25,
            6'd33, 6'd34,
            6'd35:        get_word64_px_unp = 7'd8;  // HAM08, HAM_32BIT_12686_D, HAM_Alpha_3/4
            6'd26:        get_word64_px_unp = 7'd5;  // HAM_64BIT_1612121212
            6'd27, 6'd37,
            6'd38:        get_word64_px_unp = 7'd4;  // HAM_32BIT_1616, HAM_Alpha_4_12_12, HAM_Alpha_4_16_8d
            6'd36:        get_word64_px_unp = 7'd6;  // HAM_Alpha_4_866
            default:      get_word64_px_unp = 7'd8;
        endcase
    endfunction

    reg [63:0] shreg_data;
    reg [5:0]  cur_bw_r;
    reg [5:0]  cur_shift_r;
    reg        s0_valid;
    reg [5:0]  s0_bw;
    reg [31:0] s0_raw_code;
    reg [1:0]  s0_alpha_mode;
    reg [3:0]  s0_alpha_raw;

    reg        dec_in_valid;
    reg        line_is_clut;
    reg        line_is_rgb565;
    reg        line_is_argb32;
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

    function [5:0] calc_dec_bw(input [5:0] fmt, input [2:0] px_idx);
        if (fmt[5:3] == 3'b000) begin
            calc_dec_bw = {3'd0, fmt[2:0]} + 6'd1; // CLUT 1..8
        end else case (fmt)
            6'd8:         calc_dec_bw = 6'd16; // RGB565
            6'd9:         calc_dec_bw = 6'd32; // ARGB32
            6'd16, 6'd35: calc_dec_bw = px_idx[0] ? 6'd3 : 6'd5; // 5-3-5-3
            6'd17, 6'd34: case (px_idx[1:0])                     // 6-3-4-3
                2'd0: calc_dec_bw = 6'd6;
                2'd1: calc_dec_bw = 6'd3;
                2'd2: calc_dec_bw = 6'd4;
                2'd3: calc_dec_bw = 6'd3;
            endcase
            6'd18:        calc_dec_bw = px_idx[0] ? 6'd4 : 6'd5; // 5-4-5-4-5-4-5
            6'd19: case (px_idx[2:0])                            // 6-4-5-4-5-4-4
                3'd0:       calc_dec_bw = 6'd6;
                3'd2, 3'd4: calc_dec_bw = 6'd5;
                default:    calc_dec_bw = 6'd4;
            endcase
            6'd20:        calc_dec_bw = (px_idx == 3'd0) ? 6'd6 : 6'd5; // 6-5-5
            6'd21: case (px_idx[2:0])                            // 6-4-6-5-6-5
                3'd0, 3'd2, 3'd4: calc_dec_bw = 6'd6;
                3'd1:             calc_dec_bw = 6'd4;
                default:          calc_dec_bw = 6'd5;
            endcase
            6'd22: case (px_idx[2:0])                            // 8-5-8-6-5
                3'd0, 3'd2: calc_dec_bw = 6'd8;
                3'd3:       calc_dec_bw = 6'd6;
                default:    calc_dec_bw = 6'd5;
            endcase
            6'd23:        calc_dec_bw = (px_idx == 3'd0) ? 6'd8 : 6'd6; // 8-6-6-6-6
            6'd24:        calc_dec_bw = 6'd8;  // HAM08
            6'd25: case (px_idx[1:0])                            // HAM_32BIT_12686_D: 12-6-8-6
                2'd0: calc_dec_bw = 6'd12;
                2'd1: calc_dec_bw = 6'd6;
                2'd2: calc_dec_bw = 6'd8;
                2'd3: calc_dec_bw = 6'd6;
            endcase
            6'd26:        calc_dec_bw = (px_idx == 3'd0) ? 6'd16 : 6'd12; // 16-12-12-12-12
            6'd27:        calc_dec_bw = 6'd16; // HAM_32BIT_1616
            6'd32: case (px_idx[2:0])                            // 6-3-5-3-5
                3'd0:       calc_dec_bw = 6'd6;
                3'd1, 3'd3: calc_dec_bw = 6'd3;
                default:    calc_dec_bw = 6'd5;
            endcase
            6'd33:        calc_dec_bw = px_idx[0] ? 6'd4 : 6'd6; // 6-4-6-4
            6'd36:        calc_dec_bw = (px_idx == 3'd0) ? 6'd8 : 6'd6; // 8-6-6
            6'd37:        calc_dec_bw = 6'd12; // HAM_Alpha_4_12_12
            6'd38:        calc_dec_bw = px_idx[0] ? 6'd8 : 6'd16; // HAM_Alpha_4_16_8d
            default:      calc_dec_bw = 6'd8;
        endcase
    endfunction

    reg [6:0] line_px_per_w;
    reg [2:0] line_sub_max;
    reg [1:0] line_ham_alpha;
    reg [2:0] line_ham_alpha_bits;
    reg [5:0] line_first_bw;
    reg [5:0] line_first_shift;

    reg [2:0] start_sub_max_comb;
    always @(*) begin
        case (spr_fmt)
            6'd16, 6'd33,
            6'd35, 6'd38: start_sub_max_comb = 3'd1;
            6'd20, 6'd36: start_sub_max_comb = 3'd2;
            6'd17, 6'd25,
            6'd34:        start_sub_max_comb = 3'd3;
            6'd22, 6'd23,
            6'd26, 6'd32: start_sub_max_comb = 3'd4;
            6'd21:        start_sub_max_comb = 3'd5;
            6'd18, 6'd19: start_sub_max_comb = 3'd6;
            default:      start_sub_max_comb = 3'd0;
        endcase
    end

    wire [1:0] start_ham_alpha_comb = !spr_fmt[5] ? 2'd0 :
                                      (spr_fmt == 6'd32) ? 2'd1 :
                                      (spr_fmt == 6'd33) ? 2'd2 : 2'd3;
    wire [2:0] start_ham_alpha_bits_comb = (start_ham_alpha_comb == 2'd1) ? 3'd2 :
                                           (start_ham_alpha_comb == 2'd2) ? 3'd3 :
                                           (start_ham_alpha_comb == 2'd3) ? 3'd4 : 3'd0;
    wire [5:0] first_bw_comb = calc_dec_bw(spr_fmt, 3'd0);

    wire [2:0] next_sub_px_cnt = (sub_px_cnt == line_sub_max) ? 3'd0 : (sub_px_cnt + 3'd1);
    wire [5:0] next_bw_comb    = calc_dec_bw(spr_fmt, next_sub_px_cnt);

    // DMA flow control: leave 1-word headroom for registered stream_valid in flight
    assign stream_ack = (fifo_count < 3'd3) || spr_start_line;

    reg        fast_clut8_quad;
    reg [11:0] q0_x;
    reg        q1_valid;
    reg        q1_in_bounds;
    reg [10:0] q1_x;
    reg [3:0]  q1_opaque;
    reg        q2_valid;
    reg [10:0] q2_x;
    reg [7:0]  q2_prio;
    reg [3:0]  q2_we_mask;
    reg [23:0] q2_rgb0, q2_rgb1, q2_rgb2, q2_rgb3;

    wire fifo_push   = stream_valid;
    wire fifo_pop    = (word_px_rem == 7'd0) && (fifo_count > 3'd0);
    wire q0_fire     = fast_clut8_quad && (word_px_rem != 7'd0);
    wire shift_pixel = !fast_clut8_quad && (word_px_rem > 7'd0) && scale_src_ack;

    wire [63:0] shreg_ham = (line_ham_alpha == 2'd1) ? (shreg_data << 2) :
                            (line_ham_alpha == 2'd2) ? (shreg_data << 3) :
                            (line_ham_alpha == 2'd3) ? (shreg_data << 4) : shreg_data;

    reg [31:0] raw_code_comb;
    always @(*) begin
        case (cur_bw_r)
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

    // Stage 0 Palette Read (1-cycle BRAM latency aligns with s0_valid -> Stage 1 HAM25 / Q0 -> Q1)
    assign dec_pal_addr  = fast_clut8_quad ? shreg_data[63:56] : raw_code_comb[7:0];
    assign dec_pal_addr1 = shreg_data[55:48];
    assign dec_pal_addr2 = shreg_data[47:40];
    assign dec_pal_addr3 = shreg_data[39:32];

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            fifo_wr_ptr   <= 2'd0;
            fifo_rd_ptr   <= 2'd0;
            fifo_count    <= 3'd0;
            shreg_data    <= 64'd0;
            cur_bw_r      <= 6'd8;
            cur_shift_r   <= 6'd8;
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
            line_px_per_w       <= 7'd8;
            line_sub_max        <= 3'd0;
            line_ham_alpha      <= 2'd0;
            line_ham_alpha_bits <= 3'd0;
            line_first_bw       <= 6'd8;
            line_first_shift    <= 6'd8;
            line_is_clut        <= 1'b1;
            line_is_rgb565      <= 1'b0;
            line_is_argb32      <= 1'b0;
            fast_clut8_quad     <= 1'b0;
            q0_x                <= 12'd0;
            q1_valid            <= 1'b0;
            q1_in_bounds        <= 1'b0;
            q1_x                <= 11'd0;
            q1_opaque           <= 4'd0;
            q2_valid            <= 1'b0;
            q2_x                <= 11'd0;
            q2_prio             <= 8'd0;
            q2_we_mask          <= 4'd0;
            q2_rgb0             <= 24'd0;
            q2_rgb1             <= 24'd0;
            q2_rgb2             <= 24'd0;
            q2_rgb3             <= 24'd0;
        end else if (spr_start_line) begin
            fifo_wr_ptr   <= 2'd0;
            fifo_rd_ptr   <= 2'd0;
            fifo_count    <= 3'd0;
            shreg_data    <= 64'd0;
            cur_bw_r      <= 6'd8;
            cur_shift_r   <= 6'd8;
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
            line_px_per_w       <= get_word64_px_unp(spr_fmt);
            line_sub_max        <= start_sub_max_comb;
            line_ham_alpha      <= start_ham_alpha_comb;
            line_ham_alpha_bits <= start_ham_alpha_bits_comb;
            line_first_bw       <= first_bw_comb;
            line_first_shift    <= first_bw_comb + {3'd0, start_ham_alpha_bits_comb};
            line_is_clut        <= (spr_fmt[5:3] == 3'b000);
            line_is_rgb565      <= (spr_fmt == 6'd8);
            line_is_argb32      <= (spr_fmt == 6'd9);
            fast_clut8_quad     <= (spr_fmt == 6'd7) && (spr_x_scale == 12'd64) && !spr_h_flip &&
                                   ((spr_blend_mode == 2'b00) || ((spr_blend_mode == 2'b11) && (spr_alpha == 8'hFF))) &&
                                   (spr_x[15:11] == 5'd0) && (spr_x[1:0] == 2'b00) && (spr_w_px[1:0] == 2'b00);
            q0_x                <= {1'b0, spr_x[10:0]};
            q1_valid            <= 1'b0;
            q1_in_bounds        <= 1'b0;
            q1_x                <= 11'd0;
            q1_opaque           <= 4'd0;
            q2_valid            <= 1'b0;
            q2_we_mask          <= 4'd0;
        end else begin
            s0_valid     <= 1'b0;
            dec_in_valid <= 1'b0;
            q1_valid     <= 1'b0;
            q2_valid     <= q1_valid;
            if (q1_valid) begin
                q2_x       <= q1_x;
                q2_prio    <= spr_prio;
                q2_rgb0    <= dec_pal_data;
                q2_rgb1    <= dec_pal_data1;
                q2_rgb2    <= dec_pal_data2;
                q2_rgb3    <= dec_pal_data3;
                q2_we_mask <= {
                    q1_in_bounds && q1_opaque[3] && ((eff_old_prio_b3 == 8'h00) || (spr_prio >= eff_old_prio_b3)),
                    q1_in_bounds && q1_opaque[2] && ((eff_old_prio_b2 == 8'h00) || (spr_prio >= eff_old_prio_b2)),
                    q1_in_bounds && q1_opaque[1] && ((eff_old_prio_b1 == 8'h00) || (spr_prio >= eff_old_prio_b1)),
                    q1_in_bounds && q1_opaque[0] && ((eff_old_prio_b0 == 8'h00) || (spr_prio >= eff_old_prio_b0))
                };
            end else begin
                q2_we_mask <= 4'd0;
            end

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
                word_px_rem <= line_px_per_w;
                sub_px_cnt  <= 3'd0;
                cur_bw_r    <= line_first_bw;
                cur_shift_r <= line_first_shift;
                fifo_rd_ptr <= fifo_rd_ptr + 2'd1;
            end else if (q0_fire) begin
                q1_valid     <= 1'b1;
                q1_in_bounds <= !q0_x[11];
                q1_x         <= q0_x[10:0];
                q1_opaque    <= {
                    (shreg_data[39:32] != 8'd0),
                    (shreg_data[47:40] != 8'd0),
                    (shreg_data[55:48] != 8'd0),
                    (shreg_data[63:56] != 8'd0)
                };
                shreg_data   <= shreg_data << 32;
                word_px_rem  <= word_px_rem - 7'd4;
                q0_x         <= q0_x + 12'd4;
            end else if (shift_pixel) begin
                s0_raw_code   <= raw_code_comb;
                s0_bw         <= cur_bw_r;
                s0_alpha_mode <= line_ham_alpha;
                s0_alpha_raw  <= shreg_data[63:60];
                s0_valid      <= 1'b1;
                shreg_data    <= shreg_data << cur_shift_r;
                word_px_rem   <= word_px_rem - 7'd1;
                sub_px_cnt    <= next_sub_px_cnt;
                cur_bw_r      <= next_bw_comb;
                cur_shift_r   <= next_bw_comb + {3'd0, line_ham_alpha_bits};
            end

            // Stage 1: Pack all formats + Palette into universal HAM25 ({bit24, RGB24/3x8b-Delta})
            if (s0_valid) begin
                dec_in_valid      <= 1'b1;
                dec_in_alpha_mode <= s0_alpha_mode;
                dec_in_alpha_raw  <= s0_alpha_raw;
                if (line_is_clut && (s0_raw_code == 32'h0)) begin
                    // CLUT 1..8 index 0 = transparent
                    dec_ham31     <= {1'b1, 6'd0, 24'h000000};
                    dec_in_alpha  <= 8'h00;
                    dec_in_opaque <= 1'b0;
                end else if (line_is_rgb565 && (s0_raw_code[15:0] == 16'hF81F)) begin
                    // RGB565 magic-pink 0xF81F = transparent (0x0000 black is opaque)
                    dec_ham31     <= {1'b1, 6'd0, 24'h000000};
                    dec_in_alpha  <= 8'h00;
                    dec_in_opaque <= 1'b0;
                end else if (line_is_clut) begin
                    // CLUT 1..8
                    dec_ham31     <= {1'b1, 6'd0, dec_pal_data};
                    dec_in_alpha  <= spr_alpha;
                    dec_in_opaque <= 1'b1;
                end else if (line_is_rgb565) begin
                    // RGB565 Direct
                    dec_ham31     <= {1'b1, 6'd0, s0_raw_code[15:11], 3'b000, s0_raw_code[10:5], 2'b00, s0_raw_code[4:0], 3'b000};
                    dec_in_alpha  <= spr_alpha;
                    dec_in_opaque <= 1'b1;
                end else if (line_is_argb32) begin
                    // ARGB32 Direct (global_alpha * pixel_alpha in u_decoder)
                    dec_ham31     <= {1'b1, 6'd0, s0_raw_code[23:0]};
                    dec_in_alpha  <= s0_raw_code[31:24];
                    dec_in_opaque <= (s0_raw_code[31:24] != 8'h00);
                end else begin: s1_ham_blk
                    reg        is_delta_px;
                    reg signed [5:0] raw_dr, raw_dg, raw_db;
                    reg [4:0]  raw_mult;
                    reg [23:0] anc_rgb;

                    is_delta_px = 1'b0;
                    raw_dr      = 6'sd0;
                    raw_dg      = 6'sd0;
                    raw_db      = 6'sd0;
                    raw_mult    = 5'd4;
                    anc_rgb     = dec_pal_data;

                    if (spr_fmt == 6'd25) begin
                        // HAM_32BIT_12686_D: 12b RGB444 anchor + 6b/8b pure 4-step delta
                        if (s0_bw == 6'd12) begin
                            anc_rgb = {
                                {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                {s0_raw_code[6:3], 4'b0000},
                                {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}
                            };
                        end else if (s0_bw == 6'd6) begin
                            is_delta_px = 1'b1;
                            raw_mult    = ham_turbo_mult(s0_raw_code[5:4]);
                            raw_dr      = s0_raw_code[3] ? 6'sd1 : -6'sd1;
                            raw_dg      = ham_two_delta(s0_raw_code[2:1]);
                            raw_db      = s0_raw_code[0] ? 6'sd1 : -6'sd1;
                        end else begin
                            is_delta_px = 1'b1;
                            raw_mult    = ham_turbo_mult(s0_raw_code[7:6]);
                            raw_dr      = ham_two_delta(s0_raw_code[5:4]);
                            raw_dg      = ham_two_delta(s0_raw_code[3:2]);
                            raw_db      = ham_two_delta(s0_raw_code[1:0]);
                        end
                    end else if (spr_fmt == 6'd26 || spr_fmt == 6'd27 || spr_fmt == 6'd37 || spr_fmt == 6'd38) begin
                        // HAM16 (5-5-4x2), HAM12, or HAM08_DELTA (fmt 38 px 1)
                        if (s0_bw == 6'd16) begin
                            if (!s0_raw_code[15]) begin
                                anc_rgb = {s0_raw_code[14:10], 3'b000, s0_raw_code[9:5], 3'b000, s0_raw_code[4:0], 3'b000};
                            end else begin
                                is_delta_px = 1'b1;
                                raw_mult    = s0_raw_code[14] ? 5'd16 : 5'd4;
                                raw_dr      = {s0_raw_code[13], s0_raw_code[13:9]};
                                raw_dg      = {s0_raw_code[8],  s0_raw_code[8:4]};
                                raw_db      = {s0_raw_code[3],  s0_raw_code[3:0], 1'b0}; // 4-bit x2
                            end
                        end else if (s0_bw == 6'd12) begin
                            if (!s0_raw_code[11]) begin
                                anc_rgb = {
                                    {s0_raw_code[9:7], s0_raw_code[10], 4'b0000},
                                    {s0_raw_code[6:3], 4'b0000},
                                    {s0_raw_code[2:0], s0_raw_code[10], 4'b0000}
                                };
                            end else begin
                                is_delta_px = 1'b1;
                                raw_mult    = s0_raw_code[10] ? 5'd16 : 5'd4;
                                raw_dr      = {{3{s0_raw_code[9]}}, s0_raw_code[9:7]};
                                raw_dg      = {{2{s0_raw_code[6]}}, s0_raw_code[6:3]};
                                raw_db      = {{3{s0_raw_code[2]}}, s0_raw_code[2:0]};
                            end
                        end else begin
                            // fmt 38 px 1: HAM08_DELTA
                            is_delta_px = 1'b1;
                            raw_mult    = ham_turbo_mult(s0_raw_code[7:6]);
                            raw_dr      = ham_two_delta(s0_raw_code[5:4]);
                            raw_dg      = ham_two_delta(s0_raw_code[3:2]);
                            raw_db      = ham_two_delta(s0_raw_code[1:0]);
                        end
                    end else begin
                        // Standard HAM03/04/05/06/08 sub-formats (shared across fmt 16..24 & 32..36)
                        case (s0_bw)
                            6'd3: if (s0_raw_code[2]) begin
                                is_delta_px = 1'b1;
                                raw_mult    = 5'd4;
                                raw_dr      = s0_raw_code[1] ? 6'sd2 : -6'sd2;
                                raw_dg      = s0_raw_code[0] ? 6'sd2 : -6'sd2;
                                raw_db      = s0_raw_code[1] ? 6'sd2 : -6'sd2;
                            end
                            6'd4: if (s0_raw_code[3]) begin
                                is_delta_px = 1'b1;
                                raw_mult    = 5'd4;
                                raw_dr      = s0_raw_code[2] ? 6'sd2 : -6'sd2;
                                raw_dg      = s0_raw_code[1] ? 6'sd2 : -6'sd2;
                                raw_db      = s0_raw_code[0] ? 6'sd2 : -6'sd2;
                            end
                            6'd5: if (s0_raw_code[4]) begin
                                is_delta_px = 1'b1;
                                raw_mult    = s0_raw_code[3] ? 5'd16 : 5'd4;
                                raw_dr      = s0_raw_code[2] ? 6'sd1 : -6'sd1;
                                raw_dg      = s0_raw_code[1] ? 6'sd1 : -6'sd1;
                                raw_db      = s0_raw_code[0] ? 6'sd1 : -6'sd1;
                            end
                            6'd6: if (s0_raw_code[5]) begin
                                is_delta_px = 1'b1;
                                raw_mult    = s0_raw_code[4] ? 5'd16 : 5'd4;
                                raw_dr      = s0_raw_code[3] ? 6'sd1 : -6'sd1;
                                raw_dg      = ham_two_delta(s0_raw_code[2:1]);
                                raw_db      = s0_raw_code[0] ? 6'sd1 : -6'sd1;
                            end
                            default: if (s0_raw_code[7]) begin
                                is_delta_px = 1'b1;
                                raw_mult    = s0_raw_code[6] ? 5'd16 : 5'd4;
                                raw_dr      = ham_two_delta(s0_raw_code[5:4]);
                                raw_dg      = ham_two_delta(s0_raw_code[3:2]);
                                raw_db      = ham_two_delta(s0_raw_code[1:0]);
                            end
                        endcase
                    end

                    if (is_delta_px) begin
                        dec_ham31 <= {1'b0,
                            ham_scale_s10(raw_dr, raw_mult),
                            ham_scale_s10(raw_dg, raw_mult),
                            ham_scale_s10(raw_db, raw_mult)};
                    end else begin
                        dec_ham31 <= {1'b1, 6'd0, anc_rgb};
                    end
                    dec_in_alpha  <= spr_alpha;
                    dec_in_opaque <= 1'b1;
                end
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
        .global_alpha  (spr_alpha),
        .use_global_mul((spr_fmt == 6'd9) || spr_fmt[5]),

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
    // Always run through the 4-stage 1-px/clk RMW pipeline so 8-bit Z-priority
    // (spr_prio >= old_prio) is enforced uniformly for all blend modes (00..11).
    wire is_blend = 1'b1;

    (* syn_maxfan = 8 *) reg [10:0] rmw_s1_x, rmw_s2_x;
    reg [10:0] rmw_s3_x, blend_reg_x;
    reg [7:0]  rmw_s1_r, rmw_s1_g, rmw_s1_b, rmw_s1_alpha, rmw_s1_prio;
    reg [1:0]  rmw_s1_blend;
    reg [7:0]  rmw_s2_r, rmw_s2_g, rmw_s2_b, rmw_s2_alpha, rmw_s2_prio;
    reg [1:0]  rmw_s2_blend;
    reg [7:0]  rmw_s3_r, rmw_s3_g, rmw_s3_b, rmw_s3_alpha, rmw_s3_prio;
    reg [1:0]  rmw_s3_blend;

    reg [23:0] old_rgb_r, rmw_s3_old_rgb;
    reg [7:0]  old_prio_r, rmw_s3_old_prio;
    reg [7:0]  old_prio_b0_r, old_prio_b1_r, old_prio_b2_r, old_prio_b3_r;
    reg [7:0]  rmw_s3_old_prio_b0, rmw_s3_old_prio_b1, rmw_s3_old_prio_b2, rmw_s3_old_prio_b3;
    reg        rmw_s1_pair, rmw_s2_pair, rmw_s3_pair;
    reg        rmw_s1_quad, rmw_s2_quad, rmw_s3_quad;
    reg        blend_reg_pair, blend_reg_quad;
    reg [3:0]  blend_reg_we_mask;
    (* syn_maxfan = 8 *) reg old_prio_nz_r;
    reg signed [16:0] blend_prod_r_r, blend_prod_g_r, blend_prod_b_r;
    reg [8:0]  blend_add_r_r, blend_add_g_r, blend_add_b_r;
    reg [7:0]  blend_reg_prio;
    reg [23:0] blend_reg_rgb;

    wire hazard_stall = is_blend && scale_dst_valid && scale_dst_opaque &&
                        ((rmw_s1_valid && ((rmw_s1_quad || scale_dst_quad) ? (rmw_s1_x[10:2] == scale_dst_x[10:2]) :
                                           (rmw_s1_pair || scale_dst_pair) ? (rmw_s1_x[10:1] == scale_dst_x[10:1]) :
                                                                             (rmw_s1_x == scale_dst_x))) ||
                         (rmw_s2_valid && ((rmw_s2_quad || scale_dst_quad) ? (rmw_s2_x[10:2] == scale_dst_x[10:2]) :
                                           (rmw_s2_pair || scale_dst_pair) ? (rmw_s2_x[10:1] == scale_dst_x[10:1]) :
                                                                             (rmw_s2_x == scale_dst_x))));
    wire rmw_s0_push  = is_blend && scale_dst_valid && scale_dst_opaque && !hazard_stall;

    // Stage 2 combinational (uses rmw_s2_* and old_rgb_r/old_prio_r)
    wire [7:0] s2_old_r_w = old_rgb_r[23:16];
    wire [7:0] s2_old_g_w = old_rgb_r[15:8];
    wire [7:0] s2_old_b_w = old_rgb_r[7:0];

    wire [7:0] s2_blend_sub_r_w = old_prio_nz_r ? s2_old_r_w : 8'h00;
    wire [7:0] s2_blend_sub_g_w = old_prio_nz_r ? s2_old_g_w : 8'h00;
    wire [7:0] s2_blend_sub_b_w = old_prio_nz_r ? s2_old_b_w : 8'h00;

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
        if ((rmw_s3_old_prio != 8'h00) && (rmw_s3_prio < rmw_s3_old_prio)) begin
            // Lower-priority sprite pixel: keep existing higher-priority pixel untouched
            blend_comb_we   = 1'b0;
            blend_comb_prio = rmw_s3_old_prio;
            blend_comb_r    = s3_old_r_w;
            blend_comb_g    = s3_old_g_w;
            blend_comb_b    = s3_old_b_w;
        end else case (rmw_s3_blend)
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
            blend_reg_we_mask <= 4'b0000;
            blend_reg_pair   <= 1'b0;
            blend_reg_quad   <= 1'b0;
            rmw_s1_pair      <= 1'b0;
            rmw_s2_pair      <= 1'b0;
            rmw_s3_pair      <= 1'b0;
            rmw_s1_quad      <= 1'b0;
            rmw_s2_quad      <= 1'b0;
            rmw_s3_quad      <= 1'b0;
            old_prio_b0_r    <= 8'h00;
            old_prio_b1_r    <= 8'h00;
            old_prio_b2_r    <= 8'h00;
            old_prio_b3_r    <= 8'h00;
            rmw_s3_old_prio_b0 <= 8'h00;
            rmw_s3_old_prio_b1 <= 8'h00;
            rmw_s3_old_prio_b2 <= 8'h00;
            rmw_s3_old_prio_b3 <= 8'h00;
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
            old_prio_nz_r    <= 1'b0;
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
                rmw_s1_pair  <= scale_dst_pair;
                rmw_s1_quad  <= scale_dst_quad;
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
                old_rgb_r     <= eff_old_rgb;
                old_prio_r    <= eff_old_prio;
                old_prio_b0_r <= eff_old_prio_b0;
                old_prio_b1_r <= eff_old_prio_b1;
                old_prio_b2_r <= eff_old_prio_b2;
                old_prio_b3_r <= eff_old_prio_b3;
                old_prio_nz_r <= (eff_old_prio != 8'h00);
                rmw_s2_pair   <= rmw_s1_pair;
                rmw_s2_quad   <= rmw_s1_quad;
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
                rmw_s3_pair        <= rmw_s2_pair;
                rmw_s3_quad        <= rmw_s2_quad;
                rmw_s3_x           <= rmw_s2_x;
                rmw_s3_r           <= rmw_s2_r;
                rmw_s3_g           <= rmw_s2_g;
                rmw_s3_b           <= rmw_s2_b;
                rmw_s3_alpha       <= rmw_s2_alpha;
                rmw_s3_prio        <= rmw_s2_prio;
                rmw_s3_blend       <= rmw_s2_blend;
                rmw_s3_old_rgb     <= old_rgb_r;
                rmw_s3_old_prio    <= old_prio_r;
                rmw_s3_old_prio_b0 <= old_prio_b0_r;
                rmw_s3_old_prio_b1 <= old_prio_b1_r;
                rmw_s3_old_prio_b2 <= old_prio_b2_r;
                rmw_s3_old_prio_b3 <= old_prio_b3_r;
            end

            // Stage 3 -> Stage 4 (register writeback; independent per-bank prio check for pair/quad)
            blend_reg_we <= rmw_s3_valid && blend_comb_we;
            if (rmw_s3_valid && (rmw_s3_quad || rmw_s3_pair) &&
                ((rmw_s3_blend == 2'b00) || ((rmw_s3_blend == 2'b11) && (rmw_s3_alpha == 8'hFF)))) begin
                blend_reg_we_mask <= {
                    (rmw_s3_quad ||  rmw_s3_x[1]) && ((rmw_s3_old_prio_b3 == 8'h00) || (rmw_s3_prio >= rmw_s3_old_prio_b3)),
                    (rmw_s3_quad ||  rmw_s3_x[1]) && ((rmw_s3_old_prio_b2 == 8'h00) || (rmw_s3_prio >= rmw_s3_old_prio_b2)),
                    (rmw_s3_quad || !rmw_s3_x[1]) && ((rmw_s3_old_prio_b1 == 8'h00) || (rmw_s3_prio >= rmw_s3_old_prio_b1)),
                    (rmw_s3_quad || !rmw_s3_x[1]) && ((rmw_s3_old_prio_b0 == 8'h00) || (rmw_s3_prio >= rmw_s3_old_prio_b0))
                };
            end else begin
                blend_reg_we_mask <= 4'b0000;
            end
            blend_reg_pair <= rmw_s3_pair;
            blend_reg_quad <= rmw_s3_quad;
            blend_reg_x    <= rmw_s3_x;
            blend_reg_prio <= rmw_s3_pair ? rmw_s3_prio : blend_comb_prio;
            blend_reg_rgb  <= rmw_s3_pair ? {rmw_s3_r, rmw_s3_g, rmw_s3_b} : {blend_comb_r, blend_comb_g, blend_comb_b};
        end
    end

    wire scale_step_en = !is_blend || !hazard_stall;
    wire render_wr_en  = is_blend ? blend_reg_we : (scale_dst_valid && scale_dst_opaque);

    // ----------------------------------------------------------------
    // Submodule 4: Q6 Hardware Scaler
    // ----------------------------------------------------------------
    wire        scale_dst_valid;
    wire        scale_dst_pair;
    wire        scale_dst_quad;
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
        .pair_en    ((spr_blend_mode == 2'b00) || (spr_blend_mode == 2'b11)),
        .pair_always_opaque (spr_blend_mode == 2'b00),
        .orig_w_px  (spr_w_px),

        .src_valid  (dec_out_valid),
        .src_r      (dec_r),
        .src_g      (dec_g),
        .src_b      (dec_b),
        .src_alpha  (dec_alpha),
        .src_opaque (dec_opaque),
        .src_ack    (scale_src_ack),

        .dst_valid  (scale_dst_valid),
        .dst_pair   (scale_dst_pair),
        .dst_quad   (scale_dst_quad),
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
    wire [7:0]  eff_old_prio_b0, eff_old_prio_b1, eff_old_prio_b2, eff_old_prio_b3;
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

        .wr_en           (fast_clut8_quad ? (q2_valid && (q2_we_mask != 4'b0000)) : render_wr_en),
        .wr_pair         (fast_clut8_quad ? 1'b0                                   : blend_reg_pair),
        .wr_quad         (fast_clut8_quad ? 1'b1                                   : blend_reg_quad),
        .wr_we_mask      (fast_clut8_quad ? (q2_valid ? q2_we_mask : 4'b0000)      : blend_reg_we_mask),
        .wr_x            (fast_clut8_quad ? q2_x                                   : (is_blend ? blend_reg_x    : scale_dst_x)),
        .wr_prio         (fast_clut8_quad ? q2_prio                                : (is_blend ? blend_reg_prio : spr_prio)),
        .wr_rgb          (fast_clut8_quad ? q2_rgb0                                : (is_blend ? blend_reg_rgb  : {scale_dst_r, scale_dst_g, scale_dst_b})),
        .wr_distinct_rgb (fast_clut8_quad),
        .wr_rgb_b1       (q2_rgb1),
        .wr_rgb_b2       (q2_rgb2),
        .wr_rgb_b3       (q2_rgb3),

        .rd_render_x     (fast_clut8_quad ? q0_x[10:0] : scale_dst_x),
        .eff_old_prio    (eff_old_prio),
        .eff_old_prio_b0 (eff_old_prio_b0),
        .eff_old_prio_b1 (eff_old_prio_b1),
        .eff_old_prio_b2 (eff_old_prio_b2),
        .eff_old_prio_b3 (eff_old_prio_b3),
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
`ifdef SPR_ENABLE_CAPTURE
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
`endif

    assign out_rgb = comp_out_rgb;

endmodule
