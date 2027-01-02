/*
    top.sv - Minimig on tang console 138k toplevel
*/ 

`define ENABLE_TG68K
`define ENABLE_AGA   // offer the AGA chipset in the menu
`define CPU_SLOW14   // run TG68K at 14MHz effective (A1200 speed) for timing closure
`define ENABLE_CACHE // MiSTer cpu cache between the cpu and the sdram (cached kickstart + fast ram)
`define CHIPRAM_CACHE 
`define ENABLE_RAM32 // Use 16MB of 32MB SDRAM for full 8MB Zorro-II Fast-RAM

/* we need two copies in case of 256k kickroms
     openFPGALoader --external-flash -o 0x600000 kick13.rom
     openFPGALoader --external-flash -o 0x640000 kick13.rom
   or a single copy of e.g. a 512k diag rom
     openFPGALoader --external-flash -o 0x600000 DiagROM
*/

// LED usage:
// RGB led1, CFG:  G = ready, R = power/sys_act, B = done
// RGB led2, VBUS: G = power, R = charge, B = stdby

// on som, done and ready

module top(
  input			clk, // 50 MHz in

  input			reset_n, // S2
  input			user_n, // S1
  input			key_som, // SOM button

  output [2:0]	leds,

  // spi flash interface
  output		mspi_cs,
  output		mspi_clk,
  inout			mspi_di,
  inout			mspi_hold,
  inout			mspi_wp,
  inout			mspi_do,

  // MiSTer SDRAM module
  output		O_sdram_clk,
  output		O_sdram_cs_n, // chip select
  output		O_sdram_cas_n, // columns address select
  output		O_sdram_ras_n, // row address select
  output		O_sdram_wen_n, // write enable
  inout [15:0]	IO_sdram_dq, // 16 bit bidirectional data bus
  output [12:0]	O_sdram_addr, // 13 bit multiplexed address bus
  output [1:0]	O_sdram_ba, // two banks
  output [1:0]	O_sdram_dqm, // 16/2

  // give explicit connections for pmod0 as it's being used for the
  // FPGA Companion and this allows for clock buffering. Clock glitches
  // were observed when using inouts for the companion
  input			pmod_companion_din,
  output		pmod_companion_dout,
  input			pmod_companion_clk,
  input			pmod_companion_ss,
  output		pmod_companion_intn,

  // PMOD1 closer to the HDMI
  inout [7:0]	pmod1,

  output		jtagseln,
  input			bl616_jtagsel,
  input			bl616_tx,
  output		uart_ext_tx,

  // interface to onboard BL616 µC
  input			spi_sclk, 
  input			spi_csn,
  output		spi_dir,
  input			spi_dat,
  output		spi_irqn,

  // SD card slot
  output		sd_clk,
  inout			sd_cmd, // MOSI
  inout [3:0]	sd_dat, // 0: MISO
           
  output		lcd_clk,
  output        lcd_en,
  output		lcd_hs,
  output		lcd_vs,
  output [7:0]	lcd_r, //lcd red
  output [7:0]	lcd_g, //lcd green
  output [7:0]	lcd_b, //lcd blue
  output		lcd_bl, //drive low to turn bl off

  // I2S DAC
  output		i2s_bclk,
  output		i2s_lrck,
  output		i2s_din,
  output		pa_en,
           
  // hdmi/tdms
  output		tmds_clk_n,
  output		tmds_clk_p,
  output [2:0]	tmds_d_n,
  output [2:0]	tmds_d_p
`ifdef SPR_USE_DDR3
  ,
  // onboard 1GB 32-bit DDR3 (only in nanomig_tc138k_ddr3.gprj)
  output [14:0] ddr_addr,
  output [2:0]  ddr_bank,
  output        ddr_cs,
  output        ddr_ras,
  output        ddr_cas,
  output        ddr_we,
  output        ddr_ck,
  output        ddr_ck_n,
  output        ddr_cke,
  output        ddr_odt,
  output        ddr_reset_n,
  output [3:0]  ddr_dm,
  inout  [31:0] ddr_dq,
  inout  [3:0]  ddr_dqs,
  inout  [3:0]  ddr_dqs_n
`endif
);

// pmod 1 is unused
assign pmod1 = 8'hzz;
      
// physcial dsub9 joystick & mouse port 1 is unused
wire [5:0] db9_joy = { 6'b000000 };

// physcial dsub9 joystick port 2 ís unused
wire [5:0] db9_joy2 = { 6'b000000 };
   
wire [1:0]	drv_leds;
wire		pwr_led; 

// ============================== clock generation ===========================

// current pll settings according to src/gowin_pll_parser.py

/*
  Input clock: 50 Mhz
  pf: 850.0 Mhz
  Output0:
    Freq: 141.66666666666666 Mhz
    Phase: 0.0°
  Output1:
    Freq: 85.0 Mhz
    Phase: 0.0°
  Output2:
    Freq: 85.0 Mhz
    Phase: 216.0°
  Output2:
    Freq: 85.0 Mhz
    Phase: 
*/

// 180° barely boots, crashes early
// 216° boots
// 252° boots, DiagROM reports some rom checksum errors

// Pixel clock if derived from 141 2/3 MHz
`define PIXEL_CLOCK 28333333

wire clk_pixel_x5;   
wire clk_85m;   
wire clk_85m_shifted;   
wire pll_lock;   
pll_142m pll_hdmi (
    .clkout0(clk_pixel_x5),
    .clkout1(clk_85m),
    .clkout2(clk_85m_shifted), // 270 deg (-90 deg) phase shifted (PE_COARSE=7, PE_FINE=4)
    .clkout3(), //mspi_clk),        // 180 deg phase shifted
    .init_clk(clk),
    .lock(pll_lock),
    .clkin(clk)
);

assign O_sdram_clk = clk_85m_shifted;

wire clk_pixel;
Gowin_CLKDIV clk_div_5 (
    .hclkin(clk_pixel_x5), // input hclkin
    .resetn(pll_lock),   // input resetn
    .clkout(clk_pixel)     // output clkout
);

wire	clk_28m = clk_pixel;
`ifdef SPR_USE_DDR3
// Phase 1b: Native 1280x720p @ 50/60 Hz PLL (371.875 MHz / 74.375 MHz) + Glitch-Free DCS Clock Mux
wire clk_720p_x5;
wire pll_720p_lock;
pll_720p u_pll_720p (
    .clkin   (clk),
    .init_clk(clk),
    .clkout0 (clk_720p_x5),
    .lock    (pll_720p_lock)
);

wire        ddr3_mode_en;
wire        ddr3_hz60;
wire [23:0] ddr3_rgb24;
wire [23:0] ddr3_fb_rgb24;
wire        ddr3_fb_underflow;
wire        ddr3_fb_en;
wire [1:0]  ddr3_fb_fmt;
wire [29:0] ddr3_fb_ptr;
wire [15:0] ddr3_fb_stride;
wire [23:0] ddr3_bg_rgb;
wire        ddr3_fb_pal_we;
wire [7:0]  ddr3_fb_pal_waddr;
wire [23:0] ddr3_fb_pal_wdata;
wire [10:0] hdmi_cx;
wire [9:0]  hdmi_cy;
wire        v720_vblank;
wire        v720_vbl_pulse;
wire        v720_line_swap;
wire [9:0]  v720_render_y;
wire        v720_read_en;
wire        v720_blank_n;
wire        sel_720p = ddr3_mode_en && pll_720p_lock;

wire clk_hdmi_x5;
DCS #(.DCS_MODE("RISING")) u_hdmi_dcs (
    .CLKOUT  (clk_hdmi_x5),
    .CLKIN0  (clk_pixel_x5),
    .CLKIN1  (clk_720p_x5),
    .CLKIN2  (1'b0),
    .CLKIN3  (1'b0),
    .CLKSEL  ({2'b00, sel_720p, !sel_720p}),
    .SELFORCE(1'b0)
);

// Single hardware-phase-locked CLKDIV (/5) directly on clk_hdmi_x5 (BANK3_HCLK0):
// guarantees exact OSER10 FCLK/PCLK phase lock at 371.875 MHz (720p) AND 141.667 MHz (576p)!
wire clk_hdmi_pix;
Gowin_CLKDIV clk_div_hdmi (
    .hclkin(clk_hdmi_x5),
    .resetn(pll_lock),
    .clkout(clk_hdmi_pix)
);

(* syn_preserve = 1 *) reg sel_720p_h1 = 1'b0;
reg sel_720p_h2 = 1'b0, sel_720p_h3 = 1'b0;
(* syn_preserve = 1 *) reg hz60_h1 = 1'b0;
reg hz60_h2 = 1'b0, hz60_h3 = 1'b0;
(* syn_preserve = 1 *) reg vreset_h1 = 1'b0;
reg vreset_h2 = 1'b0, vreset_h3 = 1'b0;
reg [5:0] hdmi_mode_rst_cnt = 6'd63;
reg hdmi_rst_r = 1'b1;
always @(posedge clk_hdmi_pix) begin
    if (!pll_lock) begin
        sel_720p_h1       <= 1'b0;
        sel_720p_h2       <= 1'b0;
        sel_720p_h3       <= 1'b0;
        hz60_h1           <= 1'b0;
        hz60_h2           <= 1'b0;
        hz60_h3           <= 1'b0;
        vreset_h1         <= 1'b0;
        vreset_h2         <= 1'b0;
        vreset_h3         <= 1'b0;
        hdmi_mode_rst_cnt <= 6'd63;
        hdmi_rst_r        <= 1'b1;
    end else begin
        sel_720p_h1 <= sel_720p;
        sel_720p_h2 <= sel_720p_h1;
        sel_720p_h3 <= sel_720p_h2;
        hz60_h1     <= ddr3_hz60;
        hz60_h2     <= hz60_h1;
        hz60_h3     <= hz60_h2;
        vreset_h1   <= vreset;
        vreset_h2   <= vreset_h1;
        vreset_h3   <= vreset_h2;
        if ((sel_720p_h2 != sel_720p_h3) || (hz60_h2 != hz60_h3)) begin
            hdmi_mode_rst_cnt <= 6'd63;
            hdmi_rst_r        <= 1'b1;
        end else if (hdmi_mode_rst_cnt != 6'd0) begin
            hdmi_mode_rst_cnt <= hdmi_mode_rst_cnt - 6'd1;
            hdmi_rst_r        <= 1'b1;
        end else begin
            hdmi_rst_r        <= !sel_720p_h2 && (vreset_h2 && !vreset_h3);
        end
    end
end
`endif
wire	clk7_en;   
wire	clk7n_en;   

// ========================== Startup control ===========================

// The startup control detects whether one of the user buttons (usually
// used for reset or OSD open/close) is pressed during core startup. 

   
// The MiSTle project makes extensive use of various components of the
// gowin FPGAs:
// 1) They use the FPGAs flash memory as program storage using runtime
   
// The gowin programmer is unable to write to a flash that is in dspi
// mode. With any of the two buttons pressed during powerup, the flash
// driver will thus be kept in reset forever, leaving the flash memory
// in regular SPI mode to make sure the programmer can access it.

wire spi_ext = 1'b0;       // Tang Console uses onboard BL616 only
reg boot_button_detected = 1'b1;
always @(posedge pll_lock)
  boot_button_detected <= !user_n || !reset_n;   

// led 2 is the green component of the CFG RGB led
// (controlled below by diagnostic blinker)
// enable JTAG if any button has been pressed during boot and also once
// the external FPGA Companion has been seen
wire	sys_jtagsel;
assign jtagseln = pll_lock && !sys_jtagsel;
assign uart_ext_tx = bl616_tx;   // from BL616 to PMOD

// control signals generated by the user via the OSD
wire 	   osd_reset;   
wire [1:0] osd_chipmem;         // 0=512k, 1=1M, 2=1.5M, 3=2M
wire [1:0] osd_slowmem;         // 0=None, 1=512k, 2=1M, 3=1.5M
wire [1:0] osd_fastmem;         // 0=None, 1=2M, 2=4M
wire [1:0] osd_floppy_drives;
wire       osd_floppy_wrprot;
wire       osd_floppy_turbo;
wire       osd_ide_enable;
wire [2:0] osd_chipset;         // 0=OCS-A500, 1=OCS-A1000, 2=ECS, 6=AGA
wire [1:0] osd_cpu;             // 0=68000, 1=68010, 3=68020
wire [2:0] osd_turbo;           // turbo config
wire       osd_video_mode;      // PAL (0=PAL, 1=NTSC)
wire [1:0] osd_video_screen;    // 0=normal, 1=overscan, 2=wide screen (jailbars)
wire [1:0] osd_video_filter;
wire [1:0] osd_video_scanlines;
wire       osd_joy_swap;        // 0=off, 1=on
wire [2:0] osd_volume;          // Mute=0, 1=25%, 2=50%, 3=75%, 4=100%
wire       osd_stereo_mix;      // 0=off, 1=on

wire       rom_done;

// generate a reset for some time after rom has been initialized
// synchronize osd_reset from sysctrl (clk_85m) into clk_28m
reg [1:0] osd_reset_sync = 2'b11;
always @(posedge clk_28m) begin
    if (!pll_lock)
        osd_reset_sync <= 2'b11;
    else
        osd_reset_sync <= { osd_reset_sync[0], osd_reset };
end

reg [15:0] reset_cnt;
always @(posedge clk_28m) begin
    if(!pll_lock || !rom_done || osd_reset_sync[1] || kbd_reset)
        reset_cnt <= 16'hffff;
    else if(reset_cnt != 0)
        reset_cnt <= reset_cnt - 16'd1;
end

// this is the reset that goes into the nanomig itself
wire cpu_reset = |reset_cnt;
wire sdram_ready;

// -------------------------- FPGA Companion MCU interface -----------------------

// map output data onto both spi outputs
wire spi_io_dout;
wire pmod_io_dout;
wire spi_intn;

// intn and dout are outputs driven by the FPGA to the MCU
// din, ss and clk are inputs coming from the MCU
assign spi_dir = spi_io_dout;
assign spi_irqn = spi_intn;

assign pmod_companion_dout = pmod_io_dout;
assign pmod_companion_intn = spi_intn;
   
// On Tang Console, the onboard BL616 is always used
// (PMOD companion port is unconnected and must not override)

// filter companion SPI clock
wire [15:0] pmod_companion_clk_D = { pmod_companion_clk_D[14:0], pmod_companion_clk } /* synthesis syn_keep=1 */ /* synthesis syn_dont_touch=1 */;
wire pmod_companion_clk_F = ( pmod_companion_clk && pmod_companion_clk_D != 16'h0000) ||
	                        (!pmod_companion_clk && pmod_companion_clk_D == 16'hffff);

// switch between internal SPI connected to the on-board bl616
// or to the external one possibly connected to a FPGA Companion
wire spi_io_din = spi_dat;
wire spi_io_ss = spi_csn;
wire spi_io_clk = spi_sclk;

// interface to FPGA Companion
wire       mcu_sys_strobe;        // mcu message byte valid for sysctrl (clk_85m domain)
wire       mcu_start_fast;        // first byte of MCU message (clk_85m domain)
wire [7:0] mcu_data_out_fast;     // MCU byte (clk_85m domain)
wire       mcu_hid_strobe;        // -"- hid (clk_28m domain)
wire       mcu_osd_strobe;        // -"- osd (clk_28m domain)
wire       mcu_sdc_strobe;        // -"- sdc (clk_28m domain)
wire       mcu_start;             // first byte of MCU message (clk_28m domain)

wire [7:0] mcu_data_out;  

wire [7:0] sys_data_out;  
wire [7:0] hid_data_out;  
wire [7:0] osd_data_out = 8'h55;  // OSD actually has no data output
wire [7:0] sdc_data_out;
wire [1:0] sdc_preview;
wire [15:0] sdc_status;
   
mcu_spi_sync #(.SDC_LOOKAHEAD(1)) mcu (
     .sdc_preview(sdc_preview),
     .sdc_status(sdc_status),
	 .clk(clk_28m),
	 .clk_fast(clk_85m),
	 .reset(!pll_lock),

	 // SPI interface to FPGA Companion
     .spi_io_ss(spi_io_ss),
     .spi_io_clk(spi_io_clk),
     .spi_io_din(spi_io_din),
     .spi_io_dout(spi_io_dout),
     .pmod_io_dout(pmod_io_dout),

	 // fast clk_85m interface for sysctrl (passes 12/12 full 932-byte XML reads @ 16 MHz zero-gap SPI)
     .mcu_sys_strobe(mcu_sys_strobe),
     .mcu_start_fast(mcu_start_fast),
     .mcu_dout_fast(mcu_data_out_fast),

	 // byte wide data in/out to the clk_28m submodules
     .mcu_hid_strobe(mcu_hid_strobe),
     .mcu_osd_strobe(mcu_osd_strobe),
     .mcu_sdc_strobe(mcu_sdc_strobe),
     .mcu_start(mcu_start),
     .mcu_dout(mcu_data_out),
     .mcu_sys_din(sys_data_out),
     .mcu_hid_din(hid_data_out),
     .mcu_osd_din(osd_data_out),
     .mcu_sdc_din(sdc_data_out)
);

// decode SPI/MCU data received for human input devices (HID) and
// convert into Amiga compatible mouse and keyboard signals.
// Proper 2-FF toggle synchronizer + local edge detector (s1 -> s2 -> s3) from clk_85m to clk_28m:
// int_ack_s1 only feeds int_ack_s2; functional edge detection uses int_ack_s2 ^ int_ack_s3.
wire [7:0] int_ack_fast;
reg  [7:0] int_ack_tgl_85 = 8'd0;
always @(posedge clk_85m) begin
    if (!pll_lock)
        int_ack_tgl_85 <= 8'd0;
    else
        int_ack_tgl_85 <= int_ack_tgl_85 ^ int_ack_fast;
end
(* syn_preserve = 1 *) reg [7:0] int_ack_s1 = 8'd0;
(* syn_preserve = 1 *) reg [7:0] int_ack_s2 = 8'd0;
reg [7:0] int_ack_s3 = 8'd0;
always @(posedge clk_28m) begin
    if (!pll_lock) begin
        int_ack_s1 <= 8'd0;
        int_ack_s2 <= 8'd0;
        int_ack_s3 <= 8'd0;
    end else begin
        int_ack_s1 <= int_ack_tgl_85;
        int_ack_s2 <= int_ack_s1;
        int_ack_s3 <= int_ack_s2;
    end
end
wire [7:0] int_ack = int_ack_s2 ^ int_ack_s3;
wire hid_int;
wire hid_iack = int_ack[1];
wire sdc_iack = int_ack[3];
wire sdc_int;
wire [7:0] hid_joy0;
wire [7:0] hid_joy1;
   
// signals to wire the floppy controller to the sd card
wire [7:0]  sd_rd;
wire [7:0]  sd_wr;
wire [7:0]  sd_rd_data;
wire [7:0]  sd_wr_data;
wire [31:0] sd_sector;  
wire [8:0]  sd_byte_index;
wire        sd_rd_byte_strobe;
wire        sd_busy, sd_done;
wire [63:0] sd_img_size;
wire [7:0]  sd_img_mounted;
reg         sd_ready;
   
sd_card #(
    .CLK_DIV(3'd0)                   // for 28 Mhz clock
) sd_card (
    .rstn(pll_lock),                 // rstn active-low, 1:working, 0:reset
    .clk(clk_28m),                   // clock
  
    // SD card signals
    .sdclk(sd_clk),
    .sdcmd(sd_cmd),
    .sddat(sd_dat),

    // mcu interface
    .data_strobe(mcu_sdc_strobe),
    .data_start(mcu_start),
    .data_in(mcu_data_out),
    .data_out(sdc_data_out),
    .spi_preview(sdc_preview),
    .spi_status(sdc_status),

    // output file/image information. Image size is e.g. used by fdc to 
    // translate between sector/track/side and lba sector
    .image_mounted(sd_img_mounted),
    .image_size(sd_img_size),           // length of image file

    // interrupt to signal communication request
    .irq(sdc_int),
    .iack(sdc_iack),

    // user read sector command interface (sync with clk32)
    .rstart(sd_rd), 
    .wstart(sd_wr), 
    .rsector(sd_sector),
    .rbusy(sd_busy),
    .rdone(sd_done),

    // sector data output interface (sync with clk32)
    .inbyte(sd_wr_data),
    .outen(sd_rd_byte_strobe), // when outen=1, a byte of sector content is read out from outbyte
    .outaddr(sd_byte_index),   // outaddr from 0 to 511, because the sector size is 512
    .outbyte(sd_rd_data)       // a byte of sector content
);

// keyboard and mouse interface to Minimig
wire [2:0] mouse_buttons; // mouse buttons
wire	   kbd_mouse_level;  
wire [1:0] kbd_mouse_type;  
wire [7:0] kbd_mouse_data;  
wire       kbd_reset;      // keyboard reset (Ctrl+LAmiga+RAmiga)

wire keyboard_ack;

hid hid (
        .clk(clk_28m),
        .reset(!pll_lock),

         // interface to receive user data from MCU (mouse, kbd, ...)
        .data_in_strobe(mcu_hid_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),
        .data_out(hid_data_out),

        // input local db9 port events to be sent to MCU. Changes also trigger
        // an interrupt, so the MCU doesn't have to poll for joystick events
        .db9_port( db9_joy ),
        .irq( hid_int ),
        .iack( hid_iack ),

        // keyboard & mouse
        .mouse_buttons(mouse_buttons), // mouse buttons
        .kbd_mouse_level(kbd_mouse_level),
        .kbd_mouse_type(kbd_mouse_type),
        .kbd_mouse_data(kbd_mouse_data),
        .keyboard_ack(keyboard_ack),
        .vsync_n(vs_n),

        .kbd_reset(kbd_reset),
        .joystick0(hid_joy0),
        .joystick1(hid_joy1)
);

sysctrl #(
`ifdef ENABLE_AGA
    .AGA(1),
`else
    .AGA(0),
`endif
    .RESET_TIMEOUT(28'd252_000_000) // ~2.94 s at clk_85m (85.59 MHz)
) sysctrl (
        .clk(clk_85m),
        .reset(!pll_lock),

         // interface to send and receive generic system control
        .data_in_strobe(mcu_sys_strobe),
        .data_in_start(mcu_start_fast),
        .data_in(mcu_data_out_fast),
        .data_out(sys_data_out),

        // values controlled by the OSD
		.system_reset(osd_reset),
		.system_floppy_drives(osd_floppy_drives),
		.system_floppy_turbo(osd_floppy_turbo),
		.system_floppy_wrprot(osd_floppy_wrprot),
		.system_ide_enable(osd_ide_enable),
	    .system_chipset(osd_chipset),
	    .system_cpu(osd_cpu),
	    .system_turbo(osd_turbo),
		.system_video_mode(osd_video_mode),
		.system_video_screen(osd_video_screen),
		.system_video_filter(osd_video_filter),
		.system_video_scanlines(osd_video_scanlines),
		.system_chipmem(osd_chipmem),
		.system_slowmem(osd_slowmem),
		.system_fastmem(osd_fastmem),
        .system_joy_swap(osd_joy_swap),
        .system_volume(osd_volume),
        .system_stereo_mix(osd_stereo_mix),
				 
        .int_out_n(spi_intn),
        .int_in( { 4'b0000, sdc_int, 1'b0, hid_int, 1'b0 }),
        .int_ack( int_ack_fast ),

        .buttons( { !user_n, !reset_n } ),
        .leds(),
		.jtagsel(sys_jtagsel),
        .color()
);
   
// digital video from Minimig (4 bits per color)
wire hs_n, vs_n;
wire [3:0] red;
wire [3:0] green;
wire [3:0] blue;
   
wire [5:0] video_red;
wire [5:0] video_green;
wire [5:0] video_blue;   

`ifdef SPR_USE_DDR3
wire osd_active;
wire hdmi_hsync, hdmi_vsync;

// Phase-safe 4-entry CDC FIFO for 576p50 Amiga RGB (clk_28m -> clk_hdmi_pix):
// clk_div_5 and clk_div_hdmi both divide clk_pixel_x5 by 5 (0 ppm drift, arbitrary static phase).
// Re-centering rd_ptr to the 2-FF Gray-synced wr_ptr on hdmi_rst_r (VSYNC / mode-switch)
// guarantees a permanent ~2-cycle (~70 ns) setup/hold window with zero metastable pixel jitter!
reg [11:0] rgb576_fifo [0:3];
reg [1:0]  rgb576_wr_ptr  = 2'd0;
reg [1:0]  rgb576_wr_gray = 2'b00;
wire [1:0] rgb576_wr_next = rgb576_wr_ptr + 2'd1;
always @(posedge clk_28m) begin
    if (!pll_lock) begin
        rgb576_wr_ptr  <= 2'd0;
        rgb576_wr_gray <= 2'b00;
    end else begin
        rgb576_fifo[rgb576_wr_ptr] <= {red, green, blue};
        rgb576_wr_ptr  <= rgb576_wr_next;
        rgb576_wr_gray <= { rgb576_wr_next[1], rgb576_wr_next[1] ^ rgb576_wr_next[0] };
    end
end

(* syn_preserve = 1 *) reg [1:0] rgb576_wr_g1 = 2'b00;
reg [1:0]  rgb576_wr_g2  = 2'b00;
reg [1:0]  rgb576_rd_ptr = 2'd0;
reg [11:0] rgb576_sync   = 12'h000;
wire [1:0] rgb576_wr_bin_h = { rgb576_wr_g2[1], rgb576_wr_g2[1] ^ rgb576_wr_g2[0] };
always @(posedge clk_hdmi_pix) begin
    rgb576_wr_g1 <= rgb576_wr_gray;
    rgb576_wr_g2 <= rgb576_wr_g1;
    if (hdmi_rst_r)
        rgb576_rd_ptr <= rgb576_wr_bin_h;
    else
        rgb576_rd_ptr <= rgb576_rd_ptr + 2'd1;
    rgb576_sync <= rgb576_fifo[rgb576_rd_ptr];
end
wire [3:0] red_h   = rgb576_sync[11:8];
wire [3:0] green_h = rgb576_sync[7:4];
wire [3:0] blue_h  = rgb576_sync[3:0];
`endif

osd_u8g2 osd_u8g2 (
        .clk(clk_28m),
`ifdef SPR_USE_DDR3
        .clk_vid(clk_hdmi_pix),
        .osd_active(osd_active),
`endif
        .reset(!pll_lock),

        .data_in_strobe(mcu_osd_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),

`ifdef SPR_USE_DDR3
        .hs(sel_720p_h2 ? !hdmi_hsync : hs_n),
        .vs(sel_720p_h2 ? !hdmi_vsync : vs_n),

        .r_in(sel_720p_h2 ? ddr3_rgb24[23:18] : {red_h,   red_h[3:2]}),
        .g_in(sel_720p_h2 ? ddr3_rgb24[15:10] : {green_h, green_h[3:2]}),
        .b_in(sel_720p_h2 ? ddr3_rgb24[7:2]   : {blue_h,  blue_h[3:2]}),
`else
        .hs(hs_n),
        .vs(vs_n),

        .r_in({red,   red[3:2]}),
        .g_in({green, green[3:2]}),
        .b_in({blue,  blue[3:2]}),
`endif

        .r_out(video_red),
        .g_out(video_green),
        .b_out(video_blue)
);   

// map to internal lcd
assign lcd_r = {video_red, 2'b00};
assign lcd_g = {video_green, 2'b00};
assign lcd_b = {video_blue, 2'b00};
   
/* ---------------------- Minimig chipset ----------------------- */

// two 15 bit audio channels
wire [14:0] audio_left;
wire [14:0] audio_right;   

// map first HID/USB joystick into second amiga joystick port
// wire in db9 joystick
wire [7:0] physical_port_1 = { 
               hid_joy0[7], 
               hid_joy0[6], 
              (hid_joy0[5] | db9_joy[5]), 
              (hid_joy0[4] | db9_joy[4]),
              (hid_joy0[3] | db9_joy[3]), 
              (hid_joy0[2] | db9_joy[2]),
              (hid_joy0[1] | db9_joy[1]),
              (hid_joy0[0] | db9_joy[0]) };   

            // map second HID/USB joystick into second amiga joystick port
            // wire in db9 joystick
wire [7:0] physical_port_2 = { 
               hid_joy1[7], 
               hid_joy1[6], 
              (hid_joy1[5] | db9_joy2[5]),
              (hid_joy1[4] | db9_joy2[4]),
              (hid_joy1[3] | db9_joy2[3]), 
              (hid_joy1[2] | db9_joy2[2]),
              (hid_joy1[1] | db9_joy2[1]),
              (hid_joy1[0] | db9_joy2[0]) }; 
              
wire [7:0] joystick0;
wire [7:0] joystick1;

// Swap Joysticks 

assign joystick0 = osd_joy_swap ? physical_port_1 : physical_port_2;
assign joystick1 = osd_joy_swap ? physical_port_2 : physical_port_1;

wire [23:1] cpu_a;
wire cpu_as_n, cpu_lds_n, cpu_uds_n;
wire cpu_rw, cpu_dtack_n;
wire [2:0] ipl_n;
wire [15:0] cpu_din, cpu_dout;       

// Minimig ram/rom interface
wire [23:1] ram_a;
wire [15:0] ram_din;
wire [15:0] ram_dout;
wire 	    ram_we_n;
wire [1:0]  ram_be;
wire 	    ram_oe_n;
wire		ram_refresh;   
   
wire fastram_sel;
wire [23:1] fastram_addr;
wire fastram_lds;
wire fastram_uds;
wire [15:0] fastram_dout;
wire [15:0] fastram_din;
wire [1:0] fastram_be = {fastram_uds,fastram_lds};
wire fastram_wr;
wire fastram_ready;

wire [15:0] sdram_dout;
wire [47:0] chip48;
wire [47:0] fastram_dout48;

// Sprite-Engine: eigener Speicher-Master (Avalon-MM, 64 Bit, Burst 4).
// Der Adapter unten uebersetzt ihn auf den 16-Bit-SDRAM-Anschluss p2.
wire [31:0] spr_mem_address;
wire [3:0]  spr_mem_burstcount;
wire        spr_mem_read;
wire [63:0] spr_mem_readdata;
wire        spr_mem_readdatavalid;
wire        spr_mem_waitrequest;
wire        audio_dma_req;
wire [31:0] audio_dma_addr;
reg         audio_dma_ack = 1'b0;
reg  [15:0] audio_dma_data = 16'd0;
wire        diag_cpu_rst_n;
wire        diag_cpu_rd_ack;
wire [2:0]  diag_bus_stage;
wire [127:0] diag_snap;
wire [63:0]  diag_snap_ext;

// Einziger physischer p2-Anschluss, vom Arbiter verwaltet
wire [22:0] p2_addr;
wire [1:0]  p2_ds;
wire        p2_cs;
wire        p2_we;
wire [15:0] p2_dout;
wire [47:0] p2_dout48;
wire        p2_ack;

// Engine-Seite des Arbiters
wire [22:0] spr_sd_addr;
wire        spr_sd_cs;
wire [15:0] spr_sd_dout;
wire [47:0] spr_sd_dout48;
wire        spr_sd_ack;

assign ram_din = sdram_dout;

// pack config values into minimig config (Tang Console 138K AGA: locked, cannot be overwritten by OSD/amiga.ini)
(* syn_keep = 1 *) wire osd_cfg_keep = ^{ osd_chipset, osd_cpu, osd_turbo, osd_slowmem, osd_chipmem, osd_fastmem };
wire [5:0] chipset_config = { 1'b0, 3'd6, osd_video_mode, 1'b0 }; // AGA locked
wire [1:0] cpu_config     = 2'b11;                                // 68020 locked
wire [2:0] turbo_config   = 3'b111;                               // Turbo Both + TurboData locked
wire [7:0] memory_config  = { 4'b0_000, 2'd0, 2'd3 };             // 0 Slow + 2MB Chip locked
wire [2:0] fastram_config = { 1'b0, 2'd3 };                       // 8MB Fast locked (ENABLE_RAM32)
wire [3:0] floppy_config  = { osd_floppy_drives, osd_floppy_wrprot, osd_floppy_turbo };
wire [3:0] video_config   = { osd_video_filter, osd_video_scanlines };
wire [5:0] ide_config     = { 5'b10000, osd_ide_enable };
   
`ifdef SPR_USE_DDR3
wire ddr3_ui_clk_out;
wire ddr3_wr_req;
wire [29:0] ddr3_wr_byte_addr;
wire [63:0] ddr3_wr_data;
wire ddr3_wr_busy;
wire ddr3_wr_done_pulse;
wire ddr3_pll_lock;
wire ddr3_init_calib_complete;
`endif

nanomig nanomig
(
 .clk_sys(clk_28m),
`ifdef SPR_USE_DDR3
 .clk_spr_render(clk_85m), // Keep synchronous clk_85m (100MHz ui_clk hit Gowin PR0004 PRIMARY clock overlap)
`else
 .clk_spr_render(clk_85m),
`endif
 .reset(cpu_reset),
 .por(!pll_lock),

 .clk7_en(clk7_en),
 .clk7n_en(clk7n_en),

 .pwr_led(pwr_led),
 .fdd_led(drv_leds[0]),
 .hdd_led(drv_leds[1]),
 
 .memory_config(memory_config),
 .fastram_config(fastram_config),
 .cpu_config(cpu_config),
 .turbo_config(turbo_config),
 .chipset_config(chipset_config),
 .floppy_config(floppy_config),
 .video_config(video_config),
 .ide_config(ide_config),

 // video
 .hs(hs_n), // horizontal sync
 .vs(vs_n), // vertical sync
 .r(red),
 .g(green),
 .b(blue),

 .audio_left(audio_left),
 .audio_right(audio_right),

 // uart interface 
 .uart_rx(1'b0),
 .uart_tx(),
 
 // keyboard & mouse				 
 .mouse_buttons(mouse_buttons), // mouse buttons
 .kbd_mouse_level(kbd_mouse_level),  
 .kbd_mouse_type(kbd_mouse_type),  
 .kbd_mouse_data(kbd_mouse_data),
 .keyboard_ack(keyboard_ack),
 .joystick0(joystick0),
 .joystick1(joystick1),
				 
 // sd card interface for floppy disk and hdd emulation
 .sdc_img_size(sd_img_size),
 .sdc_img_mounted(sd_img_mounted), 
 .sdc_rd(sd_rd),
 .sdc_wr(sd_wr),
 .sdc_sector(sd_sector),
 .sdc_busy(sd_busy),
 .sdc_done(sd_done), 
 .sdc_byte_in_strobe(sd_rd_byte_strobe),
 .sdc_byte_addr(sd_byte_index),
 .sdc_byte_in_data(sd_rd_data),
 .sdc_byte_out_data(sd_wr_data),
 
 // (s)ram interface
 .ram_data(ram_dout),       // sram data bus
 .ram_address(ram_a),       // sram address bus
 .ramdata_in(ram_din),      // sram data bus in
 ._ram_bhe(ram_be[1]),      // sram upper byte select
 ._ram_ble(ram_be[0]),      // sram lower byte select
 ._ram_we(ram_we_n),        // sram write enable
 ._ram_oe(ram_oe_n),        // sram output enable
`ifdef ENABLE_AGA
 .chip48(chip48),
`else
 .chip48(48'd0),
`endif
 .refresh(ram_refresh),

 .fastram_sel(fastram_sel),
 .fastram_addr(fastram_addr),
 .fastram_lds(fastram_lds),
 .fastram_uds(fastram_uds),
 .fastram_dout(fastram_dout),
`ifdef ENABLE_CACHE
 .fastram_dout48(fastram_dout48),
`else
 .fastram_dout48(48'b0),
`endif
 .fastram_din(fastram_din),
 .fastram_wr(fastram_wr),
 .fastram_ready(fastram_ready),

 // Sprite-Engine: Speicher-Master zum Adapter
 .spr_mem_address(spr_mem_address),
 .spr_mem_burstcount(spr_mem_burstcount),
 .spr_mem_read(spr_mem_read),
 .spr_mem_readdata(spr_mem_readdata),
 .spr_mem_readdatavalid(spr_mem_readdatavalid),
 .spr_mem_waitrequest(spr_mem_waitrequest),
`ifdef SPR_USE_DDR3
 .spr_ext_wr_cap(1'b1),
 .spr_ext_wr_busy(ddr3_wr_busy),
 .spr_ext_wr_done_pulse(ddr3_wr_done_pulse),
 .spr_ext_wr_pll_lock(ddr3_pll_lock),
 .spr_ext_wr_calib(ddr3_init_calib_complete),
 .spr_ext_wr_req(ddr3_wr_req),
 .spr_ext_wr_byte_addr(ddr3_wr_byte_addr),
 .spr_ext_wr_data(ddr3_wr_data),
 .clk_720p_vid(clk_hdmi_pix),
 .v720_vblank(v720_vblank),
 .v720_vbl_pulse(v720_vbl_pulse),
 .v720_line_swap(v720_line_swap),
 .v720_render_y(v720_render_y),
 .v720_cur_line(hdmi_cy),
 .v720_read_en(v720_read_en),
 .v720_blank_n(v720_blank_n),
 .ddr3_mode_en_out(ddr3_mode_en),
 .ddr3_hz60_out(ddr3_hz60),
 .ddr3_rgb24_out(ddr3_rgb24),
 .fb_rgb24_in(ddr3_fb_rgb24),
 .fb_underflow_in(ddr3_fb_underflow),
 .ddr3_fb_en_out(ddr3_fb_en),
 .ddr3_fb_fmt_out(ddr3_fb_fmt),
 .ddr3_fb_ptr_out(ddr3_fb_ptr),
 .ddr3_fb_stride_out(ddr3_fb_stride),
 .ddr3_bg_rgb_out(ddr3_bg_rgb),
 .fb_pal_we_out(ddr3_fb_pal_we),
 .fb_pal_waddr_out(ddr3_fb_pal_waddr),
 .fb_pal_wdata_out(ddr3_fb_pal_wdata),
`endif

 .audio_dma_req(audio_dma_req),
 .audio_dma_addr(audio_dma_addr),
 .audio_dma_ack(audio_dma_ack),
 .audio_dma_data(audio_dma_data),

 .diag_cpu_rst_n(diag_cpu_rst_n),
 .diag_cpu_rd_ack(diag_cpu_rd_ack),
 .diag_bus_stage(diag_bus_stage),
 .diag_snap(diag_snap),
 .diag_snap_ext(diag_snap_ext)
);

wire           flash_ready;  
wire           mem_ready = sdram_ready && flash_ready && pll_lock;  
   
reg            start_rom_copy;
reg            mem_ready_D;

// geneate a start_rom_copy signal once flash and SDRAM are initialized
always @(posedge clk_28m or negedge pll_lock) begin
 if(!pll_lock) begin
      start_rom_copy <= 1'b0;
      mem_ready_D <= 1'b0;
         
   end else begin
      mem_ready_D <= mem_ready;  
      start_rom_copy <= 1'b0;         

      if(mem_ready && !mem_ready_D)
          start_rom_copy <= 1'b1;     
   end
end

/* -------------- state machine copying data from flash to sdram ---------------- */
reg [22:0]  flash_addr;  
wire [15:0] flash_dout;
reg [15:0]  flash_doutD;
reg		    flash_cs;  
reg [21:0]  word_count;
wire        flash_data_strobe;
wire        flash_busy;   

reg [21:0]  flash_ram_addr;   
reg         flash_ram_cs;
reg         flash_ram_we;
reg         flash_ram_sync;
reg         flash_p2_cs;
reg         verify_ack_prev;
reg         flash_busy_s1;
reg         flash_busy_s2;
reg         flash_busy_seen;
reg [63:0]  diag_flash_64;
reg [63:0]  diag_sdram_64;
reg [15:0]  write_din_lat;
reg [1:0]   write_crc_cnt;
reg         write_crc_done;
reg [21:0]  diag_write_cnt;
reg         diag_bad_wr_cnt;
reg [3:0]   loader_sync_cnt;
reg [63:0]  verify_shift;
reg [3:0]   verify_crc_cnt;
reg [21:0]  verify_addr;
reg         verify_phase;
reg [5:0]   flash_cnt;  
reg [6:0]   ram_cnt;
reg [2:0]   fsm_state;
reg         rom_done_reg;

function automatic [63:0] crc64_byte(input [63:0] crc_in, input [7:0] d);
    reg [63:0] c;
    integer i;
    begin
        c = crc_in ^ {d, 56'd0};
        for (i = 0; i < 8; i = i + 1)
            c = c[63] ? ({c[62:0], 1'b0} ^ 64'h42F0E1EBA9EA3693) : {c[62:0], 1'b0};
        crc64_byte = c;
    end
endfunction

assign rom_done = rom_done_reg;

localparam FSM_INIT       = 3'd0;
localparam FSM_READ_FLASH = 3'd1;
localparam FSM_WAIT_FLASH = 3'd2;
localparam FSM_WRITE_RAM  = 3'd3;
localparam FSM_NEXT_WORD  = 3'd4;
localparam FSM_DONE       = 3'd5;
localparam FSM_VERIFY_RAM = 3'd6;
localparam FSM_VERIFY_P1  = 3'd7;

always @(posedge clk_85m) begin
    if (!mem_ready) begin
        flash_addr      <= 23'h300000;          // 6MB byte-address = 0x600000
        flash_ram_addr  <= { 4'hf, 18'h0 };     // 512k SDRAM segment 15
        word_count      <= 22'd262144;          // FULL 512 KiB Kickstart ROM copy with periodic refresh during flash wait
        flash_cs        <= 1'b0;
        flash_ram_cs    <= 1'b0;
        flash_ram_we    <= 1'b0;
        flash_ram_sync  <= 1'b0;
        flash_p2_cs     <= 1'b0;
        verify_ack_prev <= 1'b0;
        flash_busy_s1   <= 1'b0;
        flash_busy_s2   <= 1'b0;
        flash_busy_seen <= 1'b0;
        diag_flash_64   <= 64'd0;
        diag_sdram_64   <= 64'd0;
        write_din_lat   <= 16'd0;
        write_crc_cnt   <= 2'd0;
        write_crc_done  <= 1'b0;
        diag_write_cnt  <= 22'd0;
        diag_bad_wr_cnt <= 1'b0;
        loader_sync_cnt <= 4'd0;
        verify_shift    <= 64'd0;
        verify_crc_cnt  <= 4'd0;
        verify_addr     <= 22'h3C0000;
        verify_phase    <= 1'b0;
        flash_cnt       <= 6'd0;
        ram_cnt         <= 7'd0;
        rom_done_reg    <= 1'b0;
        fsm_state       <= FSM_INIT;
    end else begin
        flash_busy_s1   <= flash_busy;
        flash_busy_s2   <= flash_busy_s1;
        loader_sync_cnt <= (loader_sync_cnt == 4'd11) ? 4'd0 : (loader_sync_cnt + 4'd1);
        flash_ram_sync  <= (fsm_state != FSM_DONE) && (loader_sync_cnt >= 4'd9);

        case (fsm_state)
            FSM_INIT: begin
                flash_cs        <= 1'b1;
                flash_busy_seen <= 1'b0;
                ram_cnt         <= 7'd0;
                fsm_state       <= FSM_WAIT_FLASH;
            end

            FSM_READ_FLASH: begin
                flash_cs        <= 1'b1;
                flash_busy_seen <= 1'b0;
                ram_cnt         <= 7'd0;
                fsm_state       <= FSM_WAIT_FLASH;
            end

            FSM_WAIT_FLASH: begin
                // Continuous 7.09 MHz loader_sync_cnt keeps SDRAM refreshed (>8192/64ms)
                ram_cnt <= ram_cnt + 7'd1;

                if (flash_busy_s2) begin
                    flash_cs        <= 1'b0;
                    flash_busy_seen <= 1'b1;
                end

                if (flash_busy_seen && !flash_busy_s2) begin
                    flash_cs       <= 1'b0;
                    flash_doutD    <= flash_dout;
                    write_crc_cnt  <= 2'd2;
                    write_crc_done <= 1'b0;
                    ram_cnt        <= 7'd0;
                    fsm_state      <= FSM_WRITE_RAM;
                end
            end

            FSM_WRITE_RAM: begin
                ram_cnt <= ram_cnt + 7'd1;
                // Accumulate true Flash-read CRC-64 over every 16-bit word (big-endian byte order)
                if (write_crc_cnt == 2'd2) begin
                    diag_flash_64 <= crc64_byte(diag_flash_64, flash_doutD[15:8]);
                    write_crc_cnt <= 2'd1;
                end else if (write_crc_cnt == 2'd1) begin
                    diag_flash_64 <= crc64_byte(diag_flash_64, flash_doutD[7:0]);
                    write_crc_cnt <= 2'd0;
                end
                // Hold flash_ram_cs/we until actual CMD_WRITE executes (even if PORT_REFRESH preempts one 12-cycle slot)
                if (!write_crc_done && !diag_cmd_write) begin
                    flash_ram_cs <= 1'b1;
                    flash_ram_we <= 1'b1;
                end
                if (diag_cmd_write) begin
                    flash_ram_cs   <= 1'b0;
                    flash_ram_we   <= 1'b0;
                    write_crc_done <= 1'b1;
                    diag_write_cnt <= diag_write_cnt + 22'd1;
                end
                if (write_crc_done && !diag_cmd_write && write_crc_cnt == 2'd0) begin
                    flash_ram_addr <= flash_ram_addr + 22'd1;
                    fsm_state      <= FSM_NEXT_WORD;
                end else if (ram_cnt == 7'd127) begin
                    flash_ram_cs   <= 1'b0;
                    flash_ram_we   <= 1'b0;
                    flash_ram_addr <= flash_ram_addr + 22'd1;
                    fsm_state      <= FSM_NEXT_WORD;
                end
            end

            FSM_NEXT_WORD: begin
                flash_addr <= flash_addr + 23'd1;

                if (word_count <= 22'd1) begin
                    diag_bad_wr_cnt <= (diag_write_cnt != 22'd262144);
                    word_count      <= 22'd0;
                    ram_cnt         <= 7'd0;
                    verify_addr     <= 22'h3C0000;
                    verify_phase    <= 1'b1;
                    flash_ram_cs    <= 1'b0;
                    flash_ram_we    <= 1'b0;
                    flash_p2_cs     <= 1'b0;
                    flash_ram_sync  <= 1'b0;
                    verify_ack_prev <= p2_ack;
                    fsm_state       <= FSM_VERIFY_RAM;
                end else begin
                    word_count   <= word_count - 22'd1;
                    fsm_state    <= FSM_READ_FLASH;
                end
            end

            FSM_VERIFY_RAM: begin
                if (verify_crc_cnt != 4'd0) begin
                    diag_sdram_64  <= crc64_byte(diag_sdram_64, verify_shift[63:56]);
                    verify_shift   <= {verify_shift[55:0], 8'd0};
                    verify_crc_cnt <= verify_crc_cnt - 4'd1;
                    if (verify_crc_cnt == 4'd1) begin
                        if (verify_addr == 22'h3FFFFC) begin
                            rom_done_reg <= 1'b1;
                            fsm_state    <= FSM_DONE;
                        end else begin
                            verify_addr     <= verify_addr + 22'd4;
                            ram_cnt         <= 7'd0;
                            verify_ack_prev <= p2_ack;
                        end
                    end
                end else begin
                    ram_cnt <= ram_cnt + 7'd1;
                    if (ram_cnt == 7'd4) flash_p2_cs <= 1'b1;

                    if (ram_cnt >= 7'd20 && (p2_ack != verify_ack_prev)) begin
                        verify_shift   <= {p2_dout, p2_dout48};
                        verify_crc_cnt <= 4'd8;
                        flash_p2_cs    <= 1'b0;
                    end else if (ram_cnt == 7'd127) begin
                        diag_sdram_64 <= 64'hDEAD_BEEF_DEAD_BEEF;
                        flash_p2_cs   <= 1'b0;
                        rom_done_reg  <= 1'b1;
                        fsm_state     <= FSM_DONE;
                    end
                end
            end

            FSM_DONE: begin
                rom_done_reg    <= 1'b1;
                flash_cs        <= 1'b0;
                flash_ram_cs    <= 1'b0;
                flash_ram_sync  <= 1'b0;
                flash_p2_cs     <= 1'b0;
            end

            default: fsm_state <= FSM_INIT;
        endcase
    end
end

// ----------------------------- SDRAM ---------------------------------

// there's a total of 16 sdram segments of 512kBytes. The last
// one is being used to store the kick rom

// run a counter at 28Mhz synchonous to the 7Mhz bus cycle
reg	    [1:0] cyc;   
always @(posedge clk_28m)
  if(clk7_en) cyc <= 2'd0;
  else        cyc <= cyc + 2'd1;

wire        sdram_access  = (!ram_oe_n || !ram_we_n);  
wire	    sdram_rw      = !ram_we_n;
   
wire		sdram_cs      = rom_done ? sdram_access : flash_ram_cs;

wire        sdram_sync    = rom_done ? clk7_en      : flash_ram_sync;
   
wire		sdram_refresh = rom_done ? ram_refresh  : 1'b0;
   
wire [21:0] sdram_addr    = rom_done ? ram_a[22:1]  : flash_ram_addr;
wire [15:0] sdram_din     = rom_done ? ram_dout     : flash_doutD;
wire [1:0]  sdram_be      = rom_done ? ram_be       : 2'b00;
wire        minimig_is_accessing_rom = (ram_a[22:19] == 4'b1111);
wire		sdram_we      = rom_done ? (sdram_rw && !minimig_is_accessing_rom) : flash_ram_we; 

localparam CHIP48_BURST = 0
`ifdef ENABLE_AGA
    | 1
`endif
`ifdef ENABLE_CACHE
    | 1
`endif
    ;

wire        diag_cmd_write;
wire [15:0] diag_write_din;
wire  [1:0] diag_write_dqm;

sdram #(
    .CHIP48_BURST(CHIP48_BURST),
    .ACK_DELAY(0),
    .SYNC_P2_FAST(1)
) sdram (
	.sd_data    ( IO_sdram_dq   ), // 32 bit bidirectional data bus
	.sd_addr    ( O_sdram_addr  ), // 11 bit multiplexed address bus
	.sd_dqm     ( O_sdram_dqm   ), // two byte masks
	.sd_ba      ( O_sdram_ba    ), // two banks
	.sd_cs      ( O_sdram_cs_n  ), // a single chip select
	.sd_we      ( O_sdram_wen_n ), // write enable
	.sd_ras     ( O_sdram_ras_n ), // row address select
	.sd_cas     ( O_sdram_cas_n ), // columns address select

	// cpu/chipset interface
	.clk        ( clk_85m       ), // sdram is accessed at 85MHz
	.reset_n    ( pll_lock      ), // init signal after FPGA config to initialize RAM

	.ready      ( sdram_ready   ), // ram is ready and has been initialized
	.sync       ( sdram_sync    ), // rising edge of sync is begin of a memory cycle
	.refresh    ( sdram_refresh ), // refresh cycle
	.din        ( sdram_din     ), // data input from chipset/cpu
	.dout       ( sdram_dout    ),
	.dout48     ( chip48        ),
	.addr       ( sdram_addr    ), // 22 bit word address
	.ds         ( sdram_be      ), // upper/lower data strobe
	.cs         ( sdram_cs      ), // cpu/chipset requests read/wrie
	.we         ( sdram_we      ), // cpu/chipset requests write
			 
	.p2_din        ( fastram_din     ), // data input from chipset/cpu
	.p2_dout       ( p2_dout         ),
	.p2_dout48     ( p2_dout48       ),
	.p2_addr       ( p2_addr         ), // 23 bit word address
	.p2_ds         ( p2_ds           ), // upper/lower data strobe
	.p2_cs         ( p2_cs           ), // cpu/chipset requests read/wrie
	.p2_we         ( p2_we           ), // cpu/chipset requests write
	.p2_ack        ( p2_ack          ),

	.diag_cmd_write( diag_cmd_write  ),
	.diag_write_din( diag_write_din  ),
	.diag_write_dqm( diag_write_dqm  )
);

// --------------------------------------------------------------------
//  Sprite-Engine am SDRAM-Anschluss p2
//  Der Arbiter teilt sich den einen Anschluss mit dem Prozessor.
//
//  Fehlersuche 2026-11-13: Mit `SPR_MEM_DISABLE wird die Engine vom
//  Speicher getrennt und der Prozessor haengt wie vorher direkt am
//  SDRAM. Bootet dieser Stand, liegt der Fehler im Arbiter.
// --------------------------------------------------------------------
// `define SPR_BRAM_TEST
`define USE_SPR_ARB

`ifdef SPR_USE_DDR3

reg [255:0] spr_burst_85 = 256'd0;
assign spr_sd_addr = 23'd0;
assign spr_sd_cs   = 1'b0;

// ddr3_init_calib_complete / ddr3_pll_lock / ddr3_wr_busy / ddr3_wr_done_pulse / ddr3_ui_clk_out declared above nanomig instantiation

ddr3_sprite_subsystem u_ddr3_sub (
	.clk_50m                  ( clk                      ),
	.rst_n                    ( reset_n                  ),
	.clk_render               ( clk_85m                  ), // Keep synchronous clk_85m; adapter handles CDC to 100MHz ui_clk
	.spr_rst_n                ( pll_lock                 ),
	.avm_address              ( spr_mem_address          ),
	.avm_burstcount           ( spr_mem_burstcount       ),
	.avm_read                 ( spr_mem_read             ),
	.avm_waitrequest          ( spr_mem_waitrequest      ),
	.avm_readdata             ( spr_mem_readdata         ),
	.avm_readdatavalid        ( spr_mem_readdatavalid    ),
	.wr_req                   ( ddr3_wr_req              ),
	.wr_byte_addr             ( ddr3_wr_byte_addr        ),
	.wr_data                  ( ddr3_wr_data             ),
	.wr_busy                  ( ddr3_wr_busy             ),
	.wr_done_pulse            ( ddr3_wr_done_pulse       ),
	.clk_sys                  ( clk_28m                  ),
	.clk_vid                  ( clk_hdmi_pix             ),
	.fb_mode_en               ( ddr3_mode_en             ),
	.fb_en                    ( ddr3_fb_en               ),
	.fb_fmt                   ( ddr3_fb_fmt              ),
	.fb_ptr_active            ( ddr3_fb_ptr              ),
	.fb_stride                ( ddr3_fb_stride           ),
	.fb_bg_rgb                ( ddr3_bg_rgb              ),
	.fb_pal_we                ( ddr3_fb_pal_we           ),
	.fb_pal_waddr             ( ddr3_fb_pal_waddr        ),
	.fb_pal_wdata             ( ddr3_fb_pal_wdata        ),
	.v720_vbl_pulse           ( v720_vbl_pulse           ),
	.v720_line_swap           ( v720_line_swap           ),
	.v720_render_y            ( v720_render_y            ),
	.hdmi_cx                  ( hdmi_cx                  ),
	.hdmi_cy                  ( hdmi_cy                  ),
	.hz60                     ( hz60_h2                  ),
	.fb_rgb24                 ( ddr3_fb_rgb24            ),
	.fb_underflow_sys         ( ddr3_fb_underflow        ),
	.ddr3_init_calib_complete ( ddr3_init_calib_complete ),
	.ddr3_pll_lock            ( ddr3_pll_lock            ),
	.ui_clk_out               ( ddr3_ui_clk_out          ),
	.ddr_addr                 ( ddr_addr                 ),
	.ddr_bank                 ( ddr_bank                 ),
	.ddr_cs                   ( ddr_cs                   ),
	.ddr_ras                  ( ddr_ras                  ),
	.ddr_cas                  ( ddr_cas                  ),
	.ddr_we                   ( ddr_we                   ),
	.ddr_ck                   ( ddr_ck                   ),
	.ddr_ck_n                 ( ddr_ck_n                 ),
	.ddr_cke                  ( ddr_cke                  ),
	.ddr_odt                  ( ddr_odt                  ),
	.ddr_reset_n              ( ddr_reset_n              ),
	.ddr_dm                   ( ddr_dm                   ),
	.ddr_dq                   ( ddr_dq                   ),
	.ddr_dqs                  ( ddr_dqs                  ),
	.ddr_dqs_n                ( ddr_dqs_n                )
);

`elsif USE_SPR_ARB

reg [255:0]  spr_burst_85   = 256'd0;
wire [255:0] spr_burst_data = spr_burst_85;

sprite_mem_adapter spr_adapter (
	.clk                ( clk_85m ),
	.rst_n              ( pll_lock ),

	.avm_address        ( spr_mem_address       ),
	.avm_read           ( spr_mem_read          ),
	.avm_waitrequest    ( spr_mem_waitrequest   ),
	.avm_readdata       ( spr_mem_readdata      ),
	.avm_readdatavalid  ( spr_mem_readdatavalid ),

	.sd_addr            ( spr_sd_addr    ),
	.sd_cs              ( spr_sd_cs      ),
	.sd_burst_data      ( spr_burst_data ),
	.sd_ack             ( spr_sd_ack     )
);

`else

assign spr_sd_addr = 23'd0;
assign spr_sd_cs   = 1'b0;

`ifdef SPR_BRAM_TEST
// Block-RAM-Testmuster fuer die Sprite-Engine (Toby, 2026-11-13)
spr_test_pattern spr_bram_test (
	.clk               ( clk_28m               ),
	.rst_n             ( !cpu_reset            ),
	.avm_address       ( spr_mem_address       ),
	.avm_read          ( spr_mem_read          ),
	.avm_waitrequest   ( spr_mem_waitrequest   ),
	.avm_readdata      ( spr_mem_readdata      ),
	.avm_readdatavalid ( spr_mem_readdatavalid )
);
`else
// Engine ohne Speicher: sie kann nichts holen und bleibt stumm
assign spr_mem_readdata      = 64'd0;
assign spr_mem_readdatavalid = 1'b0;
assign spr_mem_waitrequest   = 1'b0;
`endif

`endif

// AUDIO_EXT DMA + Sprite-Engine + Prozessor teilen sich SDRAM-Anschluss p2 (AUD > SPR > CPU)
localparam [2:0] P2_IDLE = 3'd0;
localparam [2:0] P2_CPU  = 3'd1;
localparam [2:0] P2_SPR  = 3'd2;
localparam [2:0] P2_AUD  = 3'd3;
localparam [2:0] P2_GAP  = 3'd4;

reg        aud_req_busy_28 = 1'b0;
reg        aud_req_tgl_28  = 1'b0;
reg [31:0] aud_dma_addr_28 = 32'd0;
(* syn_preserve = 1 *) reg aud_req_s1 = 1'b0;
(* syn_preserve = 1 *) reg aud_req_s2 = 1'b0;
reg        aud_req_s3      = 1'b0;
reg        aud_pending_85  = 1'b0;
(* syn_preserve = 1 *) reg fastram_sel_s1 = 1'b0;
(* syn_preserve = 1 *) reg fastram_sel_s2 = 1'b0;
reg [2:0]  p2_state        = P2_IDLE;
reg [1:0]  p2_gap_cnt      = 2'd0;
reg        p2_cs_85        = 1'b0;
reg [22:0] p2_addr_85      = 23'd0;
reg [1:0]  p2_ds_85        = 2'b00;
reg        p2_we_85        = 1'b0;
reg        p2_ack_d        = 1'b0;
reg        cpu_req_done_85 = 1'b0;
reg        cpu_ack_85      = 1'b0;
reg [15:0] cpu_dout_85     = 16'd0;
reg [47:0] cpu_dout48_85   = 48'd0;
reg        spr_req_done_85 = 1'b0;
reg [1:0]  spr_cs_cnt = 2'd0;
reg        spr_pf_valid_85 = 1'b0;
reg        spr_pf_active_85 = 1'b0;
reg [22:0] spr_pf_addr_85 = 23'd0;
reg        spr_ack_85      = 1'b0;
reg [1:0]  spr_beat_85     = 2'd0;
reg [15:0] aud_p2_data     = 16'd0;
reg        aud_ack_tgl_85  = 1'b0;
(* syn_preserve = 1 *) reg aud_ack_s1 = 1'b0;
(* syn_preserve = 1 *) reg aud_ack_s2 = 1'b0;
reg        aud_ack_s3      = 1'b0;

wire [22:0] aud_mapped_addr =
    (aud_dma_addr_28[23:21] == 3'b011) ? {3'b101, aud_dma_addr_28[20:1]} :
    (aud_dma_addr_28[23:21] == 3'b100) ? {3'b100, aud_dma_addr_28[20:1]} :
                                         aud_dma_addr_28[23:1];

wire [22:0] spr_avm_word_addr = spr_mem_address[23:1];
wire [22:0] spr_avm_mapped =
    (spr_avm_word_addr[22:20] == 3'b011) ? {3'b101, spr_avm_word_addr[19:0]} :
    (spr_avm_word_addr[22:20] == 3'b100) ? {3'b100, spr_avm_word_addr[19:0]} :
                                           spr_avm_word_addr;

reg [22:0] spr_mapped_addr     = 23'd0;
reg [22:0] spr_mapped_addr_p16 = 23'd0;

always @(posedge clk_85m) begin
    if (!pll_lock) begin
        spr_mapped_addr     <= 23'd0;
        spr_mapped_addr_p16 <= 23'd0;
    end else if (spr_mem_read && !spr_mem_waitrequest) begin
        spr_mapped_addr     <= spr_avm_mapped;
        spr_mapped_addr_p16 <= spr_avm_mapped + 23'd16;
    end
end

always @(posedge clk_28m) begin
    if (!pll_lock) begin
        aud_req_busy_28 <= 1'b0;
        aud_req_tgl_28  <= 1'b0;
        aud_ack_s1      <= 1'b0;
        aud_ack_s2      <= 1'b0;
        aud_ack_s3      <= 1'b0;
        audio_dma_ack   <= 1'b0;
        audio_dma_data  <= 16'd0;
    end else begin
        aud_ack_s1    <= aud_ack_tgl_85;
        aud_ack_s2    <= aud_ack_s1;
        aud_ack_s3    <= aud_ack_s2;
        audio_dma_ack <= 1'b0;

        if (cpu_reset) begin
            aud_req_busy_28 <= 1'b0;
            audio_dma_data  <= 16'd0;
        end else if (aud_ack_s2 != aud_ack_s3) begin
            aud_req_busy_28 <= 1'b0;
            if (aud_req_busy_28) begin
                audio_dma_data <= aud_p2_data;
                audio_dma_ack  <= 1'b1;
            end
        end else if (audio_dma_req && !aud_req_busy_28 && !audio_dma_ack) begin
            aud_dma_addr_28 <= audio_dma_addr;
            aud_req_busy_28 <= 1'b1;
            aud_req_tgl_28  <= ~aud_req_tgl_28;
        end
    end
end

always @(posedge clk_85m) begin
    if (!pll_lock) begin
        aud_req_s1      <= 1'b0;
        aud_req_s2      <= 1'b0;
        aud_req_s3      <= 1'b0;
        aud_pending_85  <= 1'b0;
        fastram_sel_s1  <= 1'b0;
        fastram_sel_s2  <= 1'b0;
        p2_state        <= P2_IDLE;
        p2_gap_cnt      <= 2'd0;
        p2_cs_85        <= 1'b0;
        p2_addr_85      <= 23'd0;
        p2_ds_85        <= 2'b00;
        p2_we_85        <= 1'b0;
        p2_ack_d        <= 1'b0;
        cpu_req_done_85 <= 1'b0;
        cpu_ack_85      <= 1'b0;
        cpu_dout_85     <= 16'd0;
        cpu_dout48_85   <= 48'd0;
        spr_req_done_85 <= 1'b0;
        spr_ack_85      <= 1'b0;
        spr_beat_85     <= 2'd0;
        spr_burst_85    <= 256'd0;
        spr_cs_cnt      <= 2'd0;
        spr_pf_valid_85 <= 1'b0;
        spr_pf_active_85<= 1'b0;
        spr_pf_addr_85  <= 23'd0;
        aud_p2_data     <= 16'd0;
        aud_ack_tgl_85  <= 1'b0;
    end else begin
        aud_req_s1     <= aud_req_tgl_28;
        aud_req_s2     <= aud_req_s1;
        aud_req_s3     <= aud_req_s2;
        fastram_sel_s1 <= fastram_sel;
        fastram_sel_s2 <= fastram_sel_s1;
        p2_ack_d       <= p2_ack;

        if (!fastram_sel_s2)
            cpu_req_done_85 <= 1'b0;

        if (!spr_sd_cs) begin
            spr_req_done_85 <= 1'b0;
            if (!spr_pf_active_85)
                spr_beat_85 <= 2'd0;
        end

        if (aud_req_s2 != aud_req_s3)
            aud_pending_85 <= 1'b1;

        case (p2_state)
            P2_IDLE: begin
                p2_cs_85 <= 1'b0;
                if (rom_done) begin
                    if (aud_pending_85) begin
                        aud_pending_85 <= 1'b0;
                        p2_state       <= P2_AUD;
                        p2_cs_85       <= 1'b1;
                        p2_addr_85     <= aud_mapped_addr;
                        p2_ds_85       <= 2'b11;
                        p2_we_85       <= 1'b0;
                    end else if (spr_sd_cs && !spr_req_done_85) begin
                        if (spr_pf_valid_85 && (spr_mapped_addr == spr_pf_addr_85)) begin
                            spr_ack_85       <= ~spr_ack_85;
                            spr_req_done_85  <= 1'b1;
                            spr_pf_valid_85  <= 1'b0;
                            spr_pf_active_85 <= 1'b1;
                            spr_pf_addr_85   <= spr_mapped_addr_p16;
                            spr_beat_85      <= 2'd0;
                            p2_state         <= P2_SPR;
                            p2_cs_85         <= 1'b1;
                            spr_cs_cnt       <= 2'd2;
                            p2_addr_85       <= spr_mapped_addr_p16;
                            p2_ds_85         <= 2'b11;
                            p2_we_85         <= 1'b0;
                        end else begin
                            spr_pf_valid_85  <= 1'b0;
                            spr_pf_active_85 <= 1'b0;
                            spr_beat_85      <= 2'd0;
                            p2_state         <= P2_SPR;
                            p2_cs_85         <= 1'b1;
                            spr_cs_cnt       <= 2'd2;
                            p2_addr_85       <= spr_mapped_addr;
                            p2_ds_85         <= 2'b11;
                            p2_we_85         <= 1'b0;
                        end
                    end else if (fastram_sel_s2 && !cpu_req_done_85) begin
                        p2_state   <= P2_CPU;
                        p2_cs_85   <= 1'b1;
                        p2_addr_85 <= fastram_addr;
                        p2_ds_85   <= fastram_be;
                        p2_we_85   <= fastram_wr;
                    end
                end
            end

            P2_CPU: begin
                if (p2_ack != p2_ack_d) begin
                    if (p2_we_85)
                        spr_pf_valid_85 <= 1'b0;
                    cpu_dout_85     <= p2_dout;
                    cpu_dout48_85   <= p2_dout48;
                    cpu_ack_85      <= ~cpu_ack_85;
                    cpu_req_done_85 <= 1'b1;
                    p2_cs_85        <= 1'b0;
                    p2_gap_cnt      <= 2'd2;
                    p2_state        <= P2_GAP;
                end
            end

            P2_SPR: begin
                if (spr_cs_cnt != 2'd0) begin
                    spr_cs_cnt <= spr_cs_cnt - 2'd1;
                    if (spr_cs_cnt == 2'd1)
                        p2_cs_85 <= 1'b0;
                end
                if (p2_ack != p2_ack_d) begin
                    case (spr_beat_85)
                        2'd0: spr_burst_85[63:0]    <= {p2_dout, p2_dout48};
                        2'd1: spr_burst_85[127:64]  <= {p2_dout, p2_dout48};
                        2'd2: spr_burst_85[191:128] <= {p2_dout, p2_dout48};
                        2'd3: spr_burst_85[255:192] <= {p2_dout, p2_dout48};
                    endcase
                    if (spr_pf_active_85) begin
                        if (spr_sd_cs && !spr_req_done_85 && (spr_mapped_addr != spr_pf_addr_85)) begin
                            spr_pf_active_85 <= 1'b0;
                            spr_beat_85      <= 2'd0;
                            p2_cs_85         <= 1'b0;
                            p2_state         <= P2_IDLE;
                        end else if (spr_beat_85 == 2'd3) begin
                            if (spr_sd_cs && !spr_req_done_85 && (spr_mapped_addr == spr_pf_addr_85)) begin
                                spr_ack_85      <= ~spr_ack_85;
                                spr_req_done_85 <= 1'b1;
                                spr_pf_addr_85  <= spr_pf_addr_85 + 23'd16;
                                spr_beat_85     <= 2'd0;
                                p2_addr_85      <= spr_pf_addr_85 + 23'd16;
                                p2_cs_85        <= 1'b1;
                                spr_cs_cnt      <= 2'd2;
                            end else begin
                                spr_pf_active_85 <= 1'b0;
                                spr_pf_valid_85  <= 1'b1;
                                p2_cs_85         <= 1'b0;
                                p2_state         <= P2_IDLE;
                            end
                        end else begin
                            spr_beat_85 <= spr_beat_85 + 2'd1;
                            p2_addr_85  <= spr_pf_addr_85 + {(spr_beat_85 + 2'd1), 2'b00};
                            p2_cs_85    <= 1'b1;
                            spr_cs_cnt  <= 2'd2;
                        end
                    end else begin
                        if (spr_beat_85 == 2'd3) begin
                            spr_ack_85       <= ~spr_ack_85;
                            spr_req_done_85  <= 1'b1;
                            spr_pf_active_85 <= 1'b1;
                            spr_pf_valid_85  <= 1'b0;
                            spr_pf_addr_85   <= spr_mapped_addr_p16;
                            spr_beat_85      <= 2'd0;
                            p2_addr_85       <= spr_mapped_addr_p16;
                            p2_cs_85         <= 1'b1;
                            spr_cs_cnt       <= 2'd2;
                        end else begin
                            spr_beat_85 <= spr_beat_85 + 2'd1;
                            p2_addr_85  <= spr_mapped_addr + {(spr_beat_85 + 2'd1), 2'b00};
                            p2_cs_85    <= 1'b1;
                            spr_cs_cnt  <= 2'd2;
                        end
                    end
                end
            end

            P2_AUD: begin
                if (p2_ack != p2_ack_d) begin
                    aud_p2_data    <= p2_dout;
                    aud_ack_tgl_85 <= ~aud_ack_tgl_85;
                    p2_cs_85       <= 1'b0;
                    p2_gap_cnt     <= 2'd2;
                    p2_state       <= P2_GAP;
                end
            end

            P2_GAP: begin
                p2_cs_85 <= 1'b0;
                if (p2_gap_cnt == 2'd0)
                    p2_state <= P2_IDLE;
                else
                    p2_gap_cnt <= p2_gap_cnt - 2'd1;
            end
        endcase
    end
end

assign p2_addr        = rom_done ? p2_addr_85 : {1'b0, verify_addr};
assign p2_ds          = rom_done ? p2_ds_85   : 2'b00;
assign p2_cs          = rom_done ? p2_cs_85   : flash_p2_cs;
assign p2_we          = rom_done ? p2_we_85   : 1'b0;
assign fastram_dout   = cpu_dout_85;
assign fastram_dout48 = cpu_dout48_85;
assign fastram_ready  = cpu_ack_85;
assign spr_sd_dout    = spr_burst_85[15:0];
assign spr_sd_dout48  = spr_burst_85[63:16];
assign spr_sd_ack     = spr_ack_85;


// run the flash at 28MHz for clean DSPI timing during power-up kickstart copy
assign mspi_clk = clk_28m;
flash #(.READ_DELAY(0)) flash (
    .clk       ( clk_28m     ),
    .resetn    ( !(!pll_lock) ),
    .ready     ( flash_ready ),

    .address   ( flash_addr  ),
    .cs        ( flash_cs    ),
    .dout      ( flash_dout  ),
	.busy      ( flash_busy  ),

    .mspi_cs   ( mspi_cs     ),
    .mspi_di   ( mspi_di     ),
    .mspi_hold ( mspi_hold   ),
    .mspi_wp   ( mspi_wp     ),
    .mspi_do   ( mspi_do     )
);

/* -------------------- LCD video and audio -------------------- */

wire vreset, vpal, interlace, short_frame;
`ifdef SPR_USE_DDR3
// Keep video_analyzer.changed=1 during 720p and for 128 clk_28m cycles after 720p -> 576p exit
// so vreset fires cleanly AFTER hdmi_mode_rst_cnt finishes and re-centers 720x576@50Hz pixel-exact!
reg [7:0] va_resync_cnt = 8'd0;
always @(posedge clk_28m) begin
    if (!pll_lock || ddr3_mode_en)
        va_resync_cnt <= 8'd128;
    else if (va_resync_cnt != 8'd0)
        va_resync_cnt <= va_resync_cnt - 8'd1;
end
wire va_resync_576p = ddr3_mode_en || (va_resync_cnt != 8'd0);
`endif
video_analyzer video_analyzer (
    .clk         ( clk_28m   ),
    .hs          ( hs_n      ),
    .vs          ( vs_n      ),
    .pal         ( vpal      ),
    .short_frame ( short_frame ),
    .screen      ( osd_video_screen ),
`ifdef SPR_USE_DDR3
    .resync      ( va_resync_576p ),
`endif
    .interlace   ( interlace ),
    .vreset      ( vreset    )
);

assign lcd_clk = clk_pixel;
assign lcd_hs = hs_n;   // no syncs on this lcd
assign lcd_vs = vs_n;
assign lcd_bl = !cpu_reset;   // enable display backlight once cpu is out of reset

reg [9:0] hcnt;   // max 1023
reg [9:0] vcnt;   // max 626

// generate the 800x480 pixel display enable signal 
assign lcd_en = (hcnt < 10'd800) && (vcnt < 10'd480);

always @(posedge clk_pixel) begin
   reg       last_vs_n, last_hs_n;

   last_hs_n <= hs_n;   

   // rising edge/end of hsync
   if(hs_n && !last_hs_n) begin
      hcnt <= 10'd980;

      last_vs_n <= vs_n;   
      if(vs_n && !last_vs_n) begin
         vcnt <= 10'd946;                
      end else
        vcnt <= vcnt + 10'd1;    
   end else
      hcnt <= hcnt + 10'd1;    
end
/* ------------------- audio processing --------------- */

reg [14:0] scaled_audio_left;
reg [14:0] scaled_audio_right;

// MAX98357A
   
// EN is actually the /SD_MODE of the MAX98357A and driving it high selects
// left channel only. For stereo mixing there would have to be a "large" 
// resistor as a pullup which isn't there on the TN20k

assign pa_en = !cpu_reset;   // simply enable amplifier with left channel

reg i2s_clk = 1'b0;
reg [7:0] i2s_clk_cnt = 8'd0;
reg i2s_rise = 1'b0;
always @(posedge clk_28m) begin
    i2s_rise <= 1'b0;
    if(i2s_clk_cnt < 28375160 / (24000*32) / 2 - 1)
        i2s_clk_cnt <= i2s_clk_cnt + 8'd1;
    else begin
        i2s_clk_cnt <= 8'd0;
        i2s_clk <= ~i2s_clk;
        if (!i2s_clk) i2s_rise <= 1'b1;
    end
end

// sign expand and add both channels
wire [15:0] audio_mix = { scaled_audio_left[14], scaled_audio_left} + { scaled_audio_right[14], scaled_audio_right };
   
// shift audio down to reduce amp output volume to a sane range
localparam AUDIO_SHIFT = 2;   
wire [15:0] audio_scaled = { { AUDIO_SHIFT+1{audio_mix[15]}}, audio_mix[14:AUDIO_SHIFT] };   
   
// count 32 bits, 16 left and 16 right channel. MAX samples
// on rising edge (synchronous clk_28m tick frees 1 PRIMARY clock tree!)
reg [15:0] audio;
reg [4:0] audio_bit_cnt;
always @(posedge clk_28m) begin
   if(cpu_reset) audio_bit_cnt <= 5'd0;
   else if(i2s_rise) begin
       audio_bit_cnt <= audio_bit_cnt + 5'd1;
       // latch data so it's stable during transmission
       if(audio_bit_cnt == 5'd31)
           audio <= audio_scaled;
   end
end

// generate i2s signals
assign i2s_bclk = !i2s_clk;
assign i2s_lrck = cpu_reset?1'b0:audio_bit_cnt[4];
assign i2s_din = cpu_reset?1'b0:audio[15-audio_bit_cnt[3:0]];

/* -------------------- HDMI video and audio -------------------- */

// latch audio, so it's stable during 48khz transfer
reg [15:0] audio_reg [2]; // 16 bit signed audio for HDMI

// Sign-extend inputs to 16-bit BEFORE mixing – intermediate sum
// cannot overflow, result always fits back in 15 bit.
wire signed [15:0] audio_left_s  = {{1{audio_left[14]}},  audio_left};
wire signed [15:0] audio_right_s = {{1{audio_right[14]}}, audio_right};

reg signed [14:0] mixed_audio_left;
reg signed [14:0] mixed_audio_right;
reg signed [14:0] scaled_audio_left;
reg signed [14:0] scaled_audio_right;

// generate 48khz audio clock
// An integer divider cannot land on 48kHz, and the truncation leaves the
// stream running fast, so sinks drop a chunk of audio every few seconds. A
// phase accumulator keeps the fractional part.
localparam [31:0] AUDIO_INC = (64'd48000 <<< 32) / `PIXEL_CLOCK;
reg [31:0] aclk_acc;
reg        clk_audio;
reg        aclk_tick;

always @(posedge clk_pixel) begin
    aclk_acc  <= aclk_acc + AUDIO_INC;
    clk_audio <= aclk_acc[31];                 // msb of the accumulator = 48kHz
    aclk_tick <= (clk_audio != aclk_acc[31]);  // high the cycle after each edge

    // The sample word must not change on the same clk_pixel edge that toggles
    // clk_audio: the hdmi module latches it on that very edge, so data and
    // clock would race and the captured word could pick up wrong bits, which
    // is audible as noisy samples. Updating one cycle later leaves the word
    // stable for a full audio half period before it is sampled.
    if(aclk_tick) begin

        // --- Stereo Mix (75/25)-------------------------------------------
        // 16-bit signed wires prevent any overflow; the result
        // always fits in 15 bit and is truncated safely on assignment. 
	    case (osd_stereo_mix)
            1'b0: begin   // no mix
                mixed_audio_left  <= audio_left;
                mixed_audio_right <= audio_right;
            end
            default: begin  // 75 / 25 blend
                mixed_audio_left  <= (audio_left_s  - (audio_left_s  >>> 2))
                                   + (audio_right_s >>> 2);
                mixed_audio_right <= (audio_right_s - (audio_right_s >>> 2))
                                   + (audio_left_s  >>> 2);
            end
        endcase

    // --- Volume scaling ----------------------------------------
        // mixed_audio_* are reg signed [14:0], so >>> is always
        // arithmetic – no $signed() wrapper required.
        case (osd_volume) 
            3'b100: begin // 100%
                scaled_audio_left  <= mixed_audio_left;
                scaled_audio_right <= mixed_audio_right;
            end
            3'b011: begin // 75%
                scaled_audio_left  <= (mixed_audio_left  >>> 1) + (mixed_audio_left  >>> 2);
                scaled_audio_right <= (mixed_audio_right >>> 1) + (mixed_audio_right >>> 2);
            end
            3'b010: begin // 50%
                scaled_audio_left  <= mixed_audio_left  >>> 1;
                scaled_audio_right <= mixed_audio_right >>> 1;
            end
            3'b001: begin // 25%
                scaled_audio_left  <= mixed_audio_left  >>> 2;
                scaled_audio_right <= mixed_audio_right >>> 2;
            end
            3'b000: begin // Mute
                scaled_audio_left  <= 15'd0;
                scaled_audio_right <= 15'd0;
            end
            default: begin // fallback 50 %
                scaled_audio_left  <= mixed_audio_left  >>> 1;
                scaled_audio_right <= mixed_audio_right >>> 1;
            end
        endcase

        // --- HDMI audio register ----------------------------------
        // Convert signed two's complement → offset binary:
        // flip sign bit (bit 14).  Bit 15 = 0 (15-bit audio in 16-bit slot).
        // Explicit per-element assignment avoids unpacked-array ambiguity.
        audio_reg[0] <= {scaled_audio_left[14], scaled_audio_left[14:0]};
        audio_reg[1] <= {scaled_audio_right[14], scaled_audio_right[14:0]};	

    end
end
   
wire [2:0] tmds;
wire tmds_clock;

`ifndef SPR_USE_DDR3
wire [10:0] hdmi_cx;
wire [9:0]  hdmi_cy;
`endif

// 2x32-Bit HDMI-Diagnose (Floppy/IDE/SD Detail-Diagnose)
reg [7:0] diag_fdc_rd_cnt = 8'd0;
reg [7:0] diag_ide_rd_cnt = 8'd0;
reg [7:0] diag_sd_done_cnt = 8'd0;
reg [3:0] diag_fdd_led_cnt = 4'd0;
reg       diag_df0_present = 1'b0;
reg       diag_df0_mnt_seen = 1'b0;
reg       diag_osd_rst_seen = 1'b0;
reg [7:0] diag_first_b0 = 8'd0;
reg [7:0] diag_first_b1 = 8'd0;
reg [7:0] diag_last_sec = 8'd0;
reg [7:0] diag_df0_size_hi = 8'd0;
reg       diag_fdc_rd_prev = 1'b0;
reg       diag_df0_rd_prev = 1'b0;
reg       diag_ide_rd_prev = 1'b0;
reg       diag_sd_done_prev = 1'b0;
reg       diag_fdd_led_prev = 1'b0;
reg       diag_df0_active = 1'b0;
reg       diag_df0_b_locked = 1'b0;
always @(posedge clk_28m) begin
    diag_fdc_rd_prev  <= (|sd_rd[3:0]);
    diag_df0_rd_prev  <= sd_rd[0];
    diag_ide_rd_prev  <= (|sd_rd[7:4]);
    diag_sd_done_prev <= sd_done;
    diag_fdd_led_prev <= drv_leds[0];
    if ((|sd_rd[3:0]) && !diag_fdc_rd_prev && diag_fdc_rd_cnt != 8'hFF) diag_fdc_rd_cnt <= diag_fdc_rd_cnt + 8'd1;
    if ((|sd_rd[7:4]) && !diag_ide_rd_prev && diag_ide_rd_cnt != 8'hFF) diag_ide_rd_cnt <= diag_ide_rd_cnt + 8'd1;
    if (sd_done && !diag_sd_done_prev && diag_sd_done_cnt != 8'hFF)     diag_sd_done_cnt <= diag_sd_done_cnt + 8'd1;
    if (drv_leds[0] && !diag_fdd_led_prev && diag_fdd_led_cnt != 4'hF)  diag_fdd_led_cnt <= diag_fdd_led_cnt + 4'd1;
    if (sd_img_mounted[0]) begin
        diag_df0_mnt_seen <= 1'b1;
        diag_df0_present  <= |sd_img_size;
        diag_df0_size_hi  <= sd_img_size[23:16];
        diag_df0_active   <= 1'b0;
        diag_df0_b_locked <= 1'b0;
        diag_first_b0     <= 8'h00;
        diag_first_b1     <= 8'h00;
    end else begin
        if (sd_rd[0] && !diag_df0_rd_prev) begin
            diag_df0_active <= 1'b1;
            if (!diag_df0_b_locked) diag_last_sec <= sd_sector[7:0];
        end else if (|sd_rd[7:4]) begin
            diag_df0_active <= 1'b0;
        end
        if (diag_df0_active && !diag_df0_b_locked) begin
            if (sd_rd_byte_strobe && sd_byte_index == 9'd0) diag_first_b0 <= sd_rd_data;
            if (sd_rd_byte_strobe && sd_byte_index == 9'd1) diag_first_b1 <= sd_rd_data;
            if (sd_done && !diag_sd_done_prev)              diag_df0_b_locked <= 1'b1;
        end
    end
    if (mcu_osd_strobe) diag_osd_rst_seen <= 1'b1;
end
`ifdef SPR_USE_DDR3
// Live 64-bit SPI Target-0 telemetry (visible ONLY while !diag_spi_f_osd && !sel_720p_h2)
// Zero extra fanout on raw spi_csn/sclk/dat/dir pins.
reg [7:0] diag_spi_sys_cnt   = 8'd0;
reg [7:0] diag_spi_start_cnt = 8'd0;
reg [7:0] diag_spi_first_cmd = 8'hEE;
reg [7:0] diag_spi_last_cmd  = 8'hEE;
reg [7:0] diag_spi_last_din  = 8'hEE;
reg [7:0] diag_spi_dout0     = 8'hEE;
reg [7:0] diag_spi_dout1     = 8'hEE;
reg [2:0] diag_spi_bidx      = 3'd0;
reg       diag_spi_cap0      = 1'b0;
reg       diag_spi_cap1      = 1'b0;
reg       diag_spi_got_first = 1'b0;
reg       diag_spi_f_sys     = 1'b0;
reg       diag_spi_f_cmd0    = 1'b0;
reg       diag_spi_f_cmd8    = 1'b0;
reg       diag_spi_f_cmd4    = 1'b0;
always @(posedge clk_85m) begin
    if (!pll_lock) begin
        diag_spi_sys_cnt   <= 8'd0;
        diag_spi_start_cnt <= 8'd0;
        diag_spi_first_cmd <= 8'hEE;
        diag_spi_last_cmd  <= 8'hEE;
        diag_spi_last_din  <= 8'hEE;
        diag_spi_dout0     <= 8'hEE;
        diag_spi_dout1     <= 8'hEE;
        diag_spi_bidx      <= 3'd0;
        diag_spi_cap0      <= 1'b0;
        diag_spi_cap1      <= 1'b0;
        diag_spi_got_first <= 1'b0;
        diag_spi_f_sys     <= 1'b0;
        diag_spi_f_cmd0    <= 1'b0;
        diag_spi_f_cmd8    <= 1'b0;
        diag_spi_f_cmd4    <= 1'b0;
    end else begin
        diag_spi_cap0 <= 1'b0;
        diag_spi_cap1 <= 1'b0;
        if (diag_spi_cap0) diag_spi_dout0 <= sys_data_out;
        if (diag_spi_cap1) diag_spi_dout1 <= sys_data_out;
        if (mcu_sys_strobe) begin
            diag_spi_f_sys <= 1'b1;
            if (diag_spi_sys_cnt != 8'hFF) diag_spi_sys_cnt <= diag_spi_sys_cnt + 8'd1;
            diag_spi_last_din <= mcu_data_out_fast;
            if (mcu_start_fast) begin
                if (diag_spi_start_cnt != 8'hFF) diag_spi_start_cnt <= diag_spi_start_cnt + 8'd1;
                diag_spi_last_cmd <= mcu_data_out_fast;
                if (mcu_data_out_fast == 8'h00) diag_spi_f_cmd0 <= 1'b1;
                if (mcu_data_out_fast == 8'h08) diag_spi_f_cmd8 <= 1'b1;
                if (mcu_data_out_fast == 8'h04) diag_spi_f_cmd4 <= 1'b1;
                if (!diag_spi_got_first) begin
                    diag_spi_first_cmd <= mcu_data_out_fast;
                    diag_spi_got_first <= 1'b1;
                end
                diag_spi_bidx <= 3'd1;
            end else begin
                if (diag_spi_bidx == 3'd1) diag_spi_cap0 <= 1'b1;
                if (diag_spi_bidx == 3'd2) diag_spi_cap1 <= 1'b1;
                if (diag_spi_bidx != 3'd7) diag_spi_bidx <= diag_spi_bidx + 3'd1;
            end
        end
    end
end
reg diag_spi_f_sdc = 1'b0;
reg diag_spi_f_osd = 1'b0;
always @(posedge clk_28m) begin
    if (!pll_lock) begin
        diag_spi_f_sdc <= 1'b0;
        diag_spi_f_osd <= 1'b0;
    end else begin
        if (mcu_sdc_strobe) diag_spi_f_sdc <= 1'b1;
        if (mcu_osd_strobe) diag_spi_f_osd <= 1'b1;
    end
end
wire [7:0]  diag_spi_flags = { diag_spi_f_sys, diag_spi_f_cmd0, diag_spi_f_cmd8, diag_spi_f_cmd4,
                               diag_spi_f_sdc, diag_spi_f_osd, spi_intn, jtagseln };

// 2 MBaud 8N1 UART sniffer on bl616_tx (M13) in 50 MHz clk domain (exact 25 clks/bit, 0 impact on clk85/clk28).
// Parses BL616's "Unexpected status reply: XX/YY/ZZ/WW" so diag_row0 shows exact {b0, b1, core_id, coldboot}!
(* syn_preserve = 1 *) reg diag_uart_s0 = 1'b1;
(* syn_preserve = 1 *) reg diag_uart_s1 = 1'b1;
(* syn_preserve = 1 *) reg diag_uart_s2 = 1'b1;
reg [1:0]  diag_uart_st        = 2'd0;
reg [4:0]  diag_uart_div       = 5'd0;
reg [2:0]  diag_uart_bidx      = 3'd0;
reg [7:0]  diag_uart_shreg     = 8'd0;
reg [7:0]  diag_uart_rx_cnt    = 8'd0;
reg [7:0]  diag_uart_match_cnt = 8'd0;
reg [31:0] diag_uart_last4     = 32'h0000_0000;
reg [31:0] diag_uart_reply     = 32'hDEAD_BEEF;
reg [31:0] diag_uart_cap       = 32'd0;
reg [1:0]  diag_uart_pst       = 2'd0;
reg [3:0]  diag_uart_cidx      = 4'd0;
wire [3:0] diag_uart_hex       = (diag_uart_shreg >= 8'h41) ? (diag_uart_shreg[3:0] + 4'd9) : diag_uart_shreg[3:0];

always @(posedge clk) begin
    diag_uart_s0 <= bl616_tx;
    diag_uart_s1 <= diag_uart_s0;
    diag_uart_s2 <= diag_uart_s1;
    case (diag_uart_st)
        2'd0: begin
            if (diag_uart_s2 && !diag_uart_s1) begin
                diag_uart_st  <= 2'd1;
                diag_uart_div <= 5'd12;
            end
        end
        2'd1: begin
            if (diag_uart_div == 5'd0) begin
                if (!diag_uart_s1) begin
                    diag_uart_st   <= 2'd2;
                    diag_uart_div  <= 5'd24;
                    diag_uart_bidx <= 3'd0;
                end else begin
                    diag_uart_st <= 2'd0;
                end
            end else begin
                diag_uart_div <= diag_uart_div - 5'd1;
            end
        end
        2'd2: begin
            if (diag_uart_div == 5'd0) begin
                diag_uart_shreg <= { diag_uart_s1, diag_uart_shreg[7:1] };
                diag_uart_div   <= 5'd24;
                if (diag_uart_bidx == 3'd7)
                    diag_uart_st <= 2'd3;
                else
                    diag_uart_bidx <= diag_uart_bidx + 3'd1;
            end else begin
                diag_uart_div <= diag_uart_div - 5'd1;
            end
        end
        2'd3: begin
            if (diag_uart_div == 5'd0) begin
                diag_uart_st <= 2'd0;
                if (diag_uart_s1) begin
                    if (diag_uart_rx_cnt != 8'hFF) diag_uart_rx_cnt <= diag_uart_rx_cnt + 8'd1;
                    diag_uart_last4 <= { diag_uart_last4[23:0], diag_uart_shreg };
                    case (diag_uart_pst)
                        2'd0: if (diag_uart_shreg == 8'h79) diag_uart_pst <= 2'd1; // 'y'
                        2'd1: begin
                            if (diag_uart_shreg == 8'h3A) diag_uart_pst <= 2'd2; // ':'
                            else if (diag_uart_shreg != 8'h79) diag_uart_pst <= 2'd0;
                        end
                        2'd2: begin
                            if (diag_uart_shreg == 8'h20) begin // ' '
                                diag_uart_pst  <= 2'd3;
                                diag_uart_cidx <= 4'd0;
                            end else if (diag_uart_shreg == 8'h79) diag_uart_pst <= 2'd1;
                            else diag_uart_pst <= 2'd0;
                        end
                        2'd3: begin
                            case (diag_uart_cidx)
                                4'd0:  begin diag_uart_cap[31:28] <= diag_uart_hex; diag_uart_cidx <= 4'd1; end
                                4'd1:  begin diag_uart_cap[27:24] <= diag_uart_hex; diag_uart_cidx <= 4'd2; end
                                4'd2:  if (diag_uart_shreg == 8'h2F) diag_uart_cidx <= 4'd3; else diag_uart_pst <= 2'd0;
                                4'd3:  begin diag_uart_cap[23:20] <= diag_uart_hex; diag_uart_cidx <= 4'd4; end
                                4'd4:  begin diag_uart_cap[19:16] <= diag_uart_hex; diag_uart_cidx <= 4'd5; end
                                4'd5:  if (diag_uart_shreg == 8'h2F) diag_uart_cidx <= 4'd6; else diag_uart_pst <= 2'd0;
                                4'd6:  begin diag_uart_cap[15:12] <= diag_uart_hex; diag_uart_cidx <= 4'd7; end
                                4'd7:  begin diag_uart_cap[11:8]  <= diag_uart_hex; diag_uart_cidx <= 4'd8; end
                                4'd8:  if (diag_uart_shreg == 8'h2F) diag_uart_cidx <= 4'd9; else diag_uart_pst <= 2'd0;
                                4'd9:  begin diag_uart_cap[7:4]   <= diag_uart_hex; diag_uart_cidx <= 4'd10; end
                                4'd10: begin
                                    diag_uart_reply <= { diag_uart_cap[31:4], diag_uart_hex };
                                    if (diag_uart_match_cnt != 8'hFF) diag_uart_match_cnt <= diag_uart_match_cnt + 8'd1;
                                    diag_uart_pst <= 2'd0;
                                end
                                default: diag_uart_pst <= 2'd0;
                            endcase
                        end
                    endcase
                end
            end else begin
                diag_uart_div <= diag_uart_div - 5'd1;
            end
        end
    endcase
end

wire [31:0] diag_row0 = (diag_uart_match_cnt != 8'd0) ? diag_uart_reply : diag_uart_last4;
wire [31:0] diag_row1 = { diag_uart_rx_cnt, diag_uart_match_cnt, diag_spi_flags, diag_spi_start_cnt };
`else
wire diag_crc_ok = !diag_bad_wr_cnt && (diag_flash_64 == diag_sdram_64) && (diag_flash_64 != 64'd0);
wire [7:0] diag_boot_byte = { rom_done, diag_crc_ok, diag_cpu_rst_n, diag_seen_rd, diag_rd_active, diag_bus_stage };
wire [31:0] diag_row0 = { diag_fdc_rd_cnt, diag_ide_rd_cnt, diag_sd_done_cnt, diag_fdd_led_cnt, diag_df0_present, diag_df0_mnt_seen, diag_osd_rst_seen, sd_busy };
wire [31:0] diag_row1 = { diag_boot_byte, diag_first_b0, diag_first_b1, diag_df0_size_hi };
`endif

wire diag_ovl_x   = (hdmi_cx >= 11'd96) && (hdmi_cx < 11'd608);
wire diag_ovl_y0  = (hdmi_cy >= 10'd32) && (hdmi_cy < 10'd52);
wire diag_ovl_y1  = (hdmi_cy >= 10'd64) && (hdmi_cy < 10'd84);
wire [10:0] diag_x_rel = hdmi_cx - 11'd96;
wire [4:0]  diag_bit   = diag_x_rel[8:4];
wire diag_val = diag_ovl_y0 ? diag_row0[5'd31 - diag_bit] : diag_row1[5'd31 - diag_bit];
wire diag_bar = (diag_x_rel[3:0] < 4'd12);
`ifdef SPR_USE_DDR3
wire diag_on  = !diag_spi_f_osd && !sel_720p_h2 && diag_ovl_x && (diag_ovl_y0 || diag_ovl_y1);
`else
wire diag_on  = 1'b0;
`endif
wire [23:0] diag_col = diag_bar ? (diag_val ? 24'h00FF00 : 24'h303030) : ((diag_bit[1:0] == 2'b11) ? 24'hFFFF00 : 24'h000000);
`ifdef SPR_USE_DDR3
// Phase 1b: 1280x720p scanout timing in clk_hdmi_pix domain
wire [10:0] fw_720p = hz60_h2 ? 11'd1650 : 11'd1980;
assign v720_read_en   = ((hdmi_cy < 10'd720) && (hdmi_cx < 11'd1278)) ||
                        (((hdmi_cy < 10'd719) || (hdmi_cy == 10'd749)) && (hdmi_cx >= (fw_720p - 11'd2)));
assign v720_blank_n   = ((hdmi_cy < 10'd720) && (hdmi_cx < 11'd1279)) ||
                        (((hdmi_cy < 10'd719) || (hdmi_cy == 10'd749)) && (hdmi_cx == (fw_720p - 11'd1)));
assign v720_line_swap = (hdmi_cx >= 11'd1280 && hdmi_cx < 11'd1288) &&
                        ((hdmi_cy < 10'd719) || (hdmi_cy == 10'd748) || (hdmi_cy == 10'd749));
assign v720_render_y  = (hdmi_cy == 10'd748) ? 10'd0 :
                        (hdmi_cy == 10'd749) ? 10'd1 :
                        (hdmi_cy + 10'd2);
assign v720_vbl_pulse = (hdmi_cy == 10'd721) && (hdmi_cx < 11'd16);
assign v720_vblank    = (hdmi_cy >= 10'd720);

wire [23:0] hdmi_rgb = diag_on ? diag_col :
                       (sel_720p_h2 && !osd_active) ? ddr3_rgb24 :
                       { video_red, 2'b00, video_green, 2'b00, video_blue, 2'b00 };
`else
wire [23:0] hdmi_rgb = diag_on ? diag_col : { video_red, 2'b00, video_green, 2'b00, video_blue, 2'b00 };
`endif

hdmi #(
    .AUDIO_RATE(48000), .AUDIO_BIT_WIDTH(16),
    .VENDOR_NAME( { "MiSTle", 16'd0} ),
    .PRODUCT_DESCRIPTION( {"Nanomig", 72'd0} )
) hdmi(
`ifdef SPR_USE_DDR3
  .clk_pixel_x5(clk_hdmi_x5),
  .clk_pixel(clk_hdmi_pix),
`else
  .clk_pixel_x5(clk_pixel_x5),
  .clk_pixel(clk_pixel),
`endif
  .clk_audio(clk_audio),
  .audio_sample_word( audio_reg ),
  .tmds(tmds),
  .tmds_clock(tmds_clock),
  .cx_out(hdmi_cx),
  .cy_out(hdmi_cy),
`ifdef SPR_USE_DDR3
  .hsync_out(hdmi_hsync),
  .vsync_out(hdmi_vsync),
  .mode_720p(sel_720p_h2),
  .mode_720p_60hz(hz60_h2),
`endif

  .pal_mode(vpal),
  .short_frame ( short_frame ),
  .screen ( osd_video_screen ),
  .interlace(interlace),
`ifdef SPR_USE_DDR3
  .reset(hdmi_rst_r),      // synchronous HDMI counter reset (clk_hdmi_pix)
`else
  .reset(vreset),    // signal to synchronize HDMI
`endif

  .rgb( hdmi_rgb )
);

// differential output
ELVDS_OBUF tmds_bufds [3:0] (
        .I({tmds_clock, tmds}),
        .O({tmds_clk_p, tmds_d_p}),
        .OB({tmds_clk_n, tmds_d_n})
);
   
// ==================== 3-Farben-LED-Diagnose (Toby, PR #11) ====================
// Startkennzeichnung (erste 1,6 s): 2x kurz Weiss AN (0,4s an / 0,4s aus x2)
// Danach (Active-low: 0 = AN, 1 = AUS):
//   Rot   (leds[1]): AN solange tatsaechlicher CPU-Reset anliegt (!diag_cpu_rst_n)
//   Gruen (leds[2]): AN sobald rom_done einmal erreicht (gespeichert bis !pll_lock)
//   Blau  (leds[0]): AUS bis zum ersten CPU-Leseabschluss; danach im 250ms-Fenster:
//                    blinkt (2 Hz) bei laufenden Reads, DAUERLICHT bei Stillstand

reg diag_rd_tgl = 1'b0;
always @(posedge clk_28m) begin
    if (diag_cpu_rd_ack)
        diag_rd_tgl <= ~diag_rd_tgl;
end

reg [1:0] diag_rst_sync = 2'b00;
reg [1:0] diag_rom_sync = 2'b00;
reg [1:0] diag_pll_sync = 2'b00;
reg [2:0] diag_rd_sync  = 3'b000;

reg        diag_rom_latched = 1'b0;
reg        diag_seen_rd     = 1'b0;
reg        diag_rd_in_win   = 1'b0;
reg        diag_rd_active   = 1'b0;
reg        diag_blue_phase  = 1'b0;
reg [23:0] diag_win_cnt     = 24'd0; // 250 ms = 12_500_000 @ 50 MHz
reg [26:0] diag_boot_cnt    = 27'd0; // 1,6 s  = 80_000_000 @ 50 MHz
reg [23:0] diag_slot_cnt    = 24'd0; // 300 ms = 15_000_000 @ 50 MHz
reg [4:0]  diag_slot        = 5'd0;  // 0..29 = 9,0 s Periode
reg [2:0]  diag_stage_sync  = 3'd0;
reg [1:0]  diag_cpu_cfg_sync = 2'b11;

wire diag_rd_edge = (diag_rd_sync[2] != diag_rd_sync[1]);

always @(posedge clk) begin
    diag_rst_sync   <= {diag_rst_sync[0], diag_cpu_rst_n};
    diag_rom_sync   <= {diag_rom_sync[0], rom_done};
    diag_pll_sync   <= {diag_pll_sync[0], pll_lock};
    diag_rd_sync      <= {diag_rd_sync[1:0], diag_rd_tgl};
    diag_stage_sync   <= diag_bus_stage;
    diag_cpu_cfg_sync <= cpu_config;

    if (diag_boot_cnt < 27'd80_000_000)
        diag_boot_cnt <= diag_boot_cnt + 27'd1;

    if (diag_slot_cnt >= 24'd14_999_999) begin
        diag_slot_cnt <= 24'd0;
        diag_slot     <= (diag_slot >= 5'd29) ? 5'd0 : (diag_slot + 5'd1);
    end else begin
        diag_slot_cnt <= diag_slot_cnt + 24'd1;
    end

    if (!diag_pll_sync[1]) begin
        diag_rom_latched <= 1'b0;
        diag_seen_rd     <= 1'b0;
        diag_rd_in_win   <= 1'b0;
        diag_rd_active   <= 1'b0;
    end else begin
        if (diag_rom_sync[1])
            diag_rom_latched <= 1'b1;

        if (!diag_rst_sync[1]) begin
            // Im CPU-Reset Read-Detektor fuer den frischen Anlauf zuruecksetzen
            diag_seen_rd   <= 1'b0;
            diag_rd_in_win <= 1'b0;
            diag_rd_active <= 1'b0;
        end else if (diag_rd_edge) begin
            diag_seen_rd   <= 1'b1;
            diag_rd_in_win <= 1'b1;
        end
    end

    if (diag_win_cnt >= 24'd12_499_999) begin
        diag_win_cnt    <= 24'd0;
        diag_blue_phase <= ~diag_blue_phase;
        diag_rd_active  <= diag_rd_in_win;
        diag_rd_in_win  <= 1'b0;
    end else begin
        diag_win_cnt <= diag_win_cnt + 24'd1;
    end
end

wire diag_boot_sig = (diag_boot_cnt < 27'd80_000_000);
wire diag_boot_on  = (diag_boot_cnt < 27'd20_000_000) ||
                     (diag_boot_cnt >= 27'd40_000_000 && diag_boot_cnt < 27'd60_000_000);

// Eindeutige Blau -> Rot -> Gruen Abfolge auf den 3 Einzel-LEDs (keine Mischfarben):
//   Boot-Signatur (erste 2 s): Blau 3x schnell
//   !rom_done                : Rot 5 Hz schnell
//   !diag_cpu_rst_n (Reset)  : Rot Dauer-AN
//   !diag_seen_rd (0 Reads)  :
//     Stage 1 (TG68K Reset=1)          : 1x Blau -> Pause
//     Stage 2 (clkena_lw=0)            : 1x Blau -> 1x Rot -> Pause
//     Stage 3 (setstate="01")          : 1x Blau -> 1x Rot -> 1x Gruen -> Pause
//     Stage 4 (cpustate!="01", Bus)    : 2x Blau -> 1x Gruen -> Pause
//     Stage 5 (ACK ohne diag_seen_rd)  : 3x Blau -> 1x Gruen -> Pause
//   diag_seen_rd == 1:
//     Aktiv (Reads laufen)             : Gruen 1 Hz blinkend (25% PWM)
//     Stillstand nach erstem Read      : Gruen Dauer-AN (25% PWM)
reg diag_blue_code, diag_red_code, diag_green_code;
always @(*) begin
    diag_blue_code  = 1'b0;
    diag_red_code   = 1'b0;
    diag_green_code = 1'b0;
    if (diag_boot_sig) begin
        diag_blue_code = diag_boot_on;
    end else if (!diag_rom_latched) begin
        diag_red_code = diag_slot[0];
    end else if (!diag_rst_sync[1]) begin
        diag_red_code = 1'b1;
    end else if (diag_cpu_cfg_sync != 2'b11 && !diag_seen_rd) begin
        // fx68k (68000/68010) aktiv statt TG68K (68020): Rot -> Gruen -> Pause
        diag_red_code   = (diag_slot == 5'd0 || diag_slot == 5'd1);
        diag_green_code = (diag_slot == 5'd4 || diag_slot == 5'd5);
    end else if (!diag_seen_rd || diag_stage_sync != 3'd5) begin
        case (diag_stage_sync)
            3'd1: begin
                diag_blue_code = (diag_slot == 5'd0 || diag_slot == 5'd1);
            end
            3'd2: begin
                diag_blue_code = (diag_slot == 5'd0 || diag_slot == 5'd1);
                diag_red_code  = (diag_slot == 5'd4 || diag_slot == 5'd5);
            end
            3'd3: begin
                diag_blue_code  = (diag_slot == 5'd0 || diag_slot == 5'd1);
                diag_red_code   = (diag_slot == 5'd4 || diag_slot == 5'd5);
                diag_green_code = (diag_slot == 5'd8 || diag_slot == 5'd9);
            end
            3'd4: begin
                diag_blue_code  = (diag_slot == 5'd0 || diag_slot == 5'd1 || diag_slot == 5'd4 || diag_slot == 5'd5);
                diag_green_code = (diag_slot == 5'd8 || diag_slot == 5'd9);
            end
            default: begin
                diag_blue_code  = (diag_slot == 5'd0 || diag_slot == 5'd1 || diag_slot == 5'd4 || diag_slot == 5'd5 || diag_slot == 5'd8 || diag_slot == 5'd9);
                diag_green_code = (diag_slot == 5'd12 || diag_slot == 5'd13);
            end
        endcase
    end else if (diag_rd_active) begin
        diag_green_code = (diag_slot < 5'd10);
    end else begin
        diag_green_code = 1'b1;
    end
end

// BL616 / Keyboard / SPI LED-Diagnose (je ~200 ms Pulsverlaengerung @ 28 MHz)
reg diag_cmd0_seen_85 = 1'b0;
reg diag_cmd8_seen_85 = 1'b0;
reg diag_cmd4_seen_85 = 1'b0;
always @(posedge clk_85m) begin
    if (!pll_lock) begin
        diag_cmd0_seen_85 <= 1'b0;
        diag_cmd8_seen_85 <= 1'b0;
        diag_cmd4_seen_85 <= 1'b0;
    end else if (mcu_sys_strobe && mcu_start_fast) begin
        if (mcu_data_out_fast == 8'h00) diag_cmd0_seen_85 <= 1'b1;
        if (mcu_data_out_fast == 8'h08) diag_cmd8_seen_85 <= 1'b1;
        if (mcu_data_out_fast == 8'h04) diag_cmd4_seen_85 <= 1'b1;
    end
end
(* syn_preserve = 1 *) reg diag_cmd0_seen_s1 = 1'b0;
reg diag_cmd0_seen_28 = 1'b0;
(* syn_preserve = 1 *) reg diag_cmd8_seen_s1 = 1'b0;
reg diag_cmd8_seen_28 = 1'b0;
(* syn_preserve = 1 *) reg diag_cmd4_seen_s1 = 1'b0;
reg diag_cmd4_seen_28 = 1'b0;
reg [22:0] led_hid_cnt = 23'd0;
reg [22:0] led_spi_cnt = 23'd0;
reg [22:0] led_osd_cnt = 23'd0;
reg diag_sys_seen_85 = 1'b0;
always @(posedge clk_85m) begin
    if (!pll_lock)
        diag_sys_seen_85 <= 1'b0;
    else if (mcu_sys_strobe)
        diag_sys_seen_85 <= 1'b1;
end
(* syn_preserve = 1 *) reg diag_sys_seen_s1 = 1'b0;
reg diag_sys_seen_28 = 1'b0;
reg diag_sdc_seen_28 = 1'b0;
reg diag_osd_seen_28 = 1'b0;
always @(posedge clk_28m) begin
    diag_cmd0_seen_s1 <= diag_cmd0_seen_85;
    diag_cmd0_seen_28 <= diag_cmd0_seen_s1;
    diag_cmd8_seen_s1 <= diag_cmd8_seen_85;
    diag_cmd8_seen_28 <= diag_cmd8_seen_s1;
    diag_cmd4_seen_s1 <= diag_cmd4_seen_85;
    diag_cmd4_seen_28 <= diag_cmd4_seen_s1;
    diag_sys_seen_s1  <= diag_sys_seen_85;
    diag_sys_seen_28  <= diag_sys_seen_s1;
    if (!pll_lock) begin
        diag_sdc_seen_28 <= 1'b0;
        diag_osd_seen_28 <= 1'b0;
    end else begin
        if (mcu_sdc_strobe) diag_sdc_seen_28 <= 1'b1;
        if (mcu_osd_strobe) diag_osd_seen_28 <= 1'b1;
    end
    if (mcu_hid_strobe)                         led_hid_cnt <= 23'd5_600_000;
    else if (led_hid_cnt != 23'd0)              led_hid_cnt <= led_hid_cnt - 23'd1;

    if (!spi_csn || mcu_sys_strobe)             led_spi_cnt <= 23'd5_600_000;
    else if (led_spi_cnt != 23'd0)              led_spi_cnt <= led_spi_cnt - 23'd1;

    if (mcu_osd_strobe || mcu_sdc_strobe)       led_osd_cnt <= 23'd5_600_000;
    else if (led_osd_cnt != 23'd0)              led_osd_cnt <= led_osd_cnt - 23'd1;
end

// Gruen (V13 hat keinen Vorwiderstand) auf ~3% PWM dimmen, damit Rot/Blau nicht ueberstrahlt werden
wire diag_green_pwm = (diag_slot_cnt[15:11] == 5'd0);

// Sticky SPI-Stufen-Diagnose, streng exklusiv (immer nur 1 Farbe an, ohne diag_crc_ok):
//   Blau  (leds[0]) : mcu_osd_strobe (F12-OSD, Target 2) empfangen
//   Rot   (leds[1]) : mcu_sdc_strobe (SD-Karte, Target 3) empfangen, noch kein OSD
//   Gruen (leds[2]) : mcu_sys_strobe (sysctrl / amiga.xml, Target 0), noch kein SD/OSD
//   AUS             : nicht einmal mcu_sys_strobe empfangen
`ifdef SPR_USE_DDR3
// Target-0 Sub-Stufen + SPI-Diagnose (streng exklusiv, Gruen nie mit Rot/Blau gemischt):
//   AUS             : ddr3_calib = 0 oder noch kein mcu_sys_strobe
//   GRUEN (~3% PWM) : mcu_sys_strobe gesehen, aber KEIN CMD 8 -> CMD 0 (0x5C 0x42) gescheitert!
//   ROT dauerhaft   : CMD 8 (amiga.xml) gesehen, aber KEIN CMD 4 -> amiga.xml (932 B) gescheitert!
//   ROT blinkend    : CMD 4 (config) gesehen, aber KEIN sd_card -> XML OK, haengt vor Target 3!
//   BLAU blinkend   : Target 3 (sd_card) gesehen, aber KEIN OSD -> haengt in sd_card!
//   BLAU dauerhaft  : Target 2 (OSD) gesehen -> OSD aktiv!
(* syn_preserve = 1 *) reg ddr3_lock_s1 = 1'b0;
reg ddr3_lock_28 = 1'b0;
(* syn_preserve = 1 *) reg ddr3_calib_s1 = 1'b0;
reg ddr3_calib_28 = 1'b0;
always @(posedge clk_28m) begin
    ddr3_lock_s1  <= ddr3_pll_lock;
    ddr3_lock_28  <= ddr3_lock_s1;
    ddr3_calib_s1 <= ddr3_init_calib_complete;
    ddr3_calib_28 <= ddr3_calib_s1;
end
wire diag_blue_on   = ddr3_calib_28 && (diag_osd_seen_28 || (diag_sdc_seen_28 && diag_slot_cnt[23]));
wire diag_red_on    = ddr3_calib_28 && !diag_osd_seen_28 && !diag_sdc_seen_28 &&
                      ((diag_cmd4_seen_28 && diag_slot_cnt[23]) || (!diag_cmd4_seen_28 && diag_cmd8_seen_28));
wire diag_green_on  = ddr3_calib_28 && !diag_osd_seen_28 && !diag_sdc_seen_28 &&
                      !diag_cmd4_seen_28 && !diag_cmd8_seen_28 && diag_sys_seen_28 && diag_green_pwm;
`else
wire diag_blue_on   = diag_osd_seen_28;
wire diag_red_on    = !diag_osd_seen_28 && diag_sdc_seen_28;
wire diag_green_on  = !diag_osd_seen_28 && !diag_sdc_seen_28 && diag_sys_seen_28 && diag_green_pwm;
`endif

// Tang Console 138K LED-Polaritaet (hardware-verifiziert):
// leds[0] (G11/Blau) & leds[1] (U12/Rot): Active-HIGH (1 = AN, 0 = AUS)
// leds[2] (V13/Gruen):                    Active-LOW  (0 = AN, 1 = AUS)
assign leds[0] = diag_blue_on;
assign leds[1] = diag_red_on;
assign leds[2] = !diag_green_on;

endmodule

// To match emacs with gw_ide default
// Local Variables:
// tab-width: 4
// End:
