import Metal
import Foundation

// The reef aquarium wallpaper: a salt-water tank seen from the side. A bank of pebbles, sea
// glass and glass marbles on gravel, anemones swaying on it, reef fish swimming over it,
// bubbles, and the light rippling down from the surface.
//
// Nothing here is a particle. The stones never move, so they are painted once, back to front,
// into two pictures: the tank with the bank (layer A) and the nearest row of stones (layer B).
// Each frame draws A, the anemones, fish and bubbles, then B over them, so fish pass behind
// the front stones. The rippling light is a small picture of its own, laid over both layers.

let aquariumShaderSource = """

struct AqOut {
    float4 pos [[position]];
    float2 uv;
    float4 a [[flat]];
    float4 b [[flat]];
    float4 c [[flat]];
};

constant float3 aqWater = float3(0.05, 0.27, 0.42);

// The far edge of the bank of stones: its height on screen (y down) at x, in screen heights.
static float aqTop(float x, float aspect) {
    float d = (x - 0.27 * aspect) / 0.42, e = (x - 0.80 * aspect) / 0.30;
    return 0.60 + 0.035 * sin(x * 2.1 + 0.5) + 0.02 * sin(x * 5.3 + 2.0) - 0.10 * exp(-d * d) - 0.06 * exp(-e * e);
}

static float3 aqHue(float h) {
    float3 k = fract(float3(h, h + 2.0 / 3.0, h + 1.0 / 3.0)) * 6.0;
    return clamp(abs(k - 3.0) - 1.0, 0.0, 1.0);
}

// ---- the still picture ----

// The tank behind everything: water, far rocks, the sand under the stones.
fragment float4 aqBackdrop(BlitOut in [[stage_in]], constant Uniforms &U [[buffer(0)]]) {
    float2 uv = in.uv;
    float x = uv.x * U.aspect, y = uv.y;
    float3 col = mix(float3(0.20, 0.62, 0.74), float3(0.05, 0.30, 0.47), smoothstep(0.0, 0.45, y));
    col = mix(col, float3(0.03, 0.17, 0.30), smoothstep(0.40, 0.80, y));
    // rocks far off in the haze, two ridges
    float r1 = 0.40 + 0.16 * hhFbm(float2(x * 1.3 + 4.0, 1.0)) - 0.10 * exp(-pow((x - 0.75 * U.aspect) / 0.5, 2.0));
    col = mix(col, float3(0.04, 0.21, 0.34), 0.75 * smoothstep(r1 - 0.012, r1 + 0.02, y));
    float r2 = 0.50 + 0.14 * hhFbm(float2(x * 2.1 + 9.0, 3.0)) - 0.08 * exp(-pow((x - 0.2 * U.aspect) / 0.4, 2.0));
    col = mix(col, float3(0.03, 0.15, 0.26), 0.85 * smoothstep(r2 - 0.008, r2 + 0.015, y));
    // sand
    float top = aqTop(x, U.aspect);
    float grain = hhNoise(float2(x, y) * 900.0) * 0.5 + hhNoise(float2(x, y) * 300.0) * 0.5;
    float depth = clamp((1.0 - y) / (1.0 - top), 0.0, 1.0);
    float3 sand = float3(0.80, 0.60, 0.40) * (0.65 + 0.5 * grain);
    sand = mix(sand, aqWater, depth * 0.6);
    col = mix(col, sand, smoothstep(top - 0.004, top + 0.006, y));
    return float4(col, 1.0);
}

// One stone. They are drawn in order of their ids, the farthest first.
vertex AqOut aqPebbleVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float z = 1.0 - (float(iid) + 0.5) / float(U.count);          // 1 at the back of the bank, 0 at the front glass
    float r0 = rnd(iid, 0u), r1 = rnd(iid, 1u), r2 = rnd(iid, 2u), r3 = rnd(iid, 3u), r4 = rnd(iid, 4u);
    float x = (r0 * 1.12 - 0.06) * U.aspect;
    float persp = mix(1.0, 0.40, z);

    // kind: 0 gravel, 1 matte stone, 2 frosted sea glass, 3 clear glass, 4 pearly marble
    float kind; float rad; float flat;
    if (r1 < 0.955) { kind = 0.0; rad = 0.004 + 0.008 * r2 * r2; flat = 0.55 + 0.4 * r3; }
    else {
        float k = (r1 - 0.955) / 0.045;
        kind = k < 0.50 ? 1.0 : (k < 0.80 ? 2.0 : (k < 0.93 ? 3.0 : 4.0));
        rad = 0.017 * exp(1.25 * r2 * r2 + 0.45 * r2);                 // a few large, many middling
        if (kind == 4.0) rad = 0.013 + 0.014 * r2;
        flat = kind >= 3.0 ? 0.92 + 0.08 * r3 : 0.58 + 0.34 * r3;
    }
    rad *= persp;
    float top = aqTop(x, U.aspect);
    float yb = mix(1.03, top, pow(z, 0.85));
    float y = yb - rad * flat * (kind == 0.0 ? 0.3 : 0.75);

    float3 col;
    float pick = r4 * 11.0;
    if (kind == 0.0) {
        col = pick < 3.5 ? float3(0.93, 0.52, 0.22) : (pick < 6.0 ? float3(0.85, 0.68, 0.48) : (pick < 7.5 ? float3(0.50, 0.36, 0.28)
            : (pick < 9.5 ? float3(0.95, 0.91, 0.84) : float3(0.28, 0.29, 0.34))));
    } else if (kind == 1.0) {
        col = pick < 3.0 ? float3(0.95, 0.94, 0.91) : (pick < 5.0 ? float3(0.92, 0.85, 0.73) : (pick < 7.0 ? float3(0.72, 0.78, 0.86)
            : (pick < 8.5 ? float3(0.46, 0.51, 0.61) : (pick < 10.0 ? float3(0.95, 0.74, 0.74) : float3(0.97, 0.66, 0.36)))));
    } else if (kind == 2.0) {
        col = pick < 2.5 ? float3(0.45, 0.82, 0.78) : (pick < 4.5 ? float3(0.58, 0.86, 0.94) : (pick < 6.0 ? float3(0.98, 0.80, 0.36)
            : (pick < 7.5 ? float3(0.98, 0.58, 0.26) : (pick < 9.0 ? float3(0.80, 0.72, 0.95) : (pick < 10.0 ? float3(0.70, 0.90, 0.66) : float3(0.97, 0.70, 0.78))))));
    } else if (kind == 3.0) {
        col = pick < 4.0 ? float3(0.25, 0.75, 0.80) : (pick < 7.0 ? float3(0.30, 0.55, 0.95) : (pick < 9.0 ? float3(0.98, 0.72, 0.20) : float3(0.55, 0.90, 0.60)));
    } else {
        col = float3(1.0);
    }

    float2 ext = float2(rad, rad * flat) * 1.5;                       // room for the shadow around it
    float2 p = float2(x, y) + float2(corner.x, -corner.y) * ext;
    AqOut o;
    o.pos = float4(p.x / U.aspect * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    o.uv = corner * 1.5;
    o.a = float4(col, kind);
    o.b = float4(rnd(iid, 6u) * 6.2832, rnd(iid, 7u) * 6.2832, z, rnd(iid, 8u));
    o.c = float4(rad * U.heightPx, flat, 0.0, 0.0);
    return o;
}

fragment float4 aqPebbleFragment(AqOut in [[stage_in]]) {
    float2 p = in.uv;                                   // y up
    float kind = in.a.w, z = in.b.z, seed = in.b.w;
    float th = atan2(p.y, p.x), rho = length(p);
    float R = 1.0 + (kind >= 3.0 ? 0.0 : 0.07 * sin(2.0 * th + in.b.x) + 0.045 * sin(3.0 * th + in.b.y));
    float q = rho / R;
    float aa = 1.5 / max(in.c.x, 1.0);
    float cover = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, q);

    float h = sqrt(max(1.0 - q * q, 0.0));
    float3 n = normalize(float3(p / R * (kind >= 3.0 ? 1.0 : 0.85), h + 0.04));
    float3 L = normalize(float3(-0.35, 0.75, 0.55));
    float diff = max(dot(n, L), 0.0);
    float wrap = 0.35 + 0.65 * diff;
    float3 H = normalize(L + float3(0, 0, 1));
    float nh = max(dot(n, H), 0.0);
    float rim = pow(1.0 - h, 3.0);
    float3 base = in.a.rgb;
    float3 col;
    if (kind <= 1.0) {
        // stone: matte, a little speckled, a soft sheen
        float speck = hhNoise(p * 7.0 + seed * 50.0) * 0.6 + hhNoise(p * 23.0 + seed * 90.0) * 0.4;
        col = base * (0.86 + 0.24 * speck) * (0.30 + 0.85 * wrap);
        col += float3(1.0, 0.85, 0.7) * base * 0.14 * max(-n.y, 0.0);
        col += 0.22 * pow(nh, 28.0);
    } else if (kind == 2.0) {
        // sea glass: frosted, the light glows through to the far side
        float through = pow(max(dot(normalize(p + 1e-4), -normalize(L.xy)), 0.0), 1.5) * q;
        col = base * (0.50 + 0.50 * wrap) + base * 0.55 * through;
        col += 0.20 * rim + 0.30 * pow(nh, 10.0);
    } else if (kind == 3.0) {
        // clear glass: dark where you look through it, the light gathered in a bright crescent below
        float t = max(dot(normalize(p + 1e-4), -normalize(L.xy)), 0.0);
        float focus = smoothstep(0.25, 1.0, q * t);
        float swirl = hhNoise(float2(th * 2.0 + seed * 20.0, q * 4.0));
        col = base * (0.42 + 1.5 * focus * focus + 0.30 * swirl * (1.0 - q)) + base * base * 0.25 * h;
        col += float3(0.78, 0.92, 1.0) * rim * 0.65;
        col += 1.3 * pow(nh, 220.0) + 0.25 * pow(max(dot(n, normalize(float3(0.5, 0.5, 0.7))), 0.0), 90.0);
    } else {
        // pearly marble: the colour turns with the surface
        float hue = fract(dot(n.xy, float2(0.30, 0.20)) + seed);
        col = mix(aqHue(hue), float3(1.0), 0.50) * (0.40 + 0.85 * wrap);
        col += float3(0.8, 0.9, 1.0) * rim * 0.4 + 1.2 * pow(nh, 160.0);
    }
    col *= 0.72 + 0.28 * smoothstep(-1.0, -0.15, p.y / R);          // darker where it sits in the others
    col = mix(col, aqWater, z * 0.55) * mix(1.0, 0.8, z);

    // the shadow it throws on what is under it
    float2 ps = (p - float2(0.06, -0.30));
    float shadow = 0.50 * (1.0 - smoothstep(0.70, 1.42, length(ps))) * (1.0 - z * 0.5);
    float a = cover + (1.0 - cover) * shadow;
    return float4(col * cover, a);
}

// ---- the light ----

// Ripples of light on the floor, drawn small and enlarged.
fragment float4 aqCaustic(BlitOut in [[stage_in]], constant Uniforms &U [[buffer(0)]]) {
    float t = U.time;
    float y = in.uv.y;
    float2 q = float2(in.uv.x * U.aspect, y * 1.7) * mix(22.0, 13.0, y);
    float c = 0.0;
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        q += 0.75 * float2(sin(q.y * 1.3 + t * 0.55 + fi * 2.1), cos(q.x * 1.5 - t * 0.47 + fi * 1.3));
        float w = abs(sin(q.x * 1.1 + fi) + sin(q.y * 1.2 - fi * 1.7));
        c += 1.0 / (0.35 + 4.0 * w);
    }
    c = smoothstep(1.2, 5.5, c);
    return float4(c, c, c, 1.0);
}

// Lays one of the still layers on the screen, lit by the ripples; `count` 0 is the tank, 1 the front stones.
fragment float4 aqComposite(BlitOut in [[stage_in]], texture2d<float> layer [[texture(0)]], texture2d<float> caustic [[texture(1)]],
                            constant Uniforms &U [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float4 px = layer.sample(s, in.uv);
    float c = caustic.sample(s, in.uv).r;
    float y = in.uv.y, x = in.uv.x * U.aspect;
    float top = aqTop(x, U.aspect);
    float lit = 0.88 + 0.50 * c * smoothstep(top - 0.02, top + 0.06, y);
    float3 col = px.rgb * lit;
    if (U.count == 0u) {
        // shafts of light slanting down through the water
        float s1 = sin((x + y * 0.42) * 7.0 + U.time * 0.13) * 0.5 + 0.5;
        float s2 = sin((x + y * 0.42) * 17.0 - U.time * 0.21 + 1.3) * 0.5 + 0.5;
        float rays = pow(s1, 3.0) * 0.7 + pow(s2, 4.0) * 0.4;
        col += float3(0.40, 0.75, 0.85) * rays * 0.16 * (1.0 - smoothstep(0.05, 0.62, y));
    }
    return float4(col, px.a);
}

// ---- the anemones ----

constant float4 aqFlowers[5] = {       // x (share of the width), y, size, colour
    float4(0.30, 0.600, 0.120, 0.0), float4(0.63, 0.690, 0.105, 1.0), float4(0.86, 0.640, 0.085, 2.0),
    float4(0.10, 0.730, 0.080, 2.0), float4(0.47, 0.780, 0.070, 0.0)
};

// One tentacle: 110 to an anemone, in five rings, the outer ring first and each ring from the back round to the front.
vertex AqOut aqPetalVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    uint f = iid / 110u, k = iid % 110u, ring = k / 22u, j = k % 22u;
    float4 F = aqFlowers[f];
    float fr = float(ring) / 4.0;
    float side = (j & 1u) ? 1.0 : -1.0;
    float th = 1.5708 + side * 3.14159 * (float(j / 2u) + 0.5 + 0.5 * float(ring & 1u)) / 11.5;
    float t = U.time;
    th += 0.10 * sin(t * 0.8 + float(f) * 2.0 + fr * 2.5 + float(j) * 0.4);
    float size = F.z;
    float len = size * mix(1.0, 0.36, fr) * (0.9 + 0.2 * rnd(iid, 1u)) * (1.0 + 0.06 * sin(t * 1.1 + float(k)));
    float2 d = float2(cos(th) * (1.0 - 0.12 * fr), sin(th) * 0.52 + 0.30 * fr + 0.10);        // y up; the inner rings stand up
    d.x += 0.10 * sin(t * 0.6 + float(f) * 1.7 + d.y * 3.0);                                     // the whole head leans with the swell
    float2 perp = normalize(float2(-d.y, d.x));
    float2 base = float2(F.x * U.aspect, F.y) + float2(d.x, -d.y) * size * 0.06;
    float along = corner.y * 0.5 + 0.5;
    float2 p = base + float2(d.x, -d.y) * len * along + float2(perp.x, -perp.y) * len * 0.15 * corner.x;
    float3 inner, tip;
    if (F.w == 0.0) { inner = float3(0.98, 0.50, 0.10); tip = float3(1.0, 0.90, 0.45); }
    else if (F.w == 1.0) { inner = float3(0.80, 0.16, 0.52); tip = float3(1.0, 0.86, 0.92); }
    else { inner = float3(0.42, 0.26, 0.82); tip = float3(0.88, 0.84, 1.0); }
    AqOut o;
    o.pos = float4(p.x / U.aspect * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    o.uv = float2(corner.x, along);
    o.a = float4(inner, fr);
    o.b = float4(tip, sin(th));
    o.c = float4(len * U.heightPx, 0.0, 0.0, 0.0);
    return o;
}

fragment float4 aqPetalFragment(AqOut in [[stage_in]]) {
    float v = in.uv.y, x = in.uv.x;
    float w = pow(sin(3.14159 * clamp(v * 0.90 + 0.10, 0.0, 1.0)), 0.6);
    float e = abs(x) / w;
    float aa = 8.0 / max(in.c.x, 1.0);
    float a = (1.0 - smoothstep(1.0 - aa, 1.0, e)) * smoothstep(0.0, 0.04, v);
    float3 col = mix(in.a.rgb, in.b.rgb, smoothstep(0.15, 0.95, v));
    col *= 0.62 + 0.38 * (1.0 - e * e);                              // round across
    col *= 0.80 + 0.20 * in.a.w + 0.12 * in.b.w;                     // the inner rings and the back catch more light
    col += 0.10 * smoothstep(0.7, 1.0, v);
    return float4(col * a, a);
}

// ---- the fish ----

// Twenty-two fish: twelve on their own and a shoal of ten. Each swims to and fro, turning at the ends.
vertex AqOut aqFishVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float t = U.time;
    bool shoal = iid >= 12u;
    uint lead = shoal ? 100u : iid;                                  // the shoal shares one path
    float r0 = rnd(lead, 0u), r1 = rnd(lead, 1u), r2 = rnd(lead, 2u), r3 = rnd(lead, 3u);
    float species = shoal ? 4.0 : float(iid % 6u == 4u ? 0u : iid % 6u);
    float w = (0.045 + 0.05 * r0) * 1.55 / U.aspect * (shoal ? 1.3 : 1.0);
    float ph = t * w + r1 * 6.2832;
    float x = U.aspect * (0.5 + 0.47 * sin(ph)) + 0.05 * sin(t * 0.31 + r2 * 9.0);
    float y = mix(0.14, 0.64, r3) + 0.06 * sin(t * 0.23 + r2 * 20.0) + 0.015 * sin(t * 0.9 + r1 * 30.0);
    float facing = clamp(cos(ph) * 7.0, -1.0, 1.0);                  // -1 swimming left .. 1 right, through 0 as it turns
    float size = shoal ? 0.026 : mix(0.042, 0.075, rnd(iid, 5u));
    float depth = shoal ? 0.35 : rnd(iid, 6u);
    if (shoal) {
        x += gauss(iid, 7u) * 0.075 + 0.012 * sin(t * 0.7 + float(iid));
        y += gauss(iid, 9u) * 0.035 + 0.008 * sin(t * 0.9 + float(iid) * 2.0);
        size *= 0.85 + 0.3 * rnd(iid, 5u);
    }
    size *= mix(1.0, 0.62, depth);
    float tilt = 0.25 * cos(t * 0.23 + r2 * 20.0) * 0.06 / 0.05 * 0.2;
    float turn = max(abs(facing), 0.16);
    float2 local = float2(corner.x * size * turn, corner.y * size * 0.62);
    float cs = cos(tilt * sign(facing)), sn = sin(tilt * sign(facing));
    float2 p = float2(x, y) + float2(local.x * cs - local.y * sn, -(local.x * sn + local.y * cs));
    AqOut o;
    o.pos = float4(p.x / U.aspect * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    o.uv = float2(corner.x * (facing < 0.0 ? -1.0 : 1.0), corner.y * 0.62);
    o.a = float4(species, t * (5.0 + 3.0 * rnd(iid, 11u)) + float(iid) * 1.7, depth * 0.55, rnd(iid, 12u));
    o.b = float4(size * U.heightPx, 0.0, 0.0, 0.0);
    o.c = float4(0.0);
    return o;
}

fragment float4 aqFishFragment(AqOut in [[stage_in]]) {
    float species = in.a.x;
    float x = in.uv.x, y = in.uv.y;                                 // the head at +x, y up
    y -= 0.085 * sin(in.a.y - x * 2.4) * smoothstep(0.35, -1.0, x);  // the body bends, most at the tail
    float bh = species == 0.0 ? 0.27 : (species == 1.0 ? 0.36 : (species == 2.0 ? 0.44 : (species == 3.0 ? 0.38 : (species == 4.0 ? 0.25 : 0.23))));
    float e = 2.5 / max(in.b.x, 1.0);

    float bx = (x - 0.18) / 0.72;
    float prof = sqrt(max(1.0 - bx * bx, 0.0)) * (bx < 0.0 ? mix(1.0, 0.42, -bx) : 1.0);
    float top = bh * prof;
    float body = (abs(bx) < 1.0) ? smoothstep(-e, e, top - abs(y)) : 0.0;
    float yn = y / max(bh, 0.01);

    // tail
    float tx = (-0.42 - x) / 0.52;
    float thh = (0.05 + (species == 2.0 || species == 3.0 ? 0.30 : 0.36) * tx) * (0.7 + bh);
    float fork = (species == 4.0 || species == 1.0) ? 0.55 : 0.85;
    float tail = (tx > 0.0 && tx < 1.0) ? smoothstep(-e, e, thh - abs(y)) * smoothstep(-e, e, abs(y) - (tx - fork) * 0.6) * (1.0 - smoothstep(0.9, 1.0, tx)) : 0.0;
    // dorsal and belly fins
    float fx = clamp((x + 0.38) / 0.90, 0.0, 1.0);
    float fin = (species == 2.0 || species == 3.0 || species == 1.0 ? 0.13 : 0.085) * pow(sin(3.14159 * fx), 0.6);
    float dorsal = (x > -0.38 && x < 0.52) ? smoothstep(-e, e, top + fin - y) * step(0.0, y) : 0.0;
    float gx = clamp((x + 0.30) / 0.60, 0.0, 1.0);
    float belly = (x > -0.30 && x < 0.30) ? smoothstep(-e, e, top + fin * 0.75 * sin(3.14159 * gx) + y) * step(y, 0.0) : 0.0;
    float fins = max(tail, max(dorsal, belly)) * (1.0 - body);
    float a = max(body, fins);
    if (a < 0.003) discard_fragment();

    float3 col, finCol;
    if (species == 0.0) {
        // clownfish: orange, three white bands edged in black
        col = float3(1.0, 0.44, 0.06);
        float bend = 0.10 * yn * yn;
        float d = min(abs(bx - 0.50 + bend), min(abs(bx + 0.08 + bend * 0.5), abs(bx + 0.66 - bend)));
        col = mix(col, float3(0.04, 0.03, 0.03), 1.0 - smoothstep(0.115, 0.135, d));
        col = mix(col, float3(0.98, 0.97, 0.95), 1.0 - smoothstep(0.075, 0.09, d));
        finCol = mix(float3(1.0, 0.46, 0.08), float3(0.05, 0.04, 0.04), smoothstep(0.72, 0.9, max(tx, (abs(y) - top) / max(fin, 0.01))));
    } else if (species == 1.0) {
        // blue tang: royal blue, a black sweep along the back, a yellow tail
        col = float3(0.08, 0.32, 0.95);
        float sweep = smoothstep(0.02, 0.10, yn - 0.05 + 0.35 * bx * bx) * smoothstep(-0.95, -0.7, bx) * (1.0 - smoothstep(0.35, 0.5, bx));
        float hole = 1.0 - smoothstep(0.8, 1.0, length(float2((bx + 0.12) / 0.34, (yn - 0.42) / 0.20)));
        col = mix(col, float3(0.02, 0.03, 0.10), sweep * (1.0 - hole));
        finCol = tail > 0.0 ? mix(float3(1.0, 0.86, 0.10), float3(0.03, 0.04, 0.12), smoothstep(0.62, 0.8, abs(y) / max(thh, 0.01))) : float3(0.06, 0.20, 0.75);
    } else if (species == 2.0) {
        // yellow tang
        col = float3(1.0, 0.86, 0.10) * (0.92 + 0.08 * sin(bx * 40.0));
        finCol = float3(1.0, 0.80, 0.08);
    } else if (species == 3.0) {
        // flame angelfish: red to orange, black bars, blue-edged fins
        col = mix(float3(1.0, 0.50, 0.05), float3(0.95, 0.14, 0.04), smoothstep(0.1, 0.9, abs(yn) + 0.3 * abs(bx)));
        float bars = abs(fract(bx * 3.3 + 0.35) - 0.5);
        col = mix(col, float3(0.05, 0.02, 0.03), (1.0 - smoothstep(0.07, 0.11, bars)) * smoothstep(-0.75, -0.6, bx) * (1.0 - smoothstep(0.25, 0.35, bx)) * smoothstep(1.0, 0.75, abs(yn)));
        float edge = max(tx, (abs(y) - top) / max(fin, 0.01));
        finCol = mix(float3(0.98, 0.30, 0.05), float3(0.10, 0.25, 1.0), smoothstep(0.6, 0.85, edge));
    } else if (species == 4.0) {
        // green chromis: pale turquoise, lighter below
        col = mix(float3(0.70, 0.95, 0.85), float3(0.22, 0.78, 0.76), smoothstep(-0.6, 0.5, yn));
        finCol = float3(0.45, 0.88, 0.82);
    } else {
        // royal gramma: purple in front, yellow behind
        col = mix(float3(1.0, 0.80, 0.10), float3(0.55, 0.14, 0.86), smoothstep(-0.28, 0.12, bx + 0.06 * sin(yn * 9.0)));
        finCol = x > 0.0 ? float3(0.50, 0.14, 0.80) : float3(1.0, 0.80, 0.12);
    }
    // round, lit from above
    col *= 0.62 + 0.50 * smoothstep(-1.0, 0.9, yn);
    col += 0.22 * exp(-pow((yn - 0.45) / 0.22, 2.0)) * smoothstep(1.0, 0.2, abs(bx));
    // fins: thin, a little see-through, ribbed
    finCol *= 0.78 + 0.22 * sin((y * 30.0 + x * 12.0));
    float3 c = mix(finCol, col, body);
    float alpha = max(body, fins * 0.82);
    // eye
    float2 ey = float2(x - 0.66, y - 0.05 * bh / 0.3);
    float er = length(ey);
    c = mix(c, float3(0.97, 0.96, 0.92), (1.0 - smoothstep(0.070, 0.080, er)) * body);
    c = mix(c, float3(0.02, 0.02, 0.03), (1.0 - smoothstep(0.040, 0.050, er)) * body);
    c = mix(c, aqWater * 1.25, in.a.z);
    return float4(c * alpha, alpha);
}

// ---- bubbles ----

vertex AqOut aqBubbleVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float t = U.time;
    uint stream = iid % 5u;
    float sx = (0.12 + 0.19 * float(stream) + 0.05 * rnd(stream, 40u)) * U.aspect;
    float r = rnd(iid, 1u);
    float rise = fract(t * (0.035 + 0.03 * rnd(iid, 2u)) + rnd(iid, 3u));
    float y = mix(0.78, -0.03, rise);
    float x = sx + 0.012 * sin(t * 1.7 + r * 30.0 + rise * 14.0) + (rnd(iid, 4u) - 0.5) * 0.03;
    float rad = (0.0025 + 0.0055 * r * r) * (0.6 + 0.6 * rise);
    float2 p = float2(x, y) + float2(corner.x, -corner.y) * rad * 1.2;
    AqOut o;
    o.pos = float4(p.x / U.aspect * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    o.uv = corner * 1.2;
    o.a = float4(rad * U.heightPx, smoothstep(0.0, 0.05, rise) * (1.0 - smoothstep(0.92, 1.0, rise)), 0.0, 0.0);
    o.b = float4(0.0); o.c = float4(0.0);
    return o;
}

fragment float4 aqBubbleFragment(AqOut in [[stage_in]]) {
    float d = length(in.uv);
    float aa = 1.5 / max(in.a.x, 1.0);
    float disc = 1.0 - smoothstep(1.0 - aa, 1.0, d);
    float ring = smoothstep(0.55, 0.95, d) * disc;
    float glint = 1.0 - smoothstep(0.0, 0.30, length(in.uv - float2(-0.35, 0.40)));
    float a = (0.08 * disc + 0.45 * ring + 0.75 * glint) * in.a.y;
    return float4(float3(0.80, 0.95, 1.0) * a, a * 0.9);
}
"""

/// The pictures of one tank, for one screen size.
final class Aquarium {
    static let stones = 15_000
    static let frontStones = 900          // the nearest ones, drawn over the fish
    static let flowers = 5, fish = 22, bubbles = 70
    let back: MTLTexture, front: MTLTexture, caustic: MTLTexture
    var painted = false

    init?(device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat, causticFormat: MTLPixelFormat) {
        func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat) -> MTLTexture? {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: max(1, w), height: max(1, h), mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .private
            return device.makeTexture(descriptor: td)
        }
        guard let a = texture(width, height, format), let b = texture(width, height, format),
              let c = texture(width / 3, height / 3, causticFormat) else { return nil }
        back = a; front = b; caustic = c
    }
}
