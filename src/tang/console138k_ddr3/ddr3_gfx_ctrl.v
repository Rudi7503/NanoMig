// ====================================================================
//
//  ddr3_gfx_ctrl.v
//  Custom Register Controller for Pure DDR3 Graphics Mode ($DFF840..$DFF85E)
//  (Phase 1a: Amiga Display Bypass + Solid RGB24 BG + Sprite Engine;
//   Phase 1b/2 ready: 1280x720p timing + optional DDR3 framebuffer)
//
//  Register Map (16-bit word offsets from $DFF840):
//    +$00 ($DFF840) DDR3_GFX_CTRL  : [0]=MODE_EN, [1]=FB_EN, [3:2]=FB_FMT, [4]=HZ60
//    +$02 ($DFF842) DDR3_GFX_STAT  : [0]=VBLANK, [1]=IN_ACTIVE, [2]=DDR3_CALIB, [3]=FB_UNDERFLOW
//    +$04 ($DFF844) DDR3_FB_PTR_H  : FB base addr [29:16] (staged)
//    +$06 ($DFF846) DDR3_FB_PTR_L  : FB base addr [15:0]  (staged, committed on VBlank)
//    +$08 ($DFF848) DDR3_FB_STRIDE : Bytes per scanline (default 1280)
//    +$0A ($DFF84A) DDR3_BG_R_G    : Solid background [15:8]=R, [7:0]=G (default 0)
//    +$0C ($DFF84C) DDR3_BG_B      : Solid background [7:0]=B (default 0)
//    +$0E ($DFF84E) DDR3_CUR_LINE  : Current scanline vpos (read-only)
//
// ====================================================================

`timescale 1ns / 1ps

module ddr3_gfx_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    // Amiga Custom Register Bus ($DFF840..$DFF85E)
    input  wire        reg_cs,
    input  wire        reg_we,
    input  wire [3:0]  reg_addr,
    input  wire [15:0] reg_wdata,
    output reg  [15:0] reg_rdata,

    // Video & DDR3 Status Inputs
    input  wire        vblank,
    input  wire        in_active,
    input  wire        vblank_pulse,
    input  wire [10:0] cur_line,
    input  wire        ddr3_calib,
    input  wire        fb_underflow,

    // Decoded Control Outputs
    output reg         mode_en,
    output reg         fb_en,
    output reg  [1:0]  fb_fmt,
    output reg         hz60,
    output reg  [29:0] fb_ptr_active,
    output reg  [15:0] fb_stride,
    output wire [23:0] bg_rgb,

    // Optional Dedicated FB Palette Write Port ($DFF850 IDX, $DFF852 HI, $DFF854 LO)
    output reg         fb_pal_we,
    output reg  [7:0]  fb_pal_waddr,
    output reg  [23:0] fb_pal_wdata
);

    reg [13:0] fb_ptr_h_staged;
    reg [29:0] fb_ptr_staged;
    reg        fb_ptr_updated;
    reg [7:0]  bg_r, bg_g, bg_b;
    reg [7:0]  fb_pal_idx;
    reg        reg_wr_d;

    wire reg_wr_now   = reg_cs && reg_we;
    wire reg_wr_pulse = reg_wr_now && !reg_wr_d;

    assign bg_rgb = {bg_r, bg_g, bg_b};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            reg_wr_d        <= 1'b0;
            mode_en         <= 1'b0;
            fb_en           <= 1'b0;
            fb_fmt          <= 2'b00;
            hz60            <= 1'b0;
            fb_ptr_h_staged <= 14'd0;
            fb_ptr_staged   <= 30'd0;
            fb_ptr_active   <= 30'd0;
            fb_ptr_updated  <= 1'b0;
            fb_stride       <= 16'd1280;
            bg_r            <= 8'h00;
            bg_g            <= 8'h00;
            bg_b            <= 8'h00;
            fb_pal_idx      <= 8'h00;
            fb_pal_we       <= 1'b0;
            fb_pal_waddr    <= 8'h00;
            fb_pal_wdata    <= 24'h000000;
        end else begin
            reg_wr_d  <= reg_wr_now;
            fb_pal_we <= 1'b0;

            if (reg_wr_pulse) begin
                case (reg_addr)
                    4'd0: begin // $DFF840 DDR3_GFX_CTRL
                        mode_en <= reg_wdata[0];
                        fb_en   <= reg_wdata[1];
                        fb_fmt  <= reg_wdata[3:2];
                        hz60    <= reg_wdata[4];
                    end
                    4'd2: begin // $DFF844 DDR3_FB_PTR_H
                        fb_ptr_h_staged <= reg_wdata[13:0];
                    end
                    4'd3: begin // $DFF846 DDR3_FB_PTR_L
                        fb_ptr_staged  <= {fb_ptr_h_staged, reg_wdata};
                        fb_ptr_updated <= 1'b1;
                    end
                    4'd4: begin // $DFF848 DDR3_FB_STRIDE
                        fb_stride <= reg_wdata;
                    end
                    4'd5: begin // $DFF84A DDR3_BG_R_G
                        bg_r <= reg_wdata[15:8];
                        bg_g <= reg_wdata[7:0];
                    end
                    4'd6: begin // $DFF84C DDR3_BG_B
                        bg_b <= reg_wdata[7:0];
                    end
                    4'd8: begin // $DFF850 DDR3_FB_PAL_IDX
                        fb_pal_idx <= reg_wdata[7:0];
                    end
                    4'd9: begin // $DFF852 DDR3_FB_PAL_HI (00RR)
                        fb_pal_wdata[23:16] <= reg_wdata[7:0];
                    end
                    4'd10: begin // $DFF854 DDR3_FB_PAL_LO (GGBB -> commit & auto-inc)
                        fb_pal_wdata[15:0] <= reg_wdata;
                        fb_pal_waddr       <= fb_pal_idx;
                        fb_pal_we          <= 1'b1;
                        fb_pal_idx         <= fb_pal_idx + 8'd1;
                    end
                    default: ;
                endcase
            end

            if (vblank_pulse && fb_ptr_updated) begin
                fb_ptr_active  <= fb_ptr_staged;
                fb_ptr_updated <= 1'b0;
            end
        end
    end

    always @(*) begin
        case (reg_addr)
            4'd0: reg_rdata = {11'd0, hz60, fb_fmt, fb_en, mode_en};
            4'd1: reg_rdata = {12'd0, fb_underflow, ddr3_calib, in_active, vblank};
            4'd2: reg_rdata = {2'd0, fb_ptr_active[29:16]};
            4'd3: reg_rdata = fb_ptr_active[15:0];
            4'd4: reg_rdata = fb_stride;
            4'd5: reg_rdata = {bg_r, bg_g};
            4'd6: reg_rdata = {8'h00, bg_b};
            4'd7: reg_rdata = {5'd0, cur_line};
            default: reg_rdata = 16'h0000;
        endcase
    end

endmodule
