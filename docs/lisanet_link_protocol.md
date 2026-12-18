# LisaNet link protocol (v1)

The file protocol spoken by ESFloppy's **SD-server personality**. Clients: the external WiFi board (over the FPGA
link) and a PC (over ESFloppy's USB port, for development). Part of ESP32 WiFi mode; see
`docs/superpowers/specs/2026-10-10-esp32-wifi-mode-design.md`.

## Transports

| Transport | Where | Settings |
|---|---|---|
| Link UART | ESFloppy GPIO38 (RX) / GPIO39 (TX), passed by the FPGA to J21 GPIO5 (into ESFloppy) / GPIO4 (out of ESFloppy) in ESP32 MODE = WIFI | 2,000,000 baud, 8N1 |
| USB CDC | ESFloppy's native USB port (development, PC client) | any baud |

The server answers on whichever transport a request arrived on. It may also print human-readable log lines on USB;
clients skip any bytes that are not part of a frame (log text never contains the sync byte 0xA5).

## Frames

```
offset  size  field
0       2     sync: 0xA5 0x5A
2       1     cmd   (requests 0x01-0x7F; a response sets bit 7: cmd | 0x80)
3       1     seq   (chosen by the client; echoed in the response)
4       2     len   payload length, little-endian, 0..4160
6       len   payload
6+len   4     crc   CRC-32 (IEEE 802.3, as zlib's crc32) of bytes 2 .. 5+len, little-endian
```

All integers are little-endian. Every response payload starts with a **status** byte. A frame with a bad CRC or an
impossible length is discarded without a response: the client times out (500 ms, longer for INFO and LIST) and
resends the same request with the same seq. Requests are designed to be safe to repeat: reads and writes carry
explicit offsets.

## Status codes

| Code | Name | Meaning |
|---|---|---|
| 0 | OK | |
| 1 | NOT_FOUND | no such file or directory |
| 2 | EXISTS | target already exists |
| 3 | IO | SD card read/write failed |
| 4 | BAD_REQUEST | malformed payload |
| 5 | NO_HANDLE | no file is open (or wrong handle) |
| 6 | UNKNOWN_CMD | |
| 7 | NO_CARD | the SD card could not be mounted |
| 8 | NO_CONTIGUOUS | OPEN mode 3: the card has no unbroken free run that large |

## Commands

Paths are UTF-8, absolute (`/images/LOS.dc42`), not NUL-terminated unless stated.

| Cmd | Name | Request payload | Response payload (after status) |
|---|---|---|---|
| 0x01 | HELLO | — | `u8 version (1)`, `u16 max_data (4096)`, firmware string |
| 0x02 | INFO | — | `u64 card_bytes`, `u64 free_bytes` (free space needs a FAT scan: allow ~10 s) |
| 0x10 | LIST | `u16 start_index`, path | `u16 next_index` (0xFFFF = end), then entries: `u8 flags` (bit0 = directory), `u64 size`, `u8 name_len`, name |
| 0x11 | STAT | path | `u8 flags`, `u64 size` |
| 0x20 | OPEN | `u8 mode` (0 read, 1 write: create + truncate, 2 write: create, keep contents, 3 write: create + truncate + reserve), for mode 3 a `u64 size`, then path | `u8 handle`, `u64 size` |
| 0x21 | READ | `u8 handle`, `u64 offset`, `u16 count` (<= max_data) | data (shorter at end of file) |
| 0x22 | WRITE | `u8 handle`, `u64 offset`, data (<= max_data) | `u16 written` |
| 0x23 | CLOSE | `u8 handle`, optional `u8 abandon` | — Completes the file: synced, and for a mode 3 upload moved onto its real name (replacing any old file there). `abandon` = 1 instead discards a mode 3 upload, leaving its target untouched. |
| 0x30 | DELETE | path (file or empty directory) | — |
| 0x31 | RENAME | old path, `0x00`, new path | — |
| 0x32 | MKDIR | path | — |
| 0x33 | COPY_START | source path, `0x00`, destination path, optionally `0x00` + backup path | `u64 size`. Copies on the card, into a reserved contiguous temporary file (NO_CONTIGUOUS if impossible). Without the backup field the destination must not exist. With it, the destination may exist: when the copy completes it is renamed to the backup path, or deleted if that is empty, and replaced -- in the same request. Starting a copy abandons any copy in progress. |
| 0x34 | COPY_STEP | — | `u64 copied`, `u64 total`. Copies up to 1 MB (about a second); repeat until copied = total, at which point the destination is synced and closed. NO_HANDLE if no copy is in progress. A failed or abandoned copy deletes its partial destination. |
| 0x40 | MOUNT_NEXT_SET | path (empty = clear) | — |
| 0x41 | MOUNT_NEXT_GET | — | path (empty = none) |

**Staging.** Mode 3 uploads and copies are written to temporary files in the hidden `/.LISANET` folder and moved onto their real names only when complete, inside one request (the completing CLOSE, or the last COPY_STEP). The server checks the MODE line only between requests, so a mode change -- such as the Lisa being switched on in WIFI HDD -- lands either before or after that move: the target is always the old file or the complete new one, never half-written. Opening another file, or a mode change, abandons an unfinished upload; temporary files left behind are deleted when the server next starts.

One file can be open at a time; OPEN closes any file already open. OPEN abandons an unfinished mode 3 upload rather than completing it. **Upload disk images with mode 3:** ESFloppy only
mounts an image stored in one unbroken run of sectors (it writes tracks straight to raw sectors), and mode 3 reserves
the whole size contiguously up front (SdFat `preAllocate`), failing with NO_CONTIGUOUS rather than storing it
fragmented. LIST pages: send `start_index` 0, then the
returned `next_index` until it is 0xFFFF. MOUNT_NEXT stores an image in `/.LISANET/MOUNTNXT.TXT` (a dot folder, so the file picker hides it); ESFloppy
mounts it in drive 1 (the Sony drive, or the lower Twiggy) **every** time it starts in FLOPPY mode, until cleared.

## Floppy remote control (ESFloppy's drive firmware, NORMAL mode)

In NORMAL mode the FPGA also connects the link to ESFloppy (FPGA builds from 2026-10-15), which is then still the
Lisa's floppy drive. Its drive firmware (`lisanetDrive.cpp`, ESFloppy `lisanet` branch) starts its UART once the link
line has idled high for 200 ms and answers ONLY these commands -- the SD server's commands get no reply, so the WiFi
board still sees "no SD server" in NORMAL. They run in ESFloppy's SD task between track requests, exactly where its
OLED file picker runs, so they work while the Lisa is on. Only the upload commands (0x55-0x57, floppy remote 0.5) write to the card, and only under `/LISASTORE/` and the staging file. Same frames as above.

| Cmd | Name | Request payload | Response payload (after status) |
|---|---|---|---|
| 0x50 | DRIVE_STATUS | — | `u8 version (1)`, `u8 emulMode` (0 Sony/Lisa, 1 Sony/Mac, 2 Twiggy), `u8 flags` (bit0 Twiggy, bit1 ESFloppy's own menu is open), then for drive 0 and drive 1: `u8 flags` (bit0 exists in this mode, bit1 inserted, bit2 eject pending), `u8 name_len`, path; then `u8 len`, firmware string. Sony mode has only drive 1. |
| 0x51 | DRIVE_LIST | `u16 start_index`, path | as LIST, but only folders and the images this drive mode accepts (the OLED picker's filter: extension, hidden names, DC42 header or raw size) |
| 0x52 | DRIVE_INSERT | `u8 drive`, path (plain: a leading `/`, no `//`, `.` or `..` parts, no trailing `/`; BAD_REQUEST otherwise, from 1.0L5a) | — Status EXISTS (drive not empty, or ejecting), UI_BUSY (9: ESFloppy's own menu is open), BAD_IMAGE (10: not an image for this drive), IN_USE (11: in the other drive), NO_CONTIGUOUS, NOT_FOUND. The client must not retry it. |
| 0x53 | DRIVE_EJECT | `u8 drive`, `u8 force` | — A Sony always force-ejects (it has no eject button; like a long SEL press). A Twiggy ejects normally (its eject button) unless `force`. NOT_FOUND if empty. |
| 0x54 | WIFI_NOTICE | `u8 state` (1 = the WiFi board's setup network is up, 2 = it just joined a network), then four strings, each `u8 len` + bytes: network name, network password (empty for state 2), address, web page host name | — Floppy remote 0.4 and later. ESFloppy's OLED shows how to join the setup network (a QR code alternating with written instructions) or, after a join, where the web page is. The WiFi board repeats it every ~2 s (state 2 for ~20 s, or until its setup network goes off); ESFloppy drops it 6 s after the last one, and a button press hides it until the state changes. One try, 150 ms timeout: no reply means older firmware or a Manage mode, and the WiFi board then tries only every 10 s. |
| 0x55 | DRIVE_UPLOAD_OPEN | `u64 size`, path | — (floppy remote 0.5) Starts writing a downloaded image onto the card while ESFloppy is the drive (the XIAO's FujiNet `M:` device). Only `/LISASTORE/<name>.dc42` (a plain name: letters, digits, `.` `_` `-`), 84 bytes to 1 MB. Staged as `/.LISANET/DLOAD.PRT`, reserved contiguously first: NO_CONTIGUOUS if the card cannot. IN_USE if that image is in a drive. A new OPEN discards an unfinished upload. |
| 0x56 | DRIVE_UPLOAD_WRITE | `u64 offset`, data (<= 2048 bytes) | `u16 written`. In order: the offset must be where the last write ended (BAD_REQUEST otherwise). NO_HANDLE without an OPEN. |
| 0x57 | DRIVE_UPLOAD_CLOSE | `u8 abandon` | — 0: every byte written, synced, and moved onto its name, replacing an older copy that is not in a drive (IN_USE if it is). 1: discarded. An upload with no request for 30 s is discarded too, and so is a staged file found when the link comes up. |

Each upload write is one card write of at most 2048 bytes in the SD task, between track requests, so a track request waits at most that long. The drive firmware's request limit is 2073 bytes and its link receive buffer 4096, so a whole request fits even while the SD task is busy; the client sends one request at a time and does not retry uploads (a repeated write would be out of order).

## FPGA control frames

The FPGA itself also listens on the WiFi board's link TX (J21 GPIO5), in every ESP32 mode, for frames addressed to it.
It answers on J21 GPIO4, the line back to the WiFi board. Implemented in `LisaFPGA.srcs/sources_1/new/lisanet_ctrl.sv`
(FPGA) and `firmware/lisanet_wifi/fpgactl.cpp` (WiFi board).

```
offset  size  field
0       4     marker: C3 3C 96 69
4       1     cmd   (requests 0x01-0x7F; the reply sets bit 7)
5       1     seq   (echoed in the reply)
6       1     len   payload length (requests at most 8)
7       len   payload
7+len   4     CRC-32 (zlib) of bytes 4 .. 6+len, little-endian
```

Same 2 Mbaud 8N1 as the SD link. The SD servers skip anything that is not their own `A5 5A` frame, so control frames pass
them by -- **the sender must choose seq so that no byte of the frame is `A5`**. The 4-byte marker plus the CRC mean SD
traffic, even uploaded file data, effectively never parses as a control frame. In the WiFi modes GPIO4 normally carries
the serving ESP32's TX, so the FPGA starts a reply only after that line has been idle for 20 us; the WiFi board sends a
control frame only while it has no SD request outstanding, so the ESP32 is silent. A frame with a bad CRC gets no reply.

| Cmd | Name | Request payload | Reply payload (after status) |
|---|---|---|---|
| 0x01 | STATUS | — | `u8 version` (1, 2 from 2026-10-14, 3 from 2026-10-22), status bytes 0-10, `u16` XADC temperature code (degrees C = code x 503.975 / 65536 - 273.15), then in version 2 status bytes 11-12 (placed last so older WiFi firmware still parses the reply) |
| 0x02 | SET | `u8 reg`, `u16 value` | — |
| 0x03 | ACTION | `u8 action`: 1 save settings, 2 press the Lisa's power button, 3 press reset, 4 press NMI (version 2) (each press lasts 250 ms) | — |

Status: 0 OK, 1 BAD_REQUEST, 2 LOCKED (ESP32 mode, a ROM or the RAM size while the Lisa is on), 3 BUSY (the FPGA did not take the write within
200 ms), 4 UNKNOWN_CMD.

SET registers, applied on the next video frame with the on-screen menu's limits and locks: 1 resolution (0 1080p30,
1 1080p60, 2 1024x768 where built), 2 H offset and 3 V offset of the live mode (clamped to its room), 4 max contrast
(the effective setting; the jumper is folded in), 5 CPU speed (0 follow the switches, 1-4 = 5 / 10 / 15 / 18.75 MHz),
6 ESP32 mode (0 NORMAL, 1 WIFI FDD, 2 WIFI HDD; only with the Lisa off). Version 2 adds 8 scanlines, 9 inverse video
(0/1, the effective setting: the override is whatever makes the jumper read that way), 10 CPU ROM (0 H, 1 3A),
11 I/O ROM (0 Sony/A8, 1 Twiggy/40), 12 RAM size (0 follow the jumpers, 1-4 = 512K / 1M / 1.5M / 2M); 10-12 only
with the Lisa off. Version 3 adds 13 Serial B (0 its own port, 1 the SCC's channel B to the WiFi board on J21 GPIO2/3 for
its FujiNet adapter -- taking those wires from the Serial A modem, 2 a bench test that wires the real Serial B port to
the WiFi board instead; allowed while the Lisa is on, only acted on with a board present). 7 is reserved (save is
ACTION 1). Version 4 adds 14 the on-screen menu on the TV (1 shown, 0 only on ESFloppy's OLED; holding LEFT+RIGHT
~6 s turns it back on). Version 5 adds 15 NATIVE 1440X720 (1 offer the patched Lisa OS a 1440x720 screen in the 1080p
modes, 0 off; see `docs/native_1440x720.md`; the OS reads the offer only when it starts). Settings saved from the web
keep these in bits 64 and 74-79 of the settings block, 13 = 1 in bit 63 (the bench test is never saved), 14 = 0 in bit
62, and 15 in bit 0 of the block's extension flags byte. Like the menu, changes last until power-off unless saved.

Status block (little-endian): 0 resolution; 1 flags (bit 0 max contrast, 1 Lisa on, 2 WiFi board present, 3 ESP32 WIFI,
4 target HDD, 5 a saved block exists, 6 saving, 7 CPU speed chosen); 2 bits 0-1 CPU speed index, 2 1024x768 built in,
3 resolution chosen, 4 3A ROM, 5 MAX CONTRAST jumper (version 5: 6 NATIVE 1440X720 on, 7 it was changed with the
Lisa on, so the Lisa needs restarting for it to take effect); 3-4 H offset, 5-6 H limit, 7-8 V offset, 9-10 V limit.
Version 2: 11 bit 0 scanlines, 1 SCANLINES jumper, 2 inverse video, 3 INVERSE VIDEO jumper at INV, 4 3A CPU ROM (also
in byte 2), 5 CPU ROM switch at 3A, 6 Twiggy I/O ROM, 7 I/O ROM switch at Twiggy; 12 bits 0-1 RAM size (0-3 =
512K-2M), 2-3 the RAM SIZE jumpers, 4 RAM size set from the web; version 3: 12 bit 5 Serial B to the WiFi board, 6 the Serial B
bench test; version 4: 12 bit 7 the menu is NOT drawn on the TV. Effective values include the web's overrides.

## Menu mirror frames (FPGA -> ESFloppy)

ESFloppy draws a copy of the on-screen menu on its OLED (ESFloppy `lisanetMenu.cpp`; FPGA `osd_mirror` in
`lisanet_ctrl.sv`, builds from 2026-11-02). While the menu or its picture-adjust mode is up, the FPGA:

- holds ESFloppy's copies of LEFT, OK and RIGHT (`ESFLOPPY_COMM_BUS[2:0]`) released, from the moment LEFT+RIGHT are
  held together until every button is let go after the menu closes, so menu presses never act on ESFloppy's screens;
- sends frames on ESFloppy's link input (`ESFLOPPY_COMM_BUS[4]`) in the control-frame format above, one-way:
  `C3 3C 96 69 | 0x90 | 0x00 | 14 | status bytes 0-13 | CRC-32`. Status bytes 0-12 are as above; byte 13 is the menu:
  bits 0-3 the highlighted item (0 ESP32 MODE, 1 RESOLUTION, 2 ADJUST HORIZ, 3 ADJUST VERT, 4 CPU SPEED,
  5 MAX CONTRAST, 6 TV MENU, 7 NATIVE 1440X720, 8 SAVE SETTINGS, 9 EXIT; before control version 5 there was no
  1440X720 row, so 7 was SAVE SETTINGS and 8 EXIT, and the 2026-11-02 build had no TV MENU row either and used bits
  0-2, with 6 SAVE SETTINGS and 7 EXIT), 4 coarse step, 5 adjusting V (else H), 6 adjust mode, 7 the menu is open.

Frames go out at once on a change (at most one per ~8 ms), every ~270 ms while the menu is up, and three times after it
closes; ESFloppy drops its copy if none arrives for 800 ms. A frame starts only after the WiFi board's TX has been idle
20 us (or with no board on J21), so it never cuts into a request already on the wire; a request that starts during the
~130 us frame is damaged and recovered by the WiFi board's retry. Nothing is sent while ESFloppy is the SD server (WIFI
FDD), which has no screen. Byte 13 is not part of the WiFi board's STATUS reply.

Since these builds ESFloppy's link input idles high (mark) with no WiFi board and in WIFI HDD, instead of low, so its
drive firmware brings the link up and hears the frames; that firmware only ever answers requests, so it stays silent.
