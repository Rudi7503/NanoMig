`timescale 1ns/1ps

// Compile only in simulation, without the generated Gowin modules.
// The stand-ins expose the reset pins and drive lock/calibration separately.
// No PHY training, memory timing or response from a real DDR chip is modeled.
module Gowin_PLL(
    input clkin, init_clk, reset, enclk0, enclk1, enclk2,
    output clkout0, clkout1, clkout2, lock
);
    reg locked = 0;
    assign lock = locked && !reset;
    assign clkout2 = clkin && lock;
endmodule

module DDR3_Memory_Interface_Top(
    input clk, memory_clk, pll_lock, rst_n,
    output pll_stop, clk_out, ddr_rst, init_calib_complete,
    output cmd_ready, wr_data_rdy, rd_data_valid, rd_data_end, sr_ack, ref_ack,
    output [255:0] rd_data,
    input [2:0] cmd, input cmd_en, input [28:0] addr,
    input [255:0] wr_data, input wr_data_en, wr_data_end,
    input [31:0] wr_data_mask, input sr_req, ref_req, burst,
    output [14:0] O_ddr_addr, output [2:0] O_ddr_ba,
    output O_ddr_cs_n, O_ddr_ras_n, O_ddr_cas_n, O_ddr_we_n,
    output O_ddr_clk, O_ddr_clk_n, O_ddr_cke, O_ddr_odt, O_ddr_reset_n,
    output [3:0] O_ddr_dqm, inout [31:0] IO_ddr_dq,
    inout [3:0] IO_ddr_dqs, IO_ddr_dqs_n
);
    reg trained = 0, ui = 0;
    always #5 ui = ~ui;
    assign clk_out = ui && pll_lock && rst_n;
    assign pll_stop = 1'b1;
    assign init_calib_complete = trained && pll_lock && rst_n;
    assign ddr_rst = !init_calib_complete;
    assign cmd_ready = init_calib_complete;
    assign wr_data_rdy = init_calib_complete;
    assign rd_data_valid = 0;
    assign rd_data_end = 0;
    assign rd_data = 0;
endmodule

module tb_ddr3_startup;
    reg refclk = 0, render = 0, pin_n = 1, spr_n = 0, write = 0;
    always #10 refclk = ~refclk;
    always #5.842 render = ~render;
    wire busy, done, waitreq, lock, calibrated, ui;
    ddr3_sprite_subsystem dut(
        .clk_50m(refclk), .rst_n(pin_n), .clk_render(render), .spr_rst_n(spr_n),
        .avm_address(32'd0), .avm_burstcount(4'd4), .avm_read(1'b0),
        .avm_waitrequest(waitreq), .wr_req(write), .wr_byte_addr(30'd8),
        .wr_data(64'h0123456789abcdef), .wr_busy(busy), .wr_done_pulse(done),
        .ddr3_pll_lock(lock), .ddr3_init_calib_complete(calibrated), .ui_clk_out(ui)
    );
    integer transfers = 0, acks = 0, releases = 0;
    time edge_time;
    always @(posedge refclk) edge_time = $time;
    always @(posedge dut.u_ddr3.rst_n) begin
        if ($time != edge_time) $fatal(1, "asynchronous release");
        releases = releases + 1;
    end
    always @(posedge ui) begin
        if (dut.cmd_en && dut.cmd_ready) begin
            if (dut.cmd !== 0 || !dut.wr_data_en || dut.wr_data_mask !== 32'hffff00ff ||
                dut.wr_data_256[127:64] !== 64'h0123456789abcdef)
                $fatal(1, "wrong upload");
            transfers = transfers + 1;
        end
    end
    always @(posedge render) if (done) acks = acks + 1;

    task automatic check_reset(input bit asserted);
        if (dut.u_ddr3_pll.reset !== asserted || dut.u_ddr3.rst_n !== !asserted)
            $fatal(1, "unexpected PLL or controller reset at %t", $time);
    endtask
    task automatic check_start;
        begin
            // Two synchronizer edges, then a full 16-bit count.
            repeat (65537) begin
                @(posedge refclk); #1; check_reset(1);
            end
            @(posedge refclk); #1; check_reset(0);
            if (lock !== 0 || calibrated !== 0 || busy !== 1 || waitreq !== 1)
                $fatal(1, "not blocked without lock");
        end
    endtask

    initial begin
        #1; check_reset(1); // pulled up permanently, no button press
        #50; spr_n = 1;
    end
    initial begin
        check_start;
        repeat (8) @(negedge refclk);
        dut.u_ddr3_pll.locked = 1;
        repeat (12) @(negedge render);
        if (lock !== 1 || calibrated !== 0 || busy !== 1 || waitreq !== 1)
            $fatal(1, "lock alone must not release the adapter");
        dut.u_ddr3.trained = 1;
        repeat (6) @(negedge render);
        if (busy !== 0 || waitreq !== 0) $fatal(1, "adapter did not become ready");
        write = 1;
        @(negedge render); write = 0;
        repeat (32) @(negedge render);
        if (transfers != 1 || acks != 1 || busy !== 0) $fatal(1, "upload incomplete");
        repeat (65540) @(negedge refclk);
        check_reset(0);
        // Reassert between clock edges while idle. Bounce late in the count.
        #3; pin_n = 0; #1; check_reset(1);
        dut.u_ddr3.trained = 0;
        dut.u_ddr3_pll.locked = 0;
        #2; pin_n = 1;
        repeat (65536) @(negedge refclk);
        #2; pin_n = 0; #1; check_reset(1); #3; pin_n = 1;
        check_start;
        if (releases != 2 || transfers != 1 || acks != 1) $fatal(1, "unexpected pulse");
        $display("PASS: cold start, independent release, lock without calibration, upload, hold and reset bounce");
        $finish;
    end
    initial #6000000 $fatal(1, "timeout");
endmodule
