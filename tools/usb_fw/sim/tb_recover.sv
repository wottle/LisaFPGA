// Recovery testbench: a hub or the keyboard behind it fails in one of six ways (scenarios 1 to 6), and the firmware must get
// the keyboard typing again without anything being unplugged.
//   1  the hub refuses its hub descriptor once, so its first setup fails
//   2  the hub stops answering altogether
//   3  the hub ignores requests but its status endpoint still answers (seen on the 2109:2815 switch)
//   4  the keyboard fails its setup four times: three tries in a row, then one after 2 s; the next comes 4 s later
//   5  the keyboard stops answering
//   6  as 4, but it works on the try after 2 s (a shorter run)
// Failures 2, 3 and 5 last until the device sees a reset. Run: sh tools/usb_fw/sim/run.sh tb_recover <scenario>
`timescale 1ns/1ps
module tb_recover;
    logic clk = 0, reset = 1;
    always #8.3333 clk = ~clk;                       // 60 MHz

    wire  [1:0] dp, dm;
    logic [1:0] dp_o, dm_o, oe;
    logic        kbd_report, mouse_report;
    logic [55:0] kbd_data;
    logic [18:0] mouse_data;
    logic [31:0] dbg;
    usb_softcpu #(.FIRMWARE("usb_host_fw.mem")) dut (
        .clk(clk), .reset(reset),
        .usb_dp_i(dp), .usb_dm_i(dm), .usb_dp_o(dp_o), .usb_dm_o(dm_o), .usb_oe(oe),
        .kbd_report(kbd_report), .kbd_data(kbd_data), .mouse_report(mouse_report), .mouse_data(mouse_data),
        .dbg_word(dbg));
    for (genvar p = 0; p < 2; p++) begin : pins
        assign dp[p] = oe[p] ? dp_o[p] : 1'bz;
        assign dm[p] = oe[p] ? dm_o[p] : 1'bz;
    end
    assign (weak1, weak0) dp[1] = 1'b0;
    assign (weak1, weak0) dm[1] = 1'b0;

    wire [2:1] hdp, hdm;
    usb_hub_model #(.NPORTS(2), .NAME("hub"), .PWR2GOOD(8'h05)) hub (.dp(dp[0]), .dm(dm[0]), .ddp(hdp), .ddm(hdm));
    usb_dev_model #(.LS(0), .MOUSE(0), .NAME("kbd")) kbd (.dp(hdp[1]), .dm(hdm[1]));

    int failures = 0, scn = 0, h0, k0;
    realtime t0;
    function automatic void check(input bit cond, input string msg);
        if (!cond) begin failures++; $display("[%0t] tb: FAIL %s", $time, msg); end
        else $display("[%0t] tb: ok   %s", $time, msg);
    endfunction
    int keys = 0;
    logic [7:0] last_key = 0;
    always @(posedge clk) if (kbd_report && kbd_data[7:0] != 0) begin keys++; last_key = kbd_data[7:0]; end

    task automatic wait_ready(input real ms, output bit ok);
        ok = 0;
        fork : w
            begin wait (kbd.boot_protocol); ok = 1; end
            #(ms * 1.0e6);
        join_any
        disable w;
    endtask
    task automatic type_key(input byte code, input string msg);
        kbd.queue_report('{8'h00, 8'h00, code, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00});
        kbd.queue_report('{8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00});
        #(60_000_000);
        check(last_key == code, msg);
    endtask

    initial begin
        bit ok; int fd;
        fd = $fopen("scenario.txt", "r");                       // written by run.sh
        void'($fscanf(fd, "%d", scn));
        if (scn < 1 || scn > 6) begin $display("tb: FAIL give a scenario, 1 to 6"); $finish; end
        if (scn == 1) hub.stall_hubdesc = 1;
        if (scn == 4) kbd.stall_cfg = 4;
        if (scn == 6) kbd.stall_cfg = 3;
        repeat (20) @(posedge clk);
        reset = 0;
        if (scn == 1 || scn == 4 || scn == 6) begin
            wait_ready(scn == 4 ? 9000 : 5000, ok);      // scenario 4 needs about 7 s
            check(ok, $sformatf("keyboard ready after %0.0f ms, %0d hub and %0d keyboard resets", $realtime / 1.0e6, hub.bus_resets, kbd.bus_resets));
            check(scn == 1 ? hub.stall_hubdesc == 0 : kbd.stall_cfg == 0, "the injected failures all happened");
        end else begin
            wait_ready(1000, ok);
            check(ok, "keyboard ready");
            type_key(8'h04, "types before the failure");
            h0 = hub.bus_resets; k0 = kbd.bus_resets; t0 = $realtime;
            if (scn == 2) hub.mute = 1;
            if (scn == 3) begin hub.mute_ep0 = 1; hub.c_conn[1] = 1; end    // and a port change it must ask about
            if (scn == 5) kbd.mute = 1;
            fork : r
                wait (!hub.mute && !hub.mute_ep0 && !kbd.mute && kbd.bus_resets > k0);
                #(3.0e9);
            join_any
            disable r;
            check(kbd.bus_resets > k0, "the firmware reset the failing device");
            wait_ready(1000, ok);
            check(ok, $sformatf("keyboard ready again %0.0f ms after the failure", ($realtime - t0) / 1.0e6));
            if (scn == 5) check(hub.bus_resets == h0, "without resetting the hub");
        end
        type_key(8'h05, "types afterwards");
        check(hub.errors == 0 && kbd.errors == 0, "no protocol errors");
        $display("tb: %s (%0d failures)", failures ? "FAIL" : "PASS", failures);
        $finish;
    end
endmodule
