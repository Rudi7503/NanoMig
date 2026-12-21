// ====================================================================
//
//  sprite_ddr3_adapter.v
//  Avalon-MM (64-bit, burstcount=4) -> Gowin DDR3 Controller UI (256-bit)
//  with safe async CDC (clk_85m <-> 100 MHz ui_clk), explicit write port
//  (Option B upload DMA), and exact +0/+8/+16/+24 byte-offset handling.
//
//  Hardware verified DDR3 IP config (Tang Console 138K, GW5AST-138C):
//    - 1 GB (2x 4Gbit x16, DQ_WIDTH=32)
//    - MEMORY_CLK = 400 MHz, CLK_RATIO = 1:4 -> ui_clk = 100 MHz
//    - 256-bit user data (32 bytes = 1 full sprite_engine burst)
//    - BURST_MODE = 8, addr[28:0] (32-bit word address? see ADDR_SHIFT!)
//
//  NOTE: ADDR_SHIFT converts byte offset -> Gowin ui `addr[28:0]`:
//    - ADDR_SHIFT = 2 if Gowin `addr` counts 32-bit words (typical 1GB/4=2^28)
//    - ADDR_SHIFT = 3 if Gowin `addr` counts 64-bit words
//    - ADDR_SHIFT = 0 if Gowin `addr` counts bytes
//    Verify on hardware with the byte-ramp test against SDRAM!
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_ddr3_adapter #(
    parameter integer DDR_ADDR_WIDTH = 29,
    parameter integer ADDR_SHIFT     = 2,   // 29-bit addr * 4B = 2GB max (1GB -> [27:0])
    parameter [31:0]  WINDOW_BASE    = 32'h0000_0000
)(
    // Sprite Engine Avalon-MM Side (clk_render = 85.59 MHz)
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] avm_address,
    input  wire [3:0]  avm_burstcount,
    input  wire        avm_read,
    output reg         avm_waitrequest,
    output reg  [63:0] avm_readdata,
    output reg         avm_readdatavalid,

    // Explicit Upload Write Port (clk domain, Option B: $DFF83C/$DFF83E DMA)
    input  wire        wr_req,         // Pulse or hold until wr_done_tgl flips
    input  wire [29:0] wr_byte_addr,   // 8-byte aligned byte offset into DDR3
    input  wire [63:0] wr_data,        // 64-bit word to write
    output wire        wr_busy,
    output reg         wr_done_pulse,  // 1-cycle pulse on clk when write committed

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
    // clk (85.59 MHz) Domain: Serialize Read (4x64b) & Write (1x64b)
    // One in-flight DDR3 transaction at a time (simple, race-free CDC).
    // ----------------------------------------------------------------
    localparam S_IDLE    = 3'd0;
    localparam S_RD_WAIT = 3'd1;
    localparam S_RD_DEL  = 3'd2;
    localparam S_WR_WAIT = 3'd3;

    reg [2:0]   state;
    reg         req_tgl_c;
    reg         req_is_wr_c;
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

    assign wr_busy = (state != S_IDLE) || !calib_s2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state             <= S_IDLE;
            req_tgl_c         <= 1'b0;
            req_is_wr_c       <= 1'b0;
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
            avm_waitrequest   <= 1'b1;
            avm_readdata      <= 64'd0;
            avm_readdatavalid <= 1'b0;
            wr_done_pulse     <= 1'b0;
        end else begin
            ack_s1   <= ack_tgl_ui;
            ack_s2   <= ack_s1;
            ack_s3   <= ack_s2;
            calib_s1 <= ddr3_init_calib_complete;
            calib_s2 <= calib_s1;

            avm_readdatavalid <= 1'b0;
            wr_done_pulse     <= 1'b0;

            case (state)
                S_IDLE: begin
                    avm_waitrequest <= !calib_s2;
                    if (calib_s2) begin
                        if (wr_req) begin
                            // Explicit upload write has priority when idle
                            avm_waitrequest <= 1'b1;
                            req_is_wr_c     <= 1'b1;
                            req_byte_addr_c <= {wr_byte_addr[29:3], 3'b000};
                            req_word_off_c  <= wr_byte_addr[4:3];
                            req_unaligned_c <= 1'b0;
                            req_wr_data_c   <= wr_data;
                            req_tgl_c       <= ~req_tgl_c;
                            state           <= S_WR_WAIT;
                        end else if (avm_read) begin
                            avm_waitrequest <= 1'b1;
                            req_is_wr_c     <= 1'b0;
                            req_byte_addr_c <= {rd_offset_bytes[29:5], 5'b00000};
                            req_word_off_c  <= rd_offset_bytes[4:3];
                            req_unaligned_c <= (rd_offset_bytes[4:3] != 2'b00);
                            req_tgl_c       <= ~req_tgl_c;
                            state           <= S_RD_WAIT;
                        end
                    end
                end

                S_RD_WAIT: begin
                    avm_waitrequest <= 1'b1;
                    if (ack_edge) begin
                        del_beat <= 2'd0;
                        state    <= S_RD_DEL;
                    end
                end

                S_RD_DEL: begin
                    avm_waitrequest <= 1'b1;
                    avm_readdatavalid <= 1'b1;
                    case (del_beat)
                        2'd0: avm_readdata <= resp_data_ui[63:0];
                        2'd1: avm_readdata <= resp_data_ui[127:64];
                        2'd2: avm_readdata <= resp_data_ui[191:128];
                        2'd3: avm_readdata <= resp_data_ui[255:192];
                    endcase
                    if (del_beat == 2'd3) begin
                        avm_waitrequest <= 1'b0;
                        state           <= S_IDLE;
                    end else begin
                        del_beat <= del_beat + 2'd1;
                    end
                end

                S_WR_WAIT: begin
                    avm_waitrequest <= 1'b1;
                    if (ack_edge) begin
                        wr_done_pulse   <= 1'b1;
                        avm_waitrequest <= 1'b0;
                        state           <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // ----------------------------------------------------------------
    // ddr3_ui_clk (100 MHz) Domain: Issue DDR3 commands & assemble 4x64b
    // ----------------------------------------------------------------
    localparam U_IDLE   = 3'd0;
    localparam U_WR_CMD = 3'd1;
    localparam U_RD_C0  = 3'd2;
    localparam U_RD_W0  = 3'd3;
    localparam U_RD_C1  = 3'd4;
    localparam U_RD_W1  = 3'd5;

    (* syn_preserve = 1 *) reg req_s1, req_s2;
    reg req_s3;
    wire req_edge_ui = (req_s2 != req_s3);

    reg [2:0]   u_state;
    reg [255:0] rd_blk0;
    reg [29:0]  u_base_byte;
    reg [1:0]   u_word_off;
    reg         u_unaligned;
    reg [63:0]  u_wr_data;

    function [DDR_ADDR_WIDTH-1:0] byte_to_ddr_addr(input [29:0] baddr);
        byte_to_ddr_addr = baddr[DDR_ADDR_WIDTH+ADDR_SHIFT-1:ADDR_SHIFT];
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

    always @(posedge ddr3_ui_clk or negedge rst_n) begin
        if (!rst_n) begin
            req_s1            <= 1'b0;
            req_s2            <= 1'b0;
            req_s3            <= 1'b0;
            u_state           <= U_IDLE;
            ack_tgl_ui        <= 1'b0;
            resp_data_ui      <= 256'd0;
            rd_blk0           <= 256'd0;
            u_base_byte       <= 30'd0;
            u_word_off        <= 2'd0;
            u_unaligned       <= 1'b0;
            u_wr_data         <= 64'd0;
            ddr3_cmd_en       <= 1'b0;
            ddr3_cmd          <= 3'b001;
            ddr3_addr         <= {DDR_ADDR_WIDTH{1'b0}};
            ddr3_wr_data      <= 256'd0;
            ddr3_wr_data_en   <= 1'b0;
            ddr3_wr_data_end  <= 1'b0;
            ddr3_wr_data_mask <= 32'hFFFF_FFFF;
        end else begin
            req_s1           <= req_tgl_c;
            req_s2           <= req_s1;
            req_s3           <= req_s2;
            ddr3_cmd_en      <= 1'b0;
            ddr3_wr_data_en  <= 1'b0;
            ddr3_wr_data_end <= 1'b0;

            case (u_state)
                U_IDLE: begin
                    if (ddr3_init_calib_complete && req_edge_ui) begin
                        u_base_byte <= req_byte_addr_c;
                        u_word_off  <= req_word_off_c;
                        u_unaligned <= req_unaligned_c;
                        u_wr_data   <= req_wr_data_c;
                        if (req_is_wr_c)
                            u_state <= U_WR_CMD;
                        else
                            u_state <= U_RD_C0;
                    end
                end

                U_WR_CMD: begin
                    if (ddr3_cmd_rdy && ddr3_wr_data_rdy) begin
                        ddr3_cmd          <= 3'b000; // WRITE
                        ddr3_addr         <= byte_to_ddr_addr({u_base_byte[29:5], 5'b00000});
                        ddr3_cmd_en       <= 1'b1;
                        ddr3_wr_data_en   <= 1'b1;
                        ddr3_wr_data_end  <= 1'b1;
                        // Replicate 64-bit word and unmask only target 8-byte lane (active-low mask)
                        ddr3_wr_data      <= {4{u_wr_data}};
                        case (u_word_off)
                            2'd0: ddr3_wr_data_mask <= 32'hFFFF_FF00;
                            2'd1: ddr3_wr_data_mask <= 32'hFFFF_00FF;
                            2'd2: ddr3_wr_data_mask <= 32'hFF00_FFFF;
                            2'd3: ddr3_wr_data_mask <= 32'h00FF_FFFF;
                        endcase
                        ack_tgl_ui <= ~ack_tgl_ui;
                        u_state    <= U_IDLE;
                    end
                end

                U_RD_C0: begin
                    if (ddr3_cmd_rdy) begin
                        ddr3_cmd    <= 3'b001; // READ
                        ddr3_addr   <= byte_to_ddr_addr(u_base_byte);
                        ddr3_cmd_en <= 1'b1;
                        u_state     <= U_RD_W0;
                    end
                end

                U_RD_W0: begin
                    if (ddr3_rd_data_valid) begin
                        if (!u_unaligned) begin
                            resp_data_ui <= ddr3_rd_data;
                            ack_tgl_ui   <= ~ack_tgl_ui;
                            u_state      <= U_IDLE;
                        end else begin
                            rd_blk0 <= ddr3_rd_data;
                            u_state <= U_RD_C1;
                        end
                    end
                end

                U_RD_C1: begin
                    if (ddr3_cmd_rdy) begin
                        ddr3_cmd    <= 3'b001; // READ next 32-byte block
                        ddr3_addr   <= byte_to_ddr_addr(u_base_byte + 30'd32);
                        ddr3_cmd_en <= 1'b1;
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

                default: u_state <= U_IDLE;
            endcase
        end
    end

endmodule
