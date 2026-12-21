// ====================================================================
//
//  sprite_ddr3_adapter.v
//  Optional DDR3 Backend Adapter Stub for Tang Console 138K
//  Enabled only with `define SPR_USE_DDR3 (default OFF).
//
//  Design Contract (shared with MiSTer & SDRAM backend):
//    - sprite_engine.v and minimig.v remain 100% platform-agnostic
//      (Avalon-MM 64-bit, avm_burstcount = 4).
//    - Default Tang build keeps sprite_mem_adapter.v -> SDRAM p2
//      untouched (verified Golden Baseline: 46983F64, F12-OSD OK).
//    - This adapter bridges sprite_engine's clk_render (85.59 MHz)
//      Avalon-MM port to a Gowin DDR3 Memory Interface IP native/AXI
//      port (dedicated sprite/texture store, zero contention with
//      CPU/AGA/Audio on SDRAM).
//
//  NOTE: Stub only -- do NOT enable SPR_USE_DDR3 until Gowin DDR3 IP,
//        dedicated nanomig_ddr3.cst/sdc constraints, and Amiga->DDR3
//        write/mirror path are verified.
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_ddr3_adapter #(
    parameter integer ADDR_WIDTH = 28  // e.g. 256 MB byte address space
)(
    // Sprite Engine Avalon-MM Side (clk_render = 85.59 MHz)
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] avm_address,
    input  wire [3:0]  avm_burstcount,
    input  wire        avm_read,
    output wire        avm_waitrequest,
    output wire [63:0] avm_readdata,
    output wire        avm_readdatavalid,

    // DDR3 Controller User Interface (ui_clk domain, to be connected to Gowin DDR3 IP)
    input  wire        ddr3_ui_clk,
    input  wire        ddr3_init_calib_complete,
    output wire        ddr3_cmd_valid,
    output wire [2:0]  ddr3_cmd,        // 3'b001 = READ, 3'b000 = WRITE
    output wire [ADDR_WIDTH-1:0] ddr3_addr,
    input  wire        ddr3_cmd_rdy,
    input  wire [127:0] ddr3_rd_data,
    input  wire        ddr3_rd_data_valid,
    input  wire        ddr3_rd_data_end
);

    // Safe idle tie-offs for stub phase
    assign avm_waitrequest   = 1'b1;
    assign avm_readdata      = 64'd0;
    assign avm_readdatavalid = 1'b0;

    assign ddr3_cmd_valid    = 1'b0;
    assign ddr3_cmd          = 3'b001;
    assign ddr3_addr         = {ADDR_WIDTH{1'b0}};

endmodule
