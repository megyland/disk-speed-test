// The stage on Windows: an HDR layer under Blood's text, drawn with Direct3D 11 at the display's pace.
//
// Blood composes its text over whatever lies below it in the window, so the stage is a second layer there.
// Everything here runs on the UI thread, except a helper that waits for the display and the disk calls.
#include "../stage.h"
#include <windows.h>
#include <windowsx.h>
#include <d3d11.h>
#include <d3d12.h>
#include <dwmapi.h>
#include <dxgi1_6.h>
#include <errno.h>
#include <shellapi.h>
#include <time.h>
#include <wincodec.h>
#include <winternl.h>

extern void *ui_win_hwnd_for_host(uint64_t host);
extern float blood_ui_ui_scale(uint64_t host); // Below 1 on screens too small for the window.
extern uint64_t blood_ui_gpu_fence(uint64_t host, uint64_t token);
// Documented, but missing from winternl.h.
extern NTSTATUS NTAPI NtQueryInformationFile(HANDLE f, IO_STATUS_BLOCK *io, void *out, ULONG size, FILE_INFORMATION_CLASS what);

static const BYTE COVER_ALL[] = {
#embed "gen/cover_all.cso"
}, WORD_V[] = {
#embed "gen/word_v.cso"
}, SHARD_V[] = {
#embed "gen/shard_v.cso"
}, STAGE[] = {
#embed "gen/stage.cso"
}, UNDER[] = {
#embed "gen/under.cso"
}, SCENE[] = {
#embed "gen/scene.cso"
}, POST[] = {
#embed "gen/post.cso"
}, WORD_F[] = {
#embed "gen/word_f.cso"
}, SHARD_F[] = {
#embed "gen/shard_f.cso"
}, ABOVE[] = {
#embed "gen/above.cso"
};

static void drop(void *slot) {
    IUnknown **p = slot;
    if (*p) IUnknown_Release(*p);
    *p = NULL;
}

// MARK: Blood's text layer

// dcomp.h is C++ only, so its few methods used here are called by their place in the table.
#define SLOT(o, n, ...) ((HRESULT(STDMETHODCALLTYPE *)(void *__VA_OPT__(, ) __VA_ARGS__))(*(void ***)(o))[n])
#define DCOMP_COMMIT(d) SLOT(d, 3)(d)
#define DCOMP_TARGET(d, hwnd, top, out) SLOT(d, 6, HWND, BOOL, void **)(d, hwnd, top, out)
#define DCOMP_VISUAL(d, out) SLOT(d, 7, void **)(d, out)
#define DCOMP_SET_ROOT(t, v) SLOT(t, 3, void *)(t, v)
#define DCOMP_SET_CONTENT(v, c) SLOT(v, 15, void *)(v, c)

// Stands in for one of Blood's composition objects and passes everything on to the real one.
typedef struct { void *const *table; LONG refs; void *real; } Proxy;

static void *g_dcomp, *g_text;       // The real device, and the real visual that holds the text.
static IDXGISwapChain3 *g_text_chain; // Blood's.
static bool g_text_hidden;

static void *proxy_of(void *const *table, void *real) {
    Proxy *p = malloc(sizeof *p);
    if (p) *p = (Proxy){table, 1, real};
    return p;
}
static HRESULT STDMETHODCALLTYPE proxy_query(Proxy *p, REFIID iid, void **out) { return SLOT(p->real, 0, REFIID, void **)(p->real, iid, out); }
static ULONG STDMETHODCALLTYPE proxy_ref(Proxy *p) { return (ULONG)InterlockedIncrement(&p->refs); }
static ULONG STDMETHODCALLTYPE proxy_release(Proxy *p) {
    ULONG left = (ULONG)InterlockedDecrement(&p->refs);
    if (left) return left;
    if (p->real == g_text) { g_text = NULL; g_text_chain = NULL; }
    IUnknown_Release((IUnknown *)p->real);
    free(p);
    return 0;
}
static HRESULT STDMETHODCALLTYPE proxy_commit(Proxy *p) { return DCOMP_COMMIT(p->real); }
static HRESULT STDMETHODCALLTYPE proxy_unused(void) { return E_NOTIMPL; }
static HRESULT STDMETHODCALLTYPE proxy_set_root(Proxy *p, Proxy *visual) { return DCOMP_SET_ROOT(p->real, visual ? visual->real : NULL); }
static HRESULT STDMETHODCALLTYPE proxy_set_content(Proxy *p, void *chain) {
    g_text = p->real;
    g_text_chain = chain;
    return g_text_hidden ? S_OK : DCOMP_SET_CONTENT(p->real, chain);
}
static HRESULT proxied(void *const *table, HRESULT hr, void **out) {
    if (FAILED(hr)) return hr;
    void *real = *out;
    *out = proxy_of(table, real);
    if (*out) return hr;
    IUnknown_Release((IUnknown *)real);
    return E_OUTOFMEMORY;
}
static HRESULT STDMETHODCALLTYPE proxy_target(Proxy *p, HWND hwnd, BOOL top, void **out) {
    static void *const TABLE[] = {proxy_query, proxy_ref, proxy_release, proxy_set_root};
    return proxied(TABLE, DCOMP_TARGET(p->real, hwnd, top, out), out);
}
static HRESULT STDMETHODCALLTYPE proxy_visual(Proxy *p, void **out) {
    static void *const TABLE[] = {proxy_query, proxy_ref, proxy_release, [3 ... 14] = proxy_unused, proxy_set_content};
    return proxied(TABLE, DCOMP_VISUAL(p->real, out), out);
}

// Blood's window calls this instead of dcomp.dll, since a program's own functions link first. It is how
// the stage learns which layer is the text: to hide it during the easter egg, and to put it in pictures.
HRESULT WINAPI DCompositionCreateDevice(IUnknown *dxgi, REFIID iid, void **out) {
    static void *const TABLE[] = {proxy_query, proxy_ref, proxy_release, proxy_commit, proxy_unused, proxy_unused, proxy_target, proxy_visual};
    HMODULE lib = LoadLibraryExW(L"dcomp.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HRESULT(WINAPI *real)(IUnknown *, REFIID, void **) = lib ? (void *)GetProcAddress(lib, "DCompositionCreateDevice") : NULL;
    if (!real) return E_NOTIMPL;
    HRESULT hr = real(dxgi, iid, out);
    if (SUCCEEDED(hr) && !g_dcomp) { g_dcomp = *out; IUnknown_AddRef((IUnknown *)g_dcomp); }
    return proxied(TABLE, hr, out);
}

static void hide_text(bool hidden) {
    if (g_text_hidden == hidden || !g_text) return;
    g_text_hidden = hidden;
    DCOMP_SET_CONTENT(g_text, hidden ? NULL : g_text_chain);
    DCOMP_COMMIT(g_dcomp);
}

// MARK: state

typedef struct { ID3D11Texture2D *tex; ID3D11ShaderResourceView *srv; ID3D11RenderTargetView *rtv; } Image;
// A swap chain on a layer of its own window or of the app's.
typedef struct { IDXGISwapChain2 *chain; ID3D11RenderTargetView *rtv; void *target, *visual; UINT w, h; } Layer;

static Anim g_anim;
static Target g_target;
static StepFn g_step; // `step` in stage.blood
static wchar_t *g_script; // The easter egg's words, one a line.
static uint64_t g_host;
static HWND g_hwnd, g_ear, g_over_hwnd; // `g_ear` hears when the display is ready.
static WNDPROC g_theirs;
static HANDLE g_go;
static HANDLE volatile g_display; // What the helper waits on before each frame; NULL to not wait.
static bool g_running, g_look;
static LONGLONG g_last;
static float g_paper = 1; // SDR white, in scRGB's units of 80 nits.
static RECT g_over_at;

// Everything on the graphics card, so a lost device is dropped whole and made again.
static struct {
    ID3D11Device *dev;
    ID3D11DeviceContext *ctx;
    ID3D11VertexShader *cover_all, *word_v, *shard_v;
    ID3D11PixelShader *stage, *under, *scene, *post, *word_f, *shard_f, *above;
    ID3D11Buffer *anim, *view, *paper, *mesh;
    ID3D11ShaderResourceView *anim_srv;
    ID3D11SamplerState *sampler;
    ID3D11BlendState *over;
    ID3D11InputLayout *corners;
    // From here on, only while the easter egg runs.
    Image ui, atlas, a, b, c;
} g;
static Layer g_main, g_over;
static UINT g_corners;
static bool g_settled;

static bool is_showing(void) { return g_anim.show.clock > 0; }
static float scale(void) { return (float)GetDpiForWindow(g_hwnd) / 96 * blood_ui_ui_scale(g_host); }

// MARK: drawing

static void drop_image(Image *i) { drop(&i->srv); drop(&i->rtv); drop(&i->tex); }

static bool make(Image *i, DXGI_FORMAT format, UINT w, UINT h, UINT mips, const void *px, UINT row) {
    drop_image(i);
    D3D11_TEXTURE2D_DESC d = {w, h, mips, 1, format, {1, 0}, D3D11_USAGE_DEFAULT, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET,
                              0, mips > 1 ? D3D11_RESOURCE_MISC_GENERATE_MIPS : 0};
    if (FAILED(ID3D11Device_CreateTexture2D(g.dev, &d, NULL, &i->tex))) return false;
    if (px) ID3D11DeviceContext_UpdateSubresource(g.ctx, (ID3D11Resource *)i->tex, 0, NULL, px, row, 0);
    return SUCCEEDED(ID3D11Device_CreateShaderResourceView(g.dev, (ID3D11Resource *)i->tex, NULL, &i->srv)) &&
           SUCCEEDED(ID3D11Device_CreateRenderTargetView(g.dev, (ID3D11Resource *)i->tex, NULL, &i->rtv));
}

static bool fit(Image *i, UINT w, UINT h) {
    D3D11_TEXTURE2D_DESC d = {0};
    if (i->tex) ID3D11Texture2D_GetDesc(i->tex, &d);
    return (d.Width == w && d.Height == h) || make(i, DXGI_FORMAT_R16G16B16A16_FLOAT, w, h, 1, NULL, 0);
}

static ID3D11Buffer *buffer_of(UINT bind, UINT misc, const void *data, UINT size) {
    D3D11_BUFFER_DESC d = {size, D3D11_USAGE_DEFAULT, bind, 0, misc, 0};
    D3D11_SUBRESOURCE_DATA from = {data};
    ID3D11Buffer *b = NULL;
    ID3D11Device_CreateBuffer(g.dev, &d, data ? &from : NULL, &b);
    return b;
}

static void send(ID3D11Buffer *b, const void *data) { ID3D11DeviceContext_UpdateSubresource(g.ctx, (ID3D11Resource *)b, 0, NULL, data, 0, 0); }

static void aim(ID3D11RenderTargetView *to, UINT w, UINT h, bool clear) {
    D3D11_VIEWPORT port = {0, 0, (float)w, (float)h, 0, 1};
    ID3D11DeviceContext_OMSetRenderTargets(g.ctx, 1, &to, NULL);
    ID3D11DeviceContext_RSSetViewports(g.ctx, 1, &port);
    if (clear) ID3D11DeviceContext_ClearRenderTargetView(g.ctx, to, (float[4]){0});
}

static void draw(ID3D11VertexShader *vs, ID3D11PixelShader *ps, const Image *from, UINT vertices, UINT copies) {
    bool full = vs == g.cover_all;
    ID3D11ShaderResourceView *none = NULL;
    ID3D11DeviceContext_VSSetShader(g.ctx, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(g.ctx, ps, NULL, 0);
    // Premultiplied over, for the pieces; the full-window passes replace everything.
    ID3D11DeviceContext_OMSetBlendState(g.ctx, full ? NULL : g.over, NULL, 0xFFFFFFFF);
    ID3D11DeviceContext_IASetInputLayout(g.ctx, vs == g.shard_v ? g.corners : NULL);
    ID3D11DeviceContext_IASetPrimitiveTopology(g.ctx, vs == g.word_v ? D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP : D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    if (from) ID3D11DeviceContext_PSSetShaderResources(g.ctx, 1, 1, &from->srv);
    ID3D11DeviceContext_DrawInstanced(g.ctx, vertices, copies, 0, 0);
    ID3D11DeviceContext_PSSetShaderResources(g.ctx, 1, 1, &none);
}

static void fill(ID3D11PixelShader *ps, const Image *from, ID3D11RenderTargetView *to, UINT w, UINT h) {
    aim(to, w, h, false);
    draw(g.cover_all, ps, from, 3, 1);
}

static void send_all(void) {
    send(g.anim, &g_anim);
    send(g.paper, (float[4]){g_paper});
    ID3D11Buffer *b[] = {g.view, g.paper};
    ID3D11DeviceContext_VSSetShaderResources(g.ctx, 0, 1, &g.anim_srv);
    ID3D11DeviceContext_PSSetShaderResources(g.ctx, 0, 1, &g.anim_srv);
    ID3D11DeviceContext_VSSetConstantBuffers(g.ctx, 3, 2, b);
    ID3D11DeviceContext_PSSetConstantBuffers(g.ctx, 3, 2, b);
    ID3D11DeviceContext_PSSetSamplers(g.ctx, 2, 1, &g.sampler);
}

static bool make_layer(Layer *l, HWND hwnd, UINT w, UINT h) {
    IDXGIDevice *dxgi = NULL;
    IDXGIAdapter *gpu = NULL;
    IDXGIFactory2 *factory = NULL;
    IDXGISwapChain1 *chain = NULL;
    // Linear with sRGB's primaries, and free to go past white: Windows shows what the screen can.
    DXGI_SWAP_CHAIN_DESC1 d = {w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, FALSE, {1, 0}, DXGI_USAGE_RENDER_TARGET_OUTPUT, 2, DXGI_SCALING_STRETCH,
                               DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, DXGI_ALPHA_MODE_PREMULTIPLIED, DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT};
    bool ok = SUCCEEDED(ID3D11Device_QueryInterface(g.dev, &IID_IDXGIDevice, (void **)&dxgi)) && SUCCEEDED(IDXGIDevice_GetAdapter(dxgi, &gpu)) &&
              SUCCEEDED(IDXGIAdapter_GetParent(gpu, &IID_IDXGIFactory2, (void **)&factory)) &&
              SUCCEEDED(IDXGIFactory2_CreateSwapChainForComposition(factory, (IUnknown *)g.dev, &d, NULL, &chain)) &&
              SUCCEEDED(IDXGISwapChain1_QueryInterface(chain, &IID_IDXGISwapChain2, (void **)&l->chain)) &&
              SUCCEEDED(DCOMP_TARGET(g_dcomp, hwnd, FALSE, &l->target)) && SUCCEEDED(DCOMP_VISUAL(g_dcomp, &l->visual)) &&
              SUCCEEDED(DCOMP_SET_CONTENT(l->visual, l->chain)) && SUCCEEDED(DCOMP_SET_ROOT(l->target, l->visual)) && SUCCEEDED(DCOMP_COMMIT(g_dcomp));
    drop(&chain); drop(&factory); drop(&gpu); drop(&dxgi);
    if (ok) IDXGISwapChain2_SetMaximumFrameLatency(l->chain, 1);
    return ok;
}

static void drop_layer(Layer *l) {
    drop(&l->rtv); drop(&l->visual); drop(&l->target); drop(&l->chain);
    l->w = l->h = 0;
}

static bool size_layer(Layer *l, UINT w, UINT h) {
    if (l->rtv && l->w == w && l->h == h) return true;
    drop(&l->rtv);
    ID3D11DeviceContext_OMSetRenderTargets(g.ctx, 0, NULL, NULL);
    ID3D11Texture2D *back = NULL;
    if (SUCCEEDED(IDXGISwapChain2_ResizeBuffers(l->chain, 0, w, h, DXGI_FORMAT_UNKNOWN, DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT)) &&
        SUCCEEDED(IDXGISwapChain2_GetBuffer(l->chain, 0, &IID_ID3D11Texture2D, (void **)&back)))
        ID3D11Device_CreateRenderTargetView(g.dev, (ID3D11Resource *)back, NULL, &l->rtv);
    drop(&back);
    l->w = w;
    l->h = h;
    return l->rtv;
}

static void drop_all(void) {
    HANDLE old = g_display;
    g_display = NULL;
    if (old) CloseHandle(old);
    drop_layer(&g_over);
    drop_layer(&g_main);
    if (g.ctx) ID3D11DeviceContext_ClearState(g.ctx);
    for (size_t i = sizeof g / sizeof(void *); i--;) drop((void **)&g + i);
}

#define VS(name, code) ID3D11Device_CreateVertexShader(g.dev, code, sizeof code, NULL, &g.name)
#define PS(name, code) ID3D11Device_CreatePixelShader(g.dev, code, sizeof code, NULL, &g.name)

static bool make_all(void) {
    if (g.dev) return true;
    if (FAILED(D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, D3D11_CREATE_DEVICE_BGRA_SUPPORT, NULL, 0, D3D11_SDK_VERSION, &g.dev, NULL, &g.ctx)) &&
        FAILED(D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_WARP, NULL, D3D11_CREATE_DEVICE_BGRA_SUPPORT, NULL, 0, D3D11_SDK_VERSION, &g.dev, NULL, &g.ctx)))
        return false;
    HRESULT bad = VS(cover_all, COVER_ALL) | VS(word_v, WORD_V) | VS(shard_v, SHARD_V) | PS(stage, STAGE) | PS(under, UNDER) | PS(scene, SCENE) |
                  PS(post, POST) | PS(word_f, WORD_F) | PS(shard_f, SHARD_F) | PS(above, ABOVE);
    g.anim = buffer_of(D3D11_BIND_SHADER_RESOURCE, D3D11_RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS, NULL, sizeof(Anim));
    g.view = buffer_of(D3D11_BIND_CONSTANT_BUFFER, 0, NULL, 32);
    g.paper = buffer_of(D3D11_BIND_CONSTANT_BUFFER, 0, NULL, 16);
    D3D11_SHADER_RESOURCE_VIEW_DESC raw = {.Format = DXGI_FORMAT_R32_TYPELESS, .ViewDimension = D3D11_SRV_DIMENSION_BUFFEREX,
                                           .BufferEx = {0, sizeof(Anim) / 4, D3D11_BUFFEREX_SRV_FLAG_RAW}};
    if (g.anim) bad |= ID3D11Device_CreateShaderResourceView(g.dev, (ID3D11Resource *)g.anim, &raw, &g.anim_srv);
    D3D11_SAMPLER_DESC sd = {D3D11_FILTER_MIN_MAG_MIP_LINEAR, D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_CLAMP,
                             .ComparisonFunc = D3D11_COMPARISON_NEVER, .MaxLOD = D3D11_FLOAT32_MAX};
    bad |= ID3D11Device_CreateSamplerState(g.dev, &sd, &g.sampler);
    D3D11_BLEND_DESC bd = {.RenderTarget[0] = {TRUE, D3D11_BLEND_ONE, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_OP_ADD, D3D11_BLEND_ONE,
                                               D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_OP_ADD, D3D11_COLOR_WRITE_ENABLE_ALL}};
    bad |= ID3D11Device_CreateBlendState(g.dev, &bd, &g.over);
    D3D11_INPUT_ELEMENT_DESC at[4];
    for (UINT i = 0; i < 4; i++)
        at[i] = (D3D11_INPUT_ELEMENT_DESC){"LOC", i, i < 2 ? DXGI_FORMAT_R32G32_FLOAT : DXGI_FORMAT_R32_FLOAT, 0, (UINT[]){0, 8, 16, 20}[i], D3D11_INPUT_PER_VERTEX_DATA, 0};
    bad |= ID3D11Device_CreateInputLayout(g.dev, at, 4, SHARD_V, sizeof SHARD_V, &g.corners);
    RECT r;
    GetClientRect(g_hwnd, &r);
    if (bad || !g.anim_srv || !g.view || !g.paper || !make_layer(&g_main, g_hwnd, (UINT)max(r.right, 1), (UINT)max(r.bottom, 1))) {
        drop_all();
        return false;
    }
    g_display = IDXGISwapChain2_GetFrameLatencyWaitableObject(g_main.chain);
    return true;
}

// How bright this screen's white is, and how much brighter it can go.
static void look_at_display(void) {
    g_look = false;
    g_paper = 1;
    g_anim.headroom = 1;
    HMONITOR on = MonitorFromWindow(g_hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFOEXW mon = {.cbSize = sizeof mon};
    GetMonitorInfoW(on, (MONITORINFO *)&mon);
    float nits = 80, most = 0;
    UINT np = 0, nm = 0;
    if (!GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &np, &nm)) {
        DISPLAYCONFIG_PATH_INFO *path = calloc(np + 1, sizeof *path);
        DISPLAYCONFIG_MODE_INFO *mode = calloc(nm + 1, sizeof *mode);
        if (path && mode && !QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &np, path, &nm, mode, NULL)) for (UINT i = 0; i < np; i++) {
            DISPLAYCONFIG_SOURCE_DEVICE_NAME name = {.header = {DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof name, path[i].sourceInfo.adapterId, path[i].sourceInfo.id}};
            DISPLAYCONFIG_SDR_WHITE_LEVEL white = {.header = {DISPLAYCONFIG_DEVICE_INFO_GET_SDR_WHITE_LEVEL, sizeof white, path[i].targetInfo.adapterId, path[i].targetInfo.id}};
            if (DisplayConfigGetDeviceInfo(&name.header) || wcscmp(name.viewGdiDeviceName, mon.szDevice)) continue;
            if (!DisplayConfigGetDeviceInfo(&white.header)) nits = (float)white.SDRWhiteLevel * 80 / 1000;
        }
        free(path);
        free(mode);
    }
    // A fresh factory each time: an old one keeps describing the displays as they were.
    IDXGIFactory1 *factory = NULL;
    CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&factory);
    IDXGIAdapter1 *gpu = NULL;
    for (UINT i = 0; factory && SUCCEEDED(IDXGIFactory1_EnumAdapters1(factory, i, &gpu)); i++) {
        IDXGIOutput *out = NULL;
        for (UINT k = 0; SUCCEEDED(IDXGIAdapter1_EnumOutputs(gpu, k, &out)); k++) {
            IDXGIOutput6 *out6 = NULL;
            DXGI_OUTPUT_DESC1 d;
            if (SUCCEEDED(IDXGIOutput_QueryInterface(out, &IID_IDXGIOutput6, (void **)&out6)) && SUCCEEDED(IDXGIOutput6_GetDesc1(out6, &d)) &&
                d.Monitor == on && d.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020) most = d.MaxLuminance;
            drop(&out6);
            drop(&out);
        }
        drop(&gpu);
    }
    drop(&factory);
    if (most <= 0) return;
    g_paper = nits / 80;
    g_anim.headroom = fmaxf(most / nits, 1);
}

// MARK: Blood's text as a picture

// Copies what the text layer shows now. The caller frees it.
static uint8_t *text_pixels(UINT *w, UINT *h) {
    if (!g_text_chain) return NULL;
    // Blood's last frame may still be on its way to the graphics card.
    for (uint64_t token = blood_ui_gpu_fence(g_host, 0); token && blood_ui_gpu_fence(g_host, token);) Sleep(1);
    uint8_t *px = NULL;
    DXGI_SWAP_CHAIN_DESC1 d;
    ID3D12Device *dev = NULL;
    ID3D12Resource *from = NULL, *to = NULL;
    ID3D12CommandQueue *queue = NULL;
    ID3D12CommandAllocator *alloc = NULL;
    ID3D12GraphicsCommandList *list = NULL;
    ID3D12Fence *fence = NULL;
    IDXGISwapChain3_GetDesc1(g_text_chain, &d);
    UINT shown = (IDXGISwapChain3_GetCurrentBackBufferIndex(g_text_chain) + d.BufferCount - 1) % d.BufferCount;
    UINT row = (d.Width * 4 + 255) / 256 * 256;
    D3D12_COMMAND_QUEUE_DESC qd = {D3D12_COMMAND_LIST_TYPE_DIRECT};
    D3D12_HEAP_PROPERTIES heap = {.Type = D3D12_HEAP_TYPE_READBACK};
    D3D12_RESOURCE_DESC bd = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER, .Width = (UINT64)row * d.Height, .Height = 1, .DepthOrArraySize = 1,
                              .MipLevels = 1, .SampleDesc = {1, 0}, .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    if (SUCCEEDED(IDXGISwapChain3_GetBuffer(g_text_chain, shown, &IID_ID3D12Resource, (void **)&from)) &&
        SUCCEEDED(ID3D12Resource_GetDevice(from, &IID_ID3D12Device, (void **)&dev)) &&
        SUCCEEDED(ID3D12Device_CreateCommandQueue(dev, &qd, &IID_ID3D12CommandQueue, (void **)&queue)) &&
        SUCCEEDED(ID3D12Device_CreateCommandAllocator(dev, qd.Type, &IID_ID3D12CommandAllocator, (void **)&alloc)) &&
        SUCCEEDED(ID3D12Device_CreateCommandList(dev, 0, qd.Type, alloc, NULL, &IID_ID3D12GraphicsCommandList, (void **)&list)) &&
        SUCCEEDED(ID3D12Device_CreateFence(dev, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence)) &&
        SUCCEEDED(ID3D12Device_CreateCommittedResource(dev, &heap, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_COPY_DEST, NULL, &IID_ID3D12Resource, (void **)&to))) {
        D3D12_RESOURCE_BARRIER turn = {.Transition = {from, 0, D3D12_RESOURCE_STATE_PRESENT, D3D12_RESOURCE_STATE_COPY_SOURCE}};
        D3D12_TEXTURE_COPY_LOCATION src = {from, D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX}, dst = {to, D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
        dst.PlacedFootprint.Footprint = (D3D12_SUBRESOURCE_FOOTPRINT){d.Format, d.Width, d.Height, 1, row};
        ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &turn);
        ID3D12GraphicsCommandList_CopyTextureRegion(list, &dst, 0, 0, 0, &src, NULL);
        turn.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
        turn.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
        ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &turn);
        ID3D12GraphicsCommandList_Close(list);
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, (ID3D12CommandList **)&list);
        uint8_t *seen = NULL;
        // Without an event, this returns once the copy is done.
        if (SUCCEEDED(ID3D12CommandQueue_Signal(queue, fence, 1)) && SUCCEEDED(ID3D12Fence_SetEventOnCompletion(fence, 1, NULL)) &&
            SUCCEEDED(ID3D12Resource_Map(to, 0, NULL, (void **)&seen)) && (px = malloc((size_t)d.Width * d.Height * 4)))
            for (UINT y = 0; y < d.Height; y++) memcpy(px + (size_t)y * d.Width * 4, seen + (size_t)y * row, d.Width * 4);
    }
    drop(&fence); drop(&list); drop(&alloc); drop(&queue); drop(&to); drop(&from); drop(&dev);
    *w = d.Width;
    *h = d.Height;
    return px;
}

static bool grab_text(void) {
    UINT w, h;
    uint8_t *px = text_pixels(&w, &h);
    bool ok = px && make(&g.ui, DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, w, h, 1, px, w * 4);
    free(px);
    return ok;
}

// MARK: the easter egg

// Draws the easter egg's words, a line per row, in the system's heaviest sans.
static bool draw_atlas(void) {
    enum { W = 1024, ROW = 160, H = ROW * LINES };
    BITMAPINFO info = {.bmiHeader = {sizeof info.bmiHeader, W, -H, 1, 32, BI_RGB}};
    uint8_t *px = NULL, *ink = malloc(W * H);
    HDC dc = CreateCompatibleDC(NULL);
    HBITMAP bmp = CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)&px, NULL, 0);
    if (bmp && ink) {
        HGDIOBJ old = SelectObject(dc, bmp);
        SetTextColor(dc, RGB(255, 255, 255));
        SetBkMode(dc, TRANSPARENT);
        const wchar_t *line = g_script ? g_script : L"";
        for (int i = 0; i < LINES && *line; i++) {
            int n = (int)wcscspn(line, L"\n");
            // Lines wider than the atlas shrink to fit.
            for (int size = 100; size > 8; size -= 4) {
                HFONT font = CreateFontW(-size, 0, 0, 0, FW_BLACK, 0, 0, 0, DEFAULT_CHARSET, 0, 0, ANTIALIASED_QUALITY, 0, L"Segoe UI Black");
                HGDIOBJ before = SelectObject(dc, font);
                SIZE box;
                GetTextExtentPoint32W(dc, line, n, &box);
                bool fits = box.cx <= 940;
                if (fits) TextOutW(dc, (W - box.cx) / 2, ROW * i + (ROW - box.cy) / 2, line, n);
                SelectObject(dc, before);
                DeleteObject(font);
                if (fits) break;
            }
            line += n + (line[n] == L'\n');
        }
        GdiFlush();
        for (size_t i = 0; i < W * H; i++) ink[i] = px[i * 4];
        SelectObject(dc, old);
    }
    bool ok = bmp && ink && make(&g.atlas, DXGI_FORMAT_R8_UNORM, W, H, 6, ink, W);
    if (ok) ID3D11DeviceContext_GenerateMips(g.ctx, g.atlas.srv);
    if (bmp) DeleteObject(bmp);
    DeleteDC(dc);
    free(ink);
    return ok;
}

// A see-through window over this one, so pieces can fall past its edges.
static void open_overlay(void) {
    float s = scale();
    RECT me;
    GetClientRect(g_hwnd, &me);
    MapWindowPoints(g_hwnd, NULL, (POINT *)&me, 2);
    MONITORINFO mon = {.cbSize = sizeof mon};
    GetMonitorInfoW(MonitorFromWindow(g_hwnd, MONITOR_DEFAULTTONEAREST), &mon);
    RECT want = {me.left - (LONG)(420 * s), mon.rcMonitor.top, me.right + (LONG)(420 * s), mon.rcMonitor.bottom};
    if (!IntersectRect(&g_over_at, &want, &mon.rcMonitor)) return;
    UINT w = (UINT)(g_over_at.right - g_over_at.left), h = (UINT)(g_over_at.bottom - g_over_at.top);
    g_over_hwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP | WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, L"Static", L"",
                                  WS_POPUP, g_over_at.left, g_over_at.top, (int)w, (int)h, g_hwnd, NULL, NULL, NULL);
    if (!g_over_hwnd) return;
    if (make_layer(&g_over, g_over_hwnd, w, h) && size_layer(&g_over, w, h) && fit(&g.c, w, h)) {
        aim(g_over.rtv, w, h, true);
        IDXGISwapChain2_Present(g_over.chain, 0, 0);
        ShowWindow(g_over_hwnd, SW_SHOWNOACTIVATE);
        return;
    }
    drop_layer(&g_over);
    DestroyWindow(g_over_hwnd);
    g_over_hwnd = NULL;
}

// Turns the window into thin air, or back. It keeps the keyboard.
static void vanish(bool gone) {
    LONG_PTR ex = GetWindowLongPtrW(g_hwnd, GWL_EXSTYLE);
    if (!(ex & WS_EX_LAYERED) == !gone) return;
    SetWindowLongPtrW(g_hwnd, GWL_EXSTYLE, gone ? ex | WS_EX_LAYERED : ex & ~WS_EX_LAYERED);
    if (gone) SetLayeredWindowAttributes(g_hwnd, 0, 0, LWA_ALPHA);
}

static void close_show(void) {
    if (!g.ui.tex) return;
    vanish(false);
    hide_text(false);
    if (g_over_hwnd) DestroyWindow(g_over_hwnd);
    g_over_hwnd = NULL;
    drop_layer(&g_over);
    drop_image(&g.ui); drop_image(&g.atlas); drop_image(&g.a); drop_image(&g.b); drop_image(&g.c);
    drop(&g.mesh);
}

static bool open_show(void) {
    if (!g.mesh) {
        if (!grab_text() || !draw_atlas()) return false;
        size_t n = 0;
        Shard *glass = cut_glass(&g_anim, &n);
        if (!glass) return false;
        g.mesh = buffer_of(D3D11_BIND_VERTEX_BUFFER, 0, glass, (UINT)(n * sizeof(Shard)));
        g_corners = (UINT)n;
        free(glass);
        g_settled = false;
    }
    if (!g.mesh || !fit(&g.a, g_main.w, g_main.h) || !fit(&g.b, g_main.w, g_main.h)) return false;
    hide_text(true);
    // Again once the window has caught up: starting the show may have stopped a test.
    if (!g_settled && g_anim.show.clock > 0.25f) { grab_text(); g_settled = true; }
    // During the silent stare at 16 s: opening it costs a few frames, and nothing is moving then.
    if (g_anim.show.clock > 16.2f && !g_over_hwnd) open_overlay();
    vanish(g_anim.show.broken > 0 && g_over_hwnd);
    return g.ui.srv;
}

static void words(void) { draw(g.word_v, g.word_f, &g.atlas, 4, LINES); }

// Glass and words. `view` is where the window sits in the target: x, y, target width, target height.
static void glass(const Image *to, UINT w, UINT h, const float *view) {
    send(g.view, view);
    ID3D11DeviceContext_IASetVertexBuffers(g.ctx, 0, 1, &g.mesh, &(UINT){sizeof(Shard)}, &(UINT){0});
    aim(to->rtv, w, h, true);
    draw(g.shard_v, g.shard_f, &g.b, g_corners, 1);
    words();
}

static void draw_show(void) {
    UINT w = g_main.w, h = g_main.h;
    const Show *s = &g_anim.show;
    float here[8] = {0, 0, g_anim.w, g_anim.h};
    fill(g.scene, &g.ui, g.a.rtv, w, h);
    fill(g.post, &g.a, g.b.rtv, w, h);
    if (s->broken > 0 && g_over_hwnd) {
        float k = scale();
        POINT me = {0, 0};
        ClientToScreen(g_hwnd, &me);
        float view[8] = {(float)(me.x - g_over_at.left) / k, (float)(me.y - g_over_at.top) / k, (float)g_over.w / k, (float)g_over.h / k};
        glass(&g.c, g_over.w, g_over.h, view);
        fill(g.above, &g.c, g_over.rtv, g_over.w, g_over.h);
        aim(g_main.rtv, w, h, true);
        return;
    }
    const Image *last = &g.b;
    if (s->crack > 0) {
        glass(&g.a, w, h, here);
        last = &g.a;
    } else {
        send(g.view, here);
        aim(g.b.rtv, w, h, false);
        words();
    }
    fill(g.above, last, g_main.rtv, w, h);
}

// MARK: frames

static void wake(void) {
    if (!g_step || g_running) return;
    g_running = true;
    g_last = 0;
    g_look = true;
    SetEvent(g_go);
}

static void frame(void) {
    RECT r;
    // Minimized: look again in a while instead of drawing frames nobody sees.
    if (!g_hwnd) return;
    if (IsIconic(g_hwnd) || !GetClientRect(g_hwnd, &r) || r.right <= 0 || r.bottom <= 0) { SetTimer(g_ear, 1, 250, NULL); return; }
    if (!make_all() || !size_layer(&g_main, (UINT)r.right, (UINT)r.bottom)) { close_show(); drop_all(); SetTimer(g_ear, 1, 1000, NULL); return; }
    g_anim.w = (float)r.right / scale();
    g_anim.h = (float)r.bottom / scale();
    if (g_look) look_at_display();
    LARGE_INTEGER now, rate;
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&rate);
    float dt = g_last ? (float)((double)(now.QuadPart - g_last) / (double)rate.QuadPart) : 1.0f / 120;
    g_last = now.QuadPart;
    bool busy = g_step(&g_anim, &g_target, dt) != 0;
    g_target.ripple = g_target.show = 0;
    send_all();
    if (is_showing() && open_show()) draw_show();
    else {
        close_show();
        fill(g.under, NULL, g_main.rtv, g_main.w, g_main.h);
    }
    if (g_over_hwnd) IDXGISwapChain2_Present(g_over.chain, 0, 0);
    HRESULT hr = IDXGISwapChain2_Present(g_main.chain, 1, 0);
    if (FAILED(hr)) { close_show(); drop_all(); busy = true; }
    g_running = busy;
    if (busy) SetEvent(g_go);
}

// Tells the UI thread when the display is ready for another frame.
static DWORD WINAPI wait_for_display(void *unused) {
    (void)unused;
    for (;;) {
        WaitForSingleObject(g_go, INFINITE);
        HANDLE h = g_display;
        if (h) WaitForSingleObjectEx(h, 250, TRUE);
        PostMessageW(g_ear, WM_APP, 0, 0);
    }
}

static LRESULT CALLBACK hear(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_TIMER) KillTimer(hwnd, wp);
    if (msg == WM_TIMER || msg == WM_APP) { frame(); return 0; }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static LRESULT CALLBACK listen(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_MOUSEMOVE: case WM_LBUTTONDOWN: case WM_LBUTTONUP:
        move_mouse(&g_anim, (float)GET_X_LPARAM(lp) / scale(), (float)GET_Y_LPARAM(lp) / scale());
        if (msg != WM_MOUSEMOVE) g_anim.down = msg == WM_LBUTTONDOWN;
        wake();
        break;
    case WM_SIZE: case WM_DPICHANGED: case WM_DISPLAYCHANGE: case WM_EXITSIZEMOVE:
        g_look = true;
        wake();
        break;
    case WM_NCDESTROY:
        close_show();
        g_hwnd = NULL;
        drop_all();
    }
    return CallWindowProcW(g_theirs, hwnd, msg, wp, lp);
}

uint64_t dst_attach(uint64_t host, StepFn step) {
    if (g_hwnd) return 1;
    HWND hwnd = ui_win_hwnd_for_host(host);
    if (!hwnd || !g_dcomp) return 0;
    srand((unsigned)time(NULL));
    g_host = host;
    g_hwnd = hwnd;
    HINSTANCE app = GetModuleHandleW(NULL);
    // The layout is fixed, like the original's.
    SetWindowLongPtrW(hwnd, GWL_STYLE, GetWindowLongPtrW(hwnd, GWL_STYLE) & ~(WS_THICKFRAME | WS_MAXIMIZEBOX));
    SetWindowPos(hwnd, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    // Windows cut the window off at the screen's edge when it opened, before Blood shrank the contents.
    if (blood_ui_ui_scale(host) < 1) {
        RECT want = {0, 0, lroundf(720 * scale()), lroundf(732 * scale())};
        MONITORINFO mon = {.cbSize = sizeof mon};
        AdjustWindowRectExForDpi(&want, (DWORD)GetWindowLongPtrW(hwnd, GWL_STYLE), FALSE, (DWORD)GetWindowLongPtrW(hwnd, GWL_EXSTYLE), GetDpiForWindow(hwnd));
        GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mon);
        LONG w = want.right - want.left, h = want.bottom - want.top;
        SetWindowPos(hwnd, NULL, (mon.rcWork.left + mon.rcWork.right - w) / 2, max(mon.rcWork.top, (mon.rcWork.top + mon.rcWork.bottom - h) / 2), w, h,
                     SWP_NOZORDER | SWP_NOACTIVATE);
    }
    // The title bar continues the panel's top edge, and nothing lies behind the stage but the desktop.
    DwmSetWindowAttribute(hwnd, DWMWA_CAPTION_COLOR, &(COLORREF){RGB(38, 38, 38)}, sizeof(COLORREF));
    DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, &(int){DWMSBT_NONE}, sizeof(int));
    for (int big = 0; big < 2; big++) {
        int side = GetSystemMetricsForDpi(big ? SM_CXICON : SM_CXSMICON, GetDpiForWindow(hwnd));
        HANDLE icon = LoadImageW(app, MAKEINTRESOURCEW(1), IMAGE_ICON, side, side, 0);
        if (icon) SendMessageW(hwnd, WM_SETICON, big ? ICON_BIG : ICON_SMALL, (LPARAM)icon);
    }
    WNDCLASSW ear = {.lpfnWndProc = hear, .hInstance = app, .lpszClassName = L"DiskSpeedEar"};
    RegisterClassW(&ear);
    g_ear = CreateWindowExW(0, ear.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, app, NULL);
    g_go = CreateEventW(NULL, FALSE, FALSE, NULL);
    HANDLE helper = g_ear && g_go ? CreateThread(NULL, 0, wait_for_display, NULL, 0, NULL) : NULL;
    if (!helper) { g_hwnd = NULL; return 0; }
    CloseHandle(helper);
    g_theirs = (WNDPROC)SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)listen);
    g_step = step;
    wake();
    return 1;
}

// MARK: what the app asks for

void dst_set(const Target *t) { merge_target(&g_target, t); wake(); }

uint64_t dst_showing(void) { return is_showing(); }

static wchar_t *wide(const uint8_t *p, size_t n) {
    int len = MultiByteToWideChar(CP_UTF8, 0, (const char *)p, (int)n, NULL, 0);
    wchar_t *w = calloc((size_t)len + 1, sizeof *w);
    if (w) MultiByteToWideChar(CP_UTF8, 0, (const char *)p, (int)n, w, len);
    return w;
}

// Whole characters only. Returns the length.
static size_t narrow(const wchar_t *w, uint8_t *out, size_t cap) {
    int n = (int)wcslen(w);
    while (n && WideCharToMultiByte(CP_UTF8, 0, w, n, NULL, 0, NULL, NULL) > (int)cap) n--;
    return n ? (size_t)WideCharToMultiByte(CP_UTF8, 0, w, n, (char *)out, (int)cap, NULL, NULL) : 0;
}

void dst_script(const uint8_t *p, size_t n) { free(g_script); g_script = wide(p, n); }

uint64_t dst_folder(uint8_t *out, size_t cap) {
    wchar_t dir[MAX_PATH + 1];
    return GetTempPathW(MAX_PATH + 1, dir) ? narrow(dir, out, cap) : 0;
}

// Only looks at the letters, so a network drive that has gone away cannot hold it up.
uint64_t dst_disks(void) {
    uint64_t there = GetLogicalDrives();
    for (int i = 0; i < 26; i++) {
        UINT kind = GetDriveTypeW((wchar_t[]){(wchar_t)(L'A' + i), L':', L'\\', 0});
        if (kind != DRIVE_FIXED && kind != DRIVE_REMOVABLE && kind != DRIVE_REMOTE && kind != DRIVE_RAMDISK) there &= ~(1ull << i);
    }
    return there;
}

// Blood has its own pickers on Windows.
void dst_ask(uint64_t save, const uint8_t *dir, size_t n) { (void)save; (void)dir; (void)n; }
uint64_t dst_answer(uint8_t *out, size_t cap) { (void)out; (void)cap; return 1; }

uint64_t dst_reduce_motion(void) {
    BOOL moving = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &moving, 0);
    return !moving;
}

static const wchar_t CHOICES[] = L"Software\\Disk Speed Test";

uint64_t dst_choice(const uint8_t *name, size_t n, uint64_t other) {
    wchar_t *key = wide(name, n);
    uint64_t v = other;
    if (key && RegGetValueW(HKEY_CURRENT_USER, CHOICES, key, RRF_RT_REG_QWORD, NULL, &v, &(DWORD){sizeof v})) v = other;
    free(key);
    return v;
}

void dst_remember(const uint8_t *name, size_t n, uint64_t v) {
    wchar_t *key = wide(name, n);
    if (key) RegSetKeyValueW(HKEY_CURRENT_USER, CHOICES, key, REG_QWORD, &v, sizeof v);
    free(key);
}

uint64_t dst_volume(const uint8_t *path, size_t n, uint8_t *name, size_t cap) {
    memset(name, 0, cap);
    wchar_t *dir = wide(path, n), root[MAX_PATH + 1] = L"";
    ULARGE_INTEGER left = {0};
    if (dir && GetDiskFreeSpaceExW(dir, &left, NULL, NULL) && GetVolumePathNameW(dir, root, MAX_PATH + 1)) {
        SHFILEINFOW look = {0};
        SHGetFileInfoW(root, 0, &look, sizeof look, SHGFI_DISPLAYNAME);
        narrow(look.szDisplayName[0] ? look.szDisplayName : root, name, cap - 1);
    }
    free(dir);
    return left.QuadPart;
}

// MARK: the disk, on its own thread

static int64_t failed(void) {
    switch (GetLastError()) {
    case ERROR_ACCESS_DENIED: case ERROR_SHARING_VIOLATION: return -EACCES;
    case ERROR_DISK_FULL: case ERROR_HANDLE_DISK_FULL: case ERROR_DISK_QUOTA_EXCEEDED: return -ENOSPC;
    case ERROR_WRITE_PROTECT: return -EROFS;
    case ERROR_NOT_READY: case ERROR_DEVICE_NOT_CONNECTED: case ERROR_DEV_NOT_EXIST: case ERROR_NO_SUCH_DEVICE: case ERROR_DEVICE_REMOVED: return -ENXIO;
    case ERROR_FILE_NOT_FOUND: case ERROR_PATH_NOT_FOUND: return -ENOENT;
    default: return -EIO;
    }
}

int64_t dst_create(const uint8_t *path, size_t n) {
    wchar_t *w = wide(path, n);
    if (!w) return -ENOMEM;
    HANDLE f = INVALID_HANDLE_VALUE;
    // The second try is for file systems that insist on their cache; `dst_direct` then says so.
    for (DWORD skip = FILE_FLAG_NO_BUFFERING; f == INVALID_HANDLE_VALUE; skip = 0) {
        f = CreateFileW(w, GENERIC_READ | GENERIC_WRITE | DELETE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, CREATE_NEW,
                        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_DELETE_ON_CLOSE | skip, NULL);
        if (f == INVALID_HANDLE_VALUE && (!skip || GetLastError() != ERROR_INVALID_PARAMETER)) break;
    }
    int64_t fd = f == INVALID_HANDLE_VALUE ? failed() : (int64_t)(uintptr_t)f; // Handles fit in 32 bits.
    // NTFS drops the name now, so not even a power cut leaves the file behind.
    if (fd >= 0) DeleteFileW(w);
    free(w);
    return fd;
}

int64_t dst_move(uint64_t fd, uint8_t *buf, size_t n, uint64_t at, uint64_t writing) {
    OVERLAPPED where = {.Offset = (DWORD)at, .OffsetHigh = (DWORD)(at >> 32)};
    DWORD moved = 0;
    if (writing ? WriteFile((HANDLE)(uintptr_t)fd, buf, (DWORD)n, &moved, &where) : ReadFile((HANDLE)(uintptr_t)fd, buf, (DWORD)n, &moved, &where)) return moved;
    return GetLastError() == ERROR_HANDLE_EOF ? 0 : failed();
}

void dst_close(uint64_t fd) { CloseHandle((HANDLE)(uintptr_t)fd); }

// Asks the open file itself. NTFS keeps compressed and encrypted files in its cache whatever they ask for.
uint64_t dst_direct(uint64_t fd) {
    enum { MODE = 16, SKIPS_CACHE = 8 };
    ULONG mode = 0;
    IO_STATUS_BLOCK io;
    FILE_BASIC_INFO info;
    return NtQueryInformationFile((HANDLE)(uintptr_t)fd, &io, &mode, sizeof mode, (FILE_INFORMATION_CLASS)MODE) >= 0 && (mode & SKIPS_CACHE) &&
           GetFileInformationByHandleEx((HANDLE)(uintptr_t)fd, FileBasicInfo, &info, sizeof info) &&
           !(info.FileAttributes & (FILE_ATTRIBUTE_COMPRESSED | FILE_ATTRIBUTE_ENCRYPTED));
}

uint64_t dst_settle(uint64_t fd) { return FlushFileBuffers((HANDLE)(uintptr_t)fd) != 0; }

uint64_t dst_misalign(const uint8_t *p, size_t n) { (void)n; return (16384 - (uintptr_t)p % 16384) % 16384; }

// MARK: pictures

static bool save_png(const wchar_t *path, UINT w, UINT h, uint8_t *px, UINT row) {
    IWICImagingFactory *wic = NULL;
    IWICStream *file = NULL;
    IWICBitmapEncoder *png = NULL;
    IWICBitmapFrameEncode *page = NULL;
    WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    bool ok = SUCCEEDED(CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory, (void **)&wic)) &&
              SUCCEEDED(IWICImagingFactory_CreateStream(wic, &file)) && SUCCEEDED(IWICStream_InitializeFromFilename(file, path, GENERIC_WRITE)) &&
              SUCCEEDED(IWICImagingFactory_CreateEncoder(wic, &GUID_ContainerFormatPng, NULL, &png)) &&
              SUCCEEDED(IWICBitmapEncoder_Initialize(png, (IStream *)file, WICBitmapEncoderNoCache)) &&
              SUCCEEDED(IWICBitmapEncoder_CreateNewFrame(png, &page, NULL)) && SUCCEEDED(IWICBitmapFrameEncode_Initialize(page, NULL)) &&
              SUCCEEDED(IWICBitmapFrameEncode_SetSize(page, w, h)) && SUCCEEDED(IWICBitmapFrameEncode_SetPixelFormat(page, &format)) &&
              IsEqualGUID(&format, &GUID_WICPixelFormat32bppBGRA) && SUCCEEDED(IWICBitmapFrameEncode_WritePixels(page, h, row, row * h, px)) &&
              SUCCEEDED(IWICBitmapFrameEncode_Commit(page)) && SUCCEEDED(IWICBitmapEncoder_Commit(png));
    drop(&page); drop(&png); drop(&file); drop(&wic);
    CoUninitialize();
    return ok;
}

// Draws the stage once more in plain sRGB, with the text over it, into a file.
uint64_t dst_snapshot(uint64_t host, const uint8_t *path, size_t n) {
    (void)host;
    if (!g.dev || !g_main.w || is_showing()) return 0;
    Image shot = {0};
    ID3D11Texture2D *back = NULL;
    D3D11_MAPPED_SUBRESOURCE seen;
    UINT w = g_main.w, h = g_main.h;
    D3D11_TEXTURE2D_DESC d = {w, h, 1, 1, DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, {1, 0}, D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0};
    wchar_t *file = wide(path, n);
    bool ok = false;
    if (file && grab_text() && make(&shot, d.Format, w, h, 1, NULL, 0) && SUCCEEDED(ID3D11Device_CreateTexture2D(g.dev, &d, NULL, &back))) {
        float headroom = g_anim.headroom;
        g_anim.headroom = 1;
        send_all();
        g_anim.headroom = headroom;
        fill(g.stage, &g.ui, shot.rtv, w, h);
        ID3D11DeviceContext_CopyResource(g.ctx, (ID3D11Resource *)back, (ID3D11Resource *)shot.tex);
        if (SUCCEEDED(ID3D11DeviceContext_Map(g.ctx, (ID3D11Resource *)back, 0, D3D11_MAP_READ, 0, &seen))) {
            ok = save_png(file, w, h, seen.pData, seen.RowPitch);
            ID3D11DeviceContext_Unmap(g.ctx, (ID3D11Resource *)back, 0);
        }
    }
    drop(&back);
    drop_image(&shot);
    drop_image(&g.ui);
    free(file);
    return ok;
}
