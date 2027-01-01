// ====================================================================
//
//  sprite_engine_linebuf.v
//  NanoMig Sprite Engine Dual Ping-Pong Scanline Buffer
//  Quad-Bank Split (8 x 512 x 32 = same total bits & BSRAMs as 2 x 2048 x 32)
//
//  Supports:
//    - 1 pixel/cycle arbitrary writes (wr_pair=0, wr_quad=0)
//    - 2 pixels/cycle aligned even+odd opaque pair writes (wr_pair=1, wr_quad=0)
//    - 4 pixels/cycle aligned quad opaque writes (wr_quad=1)
//      for 4x speedup on 4x-scaled sprites (Road, Palms, etc.) with ZERO extra BSRAMs!
//    - Independent exact 8-bit priority read for all 4 banks
//    - Port B Clear-on-Read Prefetch FIFO (0 us sweep-clear overhead)
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_engine_linebuf (
    input  wire        rst_n,

    // --- Render / Write Domain (clk_render = 85.59 MHz) ---
    input  wire        clk_render,
    input  wire        line_swap_pulse,   // Scanline boundary pulse (clk_vid)
    input  wire [10:0] clip_xmax,         // Retained for interface compatibility

    // Write from Scaler/Blender
    input  wire        wr_en,             // Single write (b0..b3 selected by wr_x[1:0]) or pair/quad b0 write
    input  wire        wr_pair,           // 1 = aligned 2-pixel write (wr_x[10:1]*2, +1)
    input  wire        wr_quad,           // 1 = aligned 4-pixel write (wr_x[10:2]*4 + 0..3)
    input  wire [3:0]  wr_we_mask,        // Per-bank write enables for pair/quad mode
    input  wire [10:0] wr_x,
    input  wire [7:0]  wr_prio,
    input  wire [23:0] wr_rgb,
    input  wire        wr_distinct_rgb,   // 1 = use wr_rgb (b0) and wr_rgb_b1..b3 per bank
    input  wire [23:0] wr_rgb_b1,
    input  wire [23:0] wr_rgb_b2,
    input  wire [23:0] wr_rgb_b3,

    // Read-Modify-Write read for Alpha-Blender & Priority Check
    input  wire [10:0] rd_render_x,
    output wire [7:0]  eff_old_prio,
    output wire [7:0]  eff_old_prio_b0,
    output wire [7:0]  eff_old_prio_b1,
    output wire [7:0]  eff_old_prio_b2,
    output wire [7:0]  eff_old_prio_b3,
    output wire [23:0] eff_old_rgb,

    // Status
    output wire        render_ready,      // Always ready (Clear-on-Read on Port B)

    // --- Display/Video Domain (clk_vid = 28.57 MHz) ---
    input  wire        clk_vid,
    input  wire [10:0] vid_x,
    input  wire        vid_read_en,
    output reg  [7:0]  vid_prio,
    output reg  [23:0] vid_rgb
);

    // ----------------------------------------------------------------
    // clk_vid Domain: Line-Swap Toggle & 4-Quad (16-Pixel) FIFO Read Pointer
    // ----------------------------------------------------------------
    reg        line_swap_d;
    reg        swap_tgl_vid;
    reg [4:0]  vid_pix_cnt;          // [1:0]=bank 0..3, [4:2]=quad rd ptr (0..7)
    reg [2:0]  quad_rd_gray_vid;

    function [2:0] bin2gray3(input [2:0] b);
        bin2gray3 = b ^ {1'b0, b[2:1]};
    endfunction

    function [2:0] gray2bin3(input [2:0] g);
        gray2bin3 = {g[2], g[2]^g[1], g[2]^g[1]^g[0]};
    endfunction

    wire [4:0] next_vid_pix_cnt = vid_pix_cnt + 5'd1;

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            line_swap_d      <= 1'b0;
            swap_tgl_vid     <= 1'b0;
            vid_pix_cnt      <= 5'd0;
            quad_rd_gray_vid <= 3'd0;
        end else begin
            line_swap_d <= line_swap_pulse;
            if (line_swap_pulse && !line_swap_d) begin
                swap_tgl_vid     <= ~swap_tgl_vid;
                vid_pix_cnt      <= 5'd0;
                quad_rd_gray_vid <= 3'd0;
            end else if (vid_read_en) begin
                vid_pix_cnt      <= next_vid_pix_cnt;
                quad_rd_gray_vid <= bin2gray3(next_vid_pix_cnt[4:2]);
            end
        end
    end

    // ----------------------------------------------------------------
    // clk_render Domain: CDC Sync for Line-Swap & Gray Read Pointer
    // ----------------------------------------------------------------
    (* syn_preserve = 1 *) reg swap_s1, swap_s2;
    reg swap_s3;
    (* syn_preserve = 1 *) reg [2:0] rd_gray_s1, rd_gray_s2;

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            swap_s1    <= 1'b0;
            swap_s2    <= 1'b0;
            swap_s3    <= 1'b0;
            rd_gray_s1 <= 3'd0;
            rd_gray_s2 <= 3'd0;
        end else begin
            swap_s1    <= swap_tgl_vid;
            swap_s2    <= swap_s1;
            swap_s3    <= swap_s2;
            rd_gray_s1 <= quad_rd_gray_vid;
            rd_gray_s2 <= rd_gray_s1;
        end
    end

    wire       swap_edge_85   = (swap_s2 != swap_s3);
    wire [2:0] rd_quad_sync_85 = gray2bin3(rd_gray_s2);

    // Ping-pong bank selection (entirely in clk_render!)
    reg       buf_sel;
    reg       init_clearing;
    reg [8:0] init_col;
    assign render_ready = ~init_clearing;

    // ----------------------------------------------------------------
    // 4-Quad (16-Pixel) Parallel Bank Prefetch FIFO + Port B Clear-on-Read FSM
    // Prefetches 4 pixels every 2 clk_render cycles = 171.18 Mpix/s (> 74.375 MHz 720p!)
    // ----------------------------------------------------------------
    reg [31:0] fifo_b0 [0:3];
    reg [31:0] fifo_b1 [0:3];
    reg [31:0] fifo_b2 [0:3];
    reg [31:0] fifo_b3 [0:3];
    reg [2:0]  quad_wr_ptr_85;
    reg [8:0]  prefetch_quad;
    reg        pb_phase;         // 0 = read 4 BRAM banks, 1 = latch quad FIFO + clear 4 BRAM banks
    reg        prefetch_active;

    wire [2:0] quad_fifo_used = quad_wr_ptr_85 - rd_quad_sync_85;
    wire       pb_clear_we    = prefetch_active && (pb_phase == 1'b1);

    // ----------------------------------------------------------------
    // Store-to-Load Write-Forwarding Bypass Logic (Quad-Bank Aware)
    // ----------------------------------------------------------------
    wire wr_we_b0_now = (wr_quad || wr_pair) ? wr_we_mask[0] : (wr_en && (wr_x[1:0] == 2'd0));
    wire wr_we_b1_now = (wr_quad || wr_pair) ? wr_we_mask[1] : (wr_en && (wr_x[1:0] == 2'd1));
    wire wr_we_b2_now = (wr_quad || wr_pair) ? wr_we_mask[2] : (wr_en && (wr_x[1:0] == 2'd2));
    wire wr_we_b3_now = (wr_quad || wr_pair) ? wr_we_mask[3] : (wr_en && (wr_x[1:0] == 2'd3));

    reg [3:0]  last_wr_valid;
    reg [8:0]  last_wr_x_hi;
    reg [7:0]  last_wr_prio;
    reg [23:0] last_wr_rgb_b0, last_wr_rgb_b1, last_wr_rgb_b2, last_wr_rgb_b3;
    reg [10:0] rd_render_x_d1;

    wire [23:0] wr_rgb_eff_b0 = wr_rgb;
    wire [23:0] wr_rgb_eff_b1 = wr_distinct_rgb ? wr_rgb_b1 : wr_rgb;
    wire [23:0] wr_rgb_eff_b2 = wr_distinct_rgb ? wr_rgb_b2 : wr_rgb;
    wire [23:0] wr_rgb_eff_b3 = wr_distinct_rgb ? wr_rgb_b3 : wr_rgb;

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            last_wr_valid  <= 4'b0000;
            last_wr_x_hi   <= 9'd0;
            last_wr_prio   <= 8'h00;
            last_wr_rgb_b0 <= 24'h000000;
            last_wr_rgb_b1 <= 24'h000000;
            last_wr_rgb_b2 <= 24'h000000;
            last_wr_rgb_b3 <= 24'h000000;
            rd_render_x_d1 <= 11'd0;
        end else begin
            rd_render_x_d1 <= rd_render_x;
            if (swap_edge_85) begin
                last_wr_valid <= 4'b0000;
            end else if (wr_we_b0_now || wr_we_b1_now || wr_we_b2_now || wr_we_b3_now) begin
                last_wr_valid  <= {wr_we_b3_now, wr_we_b2_now, wr_we_b1_now, wr_we_b0_now};
                last_wr_x_hi   <= wr_x[10:2];
                last_wr_prio   <= wr_prio;
                last_wr_rgb_b0 <= wr_rgb_eff_b0;
                last_wr_rgb_b1 <= wr_rgb_eff_b1;
                last_wr_rgb_b2 <= wr_rgb_eff_b2;
                last_wr_rgb_b3 <= wr_rgb_eff_b3;
            end
        end
    end

    // Raw BRAM outputs (4 banks x 2 ping-pong buffers)
    wire [31:0] ram0_b0_q, ram0_b1_q, ram0_b2_q, ram0_b3_q;
    wire [31:0] ram1_b0_q, ram1_b1_q, ram1_b2_q, ram1_b3_q;
    wire [31:0] ram0_b0_qa, ram0_b1_qa, ram0_b2_qa, ram0_b3_qa;
    wire [31:0] ram1_b0_qa, ram1_b1_qa, ram1_b2_qa, ram1_b3_qa;

    wire [31:0] ram_r_b0_q = (buf_sel == 1'b0) ? ram0_b0_q : ram1_b0_q;
    wire [31:0] ram_r_b1_q = (buf_sel == 1'b0) ? ram0_b1_q : ram1_b1_q;
    wire [31:0] ram_r_b2_q = (buf_sel == 1'b0) ? ram0_b2_q : ram1_b2_q;
    wire [31:0] ram_r_b3_q = (buf_sel == 1'b0) ? ram0_b3_q : ram1_b3_q;

    wire [31:0] ram_vid_b0_q = (buf_sel == 1'b0) ? ram1_b0_q : ram0_b0_q;
    wire [31:0] ram_vid_b1_q = (buf_sel == 1'b0) ? ram1_b1_q : ram0_b1_q;
    wire [31:0] ram_vid_b2_q = (buf_sel == 1'b0) ? ram1_b2_q : ram0_b2_q;
    wire [31:0] ram_vid_b3_q = (buf_sel == 1'b0) ? ram1_b3_q : ram0_b3_q;

    // Bypass mux per bank (active write > previous write > BRAM Port B)
    wire wr_addr_match = (rd_render_x_d1[10:2] == wr_x[10:2]);
    wire lw_addr_match = (rd_render_x_d1[10:2] == last_wr_x_hi);

    wire wr_m0 = wr_we_b0_now && wr_addr_match;
    wire wr_m1 = wr_we_b1_now && wr_addr_match;
    wire wr_m2 = wr_we_b2_now && wr_addr_match;
    wire wr_m3 = wr_we_b3_now && wr_addr_match;
    wire lw_m0 = last_wr_valid[0] && lw_addr_match;
    wire lw_m1 = last_wr_valid[1] && lw_addr_match;
    wire lw_m2 = last_wr_valid[2] && lw_addr_match;
    wire lw_m3 = last_wr_valid[3] && lw_addr_match;

    assign eff_old_prio_b0 = wr_m0 ? wr_prio : (lw_m0 ? last_wr_prio : ram_r_b0_q[31:24]);
    assign eff_old_prio_b1 = wr_m1 ? wr_prio : (lw_m1 ? last_wr_prio : ram_r_b1_q[31:24]);
    assign eff_old_prio_b2 = wr_m2 ? wr_prio : (lw_m2 ? last_wr_prio : ram_r_b2_q[31:24]);
    assign eff_old_prio_b3 = wr_m3 ? wr_prio : (lw_m3 ? last_wr_prio : ram_r_b3_q[31:24]);

    wire [23:0] eff_old_rgb_b0 = wr_m0 ? wr_rgb_eff_b0 : (lw_m0 ? last_wr_rgb_b0 : ram_r_b0_q[23:0]);
    wire [23:0] eff_old_rgb_b1 = wr_m1 ? wr_rgb_eff_b1 : (lw_m1 ? last_wr_rgb_b1 : ram_r_b1_q[23:0]);
    wire [23:0] eff_old_rgb_b2 = wr_m2 ? wr_rgb_eff_b2 : (lw_m2 ? last_wr_rgb_b2 : ram_r_b2_q[23:0]);
    wire [23:0] eff_old_rgb_b3 = wr_m3 ? wr_rgb_eff_b3 : (lw_m3 ? last_wr_rgb_b3 : ram_r_b3_q[23:0]);

    assign eff_old_prio = (rd_render_x_d1[1:0] == 2'd0) ? eff_old_prio_b0 :
                          (rd_render_x_d1[1:0] == 2'd1) ? eff_old_prio_b1 :
                          (rd_render_x_d1[1:0] == 2'd2) ? eff_old_prio_b2 : eff_old_prio_b3;

    assign eff_old_rgb  = (rd_render_x_d1[1:0] == 2'd0) ? eff_old_rgb_b0 :
                          (rd_render_x_d1[1:0] == 2'd1) ? eff_old_rgb_b1 :
                          (rd_render_x_d1[1:0] == 2'd2) ? eff_old_rgb_b2 : eff_old_rgb_b3;

    always @(posedge clk_render or negedge rst_n) begin
        if (!rst_n) begin
            buf_sel         <= 1'b0;
            init_clearing   <= 1'b1;
            init_col        <= 9'd0;
            quad_wr_ptr_85  <= 3'd0;
            prefetch_quad   <= 9'd0;
            pb_phase        <= 1'b0;
            prefetch_active <= 1'b0;
        end else if (init_clearing) begin
            if (init_col == 9'd511) begin
                init_clearing <= 1'b0;
            end else begin
                init_col <= init_col + 9'd1;
            end
        end else if (swap_edge_85) begin
            buf_sel         <= ~buf_sel;
            quad_wr_ptr_85  <= 3'd0;
            prefetch_quad   <= 9'd0;
            pb_phase        <= 1'b0;
            prefetch_active <= 1'b1;
        end else if (prefetch_active) begin
            if (pb_phase == 1'b0) begin
                if (quad_fifo_used < 3'd4) begin
                    pb_phase <= 1'b1;
                end
            end else begin
                fifo_b0[quad_wr_ptr_85[1:0]] <= ram_vid_b0_q;
                fifo_b1[quad_wr_ptr_85[1:0]] <= ram_vid_b1_q;
                fifo_b2[quad_wr_ptr_85[1:0]] <= ram_vid_b2_q;
                fifo_b3[quad_wr_ptr_85[1:0]] <= ram_vid_b3_q;
                quad_wr_ptr_85               <= quad_wr_ptr_85 + 3'd1;
                if (prefetch_quad == 9'd511) begin
                    prefetch_active <= 1'b0;
                end else begin
                    prefetch_quad <= prefetch_quad + 9'd1;
                end
                pb_phase <= 1'b0;
            end
        end
    end

    // ----------------------------------------------------------------
    // Dual-Port RAMs: 8 x (512 x 32) Quad-Bank Ping-Pong
    // Total bits identical to 2 x (2048 x 32) -> 0 extra BSRAMs!
    // ----------------------------------------------------------------
    wire [31:0] render_d_b0 = {wr_prio, wr_rgb_eff_b0};
    wire [31:0] render_d_b1 = {wr_prio, wr_rgb_eff_b1};
    wire [31:0] render_d_b2 = {wr_prio, wr_rgb_eff_b2};
    wire [31:0] render_d_b3 = {wr_prio, wr_rgb_eff_b3};

    wire       ram0_b0_we_a = (buf_sel == 1'b0) && wr_we_b0_now;
    wire       ram0_b1_we_a = (buf_sel == 1'b0) && wr_we_b1_now;
    wire       ram0_b2_we_a = (buf_sel == 1'b0) && wr_we_b2_now;
    wire       ram0_b3_we_a = (buf_sel == 1'b0) && wr_we_b3_now;
    wire       ram0_b0_we_b = init_clearing || ((buf_sel == 1'b1) && pb_clear_we);
    wire       ram0_b1_we_b = init_clearing || ((buf_sel == 1'b1) && pb_clear_we);
    wire       ram0_b2_we_b = init_clearing || ((buf_sel == 1'b1) && pb_clear_we);
    wire       ram0_b3_we_b = init_clearing || ((buf_sel == 1'b1) && pb_clear_we);
    wire [8:0] ram0_pb_addr = init_clearing ? init_col : ((buf_sel == 1'b0) ? rd_render_x[10:2] : prefetch_quad);

    wire       ram1_b0_we_a = (buf_sel == 1'b1) && wr_we_b0_now;
    wire       ram1_b1_we_a = (buf_sel == 1'b1) && wr_we_b1_now;
    wire       ram1_b2_we_a = (buf_sel == 1'b1) && wr_we_b2_now;
    wire       ram1_b3_we_a = (buf_sel == 1'b1) && wr_we_b3_now;
    wire       ram1_b0_we_b = init_clearing || ((buf_sel == 1'b0) && pb_clear_we);
    wire       ram1_b1_we_b = init_clearing || ((buf_sel == 1'b0) && pb_clear_we);
    wire       ram1_b2_we_b = init_clearing || ((buf_sel == 1'b0) && pb_clear_we);
    wire       ram1_b3_we_b = init_clearing || ((buf_sel == 1'b0) && pb_clear_we);
    wire [8:0] ram1_pb_addr = init_clearing ? init_col : ((buf_sel == 1'b1) ? rd_render_x[10:2] : prefetch_quad);

    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram0_b0 (
        .clk_a(clk_render), .we_a(ram0_b0_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b0), .q_a(ram0_b0_qa),
        .clk_b(clk_render), .we_b(ram0_b0_we_b), .addr_b(ram0_pb_addr), .data_b(32'h00000000), .q_b(ram0_b0_q)
    );
    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram0_b1 (
        .clk_a(clk_render), .we_a(ram0_b1_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b1), .q_a(ram0_b1_qa),
        .clk_b(clk_render), .we_b(ram0_b1_we_b), .addr_b(ram0_pb_addr), .data_b(32'h00000000), .q_b(ram0_b1_q)
    );
    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram0_b2 (
        .clk_a(clk_render), .we_a(ram0_b2_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b2), .q_a(ram0_b2_qa),
        .clk_b(clk_render), .we_b(ram0_b2_we_b), .addr_b(ram0_pb_addr), .data_b(32'h00000000), .q_b(ram0_b2_q)
    );
    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram0_b3 (
        .clk_a(clk_render), .we_a(ram0_b3_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b3), .q_a(ram0_b3_qa),
        .clk_b(clk_render), .we_b(ram0_b3_we_b), .addr_b(ram0_pb_addr), .data_b(32'h00000000), .q_b(ram0_b3_q)
    );

    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram1_b0 (
        .clk_a(clk_render), .we_a(ram1_b0_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b0), .q_a(ram1_b0_qa),
        .clk_b(clk_render), .we_b(ram1_b0_we_b), .addr_b(ram1_pb_addr), .data_b(32'h00000000), .q_b(ram1_b0_q)
    );
    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram1_b1 (
        .clk_a(clk_render), .we_a(ram1_b1_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b1), .q_a(ram1_b1_qa),
        .clk_b(clk_render), .we_b(ram1_b1_we_b), .addr_b(ram1_pb_addr), .data_b(32'h00000000), .q_b(ram1_b1_q)
    );
    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram1_b2 (
        .clk_a(clk_render), .we_a(ram1_b2_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b2), .q_a(ram1_b2_qa),
        .clk_b(clk_render), .we_b(ram1_b2_we_b), .addr_b(ram1_pb_addr), .data_b(32'h00000000), .q_b(ram1_b2_q)
    );
    sprite_linebuf_dpram #(.DATA_WIDTH(32), .ADDR_WIDTH(9)) u_ram1_b3 (
        .clk_a(clk_render), .we_a(ram1_b3_we_a), .addr_a(wr_x[10:2]),   .data_a(render_d_b3), .q_a(ram1_b3_qa),
        .clk_b(clk_render), .we_b(ram1_b3_we_b), .addr_b(ram1_pb_addr), .data_b(32'h00000000), .q_b(ram1_b3_q)
    );

    // ----------------------------------------------------------------
    // clk_vid Domain: Output from 4-Quad (16-Pixel) Parallel Bank FIFO
    // ----------------------------------------------------------------
    wire [31:0] vid_fifo_word =
        (vid_pix_cnt[1:0] == 2'd0) ? fifo_b0[vid_pix_cnt[3:2]] :
        (vid_pix_cnt[1:0] == 2'd1) ? fifo_b1[vid_pix_cnt[3:2]] :
        (vid_pix_cnt[1:0] == 2'd2) ? fifo_b2[vid_pix_cnt[3:2]] :
                                     fifo_b3[vid_pix_cnt[3:2]];

    always @(posedge clk_vid or negedge rst_n) begin
        if (!rst_n) begin
            vid_prio <= 8'h00;
            vid_rgb  <= 24'h000000;
        end else if (vid_read_en) begin
            vid_prio <= vid_fifo_word[31:24];
            vid_rgb  <= vid_fifo_word[23:0];
        end
    end

endmodule
