// ====================================================================
//
//  ddr3_fb_scanout.v
//  Phase 2: Optional Double-Buffered 1280x720p DDR3 Framebuffer Scanout
//
//  Features:
//    - Zero 256-bit FF staging arrays (8 x 512x32b SDPB BSRAM ping-pong):
//      Port A (ui_clk = 100 MHz): writes full 256-bit DDR3 read in 1 cycle!
//      Port B (clk_vid = 74.375 MHz): reads 32-bit word with 3-stage pipeline
//      aligned pixel-exact with sprite_engine (amiga_rgb_d1/d2 -> compositor).
//    - Formats (fb_fmt[1:0], Motorola Big-Endian matching Option-B upload):
//        2'b00 = CLUT8  (1280 B/line =  40 x 32B DDR3 reads, idx 0 = transparent -> bg_rgb)
//        2'b01 = RGB565 (2560 B/line =  80 x 32B DDR3 reads, opaque RGB888 expanded)
//        2'b10 = ARGB32 (5120 B/line = 160 x 32B DDR3 reads, A==0 = transparent -> bg_rgb)
//    - Dedicated 256x24b BSRAM Palette (auto-mirrored from Sprite Palette $DFF826..$DFF82A,
//      or independently written via $DFF850..$DFF854).
//    - Cumulative line address accumulator (0 multipliers).
//    - Sticky fb_underflow flag (cleared on VBlank).
//
// ====================================================================

`timescale 1ns / 1ps

module ddr3_fb_scanout (
    input  wire        rst_n,

    // Control inputs (clk_sys = 28.57 MHz, static during active frame)
    input  wire        clk_sys,
    input  wire        mode_en,
    input  wire        fb_en,
    input  wire [1:0]  fb_fmt,
    input  wire [29:0] fb_ptr_active,
    input  wire [15:0] fb_stride,
    input  wire [23:0] bg_rgb,

    // Palette write port (clk_sys domain: Sprite Palette mirror or $DFF850..$DFF854)
    input  wire        pal_we,
    input  wire [7:0]  pal_waddr,
    input  wire [23:0] pal_wdata,

    // Video Timing (clk_vid = clk_hdmi_pix = 74.375 MHz)
    input  wire        clk_vid,
    input  wire        v720_vbl_pulse,
    input  wire        v720_line_swap,
    input  wire [9:0]  v720_render_y,
    input  wire [10:0] hdmi_cx,
    input  wire [9:0]  hdmi_cy,
    input  wire        hz60,

    // Pipelined RGB24 output (clk_vid domain, pixel 0 valid at cx == fw_720p - 3)
    output reg  [23:0] fb_rgb24,
    output reg         fb_underflow_sys,

    // DDR3 UI Clock Domain (100 MHz) -> sprite_ddr3_adapter FB master port
    input  wire        ui_clk,
    output reg         fb_burst_req,
    output reg  [29:0] fb_burst_byte_addr,
    output reg  [7:0]  fb_burst_blocks_m1,   // 39 (CLUT8), 79 (RGB565), 159 (ARGB32)
    input  wire        fb_burst_busy,
    input  wire        fb_burst_done,
    input  wire        fb_wr_en,
    input  wire [7:0]  fb_wr_idx,            // 0..159 (32-byte block index)
    input  wire [255:0] fb_wr_data
);

    // ----------------------------------------------------------------
    // 1. Dedicated 256 x 24-Bit Framebuffer Palette (1 BSRAM)
    // ----------------------------------------------------------------
    (* syn_ramstyle = "block_ram" *) reg [23:0] fb_pal [0:255];
    reg [23:0] pal_q;
    wire [7:0] pal_raddr;

    always @(posedge clk_sys) begin
        if (pal_we)
            fb_pal[pal_waddr] <= pal_wdata;
    end

    always @(posedge clk_vid) begin
        pal_q <= fb_pal[pal_raddr];
    end

    // ----------------------------------------------------------------
    // 2. clk_vid Domain: Ping-Pong Swap Toggle & Scanout X Counter
    //    Stage 0 (cx = fw-6): Line-BRAM read address
    //    Stage 1 (cx = fw-5): Bank/sub-pixel extract + Palette BRAM read
    //    Stage 2 (cx = fw-4): Output register fb_rgb24 (valid at cx = fw-3!)
    //    Then sprite_engine amiga_rgb_d1 (fw-2), d2 (fw-1), compositor (cx=0).
    // ----------------------------------------------------------------
    wire [10:0] fw_720p = hz60 ? 11'd1650 : 11'd1980;
    wire        fb_read_en_s0 = ((hdmi_cy < 10'd720) && (hdmi_cx < 11'd1274)) ||
                                (((hdmi_cy < 10'd719) || (hdmi_cy == 10'd749)) && (hdmi_cx >= (fw_720p - 11'd6)));

    wire fb_enable_sys = mode_en && fb_en && (fb_ptr_active != 30'd0);
    (* syn_preserve = 1 *) reg fb_act_v1 = 1'b0;
    reg fb_act_v2 = 1'b0;
    wire fb_active_vid = fb_act_v2;

    reg        swap_d_vid = 1'b0;
    reg        vbl_d_vid  = 1'b0;
    reg        fb_swap_tgl_vid = 1'b0;
    reg        fb_vbl_tgl_vid  = 1'b0;
    reg        fb_buf_rd_vid   = 1'b0;
    reg [9:0]  fb_fetch_y_vid  = 10'd0;
    reg [10:0] fb_x_vid        = 11'd0;

    wire swap_rise_vid = v720_line_swap && !swap_d_vid;
    wire vbl_rise_vid  = v720_vbl_pulse && !vbl_d_vid;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            fb_act_v1       <= 1'b0;
            fb_act_v2       <= 1'b0;
            swap_d_vid      <= 1'b0;
            vbl_d_vid       <= 1'b0;
            fb_swap_tgl_vid <= 1'b0;
            fb_vbl_tgl_vid  <= 1'b0;
            fb_buf_rd_vid   <= 1'b0;
            fb_fetch_y_vid  <= 10'd0;
            fb_x_vid        <= 11'd0;
        end else begin
            fb_act_v1  <= fb_enable_sys;
            fb_act_v2  <= fb_act_v1;
            swap_d_vid <= v720_line_swap;
            vbl_d_vid  <= v720_vbl_pulse;

            if (vbl_rise_vid)
                fb_vbl_tgl_vid <= ~fb_vbl_tgl_vid;

            if (swap_rise_vid) begin
                fb_buf_rd_vid  <= ~fb_buf_rd_vid;
                fb_x_vid       <= 11'd0;
                if (fb_active_vid && (v720_render_y < 10'd720)) begin
                    fb_fetch_y_vid  <= v720_render_y;
                    fb_swap_tgl_vid <= ~fb_swap_tgl_vid;
                end
            end else if (fb_read_en_s0) begin
                fb_x_vid <= fb_x_vid + 11'd1;
            end
        end
    end

    // ----------------------------------------------------------------
    // 3. ui_clk (100 MHz) Domain: Line-Fetch Controller & Underflow Detect
    // ----------------------------------------------------------------
    (* syn_preserve = 1 *) reg swap_u1 = 1'b0, swap_u2 = 1'b0;
    reg swap_u3 = 1'b0;
    (* syn_preserve = 1 *) reg vbl_u1 = 1'b0, vbl_u2 = 1'b0;
    reg vbl_u3 = 1'b0;

    wire swap_edge_ui = (swap_u2 != swap_u3);
    wire vbl_edge_ui  = (vbl_u2 != vbl_u3);

    reg        fb_buf_wr_ui   = 1'b1; // opposite half from fb_buf_rd_vid
    reg [29:0] fb_line_addr_u = 30'd0;
    reg        fb_underflow_u = 1'b0;

    always @(posedge ui_clk or negedge rst_n) begin
        if (!rst_n) begin
            swap_u1            <= 1'b0;
            swap_u2            <= 1'b0;
            swap_u3            <= 1'b0;
            vbl_u1             <= 1'b0;
            vbl_u2             <= 1'b0;
            vbl_u3             <= 1'b0;
            fb_buf_wr_ui       <= 1'b1;
            fb_line_addr_u     <= 30'd0;
            fb_underflow_u     <= 1'b0;
            fb_burst_req       <= 1'b0;
            fb_burst_byte_addr <= 30'd0;
            fb_burst_blocks_m1 <= 8'd39;
        end else begin
            swap_u1 <= fb_swap_tgl_vid;
            swap_u2 <= swap_u1;
            swap_u3 <= swap_u2;
            vbl_u1  <= fb_vbl_tgl_vid;
            vbl_u2  <= vbl_u1;
            vbl_u3  <= vbl_u2;

            if (fb_burst_done)
                fb_burst_req <= 1'b0;

            if (vbl_edge_ui)
                fb_underflow_u <= 1'b0;

            if (swap_edge_ui) begin
                if (fb_burst_req || fb_burst_busy)
                    fb_underflow_u <= 1'b1;
                // Write into the buffer half that clk_vid is NOT reading
                fb_buf_wr_ui <= ~fb_buf_rd_vid;

                // Compute 32-byte aligned line address (0 multipliers!)
                if (fb_fetch_y_vid == 10'd0) begin
                    fb_burst_byte_addr <= {fb_ptr_active[29:5], 5'b00000};
                    fb_line_addr_u     <= {fb_ptr_active[29:5], 5'b00000} + {14'd0, fb_stride};
                end else begin
                    fb_burst_byte_addr <= {fb_line_addr_u[29:5], 5'b00000};
                    fb_line_addr_u     <= fb_line_addr_u + {14'd0, fb_stride};
                end

                case (fb_fmt)
                    2'b01:   fb_burst_blocks_m1 <= 8'd79;  // RGB565: 80 x 32B = 2560 B
                    2'b10:   fb_burst_blocks_m1 <= 8'd159; // ARGB32: 160 x 32B = 5120 B
                    default: fb_burst_blocks_m1 <= 8'd39;  // CLUT8:  40 x 32B = 1280 B
                endcase
                fb_burst_req <= 1'b1;
            end
        end
    end

    // Sync fb_underflow back to clk_sys for $DFF842[3]
    (* syn_preserve = 1 *) reg uf_s1 = 1'b0;
    always @(posedge clk_sys or negedge rst_n) begin
        if (!rst_n) begin
            uf_s1            <= 1'b0;
            fb_underflow_sys <= 1'b0;
        end else begin
            uf_s1            <= fb_underflow_u;
            fb_underflow_sys <= uf_s1;
        end
    end

    // ----------------------------------------------------------------
    // 4. 8 x (512 x 32-Bit) SDPB Ping-Pong Line Buffer (8 BSRAMs, 0 256b FFs!)
    //    Swaps each 64-bit Qword's High/Low 32-bit half on write so Bank 0..7
    //    maps strictly linearly to Big-Endian byte offsets +0..+31!
    // ----------------------------------------------------------------
    wire [8:0] wr_addr_9 = {fb_buf_wr_ui, fb_wr_idx};

    // Port B block index (0..159) depending on format:
    //   CLUT8  (1 B/px, 32 px/blk): x[10:5]
    //   RGB565 (2 B/px, 16 px/blk): x[10:4]
    //   ARGB32 (4 B/px,  8 px/blk): x[10:3]
    wire [7:0] rd_blk_idx =
        (fb_fmt == 2'b01) ? {1'b0, fb_x_vid[10:4]} :
        (fb_fmt == 2'b10) ? fb_x_vid[10:3] :
                            {2'b00, fb_x_vid[10:5]};
    wire [8:0] rd_addr_9 = {fb_buf_rd_vid, rd_blk_idx};

    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b0 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b1 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b2 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b3 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b4 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b5 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b6 [0:511];
    (* syn_ramstyle = "block_ram" *) reg [31:0] lb_b7 [0:511];

    always @(posedge ui_clk) begin
        if (fb_wr_en) begin
            lb_b0[wr_addr_9] <= fb_wr_data[63:32];    // +0..+3
            lb_b1[wr_addr_9] <= fb_wr_data[31:0];     // +4..+7
            lb_b2[wr_addr_9] <= fb_wr_data[127:96];   // +8..+11
            lb_b3[wr_addr_9] <= fb_wr_data[95:64];    // +12..+15
            lb_b4[wr_addr_9] <= fb_wr_data[191:160];  // +16..+19
            lb_b5[wr_addr_9] <= fb_wr_data[159:128];  // +20..+23
            lb_b6[wr_addr_9] <= fb_wr_data[255:224];  // +24..+27
            lb_b7[wr_addr_9] <= fb_wr_data[223:192];  // +28..+31
        end
    end

    reg [31:0] q_b0, q_b1, q_b2, q_b3, q_b4, q_b5, q_b6, q_b7;
    always @(posedge clk_vid) begin
        q_b0 <= lb_b0[rd_addr_9];
        q_b1 <= lb_b1[rd_addr_9];
        q_b2 <= lb_b2[rd_addr_9];
        q_b3 <= lb_b3[rd_addr_9];
        q_b4 <= lb_b4[rd_addr_9];
        q_b5 <= lb_b5[rd_addr_9];
        q_b6 <= lb_b6[rd_addr_9];
        q_b7 <= lb_b7[rd_addr_9];
    end

    // ----------------------------------------------------------------
    // 5. Stage 1 & Stage 2 Pixel Decode Pipeline (clk_vid = 74.375 MHz)
    // ----------------------------------------------------------------
    reg [4:0]  x_s1;
    reg [1:0]  fmt_s1, fmt_s2;
    reg        act_s1, act_s2;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            x_s1   <= 5'd0;
            fmt_s1 <= 2'b00;
            act_s1 <= 1'b0;
        end else begin
            x_s1   <= fb_x_vid[4:0];
            fmt_s1 <= fb_fmt;
            act_s1 <= fb_active_vid;
        end
    end

    wire [2:0] bank_sel_s1 =
        (fmt_s1 == 2'b01) ? x_s1[3:1] :
        (fmt_s1 == 2'b10) ? x_s1[2:0] :
                            x_s1[4:2];

    reg [31:0] word32_s1;
    always @(*) begin
        case (bank_sel_s1)
            3'd0: word32_s1 = q_b0;
            3'd1: word32_s1 = q_b1;
            3'd2: word32_s1 = q_b2;
            3'd3: word32_s1 = q_b3;
            3'd4: word32_s1 = q_b4;
            3'd5: word32_s1 = q_b5;
            3'd6: word32_s1 = q_b6;
            3'd7: word32_s1 = q_b7;
        endcase
    end

    // CLUT8 byte select -> feeds Palette BRAM address (1-cycle latency -> pal_q in Stage 2!)
    wire [7:0] clut8_idx_s1 =
        (x_s1[1:0] == 2'd0) ? word32_s1[31:24] :
        (x_s1[1:0] == 2'd1) ? word32_s1[23:16] :
        (x_s1[1:0] == 2'd2) ? word32_s1[15:8]  :
                              word32_s1[7:0];
    assign pal_raddr = clut8_idx_s1;

    // RGB565 halfword select + 24-bit expansion
    wire [15:0] rgb565_s1 = x_s1[0] ? word32_s1[15:0] : word32_s1[31:16];
    wire [23:0] rgb565_exp_s1 = {
        rgb565_s1[15:11], rgb565_s1[15:13],
        rgb565_s1[10:5],  rgb565_s1[10:9],
        rgb565_s1[4:0],   rgb565_s1[4:2]
    };

    // ARGB32 direct RGB + Alpha!=0 opaque check
    wire [23:0] argb32_rgb_s1 = word32_s1[23:0];
    wire        argb32_opq_s1 = (word32_s1[31:24] != 8'h00);

    reg        clut_opq_s2;
    reg [23:0] direct_rgb_s2;
    reg        direct_opq_s2;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            fmt_s2        <= 2'b00;
            act_s2        <= 1'b0;
            clut_opq_s2   <= 1'b0;
            direct_rgb_s2 <= 24'h000000;
            direct_opq_s2 <= 1'b0;
            fb_rgb24      <= 24'h000000;
        end else begin
            fmt_s2        <= fmt_s1;
            act_s2        <= act_s1;
            clut_opq_s2   <= (clut8_idx_s1 != 8'h00);
            direct_rgb_s2 <= (fmt_s1 == 2'b01) ? rgb565_exp_s1 : argb32_rgb_s1;
            direct_opq_s2 <= (fmt_s1 == 2'b01) ? 1'b1          : argb32_opq_s1;

            // Stage 2 -> Output Register (valid at cx == fw_720p - 3)
            if (!act_s2) begin
                fb_rgb24 <= bg_rgb;
            end else if (fmt_s2 == 2'b00) begin
                fb_rgb24 <= clut_opq_s2 ? pal_q : bg_rgb;
            end else begin
                fb_rgb24 <= direct_opq_s2 ? direct_rgb_s2 : bg_rgb;
            end
        end
    end

endmodule
