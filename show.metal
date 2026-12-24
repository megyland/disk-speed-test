// The easter egg, compiled after stage.metal. Three passes: `scene` paints the possessed window with
// its text, `post` glitches it and adds fire and impacts, and the shard pass breaks the glass.

constant float2 EYE_L = float2(150, 204);
constant float2 EYE_R = float2(570, 204);
constant float2 MOUTH = float2(360, 232);
constant sampler LINEAR(filter::linear, mip_filter::linear, address::clamp_to_edge);

static float2 hash2(float2 p) { return float2(hash(p), hash(p + 17.3)); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1.0), f.x), f.y);
}
static float fbm(float2 p) { return noise(p) * 0.55 + noise(p * 2.1 + 7.0) * 0.3 + noise(p * 4.3 + 3.0) * 0.15; }
// Ember to gold to white.
static float3 fire(float h) {
    return float3(1.0, 0.16, 0.01) * smoothstep(0.0, 0.45, h) + float3(0.1, 0.42, 0.02) * smoothstep(0.25, 0.8, h)
         + float3(0.1, 0.35, 0.65) * smoothstep(0.7, 1.0, h);
}

// The dial turns into an eye under two lids.
static void eye(thread float3 &col, Px x, float2 c, float side, constant Show &s) {
    float2 q = x.p - c;
    float d = length(q);
    if (d > 101.0 || s.face <= 0.0) return;
    float ball = cover(d - 98.0, x);
    float3 white = mix(float3(0.62, 0.60, 0.55), float3(0.20, 0.19, 0.18), smoothstep(-20.0, 98.0, length(q + float2(14, 24))));
    white = mix(white, float3(1.0, 0.45, 0.10), s.heat * 0.55);
    // Pupils shrink when it is furious.
    float2 g = q - float2(s.gaze_x, s.gaze_y) * float2(40, 34);
    float gd = length(g), r = mix(40.0, 26.0, max(s.anger, s.heat));
    float3 iris = mix(x.tint, float3(1.0, 0.30, 0.02), s.heat) * (0.35 + 0.65 * noise(float2(atan2(g.y, g.x) * 9.0, gd * 0.12)));
    white = mix(white, iris * mix(0.8, x.peak, s.heat), cover(gd - r - 9.0, x));
    white = mix(white, float3(0.002), cover(gd - r, x));
    float glint = cover(length(g + float2(r * 0.36, r * 0.42)) - r * 0.24, x) + 0.5 * cover(length(g - float2(r * 0.3, r * 0.34)) - r * 0.10, x);
    white += glint * x.peak * 0.8;
    // Lids: the upper one slants inward with anger.
    float open = s.lid;
    float slant = side * q.x * mix(-0.10, 0.52, s.anger);
    float upper = q.y - slant - mix(4.0, -84.0 + 48.0 * s.anger, open);
    float lower = mix(4.0, 88.0 - 20.0 * s.anger, open) - q.y - 0.0016 * q.x * q.x;
    float lid = min(upper, lower);
    white *= mix(0.35, 1.0, smoothstep(0.0, 26.0, upper));
    float3 skin = float3(gray(46)) * (0.55 + 0.6 * weave(x.p * 0.9)) * (1.1 - d / 160.0);
    skin += mix(x.tint * 0.15, float3(1.0, 0.35, 0.03) * x.peak * 0.7, s.heat) * exp(-abs(lid) / 2.2);
    white = mix(skin, white, cover(-lid, x));
    col = mix(col, white, ball * s.face);
}

static void mouth(thread float3 &col, Px x, constant Show &s) {
    float2 q = x.p - MOUTH;
    if (length(q) > 60.0 || s.face <= 0.0) return;
    float2 r = float2(mix(30.0, 44.0, s.mouth), mix(1.6, 44.0, s.mouth));
    // Shut, it curls: down when angry, up when it is over.
    q.y -= (1.0 - s.mouth) * (q.x * q.x * 0.010 - 4.0) * mix(-1.0, 1.0, saturate(s.anger * 2.0));
    float d = (length(q / r) - 1.0) * min(r.x, r.y);
    float3 face = float3(gray(26)) * (0.8 + 0.3 * weave(x.p * 1.4));
    col = mix(col, face, cover(length(x.p - MOUTH) - 47.5, x) * s.face);
    float3 throat = mix(float3(0.004), mix(RED * 0.35, float3(1.0, 0.5, 0.08) * x.peak, s.heat), exp(-length(q - float2(0, r.y * 0.6)) / 18.0) * s.mouth);
    float3 lip = mix(float3(0.75), float3(1.0, 0.45, 0.05) * x.peak, s.heat);
    col = mix(col, mix(lip, throat, smoothstep(0.1, 0.3, s.mouth)), cover(d, x) * s.face);
    col += lip * 0.8 * cover(abs(d) - 1.0, x) * s.mouth * s.face;
}

// Ticks and crosses that have escaped the table.
static void swarm(thread float3 &col, Px x, constant Show &s) {
    for (int layer = 0; layer < 2; layer++) {
        float size = layer ? 104.0 : 58.0;
        float2 g = x.p / size + float2(layer) * 0.37;
        float2 id = floor(g) + float2(layer) * 91.0;
        float beat = s.clock * (layer ? 0.9 : 1.5) + hash(id) * 9.0;
        float2 h = hash2(id + floor(beat) * 1.37);
        if (h.x > s.swarm * (layer ? 0.7 : 1.0)) continue;
        float age = fract(beat);
        float grow = 1.0 + 0.5 * exp(-age * 14.0);
        float2 q = (fract(g) - 0.5 - (hash2(id + floor(beat) * 3.1) - 0.5) * 0.35) * size;
        float tilt = (h.y - 0.5) * 1.1;
        q = float2(q.x * cos(tilt) - q.y * sin(tilt), q.x * sin(tilt) + q.y * cos(tilt));
        float k = (layer ? 4.2 : 2.3) * grow * smoothstep(0.0, 0.05, age);
        if (k < 0.1) continue;
        bool pass = hash(id + floor(beat) * 5.3) > 0.3;
        float m = (mark(q / k, pass) - 0.95) * k;
        float life = 1.0 - smoothstep(0.6, 0.9, age);
        float3 c = mix(pass ? GREEN : RED, float3(1.0, 0.62, 0.08), s.heat * 0.5 * step(0.5, h.y));
        col += c * 0.35 * life * exp(-max(m, 0.0) / (k * 2.0));
        col = mix(col, c * mix(1.0, x.peak, exp(-age * 7.0)), cover(m, x) * life);
    }
}

// Numbers and names swap places while it glitches.
static float2 shuffled(float2 p, constant Show &s) {
    float odds = saturate(s.glitch * 1.2 + s.swarm * 0.4 - 0.1), tick = floor(s.clock * 9.0);
    float2 f = p - float2(604, 390);
    if (f.x > 0.0 && f.x < 104.0 && f.y > 0.0 && f.y < 318.0 && fmod(f.y, 114.0) < 90.0) {
        float2 id = float2(floor(f.x / 52.0), floor(f.y / 114.0) * 8.0 + floor(fmod(f.y, 114.0) / 18.0));
        if (hash(id + tick) < odds) {
            float2 h = hash2(id * 3.1 + tick);
            float2 at = float2(floor(h.x * 2.0) * 52.0, floor(h.y * 3.0) * 114.0 + floor(fract(h.y * 7.7) * 5.0) * 18.0);
            return float2(604, 390) + at + float2(fmod(f.x, 52.0), fmod(fmod(f.y, 114.0), 18.0));
        }
    }
    float2 n = p - float2(4, 412);
    if (n.x > 0.0 && n.x < 84.0 && n.y > 0.0 && n.y < 308.0) {
        float row = floor(n.y / 22.0);
        if (hash(float2(row, tick * 0.37)) < odds * 0.8)
            return float2(p.x, 412.0 + floor(hash(float2(row * 1.9, tick)) * 14.0) * 22.0 + fmod(n.y, 22.0));
    }
    return p;
}

fragment float4 scene(V in [[stage_in]], constant Anim &a [[buffer(0)]], texture2d<float> ui [[texture(0)]]) {
    Px x = pixel(in.uv * float2(a.w, a.h), a);
    constant Show &s = a.show;
    float3 col = panel(x, a);
    eye(col, x, EYE_L, 1.0, s);
    eye(col, x, EYE_R, -1.0, s);
    mouth(col, x, s);
    // The window's own text, except where there is now a face.
    float hide = max(max(cover(length(x.p - EYE_L) - 98.0, x), cover(length(x.p - EYE_R) - 98.0, x)), cover(length(x.p - MOUTH) - 50.0, x)) * s.face;
    // Captions take over the table headings' strip: beats 12 and 19.
    float said = max(s.words[12 * 6 + 4], s.words[19 * 6 + 4]);
    hide = max(hide, said * step(336.0, x.p.y) * step(x.p.y, 362.0));
    float4 t = ui.sample(LINEAR, shuffled(x.p, s) / float2(a.w, a.h), level(0));
    float3 lin = select(pow((t.rgb + 0.055) / 1.055, 2.4), t.rgb / 12.92, t.rgb <= 0.04045);
    col = mix(col, lin + col * (1.0 - t.a), 1.0 - hide);
    swarm(col, x, s);
    return float4(col, 1.0);
}

static float flames(float2 p, float2 c, float r, float t) {
    float2 q = p - c;
    q.y *= q.y < 0.0 ? 0.62 : 1.12;
    float lick = fbm(float2(p.x * 0.035, p.y * 0.03 + t * 3.4)) - 0.42;
    return 1.0 - max(length(q) - r - lick * 46.0, 0.0) / 34.0;
}

fragment float4 post(V in [[stage_in]], constant Anim &a [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    constant Show &s = a.show;
    float2 size = float2(a.w, a.h);
    float peak = clamp(a.headroom, 1.0, 3.0);
    float2 p = in.uv * size - float2(s.shake_x, s.shake_y);

    // Torn bands and blocks, re-dealt a few times a second.
    float tick = floor(s.clock * 11.0);
    float band = floor(p.y / (10.0 + 50.0 * hash(float2(tick, 3.0))));
    float torn = step(1.0 - 0.34 * s.glitch, hash(float2(band, tick)));
    // Tears are gentler over the face, so it can still act.
    float calm = mix(1.0, 0.3, s.face * step(72.0, p.y) * step(p.y, 336.0));
    p.x += torn * (hash(float2(band, tick + 0.5)) - 0.5) * 130.0 * s.glitch * calm;
    float2 block = floor(p / float2(90, 34));
    float odd = step(1.0 - 0.13 * s.glitch * calm, hash(block + tick * 0.71));
    p += odd * (hash2(block + tick) - 0.5) * 90.0 * s.glitch;

    // Shockwaves bend the picture on their way out.
    for (int i = 0; i < 6; i++) {
        float age = s.hits[i * 4 + 2], power = s.hits[i * 4 + 3];
        if (power <= 0.0) continue;
        float2 q = p - float2(s.hits[i * 4], s.hits[i * 4 + 1]);
        float d = length(q), r = 620.0 * power * (1.0 - exp(-age * 3.2));
        p -= q / max(d, 1.0) * 16.0 * power * exp(-age * 4.0) * exp(-pow((d - r) / 26.0, 2.0));
    }

    float split = 0.6 * s.heat + 7.0 * s.glitch * (0.3 + torn) + 0.35 * length(float2(s.shake_x, s.shake_y));
    float3 col = float3(src.sample(LINEAR, (p + float2(split, 0)) / size).r, src.sample(LINEAR, p / size).g,
                        src.sample(LINEAR, (p - float2(split, 0)) / size).b);
    // Some blocks come back in the wrong colors.
    float wrong = max(odd, torn * step(0.6, hash(float2(band, tick + 2.0)))) * step(0.15, s.glitch);
    float3 swapped = hash(block + tick * 1.9) > 0.5 ? col.brg * float3(1.6, 0.8, 1.5) : col.gbr * float3(0.7, 1.7, 1.2);
    col = mix(col, swapped + float3(0.05, 0.0, 0.07) * odd, wrong);
    col *= 1.0 - 0.25 * s.glitch * step(0.5, fract(in.uv.y * a.h / 4.0));

    float lum = dot(col, float3(0.25, 0.6, 0.15));
    col = mix(col, lum * float3(1.7, 0.95, 0.3), 0.45 * s.heat);
    if (s.heat > 0.01) {
        float f = max(max(flames(p, EYE_L, 112.0, s.clock), flames(p, EYE_R, 112.0, s.clock + 5.0)), flames(p, MOUTH, 56.0, s.clock + 9.0));
        // Burns around the face, not over it.
        float outside = min(min(length(p - EYE_L) - 108.0, length(p - EYE_R) - 108.0), length(p - MOUTH) - 54.0);
        float h = saturate(f) * s.heat;
        // White-hot only at the root of a flame, right against the metal.
        float root = exp(-max(outside, 0.0) / 16.0);
        float3 burn = fire(h * mix(0.55, 1.0, root)) * h * mix(0.75, 0.6 * peak + 0.3, root) * smoothstep(0.0, 9.0, outside);
        col = col * (1.0 - 0.7 * h * smoothstep(0.0, 9.0, outside)) + burn;
        col += float3(1.0, 0.42, 0.05) * 0.10 * s.heat * exp(-max(outside, 0.0) / 90.0) * step(0.0, outside);
    }

    // Impacts: a white-gold core, a ring, and a spray of sparks.
    for (int i = 0; i < 6; i++) {
        float age = s.hits[i * 4 + 2], power = s.hits[i * 4 + 3];
        if (power <= 0.0) continue;
        float2 q = p - float2(s.hits[i * 4], s.hits[i * 4 + 1]);
        float d = length(q), r = 620.0 * power * (1.0 - exp(-age * 3.2)), fade = exp(-age * 4.2);
        float3 gold = mix(float3(0.55, 0.85, 1.0), float3(1.0, 0.62, 0.14), max(s.heat, 0.35));
        col += gold * fade * (0.9 * peak * exp(-pow((d - r) / (3.0 + 10.0 * age), 2.0)) + 0.25 * exp(-abs(d - r) / 30.0));
        col += (gold + 0.25) * peak * 0.8 * exp(-age * 11.0) * exp(-d / (70.0 * power));
        float ember = fbm(q * 0.02 + float2(0, age * 2.0));
        col += float3(1.0, 0.35, 0.04) * 0.35 * power * exp(-age * 3.0) * smoothstep(0.35, 0.8, ember) * exp(-d / (60.0 + 190.0 * age));
        float n = 44.0, turn = (atan2(q.y, q.x) / (2.0 * PI) + 0.5) * n;
        float2 h = hash2(float2(floor(turn), float(i) + power * 7.0));
        float reach = (90.0 + 520.0 * h.x * power) * (1.0 - exp(-age * 3.6));
        float lane = abs(fract(turn) - 0.5) * 2.0 * PI * d / n;
        float streak = smoothstep(26.0 * fade + 3.0, 0.0, abs(d - reach)) * smoothstep(2.0, 0.6, lane);
        col += gold * peak * streak * exp(-age * (2.5 + 2.0 * h.y));
    }
    col += float3(1.0, 0.86, 0.6) * s.flash * 0.9 * peak;
    col += (hash(in.pos.xy) - 0.5) / 700.0 * sqrt(max(col, 0.0) + 0.002);
    return float4(clamp(col, 0.0, max(a.headroom, 1.0)), 1.0);
}

// Words: one quad per beat, from an atlas with a line of text per row. `view` maps window points to the target.
struct W { float4 pos [[position]]; float2 uv; float alpha, heat; };
vertex W word_v(uint v [[vertex_id]], uint i [[instance_id]], constant Anim &a [[buffer(0)]], constant float4 &view [[buffer(1)]]) {
    constant float *w = a.show.words + i * 6;
    float2 c = float2(v & 1, v >> 1);
    float2 q = (c - 0.5) * float2(1024, 160) * w[3] / 100.0;
    q = float2(q.x * cos(w[2]) - q.y * sin(w[2]), q.x * sin(w[2]) + q.y * cos(w[2]));
    float2 p = (q + float2(w[0], w[1]) + view.xy) / view.zw;
    return { float4((w[4] > 0.0 ? p : float2(-9)) * float2(2, -2) + float2(-1, 1), 0, 1), float2(c.x, (float(i) + c.y) / 20.0), w[4], w[5] };
}
fragment float4 word_f(W in [[stage_in]], constant Anim &a [[buffer(0)]], texture2d<float> atlas [[texture(0)]]) {
    float peak = clamp(a.headroom, 1.0, 3.0);
    float ink = atlas.sample(LINEAR, in.uv).r;
    float glow = atlas.sample(LINEAR, in.uv, level(3.5)).r * 0.6 + atlas.sample(LINEAR, in.uv, level(4.6)).r * 0.7;
    float3 core = mix(float3(0.92), float3(1.0, 0.86, 0.55) * peak, in.heat);
    float3 col = core * ink + float3(1.0, 0.38, 0.04) * glow * in.heat * peak * 0.6;
    // A soft shadow keeps it readable over anything, the desktop included.
    float alpha = max(ink, saturate(glow * 1.5) * 0.7);
    return float4(min(col, max(a.headroom, 1.0)), alpha) * in.alpha;
}

// Glass. Each vertex knows its shard's center, so a shard moves as one stiff piece.
struct Shard { packed_float2 at, center; float rim, seed; };
struct G { float4 pos [[position]]; float2 at; float rim, glint, seed, open; };

static float cracked(float2 p, constant Show &s) {
    float v = 0.0;
    for (int i = 0; i < 5; i++) {
        float r = s.glass[i * 4 + 2];
        if (r > 0.0) v = max(v, smoothstep(r, r * 0.55, length(p - float2(s.glass[i * 4], s.glass[i * 4 + 1]))));
    }
    return v;
}

vertex G shard_v(uint v [[vertex_id]], constant Anim &a [[buffer(0)]], constant float4 &view [[buffer(1)]], constant Shard *m [[buffer(2)]]) {
    constant Show &s = a.show;
    float2 at = m[v].at, c = m[v].center;
    float seed = m[v].seed;
    float2 from = c - float2(s.glass[16], s.glass[17]);
    float away = length(from);
    float3 h = float3(hash(float2(seed, 1)), hash(float2(seed, 2)), hash(float2(seed, 3)));
    float t = max(s.broken - away / 2600.0, 0.0);
    float2 push = from / max(away, 1.0) * (190.0 + 520.0 * h.x) * exp(-away / 420.0) + float2((h.y - 0.5) * 160.0, -60.0 - 260.0 * h.z);
    // Broken but still in the frame: each piece sits a hair out of line.
    float loose = cracked(c, s) * s.crack;
    float2 q = at - c;
    float spin = (h.x - 0.5) * 5.0 * t + (h.y - 0.5) * 0.012 * loose;
    float flip = (1.5 + 6.0 * h.z) * t * (h.y > 0.5 ? 1.0 : -1.0);
    float2 axis = dir(h.x * 6.283);
    // Turn about an axis in the glass, with a little perspective.
    float along = dot(q, axis), across = dot(q, float2(-axis.y, axis.x));
    float z = across * sin(flip);
    q = axis * along + float2(-axis.y, axis.x) * across * cos(flip);
    q = float2(q.x * cos(spin) - q.y * sin(spin), q.x * sin(spin) + q.y * cos(spin));
    q *= (1.0 + 0.55 * h.x * t) * (1.0 + z / 900.0);
    float2 p = c + q + push * t + float2(0, 820.0) * t * t + (h.xy - 0.5) * 2.4 * loose;
    float glint = pow(saturate(sin(flip + h.x * 6.283) * 0.5 + 0.5), 24.0) * smoothstep(0.0, 0.1, t);
    float2 n = (p + view.xy) / view.zw;
    return { float4(n * float2(2, -2) + float2(-1, 1), 0, 1), at, m[v].rim, glint, seed, loose };
}
fragment float4 shard_f(G in [[stage_in]], constant Anim &a [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    constant Show &s = a.show;
    float peak = clamp(a.headroom, 1.0, 3.0);
    float2 size = float2(a.w, a.h);
    // Each piece bends the light its own way.
    float loose = max(in.open, step(0.001, s.broken));
    float2 bend = (hash2(float2(in.seed, 9)) - 0.5) * 5.0 * loose;
    float3 col = src.sample(LINEAR, (in.at + bend) / size).rgb;
    float show = cracked(in.at, s) * s.crack;
    float w = max(fwidth(in.rim), 0.001);
    float line = 1.0 - smoothstep(0.35, 0.35 + w * 1.6, in.rim);
    float bevel = exp(-in.rim / 2.6);
    float lit = 0.35 + 0.65 * hash(float2(in.seed, floor(atan2(in.at.y, in.at.x) * 40.0)));
    col *= 1.0 + (hash(float2(in.seed, 4)) - 0.45) * 0.5 * show;
    col += float3(0.8, 0.92, 1.0) * show * lit * (line * mix(0.8, peak, 0.6) + bevel * 0.12);
    // Seams glow gold as the glass knits back together.
    float knit = s.clock > 24.8 ? show : 0.0;
    col += float3(1.0, 0.62, 0.16) * knit * bevel * peak * 0.7;
    col += float3(0.9, 0.96, 1.0) * in.glint * peak * 0.8;
    float2 aa = float2(fwidth(in.at.x), 0);
    float corner = saturate(0.5 - box(in.at, size * 0.5, size * 0.5, 16.0) / max(aa.x, 0.25));
    return float4(min(col, max(a.headroom, 1.0)) * corner, corner);
}
