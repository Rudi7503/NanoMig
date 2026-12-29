// ====================================================================
//
//  sprite_engine_palette.v
//  NanoMig Sprite Engine Dedicated Banked 256 x 24-Bit Palette RAM
//
//  Cyclone V M10K-inferred True Dual-Port RAM:
//    - Port A (clk_sys): Write/Read interface for CPU / Amiga registers
//    - Port B (clk_114): 1-cycle latency read port for Sprite Renderer
//
// ====================================================================

`timescale 1ns / 1ps

module sprite_engine_palette (
    // Port A: CPU / Register interface
    input  wire        clk_a,
    input  wire        we_a,
    input  wire [7:0]  addr_a,
    input  wire [23:0] data_a,
    output reg  [23:0] q_a,

    // Port B: High-Speed Sprite Pipeline Read Ports (4x parallel for 4px/cycle CLUT8)
    input  wire        clk_b,
    input  wire [7:0]  addr_b,
    output reg  [23:0] q_b,
    input  wire [7:0]  addr_b1,
    output reg  [23:0] q_b1,
    input  wire [7:0]  addr_b2,
    output reg  [23:0] q_b2,
    input  wire [7:0]  addr_b3,
    output reg  [23:0] q_b3
);

    // 4 identical copies of 256 x 24-bit RGB (+3 BSRAMs on GW5AST-138C)
    (* ramstyle = "M10K" *) reg [23:0] pal_ram  [0:255];
    (* ramstyle = "M10K" *) reg [23:0] pal_ram1 [0:255];
    (* ramstyle = "M10K" *) reg [23:0] pal_ram2 [0:255];
    (* ramstyle = "M10K" *) reg [23:0] pal_ram3 [0:255];

    // Port A: CPU / Register interface (Write-Through mode for Gowin GW5A WRITE_MODE = 2'b01)
    always @(posedge clk_a) begin
        if (we_a) begin
            pal_ram[addr_a]  <= data_a;
            pal_ram1[addr_a] <= data_a;
            pal_ram2[addr_a] <= data_a;
            pal_ram3[addr_a] <= data_a;
            q_a <= data_a;
        end else begin
            q_a <= pal_ram[addr_a];
        end
    end

    // Port B (Synchronous 1-cycle reads)
    always @(posedge clk_b) begin
        q_b  <= pal_ram[addr_b];
        q_b1 <= pal_ram1[addr_b1];
        q_b2 <= pal_ram2[addr_b2];
        q_b3 <= pal_ram3[addr_b3];
    end

endmodule
