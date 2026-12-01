// Host tests for feedcore, the Lisa Store catalog feed setting (no Arduino needed):
//   g++ -std=c++17 -Wall -I.. test_feedcore.cpp ../feedcore.cpp ../mediacore.cpp -o /tmp/test_feedcore && /tmp/test_feedcore
#include "feedcore.h"
#include <cstdio>
#include <string>
using namespace feedcore;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); failures++; } } while (0)
#define CHECK_EQ(got, want) do { std::string g_ = (got), w_ = (want); if (g_ != w_) { \
    printf("FAIL line %d:\n  got:  [%s]\n  want: [%s]\n", __LINE__, g_.c_str(), w_.c_str()); failures++; } } while (0)

int main() {
    // ---- a feed base: https, a public host, a plain path; the trailing '/' goes ----
    CHECK_EQ(normalize("https://lisa-api.wottle.com"), "https://lisa-api.wottle.com");
    CHECK_EQ(normalize("https://lisa-api.wottle.com/"), "https://lisa-api.wottle.com");
    CHECK_EQ(normalize("  https://raw.githubusercontent.com/someone/lisa-feed/main/  "),
             "https://raw.githubusercontent.com/someone/lisa-feed/main");
    CHECK_EQ(normalize("HTTPS://Example.com/feed"), "https://Example.com/feed");
    CHECK_EQ(normalize("http://lisa-api.wottle.com"), "");              // https only
    CHECK_EQ(normalize("https://192.168.0.10/feed"), "");               // not the local network
    CHECK_EQ(normalize("https://nas.local/feed"), "");
    CHECK_EQ(normalize("https://good.com?@evil.com/x"), "");            // the parser trick
    CHECK_EQ(normalize("https://example.com/feed?x=1"), "");            // a plain path: no query
    CHECK_EQ(normalize("https://example.com/feed#top"), "");
    CHECK_EQ(normalize("https://example.com/a b"), "");
    CHECK_EQ(normalize("https://example.com/" + std::string(120, 'a')), "");   // room for /lisa/app/<slug>.txt
    CHECK_EQ(normalize(""), "");
    CHECK_EQ(DEFAULT_FEED, "https://lisa-feed.wottle.com");   // the static feed in R2 (LisaCatalog)

    // ---- the /lisastore answer Lisa Store reads ----
    CHECK_EQ(reply("https://lisa-api.wottle.com"), "LSFEED 1\nhttps://lisa-api.wottle.com\n");

    // ---- is an N: request for the feed's host? (its certificate is then checked) ----
    const std::string f = "https://raw.githubusercontent.com/someone/lisa-feed/main";
    CHECK(sameHost("https://raw.githubusercontent.com/someone/lisa-feed/main/lisa/catalog.txt", f));
    CHECK(sameHost("HTTPS://RAW.GITHUBUSERCONTENT.COM/x", f));          // host names ignore case
    CHECK(sameHost("https://raw.githubusercontent.com:443/x", f));
    CHECK(!sameHost("https://raw.githubusercontent.com:8443/x", f));     // another port is another server
    CHECK(!sameHost("https://example.com/lisa/catalog.txt", f));
    CHECK(!sameHost("http://raw.githubusercontent.com/x", f));           // plain http is never the feed
    CHECK(!sameHost("https://raw.githubusercontent.com.evil.com/x", f));
    CHECK(sameHost("https://lisa-feed.wottle.com/lisa/app/lisafuji.txt", DEFAULT_FEED));
    CHECK(!sameHost("https://lisa-api.wottle.com/lisa/app/lisafuji.txt", DEFAULT_FEED));

    if (failures) { printf("%d FAILED\n", failures); return 1; }
    printf("feedcore: all tests passed\n");
    return 0;
}
