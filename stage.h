// What every host shares: the data Blood fills in, and the glass the easter egg breaks.
#pragma once
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { CELLS = 84, LINES = 20 };
// Mirrors of `Target` and `Anim` in stage.blood, and `Show` in show.blood.
typedef struct { float write, read, hold_write, hold_read, phase, progress, ripple, calm, show, tint[3], graphing, graph[120], cells[CELLS]; } Target;
typedef struct {
    float clock, face, lid, anger, gaze_x, gaze_y, mouth, heat, glitch, swarm, shake_x, shake_y;
    float crack, broken, flash, dizzy;
    float hits[24], glass[20], words[LINES * 6];
} Show;
typedef struct {
    float w, h, time, headroom, mouse_x, mouse_y, light_x, light_y;
    float write_pos, write_vel, write_glow, write_hold, read_pos, read_vel, read_glow, read_hold;
    float spin, run, progress, press, hover, intro, ripple, down;
    float cells[CELLS], pulse[CELLS];
    float tint[3], graphing, graph[120];
    Show show;
} Anim;
_Static_assert(sizeof(Target) == 217 * 4 && sizeof(Anim) == 496 * 4, "keep in step with stage.blood");

typedef uint32_t (*StepFn)(Anim *a, const Target *t, float dt);

// A new target replaces the old one, except for one-shot requests no frame has seen yet.
static inline void merge_target(Target *to, const Target *t) {
    float ripple = fmaxf(to->ripple, t->ripple), show = t->show != 0 ? t->show : to->show;
    *to = *t;
    to->show = show;
    to->ripple = ripple;
}

// The Start button: a 58 pt circle at (360, 232), as laid out in main.blood.
static inline void move_mouse(Anim *a, float x, float y) {
    a->mouse_x = x;
    a->mouse_y = y;
    a->hover = hypotf(x - 360, y - 232) < 58 ? 1 : 0;
}

// One corner of a glass shard. Mirrored by `Shard` in show.metal and show.wgsl.
typedef struct { float x, y, cx, cy, rim, seed; } Shard;

static inline float roll(void) { return (float)(rand() % 10000) / 10000.0f; }

// Cuts the window into shards: Voronoi cells, small around each impact and large elsewhere.
// Returns the corners, three a triangle; the caller frees them.
static inline Shard *cut_glass(const Anim *a, size_t *corners) {
    enum { MOST = 320, SIDES = 48 };
    typedef struct { double x, y; } P;
    float w = a->w, h = a->h;
    const float *hit = a->show.glass;
    P site[MOST];
    int n = 0;
    for (int k = 0; k < 5; k++) {
        // Rings of sites on shared spokes: the cells between them crack like a spider's web.
        float spoke[9], turn = roll() * 6.28f;
        for (int i = 0; i < 9; i++) spoke[i] = turn + (i + roll() * 0.6f) * 6.2832f / 9;
        for (int ring = 0; ring < 5; ring++) for (int i = 0; i < 9; i++) {
            float at = spoke[i] + (roll() - 0.5f) * 0.1f, r = (9 + ring * 14 + ring * ring * 6) * (0.88f + 0.24f * roll());
            P p = {hit[k * 4] + cosf(at) * r, hit[k * 4 + 1] + sinf(at) * r};
            // A site outside the window would leave a hole in it.
            if (p.x >= 0 && p.x < w && p.y >= 0 && p.y < h) site[n++] = p;
        }
    }
    for (int i = 0; i < 81 && n < MOST; i++) {
        float x = roll(), y = roll();
        P p = {(i % 9 + 0.1f + 0.8f * x) * w / 9, (i / 9 + 0.1f + 0.8f * y) * h / 9};
        int clear = 1;
        for (int k = 0; k < 5; k++) clear &= hypot(p.x - hit[k * 4], p.y - hit[k * 4 + 1]) > 165;
        if (clear) site[n++] = p;
    }
    *corners = 0;
    Shard *out = malloc((size_t)n * SIDES * 3 * sizeof(Shard));
    if (!out) return NULL;
    for (int i = 0; i < n; i++) {
        P poly[SIDES] = {{0, 0}, {w, 0}, {w, h}, {0, h}}, next[SIDES];
        int sides = 4;
        for (int j = 0; j < n; j++) {
            if (j == i) continue;
            // Keep the half nearer to site i than to site j.
            double nx = site[j].x - site[i].x, ny = site[j].y - site[i].y;
            double edge = nx * (site[i].x + site[j].x) / 2 + ny * (site[i].y + site[j].y) / 2;
            int m = 0;
            for (int s = 0; s < sides && m < SIDES - 2; s++) {
                P p = poly[s], q = poly[(s + 1) % sides];
                double dp = p.x * nx + p.y * ny - edge, dq = q.x * nx + q.y * ny - edge;
                if (dp <= 0) next[m++] = p;
                if ((dp < 0 && dq > 0) || (dp > 0 && dq < 0))
                    next[m++] = (P){p.x + (q.x - p.x) * dp / (dp - dq), p.y + (q.y - p.y) * dp / (dp - dq)};
            }
            sides = m;
            memcpy(poly, next, sizeof(P) * (size_t)m);
        }
        float cx = (float)site[i].x, cy = (float)site[i].y, seed = (float)i;
        for (int s = 0; s < sides; s++) {
            P p = poly[s], q = poly[(s + 1) % sides];
            double len = hypot(q.x - p.x, q.y - p.y);
            if (len < 0.01) continue;
            float rim = (float)(fabs((q.x - p.x) * (p.y - cy) - (p.x - cx) * (q.y - p.y)) / len);
            out[(*corners)++] = (Shard){cx, cy, cx, cy, rim, seed};
            out[(*corners)++] = (Shard){(float)p.x, (float)p.y, cx, cy, 0, seed};
            out[(*corners)++] = (Shard){(float)q.x, (float)q.y, cx, cy, 0, seed};
        }
    }
    return out;
}
