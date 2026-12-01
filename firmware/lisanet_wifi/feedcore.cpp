// feedcore -- see feedcore.h. Written with an AI assistant.
#include "feedcore.h"
#include "mediacore.h"
#include <cctype>

namespace feedcore {

static std::string lower(std::string s) {
    for (char &c : s) c = (char)tolower((unsigned char)c);
    return s;
}

std::string normalize(const std::string &in) {
    size_t a = in.find_first_not_of(" \t\r\n"), b = in.find_last_not_of(" \t\r\n");
    if (a == std::string::npos) return "";
    std::string s = in.substr(a, b - a + 1);
    while (s.size() > 8 && s.back() == '/') s.pop_back();
    if (s.size() > MAX_FEED || s.find_first_of("?#") != std::string::npos) return "";
    std::string auth;
    if (!mediacore::httpsAuthority(s, auth) || mediacore::hostIsLocal(auth)) return "";
    return "https://" + s.substr(8);
}

std::string reply(const std::string &base) { return "LSFEED 1\n" + base + "\n"; }

static bool hostPort(const std::string &url, std::string &host, uint16_t &port) {
    std::string path;
    if (!mediacore::splitHttps(url, host, port, path)) return false;
    host = lower(host);
    return true;
}

bool sameHost(const std::string &url, const std::string &base) {
    std::string h1, h2;
    uint16_t p1, p2;
    return hostPort(url, h1, p1) && hostPort(base, h2, p2) && h1 == h2 && p1 == p2;
}

}  // namespace feedcore
