`timescale 1ps/1ps

module tb_cs_tail;
    reg clk  = 0;
    reg fast = 0;
    reg ss   = 1;
    reg sck  = 0;
    reg din  = 0;

    always #5842  fast = ~fast; // 85.59 MHz
    always #17526 clk  = ~clk;  // 28.53 MHz

    wire mcu_sys_strobe, mcu_start_fast, mcu_start;
    wire mcu_hid_strobe, mcu_osd_strobe, mcu_sdc_strobe;
    wire [7:0] mcu_dout_fast, mcu_dout;
    wire spi_io_dout, pmod_io_dout;

    mcu_spi_sync #(.SDC_LOOKAHEAD(1)) dut (
        .clk            (clk),
        .clk_fast       (fast),
        .reset          (1'b0),
        .spi_io_ss      (ss),
        .spi_io_clk     (sck),
        .spi_io_din     (din),
        .spi_io_dout    (spi_io_dout),
        .pmod_io_dout   (pmod_io_dout),
        .mcu_sys_strobe (mcu_sys_strobe),
        .mcu_start_fast (mcu_start_fast),
        .mcu_dout_fast  (mcu_dout_fast),
        .mcu_hid_strobe (mcu_hid_strobe),
        .mcu_osd_strobe (mcu_osd_strobe),
        .mcu_sdc_strobe (mcu_sdc_strobe),
        .mcu_start      (mcu_start),
        .mcu_dout       (mcu_dout),
        .mcu_sys_din    (8'h00),
        .mcu_hid_din    (8'h00),
        .mcu_osd_din    (8'h00),
        .mcu_sdc_din    (8'h00),
        .sdc_preview    (2'b00),
        .sdc_status     (16'h0000)
    );

    integer osd_cnt = 0;
    integer sys_cnt = 0;
    reg [7:0] last_osd = 0;
    always @(posedge clk) begin
        if (mcu_osd_strobe) begin
            osd_cnt = osd_cnt + 1;
            last_osd = mcu_dout;
        end
    end
    always @(posedge fast) begin
        if (mcu_sys_strobe)
            sys_cnt = sys_cnt + 1;
    end

    task send_byte(input [7:0] b, input integer gap_ps);
        integer k;
        begin
            for (k = 7; k >= 0; k = k - 1) begin
                din = b[k];
                #15000;
                sck = 1;
                #30000;
                sck = 0;
                #30000;
            end
            if (gap_ps > 0) #(gap_ps);
        end
    endtask

    task send_byte_tail(input [7:0] b, input integer tail_ps);
        integer k;
        begin
            for (k = 7; k >= 0; k = k - 1) begin
                din = b[k];
                #15000;
                sck = 1;
                #30000;
                sck = 0;
                if (k > 0) #30000;
            end
            #(tail_ps);
            ss = 1;
        end
    endtask

    integer ph, tail_ns, fails, total;
    integer tails [0:3];
    integer ti;

    initial begin
        tails[0] = 0;
        tails[1] = 5;
        tails[2] = 10;
        tails[3] = 30;
        fails = 0;
        total = 0;

        for (ti = 0; ti < 4; ti = ti + 1) begin
            tail_ns = tails[ti];
            for (ph = 0; ph < 120; ph = ph + 1) begin
                ss = 1; sck = 0; din = 0;
                #400000;
                #(ph * 100);
                osd_cnt = 0; last_osd = 0;
                ss = 0;
                #40000;
                send_byte(8'h02, 0);
                send_byte(8'h01, 0);
                send_byte_tail(8'h01, tail_ns * 1000);
                #300000;
                total = total + 1;
                if (osd_cnt !== 2 || last_osd !== 8'h01) begin
                    fails = fails + 1;
                    if (fails <= 5)
                        $display("FAIL tail=%0dns ph=%0d osd_cnt=%0d last=%h", tail_ns, ph, osd_cnt, last_osd);
                end
            end
            $display("Checked tail=%0dns (120 phases) -> cumulative fails=%0d", tail_ns, fails);
        end

        if (fails == 0)
            $display("PASS: 0/%0d lost last bytes across 0/5/10/30 ns CS-up tails!", total);
        else
            $display("FAIL: %0d/%0d lost last bytes!", fails, total);
        $finish;
    end
endmodule
