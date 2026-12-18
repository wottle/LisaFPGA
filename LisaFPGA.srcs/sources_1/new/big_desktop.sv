`timescale 1ns / 1ps
// ---------------------------------------------------------------------------------------------
// big_desktop -- the "native 1440x720" desktop. NOT part of upstream LisaFPGA; written with an AI assistant.
//
// When the on-screen menu's NATIVE 1440X720 row is ON and the HDMI output is 1080p, the board OFFERS a 1440x720
// screen with tall (Lisa-shaped) pixels. A patched Lisa OS takes the offer at startup: it points the board at a
// 129,600-byte screen in RAM and turns it on, and HDMI_Interface then shows that screen instead of the 720x364 one.
//
// Registers (all in the CPU board's I/O space, so the CPU board's existing decoder supplies _DTACK):
//   $FCF8E8 / $FCF8EA  read 'LF' / 'DS' while the offer is made; elsewhere (and otherwise) the status register reads
//                      as before
//   $FCE0E8  read  offered width (1440), 0 with no offer
//   $FCE0EA  read  offered height (720), 0 with no offer
//   $FCE0EC  read  1 = tall pixels (with an offer)
//            write screen base in 32 KB units (low 6 bits), taken only while the big screen is off
//   $FCE0EE  read  1 while the big screen is on
//            write 1 turns it on, only if offered and base*32K + 129,600 <= the RAM size; 0 turns it off
// While NATIVE 1440X720 is ON these four words are carved out of the system control latch, where $E0E8-$E0EE would
// otherwise alias the SEG1/SEG2 bits; with it OFF nothing changes. Writes are taken while _LDS is asserted.
// The big screen goes off at _RESET, when the boot ROM is entered again (a ROM special I/O cycle with _START
// asserted), and as soon as the offer is withdrawn (menu OFF, or the 1024x768 output mode).
//
// The shadow copy: a block-RAM copy of the big screen (64,800 words), filled two ways on DOTCK:
//   - snoop: every RAM write that lands inside the screen (base..base+129,599) is copied in as it happens;
//   - scrub: while the big screen is on, the CPU board's video half-cycle reads the screen instead of the 32 KB
//     video page, one word per video cycle, and each word read is written here. The OS clears the screen in RAM
//     BEFORE it writes the base, so it is the scrub that brings the copy up to date (a full pass takes ~50 ms at
//     5 MHz). The Lisa's own video timing -- VSROM, vertical interrupt, serial number -- is not touched.
// HDMI_Interface reads the copy on clk_pixel with a fixed 3-clock latency.
// ---------------------------------------------------------------------------------------------
module big_desktop (
    input  logic        DOTCK,
    input  logic        _RESET,

    // Configuration from other clock domains; quasi-static (human speed), synchronised here
    input  logic        native_en_async,   // the menu row is ON: the four words are carved out of the latch
    input  logic        offer_async,       // ON and a 1080p output mode: the big screen is offered
    input  logic [1:0]  ram_sel_async,     // RAM size, RAM_SEL encoding: 0-3 = 512K / 1M / 1.5M / 2M

    // CPU board register access, DOTCK domain
    input  logic        ctl_sel,           // the CPU board's system-control-latch select ($FCE000-$FCE7FF)
    input  logic        sts_sel,           // its status-register select ($FCF800-$FCFFFF)
    input  logic [10:1] addr,
    input  logic        read,
    input  logic        _lds,
    input  logic [15:0] wdata,
    input  logic        rom_setup,         // a ROM special I/O cycle while _START is asserted
    output logic        ctl_hit,           // one of the four words: keep this access off the latch
    output logic        sts_hit,           // a signature word, read while offered
    output logic [15:0] rdata,

    // Video: the scrub
    output logic        big_on = 1'b0,
    output logic [20:1] scrub_addr = 20'd0, // the physical word the next video half-cycle should read
    input  logic        vid_cap,           // high for the clock on which vid_data holds the video word just read
    input  logic [15:0] vid_data,

    // Snoop of RAM writes (from the memory board)
    input  logic        snoop_we,
    input  logic [20:1] snoop_addr,
    input  logic [15:0] snoop_data,
    input  logic [1:0]  snoop_be,          // {upper, lower} byte

    // Read port for HDMI_Interface
    input  logic        clk_pixel,
    input  logic [15:0] rd_addr,           // word index 0..64799 (row * 90 + column / 16)
    output logic [15:0] rd_data            // 3 clk_pixel cycles after rd_addr
);
    localparam int unsigned SCREEN_WORDS = 64800;   // 1440 * 720 / 16
    localparam logic [15:0] WIDTH = 16'd1440, HEIGHT = 16'd720;

    // --- Configuration, synchronised to DOTCK ------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) logic native_en_int = 1'b0, native_en = 1'b0;
    (* ASYNC_REG = "TRUE" *) logic offer_int = 1'b0, offer = 1'b0;
    (* ASYNC_REG = "TRUE" *) logic [1:0] ram_sel_int = 2'd0, ram_sel = 2'd0;
    always_ff @(posedge DOTCK) begin
        native_en_int <= native_en_async; native_en <= native_en_int;
        offer_int     <= offer_async;     offer     <= offer_int;
        ram_sel_int   <= ram_sel_async;   ram_sel   <= ram_sel_int;
    end

    // --- Register decode ----------------------------------------------------------------------------------------
    // $E8-$EE (and $F8E8/$F8EA) all have A10..A3 = 0001_1101; A2..A1 pick the word
    logic word_match;
    assign word_match = (addr[10:3] == 8'b0001_1101);
    assign ctl_hit = ctl_sel && native_en && word_match;
    assign sts_hit = sts_sel && offer && word_match && !addr[2];

    logic [5:0] base = 6'd0;
    always_comb begin
        if (sts_hit)
            rdata = addr[1] ? 16'h4453 : 16'h4C46;                  // 'DS' : 'LF'
        else case (addr[2:1])
            2'd0: rdata = offer ? WIDTH  : 16'd0;
            2'd1: rdata = offer ? HEIGHT : 16'd0;
            2'd2: rdata = offer ? 16'd1  : 16'd0;                  // tall pixels
            default: rdata = {15'd0, big_on};
        endcase
    end

    // A write is taken once per bus cycle, one DOTCK after it is first seen (data is then settled on the bus)
    logic wr_cond, wr_q = 1'b0, wr_qq = 1'b0;
    logic [15:0] wdata_q;
    logic [1:0]  waddr_q;
    assign wr_cond = ctl_hit && !read && !_lds;
    // The screen fits if base*32K + 129,600 <= RAM size, i.e. the RAM has at least 4 more 32 KB units than base
    logic [6:0] ram_units;
    assign ram_units = {ram_sel, 4'd0} + 7'd16;                    // 16, 32, 48 or 64 units of 32 KB
    logic fits;
    assign fits = ({1'b0, base} + 7'd4) <= ram_units;

    always_ff @(posedge DOTCK) begin                               // data only: no reset needed
        wdata_q <= wdata;
        waddr_q <= addr[2:1];
    end
    always_ff @(posedge DOTCK, negedge _RESET) begin
        if (!_RESET) begin
            big_on <= 1'b0;
            base   <= 6'd0;
            wr_q   <= 1'b0;
            wr_qq  <= 1'b0;
        end else begin
            wr_q    <= wr_cond;
            wr_qq   <= wr_q;
            if (wr_q && !wr_qq) begin
                case (waddr_q)
                    2'd2: if (!big_on) base <= wdata_q[5:0];
                    2'd3: if (!wdata_q[0])        big_on <= 1'b0;
                          else if (offer && fits) big_on <= 1'b1;
                    default: ;                                     // width and height are read-only
                endcase
            end
            // Off rules: the boot ROM is back in charge, or the offer went away
            if (rom_setup || !offer) big_on <= 1'b0;
        end
    end

    // --- Scrub --------------------------------------------------------------------------------------------------
    // scrub_idx is the screen word the current video half-cycle reads; it moves on when that word has been captured.
    // It restarts from 0 whenever the big screen is off, so turning it on always begins a fresh pass.
    logic [15:0] scrub_idx = 16'd0;
    logic        scrub_we = 1'b0;
    logic [15:0] scrub_wa, scrub_wd;
    always_ff @(posedge DOTCK) begin
        scrub_we <= 1'b0;
        if (!big_on) begin
            scrub_idx <= 16'd0;
        end else if (vid_cap) begin
            scrub_we  <= 1'b1;
            scrub_wa  <= scrub_idx;
            scrub_wd  <= vid_data;
            scrub_idx <= (scrub_idx == 16'(SCREEN_WORDS - 1)) ? 16'd0 : scrub_idx + 16'd1;
        end
        scrub_addr <= {base, 14'd0} + {4'd0, scrub_idx};
    end

    // --- Snoop --------------------------------------------------------------------------------------------------
    // Registered once for timing (the address arrives from the memory controller's latches plus the live A20-A17)
    logic        sn_we = 1'b0;
    logic [20:1] sn_addr;
    logic [15:0] sn_data;
    logic [1:0]  sn_be;
    always_ff @(posedge DOTCK) begin
        sn_we   <= snoop_we;
        sn_addr <= snoop_addr;
        sn_data <= snoop_data;
        sn_be   <= snoop_be;
    end
    // Word offset from the screen base: the screen is 64,800 words, under 4 x 16K, so the page difference is 0..3
    logic [5:0]  sn_pdiff;
    logic [15:0] sn_off;
    logic        sn_in;
    assign sn_pdiff = sn_addr[20:15] - base;
    assign sn_off   = {sn_pdiff[1:0], sn_addr[14:1]};
    assign sn_in    = (sn_addr[20:15] >= base) && (sn_pdiff < 6'd4) && (sn_off < 16'(SCREEN_WORDS));

    // --- The copy: 64K x 16 simple dual-port block RAM (64,800 words used) --------------------------------------
    // Snoop writes happen in the CPU half of a memory cycle and scrub writes at the end of the video half, so they
    // never coincide; the snoop wins if they ever did.
    logic [1:0]  wea;
    logic [15:0] addra, dina;
    always_comb begin
        if (sn_we && sn_in) begin
            wea = sn_be;  addra = sn_off;   dina = sn_data;
        end else if (scrub_we) begin
            wea = 2'b11;  addra = scrub_wa; dina = scrub_wd;
        end else begin
            wea = 2'b00;  addra = scrub_wa; dina = scrub_wd;
        end
    end

    xpm_memory_sdpram #(
        .ADDR_WIDTH_A(16),
        .ADDR_WIDTH_B(16),
        .BYTE_WRITE_WIDTH_A(8),
        .CLOCKING_MODE("independent_clock"),
        .MEMORY_PRIMITIVE("block"),
        .MEMORY_SIZE(65536 * 16),
        .READ_DATA_WIDTH_B(16),
        .READ_LATENCY_B(3),            // the BRAM, its output register, and one stage for the cascade's output mux
        .WRITE_DATA_WIDTH_A(16),
        .WRITE_MODE_B("read_first"),
        .ECC_MODE("no_ecc"),
        .MEMORY_INIT_FILE("none"),
        .USE_MEM_INIT(0),
        .WAKEUP_TIME("disable_sleep"),
        .AUTO_SLEEP_TIME(0)
    ) shadow (
        .clka(DOTCK),
        .ena(1'b1),
        .wea(wea),
        .addra(addra),
        .dina(dina),
        .injectsbiterra(1'b0),
        .injectdbiterra(1'b0),
        .clkb(clk_pixel),
        .enb(1'b1),
        .regceb(1'b1),
        .rstb(1'b0),
        .addrb(rd_addr),
        .doutb(rd_data),
        .sbiterrb(),
        .dbiterrb(),
        .sleep(1'b0)
    );
endmodule

// ---------------------------------------------------------------------------------------------
// big_view -- the pixel-clock side of the native 1440x720 desktop, used by HDMI_Interface. Turns the (latency-
// compensated) HDMI column and the current row into a word address for big_desktop's copy and the bit to take from
// the word that comes back. Timing, in clk_pixel cycles after cx_adj: rd_addr is registered at +2, big_desktop's
// read returns the word at +5, and bit_idx is valid at +5 too -- the same +5 at which HDMI_Interface's own
// framebuffer word arrives, so the two paths share the rest of its pipeline.
// Rows: 720 source rows stretched to 1080 by showing each row once, then the next twice, alternately:
// source row = 2*(y/3) + (y%3 != 0). Columns: 1:1 from x0.
// ---------------------------------------------------------------------------------------------
module big_view (
    input  logic        clk_pixel,
    input  logic [11:0] cx_adj,       // HDMI column, already advanced by the pipeline latency
    input  logic [10:0] cy,           // HDMI row
    input  logic [10:0] x0,           // left edge of the 1440-wide picture
    output logic [15:0] rd_addr = 16'd0,
    output logic [3:0]  bit_idx = 4'd0  // bit of the returned word to show: 15 = the leftmost pixel of the word
);
    (* rom_style = "distributed" *) logic [9:0] src_row_lut [0:1079];
    initial for (int y = 0; y < 1080; y++) src_row_lut[y] = 10'(2 * (y / 3) + ((y % 3) != 0 ? 1 : 0));

    // Row base, from cy only -- constant along a line, so its two registers of lag cost nothing
    logic [9:0] src_row = 10'd0;
    (* use_dsp = "yes" *) logic [15:0] row_base = 16'd0;
    always_ff @(posedge clk_pixel) begin
        src_row  <= (cy < 11'd1080) ? src_row_lut[cy] : 10'd0;
        row_base <= 16'(src_row) * 16'd90;                  // 90 words of 16 pixels per row
    end

    logic [11:0] col = 12'd0;
    logic [3:0]  b2 = 4'd0, b3 = 4'd0, b4 = 4'd0;
    always_ff @(posedge clk_pixel) begin
        col     <= cx_adj - 12'(x0);                        // +1
        rd_addr <= row_base + 16'(col[10:4]);               // +2
        b2      <= ~col[3:0];                               // +2: column 0 of a word is its MSB
        b3      <= b2;
        b4      <= b3;
        bit_idx <= b4;                                      // +5
    end
endmodule
