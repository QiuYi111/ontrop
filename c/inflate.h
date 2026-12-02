#ifndef ONTROP_INFLATE_H
#define ONTROP_INFLATE_H

#include <stddef.h>
#include <stdint.h>

/*
 * Decompress RFC 1951 raw DEFLATE stream `src[0..src_len)` into
 * `dst[0..dst_cap)`. On success returns 0 and sets `*out_len`.
 * Returns non-zero on corrupt input or insufficient capacity.
 */
int ontrop_inflate(const uint8_t *src, size_t src_len,
                   uint8_t *dst, size_t dst_cap, size_t *out_len);

#endif
