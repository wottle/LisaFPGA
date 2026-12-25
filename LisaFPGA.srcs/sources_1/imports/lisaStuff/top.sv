`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: N/A
// Engineer: AlexTheCat123
// 
// Create Date: 08/29/2025 11:38:35 PM
// Design Name: The Apple Lisa - All Inside an FPGA!!!
// Module Name: top
// Project Name: LisaFPGA
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision: 1.6 - Fixed an issue where the Lite Adapter PWM signal would incorrectly be sent to the lower Twiggy drive in place of MT1
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


module top(
        input logic sysclk,

        output logic _VSYNC,
        output logic _HSYNC,
        output logic VID,
        output logic [5:0] CONT,
        input logic INVID,
        input logic SCANLINES,
        input logic FRAMERATE_SEL,

        output logic TONE,
        output logic [2:0] VC,

        output logic HDMI_CLK_N,
        output logic HDMI_CLK_P,
        output logic [2:0] HDMI_D_N,
        output logic [2:0] HDMI_D_P,

        output logic _CE_SRAM,
        output logic _OE_SRAM,
        output logic _WE_SRAM,
        output logic _UDS_SRAM,
        output logic _LDS_SRAM,
        output logic [20:1] A_SRAM,
        inout logic [15:0] D_SRAM,

        input logic [1:0] RAM_SEL,

        inout logic [5:0] ESFLOPPY_COMM_BUS,
        input logic RDA_ESFLOPPY,
        output logic WRD_ESFLOPPY,
        input logic SNS_ESFLOPPY,
        output logic _WRQ_ESFLOPPY,
        output logic HDS_ESFLOPPY,
        output logic [3:0] PH_ESFLOPPY,
        output logic MT1_ESFLOPPY,
        output logic MT0_ESFLOPPY,
        output logic _DR1_ESFLOPPY,
        output logic _DR0_ESFLOPPY,
        output logic PWM_ESFLOPPY,

        input logic LEFT_ESFLOPPY,
        input logic OK_ESFLOPPY,
        input logic RIGHT_ESFLOPPY,

        input logic RDA_EXTFLOPPY,
        output logic WRD_EXTFLOPPY,
        input logic SNS_EXTFLOPPY,
        output logic _WRQ_EXTFLOPPY,
        output logic HDS_EXTFLOPPY,
        output logic [3:0] PH_EXTFLOPPY,
        output logic MT1_EXTFLOPPY,
        output logic MT0_EXTFLOPPY,
        output logic _DR1_EXTFLOPPY,
        output logic _DR0_EXTFLOPPY,
        output logic PWM_EXTFLOPPY,

        input logic FLOPPY_SRC,

        inout logic [2:0] ESPROFILE_COMM_BUS,
        output logic _CMD_ESPROFILE,
        input logic _BSY_ESPROFILE,
        output logic R_W_ESPROFILE,
        output logic _STRB_ESPROFILE,
        inout logic _PRES_ESPROFILE,
        input logic _PARITY_ESPROFILE,
        input logic OCD_ESPROFILE,
        inout logic [7:0] PD_ESPROFILE,

        output logic _CMD_EXTPROFILE,
        input logic _BSY_EXTPROFILE,
        output logic R_W_EXTPROFILE,
        output logic _STRB_EXTPROFILE,
        inout logic _PRES_EXTPROFILE,
        input logic _PARITY_EXTPROFILE,
        input logic OCD_EXTPROFILE,
        inout logic [7:0] PD_EXTPROFILE,

        input logic HDD_SRC,

        inout logic KBD_DN,
        inout logic KBD_DP,

        inout logic KBD,

        input logic KBD_SEL,

        inout logic MOUSE_DN,
        inout logic MOUSE_DP,

        input logic [6:0] M_LISA,

        input logic MOUSE_SEL,

        // J21 header. [0] spoof-88 and [1] max-contrast are jumper inputs; [5:2] carry the external WiFi board's links in
        // ESP32 MODE = WIFI (see the ESP32 MODE block). Pull-ups/downs are per pin in the XDC.
        inout logic [5:0] GPIO,

        input logic SYNCA,
        output logic TXDA,
        output logic RTSA,
        output logic DTRA,
        input logic RXDA,
        input logic CTSA,
        input logic DCDA,
        output logic TRXCA,
        input logic RTXCA,
        output logic TXDB,
        output logic DTRB,
        output logic RTSB,
        input logic RXDB,
        input logic CTSB_TRXCB,

        output logic INTERNAL_SCC_EN,

        input logic _PWRSW,
        output logic ON,
        input logic _RSTSW,
        output logic _RESET,
        input logic _NMISW,

        input logic [1:0] SPEED_SEL,
        input logic CPU_ROM_SEL,
        input logic IO_ROM_SEL,

        // Configuration SPI flash, reused after configuration to hold saved settings.
        // These are the FPGA's own config pins (bank 14) driven as ordinary user I/O once
        // configuration is done; CCLK is absent because it is not a user pin at all and is
        // reached through the STARTUPE2 primitive inside settings_flash instead.
        // D02/D03 (L14/M14) are deliberately left unconnected: this part has the QE bit set at
        // the factory (the "Q" in W25Q128JVSIQ), so the flash's WP#/HOLD# functions are disabled
        // and those pins matter only for quad transfers, which we never issue.
        // D02/D03 are the flash's IO2/IO3, which double as WP# and HOLD# when the QE bit is clear.
        // Originally left floating on the assumption that this part's factory-set QE bit disables those
        // functions -- but a floating HOLD# reading low holds the flash inert, which matches the
        // all-0xFF JEDEC ID we saw. Drive them high so WP#/HOLD# are deasserted either way.
        output logic FLASH_D02,
        output logic FLASH_D03,
        output logic FLASH_CS_N,
        output logic FLASH_MOSI,
        input logic FLASH_MISO
    );

    // This is the board ID for the LisaFPGA identity register; software can read it to see if it's on a real Lisa or an FPGA
    // The identity register is just a byte-extended version of the system status register
    localparam logic [2:0] LisaFPGA_ID = 3'b110;
    // This flag says whether this is a LisaFPGA Desktop board (as opposed to a Motherboard Replacement)
    // It's also exposed as a field in the identity register
    localparam logic LisaFPGA_Desktop = 1'b1;

    // Whether the 1024x768@60Hz VESA mode is included in the build. All three modes (1080p30, 1080p60 and
    // 1024x768) are now selected at RUNTIME, not here -- the FRAMERATE jumper picks 1080p30 or 1080p60 exactly
    // as on a stock board, and the on-screen menu's RESOLUTION item cycles through all available modes.
    //   1'b1 = all three modes available (needs hdmi_clock_divider_1024x768; see tools/vivado_scripts/)
    //   1'b0 = 1080p30 and 1080p60 only; the 1024x768 clock mux stage and its whole scaling path fold away as
    //          dead code, giving a leaner build for boards that will never drive a 1024x768 panel
    // 0 since 2026-10-16: dropping it removes the 1024x768 MMCM and its scaling path (heat), and 1080p users lose
    // nothing. Turning it back on needs hdmi_clock_generator_1024x768 restored in HDMI_Interface (see the note there).
    localparam logic OUTPUT_1024X768 = 1'b0;

    // Horizontal placement of the image within the 1080p frame. The Lisa image is narrower than 1920 (1440 wide for
    // H ROMs, 1216 for 3A ROMs), so there's spare width to distribute; by default it's split evenly as left/right
    // letterbox bars. Set this to HALIGN_LEFT or HALIGN_RIGHT to push the image against that edge instead, which is
    // useful when the display sits behind a case cut-out that isn't itself centred on the panel.
    // This only affects the 1080p modes -- the 1024x768 mode has its own (always centred) 32px borders.
    localparam logic [1:0] HALIGN_CENTER = 2'd0;
    localparam logic [1:0] HALIGN_LEFT   = 2'd1;
    localparam logic [1:0] HALIGN_RIGHT  = 2'd2;
    // Neutral starting point only: with settings persisted in flash you tune and save rather than
    // baking a value in here, so centred is the sensible default for a board with nothing saved.
    localparam logic [1:0] OUTPUT_1080P_HALIGN = HALIGN_CENTER;

    // TEMPORARY DEBUG AID: set this to 1'b1 to tune the 1080p horizontal offset live, using the ESFloppy control
    // buttons, instead of rebuilding for every value. LEFT/RIGHT move the image (the offset is applied on top of
    // whatever OUTPUT_1080P_HALIGN starts it at), and OK toggles the step between 1px (fine) and 8px (coarse).
    // The current offset is drawn on-screen as three digits in the top-left corner, followed by C or F for the
    // step size -- read that number off, put it in OUTPUT_1080P_HALIGN (or hardcode it), then set this back to 0.
    // Note the ESFloppy OLED can't be used for this: it's wired to the ESFloppy ESP32's I2C, not to the FPGA.
    // Leave this at 1'b0 for normal builds -- it costs no logic when disabled, but it does steal the ESFloppy
    // buttons and paint over the top-left corner of the picture while enabled.
    localparam logic ALIGNMENT_TUNING_MODE = 1'b1;

    // Compiles an ILA into settings_flash to capture the SPI bus and the save sequencer over JTAG.
    // Purely a debug aid for the parked flash-persistence work (see CLAUDE.md) -- leave at 1'b0 for
    // normal builds. Setting it to 1'b1 requires tools/vivado_scripts/add_settings_ila.tcl to have
    // been run once in this project, otherwise synthesis fails with "module 'settings_ila' not found".
    localparam logic DEBUG_FLASH_ILA = 1'b0;

    // ---------------------------------------------------------------------------------------------
    // USB host speed support. The host cores are the m1nl fork of usb_hid_host (see top of the USB
    // section further down, and CLAUDE.md).
    //
    // 1 = low- AND full-speed devices, detected per device at attach. The cores run at 60MHz from the
    //     dedicated usb_fs_clock MMCM: 5x oversampling at full speed (12Mbps), and an internal /5
    //     prescaler giving 8x for low speed (1.5Mbps). Both ports keep working with low-speed
    //     keyboards and mice, and full-speed devices now work too. No hub support either way.
    // 0 = low speed only, exactly like the original core: 12MHz from clock_divider, no extra MMCM.
    //
    // Setting this to 1 requires tools/vivado_scripts/add_usb_fs_clock.tcl to have been run once (it
    // configures the usb_fs_clock IP for 60MHz), or synthesis fails with "module usb_fs_clock not
    // found". Re-run it if the IP still holds the 96MHz configuration from the earlier spike.
    localparam logic USB_FULL_SPEED = 1'b1;   // hardware-tested 2026-10-05: LS Lenovo, FS gaming keyboard, Keychron receiver

    // 1 = the soft-CPU USB host (usb_softcpu: PicoRV32 + usb_sie packet engines + C firmware from
    //     tools/usb_fw), which adds hub support and picks HID interfaces at runtime. 0 = the m1nl
    //     microcode cores above, the hardware-proven fallback. See docs/usb_softcpu_host_design.md.
    // Requires USB_FULL_SPEED = 1 (it runs on the 60MHz usbclk_core).
    localparam logic USB_HOST_SOFTCPU = 1'b1;

    // Compiles an ILA capturing the raw USB lines and each port's descriptor registers, for bring-up.
    // Requires tools/vivado_scripts/add_usb_ila.tcl to have been run once.
    localparam logic DEBUG_USB_ILA = 1'b0;    // OFF for production; check WHS on any build that toggles it
                                               // (soft-CPU host: the ILA also carries the firmware log). Never flash a build with it ON.

    // The internal Verilog SCC is now working, so enable the transceivers that hook it to the serial bus instead of using the external SCC
    assign INTERNAL_SCC_EN = 1'b0;

    // Pass the LEFT, OK, and RIGHT signals from the ESFloppy control buttons straight back out to the ESP32 again
    // Just pick three of the ESFLOPPY_COMM_BUS lines for this.
    // While the on-screen menu (or its adjust mode) has the buttons, ESFloppy sees them released (they are active low),
    // so menu presses never also act on ESFloppy's own screens; esf_btn_block comes from HDMI_Interface. It changes at
    // human speed and only gates three output pins, so it needs no synchroniser.
    logic esf_btn_block;
    assign ESFLOPPY_COMM_BUS[0] = LEFT_ESFLOPPY  | esf_btn_block;
    assign ESFLOPPY_COMM_BUS[1] = OK_ESFLOPPY    | esf_btn_block;
    assign ESFLOPPY_COMM_BUS[2] = RIGHT_ESFLOPPY | esf_btn_block;
    // Bits [5:3] are the WiFi-mode link to the ESP32 (MODE, serial TX, serial RX) -- see "ESP32 MODE" below.

    logic _SL0;
    logic _SH0;
    logic _SL1;
    logic _SH1;
    logic _SL2;
    logic _SH2;
    tri1 _INT0;
    tri1 _IAK0;
    tri1 _INT1;
    tri1 _IAK1; 
    tri1 _INT2; 
    tri1 _IAK2; 
    tri1 _RSIR; 
    tri1 _KBIR; 
    logic _IOIR; // Original is open-collector, we're making it a regular logic signal instead, so unidirectional now (out of I/O, into CPU)
    logic E;
    logic CPUCK;
    tri1 _LDMA; 
    tri1 _BGACK; 
    tri1 _BR; 
    logic _BG;
    logic [15:0] BD;
    logic [15:0] BD_CPU;
    logic BD_OE_CPU;
    logic [15:0] BD_IO;
    logic BD_OE_IO;
    logic [12:1] A;
    logic _VMA;
    logic _VPA; // Original is open-collector, we're making it a regular logic signal instead that gets muxed here in the top module
    logic _VPA_CPU; // It gets muxed from these
    logic VPA_OE_CPU;
    logic _VPA_IO;
    logic VPA_OE_IO;
    logic _DTACK; // Original is open-collector, we're making it a regular logic signal instead that gets muxed here in the top module
    logic _DTACK_CPU; // It gets muxed from these
    logic DTACK_OE_CPU;
    logic _DTACK_IO;
    logic DTACK_OE_IO;
    tri1 _AS;
    tri1 READ;
    tri1 _LDS;
    tri1 _UDS;
    logic _CSYNC;
    logic _INTIO;
    logic VA10B;
    logic VA9B;
    logic _R1;
    logic _R2;
    tri [15:0] MD;
    logic [15:0] MD_IN;
    logic [15:0] MD_OUT;
    logic [8:1] RA;
    logic A16;
    logic A17;
    logic A18;
    logic A19;
    logic MREAD;
    logic _CAS;
    logic _RAS;
    logic A20;
    logic _HDER; // Original is open-collector, we're making it a regular logic signal instead that gets muxed here in the top module
    logic _HDER_CPU; // It gets muxed from these
    logic HDER_OE_CPU;
    logic _HDER_MEM;
    logic HDER_OE_MEM;
    logic _SFER; // Original is open-collector, we're making it a regular logic signal instead that gets muxed here in the top module
    logic _SFER_CPU; // It gets muxed from these
    logic SFER_OE_CPU;
    logic _SFER_MEM;
    logic SFER_OE_MEM;
    logic VID_int;
    logic _NMI;
    logic VAL_LED;
    logic E_pos_phase;
    logic E_neg_phase;

    logic T1, T2, T3;

    assign _BGACK = 1'b1;
    assign _LDMA = 1'b1;
    assign _BR = 1'b1;
    assign _INT0 = 1'b1;
    assign _INT1 = 1'b1;
    assign _INT2 = 1'b1;

    logic DOTCK;
    logic sysclk_ibuf;    // raw IBUF output -- MMCM reference inputs ONLY, never a fabric clock
    logic sysclk_fabric;  // BUFG'd copy -- for logic clocked directly off sysclk

    IBUF sysclk_ibuf_buffer (
        .I(sysclk),
        .O(sysclk_ibuf)
    );

    // sysclk_ibuf goes straight to four MMCM reference inputs, which is fine on a dedicated route
    // (see the CLOCK_DEDICATED_ROUTE note in the XDC). But it must NOT clock fabric registers: with
    // no BUFG the net runs on general routing, and its insertion delay then depends on placement.
    // settings_flash alone puts ~250 registers on it, and on a build where they landed far apart the
    // clock arrived 3.796ns at one end and 7.646ns at the other -- 3.7ns of skew against 0.7ns of
    // data delay, which is 58 hold violations at WHS -3.211ns on same-clock, zero-logic-level paths.
    // It only ever passed before by luck: the DEBUG_FLASH_ILA builds needed a real clock buffer for
    // the debug core, so Vivado inserted a BUFG and everything downstream inherited a low-skew clock.
    // Turning the ILA off removed the buffer and exposed it.
    BUFG sysclk_fabric_bufg (
        .I(sysclk_ibuf),
        .O(sysclk_fabric)
    );

    logic COPCK;
    logic SCCCK_ungated;
    logic SCCCK;

    // We need to generate the 20.37504MHz DOTCK from the 125MHz sysclk
    // And the 3.9MHz COPCK, 3.68MHz SCCCK, and 16MHz C16M too
    logic C16M_ungated;
    logic C16M;
    logic COPCK_2x;
    logic SCCCK_2x;
    logic C5M_ungated;
    logic C5M;
    // This is the main Lisa dot clock before we gate it with the power switch; it can be anywhere from 20MHz to 75MHz
    logic DOTCK_ungated;
    // USB clocks. Two domains since the move to the m1nl usb_hid_host core:
    //   usbclk      - always the 12MHz from clock_divider. Clocks the Lisa-protocol modules
    //                 (usb_keyboard_interface / usb_mouse_interface), whose timing is in 12MHz cycles.
    //   usbclk_core - clocks the two USB host cores. 60MHz from the dedicated usb_fs_clock MMCM in a
    //                 USB_FULL_SPEED build (low- and full-speed devices, detected per device), or the
    //                 same 12MHz in a low-speed-only build.
    logic usbclk;       // 12MHz, Lisa-protocol side
    logic usbclk_ls;    // 12MHz, always generated by clock_divider
    logic usbclk_fs;    // 60MHz from HDMI_Interface's 1024x768 MMCM (used in a USB_FULL_SPEED build)
    logic usbclk_core;  // what the host cores run on
    assign usbclk = usbclk_ls;

    // We use an MMCM for this, but there's a catch
    // It can't generate either COPCK or SCCCK directly because the frequencies are too low
    // So instead, we generate 2x the frequency of each and divide it by 2 with flip-flops
    // We'll use this MMCM to generate everything but the DOTCK
    clock_divider primary_clock_divider (
        .sysclk(sysclk_ibuf),
        //.lisa_dotck(lisa_dotck_ungated), // dotck_20M
        .C16M(C16M_ungated),
        .COPCK_2x(COPCK_2x),
        .SCCCK_2x(SCCCK_2x),
        .C5M(C5M_ungated),
        .usbclk(usbclk_ls)
    );

    // Pick the USB clock at elaboration. Because this is a generate rather than a BUFGMUX, a
    // USB_FULL_SPEED = 0 build instantiates no extra MMCM and no extra BUFG -- it is identical to
    // the stock design. That matters: BUFGCTRL is already at 29 of 32.
    generate
    if (USB_FULL_SPEED) begin : g_usb_fs_clock
        // 60.000MHz from HDMI_Interface's 1024x768 MMCM (975MHz VCO / 16.25), which retired the dedicated usb_fs_clock
        // MMCM in 2026-10 to save ~0.12W of heat. The usb_fs_clock IP stays in the project but is no longer used.
        assign usbclk_core = usbclk_fs;
    end else begin : g_usb_ls_clock
        assign usbclk_core = usbclk_ls;
    end
    endgenerate

    // The DOTCK is a little bit different because we need to be able to select between multiple frequencies for it
    // So we generate all of the possible DOTCK frequencies with a separate MMCM, and then use clock muxing to pick which one we want
    logic dotck_20M;
    logic dotck_40M;
    logic dotck_60M;
    logic dotck_80M;

    // This second MMCM generates all of the dotck frequencies we can select from
    dotck_mmcm dotck_generator (
        .sysclk(sysclk_ibuf),
        .dotck_20M(dotck_20M),
        .dotck_40M(dotck_40M),
        .dotck_60M(dotck_60M),
        .dotck_80M(dotck_80M)
    );

    // Now we need to read the speed select inputs and pick which dot clock to use
    // We have to use special BUFGMUX primitives that are designed for clock muxing; clocks can't be safely routed through regular muxes
    // Each BUFGMUX can only select between two clocks, so we have to do it in multiple stages
    // One for 20 or 40M, one for 60 or 80M, and one for selecting between the two groups

    logic dotck_A, dotck_B;

    // SPEED_SEL is in an unknown clock domain, so let's bring it into the dotck_20M domain before feeding it into the muxes
    // This should help to get rid of any noise from flipping the switches too
    // The on-screen menu's CPU SPEED item can override the switches. cpu_speed_menu comes from HDMI_Interface
    // ({menu owns it, speed index 0-3 = 5/10/15/18.75MHz}, pixel clock domain) through a two-stage synchroniser.
    // A menu index is converted to switch polarity (~idx: both switches OFF = 2'b11 = 5MHz), so SPEED_SEL_dotck
    // means the same thing either way -- and it is what CPU_board reports to Lisa software, so the speed the
    // software reads is always the one actually running. A bit of the 3-bit value arriving a cycle before the
    // others can only pick a neighbouring speed for one cycle, which the glitch-free BUFGMUXes absorb.
    logic [2:0] cpu_speed_menu;
    (* ASYNC_REG = "TRUE" *) logic [2:0] speed_menu_int, speed_menu_sync;
    logic [1:0] SPEED_SEL_dotck;
    always_ff @(posedge dotck_20M) begin
        speed_menu_int  <= cpu_speed_menu;
        speed_menu_sync <= speed_menu_int;
        SPEED_SEL_dotck <= speed_menu_sync[2] ? ~speed_menu_sync[1:0] : SPEED_SEL;
    end

    // Use the first BUFGMUX to select between 20M and 40M
    BUFGMUX #(
        .CLK_SEL_TYPE("SYNC") // Synchronous clock switching vs async, doesn't really matter here
    ) dotck_mux_20M40M (
        .I0(dotck_20M), // The two clock inputs
        .I1(dotck_40M),
        .S(~SPEED_SEL_dotck[0]), // Our select line; inverted to match the way the switch is labeled on my PCB
        .O(dotck_A) // The output clock
    );

    // Now do it again for 60M and 80M
    BUFGMUX #(
        .CLK_SEL_TYPE("SYNC")
    ) dotck_mux_60M80M (
        .I0(dotck_60M),
        .I1(dotck_80M),
        .S(~SPEED_SEL_dotck[0]),
        .O(dotck_B)
    );

    // And finally, select between the two groups to get the final DOTCK
    BUFGMUX #(
        .CLK_SEL_TYPE("SYNC")
    ) dotck_final_mux (
        .I0(dotck_A), // 20M/40M group
        .I1(dotck_B), // 60M/80M group
        .S(~SPEED_SEL_dotck[1]), // Select between the two groups, once again inverted to match the PCB switch labeling
        .O(DOTCK_ungated) // Final DOTCK output
    );

    // Here's that division by 2
    always_ff @(posedge COPCK_2x) begin
        // In simulation, we need to give COPCK a defined state on reset
        `ifdef SIMULATION
            if (!_RSTSW) begin
                COPCK <= 1'b0;
            end else begin
                COPCK <= ~COPCK;
            end
        // But in real life, we don't want to do this; the COP should run at all times when powered on
        // And we just use whatever random state it happens to be in on power-up
        `else
            COPCK <= ~COPCK;
        `endif
    end

    // We need to do something similar for the SCCCK, but we also need to synchronize the reset signal into its clock domain before feeding it in
    (* ASYNC_REG = "TRUE" *) logic _RESET_SCCCK_int, _RESET_SCCCK_sync;
    always_ff @(posedge SCCCK_2x) begin
        _RESET_SCCCK_int <= _RESET;
        _RESET_SCCCK_sync <= _RESET_SCCCK_int;
    end
    // And now do the actual division by 2, using the synchronized reset signal
    always_ff @(posedge SCCCK_2x, negedge _RESET_SCCCK_sync) begin
        if (!_RESET_SCCCK_sync) begin
            SCCCK_ungated <= 1'b0;
        end else begin
            SCCCK_ungated <= ~SCCCK_ungated;
        end
    end

    `ifdef SIMULATION
        // In simulation, we want the Lisa to always be on, so we don't gate the clocks
        assign DOTCK = DOTCK_ungated;
        assign C16M = C16M_ungated;
        assign SCCCK = SCCCK_ungated;
        assign C5M = C5M_ungated;
    `else
        // In real life, we gate the clocks based on the ON signal
        // Use BUFGCE primitives for this; clocks shouldn't be routed through regular muxes
        // We also need to synchronize the ON signal to each clock domain before feeding it into each BUFGCE
        (* ASYNC_REG = "TRUE" *) logic ON_int_dotck, ON_int_c16m, ON_int_sccck, ON_int_c5m;
        (* ASYNC_REG = "TRUE" *) logic ON_sync_dotck, ON_sync_c16m, ON_sync_sccck, ON_sync_c5m;
        always_ff @(posedge DOTCK_ungated) begin
            ON_int_dotck <= ON;
            ON_sync_dotck <= ON_int_dotck;
        end
        always_ff @(posedge C16M_ungated) begin
            ON_int_c16m <= ON;
            ON_sync_c16m <= ON_int_c16m;
        end
        always_ff @(posedge SCCCK_ungated) begin
            ON_int_sccck <= ON;
            ON_sync_sccck <= ON_int_sccck;
        end
        always_ff @(posedge C5M_ungated) begin
            ON_int_c5m <= ON;
            ON_sync_c5m <= ON_int_c5m;
        end
        // Now use the synchronized versions of ON as the clock enable signals for the BUFGCEs
        BUFGCE DOTCK_bufg (
            .I(DOTCK_ungated), // Input clock
            .CE(ON_sync_dotck), // Clock enable (1 = pass clock through, 0 = hold low)
            .O(DOTCK) // Output clock
        );
        BUFGCE C16M_bufg (
            .I(C16M_ungated),
            .CE(ON_sync_c16m),
            .O(C16M)
        );
        BUFGCE SCCCK_bufg (
            .I(SCCCK_ungated),
            .CE(ON_sync_sccck),
            .O(SCCCK)
        );
        BUFGCE C5M_bufg (
            .I(C5M_ungated),
            .CE(ON_sync_c5m),
            .O(C5M)
        );
        // This was the old and dumb way of doing things; it's a good thing I stopped doing it like this
        //assign lisa_dotck = (ON) ? lisa_dotck_ungated : 1'b0;
        //assign C16M = (ON) ? C16M_ungated : 1'b0;
        //assign SCCCK = (ON) ? SCCCK_ungated : 1'b0;
        //assign C5M = (ON) ? C5M_ungated : 1'b0;
    `endif

    // Virtual presses of the power and reset buttons from the WiFi board (lisanet_ctrl, sysclk domain, active high),
    // synchronised into COPCK_2x and combined with the real buttons below (active low at the pins).
    logic ctrl_pwr_press, ctrl_rst_press, ctrl_nmi_press;
    (* ASYNC_REG = "TRUE" *) logic ctrl_pwr_int, ctrl_pwr_sync, ctrl_rst_int, ctrl_rst_sync, ctrl_nmi_int, ctrl_nmi_sync;
    always_ff @(posedge COPCK_2x) begin
        ctrl_pwr_int  <= ctrl_pwr_press;
        ctrl_pwr_sync <= ctrl_pwr_int;
        ctrl_rst_int  <= ctrl_rst_press;
        ctrl_rst_sync <= ctrl_rst_int;
        ctrl_nmi_int  <= ctrl_nmi_press;
        ctrl_nmi_sync <= ctrl_nmi_int;
    end

    logic _RSTSW_int;

    // We need to be able to reset when the COP turns the Lisa on too, not just when the reset button is pressed
    // Otherwise, many things will work, but some will be in bad states at power-on
    // Like the 6504 for instance, which will pick up executing code wherever it left off when the Lisa was last powered down
    logic ON_prev;
    logic ON_rising;

    always_ff @(posedge COPCK_2x) begin
        ON_prev <= ON;
        _RSTSW_int <= _RSTSW & ~ctrl_rst_sync & ~(ON & ~ON_prev); // (the WiFi board's virtual reset too) Detect the rising edge of ON and use that plus the reset switch to reset the system
    end

    // We also need to do some stuff with the _PWRSW signal to address a bug in the original Lisa system
    // On the original Lisa, if you held the power button down for too long when trying to turn on, you'd get an Error 52
    // So the simple fix here is to detect the falling edge of _PWRSW and just assert the power signal for a brief period after that occurs
    // As opposed to the entire time that _PWRSW is low

    // First, synchronize the _PWRSW signal to the COPCK domain
    (* ASYNC_REG = "TRUE" *) logic _PWRSW_int, _PWRSW_sync;
    always_ff @(posedge COPCK_2x) begin
        _PWRSW_int <= _PWRSW & ~ctrl_pwr_sync;   // the real button, or the WiFi board's virtual press
        _PWRSW_sync <= _PWRSW_int;
    end
    // Now detect the falling edge of the synchronized version of _PWRSW
    logic _PWRSW_sync_prev;
    always_ff @(posedge COPCK_2x) begin
        _PWRSW_sync_prev <= _PWRSW_sync;
    end
    // And now generate a pulse whenever we see a falling edge on _PWRSW_sync
    logic _PWRSW_falling;
    logic [15:0] _PWRSW_pulse_counter; // We want the pulse to last a little more than just 1 clock, so make a counter to allow this
    always_ff @(posedge COPCK_2x) begin
        if (_PWRSW_sync_prev && !_PWRSW_sync) begin
            _PWRSW_falling <= 1'b0; // If we see a falling edge, start the pulse
            _PWRSW_pulse_counter <= 16'h0; // Reset the counter at the start of the pulse just in case it's not already reset
        end else if (!_PWRSW_falling) begin
            // We end up here if we're in the middle of a pulse
            if (_PWRSW_pulse_counter == 16'hFFFF) begin
                _PWRSW_falling <= 1'b1; // If a (rather arbitrary) FFFF clock cycles have passed, end the pulse
            end else begin
                _PWRSW_pulse_counter <= _PWRSW_pulse_counter + 1; // Otherwise, increment the counter and keep going
            end
        end else begin
            _PWRSW_pulse_counter <= 16'h0; //If we're not in a pulse, make sure the counter is reset
            _PWRSW_falling <= 1'b1; // And make sure the falling signal is deasserted
        end
    end

    // We need a version of _RSTSW_int synchronized into the DOTCK domain for the CPU board, so do that now
    (* ASYNC_REG = "TRUE" *) logic _RSTSW_dotck_int, _RSTSW_dotck;
    always_ff @(posedge DOTCK_ungated) begin
        _RSTSW_dotck_int <= _RSTSW_int;
        _RSTSW_dotck <= _RSTSW_dotck_int;
    end

    // Note the inversion of _VSYNC and VID here; the LS132 on the motherboard does this
    logic _VSYNC_int;
    assign _VSYNC = ~_VSYNC_int;
    assign VID = ~VID_int;

    logic tmds_clock;
    logic [2:0] tmds;

    logic VA_overflow;
    logic _clr_vid_clk;

    // ---------------------------------------------------------------------------------------------
    // Saved settings in the configuration flash (see settings_flash.sv). READ-ONLY for now: the
    // erase/program path exists in the module but nothing requests a save yet, so this build cannot
    // touch the flash contents. That is deliberate -- it proves the whole read path (STARTUPE2, the
    // pin constraints, the shift engine, the checksum) with zero risk to the boot image.
    // A blank sector reads as 0xFF, fails the magic check, and falls back to compile-time defaults.
    // ---------------------------------------------------------------------------------------------
    logic [87:0] settings_data;
    logic settings_valid, settings_load_done, settings_busy;
    logic [23:0] settings_jedec_id;
    logic [23:0] settings_dbg_word;
    logic settings_loaded = 1'b0;   // latched level: "the load has finished, data is stable"
    logic settings_load_req = 1'b1; // one-shot request, cleared once the load starts

    always_ff @(posedge sysclk_fabric) begin
        if (settings_busy) settings_load_req <= 1'b0;
        if (settings_load_done) settings_loaded <= 1'b1;
    end

    // Save handshake. settings_save_req is a level raised in the pixel domain; sync it here, take its
    // rising edge as a one-shot do_save, and report completion back as a level the pixel side syncs.
    // The 88-bit payload needs no synchroniser: HDMI_Interface latches it into a register at the moment
    // SAVE is picked and holds it until the write finishes, so it is stable throughout.
    logic [87:0] settings_save_data;
    logic settings_save_req;
    (* ASYNC_REG = "TRUE" *) logic save_req_int, save_req_sync;
    logic save_req_sync_q = 1'b0;
    logic do_save_pulse = 1'b0;
    logic saving = 1'b0, saw_busy = 1'b0, settings_save_done = 1'b0;

    always_ff @(posedge sysclk_fabric) begin
        save_req_int  <= settings_save_req;
        save_req_sync <= save_req_int;
        save_req_sync_q <= save_req_sync;

        do_save_pulse <= save_req_sync && !save_req_sync_q;   // rising edge only

        if (do_save_pulse) begin
            saving   <= 1'b1;
            saw_busy <= 1'b0;
        end else if (saving) begin
            // busy goes high a cycle or two after the pulse, so wait to actually see it before
            // treating its removal as completion -- otherwise we would finish instantly
            if (settings_busy) saw_busy <= 1'b1;
            else if (saw_busy) begin
                saving <= 1'b0;
                settings_save_done <= 1'b1;
            end
        end
        // Hold done until the requester drops its request, then rearm
        if (!save_req_sync) settings_save_done <= 1'b0;
    end

    assign FLASH_D02 = 1'b1;   // WP#  deasserted
    assign FLASH_D03 = 1'b1;   // HOLD# deasserted

    settings_flash #(
        .DEBUG_ILA(DEBUG_FLASH_ILA)
    ) settings_store (
        .clk(sysclk_fabric),
        .rst(1'b0),
        .do_load(settings_load_req),
        .do_save(do_save_pulse),
        .busy(settings_busy),
        .load_done(settings_load_done),
        .load_valid(settings_valid),
        .settings_in(settings_save_data),
        .settings_out(settings_data),
        .jedec_id(settings_jedec_id),
        .dbg_word(settings_dbg_word),
        .flash_cs_n(FLASH_CS_N),
        .flash_mosi(FLASH_MOSI),
        .flash_miso(FLASH_MISO)
    );

    // ---------------------------------------------------------------------------------------------
    // ESP32 MODE: the on-screen menu picks FLOPPY (the default), WIFI FDD or WIFI HDD. See
    // docs/superpowers/specs/2026-10-10-esp32-wifi-mode-design.md.
    //
    // The board's own ESP32s have no antenna (LNA_IN is unconnected on the rev 3 PCB), so WIFI mode uses an EXTERNAL
    // antenna-equipped ESP32 board (a XIAO ESP32S3) on header J21. One of the board's ESP32s becomes its SD-card
    // server: ESFloppy in WIFI FDD, ESProFile in WIFI HDD (so the Lisa's hard disk is offline in WIFI HDD). In both:
    //   GPIO[2] (J21 pin 5)   Lisa Serial A data out (the SCC's TXDA) -> WiFi board
    //   GPIO[3] (J21 pin 7)   WiFi board -> the SCC's RXDA                         (XDC pull-up: idles at mark)
    //   GPIO[4] (J21 pin 2)   SD server -> WiFi board
    //   GPIO[5] (J21 pin 4)   WiFi board -> SD server                              (XDC pull-up: idles at mark)
    // and, per target:
    //                         ESFloppy (WIFI FDD)                ESProFile (WIFI HDD)
    //   MODE, 1 = serve       ESFLOPPY_COMM_BUS[3] (its GPIO37)  ESPROFILE_COMM_BUS[0] (its GPIO36)
    //   WiFi board -> it      ESFLOPPY_COMM_BUS[4] (GPIO38)      ESPROFILE_COMM_BUS[1] (GPIO37)
    //   it -> WiFi board      ESFLOPPY_COMM_BUS[5] (GPIO39)      ESPROFILE_COMM_BUS[2] (GPIO38)
    // The link is a plain wire through the FPGA (no SCC, no clock), so it can run at megabaud. The "it -> WiFi board"
    // lines are NEVER driven by the FPGA (XDC pull-ups), so an ESP32 can't fight the FPGA for them during a mode
    // change. ESProFile, when not the target, sees its MODE and link-input lines held at 0. ESFloppy's link stays
    // connected in NORMAL too (MODE 0, so it remains the floppy drive) for the floppy remote control; only in WIFI HDD
    // is its link input held at 0.
    // ESPROFILE_COMM_BUS was a hard-coded 3'b101 that ESProFile's firmware never read. SCC channel A is cut off from
    // the physical Serial A pins in both WIFI modes, with CTS, DCD and DSR held asserted (no hardware flow control
    // yet); the physical TXDA pin is parked at mark. Serial B moves to GPIO2/3 instead when the web page's FujiNet
    // setting is on (below).
    // ---------------------------------------------------------------------------------------------
    logic esp_wifi_mode_menu;   // clk_pixel domain, straight from the menu
    logic esp_target_hdd_menu;  // clk_pixel domain: 0 = ESFloppy, 1 = ESProFile; only ever 1 in WIFI
    logic wifi_present_menu;    // clk_pixel domain: a WiFi board is on J21 (its idle-high TX seen on GPIO5)
    // Only the MODE pins and the link mux need the target, so it is synchronised into sysclk alone. The two flags
    // cross independently; a mode change can show a mixed state for one clock, far shorter than the 300 ms an ESP32
    // waits before acting on its MODE line.
    (* ASYNC_REG = "TRUE" *) logic esp_hdd_sys_int, esp_hdd_sys;
    always_ff @(posedge sysclk_fabric) begin
        esp_hdd_sys_int <= esp_target_hdd_menu;
        esp_hdd_sys     <= esp_hdd_sys_int;
    end
    // Two destinations, two synchronisers. The MODE pin follows sysclk, which runs whether or not the Lisa is
    // switched on (so a saved WIFI mode reaches the ESP32 at power-up). The SCC mux follows DOTCK, the SCC's own
    // clock. Only the level crosses, and it changes at human speed.
    (* ASYNC_REG = "TRUE" *) logic esp_mode_sys_int, esp_mode_sys;
    (* ASYNC_REG = "TRUE" *) logic esp_mode_dot_int, esp_mode_dot;
    always_ff @(posedge sysclk_fabric) begin
        esp_mode_sys_int <= esp_wifi_mode_menu & wifi_present_menu;   // no board on J21: both ESP32s stay NORMAL
        esp_mode_sys     <= esp_mode_sys_int;
    end
    // Serial B to the WiFi board (the web page's FujiNet setting, in any ESP32 mode). It shares GPIO2/3 with the Serial
    // A modem, and wins: with it on, Serial A stays on its real port even in WIFI FDD. So esp_mode_dot means "Serial A
    // goes to the WiFi board", which is no longer quite the same as the ESP32 mode (esp_mode_sys still is).
    // Value 2 is a bench test: the REAL Serial B port is wired straight to the WiFi board instead (and the SCC sees an
    // idle line), so a PC on the board's Serial B USB port can talk to the FujiNet adapter.
    logic [1:0] serial_b_wifi_menu;   // clk_pixel domain, from HDMI_Interface (SET reg 13): 0 off, 1 SCC, 2 bench test
    (* ASYNC_REG = "TRUE" *) logic [1:0] serb_dot_int, serb_dot;
    logic serb_on, serb_bridge;
    assign serb_on     = serb_dot != 2'd0;
    assign serb_bridge = serb_dot == 2'd2;
    always_ff @(posedge DOTCK) begin
        esp_mode_dot_int <= esp_wifi_mode_menu & wifi_present_menu & (serial_b_wifi_menu == 2'd0);
        esp_mode_dot     <= esp_mode_dot_int;
        serb_dot_int     <= wifi_present_menu ? serial_b_wifi_menu : 2'd0;
        serb_dot         <= serb_dot_int;
    end

    // What the SCC's channel A actually sees. These replace the Serial A pins on the IO_board connections below.
    logic txda_core, rxda_core, ctsa_core, dcda_core, synca_core;
    assign TXDA       = esp_mode_dot ? 1'b1 : txda_core;                 // park the physical TXD at mark in WIFI mode
    assign rxda_core  = esp_mode_dot ? GPIO[3] : RXDA;                   // the WiFi board on J21, or the real port
    assign ctsa_core  = esp_mode_dot ? 1'b0 : CTSA;                      // active low: asserted
    assign dcda_core  = esp_mode_dot ? 1'b0 : DCDA;
    assign synca_core = esp_mode_dot ? 1'b0 : SYNCA;                     // DSR, active low: asserted
    // ...and channel B, for the WiFi board's FujiNet adapter. Channel B has only CTS (shared with its TX clock input,
    // unused in async mode), held asserted like Serial A's; the physical TXDB is parked at mark -- or, in the bench test,
    // carries the WiFi board's transmit data, a plain wire with no clock.
    logic txdb_core, rxdb_core, ctsb_core;
    assign TXDB       = serb_bridge ? GPIO[3] : serb_on ? 1'b1 : txdb_core;
    assign rxdb_core  = serb_bridge ? 1'b1 : serb_on ? GPIO[3] : RXDB;
    assign ctsb_core  = serb_on ? 1'b0 : CTSB_TRXCB;

    logic serve_fdd, serve_hdd;                                          // which ESP32 is the SD server
    assign serve_fdd = esp_mode_sys & ~esp_hdd_sys;
    assign serve_hdd = esp_mode_sys &  esp_hdd_sys;

    assign GPIO[2] = serb_bridge  ? RXDB                                 // the real Serial B port -> WiFi board (bench test)
                   : serb_on      ? txdb_core                            // Lisa Serial B -> WiFi board (FujiNet)
                   : esp_mode_dot ? txda_core : 1'bz;                    // Lisa Serial A -> WiFi board (modem)
    // The WiFi board's control channel into the FPGA itself (settings, ESP32 mode, power and reset): it listens on
    // GPIO5 in every mode and replies on GPIO4 once the serving ESP32's TX has been idle a while. See lisanet_ctrl.sv.
    logic        ctrl_tx, ctrl_tx_en;
    logic [15:0] ctrl_web_req;
    logic        ctrl_web_ack;
    logic [111:0] ctrl_status;      // bytes 0-12 for the WiFi board; byte 13 (the menu itself) only for osd_mirror
    // The web page's overrides of the INVERSE VIDEO jumper, the ROM switches and the RAM SIZE jumpers (HDMI_Interface
    // holds and saves them; see its cfg_ovr port). Toggles are XORed onto the pins, so the switches still work.
    logic [5:0] lnet_cfg_ovr;
    logic invid_eff, cpu_rom_eff, io_rom_eff;
    logic [1:0] ram_sel_eff;
    assign invid_eff   = INVID ^ lnet_cfg_ovr[0];
    assign cpu_rom_eff = CPU_ROM_SEL ^ lnet_cfg_ovr[1];
    assign io_rom_eff  = IO_ROM_SEL ^ lnet_cfg_ovr[2];
    assign ram_sel_eff = lnet_cfg_ovr[5] ? lnet_cfg_ovr[4:3] : RAM_SEL;
    lisanet_ctrl lisanet_control (
        .clk(sysclk_fabric),
        .rx_pin(GPIO[5]),
        .sd_tx_pin(serve_hdd ? ESPROFILE_COMM_BUS[2] : ESFLOPPY_COMM_BUS[5]),   // ESFloppy's idles high (pull-up)
        .tx(ctrl_tx),
        .tx_en(ctrl_tx_en),
        .status_in(ctrl_status[103:0]),
        .web_req(ctrl_web_req),
        .web_ack(ctrl_web_ack),
        .pwr_press(ctrl_pwr_press),
        .rst_press(ctrl_rst_press),
        .nmi_press(ctrl_nmi_press)
    );

    // In NORMAL, ESFloppy (still the Lisa's floppy drive) is on the link too: its drive firmware answers the WiFi
    // board's floppy remote-control commands (what is inserted, insert, eject) while the Lisa runs. Firmware without
    // them leaves its TX pin alone, and the XDC pull-up keeps the line at mark, as the old constant 1 did.
    assign GPIO[4] = ctrl_tx_en ? ctrl_tx                                 // the FPGA's own reply (lisanet_ctrl)
                   : serve_hdd ? ESPROFILE_COMM_BUS[2]                   // SD server (WIFI HDD) -> WiFi board
                   : (serve_fdd | wifi_present_menu) ? ESFLOPPY_COMM_BUS[5]   // ESFloppy, server or drive -> WiFi board
                   : 1'bz;
    assign GPIO[3] = 1'bz;                                               // inputs only
    assign GPIO[5] = 1'bz;
    assign GPIO[1:0] = 2'bzz;                                            // jumper inputs, never driven

    // ESFloppy's OLED copy of the on-screen menu: osd_mirror sends the menu's state on ESFloppy's link input, between
    // the WiFi board's requests (see lisanet_ctrl.sv). Not while ESFloppy is the SD server, which has no screen.
    logic mirror_tx, mirror_tx_en;
    osd_mirror esfloppy_osd_mirror (
        .clk(sysclk_fabric),
        .enable(~serve_fdd),
        .xiao_tx_pin(GPIO[5]),
        .status_in(ctrl_status),
        .tx(mirror_tx),
        .tx_en(mirror_tx_en)
    );

    assign ESFLOPPY_COMM_BUS[3] = serve_fdd;
    // WiFi board -> ESFloppy (server, or drive in NORMAL). With no board, or while ESProFile is the server, the line
    // idles high (mark) rather than low, so ESFloppy's drive firmware brings its link up and can receive the menu frames.
    // That firmware only ever transmits answers to requests, so it stays silent there. wifi_present_menu is a clk_pixel
    // level that changes at human speed; like the other mode levels it only steers a pin.
    assign ESFLOPPY_COMM_BUS[4] = mirror_tx_en ? mirror_tx
                                : (serve_hdd | ~wifi_present_menu) ? 1'b1 : GPIO[5];
    // ESFLOPPY_COMM_BUS[5] deliberately has no driver (see above)
    assign ESPROFILE_COMM_BUS[0] = serve_hdd;
    assign ESPROFILE_COMM_BUS[1] = serve_hdd ? GPIO[5] : 1'b0;           // WiFi board -> ESProFile
    assign ESPROFILE_COMM_BUS[2] = 1'bz;                                 // ESProFile -> WiFi board: never driven

    // Native 1440x720 desktop (big_desktop.sv, instantiated below HDMI_Interface)
    logic big_native_en, big_offer, big_on;
    logic big_ctl_sel, big_sts_sel, big_rom_setup, big_vid_cap, big_ctl_hit, big_sts_hit;
    logic [10:1] big_addr;
    logic [15:0] big_wdata, big_rdata, big_rd_addr, big_rd_data;
    logic [20:1] big_scrub_addr;
    logic big_snoop_we;
    logic [20:1] big_snoop_addr;
    logic [15:0] big_snoop_data;
    logic [1:0] big_snoop_be;
    logic clk_pixel_hdmi;          // HDMI_Interface's muxed pixel clock, for big_desktop's read port

    HDMI_Interface #(
        .OUTPUT_1024X768(OUTPUT_1024X768),
        .HALIGN_1080P(OUTPUT_1080P_HALIGN),
        .ALIGNMENT_TUNING_MODE(ALIGNMENT_TUNING_MODE)
    ) lisa_hdmi_output(
        // ESFloppy control buttons, borrowed for live alignment tuning when ALIGNMENT_TUNING_MODE is set.
        // They're still passed through to the ESP32 as usual (see ESFLOPPY_COMM_BUS above), so nothing is broken
        // for ESFloppy; these are just an extra read of the same pins. Active low (1k pull-ups to 3V3).
        // Saved settings from the config flash; settings_loaded is a level that goes high once
        // the read has completed, at which point settings_data is stable and never changes again
        .settings_loaded(settings_loaded),
        .settings_valid(settings_valid),
        .settings_data(settings_data),
        .settings_save_done(settings_save_done),
        .settings_save_data(settings_save_data),
        .settings_save_req(settings_save_req),
        .cpu_speed(cpu_speed_menu),
        .esp_wifi_mode(esp_wifi_mode_menu),
        .esp_target_hdd(esp_target_hdd_menu),
        .wifi_board_line(GPIO[5]),
        .wifi_board_present(wifi_present_menu),
        .serial_b_wifi(serial_b_wifi_menu),
        .web_req(ctrl_web_req),
        .web_ack(ctrl_web_ack),
        .ctrl_status(ctrl_status),
        .esf_btn_block(esf_btn_block),
        .cfg_pins({RAM_SEL, IO_ROM_SEL, CPU_ROM_SEL, INVID}),
        .cfg_ovr(lnet_cfg_ovr),
        .usbclk_fs(usbclk_fs),
        .jedec_id(settings_dbg_word),
        .btn_left(LEFT_ESFLOPPY),
        .btn_ok(OK_ESFLOPPY),
        .btn_right(RIGHT_ESFLOPPY),
        .sysclk(sysclk_ibuf),
        ._reset(_RESET),
        .DOTCK(DOTCK),
        .framerate_sel(FRAMERATE_SEL), // 0 for 1080p30, 1 for 1080p60 (or 1024x768@60Hz instead of 1080p60, if OUTPUT_1024X768 above is set)
        .VA_overflow(VA_overflow), // Replaces VSYNC; better reflects the VSYNC time which is actually longer than _VSYNC
        ._clr_vid_clk(_clr_vid_clk), // Replaces _HSYNC; better reflects the HSYNC time which is actually shorter than _HSYNC
        .VID(VID_int),
        .CONT(CONT),
        .cont_override(GPIO[1]), // When high, force the contrast to be maxed out all the time; added at the request of Adrian
        .TONE(TONE),
        .VC(VC),
        .CPU_ROM_SEL(cpu_rom_eff),
        .blank_video(~ON), // When the Lisa is off, we want to blank the video output
        .scanlines(SCANLINES), // When high, put scanlines on the video output to make it look cool
        .native_en(big_native_en),
        .big_offer(big_offer),
        .big_on_async(big_on),
        .big_rd_addr(big_rd_addr),
        .big_rd_data(big_rd_data),
        .big_invid(~invid_eff),     // what the CPU board gets as INVID, so the big screen inverts exactly as VID does
        .clk_pixel_out(clk_pixel_hdmi),
        .tmds_clock(tmds_clock),
        .tmds(tmds)
    );

    // ---------------------------------------------------------------------------------------------
    // Native 1440x720 desktop (LisaFPGA fork): the offer registers, the scrub of the screen through the video
    // half-cycle, the snoop of RAM writes, and the block-RAM copy HDMI_Interface shows. See big_desktop.sv.
    // (Its signals are declared above the HDMI_Interface instance.)
    // ---------------------------------------------------------------------------------------------
    big_desktop big_screen(
        .DOTCK(DOTCK),
        ._RESET(_RESET),
        .native_en_async(big_native_en),
        .offer_async(big_offer),
        .ram_sel_async(ram_sel_eff),
        .ctl_sel(big_ctl_sel),
        .sts_sel(big_sts_sel),
        .addr(big_addr),
        .read(READ),
        ._lds(_LDS),
        .wdata(big_wdata),
        .rom_setup(big_rom_setup),
        .ctl_hit(big_ctl_hit),
        .sts_hit(big_sts_hit),
        .rdata(big_rdata),
        .big_on(big_on),
        .scrub_addr(big_scrub_addr),
        .vid_cap(big_vid_cap),
        .vid_data(MD_IN),
        .snoop_we(big_snoop_we),
        .snoop_addr(big_snoop_addr),
        .snoop_data(big_snoop_data),
        .snoop_be(big_snoop_be),
        .clk_pixel(clk_pixel_hdmi),
        .rd_addr(big_rd_addr),
        .rd_data(big_rd_data)
    );

    genvar i;
    generate
        for (i = 0; i < 3; i++)
        begin: obufds_gen
            OBUFDS #(.IOSTANDARD("TMDS_33")) obufds (.I(tmds[i]), .O(HDMI_D_P[i]), .OB(HDMI_D_N[i]));
        end
        OBUFDS #(.IOSTANDARD("TMDS_33")) obufds_clock(.I(tmds_clock), .O(HDMI_CLK_P), .OB(HDMI_CLK_N));
    endgenerate

    CPU_board cpu_board(
        ._SL0(_SL0),
        ._SH0(_SH0),
        ._SL1(_SL1),
        ._SH1(_SH1),
        ._SL2(_SL2),
        ._SH2(_SH2),
        ._INT0(_INT0),
        ._IAK0(_IAK0),
        ._INT1(_INT1),
        ._IAK1(_IAK1),
        ._INT2(_INT2),
        ._IAK2(_IAK2),
        ._RSIR(_RSIR),
        ._KBIR(_KBIR),
        ._IOIR(_IOIR),
        .E(E),
        ._RESET(_RESET),
        .CPUCK(CPUCK),
        ._LDMA(_LDMA),
        ._BGACK(_BGACK),
        ._BR(_BR),
        ._BG(_BG),
        .BD_in(BD),
        .BD_out(BD_CPU),
        .BD_OE(BD_OE_CPU),
        .A_OUT(A),
        ._VMA(_VMA),
        ._VPA_in(_VPA),
        ._VPA_out(_VPA_CPU),
        .VPA_OE(VPA_OE_CPU),
        ._DTACK_in(_DTACK),
        ._DTACK_out(_DTACK_CPU),
        .DTACK_OE(DTACK_OE_CPU),
        ._AS(_AS),
        .READ(READ),
        ._LDS(_LDS),
        ._UDS(_UDS),
        ._CSYNC(_CSYNC),
        ._INTIO(_INTIO),
        .VA10B(VA10B),
        .VA9B(VA9B),
        ._R1(_R1),
        ._R2(_R2),
        .MD_IN(MD_IN),
        .MD_OUT(MD_OUT),
        .RA(RA),
        ._RSTSW(_RSTSW_dotck),
        .A16(A16),
        .A17(A17),
        .A18(A18),
        .A19(A19),
        .DOTCK(DOTCK),
        .MREAD(MREAD),
        ._CAS(_CAS),
        ._RAS(_RAS),
        .A20(A20),
        ._HSYNC(_HSYNC),
        ._HDER_in(_HDER),
        ._HDER_out(_HDER_CPU),
        .HDER_OE(HDER_OE_CPU),
        ._VSYNC(_VSYNC_int),
        ._SFER_in(_SFER),
        ._SFER_out(_SFER_CPU),
        .SFER_OE(SFER_OE_CPU),
        .VID(VID_int),
        ._NMI(_NMI),

        .VAL_LED(VAL_LED),
        .INVID(~invid_eff),
        .E_pos_phase(E_pos_phase),
        .E_neg_phase(E_neg_phase),
        .CPU_ROM_SEL(cpu_rom_eff),
        .VA_overflow(VA_overflow),
        ._clr_vid_clk(_clr_vid_clk),
        .SPEED_SEL(SPEED_SEL_dotck), // The effective speed: switches, or the menu's override
        .LisaFPGA_ID(LisaFPGA_ID),
        .LisaFPGA_Desktop(LisaFPGA_Desktop),
        .big_ctl_sel(big_ctl_sel),
        .big_sts_sel(big_sts_sel),
        .big_addr(big_addr),
        .big_wdata(big_wdata),
        .big_rom_setup(big_rom_setup),
        .big_vid_cap(big_vid_cap),
        .big_ctl_hit(big_ctl_hit),
        .big_sts_hit(big_sts_hit),
        .big_rdata(big_rdata),
        .big_on(big_on),
        .big_scrub_addr(big_scrub_addr)
    );

    logic [3:0] PH;
    logic WRD;
    logic _WRQ;
    logic RDA;
    logic _DR1;
    logic _DR0;
    logic HDS;
    logic SNS;
    logic MT1;
    logic MT0;
    logic _IRQ;
    logic _BG0;
    logic OCD;
    logic [7:0] PD_in;
    logic [7:0] PD_out;
    logic _ProFile_EN;
    logic PR_W_ungated;
    logic _PARITY;
    logic _PSTRB;
    logic DR_W;
    logic _BSY;
    logic _CMD;
    //logic SPKRIN;
    logic KBD_in;
    logic KBD_out;
    logic [6:0] M;
    logic _NMI_IO;
    logic NMI_OE_IO;
    logic _CRES_in;
    logic _CRES_out;

    // Here we mux VPA from the CPU board, I/O board, and expansion slots together
    always_comb begin
        // If the CPU board is trying to assert VPA, let it through
        if (VPA_OE_CPU) begin
            _VPA <= _VPA_CPU;
        // Otherwise, if the I/O board is trying to assert VPA, let it through
        end else if (VPA_OE_IO) begin
            _VPA <= _VPA_IO;
        // And otherwise, nothing is trying to drive it, so make sure it's deasserted
        end else begin
            _VPA <= 1'b1;
        end
        // Add more to this mux once we add the expansion slots!
    end

    // Same deal with the DTACK mux
    always_comb begin
        if (DTACK_OE_CPU) begin
            _DTACK <= _DTACK_CPU;
        end else if (DTACK_OE_IO) begin
            _DTACK <= _DTACK_IO;
        end else begin
            _DTACK <= 1'b1;
        end
        // Add more to this mux once we add the expansion slots!
    end

    // And we need one for the buffered data bus (BD) too
    always_comb begin
        if (BD_OE_CPU) begin
            BD <= BD_CPU;
        end else if (BD_OE_IO) begin
            BD <= BD_IO;
        end else begin
            BD <= 16'b0;
        end
        // Add more to this mux once we add the expansion slots!
    end

     // And another mux for NMI, which can be triggered by either the I/O board or the interrupt switch
    always_comb begin
        if (NMI_OE_IO) begin
            _NMI = _NMI_IO;
        end else if (!_NMISW || ctrl_nmi_sync) begin   // the real button, or the WiFi board's virtual press
            _NMI = 1'b0;
        end else begin
            _NMI = 1'b1;
        end
    end

    // And yet another for HDER, which can be triggered by either the CPU board or the memory board
    always_comb begin
        if (HDER_OE_CPU) begin
            _HDER = _HDER_CPU;
        end else if (HDER_OE_MEM) begin
            _HDER = _HDER_MEM;
        end else begin
            _HDER = 1'b1;
        end
    end

    // One more for SFER too, which is the same deal as HDER
    always_comb begin
        if (SFER_OE_CPU) begin
            _SFER = _SFER_CPU;
        end else if (SFER_OE_MEM) begin
            _SFER = _SFER_MEM;
        end else begin
            _SFER = 1'b1;
        end
    end

    assign _INT0 = 1'b1;
    assign _INT1 = 1'b1;
    assign _INT2 = 1'b1;

    assign _IRQ = 1'b1;

    // The floppy drive signals come from either the onboard ESFloppy or an external floppy drive
    // This depends on the FLOPPY_SRC signal, so we need to mux between them

    // First generate the Sony drive's PWM motor control signal
    // It's derived from MT1, but processed through the Lite Adapter
    // So let's make a Lite adapter to generate it
    logic PWM;

    Lite_Adapter lisa_lite (
        .clk(C5M),
        .rst(~_RSTSW_int),
        .PH0(PH[0]),
        .MT(MT1),
        .PWM(PWM)
    );

    always_comb begin
        // If FLOPPY_SRC is high, use the external floppy drive signals
        if (FLOPPY_SRC) begin
            if (io_rom_eff) begin
                // If we're in Twiggy mode, hook RDA and SNS up to their own individual pins
                RDA = RDA_EXTFLOPPY;
                SNS = SNS_EXTFLOPPY;
            end else begin
                // If we're in Sony mode, hook both RDA and SNS to RDA
                RDA = RDA_EXTFLOPPY;
                SNS = RDA_EXTFLOPPY;
            end
            WRD_EXTFLOPPY = WRD;
            _WRQ_EXTFLOPPY = _WRQ;
            HDS_EXTFLOPPY = HDS;
            PH_EXTFLOPPY = PH;
            MT1_EXTFLOPPY = MT1;
            MT0_EXTFLOPPY = MT0;
            _DR1_EXTFLOPPY = _DR1;
            _DR0_EXTFLOPPY = _DR0;
            // The PWM_EXTFLOPPY signal carries PWM for Sony drives, but is just a copy of MT1 for Twiggy drives
            // I know there's a MT1_EXTFLOPPY signal too, but it doesn't actually go anywhere on the board thanks to how the connector is set up
            // So we need to mux PWM and MT1 into the PWM_EXTFLOPPY depending on IO_ROM_SEL
            if (io_rom_eff) begin
                // Send MT1 through in Twiggy mode
                PWM_EXTFLOPPY = MT1;
            end else begin
                // And send PWM from the Lite Adapter through in Sony mode
                PWM_EXTFLOPPY = PWM;
            end
            // And make sure that the onboard ESFloppy signals are inactive
            WRD_ESFLOPPY = 1'b0;
            _WRQ_ESFLOPPY = 1'b1;
            HDS_ESFLOPPY = 1'b0;
            PH_ESFLOPPY = 4'b0000;
            MT1_ESFLOPPY = 1'b0;
            MT0_ESFLOPPY = 1'b0;
            _DR1_ESFLOPPY = 1'b1;
            _DR0_ESFLOPPY = 1'b1;
            PWM_ESFLOPPY = 1'b0;
        // Otherwise, use the onboard ESFloppy signals
        end else begin
            if (io_rom_eff) begin
                // If we're in Twiggy mode, hook RDA and SNS up to their own individual pins
                RDA = RDA_ESFLOPPY;
                SNS = SNS_ESFLOPPY;
            end else begin
                // If we're in Sony mode, hook both RDA and SNS to RDA
                RDA = RDA_ESFLOPPY;
                SNS = RDA_ESFLOPPY;
            end
            WRD_ESFLOPPY = WRD;
            _WRQ_ESFLOPPY = _WRQ;
            HDS_ESFLOPPY = HDS;
            PH_ESFLOPPY = PH;
            MT1_ESFLOPPY = MT1;
            MT0_ESFLOPPY = MT0;
            _DR1_ESFLOPPY = _DR1;
            _DR0_ESFLOPPY = _DR0;
            PWM_ESFLOPPY = PWM;
            // And make sure that the external floppy drive signals are inactive
            WRD_EXTFLOPPY = 1'b0;
            _WRQ_EXTFLOPPY = 1'b1;
            HDS_EXTFLOPPY = 1'b0;
            PH_EXTFLOPPY = 4'b0000;
            MT1_EXTFLOPPY = 1'b0;
            MT0_EXTFLOPPY = 1'b0;
            _DR1_EXTFLOPPY = 1'b1;
            _DR0_EXTFLOPPY = 1'b1;
            PWM_EXTFLOPPY = 1'b0;
        end
    end

    // The mouse can either be driven over USB or by a real Lisa/Mac mouse
    logic [6:0] M_USB;

    // Now it's time to do our USB peripherals
    // Previously, the first USB port was for the mouse and the second for the keyboard
    // But now they're flexible and you can plug either device into either port
    // So we basically instantiate two USB HID host controllers, one for each port
    // And then read their type codes to figure out which is which
    // Then we route the mouse data from whichever port has the mouse, and the keyboard data from whichever port has the keyboard

    // =============================================================================================
    // USB host -- two ports, using the m1nl fork of nand2mario's usb_hid_host
    // (https://github.com/m1nl/usb_hid_host, Apache-2.0; see the header of usb_hid_host.v).
    //
    // CLOCK DOMAINS. The host cores run on usbclk_core: 60MHz in a USB_FULL_SPEED build, where each
    // core detects per device whether it is full speed (12Mbps, 5x oversampling) or low speed
    // (1.5Mbps, via an internal /5 prescaler giving 8x), or 12MHz in a low-speed-only build.
    // The Lisa-protocol modules (usb_keyboard_interface / usb_mouse_interface) stay on the 12MHz
    // usbclk, UNCHANGED, because their timing is written in 12MHz clock cycles -- the Lisa keyboard's
    // serial bit times (188/258/369 clocks) and the mouse quadrature step (6000 clocks). At 60MHz the
    // Lisa keyboard protocol would run 5x too fast. So each completed report crosses from the core
    // domain into 12MHz through xpm_cdc_handshake, as in the fork's own dual-port wrapper.
    // =============================================================================================

    // Reset for the 12MHz Lisa-protocol modules: the Lisa's own reset, synchronised. Active-low.
    // NOTE _RESET is generated on DOTCK, which is gated off while the Lisa is powered down, so USB is
    // held in reset whenever the Lisa is off -- including straight after any FPGA (re)configuration.
    (* ASYNC_REG = "TRUE" *) logic usbrst_int, usbrst;
    always_ff @(posedge usbclk) begin
        usbrst_int <= _RESET;
        usbrst <= usbrst_int;
    end

    // Reset for the host cores, synchronised into their own clock domain. The m1nl core's reset is
    // ACTIVE-HIGH, where the original core's usbrst_n was active-low; getting that backwards would
    // hold both ports in permanent reset.
    (* ASYNC_REG = "TRUE" *) logic usb_core_rst_n_int, usb_core_rst_n;
    always_ff @(posedge usbclk_core) begin
        usb_core_rst_n_int <= _RESET;
        usb_core_rst_n <= usb_core_rst_n_int;
    end
    logic usb_core_rst;
    assign usb_core_rst = ~usb_core_rst_n;

    // IOBUFs for the bidirectional D+/D- lines, driven only while usb_dp_t / usb_dm_t are low. Port 0 is
    // the connector historically wired for the mouse (MOUSE_DP/DN, labelled USB1); port 1 the one for
    // the keyboard (KBD_DP/DN, USB2). Either now accepts either device type.
    logic usb_dp_in_port0, usb_dp_out_port0, usb_dm_in_port0, usb_dm_out_port0, usb_oe_port0;
    logic usb_dp_in_port1, usb_dp_out_port1, usb_dm_in_port1, usb_dm_out_port1, usb_oe_port1;
    // Output disables, one per pin so that each can be a register in the pin's own I/O block (see usb_sie.sv)
    logic usb_dp_t_port0, usb_dm_t_port0, usb_dp_t_port1, usb_dm_t_port1;
    IOBUF USB_PORT0_DP_BUF (.O(usb_dp_in_port0), .IO(MOUSE_DP), .I(usb_dp_out_port0), .T(usb_dp_t_port0));
    IOBUF USB_PORT0_DN_BUF (.O(usb_dm_in_port0), .IO(MOUSE_DN), .I(usb_dm_out_port0), .T(usb_dm_t_port0));
    IOBUF USB_PORT1_DP_BUF (.O(usb_dp_in_port1), .IO(KBD_DP),   .I(usb_dp_out_port1), .T(usb_dp_t_port1));
    IOBUF USB_PORT1_DN_BUF (.O(usb_dm_in_port1), .IO(KBD_DN),   .I(usb_dm_out_port1), .T(usb_dm_t_port1));

    // Per-port core outputs, all in the core clock domain
    logic [1:0]        usb_typ_port0, usb_typ_port1;            // 0 none, 1 keyboard, 2 mouse, 3 gamepad
    logic              usb_report_port0, usb_report_port1;      // full_report: pulses per complete report
    logic              usb_conerr_port0, usb_conerr_port1;
    logic [7:0]        usb_key_modifiers_port0, usb_key_modifiers_port1;
    logic [47:0]       usb_keys_port0, usb_keys_port1;          // {key_5 .. key_0}, key_0 in [7:0]
    logic [2:0]        usb_mouse_btn_port0, usb_mouse_btn_port1;
    logic signed [7:0] usb_mouse_dx_port0, usb_mouse_dx_port1;
    logic signed [7:0] usb_mouse_dy_port0, usb_mouse_dy_port1;
    logic [63:0]       usb_regs_port0, usb_regs_port1;          // {.., class, PID, VID}
    // The ILA's 19-bit debug probes carry each port's VID plus the low bits of its PID. A non-zero VID
    // means the core really did read the device descriptor -- the clearest enumeration-progress signal.
    logic [18:0]       usb_dbg_port0, usb_dbg_port1;
    assign usb_dbg_port0 = usb_regs_port0[18:0];
    assign usb_dbg_port1 = usb_regs_port1[18:0];

    // One shared dual-port microcode ROM, a read port per core, as in the fork's reference design
    logic [9:0] usb_rom_addr_port0, usb_rom_addr_port1;
    logic [3:0] usb_rom_dout_port0, usb_rom_dout_port1;
    logic       usb_rom_en_port0,   usb_rom_en_port1;

    // Soft-CPU host outputs: reports already in the Lisa side's format, plus the firmware's debug word
    logic        sc_kbd_report, sc_mouse_report;
    logic [55:0] sc_kbd_data;
    logic [18:0] sc_mouse_data;
    logic [31:0] sc_dbg;
    logic [18:0] sc_con;

    `ifndef SIMULATION
    generate
    if (USB_HOST_SOFTCPU) begin : g_usb_softcpu
        // Both ports belong to one CPU, which also tracks every device behind any hub on them. The
        // firmware image is tools/usb_fw's build output (usb_host_fw.mem, a project source file).
        // usbclk_core is 59.975MHz (742.1875 / 12.375, from the 1080p MMCM), so the 1 ms frame is 59975 clocks: exactly 1.000 ms
        usb_softcpu #(.FIRMWARE("usb_host_fw.mem"), .CLK_MHZ(60), .FRAME_CLKS(59975)) usb_host (
            .clk(usbclk_core), .reset(usb_core_rst),
            .usb_dp_i({usb_dp_in_port1, usb_dp_in_port0}), .usb_dm_i({usb_dm_in_port1, usb_dm_in_port0}),
            .usb_dp_o({usb_dp_out_port1, usb_dp_out_port0}), .usb_dm_o({usb_dm_out_port1, usb_dm_out_port0}),
            .usb_dp_t({usb_dp_t_port1, usb_dp_t_port0}), .usb_dm_t({usb_dm_t_port1, usb_dm_t_port0}),
            .usb_oe({usb_oe_port1, usb_oe_port0}),       // only the ILA uses it
            .kbd_report(sc_kbd_report), .kbd_data(sc_kbd_data),
            .mouse_report(sc_mouse_report), .mouse_data(sc_mouse_data),
            .dbg_word(sc_dbg), .con_word(sc_con)
        );
        // the per-port signals of the m1nl cores, which this build does not have
        assign {usb_typ_port0, usb_typ_port1, usb_report_port0, usb_report_port1} = '0;
        assign {usb_conerr_port0, usb_conerr_port1, usb_key_modifiers_port0, usb_key_modifiers_port1} = '0;
        assign {usb_keys_port0, usb_keys_port1, usb_mouse_btn_port0, usb_mouse_btn_port1} = '0;
        assign {usb_mouse_dx_port0, usb_mouse_dx_port1, usb_mouse_dy_port0, usb_mouse_dy_port1} = '0;
        // The ILA's port-0 debug probe carries the firmware's log, {strobe, ~ms, byte} (capture_usb_ila.tcl
        // usb_arm_log / usb_fetch_log); port 1's carries the low bits of its debug word.
        assign usb_regs_port0 = {45'd0, sc_con};
        assign usb_regs_port1 = {32'd0, sc_dbg};
    end else begin : g_usb_m1nl
        assign {usb_dp_t_port0, usb_dm_t_port0} = {2{~usb_oe_port0}};
        assign {usb_dp_t_port1, usb_dm_t_port1} = {2{~usb_oe_port1}};
        assign {sc_kbd_report, sc_mouse_report, sc_kbd_data, sc_mouse_data, sc_dbg, sc_con} = '0;

        usb_hid_host_dual_rom usb_ucode_rom (
            .clk(usbclk_core),
            .addra(usb_rom_addr_port0), .douta(usb_rom_dout_port0), .ena(usb_rom_en_port0),
            .addrb(usb_rom_addr_port1), .doutb(usb_rom_dout_port1), .enb(usb_rom_en_port1)
        );

        usb_hid_host #(.FULL_SPEED(USB_FULL_SPEED)) usb_port0 (
            .clk(usbclk_core), .reset(usb_core_rst), .cs(1'b1),
            .usb_dm_i(usb_dm_in_port0), .usb_dp_i(usb_dp_in_port0),
            .usb_dm_o(usb_dm_out_port0), .usb_dp_o(usb_dp_out_port0), .usb_oe(usb_oe_port0),
            .typ(usb_typ_port0), .full_report(usb_report_port0), .connerr(usb_conerr_port0), .busy(),
            .key_modifiers(usb_key_modifiers_port0), .key_0(usb_keys_port0[7:0]),
            .key_1(usb_keys_port0[15:8]), .key_2(usb_keys_port0[23:16]), .key_3(usb_keys_port0[31:24]),
            .key_4(usb_keys_port0[39:32]), .key_5(usb_keys_port0[47:40]),
            .mouse_btn(usb_mouse_btn_port0), .mouse_dx(usb_mouse_dx_port0), .mouse_dy(usb_mouse_dy_port0),
            .game_l(), .game_r(), .game_u(), .game_d(), .game_a(), .game_b(), .game_x(), .game_y(),
            .game_sel(), .game_sta(), .game_extra(),
            .dbg_hid_report(), .dbg_hid_regs(usb_regs_port0),
            .rom_addr(usb_rom_addr_port0), .rom_dout(usb_rom_dout_port0), .rom_en(usb_rom_en_port0)
        );

        usb_hid_host #(.FULL_SPEED(USB_FULL_SPEED)) usb_port1 (
            .clk(usbclk_core), .reset(usb_core_rst), .cs(1'b1),
            .usb_dm_i(usb_dm_in_port1), .usb_dp_i(usb_dp_in_port1),
            .usb_dm_o(usb_dm_out_port1), .usb_dp_o(usb_dp_out_port1), .usb_oe(usb_oe_port1),
            .typ(usb_typ_port1), .full_report(usb_report_port1), .connerr(usb_conerr_port1), .busy(),
            .key_modifiers(usb_key_modifiers_port1), .key_0(usb_keys_port1[7:0]),
            .key_1(usb_keys_port1[15:8]), .key_2(usb_keys_port1[23:16]), .key_3(usb_keys_port1[31:24]),
            .key_4(usb_keys_port1[39:32]), .key_5(usb_keys_port1[47:40]),
            .mouse_btn(usb_mouse_btn_port1), .mouse_dx(usb_mouse_dx_port1), .mouse_dy(usb_mouse_dy_port1),
            .game_l(), .game_r(), .game_u(), .game_d(), .game_a(), .game_b(), .game_x(), .game_y(),
            .game_sel(), .game_sta(), .game_extra(),
            .dbg_hid_report(), .dbg_hid_regs(usb_regs_port1),
            .rom_addr(usb_rom_addr_port1), .rom_dout(usb_rom_dout_port1), .rom_en(usb_rom_en_port1)
        );
    end
    endgenerate
    `endif

    // ---------------------------------------------------------------------------------------------
    // USB ILA. Probe packing must match tools/vivado_scripts/add_usb_ila.tcl -- five probes, because
    // the BASIC ChipScope licence hard-errors above that, at the END of synthesis. Clocked on the core
    // clock, so at 60MHz a full-speed bit is 5 samples wide and a low-speed bit 40.
    // Its probes also load the soft-CPU host's pin registers, which can keep those out of the I/O blocks, so the pin
    // timing of a debug build may differ from production.
    // ---------------------------------------------------------------------------------------------
    generate
    if (DEBUG_USB_ILA) begin : g_usb_ila
        usb_ila usb_ila_inst (
            .clk    (usbclk_core),
            .probe0 ({usb_dp_in_port1, usb_dm_in_port1, usb_oe_port1, usb_dp_out_port1, usb_dm_out_port1}),
            .probe1 ({usb_dp_in_port0, usb_dm_in_port0, usb_oe_port0, usb_dp_out_port0, usb_dm_out_port0}),
            .probe2 (usb_dbg_port1),
            .probe3 (usb_dbg_port0),
            .probe4 ({usb_typ_port1, usb_report_port1, usb_conerr_port1,
                      usb_typ_port0, usb_report_port0, usb_conerr_port0})
        );
    end
    endgenerate

    // ---------------------------------------------------------------------------------------------
    // Route the keyboard and the mouse, whichever port each is on (core clock domain).
    // The port is REMEMBERED rather than chosen combinationally from typ each cycle, so that when a
    // device unplugs, the empty report the core sends on its connection error still reaches the Lisa
    // side and releases any held keys or buttons -- even if typ has already dropped back to 0.
    // Port 0 wins if both ports hold the same device type, as before.
    // ---------------------------------------------------------------------------------------------
    logic kbd_port = 1'b0, mouse_port = 1'b0;
    always_ff @(posedge usbclk_core) begin
        if (usb_core_rst) begin
            kbd_port <= 1'b0;
            mouse_port <= 1'b0;
        end else begin
            if (usb_typ_port0 == 2'd1)      kbd_port <= 1'b0;
            else if (usb_typ_port1 == 2'd1) kbd_port <= 1'b1;
            if (usb_typ_port0 == 2'd2)      mouse_port <= 1'b0;
            else if (usb_typ_port1 == 2'd2) mouse_port <= 1'b1;
        end
    end

    logic kbd_report_core, mouse_report_core;
    // (The soft-CPU host has already merged every keyboard and mouse it found into one stream each.)
    assign kbd_report_core   = USB_HOST_SOFTCPU ? sc_kbd_report   : kbd_port   ? usb_report_port1 : usb_report_port0;
    assign mouse_report_core = USB_HOST_SOFTCPU ? sc_mouse_report : mouse_port ? usb_report_port1 : usb_report_port0;

    // Latch each complete report on its full_report pulse. The core's key/mouse outputs are a live
    // decode of its receive buffer, which is rebuilt byte by byte while the NEXT report arrives, so
    // this snapshot is what guarantees the 12MHz side always sees one whole, consistent report.
    logic [55:0] kbd_hold   = '0;    // {modifiers, key_5 .. key_0}
    logic [18:0] mouse_hold = '0;    // {buttons[2:0], dx, dy}
    always_ff @(posedge usbclk_core) begin
        if (usb_core_rst) begin
            kbd_hold <= '0;
            mouse_hold <= '0;
        end else begin
            if (kbd_report_core)
                kbd_hold <= USB_HOST_SOFTCPU ? sc_kbd_data :
                            kbd_port ? {usb_key_modifiers_port1, usb_keys_port1}
                                     : {usb_key_modifiers_port0, usb_keys_port0};
            if (mouse_report_core)
                mouse_hold <= USB_HOST_SOFTCPU ? sc_mouse_data :
                              mouse_port ? {usb_mouse_btn_port1, usb_mouse_dx_port1, usb_mouse_dy_port1}
                                         : {usb_mouse_btn_port0, usb_mouse_dx_port0, usb_mouse_dy_port0};
        end
    end

    // Delivered to the 12MHz domain: data plus a one-cycle report pulse there
    logic        kbd_report_12, mouse_report_12;
    logic [55:0] kbd_data_12;
    logic [18:0] mouse_data_12;

    generate
    if (USB_FULL_SPEED) begin : g_usb_cdc
        // 60MHz -> 12MHz. A report pulse sets a pending flag; when the handshake is idle the held report
        // is copied into xfer (so src_in stays stable for the whole handshake, as XPM requires) and sent.
        // Reports arrive milliseconds apart and a handshake takes about a microsecond, so nothing is lost.
        logic kbd_pend = 1'b0, kbd_send = 1'b0, kbd_rcv;
        logic mouse_pend = 1'b0, mouse_send = 1'b0, mouse_rcv;
        logic [55:0] kbd_xfer = '0;
        logic [18:0] mouse_xfer = '0;
        always_ff @(posedge usbclk_core) begin
            if (usb_core_rst) begin
                kbd_pend <= 1'b0;   kbd_send <= 1'b0;
                mouse_pend <= 1'b0; mouse_send <= 1'b0;
            end else begin
                if (kbd_report_core) kbd_pend <= 1'b1;
                if (!kbd_send && !kbd_rcv && kbd_pend && !kbd_report_core) begin
                    kbd_xfer <= kbd_hold;  kbd_send <= 1'b1;  kbd_pend <= 1'b0;
                end else if (kbd_send && kbd_rcv) kbd_send <= 1'b0;

                if (mouse_report_core) mouse_pend <= 1'b1;
                if (!mouse_send && !mouse_rcv && mouse_pend && !mouse_report_core) begin
                    mouse_xfer <= mouse_hold;  mouse_send <= 1'b1;  mouse_pend <= 1'b0;
                end else if (mouse_send && mouse_rcv) mouse_send <= 1'b0;
            end
        end

        xpm_cdc_handshake #(.DEST_EXT_HSK(0), .WIDTH(56)) kbd_cdc (
            .src_clk(usbclk_core), .src_in(kbd_xfer), .src_send(kbd_send), .src_rcv(kbd_rcv),
            .dest_clk(usbclk), .dest_out(kbd_data_12), .dest_req(kbd_report_12), .dest_ack(1'b0)
        );
        xpm_cdc_handshake #(.DEST_EXT_HSK(0), .WIDTH(19)) mouse_cdc (
            .src_clk(usbclk_core), .src_in(mouse_xfer), .src_send(mouse_send), .src_rcv(mouse_rcv),
            .dest_clk(usbclk), .dest_out(mouse_data_12), .dest_req(mouse_report_12), .dest_ack(1'b0)
        );
    end else begin : g_usb_nocdc
        // Low-speed-only build: the cores already run on the 12MHz usbclk, so no crossing is needed.
        // The pulse is delayed a cycle so it lines up with the hold registers it qualifies.
        logic kbd_report_d = 1'b0, mouse_report_d = 1'b0;
        always_ff @(posedge usbclk_core) begin
            kbd_report_d   <= kbd_report_core;
            mouse_report_d <= mouse_report_core;
        end
        assign kbd_report_12   = kbd_report_d;
        assign mouse_report_12 = mouse_report_d;
        assign kbd_data_12     = kbd_hold;
        assign mouse_data_12   = mouse_hold;
    end
    endgenerate

    // The names the existing Lisa-protocol module instances below already use
    logic signed [7:0] mouse_dx_selected, mouse_dy_selected;
    logic [7:0]        mouse_btn_selected;
    logic              mouse_report_selected;
    logic [7:0]        key_modifiers_selected;
    logic [47:0]       keys_selected;                 // all six keycodes, so rollover is tracked
    logic              key_report_selected;
    assign {key_modifiers_selected, keys_selected} = kbd_data_12;
    assign key_report_selected   = kbd_report_12;
    assign mouse_btn_selected    = {5'b0, mouse_data_12[18:16]};   // {.., middle, right, left}, as before
    assign mouse_dx_selected     = mouse_data_12[15:8];
    assign mouse_dy_selected     = mouse_data_12[7:0];
    assign mouse_report_selected = mouse_report_12;

    logic KBD_in_USB;
    logic KBD_out_USB;
    // Finally, instantiate the USB mouse interface module, routing in the appropriate signals
    `ifndef SIMULATION
        usb_mouse_interface usb_mouse_interface (
            .usbclk(usbclk),
            .usbrst(usbrst),
            .mouse_dx_in(mouse_dx_selected),
            .mouse_dy_in(mouse_dy_selected),
            .mouse_btn_in(mouse_btn_selected),
            .report(mouse_report_selected),
            .M(M_USB)
        );
        // And now the USB keyboard one
        usb_keyboard_interface usb_kbd_interface (
            .usbclk(usbclk),
            .usbrst(usbrst),
            .key_modifiers_in(key_modifiers_selected),
            .keys_in(keys_selected),
            .report(key_report_selected),
            .KBD_in(KBD_out_USB),
            .KBD_out(KBD_in_USB)
        );
    `endif

    // There's a little more we need to do for the keyboard though; it's bidirectional, so we need to make an IOBUF for the Lisa keyboard interface
    logic KBD_in_LISA;
    logic KBD_out_LISA;
    IOBUF KBDBuf (
        // Any data received from the keyboard goes to KBD_in
        .O(KBD_in_LISA),
        // The actual bidirectional pin that goes to the keyboard connector is KBD
        .IO(KBD),
        // We hard-wire the data we want to send to the keyboard to 1'b0 (the keyboard line is open-collector, so we can only pull it low)
        .I(1'b0),
        // And we pull it low whenever KBD_out is low; otherwise the IOBUF makes the line high-z so the keyboard can drive it
        .T(KBD_out_LISA)
    );

    // And we have to mux between the USB and Lisa keyboard interfaces, depending on the KBD_SEL signal
    always_comb begin
        // If it's high, then use the USB keyboard
        if (KBD_SEL) begin
            KBD_in = KBD_in_USB;
            KBD_out_USB = KBD_out;
            KBD_out_LISA = 1'b1; // Make sure the Lisa keyboard interface is inactive
        // And if it's low, use the Lisa keyboard interface
        end else begin
            KBD_in = KBD_in_LISA;
            KBD_out_LISA = KBD_out;
            KBD_out_USB = 1'b1; // Make sure the USB keyboard interface is inactive
        end
    end

    // The Lisa mouse interface is literally just the M_LISA line from the port declaration
    // So now mux between them based on the MOUSE_SEL signal
    always_comb begin
        // If MOUSE_SEL is high, use the USB mouse
        if (MOUSE_SEL) begin
            M = M_USB;
        // Otherwise, use the Lisa mouse interface
        end else begin
            M = M_LISA;
        end
    end

    // In real life, the ProFile can either be a real ProFile, or an onboard ESProFile emulator
    // We'll need to mux between them, but first let's worry about the ProFile's bidirectional data bus
    logic [7:0] PD_in_ESProFile;
    logic [7:0] PD_out_ESProFile;
    logic _ProFile_EN_ESProFile;
    logic PR_W_ungated_ESProFile;
    // All the ProFile data bus signals are bidirectional, so we need IOBUFs for them
    // We use a generate loop to make 8 of them at once, first for the ESProFile
    generate
        for (i = 0; i < 8; i++) begin
            IOBUF PDBuf_ESProFile (
                // Incoming data from the ProFile goes to PD_in_ESProFile[i]
                .O(PD_in_ESProFile[i]),
                // The bidirectional pins that go to the ProFile connector are PD_ESPROFILE[0] through PD_ESPROFILE[7]
                .IO(PD_ESPROFILE[i]),
                // The data to send to the ProFile is PD_out_ESProFile[i]
                .I(PD_out_ESProFile[i]),
                // The direction is controlled by the unbuffered DR_W; high means ProFile->Lisa, low means Lisa->ProFile
                // But only when _ProFile_EN is low; when it's high, make the lines high-Z
                .T(_ProFile_EN_ESProFile | PR_W_ungated_ESProFile)
            );
        end
    endgenerate
    // Oh yeah, CRES or PRES or whatever is bidirectional too
    logic _CRES_in_ESProFile;
    logic _CRES_out_ESProFile;
    IOBUF cresBuf_ESProFile (
        // Resets from the ProFile go to _CRES_in
        .O(_CRES_in_ESProFile),
        // The bidirectional pin that goes to the ProFile connector is _PRES_ESPROFILE
        .IO(_PRES_ESPROFILE),
        // Since the data line is open collector, we hard-wire the data we want to send to the ProFile to 1'b0
        .I(1'b0),
        // Pull it low whenever _CRES_out is low; otherwise make it high-Z and a pullup will take it high
        .T(_CRES_out_ESProFile)
    );
    // Now do the same thing for the external "real" ProFile
    logic [7:0] PD_in_ExtProFile;
    logic [7:0] PD_out_ExtProFile;
    logic _ProFile_EN_ExtProFile;
    logic PR_W_ungated_ExtProFile;
    generate
        for (i = 0; i < 8; i++) begin
            IOBUF PDBuf_ExtProFile (
                // Incoming data from the ProFile goes to PD_in_ExtProFile[i]
                .O(PD_in_ExtProFile[i]),
                // The bidirectional pins that go to the ProFile connector are PD_EXTPROFILE[0] through PD_EXTPROFILE[7]
                .IO(PD_EXTPROFILE[i]),
                // The data to send to the ProFile is PD_out_ExtProFile[i]
                .I(PD_out_ExtProFile[i]),
                // The direction is controlled by the unbuffered DR_W; high means ProFile->Lisa, low means Lisa->ProFile
                // But only when _ProFile_EN is low; when it's high, make the lines high-Z
                .T(_ProFile_EN_ExtProFile | PR_W_ungated_ExtProFile)
            );
        end
    endgenerate
    logic _CRES_in_ExtProFile;
    logic _CRES_out_ExtProFile;
    IOBUF cresBuf_ExtProFile (
        // Resets from the ProFile go to _CRES_in
        .O(_CRES_in_ExtProFile),
        // The bidirectional pin that goes to the ProFile connector is _PRES_EXTPROFILE
        .IO(_PRES_EXTPROFILE),
        // Since the data line is open collector, we hard-wire the data we want to send to the ProFile to 1'b0
        .I(1'b0),
        // Pull it low whenever _CRES_out is low; otherwise make it high-Z and a pullup will take it high
        .T(_CRES_out_ExtProFile)
    );
    // The "ESProFile comm bus" carries ESP32 MODE = WIFI HDD; see the ESP32 MODE block near the HDMI_Interface
    // instance, where all three lines are driven.
    // And now we just have to mux all that, along with some unidirectional control signals
    // This depends on the state of the HDD_SRC switch
    always_comb begin
        // If HDD_SRC is low, use the ESProFile
        if (!HDD_SRC) begin
            PD_in = PD_in_ESProFile;
            PD_out_ESProFile = PD_out;
            _ProFile_EN_ESProFile = _ProFile_EN;
            PR_W_ungated_ESProFile = PR_W_ungated;
            _CRES_in = _CRES_in_ESProFile;
            _CRES_out_ESProFile = _CRES_out;
            _CMD_ESPROFILE = _CMD;
            _BSY = _BSY_ESPROFILE;
            R_W_ESPROFILE = DR_W;
            _STRB_ESPROFILE = _PSTRB;
            _PARITY = _PARITY_ESPROFILE;
            OCD = OCD_ESPROFILE;
            // But make sure that the external ProFile is left in a safe state (all outputs deasserted)
            PD_out_ExtProFile = 8'b00000000;
            _ProFile_EN_ExtProFile = 1'b1;
            PR_W_ungated_ExtProFile = 1'b1;
            _CRES_out_ExtProFile = 1'b1;
            _CMD_EXTPROFILE = 1'b1;
            R_W_EXTPROFILE = 1'b1;
            _STRB_EXTPROFILE = 1'b1;
        // Otherwise, use the external "real" ProFile
        end else begin
            PD_in = PD_in_ExtProFile;
            PD_out_ExtProFile = PD_out;
            _ProFile_EN_ExtProFile = _ProFile_EN;
            PR_W_ungated_ExtProFile = PR_W_ungated;
            _CRES_in = _CRES_in_ExtProFile;
            _CRES_out_ExtProFile = _CRES_out;
            _CMD_EXTPROFILE = _CMD;
            _BSY = _BSY_EXTPROFILE;
            R_W_EXTPROFILE = DR_W;
            _STRB_EXTPROFILE = _PSTRB;
            _PARITY = _PARITY_EXTPROFILE;
            OCD = OCD_EXTPROFILE;
            // And make sure that ESProFile is left in a safe state
            PD_out_ESProFile = 8'b00000000;
            _ProFile_EN_ESProFile = 1'b1;
            PR_W_ungated_ESProFile = 1'b1;
            _CRES_out_ESProFile = 1'b1;
            _CMD_ESPROFILE = 1'b1;
            R_W_ESPROFILE = 1'b1;
            _STRB_ESPROFILE = 1'b1;
        end
    end

    IO_board io_board(
        .PH(PH),
        .WRD(WRD),
        ._WRQ(_WRQ),
        .RDA(RDA),
        ._DR1(_DR1),
        ._DR0(_DR0),
        .HDS(HDS),
        .SNS(SNS),
        .MT1(MT1),
        .MT0(MT0),
        ._IRQ(_IRQ),
        ._RSIR(_RSIR),
        ._KBIR(_KBIR),
        ._IOIR(_IOIR),
        .E(E),
        ._RESET_SYSTEM(_RESET),
        .CPUCK(CPUCK),
        ._LDMA(_LDMA),
        ._BGACK(_BGACK),
        ._BR(_BR),
        ._BG0(_BG0),
        ._BG(_BG),
        .BD_in(BD),
        .BD_out(BD_IO),
        .BD_OE(BD_OE_IO),
        .A(A),
        ._VMA(_VMA),
        ._VPA_in(_VPA),
        ._VPA_out(_VPA_IO),
        .VPA_OE(VPA_OE_IO),
        ._DTACK_in(_DTACK),
        ._DTACK_out(_DTACK_IO),
        .DTACK_OE(DTACK_OE_IO),
        ._AS(_AS),
        .READ(READ),
        ._LDS(_LDS),
        ._UDS(_UDS),
        ._INTIO(_INTIO),
        .OCD(OCD),
        .PD_in(PD_in),
        .PD_out(PD_out),
        ._ProFile_EN(_ProFile_EN),
        .PR_W_ungated(PR_W_ungated),
        ._PARITY(_PARITY),
        ._PSTRB(_PSTRB),
        .DR_W(DR_W),
        ._BSY(_BSY),
        ._CMD(_CMD),
        //.SPKRIN(SPKRIN),
        .TONE(TONE),
        .CONT(CONT),
        .KBD_in(KBD_in),
        .KBD_out(KBD_out),
        .M(M),
        .SYNCA(synca_core),   // Serial A goes through the ESP32 MODE mux above: pins in FLOPPY mode, ESP32 in WIFI mode
        .TXDA(txda_core),
        .RTSA(RTSA),
        .DTRA(DTRA),
        .RXDA(rxda_core),
        .CTSA(ctsa_core),
        .DCDA(dcda_core),
        .TRXCA(TRXCA),
        .RTXCA(RTXCA),
        .TXDB(txdb_core),     // Serial B goes through the FujiNet mux above: the real port, or the WiFi board
        .DTRB(DTRB),
        .RTSB(RTSB),
        .RXDB(rxdb_core),
        .CTSB_TRXCB(ctsb_core),
        ._CRES_in(_CRES_in),
        ._CRES_out(_CRES_out),
        ._NMI(_NMI_IO),
        .NMI_OE(NMI_OE_IO),
        ._PWRSW(_PWRSW_falling),
        .ON(ON),

        .sysclk(sysclk_fabric),
        .C16M(C16M),
        .COPCK_2x(COPCK_2x),
        .COPCK(COPCK),
        .SCCCK(SCCCK),
        .E_pos_phase(E_pos_phase),
        .E_neg_phase(E_neg_phase),
        .DOTCK(DOTCK),
        .VC(VC),
        .IO_ROM_SEL(io_rom_eff),
        .spoof_88(GPIO[0])
    );

    logic [15:0] DIN_SRAM;
    logic [15:0] DOUT_SRAM;
    logic SRAM_BUS_DIR;
    `ifndef SIMULATION
        // The external SRAM chip has a bidirectional data bus, so we need IOBUFs for it
        generate
            for (i = 0; i < 16; i++) begin
                IOBUF SRAM_DBuf (
                    // Incoming data from the SRAM goes into DIN_SRAM[i]
                    .O(DIN_SRAM[i]),
                    // The bidirectional SRAM data bus is D_SRAM[15:0]
                    .IO(D_SRAM[i]),
                    // And the data to send to the RAM is DOUT_SRAM[i]
                    .I(DOUT_SRAM[i]),
                    // Only output data when SRAM_BUS_DIR is low (RAM controller is writing to RAM)
                    // Otherwise we should be reading input from the RAM
                    .T(SRAM_BUS_DIR)
                );
            end
        endgenerate
    `endif

    `ifdef SIMULATION
        // If we're simulating, just instantiate a single 512KB memory board; it's the only one that supports block RAM
        mem_board_512k slot1(
            .RA(RA),
            .A17(A17),
            .A18(A18),
            .A19(A19),
            .A20(A20),
            .VA9(VA9B),
            .VA10(VA10B),
            .DOTCK(DOTCK),
            ._UDS(_UDS),
            ._LDS(_LDS),
            ._CAS(_CAS),
            ._RAS(_RAS),
            .MREAD(MREAD),
            .SLOT(1'b1),
            ._RFSH(_R1),
            .T1(T1),
            .T2(T2),
            .T3(T3),
            .A16(A16),
            .S1(1'b0),
            .S2(1'b0),
            .S3(1'b0),
            .MD_IN(MD_OUT),
            .MD_OUT(MD_IN),
            ._HDER_in(_HDER),
            ._HDER_out(_HDER_MEM),
            .HDER_OE(HDER_OE_MEM),
            ._SFER_in(_SFER),
            ._SFER_out(_SFER_MEM),
            .SFER_OE(SFER_OE_MEM),
            ._CE_SRAM(_CE_SRAM),
            ._OE_SRAM(_OE_SRAM),
            ._WE_SRAM(_WE_SRAM),
            ._UDS_SRAM(_UDS_SRAM),
            ._LDS_SRAM(_LDS_SRAM),
            .A_SRAM(A_SRAM),
            .DIN_SRAM(DIN_SRAM),
            .DOUT_SRAM(DOUT_SRAM),
            .SRAM_BUS_DIR(SRAM_BUS_DIR)
        );
    `else
        // Otherwise, instantiate a 2MB memory board; it uses the external SDRAM chip
        mem_board_2mb slot1(
            .RA(RA),
            .A16(A16),
            .A17(A17),
            .A18(A18),
            .A19(A19),
            .A20(A20),
            .RAM_SEL(ram_sel_eff),
            .DOTCK(DOTCK),
            ._UDS(_UDS),
            ._LDS(_LDS),
            ._CAS(_CAS),
            ._RAS(_RAS),
            .MREAD(MREAD),
            .MD_IN(MD_OUT),
            .MD_OUT(MD_IN),
            ._HDER_in(_HDER),
            ._HDER_out(_HDER_MEM),
            .HDER_OE(HDER_OE_MEM),
            ._SFER_in(_SFER),
            ._SFER_out(_SFER_MEM),
            .SFER_OE(SFER_OE_MEM),
            ._CE_SRAM(_CE_SRAM),
            ._OE_SRAM(_OE_SRAM),
            ._WE_SRAM(_WE_SRAM),
            ._UDS_SRAM(_UDS_SRAM),
            ._LDS_SRAM(_LDS_SRAM),
            .A_SRAM(A_SRAM),
            .DIN_SRAM(DIN_SRAM),
            .DOUT_SRAM(DOUT_SRAM),
            .SRAM_BUS_DIR(SRAM_BUS_DIR),
            .snoop_we(big_snoop_we),
            .snoop_addr(big_snoop_addr),
            .snoop_data(big_snoop_data),
            .snoop_be(big_snoop_be)
        );
    `endif
    `ifdef SIMULATION
        // The 512KB simulation board has no snoop: the big screen's copy is then filled by the scrub alone
        assign big_snoop_we = 1'b0;
        assign big_snoop_addr = 20'd0;
        assign big_snoop_data = 16'd0;
        assign big_snoop_be = 2'b00;
    `endif

endmodule
