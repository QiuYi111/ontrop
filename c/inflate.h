#ifndef ONTROP_INFLATE_H
#define ONTROP_INFLATE_H

#include <stddef.h>
#include <stdint.h>

int ontrop_inflate(const uint8_t *src, size_t src_len,
                   uint8_t *dst, size_t dst_cap, size_t *out_len);

#endif
