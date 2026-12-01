// media -- see media.h. Written with an AI assistant.
#include "media.h"
#include "mediacore.h"
#include "sdlink.h"
#include "drivecache.h"
#include "config.h"
#include <WiFi.h>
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

// The board's HTTPS client. It connects to exactly the address addressOk() checked (no second DNS lookup, so a name
// that changes its answer between the two cannot reach the local network), sends the host name for TLS, and writes
// the request from mediacore::splitHttps(), so nothing re-parses the URL. HTTP/1.0: no chunked bodies, the server
// closes at the end. Certificates are not checked (no certificate store here, as for the N: units); the catalog's
// SHA-256, when it has one, is what vouches for the image -- see the plan's known risks.
struct EspHttp : mediacore::Http {
    WiFiClientSecure *client = nullptr;
    int64_t remaining = -1;
    std::string checkedHost;
    IPAddress checkedIp;

    bool addressOk(const std::string &host) override {
        checkedHost.clear();
        if (WiFi.status() != WL_CONNECTED) return false;
        IPAddress ip;
        if (!WiFi.hostByName(host.c_str(), ip)) return false;
        uint32_t a = (uint32_t)ip[0] << 24 | (uint32_t)ip[1] << 16 | (uint32_t)ip[2] << 8 | ip[3];
        if (mediacore::ipv4Blocked(a)) {
            Serial.printf("[media] %s resolves to %s: refused\r\n", host.c_str(), ip.toString().c_str());
            return false;
        }
        checkedHost = host;
        checkedIp = ip;
        return true;
    }

    // One header line (without CR LF) within the deadline; false on time-out or a line over 1 KB
    bool readLine(String &line, uint32_t deadline) {
        line = "";
        while ((int32_t)(millis() - deadline) < 0) {
            if (!client->available()) {
                if (!client->connected()) return false;
                delay(1);
                continue;
            }
            char c = client->read();
            if (c == '\n') { if (line.endsWith("\r")) line.remove(line.length() - 1); return true; }
            if (line.length() >= 1024) return false;
            line += c;
        }
        return false;
    }

    int get(const std::string &url, std::string &location, int64_t &length) override {
        close();
        std::string host, path;
        uint16_t port;
        if (!mediacore::splitHttps(url, host, port, path) || host != checkedHost) return -1;   // check, then connect
        client = new WiFiClientSecure();
        client->setInsecure();
        client->setConnectionTimeout(8000);
        client->setHandshakeTimeout(8);
        if (!client->connect(checkedIp, port, host.c_str(), nullptr, nullptr, nullptr)) return -1;
        String req = String("GET ") + path.c_str() + " HTTP/1.0\r\nHost: " + host.c_str();
        if (port != 443) req += String(":") + port;
        req += "\r\nUser-Agent: LisaNet-FujiNet/" LISANET_WIFI_VERSION "\r\nAccept: */*\r\nConnection: close\r\n\r\n";
        if (client->print(req) != req.length()) return -1;
        uint32_t deadline = millis() + 10000;
        String line;
        if (!readLine(line, deadline) || !line.startsWith("HTTP/1.") || line.length() < 12) return -1;
        int code = line.substring(9, 12).toInt();
        length = -1;
        location.clear();
        int headers = 0;
        while (true) {
            if (!readLine(line, deadline) || ++headers > 64) return -1;
            if (!line.length()) break;                       // the blank line: the body follows
            int colon = line.indexOf(':');
            if (colon <= 0) continue;
            String k = line.substring(0, colon), v = line.substring(colon + 1);
            k.trim();
            v.trim();
            if (k.equalsIgnoreCase("Location")) location = v.c_str();
            else if (k.equalsIgnoreCase("Content-Length")) length = (int64_t)strtoll(v.c_str(), nullptr, 10);
        }
        remaining = length;
        return code;
    }

    int read(uint8_t *buf, size_t max) override {
        if (!client) return -2;
        if (remaining == 0) return -1;
        int avail = client->available();
        if (avail <= 0) return client->connected() ? 0 : -1;   // closed: the body ended (early, if bytes were due)
        size_t want = min((size_t)avail, max);
        if (remaining > 0 && (int64_t)want > remaining) want = (size_t)remaining;
        int got = client->read(buf, want);
        if (got <= 0) return 0;
        if (remaining > 0) remaining -= got;
        return got;
    }

    void close() override {
        if (client) { client->stop(); delete client; client = nullptr; }
        remaining = -1;
    }
};

static EsDrive drive;
static EspHttp net;
static mediacore::Media dev(drive, net, true);   // a SHA-256 is required: the trusted feed vouches for images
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
