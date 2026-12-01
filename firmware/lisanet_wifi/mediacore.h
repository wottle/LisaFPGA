// mediacore -- the FujiNet M: (media) device, device byte 0x6D: a Lisa program asks for a disk image by URL, and it is
// downloaded onto ESFloppy's card and put in the Sony drive. Portable C++ (no Arduino), so the protocol and the
// download are host-tested (test/test_mediacore.cpp); media.cpp connects it to the network and to ESFloppy. Written with
// an AI assistant.
//
// The commands and every reply byte match LisaEm's M: device (fujibus.h / fujibus.c in wottle/lisaem, branch
// fuji-media), which Lisa Store already speaks:
//   'M' 0x4D MOUNT   data "<format>\0<sha256 hex or empty>\0<https url>\0"   -> ACK + 1 byte MOUNT_*, or NAK if the data
//                    is not three strings. Only STARTED means the image is on its way: poll STATUS. With requireSha
//                    (the LisaNet board), a MOUNT without a SHA-256 gets MOUNT_NEED_SHA (6), which LisaEm never sends.
//   'E' 0x45 EJECT                                                            -> ACK + 1 byte EJECT_*. OK = eject asked
//                    for: poll STATUS until disk_in_drive is 0 before the next MOUNT.
//   'S' 0x53 STATUS                                                           -> ACK + state, error, disk_in_drive,
//                    name_len, size (u32 LE), name. Name and size describe the mounted image.
// Anything else is NAKed.
//
// A MOUNT (phase 3 of docs/superpowers/plans/2026-11-29-lisanet-media-mount.md): the URL must be https and not a local
// or private address; redirects are followed by hand, at most MAX_HOPS, each one checked the same way, never down to
// http, and every host's resolved address is checked too (Http::addressOk). The body must be one Disk Copy 4.2 image of
// at most MAX_IMAGE bytes (its size comes from its own header, and must match Content-Length when the server gives one),
// and match the SHA-256 when the Lisa gave one. It streams to ESFloppy's card as it arrives, in CHUNK-byte writes, as
// /LISASTORE/<name> (the name is the URL's last path segment, made safe exactly as LisaEm names its cached downloads),
// replacing an older copy. Only then is it inserted. Each step() does one bounded piece of the work, so STATUS is
// answered all along.
#pragma once
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace mediacore {

enum : uint8_t { CMD_MOUNT = 0x4D, CMD_EJECT = 0x45, CMD_STATUS = 0x53 };
enum : uint8_t { MOUNT_STARTED = 0, MOUNT_DISK_PRESENT = 1, MOUNT_BUSY = 2, MOUNT_BAD_REQUEST = 3,
                 MOUNT_BAD_FORMAT = 4, MOUNT_UNSUPPORTED = 5,
                 MOUNT_NEED_SHA = 6 };   // requireSha and the MOUNT gave none (LisaNet only; LisaEm never sends it)
enum : uint8_t { STATE_IDLE = 0, STATE_DOWNLOADING = 1, STATE_MOUNTED = 2, STATE_ERROR = 3 };
enum : uint8_t { ERR_NONE = 0, ERR_DOWNLOAD = 1, ERR_TOO_BIG = 2, ERR_NOT_DC42 = 3, ERR_SHA256 = 4, ERR_INSERT = 5,
                 ERR_INTERRUPTED = 6 };
enum : uint8_t { EJECT_OK = 0, EJECT_NO_DISK = 1, EJECT_BUSY = 2, EJECT_FAILED = 3 };

static const uint32_t MAX_IMAGE = 1024 * 1024;   // LisaEm's FUJI_MEDIA_MAX: any 400K or 800K image fits
static const size_t CHUNK = 2048;                // ESFloppy's largest upload write
static const int MAX_HOPS = 5;                   // redirects
static const uint32_t STALL_MS = 20000;          // no body bytes this long: the download failed
static const char *const FOLDER = "/LISASTORE";  // where downloads go on ESFloppy's card

// ESFloppy's drive and card: sdlink in the firmware, a fake in the tests. Every call returns 0 for success.
struct Drive {
    virtual ~Drive() {}
    virtual int diskIn() = 0;                                       // 1 a disk is in (or still ejecting), 0 empty, -1 no answer
    virtual int insert(const std::string &path) = 0;
    virtual int eject() = 0;
    virtual int uploadOpen(const std::string &path, uint32_t size) = 0;    // reserves size bytes contiguously
    virtual int uploadWrite(uint32_t offset, const uint8_t *data, size_t n) = 0;   // in order, n <= CHUNK
    virtual int uploadClose(bool abandon) = 0;                      // moves it onto its name, or discards it
};

// One HTTPS GET at a time. The firmware's get() blocks while it connects; read() never waits.
struct Http {
    virtual ~Http() {}
    virtual bool addressOk(const std::string &host) = 0;          // resolves host; false if it is local/private or fails
    // Sends the GET without following redirects. Returns the HTTP status (> 0), or <= 0 for no connection. For a
    // redirect, location is the Location header; length is Content-Length, or -1 when the server did not say.
    virtual int get(const std::string &url, std::string &location, int64_t &length) = 0;
    virtual int read(uint8_t *buf, size_t max) = 0;               // > 0 bytes, 0 none yet, -1 the body ended, -2 error
    virtual void close() = 0;
};

// Rules shared with LisaEm (and with every redirect):
bool hostIsLocal(const std::string &authority);            // localhost, private, link-local, odd forms: refused
bool ipv4Blocked(uint32_t addr);                             // for a resolved address (host byte order)
std::string fileNameFromUrl(const std::string &url);         // last path segment, safe characters, ends in .dc42
bool httpsAuthority(const std::string &url, std::string &auth);   // "https://host[:port]/..." -> host[:port]
std::string hostOf(const std::string &authority);            // host[:port] -> host
// "https://host[:port]/path?query#fragment" -> host, port (443 if none), "/path?query" (the fragment never goes on the
// wire). False if it is not https or the port is not 1-65535. The firmware builds its request from these, so it
// connects to exactly the host that was checked.
bool splitHttps(const std::string &url, std::string &host, uint16_t &port, std::string &path);
std::string resolveLocation(const std::string &base, const std::string &loc);   // absolute URL, or empty

// SHA-256, for the MOUNT's optional check
struct Sha256 {
    Sha256();
    void update(const uint8_t *p, size_t n);
    std::string hex();          // lower case; call once
private:
    uint32_t h[8];
    uint8_t buf[64];
    size_t bufLen = 0;
    uint64_t total = 0;
    void block(const uint8_t *p);
};

class Media {
public:
    // requireSha: refuse a MOUNT that gives no SHA-256 (MOUNT_NEED_SHA). The LisaNet board sets it: it checks the
    // catalog feed's certificate, not the image hosts', so the catalog's SHA-256 is what vouches for an image.
    Media(Drive &d, Http &h, bool requireSha = false) : drive(d), http(h), needSha(requireSha) {}
    // One packet's command and data. Returns false for a NAK; otherwise reply holds the ACK's data.
    bool handle(uint8_t cmd, const uint8_t *data, size_t n, std::vector<uint8_t> &reply);
    // Call often (the firmware's loop), with the time in ms: does the next piece of a MOUNT. True when it did something.
    bool step(uint32_t nowMs);
    uint8_t state() const { return st; }
    uint8_t error() const { return err; }
    const std::string &name() const { return imgName; }
    std::string takeLog() { std::string l; l.swap(logLine); return l; }   // the newest log line, once

private:
    enum Phase { P_NONE, P_CONNECT, P_HEADER, P_BODY, P_FINISH };
    Drive &drive;
    Http &http;
    bool needSha;
    uint8_t st = STATE_IDLE, err = ERR_NONE;
    Phase phase = P_NONE;
    std::string url, sha, imgName, path;
    uint32_t imgSize = 0;        // the mounted image's size, for STATUS
    uint32_t total = 0, done = 0;   // the image's size from its header; bytes written to the card
    int64_t length = -1;
    std::string hopUrl;          // the URL the next connect asks for (the MOUNT's, then each redirect's)
    int hops = 0;
    bool httpOpen = false, uploadOpen = false;
    uint32_t lastData = 0;
    std::vector<uint8_t> buf;    // the header, then the next chunk for the card
    Sha256 hash;
    std::string logLine;

    uint8_t mount(const uint8_t *data, size_t n, bool &nak);
    void status(std::vector<uint8_t> &r);
    uint8_t ejectCmd();
    void fail(uint8_t e, const std::string &why);
    void connect();
    void header(uint32_t now);
    void body(uint32_t now);
    void finish();
    bool flush();
};

}  // namespace mediacore
