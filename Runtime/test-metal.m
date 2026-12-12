// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <pixman.h>
#include "MetalSnapshot.h"

static void check(id<MTLDevice> device, MTLPixelFormat format, bool blueFirst)
{
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:format width:4 height:3 mipmapped:NO];
    descriptor.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
    assert(texture);
    uint32_t source[12] = {0};
    source[5] = blueFirst ? 0xffff0000 : 0xff0000ff;
    source[6] = 0xff00ff00;
    source[9] = blueFirst ? 0xff0000ff : 0xffff0000;
    source[10] = 0xffffffff;
    [texture replaceRegion:MTLRegionMake2D(0, 0, 4, 3) mipmapLevel:0
                 withBytes:source bytesPerRow:16];

    assert(!wb_metal_snapshot(texture, 0, 0, 0, 1));
    assert(!wb_metal_snapshot(texture, UINT32_MAX, 0, 2, 2));
    assert(!wb_metal_snapshot(texture, 0, 1, 4, 3));
    assert(!wb_metal_snapshot(texture, 1, 0, UINT32_MAX, 1));
    pixman_image_t *image = wb_metal_snapshot(texture, 1, 1, 2, 2);
    [texture release];
    assert(image && pixman_image_get_width(image) == 2 && pixman_image_get_height(image) == 2);

    // QMP's PPM writer also converts the result via pixman.
    uint32_t output[4] = {0};
    pixman_image_t *rgb = pixman_image_create_bits(PIXMAN_a8r8g8b8, 2, 2, output, 8);
    assert(rgb);
    pixman_image_composite32(PIXMAN_OP_SRC, image, NULL, rgb, 0, 0, 0, 0, 0, 0, 2, 2);
    assert(output[0] == 0xffff0000 && output[1] == 0xff00ff00);
    assert(output[2] == 0xff0000ff && output[3] == 0xffffffff);
    pixman_image_unref(rgb);
    pixman_image_unref(image);
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        assert(device);
        check(device, MTLPixelFormatBGRA8Unorm, true);
        check(device, MTLPixelFormatRGBA8Unorm, false);
        check(device, MTLPixelFormatBGRA8Unorm_sRGB, true);
        check(device, MTLPixelFormatRGBA8Unorm_sRGB, false);
        assert(!wb_metal_snapshot(NULL, 0, 0, 1, 1));
        [device release];
        puts("Metal snapshot, bounds, lifetime and four pixel formats OK");
    }
    return 0;
}
