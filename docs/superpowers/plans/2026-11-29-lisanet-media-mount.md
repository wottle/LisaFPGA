# LisaNet disk-image mount (`M:` device) plan

**Goal:** a Lisa program (Lisa Store) or the LisaNet web page picks a disk image from the Lisa catalog, the XIAO
downloads it over WiFi, puts it on ESFloppy's SD card while the Lisa is running, and inserts it in the Sony drive. The
Office System sees a real diskette insert and mounts it on the Desktop.

**Why:** Lisa Store's Mount button works only on LisaEm today (the `M:` device in the `fuji-media` LisaEm build). A
software virtual-disk driver inside the Office System was investigated and set aside on 2026-11-29: drivers cannot get
the RAM, a file-backed driver can only sit on an ordinary slot (the Sony position cannot be configured with
`cdconfig`), and only the Sony position makes the Desktop mount on insert. A floppy emulator that the Lisa can
control avoids all of that: the insert is real, and no Office System change is needed.

**Where it works when done:**

| Machine | What answers `M:` | Status |
|---|---|---|
| LisaEm | the emulator (`fuji-media` / `pi-fuji-media`) | done |
| LisaFPGA + XIAO (this fork) | the XIAO's FujiNet, driving ESFloppy over the link through the FPGA | this plan |
| Real Lisa + ESFloppy + XIAO | the same XIAO firmware, wired straight to ESFloppy's link pins and to Serial B | this plan, phase 5 (wiring unverified) |

Lisa Store needs no change: it already speaks `M:`.

## The `M:` contract (fixed, already implemented in LisaEm)

Device byte 0x6D on FujiBus, as in LisaEm `src/lisa/io_board/fujibus.h` (comment block above `FUJI_MOUNT_STARTED`)
and `fujibus.c` `media_mount` / `media_status` / `media_eject`. The XIAO must match it byte for byte:

- **MOUNT 0x4D**, payload `format\0sha256\0url\0` (three NUL-terminated strings; sha256 may be empty). Reply ACK +
  1 byte: 0 started, 1 disk present, 2 busy, 3 bad request (not https, local or private address, odd characters, bad
  sha256), 4 bad format, 5 unsupported. NAK if the payload is not three strings.
- **STATUS 0x53**, reply ACK + `state` (0 idle, 1 downloading, 2 mounted, 3 error), `err` (0 none, 1 download, 2 too big,
  3 not DC42, 4 sha256, 5 insert, 6 interrupted), `disk in drive` (0/1), `name length`, `u32 size` little-endian, name.
- **EJECT 0x45**, reply ACK + 1 byte: 0 ok, 1 no disk, 2 busy, 3 failed.
- Guards (the catalog design's anti-goal): https only, no local or private addresses (re-checked after every redirect
  and on the resolved address), a size cap (1 MB for floppy images), a Disk Copy 4.2 sanity check, the optional
  SHA-256 check.

## Phases

Each phase ends with a check on the real board. Stop and review after phase 1, because everything after it depends on
ESFloppy working as the Lisa's drive on this board.

### Phase 1: prove the drive and the remote insert (no new code)

- Your board currently reports "no disk" even with a Floppy Emu, and its OLED is dead. Fix or explain that first.
- In NORMAL mode, with the Lisa running the Office System, use the existing web "Insert a disk" list to insert an
  image already on ESFloppy's card. **Pass:** the Desktop shows the diskette and opens it; eject from the Desktop
  works; insert again works.
- Record: how long the insert takes, and what `DRIVE_STATUS` reports during and after.

### Phase 2: `M:` on the XIAO, for images already on the card

Files: `firmware/lisanet_wifi/fujinet.cpp` (add `DEV_MEDIA = 0x6D` beside `DEV_FUJINET`, `DEV_CLOCK`, `DEV_NET_*`), a
new `media.cpp` / `media.h` for the state machine, `sdlink.cpp` (already has `driveStatus`, `driveInsert`, `driveEject`).

- STATUS and EJECT map onto `driveStatus` / `driveEject(1, true)`. The `disk in drive` byte comes from drive 1's
  `inserted` flag.
- MOUNT, temporarily: if the URL's file name matches an image already on the card, insert that image (no download).
  This proves the Lisa-to-XIAO-to-ESFloppy path with Lisa Store unchanged.
- Host test: a small C++ test in `firmware/lisanet_wifi/test/` that feeds MOUNT, STATUS and EJECT packets to the
  `M:` handler with a fake `sdlink` and checks every reply byte against the contract above (same pattern as
  `test_chatcore.cpp`). Include the NAK case, disk present, busy, and a mount request during an `N:` request.
- **Pass:** Lisa Store on the LisaFPGA mounts a catalog entry whose image was copied to the card beforehand.

### Phase 3: download onto the card while the Lisa runs

This is the riskiest phase: ESFloppy is the Lisa's drive in NORMAL mode and today ignores the SD server's file
commands, so nothing can be written to the card while the Lisa is on.

- **ESFloppy firmware** (clone `wottle/ESFloppy`, `lisanet` branch; `lisanetDrive.cpp`): add upload commands to the
  drive firmware's remote set (for example 0x54 DRIVE_UPLOAD_OPEN path + size, 0x55 DRIVE_UPLOAD_WRITE offset + data,
  0x56 DRIVE_UPLOAD_CLOSE, abandon flag). Rules:
  - Run them in the SD task between track requests, where the remote commands already run, so drive I/O never
    overlaps a card write.
  - Reserve the file contiguously up front (SdFat `preAllocate`, as the mode 3 upload does), stage it under
    `/.LISANET`, and move it onto its name only on CLOSE. ESFloppy only mounts contiguous images.
  - Refuse to write the image that is in the drive (IN_USE).
  - Keep each write small enough that a track request is never held up long enough for the Lisa to time out. Measure
    this; it decides the chunk size.
  - Write into a fixed downloads folder (for example `/LISASTORE/`), and delete the oldest downloads beyond a limit
    (LisaEm keeps 20).
- **XIAO:** MOUNT now downloads with the HTTPS client (guards above, follow redirects only through the same checks),
  checks DC42 and SHA-256 while streaming, uploads to ESFloppy in chunks, then `driveInsert(1, path)`. STATUS reports
  downloading until the insert is done. If the drive is full, answer disk present before starting the download, as
  LisaEm does.
- Mind the link: the web page's own card traffic and the `M:` upload share one serial link to ESFloppy. Only one runs
  at a time; the other waits or gets busy.
- **Pass:** Lisa Store on the LisaFPGA mounts a catalog entry that was not on the card. Measure download plus upload
  time for a 400 KB and an 800 KB image. Repeat ten mounts and ejects with no card errors.

### Phase 4: catalog on the LisaNet web page

File: `firmware/lisanet_wifi/web.cpp` / `page.cpp`.

- A Catalog section: fetch `https://lisa-api.wottle.com/lisa/catalog.txt` (the feed in LisaCatalog
  `docs/FEED-SPEC.md`), list entries by category, and a Mount button that calls the same download-and-insert path as
  `M:`. Shows the same states as STATUS. It is behind the page's existing login.
- **Pass:** mount from the page while the Lisa is on, and Lisa Store's STATUS shows the mounted name.

### Phase 5: a real Lisa with an ESFloppy and a XIAO

Not checked against hardware yet. Needs:

- ESFloppy running this fork's drive firmware (phase 3), with its link UART pins (GPIO38 RX / GPIO39 TX on the LisaFPGA
  build) reachable on the standalone board. Check the standalone ESFloppy schematic for those pins and for level and
  power.
- The XIAO's link UART wired straight to ESFloppy (2 Mbaud; on the LisaFPGA the FPGA passes these lines, so check
  that the drive firmware does not depend on anything the FPGA adds), and a second UART to the Lisa's Serial B through
  an RS-232 level shifter (as a real FujiNet adapter does).
- The XIAO firmware without the FPGA: the FPGA control frames (`fpgactl.cpp`) and the ESP32 MODE checks must be
  skipped when no FPGA answers, with NORMAL mode assumed.
- **Pass:** the same Lisa Store mount on a real Lisa.

## Lisa Store side

- No protocol change. Update `LisaStore/docs/FUJINET-FIRMWARE.md`: list the LisaNet XIAO (from its firmware version
  with `M:`) as a FujiNet that can mount, and say ESFloppy must be the Lisa's floppy drive.
- The FujiNet on Serial B has been tested at 9600 and 19200 baud; `M:` only sends short commands, so speed does not
  matter here.

## Known risks

- ESFloppy not working as the drive on this board (phase 1 blocker).
- Writing the card while ESFloppy serves the drive (phase 3): timing, and card corruption if the XIAO resets
  mid-upload. Staging plus rename-on-close limits the damage to the staged file.
- Free space and fragmentation on the card: a contiguous reservation can fail on a full or fragmented card. Answer
  error 5 (insert) and say why on the web page.
- HTTPS on the XIAO: certificate checking, memory for TLS during an upload, and redirect checks.
- The Desktop mounting reliably after a remote eject and insert (phase 1 checks this).

## Not in this plan

The Office System virtual-disk driver (`~/Documents/Development/LisaVDisk`, parked) and writing an image onto a real
diskette from the Lisa (a possible later option for a Lisa with no floppy emulator).

## Phase 3b: a trusted, user-chosen catalog feed (agreed 2026-11-30)

Trust sits on the feed, not on the image hosts: a network attacker who can change the catalog can change its SHA-256
too, so the XIAO checks the certificate of the feed's host, and `M:` then requires a SHA-256 (taken from that trusted
catalog) for every image. Image hosts need no certificate check: the SHA vouches for the bytes.

- **Feed setting** on the FujiNet card: "Lisa Store catalog" base URL, default `https://lisa-api.wottle.com`, kept in
  NVS with the other card settings. A feed is any https base with `lisa/catalog.txt` and `lisa/app/<slug>.txt`
  under it; a static copy in a GitHub repo works (`https://raw.githubusercontent.com/<user>/<repo>/main`).
- **Lisa Store learns the feed from the board**: it first GETs `http://<board>/lisastore` (answered by the XIAO itself,
  as it answers `/config`), and falls back to its built-in default when nothing answers (LisaEm, a stock FujiNet).
- **Certificates**: N: requests to the configured feed's host are checked against pinned roots (Google Trust Services,
  as `chat_roots.h` already has, plus ISRG Root X1/X2 for Let's Encrypt: GitHub raw and most static hosts). Other N:
  hosts stay unchecked, as today. A feed on another CA is refused with a clear message. Needs the network clock.
- **M: requires a SHA-256** on the LisaNet board: a MOUNT with an empty one is refused (Lisa Store says the catalog
  entry has no checksum). LisaEm is unchanged (curl checks certificates there).
- **Catalog**: all 14 entries carry a SHA-256 and all 14 match their images (checked 2026-11-30). The Worker should
  fill it in on save; and an export script in LisaCatalog writes a static feed for mirroring.
