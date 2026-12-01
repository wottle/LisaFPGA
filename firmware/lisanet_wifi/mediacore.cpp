// mediacore -- see mediacore.h. Written with an AI assistant.
#include "mediacore.h"
#include <cctype>
#include <cstring>

namespace mediacore {

// ---- URL rules ----------------------------------------------------------------------------------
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
static bool startsWithI(const std::string &a, const char *b) {
    size_t n = strlen(b);
    return a.size() >= n && ieq(a.substr(0, n), b);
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

bool ipv4Blocked(uint32_t a) {
    uint8_t b0 = a >> 24, b1 = (a >> 16) & 0xFF;
    return b0 == 0 || b0 == 10 || b0 == 127 || b0 >= 224 ||               // this network, private, loopback, multicast+
           (b0 == 100 && (b1 & 0xC0) == 64) ||                             // carrier-grade NAT 100.64/10
           (b0 == 169 && b1 == 254) || (b0 == 172 && (b1 & 0xF0) == 16) || // link-local, private 172.16/12
           (b0 == 192 && b1 == 168) || (b0 == 192 && b1 == 0 && ((a >> 8) & 0xFF) == 0) ||   // private, IETF 192.0.0/24
           (b0 == 198 && (b1 & 0xFE) == 18);                               // benchmarking 198.18/15
}

std::string hostOf(const std::string &authority) { return authority.substr(0, authority.find(':')); }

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
    if (ieq(h, "localhost") || endsWithI(h, ".localhost") || endsWithI(h, ".local")) return true;
    uint32_t a;
    if (dotted(h, a)) return ipv4Blocked(a);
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

bool httpsAuthority(const std::string &url, std::string &auth) {
    if (url.size() < 9 || url.size() > 255 || !startsWithI(url, "https://")) return false;
    for (char c : url) if ((unsigned char)c <= 0x20 || (unsigned char)c >= 0x7F) return false;
    // The host part ends at the first '/', as HTTPClient and browsers read it: a '?', '#' or '@' before that stays
    // in auth, where hostIsLocal() refuses it (else "https://good.com?@evil/x" would pass as good.com)
    size_t end = url.find('/', 8);
    auth = url.substr(8, end == std::string::npos ? std::string::npos : end - 8);
    return !auth.empty();
}

bool splitHttps(const std::string &url, std::string &host, uint16_t &port, std::string &path) {
    std::string auth;
    if (!httpsAuthority(url, auth)) return false;
    size_t colon = auth.find(':');
    host = auth.substr(0, colon);
    port = 443;
    if (colon != std::string::npos) {
        std::string p = auth.substr(colon + 1);
        if (p.empty() || p.size() > 5) return false;
        uint32_t v = 0;
        for (char c : p) { if (!isdigit((unsigned char)c)) return false; v = v * 10 + (c - '0'); }
        if (v == 0 || v > 65535) return false;
        port = (uint16_t)v;
    }
    size_t at = 8 + auth.size();
    path = at < url.size() ? url.substr(at) : "/";
    size_t hash = path.find('#');
    if (hash != std::string::npos) path.erase(hash);
    if (path.empty() || path[0] != '/') path = "/" + path;
    return !host.empty();
}

std::string resolveLocation(const std::string &base, const std::string &loc) {
    if (startsWithI(loc, "https://") || startsWithI(loc, "http://")) return loc;   // an http one is refused later
    if (loc.size() > 2 && loc[0] == '/' && loc[1] == '/') return "https:" + loc;
    std::string auth;
    if (!loc.empty() && loc[0] == '/' && httpsAuthority(base, auth)) return "https://" + auth + loc;
    return "";                                                       // a relative path: not worth supporting
}

// ---- SHA-256 (FIPS 180-4) -----------------------------------------------------------------------
static const uint32_t K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
    0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
    0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
    0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};
static uint32_t ror(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

Sha256::Sha256() {
    static const uint32_t H0[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    memcpy(h, H0, sizeof h);
}

void Sha256::block(const uint8_t *p) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = ror(w[i - 15], 7) ^ ror(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = ror(w[i - 2], 17) ^ ror(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t t1 = hh + (ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i];
        uint32_t t2 = (ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
        hh = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
}

void Sha256::update(const uint8_t *p, size_t n) {
    total += n;
    while (n) {
        size_t k = 64 - bufLen;
        if (k > n) k = n;
        memcpy(buf + bufLen, p, k);
        bufLen += k; p += k; n -= k;
        if (bufLen == 64) { block(buf); bufLen = 0; }
    }
}

std::string Sha256::hex() {
    uint64_t bits = total * 8;
    uint8_t pad = 0x80;
    update(&pad, 1);
    pad = 0;
    while (bufLen != 56) update(&pad, 1);
    uint8_t len[8];
    for (int i = 0; i < 8; i++) len[i] = (uint8_t)(bits >> (56 - 8 * i));
    update(len, 8);
    static const char *X = "0123456789abcdef";
    std::string o;
    for (int i = 0; i < 8; i++)
        for (int s = 28; s >= 0; s -= 4) o += X[(h[i] >> s) & 0xF];
    return o;
}

// ---- The device ---------------------------------------------------------------------------------
static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }

void Media::fail(uint8_t e, const std::string &why) {
    if (httpOpen) { http.close(); httpOpen = false; }
    if (uploadOpen) { drive.uploadClose(true); uploadOpen = false; }
    phase = P_NONE;
    st = STATE_ERROR;
    err = e;
    buf.clear();
    logLine = "M: " + why;
}

uint8_t Media::mount(const uint8_t *data, size_t n, bool &nak) {
    nak = false;
    const char *b = (const char *)data;
    const char *s1 = n ? (const char *)memchr(b, 0, n) : nullptr;
    const char *s2 = s1 ? (const char *)memchr(s1 + 1, 0, n - (s1 + 1 - b)) : nullptr;
    const char *s3 = s2 ? (const char *)memchr(s2 + 1, 0, n - (s2 + 1 - b)) : nullptr;
    if (!s3) { nak = true; logLine = "M: MOUNT data is not three strings -> NAK"; return 0; }
    std::string fmt(b, s1 - b), sh(s1 + 1, s2 - s1 - 1), u(s2 + 1, s3 - s2 - 1);

    if (!ieq(fmt, "dc42")) { logLine = "M: MOUNT format " + fmt + " is not dc42"; return MOUNT_BAD_FORMAT; }
    if (!sh.empty() && sh.size() != 64) { logLine = "M: MOUNT bad sha256"; return MOUNT_BAD_REQUEST; }
    for (char &c : sh) {
        if (!isxdigit((unsigned char)c)) { logLine = "M: MOUNT bad sha256"; return MOUNT_BAD_REQUEST; }
        c = tolower((unsigned char)c);
    }
    std::string auth;
    if (!httpsAuthority(u, auth) || hostIsLocal(auth)) {
        logLine = "M: refusing url (https only, no local or private addresses)";
        return MOUNT_BAD_REQUEST;
    }
    if (needSha && sh.empty()) { logLine = "M: refusing a MOUNT without a SHA-256 (the catalog entry needs one)"; return MOUNT_NEED_SHA; }
    if (phase != P_NONE) { logLine = "M: MOUNT while busy"; return MOUNT_BUSY; }
    int in = drive.diskIn();
    if (in < 0) { logLine = "M: the floppy drive does not answer"; return MOUNT_UNSUPPORTED; }
    if (in > 0) { logLine = "M: MOUNT with a disk in the drive"; return MOUNT_DISK_PRESENT; }

    url = "https://" + u.substr(8);                 // the Lisa tools send HTTPS:// in capitals
    sha = sh;
    imgName = fileNameFromUrl(url);
    path = std::string(FOLDER) + "/" + imgName;
    hopUrl = url;
    hops = 0;
    imgSize = total = done = 0;
    length = -1;
    buf.clear();
    hash = Sha256();
    st = STATE_DOWNLOADING;
    err = ERR_NONE;
    phase = P_CONNECT;
    logLine = "M: MOUNT " + url + " as " + path;
    return MOUNT_STARTED;
}

// One hop: check the address, send the GET, and either follow a redirect (next step) or start on the body
void Media::connect() {
    std::string auth;
    if (!httpsAuthority(hopUrl, auth) || hostIsLocal(auth)) return fail(ERR_DOWNLOAD, "refusing " + hopUrl + " (https only, no local or private addresses)");
    if (!http.addressOk(hostOf(auth))) return fail(ERR_DOWNLOAD, hostOf(auth) + " does not resolve, or resolves to a local address");
    std::string loc;
    int64_t len = -1;
    int code = http.get(hopUrl, loc, len);
    httpOpen = true;
    if (code <= 0) return fail(ERR_DOWNLOAD, "no connection to " + hostOf(auth));
    if ((code == 301 || code == 302 || code == 303 || code == 307 || code == 308) && !loc.empty()) {
        http.close();
        httpOpen = false;
        if (++hops > MAX_HOPS) return fail(ERR_DOWNLOAD, "too many redirects");
        std::string next = resolveLocation(hopUrl, loc);
        if (next.empty()) return fail(ERR_DOWNLOAD, "a redirect to " + loc + " is not supported");
        logLine = "M: redirected to " + next;
        hopUrl = next;
        return;                                      // the next step connects there
    }
    if (code != 200) return fail(ERR_DOWNLOAD, "HTTP " + std::to_string(code) + " from " + hostOf(auth));
    if (len > (int64_t)MAX_IMAGE) return fail(ERR_TOO_BIG, "the image is " + std::to_string((long long)len) + " bytes");
    length = len;
    phase = P_HEADER;
}

void Media::header(uint32_t now) {
    uint8_t tmp[84];
    int n = http.read(tmp, 84 - buf.size());
    if (n == -1) return fail(ERR_NOT_DC42, "too short to be a Disk Copy image");
    if (n < 0) return fail(ERR_DOWNLOAD, "the download broke off");
    if (n == 0) {
        if (now - lastData > STALL_MS) fail(ERR_DOWNLOAD, "the download stalled");
        return;
    }
    lastData = now;
    buf.insert(buf.end(), tmp, tmp + n);
    if (buf.size() < 84) return;
    // Disk Copy 4.2: name length at 0, data size at 64, tag size at 68, magic 0x0100 at 82 -- as LisaEm checks
    const uint8_t *d = buf.data();
    uint32_t data = be32(d + 64), tags = be32(d + 68);
    if (d[0] > 63 || d[82] != 0x01 || d[83] != 0x00 || data < 512 || data > MAX_IMAGE || tags > MAX_IMAGE)
        return fail(ERR_NOT_DC42, "not a Disk Copy 4.2 image");
    uint64_t t = 84ull + data + tags;
    if (t > MAX_IMAGE) return fail(ERR_TOO_BIG, "the image is " + std::to_string((unsigned long long)t) + " bytes");
    if (length >= 0 && (uint64_t)length != t) return fail(ERR_NOT_DC42, "its size does not match its Disk Copy header");
    total = (uint32_t)t;
    if (drive.uploadOpen(path, total) != 0) return fail(ERR_INSERT, "ESFloppy's card could not take " + path);
    uploadOpen = true;
    hash.update(buf.data(), buf.size());
    done = 0;
    phase = P_BODY;                                  // buf keeps the header: it starts the first chunk
}

bool Media::flush() {
    if (buf.empty()) return true;
    if (drive.uploadWrite(done, buf.data(), buf.size()) != 0) { fail(ERR_INSERT, "writing to ESFloppy's card failed"); return false; }
    done += buf.size();
    buf.clear();
    return true;
}

void Media::body(uint32_t now) {
    uint32_t have = done + buf.size();
    size_t want = CHUNK - buf.size();
    if (want > total - have) want = total - have;
    if (want) {
        uint8_t tmp[CHUNK];
        int n = http.read(tmp, want);
        if (n < 0) return fail(ERR_DOWNLOAD, n == -1 ? "the download ended early" : "the download broke off");
        if (n == 0) {
            if (now - lastData > STALL_MS) fail(ERR_DOWNLOAD, "the download stalled");
            return;
        }
        lastData = now;
        hash.update(tmp, n);
        buf.insert(buf.end(), tmp, tmp + n);
        have += n;
    }
    if (buf.size() == CHUNK || have == total) {
        if (!flush()) return;
        if (done == total) phase = P_FINISH;
    }
}

void Media::finish() {
    http.close();
    httpOpen = false;
    if (!sha.empty() && hash.hex() != sha) return fail(ERR_SHA256, "the image does not match its SHA-256");
    uploadOpen = false;
    if (drive.uploadClose(false) != 0) return fail(ERR_INSERT, "ESFloppy could not complete " + path);
    if (drive.insert(path) != 0) return fail(ERR_INSERT, "the drive did not take " + path);
    phase = P_NONE;
    st = STATE_MOUNTED;
    err = ERR_NONE;
    imgSize = total;
    logLine = "M: inserted " + path + " (" + std::to_string(total) + " bytes)";
}

bool Media::step(uint32_t now) {
    switch (phase) {
        case P_NONE: return false;
        case P_CONNECT: connect(); lastData = now; return true;
        case P_HEADER: header(now); return true;
        case P_BODY: body(now); return true;
        case P_FINISH: finish(); return true;
    }
    return false;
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
    if (phase != P_NONE) return EJECT_BUSY;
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
