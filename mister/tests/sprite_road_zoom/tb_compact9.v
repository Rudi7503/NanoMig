`timescale 1ns / 1ps
module tb_compact9;
    reg clk = 0;
    always #5.84 clk = ~clk;
    reg rst_n = 0;
    reg reg_we = 0;
    reg [3:0] reg_addr = 0;
    reg [15:0] reg_wdata = 0;
    reg vblank_pulse = 0;
    reg start_line = 0;
    reg signed [11:0] cur_y = 0;
    reg render_ready = 1;
    reg stream_ack = 1;

    wire [31:0] avm_address;
    wire [3:0] avm_burstcount;
    wire avm_read;
    reg avm_waitrequest = 0;
    reg [63:0] avm_readdata = 0;
    reg avm_readdatavalid = 0;

    sprite_engine_dma dut (
        .clk(clk), .rst_n(rst_n),
        .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata),
        .vblank_pulse(vblank_pulse), .start_line(start_line), .cur_y(cur_y),
        .render_ready(render_ready), .stream_ack(stream_ack),
        .avm_address(avm_address), .avm_burstcount(avm_burstcount),
        .avm_read(avm_read), .avm_waitrequest(avm_waitrequest),
        .avm_readdata(avm_readdata), .avm_readdatavalid(avm_readdatavalid)
    );

    reg [63:0] mem64 [0:255];
    reg [31:0] rd_addr_q = 0;
    reg [3:0] rd_rem = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            avm_readdatavalid <= 0; rd_rem <= 0;
        end else begin
            avm_readdatavalid <= 0;
            if (avm_read && !avm_waitrequest) begin
                rd_addr_q <= avm_address;
                rd_rem <= avm_burstcount;
            end else if (rd_rem != 0) begin
                avm_readdata <= mem64[rd_addr_q[10:3]];
                avm_readdatavalid <= 1;
                rd_addr_q <= rd_addr_q + 8;
                rd_rem <= rd_rem - 1;
            end
        end
    end

    task put_desc(input integer idx, input signed [15:0] yp, input [15:0] h, input [31:0] tag_ptr);
        begin
            mem64[128 + idx*2 + 0] = {yp, 16'sd200, tag_ptr};
            mem64[128 + idx*2 + 1] = {h, 8'd2, 8'd7, 8'hC0, 8'hFF, 16'h0000};
        end
    endtask

    integer i;
    initial begin
        for (i = 0; i < 256; i = i + 1) mem64[i] = 64'd0;
        // User's exact 9-slot example at 0x400 (word index 128):
        // 0: Strasse (vpos=44, h=256) -> active at y=70
        put_desc(0, 16'sd44,  16'd256, 32'h0001_0000);
        // 1: Ende! (vpos=50, h=10 -> ends at 60)
        put_desc(1, 16'sd50,  16'd10,  32'h0002_0000);
        // 2+3: Aktiv (vpos=55, h=100; vpos=58, h=100)
        put_desc(2, 16'sd55,  16'd100, 32'h0003_0000);
        put_desc(3, 16'sd58,  16'd100, 32'h0004_0000);
        // 4+5+6: Ende! (vpos=60..64, h=5 -> end at 65..69)
        put_desc(4, 16'sd60,  16'd5,   32'h0005_0000);
        put_desc(5, 16'sd62,  16'd5,   32'h0006_0000);
        put_desc(6, 16'sd64,  16'd5,   32'h0007_0000);
        // 7+8: Aktiv later (vpos=120, 130 -> Y-Early-Out at y=70, compacted via S_COMPACT_TAIL!)
        put_desc(7, 16'sd120, 16'd100, 32'h0008_0000);
        put_desc(8, 16'sd130, 16'd100, 32'h0009_0000);
        // 9: Sentinel
        put_desc(9, 16'sd0,   16'd0,   32'h0000_0000);

        #50; rst_n = 1; #50;
        @(posedge clk); reg_we <= 1; reg_addr <= 0; reg_wdata <= 16'h0000;
        @(posedge clk); reg_addr <= 1; reg_wdata <= 16'h0400;
        @(posedge clk); reg_addr <= 2; reg_wdata <= 16'h0009; // engine_en=1, y_sorted_en=1
        @(posedge clk); reg_we <= 0;
        @(posedge clk); vblank_pulse <= 1; @(posedge clk); vblank_pulse <= 0;
        repeat (200) @(posedge clk); // Let prefetch load all 9 descriptors

        // Run line y=70
        cur_y <= 12'sd70;
        @(posedge clk); start_line <= 1; @(posedge clk); start_line <= 0;
        repeat (1000) @(posedge clk);

        $display("COMPACT9: desc_count=%0d list_end=%b", dut.desc_count, dut.desc_list_end);
        for (i = 0; i < dut.desc_count; i = i + 1) begin
            $display("  slot[%0d]: y=%0d ptr=%h h=%0d", i,
                     $signed(dut.desc_bram[i*2][63:48]),
                     dut.desc_bram[i*2][31:0],
                     dut.desc_bram[i*2+1][63:48]);
        end

        if (dut.desc_count == 5 &&
            dut.desc_bram[0][31:0] == 32'h0001_0000 &&
            dut.desc_bram[2][31:0] == 32'h0003_0000 &&
            dut.desc_bram[4][31:0] == 32'h0004_0000 &&
            dut.desc_bram[6][31:0] == 32'h0008_0000 &&
            dut.desc_bram[8][31:0] == 32'h0009_0000)
            $display("PASS: 9-slot compaction exact!");
        else
            $display("FAIL: unexpected compaction result!");
        $finish;
    end
endmodule
