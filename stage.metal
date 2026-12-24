// The whole instrument panel in one fragment pass. Units are points, colors are linear Display P3,
// and anything above 1.0 is light an HDR screen really emits.
#include <metal_stdlib>
using namespace metal;

// The easter egg, see show.blood and show.metal.
struct Show {
    float clock, face, lid, anger, gaze_x, gaze_y, mouth, heat, glitch, swarm, shake_x, shake_y;
    float crack, broken, flash, dizzy;
    float hits[24], glass[20], words[120];
};
struct Anim {
    float w, h, time, headroom, mouse_x, mouse_y, light_x, light_y;
    float write_pos, write_vel, write_glow, write_hold, read_pos, read_vel, read_glow, read_hold;
    float spin, run, progress, press, hover, intro, ripple, down;
    float cells[84], pulse[84];
    float tint[3], graphing, graph[120];
    Show show;
};

// The app icon reuses the dial with heavier strokes, so it still reads at 16 pixels.
#ifdef ICON
constant float BOLD = 2.6;
#else
constant float BOLD = 1.0;
#endif
constant float PI = 3.14159265;
constant float3 RED = float3(1.0, 0.06, 0.03);
constant float3 GREEN = float3(0.10, 0.86, 0.38);

struct V { float4 pos [[position]]; float2 uv; };
vertex V cover_all(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return { float4(p * float2(2, -2) + float2(-1, 1), 0, 1), p };
}

static float gray(float srgb) { return pow(srgb / 255.0, 2.2); }
static float hash(float2 p) { return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453); }
static float seg(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    return length(pa - ba * saturate(dot(pa, ba) / dot(ba, ba)));
}
static float2 dir(float a) { return float2(cos(a), sin(a)); }
static float box(float2 p, float2 c, float2 half_size, float r) {
    float2 q = abs(p - c) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

struct Px { float2 p; float aa; float peak; float time; float2 light; float3 tint; };
static float cover(float d, Px x) { return saturate(0.5 - d / x.aa); }

// Carbon weave: alternating 4 pt tows, each rounded across its width.
static float weave(float2 p) {
    float2 c = floor(p / 4.0);
    float2 f = fract(p / 4.0) - 0.5;
    bool over = fract((c.x + c.y) * 0.5) < 0.25; // fract, not fmod: p can be negative.
    float across = over ? f.x : f.y, along = over ? f.y : f.x;
    return (1.0 - across * across * 3.2) * (over ? 1.0 : 0.62) * (1.0 - along * 0.35);
}

// Turned steel lit by a lamp that follows the pointer: two broad reflections and one hot glint.
static float3 steel(float2 q, float2 light, Px x) {
    float a = atan2(q.y, q.x) - atan2(light.y, light.x);
    float main_l = pow(saturate(cos(a) * 0.5 + 0.5), 26.0);
    float back_l = pow(saturate(cos(a - PI + 0.35) * 0.5 + 0.5), 34.0);
    float bands = 0.5 + 0.5 * cos(a * 3.0 + 0.8);
    float3 c = mix(float3(gray(62), gray(68), gray(72)), float3(gray(150), gray(158), gray(162)), bands * 0.55);
    return c + float3(0.95, 0.98, 1.0) * (main_l * 0.95 * x.peak + back_l * 0.75);
}

static float3 dial_color(float t, Px x) {
    return mix(x.tint, RED, smoothstep(0.815, 0.85, t));
}

static void dial(thread float3 &col, Px x, float2 c, float pos, float vel, float glow, float hold) {
    float2 q = x.p - c;
    float d = length(q);
    if (d > 190.0) return;
    float2 light = normalize(x.light - c + float2(40, -170));

    // Seat shadow, then the light the dial throws on the weave around it.
    col *= 1.0 - 0.75 * exp(-max(d - 114.0, 0.0) / 9.0) * step(114.0, d);
    float3 tone = dial_color(pos, x);
    col += tone * glow * (0.05 + 0.10 * pos) * exp(-max(d - 116.0, 0.0) / 20.0) * step(116.0, d) * weave(x.p);

    float3 ring = steel(q, light, x) * (0.55 + 0.45 * smoothstep(107.0, 111.0, d));
    col = mix(col, ring, cover(d - 116.0, x));
    col = mix(col, float3(0.0015), cover(d - 108.5, x));
    float3 face = mix(float3(gray(50)), float3(gray(33)), smoothstep(-95.0, 95.0, q.y));
    face *= 0.94 + 0.10 * weave(x.p * 1.6);
    col = mix(col, face, cover(d - 99.0, x));
    col += 0.02 * cover(abs(d - 99.0) - 0.4, x) * saturate(dot(q / max(d, 1.0), light) + 0.2);
    if (d > 118.0) return;
#ifndef ICON
    // Recessed readout behind the digits.
    float win = max(box(q, float2(0, 70), float2(38, 33), 4.0), d - 97.0);
    col = mix(col, float3(gray(24)), cover(win, x));
    col += 0.012 * cover(abs(win) - 0.4, x) * step(60.0, q.y);
#endif

    // Position along the 270 degree sweep; past 1 is the gap at the bottom.
    float ang = atan2(q.y, q.x) - 0.75 * PI;
    ang -= floor(ang / (2.0 * PI)) * 2.0 * PI;
    float t = ang / (1.5 * PI);
    float red = step(5.0 / 6.0, t);
    float3 track = mix(float3(gray(150)), RED * 0.55, red);
    float on = step(t, 1.0);
    float dim = mix(1.0, 0.5, glow);

    col = mix(col, track * dim, cover(abs(d - 90.0) - 0.9 * BOLD, x) * on);
    // Ticks: long at each labeled speed, short through the red zone.
    float steps = red > 0.5 ? 30.0 : 6.0;
    float k = round(t * steps);
    float major = fmod(k, red > 0.5 ? 5.0 : 1.0) < 0.5 ? 1.0 : 0.0;
    float2 td = dir(0.75 * PI + clamp(k / steps, 0.0, 1.0) * 1.5 * PI);
    float tick = seg(q, td * (major > 0.5 ? 80.0 : 84.0), td * 90.0) - (major > 0.5 ? 0.9 : 0.6) * BOLD;
    col = mix(col, track * dim, cover(tick, x) * step(t, 1.03));

    // Where the last pass landed.
    if (hold > 0.001) {
        float2 hd = dir(0.75 * PI + hold * 1.5 * PI);
        float h = seg(q, hd * 92.5, hd * 97.0) - 1.1;
        col = mix(col, dial_color(hold, x) * 1.1, cover(h, x));
        col += dial_color(hold, x) * 0.10 * exp(-max(h, 0.0) / 3.0);
    }

    // Light trail: brightens toward the needle, with energy running along it.
    float tip = clamp(pos, 0.0, 1.03);
    float2 nd = dir(0.75 * PI + tip * 1.5 * PI);
    float lit = step(t, tip);
    float behind = saturate(1.0 - (tip - t) / max(tip, 0.02));
    float flow = 0.85 + 0.15 * sin(t * 60.0 - x.time * 14.0);
    float3 tc = dial_color(t, x);
    float heat = (0.25 + 0.75 * behind * behind) * flow;
    float amount = glow * smoothstep(0.0, 0.02, tip);
    float band = abs(d - 90.0);
    col = mix(col, tc * heat * mix(1.0, x.peak, behind * behind * behind), cover(band - 1.9 * BOLD, x) * lit * amount);
    col += tc * heat * 0.32 * exp(-band / 5.0) * lit * amount;
    float td2 = length(q - nd * 90.0);
    col += (dial_color(tip, x) * 0.8 + 0.2) * amount * (0.55 * x.peak * exp(-td2 / 2.6) + 0.16 * exp(-td2 / 15.0));

    // Needle, smeared along its travel when it moves fast.
    float2 n = float2(-nd.y, nd.x);
    float along = dot(q, nd), side = dot(q, n);
    float smear = min(abs(vel) * 1.5 * PI * max(along, 0.0) / 110.0, 9.0);
    side += sign(vel) * smear * 0.5;
    float half_w = mix(4.2, 1.0, saturate(along / 82.0)) * (0.4 + 0.6 * BOLD);
    float nl = max(abs(along - 41.0) - 41.0, abs(side) - half_w - smear * 0.5);
    float2 sq = q - float2(1.5, 5.0);
    float shadow = max(abs(dot(sq, nd) - 34.0) - 48.0, abs(dot(sq, n)) - half_w - 1.5);
    col *= 1.0 - 0.45 * saturate(0.5 - shadow / 5.0);
    float tail = max(abs(along + 11.0) - 9.0, abs(side) - 4.4 * (0.4 + 0.6 * BOLD));
    col = mix(col, float3(gray(20)), cover(tail, x));

    // Hub sits over the tail and under the blade.
    float3 cap = mix(float3(gray(74)), float3(gray(24)), saturate(0.5 + q.y / 28.0));
    col = mix(col, steel(q, light, x) * 0.35, cover(d - 14.0, x));
    col = mix(col, cap, cover(d - 12.4, x));
    float3 blade = mix(x.tint * 1.05 + 0.03, dial_color(tip, x) * 1.1, 0.75);
    blade *= mix(0.9, mix(1.0, x.peak, 0.55), glow * saturate(along / 82.0)) * (side > 0.0 ? 1.0 : 0.82);
    col = mix(col, blade, cover(nl, x) * (half_w / (half_w + smear * 0.35)));

    // Glass: one soft crescent that slides with the lamp.
    float2 g = q - light * 34.0;
    float crescent = smoothstep(98.0, 60.0, d) * smoothstep(58.0, 104.0, length(g + light * 70.0));
    col += 0.010 * crescent;
}

static void start_button(thread float3 &col, Px x, constant Anim &a) {
    float2 q = (x.p - float2(360, 232)) * (1.0 + a.press * 0.03);
    float d = length(q);
    // Ripple across the weave when a test starts.
    if (a.ripple > 0.0) {
        float r = 58.0 + (1.0 - a.ripple) * 330.0;
        col += x.tint * a.ripple * a.ripple * exp(-abs(d - r) / 10.0) * weave(x.p) * 0.55;
    }
    if (d > 100.0) return;
    float2 light = normalize(x.light - float2(360, 232) + float2(30, -120));
    col *= 1.0 - 0.75 * exp(-max(d - 58.0, 0.0) / 8.0) * step(58.0, d);
    col += x.tint * (a.run * 0.12 + a.hover * 0.05) * exp(-max(d - 58.0, 0.0) / 14.0) * step(58.0, d) * weave(x.p);
    col = mix(col, steel(q, light, x), cover(d - 58.0, x));
    col = mix(col, float3(0.0012), cover(d - 55.0, x));

    // Idle: a thin breathing ring. Running: pass progress with a comet going round.
    float band = abs(d - 51.5);
    float turn = fract((atan2(q.y, q.x) + 0.5 * PI) / (2.0 * PI));
    float idle = (1.0 - a.run) * (0.10 + 0.35 * a.hover);
    col += x.tint * idle * (cover(band - 0.6, x) + 0.3 * exp(-band / 2.5));
    float done = step(turn, a.progress) * a.run;
    col += x.tint * done * 0.55 * (cover(band - 1.1, x) + 0.25 * exp(-band / 3.0));
    float tail = pow(1.0 - fract(a.spin - turn), 7.0) * a.run;
    col += mix(x.tint, float3(1.0), tail * 0.6) * tail * (cover(band - 1.3, x) * x.peak + 0.45 * exp(-band / 3.2));

    float3 face = mix(float3(gray(44)), float3(gray(17)), smoothstep(-48.0, 48.0, q.y + a.press * 26.0));
    face *= (0.90 + 0.16 * weave(x.p * 1.4)) * (1.0 + 0.25 * a.hover - 0.4 * a.press);
    col = mix(col, face, cover(d - 47.5, x));
}

static float mark(float2 q, bool pass) {
    return pass ? min(seg(q, float2(-4.6, 0.4), float2(-1.4, 3.6)), seg(q, float2(-1.4, 3.6), float2(5.0, -3.8)))
                : min(seg(q, float2(-3.2, -3.2), float2(3.2, 3.2)), seg(q, float2(3.2, -3.2), float2(-3.2, 3.2)));
}

// Speed along the test file: write in the accent color, read in white, both drawn left to right.
static void graph(thread float3 &col, Px x, constant Anim &a) {
    float2 g = x.p - float2(92, 412);
    if (g.x < -4.0 || g.x > 358.0 || g.y < -4.0 || g.y > 312.0) return;
    float3 back = float3(gray(22), gray(23), gray(26)) * (1.0 + 0.25 * saturate(1.0 - g.y / 308.0));
    float inside = cover(max(max(-g.x, g.x - 354.0), max(-g.y, g.y - 308.0)), x);
    back += 0.012 * cover(abs(g.y - 74.0 * round(g.y / 74.0)) - 0.4, x) * step(g.y, 300.0);
    // Room above the top line and below the bottom one: 0 sits at 296, the top value at 0.
    for (int k = 1; k >= 0; k--) {
        constant float *v = a.graph + k * 60;
        float at = g.x / 354.0 * 59.0;
        int mid = clamp(int(at), 0, 58);
        float d = 1e3, here = 0.0;
        for (int i = max(mid - 3, 0); i <= min(mid + 3, 58); i++) {
            if (v[i] < 0.002 || v[i + 1] < 0.002) continue;
            float2 p = float2(i * 6.0, 296.0 * (1.0 - v[i])), q = float2((i + 1) * 6.0, 296.0 * (1.0 - v[i + 1]));
            d = min(d, seg(g, p, q));
            if (i == mid) here = mix(p.y, q.y, saturate(at - float(i)));
        }
        float3 ink = k == 0 ? x.tint : float3(0.62);
        if (here > 0.0 && g.y > here) back += ink * 0.13 * exp(-(g.y - here) / 70.0) * step(g.y, 296.0);
        back += ink * 0.35 * exp(-d / 4.0);
        back = mix(back, ink * mix(1.0, x.peak, 0.4), cover(d - 0.9, x));
    }
    col = mix(col, back, inside * a.graphing);
}

static void tables(thread float3 &col, Px x, constant Anim &a) {
    float2 p = x.p;
    if (p.y < 336.0) return;
    col = float3(gray(24));
    col = mix(col, float3(gray(15)), cover(p.y - 362.0, x));
    col = mix(col, float3(0.0), cover(abs(p.x - 468.0) - 0.5, x));
    col += 0.004 * cover(abs(p.x - 469.0) - 0.4, x);

    // Will It Work?
    float2 g = p - float2(92, 412);
    if (g.x > 0.0 && g.x < 354.0 && g.y > 0.0 && g.y < 308.0) {
        int cx = int(g.x / 59.0), cy = int(g.y / 22.0);
        float base = (cx & 1) ? 32.0 : 25.0;
        base += (cy & 1) ? 6.0 : 0.0;
        col = float3(gray(base - 1.0), gray(base), gray(base + 4.0));
        col = mix(col, float3(0.0), cover(abs(g.x - 118.0 * round(g.x / 118.0)) - 0.75, x));
        int i = cy * 6 + cx;
        float v = a.cells[i], pulse = a.pulse[i];
        float2 q = g - float2(cx * 59 + 29.5, cy * 22 + 11);
        float s = abs(v);
        if (s > 0.0) {
            bool pass = v > 0.0;
            // Draws on left to right, slightly oversize while the pulse is hot.
            float m = mark(q / (1.0 + 0.22 * pulse), pass) - 0.95;
            float wipe = saturate((s * 1.5 * 6.0 - 5.0 - q.x + 2.5) / 3.0);
            float3 c = pass ? GREEN : RED * 0.62;
            float lift = pass ? mix(0.95, 1.1 * x.peak, pulse) : 0.8 + 0.5 * pulse;
            col += c * pulse * 0.025;
            col += c * s * (0.05 + 0.45 * pulse) * exp(-max(m, 0.0) / 2.6);
            col = mix(col, c * lift, cover(m, x) * wipe);
        }
    }
    if (a.graphing > 0.0) graph(col, x, a);
    // How Fast? Three blocks of five rows.
    float2 f = p - float2(604, 390);
    if (f.x > 0.0 && f.x < 104.0 && f.y > 0.0) {
        float block = floor(f.y / 114.0), row = f.y - block * 114.0;
        if (block < 3.0 && row < 90.0) {
            float base = (f.x > 52.0 ? 32.0 : 25.0) + (fmod(floor(row / 18.0), 2.0) > 0.5 ? 6.0 : 0.0);
            col = float3(gray(base - 1.0), gray(base), gray(base + 4.0));
            col = mix(col, float3(0.0), cover(abs(f.x - 104.0 * round(f.x / 104.0)) - 0.75, x));
        }
    }
}

static Px pixel(float2 p, constant Anim &a) {
    Px x;
    x.p = p;
    x.aa = max(fwidth(x.p.x), 0.25) * 1.2;
    // Highlights use what the screen has to spare, up to 3x paper white.
    x.peak = clamp(a.headroom, 1.0, 3.0);
    x.time = a.time;
    x.light = float2(a.light_x, a.light_y);
    x.tint = float3(a.tint[0], a.tint[1], a.tint[2]);
    return x;
}

static float3 panel(Px x, constant Anim &a) {
    float3 col = float3(mix(gray(38), gray(27), saturate(x.p.y / 72.0)));
    if (x.p.y > 72.0) {
        float falloff = 0.35 + 0.65 * exp(-pow((x.p.y - 130.0) / 120.0, 2.0));
        float lamp = 0.55 * exp(-length(x.p - x.light) / 130.0);
        col = float3(gray(48)) * weave(x.p) * (falloff + lamp);
    }
    if (x.p.y < 336.0) {
        dial(col, x, float2(150, 204), a.write_pos, a.write_vel, a.write_glow, a.write_hold);
        dial(col, x, float2(570, 204), a.read_pos, a.read_vel, a.read_glow, a.read_hold);
        start_button(col, x, a);
        // Gear well.
        float g = length(x.p - float2(360, 130));
        col *= 1.0 - 0.6 * exp(-max(g - 16.0, 0.0) / 5.0);
        col = mix(col, float3(gray(30)), cover(g - 16.0, x));
        col += 0.02 * cover(abs(g - 16.0) - 0.5, x);
    }
    col = mix(col, float3(0.0), cover(abs(x.p.y - 72.0) - 0.6, x));
    col += 0.006 * cover(abs(x.p.y - 73.2) - 0.4, x);
    tables(col, x, a);
    return col;
}

fragment float4 stage(V in [[stage_in]], constant Anim &a [[buffer(0)]]) {
    float3 col = panel(pixel(in.uv * float2(a.w, a.h), a), a);
    // Dither, or the dark gradients band.
    col += (hash(in.pos.xy) - 0.5) / 700.0 * sqrt(max(col, 0.0) + 0.002);
    return float4(clamp(col, 0.0, max(a.headroom, 1.0)), 1.0);
}
