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
    output reg  [4:0]  spr_fmt,
    output reg  [7:0]  spr_prio,
    output reg  [7:0]  spr_alpha,
    output reg  [1:0]  spr_blend_mode,
    output reg  [8:0]  spr_x_scale,
    output reg         spr_smooth,
    output reg         spr_h_flip,
    output reg  [14:0] spr_w_px,
    output reg  [1:0]  spr_ham_alpha,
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
            staged_ptr   <= 32'h0000_1000;
            active_ptr   <= 32'h0000_1000;
            ptr_updated  <= 1'b1;
            engine_en    <= 1'b1;
`else
            staged_ptr   <= 32'h0000_0000;
            active_ptr   <= 32'h0000_0000;
            ptr_updated  <= 1'b0;
            engine_en    <= 1'b0;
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
                active_ptr  <= staged_ptr;
                ptr_updated <= 1'b0;
            end
        end
    end

    always @(*) begin
        case (reg_addr)
            4'd0: reg_rdata = active_ptr[31:16];
            4'd1: reg_rdata = active_ptr[15:0];
            4'd2: reg_rdata = {12'd0, y_sorted_en, cap_en, zero_skip_en, engine_en};
            4'd3: reg_rdata = {15'd0, line_done};
            default: reg_rdata = 16'h0000;
        endcase
    end

    // ----------------------------------------------------------------
    // Tier 1: Dynamic Descriptor Ringbuffer Cache (4 BSRAMs, 1024 x 64b = 512 slots)
    //   256 pair-valid bits (1 bit per 2-descriptor burst) + 1 FF pair_even_past
    //   keeps LUT/FF count half of 512-bit valid while preventing tall sprites
    //   from blocking the rest of the cache.
    // ----------------------------------------------------------------
    (* syn_ramstyle = "block_ram" *) reg [63:0] desc_bram [0:1023];
    reg [255:0] desc_pair_valid;
    reg [7:0]   desc_wr_pair;
    reg [8:0]   desc_active_pairs;
    reg [8:0]   scan_pair_off;
    reg [7:0]   scan_pair;
    reg         scan_sub;
    reg         pair_even_past;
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
    reg [8:0]  pl_words_streamed;
    reg        pl_burst_active;
    reg [1:0]  pl_burst_rem;
    reg        pl_rd_stage;

    reg [63:0] pl_bram_dout;
    wire [8:0] line_words = {1'b0, eval_eff_w}; // eval_eff_w is in 64-bit words (8 bytes)
    always @(posedge clk) begin
        if (avm_readdatavalid && (state == S_PL_STREAM) && pl_burst_active && (pl_words_fetched < line_words))
            pl_bram[pl_wr_ptr] <= avm_readdata;
        pl_bram_dout <= pl_bram[pl_rd_ptr];
    end

    // ----------------------------------------------------------------
    // Tier 3: Sprite Pattern Cache (8 BSRAMs, 2048 x 64b = 16 KiB)
    //   16 slots x 128 x 64-bit words (<= 1024 Bytes per sprite)
    // ----------------------------------------------------------------
    (* syn_ramstyle = "block_ram" *) reg [63:0] pat_bram [0:2047];
    reg [31:0] pat_tag_ptr   [0:15];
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
    localparam S_NEXT_DESC     = 5'd16;
    localparam S_DONE          = 5'd17;
    localparam S_PAT_COMMIT    = 5'd18;

    reg [4:0]  state;
    reg signed [15:0] eval_dy;
    reg [7:0]         eval_eff_w;
    reg               eval_vis;
    reg               eval_past_end;
    reg [15:0]        eval_rel_y;
    reg               eval_small_sprite;
    reg [7:0]         eval_small_words;
    reg [14:0]        eval_spr_w_px;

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

    function [14:0] calc_spr_w_px(input [7:0] eff_w, input [4:0] fmt, input [1:0] ham_alpha);
        reg [14:0] w;
        begin
            w = {7'd0, eff_w};
            case (fmt)
                5'd0:         calc_spr_w_px = w << 6;                         // 64 (CLUT01)
                5'd1:         calc_spr_w_px = w << 5;                         // 32 (CLUT02)
                5'd2:         calc_spr_w_px = (w << 4) + (w << 2) + w;        // 21 (CLUT03)
                5'd3:         calc_spr_w_px = w << 4;                         // 16 (CLUT04)
                5'd4:         calc_spr_w_px = (w << 3) + (w << 2);            // 12 (CLUT05)
                5'd5:         calc_spr_w_px = (w << 3) + (w << 1);            // 10 (CLUT06)
                5'd6:         calc_spr_w_px = (w << 3) + w;                   // 9  (CLUT07)
                5'd7:         calc_spr_w_px = w << 3;                         // 8  (CLUT08)
                5'd8: case (ham_alpha)                                        // HAM04
                    2'd1:     calc_spr_w_px = (w << 3) + (w << 1);            // 10
                    2'd2:     calc_spr_w_px = (w << 3) + w;                   // 9
                    2'd3:     calc_spr_w_px = w << 3;                         // 8
                    default:  calc_spr_w_px = w << 4;                         // 16
                endcase
                5'd9: case (ham_alpha)                                        // HAM06
                    2'd1:     calc_spr_w_px = (w << 3) + (w << 1);            // 10
                    2'd2,
                    2'd3:     calc_spr_w_px = w << 3;                         // 8
                    default:  calc_spr_w_px = w << 4;                         // 16
                endcase
                5'd10, 5'd11,
                5'd18, 5'd19: case (ham_alpha)                                // HAM08/12_686/D
                    2'd1:     calc_spr_w_px = (w << 2) + (w << 1);            // 6
                    2'd2,
                    2'd3:     calc_spr_w_px = (w << 2) + w;                   // 5
                    default:  calc_spr_w_px = w << 3;                         // 8
                endcase
                5'd12, 5'd17: case (ham_alpha)                                // HAM12_5555/5D
                    2'd1:     calc_spr_w_px = (w << 2) + (w << 1) + w;        // 7
                    2'd2:     calc_spr_w_px = (w << 2) + (w << 1);            // 6
                    2'd3:     calc_spr_w_px = (w << 2) + w;                   // 5
                    default:  calc_spr_w_px = (w << 3) + (w << 1);            // 10
                endcase
                5'd13: case (ham_alpha)                                       // HAM16_12x4
                    2'd1,
                    2'd2:     calc_spr_w_px = w << 2;                         // 4
                    2'd3:     calc_spr_w_px = (w << 1) + w;                   // 3
                    default:  calc_spr_w_px = (w << 2) + w;                   // 5
                endcase
                5'd14:        calc_spr_w_px = (ham_alpha == 2'd0) ? (w << 2) : ((w << 1) + w); // 4 or 3
                5'd15:        calc_spr_w_px = w << 2;                         // 4  (RGB16)
                5'd16:        calc_spr_w_px = w << 1;                         // 2  (ARGB32)
                default:      calc_spr_w_px = w << 3;
            endcase
        end
    endfunction

    wire [15:0] small_words_calc = {8'd0, d_height[7:0]} * {8'd0, d_width_b[7:0]};
    wire        is_small_sprite  = (d_height != 16'd0) && (d_height[15:8] == 8'd0) &&
                                   (d_width_b != 8'd0) &&
                                   (small_words_calc <= 16'd128);

    assign avm_burstcount = 4'd4;

    integer idx_k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                  <= S_IDLE;
            avm_address            <= 32'h0;
            avm_read               <= 1'b0;
            sprite_active          <= 1'b0;
            spr_ham_alpha          <= 2'd0;
            spr_start_line         <= 1'b0;
            stream_valid           <= 1'b0;
            stream_word64          <= 64'h0;
            line_done              <= 1'b1;
            words_rem              <= 9'd0;
            words_done             <= 9'd0;
            cur_line_data_addr     <= 32'h0;

            desc_pair_valid        <= 256'd0;
            desc_wr_pair           <= 8'd0;
            desc_active_pairs      <= 9'd0;
            scan_pair_off          <= 9'd0;
            scan_pair              <= 8'd0;
            scan_sub               <= 1'b0;
            pair_even_past         <= 1'b0;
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
            pl_words_streamed      <= 9'd0;
            pl_burst_active        <= 1'b0;
            pl_burst_rem           <= 2'd0;
            pl_rd_stage            <= 1'b0;

            pat_tag_valid          <= 16'd0;
            for (idx_k = 0; idx_k < 16; idx_k = idx_k + 1) begin
                pat_tag_ptr[idx_k]   <= 32'd0;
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
        end else begin
            stream_valid <= 1'b0;
            spr_start_line <= 1'b0;
            desc_bram_we <= 1'b0;
            pat_bram_we  <= 1'b0;
            if (start_line && (state != S_IDLE))
                pending_start_line <= 1'b1;

            // VBlank: 1-cycle cache invalidate for descriptor & pattern caches
            if (vblank_pulse) begin
                desc_pair_valid    <= 256'd0;
                desc_wr_pair       <= 8'd0;
                desc_active_pairs  <= 9'd0;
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
                    if ((start_line || pending_start_line) && engine_en && active_ptr != 32'h0) begin
                        pending_start_line <= 1'b0;
                        line_done          <= 1'b0;
                        desc_prefetch_mode <= 1'b0;
                        if (desc_cached_base != active_ptr) begin
                            // First frame or pointer changed without VBlank pulse
                            desc_pair_valid   <= 256'd0;
                            desc_wr_pair      <= 8'd0;
                            desc_active_pairs <= 9'd0;
                            desc_fetch_addr   <= active_ptr;
                            desc_cached_base  <= active_ptr;
                            desc_list_end     <= 1'b0;
                            scan_pair_off     <= 9'd0;
                            scan_pair         <= 8'd0;
                            scan_sub          <= 1'b0;
                            state             <= S_DESC_FETCH;
                        end else begin
                            scan_pair_off <= 9'd0;
                            scan_pair     <= desc_wr_pair;
                            scan_sub      <= 1'b0;
                            state         <= S_SCAN_CHECK;
                        end
                    end else if (engine_en && active_ptr != 32'h0 && !desc_list_end &&
                                 (desc_cached_base == active_ptr) && (desc_active_pairs < 9'd256)) begin
                        // Background prefetch of descriptor pairs during VBlank / idle / active display
                        if (!desc_pair_valid[desc_wr_pair]) begin
                            desc_prefetch_mode <= 1'b1;
                            state              <= S_DESC_FETCH;
                        end else begin
                            desc_wr_pair <= desc_wr_pair + 8'd1;
                        end
                    end
                end

                // --- Fetch 2 Descriptors (BURSTCNT = 4 x 64-bit) into Ringbuffer BSRAM ---
                S_DESC_FETCH: begin
                    avm_address <= desc_fetch_addr;
                    avm_read    <= 1'b1;
                    if (avm_read && !avm_waitrequest) begin
                        avm_read               <= 1'b0;
                        desc_beat_cnt          <= 2'd0;
                        desc_sentinel_in_burst <= 1'b0;
                        if (!desc_prefetch_mode && (scan_pair_off == 9'd256)) begin
                            scan_pair_off <= 9'd255;
                            scan_pair     <= desc_wr_pair;
                            scan_sub      <= 1'b0;
                        end
                        state                  <= S_DESC_WAIT;
                    end
                end

                S_DESC_WAIT: begin
                    if (avm_readdatavalid) begin
                        desc_bram_we <= 1'b1;
                        case (desc_beat_cnt)
                            2'd0: desc_bram_addr <= {desc_wr_pair, 2'b00};
                            2'd1: begin
                                desc_bram_addr <= {desc_wr_pair, 2'b01};
                                if (avm_readdata[63:48] == 16'd0) begin
                                    desc_sentinel_in_burst <= 1'b1;
                                    desc_list_end          <= 1'b1;
                                end else begin
                                    desc_pair_valid[desc_wr_pair] <= 1'b1;
                                end
                            end
                            2'd2: desc_bram_addr <= {desc_wr_pair, 2'b10};
                            2'd3: begin
                                desc_bram_addr <= {desc_wr_pair, 2'b11};
                                if (!desc_sentinel_in_burst) begin
                                    desc_wr_pair      <= desc_wr_pair + 8'd1;
                                    desc_active_pairs <= desc_active_pairs + 9'd1;
                                    if (avm_readdata[63:48] == 16'd0) begin
                                        desc_list_end <= 1'b1;
                                    end else begin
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

                // --- Check Descriptor Ringbuffer Pair ---
                S_SCAN_CHECK: begin
                    if (scan_pair_off < 9'd256) begin
                        if (desc_pair_valid[scan_pair]) begin
                            desc_bram_addr <= {scan_pair, scan_sub, 1'b0};
                            state          <= S_CACHE_RD0;
                        end else begin
                            scan_pair_off <= scan_pair_off + 9'd1;
                            scan_pair     <= scan_pair + 8'd1;
                            scan_sub      <= 1'b0;
                        end
                    end else if (desc_list_end) begin
                        state <= S_DONE;
                    end else if (desc_active_pairs < 9'd256) begin
                        if (!desc_pair_valid[desc_wr_pair]) begin
                            desc_prefetch_mode <= 1'b0;
                            state              <= S_DESC_FETCH;
                        end else begin
                            desc_wr_pair <= desc_wr_pair + 8'd1;
                        end
                    end else begin
                        state <= S_DONE;
                    end
                end

                S_CACHE_RD0: begin
                    // Wait 1 cycle for word 0 BRAM read, issue word 1 address
                    desc_bram_addr <= {scan_pair, scan_sub, 1'b1};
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
                    state      <= S_EVAL_PREP2;
                end

                S_EVAL_PREP2: begin
                    begin: eval_prep2_blk
                        reg [15:0] src_y;
                        reg [15:0] pat_hit_vec_w;
                        case (d_ctrl[5:3])
                            3'd1:    src_y = eval_dy >> 1;
                            3'd2:    src_y = eval_dy >> 2;
                            3'd3:    src_y = eval_dy << 1;
                            3'd4:    src_y = eval_dy << 2;
                            default: src_y = eval_dy;
                        endcase
                        eval_past_end     <= !eval_dy[15] && (src_y >= d_height);
                        eval_vis          <= (d_height != 16'd0) && (d_prio != 8'h00) && (d_width_b != 8'd0) && !eval_dy[15] && (src_y < d_height);
                        eval_rel_y        <= d_ctrl[7] ? (d_height - 16'd1 - src_y) : src_y;
                        eval_small_sprite <= is_small_sprite;
                        eval_small_words  <= small_words_calc[7:0];
                        eval_spr_w_px     <= calc_spr_w_px(eval_eff_w, d_fmt[4:0], d_ctrl[12:11]);
                        pat_hit_vec_w      = pat_hit_lo & pat_hit_hi;
                        pat_hit_any       <= |pat_hit_vec_w;
                        pat_hit_slot      <= 4'd0;
                        for (idx_k = 15; idx_k >= 0; idx_k = idx_k - 1)
                            if (pat_hit_vec_w[idx_k]) pat_hit_slot <= idx_k[3:0];
                    end
                    state <= S_EVAL_DESC;
                end

                S_EVAL_DESC: begin
                    if (d_height == 16'd0) begin
                        desc_list_end <= 1'b1;
                        state         <= S_DONE;
                    end else if (y_sorted_en && eval_dy[15]) begin
                        // Y-Early-Out: list is Y-sorted and d_y_pos > cur_y
                        state <= S_DONE;
                    end else if (eval_vis) begin
                        if (render_ready) begin
                            if (scan_sub == 1'b0)
                                pair_even_past <= 1'b0;
                            words_rem          <= line_words;
                            words_done         <= 9'd0;
                            cur_line_data_addr <= d_data_ptr + ({16'd0, eval_rel_y} * {24'd0, eval_eff_w} * 8);

                            sprite_active  <= 1'b1;
                            spr_x          <= d_x_pos;
                            spr_fmt        <= d_fmt[4:0];
                            spr_prio       <= d_prio;
                            spr_alpha      <= d_alpha;
                            spr_blend_mode <= d_ctrl[10:9];
                            case (d_ctrl[2:0])
                                3'd1:    spr_x_scale <= 9'd32;
                                3'd2:    spr_x_scale <= 9'd16;
                                3'd3:    spr_x_scale <= 9'd128;
                                3'd4:    spr_x_scale <= 9'd256;
                                default: spr_x_scale <= 9'd64;
                            endcase
                            spr_smooth     <= d_ctrl[8];
                            spr_h_flip     <= d_ctrl[6];
                            spr_w_px       <= eval_spr_w_px;
                            spr_ham_alpha  <= d_ctrl[12:11];
                            spr_start_line <= 1'b1;

                            if (eval_small_sprite) begin
                                pat_req_words   <= eval_small_words;
                                pat_fill_rem    <= eval_small_words;
                                pat_line_off    <= eval_rel_y[6:0] * eval_eff_w[6:0];
                                if (pat_hit_any && (pat_tag_words[pat_hit_slot] >= eval_small_words)) begin
                                    // Fast-path Cache Hit: skip 16-cycle S_PAT_LOOKUP (leave pat_nru untouched for timing)
                                    pat_active_slot <= pat_hit_slot;
                                    pat_bram_addr   <= {pat_hit_slot, (eval_rel_y[6:0] * eval_eff_w[6:0])};
                                    pat_rd_stage    <= 2'd1;
                                    state           <= S_PAT_STREAM;
                                end else begin
                                    pat_scan_idx    <= 4'd0;
                                    pat_free_found  <= 1'b0;
                                    pat_zero_found  <= 1'b0;
                                    state           <= S_PAT_LOOKUP;
                                end
                            end else begin
                                pl_wr_ptr         <= 9'd0;
                                pl_rd_ptr         <= 9'd0;
                                pl_count          <= 10'd0;
                                pl_words_fetched  <= 9'd0;
                                pl_words_streamed <= 9'd0;
                                pl_burst_active   <= 1'b0;
                                pl_burst_rem      <= 2'd0;
                                pl_rd_stage       <= 1'b0;
                                state             <= S_PL_STREAM;
                            end
                        end
                    end else begin
                        if (scan_sub == 1'b0) begin
                            pair_even_past <= (y_sorted_en && eval_past_end && !cur_y[11] && (cur_y < 12'sd300));
                        end else if (y_sorted_en && eval_past_end && pair_even_past && !cur_y[11] && (cur_y < 12'sd300)) begin
                            // Both sprites in pair have expired -> free pair slot immediately
                            desc_pair_valid[scan_pair] <= 1'b0;
                            desc_active_pairs          <= desc_active_pairs - 9'd1;
                        end
                        state <= S_NEXT_DESC;
                    end
                end

                S_WAIT_CLEAR: begin
                    if (render_ready)
                        state <= S_EVAL_DESC;
                end

                // --- Tier 3: Pattern Cache Tag Lookup & Clock/NRU Victim Selection ---
                S_PAT_LOOKUP: begin
                    if (pat_tag_valid[pat_scan_idx] && (pat_tag_ptr[pat_scan_idx][31:5] == d_data_ptr[31:5])) begin
                        pat_active_slot <= pat_scan_idx;
                        if (pat_tag_words[pat_scan_idx] >= pat_req_words) begin
                            // Cache Hit: 0 RAM accesses!
                            if (pat_nru[pat_scan_idx] != 2'd3)
                                pat_nru[pat_scan_idx] <= pat_nru[pat_scan_idx] + 2'd1;
                            pat_rd_stage    <= 2'd0;
                            state           <= S_PAT_STREAM;
                        end else begin
                            // Same pointer, larger word count needed: refill same slot
                            pat_fill_idx    <= 8'd0;
                            state           <= S_PAT_FILL_REQ;
                        end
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
                                pat_fill_idx    <= 8'd0;
                                state           <= S_PAT_FILL_REQ;
                            end else if (pat_zero_found || (pat_nru[4'd15] == 2'd0)) begin
                                pat_active_slot <= pat_zero_found ? pat_zero_slot : 4'd15;
                                pat_fill_idx    <= 8'd0;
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
                    avm_address <= d_data_ptr + {21'd0, pat_fill_idx, 3'b000};
                    avm_read    <= 1'b1;
                    if (avm_read && !avm_waitrequest) begin
                        avm_read      <= 1'b0;
                        desc_beat_cnt <= 2'd0;
                        state         <= S_PAT_FILL_WAIT;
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
                    pat_tag_ptr[pat_active_slot]   <= d_data_ptr;
                    pat_tag_words[pat_active_slot] <= pat_req_words;
                    pat_tag_valid[pat_active_slot] <= 1'b1;
                    pat_nru[pat_active_slot]       <= 2'd1;
                    pat_rd_stage                   <= 2'd0;
                    state                          <= S_PAT_STREAM;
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
                            if (!zero_skip_en || pat_bram_dout != 64'h0) begin
                                stream_word64 <= pat_bram_dout;
                                stream_valid  <= 1'b1;
                            end
                            if ((words_done + 9'd1) >= line_words)
                                state <= S_NEXT_DESC;
                        end
                    endcase
                end

                // --- Tier 2: Concurrent Preload-FIFO Producer & Consumer (Sprites > 1024 B) ---
                S_PL_STREAM: begin
                    begin: pl_blk
                        reg pl_push;
                        reg pl_pop;
                        pl_push = avm_readdatavalid && pl_burst_active && (pl_words_fetched < line_words);
                        pl_pop  = 1'b0;

                        // Producer: Prefetch 4-beat bursts into 4 KiB Preload-FIFO (drain all 4 beats)
                        if (!pl_burst_active) begin
                            if ((pl_words_streamed >= line_words)) begin
                                state <= S_NEXT_DESC;
                            end else if (pl_words_fetched < line_words && (pl_count <= 10'd508)) begin
                                avm_address <= cur_line_data_addr + {20'd0, pl_words_fetched, 3'b000};
                                avm_read    <= 1'b1;
                                if (avm_read && !avm_waitrequest) begin
                                    avm_read        <= 1'b0;
                                    pl_burst_active <= 1'b1;
                                    pl_burst_rem    <= 2'd3;
                                end
                            end
                        end else if (avm_readdatavalid) begin
                            if (pl_words_fetched < line_words) begin
                                pl_wr_ptr        <= pl_wr_ptr + 9'd1;
                                pl_words_fetched <= pl_words_fetched + 9'd1;
                            end
                            if (pl_burst_rem == 2'd0)
                                pl_burst_active <= 1'b0;
                            else
                                pl_burst_rem <= pl_burst_rem - 2'd1;
                        end

                        // Consumer: Stream out of Preload-FIFO to Unpacker
                        if (!pl_rd_stage) begin
                            if (pl_count > 10'd0 && (pl_words_streamed < line_words) && stream_ack)
                                pl_rd_stage <= 1'b1;
                        end else begin
                            pl_rd_stage       <= 1'b0;
                            pl_pop            = 1'b1;
                            pl_rd_ptr         <= pl_rd_ptr + 9'd1;
                            pl_words_streamed <= pl_words_streamed + 9'd1;
                            if (!zero_skip_en || pl_bram_dout != 64'h0) begin
                                stream_word64 <= pl_bram_dout;
                                stream_valid  <= 1'b1;
                            end
                        end

                        case ({pl_push, pl_pop})
                            2'b10:   pl_count <= pl_count + 10'd1;
                            2'b01:   pl_count <= pl_count - 10'd1;
                            default: pl_count <= pl_count;
                        endcase
                    end
                end

                S_NEXT_DESC: begin
                    sprite_active <= 1'b0;
                    if (scan_sub == 1'b0) begin
                        scan_sub       <= 1'b1;
                        desc_bram_addr <= {scan_pair, 1'b1, 1'b0};
                        state          <= S_CACHE_RD0;
                    end else begin
                        scan_sub      <= 1'b0;
                        scan_pair_off <= scan_pair_off + 9'd1;
                        scan_pair     <= scan_pair + 8'd1;
                        if (((scan_pair_off + 9'd1) < 9'd256) && desc_pair_valid[scan_pair + 8'd1]) begin
                            desc_bram_addr <= {(scan_pair + 8'd1), 1'b0, 1'b0};
                            state          <= S_CACHE_RD0;
                        end else begin
                            state <= S_SCAN_CHECK;
                        end
                    end
                end

                S_DONE: begin
                    sprite_active <= 1'b0;
                    line_done     <= 1'b1;
                    state         <= S_IDLE;
                end
            endcase
        end
    end

endmodule
