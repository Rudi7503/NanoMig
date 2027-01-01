// ====================================================================
//
//  ddr3_sprite_subsystem.v
//  Self-contained 1 GB 32-bit DDR3 subsystem for Tang Console 138K
//  (Gowin GW5AST-LV138PG484AC1/I0, Device C):
//    - Gowin_PLL: 50 MHz -> 400 MHz memory_clk
//    - DDR3_Memory_Interface_Top: 1:4 ratio -> 100 MHz ui_clk, 256-bit UI
//    - sprite_ddr3_adapter: Avalon-MM 64-bit burst-4 <-> 256-bit DDR3 UI
//      with async CDC (clk_render <-> ui_clk), +0/+8/+16/+24 alignment,
//      and explicit Option-B write port.
//
// ====================================================================

`timescale 1ns / 1ps

module ddr3_sprite_subsystem (
    input  wire        clk_50m,
    input  wire        rst_n,

    // Sprite Engine Avalon-MM Side (clk_render = 85.59 MHz)
    input  wire        clk_render,
    input  wire        spr_rst_n,
    input  wire [31:0] avm_address,
    input  wire [3:0]  avm_burstcount,
    input  wire        avm_read,
    output wire        avm_waitrequest,
    output wire [63:0] avm_readdata,
    output wire        avm_readdatavalid,

    // Explicit Upload Write Port (clk_render domain, Option B)
    input  wire        wr_req,
    input  wire [29:0] wr_byte_addr,
    input  wire [63:0] wr_data,
    output wire        wr_busy,
    output wire        wr_done_pulse,

    // Status
    output wire        ddr3_init_calib_complete,
    output wire        ddr3_pll_lock,
    output wire        ui_clk_out,

    // Physical DDR3 Pins (matches ddr3_pins.cst)
    output wire [14:0] ddr_addr,
    output wire [2:0]  ddr_bank,
    output wire        ddr_cs,
    output wire        ddr_ras,
    output wire        ddr_cas,
    output wire        ddr_we,
    output wire        ddr_ck,
    output wire        ddr_ck_n,
    output wire        ddr_cke,
    output wire        ddr_odt,
    output wire        ddr_reset_n,
    output wire [3:0]  ddr_dm,
    inout  wire [31:0] ddr_dq,
    inout  wire [3:0]  ddr_dqs,
    inout  wire [3:0]  ddr_dqs_n
);

    wire memory_clk;
    wire pll_stop;
    wire pll_lock;
    wire ui_clk;
    wire ddr_rst;

    wire         cmd_ready;
    wire [2:0]   cmd;
    wire         cmd_en;
    wire [28:0]  addr;
    wire         wr_data_rdy;
    wire [255:0] wr_data_256;
    wire         wr_data_en;
    wire         wr_data_end;
    wire [31:0]  wr_data_mask;
    wire [255:0] rd_data_256;
    wire         rd_data_valid;
    wire         rd_data_end;
    wire         sr_ack;
    wire         ref_ack;

    assign ddr3_pll_lock = pll_lock;
    assign ui_clk_out    = ui_clk;

    Gowin_PLL u_ddr3_pll (
        .lock     (pll_lock),
        .clkout0  (),
        .clkout1  (),
        .clkout2  (memory_clk),
        .clkin    (clk_50m),
        .init_clk (clk_50m),
        .reset    (!rst_n),
        .enclk0   (1'b1),
        .enclk1   (1'b1),
        .enclk2   (pll_stop)
    );

    // Hold DDR3 controller in reset until PLL has locked and stabilized (matches Sipeed test_proj)
    reg [7:0] ddr3_rst_cnt = 8'h00;
    reg       ddr3_rst_n_i = 1'b0;
    always @(posedge clk_50m) begin
        if (!rst_n || !pll_lock) begin
            ddr3_rst_cnt <= 8'h00;
            ddr3_rst_n_i <= 1'b0;
        end else if (!ddr3_rst_cnt[7]) begin
            ddr3_rst_cnt <= ddr3_rst_cnt + 8'd1;
        end else begin
            ddr3_rst_n_i <= 1'b1;
        end
    end

    DDR3_Memory_Interface_Top u_ddr3 (
        .clk                 (clk_50m),
        .pll_stop            (pll_stop),
        .memory_clk          (memory_clk),
        .pll_lock            (pll_lock),
        .rst_n               (ddr3_rst_n_i),
        .clk_out             (ui_clk),
        .ddr_rst             (ddr_rst),
        .init_calib_complete (ddr3_init_calib_complete),
        .cmd_ready           (cmd_ready),
        .cmd                 (cmd),
        .cmd_en              (cmd_en),
        .addr                (addr),
        .wr_data_rdy         (wr_data_rdy),
        .wr_data             (wr_data_256),
        .wr_data_en          (wr_data_en),
        .wr_data_end         (wr_data_end),
        .wr_data_mask        (wr_data_mask),
        .rd_data             (rd_data_256),
        .rd_data_valid       (rd_data_valid),
        .rd_data_end         (rd_data_end),
        .sr_req              (1'b0),
        .ref_req             (1'b0),
        .sr_ack              (sr_ack),
        .ref_ack             (ref_ack),
        .burst               (1'b0),
        .O_ddr_addr          (ddr_addr),
        .O_ddr_ba            (ddr_bank),
        .O_ddr_cs_n          (ddr_cs),
        .O_ddr_ras_n         (ddr_ras),
        .O_ddr_cas_n         (ddr_cas),
        .O_ddr_we_n          (ddr_we),
        .O_ddr_clk           (ddr_ck),
        .O_ddr_clk_n         (ddr_ck_n),
        .O_ddr_cke           (ddr_cke),
        .O_ddr_odt           (ddr_odt),
        .O_ddr_reset_n       (ddr_reset_n),
        .O_ddr_dqm           (ddr_dm),
        .IO_ddr_dq           (ddr_dq),
        .IO_ddr_dqs          (ddr_dqs),
        .IO_ddr_dqs_n        (ddr_dqs_n)
    );

    sprite_ddr3_adapter #(
        .DDR_ADDR_WIDTH (29),
        .ADDR_SHIFT     (2),
        .WINDOW_BASE    (32'h0000_0000)
    ) u_adapter (
        .clk                      (clk_render),
        .rst_n                    (spr_rst_n),
        .avm_address              (avm_address),
        .avm_burstcount           (avm_burstcount),
        .avm_read                 (avm_read),
        .avm_waitrequest          (avm_waitrequest),
        .avm_readdata             (avm_readdata),
        .avm_readdatavalid        (avm_readdatavalid),
        .wr_req                   (wr_req),
        .wr_byte_addr             (wr_byte_addr),
        .wr_data                  (wr_data),
        .wr_busy                  (wr_busy),
        .wr_done_pulse            (wr_done_pulse),
        .ddr3_ui_clk              (ui_clk),
        .ddr3_init_calib_complete (ddr3_init_calib_complete),
        .ddr3_cmd_rdy             (cmd_ready),
        .ddr3_cmd_en              (cmd_en),
        .ddr3_cmd                 (cmd),
        .ddr3_addr                (addr),
        .ddr3_wr_data_rdy         (wr_data_rdy),
        .ddr3_wr_data             (wr_data_256),
        .ddr3_wr_data_en          (wr_data_en),
        .ddr3_wr_data_end         (wr_data_end),
        .ddr3_wr_data_mask        (wr_data_mask),
        .ddr3_rd_data             (rd_data_256),
        .ddr3_rd_data_valid       (rd_data_valid),
        .ddr3_rd_data_end         (rd_data_end)
    );

endmodule
