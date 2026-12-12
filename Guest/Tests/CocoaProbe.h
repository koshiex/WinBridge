/* Diagnostic build only. Read a single row from this VM, never another window.
 * No image bytes are recorded. Only the test pattern generates a frame log line. */
static bool wb_probe_enabled(void)
{
    const char *flag = getenv("WINBRIDGE_FRAME_PROBE");
    return flag && strcmp(flag, "1") == 0;
}

static void wb_log_frame(const char *source, double time, int code)
{
    if (code >= 0) {
        fprintf(stderr, "WBFRAMEv1 %s %.9f %d\n", source, time, code);
    }
}

static void wb_draw_probe(DisplaySurface *current)
{
    if (!wb_probe_enabled()) {
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fprintf(stderr, "WBFRAMEv1 mode cocoa-draw\n"); });
    int h = surface_height(current);
    int w = surface_width(current);
    int stride = surface_stride(current);
    int red;
    switch (surface_format(current)) {
    case PIXMAN_a8r8g8b8:
    case PIXMAN_x8r8g8b8:
        red = 2;
        break;
    case PIXMAN_a8b8g8r8:
    case PIXMAN_x8b8g8r8:
        red = 0;
        break;
    default:
        return;
    }
    if (h < 144 || w < 320 || stride < 0 || (size_t)stride < (size_t)w * 4) {
        return;
    }
    const uint8_t *data = surface_data(current);
    const uint8_t *row = data + (h / 2 - 24) * (size_t)stride;
    wb_log_frame("cocoa-draw", CACurrentMediaTime(), wb_frame_id(row, w, red));
}

#ifdef USE_METAL
static void wb_metal_probe(id<CAMetalDrawable> drawable, id<MTLBlitCommandEncoder> blit)
{
    if (!wb_probe_enabled()) {
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fprintf(stderr, "WBFRAMEv1 mode metal-present\n"); });

    id<MTLTexture> texture = drawable.texture;
    NSUInteger width = texture.width;
    NSUInteger height = texture.height;
    if (width < 320 || height < 144 || texture.framebufferOnly) {
        return;
    }
    int red;
    switch (texture.pixelFormat) {
    case MTLPixelFormatBGRA8Unorm:
    case MTLPixelFormatBGRA8Unorm_sRGB:
        red = 2;
        break;
    case MTLPixelFormatRGBA8Unorm:
    case MTLPixelFormatRGBA8Unorm_sRGB:
        red = 0;
        break;
    default: {
        static dispatch_once_t unsupported;
        dispatch_once(&unsupported, ^{ fprintf(stderr, "WBFRAMEv1 mode unsupported-metal-format\n"); });
        return;
    }
    }

    // Reuse the existing blit pass. No waitUntilCompleted or synchronous GPU readback.
    NSUInteger stride = (4 * width + 255) & ~(NSUInteger)255;
    id<MTLBuffer> sample = [texture.device newBufferWithLength:stride options:MTLResourceStorageModeShared];
    if (!sample) {
        return;
    }
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, height / 2 - 24, 0)
               sourceSize:MTLSizeMake(width, 1, 1)
                 toBuffer:sample destinationOffset:0
   destinationBytesPerRow:stride destinationBytesPerImage:stride];
    [drawable addPresentedHandler:^(id<MTLDrawable> presented) {
        double time = presented.presentedTime;
        if (time > 0) {
            wb_log_frame("metal-present", time, wb_frame_id([sample contents], width, red));
        }
    }];
    [sample release];
}
#endif

#ifdef CONFIG_EGL
static void wb_egl_probe(void)
{
    if (wb_probe_enabled()) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ fprintf(stderr, "WBFRAMEv1 mode egl-unmeasured\n"); });
    }
}
#endif
