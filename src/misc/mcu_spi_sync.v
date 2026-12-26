/*
    mcu_spi_sync.v

    100% synchronous SPI interface to BL616 FPGA Companion (oversampled on clk_fast = 85.59 MHz).
    Eliminates spi_sclk_d generic-routing clock skew (Gowin WARN PR1014) completely.
    Provides fast clk_fast strobe for sysctrl (so full 932-byte XML reads pass 12/12 phases
    even at 13.333 MHz zero-gap SPI with 100% registered MISO output), and race-free
    clk (28.53 MHz) strobes for hid/osd/sd_card.

    SPI MODE 1: idle SCLK low, MISO updated on clk_fast after previous falling edge,
    MOSI & MISO sampled on falling edge.
*/

module mcu_spi_sync #(
  parameter SDC_LOOKAHEAD = 0
) (
  input        clk,          // local core clock (28.53 MHz, phase-locked 1:3 to clk_fast)
  input        clk_fast,     // fast global clock (85.59 MHz) for SPI oversampling & sysctrl
  input        reset,

  // SPI interface to MCU
  input        spi_io_ss,
  input        spi_io_clk,
  input        spi_io_din,
  output       spi_io_dout,
  output       pmod_io_dout,

  // fast (clk_fast) byte interface for sysctrl
  output       mcu_sys_strobe,
  output       mcu_start_fast,
  output [7:0] mcu_dout_fast,

  // local (clk = 28.53 MHz) byte interface for hid, osd, sd_card
  output       mcu_hid_strobe,
  output       mcu_osd_strobe,
  output       mcu_sdc_strobe,
  output       mcu_start,
  input  [7:0] mcu_sys_din,
  input  [7:0] mcu_hid_din,
  input  [7:0] mcu_osd_din,
  input  [7:0] mcu_sdc_din,
  output [7:0] mcu_dout,
  input  [1:0] sdc_preview,  // {valid, next MISO bit 7}, registered on clk
  input [15:0] sdc_status    // {card status, request flags}, in clk domain
);

// Strictly non-duplicated 2-FF synchronizers in clk_fast domain (85.59 MHz).
// NEVER put syn_maxfan on async synchronizers: duplicating stage-0 or stage-1
// FFs causes metastable divergence between spi_cnt, spi_sr_in, and byte_done!
(* syn_preserve = 1 *) reg ss_n_s0 = 1'b0; // active-low CSN (INIT=0 prevents Gowin DFFSE/DFFCE duplication)
(* syn_preserve = 1 *) reg ss_n_s1 = 1'b0;
reg ss_n_s2 = 1'b0;
reg ss_n_s3 = 1'b0;
reg ss_n_s4 = 1'b0;
(* syn_preserve = 1 *) reg sclk_s0 = 1'b0;
(* syn_preserve = 1 *) reg sclk_s1 = 1'b0;
(* syn_preserve = 1 *) reg sclk_s2 = 1'b0;
(* syn_preserve = 1 *) reg din_s0  = 1'b0;
(* syn_preserve = 1 *) reg din_s1  = 1'b0;

always @(posedge clk_fast) begin
    ss_n_s0 <= !spi_io_ss;
    ss_n_s1 <= ss_n_s0;
    ss_n_s2 <= ss_n_s1;
    ss_n_s3 <= ss_n_s2;
    ss_n_s4 <= ss_n_s3;
    sclk_s0 <= spi_io_clk;
    sclk_s1 <= sclk_s0;
    sclk_s2 <= sclk_s1;
    din_s0  <= spi_io_din;
    din_s1  <= din_s0;
end

wire ss_high   = !ss_n_s1; // immediate MISO gate at CS↑
// Hold internal frame state ~35 ns (3 clk_fast cycles) past CS↑ so a fast CS↑ (e.g. 10 ns)
// never drops the final sclk_fall byte (e.g. F12 OSD enable "02 01 01").
wire ss_rst    = !(ss_n_s1 || ss_n_s2 || ss_n_s3 || ss_n_s4);
// Detect a new CS↓ even if CS-high gap was < 35 ns so back-to-back frames never merge.
wire cs_start  = ss_n_s1 && !ss_n_s2;
wire sclk_fall = sclk_s2 && !sclk_s1;

// bit counter and MOSI shift register in clk_fast domain
reg [2:0] spi_cnt       = 3'd0;
reg [6:0] spi_sr_in     = 7'd0;
reg [7:0] spi_target    = 8'd0;
reg [7:0] spi_in_data   = 8'd0;
reg [3:0] spi_in_cnt    = 4'd0;
reg       spi_cnt_is7   = 1'b0;
reg       spi_in_nz     = 1'b0;
reg       spi_target_is0 = 1'b0;
reg       spi_target_is1 = 1'b0;
reg       spi_target_is2 = 1'b0;
reg       spi_target_is3 = 1'b0;
reg       req_85        = 1'b0;
reg       req_start     = 1'b0;

wire byte_done = !ss_rst && !cs_start && sclk_fall && spi_cnt_is7;

always @(posedge clk_fast) begin
    if (ss_rst) begin
        spi_cnt        <= 3'd0;
        spi_in_cnt     <= 4'd0;
        spi_cnt_is7    <= 1'b0;
        spi_in_nz      <= 1'b0;
        spi_target_is0 <= 1'b0;
        spi_target_is1 <= 1'b0;
        spi_target_is2 <= 1'b0;
        spi_target_is3 <= 1'b0;
    end else if (cs_start) begin
        spi_in_cnt     <= 4'd0;
        spi_cnt_is7    <= 1'b0;
        spi_in_nz      <= 1'b0;
        spi_target_is0 <= 1'b0;
        spi_target_is1 <= 1'b0;
        spi_target_is2 <= 1'b0;
        spi_target_is3 <= 1'b0;
        // Never swallow bit 0 if the first sclk_fall arrives simultaneously with CS↓
        if (sclk_fall) begin
            spi_cnt   <= 3'd1;
            spi_sr_in <= { 6'd0, din_s1 };
        end else begin
            spi_cnt   <= 3'd0;
        end
    end else if (sclk_fall) begin
        spi_cnt     <= spi_cnt + 3'd1;
        spi_cnt_is7 <= (spi_cnt == 3'd6);
        spi_sr_in   <= { spi_sr_in[5:0], din_s1 };

        if (spi_cnt_is7) begin
            if (!spi_in_nz) begin
                spi_target     <= { spi_sr_in, din_s1 };
                spi_target_is0 <= ({ spi_sr_in, din_s1 } == 8'd0);
                spi_target_is1 <= ({ spi_sr_in, din_s1 } == 8'd1);
                spi_target_is2 <= ({ spi_sr_in, din_s1 } == 8'd2);
                spi_target_is3 <= ({ spi_sr_in, din_s1 } == 8'd3);
            end else begin
                spi_in_data <= { spi_sr_in, din_s1 };
                req_start   <= (spi_in_cnt == 4'd1);
                req_85      <= ~req_85;
            end
            spi_in_nz <= 1'b1;
            if (spi_in_cnt != 4'd15)
                spi_in_cnt <= spi_in_cnt + 4'd1;
        end
    end
end

// Zero-extra-latency clk_fast interface (for sysctrl):
// Fires on the exact clk_fast edge where bit 7 completes, so sysctrl updates mcu_sys_din
// on the very same edge that spi_cnt wraps 7->0 (saves 2 full clk_fast cycles = 23.4 ns!).
assign mcu_sys_strobe = byte_done && spi_in_nz && spi_target_is0;
assign mcu_start_fast = (spi_in_cnt == 4'd1);
assign mcu_dout_fast  = { spi_sr_in, din_s1 };

// Race-free 2-FF toggle synchronizer from clk_fast (85.59 MHz) to clk (28.53 MHz) for hid/osd/sd_card:
(* syn_preserve = 1 *) reg req_28_s1 = 1'b0;
(* syn_preserve = 1 *) reg req_28_s2 = 1'b0;
reg req_28_s3 = 1'b0;
always @(negedge clk) begin
    req_28_s1 <= req_85;
    req_28_s2 <= req_28_s1;
    req_28_s3 <= req_28_s2;
end
wire strobe_28 = (req_28_s2 != req_28_s3);

assign mcu_start      = req_start;
assign mcu_dout       = spi_in_data;
assign mcu_hid_strobe = strobe_28 && (spi_target == 8'd1);
assign mcu_osd_strobe = strobe_28 && (spi_target == 8'd2);
assign mcu_sdc_strobe = strobe_28 && (spi_target == 8'd3);

wire [2:0] bit_idx = ~spi_cnt;
// One-byte lookahead for predictable SD reply MSBs (Toby a2bf29b):
// 2-FF synchronize sdc_preview into clk_fast and freeze at byte_done.
(* syn_preserve = 1 *) reg [1:0] preview_meta = 2'b00;
(* syn_preserve = 1 *) reg [1:0] preview_sync = 2'b00;
reg [1:0] preview_hold = 2'b00;
always @(posedge clk_fast) begin
    preview_meta <= SDC_LOOKAHEAD ? sdc_preview : 2'b00;
    preview_sync <= preview_meta;
    if (ss_high)
        preview_hold <= 2'b00;
    else if (byte_done)
        preview_hold <= (spi_target_is3 && spi_in_nz && !mcu_start_fast)
                      ? preview_sync : 2'b00;
end
// Command response and CMD1 flags can change while a byte is shifted.
// Request a coherent snapshot halfway through the preceding MOSI byte.
// Four bit periods at 13.33 MHz give 300 ns for the round trip. Only
// the toggle crosses through synchronizers. The bundled word is held
// until the next request and is sampled only after the returned ack.
wire want_flags = (spi_in_cnt == 4'd2) && (spi_in_data == 8'd1);
wire want_status = SDC_LOOKAHEAD && spi_target_is3 &&
                   (mcu_start_fast || want_flags);
reg snap_req = 0;
(* syn_preserve = 1 *) reg snap_s1 = 0, snap_s2 = 0;
reg snap_ack = 0;
reg [15:0] snap_data = 0;
always @(posedge clk) begin
    snap_s1 <= snap_req;
    snap_s2 <= snap_s1;
    if (snap_s2 != snap_ack) begin
        snap_data <= sdc_status;
        snap_ack <= snap_s2;
    end
end

(* syn_preserve = 1 *) reg ack_s1 = 0, ack_s2 = 0;
reg snap_pending = 0;
reg [7:0] status_hold = 0;
reg status_valid = 0;
always @(posedge clk_fast) begin
    ack_s1 <= snap_ack;
    ack_s2 <= ack_s1;
    // CS aborts discard eligibility, never reset one end of the toggle.
    if (ss_high) begin
        snap_pending <= 0;
        status_valid <= 0;
    end else if (sclk_fall && spi_cnt == 3'd3 && want_status &&
                 ack_s2 == snap_req) begin
        snap_req <= ~snap_req;
        snap_pending <= 1;
    end else if (byte_done) begin
        status_valid <= snap_pending && (ack_s2 == snap_req);
        if (snap_pending && ack_s2 == snap_req)
            status_hold <= want_flags ? snap_data[7:0] : snap_data[15:8];
        snap_pending <= 0;
    end
end
// Parallel 8:1 bit muxes per target so spi_target_is0..3 and ss_high sit in the final 2 LUT levels
// (~2 ns faster on clk85 -> spi_dir than 4:1 byte mux -> 8:1 bit mux).
// Keep mcu_sdc_din directly on its own 8:1 mux (eliminates pre-LUT sdc_reply_7 on clk28 -> spi_dir).
wire bit_sys = mcu_sys_din[bit_idx];
wire bit_hid = mcu_hid_din[bit_idx];
wire bit_osd = mcu_osd_din[bit_idx];
wire bit_sdc_live = mcu_sdc_din[bit_idx];
wire bit_sdc_hold = status_hold[bit_idx];
wire bit_sdc_prev = (bit_idx == 3'd7) && preview_hold[1];
wire sel_l = spi_target_is3 && !status_valid && !bit_sdc_prev;
wire sel_p = spi_target_is3 && !status_valid &&  bit_sdc_prev;
wire sel_h = spi_target_is3 &&  status_valid;
wire g0 = (spi_target_is0 && bit_sys) || (spi_target_is1 && bit_hid);
wire g1 = (spi_target_is2 && bit_osd) || (sel_p && preview_hold[0]);
wire g2 = (sel_l && bit_sdc_live) || (sel_h && bit_sdc_hold);

// Strictly combinational MISO (Rule 19/20): do NOT register on posedge or negedge clk_fast
// (clk28 targets osd/sd_card update mcu_*_din after byte_done, and negedge adds +5.842 ns).
// Register pmod_io_dout separately so spi_io_dout (FANOUT=1) is not pulled toward V19 (pmod_companion_dout).
assign spi_io_dout = !ss_high && (g0 || g1 || g2);

reg pmod_io_dout_r = 1'b0;
always @(posedge clk_fast)
    pmod_io_dout_r <= spi_io_dout;
assign pmod_io_dout = pmod_io_dout_r;

endmodule
