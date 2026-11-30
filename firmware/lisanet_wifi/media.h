// media -- the FujiNet M: device (0x6D): mediacore's protocol and download, with this board's HTTPS client as the
// network and ESFloppy (sdlink's floppy remote and upload commands) as the drive and card. Written with an AI assistant.
//
// Phase 3 of docs/superpowers/plans/2026-11-29-lisanet-media-mount.md: MOUNT downloads the image, writes it onto
// ESFloppy's card as /LISASTORE/<name> while the Lisa runs, and inserts it in the Sony drive. Needs ESFloppy's floppy
// remote 0.5 or later (the upload commands); older drive firmware never answers them, and the Lisa is told the insert
// failed.
#pragma once
#include <Arduino.h>
#include <vector>

namespace media {

// One M: packet. Returns false for a NAK; otherwise reply is the ACK's data.
bool handle(uint8_t command, const uint8_t *data, size_t n, std::vector<uint8_t> &reply);
void poll();          // call from loop(), between packets: the next piece of a MOUNT
String takeLog();     // a line for the FujiNet log, or empty

}  // namespace media
