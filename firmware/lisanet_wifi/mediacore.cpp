// mediacore -- see mediacore.h. Written with an AI assistant.
#include "mediacore.h"
#include <cctype>
#include <cstring>

namespace mediacore {

static bool ieq(const std::string &a, const char *b) {
    size_t n = strlen(b);
    if (a.size() != n) return false;
    for (size_t i = 0; i < n; i++)
        if (tolower((unsigned char)a[i]) != tolower((unsigned char)b[i])) return false;
    return true;
}
static bool endsWithI(const std::string &a, const char *b) {
    size_t n = strlen(b);
    return a.size() >= n && ieq(a.substr(a.size() - n), b);
}

// Dotted decimal only, four parts of 0-255: the only numeric form accepted (inet_aton's octal, hex and short forms are
// refused as "odd" instead, since a resolver might still turn them into a private address).
static bool dotted(const std::string &h, uint32_t &a) {
    int parts = 0;
    size_t i = 0;
    a = 0;
    while (parts < 4) {
        if (i >= h.size() || !isdigit((unsigned char)h[i])) return false;
        uint32_t v = 0;
        size_t start = i;
        while (i < h.size() && isdigit((unsigned char)h[i])) {
            v = v * 10 + (h[i] - '0');
            if (v > 255 || i - start > 2) return false;
            i++;
        }
        if (i - start > 1 && h[start] == '0') return false;   // leading zero: octal to some parsers
        a = (a << 8) | v;
        parts++;
        if (parts < 4) {
            if (i >= h.size() || h[i] != '.') return false;
            i++;
        }
    }
    return i == h.size();
}

static bool v4Blocked(uint32_t a) {
    uint8_t b0 = a >> 24, b1 = (a >> 16) & 0xFF;
    return b0 == 0 || b0 == 10 || b0 == 127 || b0 >= 224 ||               // this network, private, loopback, multicast+
           (b0 == 100 && (b1 & 0xC0) == 64) ||                             // carrier-grade NAT 100.64/10
           (b0 == 169 && b1 == 254) || (b0 == 172 && (b1 & 0xF0) == 16) || // link-local, private 172.16/12
           (b0 == 192 && b1 == 168) || (b0 == 192 && b1 == 0 && ((a >> 8) & 0xFF) == 0) ||   // private, IETF 192.0.0/24
           (b0 == 198 && (b1 & 0xFE) == 18);                               // benchmarking 198.18/15
}

bool hostIsLocal(const std::string &authority) {
    if (authority.empty() || authority[0] == '[') return true;   // IPv6 literals: not needed for the catalog, refused
    size_t colon = authority.find(':');
    std::string h = authority.substr(0, colon);
    if (colon != std::string::npos) {
        std::string port = authority.substr(colon + 1);
        if (port.empty() || port.size() > 5) return true;
        for (char c : port) if (!isdigit((unsigned char)c)) return true;   // also catches userinfo ('@')
    }
    if (h.empty() || h.size() > 253) return true;
    for (char c : h) if (!isalnum((unsigned char)c) && c != '.' && c != '-') return true;
    while (!h.empty() && h.back() == '.') h.pop_back();              // "localhost."
    if (h.empty()) return true;
    if (ieq(h, "localhost") || endsWithI(h, ".localhost") || endsWithI(h, ".local") || ieq(h, "lisanet")) return true;
    uint32_t a;
    if (dotted(h, a)) return v4Blocked(a);
    // Not dotted decimal: refuse anything that is all digits, dots and hex letters starting with a digit (0x7f.1,
    // 2130706433, ...): some resolvers turn those into addresses
    if (isdigit((unsigned char)h[0])) {
        bool numeric = true;
        for (char c : h) if (!isxdigit((unsigned char)c) && c != '.' && c != 'x' && c != 'X') { numeric = false; break; }
        if (numeric) return true;
    }
    if (h.find('.') == std::string::npos) return true;              // a bare name: a local network host
    return false;
}

std::string fileNameFromUrl(const std::string &url) {
    size_t p = url.find("://");
    p = p == std::string::npos ? 0 : p + 3;
    size_t hostEnd = url.find_first_of("/?#", p);
    if (hostEnd == std::string::npos) hostEnd = url.size();
    size_t e = url.find_first_of("?#", hostEnd);
    if (e == std::string::npos) e = url.size();
    size_t seg = hostEnd;
    for (size_t i = hostEnd; i < e; i++) if (url[i] == '/') seg = i + 1;
    std::string out;
    for (size_t i = seg; i < e && out.size() < 48; i++) {
        unsigned char c = url[i];
        out += (isalnum(c) || c == '.' || c == '_' || c == '-') ? (char)c : '_';
    }
    while (!out.empty() && out[0] == '.') out.erase(0, 1);          // no hidden or dot-dot names
    if (out.empty()) out = "disk";
    if (!endsWithI(out, ".dc42")) out += ".dc42";
    return out;
}

// Splits "https://host[:port]/path" into the authority; false if it is not that shape
static bool httpsAuthority(const std::string &url, std::string &auth) {
    if (url.size() < 9 || url.size() > 255 || !ieq(url.substr(0, 8), "https://")) return false;
    size_t end = url.find_first_of("/?#", 8);
    auth = url.substr(8, end == std::string::npos ? std::string::npos : end - 8);
    for (char c : url) if ((unsigned char)c <= 0x20 || (unsigned char)c >= 0x7F) return false;
    return !auth.empty();
}

void Media::fail(uint8_t e) {
    st = STATE_ERROR;
    err = e;
    pending = false;
}

uint8_t Media::mount(const uint8_t *data, size_t n, bool &nak) {
    nak = false;
    const char *b = (const char *)data;
    const void *z1 = n ? memchr(b, 0, n) : nullptr;
    const char *s1 = (const char *)z1;
    const char *s2 = s1 ? (const char *)memchr(s1 + 1, 0, n - (s1 + 1 - b)) : nullptr;
    const char *s3 = s2 ? (const char *)memchr(s2 + 1, 0, n - (s2 + 1 - b)) : nullptr;
    if (!s3) { nak = true; logLine = "M: MOUNT data is not three strings -> NAK"; return 0; }
    std::string fmt(b, s1 - b), sha(s1 + 1, s2 - s1 - 1), url(s2 + 1, s3 - s2 - 1);

    if (!ieq(fmt, "dc42")) { logLine = "M: MOUNT format " + fmt + " is not dc42"; return MOUNT_BAD_FORMAT; }
    if (!sha.empty() && sha.size() != 64) { logLine = "M: MOUNT bad sha256"; return MOUNT_BAD_REQUEST; }
    for (char c : sha) if (!isxdigit((unsigned char)c)) { logLine = "M: MOUNT bad sha256"; return MOUNT_BAD_REQUEST; }
    std::string auth;
    if (!httpsAuthority(url, auth) || hostIsLocal(auth)) {
        logLine = "M: refusing url (https only, no local or private addresses)";
        return MOUNT_BAD_REQUEST;
    }
    if (pending || st == STATE_DOWNLOADING) { logLine = "M: MOUNT while busy"; return MOUNT_BUSY; }
    int in = drive.diskIn();
    if (in < 0) { logLine = "M: the floppy drive does not answer"; return MOUNT_UNSUPPORTED; }
    if (in > 0) { logLine = "M: MOUNT with a disk in the drive"; return MOUNT_DISK_PRESENT; }

    imgName = fileNameFromUrl(url);
    imgSize = 0;
    st = STATE_DOWNLOADING;
    err = ERR_NONE;
    pending = true;
    logLine = "M: MOUNT " + url + " as " + imgName;
    return MOUNT_STARTED;
}

bool Media::step() {
    if (!pending) return false;
    pending = false;
    std::string path;
    uint32_t size = 0;
    if (drive.findImage(imgName, path, size) != Drive::FOUND) {
        logLine = "M: " + imgName + " is not on the card (no download yet)";
        fail(ERR_DOWNLOAD);
        return true;
    }
    if (drive.insert(path) != 0) {
        logLine = "M: the drive did not take " + path;
        fail(ERR_INSERT);
        return true;
    }
    st = STATE_MOUNTED;
    err = ERR_NONE;
    imgSize = size;
    logLine = "M: inserted " + path;
    return true;
}

void Media::status(std::vector<uint8_t> &r) {
    int in = drive.diskIn();
    // the Lisa ejected it, from the Desktop or from us: the image is no longer mounted
    if (st == STATE_MOUNTED && in == 0) st = STATE_IDLE;
    size_t nl = st == STATE_MOUNTED ? imgName.size() : 0;
    if (nl > 64) nl = 64;
    uint32_t sz = st == STATE_MOUNTED ? imgSize : 0;
    r.assign({st, err, (uint8_t)(in > 0 ? 1 : 0), (uint8_t)nl, (uint8_t)sz, (uint8_t)(sz >> 8), (uint8_t)(sz >> 16),
              (uint8_t)(sz >> 24)});
    r.insert(r.end(), imgName.begin(), imgName.begin() + nl);
}

uint8_t Media::ejectCmd() {
    if (pending || st == STATE_DOWNLOADING) return EJECT_BUSY;
    int in = drive.diskIn();
    if (in < 0) return EJECT_FAILED;
    if (in == 0) return EJECT_NO_DISK;
    if (drive.eject() != 0) return EJECT_FAILED;
    if (st == STATE_MOUNTED) st = STATE_IDLE;
    logLine = "M: eject";
    return EJECT_OK;
}

bool Media::handle(uint8_t cmd, const uint8_t *data, size_t n, std::vector<uint8_t> &reply) {
    reply.clear();
    switch (cmd) {
        case CMD_MOUNT: {
            bool nak;
            uint8_t r = mount(data, n, nak);
            if (nak) return false;
            reply.push_back(r);
            return true;
        }
        case CMD_EJECT: reply.push_back(ejectCmd()); return true;
        case CMD_STATUS: status(reply); return true;
        default: return false;
    }
}

}  // namespace mediacore
