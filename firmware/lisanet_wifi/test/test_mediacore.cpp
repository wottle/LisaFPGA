// Host tests for mediacore, the M: device (no Arduino needed):
//   g++ -std=c++17 -Wall -I.. test_mediacore.cpp ../mediacore.cpp -o /tmp/test_mediacore && /tmp/test_mediacore
// The expected bytes are LisaEm's (fujibus.h in wottle/lisaem, branch fuji-media), which Lisa Store speaks.
#include "mediacore.h"
#include <cstdio>
#include <map>
#include <set>
#include <string>
#include <vector>
using namespace mediacore;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); failures++; } } while (0)
#define CHECK_EQ(got, want) do { std::string g_ = (got), w_ = (want); if (g_ != w_) { \
    printf("FAIL line %d:\n  got:  [%s]\n  want: [%s]\n", __LINE__, g_.c_str(), w_.c_str()); failures++; } } while (0)

typedef std::vector<uint8_t> Bytes;

// ESFloppy: the drive, and the card's upload
struct FakeDrive : Drive {
    int in = 0;
    int openResult = 0, writeResult = 0, closeResult = 0, insertResult = 0, ejectResult = 0;
    std::map<std::string, Bytes> card;           // files completed on the card
    bool open = false;
    std::string upPath;
    uint32_t upSize = 0;
    Bytes up;
    int writes = 0, inserts = 0, ejects = 0, abandons = 0, outOfOrder = 0;
    size_t biggestWrite = 0;
    std::string lastInsert;
    int diskIn() override { return in; }
    int insert(const std::string &p) override {
        inserts++; lastInsert = p;
        if (insertResult) return insertResult;
        if (!card.count(p)) return 1;
        in = 1;
        return 0;
    }
    int eject() override { ejects++; return ejectResult; }
    int uploadOpen(const std::string &p, uint32_t size) override {
        if (openResult) return openResult;
        open = true; upPath = p; upSize = size; up.clear();
        return 0;
    }
    int uploadWrite(uint32_t off, const uint8_t *d, size_t n) override {
        writes++;
        if (n > biggestWrite) biggestWrite = n;
        if (!open || off != up.size() || off + n > upSize) { outOfOrder++; return 4; }
        if (writeResult) return writeResult;
        up.insert(up.end(), d, d + n);
        return 0;
    }
    int uploadClose(bool abandon) override {
        if (!open) return 5;
        open = false;
        if (abandon) { abandons++; return 0; }
        if (closeResult) return closeResult;
        if (up.size() != upSize) return 3;
        card[upPath] = up;
        return 0;
    }
};

// The network: one scripted answer per URL
struct Answer { int code = 200; std::string location; int64_t length = -2; Bytes body; size_t piece = 700;
                size_t stallAt = (size_t)-1; size_t breakAt = (size_t)-1; };
struct FakeHttp : Http {
    std::map<std::string, Answer> answers;
    std::set<std::string> badHosts;
    std::vector<std::string> asked;
    const Answer *cur = nullptr;
    size_t pos = 0;
    bool isOpen = false;
    int closes = 0;
    bool addressOk(const std::string &h) override { return !badHosts.count(h); }
    int get(const std::string &url, std::string &location, int64_t &length) override {
        asked.push_back(url);
        isOpen = true;
        auto it = answers.find(url);
        if (it == answers.end()) { cur = nullptr; return -1; }
        cur = &it->second;
        pos = 0;
        location = cur->location;
        length = cur->length == -2 ? (int64_t)cur->body.size() : cur->length;
        return cur->code;
    }
    int read(uint8_t *buf, size_t max) override {
        if (!cur) return -2;
        if (pos >= cur->breakAt) return -2;
        if (pos >= cur->stallAt) return 0;
        if (pos >= cur->body.size()) return -1;
        size_t n = cur->body.size() - pos;
        if (n > cur->piece) n = cur->piece;
        if (n > max) n = max;
        memcpy(buf, cur->body.data() + pos, n);
        pos += n;
        return (int)n;
    }
    void close() override { isOpen = false; closes++; }
};

static void be32(Bytes &b, size_t at, uint32_t v) { b[at] = v >> 24; b[at + 1] = v >> 16; b[at + 2] = v >> 8; b[at + 3] = v; }
static Bytes dc42(uint32_t data, uint32_t tags) {
    Bytes b(84 + data + tags);
    b[0] = 4; b[1] = 'T'; b[2] = 'E'; b[3] = 'S'; b[4] = 'T';
    be32(b, 64, data);
    be32(b, 68, tags);
    b[82] = 0x01; b[83] = 0x00;
    for (size_t i = 84; i < b.size(); i++) b[i] = (uint8_t)(i * 7 + 3);
    return b;
}
static std::string shaOf(const Bytes &b) { Sha256 s; s.update(b.data(), b.size()); return s.hex(); }

static Bytes mountData(const std::string &fmt, const std::string &sha, const std::string &url) {
    Bytes d(fmt.begin(), fmt.end());
    d.push_back(0);
    d.insert(d.end(), sha.begin(), sha.end());
    d.push_back(0);
    d.insert(d.end(), url.begin(), url.end());
    d.push_back(0);
    return d;
}
static int mount(Media &m, const Bytes &d) {   // -1 = NAK, else the 1-byte reply
    Bytes r;
    if (!m.handle(CMD_MOUNT, d.data(), d.size(), r)) return -1;
    return r.size() == 1 ? r[0] : -2;
}
static int mountUrl(Media &m, const std::string &url, const std::string &sha = "") { return mount(m, mountData("dc42", sha, url)); }
static int eject(Media &m) {
    Bytes r;
    if (!m.handle(CMD_EJECT, nullptr, 0, r)) return -1;
    return r.size() == 1 ? r[0] : -2;
}
static Bytes status(Media &m) {
    Bytes r;
    CHECK(m.handle(CMD_STATUS, nullptr, 0, r));
    return r;
}
// Steps until the download is over (or nothing moves), with the clock advancing 10 ms a step
static uint32_t clockMs = 1000;
static int run(Media &m, int limit = 100000) {
    int n = 0;
    while (m.state() == STATE_DOWNLOADING && n < limit) { m.step(clockMs); clockMs += 10; n++; }
    return n;
}

static const char *URL = "https://lisa-api.wottle.com/images/lisafuji.dc42";
static const char *PATH = "/LISASTORE/lisafuji.dc42";

int main() {
    // ---- the URL rules (shared with LisaEm) ----
    CHECK(!hostIsLocal("lisa-api.wottle.com"));
    CHECK(!hostIsLocal("raw.githubusercontent.com:443"));
    CHECK(!hostIsLocal("8.8.8.8"));
    CHECK(hostIsLocal("localhost"));
    CHECK(hostIsLocal("LOCALHOST."));
    CHECK(hostIsLocal("x.localhost"));
    CHECK(hostIsLocal("lisanet.local"));
    CHECK(hostIsLocal("printer"));                 // a bare name: the local network
    CHECK(hostIsLocal("127.0.0.1"));
    CHECK(hostIsLocal("10.1.2.3"));
    CHECK(hostIsLocal("172.16.0.1"));
    CHECK(hostIsLocal("172.31.255.255"));
    CHECK(!hostIsLocal("172.32.0.1"));
    CHECK(hostIsLocal("192.168.0.64"));
    CHECK(hostIsLocal("169.254.1.1"));
    CHECK(hostIsLocal("100.64.0.1"));
    CHECK(hostIsLocal("0.0.0.0"));
    CHECK(hostIsLocal("224.0.0.1"));
    CHECK(hostIsLocal("2130706433"));              // 127.0.0.1 as one number
    CHECK(hostIsLocal("0x7f.1"));
    CHECK(hostIsLocal("010.0.0.1"));               // octal to some parsers
    CHECK(hostIsLocal("[::1]"));
    CHECK(hostIsLocal("user@lisa-api.wottle.com"));
    CHECK(hostIsLocal("lisa-api.wottle.com:80x"));
    CHECK(hostIsLocal(""));
    CHECK(ipv4Blocked(0xC0A80040));                 // 192.168.0.64
    CHECK(!ipv4Blocked(0xB9C76C85));                // 185.199.108.133 (GitHub's raw content)

    // ---- the host ends at the first '/', as HTTPClient (and browsers) read it: no parser differential ----
    {
        std::string a;
        CHECK(httpsAuthority("https://good.com?@192.168.0.1/x", a) && a == "good.com?@192.168.0.1");
        CHECK(hostIsLocal(a));                                     // '?' and '@' are not host characters
        CHECK(httpsAuthority("https://good.com#@evil.example.com/x", a) && hostIsLocal(a));
        CHECK(httpsAuthority("https://good.com\\@evil.example.com/x", a) && hostIsLocal(a));
        std::string h, path;
        uint16_t port = 0;
        CHECK(splitHttps("https://Raw.Example.com/a/b.dc42?x=1#frag", h, port, path));
        CHECK(h == "Raw.Example.com" && port == 443 && path == "/a/b.dc42?x=1");   // no fragment on the wire
        CHECK(splitHttps("https://h.example.com:8443/p", h, port, path) && h == "h.example.com" && port == 8443 && path == "/p");
        CHECK(splitHttps("https://h.example.com", h, port, path) && path == "/" && port == 443);
        CHECK(!splitHttps("https://h.example.com:0/p", h, port, path));
        CHECK(!splitHttps("https://h.example.com:65536/p", h, port, path));
        CHECK(!splitHttps("http://h.example.com/p", h, port, path));
    }

    // ---- file names: as LisaEm names its cached downloads ----
    CHECK_EQ(fileNameFromUrl(URL), "lisafuji.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/a/LisaFuji Browser.dc42?x=1#y"), "LisaFuji_Browser.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/a/game.image"), "game.image.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/"), "disk.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com"), "disk.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/x/..hidden.DC42"), "hidden.DC42");
    CHECK_EQ(fileNameFromUrl("https://h.com/" + std::string(60, 'a')), std::string(48, 'a') + ".dc42");

    // ---- redirects ----
    CHECK_EQ(resolveLocation(URL, "https://other.com/x.dc42"), "https://other.com/x.dc42");
    CHECK_EQ(resolveLocation(URL, "//cdn.com/x.dc42"), "https://cdn.com/x.dc42");
    CHECK_EQ(resolveLocation(URL, "/real/x.dc42"), "https://lisa-api.wottle.com/real/x.dc42");
    CHECK_EQ(resolveLocation(URL, "http://other.com/x"), "http://other.com/x");      // refused by the next check
    CHECK_EQ(resolveLocation(URL, "x.dc42"), "");

    // ---- SHA-256 test vectors (FIPS 180-2) ----
    {
        Sha256 a; CHECK_EQ(a.hex(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
        Sha256 b; b.update((const uint8_t *)"abc", 3);
        CHECK_EQ(b.hex(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        std::string m = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
        Sha256 c; c.update((const uint8_t *)m.data(), 10); c.update((const uint8_t *)m.data() + 10, m.size() - 10);
        CHECK_EQ(c.hex(), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
        Bytes mil(1000000, 'a');
        Sha256 d; d.update(mil.data(), mil.size());
        CHECK_EQ(d.hex(), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0");
    }

    // ---- STATUS when idle: 8 bytes, nothing mounted ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        CHECK(status(m) == Bytes({STATE_IDLE, ERR_NONE, 0, 0, 0, 0, 0, 0}));
        d.in = 1;
        Bytes s = status(m);
        CHECK(s.size() == 8 && s[2] == 1);
    }

    // ---- a full mount: downloaded in pieces, written in order in chunks, then inserted ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        Bytes img = dc42(5120, 120);               // 5324 bytes: two full chunks and a part
        h.answers[URL].body = img;
        CHECK(mountUrl(m, URL) == MOUNT_STARTED);
        CHECK(h.asked.empty());                    // the reply goes first; the work happens in step()
        Bytes s = status(m);
        CHECK(s.size() == 8 && s[0] == STATE_DOWNLOADING && s[1] == ERR_NONE && s[3] == 0);
        CHECK(mountUrl(m, URL) == MOUNT_BUSY);
        CHECK(eject(m) == EJECT_BUSY);
        run(m);
        CHECK(m.state() == STATE_MOUNTED);
        CHECK(d.card.count(PATH) && d.card[PATH] == img);
        CHECK(d.writes == 3 && d.biggestWrite == CHUNK && d.outOfOrder == 0);
        CHECK(d.upSize == img.size());
        CHECK_EQ(d.lastInsert, PATH);
        CHECK(!h.isOpen);
        s = status(m);
        // mounted, no error, disk in, name 13 bytes, size 5324 = 0x000014CC little-endian, then the name
        Bytes want = {STATE_MOUNTED, ERR_NONE, 1, 13, 0xCC, 0x14, 0x00, 0x00};
        std::string nm = "lisafuji.dc42";
        want.insert(want.end(), nm.begin(), nm.end());
        CHECK(s == want);
        CHECK(mountUrl(m, URL) == MOUNT_DISK_PRESENT);
        CHECK(eject(m) == EJECT_OK);
        CHECK(d.ejects == 1);
        d.in = 0;                                  // the Lisa unclamped it
        CHECK(status(m) == Bytes({STATE_IDLE, ERR_NONE, 0, 0, 0, 0, 0, 0}));
        CHECK(eject(m) == EJECT_NO_DISK);
        // mounting it again downloads it again and replaces the card's copy
        h.answers[URL].body = dc42(1024, 24);
        CHECK(mountUrl(m, URL) == MOUNT_STARTED);
        run(m);
        CHECK(m.state() == STATE_MOUNTED && d.card[PATH].size() == 1132);
    }

    // ---- a real-size 400K image, one byte at a time from the network: exact copy ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        Bytes img = dc42(409600, 9600);
        h.answers[URL].body = img;
        h.answers[URL].piece = 1;
        CHECK(mountUrl(m, URL) == MOUNT_STARTED);
        run(m, 1000000);
        CHECK(m.state() == STATE_MOUNTED && d.card[PATH] == img && d.outOfOrder == 0);
        Bytes s = status(m);
        CHECK(s[4] == 0xD4 && s[5] == 0x65 && s[6] == 0x06 && s[7] == 0);   // 419284 = 0x000665D4
    }

    // ---- SHA-256: right (either case), wrong ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        Bytes img = dc42(1024, 24);
        h.answers[URL].body = img;
        std::string good = shaOf(img), upper = good;
        for (char &c : upper) c = toupper((unsigned char)c);
        CHECK(mountUrl(m, URL, upper) == MOUNT_STARTED);
        run(m);
        CHECK(m.state() == STATE_MOUNTED);
        d.in = 0;
        status(m);
        std::string bad = good;
        bad[0] = bad[0] == '0' ? '1' : '0';
        d.card.clear();
        CHECK(mountUrl(m, URL, bad) == MOUNT_STARTED);
        run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_SHA256);
        CHECK(d.abandons == 1 && d.card.empty() && d.inserts == 1);   // only the first mount inserted
    }

    // ---- redirects: followed by hand, each hop checked; the name stays the requested one ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        Bytes img = dc42(1024, 24);
        h.answers[URL].code = 302;
        h.answers[URL].location = "/files/v2/LisaFuji.dc42";
        h.answers["https://lisa-api.wottle.com/files/v2/LisaFuji.dc42"].code = 301;
        h.answers["https://lisa-api.wottle.com/files/v2/LisaFuji.dc42"].location = "https://cdn.example.com/f/1";
        h.answers["https://cdn.example.com/f/1"].body = img;
        CHECK(mountUrl(m, URL) == MOUNT_STARTED);
        run(m);
        CHECK(m.state() == STATE_MOUNTED);
        CHECK(h.asked.size() == 3 && h.asked[2] == "https://cdn.example.com/f/1");
        CHECK(d.card.count(PATH));
    }
    {
        FakeDrive d; FakeHttp h; Media m(d, h);       // down to http: refused
        h.answers[URL].code = 302;
        h.answers[URL].location = "http://lisa-api.wottle.com/x.dc42";
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && h.asked.size() == 1);
    }
    {
        FakeDrive d; FakeHttp h; Media m(d, h);       // to the local network: refused before asking
        h.answers[URL].code = 307;
        h.answers[URL].location = "https://192.168.0.1/admin";
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && h.asked.size() == 1);
    }
    {
        FakeDrive d; FakeHttp h; Media m(d, h);       // a name that resolves to a local address: refused
        h.answers[URL].code = 302;
        h.answers[URL].location = "https://evil.example.com/x";
        h.badHosts.insert("evil.example.com");
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && h.asked.size() == 1);
    }
    {
        FakeDrive d; FakeHttp h; Media m(d, h);       // the first host itself
        h.badHosts.insert("lisa-api.wottle.com");
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && h.asked.empty());
    }
    {
        FakeDrive d; FakeHttp h; Media m(d, h);       // a loop: at most MAX_HOPS redirects
        h.answers[URL].code = 302;
        h.answers[URL].location = URL;
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && (int)h.asked.size() == MAX_HOPS + 1);
    }

    // ---- network and server failures ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        mountUrl(m, URL); run(m);                   // no answer at all
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD);
        h.answers[URL].code = 404;
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && !h.isOpen);
        h.answers[URL].code = 200;
        h.answers[URL].body = dc42(5120, 120);
        h.answers[URL].breakAt = 3000;              // the connection drops
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && d.abandons == 1 && d.card.empty());
        h.answers[URL].breakAt = (size_t)-1;
        h.answers[URL].length = -1;                 // no Content-Length, and the body ends early
        h.answers[URL].body.resize(4000);
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && d.abandons == 2 && d.card.empty());
        h.answers[URL].body = dc42(5120, 120);
        h.answers[URL].stallAt = 2500;              // the server goes quiet
        mountUrl(m, URL);
        uint32_t t0 = clockMs;
        run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_DOWNLOAD && d.abandons == 3);
        CHECK(clockMs - t0 >= STALL_MS && clockMs - t0 < STALL_MS + 1000);
        CHECK(d.inserts == 0);
    }

    // ---- not an image we take ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        h.answers[URL].body = dc42(1024, 24);
        h.answers[URL].length = MAX_IMAGE + 1;      // the server says it is too big
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_TOO_BIG && h.asked.size() == 1);
        h.answers[URL].length = -1;
        Bytes big = dc42(1024, 24);
        be32(big, 64, MAX_IMAGE - 50);              // its header says it is too big
        h.answers[URL].body = big;
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_TOO_BIG);
        Bytes html(500, '<');                       // an error page served as 200
        h.answers[URL].body = html;
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_NOT_DC42);
        h.answers[URL].body = Bytes(40, 0);         // shorter than a header
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_NOT_DC42);
        h.answers[URL].body = dc42(1024, 24);
        h.answers[URL].length = 2000;               // Content-Length disagrees with the header
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_NOT_DC42);
        CHECK(d.writes == 0 && !d.open);
    }

    // ---- ESFloppy's card or drive refuses ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        h.answers[URL].body = dc42(5120, 120);
        d.openResult = 8;                           // NO_CONTIGUOUS
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_INSERT && !h.isOpen);
        d.openResult = 0;
        d.writeResult = 3;
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_INSERT && d.abandons == 1);
        d.writeResult = 0;
        d.closeResult = 3;
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_INSERT && d.card.empty());
        d.closeResult = 0;
        d.insertResult = 10;                        // BAD_IMAGE
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_ERROR && m.error() == ERR_INSERT && d.card.count(PATH));
        Bytes s = status(m);
        CHECK(s[0] == STATE_ERROR && s[1] == ERR_INSERT && s[2] == 0 && s[3] == 0);
        d.insertResult = 0;                         // and the next try works
        mountUrl(m, URL); run(m);
        CHECK(m.state() == STATE_MOUNTED);
    }

    // ---- the Desktop ejects the mounted disk itself: STATUS drops back to idle ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        h.answers[URL].body = dc42(1024, 24);
        mount(m, mountData("DC42", "", "HTTPS://lisa-api.wottle.com/images/lisafuji.dc42"));   // Lisa capitals
        run(m);
        CHECK(m.state() == STATE_MOUNTED && h.asked.size() == 1 && h.asked[0] == URL);
        d.in = 0;
        CHECK(status(m)[0] == STATE_IDLE);
    }

    // ---- bad requests ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        CHECK(mount(m, mountData("image", "", URL)) == MOUNT_BAD_FORMAT);
        CHECK(mountUrl(m, URL, "abc") == MOUNT_BAD_REQUEST);                         // short sha
        CHECK(mountUrl(m, URL, std::string(64, 'g')) == MOUNT_BAD_REQUEST);          // not hex
        CHECK(mountUrl(m, "http://lisa-api.wottle.com/a.dc42") == MOUNT_BAD_REQUEST);
        CHECK(mountUrl(m, "https://192.168.0.64/a.dc42") == MOUNT_BAD_REQUEST);
        CHECK(mountUrl(m, "https://localhost/a.dc42") == MOUNT_BAD_REQUEST);
        CHECK(mountUrl(m, "https://lisa-api.wottle.com/a b.dc42") == MOUNT_BAD_REQUEST);
        CHECK(mountUrl(m, "https://lisa-api.wottle.com?@192.168.0.1/a.dc42") == MOUNT_BAD_REQUEST);   // parser trick
        CHECK(mountUrl(m, "https://lisa-api.wottle.com#@printer.local/a.dc42") == MOUNT_BAD_REQUEST);
        CHECK(mountUrl(m, "https://lisa-api.wottle.com/" + std::string(250, 'a')) == MOUNT_BAD_REQUEST);
        CHECK(m.state() == STATE_IDLE && h.asked.empty());
    }

    // ---- requireSha (the LisaNet board): a MOUNT without a SHA-256 is refused before anything is fetched ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h, true);
        Bytes img = dc42(1024, 24);
        h.answers[URL].body = img;
        CHECK(mountUrl(m, URL) == MOUNT_NEED_SHA);
        CHECK(MOUNT_NEED_SHA == 6);
        CHECK(m.state() == STATE_IDLE && h.asked.empty());
        CHECK(mountUrl(m, URL, "abc") == MOUNT_BAD_REQUEST);                 // a malformed one is still a bad request
        CHECK(mountUrl(m, URL, shaOf(img)) == MOUNT_STARTED);                // with one, as before
        run(m);
        CHECK(m.state() == STATE_MOUNTED);
    }

    // ---- not three strings: NAK ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        CHECK(mount(m, Bytes({'d', 'c', '4', '2', 0, 0})) == -1);
        CHECK(mount(m, Bytes()) == -1);
        CHECK(mount(m, Bytes({'d', 'c', '4', '2', 0, 0, 'h'})) == -1);
        Bytes r;
        CHECK(!m.handle(0x99, nullptr, 0, r));      // unknown command
    }

    // ---- ESFloppy not answering ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        d.in = -1;
        CHECK(mountUrl(m, URL) == MOUNT_UNSUPPORTED);
        CHECK(eject(m) == EJECT_FAILED);
        Bytes s = status(m);
        CHECK(s.size() == 8 && s[2] == 0);
    }

    // ---- an eject the drive refuses ----
    {
        FakeDrive d; FakeHttp h; Media m(d, h);
        d.in = 1;
        d.ejectResult = 1;
        CHECK(eject(m) == EJECT_FAILED);
    }

    if (failures) { printf("%d FAILED\n", failures); return 1; }
    printf("mediacore: all tests passed\n");
    return 0;
}
