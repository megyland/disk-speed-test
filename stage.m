// HDR layer that sits under the Blood UI: one Metal quad, stepped by Blood on every display refresh.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <fcntl.h>
#include <time.h>
#include "stage.h"

extern float blood_ui_ui_scale(uint64_t host); // Below 1 on screens too small for the window.
extern uint64_t blood_ui_read_pixels(uint64_t host, uint8_t *dst, uint64_t cap);

static const char SHADER[] = {
#embed "stage.metal"
    ,
#embed "show.metal"
    , 0};

static Anim g_anim;
static Target g_target;
static StepFn g_step; // `step` in stage.blood
static NSString *g_script; // The easter egg's words, one a line.

@interface DstStage : NSView
@property uint64_t host;
@end

@implementation DstStage {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipe;
    CADisplayLink *_link;
    CFTimeInterval _last;
    id _monitor;
    // Only while the easter egg runs.
    id<MTLRenderPipelineState> _scene, _post, _word, _shard;
    id<MTLTexture> _ui, _atlas, _a, _b;
    id<MTLBuffer> _mesh;
    NSUInteger _corners;
    BOOL _settled;
    NSWindow *_over;
}

- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (NSView *)hitTest:(NSPoint)p { return nil; }

- (BOOL)start {
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    _device = MTLCreateSystemDefaultDevice();
    _queue = [_device newCommandQueue];
    NSError *err = nil;
    id<MTLLibrary> lib = [_device newLibraryWithSource:@(SHADER) options:nil error:&err];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"cover_all"];
    d.fragmentFunction = [lib newFunctionWithName:@"stage"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
    if (lib) _pipe = [_device newRenderPipelineStateWithDescriptor:d error:&err];
    if (!_pipe) { NSLog(@"diskspeed: %@", err); return NO; }

    layer.device = _device;
    layer.pixelFormat = MTLPixelFormatRGBA16Float;
    layer.wantsExtendedDynamicRangeContent = YES;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearDisplayP3);
    layer.colorspace = cs;
    CGColorSpaceRelease(cs);
    layer.opaque = YES;
    layer.contentsScale = self.window.backingScaleFactor;
    [self resize];

    _link = [self.window displayLinkWithTarget:self selector:@selector(tick:)];
    _link.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];

    __weak DstStage *me = self;
    NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp;
    _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
        DstStage *s = me;
        if (s && e.window == s.window) {
            NSPoint p = [s convertPoint:e.locationInWindow fromView:nil];
            float k = blood_ui_ui_scale(s.host);
            move_mouse(&g_anim, (float)p.x / k, (float)(s.bounds.size.height - p.y) / k);
            if (e.type == NSEventTypeLeftMouseDown) g_anim.down = 1;
            if (e.type == NSEventTypeLeftMouseUp) g_anim.down = 0;
            [s wake];
        }
        return e;
    }];
    return YES;
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    self.layer.contentsScale = self.window.backingScaleFactor;
    [self resize];
    [self wake];
}

- (void)resize {
    NSSize px = [self convertSizeToBacking:self.bounds.size];
    ((CAMetalLayer *)self.layer).drawableSize = CGSizeMake(px.width, px.height);
    float k = blood_ui_ui_scale(self.host);
    g_anim.w = (float)self.bounds.size.width / k;
    g_anim.h = (float)self.bounds.size.height / k;
}

- (void)wake {
    if (_link.paused) { _last = 0; _link.paused = NO; }
}

- (void)tick:(CADisplayLink *)link {
    float dt = _last > 0 ? (float)(link.targetTimestamp - _last) : 1.0f / 120;
    _last = link.targetTimestamp;
    g_anim.headroom = (float)self.window.screen.maximumExtendedDynamicRangeColorComponentValue;
    uint32_t busy = g_step(&g_anim, &g_target, dt);
    g_target.ripple = 0;
    g_target.show = 0;
    @autoreleasepool {
        BOOL show = g_anim.show.clock > 0 && [self openShow];
        if (!show) [self closeShow];
        id<CAMetalDrawable> drawable = [(CAMetalLayer *)self.layer nextDrawable];
        if (!drawable) return;
        id<MTLCommandBuffer> cb = show ? [self encodeShowTo:drawable.texture] : [self encodeTo:drawable.texture];
        [cb presentDrawable:drawable];
        [cb commit];
    }
    if (!busy) link.paused = YES;
}

- (id<MTLCommandBuffer>)encodeTo:(id<MTLTexture>)tex {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor new];
    rp.colorAttachments[0].texture = tex;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
    [e setRenderPipelineState:_pipe];
    [e setFragmentBytes:&g_anim length:sizeof g_anim atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    return cb;
}

// MARK: the easter egg

- (id<MTLRenderPipelineState>)pipe:(NSString *)vertex fragment:(NSString *)fragment library:(id<MTLLibrary>)lib {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:vertex];
    d.fragmentFunction = [lib newFunctionWithName:fragment];
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = MTLPixelFormatRGBA16Float;
    c.blendingEnabled = YES; // Premultiplied over; the full-window passes are opaque anyway.
    c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    NSError *err = nil;
    id<MTLRenderPipelineState> p = [_device newRenderPipelineStateWithDescriptor:d error:&err];
    if (!p) NSLog(@"diskspeed: %@", err);
    return p;
}

- (id<MTLTexture>)texture:(MTLPixelFormat)format width:(NSUInteger)w height:(NSUInteger)h mips:(BOOL)mips target:(BOOL)target {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:mips];
    d.usage = MTLTextureUsageShaderRead | (target ? MTLTextureUsageRenderTarget : 0);
    d.storageMode = target ? MTLStorageModePrivate : MTLStorageModeShared;
    return [_device newTextureWithDescriptor:d];
}

- (NSView *)textView {
    for (NSView *v in self.superview.subviews)
        if ([v isKindOfClass:NSClassFromString(@"UiMetalView")]) return v;
    return nil;
}

// Photographs the window's text, so the shaders can tear it up.
- (BOOL)grabText {
    uint64_t dims = blood_ui_read_pixels(self.host, NULL, 0);
    NSUInteger w = dims >> 32, h = dims & 0xffffffff;
    NSMutableData *px = [NSMutableData dataWithLength:w * h * 4];
    if (!w || !h || !blood_ui_read_pixels(self.host, px.mutableBytes, px.length)) return NO;
    if (_ui.width != w || _ui.height != h) _ui = [self texture:MTLPixelFormatBGRA8Unorm width:w height:h mips:NO target:NO];
    [_ui replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px.bytes bytesPerRow:w * 4];
    return YES;
}

- (void)drawAtlas {
    NSArray<NSString *> *lines = [g_script componentsSeparatedByString:@"\n"];
    size_t w = 1024, h = 160 * LINES;
    NSMutableData *px = [NSMutableData dataWithLength:w * h];
    CGColorSpaceRef gray = CGColorSpaceCreateWithName(kCGColorSpaceLinearGray);
    CGContextRef ctx = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w, gray, (CGBitmapInfo)kCGImageAlphaNone);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    for (NSUInteger i = 0; i < LINES && i < lines.count; i++) {
        // Lines wider than the atlas shrink to fit.
        BOOL loud = [lines[i] isEqualToString:lines[i].uppercaseString];
        CGFloat size = 100;
        NSSize box;
        NSDictionary *look;
        do {
            look = @{NSFontAttributeName : [NSFont systemFontOfSize:size weight:loud ? NSFontWeightBlack : NSFontWeightSemibold],
                     NSForegroundColorAttributeName : NSColor.whiteColor};
            box = [lines[i] sizeWithAttributes:look];
            size -= 4;
        } while (box.width > 940);
        [lines[i] drawAtPoint:NSMakePoint((w - box.width) / 2, h - 160.0 * (i + 1) + (160 - box.height) / 2) withAttributes:look];
    }
    [NSGraphicsContext restoreGraphicsState];
    _atlas = [self texture:MTLPixelFormatR8Unorm width:w height:h mips:YES target:NO];
    [_atlas replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px.bytes bytesPerRow:w];
    CGContextRelease(ctx);
    CGColorSpaceRelease(gray);
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e generateMipmapsForTexture:_atlas];
    [e endEncoding];
    [cb commit];
}

// A see-through window behind this one, so pieces can fall past its edges.
- (void)openOverlay {
    NSWindow *win = self.window;
    NSRect all = win.screen.frame, me = win.frame;
    NSRect at = NSIntersectionRect(all, NSMakeRect(me.origin.x - 420, all.origin.y, me.size.width + 840, NSMaxY(me) + 260 - all.origin.y));
    _over = [[NSWindow alloc] initWithContentRect:at styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    _over.releasedWhenClosed = NO;
    _over.opaque = NO;
    _over.hasShadow = NO;
    _over.backgroundColor = NSColor.clearColor;
    _over.ignoresMouseEvents = YES;
    _over.accessibilityElement = NO;
    CAMetalLayer *mine = (CAMetalLayer *)self.layer, *layer = [CAMetalLayer layer];
    layer.device = _device;
    layer.pixelFormat = mine.pixelFormat;
    layer.wantsExtendedDynamicRangeContent = YES;
    layer.colorspace = mine.colorspace;
    layer.opaque = NO;
    layer.contentsScale = mine.contentsScale;
    layer.drawableSize = CGSizeMake(at.size.width * mine.contentsScale, at.size.height * mine.contentsScale);
    _over.contentView.layer = layer;
    _over.contentView.wantsLayer = YES;
    [win addChildWindow:_over ordered:NSWindowBelow];
}

// Turns everything but the window's buttons into thin air, or back.
- (void)vanish:(BOOL)gone {
    NSWindow *win = self.window;
    if (win.opaque == !gone) return;
    win.opaque = !gone;
    win.hasShadow = !gone;
    win.movable = !gone;
    win.backgroundColor = gone ? NSColor.clearColor : NSColor.windowBackgroundColor;
    self.layer.opaque = !gone;
    for (NSView *v in self.superview.subviews)
        if (v != self && v != self.textView) v.alphaValue = gone ? 0 : 1;
}

- (BOOL)openShow {
    if (!_scene) {
        id<MTLLibrary> lib = [_device newLibraryWithSource:@(SHADER) options:nil error:nil];
        _scene = [self pipe:@"cover_all" fragment:@"scene" library:lib];
        _post = [self pipe:@"cover_all" fragment:@"post" library:lib];
        _word = [self pipe:@"word_v" fragment:@"word_f" library:lib];
        _shard = [self pipe:@"shard_v" fragment:@"shard_f" library:lib];
    }
    if (!_scene || !_post || !_word || !_shard) return NO;
    if (!_a) {
        CGSize px = ((CAMetalLayer *)self.layer).drawableSize;
        if (![self grabText]) return NO;
        _a = [self texture:MTLPixelFormatRGBA16Float width:(NSUInteger)px.width height:(NSUInteger)px.height mips:NO target:YES];
        _b = [self texture:MTLPixelFormatRGBA16Float width:(NSUInteger)px.width height:(NSUInteger)px.height mips:NO target:YES];
        [self drawAtlas];
        Shard *glass = cut_glass(&g_anim, &_corners);
        if (!glass) return NO;
        _mesh = [_device newBufferWithBytes:glass length:_corners * sizeof(Shard) options:MTLResourceStorageModeShared];
        free(glass);
        _settled = NO;
        self.textView.alphaValue = 0;
    }
    // Again once the window has caught up: starting the show may have stopped a test.
    if (!_settled && g_anim.show.clock > 0.25f) { [self grabText]; _settled = YES; }
    // During the silent stare at 16 s: opening it costs a few frames, and nothing is moving then.
    if (g_anim.show.clock > 16.2f && !_over) [self openOverlay];
    [self vanish:g_anim.show.broken > 0];
    return YES;
}

- (void)closeShow {
    if (!_a) return;
    [self vanish:NO];
    self.textView.alphaValue = 1;
    if (_over) { [self.window removeChildWindow:_over]; [_over close]; }
    _over = nil;
    _a = _b = _ui = _atlas = nil;
    _mesh = nil;
}

- (id<MTLRenderCommandEncoder>)pass:(id<MTLCommandBuffer>)cb to:(id<MTLTexture>)tex {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor new];
    rp.colorAttachments[0].texture = tex;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
    [e setVertexBytes:&g_anim length:sizeof g_anim atIndex:0];
    [e setFragmentBytes:&g_anim length:sizeof g_anim atIndex:0];
    return e;
}

- (void)fill:(id<MTLRenderPipelineState>)pipe from:(id<MTLTexture>)src to:(id<MTLTexture>)dst buffer:(id<MTLCommandBuffer>)cb {
    id<MTLRenderCommandEncoder> e = [self pass:cb to:dst];
    [e setRenderPipelineState:pipe];
    [e setFragmentTexture:src atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

// Glass and words. `view` is where the window sits in the target: x, y, target width, target height.
- (void)glassTo:(id<MTLTexture>)dst view:(const float *)view buffer:(id<MTLCommandBuffer>)cb {
    id<MTLRenderCommandEncoder> e = [self pass:cb to:dst];
    [e setVertexBytes:view length:16 atIndex:1];
    [e setRenderPipelineState:_shard];
    [e setVertexBuffer:_mesh offset:0 atIndex:2];
    [e setFragmentTexture:_b atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:_corners];
    [self words:e];
    [e endEncoding];
}

- (void)words:(id<MTLRenderCommandEncoder>)e {
    [e setRenderPipelineState:_word];
    [e setFragmentTexture:_atlas atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:LINES];
}

- (id<MTLCommandBuffer>)encodeShowTo:(id<MTLTexture>)tex {
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    const Show *s = &g_anim.show;
    [self fill:_scene from:_ui to:_a buffer:cb];
    float here[4] = {0, 0, g_anim.w, g_anim.h};
    if (s->crack <= 0) {
        id<MTLRenderCommandEncoder> e = [self pass:cb to:tex];
        [e setRenderPipelineState:_post];
        [e setFragmentTexture:_a atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e setVertexBytes:here length:16 atIndex:1];
        [self words:e];
        [e endEncoding];
        // Presented empty until it is needed, so its buffers are ready.
        id<CAMetalDrawable> d = _over ? [(CAMetalLayer *)_over.contentView.layer nextDrawable] : nil;
        if (d) { [[self pass:cb to:d.texture] endEncoding]; [cb presentDrawable:d]; }
        return cb;
    }
    [self fill:_post from:_a to:_b buffer:cb];
    if (s->broken > 0) [[self pass:cb to:tex] endEncoding];
    else [self glassTo:tex view:here buffer:cb];
    id<CAMetalDrawable> d = _over ? [(CAMetalLayer *)_over.contentView.layer nextDrawable] : nil;
    if (d) {
        NSRect me = self.window.frame, at = _over.frame;
        float k = blood_ui_ui_scale(self.host);
        float view[4] = {(float)(me.origin.x - at.origin.x) / k, (float)(NSMaxY(at) - NSMaxY(me)) / k, (float)at.size.width / k, (float)at.size.height / k};
        [self glassTo:d.texture view:view buffer:cb];
        [cb presentDrawable:d];
    }
    return cb;
}

// Reads the stage back as linear RGBA floats.
- (NSMutableData *)pixels:(NSUInteger)w height:(NSUInteger)h {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [_device newTextureWithDescriptor:d];
    id<MTLCommandBuffer> cb = [self encodeTo:t];
    [cb commit];
    [cb waitUntilCompleted];
    NSMutableData *out = [NSMutableData dataWithLength:w * h * 8];
    [t getBytes:out.mutableBytes bytesPerRow:w * 8 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    return out;
}
@end

static DstStage *g_stage;

uint64_t dst_attach(uint64_t host, StepFn step) {
    if (g_stage) return 1;
    srand((unsigned)time(NULL));
    g_step = step;
    for (NSWindow *win in NSApp.windows) {
        for (NSView *v in win.contentView.subviews) {
            if (![v isKindOfClass:NSClassFromString(@"UiMetalView")]) continue;
            if ([[v valueForKey:@"shellHandle"] unsignedLongLongValue] != host) continue;
            // The layout is fixed, like the original's.
            win.styleMask &= ~NSWindowStyleMaskResizable;
            win.collectionBehavior = NSWindowCollectionBehaviorFullScreenNone;
            // Blood shrinks the contents; the window has to follow.
            float k = blood_ui_ui_scale(host);
            if (k < 1) { [win setContentSize:NSMakeSize(720 * k, 732 * k)]; [win center]; }
            DstStage *s = [[DstStage alloc] initWithFrame:win.contentView.bounds];
            s.host = host;
            s.wantsLayer = YES;
            [win.contentView addSubview:s positioned:NSWindowBelow relativeTo:v];
            if (![s start]) { [s removeFromSuperview]; return 0; }
            g_stage = s;
            return 1;
        }
    }
    return 0;
}

void dst_set(const Target *t) {
    merge_target(&g_target, t);
    [g_stage wake];
}

uint64_t dst_folder(uint8_t *out, size_t cap) {
    const char *dir = getenv("TMPDIR");
    return strlcpy((char *)out, dir ? dir : "/tmp", cap);
}

// Blood has its own pickers on the Mac.
void dst_ask(uint64_t save, const uint8_t *dir, size_t n) { (void)save; (void)dir; (void)n; }
uint64_t dst_answer(uint8_t *out, size_t cap) { (void)out; (void)cap; return 1; }

uint64_t dst_reduce_motion(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

uint64_t dst_showing(void) { return g_anim.show.clock > 0; }

// Straight to the drive, past the system's own cache.
uint64_t dst_direct(uint64_t fd) { return fcntl((int)fd, F_NOCACHE, 1) == 0; }
// Growing the file during the first pass would time the file system, not the drive. The size stays 0: setting it
// makes FAT drives write zeros first.
void dst_reserve(uint64_t fd, uint64_t bytes) {
    fstore_t f = {.fst_flags = F_ALLOCATEALL, .fst_posmode = F_PEOFPOSMODE, .fst_length = (off_t)bytes};
    fcntl((int)fd, F_PREALLOCATE, &f);
}

// Empties the drive's cache too, where its file system can.
uint64_t dst_settle(uint64_t fd) { return fcntl((int)fd, F_FULLFSYNC) == 0 || fsync((int)fd) == 0; }

uint64_t dst_misalign(const uint8_t *p, size_t n) { (void)n; return (16384 - (uintptr_t)p % 16384) % 16384; }

static NSString *text(const uint8_t *p, size_t n) {
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
}

void dst_script(const uint8_t *p, size_t n) { g_script = text(p, n); }

uint64_t dst_choice(const uint8_t *name, size_t n, uint64_t other) {
    id v = [NSUserDefaults.standardUserDefaults objectForKey:text(name, n)];
    return [v isKindOfClass:NSNumber.class] ? [v unsignedLongLongValue] : other;
}

void dst_remember(const uint8_t *name, size_t n, uint64_t v) {
    [NSUserDefaults.standardUserDefaults setObject:@(v) forKey:text(name, n)];
}

uint64_t dst_volume(const uint8_t *path, size_t n, uint8_t *name, size_t cap) {
    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:text(path, n) ?: @"/" isDirectory:YES];
        NSDictionary *v = [url resourceValuesForKeys:@[ NSURLVolumeLocalizedNameKey, NSURLVolumeAvailableCapacityKey ] error:nil];
        memset(name, 0, cap);
        [(NSString *)(v[NSURLVolumeLocalizedNameKey] ?: @"") getCString:(char *)name maxLength:cap encoding:NSUTF8StringEncoding];
        return [v[NSURLVolumeAvailableCapacityKey] unsignedLongLongValue];
    }
}

static float to_linear(float v) { return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
static float to_srgb(float v) { return v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f; }

// The UI and the stage are separate layers, so a saved picture blends them here (SDR, Display P3).
uint64_t dst_snapshot(uint64_t host, const uint8_t *path, size_t n) {
    @autoreleasepool {
        uint64_t dims = blood_ui_read_pixels(host, NULL, 0);
        size_t w = dims >> 32, h = dims & 0xffffffff;
        if (!g_stage || !w || !h) return 0;
        NSMutableData *top = [NSMutableData dataWithLength:w * h * 4];
        if (!blood_ui_read_pixels(host, top.mutableBytes, top.length)) return 0;
        float headroom = g_anim.headroom;
        g_anim.headroom = 1;
        NSData *under = [g_stage pixels:w height:h];
        g_anim.headroom = headroom;
        uint8_t *ui = top.mutableBytes;
        const __fp16 *st = under.bytes;
        for (size_t i = 0; i < w * h; i++) {
            float a = ui[i * 4 + 3] / 255.0f;
            float rgb[3];
            for (int c = 0; c < 3; c++) {
                float v = to_linear(ui[i * 4 + 2 - c] / 255.0f) + (float)st[i * 4 + c] * (1 - a);
                rgb[c] = to_srgb(fminf(fmaxf(v, 0), 1));
            }
            for (int c = 0; c < 3; c++) ui[i * 4 + c] = (uint8_t)(rgb[c] * 255 + 0.5f);
            ui[i * 4 + 3] = 255;
        }
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
        CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)top);
        CGImageRef img = CGImageCreate(w, h, 8, 32, w * 4, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, dp, NULL, false,
                                       kCGRenderingIntentDefault);
        NSURL *url = [NSURL fileURLWithPath:text(path, n) ?: @""];
        CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
        bool ok = false;
        if (out) {
            CGImageDestinationAddImage(out, img, NULL);
            ok = CGImageDestinationFinalize(out);
            CFRelease(out);
        }
        CGImageRelease(img);
        CGDataProviderRelease(dp);
        CGColorSpaceRelease(cs);
        return ok;
    }
}
