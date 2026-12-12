#ifndef WINBRIDGE_COCOA_SNAPSHOT_H
#define WINBRIDGE_COCOA_SNAPSHOT_H

#include <CoreGraphics/CoreGraphics.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static void wb_cocoa_release_snapshot(void *owner, const void *bytes, size_t size)
{
    (void)bytes;
    (void)size;
    free(owner);
}

/* Core Animation can consume a CGImage on another thread after QEMU has
 * replaced its surface. Copy while the caller holds the QEMU lock. The
 * provider owns only packed pixels, including on the last row of RAMFB. */
static CGDataProviderRef wb_cocoa_copy_provider(const void *pixels,
                                                 size_t row_bytes,
                                                 size_t rows, size_t stride)
{
    if (!pixels || !row_bytes || !rows || row_bytes > stride || rows > SIZE_MAX / stride) {
        return NULL;
    }
    size_t size = rows * row_bytes;
    uint8_t *copy = malloc(size);
    if (!copy) {
        return NULL;
    }
    if (stride == row_bytes) {
        memcpy(copy, pixels, size);
    } else {
        const uint8_t *src = pixels;
        for (size_t row = 0; row < rows; row++) {
            memcpy(copy + row * row_bytes, src + row * stride, row_bytes);
        }
    }
    CGDataProviderRef provider = CGDataProviderCreateWithData(
        copy, copy, size, wb_cocoa_release_snapshot);
    if (!provider) {
        free(copy);
    }
    return provider;
}

#endif
