`timescale 1ns / 1ps

module tb_option_b_upload;
    reg clk_render = 0;
    reg clk_sys    = 0;
    reg rst_n      = 0;

    always #5.0   clk_render = ~clk_render; // 100 MHz
    always #17.5  clk_sys    = ~clk_sys;    // 28.57 MHz

    reg        reg_cs    = 0;
    reg        reg_we    = 0;
    reg [3:0]  reg_addr  = 0;
    reg [15:0] reg_wdata = 0;
    wire [15:0] reg_rdata;

    wire [31:0] avm_address;
    wire [3:0]  avm_burstcount;
    wire        avm_read;
    wire [23:0] out_rgb;

    wire        ext_wr_req;
    wire [29:0] ext_wr_byte_addr;
    wire [63:0] ext_wr_data;
    reg         ext_wr_busy       = 0;
    reg         ext_wr_done_pulse = 0;

    sprite_engine dut (
        .clk_render        (clk_render),
        .clk_sys           (clk_sys),
        .clk_vid           (clk_sys),
        .rst_n             (rst_n),
        .reg_cs            (reg_cs),
        .reg_we            (reg_we),
        .reg_addr          (reg_addr),
        .reg_wdata         (reg_wdata),
        .reg_rdata         (reg_rdata),
        .vblank_pulse      (1'b0),
        .line_swap_pulse   (1'b0),
        .scanline_y        (12'sd0),
        .vid_x             (11'd0),
        .vid_read_en       (1'b0),
        .clip_xmax         (11'd639),
        .amiga_rgb         (24'd0),
        .sprsel_aligned    (1'b0),
        .pf_front_opaque   (1'b0),
        .pf_any_opaque     (1'b0),
        .blank_n           (1'b1),
        .avm_address       (avm_address),
        .avm_burstcount    (avm_burstcount),
        .avm_read          (avm_read),
        .avm_waitrequest   (1'b0),
        .avm_readdata      (64'd0),
        .avm_readdatavalid (1'b0),
        .ext_wr_cap        (1'b1),
        .ext_wr_busy       (ext_wr_busy),
        .ext_wr_done_pulse (ext_wr_done_pulse),
        .ext_wr_req        (ext_wr_req),
        .ext_wr_byte_addr  (ext_wr_byte_addr),
        .ext_wr_data       (ext_wr_data),
        .out_rgb           (out_rgb)
    );

    integer req_cnt = 0;
    reg [29:0] cap_addr [0:3];
    reg [63:0] cap_data [0:3];

    always @(posedge clk_render) begin
        ext_wr_done_pulse <= 1'b0;
        if (ext_wr_req) begin
            cap_addr[req_cnt] <= ext_wr_byte_addr;
            cap_data[req_cnt] <= ext_wr_data;
            req_cnt <= req_cnt + 1;
            ext_wr_busy <= 1'b1;
            repeat (3) @(posedge clk_render);
            ext_wr_busy <= 1'b0;
            ext_wr_done_pulse <= 1'b1;
        end
    end

    task reg_write(input [3:0] a, input [15:0] d);
        begin
            @(posedge clk_sys);
            reg_cs <= 1; reg_we <= 1; reg_addr <= a; reg_wdata <= d;
            @(posedge clk_sys);
            reg_cs <= 0; reg_we <= 0;
            @(posedge clk_sys);
        end
    endtask

    task reg_read(input [3:0] a, output [15:0] d);
        begin
            @(posedge clk_sys);
            reg_cs <= 1; reg_we <= 0; reg_addr <= a;
            #2;
            d = reg_rdata;
            @(posedge clk_sys);
            reg_cs <= 0;
            @(posedge clk_sys);
        end
    endtask

    reg [15:0] st;
    initial begin
        repeat (6) @(posedge clk_sys);
        rst_n <= 1;
        repeat (6) @(posedge clk_sys);

        // 1. Check capability bit 2
        reg_read(4'd6, st);
        if (st[2] !== 1'b1) begin
            $display("FAIL: SPR_STATUS[2] cap=%b expected 1", st[2]);
            $finish;
        end

        // 2. Sync phase by reading $DFF83C (4'd14), then set addr = 30'h0123_4568
        reg_read(4'd14, st);
        reg_write(4'd14, 16'h0123);
        reg_write(4'd14, 16'h4568);

        // 3. Stream 8 x 16-bit BE words (2 x 64-bit commits: 0x01234568, 0x01234570)
        reg_write(4'd15, 16'h1122);
        reg_write(4'd15, 16'h3344);
        reg_write(4'd15, 16'h5566);
        reg_write(4'd15, 16'h7788);
        repeat (12) @(posedge clk_sys);
        reg_read(4'd6, st);
        if (st[4] !== 1'b1 || st[3] !== 1'b0) begin
            $display("FAIL: after burst 0, SPR_STATUS=%h (expected done=1 busy=0)", st);
            $finish;
        end

        reg_write(4'd15, 16'hAABB);
        reg_write(4'd15, 16'hCCDD);
        reg_write(4'd15, 16'hEEFF);
        reg_write(4'd15, 16'h0102);
        repeat (12) @(posedge clk_sys);

        if (req_cnt !== 2) begin
            $display("FAIL: req_cnt=%0d expected 2", req_cnt);
            $finish;
        end
        if (cap_addr[0] !== 30'h01234568 || cap_data[0] !== 64'h1122334455667788) begin
            $display("FAIL: burst 0 addr=%h data=%h", cap_addr[0], cap_data[0]);
            $finish;
        end
        if (cap_addr[1] !== 30'h01234570 || cap_data[1] !== 64'hAABBCCDDEEFF0102) begin
            $display("FAIL: burst 1 addr=%h data=%h", cap_addr[1], cap_data[1]);
            $finish;
        end

        $display("PASS: Option-B upload DMA ($DFF83C/$DFF83E + SPR_STATUS[4:2] + BE auto-inc) OK!");
        $finish;
    end
endmodule
