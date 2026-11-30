// mediacore -- the FujiNet M: (media) device, device byte 0x6D: a Lisa program asks for a disk image by URL and it is
// put in ESFloppy's Sony drive. Portable C++ (no Arduino), so the protocol is host-tested (test/test_mediacore.cpp);
// media.cpp connects it to ESFloppy. Written with an AI assistant.
//
// The commands and every reply byte match LisaEm's M: device (fujibus.h / fujibus.c in wottle/lisaem, branch
// fuji-media), which Lisa Store already speaks:
//   'M' 0x4D MOUNT   data "<format>\0<sha256 hex or empty>\0<https url>\0"   -> ACK + 1 byte MOUNT_*, or NAK if the data
//                    is not three strings. Only STARTED means the image is on its way: poll STATUS.
//   'E' 0x45 EJECT                                                            -> ACK + 1 byte EJECT_*. OK = eject asked
//                    for: poll STATUS until disk_in_drive is 0 before the next MOUNT.
//   'S' 0x53 STATUS                                                           -> ACK + state, error, disk_in_drive,
//                    name_len, size (u32 LE), name. Name and size describe the mounted image.
// Anything else is NAKed.
//
// Phase 2 of docs/superpowers/plans/2026-11-29-lisanet-media-mount.md: nothing is downloaded yet. MOUNT finds an image
// already on the card whose file name is the URL's last path segment (made safe exactly as LisaEm names its cached
// downloads) and inserts it. The download comes in phase 3, behind the same Drive interface.
#pragma once
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace mediacore {

enum : uint8_t { CMD_MOUNT = 0x4D, CMD_EJECT = 0x45, CMD_STATUS = 0x53 };
enum : uint8_t { MOUNT_STARTED = 0, MOUNT_DISK_PRESENT = 1, MOUNT_BUSY = 2, MOUNT_BAD_REQUEST = 3,
                 MOUNT_BAD_FORMAT = 4, MOUNT_UNSUPPORTED = 5 };
enum : uint8_t { STATE_IDLE = 0, STATE_DOWNLOADING = 1, STATE_MOUNTED = 2, STATE_ERROR = 3 };
enum : uint8_t { ERR_NONE = 0, ERR_DOWNLOAD = 1, ERR_TOO_BIG = 2, ERR_NOT_DC42 = 3, ERR_SHA256 = 4, ERR_INSERT = 5,
                 ERR_INTERRUPTED = 6 };
enum : uint8_t { EJECT_OK = 0, EJECT_NO_DISK = 1, EJECT_BUSY = 2, EJECT_FAILED = 3 };

// What the M: device needs from the floppy drive: ESFloppy over sdlink in the firmware, a fake in the tests.
struct Drive {
    enum Find { FOUND, NOT_FOUND };
    virtual ~Drive() {}
    virtual int diskIn() = 0;                                   // 1 a disk is in (or still ejecting), 0 empty, -1 no answer
    virtual Find findImage(const std::string &name, std::string &path, uint32_t &size) = 0;
    virtual int insert(const std::string &path) = 0;            // 0 inserted
    virtual int eject() = 0;                                    // 0 eject started
};

// Rules shared with LisaEm (and with phase 3's download, which re-checks every redirect and resolved address):
bool hostIsLocal(const std::string &authority);            // localhost, private, link-local, odd forms: refused
std::string fileNameFromUrl(const std::string &url);         // last path segment, safe characters, ends in .dc42

class Media {
public:
    explicit Media(Drive &d) : drive(d) {}
    // One packet's command and data. Returns false for a NAK; otherwise reply holds the ACK's data.
    bool handle(uint8_t cmd, const uint8_t *data, size_t n, std::vector<uint8_t> &reply);
    // Call often (the firmware's loop): does the work a MOUNT started. Returns true when it did something.
    bool step();
    // For the web page and the log
    uint8_t state() const { return st; }
    uint8_t error() const { return err; }
    const std::string &name() const { return imgName; }
    std::string takeLog() { std::string l; l.swap(logLine); return l; }   // the newest log line, once

private:
    Drive &drive;
    uint8_t st = STATE_IDLE, err = ERR_NONE;
    bool pending = false;          // a MOUNT was accepted and step() has not looked for the image yet
    std::string imgName;
    uint32_t imgSize = 0;
    std::string logLine;

    uint8_t mount(const uint8_t *data, size_t n, bool &nak);
    void status(std::vector<uint8_t> &r);
    uint8_t ejectCmd();
    void fail(uint8_t e);
};

}  // namespace mediacore
