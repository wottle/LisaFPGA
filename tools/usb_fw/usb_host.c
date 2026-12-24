// USB host: root ports, enumeration, HID boot keyboards and mice, hubs, report output.
// See docs/usb_softcpu_host_design.md.
#include "usb.h"
#include "util.h"

#define PID_IN    0x69
#define PID_DATA0 0xC3
#define PID_DATA1 0x4B

usb_dev_t devs[MAX_DEVS];

// ---- interrupt endpoints being polled ----
enum { EP_KBD = 1, EP_MOUSE, EP_HUB };
typedef struct {
    uint8_t  used, dev, ep, kind, toggle, interval_ms;
    uint8_t  last_err;       // last failing result logged (0 = healthy), so a run of errors logs once
    uint8_t  fail_n;         // failing polls in a row, and when the first one was
    uint32_t fail_us;
    uint32_t last_us;
    uint8_t  report[8];      // keyboards: last accepted boot report
} ep_t;
static ep_t eps[MAX_EPS];

static void log_dev(const usb_dev_t *d) {
    log_str("[p"); log_dec(d->port);
    if (d->parent) { log_str(" hub"); log_dec(devs[d->parent - 1].addr); log_str("."); log_dec(d->hub_port); }
    log_str(" a"); log_dec(d->addr); log_str("] ");
}

// ===================================================================================================
// Report output
// ===================================================================================================
static uint8_t kbd_out[8];

// Keyboards are merged: modifiers OR'd, keycodes collected (up to six) from every keyboard interface, so
// two keyboards -- or a receiver that exposes two keyboard interfaces -- cannot release each other's keys.
static void kbd_update(void) {
    uint8_t m[8] = {0};
    int n = 2;
    for (int i = 0; i < MAX_EPS; i++) {
        if (!eps[i].used || eps[i].kind != EP_KBD) continue;
        m[0] |= eps[i].report[0];
        for (int k = 2; k < 8 && n < 8; k++) {
            uint8_t c = eps[i].report[k];
            int dup = 0;
            if (c < 4) continue;
            for (int j = 2; j < n; j++) dup |= m[j] == c;
            if (!dup) m[n++] = c;
        }
    }
    int same = 1;
    for (int k = 0; k < 8; k++) same &= m[k] == kbd_out[k];
    if (same) return;
    memcpy(kbd_out, m, 8);
    KBD_LO = m[2] | (uint32_t)m[3] << 8 | (uint32_t)m[4] << 16 | (uint32_t)m[5] << 24;
    KBD_HI = m[6] | (uint32_t)m[7] << 8 | (uint32_t)m[0] << 16;
}

static void mouse_out(uint8_t btn, uint8_t dx, uint8_t dy) {
    MOUSE_OUT = (btn & 7) | (uint32_t)dx << 8 | (uint32_t)dy << 16;
}

// ===================================================================================================
// Device bookkeeping
// ===================================================================================================
static int alloc_addr(void) {
    for (int a = 1; a < 128; a++) {
        int used = 0;
        for (int i = 0; i < MAX_DEVS; i++) used |= devs[i].used && devs[i].addr == a;
        if (!used) return a;
    }
    return -1;
}

static void dev_remove(int idx) {
    usb_dev_t *d = &devs[idx];
    if (!d->used) return;
    for (int i = 0; i < MAX_DEVS; i++)                    // children first
        if (devs[i].used && devs[i].parent == idx + 1) dev_remove(i);
    log_dev(d); log_str("removed\n");
    int kbd = 0;
    for (int i = 0; i < MAX_EPS; i++) {
        if (!eps[i].used || eps[i].dev != idx) continue;
        if (eps[i].kind == EP_KBD) kbd = 1;
        if (eps[i].kind == EP_MOUSE) mouse_out(0, 0, 0);  // release any held buttons
        eps[i].used = 0;
    }
    if (kbd) kbd_update();                                // releases its keys
    d->used = 0;
}

static void ep_add(int dev, int ep, int kind, int interval) {
    for (int i = 0; i < MAX_EPS; i++) {
        if (eps[i].used) continue;
        memset(&eps[i], 0, sizeof eps[i]);
        eps[i].used = 1; eps[i].dev = dev; eps[i].ep = ep; eps[i].kind = kind;
        eps[i].interval_ms = interval < 1 ? 1 : interval;
        eps[i].last_us = now_us();
        return;
    }
    log_str("endpoint table full\n");
}

// ===================================================================================================
// Requests
// ===================================================================================================
static int req(const usb_dev_t *d, uint8_t type, uint8_t request, uint16_t value, uint16_t index,
               uint8_t *data, int len) {
    uint8_t s[8] = { type, request, value & 0xFF, value >> 8, index & 0xFF, index >> 8, len & 0xFF, len >> 8 };
    int n = len;
    uint32_t t0 = now_us();
    int r = usb_control(d, s, data, &n);
    uint32_t ms = (now_us() - t0) / 1000u;
    if ((r < 0 && d->addr) || ms > 50) {             // failed (first requests at address 0 retry quietly) or slow
        log_str("[a"); log_dec(d->addr); log_str("] req "); log_hex(type, 2); log_hex(request, 2);
        log_str(" "); log_hex(value, 4); log_str(" "); log_hex(index, 4);
        log_str(" st "); log_dec(r < 0 ? -r : 0); log_str(" "); log_dec(ms); log_str("ms\n");
    }
    return r < 0 ? r : n;
}

static int get_descriptor(const usb_dev_t *d, uint8_t type, uint8_t idx, uint8_t *buf, int len) {
    return req(d, 0x80, 6, (uint16_t)type << 8 | idx, 0, buf, len);
}

// ===================================================================================================
// HID: decide what an interface is from its report descriptor, not its class codes. The Keychron
// receiver's interface 1 claims to be a boot keyboard but is a barcode reader and game controller.
// ===================================================================================================
enum { HID_KBD = 1, HID_MOUSE = 2 };

static int hid_classify(const uint8_t *r, int n) {
    uint32_t page = 0, usage = 0;
    int have_usage = 0, depth = 0, found = 0;
    for (int i = 0; i < n;) {
        uint8_t b = r[i];
        if (b == 0xFE) { i += 3 + (i + 1 < n ? r[i + 1] : 0); continue; }   // long item
        int size = b & 3;
        if (size == 3) size = 4;
        uint32_t data = 0;
        for (int k = 0; k < size && i + 1 + k < n; k++) data |= (uint32_t)r[i + 1 + k] << (8 * k);
        uint8_t tag = b & 0xFC;
        i += 1 + size;
        switch (tag) {
        case 0x04: page = data; break;                                      // Usage Page
        case 0x08:                                                          // Usage
            if (!have_usage) { usage = data; have_usage = 1; }
            break;
        case 0xA0:                                                          // Collection
            if (data == 1 && depth == 0) {                                  // top-level Application
                uint32_t up = size == 4 ? usage >> 16 : page, u = usage & 0xFFFF;
                if (up == 1 && u == 6) found |= HID_KBD;
                if (up == 1 && u == 2) found |= HID_MOUSE;
            }
            depth++;
            have_usage = 0;
            break;
        case 0xC0: if (depth) depth--; have_usage = 0; break;               // End Collection
        case 0x80: case 0x90: case 0xB0: have_usage = 0; break;             // Input/Output/Feature
        default: break;
        }
    }
    return found;
}

// ===================================================================================================
// Enumeration
// ===================================================================================================
static uint8_t buf[512];
static int hub_init(int idx, int ep, int interval);

typedef struct { uint8_t num, cls, sub, proto, ep, interval; uint16_t rlen; } iface_t;

// Enumerate the device just reset on (port, parent hub, hub port). Returns its index or -1.
static int enumerate(int port, int parent, int hub_port, int ls, int pre) {
    int idx = -1, addr = alloc_addr(), r;
    for (int i = 0; i < MAX_DEVS; i++) if (!devs[i].used) { idx = i; break; }
    if (idx < 0 || addr < 0) { log_str("device table full\n"); return -1; }
    usb_dev_t *d = &devs[idx];
    memset(d, 0, sizeof *d);
    d->port = port; d->ls = ls; d->pre = pre; d->parent = parent; d->hub_port = hub_port;
    d->addr = 0;

    // First request as Windows and Linux make it: 64 bytes of the device descriptor, taking whatever the
    // first packet holds (mps0 is assumed 64 until known, so any first packet is a "short" one that ends the
    // data stage; it always holds at least 8 bytes). A hub chip can ignore the first few requests after a reset
    // (VIA 2109:2815 from a cold start: 3 ignored, answered after 70 ms), so retry for about 0.8 s.
    int attempt;
    for (attempt = 0; ; attempt++) {
        d->mps0 = 64;
        r = get_descriptor(d, 1, 0, buf, 64);
        if (r >= 8) break;
        if (attempt == 8) goto fail;
        delay_ms(10u << (attempt < 4 ? attempt : 4));                    // 10, 20, 40, 80, then 160 ms
    }
    if (attempt) {
        log_str("[p"); log_dec(port); log_str("] answered after "); log_dec(attempt + 1); log_str(" tries\n");
    }
    d->mps0 = buf[7];
    if (d->mps0 != 8 && d->mps0 != 16 && d->mps0 != 32 && d->mps0 != 64) d->mps0 = 8;
    if ((r = req(d, 0x00, 5, addr, 0, 0, 0)) < 0) goto fail;               // SET_ADDRESS
    delay_ms(2);
    d->addr = addr;
    d->used = 1;
    if ((r = get_descriptor(d, 1, 0, buf, 18)) < 18) goto fail;
    log_dev(d); log_str(ls ? "low" : "full"); log_str(" speed ");
    log_hex(buf[9] << 8 | buf[8], 4); log_str(":"); log_hex(buf[11] << 8 | buf[10], 4); log_str("\n");
    d->is_hub = buf[4] == 9;

    if ((r = get_descriptor(d, 2, 0, buf, 9)) < 9) goto fail;
    int total = buf[2] | buf[3] << 8;
    if (total > (int)sizeof buf) total = sizeof buf;
    if ((r = get_descriptor(d, 2, 0, buf, total)) < total) goto fail;
    uint8_t cfg = buf[5];

    // collect the interfaces worth looking at: HID boot interfaces and hubs, with their interrupt IN
    iface_t ifs[6];
    int nif = 0, cur = -1;                                                  // cur: interface being read, if kept
    for (int i = 0; i + 1 < total && buf[i] >= 2; i += buf[i]) {
        const uint8_t *p = &buf[i];
        if (p[1] == 4 && nif < 6) {                                         // interface
            ifs[nif].num = p[2]; ifs[nif].cls = p[5]; ifs[nif].sub = p[6]; ifs[nif].proto = p[7];
            ifs[nif].ep = 0; ifs[nif].rlen = 0;
            cur = (p[3] == 0 && (p[5] == 3 || p[5] == 9)) ? nif++ : -1;     // alt setting 0 only
        } else if (p[1] == 4) {
            cur = -1;
        } else if (p[1] == 0x21 && cur >= 0 && ifs[cur].cls == 3) {         // HID descriptor
            ifs[cur].rlen = p[7] | p[8] << 8;
        } else if (p[1] == 5 && cur >= 0 && !ifs[cur].ep && (p[2] & 0x80) && (p[3] & 3) == 3) {
            ifs[cur].ep = p[2] & 15;                                         // first interrupt IN
            ifs[cur].interval = p[6];
        }
    }

    if ((r = req(d, 0x00, 9, cfg, 0, 0, 0)) < 0) goto fail;                 // SET_CONFIGURATION

    for (int k = 0; k < nif; k++) {
        iface_t *f = &ifs[k];
        if (!f->ep) continue;
        if (f->cls == 9) {                                                  // a hub without working ports is no use: start over
            if ((r = hub_init(idx, f->ep, f->interval)) < 0) goto fail;
            continue;
        }
        if (f->sub != 1) continue;                                          // boot interfaces only
        int len = f->rlen > sizeof buf ? (int)sizeof buf : f->rlen;
        int kind = 0;
        if (len && req(d, 0x81, 6, 0x2200, f->num, buf, len) > 0) {
            int c = hid_classify(buf, len);
            kind = (c & HID_KBD) ? EP_KBD : (c & HID_MOUSE) ? EP_MOUSE : 0;
        } else                                                              // no report descriptor: trust the boot protocol code
            kind = f->proto == 1 ? EP_KBD : f->proto == 2 ? EP_MOUSE : 0;
        log_dev(d); log_str("interface "); log_dec(f->num);
        if (!kind) { log_str(": not a keyboard or mouse, ignored\n"); continue; }
        log_str(kind == EP_KBD ? ": keyboard" : ": mouse"); log_str(", EP"); log_dec(f->ep); log_str("\n");
        req(d, 0x21, 0x0B, 0, f->num, 0, 0);                                // SET_PROTOCOL(boot)
        req(d, 0x21, 0x0A, 0, f->num, 0, 0);                                // SET_IDLE(0); may STALL, harmless
        ep_add(idx, f->ep, kind, ls ? (f->interval < 10 ? 10 : f->interval) : f->interval);
    }
    return idx;

fail:
    log_str("[p"); log_dec(port);
    if (parent) { log_str(" hub"); log_dec(devs[parent - 1].addr); log_str("."); log_dec(hub_port); }
    log_str("] enumeration failed, status "); log_dec(-r); log_str("\n");
    if (d->used) dev_remove(idx);
    d->used = 0;
    return -1;
}

// ===================================================================================================
// Hubs
// ===================================================================================================
#define HUB_PORT_POWER   8
#define HUB_PORT_RESET   4
#define C_PORT_CONNECTION 16

static void recover(int idx);

// Returns 0, or a negative R_* code if the hub did not accept a request.
static int hub_init(int idx, int ep, int interval) {
    usb_dev_t *h = &devs[idx];
    int r = req(h, 0xA0, 6, 0x2900, 0, buf, 9), e;
    if (r < 7) { log_dev(h); log_str("hub descriptor failed\n"); return r < 0 ? r : -R_PID; }
    h->hub_ports = buf[2];
    int pwr_ms  = buf[5] * 2 + 20;                       // bPwrOn2PwrGood, plus margin
    int ganged  = (buf[3] & 3) == 0;                      // wHubCharacteristics: one switch for all ports
    uint8_t fixed = r >= 8 ? buf[7] : 0;                  // DeviceRemovable: bit p = built-in device on port p
    log_dev(h); log_str("hub, "); log_dec(h->hub_ports); log_str(ganged ? " ports, ganged power\n" : " ports\n");

    // Port power, staggered to spread the inrush. Each port's device charges its capacitors the moment its
    // power switch closes, and the board's USB VBUS is the main 5V rail with no current limiting: the
    // aluminium Apple keyboard browned the board out on a weak supply. So power the built-in device (on an
    // Apple keyboard, the keyboard itself) alone first, then each external socket alone, waiting each
    // port's power-good time in between. A ganged hub switches everything at once, so no stagger,
    // but every port still needs its own request to leave the Powered-off state (USB 2.0, 11.11).
    if (ganged) {
        for (int p = 1; p <= h->hub_ports; p++)
            if ((e = req(h, 0x23, 3, HUB_PORT_POWER, p, 0, 0)) < 0) return e;
        delay_ms(pwr_ms);
    } else {
        for (int pass = 0; pass < 2; pass++)
            for (int p = 1; p <= h->hub_ports; p++) {
                int builtin = p < 8 && ((fixed >> p) & 1);
                if (builtin != (pass == 0)) continue;
                if ((e = req(h, 0x23, 3, HUB_PORT_POWER, p, 0, 0)) < 0) return e;
                delay_ms(pwr_ms);
            }
    }
    // the status endpoint can be as slow as 255 ms (Apple's older hub); poll it faster than that
    ep_add(idx, ep, EP_HUB, interval > 32 ? 32 : interval);
    return 0;
}

static int hub_port_status(usb_dev_t *h, int p, uint16_t *status, uint16_t *change) {
    uint8_t s[4];
    if (req(h, 0xA3, 0, 0, p, s, 4) < 4) return -1;
    *status = s[0] | s[1] << 8;
    *change = s[2] | s[3] << 8;
    return 0;
}

static void port_retry(usb_dev_t *h, int p, uint32_t ms) {
    h->retry_mask |= 1 << p;
    h->retry_at[p] = now_us() + ms * 1000u;
}

// 2, 4, 8, 16, then 30 s: enumerating blocks the other devices, so a device that never works must not do it often.
static uint32_t backoff_ms(usb_dev_t *h, int p) {
    uint32_t n = h->retry_n[p];
    if (n < 4) h->retry_n[p]++;
    return n < 4 ? 2000u << n : 30000u;
}

// A port request failed. A hub can stop accepting requests while its status endpoint still answers (seen on the
// 2109:2815 switch), so after five in a row start the hub itself over. Returns 1 if it did: the hub's entry is gone.
static int hub_ctl_failed(int idx, int p) {
    usb_dev_t *h = &devs[idx];
    log_dev(h); log_str("port "); log_dec(p); log_str(" request failed\n");
    if (++h->ctl_fail < 5) return 0;
    recover(idx);
    return 1;
}

// Reset port p and enumerate what is on it. Returns 1 when done (or nothing is there), 0 if the device
// failed every try, -1 if the hub did not accept a request.
static int hub_port_setup(int idx, int p, int max_tries) {
    usb_dev_t *h = &devs[idx];
    uint16_t st, ch;
    for (int tries = 0; tries < max_tries; tries++) {
        if (tries) { log_dev(h); log_str("port "); log_dec(p); log_str(" retry\n"); delay_ms(100); }
        if (req(h, 0x23, 3, HUB_PORT_RESET, p, 0, 0) < 0) return -1;
        uint32_t t0 = now_us();
        do {
            delay_ms(10);
            if (hub_port_status(h, p, &st, &ch) < 0) return -1;
        } while (!(ch & 0x10) && now_us() - t0 < 500000u);                  // wait for C_PORT_RESET
        req(h, 0x23, 1, C_PORT_CONNECTION + 4, p, 0, 0);
        if (!(st & 1)) return 1;                                            // unplugged meanwhile
        if (!(st & 2)) { log_dev(h); log_str("port "); log_dec(p); log_str(" did not enable\n"); continue; }
        delay_ms(10);                                                       // reset recovery
        int ls = (st >> 9) & 1;
        if (enumerate(h->port, idx + 1, p, ls, ls) >= 0) return 1;
    }
    return 0;
}

static void hub_port_try(int idx, int p, int max_tries) {
    usb_dev_t *h = &devs[idx];
    int r = hub_port_setup(idx, p, max_tries);
    if (r < 0) {
        if (!hub_ctl_failed(idx, p)) port_retry(h, p, 100);
        return;
    }
    h->ctl_fail = 0;
    if (r == 0) port_retry(h, p, backoff_ms(h, p));
}

static void remove_child(int idx, int p) {
    for (int i = 0; i < MAX_DEVS; i++)
        if (devs[i].used && devs[i].parent == idx + 1 && devs[i].hub_port == p) dev_remove(i);
}

// Ports due for another try (see port_retry).
static void hub_retries(int idx) {
    usb_dev_t *h = &devs[idx];
    for (int p = 1; p < 8 && h->used; p++) {
        uint16_t st, ch;
        if (!(h->retry_mask & (1 << p)) || (int32_t)(now_us() - h->retry_at[p]) < 0) continue;
        h->retry_mask &= ~(1 << p);
        if (hub_port_status(h, p, &st, &ch) < 0) {
            if (!hub_ctl_failed(idx, p)) port_retry(h, p, 100);
            continue;
        }
        remove_child(idx, p);
        if (st & 1) hub_port_try(idx, p, 1);
    }
}

static void hub_port_changed(int idx, int p) {
    usb_dev_t *h = &devs[idx];
    uint16_t st, ch;
    if (hub_port_status(h, p, &st, &ch) < 0) { hub_ctl_failed(idx, p); return; }   // the hub reports the change again
    h->ctl_fail = 0;
    log_dev(h); log_str("port "); log_dec(p); log_str(" status "); log_hex(st, 4);
    log_str(" change "); log_hex(ch, 4); log_str("\n");
    for (int b = 0; b < 5; b++)                                             // acknowledge every change bit
        if (ch & (1 << b)) req(h, 0x23, 1, C_PORT_CONNECTION + b, p, 0, 0);
    // Act on a connection change, and also on the hub DISABLING a port that still has a device on it (port
    // enable change, connected but not enabled): hubs do that on babble, and the device then stays dead
    // until replugged unless the port is reset. Seen on 2026-12-22 with an Apple keyboard behind a 7-port hub.
    int disabled = (ch & 2) && (st & 1) && !(st & 2);
    if (!(ch & 1) && !disabled) return;

    remove_child(idx, p);                                                   // whatever was there is gone
    h->retry_mask &= ~(1 << p);
    h->retry_n[p] = 0;
    if (!(st & 1)) return;

    delay_ms(100);                                                          // attach debounce
    // A device behind a hub that fails to enumerate gets the port reset and another go, up to three in a row,
    // then more at growing intervals (root ports retry every 2 s on their own).
    hub_port_try(idx, p, 3);
}

// ===================================================================================================
// Interrupt endpoint polling
// ===================================================================================================
static void poll_ep(int i) {
    ep_t *e = &eps[i];
    usb_dev_t *d = &devs[e->dev];
    uint32_t r = sie_xfer(d, PID_IN, e->ep, e->toggle, 0, 0);
    int st = r & 15, n = (r >> 8) & 0x7F;
    uint8_t rx[8] = {0};

    // Log a change between healthy (DATA / NAK) and failing, once each way, so a device that stops
    // answering behind a hub shows up in the log without flooding it.
    int bad = st != R_DATA && st != R_NAK;
    if (bad && e->last_err != st) {
        log_dev(d); log_str("EP"); log_dec(e->ep); log_str(" poll failed, status "); log_dec(st); log_str("\n");
        e->last_err = st;
    } else if (!bad && e->last_err) {
        log_dev(d); log_str("EP"); log_dec(e->ep); log_str(" answering again\n");
        e->last_err = 0;
    }
    // Failing for a second: start the device over. (An unplugged one never gets this far: the root port or its
    // hub reports it gone much sooner.)
    if (!bad) {
        e->fail_n = 0;
        if (d->parent) devs[d->parent - 1].retry_n[d->hub_port & 7] = 0;
    } else {
        if (!e->fail_n) e->fail_us = now_us();
        if (e->fail_n < 255) e->fail_n++;
        if (e->fail_n >= 4 && now_us() - e->fail_us > 1000000u) { recover(e->dev); return; }
    }
    if (st == R_STALL) {                                                    // CLEAR_FEATURE(ENDPOINT_HALT)
        req(d, 0x02, 1, 0, 0x80 | e->ep, 0, 0);
        e->toggle = 0;
        return;
    }
    if (st != R_DATA) return;
    if (((r >> 16) & 0xFF) != (e->toggle ? PID_DATA1 : PID_DATA0)) return;  // a retransmission: drop it
    e->toggle ^= 1;
    sie_read(d->port, rx, n < 8 ? n : 8);

    switch (e->kind) {
    case EP_KBD:
        // Boot reports are exactly 8 bytes. Shorter ones are other collections sharing the endpoint
        // (the Keychron's consumer/system keys); ErrorRollOver (0x01 in every slot) is not a key state.
        if (n != 8 || rx[2] == 0x01) return;
        log_str("k"); log_dec(d->addr); log_str(" "); log_hex(rx[0], 2); log_str(" "); log_hex(rx[2], 2); log_str("\n");
        memcpy(e->report, rx, 8);
        kbd_update();
        break;
    case EP_MOUSE:
        if (n >= 3) {
            // logged too: in a DEBUG_USB_ILA build, wiggling a mouse is how a log capture gets filled
            log_str("m"); log_dec(d->addr); log_str(" "); log_hex(rx[0], 2); log_str(" "); log_hex(rx[1], 2);
            log_str(" "); log_hex(rx[2], 2); log_str("\n");
            mouse_out(rx[0], rx[1], rx[2]);
        }
        break;
    case EP_HUB:
        for (int p = 1; p <= d->hub_ports && p < 8 && d->used; p++)         // the hub itself may be started over
            if (rx[0] & (1 << p)) hub_port_changed(e->dev, p);
        break;
    }
}

// ===================================================================================================
// Root ports
// ===================================================================================================
enum { P_EMPTY, P_DEBOUNCE, P_RESET, P_RECOVER, P_RUN, P_FAILED };
static struct { uint8_t state, fs; uint32_t t0; } ports[NUM_PORTS];

static void root_teardown(int p) {
    for (int i = 0; i < MAX_DEVS; i++)
        if (devs[i].used && devs[i].port == p && !devs[i].parent) dev_remove(i);
}

// Start a device over from a reset: its hub port if it is behind a hub, otherwise the root port.
static void recover(int idx) {
    usb_dev_t *d = &devs[idx];
    int p = d->port, hp = d->hub_port;
    log_dev(d); log_str("not answering, starting over\n");
    if (d->parent) {
        usb_dev_t *h = &devs[d->parent - 1];
        dev_remove(idx);
        port_retry(h, hp, h->retry_n[hp & 7] ? backoff_ms(h, hp) : 0);
        if (!h->retry_n[hp & 7]) h->retry_n[hp & 7] = 1;
    } else {
        root_teardown(p);
        ports[p].state = P_FAILED;
        ports[p].t0 = now_us() - 2000001u;                                  // reset it on the next pass
    }
}

static void root_poll(int p) {
    uint32_t st = SIE_STATUS(p), t = now_us() - ports[p].t0;
    int attached = st & STAT_ATTACHED;

    switch (ports[p].state) {
    case P_EMPTY:
        if (attached) { ports[p].state = P_DEBOUNCE; ports[p].t0 = now_us(); }
        break;
    case P_DEBOUNCE:                                                        // 100 ms of steady attach
        if (!attached) ports[p].state = P_EMPTY;
        else if (t > 100000u) {
            ports[p].fs = (st & STAT_ATTACHED_FS) != 0;
            SIE_CTRL(p) = CTRL_BUS_RESET | (ports[p].fs ? 0 : CTRL_PORT_LS);
            ports[p].state = P_RESET; ports[p].t0 = now_us();
        }
        break;
    case P_RESET:                                                           // root ports reset for 50 ms
        if (t > 50000u) {
            SIE_CTRL(p) = CTRL_SOF_EN | (ports[p].fs ? 0 : CTRL_PORT_LS);
            ports[p].state = P_RECOVER; ports[p].t0 = now_us();
        }
        break;
    case P_RECOVER:
        if (t > 20000u) {
            log_str("[p"); log_dec(p); log_str("] attached, "); log_str(ports[p].fs ? "full" : "low");
            log_str(" speed\n");
            ports[p].state = enumerate(p, 0, 0, !ports[p].fs, 0) >= 0 ? P_RUN : P_FAILED;
            ports[p].t0 = now_us();
        }
        break;
    case P_RUN:
    case P_FAILED:
        if (!attached) {
            log_str("[p"); log_dec(p); log_str("] detached\n");
            root_teardown(p);
            SIE_CTRL(p) = 0;
            ports[p].state = P_EMPTY;
        } else if (ports[p].state == P_FAILED && t > 2000000u) {           // retry every 2 s
            root_teardown(p);
            ports[p].state = P_DEBOUNCE; ports[p].t0 = now_us() - 100000u;
        }
        break;
    }
}

void usb_host_init(void) {
    memset(devs, 0, sizeof devs);
    memset(eps, 0, sizeof eps);
    memset(ports, 0, sizeof ports);
    for (int p = 0; p < NUM_PORTS; p++) SIE_CTRL(p) = 0;
}

void usb_host_poll(void) {
    for (int p = 0; p < NUM_PORTS; p++) root_poll(p);
    for (int i = 0; i < MAX_DEVS; i++)
        if (devs[i].used && devs[i].retry_mask) hub_retries(i);
    for (int i = 0; i < MAX_EPS; i++) {
        if (!eps[i].used) continue;
        if (now_us() - eps[i].last_us < eps[i].interval_ms * 1000u) continue;
        eps[i].last_us = now_us();
        poll_ep(i);
    }
}
