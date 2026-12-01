// feedcore -- the Lisa Store catalog feed: which https base Lisa Store reads its catalog from, as set on the web page.
// Portable C++ (no Arduino), host-tested (test/test_feedcore.cpp). Written with an AI assistant.
//
// A feed is any https base with lisa/catalog.txt and lisa/app/<slug>.txt under it (FEED-SPEC in LisaCatalog), so a
// static copy in a GitHub repo works too. Lisa Store asks the board which feed to use with a GET of
// http://<board>/lisastore, answered here with reply(); on LisaEm or a stock FujiNet nothing answers and Lisa Store
// uses its built-in default. The board checks the certificate of the feed's host (sameHost) -- trust sits on the
// feed: its SHA-256s vouch for the images, wherever they are hosted.
#pragma once
#include <string>

namespace feedcore {

static const char *const DEFAULT_FEED = "https://lisa-feed.wottle.com";   // static files in R2, rewritten on every
                                                                         // catalog change (LisaCatalog publish.ts)
static const size_t MAX_FEED = 120;        // leaves room in Lisa Store's 249-character URLs for /lisa/app/<slug>.txt

// The base as it will be used (https in lower case, no surrounding spaces, no trailing '/'), or "" if it is not
// https, names a local or private host, or has anything but a plain path (no query, fragment, spaces).
std::string normalize(const std::string &base);
std::string reply(const std::string &base);                // "LSFEED 1\n<base>\n"
bool sameHost(const std::string &url, const std::string &base);   // url is https on the feed's host and port

}  // namespace feedcore
