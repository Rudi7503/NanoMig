// ====================================================================
//
//  sprite_ddr3_adapter.v
//  Avalon-MM (64-bit, burstcount=4) -> Gowin DDR3 Controller UI (256-bit)
//  with safe async CDC (clk_render <-> 100 MHz ui_clk), explicit write port
//  (Option B upload DMA), and exact +0/+8/+16/+24 byte-offset handling.
//
//  Hardware verified DDR3 IP config (Tang Console 138K, GW5AST-138C):
//    - 1 GB (2x 4Gbit x16, DQ_WIDTH=32)
//    - MEMORY_CLK = 400 MHz, CLK_RATIO = 1:4 -> ui_clk = 100 MHz
//    - 256-bit user data (32 bytes = 1 full sprite_engine burst)
//    - BURST_MODE = 8, addr[28:0]
//
//  Protocol fixes verified against PR #11 adversarial tests:
//    1. Gowin UI handshake: hold cmd_en/cmd/addr until (cmd_en && cmd_rdy),
//       hold wr_data_en/wr_data/mask until (wr_data_en && wr_data_rdy).
//       Flip ack_tgl_ui only after BOTH cmd and data are accepted.
//    2. Combinational avm_waitrequest: read is accepted iff
//       (avm_read && !avm_waitrequest). Write priority suppresses read
//       externally via avm_waitrequest = 1.
//    3. Held wr_req lock: accepts one write per assertion (works both for
//       1-cycle pulse at !wr_busy and hold-until-wr_done_pulse).
//    4. Clean unsigned shift: baddr >> ADDR_SHIFT, no X top bit, no wrap.
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_ddr3_adapter #(
    parameter integer DDR_ADDR_WIDTH = 29,
    parameter integer ADDR_SHIFT     = 2,   // 29-bit addr * 4B = 2GB max (1GB -> [27:0])
    parameter [31:0]  WINDOW_BASE    = 32'h0000_0000
)(
    // Sprite Engine Avalon-MM Side (clk_render domain)
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] avm_address,
    input  wire [3:0]  avm_burstcount,
    input  wire        avm_read,
    output wire        avm_waitrequest,
    output reg  [63:0] avm_readdata,
    output reg         avm_readdatavalid,

    // Explicit Upload Write Port (clk domain, Option B: $DFF83C/$DFF83E DMA)
    input  wire        wr_req,         // 1-cycle pulse OR held until wr_done_pulse
    input  wire [29:0] wr_byte_addr,   // 8-byte aligned byte offset into DDR3
    input  wire [63:0] wr_data,        // 64-bit word to write
    output wire        wr_busy,
    output reg         wr_done_pulse,  // 1-cycle pulse on clk when write committed

    // Phase 2: High-Priority 720p Framebuffer Line-Burst Master (ddr3_ui_clk domain, 0 extra 256b FFs!)
    input  wire        fb_burst_req,
    input  wire [29:0] fb_burst_byte_addr,
    input  wire [7:0]  fb_burst_blocks_m1,
    output wire        fb_burst_busy,
    output reg         fb_burst_done,
    output wire        fb_wr_en,
    output reg  [7:0]  fb_wr_idx,
    output wire [255:0] fb_wr_data,

    // DDR3 Controller User Interface (ui_clk = 100 MHz domain)
    input  wire        ddr3_ui_clk,
    input  wire        ddr3_init_calib_complete,
    input  wire        ddr3_cmd_rdy,
    output reg         ddr3_cmd_en,
    output reg  [2:0]  ddr3_cmd,        // 3'b001 = READ, 3'b000 = WRITE
    output reg  [DDR_ADDR_WIDTH-1:0] ddr3_addr,
    input  wire        ddr3_wr_data_rdy,
    output reg  [255:0] ddr3_wr_data,
    output reg         ddr3_wr_data_en,
    output reg         ddr3_wr_data_end,
    output reg  [31:0] ddr3_wr_data_mask,
    input  wire [255:0] ddr3_rd_data,
    input  wire        ddr3_rd_data_valid,
    input  wire        ddr3_rd_data_end
);

    // ----------------------------------------------------------------
    // clk Domain: Serialize Read (4x64b) & Write (1x64b)
    // One in-flight DDR3 transaction at a time (race-free CDC).
    // ----------------------------------------------------------------
    localparam S_IDLE    = 3'd0;
    localparam S_RD_WAIT = 3'd1;
    localparam S_RD_DEL  = 3'd2;
    localparam S_WR_WAIT = 3'd3;

    reg [2:0]   state;
    reg         wr_req_lock;
    reg         req_tgl_c;
    reg         req_is_wr_c;
    reg [1:0]   req_blk_last_c;   // 0=burst-4 (32B), 1=burst-8 (64B), 3=burst-16 (128B, encoded as 4'd0)
    reg [1:0]   blk_phase_c;      // current 32B block being delivered in S_RD_DEL (0..3)
    reg         del_done_tgl_c;   // toggles when current block finishes delivering in S_RD_DEL
    reg [29:0]  req_byte_addr_c;  // 32-byte aligned base for reads, 8-byte for writes
    reg [1:0]   req_word_off_c;   // avm_address[4:3]: 0,1,2,3 (+0/+8/+16/+24)
    reg         req_unaligned_c;  // 1 when req_word_off_c != 0 (needs 2x 256-bit reads)
    reg [63:0]  req_wr_data_c;

    // 4 x 64-bit assembled read response (written by ui_clk, frozen before ack_tgl flips)
    reg [255:0] resp_data_ui;
    reg         ack_tgl_ui;

    (* syn_preserve = 1 *) reg ack_s1, ack_s2;
    reg ack_s3;
    (* syn_preserve = 1 *) reg calib_s1, calib_s2;
    reg [1:0] del_beat;

    wire ack_edge = (ack_s2 != ack_s3);
    wire [31:0] rd_offset_bytes = avm_address - WINDOW_BASE;

    // Write has priority over Avalon read when idle; lock suppresses held wr_req re-fire
    wire wr_fire = (state == S_IDLE) && calib_s2 && wr_req && !wr_req_lock;

    // Combinational waitrequest guarantees exact single-cycle Avalon arbitration
    assign avm_waitrequest = (state != S_IDLE) || !calib_s2 || wr_fire;
    assign wr_busy         = (state != S_IDLE) || !calib_s2 || wr_req_lock;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state             <= S_IDLE;
            wr_req_lock       <= 1'b0;
            req_tgl_c         <= 1'b0;
            req_is_wr_c       <= 1'b0;
            req_blk_last_c    <= 2'd0;
            blk_phase_c       <= 2'd0;
            del_done_tgl_c    <= 1'b0;
            req_byte_addr_c   <= 30'd0;
            req_word_off_c    <= 2'd0;
            req_unaligned_c   <= 1'b0;
            req_wr_data_c     <= 64'd0;
            ack_s1            <= 1'b0;
            ack_s2            <= 1'b0;
            ack_s3            <= 1'b0;
            calib_s1          <= 1'b0;
            calib_s2          <= 1'b0;
            del_beat          <= 2'd0;
            avm_readdata      <= 64'd0;
            avm_readdatavalid <= 1'b0;
            wr_done_pulse     <= 1'b0;
        end else begin
            ack_s1   <= ack_tgl_ui;
            ack_s2   <= ack_s1;
            ack_s3   <= ack_s2;
            calib_s1 <= ddr3_init_calib_complete;
            calib_s2 <= calib_s1;

            if (!wr_req)
                wr_req_lock <= 1'b0;

            avm_readdatavalid <= 1'b0;
            wr_done_pulse     <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (wr_fire) begin
                        wr_req_lock     <= 1'b1;
                        req_is_wr_c     <= 1'b1;
                        req_byte_addr_c <= {wr_byte_addr[29:3], 3'b000};
                        req_word_off_c  <= wr_byte_addr[4:3];
                        req_unaligned_c <= 1'b0;
                        req_wr_data_c   <= wr_data;
                        req_tgl_c       <= ~req_tgl_c;
                        state           <= S_WR_WAIT;
                    end else if (avm_read && !avm_waitrequest) begin
                        req_is_wr_c     <= 1'b0;
                        if (rd_offset_bytes[4:3] != 2'b00)
                            req_blk_last_c <= 2'd0;
                        else if (avm_burstcount == 4'd0)
                            req_blk_last_c <= 2'd3; // burst-16 (128B = 4x256b)
                        else if (avm_burstcount == 4'd8)
                            req_blk_last_c <= 2'd1; // burst-8  (64B  = 2x256b)
                        else
                            req_blk_last_c <= 2'd0; // burst-4  (32B  = 1x256b)
                        blk_phase_c     <= 2'd0;
                        req_byte_addr_c <= {rd_offset_bytes[29:5], 5'b00000};
                        req_word_off_c  <= rd_offset_bytes[4:3];
                        req_unaligned_c <= (rd_offset_bytes[4:3] != 2'b00);
                        req_tgl_c       <= ~req_tgl_c;
                        state           <= S_RD_WAIT;
                    end
                end

                S_RD_WAIT: begin
                    if (ack_edge) begin
                        del_beat <= 2'd0;
                        state    <= S_RD_DEL;
                    end
                end

                S_RD_DEL: begin
                    avm_readdatavalid <= 1'b1;
                    case (del_beat)
                        2'd0: avm_readdata <= resp_data_ui[63:0];
                        2'd1: avm_readdata <= resp_data_ui[127:64];
                        2'd2: avm_readdata <= resp_data_ui[191:128];
                        2'd3: avm_readdata <= resp_data_ui[255:192];
                    endcase
                    if (del_beat == 2'd3) begin
                        if (blk_phase_c != req_blk_last_c) begin
                            blk_phase_c    <= blk_phase_c + 2'd1;
                            del_done_tgl_c <= ~del_done_tgl_c; // release resp_data_ui for next block
                            state          <= S_RD_WAIT;
                        end else begin
                            state <= S_IDLE;
                        end
                    end else begin
                        del_beat <= del_beat + 2'd1;
                    end
                end

                S_WR_WAIT: begin
                    if (ack_edge) begin
                        wr_done_pulse <= 1'b1;
                        state         <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // ----------------------------------------------------------------
    // ddr3_ui_clk (100 MHz) Domain: Issue DDR3 commands & assemble 4x64b
    // Strictly holds cmd_en and wr_data_en until accepted (en && rdy).
    // ----------------------------------------------------------------
    localparam U_IDLE   = 3'd0;
    localparam U_WR_CMD = 3'd1;
    localparam U_RD_C0  = 3'd2;
    localparam U_RD_W0  = 3'd3;
    localparam U_RD_C1  = 3'd4;
    localparam U_RD_W1  = 3'd5;
    localparam U_B8_W1  = 3'd6;
    localparam U_FB_BST = 3'd7;

    (* syn_preserve = 1 *) reg req_s1, req_s2;
    reg req_s3;
    wire req_edge_ui = (req_s2 != req_s3);
    reg  req_pending_ui; // latches sprite/upload request if it arrives during U_FB_BST!
    reg [8:0] fb_cmd_rem;
    reg [8:0] fb_rd_rem;
    reg [3:0] fb_inflight;
    reg [DDR_ADDR_WIDTH-1:0] fb_ddr_addr;

    assign fb_burst_busy = (u_state == U_FB_BST);
    assign fb_wr_en      = (u_state == U_FB_BST) && ddr3_rd_data_valid;
    assign fb_wr_data    = ddr3_rd_data;
    (* syn_preserve = 1 *) reg dd_s1, dd_s2;
    reg dd_s3;
    reg dd_seen;
    reg b8_got_data;
    reg [1:0]   u_blk_rem;
    reg [29:0]  u_cur_byte;
    reg [DDR_ADDR_WIDTH-1:0] u_next_ddr_addr; // precomputed +32B address (breaks 10ns adder path)

    reg [2:0]   u_state;
    reg [255:0] rd_blk0;
    reg [29:0]  u_base_byte;
    reg [1:0]   u_word_off;
    reg         u_unaligned;
    reg [63:0]  u_wr_data;
    reg         wr_cmd_sent;
    reg         wr_data_sent;

    function [DDR_ADDR_WIDTH-1:0] byte_to_ddr_addr(input [29:0] baddr);
        reg [29:0] shifted;
        begin
            shifted = baddr >> ADDR_SHIFT;
            byte_to_ddr_addr = shifted[DDR_ADDR_WIDTH-1:0];
        end
    endfunction

    function [29:0] next_block_addr(input [29:0] baddr);
        begin
            if (baddr >= 30'h3FFF_FFE0)
                next_block_addr = 30'h3FFF_FFE0; // saturate instead of wrapping to 0
            else
                next_block_addr = baddr + 30'd32;
        end
    endfunction

    // Select 4 consecutive 64-bit words starting at u_word_off across {rd_data, rd_blk0}
    function [255:0] assemble_4x64(
        input [255:0] b0,
        input [255:0] b1,
        input [1:0]   off
    );
        case (off)
            2'd0: assemble_4x64 = b0;
            2'd1: assemble_4x64 = {b1[63:0],   b0[255:64]};
            2'd2: assemble_4x64 = {b1[127:0],  b0[255:128]};
            2'd3: assemble_4x64 = {b1[191:0],  b0[255:192]};
        endcase
    endfunction

    wire cmd_fire_ui  = ddr3_cmd_en && ddr3_cmd_rdy;
    wire data_fire_ui = ddr3_wr_data_en && ddr3_wr_data_rdy;

    always @(posedge ddr3_ui_clk or negedge rst_n) begin
        if (!rst_n) begin
            req_s1            <= 1'b0;
            req_s2            <= 1'b0;
            req_s3            <= 1'b0;
            req_pending_ui    <= 1'b0;
            fb_cmd_rem        <= 9'd0;
            fb_rd_rem         <= 9'd0;
            fb_inflight       <= 4'd0;
            fb_ddr_addr       <= {DDR_ADDR_WIDTH{1'b0}};
            fb_burst_done     <= 1'b0;
            fb_wr_idx         <= 8'd0;
            dd_s1             <= 1'b0;
            dd_s2             <= 1'b0;
            dd_s3             <= 1'b0;
            dd_seen           <= 1'b0;
            b8_got_data       <= 1'b0;
            u_blk_rem         <= 2'd0;
            u_cur_byte        <= 30'd0;
            u_next_ddr_addr   <= {DDR_ADDR_WIDTH{1'b0}};
            u_state           <= U_IDLE;
            ack_tgl_ui        <= 1'b0;
            resp_data_ui      <= 256'd0;
            rd_blk0           <= 256'd0;
            u_base_byte       <= 30'd0;
            u_word_off        <= 2'd0;
            u_unaligned       <= 1'b0;
            u_wr_data         <= 64'd0;
            wr_cmd_sent       <= 1'b0;
            wr_data_sent      <= 1'b0;
            ddr3_cmd_en       <= 1'b0;
            ddr3_cmd          <= 3'b001;
            ddr3_addr         <= {DDR_ADDR_WIDTH{1'b0}};
            ddr3_wr_data      <= 256'd0;
            ddr3_wr_data_en   <= 1'b0;
            ddr3_wr_data_end  <= 1'b0;
            ddr3_wr_data_mask <= 32'hFFFF_FFFF;
        end else begin
            req_s1 <= req_tgl_c;
            req_s2 <= req_s1;
            req_s3 <= req_s2;
            dd_s1  <= del_done_tgl_c;
            dd_s2  <= dd_s1;
            dd_s3  <= dd_s2;
            fb_burst_done <= 1'b0;
            if (req_edge_ui)
                req_pending_ui <= 1'b1;

            case (u_state)
                U_IDLE: begin
                    ddr3_cmd_en      <= 1'b0;
                    ddr3_wr_data_en  <= 1'b0;
                    ddr3_wr_data_end <= 1'b0;
                    if (ddr3_init_calib_complete && fb_burst_req && !fb_burst_done) begin
                        // High-priority pipelined 720p framebuffer line burst (up to 8 reads in flight!)
                        fb_ddr_addr   <= byte_to_ddr_addr(fb_burst_byte_addr) + {{(DDR_ADDR_WIDTH-4){1'b0}}, 4'd8};
                        ddr3_cmd      <= 3'b001;
                        ddr3_addr     <= byte_to_ddr_addr(fb_burst_byte_addr);
                        ddr3_cmd_en   <= 1'b1;
                        fb_cmd_rem    <= {1'b0, fb_burst_blocks_m1}; // remaining AFTER first command queued in ddr3_cmd_en
                        fb_rd_rem     <= {1'b0, fb_burst_blocks_m1} + 9'd1;
                        fb_inflight   <= 4'd0;
                        fb_wr_idx     <= 8'd0;
                        u_state       <= U_FB_BST;
                    end else if (ddr3_init_calib_complete && (req_edge_ui || req_pending_ui)) begin
                        req_pending_ui <= 1'b0;
                        u_base_byte <= req_byte_addr_c;
                        u_word_off  <= req_word_off_c;
                        u_unaligned <= req_unaligned_c;
                        u_wr_data   <= req_wr_data_c;
                        if (req_is_wr_c) begin
                            wr_cmd_sent       <= 1'b0;
                            wr_data_sent      <= 1'b0;
                            ddr3_cmd          <= 3'b000; // WRITE
                            ddr3_addr         <= byte_to_ddr_addr({req_byte_addr_c[29:5], 5'b00000});
                            ddr3_cmd_en       <= 1'b1;
                            ddr3_wr_data      <= {4{req_wr_data_c}};
                            ddr3_wr_data_en   <= 1'b1;
                            ddr3_wr_data_end  <= 1'b1;
                            case (req_word_off_c)
                                2'd0: ddr3_wr_data_mask <= 32'hFFFF_FF00;
                                2'd1: ddr3_wr_data_mask <= 32'hFFFF_00FF;
                                2'd2: ddr3_wr_data_mask <= 32'hFF00_FFFF;
                                2'd3: ddr3_wr_data_mask <= 32'h00FF_FFFF;
                            endcase
                            u_state <= U_WR_CMD;
                        end else begin
                            ddr3_cmd        <= 3'b001; // READ block 0
                            ddr3_addr       <= byte_to_ddr_addr(req_byte_addr_c);
                            u_next_ddr_addr <= byte_to_ddr_addr(next_block_addr(req_byte_addr_c));
                            ddr3_cmd_en     <= 1'b1;
                            u_state         <= U_RD_C0;
                        end
                    end
                end

                U_WR_CMD: begin
                    if (cmd_fire_ui) begin
                        wr_cmd_sent <= 1'b1;
                        ddr3_cmd_en <= 1'b0;
                    end
                    if (data_fire_ui) begin
                        wr_data_sent     <= 1'b1;
                        ddr3_wr_data_en  <= 1'b0;
                        ddr3_wr_data_end <= 1'b0;
                    end
                    if ((wr_cmd_sent || cmd_fire_ui) && (wr_data_sent || data_fire_ui)) begin
                        ack_tgl_ui <= ~ack_tgl_ui;
                        u_state    <= U_IDLE;
                    end
                end

                U_RD_C0: begin
                    if (cmd_fire_ui) begin
                        ddr3_cmd_en <= 1'b0;
                        u_state     <= U_RD_W0;
                    end
                end

                U_RD_W0: begin
                    if (ddr3_rd_data_valid) begin
                        if (req_blk_last_c != 2'd0) begin
                            // Deliver blk0 while overlapping READ of next block (+32B)!
                            resp_data_ui <= ddr3_rd_data;
                            ack_tgl_ui   <= ~ack_tgl_ui;
                            u_blk_rem       <= req_blk_last_c; // 1 for burst-8, 3 for burst-16
                            u_cur_byte      <= next_block_addr(u_base_byte);
                            dd_seen         <= 1'b0;
                            b8_got_data     <= 1'b0;
                            ddr3_cmd        <= 3'b001;
                            ddr3_addr       <= u_next_ddr_addr;
                            u_next_ddr_addr <= u_next_ddr_addr + {{(DDR_ADDR_WIDTH-4){1'b0}}, 4'd8}; // +32B in DDR addr units
                            ddr3_cmd_en     <= 1'b1;
                            u_state         <= U_B8_W1;
                        end else if (!u_unaligned) begin
                            resp_data_ui <= ddr3_rd_data;
                            ack_tgl_ui   <= ~ack_tgl_ui;
                            u_state      <= U_IDLE;
                        end else begin
                            rd_blk0     <= ddr3_rd_data;
                            ddr3_cmd    <= 3'b001; // READ next 32-byte block
                            ddr3_addr   <= byte_to_ddr_addr(next_block_addr(u_base_byte));
                            ddr3_cmd_en <= 1'b1;
                            u_state     <= U_RD_C1;
                        end
                    end
                end

                U_B8_W1: begin
                    if (cmd_fire_ui)
                        ddr3_cmd_en <= 1'b0;
                    if (dd_s2 != dd_s3)
                        dd_seen <= 1'b1;
                    if (ddr3_rd_data_valid) begin
                        rd_blk0     <= ddr3_rd_data;
                        b8_got_data <= 1'b1;
                    end
                    // Wait until BOTH next block arrived AND clk_render finished current block!
                    if ((dd_seen || (dd_s2 != dd_s3)) && (b8_got_data || ddr3_rd_data_valid)) begin
                        resp_data_ui <= b8_got_data ? rd_blk0 : ddr3_rd_data;
                        ack_tgl_ui   <= ~ack_tgl_ui;
                        if (u_blk_rem == 2'd1) begin
                            u_state <= U_IDLE;
                        end else begin
                            // Overlap yet another +32B block immediately (for burst-16)!
                            u_blk_rem       <= u_blk_rem - 2'd1;
                            u_cur_byte      <= next_block_addr(u_cur_byte);
                            dd_seen         <= 1'b0;
                            b8_got_data     <= 1'b0;
                            ddr3_cmd        <= 3'b001;
                            ddr3_addr       <= u_next_ddr_addr;
                            u_next_ddr_addr <= u_next_ddr_addr + {{(DDR_ADDR_WIDTH-4){1'b0}}, 4'd8};
                            ddr3_cmd_en     <= 1'b1;
                        end
                    end
                end

                U_RD_C1: begin
                    if (cmd_fire_ui) begin
                        ddr3_cmd_en <= 1'b0;
                        u_state     <= U_RD_W1;
                    end
                end

                U_RD_W1: begin
                    if (ddr3_rd_data_valid) begin
                        resp_data_ui <= assemble_4x64(rd_blk0, ddr3_rd_data, u_word_off);
                        ack_tgl_ui   <= ~ack_tgl_ui;
                        u_state      <= U_IDLE;
                    end
                end

                U_FB_BST: begin
                    // Pipelined 256-bit DDR3 burst read directly into 8x SDPB linebuffer (0 staging FFs!)
                    begin: fb_bst_blk
                        reg [3:0] next_inflight;
                        next_inflight = fb_inflight
                                      + (cmd_fire_ui ? 4'd1 : 4'd0)
                                      - (ddr3_rd_data_valid ? 4'd1 : 4'd0);
                        fb_inflight <= next_inflight;

                        if (cmd_fire_ui) begin
                            if ((fb_cmd_rem != 9'd0) && (next_inflight < 4'd8)) begin
                                fb_cmd_rem  <= fb_cmd_rem - 9'd1;
                                ddr3_addr   <= fb_ddr_addr;
                                fb_ddr_addr <= fb_ddr_addr + {{(DDR_ADDR_WIDTH-4){1'b0}}, 4'd8};
                                ddr3_cmd_en <= 1'b1;
                            end else begin
                                ddr3_cmd_en <= 1'b0;
                            end
                        end else if (!ddr3_cmd_en && (fb_cmd_rem != 9'd0) && (next_inflight < 4'd8)) begin
                            ddr3_addr   <= fb_ddr_addr;
                            fb_ddr_addr <= fb_ddr_addr + {{(DDR_ADDR_WIDTH-4){1'b0}}, 4'd8};
                            fb_cmd_rem  <= fb_cmd_rem - 9'd1;
                            ddr3_cmd_en <= 1'b1;
                        end

                        if (ddr3_rd_data_valid) begin
                            fb_wr_idx <= fb_wr_idx + 8'd1;
                            if (fb_rd_rem == 9'd1) begin
                                fb_rd_rem     <= 9'd0;
                                fb_burst_done <= 1'b1;
                                ddr3_cmd_en   <= 1'b0;
                                u_state       <= U_IDLE;
                            end else begin
                                fb_rd_rem <= fb_rd_rem - 9'd1;
                            end
                        end
                    end
                end

                default: u_state <= U_IDLE;
            endcase
        end
    end

endmodule
