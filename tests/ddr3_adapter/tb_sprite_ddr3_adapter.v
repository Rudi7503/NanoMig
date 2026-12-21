`timescale 1ps / 1ps

module tb_sprite_ddr3_adapter;
    reg clk = 0;        // 85.59 MHz (~11.684 ns)
    reg ui_clk = 0;     // 100.00 MHz (10.000 ns)
    reg rst_n = 0;
    always #5842 clk    = ~clk;
    always #5000 ui_clk = ~ui_clk;

    reg  [31:0] avm_address = 0;
    reg         avm_read = 0;
    wire        avm_waitrequest;
    wire [63:0] avm_readdata;
    wire        avm_readdatavalid;

    reg         wr_req = 0;
    reg  [29:0] wr_byte_addr = 0;
    reg  [63:0] wr_data = 0;
    wire        wr_busy;
    wire        wr_done_pulse;

    reg         calib = 0;
    reg         cmd_rdy = 1;
    wire        cmd_en;
    wire [2:0]  cmd;
    wire [28:0] addr;
    reg         wr_data_rdy = 1;
    wire [255:0] wr_d;
    wire        wr_en;
    wire        wr_end;
    wire [31:0] wr_mask;
    reg  [255:0] rd_d = 0;
    reg         rd_v = 0;

    sprite_ddr3_adapter #(
        .DDR_ADDR_WIDTH(29),
        .ADDR_SHIFT(2),
        .WINDOW_BASE(32'h0000_0000)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .avm_address(avm_address), .avm_burstcount(4'd4),
        .avm_read(avm_read), .avm_waitrequest(avm_waitrequest),
        .avm_readdata(avm_readdata), .avm_readdatavalid(avm_readdatavalid),
        .wr_req(wr_req), .wr_byte_addr(wr_byte_addr), .wr_data(wr_data),
        .wr_busy(wr_busy), .wr_done_pulse(wr_done_pulse),
        .ddr3_ui_clk(ui_clk), .ddr3_init_calib_complete(calib),
        .ddr3_cmd_rdy(cmd_rdy), .ddr3_cmd_en(cmd_en), .ddr3_cmd(cmd),
        .ddr3_addr(addr), .ddr3_wr_data_rdy(wr_data_rdy),
        .ddr3_wr_data(wr_d), .ddr3_wr_data_en(wr_en), .ddr3_wr_data_end(wr_end),
        .ddr3_wr_data_mask(wr_mask),
        .ddr3_rd_data(rd_d), .ddr3_rd_data_valid(rd_v), .ddr3_rd_data_end(rd_v)
    );

    // Simple 256-bit DDR3 behavioral model (64 x 32-byte blocks = 2 KiB)
    reg [255:0] mem [0:63];
    reg [2:0]   rd_pipe_cnt = 0;
    reg [5:0]   rd_pipe_blk = 0;
    integer i, b;
    wire [5:0] blk_idx = addr[8:3]; // addr is 32-bit word addr -> /8 = 32-byte block

    always @(posedge ui_clk) begin
        rd_v <= 1'b0;
        if (cmd_en && cmd == 3'b000 && wr_en) begin
            for (b = 0; b < 32; b = b + 1) begin
                if (!wr_mask[b])
                    mem[blk_idx][b*8 +: 8] <= wr_d[b*8 +: 8];
            end
        end
        if (cmd_en && cmd == 3'b001) begin
            rd_pipe_blk <= blk_idx;
            rd_pipe_cnt <= 3'd4; // 4 ui_clk read latency
        end else if (rd_pipe_cnt != 3'd0) begin
            rd_pipe_cnt <= rd_pipe_cnt - 3'd1;
            if (rd_pipe_cnt == 3'd1) begin
                rd_d <= mem[rd_pipe_blk];
                rd_v <= 1'b1;
            end
        end
    end

    function [63:0] exp_word(input integer byte_addr);
        exp_word = 64'hA000_0000_0000_0000 | byte_addr;
    endfunction

    integer errs = 0;

    task do_write(input integer byte_addr, input [63:0] data);
        begin
            @(posedge clk);
            while (wr_busy) @(posedge clk);
            wr_byte_addr <= byte_addr;
            wr_data      <= data;
            wr_req       <= 1'b1;
            @(posedge clk);
            wr_req       <= 1'b0;
            while (!wr_done_pulse) @(posedge clk);
        end
    endtask

    task do_read_check(input integer byte_addr);
        integer got;
        reg [63:0] got_w [0:3];
        begin
            @(posedge clk);
            while (avm_waitrequest) @(posedge clk);
            avm_address <= byte_addr;
            avm_read    <= 1'b1;
            @(posedge clk);
            avm_read    <= 1'b0;
            got = 0;
            while (got < 4) begin
                @(posedge clk);
                if (avm_readdatavalid) begin
                    got_w[got] = avm_readdata;
                    got = got + 1;
                end
            end
            for (i = 0; i < 4; i = i + 1) begin
                if (got_w[i] !== exp_word(byte_addr + i*8)) begin
                    $display("FAIL addr=%0d beat=%0d got=%016h exp=%016h",
                             byte_addr, i, got_w[i], exp_word(byte_addr + i*8));
                    errs = errs + 1;
                end
            end
        end
    endtask

    initial begin
        for (i = 0; i < 64; i = i + 1) mem[i] = 256'd0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        // Verify waitrequest stays high before calibration completes
        if (avm_waitrequest !== 1'b1) begin
            $display("FAIL: waitrequest should be 1 before calib");
            errs = errs + 1;
        end
        calib = 1;
        repeat (8) @(posedge clk);

        // Write 16 consecutive 64-bit words (128 bytes = 4 blocks) via Option B write port
        for (i = 0; i < 16; i = i + 1)
            do_write(i * 8, exp_word(i * 8));

        // Read back aligned (+0) and unaligned (+8, +16, +24) across block boundaries!
        do_read_check(0);
        do_read_check(8);
        do_read_check(16);
        do_read_check(24);
        do_read_check(32);
        do_read_check(40);
        do_read_check(48);
        do_read_check(56);

        // Overwrite a single 64-bit lane and re-read
        do_write(24, 64'hDEAD_BEEF_CAFE_BABE);
        @(posedge clk);
        while (avm_waitrequest) @(posedge clk);
        avm_address <= 8;
        avm_read    <= 1'b1;
        @(posedge clk);
        avm_read    <= 1'b0;
        begin : lane_chk
            integer k;
            k = 0;
            while (k < 4) begin
                @(posedge clk);
                if (avm_readdatavalid) begin
                    if (k == 2 && avm_readdata !== 64'hDEAD_BEEF_CAFE_BABE) begin
                        $display("FAIL lane overwrite got=%016h", avm_readdata);
                        errs = errs + 1;
                    end
                    if (k == 0 && avm_readdata !== exp_word(8))  errs = errs + 1;
                    if (k == 1 && avm_readdata !== exp_word(16)) errs = errs + 1;
                    if (k == 3 && avm_readdata !== exp_word(32)) errs = errs + 1;
                    k = k + 1;
                end
            end
        end

        if (errs == 0)
            $display("PASS: sprite_ddr3_adapter CDC + aligned/unaligned (+0/+8/+16/+24) + byte-lane write OK!");
        else
            $display("FAIL: %0d errors", errs);
        $finish;
    end
endmodule
