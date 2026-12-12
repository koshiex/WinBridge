// SPDX-License-Identifier: MIT
#ifndef WINBRIDGE_METAL_SNAPSHOT_H
#define WINBRIDGE_METAL_SNAPSHOT_H

#include <pixman.h>

pixman_image_t *wb_metal_snapshot(void *handle, uint32_t x, uint32_t y,
                                  uint32_t width, uint32_t height);

#ifdef __OBJC__
#import <Metal/Metal.h>

static void wb_metal_free_buffer(pixman_image_t *image, void *opaque)
{
    (void)image;
    [(id<MTLBuffer>)opaque release];
}

// Called only for a requested screendump. QEMU owns the scanout texture under
// the BQL. Copy its visible rectangle to independent storage before yielding.
// Never dispatch_sync to Cocoa's main queue, which can be waiting for the BQL.
pixman_image_t *wb_metal_snapshot(void *handle, uint32_t x, uint32_t y,
                                  uint32_t width, uint32_t height)
{
    @autoreleasepool {
        id<MTLTexture> texture = (id<MTLTexture>)handle;
        if (!texture || texture.framebufferOnly || texture.sampleCount != 1 ||
            texture.textureType != MTLTextureType2D ||
            texture.storageMode == MTLStorageModeMemoryless ||
            !width || !height || width > 16384 || height > 16384 ||
            width > texture.width || height > texture.height ||
            x > texture.width - width || y > texture.height - height) {
            return NULL;
        }

        pixman_format_code_t format;
        switch (texture.pixelFormat) {
        case MTLPixelFormatBGRA8Unorm:
        case MTLPixelFormatBGRA8Unorm_sRGB:
            format = PIXMAN_x8r8g8b8;
            break;
        case MTLPixelFormatRGBA8Unorm:
        case MTLPixelFormatRGBA8Unorm_sRGB:
            format = PIXMAN_x8b8g8r8;
            break;
        default:
            return NULL;
        }

        NSUInteger stride = (width * 4 + 255) & ~(NSUInteger)255;
        NSUInteger length = stride * height;
        id<MTLDevice> device = texture.device;
        if (length > device.maxBufferLength) {
            return NULL;
        }
        id<MTLBuffer> buffer = [device newBufferWithLength:length
                                                   options:MTLResourceStorageModeShared];
        if (!buffer) {
            return NULL;
        }
        id<MTLCommandQueue> queue = [[device newCommandQueue] autorelease];
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLBlitCommandEncoder> copy = [command blitCommandEncoder];
        if (!copy) {
            [buffer release];
            return NULL;
        }
        [copy copyFromTexture:texture sourceSlice:0 sourceLevel:0
                 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(width, height, 1)
                     toBuffer:buffer destinationOffset:0 destinationBytesPerRow:stride
      destinationBytesPerImage:length];
        [copy endEncoding];
        [command commit];
        [command waitUntilCompleted];
        pixman_image_t *image = NULL;
        if (command.status == MTLCommandBufferStatusCompleted) {
            image = pixman_image_create_bits(format, width, height, buffer.contents, (int)stride);
        }
        if (image) {
            pixman_image_set_destroy_function(image, wb_metal_free_buffer, buffer);
        } else {
            [buffer release];
        }
        return image;
    }
}
#endif
#endif
