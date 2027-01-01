`timescale 1ns / 1ps
module tb_half_scale;
    reg clk_render = 0; always #5.84 clk_render = ~clk_render;
    reg clk_sys = 0;    always #17.621 clk_sys = ~clk_sys;
    reg clk_vid = 0;    always #17.621 clk_vid = ~clk_vid;
    reg rst_n = 0;
    reg reg_cs = 0, reg_we = 0;
    reg [3:0] reg_addr = 0;
    reg [15:0] reg_wdata = 0;
    wire [15:0] reg_rdata;
    reg vblank_pulse = 0, line_swap_pulse = 0;
    reg signed [11:0] scanline_y = 0;
    reg [10:0] vid_x = 0;
    reg vid_read_en = 0;
    reg [10:0] clip_xmax = 11'd2047;
    reg [23:0] amiga_rgb = 24'h111133;
    reg sprsel_aligned = 0, pf_front_opaque = 0, pf_any_opaque = 0, blank_n = 1;
    wire [31:0] avm_address;
    wire [3:0] avm_burstcount;
    wire avm_read;
    reg avm_waitrequest = 0;
    reg [63:0] avm_readdata = 0;
    reg avm_readdatavalid = 0;
    wire [23:0] out_rgb;

    sprite_engine dut (
        .clk_render(clk_render), .clk_sys(clk_sys), .clk_vid(clk_vid), .rst_n(rst_n),
        .reg_cs(reg_cs), .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
        .vblank_pulse(vblank_pulse), .line_swap_pulse(line_swap_pulse), .scanline_y(scanline_y),
        .vid_x(vid_x), .vid_read_en(vid_read_en), .clip_xmax(clip_xmax),
        .amiga_rgb(amiga_rgb), .sprsel_aligned(sprsel_aligned),
        .pf_front_opaque(pf_front_opaque), .pf_any_opaque(pf_any_opaque), .blank_n(blank_n),
        .avm_address(avm_address), .avm_burstcount(avm_burstcount), .avm_read(avm_read),
        .avm_waitrequest(avm_waitrequest), .avm_readdata(avm_readdata), .avm_readdatavalid(avm_readdatavalid),
        .out_rgb(out_rgb)
    );

    reg [63:0] mem64 [0:4095];
    reg [31:0] rd_addr_q = 0; reg [3:0] rd_rem = 0;
    always @(posedge clk_render) begin
        if (!rst_n) begin avm_readdatavalid <= 0; rd_rem <= 0; end
        else begin
            avm_readdatavalid <= 0;
            if (avm_read && !avm_waitrequest) begin rd_addr_q <= avm_address; rd_rem <= avm_burstcount; end
            else if (rd_rem != 0) begin avm_readdata <= mem64[rd_addr_q[14:3]]; avm_readdatavalid <= 1; rd_addr_q <= rd_addr_q + 8; rd_rem <= rd_rem - 1; end
        end
    end

    task write_reg(input [3:0] a, input [15:0] d);
        begin @(posedge clk_sys); reg_cs <= 1; reg_we <= 1; reg_addr <= a; reg_wdata <= d; @(posedge clk_sys); reg_cs <= 0; reg_we <= 0; end
    endtask

    integer fd, i, nread, ly, px;
    reg [7:0] pal_buf [0:1023];
    reg [63:0] w64;
    integer min_tri, max_tri, min_post, max_post;

    initial begin
        for (i = 0; i < 4096; i = i + 1) mem64[i] = 0;
        fd = $fopen("bins/palette.bin", "rb"); nread = $fread(pal_buf, fd); $fclose(fd);
        fd = $fopen("bins/sign_warn.bin", "rb");
        for (i = 0; i < 16384/8; i = i + 1) begin
            w64[63:56] = $fgetc(fd); w64[55:48] = $fgetc(fd); w64[47:40] = $fgetc(fd); w64[39:32] = $fgetc(fd);
            w64[31:24] = $fgetc(fd); w64[23:16] = $fgetc(fd); w64[15:8]  = $fgetc(fd); w64[7:0]   = $fgetc(fd);
            mem64[512 + i] = w64;
        end
        $fclose(fd);

        // Descriptor at 0x800 (word 256): sign_warn at vpos=100, hpos=296, 1/2x (ctrl=0x061B)
        mem64[256] = {16'sd100, 16'sd296, 32'h00001000};
        mem64[257] = {16'd128, 8'd16, 8'd33, 8'hC0, 8'hFF, 16'h061B};
        mem64[258] = 64'd0; mem64[259] = 64'd0;

        #100; rst_n = 1; #100;
        for (i = 0; i < 256; i = i + 1) begin
            write_reg(4'h3, i[15:0]);
            write_reg(4'h4, {pal_buf[i*4+0], pal_buf[i*4+1]});
            write_reg(4'h5, {pal_buf[i*4+2], pal_buf[i*4+3]});
        end
        write_reg(4'h0, 16'h0000); write_reg(4'h1, 16'h0800); write_reg(4'h2, 16'h0009);
        @(posedge clk_sys); vblank_pulse <= 1; @(posedge clk_sys); vblank_pulse <= 0;
        repeat (20) @(posedge clk_sys);

        min_tri = 9999; max_tri = -1; min_post = 9999; max_post = -1;
        for (ly = 119; ly <= 155; ly = ly + 1) begin
            scanline_y = ly[11:0];
            @(posedge clk_sys); line_swap_pulse <= 1; @(posedge clk_sys); line_swap_pulse <= 0;
            repeat (2000) @(posedge clk_render);
            for (px = 0; px < 404; px = px + 1) begin
                @(posedge clk_vid); vid_x <= (px < 400) ? px[10:0] : 0; vid_read_en <= (px < 400);
                @(negedge clk_vid);
                if (px >= 3 && out_rgb != amiga_rgb) begin
                    if ((ly - 1) == 125) begin
                        if ((px - 3) < min_tri) min_tri = px - 3;
                        if ((px - 3) > max_tri) max_tri = px - 3;
                    end
                    if ((ly - 1) == 150) begin
                        if ((px - 3) < min_post) min_post = px - 3;
                        if ((px - 3) > max_post) max_post = px - 3;
                    end
                end
            end
            vid_read_en <= 0;
        end
        $display("HALF_SCALE CHECK (hpos=296, width=64 -> center=327.5): tri=[%0d..%0d] mid=%0d/2, post=[%0d..%0d] mid=%0d/2",
                 min_tri, max_tri, min_tri+max_tri, min_post, max_post, min_post+max_post);
        if (min_tri >= 296 && max_tri < 360 && min_post >= 324 && max_post <= 332 &&
            ((min_tri + max_tri) - (min_post + max_post) >= -2) &&
            ((min_tri + max_tri) - (min_post + max_post) <= 2))
            $display("PASS: 1/2x triangle and post are aligned and unclipped!");
        else
            $display("FAIL: 1/2x misalignment or clipping!");
        $finish;
    end
endmodule
