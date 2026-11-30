// fwseen -- the firmware versions of the board's own ESP32s, ESFloppy and ESProFile, as last reported over the link,
// for the web page's Drive firmware card. Written with an AI assistant.
//
// ESFloppy answers in Normal mode (its drive status carries the version) and while its files are managed (the SD
// server's HELLO); ESProFile only while its files are managed ("WIFI HDD"), since in Normal mode the link goes to
// ESFloppy alone. So each version is kept as last seen, in NVS across restarts, and rewritten only when it changes.
#pragma once
#include <Arduino.h>

namespace fwseen {

void note(const String &fw);   // any version string from HELLO or DRIVE_STATUS; sorted by "ESProFile" / "ESFloppy"
String json();                 // {"floppy":{"fw":"...","ago":s},"profile":{...}}; ago = seconds since seen in this
                               // run, -1 if only known from before a restart, and fw "" if never seen
bool seenWithin(bool profile, uint32_t ms);

}  // namespace fwseen
