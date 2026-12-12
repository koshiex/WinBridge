/* Read back the provider only after the source has changed, like a deferred
 * Core Animation draw. A RAM framebuffer may omit the final row's padding. */
#include <CoreGraphics/CoreGraphics.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "CocoaSnapshot.h"

static int check_snapshot(size_t stride)
{
    const uint8_t expected[] = {0, 1, 2, 3, 4, 5, 6, 7};
    uint8_t *source = malloc(stride + 4);
    memcpy(source, expected, 4);
    memcpy(source + stride, expected + 4, 4);
    CGDataProviderRef provider = wb_cocoa_copy_provider(source, 4, 2, stride);
    if (!provider) {
        free(source);
        return 1;
    }
    memset(source, 0xff, stride + 4);
    CFDataRef pixels = CGDataProviderCopyData(provider);
    CGDataProviderRelease(provider);
    free(source);
    if (!pixels) {
        return 1;
    }
    int failed = CFDataGetLength(pixels) != sizeof(expected) ||
                 memcmp(CFDataGetBytePtr(pixels), expected, sizeof(expected));
    CFRelease(pixels);
    return failed;
}

int main(void)
{
    uint8_t byte = 0;
    if (check_snapshot(4) || check_snapshot(8)) {
        fputs("Deferred image data changed with the source buffer\n", stderr);
        return 1;
    }
    if (wb_cocoa_copy_provider(NULL, 1, 1, 1) ||
        wb_cocoa_copy_provider(&byte, 1, 0, 1) ||
        wb_cocoa_copy_provider(&byte, 0, 1, 1) ||
        wb_cocoa_copy_provider(&byte, 4, 1, 1) ||
        wb_cocoa_copy_provider(&byte, 1, 2, SIZE_MAX)) {
        fputs("Invalid framebuffer geometry accepted\n", stderr);
        return 1;
    }
    return 0;
}
