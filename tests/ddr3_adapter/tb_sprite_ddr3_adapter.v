`timescale 1ns / 1ps

module tb_sprite_ddr3_adapter;
    reg clk         = 0;
    reg ddr3_ui_clk = 0;
    reg rst_n       = 0;

    always #5.842 clk         = ~clk;          // 85.59 MHz
    always #5.000 ddr3_ui_clk = ~ddr3_ui_clk;  // 100.00 MHz

    reg  [31:0] avm_address    = 0;
    reg  [3:0]  avm_burstcount = 4'd4;
    reg         avm_read       = 0;
    wire        avm_waitrequest;
    wire [63:0] avm_readdata;
    wire        avm_readdatavalid;

    reg         wr_req       = 0;
    reg  [29:0] wr_byte_addr = 0;
    reg  [63:0] wr_data      = 0;
    wire        wr_busy;
    wire        wr_done_pulse;

    reg         ddr3_init_calib_complete = 0;
    reg         ddr3_cmd_rdy             = 1;
    wire        ddr3_cmd_en;
    wire [2:0]  ddr3_cmd;
    wire [28:0] ddr3_addr;
    reg         ddr3_wr_data_rdy         = 1;
    wire [255:0] ddr3_wr_data;
    wire        ddr3_wr_data_en;
    wire        ddr3_wr_data_end;
    wire [31:0] ddr3_wr_data_mask;
    reg  [255:0] ddr3_rd_data            = 0;
    reg         ddr3_rd_data_valid       = 0;
    reg         ddr3_rd_data_end         = 0;

    sprite_ddr3_adapter #(
        .DDR_ADDR_WIDTH (29),
        .ADDR_SHIFT     (2),
        .WINDOW_BASE    (32'h4000_0000)
    ) dut (
        .clk                      (clk),
        .rst_n                    (rst_n),
        .avm_address              (avm_address),
        .avm_burstcount           (avm_burstcount),
        .avm_read                 (avm_read),
        .avm_waitrequest          (avm_waitrequest),
        .avm_readdata             (avm_readdata),
        .avm_readdatavalid        (avm_readdatavalid),
        .wr_req                   (wr_req),
        .wr_byte_addr             (wr_byte_addr),
        .wr_data                  (wr_data),
        .wr_busy                  (wr_busy),
        .wr_done_pulse            (wr_done_pulse),
        .ddr3_ui_clk              (ddr3_ui_clk),
        .ddr3_init_calib_complete (ddr3_init_calib_complete),
        .ddr3_cmd_rdy             (ddr3_cmd_rdy),
        .ddr3_cmd_en              (ddr3_cmd_en),
        .ddr3_cmd                 (ddr3_cmd),
        .ddr3_addr                (ddr3_addr),
        .ddr3_wr_data_rdy         (ddr3_wr_data_rdy),
        .ddr3_wr_data             (ddr3_wr_data),
        .ddr3_wr_data_en          (ddr3_wr_data_en),
        .ddr3_wr_data_end         (ddr3_wr_data_end),
        .ddr3_wr_data_mask        (ddr3_wr_data_mask),
        .ddr3_rd_data             (ddr3_rd_data),
        .ddr3_rd_data_valid       (ddr3_rd_data_valid),
        .ddr3_rd_data_end         (ddr3_rd_data_end)
    );

    // 256-bit backing store: 256 blocks (8 KiB) + independent neighbor pattern
    reg [255:0] mem [0:255];
    integer i;

    integer rd_cmd_cnt     = 0;
    integer wr_cmd_cnt     = 0;
    integer wr_data_cnt    = 0;
    integer avm_accept_cnt = 0;
    integer avm_valid_cnt  = 0;
    integer wr_done_cnt    = 0;

    // Stall injection controls
    integer drop_cmd_rdy_on_nth  = -1; // 1-based cmd_en sight counter
    integer drop_data_rdy_on_nth = -1;
    integer cmd_seen_cnt         = 0;
    integer data_seen_cnt        = 0;
    reg     rand_rdy             = 0;
    integer lfsr                 = 32'hACE1_1234;

    // Read response delay queue (simple single pending)
    reg         rd_pend     = 0;
    integer     rd_delay    = 0;
    reg [7:0]   rd_pend_blk = 0;

    // Strict Gowin UI handshake model: accept ONLY on (en && rdy)
    always @(posedge ddr3_ui_clk) begin
        ddr3_rd_data_valid <= 1'b0;
        ddr3_rd_data_end   <= 1'b0;

        if (ddr3_cmd_en) begin
            if (^ddr3_addr === 1'bx) begin
                $display("FAIL: X detected on ddr3_addr = %b", ddr3_addr);
                $finish;
            end
        end

        if (ddr3_cmd_en && ddr3_cmd_rdy) begin
            if (ddr3_cmd == 3'b001) begin
                rd_cmd_cnt  <= rd_cmd_cnt + 1;
                rd_pend     <= 1'b1;
                rd_pend_blk <= ddr3_addr[10:3];
                rd_delay    <= 2;
            end else if (ddr3_cmd == 3'b000) begin
                wr_cmd_cnt  <= wr_cmd_cnt + 1;
            end
        end

        if (ddr3_wr_data_en && ddr3_wr_data_rdy) begin
            wr_data_cnt <= wr_data_cnt + 1;
            begin : wr_apply
                integer b;
                for (b = 0; b < 32; b = b + 1) begin
                    if (!ddr3_wr_data_mask[b])
                        mem[ddr3_addr[10:3]][b*8 +: 8] <= ddr3_wr_data[b*8 +: 8];
                end
            end
        end

        if (rd_pend) begin
            if (rd_delay == 0) begin
                ddr3_rd_data       <= mem[rd_pend_blk];
                ddr3_rd_data_valid <= 1'b1;
                ddr3_rd_data_end   <= 1'b1;
                rd_pend            <= 1'b0;
            end else begin
                rd_delay <= rd_delay - 1;
            end
        end
    end

    // Optional ready-drop injection at negedge ui_clk
    always @(negedge ddr3_ui_clk) begin
        if (rand_rdy) begin
            lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
            ddr3_cmd_rdy     <= lfsr[0];
            ddr3_wr_data_rdy <= lfsr[1];
        end else begin
            ddr3_cmd_rdy     <= 1'b1;
            ddr3_wr_data_rdy <= 1'b1;
            if (ddr3_cmd_en) begin
                cmd_seen_cnt = cmd_seen_cnt + 1;
                if (cmd_seen_cnt == drop_cmd_rdy_on_nth)
                    ddr3_cmd_rdy <= 1'b0;
            end
            if (ddr3_wr_data_en) begin
                data_seen_cnt = data_seen_cnt + 1;
                if (data_seen_cnt == drop_data_rdy_on_nth)
                    ddr3_wr_data_rdy <= 1'b0;
            end
        end
    end

    // Track Avalon accepts & responses
    reg [63:0] got_words [0:63];
    always @(posedge clk) begin
        if (avm_read && !avm_waitrequest)
            avm_accept_cnt <= avm_accept_cnt + 1;
        if (avm_readdatavalid) begin
            got_words[avm_valid_cnt] <= avm_readdata;
            avm_valid_cnt <= avm_valid_cnt + 1;
        end
        if (wr_done_pulse)
            wr_done_cnt <= wr_done_cnt + 1;
    end

    task reset_all;
        begin
            rst_n = 0;
            avm_read = 0;
            wr_req = 0;
            ddr3_init_calib_complete = 0;
            rand_rdy = 0;
            drop_cmd_rdy_on_nth = -1;
            drop_data_rdy_on_nth = -1;
            cmd_seen_cnt = 0;
            data_seen_cnt = 0;
            rd_cmd_cnt = 0;
            wr_cmd_cnt = 0;
            wr_data_cnt = 0;
            avm_accept_cnt = 0;
            avm_valid_cnt = 0;
            wr_done_cnt = 0;
            rd_pend = 0;
            repeat (6) @(posedge clk);
            rst_n = 1;
            repeat (4) @(posedge clk);
        end
    endtask

    function [63:0] exp_word(input [9:0] byte_off);
        exp_word = mem[byte_off[9:5]][byte_off[4:3]*64 +: 64];
    endfunction

    integer off, w;

    initial begin
        for (i = 0; i < 256; i = i + 1)
            mem[i] = {
                64'h3000_0000_0000_0000 | (i << 4) | 64'h3,
                64'h2000_0000_0000_0000 | (i << 4) | 64'h2,
                64'h1000_0000_0000_0000 | (i << 4) | 64'h1,
                64'h0000_0000_0000_0000 | (i << 4) | 64'h0
            };

        // ------------------------------------------------------------
        // Test 1A: Drop ddr3_cmd_rdy for 1 cycle on +0 read
        // ------------------------------------------------------------
        reset_all();
        ddr3_init_calib_complete = 1;
        drop_cmd_rdy_on_nth = 1;
        repeat (5) @(posedge clk);
        @(negedge clk);
        avm_address = 32'h4000_0040; // block 2, +0
        avm_read    = 1;
        @(posedge clk);
        @(negedge clk);
        avm_read    = 0;
        repeat (60) @(posedge clk);
        if (rd_cmd_cnt != 1 || avm_valid_cnt != 4) begin
            $display("FAIL Test1A: rd_cmd=%0d valid=%0d", rd_cmd_cnt, avm_valid_cnt);
            $finish;
        end
        for (w = 0; w < 4; w = w + 1)
            if (got_words[w] !== exp_word(10'h040 + w*8)) begin
                $display("FAIL Test1A word %0d: got=%h exp=%h", w, got_words[w], exp_word(10'h040 + w*8));
                $finish;
            end
        $display("PASS Test 1A: +0 read survives 1-cycle cmd_rdy drop");

        // ------------------------------------------------------------
        // Test 1B: Drop ddr3_cmd_rdy for 1 cycle on 2nd cmd of +8 read
        // ------------------------------------------------------------
        reset_all();
        ddr3_init_calib_complete = 1;
        drop_cmd_rdy_on_nth = 2;
        repeat (5) @(posedge clk);
        @(negedge clk);
        avm_address = 32'h4000_0048; // block 2, +8
        avm_read    = 1;
        @(posedge clk);
        @(negedge clk);
        avm_read    = 0;
        repeat (80) @(posedge clk);
        if (rd_cmd_cnt != 2 || avm_valid_cnt != 4) begin
            $display("FAIL Test1B: rd_cmd=%0d valid=%0d", rd_cmd_cnt, avm_valid_cnt);
            $finish;
        end
        for (w = 0; w < 4; w = w + 1)
            if (got_words[w] !== exp_word(10'h048 + w*8)) begin
                $display("FAIL Test1B word %0d: got=%h exp=%h", w, got_words[w], exp_word(10'h048 + w*8));
                $finish;
            end
        $display("PASS Test 1B: +8 read survives 1-cycle cmd_rdy drop on 2nd block");

        // ------------------------------------------------------------
        // Test 1C/1D: Write survives separate cmd_rdy and wr_data_rdy drops
        // ------------------------------------------------------------
        reset_all();
        ddr3_init_calib_complete = 1;
        drop_cmd_rdy_on_nth = 1;
        repeat (5) @(posedge clk);
        @(negedge clk);
        wr_byte_addr = 30'h0000_0088; // block 4, lane 1
        wr_data      = 64'hDEAD_BEEF_CAFE_BABE;
        wr_req       = 1;
        @(posedge clk);
        @(negedge clk);
        wr_req       = 0;
        repeat (60) @(posedge clk);
        if (wr_cmd_cnt != 1 || wr_data_cnt != 1 || wr_done_cnt != 1 || mem[4][127:64] !== 64'hDEAD_BEEF_CAFE_BABE) begin
            $display("FAIL Test1C: cmd=%0d data=%0d done=%0d mem=%h", wr_cmd_cnt, wr_data_cnt, wr_done_cnt, mem[4][127:64]);
            $finish;
        end

        reset_all();
        ddr3_init_calib_complete = 1;
        drop_data_rdy_on_nth = 1;
        repeat (5) @(posedge clk);
        @(negedge clk);
        wr_byte_addr = 30'h0000_0090; // block 4, lane 2
        wr_data      = 64'h1234_5678_9ABC_DEF0;
        wr_req       = 1;
        @(posedge clk);
        @(negedge clk);
        wr_req       = 0;
        repeat (60) @(posedge clk);
        if (wr_cmd_cnt != 1 || wr_data_cnt != 1 || wr_done_cnt != 1 || mem[4][191:128] !== 64'h1234_5678_9ABC_DEF0) begin
            $display("FAIL Test1D: cmd=%0d data=%0d done=%0d mem=%h", wr_cmd_cnt, wr_data_cnt, wr_done_cnt, mem[4][191:128]);
            $finish;
        end
        $display("PASS Test 1C/1D: Write survives separate cmd_rdy & data_rdy drops");

        // ------------------------------------------------------------
        // Test 2A: Simultaneous wr_req & avm_read -> waitrequest suppresses read
        // ------------------------------------------------------------
        reset_all();
        ddr3_init_calib_complete = 1;
        repeat (5) @(posedge clk);
        @(negedge clk);
        wr_byte_addr = 30'h0000_00C0;
        wr_data      = 64'hAAAA_BBBB_CCCC_DDDD;
        wr_req       = 1;
        avm_address  = 32'h4000_0000;
        avm_read     = 1;
        @(posedge clk);
        @(negedge clk);
        wr_req   = 0;
        avm_read = 0;
        repeat (60) @(posedge clk);
        if (avm_accept_cnt != 0 || rd_cmd_cnt != 0 || wr_cmd_cnt != 1 || wr_done_cnt != 1) begin
            $display("FAIL Test2A: avm_acc=%0d rd=%0d wr=%0d done=%0d", avm_accept_cnt, rd_cmd_cnt, wr_cmd_cnt, wr_done_cnt);
            $finish;
        end
        $display("PASS Test 2A: Simultaneous wr_req + avm_read cleanly arbitrates");

        // ------------------------------------------------------------
        // Test 2B: avm_read held across !calib -> calib -> exactly 1 read, 4 words
        // ------------------------------------------------------------
        reset_all();
        @(negedge clk);
        avm_address = 32'h4000_0020;
        avm_read    = 1;
        repeat (5) @(posedge clk);
        ddr3_init_calib_complete = 1;
        while (!(avm_read && !avm_waitrequest)) @(posedge clk);
        @(negedge clk);
        avm_read = 0;
        repeat (60) @(posedge clk);
        if (avm_accept_cnt != 1 || rd_cmd_cnt != 1 || avm_valid_cnt != 4) begin
            $display("FAIL Test2B: acc=%0d rd=%0d valid=%0d", avm_accept_cnt, rd_cmd_cnt, avm_valid_cnt);
            $finish;
        end
        $display("PASS Test 2B: avm_read across calib boundary yields 1 accept / 1 DDR read / 4 words");

        // ------------------------------------------------------------
        // Test 3: Held wr_req until wr_done_pulse -> exactly 1 write & 1 done
        // ------------------------------------------------------------
        reset_all();
        ddr3_init_calib_complete = 1;
        repeat (5) @(posedge clk);
        @(negedge clk);
        wr_byte_addr = 30'h0000_00E8;
        wr_data      = 64'h5566_7788_99AA_BBCC;
        wr_req       = 1;
        while (!wr_done_pulse) @(posedge clk);
        @(negedge clk);
        wr_req = 0;
        repeat (60) @(posedge clk);
        if (wr_cmd_cnt != 1 || wr_data_cnt != 1 || wr_done_cnt != 1) begin
            $display("FAIL Test3: cmd=%0d data=%0d done=%0d", wr_cmd_cnt, wr_data_cnt, wr_done_cnt);
            $finish;
        end
        $display("PASS Test 3: Held wr_req until wr_done_pulse commits exactly once");

        // ------------------------------------------------------------
        // Test 4: Randomized ready stalls across +0/+8/+16/+24
        // ------------------------------------------------------------
        reset_all();
        ddr3_init_calib_complete = 1;
        rand_rdy = 1;
        repeat (5) @(posedge clk);
        for (off = 0; off < 128; off = off + 8) begin
            avm_valid_cnt = 0;
            @(negedge clk);
            avm_address = 32'h4000_0000 + off;
            avm_read    = 1;
            while (avm_waitrequest) @(posedge clk);
            @(posedge clk);
            @(negedge clk);
            avm_read = 0;
            while (avm_valid_cnt < 4) @(posedge clk);
            for (w = 0; w < 4; w = w + 1) begin
                if (got_words[w] !== exp_word(off + w*8)) begin
                    $display("FAIL Test4 off=%0d word=%0d got=%h exp=%h", off, w, got_words[w], exp_word(off + w*8));
                    $finish;
                end
            end
        end
        $display("PASS Test 4: 16 bursts (+0/+8/+16/+24) with random cmd/data ready stalls, 0 X bits!");

        $display("ALL ADVERSARIAL DDR3 ADAPTER REGRESSION TESTS PASSED!");
        $finish;
    end
endmodule
