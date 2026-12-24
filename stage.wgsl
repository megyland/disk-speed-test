// stage.metal for Linux and Windows. Same picture, line for line; keep the two in step.
// Colors are linear Display P3 here too, and `finish` turns them into what the window takes.

struct Show {
    clock: f32, face: f32, lid: f32, anger: f32, gaze_x: f32, gaze_y: f32, mouth: f32, heat: f32,
    glitch: f32, swarm: f32, shake_x: f32, shake_y: f32, crack: f32, broken: f32, flash: f32, dizzy: f32,
    hits: array<f32, 24>, glass: array<f32, 20>, words: array<f32, 120>,
}
struct Anim {
    w: f32, h: f32, time: f32, headroom: f32, mouse_x: f32, mouse_y: f32, light_x: f32, light_y: f32,
    write_pos: f32, write_vel: f32, write_glow: f32, write_hold: f32,
    read_pos: f32, read_vel: f32, read_glow: f32, read_hold: f32,
    spin: f32, run: f32, progress: f32, press: f32, hover: f32, intro: f32, ripple: f32, down: f32,
    cells: array<f32, 84>, pulse: array<f32, 84>, tint: array<f32, 3>, graphing: f32, graph: array<f32, 120>,
    show: Show,
}
@group(0) @binding(0) var<storage, read> a: Anim;
@group(0) @binding(1) var src: texture_2d<f32>;
@group(0) @binding(2) var smooth_edge: sampler;
// Where the window sits in the target (x, y, target width, target height), and 1 when the desktop can show through.
struct View { at: vec4f, see_through: f32 }
@group(0) @binding(3) var<uniform> view: View;

const BOLD = 1.0;
const PI = 3.14159265;
const RED = vec3f(1.0, 0.06, 0.03);
const GREEN = vec3f(0.10, 0.86, 0.38);

struct V { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn cover_all(@builtin(vertex_index) i: u32) -> V {
    let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
    return V(vec4f(p * vec2f(2.0, -2.0) + vec2f(-1.0, 1.0), 0.0, 1.0), p);
}

fn gray(srgb: f32) -> f32 { return pow(srgb / 255.0, 2.2); }
fn hash(p: vec2f) -> f32 { return fract(sin(dot(p, vec2f(12.9898, 78.233))) * 43758.5453); }
fn seg(p: vec2f, q: vec2f, r: vec2f) -> f32 {
    let pa = p - q;
    let ba = r - q;
    return length(pa - ba * saturate(dot(pa, ba) / dot(ba, ba)));
}
fn dir(t: f32) -> vec2f { return vec2f(cos(t), sin(t)); }
fn box(p: vec2f, c: vec2f, half_size: vec2f, r: f32) -> f32 {
    let q = abs(p - c) - half_size + r;
    return length(max(q, vec2f(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

struct Px { p: vec2f, aa: f32, peak: f32, time: f32, light: vec2f, tint: vec3f }
fn cover(d: f32, x: Px) -> f32 { return saturate(0.5 - d / x.aa); }

// Carbon weave: alternating 4 pt tows, each rounded across its width.
fn weave(p: vec2f) -> f32 {
    let c = floor(p / 4.0);
    let f = fract(p / 4.0) - 0.5;
    let over = fract((c.x + c.y) * 0.5) < 0.25; // fract, not %: p can be negative.
    let across = select(f.y, f.x, over);
    let along = select(f.x, f.y, over);
    return (1.0 - across * across * 3.2) * select(0.62, 1.0, over) * (1.0 - along * 0.35);
}

// Turned steel lit by a lamp that follows the pointer: two broad reflections and one hot glint.
fn steel(q: vec2f, light: vec2f, x: Px) -> vec3f {
    let t = atan2(q.y, q.x) - atan2(light.y, light.x);
    let main_l = pow(saturate(cos(t) * 0.5 + 0.5), 26.0);
    let back_l = pow(saturate(cos(t - PI + 0.35) * 0.5 + 0.5), 34.0);
    let bands = 0.5 + 0.5 * cos(t * 3.0 + 0.8);
    let c = mix(vec3f(gray(62.0), gray(68.0), gray(72.0)), vec3f(gray(150.0), gray(158.0), gray(162.0)), bands * 0.55);
    return c + vec3f(0.95, 0.98, 1.0) * (main_l * 0.95 * x.peak + back_l * 0.75);
}

fn dial_color(t: f32, x: Px) -> vec3f { return mix(x.tint, RED, smoothstep(0.815, 0.85, t)); }

fn dial(under: vec3f, x: Px, c: vec2f, pos: f32, vel: f32, glow: f32, hold: f32) -> vec3f {
    var col = under;
    let q = x.p - c;
    let d = length(q);
    if (d > 190.0) { return col; }
    let light = normalize(x.light - c + vec2f(40.0, -170.0));

    // Seat shadow, then the light the dial throws on the weave around it.
    col *= 1.0 - 0.75 * exp(-max(d - 114.0, 0.0) / 9.0) * step(114.0, d);
    let tone = dial_color(pos, x);
    col += tone * glow * (0.05 + 0.10 * pos) * exp(-max(d - 116.0, 0.0) / 20.0) * step(116.0, d) * weave(x.p);

    let ring = steel(q, light, x) * (0.55 + 0.45 * smoothstep(107.0, 111.0, d));
    col = mix(col, ring, cover(d - 116.0, x));
    col = mix(col, vec3f(0.0015), cover(d - 108.5, x));
    var face = mix(vec3f(gray(50.0)), vec3f(gray(33.0)), smoothstep(-95.0, 95.0, q.y));
    face *= 0.94 + 0.10 * weave(x.p * 1.6);
    col = mix(col, face, cover(d - 99.0, x));
    col += 0.02 * cover(abs(d - 99.0) - 0.4, x) * saturate(dot(q / max(d, 1.0), light) + 0.2);
    if (d > 118.0) { return col; }
    // Recessed readout behind the digits.
    let win = max(box(q, vec2f(0.0, 70.0), vec2f(38.0, 33.0), 4.0), d - 97.0);
    col = mix(col, vec3f(gray(24.0)), cover(win, x));
    col += 0.012 * cover(abs(win) - 0.4, x) * step(60.0, q.y);

    // Position along the 270 degree sweep; past 1 is the gap at the bottom.
    var ang = atan2(q.y, q.x) - 0.75 * PI;
    ang -= floor(ang / (2.0 * PI)) * 2.0 * PI;
    let t = ang / (1.5 * PI);
    let red = step(5.0 / 6.0, t);
    let track = mix(vec3f(gray(150.0)), RED * 0.55, red);
    let on = step(t, 1.0);
    let dim = mix(1.0, 0.5, glow);

    col = mix(col, track * dim, cover(abs(d - 90.0) - 0.9 * BOLD, x) * on);
    // Ticks: long at each labeled speed, short through the red zone.
    let steps = select(6.0, 30.0, red > 0.5);
    let k = round(t * steps);
    let major = (k % select(1.0, 5.0, red > 0.5)) < 0.5;
    let td = dir(0.75 * PI + clamp(k / steps, 0.0, 1.0) * 1.5 * PI);
    let tick = seg(q, td * select(84.0, 80.0, major), td * 90.0) - select(0.6, 0.9, major) * BOLD;
    col = mix(col, track * dim, cover(tick, x) * step(t, 1.03));

    // Where the last pass landed.
    if (hold > 0.001) {
        let hd = dir(0.75 * PI + hold * 1.5 * PI);
        let h = seg(q, hd * 92.5, hd * 97.0) - 1.1;
        col = mix(col, dial_color(hold, x) * 1.1, cover(h, x));
        col += dial_color(hold, x) * 0.10 * exp(-max(h, 0.0) / 3.0);
    }

    // Light trail: brightens toward the needle, with energy running along it.
    let tip = clamp(pos, 0.0, 1.03);
    let nd = dir(0.75 * PI + tip * 1.5 * PI);
    let lit = step(t, tip);
    let behind = saturate(1.0 - (tip - t) / max(tip, 0.02));
    let flow = 0.85 + 0.15 * sin(t * 60.0 - x.time * 14.0);
    let tc = dial_color(t, x);
    let heat = (0.25 + 0.75 * behind * behind) * flow;
    let amount = glow * smoothstep(0.0, 0.02, tip);
    let band = abs(d - 90.0);
    col = mix(col, tc * heat * mix(1.0, x.peak, behind * behind * behind), cover(band - 1.9 * BOLD, x) * lit * amount);
    col += tc * heat * 0.32 * exp(-band / 5.0) * lit * amount;
    let td2 = length(q - nd * 90.0);
    col += (dial_color(tip, x) * 0.8 + 0.2) * amount * (0.55 * x.peak * exp(-td2 / 2.6) + 0.16 * exp(-td2 / 15.0));

    // Needle, smeared along its travel when it moves fast.
    let n = vec2f(-nd.y, nd.x);
    let along = dot(q, nd);
    let smear = min(abs(vel) * 1.5 * PI * max(along, 0.0) / 110.0, 9.0);
    let side = dot(q, n) + sign(vel) * smear * 0.5;
    let half_w = mix(4.2, 1.0, saturate(along / 82.0)) * (0.4 + 0.6 * BOLD);
    let nl = max(abs(along - 41.0) - 41.0, abs(side) - half_w - smear * 0.5);
    let sq = q - vec2f(1.5, 5.0);
    let shadow = max(abs(dot(sq, nd) - 34.0) - 48.0, abs(dot(sq, n)) - half_w - 1.5);
    col *= 1.0 - 0.45 * saturate(0.5 - shadow / 5.0);
    let tail = max(abs(along + 11.0) - 9.0, abs(side) - 4.4 * (0.4 + 0.6 * BOLD));
    col = mix(col, vec3f(gray(20.0)), cover(tail, x));

    // Hub sits over the tail and under the blade.
    let cap = mix(vec3f(gray(74.0)), vec3f(gray(24.0)), saturate(0.5 + q.y / 28.0));
    col = mix(col, steel(q, light, x) * 0.35, cover(d - 14.0, x));
    col = mix(col, cap, cover(d - 12.4, x));
    var blade = mix(x.tint * 1.05 + 0.03, dial_color(tip, x) * 1.1, 0.75);
    blade *= mix(0.9, mix(1.0, x.peak, 0.55), glow * saturate(along / 82.0)) * select(0.82, 1.0, side > 0.0);
    col = mix(col, blade, cover(nl, x) * (half_w / (half_w + smear * 0.35)));

    // Glass: one soft crescent that slides with the lamp.
    let g = q - light * 34.0;
    let crescent = (1.0 - smoothstep(60.0, 98.0, d)) * smoothstep(58.0, 104.0, length(g + light * 70.0));
    return col + 0.010 * crescent;
}

fn start_button(under: vec3f, x: Px) -> vec3f {
    var col = under;
    let q = (x.p - vec2f(360.0, 232.0)) * (1.0 + a.press * 0.03);
    let d = length(q);
    // Ripple across the weave when a test starts.
    if (a.ripple > 0.0) {
        let r = 58.0 + (1.0 - a.ripple) * 330.0;
        col += x.tint * a.ripple * a.ripple * exp(-abs(d - r) / 10.0) * weave(x.p) * 0.55;
    }
    if (d > 100.0) { return col; }
    let light = normalize(x.light - vec2f(360.0, 232.0) + vec2f(30.0, -120.0));
    col *= 1.0 - 0.75 * exp(-max(d - 58.0, 0.0) / 8.0) * step(58.0, d);
    col += x.tint * (a.run * 0.12 + a.hover * 0.05) * exp(-max(d - 58.0, 0.0) / 14.0) * step(58.0, d) * weave(x.p);
    col = mix(col, steel(q, light, x), cover(d - 58.0, x));
    col = mix(col, vec3f(0.0012), cover(d - 55.0, x));

    // Idle: a thin breathing ring. Running: pass progress with a comet going round.
    let band = abs(d - 51.5);
    let turn = fract((atan2(q.y, q.x) + 0.5 * PI) / (2.0 * PI));
    let idle = (1.0 - a.run) * (0.10 + 0.35 * a.hover);
    col += x.tint * idle * (cover(band - 0.6, x) + 0.3 * exp(-band / 2.5));
    let done = step(turn, a.progress) * a.run;
    col += x.tint * done * 0.55 * (cover(band - 1.1, x) + 0.25 * exp(-band / 3.0));
    let tail = pow(1.0 - fract(a.spin - turn), 7.0) * a.run;
    col += mix(x.tint, vec3f(1.0), tail * 0.6) * tail * (cover(band - 1.3, x) * x.peak + 0.45 * exp(-band / 3.2));

    var face = mix(vec3f(gray(44.0)), vec3f(gray(17.0)), smoothstep(-48.0, 48.0, q.y + a.press * 26.0));
    face *= (0.90 + 0.16 * weave(x.p * 1.4)) * (1.0 + 0.25 * a.hover - 0.4 * a.press);
    return mix(col, face, cover(d - 47.5, x));
}

fn tick_mark(q: vec2f, ok: bool) -> f32 {
    if (ok) { return min(seg(q, vec2f(-4.6, 0.4), vec2f(-1.4, 3.6)), seg(q, vec2f(-1.4, 3.6), vec2f(5.0, -3.8))); }
    return min(seg(q, vec2f(-3.2, -3.2), vec2f(3.2, 3.2)), seg(q, vec2f(3.2, -3.2), vec2f(-3.2, 3.2)));
}

// Speed along the test file: write in the accent color, read in white, both drawn left to right.
fn graph(under: vec3f, x: Px) -> vec3f {
    let g = x.p - vec2f(92.0, 412.0);
    if (g.x < -4.0 || g.x > 358.0 || g.y < -4.0 || g.y > 312.0) { return under; }
    var back = vec3f(gray(22.0), gray(23.0), gray(26.0)) * (1.0 + 0.25 * saturate(1.0 - g.y / 308.0));
    let inside = cover(max(max(-g.x, g.x - 354.0), max(-g.y, g.y - 308.0)), x);
    back += 0.012 * cover(abs(g.y - 74.0 * round(g.y / 74.0)) - 0.4, x) * step(g.y, 300.0);
    // Room above the top line and below the bottom one: 0 sits at 296, the top value at 0.
    for (var k = 1; k >= 0; k--) {
        let first = k * 60;
        let at = g.x / 354.0 * 59.0;
        let mid = clamp(i32(at), 0, 58);
        var d = 1e3;
        var here = 0.0;
        for (var i = max(mid - 3, 0); i <= min(mid + 3, 58); i++) {
            let v = a.graph[first + i];
            let w = a.graph[first + i + 1];
            if (v < 0.002 || w < 0.002) { continue; }
            let p = vec2f(f32(i) * 6.0, 296.0 * (1.0 - v));
            let q = vec2f(f32(i + 1) * 6.0, 296.0 * (1.0 - w));
            d = min(d, seg(g, p, q));
            if (i == mid) { here = mix(p.y, q.y, saturate(at - f32(i))); }
        }
        let ink = select(vec3f(0.62), x.tint, k == 0);
        if (here > 0.0 && g.y > here) { back += ink * 0.13 * exp(-(g.y - here) / 70.0) * step(g.y, 296.0); }
        back += ink * 0.35 * exp(-d / 4.0);
        back = mix(back, ink * mix(1.0, x.peak, 0.4), cover(d - 0.9, x));
    }
    return mix(under, back, inside * a.graphing);
}

fn stripe(base: f32) -> vec3f { return vec3f(gray(base - 1.0), gray(base), gray(base + 4.0)); }

fn tables(under: vec3f, x: Px) -> vec3f {
    let p = x.p;
    if (p.y < 336.0) { return under; }
    var col = vec3f(gray(24.0));
    col = mix(col, vec3f(gray(15.0)), cover(p.y - 362.0, x));
    col = mix(col, vec3f(0.0), cover(abs(p.x - 468.0) - 0.5, x));
    col += 0.004 * cover(abs(p.x - 469.0) - 0.4, x);

    // Will It Work?
    let g = p - vec2f(92.0, 412.0);
    if (g.x > 0.0 && g.x < 354.0 && g.y > 0.0 && g.y < 308.0) {
        let cx = i32(g.x / 59.0);
        let cy = i32(g.y / 22.0);
        col = stripe(select(25.0, 32.0, (cx & 1) == 1) + select(0.0, 6.0, (cy & 1) == 1));
        col = mix(col, vec3f(0.0), cover(abs(g.x - 118.0 * round(g.x / 118.0)) - 0.75, x));
        let i = cy * 6 + cx;
        let v = a.cells[i];
        let pulse = a.pulse[i];
        let q = g - vec2f(f32(cx) * 59.0 + 29.5, f32(cy) * 22.0 + 11.0);
        let s = abs(v);
        if (s > 0.0) {
            let ok = v > 0.0;
            // Draws on left to right, slightly oversize while the pulse is hot.
            let m = tick_mark(q / (1.0 + 0.22 * pulse), ok) - 0.95;
            let wipe = saturate((s * 1.5 * 6.0 - 5.0 - q.x + 2.5) / 3.0);
            let c = select(RED * 0.62, GREEN, ok);
            let lift = select(0.8 + 0.5 * pulse, mix(0.95, 1.1 * x.peak, pulse), ok);
            col += c * pulse * 0.025;
            col += c * s * (0.05 + 0.45 * pulse) * exp(-max(m, 0.0) / 2.6);
            col = mix(col, c * lift, cover(m, x) * wipe);
        }
    }
    if (a.graphing > 0.0) { col = graph(col, x); }
    // How Fast? Three blocks of five rows.
    let f = p - vec2f(604.0, 390.0);
    if (f.x > 0.0 && f.x < 104.0 && f.y > 0.0) {
        let block = floor(f.y / 114.0);
        let row = f.y - block * 114.0;
        if (block < 3.0 && row < 90.0) {
            col = stripe(select(25.0, 32.0, f.x > 52.0) + select(0.0, 6.0, (floor(row / 18.0) % 2.0) > 0.5));
            col = mix(col, vec3f(0.0), cover(abs(f.x - 104.0 * round(f.x / 104.0)) - 0.75, x));
        }
    }
    return col;
}

// `wide` is one screen pixel in points.
fn pixel(p: vec2f, wide: f32) -> Px {
    // Highlights use what the screen has to spare, up to 3x paper white.
    return Px(p, max(wide, 0.25) * 1.2, clamp(a.headroom, 1.0, 3.0), a.time, vec2f(a.light_x, a.light_y),
              vec3f(a.tint[0], a.tint[1], a.tint[2]));
}

fn panel(x: Px) -> vec3f {
    var col = vec3f(mix(gray(38.0), gray(27.0), saturate(x.p.y / 72.0)));
    if (x.p.y > 72.0) {
        let far = (x.p.y - 130.0) / 120.0;
        let falloff = 0.35 + 0.65 * exp(-far * far);
        let lamp = 0.55 * exp(-length(x.p - x.light) / 130.0);
        col = vec3f(gray(48.0)) * weave(x.p) * (falloff + lamp);
    }
    if (x.p.y < 336.0) {
        col = dial(col, x, vec2f(150.0, 204.0), a.write_pos, a.write_vel, a.write_glow, a.write_hold);
        col = dial(col, x, vec2f(570.0, 204.0), a.read_pos, a.read_vel, a.read_glow, a.read_hold);
        col = start_button(col, x);
        // Gear well.
        let g = length(x.p - vec2f(360.0, 130.0));
        col *= 1.0 - 0.6 * exp(-max(g - 16.0, 0.0) / 5.0);
        col = mix(col, vec3f(gray(30.0)), cover(g - 16.0, x));
        col += 0.02 * cover(abs(g - 16.0) - 0.5, x);
    }
    col = mix(col, vec3f(0.0), cover(abs(x.p.y - 72.0) - 0.6, x));
    col += 0.006 * cover(abs(x.p.y - 73.2) - 0.4, x);
    return tables(col, x);
}

fn encode(v: vec3f) -> vec3f { return select(1.055 * pow(v, vec3f(1.0 / 2.4)) - 0.055, v * 12.92, v <= vec3f(0.0031308)); }
fn decode(v: vec3f) -> vec3f { return select(pow((v + 0.055) / 1.055, vec3f(2.4)), v / 12.92, v <= vec3f(0.04045)); }

// Display P3 to the window's 8-bit sRGB, with noise worth one step so dark gradients don't band.
fn finish(p3: vec3f, at: vec2f) -> vec3f {
    let c = saturate(mat3x3f(1.22494, -0.04206, -0.01964, -0.22494, 1.04206, -0.07864, 0.0, 0.0, 1.09828) * p3);
    return decode(saturate(encode(c) + (hash(at) - 0.5) / 255.0));
}

// The window on an ordinary frame: the panel, and Blood's text over it.
@fragment fn stage(in: V) -> @location(0) vec4f {
    let p = in.uv * vec2f(a.w, a.h);
    let col = panel(pixel(p, fwidth(p.x)));
    let ui = textureSampleLevel(src, smooth_edge, in.uv, 0.0);
    return vec4f(finish(ui.rgb + max(col, vec3f(0.0)) * (1.0 - ui.a), in.pos.xy), 1.0);
}
