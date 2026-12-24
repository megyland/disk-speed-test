// Draws AppIcon.icns with the dial from stage.metal. Run through icon.sh.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>

static NSString *const ICON = @"\n"
"fragment float4 icon(V in [[stage_in]], constant float &px [[buffer(0)]]) {\n"
"    Px x; float span = 324.0;\n" // Points across the canvas; the body is 824/1024 of it.
"    x.p = (in.uv - 0.5) * span; x.aa = span / px * 1.2;\n"
"    x.peak = 1.25; x.time = 0.6; x.light = float2(60, -160); x.tint = float3(0.02, 0.52, 1.0);\n"
"    float r = span * 0.5 * 824.0 / 1024.0;\n"
"    float2 q = abs(x.p) / r;\n"
"    float d = (pow(pow(q.x, 5.0) + pow(q.y, 5.0), 0.2) - 1.0) * r;\n"
"    float3 col = float3(gray(66)) * weave(x.p * 0.55) * mix(1.25, 0.45, saturate(x.p.y / r * 0.5 + 0.5));\n"
"    dial(col, x, float2(0), 0.735, 0.0, 1.0, 0.0);\n"
"    col += 0.10 * cover(abs(d + 0.9) - 0.7, x) * saturate(0.4 - x.p.y / r);\n"
"    float a = cover(d, x);\n"
"    float2 s = abs(x.p - float2(0, 4)) / r;\n"
"    float sd = (pow(pow(s.x, 5.0) + pow(s.y, 5.0), 0.2) - 1.0) * r;\n"
"    float shade = 0.38 * exp(-max(sd, 0.0) / 4.0) * (1.0 - a);\n"
"    return float4(saturate(col) * a, a + shade);\n"
"}\n";

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        NSError *err = nil;
        NSString *src = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&err];
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        MTLCompileOptions *opt = [MTLCompileOptions new];
        opt.preprocessorMacros = @{ @"ICON" : @1 };
        id<MTLLibrary> lib = [dev newLibraryWithSource:[src ?: @"" stringByAppendingString:ICON] options:opt error:&err];
        if (!lib) { NSLog(@"%@", err); return 1; }
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"cover_all"];
        pd.fragmentFunction = [lib newFunctionWithName:@"icon"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> pipe = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
        id<MTLCommandQueue> queue = [dev newCommandQueue];
        for (int pt = 16; pt <= 512; pt *= 2) for (int scale = 1; scale <= 2; scale++) {
            if (pt == 64) continue;
            NSUInteger n = (NSUInteger)(pt * scale);
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:n height:n mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget;
            td.storageMode = MTLStorageModeShared;
            id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor new];
            rp.colorAttachments[0].texture = tex;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
            float px = n;
            [e setRenderPipelineState:pipe];
            [e setFragmentBytes:&px length:sizeof px atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            NSMutableData *f = [NSMutableData dataWithLength:n * n * 16], *b = [NSMutableData dataWithLength:n * n * 4];
            [tex getBytes:f.mutableBytes bytesPerRow:n * 16 fromRegion:MTLRegionMake2D(0, 0, n, n) mipmapLevel:0];
            const float *in = f.bytes;
            uint8_t *out = b.mutableBytes;
            for (NSUInteger i = 0; i < n * n; i++) {
                float a = in[i * 4 + 3];
                for (int c = 0; c < 3; c++) {
                    float v = a > 0 ? fminf(in[i * 4 + c] / a, 1) : 0;
                    v = v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f;
                    out[i * 4 + c] = (uint8_t)(v * a * 255 + 0.5f);
                }
                out[i * 4 + 3] = (uint8_t)(a * 255 + 0.5f);
            }
            CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
            CGContextRef ctx = CGBitmapContextCreate(out, n, n, 8, n * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGImageRef img = CGBitmapContextCreateImage(ctx);
            NSString *path = [NSString stringWithFormat:@"%s/icon_%dx%d%s.png", argv[2], pt, pt, scale == 2 ? "@2x" : ""];
            CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
            CGImageDestinationAddImage(dst, img, NULL);
            if (!CGImageDestinationFinalize(dst)) return 1;
            CFRelease(dst); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs);
        }
    }
    return 0;
}
