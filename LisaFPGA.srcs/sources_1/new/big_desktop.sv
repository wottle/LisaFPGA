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
// compensated) HDMI column and the current row into reads of big_desktop's copy, and hands back, for each screen
// pixel, the two desktop pixels it is made of: pix_a and pix_b, valid 5 clk_pixel cycles after cx_adj -- the same +5
// at which HDMI_Interface's own framebuffer word arrives, so the two paths share the rest of its pipeline.
//
// Rows: 720 desktop rows fill the 1080 screen rows, 1.5 screen rows each, SMOOTHED: every 3 screen rows show
// desktop row A, then half A + half B, then B (A = 2k, B = 2k+1). So pix_a = pix_b except on the middle row, and
// HDMI_Interface shows white, black, or -- where they differ -- a half shade. Every desktop row thus gets exactly
// 1.5 rows' worth of light, instead of the old 1, 2, 1, 2 pattern that made alternate lines look heavier.
// Columns: 1:1 from x0.
//
// Two reads per 16-pixel word (row A and row B), time-multiplexed on big_desktop's single read port: the read
// side runs one word (16 columns) AHEAD of the screen -- the A word is addressed in phases 0-7, the B word in
// phases 8-15, each captured from the read port mid-way (phases 2 and 10, three clocks after its address) -- and
// both are moved into the shifting pair at phase 0 of the screen word. Looking 16 columns ahead also crosses the
// end of a line: the first word of a line is read at the end of the previous one, so cx_adj + 16 wraps at the
// 1080p line length (2200, both rates) and the row comes from the NEXT line (cy_next). cy is registered once here so
// it pairs with cx_adj, which HDMI_Interface registers from cx.
// ---------------------------------------------------------------------------------------------
module big_view (
    input  logic        clk_pixel,
    input  logic [11:0] cx_adj,       // HDMI column, already advanced by the pipeline latency (registered from cx)
    input  logic [10:0] cy,           // HDMI row (pairs with cx, so registered once here)
    input  logic [10:0] x0,           // left edge of the 1440-wide picture
    output logic [15:0] rd_addr = 16'd0,
    input  logic [15:0] rd_data,      // big_desktop's read port: 3 clk_pixel cycles after rd_addr
    output logic        pix_a = 1'b0, // the screen pixel's upper desktop pixel (raw bit, before INVID)
    output logic        pix_b = 1'b0  // its lower one (= pix_a except on the blended middle row of each three)
);
    localparam int FRAME_W = 2200;    // 1080p30 and 1080p60 share the 2200 x 1125 frame
    localparam int FRAME_H = 1125;
    localparam int LOOK    = 16;      // read one word ahead

    (* rom_style = "distributed" *) logic [9:0] row_a_lut [0:1079];
    (* rom_style = "distributed" *) logic [9:0] row_b_lut [0:1079];
    initial for (int y = 0; y < 1080; y++) begin
        row_a_lut[y] = 10'(2 * (y / 3) + ((y % 3) == 2 ? 1 : 0));
        row_b_lut[y] = 10'(2 * (y / 3) + ((y % 3) != 0 ? 1 : 0));
    end

    // cy and the row after it, both paired with cx_adj
    logic [10:0] cy_q = 11'd0, cy_next = 11'd0;
    always_ff @(posedge clk_pixel) begin
        cy_q    <= cy;
        cy_next <= (cy == 11'(FRAME_H - 1)) ? 11'd0 : cy + 11'd1;
    end

    // +1: the look-ahead column within its line, and that line
    logic [11:0] pw1 = 12'd0;
    logic [10:0] y1 = 11'd0;
    // +2: column relative to the picture, the two desktop rows
    logic [11:0] col2 = 12'd0;
    logic [9:0]  ra2 = 10'd0, rb2 = 10'd0;
    // +3: their word bases
    logic [11:0] col3 = 12'd0;
    (* use_dsp = "yes" *) logic [15:0] base_a3 = 16'd0, base_b3 = 16'd0;
    // +4 .. +7: the phase of the look-ahead column, following rd_addr to the read port's output
    logic [3:0]  ph4 = 4'd0, ph5 = 4'd0, ph6 = 4'd0, ph7 = 4'd0;
    logic [15:0] next_a = 16'd0, next_b = 16'd0;   // the look-ahead word pair, as captured
    logic [15:0] word_a = 16'd0, word_b = 16'd0;   // the pair being shown

    always_ff @(posedge clk_pixel) begin
        if (cx_adj >= 12'(FRAME_W - LOOK)) begin
            pw1 <= cx_adj - 12'(FRAME_W - LOOK);                 // (cx_adj itself runs on to FRAME_W + 6)
            y1  <= cy_next;
        end else begin
            pw1 <= cx_adj + 12'(LOOK);
            y1  <= cy_q;
        end

        col2 <= pw1 - 12'(x0);
        ra2  <= (y1 < 11'd1080) ? row_a_lut[y1] : 10'd0;
        rb2  <= (y1 < 11'd1080) ? row_b_lut[y1] : 10'd0;

        col3    <= col2;
        base_a3 <= 16'(ra2) * 16'd90;                            // 90 words of 16 pixels per row
        base_b3 <= 16'(rb2) * 16'd90;

        rd_addr <= (col3[3] ? base_b3 : base_a3) + 16'(col3[10:4]);   // +4: A in phases 0-7, B in 8-15
        ph4 <= col3[3:0];
        ph5 <= ph4;
        ph6 <= ph5;
        ph7 <= ph6;                                              // +7: rd_data is the word addressed at +4
        if (ph7 == 4'd2)  next_a <= rd_data;
        if (ph7 == 4'd10) next_b <= rd_data;

        // +5 out. ph4 is also the phase of the SCREEN column (16 behind the look-ahead): at phase 0 the screen
        // enters the word whose pair was captured last.
        if (ph4 == 4'd0) begin
            word_a <= next_a;
            word_b <= next_b;
            pix_a  <= next_a[15];                                // the first pixel of a word is its MSB
            pix_b  <= next_b[15];
        end else begin
            pix_a  <= word_a[~ph4];
            pix_b  <= word_b[~ph4];
        end
    end
endmodule
