// What Windows adds to stage.wgsl and show.wgsl: the same picture in scRGB, on a layer under Blood's text.

// Paper white, in scRGB's units of 80 nits.
@group(0) @binding(4) var<uniform> paper: vec4f;

fn scrgb(p3: vec3f, at: vec2f) -> vec3f {
    // Not clamped: below zero are the colors sRGB lacks, for screens that have them.
    let c = mat3x3f(1.22494, -0.04206, -0.01964, -0.22494, 1.04206, -0.07864, 0.0, 0.0, 1.09828) * p3;
    let noisy = encode(abs(c)) + (hash(at) - 0.5) / 255.0;
    return sign(c) * decode(max(noisy, vec3f(0.0))) * paper.x;
}

@fragment fn under(in: V) -> @location(0) vec4f {
    let p = in.uv * vec2f(a.w, a.h);
    return vec4f(scrgb(max(panel(pixel(p, fwidth(p.x))), vec3f(0.0)), in.pos.xy), 1.0);
}

// The show's last pass. Where the glass is gone, the desktop shows.
@fragment fn above(in: V) -> @location(0) vec4f {
    let c = textureSampleLevel(src, smooth_edge, in.uv, 0.0);
    return vec4f(scrgb(c.rgb, in.pos.xy), c.a);
}
