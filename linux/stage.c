// The stage on Linux: the dials under Blood's text, in one window, on Wayland or X11.
//
// Blood's Linux host has no place to draw beneath its UI, so package.blood wraps a few calls at link
// time (`__wrap_x` runs instead of `x`; `__real_x` is the original). The host's UI pass is sent to a
// texture, and this file draws the window from that and the stage. Between the host's own frames it
// draws more, at the display's pace, whenever something moves. Everything here runs on the UI thread.
#define _GNU_SOURCE
#include "../stage.h"
#include <errno.h>
#include <fcntl.h>
#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <png.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/sysmacros.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <webgpu/webgpu.h>
#include <webgpu/wgpu.h>

static const char SHADER[] = {
#embed "../stage.wgsl"
    ,
#embed "../show.wgsl"
    , 0};

// As in the host's ui_types.h and ui_inbox.h.
typedef struct { uint32_t kind, mods; int32_t a, b; uint64_t t_ns; } HostEvent;
enum { EV_MOVE = 3, EV_DOWN = 4, EV_UP = 5 };
typedef struct UiGpu UiGpu;

extern UiGpu *__real_ui_gpu_create(const void *surf, uint32_t w_pt, uint32_t h_pt, float scale);
extern void __real_ui_gpu_resize(UiGpu *g, uint32_t w_pt, uint32_t h_pt, float scale);
extern uint64_t __real_blood_ui_poll(uint64_t host, uint64_t wait_ms, HostEvent *ev, uint64_t cap);
extern uint64_t __real_blood_ui_poll_live(uint64_t host, uint64_t wait_ms, HostEvent *ev, uint64_t cap, void *live, uint64_t ctx);
extern uint64_t blood_ui_set_min_size(uint64_t host, float w, float h);
extern WGPUStatus __real_wgpuSurfaceGetCapabilities(WGPUSurface s, WGPUAdapter a, WGPUSurfaceCapabilities *c);
extern void __real_wgpuSurfaceConfigure(WGPUSurface s, const WGPUSurfaceConfiguration *c);
extern void __real_wgpuSurfaceUnconfigure(WGPUSurface s);
extern void __real_wgpuSurfaceGetCurrentTexture(WGPUSurface s, WGPUSurfaceTexture *t);
extern WGPURenderPassEncoder __real_wgpuCommandEncoderBeginRenderPass(WGPUCommandEncoder e, const WGPURenderPassDescriptor *d);
extern WGPUCommandBuffer __real_wgpuCommandEncoderFinish(WGPUCommandEncoder e, const WGPUCommandBufferDescriptor *d);

typedef struct { WGPUTexture tex; WGPUTextureView view; WGPUBindGroup group; } Image;

static Anim g_anim = {.w = 720, .h = 732, .headroom = 1};
static Target g_target;
static StepFn g_step; // `step` in stage.blood
static char *g_script; // The easter egg's words, one a line.
static bool g_busy = true; // Something is still moving.
static uint64_t g_last_step, g_last_frame, g_hidden_until;

// The host's window. `out` is set while the host is between acquiring a frame and submitting it.
static WGPUDevice g_dev;
static WGPUQueue g_queue;
static WGPUSurface g_surface;
static WGPUSurfaceConfiguration g_conf;
static WGPUTextureFormat g_fmt;
static bool g_see_through, g_acquired;
static WGPUCommandEncoder g_enc;
static WGPUTextureView g_out;

static WGPUShaderModule g_lib;
static WGPUBindGroupLayout g_layout;
static WGPUPipelineLayout g_pipes_layout;
static WGPUBuffer g_anim_buf, g_view_buf;
static WGPUSampler g_sampler;
static WGPURenderPipeline g_stage;
static Image g_ui;
// Only while the easter egg runs, except the pipelines.
static WGPURenderPipeline g_scene, g_post, g_word, g_shard, g_reveal;
static Image g_a, g_b, g_atlas;
static WGPUBuffer g_mesh;
static size_t g_corners;

static uint64_t now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}
static WGPUStringView sv(const char *s) { return (WGPUStringView){s, strlen(s)}; }

// MARK: drawing

static WGPURenderPipeline pipe_for(const char *vertex, const char *fragment, WGPUTextureFormat format, bool blend) {
    // Premultiplied over; the full-window passes are opaque anyway.
    WGPUBlendComponent over = {WGPUBlendOperation_Add, WGPUBlendFactor_One, WGPUBlendFactor_OneMinusSrcAlpha};
    WGPUBlendState mix = {over, over};
    WGPUColorTargetState target = WGPU_COLOR_TARGET_STATE_INIT;
    target.format = format;
    target.blend = blend ? &mix : NULL;
    WGPUFragmentState frag = WGPU_FRAGMENT_STATE_INIT;
    frag.module = g_lib;
    frag.entryPoint = sv(fragment);
    frag.targetCount = 1;
    frag.targets = &target;
    WGPUVertexAttribute at[4] = {WGPU_VERTEX_ATTRIBUTE_INIT, WGPU_VERTEX_ATTRIBUTE_INIT, WGPU_VERTEX_ATTRIBUTE_INIT, WGPU_VERTEX_ATTRIBUTE_INIT};
    for (uint32_t i = 0; i < 4; i++) {
        at[i].format = i < 2 ? WGPUVertexFormat_Float32x2 : WGPUVertexFormat_Float32;
        at[i].offset = (uint64_t[]){0, 8, 16, 20}[i];
        at[i].shaderLocation = i;
    }
    WGPUVertexBufferLayout corners = WGPU_VERTEX_BUFFER_LAYOUT_INIT;
    corners.stepMode = WGPUVertexStepMode_Vertex;
    corners.arrayStride = sizeof(Shard);
    corners.attributeCount = 4;
    corners.attributes = at;
    WGPURenderPipelineDescriptor d = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
    d.layout = g_pipes_layout;
    d.vertex.module = g_lib;
    d.vertex.entryPoint = sv(vertex);
    if (!strcmp(vertex, "shard_v")) { d.vertex.bufferCount = 1; d.vertex.buffers = &corners; }
    d.primitive.topology = !strcmp(vertex, "word_v") ? WGPUPrimitiveTopology_TriangleStrip : WGPUPrimitiveTopology_TriangleList;
    d.multisample.count = 1;
    d.multisample.mask = 0xFFFFFFFF;
    d.fragment = &frag;
    return wgpuDeviceCreateRenderPipeline(g_dev, &d);
}

static WGPUBuffer buffer_of(WGPUBufferUsage usage, uint64_t size) {
    WGPUBufferDescriptor d = WGPU_BUFFER_DESCRIPTOR_INIT;
    d.usage = usage | WGPUBufferUsage_CopyDst;
    d.size = size;
    return wgpuDeviceCreateBuffer(g_dev, &d);
}

static void drop(Image *i) {
    if (i->group) wgpuBindGroupRelease(i->group);
    if (i->view) wgpuTextureViewRelease(i->view);
    if (i->tex) wgpuTextureRelease(i->tex);
    *i = (Image){0};
}

static void make(Image *i, WGPUTextureFormat format, uint32_t w, uint32_t h, uint32_t mips, WGPUTextureUsage usage) {
    drop(i);
    WGPUTextureDescriptor d = WGPU_TEXTURE_DESCRIPTOR_INIT;
    d.usage = usage | WGPUTextureUsage_TextureBinding;
    d.size = (WGPUExtent3D){w, h, 1};
    d.format = format;
    d.mipLevelCount = mips;
    i->tex = wgpuDeviceCreateTexture(g_dev, &d);
    i->view = i->tex ? wgpuTextureCreateView(i->tex, NULL) : NULL;
    if (!i->view) { drop(i); return; }
    WGPUBindGroupEntry e[4] = {WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT};
    for (uint32_t k = 0; k < 4; k++) e[k].binding = k;
    e[0].buffer = g_anim_buf; e[0].size = sizeof(Anim);
    e[1].textureView = i->view;
    e[2].sampler = g_sampler;
    e[3].buffer = g_view_buf; e[3].size = 32;
    WGPUBindGroupDescriptor bd = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
    bd.layout = g_layout;
    bd.entryCount = 4;
    bd.entries = e;
    i->group = wgpuDeviceCreateBindGroup(g_dev, &bd);
}

// Everything that depends on the device, then what depends on the window's size.
static bool ready(void) {
    if (!g_dev || !g_conf.width) return false;
    if (!g_lib) {
        g_queue = wgpuDeviceGetQueue(g_dev);
        WGPUShaderSourceWGSL src = WGPU_SHADER_SOURCE_WGSL_INIT;
        src.code = sv(SHADER);
        WGPUShaderModuleDescriptor md = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
        md.nextInChain = &src.chain;
        g_lib = wgpuDeviceCreateShaderModule(g_dev, &md);
        WGPUBindGroupLayoutEntry e[4] = {WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT, WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT, WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT, WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT};
        for (uint32_t k = 0; k < 4; k++) { e[k].binding = k; e[k].visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment; }
        e[0].buffer.type = WGPUBufferBindingType_ReadOnlyStorage;
        e[1].texture.sampleType = WGPUTextureSampleType_Float;
        e[1].texture.viewDimension = WGPUTextureViewDimension_2D;
        e[2].sampler.type = WGPUSamplerBindingType_Filtering;
        e[3].buffer.type = WGPUBufferBindingType_Uniform;
        WGPUBindGroupLayoutDescriptor ld = WGPU_BIND_GROUP_LAYOUT_DESCRIPTOR_INIT;
        ld.entryCount = 4;
        ld.entries = e;
        g_layout = wgpuDeviceCreateBindGroupLayout(g_dev, &ld);
        WGPUPipelineLayoutDescriptor pd = WGPU_PIPELINE_LAYOUT_DESCRIPTOR_INIT;
        pd.bindGroupLayoutCount = 1;
        pd.bindGroupLayouts = &g_layout;
        g_pipes_layout = wgpuDeviceCreatePipelineLayout(g_dev, &pd);
        g_anim_buf = buffer_of(WGPUBufferUsage_Storage, sizeof(Anim));
        g_view_buf = buffer_of(WGPUBufferUsage_Uniform, 32);
        WGPUSamplerDescriptor sd = WGPU_SAMPLER_DESCRIPTOR_INIT;
        sd.magFilter = sd.minFilter = WGPUFilterMode_Linear;
        sd.mipmapFilter = WGPUMipmapFilterMode_Linear;
        g_sampler = wgpuDeviceCreateSampler(g_dev, &sd);
        g_stage = pipe_for("cover_all", "stage", g_fmt, false);
    }
    if (!g_ui.tex || wgpuTextureGetWidth(g_ui.tex) != g_conf.width || wgpuTextureGetHeight(g_ui.tex) != g_conf.height)
        make(&g_ui, g_fmt, g_conf.width, g_conf.height, 1, WGPUTextureUsage_RenderAttachment);
    return g_stage && g_ui.group;
}

static WGPURenderPassEncoder pass_to(WGPUCommandEncoder enc, WGPUTextureView to) {
    WGPURenderPassColorAttachment c = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
    c.view = to;
    c.loadOp = WGPULoadOp_Clear;
    c.storeOp = WGPUStoreOp_Store;
    c.clearValue = (WGPUColor){0, 0, 0, 0};
    WGPURenderPassDescriptor d = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
    d.colorAttachmentCount = 1;
    d.colorAttachments = &c;
    return __real_wgpuCommandEncoderBeginRenderPass(enc, &d);
}

static void draw(WGPURenderPassEncoder p, WGPURenderPipeline pipe, const Image *from, uint32_t vertices, uint32_t copies) {
    wgpuRenderPassEncoderSetPipeline(p, pipe);
    wgpuRenderPassEncoderSetBindGroup(p, 0, from->group, 0, NULL);
    wgpuRenderPassEncoderDraw(p, vertices, copies, 0, 0);
}

static void end(WGPURenderPassEncoder p) { wgpuRenderPassEncoderEnd(p); wgpuRenderPassEncoderRelease(p); }

static void fill(WGPUCommandEncoder enc, WGPURenderPipeline pipe, const Image *from, WGPUTextureView to) {
    WGPURenderPassEncoder p = pass_to(enc, to);
    draw(p, pipe, from, 3, 1);
    end(p);
}

// MARK: the easter egg

// Draws the easter egg's words, a line per row, in the system's heaviest sans.
static bool draw_atlas(void) {
    enum { W = 1024, ROW = 160, H = ROW * LINES, MIPS = 6 };
    uint8_t *px = calloc(W * H, 1);
    FT_Library lib = NULL;
    FT_Face face = NULL;
    FcPattern *want = FcPatternCreate(), *got = NULL;
    if (px && want && FT_Init_FreeType(&lib) == 0) {
        FcPatternAddString(want, FC_FAMILY, (const FcChar8 *)"sans");
        FcPatternAddInteger(want, FC_WEIGHT, FC_WEIGHT_BLACK);
        FcConfigSubstitute(NULL, want, FcMatchPattern);
        FcDefaultSubstitute(want);
        FcResult r;
        got = FcFontMatch(NULL, want, &r);
        FcChar8 *file = NULL;
        int index = 0;
        if (got && FcPatternGetString(got, FC_FILE, 0, &file) == FcResultMatch) {
            FcPatternGetInteger(got, FC_INDEX, 0, &index);
            if (FT_New_Face(lib, (const char *)file, index, &face)) face = NULL;
        }
    }
    const char *line = g_script ? g_script : "";
    for (int i = 0; face && i < LINES && *line; i++) {
        size_t n = strcspn(line, "\n");
        // Lines wider than the atlas shrink to fit.
        long wide = 0;
        for (FT_UInt size = 100; size > 8; size -= 4) {
            FT_Set_Pixel_Sizes(face, 0, size);
            wide = 0;
            for (size_t k = 0; k < n; k++) if (!FT_Load_Char(face, (FT_ULong)line[k], FT_LOAD_DEFAULT)) wide += face->glyph->advance.x >> 6;
            if (wide <= 940) break;
        }
        long x = (W - wide) / 2, base = ROW * i + ROW / 2 + face->size->metrics.y_ppem * 36 / 100;
        for (size_t k = 0; k < n; k++) {
            if (FT_Load_Char(face, (FT_ULong)line[k], FT_LOAD_RENDER)) continue;
            FT_GlyphSlot g = face->glyph;
            for (unsigned r = 0; r < g->bitmap.rows; r++) for (unsigned c = 0; c < g->bitmap.width; c++) {
                long at_x = x + g->bitmap_left + (long)c, at_y = base - g->bitmap_top + (long)r;
                uint8_t v = g->bitmap.buffer[(long)r * g->bitmap.pitch + (long)c];
                if (at_x >= 0 && at_x < W && at_y >= 0 && at_y < H && v > px[at_y * W + at_x]) px[at_y * W + at_x] = v;
            }
            x += g->advance.x >> 6;
        }
        line += n + (line[n] == '\n');
    }
    if (face) FT_Done_Face(face);
    if (lib) FT_Done_FreeType(lib);
    if (got) FcPatternDestroy(got);
    if (want) FcPatternDestroy(want);
    if (px) make(&g_atlas, WGPUTextureFormat_R8Unorm, W, H, MIPS, WGPUTextureUsage_CopyDst);
    // Each smaller copy averages the one before: the shader's glow reads them.
    for (uint32_t m = 0, w = W, h = H; g_atlas.tex && m < MIPS; m++) {
        WGPUTexelCopyTextureInfo to = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
        to.texture = g_atlas.tex;
        to.mipLevel = m;
        WGPUTexelCopyBufferLayout layout = {0, w, h};
        WGPUExtent3D size = {w, h, 1};
        wgpuQueueWriteTexture(g_queue, &to, px, (size_t)w * h, &layout, &size);
        for (uint32_t y = 0; y < h / 2; y++) for (uint32_t x = 0; x < w / 2; x++) {
            const uint8_t *p = px + (size_t)y * 2 * w + x * 2;
            px[(size_t)y * (w / 2) + x] = (uint8_t)((p[0] + p[1] + p[w] + p[w + 1] + 2) / 4);
        }
        w /= 2; h /= 2;
    }
    free(px);
    return g_atlas.group;
}

static void close_show(void) {
    drop(&g_a);
    drop(&g_b);
    drop(&g_atlas);
    if (g_mesh) wgpuBufferRelease(g_mesh);
    g_mesh = NULL;
}

static bool open_show(void) {
    enum { HDR = WGPUTextureFormat_RGBA16Float };
    if (!g_reveal) {
        g_scene = pipe_for("cover_all", "scene", HDR, false);
        g_post = pipe_for("cover_all", "post", HDR, false);
        g_word = pipe_for("word_v", "word_f", HDR, true);
        g_shard = pipe_for("shard_v", "shard_f", HDR, true);
        g_reveal = pipe_for("cover_all", "reveal", g_fmt, false);
    }
    if (!g_scene || !g_post || !g_word || !g_shard || !g_reveal) return false;
    if (!g_a.tex || wgpuTextureGetWidth(g_a.tex) != g_conf.width || wgpuTextureGetHeight(g_a.tex) != g_conf.height) {
        make(&g_a, HDR, g_conf.width, g_conf.height, 1, WGPUTextureUsage_RenderAttachment);
        make(&g_b, HDR, g_conf.width, g_conf.height, 1, WGPUTextureUsage_RenderAttachment);
    }
    if (!g_atlas.tex && !draw_atlas()) return false;
    if (!g_mesh) {
        Shard *glass = cut_glass(&g_anim, &g_corners);
        if (!glass) return false;
        g_mesh = buffer_of(WGPUBufferUsage_Vertex, g_corners * sizeof(Shard));
        if (g_mesh) wgpuQueueWriteBuffer(g_queue, g_mesh, 0, glass, g_corners * sizeof(Shard));
        free(glass);
    }
    return g_a.group && g_b.group && g_mesh;
}

// MARK: frames

static void draw_window(WGPUCommandEncoder enc, WGPUTextureView out) {
    wgpuQueueWriteBuffer(g_queue, g_anim_buf, 0, &g_anim, sizeof g_anim);
    if (g_anim.show.clock <= 0 || !open_show()) {
        if (g_anim.show.clock <= 0) close_show();
        fill(enc, g_stage, &g_ui, out);
        return;
    }
    // shortcut: pieces stop at the window's edge, since Wayland won't place a second window beside this one.
    float view[8] = {0, 0, g_anim.w, g_anim.h, g_see_through};
    wgpuQueueWriteBuffer(g_queue, g_view_buf, 0, view, sizeof view);
    fill(enc, g_scene, &g_ui, g_a.view);
    fill(enc, g_post, &g_a, g_b.view);
    WGPURenderPassEncoder p;
    const Image *last = &g_b;
    if (g_anim.show.crack > 0) {
        p = pass_to(enc, g_a.view);
        wgpuRenderPassEncoderSetVertexBuffer(p, 0, g_mesh, 0, g_corners * sizeof(Shard));
        draw(p, g_shard, &g_b, (uint32_t)g_corners, 1);
        last = &g_a;
    } else {
        // Words go straight onto the picture.
        WGPURenderPassColorAttachment c = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
        c.view = g_b.view;
        c.loadOp = WGPULoadOp_Load;
        c.storeOp = WGPUStoreOp_Store;
        WGPURenderPassDescriptor d = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
        d.colorAttachmentCount = 1;
        d.colorAttachments = &c;
        p = __real_wgpuCommandEncoderBeginRenderPass(enc, &d);
    }
    draw(p, g_word, &g_atlas, 4, LINES);
    end(p);
    fill(enc, g_reveal, last, out);
}

static void step_now(void) {
    uint64_t now = now_ns();
    if (!g_step) return;
    float dt = g_last_step ? (float)((double)(now - g_last_step) / 1e9) : 1.0f / 60;
    bool busy = g_step(&g_anim, &g_target, dt) != 0;
    g_target.ripple = g_target.show = 0;
    // After a rest the clock starts fresh, so the first step is not a leap.
    g_last_step = busy ? now : 0;
    g_busy = busy;
}

// One frame of our own, when the host has nothing new to say.
static void frame(void) {
    if (!ready()) return;
    WGPUSurfaceTexture st = WGPU_SURFACE_TEXTURE_INIT;
    __real_wgpuSurfaceGetCurrentTexture(g_surface, &st);
    g_last_frame = now_ns();
    if (st.status != WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal && st.status != WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal) {
        if (st.texture) wgpuTextureRelease(st.texture);
        if (st.status == WGPUSurfaceGetCurrentTextureStatus_Outdated) __real_wgpuSurfaceConfigure(g_surface, &g_conf);
        // Covered or minimized: look again in a while instead of blocking on frames nobody sees.
        else g_hidden_until = g_last_frame + 250000000u;
        return;
    }
    step_now();
    WGPUTextureViewDescriptor vd = WGPU_TEXTURE_VIEW_DESCRIPTOR_INIT;
    vd.format = g_fmt;
    WGPUTextureView view = wgpuTextureCreateView(st.texture, &vd);
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(g_dev, NULL);
    draw_window(enc, view);
    WGPUCommandBuffer cb = __real_wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    wgpuQueueSubmit(g_queue, 1, &cb);
    wgpuCommandBufferRelease(cb);
    wgpuSurfacePresent(g_surface);
    wgpuTextureViewRelease(view);
    wgpuTextureRelease(st.texture);
    wgpuDevicePoll(g_dev, false, NULL);
}

// MARK: the host's calls, on their way through

static void size_window(uint32_t w_pt, uint32_t h_pt) { g_anim.w = (float)w_pt; g_anim.h = (float)h_pt; g_busy = true; }

UiGpu *__wrap_ui_gpu_create(const void *surf, uint32_t w_pt, uint32_t h_pt, float scale) {
    size_window(w_pt, h_pt);
    return __real_ui_gpu_create(surf, w_pt, h_pt, scale);
}
void __wrap_ui_gpu_resize(UiGpu *g, uint32_t w_pt, uint32_t h_pt, float scale) {
    size_window(w_pt, h_pt);
    __real_ui_gpu_resize(g, w_pt, h_pt, scale);
}

WGPUStatus __wrap_wgpuSurfaceGetCapabilities(WGPUSurface s, WGPUAdapter a, WGPUSurfaceCapabilities *c) {
    WGPUStatus st = __real_wgpuSurfaceGetCapabilities(s, a, c);
    for (size_t i = 0; st == WGPUStatus_Success && i < c->alphaModeCount; i++) g_see_through |= c->alphaModes[i] == WGPUCompositeAlphaMode_Premultiplied;
    return st;
}

void __wrap_wgpuSurfaceConfigure(WGPUSurface s, const WGPUSurfaceConfiguration *c) {
    g_conf = *c;
    // The host's view format, copied because it lends us its own.
    g_fmt = c->viewFormatCount ? c->viewFormats[0] : c->format;
    g_conf.viewFormats = &g_fmt;
    // Only the broken glass is ever see-through.
    if (g_see_through) g_conf.alphaMode = WGPUCompositeAlphaMode_Premultiplied;
    g_surface = s;
    g_dev = c->device;
    __real_wgpuSurfaceConfigure(s, &g_conf);
}

void __wrap_wgpuSurfaceUnconfigure(WGPUSurface s) {
    // The window is closing, and the device goes next.
    g_conf.width = 0;
    g_dev = NULL;
    __real_wgpuSurfaceUnconfigure(s);
}

void __wrap_wgpuSurfaceGetCurrentTexture(WGPUSurface s, WGPUSurfaceTexture *t) {
    __real_wgpuSurfaceGetCurrentTexture(s, t);
    g_acquired = t->status == WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal || t->status == WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal;
}

WGPURenderPassEncoder __wrap_wgpuCommandEncoderBeginRenderPass(WGPUCommandEncoder e, const WGPURenderPassDescriptor *d) {
    if (!g_acquired || d->colorAttachmentCount != 1 || !ready()) return __real_wgpuCommandEncoderBeginRenderPass(e, d);
    g_acquired = false;
    g_enc = e;
    g_out = d->colorAttachments[0].view;
    return pass_to(e, g_ui.view);
}

WGPUCommandBuffer __wrap_wgpuCommandEncoderFinish(WGPUCommandEncoder e, const WGPUCommandBufferDescriptor *d) {
    if (e == g_enc && g_out) {
        step_now();
        draw_window(e, g_out);
        g_last_frame = now_ns();
        g_enc = NULL;
        g_out = NULL;
    }
    return __real_wgpuCommandEncoderFinish(e, d);
}

static void listen(const HostEvent *ev, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        if (ev[i].kind != EV_MOVE && ev[i].kind != EV_DOWN && ev[i].kind != EV_UP) continue;
        move_mouse(&g_anim, (float)ev[i].a / 16, (float)ev[i].b / 16);
        if (ev[i].kind != EV_MOVE) g_anim.down = ev[i].kind == EV_DOWN;
        g_busy = true;
    }
}

static uint64_t poll_once(uint64_t host, uint64_t wait_ms, HostEvent *ev, uint64_t cap, void *live, uint64_t ctx, bool is_live) {
    uint64_t n = is_live ? __real_blood_ui_poll_live(host, wait_ms, ev, cap, live, ctx) : __real_blood_ui_poll(host, wait_ms, ev, cap);
    listen(ev, n);
    return n;
}

// The app sleeps here between events. While something moves, it draws instead.
static uint64_t pump(uint64_t host, uint64_t wait_ms, HostEvent *ev, uint64_t cap, void *live, uint64_t ctx, bool is_live) {
    // A display paces frames by blocking; this only stops a driver that never does from spinning.
    enum { SOONEST = 3000000 };
    uint64_t end_at = now_ns() + (wait_ms > 60000 ? 60000 : wait_ms) * 1000000u;
    for (;;) {
        uint64_t now = now_ns();
        bool drawing = g_busy && g_step && g_dev && now >= g_hidden_until;
        if (!drawing) {
            uint64_t nap = wait_ms;
            if (g_busy && g_hidden_until > now) nap = (g_hidden_until - now) / 1000000u + 1;
            return poll_once(host, nap < wait_ms ? nap : wait_ms, ev, cap, live, ctx, is_live);
        }
        uint64_t due = g_last_frame + SOONEST, early = due > now ? (due - now) / 1000000u + 1 : 0;
        uint64_t n = poll_once(host, early, ev, cap, live, ctx, is_live);
        // Even under a flood of mouse events, so a needle never waits for the mouse to stop.
        if (now_ns() >= due) frame();
        if (n || now_ns() >= end_at) return n;
    }
}

uint64_t __wrap_blood_ui_poll(uint64_t host, uint64_t wait_ms, HostEvent *ev, uint64_t cap) { return pump(host, wait_ms, ev, cap, NULL, 0, false); }
uint64_t __wrap_blood_ui_poll_live(uint64_t host, uint64_t wait_ms, HostEvent *ev, uint64_t cap, void *live, uint64_t ctx) {
    return pump(host, wait_ms, ev, cap, live, ctx, true);
}

// Some Wayland desktops, GNOME above all, leave the title bar to each app, and Blood draws none: the
// window could be neither moved nor closed. There the app goes through X11, where the desktop adds one.
static void saw_global(void *found, struct wl_registry *r, uint32_t name, const char *what, uint32_t version) {
    (void)r; (void)name; (void)version;
    if (!strcmp(what, "zxdg_decoration_manager_v1")) *(bool *)found = true;
}
static void lost_global(void *found, struct wl_registry *r, uint32_t name) { (void)found; (void)r; (void)name; }

__attribute__((constructor)) static void pick_display(void) {
    const char *x = getenv("DISPLAY"), *wayland = getenv("WAYLAND_DISPLAY");
    if (!x || !*x || !wayland || !*wayland) return;
    struct wl_display *d = wl_display_connect(NULL);
    if (!d) return;
    bool title_bars = false;
    static const struct wl_registry_listener ears = {saw_global, lost_global};
    struct wl_registry *r = wl_display_get_registry(d);
    wl_registry_add_listener(r, &ears, &title_bars);
    wl_display_roundtrip(d);
    wl_registry_destroy(r);
    wl_display_disconnect(d);
    if (!title_bars) unsetenv("WAYLAND_DISPLAY");
}

// MARK: what the app asks for

uint64_t dst_attach(uint64_t host, StepFn step) {
    srand((unsigned)time(NULL));
    g_step = step;
    g_busy = true;
    blood_ui_set_min_size(host, 720, 732);
    return 1;
}

void dst_set(const Target *t) { merge_target(&g_target, t); g_busy = true; }

uint64_t dst_showing(void) { return g_anim.show.clock > 0; }

static char *text(const uint8_t *p, size_t n) { return strndup((const char *)p, n); }

void dst_script(const uint8_t *p, size_t n) { free(g_script); g_script = text(p, n); }

uint64_t dst_misalign(const uint8_t *p, size_t n) { (void)n; return (16384 - (uintptr_t)p % 16384) % 16384; }

// Straight to the drive, past the page cache.
uint64_t dst_direct(uint64_t fd) {
    int flags = fcntl((int)fd, F_GETFL);
    return flags >= 0 && fcntl((int)fd, F_SETFL, flags | O_DIRECT) == 0;
}

// `fdatasync` empties the drive's cache; dropping the page cache matters where O_DIRECT was refused.
uint64_t dst_settle(uint64_t fd) {
    bool ok = fdatasync((int)fd) == 0;
    posix_fadvise((int)fd, 0, 0, POSIX_FADV_DONTNEED);
    return ok;
}

// `$name/rest`, or `~/other/rest` when the variable is not set.
static bool user_path(char *out, size_t cap, const char *name, const char *other, const char *rest) {
    const char *dir = getenv(name), *home = getenv("HOME");
    int n = dir && *dir == '/' ? snprintf(out, cap, "%s%s", dir, rest) : snprintf(out, cap, "%s/%s%s", home ? home : "/tmp", other, rest);
    return n > 0 && (size_t)n < cap;
}

// Not /tmp, which is often memory and would test nothing.
uint64_t dst_folder(uint8_t *out, size_t cap) {
    if (!user_path((char *)out, cap, "XDG_CACHE_HOME", ".cache", "")) return 0;
    mkdir((char *)out, 0700);
    return strlen((char *)out);
}

// One small file for each choice.
static bool choice_path(char *out, size_t cap, const uint8_t *name, size_t n) {
    char rest[64];
    snprintf(rest, sizeof rest, "/diskspeed/%.*s", (int)n, (const char *)name);
    return user_path(out, cap, "XDG_CONFIG_HOME", ".config", rest);
}

uint64_t dst_choice(const uint8_t *name, size_t n, uint64_t other) {
    char path[4096];
    FILE *f = choice_path(path, sizeof path, name, n) ? fopen(path, "r") : NULL;
    unsigned long long v = other;
    if (f && fscanf(f, "%llu", &v) != 1) v = other;
    if (f) fclose(f);
    return v;
}

void dst_remember(const uint8_t *name, size_t n, uint64_t v) {
    char path[4096];
    if (!choice_path(path, sizeof path, name, n)) return;
    for (char *s = path + 1; (s = strchr(s, '/')); s++) { *s = 0; mkdir(path, 0700); *s = '/'; }
    FILE *f = fopen(path, "w");
    if (f) { fprintf(f, "%llu\n", (unsigned long long)v); fclose(f); }
}

// Reads what a program prints. Returns its length, or -1 when the program is missing.
static long run(char *const argv[], char *out, size_t cap) {
    int p[2];
    if (pipe2(p, O_CLOEXEC)) return -1;
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, p[1], 1);
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
    pid_t pid;
    extern char **environ;
    int err = posix_spawnp(&pid, argv[0], &fa, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    close(p[1]);
    size_t n = 0;
    for (long r; !err && n < cap - 1 && (r = read(p[0], out + n, cap - 1 - n)) > 0;) n += (size_t)r;
    out[n] = 0;
    close(p[0]);
    if (!err) waitpid(pid, NULL, 0);
    return err ? -1 : (long)n;
}

// GNOME's switch, which other desktops mirror.
uint64_t dst_reduce_motion(void) {
    char out[32];
    char *argv[] = {"gsettings", "get", "org.gnome.desktop.interface", "enable-animations", NULL};
    return run(argv, out, sizeof out) > 0 && !strncmp(out, "false", 5);
}

static bool read_line(const char *path, char *out, size_t cap) {
    FILE *f = fopen(path, "r");
    bool ok = f && fgets(out, (int)cap, f);
    if (f) fclose(f);
    if (!ok) return false;
    size_t n = strlen(out);
    while (n && (out[n - 1] == '\n' || out[n - 1] == ' ')) out[--n] = 0;
    return n > 0;
}

// The model of the drive behind a block device, looking through partitions and encrypted or joined volumes.
static bool drive_model(dev_t dev, char *out, size_t cap, int depth) {
    char at[600], path[700], slave[256];
    snprintf(at, sizeof at, "/sys/dev/block/%u:%u", major(dev), minor(dev));
    const char *tries[] = {"device/model", "../device/model"};
    for (int i = 0; i < 2; i++) {
        snprintf(path, sizeof path, "%s/%s", at, tries[i]);
        if (read_line(path, out, cap)) return true;
    }
    snprintf(path, sizeof path, "cd %s/slaves 2>/dev/null && cat */dev", at);
    char *argv[] = {"sh", "-c", path, NULL};
    unsigned maj, min;
    return depth < 4 && run(argv, slave, sizeof slave) > 0 && sscanf(slave, "%u:%u", &maj, &min) == 2 && drive_model(makedev(maj, min), out, cap, depth + 1);
}

// Undoes the \040 escapes of mountinfo.
static void unescape(char *s) {
    char *to = s;
    for (; *s; s++) {
        if (s[0] == '\\' && s[1] >= '0' && s[1] < '8' && s[2] && s[3]) { *to++ = (char)((s[1] - '0') * 64 + (s[2] - '0') * 8 + s[3] - '0'); s += 3; }
        else *to++ = *s;
    }
    *to = 0;
}

uint64_t dst_volume(const uint8_t *path, size_t n, uint8_t *name, size_t cap) {
    char *p = text(path, n), *full = p ? realpath(p, NULL) : NULL;
    free(p);
    memset(name, 0, cap);
    struct statvfs fs;
    if (!full || statvfs(full, &fs)) { free(full); return 0; }
    // The mount that holds the folder: the longest one its path starts with, and the last of equals.
    char line[8192], where[4096] = "", kind[64] = "", source[4096] = "";
    FILE *f = fopen("/proc/self/mountinfo", "r");
    while (f && fgets(line, sizeof line, f)) {
        char m[4096], k[64], s[4096];
        const char *dash = strstr(line, " - ");
        if (!dash || sscanf(line, "%*s %*s %*s %*s %4095s", m) != 1 || sscanf(dash, " - %63s %4095s", k, s) != 2) continue;
        unescape(m);
        size_t l = strcmp(m, "/") ? strlen(m) : 0;
        if (l < strlen(where) || strncmp(full, m, l) || (full[l] && full[l] != '/')) continue;
        strcpy(where, l ? m : "");
        strcpy(kind, k);
        strcpy(source, s);
    }
    if (f) fclose(f);
    free(full);
    struct stat dev;
    char model[128] = "";
    if (!strcmp(kind, "tmpfs") || !strcmp(kind, "ramfs")) strcpy(model, "Memory, not a drive");
    else if (!strncmp(source, "/dev/", 5) && !stat(source, &dev) && S_ISBLK(dev.st_mode)) drive_model(dev.st_rdev, model, sizeof model, 0);
    const char *label = model[0] ? model : where[0] ? strrchr(where, '/') + 1 : "Disk";
    snprintf((char *)name, cap, "%s", label);
    // Never leave half a character at the end.
    size_t len = strlen((char *)name);
    while (len && (name[len - 1] & 0xC0) == 0x80 && strlen(label) > len) name[--len] = 0;
    return (uint64_t)fs.f_bavail * fs.f_frsize;
}

// MARK: pickers

static pid_t g_picker;
static int g_picker_out = -1;
static char g_picked[4096];
static size_t g_picked_len;

void dst_ask(uint64_t save, const uint8_t *dir, size_t n) {
    char start[4200], *d = text(dir, n);
    snprintf(start, sizeof start, "%s/%s", save && getenv("HOME") ? getenv("HOME") : d ? d : "", save ? "Disk Speed.png" : "");
    free(d);
    char arg[4300];
    snprintf(arg, sizeof arg, "--filename=%s", start);
    char *zenity[] = {"zenity", "--file-selection", save ? "--save" : "--directory", save ? "--title=Save screenshot" : "--title=Test folder", arg, NULL};
    char *kde[] = {"kdialog", save ? "--getsavefilename" : "--getexistingdirectory", start, NULL};
    const char *desktop = getenv("XDG_CURRENT_DESKTOP");
    bool kde_first = desktop && strstr(desktop, "KDE");
    int p[2];
    g_picker = 0;
    g_picked_len = 0;
    if (pipe2(p, O_CLOEXEC)) return;
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, p[1], 1);
    extern char **environ;
    char **first = kde_first ? kde : zenity, **second = kde_first ? zenity : kde;
    if (posix_spawnp(&g_picker, first[0], &fa, NULL, first, environ) && posix_spawnp(&g_picker, second[0], &fa, NULL, second, environ)) g_picker = 0;
    posix_spawn_file_actions_destroy(&fa);
    close(p[1]);
    fcntl(p[0], F_SETFL, O_NONBLOCK);
    g_picker_out = p[0];
}

uint64_t dst_answer(uint8_t *out, size_t cap) {
    if (g_picker_out < 0) return 1;
    long r = 0;
    while (g_picker && g_picked_len < sizeof g_picked && (r = read(g_picker_out, g_picked + g_picked_len, sizeof g_picked - g_picked_len)) > 0) g_picked_len += (size_t)r;
    if (r < 0 && (errno == EAGAIN || errno == EINTR)) return 0;
    close(g_picker_out);
    g_picker_out = -1;
    if (!g_picker) return 2;
    int status = 0;
    waitpid(g_picker, &status, 0);
    if (g_picked_len && g_picked[g_picked_len - 1] == '\n') g_picked_len--;
    if (!WIFEXITED(status) || WEXITSTATUS(status) || !g_picked_len || g_picked_len > cap) return 1;
    memcpy(out, g_picked, g_picked_len);
    return 2 + g_picked_len;
}

// MARK: pictures

static void mapped(WGPUMapAsyncStatus st, WGPUStringView msg, void *ok, void *u) { (void)msg; (void)u; *(int *)ok = st == WGPUMapAsyncStatus_Success ? 1 : -1; }

// Draws the window once more, into a file.
uint64_t dst_snapshot(uint64_t host, const uint8_t *path, size_t n) {
    (void)host;
    if (!ready()) return 0;
    uint32_t w = g_conf.width, h = g_conf.height, row = (w * 4 + 255) / 256 * 256;
    Image shot = {0};
    make(&shot, g_fmt, w, h, 1, WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc);
    if (!shot.group) return 0;
    WGPUBuffer back = buffer_of(WGPUBufferUsage_MapRead, (uint64_t)row * h);
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(g_dev, NULL);
    draw_window(enc, shot.view);
    WGPUTexelCopyTextureInfo from = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    from.texture = shot.tex;
    WGPUTexelCopyBufferInfo to = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
    to.buffer = back;
    to.layout.bytesPerRow = row;
    to.layout.rowsPerImage = h;
    WGPUExtent3D size = {w, h, 1};
    wgpuCommandEncoderCopyTextureToBuffer(enc, &from, &to, &size);
    WGPUCommandBuffer cb = __real_wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    wgpuQueueSubmit(g_queue, 1, &cb);
    wgpuCommandBufferRelease(cb);
    int got = 0;
    WGPUBufferMapCallbackInfo mi = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
    mi.mode = WGPUCallbackMode_AllowSpontaneous;
    mi.callback = mapped;
    mi.userdata1 = &got;
    wgpuBufferMapAsync(back, WGPUMapMode_Read, 0, (size_t)row * h, mi);
    while (!got) wgpuDevicePoll(g_dev, true, NULL);
    const uint8_t *px = got > 0 ? wgpuBufferGetConstMappedRange(back, 0, (size_t)row * h) : NULL;
    bool ok = false;
    if (px) {
        png_image img = {.version = PNG_IMAGE_VERSION, .width = w, .height = h};
        img.format = g_fmt == WGPUTextureFormat_BGRA8UnormSrgb || g_fmt == WGPUTextureFormat_BGRA8Unorm ? PNG_FORMAT_BGRA : PNG_FORMAT_RGBA;
        char *file = text(path, n);
        ok = file && png_image_write_to_file(&img, file, 0, px, (png_int_32)row, NULL);
        free(file);
    }
    if (got > 0) wgpuBufferUnmap(back);
    wgpuBufferRelease(back);
    drop(&shot);
    return ok;
}
