// ====================================================================
//
//  sprite_engine_dma.v
//  NanoMig Sprite Engine Hardware Descriptor Scanner & DDR3 DMA Master
//
//  Features (Revision 4.2 Specification):
//    - 16-Byte Descriptor List in Fast-RAM
//    - Y-Sorting Contract: Ascending Y_POS, terminates at HEIGHT == 0
//    - Atomic VBlank Pointer Latching with shadow staging buffer
//    - Avalon-MM Burst Master (BURSTCNT = 1..4, 64-Bit Words)
//    - Hardware 1-Cycle Zero-Word-Skip (64'h0 skips without pipeline stalls)
//    - Vertical flip (V_FLIP) & Q6 vertical scaling (Y_SCALE)
//    - 3-Tier Native 64-Bit BSRAM Cache (+12 BSRAMs on GW5AST-138C):
//        1. Dynamic Descriptor Cache (2 BSRAM, 512x64b = 256 Descriptors)
//        2. Preload-/Stream-FIFO     (2 BSRAM, 512x64b = 4 KiB, Sprites >1024B)
//        3. Sprite Pattern Cache     (8 BSRAM, 2048x64b = 16 KiB, 16x1KiB NRU)
//
// ====================================================================

`timescale 1ns / 1ps

// `define SPR_BRAM_TEST

module sprite_engine_dma (
    input  wire        clk,
    input  wire        rst_n,

    // Amiga register bus interface
    input  wire        reg_we,
    input  wire [3:0]  reg_addr,        // 0=PTR_H, 1=PTR_L, 2=CTRL, 3=STATUS
    input  wire [15:0] reg_wdata,
    output reg  [15:0] reg_rdata,

    // Video timing
    input  wire        vblank_pulse,    // Frame boundary: atomic pointer swap & cache invalidate
    input  wire        start_line,      // Scanline boundary: start processing line Y+1
    input  wire signed [11:0] cur_y,    // Scanline to render (-2048..+2047)
`ifdef SPR_USE_DDR3
    input  wire        y_mode_720p,     // 1 = 1280x720p active Y range (0..719)
`endif

    // Avalon-MM Memory Master interface
    output reg  [31:0] avm_address,
    output wire [3:0]  avm_burstcount,
    output reg         avm_read,
    input  wire        avm_waitrequest,
    input  wire [63:0] avm_readdata,
    input  wire        avm_readdatavalid,

    // Decoded sprite descriptor output for current active sprite
    output reg         sprite_active,
    output reg  signed [15:0] spr_x,
    output reg  [5:0]  spr_fmt,
    output reg  [7:0]  spr_prio,
    output reg  [7:0]  spr_alpha,
    output reg  [1:0]  spr_blend_mode,
    output reg  [11:0] spr_x_scale,
    output reg         spr_smooth,
    output reg         spr_h_flip,
    output reg  [14:0] spr_w_px,
    output reg         spr_start_line,

    // Data stream to un-packer / decoder
    output reg  [63:0] stream_word64,
    output reg         stream_valid,
    input  wire        stream_ack,

    // Status
    input  wire        render_ready,    // Linebuf sweep-clear finished
    output reg         line_done,       // All sprites for this line finished
    output wire        engine_en_out,
    output wire        cap_en_out
);

    // ----------------------------------------------------------------
    // Registers & Staging
    // ----------------------------------------------------------------
    reg [15:0] reg_ptr_h;
    reg [31:0] staged_ptr;
    reg [31:0] active_ptr;
    reg        active_ptr_nonzero;
    reg        ptr_updated;
    reg        engine_en;
    reg        zero_skip_en;
    reg        cap_en;
    reg        y_sorted_en;

    assign engine_en_out = engine_en;
    assign cap_en_out    = cap_en;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            reg_ptr_h    <= 16'h0000;
`ifdef SPR_BRAM_TEST
            staged_ptr         <= 32'h0000_1000;
            active_ptr         <= 32'h0000_1000;
            active_ptr_nonzero <= 1'b1;
            ptr_updated        <= 1'b1;
            engine_en          <= 1'b1;
`else
            staged_ptr         <= 32'h0000_0000;
            active_ptr         <= 32'h0000_0000;
            active_ptr_nonzero <= 1'b0;
            ptr_updated        <= 1'b0;
            engine_en          <= 1'b0;
`endif
            zero_skip_en <= 1'b0;
            cap_en       <= 1'b0;
            y_sorted_en  <= 1'b0;
        end else begin
            if (reg_we) begin
                case (reg_addr)
                    4'd0: reg_ptr_h <= reg_wdata;
                    4'd1: begin
                        staged_ptr  <= {reg_ptr_h, reg_wdata};
                        ptr_updated <= 1'b1;
                    end
                    4'd2: begin
                        engine_en    <= reg_wdata[0];
                        zero_skip_en <= reg_wdata[1];
                        cap_en       <= reg_wdata[2];
                        y_sorted_en  <= reg_wdata[3];
                    end
                endcase
            end

            if (vblank_pulse && ptr_updated) begin
                active_ptr         <= staged_ptr;
                active_ptr_nonzero <= (staged_ptr != 32'h0);
                ptr_updated        <= 1'b0;
            end
        end
    end

    always @(*) begin
        case (reg_addr)
            4'd0: reg_rdata = active_ptr[31:16];
            4'd1: reg_rdata = active_ptr[15:0];
            4'd2: reg_rdata = {12'd0, y_sorted_en, cap_en, zero_skip_en, engine_en};
            4'd3: reg_rdata = {stat_overrun_lat, 6'd0, stat_overflow_lat, line_done};
            4'd4: reg_rdata = {6'd0, stat_max_spr_lat};
            4'd5: reg_rdata = stat_max_cyc_lat;
            default: reg_rdata = 16'h0000;
        endcase
    end

    // ----------------------------------------------------------------
    // Tier 1: Dynamic Descriptor Cache with In-Place L/S Compaction
    //   (4 BSRAMs, 1024 x 64b = 512 descriptors)
    // ----------------------------------------------------------------
    (* syn_ramstyle = "block_ram" *) reg [63:0] desc_bram [0:1023];
    reg [9:0]   desc_count;
    reg [9:0]   scan_rd_idx;
    reg [9:0]   scan_wr_idx;
    reg         compact_wr1_pending;
    reg [8:0]   compact_wr_slot;
    reg [63:0]  compact_wr1_data;
    reg [1:0]   tail_stage;
    reg [31:0]  desc_fetch_addr;
    reg [31:0]  desc_cached_base;
    reg         desc_list_end;
    reg         desc_prefetch_mode;

    reg [9:0]   desc_bram_addr;
    reg [63:0]  desc_bram_din;
    reg         desc_bram_we;
    reg [63:0]  desc_bram_dout;

    always @(posedge clk) begin
        if (desc_bram_we)
            desc_bram[desc_bram_addr] <= desc_bram_din;
        else
            desc_bram_dout <= desc_bram[desc_bram_addr];
    end

    // ----------------------------------------------------------------
    // Tier 2: Preload-/Stream-FIFO (2 BSRAMs, 512 x 64b = 4 KiB)
    // ----------------------------------------------------------------
    (* syn_ramstyle = "block_ram" *) reg [63:0] pl_bram [0:511];
    reg [8:0]  pl_wr_ptr;
    reg [8:0]  pl_rd_ptr;
    reg [9:0]  pl_count;
    reg [8:0]  pl_words_fetched;
    reg [8:0]  pl_fetch_rem;
    reg [8:0]  pl_words_streamed;
    reg        pl_burst_active;
`ifdef SPR_USE_DDR3
    reg [3:0]  pl_burst_rem;
    reg [1:0]  avm_burst_mode_r; // 0=4 beats (32B), 1=8 beats (64B), 2=16 beats (128B, encoded as 4'd0)
`else
    reg [1:0]  pl_burst_rem;
`endif
    reg        pl_rd_stage;

    reg [63:0] pl_bram_dout;
    wire [8:0] line_words = {1'b0, eval_eff_w}; // eval_eff_w is in 64-bit words (8 bytes)
    always @(posedge clk) begin
        if (avm_readdatavalid && (state == S_PL_STREAM) && pl_burst_active && (pl_fetch_rem != 9'd0))
            pl_bram[pl_wr_ptr] <= avm_readdata;
        pl_bram_dout <= pl_bram[pl_rd_ptr];
    end

    // ----------------------------------------------------------------
    // Tier 3: Sprite Pattern Cache (8 BSRAMs, 2048 x 64b = 16 KiB)
    //   16 slots x 128 x 64-bit words (<= 1024 Bytes per sprite)
    // ----------------------------------------------------------------
    (* syn_ramstyle = "block_ram" *) reg [63:0] pat_bram [0:2047];
    reg [31:5] pat_tag_ptr   [0:15];
    reg [7:0]  pat_tag_words [0:15];
    reg [15:0] pat_tag_valid;
    reg [1:0]  pat_nru [0:15];

    (* syn_maxfan = 4 *) reg [3:0]  pat_scan_idx;
    reg        pat_free_found;
    reg [3:0]  pat_free_slot;
    reg        pat_zero_found;
    reg [3:0]  pat_zero_slot;
    reg [15:0] pat_hit_lo;
    reg [15:0] pat_hit_hi;
    reg [15:0] pat_addr_hit;
    reg        pat_hit_any;
    reg [3:0]  pat_hit_slot;
    reg [3:0]  pat_active_slot;
    reg [7:0]  pat_req_words;
    reg [7:0]  pat_fill_rem;
    reg [7:0]  pat_fill_idx;
    reg [1:0]  pat_cur_burst_m1;
    reg [6:0]  pat_line_off;
    reg [1:0]  pat_rd_stage;

    reg [10:0] pat_bram_addr;
    reg [63:0] pat_bram_din;
    reg        pat_bram_we;
    reg [63:0] pat_bram_dout;

    always @(posedge clk) begin
        if (pat_bram_we)
            pat_bram[pat_bram_addr] <= pat_bram_din;
        else
            pat_bram_dout <= pat_bram[pat_bram_addr];
    end

    // ----------------------------------------------------------------
    // FSM States & Evaluation Registers
    // ----------------------------------------------------------------
    localparam S_IDLE          = 5'd0;
    localparam S_DESC_FETCH    = 5'd1;
    localparam S_DESC_WAIT     = 5'd2;
    localparam S_SCAN_CHECK    = 5'd3;
    localparam S_CACHE_RD0     = 5'd4;
    localparam S_CACHE_RD1     = 5'd5;
    localparam S_CACHE_RD2     = 5'd6;
    localparam S_EVAL_PREP     = 5'd7;
    localparam S_EVAL_PREP2    = 5'd8;
    localparam S_EVAL_DESC     = 5'd9;
    localparam S_WAIT_CLEAR    = 5'd10;
    localparam S_PAT_LOOKUP    = 5'd11;
    localparam S_PAT_FILL_REQ  = 5'd12;
    localparam S_PAT_FILL_WAIT = 5'd13;
    localparam S_PAT_STREAM    = 5'd14;
    localparam S_PL_STREAM     = 5'd15;
    localparam S_PREF_LOAD     = 5'd16;
    localparam S_DONE          = 5'd17;
    localparam S_PAT_COMMIT    = 5'd18;
    localparam S_COMPACT_TAIL  = 5'd19;
    localparam S_PAT_PREF_RD0  = 5'd20;
    localparam S_PAT_PREF_RD1  = 5'd21;
    localparam S_PAT_PREF_RD2  = 5'd22;
    localparam S_PAT_PREF_CHK  = 5'd23;
    localparam S_PAT_PREF_CHK2 = 5'd24;
    localparam S_PAT_PREF_DEC  = 5'd25;
    localparam S_PAT_PREF_NEXT = 5'd26;
    localparam S_WAIT_START    = 5'd27;

    (* syn_maxfan = 8 *) reg [4:0]  state;
    reg               pl_started;
    reg signed [15:0] eval_dy;
    reg [15:0]        eval_src_y;
    reg [7:0]         eval_eff_w;
    reg               eval_vis;
    reg               eval_desc_en;
    reg               eval_past_end;
    reg [15:0]        eval_rel_y;
    reg               eval_small_sprite;
    reg [7:0]         eval_small_words;
    reg [14:0]        eval_spr_w_px;
    reg               desc_pref_valid;
    reg [63:0]        desc_pref_w0;
    reg [63:0]        desc_pref_w1;
    reg [9:0]         scan_rd_p2;
    reg               scan_rd_eq_wr;
    reg               scan_next2_in_cache;
    reg               desc_count_le_510;
    reg               pat_pref_mode;
    reg [9:0]         pat_pref_idx;
    reg               frame_overflow;
    reg [7:0]         overrun_cnt;
    reg [9:0]         cur_line_spr_cnt;
    reg [9:0]         max_spr_per_line;
    reg               line_perf_active;
    reg [15:0]        cur_line_cyc;
    reg [15:0]        max_line_cyc;
    reg               stat_overflow_lat;
    reg [7:0]         stat_overrun_lat;
    reg [9:0]         stat_max_spr_lat;
    reg [15:0]        stat_max_cyc_lat;
    wire [9:0]        scan_rd_next = scan_rd_idx + 10'd1;
    reg               d_height_zero;
    reg               d_width_b_zero;
    reg               cur_y_lt_300;

    // Latched descriptor fields (Motorola Big-Endian Revision 4: 16 Bytes)
    reg signed [15:0] d_y_pos;
    reg signed [15:0] d_x_pos;
    reg [31:0]        d_data_ptr;
    reg [15:0]        d_height;
    reg [7:0]         d_width_b;
    reg [7:0]         d_fmt;
    reg [7:0]         d_prio;
    reg [7:0]         d_alpha;
    reg [15:0]        d_ctrl;

    reg [1:0]  desc_beat_cnt;
    reg        desc_sentinel_in_burst;
    reg        pending_start_line;
    reg [8:0]  words_rem;
    reg [8:0]  words_done;
    reg [31:0] cur_line_data_addr;

    function [14:0] calc_spr_w_px(input [7:0] eff_w, input [5:0] fmt);
        reg [14:0] w;
        begin
            w = {7'd0, eff_w};
            case (fmt)
                6'd0:         calc_spr_w_px = w << 6;                         // 64 (CLUT1)
                6'd1:         calc_spr_w_px = w << 5;                         // 32 (CLUT2)
                6'd2:         calc_spr_w_px = (w << 4) + (w << 2) + w;        // 21 (CLUT3)
                6'd3:         calc_spr_w_px = w << 4;                         // 16 (CLUT4)
                6'd4:         calc_spr_w_px = (w << 3) + (w << 2);            // 12 (CLUT5)
                6'd5:         calc_spr_w_px = (w << 3) + (w << 1);            // 10 (CLUT6)
                6'd6:         calc_spr_w_px = (w << 3) + w;                   // 9  (CLUT7)
                6'd7:         calc_spr_w_px = w << 3;                         // 8  (CLUT8)
                6'd8:         calc_spr_w_px = w << 2;                         // 4  (RGB565)
                6'd9:         calc_spr_w_px = w << 1;                         // 2  (ARGB32)
                6'd16, 6'd17: calc_spr_w_px = w << 4;                         // 16 (53535353, 63436343)
                6'd18, 6'd19: calc_spr_w_px = (w << 3) + (w << 2) + (w << 1); // 14 (5454545, 6454544)
                6'd20, 6'd21: calc_spr_w_px = (w << 3) + (w << 2);            // 12 (655655, 646565)
                6'd22, 6'd23,
                6'd32:        calc_spr_w_px = (w << 3) + (w << 1);            // 10 (85865, 86666, Alpha2+63535)
                6'd24, 6'd25,
                6'd33, 6'd34,
                6'd35:        calc_spr_w_px = w << 3;                         // 8  (HAM08, 12686_D, Alpha3/4)
                6'd26:        calc_spr_w_px = (w << 2) + w;                   // 5  (16-12-12-12-12)
                6'd27, 6'd37,
                6'd38:        calc_spr_w_px = w << 2;                         // 4  (1616, Alpha4+12_12, Alpha4+16_8d)
                6'd36:        calc_spr_w_px = (w << 2) + (w << 1);            // 6  (Alpha4+866)
                default:      calc_spr_w_px = w << 3;
            endcase
        end
    endfunction

    wire [15:0] small_words_calc = {8'd0, d_height[7:0]} * {8'd0, d_width_b[7:0]};
    wire        is_small_sprite  = (d_height != 16'd0) && (d_height[15:8] == 8'd0) &&
                                   (d_width_b != 8'd0) &&
                                   (small_words_calc <= 16'd128);

`ifdef SPR_USE_DDR3
    assign avm_burstcount = (avm_burst_mode_r == 2'd2) ? 4'd0 :
                            (avm_burst_mode_r == 2'd1) ? 4'd8 : 4'd4;
`else
    assign avm_burstcount = 4'd4;
`endif

    integer idx_k;

    task launch_sprite_regs;
        begin
            sprite_active    <= 1'b1;
            cur_line_spr_cnt <= cur_line_spr_cnt + 10'd1;
            spr_x            <= d_x_pos;
            spr_fmt          <= d_fmt[5:0];
            spr_prio         <= d_prio;
            spr_alpha        <= d_alpha;
            spr_blend_mode   <= d_ctrl[10:9];
            case (d_ctrl[2:0])
                3'd1:    spr_x_scale <= 12'd32;
                3'd2:    spr_x_scale <= 12'd16;
                3'd3:    spr_x_scale <= 12'd128;
                3'd4:    spr_x_scale <= 12'd256;
                3'd5:    spr_x_scale <= 12'd512;
                3'd6:    spr_x_scale <= 12'd1024;
                3'd7:    spr_x_scale <= 12'd2048;
                default: spr_x_scale <= 12'd64;
            endcase
            spr_smooth       <= d_ctrl[8];
            spr_h_flip       <= d_ctrl[6];
            spr_w_px         <= eval_spr_w_px;
            spr_start_line   <= 1'b1;
        end
    endtask

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                  <= S_IDLE;
            pl_started             <= 1'b0;
            avm_address            <= 32'h0;
            avm_read               <= 1'b0;
            sprite_active          <= 1'b0;
            spr_start_line         <= 1'b0;
            stream_valid           <= 1'b0;
            stream_word64          <= 64'h0;
            line_done              <= 1'b1;
            words_rem              <= 9'd0;
            words_done             <= 9'd0;
            cur_line_data_addr     <= 32'h0;

            desc_count             <= 10'd0;
            scan_rd_idx            <= 10'd0;
            scan_wr_idx            <= 10'd0;
            compact_wr1_pending    <= 1'b0;
            compact_wr_slot        <= 9'd0;
            compact_wr1_data       <= 64'd0;
            tail_stage             <= 2'd0;
            desc_fetch_addr        <= 32'h0;
            desc_cached_base       <= 32'h0;
            desc_list_end          <= 1'b0;
            desc_prefetch_mode     <= 1'b0;
            desc_bram_addr         <= 10'd0;
            desc_bram_din          <= 64'd0;
            desc_bram_we           <= 1'b0;
            desc_beat_cnt          <= 2'd0;
            desc_sentinel_in_burst <= 1'b0;
            pending_start_line     <= 1'b0;

            pl_wr_ptr              <= 9'd0;
            pl_rd_ptr              <= 9'd0;
            pl_count               <= 10'd0;
            pl_words_fetched       <= 9'd0;
            pl_fetch_rem           <= 9'd0;
            pl_words_streamed      <= 9'd0;
            pl_burst_active        <= 1'b0;
`ifdef SPR_USE_DDR3
            pl_burst_rem           <= 4'd0;
            avm_burst_mode_r       <= 2'd0;
`else
            pl_burst_rem           <= 2'd0;
`endif
            pl_rd_stage            <= 1'b0;

            pat_tag_valid          <= 16'd0;
            for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                pat_tag_ptr[idx_k]   <= 27'd0;
                pat_tag_words[idx_k] <= 8'd0;
                pat_nru[idx_k]       <= 2'd0;
            end
            pat_scan_idx           <= 4'd0;
            pat_free_found         <= 1'b0;
            pat_free_slot          <= 4'd0;
            pat_zero_found         <= 1'b0;
            pat_zero_slot          <= 4'd0;
            pat_hit_lo             <= 16'd0;
            pat_hit_hi             <= 16'd0;
            pat_addr_hit           <= 16'd0;
            pat_hit_any            <= 1'b0;
            pat_hit_slot           <= 4'd0;
            pat_active_slot        <= 4'd0;
            pat_req_words          <= 8'd0;
            pat_fill_rem           <= 8'd0;
            pat_fill_idx           <= 8'd0;
            pat_cur_burst_m1       <= 2'd0;
            pat_line_off           <= 7'd0;
            pat_rd_stage           <= 2'd0;
            pat_bram_addr          <= 11'd0;
            pat_bram_din           <= 64'd0;
            pat_bram_we            <= 1'b0;
            d_width_b_zero         <= 1'b0;
            cur_y_lt_300           <= 1'b0;
            desc_pref_valid        <= 1'b0;
            desc_pref_w0           <= 64'd0;
            desc_pref_w1           <= 64'd0;
            scan_rd_p2             <= 10'd0;
            scan_rd_eq_wr          <= 1'b1;
            scan_next2_in_cache    <= 1'b0;
            desc_count_le_510      <= 1'b1;
            pat_pref_mode          <= 1'b0;
            pat_pref_idx           <= 10'd0;
            frame_overflow         <= 1'b0;
            overrun_cnt            <= 8'd0;
            cur_line_spr_cnt       <= 10'd0;
            max_spr_per_line       <= 10'd0;
            line_perf_active       <= 1'b0;
            cur_line_cyc           <= 16'd0;
            max_line_cyc           <= 16'd0;
            stat_overflow_lat      <= 1'b0;
            stat_overrun_lat       <= 8'd0;
            stat_max_spr_lat       <= 10'd0;
            stat_max_cyc_lat       <= 16'd0;
        end else begin
            stream_valid <= 1'b0;
            spr_start_line <= 1'b0;
            desc_bram_we <= 1'b0;
            pat_bram_we  <= 1'b0;
            if (compact_wr1_pending) begin
                desc_bram_we        <= 1'b1;
                desc_bram_addr      <= {compact_wr_slot, 1'b1};
                desc_bram_din       <= compact_wr1_data;
                compact_wr1_pending <= 1'b0;
            end
            if (line_perf_active && (cur_line_cyc != 16'hFFFF))
                cur_line_cyc <= cur_line_cyc + 16'd1;
            desc_count_le_510 <= (desc_count <= 10'd510);
            if (start_line && (state != S_IDLE)) begin
                pending_start_line <= 1'b1;
                if (!pat_pref_mode && !desc_prefetch_mode) begin
                    frame_overflow <= 1'b1;
                    if (overrun_cnt != 8'hFF)
                        overrun_cnt <= overrun_cnt + 8'd1;
                end
            end

            // VBlank: 1-cycle cache invalidate for descriptor & pattern caches + latch frame perf stats
            if (vblank_pulse) begin
                stat_overflow_lat  <= frame_overflow;
                stat_overrun_lat   <= overrun_cnt;
                stat_max_spr_lat   <= max_spr_per_line;
                stat_max_cyc_lat   <= max_line_cyc;
                frame_overflow     <= 1'b0;
                overrun_cnt        <= 8'd0;
                max_spr_per_line   <= 10'd0;
                max_line_cyc       <= 16'd0;
                desc_count         <= 10'd0;
                compact_wr1_pending<= 1'b0;
                desc_pref_valid    <= 1'b0;
                pat_pref_idx       <= 10'd0;
                desc_fetch_addr    <= ptr_updated ? staged_ptr : active_ptr;
                desc_cached_base   <= ptr_updated ? staged_ptr : active_ptr;
                desc_list_end      <= 1'b0;
                pat_tag_valid      <= 16'd0;
                for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1)
                    pat_nru[idx_k] <= 2'd0;
            end

            case (state)
                S_IDLE: begin
                    line_done <= 1'b1;
                    if ((start_line || pending_start_line) && engine_en && active_ptr_nonzero) begin
                        pending_start_line <= 1'b0;
                        line_done          <= 1'b0;
                        desc_prefetch_mode <= 1'b0;
                        desc_pref_valid    <= 1'b0;
                        scan_rd_idx        <= 10'd0;
                        scan_wr_idx        <= 10'd0;
                        cur_line_spr_cnt   <= 10'd0;
                        cur_line_cyc       <= 16'd0;
                        line_perf_active   <= 1'b1;
                        if (desc_cached_base != active_ptr) begin
                            // First frame or pointer changed without VBlank pulse
                            desc_count        <= 10'd0;
                            pat_pref_idx      <= 10'd0;
                            desc_fetch_addr   <= active_ptr;
                            desc_cached_base  <= active_ptr;
                            desc_list_end     <= 1'b0;
                            state             <= S_DESC_FETCH;
                        end else begin
                            state             <= S_SCAN_CHECK;
                        end
                    end else if (engine_en && active_ptr_nonzero && !desc_list_end &&
                                 (desc_cached_base == active_ptr) && desc_count_le_510) begin
                        // Background prefetch of descriptor pairs during VBlank / idle / active display
                        desc_prefetch_mode <= 1'b1;
                        state              <= S_DESC_FETCH;
                    end else if (engine_en && active_ptr_nonzero &&
                                 (desc_cached_base == active_ptr) && (pat_pref_idx < desc_count)) begin
                        // Background VBlank/idle Pattern-Cache pre-warming for small sprites (<= 1024B)
                        pat_pref_mode  <= 1'b1;
                        desc_bram_addr <= {pat_pref_idx[8:0], 1'b0};
                        state          <= S_PAT_PREF_RD0;
                    end
                end

                // --- Fetch 2 Descriptors (BURSTCNT = 4 x 64-bit) into Descriptor BSRAM ---
                S_DESC_FETCH: begin
                    avm_address <= desc_fetch_addr;
                    avm_read    <= 1'b1;
                    if (avm_read && !avm_waitrequest) begin
                        avm_read               <= 1'b0;
                        desc_beat_cnt          <= 2'd0;
                        desc_sentinel_in_burst <= 1'b0;
                        state                  <= S_DESC_WAIT;
                    end
                end

                S_DESC_WAIT: begin
                    if (avm_readdatavalid) begin
                        desc_bram_we <= 1'b1;
                        case (desc_beat_cnt)
                            2'd0: desc_bram_addr <= {desc_count[8:0], 1'b0};
                            2'd1: begin
                                desc_bram_addr <= {desc_count[8:0], 1'b1};
                                if (avm_readdata[63:48] == 16'd0) begin
                                    desc_sentinel_in_burst <= 1'b1;
                                    desc_list_end          <= 1'b1;
                                end else begin
                                    desc_count <= desc_count + 10'd1;
                                end
                            end
                            2'd2: desc_bram_addr <= {desc_count[8:0], 1'b0};
                            2'd3: begin
                                desc_bram_addr <= {desc_count[8:0], 1'b1};
                                if (!desc_sentinel_in_burst) begin
                                    if (avm_readdata[63:48] == 16'd0) begin
                                        desc_list_end <= 1'b1;
                                    end else begin
                                        desc_count      <= desc_count + 10'd1;
                                        desc_fetch_addr <= desc_fetch_addr + 32'd32;
                                    end
                                end
                            end
                        endcase
                        desc_bram_din <= avm_readdata;

                        if (desc_beat_cnt == 2'd3) begin
                            if (desc_prefetch_mode)
                                state <= S_IDLE;
                            else
                                state <= S_SCAN_CHECK;
                        end else begin
                            desc_beat_cnt <= desc_beat_cnt + 2'd1;
                        end
                    end
                end

                // --- Check Compacted Descriptor Cache ---
                S_SCAN_CHECK: begin
                    if (compact_wr1_pending) begin
                        // Wait 1 cycle for pending word-1 compaction write before reading BRAM
                    end else if (scan_rd_idx < desc_count) begin
                        desc_bram_addr <= {scan_rd_idx[8:0], 1'b0};
                        state          <= S_CACHE_RD0;
                    end else if (!desc_list_end && (scan_wr_idx <= 10'd510)) begin
                        desc_count         <= scan_wr_idx;
                        desc_prefetch_mode <= 1'b0;
                        state              <= S_DESC_FETCH;
                    end else begin
                        desc_count <= scan_wr_idx;
                        state      <= S_DONE;
                    end
                end

                S_CACHE_RD0: begin
                    // Wait 1 cycle for word 0 BRAM read, issue word 1 address
                    desc_bram_addr <= {scan_rd_idx[8:0], 1'b1};
                    state          <= S_CACHE_RD1;
                end

                S_CACHE_RD1: begin
                    d_y_pos    <= desc_bram_dout[63:48];
                    d_x_pos    <= desc_bram_dout[47:32];
                    d_data_ptr <= desc_bram_dout[31:0];
                    state      <= S_CACHE_RD2;
                end

                S_CACHE_RD2: begin
                    d_height   <= desc_bram_dout[63:48];
                    d_width_b  <= desc_bram_dout[47:40];
                    d_fmt      <= desc_bram_dout[39:32];
                    d_prio     <= desc_bram_dout[31:24];
                    d_alpha    <= desc_bram_dout[23:16];
                    d_ctrl     <= desc_bram_dout[15:0];
                    eval_dy    <= {{4{cur_y[11]}}, cur_y} - d_y_pos;
                    eval_eff_w <= desc_bram_dout[47:40];
                    for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                        pat_hit_lo[idx_k] <= pat_tag_valid[idx_k] && (pat_tag_ptr[idx_k][15:5]  == d_data_ptr[15:5]);
                        pat_hit_hi[idx_k] <= (pat_tag_ptr[idx_k][31:16] == d_data_ptr[31:16]);
                    end
                    if (scan_rd_next < desc_count) begin
                        desc_bram_addr  <= {scan_rd_next[8:0], 1'b0};
                        desc_pref_valid <= 1'b1;
                    end else begin
                        desc_pref_valid <= 1'b0;
                    end
                    state      <= S_EVAL_PREP;
                end

                S_EVAL_PREP: begin
                    d_height_zero     <= (d_height == 16'd0);
                    d_width_b_zero    <= (d_width_b == 8'd0);
                    eval_desc_en      <= (d_height != 16'd0) && (d_prio != 8'h00) && (d_width_b != 8'd0);
`ifdef SPR_USE_DDR3
                    cur_y_lt_300      <= !cur_y[11] && (cur_y < (y_mode_720p ? 12'sd720 : 12'sd300));
`else
                    cur_y_lt_300      <= !cur_y[11] && (cur_y < 12'sd300);
`endif
                    eval_small_sprite <= is_small_sprite;
                    eval_small_words  <= small_words_calc[7:0];
                    eval_spr_w_px     <= calc_spr_w_px(eval_eff_w, d_fmt[5:0]);
                    pat_addr_hit      <= pat_hit_lo & pat_hit_hi;
                    case (d_ctrl[5:3])
                        3'd1:    eval_src_y <= eval_dy >> 1;
                        3'd2:    eval_src_y <= eval_dy >> 2;
                        3'd3:    eval_src_y <= eval_dy << 1;
                        3'd4:    eval_src_y <= eval_dy << 2;
                        3'd5:    eval_src_y <= eval_dy << 3;
                        3'd6:    eval_src_y <= eval_dy << 4;
                        3'd7:    eval_src_y <= eval_dy << 5;
                        default: eval_src_y <= eval_dy;
                    endcase
                    scan_rd_p2          <= scan_rd_idx + 10'd2;
                    if (desc_pref_valid)
                        desc_bram_addr <= {scan_rd_next[8:0], 1'b1};
                    state             <= S_EVAL_PREP2;
                end

                S_EVAL_PREP2: begin
                    begin: eval_prep2_blk
                        reg [15:0] pat_hit_vec_w;
                        eval_past_end     <= !eval_dy[15] && (eval_src_y >= d_height);
                        eval_vis          <= eval_desc_en && !eval_dy[15] && (eval_src_y < d_height);
                        eval_rel_y        <= d_ctrl[7] ? (d_height - 16'd1 - eval_src_y) : eval_src_y;
                        pat_hit_vec_w = 16'd0;
                        for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1)
                            pat_hit_vec_w[idx_k] = pat_addr_hit[idx_k] &&
                                                   (pat_tag_words[idx_k] >= eval_small_words);
                        pat_hit_any       <= |pat_hit_vec_w;
                        pat_hit_slot      <= 4'd0;
                        for (idx_k = 15; idx_k >= 0; idx_k = idx_k - 1)
                            if (pat_hit_vec_w[idx_k]) pat_hit_slot <= idx_k[3:0];
                    end
                    scan_rd_eq_wr       <= (scan_rd_idx == scan_wr_idx);
                    scan_next2_in_cache <= (scan_rd_p2 < desc_count);
                    if (desc_pref_valid)
                        desc_pref_w0 <= desc_bram_dout;
                    state <= S_EVAL_DESC;
                end

                S_EVAL_DESC: begin
                    if (d_height_zero) begin
                        desc_pref_valid <= 1'b0;
                        desc_list_end   <= 1'b1;
                        desc_count      <= scan_wr_idx;
                        state           <= S_DONE;
                    end else if (y_sorted_en && eval_dy[15]) begin
                        // Y-Early-Out: list is Y-sorted and d_y_pos > cur_y
                        desc_pref_valid <= 1'b0;
                        if (!scan_rd_eq_wr) begin
                            tail_stage     <= 2'd0;
                            desc_bram_addr <= {scan_rd_idx[8:0], 1'b0};
                            state          <= S_COMPACT_TAIL;
                        end else begin
                            state <= S_DONE;
                        end
                    end else if (y_sorted_en && eval_past_end && cur_y_lt_300) begin
                        // Expired above cur_y: skip (L advances, S stays) — 3-cycle fast path via prefetched next descriptor
                        scan_rd_idx <= scan_rd_next;
                        if (desc_pref_valid) begin
                            d_y_pos    <= desc_pref_w0[63:48];
                            d_x_pos    <= desc_pref_w0[47:32];
                            d_data_ptr <= desc_pref_w0[31:0];
                            d_height   <= desc_bram_dout[63:48];
                            d_width_b  <= desc_bram_dout[47:40];
                            d_fmt      <= desc_bram_dout[39:32];
                            d_prio     <= desc_bram_dout[31:24];
                            d_alpha    <= desc_bram_dout[23:16];
                            d_ctrl     <= desc_bram_dout[15:0];
                            eval_dy    <= {{4{cur_y[11]}}, cur_y} - desc_pref_w0[63:48];
                            eval_eff_w <= desc_bram_dout[47:40];
                            for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                                pat_hit_lo[idx_k] <= pat_tag_valid[idx_k] && (pat_tag_ptr[idx_k][15:5]  == desc_pref_w0[15:5]);
                                pat_hit_hi[idx_k] <= (pat_tag_ptr[idx_k][31:16] == desc_pref_w0[31:16]);
                            end
                            if (scan_next2_in_cache) begin
                                desc_bram_addr  <= {scan_rd_p2[8:0], 1'b0};
                                desc_pref_valid <= 1'b1;
                            end else begin
                                desc_pref_valid <= 1'b0;
                            end
                            state <= S_EVAL_PREP;
                        end else begin
                            state <= S_SCAN_CHECK;
                        end
                    end else if (eval_vis && !(!d_x_pos[15] && (d_x_pos[14:4] >= 11'd92))) begin
                        if (desc_pref_valid)
                            desc_pref_w1 <= desc_bram_dout;
                        // Keep active descriptor & compact L -> S in-place while prefetching
                        if (!scan_rd_eq_wr) begin
                            desc_bram_we        <= 1'b1;
                            desc_bram_addr      <= {scan_wr_idx[8:0], 1'b0};
                            desc_bram_din       <= {d_y_pos, d_x_pos, d_data_ptr};
                            compact_wr1_pending <= 1'b1;
                            compact_wr_slot     <= scan_wr_idx[8:0];
                            compact_wr1_data    <= {d_height, d_width_b, d_fmt, d_prio, d_alpha, d_ctrl};
                        end
                        scan_wr_idx        <= scan_wr_idx + 10'd1;
                        words_rem          <= line_words;
                        words_done         <= 9'd0;
                        cur_line_data_addr <= d_data_ptr + ({16'd0, eval_rel_y} * {24'd0, eval_eff_w} * 8);
                        pl_started         <= 1'b0;

                        if (eval_small_sprite) begin
                            pat_req_words <= eval_small_words;
                            pat_fill_rem  <= eval_small_words;
                            pat_line_off  <= eval_rel_y[6:0] * eval_eff_w[6:0];
                            if (pat_hit_any) begin
                                pat_active_slot <= pat_hit_slot;
                                state           <= S_WAIT_START;
                            end else begin
                                pat_scan_idx    <= 4'd0;
                                pat_fill_idx    <= 8'd0;
                                pat_free_found  <= 1'b0;
                                pat_zero_found  <= 1'b0;
                                state           <= S_PAT_LOOKUP;
                            end
                        end else begin
                            pl_wr_ptr         <= 9'd0;
                            pl_rd_ptr         <= 9'd0;
                            pl_count          <= 10'd0;
                            pl_words_fetched  <= 9'd0;
                            pl_fetch_rem      <= line_words;
                            pl_words_streamed <= 9'd0;
                            pl_burst_active   <= 1'b0;
`ifdef SPR_USE_DDR3
                            pl_burst_rem      <= 4'd0;
                            avm_burst_mode_r  <= 2'd0;
`else
                            pl_burst_rem      <= 2'd0;
`endif
                            pl_rd_stage       <= 1'b0;
                            state             <= S_PL_STREAM;
                        end
                    end else begin
                        // Non-expired invisible descriptor (e.g. !y_sorted_en and d_y_pos > cur_y, or cur_y >= 300)
                        scan_rd_idx <= scan_rd_next;
                        scan_wr_idx <= scan_wr_idx + 10'd1;
                        if (!scan_rd_eq_wr) begin
                            desc_bram_we        <= 1'b1;
                            desc_bram_addr      <= {scan_wr_idx[8:0], 1'b0};
                            desc_bram_din       <= {d_y_pos, d_x_pos, d_data_ptr};
                            compact_wr1_pending <= 1'b1;
                            compact_wr_slot     <= scan_wr_idx[8:0];
                            compact_wr1_data    <= {d_height, d_width_b, d_fmt, d_prio, d_alpha, d_ctrl};
                            desc_pref_valid     <= 1'b0;
                            state               <= S_SCAN_CHECK;
                        end else if (desc_pref_valid) begin
                            d_y_pos    <= desc_pref_w0[63:48];
                            d_x_pos    <= desc_pref_w0[47:32];
                            d_data_ptr <= desc_pref_w0[31:0];
                            d_height   <= desc_bram_dout[63:48];
                            d_width_b  <= desc_bram_dout[47:40];
                            d_fmt      <= desc_bram_dout[39:32];
                            d_prio     <= desc_bram_dout[31:24];
                            d_alpha    <= desc_bram_dout[23:16];
                            d_ctrl     <= desc_bram_dout[15:0];
                            eval_dy    <= {{4{cur_y[11]}}, cur_y} - desc_pref_w0[63:48];
                            eval_eff_w <= desc_bram_dout[47:40];
                            for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                                pat_hit_lo[idx_k] <= pat_tag_valid[idx_k] && (pat_tag_ptr[idx_k][15:5]  == desc_pref_w0[15:5]);
                                pat_hit_hi[idx_k] <= (pat_tag_ptr[idx_k][31:16] == desc_pref_w0[31:16]);
                            end
                            if (scan_next2_in_cache) begin
                                desc_bram_addr  <= {scan_rd_p2[8:0], 1'b0};
                                desc_pref_valid <= 1'b1;
                            end else begin
                                desc_pref_valid <= 1'b0;
                            end
                            state <= S_EVAL_PREP;
                        end else begin
                            state <= S_SCAN_CHECK;
                        end
                    end
                end

                S_COMPACT_TAIL: begin
                    case (tail_stage)
                        2'd0: begin
                            desc_bram_addr <= {scan_rd_idx[8:0], 1'b1};
                            tail_stage     <= 2'd1;
                        end
                        2'd1: begin
                            desc_bram_we   <= 1'b1;
                            desc_bram_addr <= {scan_wr_idx[8:0], 1'b0};
                            desc_bram_din  <= desc_bram_dout;
                            tail_stage     <= 2'd2;
                        end
                        2'd2: begin
                            desc_bram_we   <= 1'b1;
                            desc_bram_addr <= {scan_wr_idx[8:0], 1'b1};
                            desc_bram_din  <= desc_bram_dout;
                            scan_rd_idx    <= scan_rd_idx + 10'd1;
                            scan_wr_idx    <= scan_wr_idx + 10'd1;
                            tail_stage     <= 2'd3;
                        end
                        default: begin
                            if (scan_rd_idx < desc_count) begin
                                desc_bram_addr <= {scan_rd_idx[8:0], 1'b0};
                                tail_stage     <= 2'd0;
                            end else begin
                                desc_count <= scan_wr_idx;
                                state      <= S_DONE;
                            end
                        end
                    endcase
                end

                S_WAIT_CLEAR: begin
                    if (render_ready)
                        state <= S_EVAL_DESC;
                end

                // --- Tier 3: Pattern Cache Miss Refill & Clock/NRU Victim Selection ---
                // Note: Full cache hits (pat_addr_hit && pat_tag_words >= pat_req_words)
                // already branch directly to S_PAT_STREAM via pat_hit_any in S_EVAL_DESC.
                S_PAT_LOOKUP: begin
                    if (pat_addr_hit[pat_scan_idx]) begin
                        // Same pointer, larger word count needed: refill same slot
                        pat_active_slot <= pat_scan_idx;
                        state           <= S_PAT_FILL_REQ;
                    end else begin
                        if (!pat_tag_valid[pat_scan_idx] && !pat_free_found) begin
                            pat_free_found <= 1'b1;
                            pat_free_slot  <= pat_scan_idx;
                        end
                        if ((pat_nru[pat_scan_idx] == 2'd0) && !pat_zero_found) begin
                            pat_zero_found <= 1'b1;
                            pat_zero_slot  <= pat_scan_idx;
                        end

                        if (pat_scan_idx == 4'd15) begin
                            if (pat_free_found || (!pat_tag_valid[4'd15])) begin
                                pat_active_slot <= pat_free_found ? pat_free_slot : 4'd15;
                                state           <= S_PAT_FILL_REQ;
                            end else if (pat_zero_found || (pat_nru[4'd15] == 2'd0)) begin
                                pat_active_slot <= pat_zero_found ? pat_zero_slot : 4'd15;
                                state           <= S_PAT_FILL_REQ;
                            end else begin
                                // NRU Clock pass: decrement all counters and re-scan
                                for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1)
                                    pat_nru[idx_k] <= pat_nru[idx_k] - 2'd1;
                                pat_scan_idx   <= 4'd0;
                                pat_free_found <= 1'b0;
                                pat_zero_found <= 1'b0;
                            end
                        end else begin
                            pat_scan_idx <= pat_scan_idx + 4'd1;
                        end
                    end
                end

                // --- Pattern Cache Miss: Load ONLY Actual Sprite Size (drain full 4-beat burst) ---
                S_PAT_FILL_REQ: begin
                    if (pat_pref_mode && (start_line || pending_start_line) && !avm_read) begin
                        pat_pref_mode <= 1'b0;
                        state         <= S_IDLE;
                    end else begin
                        avm_address <= d_data_ptr + {21'd0, pat_fill_idx, 3'b000};
                        avm_read    <= 1'b1;
                        if (avm_read && !avm_waitrequest) begin
                            avm_read      <= 1'b0;
                            desc_beat_cnt <= 2'd0;
                            state         <= S_PAT_FILL_WAIT;
                        end
                    end
                end

                S_PAT_FILL_WAIT: begin
                    if (avm_readdatavalid) begin
                        if (pat_fill_rem != 8'd0) begin
                            pat_bram_we   <= 1'b1;
                            pat_bram_addr <= {pat_active_slot, pat_fill_idx[6:0]};
                            pat_bram_din  <= avm_readdata;
                            pat_fill_idx  <= pat_fill_idx + 8'd1;
                            pat_fill_rem  <= pat_fill_rem - 8'd1;
                        end

                        if (desc_beat_cnt == 2'd3) begin
                            if (pat_fill_rem <= 8'd1) begin
                                state <= S_PAT_COMMIT;
                            end else begin
                                state <= S_PAT_FILL_REQ;
                            end
                        end else begin
                            desc_beat_cnt <= desc_beat_cnt + 2'd1;
                        end
                    end
                end

                S_PAT_COMMIT: begin
                    pat_tag_ptr[pat_active_slot]   <= d_data_ptr[31:5];
                    pat_tag_words[pat_active_slot] <= pat_req_words;
                    pat_tag_valid[pat_active_slot] <= 1'b1;
                    pat_nru[pat_active_slot]       <= 2'd1;
                    if (pat_pref_mode) begin
                        pat_pref_idx <= pat_pref_idx + 10'd1;
                        state        <= S_PAT_PREF_NEXT;
                    end else begin
                        state <= S_WAIT_START;
                    end
                end

                // --- VBlank/Idle Pattern-Cache Pre-Warming for small sprites (<= 1024B) ---
                S_PAT_PREF_RD0: begin
                    desc_bram_addr <= {pat_pref_idx[8:0], 1'b1};
                    state          <= S_PAT_PREF_RD1;
                end

                S_PAT_PREF_RD1: begin
                    d_data_ptr <= desc_bram_dout[31:0];
                    state      <= S_PAT_PREF_RD2;
                end

                S_PAT_PREF_RD2: begin
                    d_height  <= desc_bram_dout[63:48];
                    d_width_b <= desc_bram_dout[47:40];
                    for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                        pat_hit_lo[idx_k] <= pat_tag_valid[idx_k] && (pat_tag_ptr[idx_k][15:5]  == d_data_ptr[15:5]);
                        pat_hit_hi[idx_k] <= (pat_tag_ptr[idx_k][31:16] == d_data_ptr[31:16]);
                    end
                    state <= S_PAT_PREF_CHK;
                end

                S_PAT_PREF_CHK: begin
                    d_height_zero     <= (d_height == 16'd0);
                    eval_small_sprite <= is_small_sprite;
                    eval_small_words  <= small_words_calc[7:0];
                    pat_addr_hit      <= pat_hit_lo & pat_hit_hi;
                    state             <= S_PAT_PREF_CHK2;
                end

                S_PAT_PREF_CHK2: begin
                    begin: pat_pref_chk2_blk
                        reg [15:0] pat_pref_hit_v;
                        pat_pref_hit_v = 16'd0;
                        for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1)
                            pat_pref_hit_v[idx_k] = pat_addr_hit[idx_k] &&
                                                    (pat_tag_words[idx_k] >= eval_small_words);
                        pat_hit_any <= |pat_pref_hit_v;
                    end
                    state <= S_PAT_PREF_DEC;
                end

                S_PAT_PREF_DEC: begin
                    if (start_line || pending_start_line) begin
                        pat_pref_mode <= 1'b0;
                        state         <= S_IDLE;
                    end else if (d_height_zero) begin
                        pat_pref_idx  <= desc_count;
                        pat_pref_mode <= 1'b0;
                        state         <= S_IDLE;
                    end else if (eval_small_sprite && !pat_hit_any) begin
                        pat_req_words  <= eval_small_words;
                        pat_fill_rem   <= eval_small_words;
                        pat_scan_idx   <= 4'd0;
                        pat_fill_idx   <= 8'd0;
                        pat_free_found <= 1'b0;
                        pat_zero_found <= 1'b0;
                        state          <= S_PAT_LOOKUP;
                    end else begin
                        pat_pref_idx <= pat_pref_idx + 10'd1;
                        state        <= S_PAT_PREF_NEXT;
                    end
                end

                S_PAT_PREF_NEXT: begin
                    if (start_line || pending_start_line || (pat_pref_idx >= desc_count)) begin
                        pat_pref_mode <= 1'b0;
                        state         <= S_IDLE;
                    end else begin
                        desc_bram_addr <= {pat_pref_idx[8:0], 1'b0};
                        state          <= S_PAT_PREF_RD0;
                    end
                end

                S_WAIT_START: begin
                    if (render_ready) begin
                        launch_sprite_regs;
                        pat_rd_stage <= 2'd0;
                        state        <= S_PAT_STREAM;
                    end
                end

                // --- Stream from Pattern Cache BSRAM (0 RAM Accesses) ---
                S_PAT_STREAM: begin
                    case (pat_rd_stage)
                        2'd0: begin
                            if (stream_ack) begin
                                pat_bram_addr <= {pat_active_slot, pat_line_off + words_done[6:0]};
                                pat_rd_stage  <= 2'd1;
                            end
                        end
                        2'd1: begin
                            pat_rd_stage <= 2'd2;
                        end
                        default: begin
                            pat_rd_stage <= 2'd0;
                            words_done   <= words_done + 9'd1;
                            words_rem    <= words_rem - 9'd1;
                            stream_word64 <= pat_bram_dout;
                            stream_valid  <= !zero_skip_en || (pat_bram_dout != 64'h0);
                            if (words_rem == 9'd1) begin
                                sprite_active <= 1'b0;
                                scan_rd_idx   <= scan_rd_next;
                                state         <= desc_pref_valid ? S_PREF_LOAD : S_SCAN_CHECK;
                            end
                        end
                    endcase
                end

                // --- Tier 2: Concurrent Preload-FIFO Producer & Consumer (Sprites > 1024 B) ---
                S_PL_STREAM: begin
                    begin: pl_blk
                        reg pl_push;
                        reg pl_pop;
                        pl_push = avm_readdatavalid && pl_burst_active && (pl_fetch_rem != 9'd0);
                        pl_pop  = 1'b0;

                        // Producer: Prefetch 4-beat bursts into 4 KiB Preload-FIFO (drain all 4 beats)
                        if (!pl_burst_active) begin
                            if (words_rem == 9'd0) begin
                                sprite_active <= 1'b0;
                                scan_rd_idx   <= scan_rd_next;
                                state         <= desc_pref_valid ? S_PREF_LOAD : S_SCAN_CHECK;
                            end else if ((pl_fetch_rem != 9'd0) && (pl_count <= 10'd496)) begin
                                avm_address <= cur_line_data_addr + {20'd0, pl_words_fetched, 3'b000};
`ifdef SPR_USE_DDR3
                                if ((pl_fetch_rem >= 9'd16) && (cur_line_data_addr[4:3] == 2'b00))
                                    avm_burst_mode_r <= 2'd2; // burst-16 (128B)
                                else if ((pl_fetch_rem >= 9'd8) && (cur_line_data_addr[4:3] == 2'b00))
                                    avm_burst_mode_r <= 2'd1; // burst-8 (64B)
                                else
                                    avm_burst_mode_r <= 2'd0; // burst-4 (32B)
`endif
                                avm_read    <= 1'b1;
                                if (avm_read && !avm_waitrequest) begin
                                    avm_read        <= 1'b0;
                                    pl_burst_active <= 1'b1;
`ifdef SPR_USE_DDR3
                                    pl_burst_rem    <= (avm_burst_mode_r == 2'd2) ? 4'd15 :
                                                       (avm_burst_mode_r == 2'd1) ? 4'd7  : 4'd3;
`else
                                    pl_burst_rem    <= 2'd3;
`endif
                                end
                            end
                        end else if (avm_readdatavalid) begin
                            if (pl_fetch_rem != 9'd0) begin
                                pl_wr_ptr        <= pl_wr_ptr + 9'd1;
                                pl_words_fetched <= pl_words_fetched + 9'd1;
                                pl_fetch_rem     <= pl_fetch_rem - 9'd1;
                            end
`ifdef SPR_USE_DDR3
                            if (pl_burst_rem == 4'd0) begin
                                pl_burst_active  <= 1'b0;
                                avm_burst_mode_r <= 2'd0;
                            end else
                                pl_burst_rem <= pl_burst_rem - 4'd1;
`else
                            if (pl_burst_rem == 2'd0)
                                pl_burst_active <= 1'b0;
                            else
                                pl_burst_rem <= pl_burst_rem - 2'd1;
`endif
                        end

                        // Consumer: Launch sprite once previous pipeline is idle, then stream Preload-FIFO
                        if (!pl_started) begin
                            if (render_ready) begin
                                launch_sprite_regs;
                                pl_started <= 1'b1;
                            end
                        end else if (!pl_rd_stage) begin
                            if (pl_count > 10'd0 && (words_rem != 9'd0) && stream_ack)
                                pl_rd_stage <= 1'b1;
                        end else begin
                            pl_rd_stage       <= 1'b0;
                            pl_pop            = 1'b1;
                            pl_rd_ptr         <= pl_rd_ptr + 9'd1;
                            pl_words_streamed <= pl_words_streamed + 9'd1;
                            words_rem         <= words_rem - 9'd1;
                            stream_word64 <= pl_bram_dout;
                            stream_valid  <= !zero_skip_en || (pl_bram_dout != 64'h0);
                        end

                        case ({pl_push, pl_pop})
                            2'b10:   pl_count <= pl_count + 10'd1;
                            2'b01:   pl_count <= pl_count - 10'd1;
                            default: pl_count <= pl_count;
                        endcase
                    end
                end

                S_PREF_LOAD: begin
                    d_y_pos    <= desc_pref_w0[63:48];
                    d_x_pos    <= desc_pref_w0[47:32];
                    d_data_ptr <= desc_pref_w0[31:0];
                    d_height   <= desc_pref_w1[63:48];
                    d_width_b  <= desc_pref_w1[47:40];
                    d_fmt      <= desc_pref_w1[39:32];
                    d_prio     <= desc_pref_w1[31:24];
                    d_alpha    <= desc_pref_w1[23:16];
                    d_ctrl     <= desc_pref_w1[15:0];
                    eval_dy    <= {{4{cur_y[11]}}, cur_y} - desc_pref_w0[63:48];
                    eval_eff_w <= desc_pref_w1[47:40];
                    for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                        pat_hit_lo[idx_k] <= pat_tag_valid[idx_k] && (pat_tag_ptr[idx_k][15:5]  == desc_pref_w0[15:5]);
                        pat_hit_hi[idx_k] <= (pat_tag_ptr[idx_k][31:16] == desc_pref_w0[31:16]);
                    end
                    if (scan_rd_next < desc_count) begin
                        desc_bram_addr  <= {scan_rd_next[8:0], 1'b0};
                        desc_pref_valid <= 1'b1;
                    end else begin
                        desc_pref_valid <= 1'b0;
                    end
                    state <= S_EVAL_PREP;
                end

                S_DONE: begin
                    sprite_active    <= 1'b0;
                    line_done        <= 1'b1;
                    line_perf_active <= 1'b0;
                    if (cur_line_spr_cnt > max_spr_per_line)
                        max_spr_per_line <= cur_line_spr_cnt;
                    if (cur_line_cyc > max_line_cyc)
                        max_line_cyc <= cur_line_cyc;
                    state            <= S_IDLE;
                end
            endcase
        end
    end

endmodule
