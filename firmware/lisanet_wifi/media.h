// media -- the FujiNet M: device (0x6D) on ESFloppy's Sony drive: mediacore's protocol, with ESFloppy's floppy remote
// (sdlink drive commands) as the drive. Written with an AI assistant.
//
// Phase 2 (docs/superpowers/plans/2026-11-29-lisanet-media-mount.md): MOUNT inserts an image that is already on
// ESFloppy's card, found by the URL's file name, first in /LISASTORE/ and then anywhere in the drive cache (drivecache).
// Downloading comes in phase 3.
#pragma once
#include <Arduino.h>
#include <vector>

namespace media {

static const char *const FOLDER = "/LISASTORE";   // where Lisa Store's images live on ESFloppy's card

// One M: packet. Returns false for a NAK; otherwise reply is the ACK's data.
bool handle(uint8_t command, const uint8_t *data, size_t n, std::vector<uint8_t> &reply);
void poll();          // call from loop(): finishes a MOUNT
String takeLog();     // a line for the FujiNet log, or empty
String json();        // {"state":n,"error":n,"name":"..."} for the web page

}  // namespace media
