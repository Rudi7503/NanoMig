// ====================================================================
//  pll_720p.v — Tang Console 138K (GW5AST-138C) Native 1280x720p PLL
//  Input:  50.000 MHz
//  PFD:    50 / 2 = 25.000 MHz (spec: 19..81.25 MHz)
//  VCO:    25 * (29 + 6/8) = 743.750 MHz (spec: 650..1300 MHz)
//  CLKOUT0: 743.750 / 2 = 371.875 MHz (50% duty cycle, OSER10 FCLK)
//  /5 via CLKDIV -> 74.375 MHz pixel clock (+0.168% vs 74.25 MHz CEA-861)
//    -> 720p50 = 50.08 Hz, 720p60 = 60.10 Hz
// ====================================================================

module pll_720p (
    input  wire clkin,
    input  wire init_clk,
    output wire clkout0,
    output wire lock
);
    wire [5:0] icpsel;
    wire [2:0] lpfres;
    wire       pll_lock;
    wire       pll_rst;

    pll_720p_MOD u_pll (
        .clkout0 (clkout0),
        .lock    (pll_lock),
        .clkin   (clkin),
        .reset   (pll_rst),
        .icpsel  (icpsel),
        .lpfres  (lpfres),
        .lpfcap  (2'b00)
    );

    PLL_INIT #(
        .CLK_PERIOD (20),
        .MULTI_FAC  (30)
    ) u_pll_init (
        .CLKIN  (init_clk),
        .I_RST  (1'b0),
        .O_RST  (pll_rst),
        .PLLLOCK(pll_lock),
        .O_LOCK (lock),
        .ICPSEL (icpsel),
        .LPFRES (lpfres)
    );
endmodule

module pll_720p_MOD (
    output wire       lock,
    output wire       clkout0,
    input  wire       clkin,
    input  wire       reset,
    input  wire [5:0] icpsel,
    input  wire [2:0] lpfres,
    input  wire [1:0] lpfcap
);
    wire clkout1, clkout2, clkout3, clkout4, clkout5, clkout6, clkfbout;
    wire gw_vcc = 1'b1;
    wire gw_gnd = 1'b0;

    PLL PLL_inst (
        .LOCK        (lock),
        .CLKOUT0     (clkout0),
        .CLKOUT1     (clkout1),
        .CLKOUT2     (clkout2),
        .CLKOUT3     (clkout3),
        .CLKOUT4     (clkout4),
        .CLKOUT5     (clkout5),
        .CLKOUT6     (clkout6),
        .CLKFBOUT    (clkfbout),
        .CLKIN       (clkin),
        .CLKFB       (gw_gnd),
        .RESET       (reset),
        .PLLPWD      (gw_gnd),
        .RESET_I     (gw_gnd),
        .RESET_O     (gw_gnd),
        .FBDSEL      (6'd0),
        .IDSEL       (6'd0),
        .MDSEL       (7'd0),
        .MDSEL_FRAC  (3'd0),
        .ODSEL0      (7'd0),
        .ODSEL0_FRAC (3'd0),
        .ODSEL1      (7'd0),
        .ODSEL2      (7'd0),
        .ODSEL3      (7'd0),
        .ODSEL4      (7'd0),
        .ODSEL5      (7'd0),
        .ODSEL6      (7'd0),
        .DT0         (4'd0),
        .DT1         (4'd0),
        .DT2         (4'd0),
        .DT3         (4'd0),
        .ICPSEL      (icpsel),
        .LPFRES      (lpfres),
        .LPFCAP      (lpfcap),
        .PSSEL       (3'd0),
        .PSDIR       (gw_gnd),
        .PSPULSE     (gw_gnd),
        .ENCLK0      (gw_vcc),
        .ENCLK1      (gw_gnd),
        .ENCLK2      (gw_gnd),
        .ENCLK3      (gw_gnd),
        .ENCLK4      (gw_gnd),
        .ENCLK5      (gw_gnd),
        .ENCLK6      (gw_gnd),
        .SSCPOL      (gw_gnd),
        .SSCON       (gw_gnd),
        .SSCMDSEL    (7'd0),
        .SSCMDSEL_FRAC(3'd0)
    );

    defparam PLL_inst.FCLKIN         = "50";
    defparam PLL_inst.IDIV_SEL       = 2;
    defparam PLL_inst.FBDIV_SEL      = 1;
    defparam PLL_inst.MDIV_SEL       = 29;
    defparam PLL_inst.MDIV_FRAC_SEL  = 6;
    defparam PLL_inst.ODIV0_SEL      = 2;
    defparam PLL_inst.ODIV0_FRAC_SEL = 0;
    defparam PLL_inst.ODIV1_SEL      = 8;
    defparam PLL_inst.ODIV2_SEL      = 8;
    defparam PLL_inst.ODIV3_SEL      = 8;
    defparam PLL_inst.ODIV4_SEL      = 8;
    defparam PLL_inst.ODIV5_SEL      = 8;
    defparam PLL_inst.ODIV6_SEL      = 8;
    defparam PLL_inst.CLKOUT0_EN     = "TRUE";
    defparam PLL_inst.CLKOUT1_EN     = "FALSE";
    defparam PLL_inst.CLKOUT2_EN     = "FALSE";
    defparam PLL_inst.CLKOUT3_EN     = "FALSE";
    defparam PLL_inst.CLKOUT4_EN     = "FALSE";
    defparam PLL_inst.CLKOUT5_EN     = "FALSE";
    defparam PLL_inst.CLKOUT6_EN     = "FALSE";
    defparam PLL_inst.CLKFB_SEL      = "INTERNAL";
    defparam PLL_inst.CLKOUT0_DT_DIR = 1'b1;
    defparam PLL_inst.CLKOUT1_DT_DIR = 1'b1;
    defparam PLL_inst.CLKOUT2_DT_DIR = 1'b1;
    defparam PLL_inst.CLKOUT3_DT_DIR = 1'b1;
    defparam PLL_inst.CLKOUT0_DT_STEP = 0;
    defparam PLL_inst.CLKOUT1_DT_STEP = 0;
    defparam PLL_inst.CLKOUT2_DT_STEP = 0;
    defparam PLL_inst.CLKOUT3_DT_STEP = 0;
    defparam PLL_inst.CLK0_IN_SEL    = 1'b0;
    defparam PLL_inst.CLK0_OUT_SEL   = 1'b0;
    defparam PLL_inst.CLK1_IN_SEL    = 1'b0;
    defparam PLL_inst.CLK1_OUT_SEL   = 1'b0;
    defparam PLL_inst.CLK2_IN_SEL    = 1'b0;
    defparam PLL_inst.CLK2_OUT_SEL   = 1'b0;
    defparam PLL_inst.CLK3_IN_SEL    = 1'b0;
    defparam PLL_inst.CLK3_OUT_SEL   = 1'b0;
    defparam PLL_inst.CLK4_IN_SEL    = 2'b00;
    defparam PLL_inst.CLK4_OUT_SEL   = 1'b0;
    defparam PLL_inst.CLK5_IN_SEL    = 1'b0;
    defparam PLL_inst.CLK5_OUT_SEL   = 1'b0;
    defparam PLL_inst.CLK6_IN_SEL    = 1'b0;
    defparam PLL_inst.CLK6_OUT_SEL   = 1'b0;
    defparam PLL_inst.DYN_DPA_EN     = "FALSE";
    defparam PLL_inst.CLKOUT0_PE_COARSE = 0;
    defparam PLL_inst.CLKOUT0_PE_FINE   = 0;
    defparam PLL_inst.DYN_PE0_SEL    = "FALSE";
    defparam PLL_inst.DYN_PE1_SEL    = "FALSE";
    defparam PLL_inst.DYN_PE2_SEL    = "FALSE";
    defparam PLL_inst.DYN_PE3_SEL    = "FALSE";
    defparam PLL_inst.DYN_PE4_SEL    = "FALSE";
    defparam PLL_inst.DYN_PE5_SEL    = "FALSE";
    defparam PLL_inst.DYN_PE6_SEL    = "FALSE";
    defparam PLL_inst.DE0_EN         = "FALSE";
    defparam PLL_inst.DE1_EN         = "FALSE";
    defparam PLL_inst.DE2_EN         = "FALSE";
    defparam PLL_inst.DE3_EN         = "FALSE";
    defparam PLL_inst.DE4_EN         = "FALSE";
    defparam PLL_inst.DE5_EN         = "FALSE";
    defparam PLL_inst.DE6_EN         = "FALSE";
    defparam PLL_inst.RESET_I_EN     = "FALSE";
    defparam PLL_inst.RESET_O_EN     = "FALSE";
    defparam PLL_inst.ICP_SEL        = 6'bXXXXXX;
    defparam PLL_inst.LPF_RES        = 3'bXXX;
    defparam PLL_inst.LPF_CAP        = 2'b00;
    defparam PLL_inst.SSC_EN         = "FALSE";
    defparam PLL_inst.DYN_IDIV_SEL   = "FALSE";
    defparam PLL_inst.DYN_FBDIV_SEL  = "FALSE";
    defparam PLL_inst.DYN_MDIV_SEL   = "FALSE";
    defparam PLL_inst.DYN_ODIV0_SEL  = "FALSE";
    defparam PLL_inst.DYN_ODIV1_SEL  = "FALSE";
    defparam PLL_inst.DYN_ODIV2_SEL  = "FALSE";
    defparam PLL_inst.DYN_ODIV3_SEL  = "FALSE";
    defparam PLL_inst.DYN_ODIV4_SEL  = "FALSE";
    defparam PLL_inst.DYN_ODIV5_SEL  = "FALSE";
    defparam PLL_inst.DYN_ODIV6_SEL  = "FALSE";
    defparam PLL_inst.DYN_DT0_SEL    = "FALSE";
    defparam PLL_inst.DYN_DT1_SEL    = "FALSE";
    defparam PLL_inst.DYN_DT2_SEL    = "FALSE";
    defparam PLL_inst.DYN_DT3_SEL    = "FALSE";
    defparam PLL_inst.DYN_ICP_SEL    = "TRUE";
    defparam PLL_inst.DYN_LPF_SEL    = "TRUE";
endmodule
