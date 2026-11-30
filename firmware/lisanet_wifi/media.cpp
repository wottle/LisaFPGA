// media -- see media.h. Written with an AI assistant.
#include "media.h"
#include "mediacore.h"
#include "sdlink.h"
#include "drivecache.h"

namespace media {

static const uint8_t DRIVE = 1;   // the Sony drive (in Twiggy mode, the lower Twiggy), as MOUNT_NEXT uses

// ESFloppy's drive, through the floppy remote (NORMAL mode)
struct EsDrive : mediacore::Drive {
    int diskIn() override {
        sdlink::DriveStatus s;
        if (sdlink::driveStatus(s) != sdlink::OK) return -1;
        drivecache::noteDriveType(s.emulMode, s.twiggy);
        const sdlink::DriveInfo &d = s.drive[DRIVE];
        return (d.inserted || d.ejecting) ? 1 : 0;   // still ejecting counts as in: the Lisa waits for empty
    }

    struct Look { const String *want; bool found; String path; uint64_t size; };
    static void onEntry(const sdlink::Entry &e, void *vctx) {
        Look &l = *static_cast<Look *>(vctx);
        if (!l.found && !e.dir && e.name.equalsIgnoreCase(*l.want)) {
            l.found = true;
            l.path = String(FOLDER) + "/" + e.name;
            l.size = e.size;
        }
    }

    Find findImage(const std::string &name, std::string &path, uint32_t &size) override {
        String want(name.c_str());
        Look l{&want, false, String(), 0};
        sdlink::driveList(FOLDER, onEntry, &l);        // NOT_FOUND when the folder is missing: fine
        if (!l.found && !drivecache::find(want, l.path, l.size)) return NOT_FOUND;
        path = l.path.c_str();
        size = (uint32_t)l.size;
        return FOUND;
    }

    int insert(const std::string &path) override {
        int s = sdlink::driveInsert(DRIVE, String(path.c_str()));
        if (s != sdlink::OK) Serial.printf("[media] insert %s: %s\r\n", path.c_str(), sdlink::statusName(s));
        return s == sdlink::OK ? 0 : 1;
    }

    int eject() override {
        int s = sdlink::driveEject(DRIVE, true);       // a Sony always force-ejects (it has no eject button)
        if (s != sdlink::OK) Serial.printf("[media] eject: %s\r\n", sdlink::statusName(s));
        return s == sdlink::OK ? 0 : 1;
    }
};

static EsDrive drive;
static mediacore::Media dev(drive);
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
    if (dev.step()) noteLog();
}

String takeLog() {
    String l = pendingLog;
    pendingLog = "";
    return l;
}

String json() {
    String o = "{\"state\":" + String(dev.state()) + ",\"error\":" + String(dev.error()) + ",\"name\":\"";
    for (char c : dev.name()) o += (c == '"' || c == '\\' || (uint8_t)c < 0x20) ? '_' : c;
    return o + "\"}";
}

}  // namespace media
