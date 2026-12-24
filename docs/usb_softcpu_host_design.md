# USB host on a soft CPU — design

> **On this branch (`usb-only`)** the soft-CPU host is the only USB host, clocked at exactly 60 MHz by its own PLL in
> `top.sv`. The log below was written on the full LisaFPGA fork (github.com/wottle/LisaFPGA), so the older m1nl core, the
> `USB_HOST_SOFTCPU` / `DEBUG_USB_ILA` switches, the USB ILA scripts and `CLAUDE.md` it mentions are only there.

Branch `feature/usb-hub-support`. Status: **working on hardware, hubs included; production build done (2026-10-05)** (2026-10-05).

## Progress log
- **Phase 0 (2026-10-05):** toolchain = xPack riscv-none-elf-gcc 15.2.0-1 (sha256 verified), unpacked to
  `tools/toolchain/` (git-ignored). PicoRV32 vendored from YosysHQ/picorv32 at `ef203c2` into
  `LisaFPGA.srcs/sources_1/imports/picorv32/` with its ISC `COPYING`. `usb_softcpu.sv` (CPU + 32 KB RAM +
  MMIO) boots `tools/usb_fw` firmware in xsim (`build.ps1`, then `sh tools/usb_fw/sim/run.sh`): console output
  and the µs timer both work. Out-of-context synth + route on the real part: **1259 LUTs, 558 FFs, 8 RAMB36
  (RAM inferred as block RAM), WNS +7.1 ns at 60 MHz**, 0 critical warnings. Not yet in `top.sv` or the
  `.xpr`. `updatemem` can only be tried once it is in a full bitstream.
  Gotcha already hit: the linker must 4-byte-align `__bss_start`; PicoRV32 with `CATCH_MISALIGN` traps on the
  start-up zeroing loop otherwise.
- **Phase 1 (2026-10-05): `usb_sie.sv` passes in simulation.** `tools/usb_fw/sim/tb_sie.sv` drives two engines
  through their registers against `usb_dev_model.sv`, a behavioural boot keyboard written independently of the
  RTL (spec-form MSB-first CRCs against the engine's reflected ones; real-valued bit timing instead of a clock).
  Port 0 full speed, port 1 low speed, each: attach + speed detect, bus reset, SOF / keep-alive,
  GET_DESCRIPTOR device (multi-packet) and config (the spike's captured SETUP, CRC16 `A2 54`), SET_ADDRESS,
  SET_CONFIGURATION, TIMEOUT to an absent address, STALL, NAK, an interrupt report, a corrupted CRC (reported,
  not ACKed, and the device's retry is accepted), and 2000 back-to-back transactions with every SOF on time
  (worst 40 ns from 1 ms; the spec allows 500). 26/26 checks, zero protocol errors seen by the model; runs in
  ~15 s. `sh tools/usb_fw/sim/run.sh tb_sie`.
  The first run found one real bug: after a reception it does not ACK (CRC error, bad PID, babble) the engine
  started the next token at once, while the device was still inside its 16-18 bit-time handshake wait and
  took the token for a handshake. The engine now holds the bus quiet for 24 bit times before reporting.
  **PRE is implemented but untested** -- it needs the hub model (phase 3).
  Out-of-context build of the CPU plus both engines on the real part: **2535 LUTs (302 of them distributed RAM
  for the packet buffers), 1129 FFs, 8 RAMB36, WNS +7.3 ns at 60 MHz**, no critical warnings.
- **Phase 2, simulation (2026-10-05): firmware works end to end.** `tools/usb_fw`: `usb_xfer.c` (transactions,
  control transfers with NAK/error retry and duplicate-packet handling), `usb_host.c` (root-port state machine:
  100 ms debounce, 50 ms reset, 20 ms recovery; enumeration; HID interfaces chosen by report descriptor; boot
  protocol; interrupt polling with data toggles; keyboards merged into one report stream, mice forwarded; the
  hub driver, written but untested until phase 3). 5.5 KB of 30. `tb_fw.sv` runs the real firmware on the CPU
  against a full-speed keyboard model and a low-speed mouse model: both enumerate, distinct addresses, boot
  protocol, and every report arrives at the Lisa-side outputs exactly (Shift+a+b, rollover to b, release;
  mouse button + motion, release). Takes ~4.5 min (240 ms of USB time, CPU simulated cycle by cycle).
  Report output registers: `0x1000_0010`/`14` keyboard (writing `14` emits the report), `0x1000_0018` mouse.
  `top.sv` gains `USB_HOST_SOFTCPU` (default 1): when set, `usb_softcpu` replaces both m1nl cores and its
  reports feed the existing CDC unchanged; the ILA debug probe shows the firmware debug word.
- **Phase 3 + 4, simulation (2026-10-05): hubs and PRE work.** `usb_hub_model.sv` is a behavioural full-speed hub:
  hub-class requests and the status-change endpoint, plus a bit-level repeater that copies host traffic to
  enabled full-speed ports, copies the packet after a PRE to low-speed ports with D+/D- swapped, and copies
  responses back up. `tb_hub.sv`: hub on board port 0 with a full-speed keyboard on hub port 1 and a LOW-speed
  mouse on hub port 2. The firmware enumerates the hub (as 05AC:1006, 3 ports), powers and resets both ports,
  enumerates both devices behind it -- the mouse entirely through PRE (66 PRE packets) -- and reports from both
  reach the Lisa-side outputs. No protocol errors. ~11 min. The first run failed on a bug in the hub MODEL (a
  ternary between two assignment patterns sent PID 00 instead of ACK); the firmware correctly reported it.
  First hardware build (fast synthesis): firmware file read OK; WNS -0.032 on ONE HDMI-menu path at 1080p60
  (`video_mode` -> `menu_pixel`, unrelated to USB, moved by the fast settings), WHS +0.087; 21656 LUTs (34.2%),
  41 BRAM tiles, BUFGCTRL unchanged at 28/32.
- **Hardware (2026-10-05): WORKS, and now in flash.** First soft-CPU build (fast synthesis), JTAG then flashed.
  Regression with no VID/PID tables: Lenovo keyboard and mouse (low speed), Keychron 2.4GHz receiver, wired
  Apple mouse, Logitech nano mouse receiver -- all work. **Hubs work on hardware first time**: the older Apple
  keyboard (05AC:1001 hub) with a mouse in its socket, and the aluminium Apple keyboard (05AC:1006 hub).
  Occasional missed keys on the older Apple keyboard were not reproducible later and looked like the keyboard.
  **Power finding:** plugging in the aluminium keyboard reset the whole FPGA (it came back on the flash build)
  on the original USB-C supply -- with or without a mouse in its socket -- and works fine on a stronger supply.
  A brownout, not USB logic. Its hub asks for 300 mA, switches power per port, and the board's keyboard-port
  VBUS is the main 5V rail with no current limiting. Possible firmware mitigation if needed: power the
  non-removable (built-in keyboard) port first and the external ports after a pause, to spread the inrush.
- **Staggered hub port power (2026-10-05), in firmware:** per-port-switched hubs get the built-in
  (DeviceRemovable) ports powered first, then each external port alone, bPwrOn2PwrGood + 20 ms apart; ganged
  hubs get one request. tb_hub (hub model now marks port 2 built-in, like the aluminium keyboard) confirms
  ports 2, 1, 3 at 173, 293, 413 ms. Cannot help the plug-in inrush of the hub itself, which happens before
  any firmware runs. Adds ~0.36 s to a 3-port hub's start-up. Firmware 5652 bytes.
- **Production build (2026-10-05):** default synthesis settings, firmware with staggered power (5652 bytes,
  read OK). **WNS +0.360 / WHS +0.076, 0 failing setup/hold endpoints**, only the 10 known 1080p60 pulse-width
  entries -- the 32 ps HDMI-menu miss from the fast build is gone. 22348 LUTs (35.3%), 41 BRAM tiles,
  BUFGCTRL 28/32.
  **Flashed 2026-10-05** (3 MHz JTAG, `use_file`) and cold-booted from flash with the saved display settings intact.
  **Last two hardware tests passed (2026-10-05), on the flashed production build:** the low-speed Lenovo mouse in
  an Apple keyboard's socket works -- the **PRE path is now hardware-confirmed** -- and unplugging a device from a
  hub socket while running is handled. Every item on the phase plan is now done on hardware.

## Goal

Make the Apple keyboards with built-in hubs work, and stop needing per-device VID/PID entries, by replacing
the m1nl microcode core with a small RISC-V CPU running a C USB host stack over a new packet engine.

Parity with today is the floor: everything that works on the flashed build must keep working —
Lenovo keyboard and mouse (low speed), the wired gaming keyboard and G815 (full speed), the Keychron and
Logitech receivers, the Mighty Mouse.

## What the target devices need (measured 2026-10-05 from their descriptors on Windows)

| Device | Hub | Keyboard behind it | Notes |
|---|---|---|---|
| Older Apple keyboard | 05AC:1001, full speed, 3 ports, **ganged** power, 100 ms power-good | 05AC:0201, **full speed**, **hub port 1**, boot keyboard on EP `0x81`, 8 B / 10 ms | ports 2-3 are the external sockets |
| Aluminium Apple keyboard | 05AC:1006, USB 2.0 hub running at full speed, 3 ports, **per-port** power, 100 ms power-good | 05AC:0220, **full speed**, **hub port 2**, boot keyboard on EP `0x81` (IF0); IF1 = 1-byte vendor/consumer on `0x82` | per-port overcurrent and indicators: ignorable |
| Logitech G815 | none — its "USB port" is a passthrough cable, not a hub | 046D:C33F, full speed, boot keyboard IF0 EP `0x81`, 1 ms | asks for 500 mA |

Consequences:
- **No PRE packets needed for either Apple keyboard** — the keyboards themselves are full speed. PRE is only
  needed to reach a *low-speed* device plugged into a keyboard's socket (e.g. the Lenovo mouse). It is a later
  phase, but the engine is designed so it can be added without rework.
- The keyboard's hub port differs (1 vs 2), so the host must discover it at runtime from the hub's
  status-change endpoint. Powering every port individually works for both ganged and per-port hubs.

## Architecture

```
            usbclk_core (60 MHz, existing usb_fs_clock — no new clock, BUFGCTRL stays 28/32)
 ┌────────────────────────────────────────────────────────────────────────────┐
 │  PicoRV32 (RV32IC) ── 32 KB BRAM (code+data, $readmemh firmware.mem)        │
 │       │ native mem bus                                                       │
 │       ├── usb_sie port 0 ── MOUSE_DP/DN                                      │
 │       ├── usb_sie port 1 ── KBD_DP/DN                                        │
 │       ├── report regs: keyboard {mods, keys[6]} + strobe, mouse {btn,dx,dy}  │
 │       ├── timer (µs counter), debug word, optional debug UART               │
 └───────┼─────────────────────────────────────────────────────────────────────┘
         └── existing xpm_cdc_handshake ──► usb_keyboard_interface / usb_mouse_interface (12 MHz, UNCHANGED)
```

### CPU: PicoRV32
- ISC licence (permissive), single Verilog file, well proven on Artix-7, ~1.5k LUTs as RV32IC with no
  multiplier. At 60 MHz it gives roughly 15 MIPS, far more than USB control needs once the packet engine
  owns all bit-level timing.
- Runs on `usbclk_core` itself, so the CPU, the engine and the report registers share one domain; the only
  clock crossing is the existing one into the 12 MHz Lisa side.
- No interrupts: one polling main loop.

### Packet engine: `usb_sie` (new RTL, one instance per root port)
Everything with microsecond deadlines lives here; the CPU only deals in whole transactions.
- **Line handling:** connect/disconnect and speed detection from idle polarity, bus reset (timed in absolute
  µs, the lesson from the spike), SOF every 1 ms at full speed / keep-alive EOP at low speed, generated
  automatically with a frame counter.
- **Transactions:** the CPU writes PID, address, endpoint, data toggle, speed and an optional OUT payload into
  a small buffer, then sets GO. The engine sends the token (CRC5 in hardware), the DATA packet (CRC16),
  receives the response with a turnaround timeout, checks CRC16 and toggle, **sends the ACK itself** (the
  7.5-bit-time deadline is far too short for software), and posts a result: ACK / NAK / STALL / TIMEOUT /
  CRC_ERR / BABBLE, plus a received byte count.
- **Frame guard:** refuses to start a transaction that could collide with the next SOF.
- **Speed per transaction**, not per port, and a PRE flag reserved in the command register for phase 4.
- Bit timing at 60 MHz: 5 clocks/bit at full speed, 40 at low speed; receive resynchronises on every edge.
  Written fresh (not derived from the microcode core), with the m1nl receiver as a reference for the sampling.

### Firmware: a small custom C stack (no libc, no RTOS)
Porting TinyUSB was considered and rejected: its host side expects an interrupt-driven controller and a
scheduler, and pulls in far more than three device classes need. The custom stack is roughly 1.5-2k lines:
- `sie.c` — register access, control transfers (SETUP/DATA/STATUS with retries), interrupt-IN polling.
- `enum.c` — reset, GET_DESCRIPTOR(device, 8), SET_ADDRESS, full device and configuration descriptors,
  SET_CONFIGURATION. Device table of up to 8 devices, hub depth limit 2.
- `hub.c` — GET_HUB_DESCRIPTOR, SET_PORT_FEATURE(POWER) on every port, wait bPwrOn2PwrGood, poll the
  status-change endpoint, GET_PORT_STATUS, clear change bits, reset a port, read the child's speed,
  enumerate it; detach tears down the subtree.
- `hid.c` — **picks interfaces by their HID report descriptor**, not by class codes: an interface is a keyboard
  if it has a Generic Desktop / Keyboard application collection, a mouse if Generic Desktop / Mouse. This is
  what makes the Keychron work without a table (its interface 1 *claims* boot keyboard but is a barcode reader
  and gamepad). Then SET_PROTOCOL(boot) and SET_IDLE on the chosen interface, and poll its IN endpoint at
  its bInterval. Reports are boot-format, so they feed the existing Lisa-side decoders unchanged.
- `out.c` — writes keyboard/mouse reports to the report registers. On detach, an empty report releases held
  keys (same behaviour as today).

Keyboards and mice become **channels, not ports**: any keyboard anywhere in the tree drives the keyboard
channel, any mouse drives the mouse channel. That replaces `top.sv`'s per-port `typ` selection and is what lets
a Mighty Mouse in the keyboard's socket work.

Later, cheaply, because it is just firmware: the Caps Lock LED via SET_REPORT.

### Fallback
A `USB_HOST_SOFTCPU` build constant in `top.sv` chooses between the new path and the current m1nl core, so the
proven build is one constant away until the new one reaches parity.

## Resources (estimates)
~1.5k LUTs CPU + ~1k per engine + glue ≈ 4k LUTs (33% → ~40%); 8 RAMB36 for firmware memory (32 → 40 of 135);
no new clocks or BUFGs; 60 MHz is undemanding for PicoRV32 on a -2 part.

## Toolchain and iteration speed
- **Compiler:** xPack GNU RISC-V Embedded GCC (`riscv-none-elf-gcc`), a Windows zip, no installer. None is
  installed on this machine. A PowerShell build script compiles, links with a small linker script, and
  converts the binary to `firmware.mem` (no Python here).
- **Simulation is the main debugging tool.** xsim runs PicoRV32 + `usb_sie` + the firmware against a
  behavioural USB device model in SystemVerilog (descriptors, NAK/STALL, a hub model with one child). That
  covers enumeration and hub logic without a 20-100 minute build per experiment.
- **Firmware-only changes without a rebuild:** `updatemem` patches BRAM contents into an existing bitstream in
  about a minute, given an MMI file generated from the placed design by a Tcl script. Worth getting working in
  phase 0; otherwise every firmware edit costs a resynthesis.
- **Hardware debug:** a debug word in the ILA, and possibly a **debug UART to the CP2102N**. The netlist
  shows the FPGA's `TXDB` (G3) reaching `RXD_CP2102` through a buffer gated by `INTERNAL_SCC_EN` (B1), which
  is tied off today. Before using it, confirm from the schematic that enabling it cannot fight the external
  SCC's driver on the same net, and use it only in debug builds with SERIAL B SOURCE in the USB position.

## Phases and exit criteria
0. **Toolchain and CPU in simulation:** firmware builds; PicoRV32 runs it in xsim and writes a debug register.
   Decide whether `updatemem` works.
1. **`usb_sie` in simulation** against the device model: SOF/keep-alive cadence, SETUP/IN/OUT, NAK, STALL,
   timeout, CRC errors, both speeds.
2. **Parity, directly attached:** firmware enumerates the sim device, then on hardware every device in the
   list above works **with no VID/PID tables**.
3. **Hubs:** both Apple keyboards; then a Mighty Mouse in an Apple keyboard's socket.
4. **PRE:** a low-speed device (the Lenovo mouse) behind a hub.
5. **Production:** default the constant to the new path, production build, flash.

## Open questions
- Exact behaviour on unplugging a hub mid-report (firmware: empty reports on both channels).
- Whether two keyboards at once should merge their key sets (first version: the most recent report wins).
- LisaFPGA has no LICENSE file in the repo root; PicoRV32 (ISC) and our own code are permissive either way,
  and the m1nl core (Apache-2.0) stays only in the fallback path.

## Field fixes, 2026-12-23

- **Pin drive:** the four USB data pins are `DRIVE 4` (XDC). At the default 12 mA, with no series resistors on the
  board, a USB switch (VIA 2109:2815) plugged straight in ignored every SETUP (cold starts: 12 mA 0/3, 4 mA 5/5).
- **Short EOPs:** some hubs repeat a low-speed reply with a ~200 ns full-speed EOP. `usb_sie` ends a packet after 6
  samples (100 ns) of SE0 instead of waiting for a low-speed sample point.
- **Ganged hubs** get SET_PORT_POWER on every port, as USB 2.0 11.11 requires.

## Pin registers and automatic recovery, 2026-12-24

The switch above still failed some cold starts on this branch (1 of 5 one day, 5 of 5 the next with the same build and
the same setup). The trigger is unknown, and no single build has been shown to cure it. Two changes came out of it:

- **Pin registers:** every D+/D- signal (in, out, output enable) goes through a register in the pin's own I/O block
  (`dp_r`/`dm_r`, `dp_or`/`dm_or`, `dp_tr`/`dm_tr` in `usb_sie.sv`), so the pin timing no longer depends on placement.
  `EXTRACT_RESET = "no"` keeps the output and enable registers on the same control signals; without it the enables
  do not fit in the I/O block. Check a build by their location: OLOGIC (OUTFF, TFF) and ILOGIC (IFF).
- **Recovery:** the firmware used to give up when a hub's setup failed, when a working device stopped answering, or after
  three failed tries behind a hub. Now:
  - a hub whose setup fails is reset and set up again;
  - a device whose polls keep failing for a second is reset and enumerated again, through its hub's port or the root port;
  - a hub that refuses five port requests in a row is reset, even if its status endpoint still answers (the 2109:2815
    switch does this);
  - a device behind a hub that fails its three tries is retried after 2, 4, 8, 16 and then every 30 s.

  The log says `not answering, starting over` when this happens. A device that ignores a bus reset still has to be
  unplugged. `sim/tb_recover.sv` covers each case; the old firmware fails them.
- **Hardware, 2026-12-24:** the switch worked in 5 of 5 cold starts, before and after its button was used, and hubs, both
  keyboards, the mouse and the hard disk still work. The old build also managed 5 of 5 that day, so this does not prove
  that the recovery was needed. It was then written to the config flash and also passed from a cold start.
