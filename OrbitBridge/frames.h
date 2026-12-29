// Checksums of network frames. Kept apart from macOS so that it can be tested anywhere.
//
// Copyright © 2026 Orbit.

#ifndef ORBIT_FRAMES_H
#define ORBIT_FRAMES_H

#include <stddef.h>
#include <stdint.h>

static inline uint32_t orbit_sum(const uint8_t *p, size_t n, uint32_t sum)
{
    for (; n > 1; p += 2, n -= 2) sum += (uint32_t)p[0] << 8 | p[1];
    if (n) sum += (uint32_t)p[0] << 8;
    return sum;
}

static inline uint16_t orbit_fold(uint32_t sum)
{
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)~sum;
}

/// What this Mac sends to its own guests can arrive with the checksum left for a network card to
/// fill in. A guest would throw such a frame away, so it is filled in here. Frames it doesn't
/// understand, and pieces of split packets, are left as they are.
static inline void orbit_finish_checksums(uint8_t *f, size_t n)
{
    if (n < 14) return;
    size_t at = 12;
    uint16_t type = (uint16_t)(f[at] << 8 | f[at + 1]);
    if (type == 0x8100 && n >= 18) { at += 4; type = (uint16_t)(f[at] << 8 | f[at + 1]); }
    uint8_t *ip = f + at + 2;
    size_t left = n - at - 2;
    uint8_t protocol;
    uint8_t *body;
    size_t length;
    uint32_t sum;

    if (type == 0x0800) {
        if (left < 20 || ip[0] >> 4 != 4) return;
        size_t header = (size_t)(ip[0] & 15) * 4, total = (size_t)(ip[2] << 8 | ip[3]);
        if (header < 20 || total < header || total > left) return;
        ip[10] = ip[11] = 0;
        uint16_t sumHeader = orbit_fold(orbit_sum(ip, header, 0));
        ip[10] = (uint8_t)(sumHeader >> 8); ip[11] = (uint8_t)sumHeader;
        if ((ip[6] & 0x3f) | ip[7]) return;   // a piece of a split packet
        protocol = ip[9]; body = ip + header; length = total - header;
        sum = orbit_sum(ip + 12, 8, 0);
    } else if (type == 0x86dd) {
        if (left < 40 || ip[0] >> 4 != 6) return;
        length = (size_t)(ip[4] << 8 | ip[5]);
        if (length > left - 40) return;
        protocol = ip[6]; body = ip + 40;
        sum = orbit_sum(ip + 8, 32, 0);
    } else {
        return;
    }

    size_t field;
    if (protocol == 6 && length >= 20) field = 16;
    else if (protocol == 17 && length >= 8) field = 6;
    else return;
    // UDP over IPv4 may say "no checksum"
    if (protocol == 17 && type == 0x0800 && !body[6] && !body[7]) return;
    body[field] = body[field + 1] = 0;
    uint16_t result = orbit_fold(orbit_sum(body, length, sum + protocol + (uint32_t)length));
    if (protocol == 17 && result == 0) result = 0xffff;
    body[field] = (uint8_t)(result >> 8); body[field + 1] = (uint8_t)result;
}

/// "en0", "bridge0": letters, then digits. Nothing else reaches macOS.
static inline int orbit_is_interface_name(const char *name)
{
    size_t i = 0;
    while (name[i] >= 'a' && name[i] <= 'z') i++;
    if (i == 0) return 0;
    size_t letters = i;
    while (name[i] >= '0' && name[i] <= '9') i++;
    return i > letters && i < 16 && name[i] == 0;
}

#endif
