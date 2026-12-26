`timescale 1ps/1ps
// From repository root, use iverilog -g2012 -DINFER_DPRAM -s tb_spi_sdc
// with this file and src/misc/{mcu_spi_sync,sd_card,sd_rw,sdcmd_ctrl}.v.
// -DBASELINE also runs against the original 4423a503 sources.
// -DOLD_STATUS uses the 03f2760a ports for the failing control.
// -DSTATUS_ONLY selects the two live response bytes and following sector.
module tb_spi_sdc;
    reg clk=0, fast=0, ss=1, sck=0, din=0, rstn=0;
    always #5842 fast=~fast;
    always #17526 clk=~clk;
    wire miso, h, o, s, start;
    wire [7:0] data, reply;
    wire [1:0] preview;
    wire [15:0] status_pair;
    reg [7:0] rd=0, wr=0;
    reg [31:0] sector;
    reg [7:0] opcode=1;
    integer n=0, errors=0, half_period, phase, gap, failures=0;
    integer target, frame_errors, k;
    reg [7:0] rx;

    mcu_spi_sync
`ifndef BASELINE
    #(.SDC_LOOKAHEAD(1))
`endif
    bridge(
`ifndef BASELINE
        .sdc_preview(preview),
`ifndef OLD_STATUS
        .sdc_status(status_pair),
`endif
`endif
        .clk(clk), .clk_fast(fast), .reset(!rstn),
        .spi_io_ss(ss), .spi_io_clk(sck), .spi_io_din(din), .spi_io_dout(miso),
        .mcu_hid_strobe(h), .mcu_osd_strobe(o), .mcu_sdc_strobe(s),
        .mcu_start(start), .mcu_dout(data), .mcu_hid_din(8'h01),
        .mcu_osd_din(8'h55), .mcu_sdc_din(reply), .mcu_sys_din(8'h5c)
    );

    sd_card #(.CLK_DIV(3'd0)) card(
`ifndef BASELINE
        .spi_preview(preview),
`ifndef OLD_STATUS
        .spi_status(status_pair),
`endif
`endif
        .clk(clk), .rstn(rstn), .data_in(data), .data_strobe(s),
        .data_start(start), .data_out(reply), .rsector(sector),
        .rstart(rd), .wstart(wr), .iack(1'b0), .inbyte(8'd0)
    );

    always @(posedge clk) if (s || h || o) begin
        if ({s,o,h} !== (1 << (target-1)) || start !== (n==0) ||
            data !== (n==0 ? opcode : 8'h00)) $fatal(1,"RX strobe or byte");
        n=n+1;
    end

    task transfer(input [7:0] tx);
        integer i;
        begin
            for(i=7;i>=0;i=i-1) begin
                #half_period; din=tx[i]; sck=1;
                #half_period; rx[i]=miso; sck=0;
            end
        end
    endtask
    task check_byte(input [7:0] expected);
        begin
            transfer(0);
            if (rx !== expected) begin
                if(errors==0) $display("phase=%0d expected %h got %h",phase,expected,rx);
                errors=errors+1;
                frame_errors=frame_errors+1;
            end
        end
    endtask

`ifdef STATUS_ONLY
    integer bad_card, bad_flags, bad_tail, j;
    task status_frame;
        begin
            @(posedge clk); #(phase*292+1);
            n=0; frame_errors=0; ss=0;
            transfer(3); #(gap); transfer(1); #(gap);
            transfer(0); if(rx!==8'h8c) bad_card=bad_card+1;
            #(gap); transfer(0); if(rx!==0) bad_flags=bad_flags+1;
            #(gap); check_byte(8'h80); #(gap); check_byte(8'h7f);
            #(gap); check_byte(8'h55); #(gap); check_byte(8'haa);
            #(gap); check_byte(0); #(gap); check_byte(0);
            #30000; ss=1; #200000;
            if(n!=9) $fatal(1,"status strobe count");
            bad_tail=bad_tail+frame_errors;
        end
    endtask
    initial begin
        #200000; rstn=1; #200000;
        force card.card_stat=4'd8;
        force card.card_type=2'd3;
        force card.direct_enable=0;
        sector=32'h807f55aa; target=3;
        for(gap=0;gap<=50000;gap=gap+50000)
        for(half_period=37500;half_period<=62500;half_period=half_period+12500) begin
            bad_card=0; bad_flags=0; bad_tail=0;
            for(phase=0;phase<120;phase=phase+1) status_frame();
            $display("period=%0d gap=%0d status_bad=%0d flags_bad=%0d tail_bad=%0d",
                     half_period*2,gap,bad_card,bad_flags,bad_tail);
            failures=failures+bad_card+bad_flags+bad_tail;
        end
        if(failures) $fatal(1,"status byte mismatches: %0d",failures);
        // Abort a partially shifted command after the snapshot request.
        half_period=37500; ss=0; transfer(3);
        repeat(5) begin #37500; sck=1; #37500; sck=0; end
        #30000; ss=1; #100000;
        // Change all live fields after the command and after the first
        // dummy byte. Neither reply may mix bits from different samples.
        for(j=0;j<3;j=j+1) begin
            n=0; ss=0; transfer(3);
            force card.card_stat=4'd8;
            force card.card_type=2'd3;
            if(j==2) force card.direct_enable=1;
            transfer(1);
            force card.card_stat=4'd1;
            force card.card_type=2'd1;
            rd=(j==0)?8'h81:8'h04; wr=(j==0)?8'h02:8'h41;
            check_byte(8'h8c);
            rd=0; wr=0;
            check_byte(j==2 ? 8'h00 : j==0 ? 8'h83 : 8'h45);
            #30000; ss=1; #200000;
            if(n!=3 || errors) $fatal(1,"snapshot changed or lost");
        end
        // Now change the card and the request mask DURING each reply.
        // The new card value is required on the next transaction.
        force card.direct_enable=0;
        n=0; ss=0; transfer(3); transfer(1);
        rd=8'h80;
        fork
            check_byte(8'h14);
            begin
                #150000; force card.card_stat=4'd8; force card.card_type=2'd3;
            end
        join
        fork
            check_byte(8'h80);
            begin #150000; rd=8'h01; end
        join
        #30000; ss=1; #200000;
        if(n!=3 || errors) $fatal(1,"torn live byte");
        n=0; ss=0; transfer(3); transfer(1);
        check_byte(8'h8c); check_byte(8'h01);
        #30000; ss=1; #200000;
        if(n!=3 || errors) $fatal(1,"stale snapshot");
        $display("PASS: 720 status frames, CS abort and live changes");
        $finish;
    end
`else
    initial begin
        #200000; rstn=1; #200000;
        for(gap=0;gap<=50000;gap=gap+50000)
        for(half_period=37500;half_period<=62500;half_period=half_period+12500)
        for(k=0;k<3;k=k+1) begin
            sector=(k==0)?0:(k==1)?32'h8055aa7f:32'h7faa5580;
            errors=0; target=3;
            for(phase=0;phase<120;phase=phase+1) begin
                @(posedge clk); #(phase*292+1);
                n=0; frame_errors=0; ss=0;
                transfer(3); transfer(1); transfer(0); transfer(0);
                check_byte(sector[31:24]); check_byte(sector[23:16]);
                check_byte(sector[15:8]); check_byte(sector[7:0]);
                #(gap); check_byte({~sector[7],7'b0});
                check_byte(0);
                #30000; ss=1; #200000;
                if(n!=9) $fatal(1,"strobe count");
                if(frame_errors!=0) failures=failures+1;
            end
            $display("period_ps=%0d gap_ps=%0d sector=%h byte_errors=%0d",
                     half_period*2,gap,sector,errors);
        end
        for(target=0;target<3;target=target+1) begin
            frame_errors=0; n=0; ss=0; transfer(target); transfer(1);
            check_byte(target==0 ? 8'h5c : target==1 ? 8'h01 : 8'h55);
            #30000; ss=1; #200000;
            if(n!=(target==0 ? 0 : 2) || frame_errors) $fatal(1,"target switch");
        end
        $display("CMD1 failed frames: %0d", failures);
        // Exercise the fixed MSB transitions and a whole inferred sector.
        // Deposit a completed read, without modelling a physical SD card.
        target=3; half_period=37500; errors=0;
        for(opcode=2;opcode<=5;opcode=opcode+1) if(opcode!=4) begin
            rstn=0; #150000; rstn=1; #300000;
            n=0; ss=0; transfer(3); transfer(opcode); transfer(0);
            repeat(4) check_byte(opcode==5 ? 8'h00 : 8'hff);
            if(opcode==2) check_byte(0);
            if(opcode==3) begin
                for(k=0;k<512;k=k+1) card.buffer.ram[k]=k*131;
                // Let the last in-flight poll reach clk28 before injecting READY.
                #150000; @(negedge clk); card.mcu_request=card.MCU_READY2TRANSFER;
                transfer(0); check_byte(0);
                for(k=0;k<512;k=k+1) check_byte(k*131);
            end
            #30000; ss=1; #200000;
        end
        if(errors) $fatal(1,"%0d additional SD reply errors",errors);
        if(failures) $fatal(1,"%0d failed CMD1 frames",failures);
        $display("PASS: 2160 CMD1 frames plus target switches");
        $finish;
    end
`endif
endmodule
