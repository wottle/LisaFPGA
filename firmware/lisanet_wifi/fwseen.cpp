// fwseen -- see fwseen.h. Written with an AI assistant.
#include "fwseen.h"
#include <Preferences.h>

namespace fwseen {

struct Seen { String fw; uint32_t at = 0; bool loaded = false; };
static Seen seen[2];                                  // 0 ESFloppy, 1 ESProFile
static const char *KEY[2] = {"fdd", "hdd"};

static void load(int i) {
    if (seen[i].loaded) return;
    Preferences p;
    p.begin("fwseen", true);
    seen[i].fw = p.getString(KEY[i], "");
    p.end();
    seen[i].loaded = true;
}

void note(const String &fw) {
    int i = fw.indexOf("ESProFile") >= 0 ? 1 : fw.indexOf("ESFloppy") >= 0 ? 0 : -1;
    if (i < 0 || fw.length() > 80) return;
    load(i);
    seen[i].at = millis() | 1;
    if (fw == seen[i].fw) return;
    seen[i].fw = fw;
    Preferences p;                                    // only on a change: the drive status is polled often
    p.begin("fwseen", false);
    p.putString(KEY[i], fw);
    p.end();
}

bool seenWithin(bool profile, uint32_t ms) {
    const Seen &s = seen[profile ? 1 : 0];
    return s.at && millis() - s.at < ms;
}

static String esc(const String &s) {
    String o;
    for (char c : s) o += (c == '"' || c == '\\' || (uint8_t)c < 0x20) ? '_' : c;
    return o;
}

String json() {
    String o = "{";
    for (int i = 0; i < 2; i++) {
        load(i);
        long ago = seen[i].at ? (long)((millis() - seen[i].at) / 1000) : -1;
        o += String(i ? ",\"profile\":" : "\"floppy\":") + "{\"fw\":\"" + esc(seen[i].fw) + "\",\"ago\":" + ago + "}";
    }
    return o + "}";
}

}  // namespace fwseen
