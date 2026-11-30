// media -- see media.h. Written with an AI assistant.
#include "media.h"
#include "mediacore.h"
#include "sdlink.h"
#include "drivecache.h"
#include "config.h"
#include <WiFi.h>
#include <HTTPClient.h>
#include <WiFiClientSecure.h>

namespace media {

static const uint8_t DRIVE = 1;   // the Sony drive (in Twiggy mode, the lower Twiggy), as MOUNT_NEXT uses

static int note(const char *what, int s) {
    if (s != sdlink::OK) Serial.printf("[media] %s: %s\r\n", what, sdlink::statusName(s));
    return s == sdlink::OK ? 0 : 1;
}

// ESFloppy's drive and card, through the floppy remote (NORMAL mode)
struct EsDrive : mediacore::Drive {
    int diskIn() override {
        sdlink::DriveStatus s;
        if (sdlink::driveStatus(s) != sdlink::OK) return -1;
        drivecache::noteDriveType(s.emulMode, s.twiggy);
        const sdlink::DriveInfo &d = s.drive[DRIVE];
        return (d.inserted || d.ejecting) ? 1 : 0;   // still ejecting counts as in: the Lisa waits for empty
    }
    int insert(const std::string &path) override { return note("insert", sdlink::driveInsert(DRIVE, String(path.c_str()))); }
    int eject() override { return note("eject", sdlink::driveEject(DRIVE, true)); }   // a Sony always force-ejects
    int uploadOpen(const std::string &path, uint32_t size) override {
        return note("upload open", sdlink::driveUploadOpen(String(path.c_str()), size));
    }
    int uploadWrite(uint32_t offset, const uint8_t *data, size_t n) override {
        return note("upload write", sdlink::driveUploadWrite(offset, data, n));
    }
    int uploadClose(bool abandon) override { return note("upload close", sdlink::driveUploadClose(abandon)); }
};

// The board's HTTPS client. Certificates are not checked (no certificate store here, as for the N: units); the
// catalog's SHA-256, when it has one, is what vouches for the image. The address check resolves the name just before
// the GET, which resolves it again: the same DNS cache answers both, so a rebinding trick has a very short window.
struct EspHttp : mediacore::Http {
    WiFiClientSecure *client = nullptr;
    HTTPClient *http = nullptr;
    NetworkClient *stream = nullptr;
    int64_t remaining = -1;

    bool addressOk(const std::string &host) override {
        if (WiFi.status() != WL_CONNECTED) return false;
        IPAddress ip;
        if (!WiFi.hostByName(host.c_str(), ip)) return false;
        uint32_t a = (uint32_t)ip[0] << 24 | (uint32_t)ip[1] << 16 | (uint32_t)ip[2] << 8 | ip[3];
        if (mediacore::ipv4Blocked(a)) {
            Serial.printf("[media] %s resolves to %s: refused\r\n", host.c_str(), ip.toString().c_str());
            return false;
        }
        return true;
    }

    int get(const std::string &url, std::string &location, int64_t &length) override {
        close();
        client = new WiFiClientSecure();
        client->setInsecure();
        http = new HTTPClient();
        http->useHTTP10(true);                               // no chunked encoding: the body streams as sent
        http->setFollowRedirects(HTTPC_DISABLE_FOLLOW_REDIRECTS);   // mediacore checks every hop itself
        http->setTimeout(10000);
        http->setUserAgent("LisaNet-FujiNet/" LISANET_WIFI_VERSION);
        static const char *keys[] = {"Location"};
        if (!http->begin(*client, String(url.c_str()))) return -1;
        http->collectHeaders(keys, 1);
        int code = http->GET();
        if (code <= 0) return code;
        location = http->header("Location").c_str();
        length = http->getSize();                            // -1 when the server did not say
        remaining = length;
        stream = http->getStreamPtr();
        return code;
    }

    int read(uint8_t *buf, size_t max) override {
        if (!stream) return -2;
        if (remaining == 0) return -1;
        int avail = stream->available();
        if (avail <= 0) return stream->connected() ? 0 : -1;   // closed: the body ended (early, if bytes were due)
        size_t want = min((size_t)avail, max);
        if (remaining > 0 && (int64_t)want > remaining) want = (size_t)remaining;
        int got = stream->read(buf, want);
        if (got <= 0) return 0;
        if (remaining > 0) remaining -= got;
        return got;
    }

    void close() override {
        if (http) { http->end(); delete http; http = nullptr; }
        if (client) { delete client; client = nullptr; }
        stream = nullptr;
        remaining = -1;
    }
};

static EsDrive drive;
static EspHttp net;
static mediacore::Media dev(drive, net);
static String pendingLog;

static void noteLog() {
    std::string l = dev.takeLog();
    if (!l.empty()) pendingLog = l.c_str();
}

bool handle(uint8_t command, const uint8_t *data, size_t n, std::vector<uint8_t> &reply) {
    bool ok = dev.handle(command, data, n, reply);
    noteLog();
    return ok;
}

void poll() {
    if (dev.step(millis())) noteLog();
}

String takeLog() {
    String l = pendingLog;
    pendingLog = "";
    return l;
}

}  // namespace media
