#include "inflate.h"
#include <string.h>

/*
 * Minimal, zero-dependency RFC 1951 raw DEFLATE decompressor.
 * Supports stored blocks (BTYPE=0), fixed Huffman (BTYPE=1),
 * and dynamic Huffman (BTYPE=2).
 */

#define MAX_BITS 15
#define MAX_LCODES 286
#define MAX_DCODES 30
#define MAX_CLCODES 19

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t pos;
    uint32_t bitbuf;
    int bitcnt;
    uint8_t *dst;
    size_t dst_cap;
    size_t dst_len;
} inflate_state;

typedef struct {
    int16_t count[MAX_BITS + 1];
    int16_t symbol[MAX_LCODES];
} huff_table;

static int need_bits(inflate_state *s, int n) {
    while (s->bitcnt < n) {
        if (s->pos >= s->src_len) return -1;
        s->bitbuf |= (uint32_t)s->src[s->pos++] << s->bitcnt;
        s->bitcnt += 8;
    }
    return 0;
}

static int read_bits(inflate_state *s, int n, uint32_t *out) {
    if (n == 0) { *out = 0; return 0; }
    if (need_bits(s, n) != 0) return -1;
    *out = s->bitbuf & ((1u << n) - 1u);
    s->bitbuf >>= n;
    s->bitcnt -= n;
    return 0;
}

static void align_byte(inflate_state *s) {
    s->bitbuf = 0;
    s->bitcnt = 0;
}

static int build_table(huff_table *t, const uint8_t *lengths, int num_syms) {
    int16_t offs[MAX_BITS + 1];
    int left;

    memset(t->count, 0, sizeof(t->count));
    for (int i = 0; i < num_syms; i++) {
        if (lengths[i] > MAX_BITS) return -1;
        t->count[lengths[i]]++;
    }
    if (t->count[0] == num_syms) return 0;

    left = 1;
    for (int len = 1; len <= MAX_BITS; len++) {
        left <<= 1;
        left -= t->count[len];
        if (left < 0) return -1;
    }

    offs[1] = 0;
    for (int len = 1; len < MAX_BITS; len++) {
        offs[len + 1] = offs[len] + t->count[len];
    }

    for (int sym = 0; sym < num_syms; sym++) {
        int len = lengths[sym];
        if (len != 0) {
            t->symbol[offs[len]++] = (int16_t)sym;
        }
    }
    return 0;
}

static int decode_sym(inflate_state *s, const huff_table *t, int *out_sym) {
    int code = 0;
    int first = 0;
    int index = 0;
    for (int len = 1; len <= MAX_BITS; len++) {
        uint32_t b;
        if (read_bits(s, 1, &b) != 0) return -1;
        code |= (int)b;
        int cnt = t->count[len];
        if (code - cnt < first) {
            *out_sym = t->symbol[index + (code - first)];
            return 0;
        }
        index += cnt;
        first += cnt;
        first <<= 1;
        code <<= 1;
    }
    return -1;
}

static int inflate_stored(inflate_state *s) {
    uint8_t hdr[4];
    align_byte(s);
    if (s->pos + 4 > s->src_len) return -1;
    memcpy(hdr, s->src + s->pos, 4);
    s->pos += 4;
    uint16_t len = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
    uint16_t nlen = (uint16_t)hdr[2] | ((uint16_t)hdr[3] << 8);
    if ((uint16_t)(len ^ 0xffffu) != nlen) return -1;
    if (s->pos + len > s->src_len) return -1;
    if (s->dst_len + len > s->dst_cap) return -1;
    memcpy(s->dst + s->dst_len, s->src + s->pos, len);
    s->pos += len;
    s->dst_len += len;
    return 0;
}

static int inflate_codes(inflate_state *s, const huff_table *lencode, const huff_table *distcode) {
    static const uint16_t lens[29] = {
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    };
    static const uint8_t lext[29] = {
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    };
    static const uint16_t dists[30] = {
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
    };
    static const uint8_t dext[30] = {
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    };

    for (;;) {
        int sym;
        if (decode_sym(s, lencode, &sym) != 0) return -1;
        if (sym < 256) {
            if (s->dst_len >= s->dst_cap) return -1;
            s->dst[s->dst_len++] = (uint8_t)sym;
        } else if (sym == 256) {
            return 0;
        } else {
            sym -= 257;
            if (sym >= 29) return -1;
            uint32_t extra = 0;
            if (read_bits(s, lext[sym], &extra) != 0) return -1;
            size_t len = (size_t)lens[sym] + extra;

            int dsym;
            if (decode_sym(s, distcode, &dsym) != 0) return -1;
            if (dsym >= 30) return -1;
            if (read_bits(s, dext[dsym], &extra) != 0) return -1;
            size_t dist = (size_t)dists[dsym] + extra;

            if (dist == 0 || dist > s->dst_len) return -1;
            if (s->dst_len + len > s->dst_cap) return -1;
            for (size_t i = 0; i < len; i++) {
                s->dst[s->dst_len] = s->dst[s->dst_len - dist];
                s->dst_len++;
            }
        }
    }
}

static int inflate_fixed(inflate_state *s) {
    uint8_t lengths[288];
    huff_table lencode, distcode;
    int i;
    for (i = 0; i < 144; i++) lengths[i] = 8;
    for (; i < 256; i++) lengths[i] = 9;
    for (; i < 280; i++) lengths[i] = 7;
    for (; i < 288; i++) lengths[i] = 8;
    if (build_table(&lencode, lengths, 288) != 0) return -1;

    for (i = 0; i < 30; i++) lengths[i] = 5;
    if (build_table(&distcode, lengths, 30) != 0) return -1;

    return inflate_codes(s, &lencode, &distcode);
}

static int inflate_dynamic(inflate_state *s) {
    static const uint8_t order[MAX_CLCODES] = {
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
    };
    uint32_t nlen, ndist, ncode;
    if (read_bits(s, 5, &nlen) != 0) return -1;
    if (read_bits(s, 5, &ndist) != 0) return -1;
    if (read_bits(s, 4, &ncode) != 0) return -1;
    nlen += 257;
    ndist += 1;
    ncode += 4;
    if (nlen > MAX_LCODES || ndist > MAX_DCODES) return -1;

    uint8_t lengths[MAX_LCODES + MAX_DCODES];
    memset(lengths, 0, sizeof(lengths));
    for (uint32_t i = 0; i < ncode; i++) {
        uint32_t v;
        if (read_bits(s, 3, &v) != 0) return -1;
        lengths[order[i]] = (uint8_t)v;
    }

    huff_table clcode;
    if (build_table(&clcode, lengths, MAX_CLCODES) != 0) return -1;

    uint32_t idx = 0;
    uint32_t total = nlen + ndist;
    while (idx < total) {
        int sym;
        if (decode_sym(s, &clcode, &sym) != 0) return -1;
        if (sym < 16) {
            lengths[idx++] = (uint8_t)sym;
        } else {
            uint8_t val = 0;
            uint32_t rep = 0;
            if (sym == 16) {
                if (idx == 0) return -1;
                val = lengths[idx - 1];
                if (read_bits(s, 2, &rep) != 0) return -1;
                rep += 3;
            } else if (sym == 17) {
                if (read_bits(s, 3, &rep) != 0) return -1;
                rep += 3;
            } else if (sym == 18) {
                if (read_bits(s, 7, &rep) != 0) return -1;
                rep += 11;
            } else {
                return -1;
            }
            if (idx + rep > total) return -1;
            while (rep--) lengths[idx++] = val;
        }
    }

    if (lengths[256] == 0) return -1;

    huff_table lencode, distcode;
    if (build_table(&lencode, lengths, (int)nlen) != 0) return -1;
    if (build_table(&distcode, lengths + nlen, (int)ndist) != 0) return -1;

    return inflate_codes(s, &lencode, &distcode);
}

int ontrop_inflate(const uint8_t *src, size_t src_len,
                   uint8_t *dst, size_t dst_cap, size_t *out_len) {
    inflate_state s;
    memset(&s, 0, sizeof(s));
    s.src = src;
    s.src_len = src_len;
    s.dst = dst;
    s.dst_cap = dst_cap;

    uint32_t bfinal = 0;
    do {
        uint32_t btype = 0;
        if (read_bits(&s, 1, &bfinal) != 0) return -1;
        if (read_bits(&s, 2, &btype) != 0) return -1;
        int rc;
        switch (btype) {
            case 0: rc = inflate_stored(&s); break;
            case 1: rc = inflate_fixed(&s); break;
            case 2: rc = inflate_dynamic(&s); break;
            default: rc = -1; break;
        }
        if (rc != 0) return -1;
    } while (!bfinal);

    if (out_len) *out_len = s.dst_len;
    return 0;
}
