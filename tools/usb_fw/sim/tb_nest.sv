// Nested-hub testbench: the real firmware behind three tiers of hubs, the shape of a 7-port hub (two hub
// chips in a chain) with an Apple keyboard (itself a hub) plugged into it.
//
//   board port 0 -- hubA (4 ports, the 7-port hub's first chip)
//                     port 1: hubB (4 ports, its second chip)
//                               port 1: LOW-speed keyboard  "lenovo"
//                               port 2: hubC (3 ports, the Apple keyboard's hub)
//                                         port 2: full-speed keyboard "apple" (built-in)
//                                         port 1: LOW-speed mouse     "mouse"
//                     port 2: full-speed keyboard "rx" (a wireless receiver)
// Run: sh tools/usb_fw/sim/run.sh tb_nest
`timescale 1ns/1ps
module tb_nest;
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
    assign (weak1, weak0) dp[1] = 1'b0;              // the host's pull-downs on the empty port
    assign (weak1, weak0) dm[1] = 1'b0;

    wire [4:1] adp, adm, bdp, bdm;
    wire [3:1] cdp, cdm;
    usb_hub_model #(.NPORTS(4), .NAME("hubA")) hubA (.dp(dp[0]), .dm(dm[0]), .ddp(adp), .ddm(adm));
    usb_hub_model #(.NPORTS(4), .NAME("hubB")) hubB (.dp(adp[1]), .dm(adm[1]), .ddp(bdp), .ddm(bdm));
    usb_dev_model #(.LS(0), .MOUSE(0), .NAME("rx"))     rx     (.dp(adp[2]), .dm(adm[2]));
    usb_dev_model #(.LS(1), .MOUSE(0), .NAME("lenovo")) lenovo (.dp(bdp[1]), .dm(bdm[1]));
    usb_hub_model #(.NPORTS(3), .NAME("hubC")) hubC (.dp(bdp[2]), .dm(bdm[2]), .ddp(cdp), .ddm(cdm));
    usb_dev_model #(.LS(0), .MOUSE(0), .NAME("apple"))  apple  (.dp(cdp[2]), .dm(cdm[2]));
    usb_dev_model #(.LS(1), .MOUSE(1), .NAME("mouse"))  mouse  (.dp(cdp[1]), .dm(cdm[1]));

    int failures = 0;
    function automatic void check(input bit cond, input string msg);
        if (!cond) begin failures++; $display("[%0t] tb: FAIL %s", $time, msg); end
        else $display("[%0t] tb: ok   %s", $time, msg);
    endfunction

    logic [55:0] kbd_seen [$];
    logic [18:0] mouse_seen [$];
    realtime     kbd_t [$];
    always @(posedge clk) begin
        if (kbd_report)   begin kbd_seen.push_back(kbd_data); kbd_t.push_back($realtime); end
        if (mouse_report) mouse_seen.push_back(mouse_data);
    end

    task automatic key(input string who, input byte code);
        // one key press, then its release, from the named keyboard
        case (who)
            "rx":     begin rx.queue_report('{8'h00, 8'h00, code, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00});
                            rx.queue_report('{8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00}); end
            "lenovo": begin lenovo.queue_report('{8'h00, 8'h00, code, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00});
                            lenovo.queue_report('{8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00}); end
            "apple":  begin apple.queue_report('{8'h00, 8'h00, code, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00});
                            apple.queue_report('{8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00}); end
        endcase
    endtask

    function automatic bit saw_key(input byte code, input realtime after);
        for (int i = 0; i < kbd_seen.size(); i++)
            if (kbd_t[i] >= after && kbd_seen[i][7:0] == code) return 1;
        return 0;
    endfunction

    initial begin
        realtime t0;
        repeat (20) @(posedge clk);
        reset = 0;
        fork
            wait (rx.boot_protocol && lenovo.boot_protocol && apple.boot_protocol && mouse.boot_protocol);
            #(4_000_000_000.0);
        join_any
        disable fork;
        $display("[%0t] tb: enumeration phase over", $time);
        check(hubA.configured, $sformatf("hubA configured (address %0d)", hubA.my_addr));
        check(hubB.configured, $sformatf("hubB (behind hubA) configured (address %0d)", hubB.my_addr));
        check(hubC.configured, $sformatf("hubC (behind hubB) configured (address %0d)", hubC.my_addr));
        check(rx.boot_protocol,     $sformatf("rx: full-speed keyboard, 1 hub deep (address %0d)", rx.my_addr));
        check(lenovo.boot_protocol, $sformatf("lenovo: low-speed keyboard, 2 hubs deep (address %0d)", lenovo.my_addr));
        check(apple.boot_protocol,  $sformatf("apple: full-speed keyboard, 3 hubs deep (address %0d)", apple.my_addr));
        check(mouse.boot_protocol,  $sformatf("mouse: low-speed mouse, 3 hubs deep (address %0d)", mouse.my_addr));

        // each keyboard types one key; each must arrive within 50 ms
        t0 = $realtime; key("rx", 8'h04);     #(50_000_000); check(saw_key(8'h04, t0), "rx key arrived within 50 ms");
        t0 = $realtime; key("lenovo", 8'h05); #(50_000_000); check(saw_key(8'h05, t0), "lenovo key arrived within 50 ms");
        t0 = $realtime; key("apple", 8'h06);  #(50_000_000); check(saw_key(8'h06, t0), "apple key arrived within 50 ms");
        mouse.queue_report('{8'h01, 8'h03, 8'hFD, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00});
        #(50_000_000);
        check(mouse_seen.size() >= 1, $sformatf("mouse reports: %0d", mouse_seen.size()));

        check(hubA.errors == 0 && hubB.errors == 0 && hubC.errors == 0 && rx.errors == 0 &&
              lenovo.errors == 0 && apple.errors == 0 && mouse.errors == 0,
              $sformatf("no protocol errors (hubs %0d/%0d/%0d, rx %0d, lenovo %0d, apple %0d, mouse %0d)",
                        hubA.errors, hubB.errors, hubC.errors, rx.errors, lenovo.errors, apple.errors, mouse.errors));
        $display("tb: %s (%0d failures)", failures ? "FAIL" : "PASS", failures);
        $finish;
    end
    initial begin #6_000_000_000.0; $display("tb: TIMEOUT -- FAIL"); $finish; end
endmodule
