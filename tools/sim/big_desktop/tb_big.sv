`timescale 1ns / 1ps
// Testbench for big_desktop + big_view (native 1440x720). Run with -d FAST for a 148.5 MHz pixel clock, else 74.25.
module tb_big #(parameter real PIX_HALF = 6.734);   // 6.734 = 74.25 MHz, 3.367 = 148.5 MHz
    // ---- clocks ----
    logic DOTCK = 0, clk_pixel = 0;
    always #5 DOTCK = ~DOTCK;                       // 100 MHz: functional only (real DOTCK is 20-75 MHz)
    always #(PIX_HALF) clk_pixel = ~clk_pixel;

    // ---- DUT ----
    logic _RESET = 0;
    logic native_en = 0, offer = 0;
    logic [1:0] ram_sel = 2'd0;
    logic ctl_sel = 0, sts_sel = 0, read = 1, _lds = 1;
    logic [10:1] addr = 0;
    logic [15:0] wdata = 0;
    logic rom_setup = 0;
    logic ctl_hit, sts_hit, big_on;
    logic [15:0] rdata;
    logic [20:1] scrub_addr;
    logic vid_cap = 0;
    logic [15:0] vid_data;
    logic snoop_we = 0;
    logic [20:1] snoop_addr = 0;
    logic [15:0] snoop_data = 0;
    logic [1:0] snoop_be = 0;
    logic [15:0] rd_addr_tb, rd_addr_view, rd_addr, rd_data;
    logic use_view = 0;
    assign rd_addr = use_view ? rd_addr_view : rd_addr_tb;

    big_desktop dut(
        .DOTCK, ._RESET, .native_en_async(native_en), .offer_async(offer), .ram_sel_async(ram_sel),
        .ctl_sel, .sts_sel, .addr, .read, ._lds, .wdata, .rom_setup, .ctl_hit, .sts_hit, .rdata,
        .big_on, .scrub_addr, .vid_cap, .vid_data, .snoop_we, .snoop_addr, .snoop_data, .snoop_be,
        .clk_pixel, .rd_addr, .rd_data);

    logic [11:0] cx_adj = 0;
    logic [10:0] cy = 0;
    logic [10:0] x0 = 11'd240;
    logic pix_a, pix_b;
    big_view view(.clk_pixel, .cx_adj, .cy, .x0, .rd_addr(rd_addr_view), .rd_data, .pix_a, .pix_b);

    // ---- RAM model: 1M words (2 MB) ----
    logic [15:0] mem [0:(1<<20)-1];
    assign vid_data = mem[scrub_addr];

    int errors = 0;
    task automatic check(input string what, input logic [31:0] got, input logic [31:0] want);
        if (got !== want) begin
            errors++;
            $display("FAIL %s: got %h want %h  (t=%0t)", what, got, want, $time);
        end
    endtask

    // ---- bus cycles (DOTCK domain), roughly a 68000 I/O cycle's shape ----
    task automatic bus_read(input logic sts, input logic [11:0] off, output logic [15:0] d, output logic hit);
        @(negedge DOTCK); addr = off[10:1]; read = 1; ctl_sel = !sts; sts_sel = sts;
        repeat (4) @(negedge DOTCK);
        hit = sts ? sts_hit : ctl_hit;
        d = rdata;
        ctl_sel = 0; sts_sel = 0;
        repeat (2) @(negedge DOTCK);
    endtask
    task automatic bus_write(input logic [11:0] off, input logic [15:0] d);
        @(negedge DOTCK); addr = off[10:1]; read = 0; ctl_sel = 1; wdata = d;
        @(negedge DOTCK); _lds = 0;
        repeat (4) @(negedge DOTCK);
        _lds = 1; ctl_sel = 0; read = 1;
        repeat (2) @(negedge DOTCK);
    endtask

    // ---- the video half-cycle: one capture every 16 DOTCK ----
    logic video_run = 0;
    int unsigned q = 0;
    always @(posedge DOTCK) begin
        q <= (q + 1) % 16;
        vid_cap <= video_run && (q == 14);          // high during q==15, as the CPU board makes it
    end

    // ---- a writer in the CPU half: random snooped writes inside (and around) the screen ----
    logic writer_run = 0;
    int unsigned base_words;
    always @(posedge DOTCK) begin
        if (q == 7) snoop_we <= 0;                  // the strobe is held q=4..7, as the SRAM chip select is
        if (writer_run && q == 3 && ($urandom % 3 == 0)) begin
            automatic int unsigned w = base_words + ($urandom % 70000) - 2000;   // some just outside the screen
            automatic logic [15:0] dd = $urandom;
            automatic int unsigned pick = $urandom % 4;
            automatic logic [1:0] be = (pick == 0) ? 2'b01 : (pick == 1) ? 2'b10 : 2'b11;
            snoop_addr <= w[19:0];
            snoop_data <= dd;
            snoop_be   <= be;
            snoop_we   <= 1;
            if (be[1]) mem[w][15:8] = dd[15:8];
            if (be[0]) mem[w][7:0]  = dd[7:0];
        end
    end

    function automatic logic [15:0] img(input int unsigned w);
        img = 16'(w * 16'h9E37 ^ (w >> 3) * 16'h5bd1);
    endfunction

    int x0_list[3] = '{240, 0, 480};
    int row_list[10] = '{0, 1, 2, 3, 4, 5, 539, 540, 1078, 1079};
    logic [15:0] d;
    logic hit;
    initial begin
        for (int i = 0; i < (1 << 20); i++) mem[i] = 16'hDEAD;
        repeat (10) @(negedge DOTCK);
        _RESET = 1;
        repeat (10) @(negedge DOTCK);

        // ---- 1. NATIVE OFF: nothing is carved out, no signature ----
        bus_read(0, 12'h0E8, d, hit);  check("off: ctl not hit", hit, 0);
        bus_read(1, 12'h0E8, d, hit);  check("off: no signature", hit, 0);

        // ---- 2. ON but not offered (1024x768): words read 0, no signature ----
        native_en = 1; repeat (5) @(negedge DOTCK);
        bus_read(0, 12'h0E8, d, hit);  check("no offer: hit", hit, 1); check("no offer: width", d, 0);
        bus_read(0, 12'h0EA, d, hit);  check("no offer: height", d, 0);
        bus_read(1, 12'h0E8, d, hit);  check("no offer: no signature", hit, 0);
        bus_write(12'h0EC, 16'd2); bus_write(12'h0EE, 16'd1);
        check("no offer: stays off", big_on, 0);

        // ---- 3. offered ----
        offer = 1; repeat (5) @(negedge DOTCK);
        bus_read(1, 12'h0E8, d, hit);  check("sig hit", hit, 1); check("sig LF", d, 16'h4C46);
        bus_read(1, 12'h0EA, d, hit);  check("sig DS", d, 16'h4453);
        bus_read(1, 12'h0EC, d, hit);  check("status reg elsewhere", hit, 0);
        bus_read(1, 12'h000, d, hit);  check("status reg at F800", hit, 0);
        bus_read(0, 12'h008, d, hit);  check("SEG1 at E008 untouched", hit, 0);
        bus_read(0, 12'h0E8, d, hit);  check("width", d, 1440);
        bus_read(0, 12'h0EA, d, hit);  check("height", d, 720);
        bus_read(0, 12'h0EC, d, hit);  check("tall", d, 1);
        bus_read(0, 12'h0EE, d, hit);  check("off", d, 0);

        // ---- 4. the RAM-size rule: 512K = 16 units; base 13 + 4 > 16 is refused, base 12 fits ----
        bus_write(12'h0EC, 16'd13); bus_write(12'h0EE, 16'd1);  check("base 13 in 512K refused", big_on, 0);
        bus_write(12'h0EC, 16'd12); bus_write(12'h0EE, 16'd1);  check("base 12 in 512K accepted", big_on, 1);
        bus_write(12'h0EC, 16'd5);  bus_read(0, 12'h0EC, d, hit);
        check("base ignored while on", dut.base, 12);
        bus_write(12'h0EE, 16'd0);  check("write 0 turns off", big_on, 0);

        // ---- 5. off rules ----
        bus_write(12'h0EC, 16'd3); bus_write(12'h0EE, 16'd1); check("on again", big_on, 1);
        @(negedge DOTCK); rom_setup = 1; @(negedge DOTCK); rom_setup = 0; @(negedge DOTCK);
        check("boot ROM turns it off", big_on, 0);
        bus_write(12'h0EE, 16'd1); check("on", big_on, 1);
        offer = 0; repeat (5) @(negedge DOTCK); check("offer withdrawn turns it off", big_on, 0);
        offer = 1; repeat (5) @(negedge DOTCK);
        bus_write(12'h0EE, 16'd1); check("on", big_on, 1);
        _RESET = 0; @(negedge DOTCK); check("reset turns it off", big_on, 0); _RESET = 1;
        repeat (5) @(negedge DOTCK);

        // ---- 6. coherence: image in RAM, the OS sets base 3 and turns it on, a full scrub pass with snooped
        //      writes going on at the same time, then every word compared through the read port ----
        base_words = 3 * 16384;
        for (int w = 0; w < 64800; w++) mem[base_words + w] = img(w);
        ram_sel = 2'd3; repeat (5) @(negedge DOTCK);                // 2 MB
        bus_write(12'h0EC, 16'd3); bus_write(12'h0EE, 16'd1); check("coherence: on", big_on, 1);
        video_run = 1; writer_run = 1;
        repeat (66000 * 16) @(posedge DOTCK);                       // a little over one pass
        writer_run = 0;
        repeat (64) @(posedge DOTCK);
        $display("scrub at word %0d after one pass", dut.scrub_idx);
        for (int w = 0; w < 64800; w++) begin
            @(posedge clk_pixel); rd_addr_tb <= 16'(w);
            repeat (4) @(posedge clk_pixel);
            if (rd_data !== mem[base_words + w]) begin
                errors++;
                if (errors < 10) $display("FAIL coherence word %0d: copy %h RAM %h", w, rd_data, mem[base_words + w]);
            end
        end
        $display("coherence check done (%0d errors so far)", errors);

        // ---- 7. big_view: every pixel of sample rows against the image, x0 = 240 and 0 and 480. The raster is
        //      driven as HDMI_Interface sees it: cx/cy counting a 2200 x 1125 frame, cx_adj registered from cx + 7
        //      WITHOUT a wrap (so it runs to 2206 while cy has already moved on), starting 300 columns into the line
        //      before, so the look-ahead across the line end (and, for row 0, the frame end) is exercised ----
        video_run = 0;
        use_view = 1;
        foreach (x0_list[k]) begin
            x0 = x0_list[k];
            foreach (row_list[r]) begin
                automatic int yt = row_list[r];
                automatic int cxc = 1900;
                automatic int cyc = (yt == 0) ? 1124 : yt - 1;
                automatic int hv[6], hy[6];
                for (int i = 0; i < 6; i++) begin hv[i] = -1; hy[i] = -1; end
                cy = 11'(cyc);
                while (!(cyc == yt && cxc == 2199)) begin
                    @(posedge clk_pixel); #0.1;
                    // the screen pixel whose cx_adj was presented 5 clocks ago is on pix_a/pix_b now
                    if (hy[4] == yt) begin
                        automatic int d = (hv[4] >= 2200) ? hv[4] - 2200 : hv[4];
                        automatic int col = d - int'(x0);
                        if (col >= 0 && col < 1440) begin
                            automatic int ra = 2 * (yt / 3) + ((yt % 3) == 2);
                            automatic int rb = 2 * (yt / 3) + ((yt % 3) != 0);
                            automatic logic wa = mem[base_words + ra * 90 + col / 16][15 - (col % 16)];
                            automatic logic wb = mem[base_words + rb * 90 + col / 16][15 - (col % 16)];
                            if (pix_a !== wa || pix_b !== wb) begin
                                errors++;
                                if (errors < 20) $display("FAIL view x0=%0d y=%0d col=%0d: got %b%b want %b%b",
                                                          x0, yt, col, pix_a, pix_b, wa, wb);
                            end
                        end
                    end
                    for (int i = 5; i > 0; i--) begin hv[i] = hv[i-1]; hy[i] = hy[i-1]; end
                    // the next clock: cx_adj <= cx + 7, then cx/cy advance
                    hv[0] = cxc + 7;
                    hy[0] = (cxc + 7 < 2200) ? cyc : (cyc == 1124 ? 0 : cyc + 1);   // 2200+ paints the next line
                    cx_adj = 12'(cxc + 7);
                    if (cxc == 2199) begin cxc = 0; cyc = (cyc == 1124) ? 0 : cyc + 1; end else cxc++;
                    cy = 11'(cyc);
                end
            end
        end
        $display("==== %s: %0d errors (pixel half-period %.3f ns) ====", errors == 0 ? "PASS" : "FAIL", errors, PIX_HALF);
        $finish;
    end
endmodule
