// show.metal for Linux and Windows, compiled after stage.wgsl. Keep the two in step.

const EYE_L = vec2f(150.0, 204.0);
const EYE_R = vec2f(570.0, 204.0);
const MOUTH = vec2f(360.0, 232.0);

fn hash2(p: vec2f) -> vec2f { return vec2f(hash(p), hash(p + 17.3)); }
fn noise(p: vec2f) -> f32 {
    let i = floor(p);
    var f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2f(1.0, 0.0)), f.x), mix(hash(i + vec2f(0.0, 1.0)), hash(i + 1.0), f.x), f.y);
}
fn fbm(p: vec2f) -> f32 { return noise(p) * 0.55 + noise(p * 2.1 + 7.0) * 0.3 + noise(p * 4.3 + 3.0) * 0.15; }
// Ember to gold to white.
fn fire(h: f32) -> vec3f {
    return vec3f(1.0, 0.16, 0.01) * smoothstep(0.0, 0.45, h) + vec3f(0.1, 0.42, 0.02) * smoothstep(0.25, 0.8, h)
         + vec3f(0.1, 0.35, 0.65) * smoothstep(0.7, 1.0, h);
}
fn spun(q: vec2f, t: f32) -> vec2f { return vec2f(q.x * cos(t) - q.y * sin(t), q.x * sin(t) + q.y * cos(t)); }
fn bump(v: f32) -> f32 { return exp(-v * v); }

// The dial turns into an eye under two lids.
fn eye(col: vec3f, x: Px, c: vec2f, side: f32) -> vec3f {
    let q = x.p - c;
    let d = length(q);
    if (d > 101.0 || a.show.face <= 0.0) { return col; }
    let heat = a.show.heat;
    let anger = a.show.anger;
    let ball = cover(d - 98.0, x);
    var white = mix(vec3f(0.62, 0.60, 0.55), vec3f(0.20, 0.19, 0.18), smoothstep(-20.0, 98.0, length(q + vec2f(14.0, 24.0))));
    white = mix(white, vec3f(1.0, 0.45, 0.10), heat * 0.55);
    // Pupils shrink when it is furious.
    let g = q - vec2f(a.show.gaze_x, a.show.gaze_y) * vec2f(40.0, 34.0);
    let gd = length(g);
    let r = mix(40.0, 26.0, max(anger, heat));
    let iris = mix(x.tint, vec3f(1.0, 0.30, 0.02), heat) * (0.35 + 0.65 * noise(vec2f(atan2(g.y, g.x) * 9.0, gd * 0.12)));
    white = mix(white, iris * mix(0.8, x.peak, heat), cover(gd - r - 9.0, x));
    white = mix(white, vec3f(0.002), cover(gd - r, x));
    let glint = cover(length(g + vec2f(r * 0.36, r * 0.42)) - r * 0.24, x) + 0.5 * cover(length(g - vec2f(r * 0.3, r * 0.34)) - r * 0.10, x);
    white += glint * x.peak * 0.8;
    // Lids: the upper one slants inward with anger.
    let open = a.show.lid;
    let slant = side * q.x * mix(-0.10, 0.52, anger);
    let upper = q.y - slant - mix(4.0, -84.0 + 48.0 * anger, open);
    let lower = mix(4.0, 88.0 - 20.0 * anger, open) - q.y - 0.0016 * q.x * q.x;
    let lid = min(upper, lower);
    white *= mix(0.35, 1.0, smoothstep(0.0, 26.0, upper));
    var skin = vec3f(gray(46.0)) * (0.55 + 0.6 * weave(x.p * 0.9)) * (1.1 - d / 160.0);
    skin += mix(x.tint * 0.15, vec3f(1.0, 0.35, 0.03) * x.peak * 0.7, heat) * exp(-abs(lid) / 2.2);
    white = mix(skin, white, cover(-lid, x));
    return mix(col, white, ball * a.show.face);
}

fn mouth(under: vec3f, x: Px) -> vec3f {
    var q = x.p - MOUTH;
    if (length(q) > 60.0 || a.show.face <= 0.0) { return under; }
    let open = a.show.mouth;
    let r = vec2f(mix(30.0, 44.0, open), mix(1.6, 44.0, open));
    // Shut, it curls: down when angry, up when it is over.
    q.y -= (1.0 - open) * (q.x * q.x * 0.010 - 4.0) * mix(-1.0, 1.0, saturate(a.show.anger * 2.0));
    let d = (length(q / r) - 1.0) * min(r.x, r.y);
    let face = vec3f(gray(26.0)) * (0.8 + 0.3 * weave(x.p * 1.4));
    var col = mix(under, face, cover(length(x.p - MOUTH) - 47.5, x) * a.show.face);
    let throat = mix(vec3f(0.004), mix(RED * 0.35, vec3f(1.0, 0.5, 0.08) * x.peak, a.show.heat), exp(-length(q - vec2f(0.0, r.y * 0.6)) / 18.0) * open);
    let lip = mix(vec3f(0.75), vec3f(1.0, 0.45, 0.05) * x.peak, a.show.heat);
    col = mix(col, mix(lip, throat, smoothstep(0.1, 0.3, open)), cover(d, x) * a.show.face);
    return col + lip * 0.8 * cover(abs(d) - 1.0, x) * open * a.show.face;
}

// Ticks and crosses that have escaped the table.
fn swarm(under: vec3f, x: Px) -> vec3f {
    var col = under;
    for (var layer = 0; layer < 2; layer++) {
        let big = layer == 1;
        let size = select(58.0, 104.0, big);
        let g = x.p / size + f32(layer) * 0.37;
        let id = floor(g) + f32(layer) * 91.0;
        let beat = a.show.clock * select(1.5, 0.9, big) + hash(id) * 9.0;
        let h = hash2(id + floor(beat) * 1.37);
        if (h.x > a.show.swarm * select(1.0, 0.7, big)) { continue; }
        let age = fract(beat);
        let grow = 1.0 + 0.5 * exp(-age * 14.0);
        let q = spun((fract(g) - 0.5 - (hash2(id + floor(beat) * 3.1) - 0.5) * 0.35) * size, (h.y - 0.5) * 1.1);
        let k = select(2.3, 4.2, big) * grow * smoothstep(0.0, 0.05, age);
        if (k < 0.1) { continue; }
        let ok = hash(id + floor(beat) * 5.3) > 0.3;
        let m = (tick_mark(q / k, ok) - 0.95) * k;
        let life = 1.0 - smoothstep(0.6, 0.9, age);
        let c = mix(select(RED, GREEN, ok), vec3f(1.0, 0.62, 0.08), a.show.heat * 0.5 * step(0.5, h.y));
        col += c * 0.35 * life * exp(-max(m, 0.0) / (k * 2.0));
        col = mix(col, c * mix(1.0, x.peak, exp(-age * 7.0)), cover(m, x) * life);
    }
    return col;
}

// Numbers and names swap places while it glitches.
fn shuffled(p: vec2f) -> vec2f {
    let odds = saturate(a.show.glitch * 1.2 + a.show.swarm * 0.4 - 0.1);
    let tick = floor(a.show.clock * 9.0);
    let f = p - vec2f(604.0, 390.0);
    if (f.x > 0.0 && f.x < 104.0 && f.y > 0.0 && f.y < 318.0 && (f.y % 114.0) < 90.0) {
        let id = vec2f(floor(f.x / 52.0), floor(f.y / 114.0) * 8.0 + floor((f.y % 114.0) / 18.0));
        if (hash(id + tick) < odds) {
            let h = hash2(id * 3.1 + tick);
            let at = vec2f(floor(h.x * 2.0) * 52.0, floor(h.y * 3.0) * 114.0 + floor(fract(h.y * 7.7) * 5.0) * 18.0);
            return vec2f(604.0, 390.0) + at + vec2f(f.x % 52.0, (f.y % 114.0) % 18.0);
        }
    }
    let n = p - vec2f(4.0, 412.0);
    if (n.x > 0.0 && n.x < 84.0 && n.y > 0.0 && n.y < 308.0) {
        let row = floor(n.y / 22.0);
        if (hash(vec2f(row, tick * 0.37)) < odds * 0.8) {
            return vec2f(p.x, 412.0 + floor(hash(vec2f(row * 1.9, tick)) * 14.0) * 22.0 + n.y % 22.0);
        }
    }
    return p;
}

@fragment fn scene(in: V) -> @location(0) vec4f {
    let p = in.uv * vec2f(a.w, a.h);
    let x = pixel(p, fwidth(p.x));
    var col = panel(x);
    col = eye(col, x, EYE_L, 1.0);
    col = eye(col, x, EYE_R, -1.0);
    col = mouth(col, x);
    // The window's own text, except where there is now a face.
    var hide = max(max(cover(length(x.p - EYE_L) - 98.0, x), cover(length(x.p - EYE_R) - 98.0, x)), cover(length(x.p - MOUTH) - 50.0, x)) * a.show.face;
    // Captions take over the table headings' strip: beats 12 and 19.
    let said = max(a.show.words[12 * 6 + 4], a.show.words[19 * 6 + 4]);
    hide = max(hide, said * step(336.0, x.p.y) * step(x.p.y, 362.0));
    let t = textureSampleLevel(src, smooth_edge, shuffled(x.p) / vec2f(a.w, a.h), 0.0);
    col = mix(col, t.rgb + col * (1.0 - t.a), 1.0 - hide);
    return vec4f(swarm(col, x), 1.0);
}

fn flames(p: vec2f, c: vec2f, r: f32, t: f32) -> f32 {
    var q = p - c;
    q.y *= select(1.12, 0.62, q.y < 0.0);
    let lick = fbm(vec2f(p.x * 0.035, p.y * 0.03 + t * 3.4)) - 0.42;
    return 1.0 - max(length(q) - r - lick * 46.0, 0.0) / 34.0;
}

@fragment fn post(in: V) -> @location(0) vec4f {
    let clock = a.show.clock;
    let glitch = a.show.glitch;
    let heat = a.show.heat;
    let shake = vec2f(a.show.shake_x, a.show.shake_y);
    let size = vec2f(a.w, a.h);
    let peak = clamp(a.headroom, 1.0, 3.0);
    var p = in.uv * size - shake;

    // Torn bands and blocks, re-dealt a few times a second.
    let tick = floor(clock * 11.0);
    let band = floor(p.y / (10.0 + 50.0 * hash(vec2f(tick, 3.0))));
    let torn = step(1.0 - 0.34 * glitch, hash(vec2f(band, tick)));
    // Tears are gentler over the face, so it can still act.
    let calm = mix(1.0, 0.3, a.show.face * step(72.0, p.y) * step(p.y, 336.0));
    p.x += torn * (hash(vec2f(band, tick + 0.5)) - 0.5) * 130.0 * glitch * calm;
    let block = floor(p / vec2f(90.0, 34.0));
    let odd = step(1.0 - 0.13 * glitch * calm, hash(block + tick * 0.71));
    p += odd * (hash2(block + tick) - 0.5) * 90.0 * glitch;

    // Shockwaves bend the picture on their way out.
    for (var i = 0; i < 6; i++) {
        let age = a.show.hits[i * 4 + 2];
        let power = a.show.hits[i * 4 + 3];
        if (power <= 0.0) { continue; }
        let q = p - vec2f(a.show.hits[i * 4], a.show.hits[i * 4 + 1]);
        let d = length(q);
        let r = 620.0 * power * (1.0 - exp(-age * 3.2));
        p -= q / max(d, 1.0) * 16.0 * power * exp(-age * 4.0) * bump((d - r) / 26.0);
    }

    let split = vec2f(0.6 * heat + 7.0 * glitch * (0.3 + torn) + 0.35 * length(shake), 0.0);
    var col = vec3f(textureSampleLevel(src, smooth_edge, (p + split) / size, 0.0).r, textureSampleLevel(src, smooth_edge, p / size, 0.0).g,
                    textureSampleLevel(src, smooth_edge, (p - split) / size, 0.0).b);
    // Some blocks come back in the wrong colors.
    let wrong = max(odd, torn * step(0.6, hash(vec2f(band, tick + 2.0)))) * step(0.15, glitch);
    let swapped = select(col.gbr * vec3f(0.7, 1.7, 1.2), col.brg * vec3f(1.6, 0.8, 1.5), hash(block + tick * 1.9) > 0.5);
    col = mix(col, swapped + vec3f(0.05, 0.0, 0.07) * odd, wrong);
    col *= 1.0 - 0.25 * glitch * step(0.5, fract(in.uv.y * a.h / 4.0));

    let lum = dot(col, vec3f(0.25, 0.6, 0.15));
    col = mix(col, lum * vec3f(1.7, 0.95, 0.3), 0.45 * heat);
    if (heat > 0.01) {
        let f = max(max(flames(p, EYE_L, 112.0, clock), flames(p, EYE_R, 112.0, clock + 5.0)), flames(p, MOUTH, 56.0, clock + 9.0));
        // Burns around the face, not over it.
        let outside = min(min(length(p - EYE_L) - 108.0, length(p - EYE_R) - 108.0), length(p - MOUTH) - 54.0);
        let h = saturate(f) * heat;
        // White-hot only at the root of a flame, right against the metal.
        let root = exp(-max(outside, 0.0) / 16.0);
        let burn = fire(h * mix(0.55, 1.0, root)) * h * mix(0.75, 0.6 * peak + 0.3, root) * smoothstep(0.0, 9.0, outside);
        col = col * (1.0 - 0.7 * h * smoothstep(0.0, 9.0, outside)) + burn;
        col += vec3f(1.0, 0.42, 0.05) * 0.10 * heat * exp(-max(outside, 0.0) / 90.0) * step(0.0, outside);
    }

    // Impacts: a white-gold core, a ring, and a spray of sparks.
    for (var i = 0; i < 6; i++) {
        let age = a.show.hits[i * 4 + 2];
        let power = a.show.hits[i * 4 + 3];
        if (power <= 0.0) { continue; }
        let q = p - vec2f(a.show.hits[i * 4], a.show.hits[i * 4 + 1]);
        let d = length(q);
        let r = 620.0 * power * (1.0 - exp(-age * 3.2));
        let fade = exp(-age * 4.2);
        let gold = mix(vec3f(0.55, 0.85, 1.0), vec3f(1.0, 0.62, 0.14), max(heat, 0.35));
        col += gold * fade * (0.9 * peak * bump((d - r) / (3.0 + 10.0 * age)) + 0.25 * exp(-abs(d - r) / 30.0));
        col += (gold + 0.25) * peak * 0.8 * exp(-age * 11.0) * exp(-d / (70.0 * power));
        let ember = fbm(q * 0.02 + vec2f(0.0, age * 2.0));
        col += vec3f(1.0, 0.35, 0.04) * 0.35 * power * exp(-age * 3.0) * smoothstep(0.35, 0.8, ember) * exp(-d / (60.0 + 190.0 * age));
        let n = 44.0;
        let turn = (atan2(q.y, q.x) / (2.0 * PI) + 0.5) * n;
        let h = hash2(vec2f(floor(turn), f32(i) + power * 7.0));
        let reach = (90.0 + 520.0 * h.x * power) * (1.0 - exp(-age * 3.6));
        let lane = abs(fract(turn) - 0.5) * 2.0 * PI * d / n;
        let streak = (1.0 - smoothstep(0.0, 26.0 * fade + 3.0, abs(d - reach))) * (1.0 - smoothstep(0.6, 2.0, lane));
        col += gold * peak * streak * exp(-age * (2.5 + 2.0 * h.y));
    }
    col += vec3f(1.0, 0.86, 0.6) * a.show.flash * 0.9 * peak;
    return vec4f(clamp(col, vec3f(0.0), vec3f(max(a.headroom, 1.0))), 1.0);
}

// Words: one quad per beat, from an atlas with a line of text per row. `view.at` maps window points to the target.
struct W { @builtin(position) pos: vec4f, @location(0) uv: vec2f, @location(1) alpha: f32, @location(2) heat: f32 }
@vertex fn word_v(@builtin(vertex_index) v: u32, @builtin(instance_index) i: u32) -> W {
    let w = i * 6u;
    let c = vec2f(f32(v & 1u), f32(v >> 1u));
    let q = spun((c - 0.5) * vec2f(1024.0, 160.0) * a.show.words[w + 3u] / 100.0, a.show.words[w + 2u]);
    let alpha = a.show.words[w + 4u];
    let p = select(vec2f(-9.0), (q + vec2f(a.show.words[w], a.show.words[w + 1u]) + view.at.xy) / view.at.zw, alpha > 0.0);
    return W(vec4f(p * vec2f(2.0, -2.0) + vec2f(-1.0, 1.0), 0.0, 1.0), vec2f(c.x, (f32(i) + c.y) / 20.0), alpha, a.show.words[w + 5u]);
}
@fragment fn word_f(in: W) -> @location(0) vec4f {
    let peak = clamp(a.headroom, 1.0, 3.0);
    let ink = textureSample(src, smooth_edge, in.uv).r;
    let glow = textureSampleLevel(src, smooth_edge, in.uv, 3.5).r * 0.6 + textureSampleLevel(src, smooth_edge, in.uv, 4.6).r * 0.7;
    let core = mix(vec3f(0.92), vec3f(1.0, 0.86, 0.55) * peak, in.heat);
    let col = core * ink + vec3f(1.0, 0.38, 0.04) * glow * in.heat * peak * 0.6;
    // A soft shadow keeps it readable over anything, the desktop included.
    let alpha = max(ink, saturate(glow * 1.5) * 0.7);
    return vec4f(min(col, vec3f(max(a.headroom, 1.0))), alpha) * in.alpha;
}

// Glass. Each vertex knows its shard's center, so a shard moves as one stiff piece.
struct Shard { @location(0) at: vec2f, @location(1) center: vec2f, @location(2) rim: f32, @location(3) seed: f32 }
struct G { @builtin(position) pos: vec4f, @location(0) at: vec2f, @location(1) rim: f32, @location(2) glint: f32, @location(3) seed: f32, @location(4) open: f32 }

fn cracked(p: vec2f) -> f32 {
    var v = 0.0;
    for (var i = 0; i < 5; i++) {
        let r = a.show.glass[i * 4 + 2];
        if (r > 0.0) { v = max(v, 1.0 - smoothstep(r * 0.55, r, length(p - vec2f(a.show.glass[i * 4], a.show.glass[i * 4 + 1])))); }
    }
    return v;
}

@vertex fn shard_v(m: Shard) -> G {
    let c = m.center;
    let from_hit = c - vec2f(a.show.glass[16], a.show.glass[17]);
    let away = length(from_hit);
    let h = vec3f(hash(vec2f(m.seed, 1.0)), hash(vec2f(m.seed, 2.0)), hash(vec2f(m.seed, 3.0)));
    let t = max(a.show.broken - away / 2600.0, 0.0);
    let push = from_hit / max(away, 1.0) * (190.0 + 520.0 * h.x) * exp(-away / 420.0) + vec2f((h.y - 0.5) * 160.0, -60.0 - 260.0 * h.z);
    // Broken but still in the frame: each piece sits a hair out of line.
    let loose = cracked(c) * a.show.crack;
    var q = m.at - c;
    let spin = (h.x - 0.5) * 5.0 * t + (h.y - 0.5) * 0.012 * loose;
    let flip = (1.5 + 6.0 * h.z) * t * select(-1.0, 1.0, h.y > 0.5);
    let axis = dir(h.x * 6.283);
    // Turn about an axis in the glass, with a little perspective.
    let along = dot(q, axis);
    let across = dot(q, vec2f(-axis.y, axis.x));
    let z = across * sin(flip);
    q = spun(axis * along + vec2f(-axis.y, axis.x) * across * cos(flip), spin);
    q *= (1.0 + 0.55 * h.x * t) * (1.0 + z / 900.0);
    let p = c + q + push * t + vec2f(0.0, 820.0) * t * t + (h.xy - 0.5) * 2.4 * loose;
    let glint = pow(saturate(sin(flip + h.x * 6.283) * 0.5 + 0.5), 24.0) * smoothstep(0.0, 0.1, t);
    let n = (p + view.at.xy) / view.at.zw;
    return G(vec4f(n * vec2f(2.0, -2.0) + vec2f(-1.0, 1.0), 0.0, 1.0), m.at, m.rim, glint, m.seed, loose);
}
@fragment fn shard_f(in: G) -> @location(0) vec4f {
    let w = max(fwidth(in.rim), 0.001);
    let wide = max(fwidth(in.at.x), 0.25);
    let peak = clamp(a.headroom, 1.0, 3.0);
    let size = vec2f(a.w, a.h);
    // Each piece bends the light its own way.
    let loose = max(in.open, step(0.001, a.show.broken));
    let bend = (hash2(vec2f(in.seed, 9.0)) - 0.5) * 5.0 * loose;
    var col = textureSampleLevel(src, smooth_edge, (in.at + bend) / size, 0.0).rgb;
    let seen = cracked(in.at) * a.show.crack;
    let line = 1.0 - smoothstep(0.35, 0.35 + w * 1.6, in.rim);
    let bevel = exp(-in.rim / 2.6);
    let lit = 0.35 + 0.65 * hash(vec2f(in.seed, floor(atan2(in.at.y, in.at.x) * 40.0)));
    col *= 1.0 + (hash(vec2f(in.seed, 4.0)) - 0.45) * 0.5 * seen;
    col += vec3f(0.8, 0.92, 1.0) * seen * lit * (line * mix(0.8, peak, 0.6) + bevel * 0.12);
    // Seams glow gold as the glass knits back together.
    let knit = select(0.0, seen, a.show.clock > 24.8);
    col += vec3f(1.0, 0.62, 0.16) * knit * bevel * peak * 0.7;
    col += vec3f(0.9, 0.96, 1.0) * in.glint * peak * 0.8;
    return vec4f(min(col, vec3f(max(a.headroom, 1.0))), 1.0);
}

// The show's last pass: the picture on its way to the window. Where the glass is gone, the desktop
// shows through if it can, or else a dark room.
@fragment fn reveal(in: V) -> @location(0) vec4f {
    let c = textureSampleLevel(src, smooth_edge, in.uv, 0.0);
    let room = vec3f(0.004, 0.005, 0.008) * (1.3 - length(in.uv - 0.5)) * (1.0 - view.see_through);
    let alpha = max(c.a, 1.0 - view.see_through);
    return vec4f(finish(c.rgb + room * (1.0 - c.a), in.pos.xy) * step(0.001, alpha), alpha);
}
