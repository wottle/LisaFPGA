// Host tests for mediacore, the M: device (no Arduino needed):
//   g++ -std=c++17 -Wall -I.. test_mediacore.cpp ../mediacore.cpp -o /tmp/test_mediacore && /tmp/test_mediacore
// The expected bytes are LisaEm's (fujibus.h in wottle/lisaem, branch fuji-media), which Lisa Store speaks.
#include "mediacore.h"
#include <cstdio>
#include <string>
#include <vector>
using namespace mediacore;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); failures++; } } while (0)
#define CHECK_EQ(got, want) do { std::string g_ = (got), w_ = (want); if (g_ != w_) { \
    printf("FAIL line %d:\n  got:  [%s]\n  want: [%s]\n", __LINE__, g_.c_str(), w_.c_str()); failures++; } } while (0)

struct FakeDrive : Drive {
    int in = 0;                         // what diskIn() answers
    std::string onCard = "/LISASTORE/lisafuji.dc42";
    uint32_t onCardSize = 409684;
    int insertResult = 0, ejectResult = 0;
    int inserts = 0, ejects = 0, finds = 0;
    std::string lastFind, lastInsert;
    int diskIn() override { return in; }
    Find findImage(const std::string &name, std::string &path, uint32_t &size) override {
        finds++;
        lastFind = name;
        size_t slash = onCard.rfind('/');
        if (onCard.substr(slash + 1) != name) return NOT_FOUND;
        path = onCard;
        size = onCardSize;
        return FOUND;
    }
    int insert(const std::string &path) override { inserts++; lastInsert = path; if (!insertResult) in = 1; return insertResult; }
    int eject() override { ejects++; return ejectResult; }
};

static std::vector<uint8_t> mountData(const std::string &fmt, const std::string &sha, const std::string &url) {
    std::vector<uint8_t> d(fmt.begin(), fmt.end());
    d.push_back(0);
    d.insert(d.end(), sha.begin(), sha.end());
    d.push_back(0);
    d.insert(d.end(), url.begin(), url.end());
    d.push_back(0);
    return d;
}

static int mount(Media &m, const std::vector<uint8_t> &d) {   // -1 = NAK, else the 1-byte reply
    std::vector<uint8_t> r;
    if (!m.handle(CMD_MOUNT, d.data(), d.size(), r)) return -1;
    return r.size() == 1 ? r[0] : -2;
}
static int eject(Media &m) {
    std::vector<uint8_t> r;
    if (!m.handle(CMD_EJECT, nullptr, 0, r)) return -1;
    return r.size() == 1 ? r[0] : -2;
}
static std::vector<uint8_t> status(Media &m) {
    std::vector<uint8_t> r;
    CHECK(m.handle(CMD_STATUS, nullptr, 0, r));
    return r;
}

static const char *URL = "https://lisa-api.wottle.com/images/lisafuji.dc42";

int main() {
    // ---- the URL rules (shared with LisaEm) ----
    CHECK(!hostIsLocal("lisa-api.wottle.com"));
    CHECK(!hostIsLocal("lisa-api.wottle.com:443"));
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

    // ---- file names: as LisaEm names its cached downloads ----
    CHECK_EQ(fileNameFromUrl(URL), "lisafuji.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/a/LisaFuji Browser.dc42?x=1#y"), "LisaFuji_Browser.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/a/game.image"), "game.image.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/"), "disk.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com"), "disk.dc42");
    CHECK_EQ(fileNameFromUrl("https://h.com/x/..hidden.DC42"), "hidden.DC42");
    CHECK_EQ(fileNameFromUrl("https://h.com/" + std::string(60, 'a')), std::string(48, 'a') + ".dc42");

    // ---- STATUS when idle: 8 bytes, nothing mounted ----
    {
        FakeDrive d;
        Media m(d);
        std::vector<uint8_t> s = status(m);
        CHECK(s == std::vector<uint8_t>({STATE_IDLE, ERR_NONE, 0, 0, 0, 0, 0, 0}));
        d.in = 1;                                   // a disk the user inserted themselves
        s = status(m);
        CHECK(s.size() == 8 && s[2] == 1);
    }

    // ---- MOUNT of an image on the card: started, then mounted on the next step ----
    {
        FakeDrive d;
        Media m(d);
        CHECK(mount(m, mountData("dc42", "", URL)) == MOUNT_STARTED);
        CHECK(d.inserts == 0);                      // the reply goes first; the work happens in step()
        std::vector<uint8_t> s = status(m);
        CHECK(s.size() == 8 && s[0] == STATE_DOWNLOADING && s[1] == ERR_NONE && s[3] == 0);
        CHECK(mount(m, mountData("dc42", "", URL)) == MOUNT_BUSY);
        CHECK(eject(m) == EJECT_BUSY);
        CHECK(m.step());
        CHECK(!m.step());                           // nothing more to do
        CHECK_EQ(d.lastFind, "lisafuji.dc42");
        CHECK_EQ(d.lastInsert, "/LISASTORE/lisafuji.dc42");
        s = status(m);
        // mounted, no error, disk in, name 13 bytes, size 409684 = 0x00064054 little-endian, then the name
        std::vector<uint8_t> want = {STATE_MOUNTED, ERR_NONE, 1, 13, 0x54, 0x40, 0x06, 0x00};
        std::string nm = "lisafuji.dc42";
        want.insert(want.end(), nm.begin(), nm.end());
        CHECK(s == want);
        // a second MOUNT now: the disk is in
        CHECK(mount(m, mountData("dc42", "", URL)) == MOUNT_DISK_PRESENT);
        // EJECT: asked for; still mounted until the drive reports empty
        CHECK(eject(m) == EJECT_OK);
        CHECK(d.ejects == 1);
        d.in = 0;                                   // the Lisa unclamped it
        s = status(m);
        CHECK(s == std::vector<uint8_t>({STATE_IDLE, ERR_NONE, 0, 0, 0, 0, 0, 0}));
        CHECK(eject(m) == EJECT_NO_DISK);
    }

    // ---- the Desktop ejects the mounted disk itself: STATUS drops back to idle ----
    {
        FakeDrive d;
        Media m(d);
        mount(m, mountData("DC42", "", URL));       // the format is not case-sensitive
        m.step();
        CHECK(status(m)[0] == STATE_MOUNTED);
        d.in = 0;
        CHECK(status(m)[0] == STATE_IDLE);
    }

    // ---- not on the card: started, then the download error ----
    {
        FakeDrive d;
        d.onCard = "/LISASTORE/other.dc42";
        Media m(d);
        CHECK(mount(m, mountData("dc42", "", URL)) == MOUNT_STARTED);
        m.step();
        std::vector<uint8_t> s = status(m);
        CHECK(s == std::vector<uint8_t>({STATE_ERROR, ERR_DOWNLOAD, 0, 0, 0, 0, 0, 0}));
        CHECK(d.inserts == 0);
        // the error does not block the next try
        d.onCard = "/LISASTORE/lisafuji.dc42";
        CHECK(mount(m, mountData("dc42", "", URL)) == MOUNT_STARTED);
        m.step();
        CHECK(status(m)[0] == STATE_MOUNTED);
    }

    // ---- the drive refuses the image (BAD_IMAGE, menu open, ...) ----
    {
        FakeDrive d;
        d.insertResult = 10;
        Media m(d);
        mount(m, mountData("dc42", "", URL));
        m.step();
        std::vector<uint8_t> s = status(m);
        CHECK(s[0] == STATE_ERROR && s[1] == ERR_INSERT && s[2] == 0);
    }

    // ---- bad requests ----
    {
        FakeDrive d;
        Media m(d);
        CHECK(mount(m, mountData("image", "", URL)) == MOUNT_BAD_FORMAT);
        CHECK(mount(m, mountData("dc42", "abc", URL)) == MOUNT_BAD_REQUEST);                         // short sha
        CHECK(mount(m, mountData("dc42", std::string(64, 'g'), URL)) == MOUNT_BAD_REQUEST);          // not hex
        CHECK(mount(m, mountData("dc42", std::string(64, 'a'), URL)) == MOUNT_STARTED);              // good sha
        m.step();
        d.in = 0;
        status(m);                                                                                     // back to idle
        CHECK(mount(m, mountData("dc42", "", "http://lisa-api.wottle.com/a.dc42")) == MOUNT_BAD_REQUEST);
        CHECK(mount(m, mountData("dc42", "", "https://192.168.0.64/a.dc42")) == MOUNT_BAD_REQUEST);
        CHECK(mount(m, mountData("dc42", "", "https://localhost/a.dc42")) == MOUNT_BAD_REQUEST);
        CHECK(mount(m, mountData("dc42", "", "https://lisa-api.wottle.com/a b.dc42")) == MOUNT_BAD_REQUEST);
        CHECK(mount(m, mountData("dc42", "", "https://lisa-api.wottle.com/" + std::string(250, 'a'))) == MOUNT_BAD_REQUEST);
        CHECK(mount(m, mountData("dc42", "", "HTTPS://lisa-api.wottle.com/a.dc42")) == MOUNT_STARTED);  // Lisa capitals
        CHECK(d.finds == 1);                                                                          // only the good ones looked
    }

    // ---- not three strings: NAK ----
    {
        FakeDrive d;
        Media m(d);
        std::vector<uint8_t> two = {'d', 'c', '4', '2', 0, 0};
        CHECK(mount(m, two) == -1);
        std::vector<uint8_t> none;
        CHECK(mount(m, none) == -1);
        std::vector<uint8_t> unterminated = {'d', 'c', '4', '2', 0, 0, 'h'};
        CHECK(mount(m, unterminated) == -1);
        std::vector<uint8_t> r;
        CHECK(!m.handle(0x99, nullptr, 0, r));      // unknown command
    }

    // ---- ESFloppy not answering ----
    {
        FakeDrive d;
        d.in = -1;
        Media m(d);
        CHECK(mount(m, mountData("dc42", "", URL)) == MOUNT_UNSUPPORTED);
        CHECK(eject(m) == EJECT_FAILED);
        std::vector<uint8_t> s = status(m);
        CHECK(s.size() == 8 && s[2] == 0);
    }

    // ---- eject the drive refuses ----
    {
        FakeDrive d;
        d.in = 1;
        d.ejectResult = 1;
        Media m(d);
        CHECK(eject(m) == EJECT_FAILED);
    }

    if (failures) { printf("%d FAILED\n", failures); return 1; }
    printf("mediacore: all tests passed\n");
    return 0;
}
