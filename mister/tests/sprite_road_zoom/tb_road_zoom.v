`timescale 1ns / 1ps

module tb_road_zoom;
    reg clk_render = 0; // ~85.59 MHz
    always #5.84 clk_render = ~clk_render;

    reg clk_sys = 0;    // ~28.375 MHz
    always #17.621 clk_sys = ~clk_sys;

    reg clk_vid = 0;
    always #17.621 clk_vid = ~clk_vid;

    reg rst_n = 0;
    reg        reg_cs = 0;
    reg        reg_we = 0;
    reg  [3:0] reg_addr = 0;
    reg [15:0] reg_wdata = 0;
    wire [15:0] reg_rdata;

    reg        vblank_pulse = 0;
    reg        line_swap_pulse = 0;
    reg signed [11:0] scanline_y = 0;
    reg [10:0] vid_x = 0;
    reg        vid_read_en = 1;
    reg [10:0] clip_xmax = 11'd2047;

    reg [23:0] amiga_rgb = 24'h111133;
    reg        sprsel_aligned = 0;
    reg        pf_front_opaque = 0;
    reg        pf_any_opaque = 0;
    reg        blank_n = 1;

    wire [31:0] avm_address;
    wire [3:0]  avm_burstcount;
    wire        avm_read;
    reg         avm_waitrequest = 0;
    reg  [63:0] avm_readdata = 64'd0;
    reg         avm_readdatavalid = 0;

    wire [23:0] out_rgb;

    sprite_engine dut (
        .clk_render(clk_render),
        .clk_sys(clk_sys),
        .clk_vid(clk_vid),
        .rst_n(rst_n),
        .reg_cs(reg_cs),
        .reg_we(reg_we),
        .reg_addr(reg_addr),
        .reg_wdata(reg_wdata),
        .reg_rdata(reg_rdata),
        .vblank_pulse(vblank_pulse),
        .line_swap_pulse(line_swap_pulse),
        .scanline_y(scanline_y),
        .vid_x(vid_x),
        .vid_read_en(vid_read_en),
        .clip_xmax(clip_xmax),
        .amiga_rgb(amiga_rgb),
        .sprsel_aligned(sprsel_aligned),
        .pf_front_opaque(pf_front_opaque),
        .pf_any_opaque(pf_any_opaque),
        .blank_n(blank_n),
        .avm_address(avm_address),
        .avm_burstcount(avm_burstcount),
        .avm_read(avm_read),
        .avm_waitrequest(avm_waitrequest),
        .avm_readdata(avm_readdata),
        .avm_readdatavalid(avm_readdatavalid),
        .out_rgb(out_rgb)
    );

    // 128 KB 64-bit Avalon-MM memory (16384 words)
    // 0x00000..0x000FF: Descriptor list
    // 0x01000..0x0FFFF: road_bg_0.bin (61440 B)
    // 0x10000..0x13FFF: tree.bin (16384 B)
    reg [63:0] mem64 [0:16383];

    // Avalon-MM responder on clk_render
    reg [31:0] rd_addr_q = 0;
    reg [3:0]  rd_rem = 0;
    integer    avm_read_cnt = 0;
    integer    avm_valid_cnt = 0;
    always @(posedge clk_render) begin
        if (!rst_n) begin
            avm_readdatavalid <= 1'b0;
            rd_rem <= 4'd0;
        end else begin
            avm_readdatavalid <= 1'b0;
            if (avm_read && !avm_waitrequest) begin
                rd_addr_q <= avm_address;
                rd_rem <= avm_burstcount;
                avm_read_cnt <= avm_read_cnt + 1;
            end else if (rd_rem != 4'd0) begin
                avm_readdata <= mem64[rd_addr_q[16:3]];
                avm_readdatavalid <= 1'b1;
                rd_addr_q <= rd_addr_q + 32'd8;
                rd_rem <= rd_rem - 4'd1;
                avm_valid_cnt <= avm_valid_cnt + 1;
            end
        end
    end

    task write_reg(input [3:0] addr, input [15:0] data);
        begin
            @(posedge clk_sys);
            reg_cs <= 1'b1;
            reg_we <= 1'b1;
            reg_addr <= addr;
            reg_wdata <= data;
            @(posedge clk_sys);
            reg_cs <= 1'b0;
            reg_we <= 1'b0;
        end
    endtask

    task write_desc(
        input integer idx,
        input signed [15:0] vpos,
        input signed [15:0] hpos,
        input [31:0] ptr,
        input [15:0] height,
        input [7:0]  width_b,
        input [7:0]  fmt,
        input [7:0]  prio,
        input [7:0]  alpha,
        input [15:0] ctrl
    );
        begin
            mem64[256 + idx*2 + 0] = {vpos, hpos, ptr};
            mem64[256 + idx*2 + 1] = {height, width_b, fmt, prio, alpha, ctrl};
        end
    endtask

    integer fd, i, nread;
    reg [7:0] pal_buf [0:1023];
    reg [7:0] tmp8;
    reg [63:0] w64;

    integer line_y, px_x;
    integer cnt_4x_clip, cnt_bg_left, cnt_bg_right, cnt_1_32, cnt_1_16, cnt_1_8, cnt_1x;
    integer fails;

    initial begin
        for (i = 0; i < 16384; i = i + 1) mem64[i] = 64'd0;

        // Load palette.bin
        fd = $fopen("bins/palette.bin", "rb");
        if (fd == 0) begin $display("FAIL: cannot open bins/palette.bin"); $finish; end
        nread = $fread(pal_buf, fd);
        $fclose(fd);

        // Load road_bg_0.bin at 0x01000 (word index 512)
        fd = $fopen("bins/road_bg_0.bin", "rb");
        if (fd == 0) begin $display("FAIL: cannot open bins/road_bg_0.bin"); $finish; end
        for (i = 0; i < 65536/8; i = i + 1) begin
            w64[63:56] = $fgetc(fd); w64[55:48] = $fgetc(fd);
            w64[47:40] = $fgetc(fd); w64[39:32] = $fgetc(fd);
            w64[31:24] = $fgetc(fd); w64[23:16] = $fgetc(fd);
            w64[15:8]  = $fgetc(fd); w64[7:0]   = $fgetc(fd);
            mem64[512 + i] = w64;
        end
        $fclose(fd);

        // Load tree.bin at 0x10000 (word index 8192)
        fd = $fopen("bins/tree.bin", "rb");
        if (fd == 0) begin $display("FAIL: cannot open bins/tree.bin"); $finish; end
        for (i = 0; i < 16384/8; i = i + 1) begin
            w64[63:56] = $fgetc(fd); w64[55:48] = $fgetc(fd);
            w64[47:40] = $fgetc(fd); w64[39:32] = $fgetc(fd);
            w64[31:24] = $fgetc(fd); w64[23:16] = $fgetc(fd);
            w64[15:8]  = $fgetc(fd); w64[7:0]   = $fgetc(fd);
            mem64[8192 + i] = w64;
        end
        $fclose(fd);

        // Y-sorted descriptor list (ascending vpos):
        // 0: 4x tree clipped top-left (vpos=-100, hpos=-64 -> x=-64..447, y=-100..411)
        write_desc(0, -16'sd100, -16'sd64, 32'h00010000, 16'd128, 8'd16, 8'd33, 8'hC0, 8'hFF, 16'h0712);
        // 1: road BG left (vpos=44, hpos=180, ID 22, 2x X-scale)
        write_desc(1, 16'sd44, 16'sd180, 32'h00001000, 16'd256, 8'd32, 8'd22, 8'h40, 8'hFF, 16'h0001);
        // 2: road BG right (vpos=44, hpos=820, ID 22, 2x X-scale + H_FLIP)
        write_desc(2, 16'sd44, 16'sd820, 32'h00001000, 16'd256, 8'd32, 8'd22, 8'h40, 8'hFF, 16'h0041);
        // 3: 1/32x tree (vpos=136, hpos=840, 4x4)
        write_desc(3, 16'sd136, 16'sd840, 32'h00010000, 16'd128, 8'd16, 8'd33, 8'hC0, 8'hFF, 16'h063F);
        // 4: 1/16x tree (vpos=140, hpos=880, 8x8)
        write_desc(4, 16'sd140, 16'sd880, 32'h00010000, 16'd128, 8'd16, 8'd33, 8'hC0, 8'hFF, 16'h0636);
        // 5: 1/8x tree (vpos=148, hpos=920, 16x16)
        write_desc(5, 16'sd148, 16'sd920, 32'h00010000, 16'd128, 8'd16, 8'd33, 8'hC0, 8'hFF, 16'h062D);
        // 6: 1x tree (vpos=160, hpos=1000, 128x128)
        write_desc(6, 16'sd160, 16'sd1000, 32'h00010000, 16'd128, 8'd16, 8'd33, 8'hC0, 8'hFF, 16'h0600);
        // 7: Sentinel
        write_desc(7, 16'sd0, 16'sd0, 32'd0, 16'd0, 8'd0, 8'd0, 8'd0, 8'd0, 16'd0);

        #100;
        rst_n = 1;
        #100;

        // Upload 256-entry palette
        for (i = 0; i < 256; i = i + 1) begin
            write_reg(4'h3, i[15:0]);
            write_reg(4'h4, {pal_buf[i*4+0], pal_buf[i*4+1]});
            write_reg(4'h5, {pal_buf[i*4+2], pal_buf[i*4+3]});
        end

        write_reg(4'h0, 16'h0000); // LIST_PTR_HI
        write_reg(4'h1, 16'h0800); // LIST_PTR_LO (non-zero!)
        write_reg(4'h2, 16'h0009); // SPR_CTRL: engine_en=1 | y_sorted_en=1

        // Trigger VBlank
        @(posedge clk_sys);
        vblank_pulse <= 1'b1;
        @(posedge clk_sys);
        vblank_pulse <= 1'b0;
        repeat (20) @(posedge clk_sys);
        $display("DEBUG: active_ptr=%h state=%0d", dut.u_dma.active_ptr, dut.u_dma.state);

        cnt_4x_clip = 0;
        cnt_bg_left = 0;
        cnt_bg_right = 0;
        cnt_1_32 = 0;
        cnt_1_16 = 0;
        cnt_1_8 = 0;
        cnt_1x = 0;

        vid_read_en = 0;
        // Scan selected lines: render line_y on render bank, then swap and read next line
        for (line_y = 58; line_y <= 225; line_y = line_y + 1) begin
            scanline_y = line_y[11:0];
            @(posedge clk_sys);
            line_swap_pulse <= 1'b1;
            @(posedge clk_sys);
            line_swap_pulse <= 1'b0;

            // Give sprite_engine_dma a real PAL scanline budget (~5400 clk_render cycles)
            repeat (5400) @(posedge clk_render);

            // Read out previous line (line_y - 1) sequentially from x=0 (FIFO prefetch!)
            // Note: u_compositor has a 3-cycle clk_vid pipeline delay
            for (px_x = 0; px_x < 1464; px_x = px_x + 1) begin
                @(posedge clk_vid);
                vid_x <= (px_x < 1460) ? px_x[10:0] : 11'd0;
                vid_read_en <= (px_x < 1460);
                @(negedge clk_vid);
                if (px_x >= 3) begin
                    if ((line_y - 1) == 65 && (px_x - 3) >= 180 && (px_x - 3) < 820 && out_rgb != amiga_rgb)
                        cnt_bg_left = cnt_bg_left + 1;
                    if ((line_y - 1) == 65 && (px_x - 3) >= 820 && (px_x - 3) < 1460 && out_rgb != amiga_rgb)
                        cnt_bg_right = cnt_bg_right + 1;
                    if ((line_y - 1) == 65 && (px_x - 3) >= 180 && (px_x - 3) < 448 && (out_rgb[15:8] > out_rgb[23:16] + 16))
                        cnt_4x_clip = cnt_4x_clip + 1;
                    if ((line_y - 1) == 138 && (px_x - 3) >= 840 && (px_x - 3) < 844 && out_rgb != amiga_rgb)
                        cnt_1_32 = cnt_1_32 + 1;
                    if ((line_y - 1) == 144 && (px_x - 3) >= 880 && (px_x - 3) < 888 && out_rgb != amiga_rgb)
                        cnt_1_16 = cnt_1_16 + 1;
                    if ((line_y - 1) == 156 && (px_x - 3) >= 920 && (px_x - 3) < 936 && out_rgb != amiga_rgb)
                        cnt_1_8 = cnt_1_8 + 1;
                    if ((line_y - 1) == 220 && (px_x - 3) >= 1000 && (px_x - 3) < 1128 && out_rgb != amiga_rgb)
                        cnt_1x = cnt_1x + 1;
                end
            end
            vid_read_en <= 1'b0;
        end

        $display("DEBUG2: avm_read_cnt=%0d avm_valid_cnt=%0d engine_en=%b y_sorted=%b",
                 avm_read_cnt, avm_valid_cnt, dut.u_dma.engine_en, dut.u_dma.y_sorted_en);
        $display("ROAD ZOOM RTL CHECK: bg_L=%0d bg_R=%0d 4x_clip=%0d 1/32=%0d 1/16=%0d 1/8=%0d 1x=%0d",
                 cnt_bg_left, cnt_bg_right, cnt_4x_clip, cnt_1_32, cnt_1_16, cnt_1_8, cnt_1x);

        fails = 0;
        if (cnt_bg_left < 600)  begin $display("FAIL: bg_left");  fails = fails + 1; end
        if (cnt_bg_right < 600) begin $display("FAIL: bg_right"); fails = fails + 1; end
        if (cnt_4x_clip < 50)   begin $display("FAIL: 4x_clip");  fails = fails + 1; end
        if (cnt_1_32 == 0)      begin $display("FAIL: 1/32");     fails = fails + 1; end
        if (cnt_1_16 == 0)      begin $display("FAIL: 1/16");     fails = fails + 1; end
        if (cnt_1_8 == 0)       begin $display("FAIL: 1/8");      fails = fails + 1; end
        if (cnt_1x < 30)        begin $display("FAIL: 1x");       fails = fails + 1; end

        if (fails == 0)
            $display("PASS: All 7 Road Zoom RTL checks passed!");
        else
            $display("FAIL: %0d checks failed", fails);
        $finish;
    end
endmodule
