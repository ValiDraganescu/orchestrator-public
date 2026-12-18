import Metal
import MetalKit
import Foundation
import simd

// The sea floor wallpaper: a realistic shallow sea bed seen from just above the sand.
//
// It is a small ray tracer in a fragment shader, in metres and linear light:
//  - the water surface is a sum of travelling waves;
//  - the caustics are made the way light makes them: a fine mesh of the surface is drawn
//    with every vertex moved to where its refracted ray lands on the floor, and each
//    triangle is as bright as it was squeezed (its area before over its area after).
//    Triangles that fold over each other add up, which gives the bright lines;
//  - the sand is a photographed texture on a gently rolling floor, lit by the sun through
//    that caustic pattern, each colour a little apart as water splits light;
//  - water absorbs red first and scatters blue-green: both grow with the distance light travels;
//  - the shafts of light are the same caustic pattern followed up through the water.

let seabedShaderSource = """

constant float sbL = 4.0;                 // the caustic pattern repeats every 4 m
constant float sbFocus = 0.42;            // how far a ray is thrown sideways per unit of surface slope

// The weather a shader is built for. One is built for each kind, so that fair weather does not pay for the work a
// storm asks: left to be decided pixel by pixel, the storm's work is done and thrown away.
constant bool sbWindy [[function_constant(0)]];       // a swell is running
constant bool sbRainy [[function_constant(1)]];       // it rains
constant bool sbFoamy [[function_constant(2)]];       // waves are breaking
constant bool sbRough [[function_constant(3)]];       // the swell is high

// What makes one scene: see SeabedScene, which fills this in.
struct SbScene {
    float4 terrain[8];        // the floor's swells: wave vector (x, z), height, phase
    float4 sunDepth;          // towards the sun as seen under water; the water's depth over the mean floor
    float4 extEye;            // what a metre of water takes from red, green, blue; the eye's height
    float4 look;              // the waves' height, exposure, how green and how blue the water glows
    float4 light;             // the sun's or the moon's light beside the midday sun's (red, green, blue); how much light the sky gives
    float4 night;             // how far into the night it is (0 day ... 1 night); how wide the eye has opened; how much of the light is the moon's; how golden the low sun makes everything
    float4 weather;           // how hard it rains (0 ... 1); how much stronger the surge is than in calm; lightning now; how overcast
    float4 storm;             // the time (s); how much the waves are breaking (0 ... 1); how much light the sky gives when no lightning adds to it; a stroke of lightning's own light
    float4 swell;             // how high each of the swell's four waves runs in this wind (m)
    float4 cloud;             // how much of the sun's or the moon's own light the cloud lets through (1 clear ... 0 under rain cloud)
    float4 parted[12];        // the sea horses nearest the eye: each one's middle, and how wide the kelp gives way before it (0: no more of them)
};
// The light that comes from one place and so throws shadows and caustics: the sun's or the moon's, and for an instant
// a stroke of lightning's. (Under cloud there is next to none: the patterns on the floor show when it flashes.)
constant float3 sbStroke = float3(0.85, 0.93, 1.0);
static float3 sbSun(constant SbScene &S) { return S.light.rgb * S.cloud.x + S.storm.w * sbStroke; }

// The waves: whole numbers of wavelengths across the tile, height in metres, phase.
constant float4 sbWaves[12] = {
    float4(1, 1, 0.030, 0.3), float4(2, -1, 0.017, 1.9), float4(-1, 3, 0.0150, 4.1), float4(3, 2, 0.0140, 2.6),
    float4(4, -3, 0.0120, 5.5), float4(-2, 5, 0.0112, 0.8), float4(6, 1, 0.0098, 3.3), float4(5, -6, 0.0066, 1.2),
    float4(8, 3, 0.0056, 4.7), float4(-7, 7, 0.0042, 2.2), float4(11, -2, 0.0030, 5.9), float4(3, 12, 0.0022, 0.5)
};

// The same, worked out: each wave's vector (per metre) and how fast it turns (per second; slowed a little, calmer
// than the open sea: sqrt(9.81 |k|) * 0.55).
constant float4 sbWaveK[12] = {
    float4(1.5707963, 1.5707963, 2.5675247, 0.0000000), float4(3.1415927, -1.5707963, 3.2284914, 0.0000000), float4(-1.5707963, 4.7123890, 3.8393449, 0.0000000),
    float4(4.7123890, 3.1415927, 4.0996140, 0.0000000), float4(6.2831853, -4.7123890, 4.8277207, 0.0000000), float4(-3.1415927, 7.8539816, 5.0102181, 0.0000000),
    float4(9.4247780, 1.5707963, 5.3248523, 0.0000000), float4(7.8539816, -9.4247780, 6.0337817, 0.0000000), float4(12.5663706, 4.7123890, 6.3108498, 0.0000000),
    float4(-10.9955743, 10.9955743, 6.7930318, 0.0000000), float4(17.2787596, -3.1415927, 7.2191262, 0.0000000), float4(4.7123890, 18.8495559, 7.5932900, 0.0000000)
};

// The slope of the water surface at x (metres).
static float2 sbSlope(float2 x, float t, float chop) {
    float2 g = float2(0.0);
    for (int i = 0; i < 12; i++) {
        float2 k = sbWaveK[i].xy;
        g += sbWaves[i].z * k * cos(dot(k, x) - sbWaveK[i].z * t + sbWaves[i].w);
    }
    return g * chop;
}

// How strongly the longer waves gather the light over floor point x: the soft version of the
// caustics, smooth enough to follow up through the water as beams.
static float sbBeam(float2 x, float t, float chop) {
    float lap = 0.0;
    for (int i = 0; i < 4; i++) {                        // only the long waves: beams half a metre wide, never thin lines
        float2 k = sbWaveK[i].xy;
        lap -= sbWaves[i].z * dot(k, k) * sin(dot(k, x) - sbWaveK[i].z * t + sbWaves[i].w);
    }
    float b = smoothstep(-0.35, 0.55, -sbFocus * lap * chop);   // towards 1 where the surface dips and gathers the light
    return b * b;                                        // a gentle slope all the way: no edges
}

// ---- the caustic pattern ----

struct SbCaustic { float4 pos [[position]]; float2 was; };

// A 448 x 448 mesh over the tile and a margin, built from the vertex number alone (449 corners a row).
vertex SbCaustic sbCausticVertex(uint vid [[vertex_id]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    const uint N = 448u;
    float2 s = float2(float(vid % (N + 1u)), float(vid / (N + 1u))) / float(N) * 1.3 - 0.15;      // in tiles
    float2 p = s + sbSlope(s * sbL, U.time, S.look.x) * (sbFocus / sbL);                        // where its light lands
    SbCaustic o;
    o.pos = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    o.was = s;
    return o;
}

fragment float4 sbCausticFragment(SbCaustic in [[stage_in]], constant Uniforms &U [[buffer(0)]]) {
    float2 a = dfdx(in.was), b = dfdy(in.was);
    float squeezed = abs(a.x * b.y - a.y * b.x) * U.heightPx * U.heightPx;     // surface per pixel of floor: 1 on still water
    return float4(min(squeezed, 12.0), 0.0, 0.0, 1.0);
}

// Water splits light: each colour's pattern lies a little apart from the next. The pattern is laid out three times,
// shifted, as the red, green and blue of one picture, so whatever it falls on looks it up once.
fragment float4 sbCausticSplit(BlitOut in [[stage_in]], texture2d<float> caustic [[texture(0)]]) {
    constexpr sampler tile(filter::linear, address::repeat);
    const float2 split = float2(0.0008, 0.0005);
    return float4(caustic.sample(tile, in.uv + split).r, caustic.sample(tile, in.uv).r, caustic.sample(tile, in.uv - split).r, 1.0);
}

// ---- the view ----

constant float sbPitch = -0.07;           // looking a little down
static float sbTan(float aspect) { return 0.40 * clamp(1.9 / aspect, 0.6, 1.0); }      // a very wide screen sees less high, not ever more wide

static float3 sbRay(float2 uv, float aspect) {
    float tanHalf = sbTan(aspect);
    float3 d = normalize(float3((uv.x * 2.0 - 1.0) * aspect * tanHalf, (1.0 - uv.y * 2.0) * tanHalf, 1.0));
    float c = cos(sbPitch), s = sin(sbPitch);
    return float3(d.x, d.y * c + d.z * s, d.z * c - d.y * s);
}

// The floor's height: the scene's swells, from hills many metres long down to hummocks.
static float sbFloor(float2 p, constant SbScene &S) {
    float h = 0.0;
    for (int i = 0; i < 8; i++) h += S.terrain[i].z * sin(dot(S.terrain[i].xy, p) + S.terrain[i].w);
    return h;
}
// Its slope.
static float2 sbFloorSlope(float2 p, constant SbScene &S) {
    float2 g = float2(0.0);
    for (int i = 0; i < 8; i++) g += S.terrain[i].z * S.terrain[i].xy * cos(dot(S.terrain[i].xy, p) + S.terrain[i].w);
    return g;
}
// Its four longest swells only: enough to know roughly where the sand is.
static float sbFloorRough(float2 p, constant SbScene &S) {
    float h = 0.0;
    for (int i = 0; i < 4; i++) h += S.terrain[i].z * sin(dot(S.terrain[i].xy, p) + S.terrain[i].w);
    return h;
}
// The ripple marks the swell leaves in the sand, which fade with distance (they would only shimmer).
static float sbSand(float2 p, float fade) {
    float along = dot(p, float2(0.94, 0.34)) * 70.0 + 3.4 * sin(p.x * 1.3 + p.y * 0.4) + 2.6 * sin(p.y * 1.9 - p.x * 0.7)
                + 1.5 * sin(p.y * 5.3 + p.x * 2.1) + 0.9 * sin(p.x * 9.1 - p.y * 7.7);
    float mark = sin(along);
    return 0.0034 * fade * (mark + 0.35 * mark * mark);
}

// ---- rain ----
// The rain is the same pattern of drops at every size and place, so it is drawn once a frame into two small pictures
// that repeat every 6.4 m (32 cells of 0.2 m, a drop's chance in each): the surface's slope (sbRainTile) and the
// bubbles under it (sbPlumeTile). The view of the surface then only looks them up, at three sizes.

// Three chance numbers (0 ... 1) for the cell c.
static float3 sbChance(float2 c) {
    int2 i = int2(c) & 31;
    uint w = pcg(uint(i.x) * 73856093u ^ uint(i.y) * 19349663u);
    return float3(uint3(w & 1023u, (w >> 10u) & 1023u, w >> 22u)) * (1.0 / 1024.0);
}

// Rain on the surface: the slope of the rings spreading from each drop, and of the pit it punches where it strikes.
// `rain` is the share of places a drop is falling on.
fragment float4 sbRainTile(BlitOut in [[stage_in]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    float2 x = in.uv * 6.4, g = float2(0.0);
    float t = U.time, rain = S.weather.x;
    const float size = 0.20;
    float2 cell = floor(x / size);
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 c = cell + float2(i, j);
            float3 h = sbChance(c);
            float turn = t / 0.8 + h.z;                                  // a drop may fall here every 0.8 s
            float age = fract(turn);
            float falls = step(fract(h.x * 7.31 + floor(turn) * 0.618), rain);
            float2 dv = x - (c + 0.2 + 0.6 * h.xy) * size;
            float dist = length(dv), r = age * 0.19;
            float ring = sin((dist - r) * 80.0) * exp(-abs(dist - r) * 30.0) * (1.0 - age) * (1.0 - age);
            ring += 4.0 * (dist / 0.035) * exp(-dist * dist / (0.035 * 0.035)) * (1.0 - smoothstep(0.0, 0.18, age));
            g += falls * ring * dv / max(dist, 1e-3);
        }
    }
    return float4(g, 0.0, 1.0);
}

// What each drop drives under the surface: a little plume of air bubbles, pushed a hand's breadth down and rising
// again. Eight layers of them, each at its own depth and in its own picture. A picture holds not the bubble but how
// far the place is from its middle (in bubble sizes, 0 ... 3, as 1 ... 0), so its edge stays sharp however near it is seen.
struct SbPlumes { float4 l0 [[color(0)]]; float4 l1 [[color(1)]]; float4 l2 [[color(2)]]; float4 l3 [[color(3)]];
                  float4 l4 [[color(4)]]; float4 l5 [[color(5)]]; float4 l6 [[color(6)]]; float4 l7 [[color(7)]]; };
fragment SbPlumes sbPlumeTile(BlitOut in [[stage_in]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    float2 x = in.uv * 6.4;
    const float size = 0.20;
    float2 c = floor(x / size);
    float3 h = sbChance(c);
    float2 near = x - (c + 0.2 + 0.6 * h.xy) * size;
    float turn = U.time / 0.8 + h.z;
    float age = fract(turn);
    float falls = step(fract(h.x * 7.31 + floor(turn) * 0.618), S.weather.x);
    float reach = falls * 0.26 * (0.6 + 0.8 * h.y) * smoothstep(0.0, 0.10, age) * (1.0 - smoothstep(0.22, 0.75, age));      // how deep the plume goes now
    float v[8];
    for (int k = 0; k < 8; k++) {
        float layer = float(k), deep = 0.015 + 0.034 * layer;
        float2 off = 0.010 * float2(sin(layer * 2.4 + h.x * 40.0 + age * 9.0), cos(layer * 1.7 + h.y * 40.0 + age * 7.0)) * (0.3 + deep / 0.08);
        float r = 0.024 * (1.0 - 0.6 * deep / 0.30) * (0.6 + 0.6 * fract(h.z * 13.0 + layer * 0.37));
        v[k] = deep > reach ? 0.0 : clamp(1.0 - length(near - off) / (3.0 * r), 0.0, 1.0);
    }
    SbPlumes o;
    o.l0 = float4(v[0]); o.l1 = float4(v[1]); o.l2 = float4(v[2]); o.l3 = float4(v[3]);
    o.l4 = float4(v[4]); o.l5 = float4(v[5]); o.l6 = float4(v[6]); o.l7 = float4(v[7]);
    return o;
}

// The swell a wind raises: long waves rolling one way overhead. Returns the surface's height over calm, and its slope.
constant float4 sbSwells[4] = { float4(0.12, -0.62, 0.6315061, 2.4889908), float4(-0.30, -0.84, 0.8919641, 2.9580683),
                                float4(0.55, -1.30, 1.4115594, 3.7212092), float4(-0.45, -2.05, 2.0988092, 4.5375454) };      // wave vector (towards the eye), its length, how fast it turns: sqrt(9.81 |k|)
// Their heights come with the scene (S.swell): a wind raises the short waves first and the long ones only as it grows
// (see SeabedScene.swellHeights).
// Its height alone, taking the water to stand where it came from: near enough for a first guess.
static float sbSwellHeight(float2 x, float t, float4 high) {
    float h = 0.0;
    for (int i = 0; i < 4; i++) h += high[i] * cos(dot(sbSwells[i].xy, x) - sbSwells[i].w * t + float(i) * 1.7);
    return h;
}
static float3 sbSwell(float2 x, float t, float4 high, const bool exact) {
    // Trochoidal waves (Gerstner's): the water moves in circles, which draws the crests up sharp and the troughs out
    // long. The place is looked up backwards, from where the water is to where it came from. (Not `exact`: the water
    // is taken to stand where it came from, which is near enough for a low swell.)
    // A steep wave over a shallow floor also leans forward, its front steeper than its back: the steeper, the more.
    float2 x0 = x, slope = float2(0.0);
    float h = 0.0, squeeze = 0.0;
    for (int it = 0; it < (exact ? 2 : 1); it++) {
        float2 moved = float2(0.0);
        h = 0.0; slope = float2(0.0); squeeze = 0.0;
        for (int i = 0; i < 4; i++) {
            float2 k = sbSwells[i].xy;
            float kl = sbSwells[i].z, a = high[i], ph = dot(k, x0) - sbSwells[i].w * t + float(i) * 1.7;
            float c = cos(ph), sn = sin(ph), lean = 0.6 * a * kl;
            h += a * (c - lean * 2.0 * sn * c); slope -= a * k * (sn + 2.0 * lean * (2.0 * c * c - 1.0));
            squeeze += 0.8 * a * kl * c; moved -= 0.8 * a * (k / kl) * sn;
        }
        x0 = x - moved;
    }
    // where crests run together the water cannot be drawn up without end: it is held back gently, never at a stop
    return float3(h, slope / (1.0 - 0.75 * tanh(squeeze / 0.75)));
}
// How far the swell has drawn the water together at x: 1 where it lies as in calm, less along the crests, least
// where the crests of several of its waves meet. (The smaller of the two stretches of the water's sideways shift,
// as Tessendorf's notes have it; at nought the surface would fold over.) There the wave breaks.
static float sbDrawn(float2 x, float t, float4 high) {
    float xx = 1.0, yy = 1.0, xy = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 k = sbSwells[i].xy;
        float q = 0.8 * high[i] / sbSwells[i].z * cos(dot(k, x) - sbSwells[i].w * t + float(i) * 1.7);
        xx -= q * k.x * k.x; yy -= q * k.y * k.y; xy -= q * k.x * k.y;
    }
    return 0.5 * (xx + yy) - sqrt(0.25 * (xx - yy) * (xx - yy) + xy * xy);
}

// The sky's light as it is now: all of it by day, a little and blue under the moon.
static float3 sbAmbient(constant SbScene &S) { return S.light.w * mix(float3(1.0), float3(0.50, 0.66, 1.0), S.night.x); }

// The colour the water itself glows with, looking along d: brighter towards the surface.
static float3 sbGlow(float3 d, constant SbScene &S) {
    float3 deep = float3(0.004, 0.045, 0.095), level = float3(0.008, 0.105, 0.185), up = float3(0.040, 0.300, 0.400);
    float3 g = d.y < 0.0 ? mix(level, deep, smoothstep(0.0, 0.6, -d.y)) : mix(level, up, smoothstep(0.0, 0.7, d.y));
    return g * float3(1.0, S.look.z, S.look.w) * sbAmbient(S);
}

// The shafts of light, drawn at an eighth of the size (they are broad and soft): how much sunlit water the ray passes through.
fragment float4 sbShafts(BlitOut in [[stage_in]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 d = sbRay(in.uv, U.aspect);
    float3 sun = S.sunDepth.xyz;
    float depth = S.sunDepth.w;
    float far = 6.0;
    if (d.y > 0.0) far = min(far, (depth - from.y) / d.y);
    float2 cell = fmod(floor(in.pos.xy), 2.0);           // this small picture's own pixels
    float jitter = fmod(cell.x * 0.5 + cell.y * 0.75, 1.0) + 0.125;      // four offsets, averaged when it is laid on
    const int steps = 24;
    float sum = 0.0;
    for (int i = 0; i < steps; i++) {
        float t = far * (float(i) + jitter) / float(steps);
        float3 q = from + d * t;
        if ((i & 3) == 3 && q.y < sbFloorRough(q.xz, S)) break;               // into the sand (looked for every fourth step)
        float2 spot = q.xz - sun.xz / sun.y * q.y;                            // the place on the floor this light is heading for
        // only the water near the eye: far beams are seen edge on, and pile up into hard stripes
        sum += sbBeam(spot, U.time, S.look.x) * exp(-0.85 * t) * (0.35 + 0.65 * clamp(q.y / depth, 0.0, 1.0));
    }
    sum *= far / float(steps);
    return float4(sum, 0.0, 0.0, 1.0);
}

// The breakers of a storm: every so often a wave topples, and rolls on towards the eye with a cloud of foam and
// air churned down under it. Returns how deep (m) that cloud reaches over the place x; `frame` is the place as
// the roller sees it: metres behind its front, metres along it.
// Smooth noise in space as sbNoise3 gives it, read from a picture of it (64 cells each way, repeating): the foam asks
// for it hundreds of times a pixel.
static float sbCloud(float3 p, texture3d<float> noise) {
    constexpr sampler s(filter::linear, address::repeat);
    float3 i = floor(p), f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    return noise.sample(s, (i + f + 0.5) * (1.0 / 64.0), level(0.0)).r;
}
static float sbBreaker(float2 x, float t, float amount, float4 high, thread float2 &frame, texture3d<float> noise) {
    // the rollers are the crests of the longest wave of the swell (sbSwell): the same heading, spacing and speed
    const float2 dir = float2(0.190, -0.982);
    const float apart = 9.950, speed = 3.941;
    float u = dot(x, dir) - speed * t;
    float id = floor(u / apart + 0.5);
    float behind = id * apart + 0.6 - u;                     // the foam's front runs a little ahead of the crest
    if (behind > 7.3) { id += 1.0; behind -= apart; }       // the foam trails further back than half way to the next crest
    frame = float2(behind, dot(x, float2(0.982, 0.190)));
    // A crest breaks where the swell's waves run together and draw the water up too steep (sbDrawn), and goes on
    // breaking until it has fallen well back from that: so it breaks in stretches that open and close along the
    // crest, and not every crest. The foam stays in the water where it was made: what is over x now was made when
    // the crest passed x, and is as old as that is long ago.
    float age = max(behind - 0.6, 0.0) / speed;
    float2 xc = x + dir * min(behind - 0.6, 0.0);
    const float steep = 0.82;
    float now = sbDrawn(xc, t - age, high), before = sbDrawn(xc - dir * speed * 0.5, t - age - 0.5, high);
    float hard = max(steep - now, (steep - before) * smoothstep(0.5 * (1.0 + steep), steep, now));
    hard += 0.07 * (sbCloud(float3(x * 1.3, t * 0.2), noise) - 0.5);       // a ragged end, never a clean cut
    float breaking = smoothstep(-0.03, 0.13, hard);
    if (breaking <= 0.0) return 0.0;
    // each patch of foam lasts its own time, three quarters of a second to a second and a half
    float lasts = 0.75 + 0.75 * sbCloud(float3(x * 0.31, 3.7), noise);
    // a wave that breaks hard throws its lip further ahead, and churns the air deeper down
    float thrown = clamp(hard / 0.2, 0.0, 1.0);
    breaking *= breaking;
    return 1.9 * (0.55 + 0.75 * thrown) * smoothstep(-0.2 - 0.8 * thrown, 0.6, behind) * exp(-age / lasts) * smoothstep(7.2, 5.0, behind)
         * breaking * min(amount * 1.5, 1.0) * (0.50 + 1.0 * sbCloud(float3(x * 0.45, t * 0.05), noise));      // deeper here, shallower there
}
// The same for the whole stretch of sea before the eye (144 m across, 82 m out), drawn once a frame into a small map:
// how deep the cloud reaches over each place. The foam and everything a roller's shadow falls on look it up there.
fragment float4 sbBreakerMap(BlitOut in [[stage_in]], texture3d<float> noise [[texture(7)]], constant SbScene &S [[buffer(1)]]) {
    float2 fr;
    return float4(sbBreaker(float2((in.uv.x - 0.5) * 144.0, in.uv.y * 82.0), S.storm.x, S.storm.y, S.swell, fr, noise), 0.0, 0.0, 1.0);
}
static float sbReach(float2 x, texture2d<float> breakers) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return breakers.sample(s, float2(x.x / 144.0 + 0.5, x.y / 82.0), level(0.0)).r;
}
// The place x as the roller over it sees it: metres behind its front, metres along it (as sbBreaker's `frame`).
static float2 sbRoller(float2 x, float t) {
    const float2 dir = float2(0.190, -0.982);
    const float apart = 9.950;
    float u = dot(x, dir) - 3.941 * t;
    float behind = floor(u / apart + 0.5) * apart + 0.6 - u;
    if (behind > 7.3) behind -= apart;
    return float2(behind, dot(x, float2(0.982, 0.190)));
}

// How thick the foam is (0 ... 1) `under` metres below the surface, where the cloud reaches `reach` metres down and
// the roller sees the place as `fr` (see sbBreaker): billows on billows, carried along with the roller.
static float sbFoamAt(float under, float reach, float2 fr, float2 x, float time, float limit, texture3d<float> noise) {
    if (under < 0.0 || reach < 0.03 || under > min(reach * 2.0, limit)) return 0.0;
    // The billows stay in the water where the wave left them (it runs on), stirred to and fro by the waves passing
    // and rising slowly; and old foam does not thin evenly: it comes apart into clumps, the thin places gone first.
    float old = clamp((fr.x - 0.6) / 6.0, 0.0, 1.0);
    float3 np = float3(x.x + 0.25 * sin(0.6315 * fr.x), under, x.y);
    float n1 = sbCloud(np * 0.8 + float3(0.0, time * 0.30, 0.0), noise), n2 = sbCloud(np * 3.3 + float3(0.0, time * 0.55, 0.0), noise),
          n3 = sbCloud(np * 8.1 + float3(0.0, time * 0.5, 0.0), noise);
    float f = 0.64 * n1 + 0.26 * (1.0 - abs(2.0 * n2 - 1.0)) + 0.10 * (1.0 - abs(2.0 * n3 - 1.0));
    f = max(f - 0.30 * old, 0.0) * (1.0 + 0.55 * old);
    // never down to the eye: the cloud is looked at from under it, not from inside
    return clamp((min(reach * (0.10 + 1.9 * f), limit * (0.6 + 0.4 * n1)) - under) / 0.30, 0.0, 1.0);
}

static float3 sbGlow(float3 d, constant SbScene &S);
// The foam under the breakers, drawn at a quarter of the size as the shafts are: colour (already dimmed by the water
// between) and how much it hides. Each roller the ray passes under is looked through in fine steps; at each the
// foam above is asked how much light it lets down, so the swellings are bright on top and the hollows dark.
fragment float4 sbFoam(BlitOut in [[stage_in]], texture3d<float> noise [[texture(7)]], texture2d<float> breakers [[texture(11)]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 d = sbRay(in.uv, U.aspect);
    if (S.storm.y <= 0.01) return float4(0.0);
    const float2 dir = float2(0.190, -0.982);
    const float apart = 9.950;
    // the stretch of the ray that lies in the water the foam can reach: from the surface to as far under it as it goes
    float top = S.sunDepth.w, t0 = 0.0, t1 = 40.0;
    float limit = max(0.35, 0.72 * (top - from.y));
    if (abs(d.y) > 1e-4) {
        float a = (top - from.y) / d.y, b = (top - limit - from.y) / d.y;
        t0 = max(0.0, min(a, b)); t1 = min(40.0, max(a, b));
    } else if (from.y < top - limit) t1 = 0.0;
    if (t1 <= t0) return float4(0.0);
    float time = S.storm.x;
    float u0 = dot(from.xz, dir) - 3.941 * time, du = dot(d.xz, dir);
    float way = du >= 0.0 ? 1.0 : -1.0, first = floor((u0 + du * t0) / apart + 0.5);
    float2 cell = fmod(floor(in.pos.xy), 2.0);
    // four offsets, averaged when it is laid on, and each pixel its own besides: no two rays cut the cloud at the same places
    float jitter = fract(fmod(cell.x * 0.5 + cell.y * 0.75, 1.0) + 0.125 + fract(sin(dot(floor(in.pos.xy), float2(12.9898, 78.233))) * 43758.5453));
    float alpha = 0.0;
    float3 foam = float3(0.0), amb = sbAmbient(S), glow = sbGlow(d, S);
    for (int r = 0; r < 3 && alpha < 0.97; r++) {
        float front = (first + way * float(r)) * apart + 0.6;
        float ua = front - 7.4, ub = front + 0.3;
        float ta = t0, tb = t1;
        if (abs(du) > 1e-4) { float a = (ua - u0) / du, b = (ub - u0) / du; ta = max(t0, min(a, b)); tb = min(t1, max(a, b)); }
        if (tb <= ta) continue;
        const int steps = 20;
        float dt = (tb - ta) / float(steps);
        for (int i = 0; i < steps && alpha < 0.97; i++) {
            float tt = ta + (float(i) + jitter) * dt;
            float3 q = from + d * tt;
            float2 fr = sbRoller(q.xz, time);
            float reach = sbReach(q.xz, breakers);
            float dens = sbFoamAt(top - q.y, reach, fr, q.xz, time, limit, noise) * smoothstep(40.0, 24.0, tt);       // lost in the distance, not cut off there
            if (dens <= 0.0) continue;
            float a = 1.0 - exp(-dens * 8.0 * dt);
            float above = sbFoamAt(top - q.y - 0.20, reach, fr, q.xz, time, limit, noise);
            float lit = exp(-3.0 * above) * exp(-0.7 * (top - q.y)) * (0.25 + 0.75 * (1.0 - dens)) + 0.60 * (1.0 - dens) * (1.0 - dens);
            // lit by what comes down through the water, so it has the water's colour; by night it is barely there
            float3 c = (float3(0.42, 0.86, 1.0) * amb * (0.025 + 2.1 * lit) + 0.3 * S.light.rgb * lit) * (1.0 - 0.6 * S.night.x);
            float3 through = exp(-S.extEye.xyz * tt);
            foam += (1.0 - alpha) * a * (c * through + glow * (1.0 - through));
            alpha += (1.0 - alpha) * a;
        }
    }
    return float4(foam, alpha);
}

// The shafts with their four offsets averaged (see sbShafts), still small: what is laid on the picture.
fragment float4 sbShaftSoft(BlitOut in [[stage_in]], texture2d<float> shafts [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 sh = float2(0.5) / float2(shafts.get_width(), shafts.get_height());
    return float4(0.25 * (shafts.sample(smooth, in.uv + sh).r + shafts.sample(smooth, in.uv - sh).r
                        + shafts.sample(smooth, in.uv + float2(sh.x, -sh.y)).r + shafts.sample(smooth, in.uv + float2(-sh.x, sh.y)).r), 0.0, 0.0, 1.0);
}

// The foam softened over a few of its pixels (a cloud has no grain), still at a quarter of the size.
fragment float4 sbFoamSoft(BlitOut in [[stage_in]], texture2d<float> foamPic [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 fh = float2(0.5) / float2(foamPic.get_width(), foamPic.get_height());
    float4 f = float4(0.0);
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) f += foamPic.sample(smooth, in.uv + fh * 2.0 * (float2(i, j) - 1.5)) / 16.0;
    }
    return f;
}

// The way to the screen: the shafts laid on, the corners darkened, the eye's own adjustments, the curve.
static float4 sbTone(float3 col, float2 uv, texture2d<float> shafts, constant SbScene &S);
// The water between the eye and what it sees, then the way to the screen.
static float4 sbFinish(float3 col, float3 d, float dist, float2 uv, texture2d<float> shafts, texture2d<float> breakers, constant SbScene &S) {
    // a roller passing overhead takes some of the light from what is under it
    if (sbFoamy && S.storm.y > 0.01) col *= 1.0 - 0.3 * min(sbReach(d.xz * dist, breakers) / 0.9, 1.0);
    float3 through = exp(-S.extEye.xyz * dist);
    col = col * through + sbGlow(d, S) * (1.0 - through);
    return sbTone(col, uv, shafts, S);
}
static float4 sbTone(float3 col, float2 uv, texture2d<float> shafts, constant SbScene &S) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float shaft = shafts.sample(smooth, uv).r;
    col += float3(0.20, 0.60, 0.70) * float3(1.0, S.look.z, S.look.w) * 0.42 * shaft * sbSun(S);
    float2 v = uv - 0.5;
    col *= 1.0 - 0.35 * dot(v, v);
    col = col * S.look.y * S.night.y * mix(float3(1.0), float3(1.22, 0.98, 0.72), S.night.w);
    col = mix(col, float3(dot(col, float3(0.25, 0.60, 0.15))), 0.22 * S.weather.w);       // under cloud everything is greyer
    // by moonlight the eye sees little colour, and that little blue
    // (what is bright enough keeps its colour: a coral's glow, a flash)
    float seen = dot(col, float3(0.25, 0.60, 0.15));
    col = mix(col, seen * float3(0.72, 0.92, 1.30), 0.45 * S.night.x * (1.0 - smoothstep(0.05, 0.30, max(col.r, max(col.g, col.b)))));
    col = (col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14);       // filmic curve
    return float4(pow(clamp(col, 0.0, 1.0), float3(1.0 / 2.2)), 1.0);
}

// ---- shadows ----
// The rocks' shadows are drawn once per scene, looking along the sun: a picture laid over the
// ground (36 m square), each point holding the height of the highest rock on the sun's ray to it.
constant float2 sbShadowFrom = float2(-18.0, -4.0);
constant float sbShadowSize = 36.0;
static float3 sbShadowPlace(float3 p, float3 sun) {
    float2 ground = p.xz - sun.xz / sun.y * p.y;                    // where the sun's ray through p meets y = 0
    return float3((ground - sbShadowFrom) / sbShadowSize, (6.0 - p.y) / 8.0);
}
// 1 in the sun, 0 in a rock's shadow, soft at the edge.
static float sbSunlit(float3 p, float3 sun, depth2d<float> shadows) {
    constexpr sampler cmp(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float3 q = sbShadowPlace(p, sun);
    if (q.x < 0.0 || q.y < 0.0 || q.x > 1.0 || q.y > 1.0) return 1.0;
    float r = 1.6 / float(shadows.get_width());
    float lit = 0.0;
    for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++)
        lit += shadows.sample_compare(cmp, q.xy + float2(float(i), float(j)) * r, q.z - 0.0016);
    return lit / 9.0;
}

// The fish throw shadows too. Theirs move, so they have a picture of their own, drawn every frame: of the floor
// near the eye only, where a fish's shadow is large enough to be seen. Soft, and fainter the higher the fish
// is over what its shadow falls on.
constant float2 sbShoalFrom = float2(-4.0, -0.5);
constant float sbShoalSize = 8.0;
static float3 sbShoalPlace(float3 p, float3 sun) {
    float2 ground = p.xz - sun.xz / sun.y * p.y;
    return float3((ground - sbShoalFrom) / sbShoalSize, (6.0 - p.y) / 8.0);
}
static float sbShoalLit(float3 p, float3 sun, depth2d<float> shoal) {
    constexpr sampler cmp(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    constexpr sampler plain(filter::linear, address::clamp_to_edge);
    float3 q = sbShoalPlace(p, sun);
    if (q.x < 0.0 || q.y < 0.0 || q.x > 1.0 || q.y > 1.0) return 1.0;
    float r = 1.0 / float(shoal.get_width());
    // (nearly everywhere there is no fish overhead: four looks tell)
    float least = min(min(shoal.sample(plain, q.xy + float2(-0.75, -0.75) * r), shoal.sample(plain, q.xy + float2(0.75, -0.75) * r)),
                      min(shoal.sample(plain, q.xy + float2(-0.75, 0.75) * r), shoal.sample(plain, q.xy + float2(0.75, 0.75) * r)));
    if (least > 0.9999 || least > q.z - 0.004) return 1.0;
    float lit = 0.0;
    for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++)
        lit += shoal.sample_compare(cmp, q.xy + float2(float(i), float(j)) * r, q.z - 0.004);
    float over = max(q.z - least, 0.0) * 8.0;
    return 1.0 - (1.0 - lit / 9.0) * 0.85 * exp(-over / 0.6);
}
// ---- what is kept ----
// The sand, the rocks and the stony corals never move, and neither does the eye. So they are drawn once, into two
// pictures that are kept: how each point takes the sun's light and how it takes the sky's, both already dimmed by the
// water between. A frame then only lays the moving caustics over the first, adds the second and the water's glow
// (sbScenery). The two spare channels hold the distance, in two parts so that it is exact to a hair.
struct SbKept { float4 direct [[color(0)]]; float4 ambient [[color(1)]]; };
static SbKept sbKeep(float3 direct, float3 ambient, float dist, constant SbScene &S) {
    float3 through = exp(-S.extEye.xyz * dist);
    float coarse = floor(dist * 16.0) / 16.0;
    SbKept o;
    o.direct = float4(direct * through, coarse);
    o.ambient = float4(ambient * through, dist - coarse);
    return o;
}

// ---- rocks ----
// Scanned rocks. Each is drawn with its own place, size and turn.
struct SbRockVertex { packed_float3 pos; packed_float3 normal; packed_float4 tangent; packed_float2 uv; };
struct SbRock { float4 place; float4 r0; float4 r1; float4 r2; };        // x, y, z, size; the rows of its rotation
// Nothing that moves goes through anything else. Each plant and soft animal is given the six things beside it that it
// could reach (Seabed.hulls), each as the rounded shape it fills: its middle, then its three axes with half its
// width along each. Rocks and corals stand; a neighbouring plant is the heart of its tuft, and leans with the water
// as this one does (`surge`: the water's push here; its `mid.w` is 2 + how readily it bends). Where the water has
// bent a blade or a tentacle into one, it lies on its surface; and none bends down through what it grows on (`up`:
// which way that faces). The root stays where it grows.
struct SbHull { float4 mid; float4 a0; float4 a1; float4 a2; };
static float3 sbClear(float3 p, float along, float3 foot, float3 up, float size, float2 surge, constant SbHull *hulls, uint which, texture2d_array<float> shapes) {
    constexpr sampler round(filter::linear, s_address::repeat, t_address::clamp_to_edge);
    float held = smoothstep(0.0, 0.15, along);
    for (uint i = 0; i < 8; i++) {
        constant SbHull &H = hulls[which * 8u + i];
        if (H.mid.w <= 0.0) break;
        float3 mid = H.mid.xyz;
        if (H.mid.w > 9.5) {
            // a rock or coral, as its own shape: how far its surface is from its middle this way (a1.w: at the most)
            float3 r = p - mid;
            float3 l = float3(dot(H.a0.xyz, r), dot(H.a1.xyz, r), dot(H.a2.xyz, r));
            float far = length(l);
            if (far >= H.a1.w + 0.02 || far < 1e-5) continue;
            float3 dir = l / far;
            float2 where = float2(atan2(dir.z, dir.x) * 0.15915494 + 0.5, acos(clamp(dir.y, -1.0, 1.0)) * 0.31830989);
            float out = shapes.sample(round, where, uint(H.mid.w - 9.5), level(0.0)).r * H.a0.w + 0.012;
            if (far < out) p = mix(p, mid + r * (out / far), held);
            continue;
        }
        if (H.mid.w > 1.5) {                       // a plant: its heart swings about its root as the plant bends
            float2 b = surge * 0.5 * (H.mid.w - 2.0);
            float ang = length(b);
            if (ang > 1e-4) { mid.xz += b / ang * sin(ang) * H.a1.w; mid.y -= (1.0 - cos(ang)) * H.a1.w; }
        }
        float3 r = p - mid;
        float3 d = float3(dot(H.a0.xyz, r) / H.a0.w, dot(H.a1.xyz, r) / H.a1.w, dot(H.a2.xyz, r) / H.a2.w);
        float l = length(d);
        if (l >= 1.0) continue;
        d /= max(l, 0.001);
        p = mix(p, mid + H.a0.xyz * (d.x * H.a0.w) + H.a1.xyz * (d.y * H.a1.w) + H.a2.xyz * (d.z * H.a2.w), held);
    }
    float over = dot(p - foot, up), least = 0.02 * size;
    if (over < least) p += up * (least - over) * held;
    return p;
}
struct SbRockOut { float4 pos [[position, invariant]]; float3 world; float3 normal; float4 tangent; float2 uv; float3 local; float3 growth [[flat]]; };      // growth: how much, its own pattern, the rock's size

// Smooth noise in space, 0...1, and a few octaves of it: for the patches of growth on a rock.
static float sbHash3(float3 c) {
    int3 i = int3(c) + 4096;                           // whole-number hashing: the sine kind shows its grid
    return float(pcg(uint(i.x) * 73856093u ^ uint(i.y) * 19349663u ^ uint(i.z) * 83492791u)) * (1.0 / 4294967295.0);
}
static float sbNoise3(float3 p) {
    float3 i = floor(p), f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    float a = mix(mix(sbHash3(i), sbHash3(i + float3(1, 0, 0)), f.x), mix(sbHash3(i + float3(0, 1, 0)), sbHash3(i + float3(1, 1, 0)), f.x), f.y);
    float b = mix(mix(sbHash3(i + float3(0, 0, 1)), sbHash3(i + float3(1, 0, 1)), f.x), mix(sbHash3(i + float3(0, 1, 1)), sbHash3(i + float3(1, 1, 1)), f.x), f.y);
    return mix(a, b, f.z);
}
static float sbFbm3(float3 p) { return 0.65 * sbNoise3(p) + 0.35 * sbNoise3(p * 2.3 + 3.7); }

static float3 sbTurn(float3 v, constant SbRock &R) { return float3(dot(R.r0.xyz, v), dot(R.r1.xyz, v), dot(R.r2.xyz, v)); }

static float4 sbProject(float3 p, float aspect, float eye) {
    float tanHalf = sbTan(aspect);
    float3 rel = p - float3(0.0, eye, 0.0);
    float cs = cos(sbPitch), sn = sin(sbPitch);
    float3 cam = float3(rel.x, rel.y * cs - rel.z * sn, rel.y * sn + rel.z * cs);
    const float near = 0.05, far = 80.0;
    return float4(cam.x / (aspect * tanHalf), cam.y / tanHalf, (cam.z - near) * far / (far - near), cam.z);
}

vertex SbRockOut sbRockVertex(uint vid [[vertex_id]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]],
                              constant SbRockVertex *mesh [[buffer(2)]], constant SbRock &R [[buffer(3)]]) {
    SbRockVertex v = mesh[vid];
    float3 p = sbTurn(float3(v.pos) * R.place.w, R) + R.place.xyz;
    SbRockOut o;
    o.pos = sbProject(p, U.aspect, S.extEye.w);
    o.world = p;
    o.normal = sbTurn(float3(v.normal), R);
    o.tangent = float4(sbTurn(float4(v.tangent).xyz, R), float4(v.tangent).w);
    o.uv = float2(v.uv);
    o.local = float3(v.pos);
    o.growth = float3(R.r0.w, R.r1.w, R.r2.w > 0.0 ? R.r2.w : R.place.w);      // a coral sends its height, a rock its size
    return o;
}

// The same rock as the sun sees it, for the shadow picture.
vertex float4 sbRockShadowVertex(uint vid [[vertex_id]], constant SbScene &S [[buffer(1)]],
                                 constant SbRockVertex *mesh [[buffer(2)]], constant SbRock &R [[buffer(3)]]) {
    float3 p = sbTurn(float3(mesh[vid].pos) * R.place.w, R) + R.place.xyz;
    float3 q = sbShadowPlace(p, S.sunDepth.xyz);
    return float4(q.x * 2.0 - 1.0, 1.0 - q.y * 2.0, q.z, 1.0);
}

// The rocks are first drawn as depth alone: where many overlap, only the front one is then shaded.
fragment float4 sbRockDepth(SbRockOut in [[stage_in]]) {
    if (in.local.y < 0.07) discard_fragment();
    return float4(0.0);
}

fragment SbKept sbRockFragment(SbRockOut in [[stage_in]], texture2d<float> rock [[texture(0)]], texture2d<float> rockNormal [[texture(1)]],
                               depth2d<float> shadows [[texture(4)]],
                               texture2d<float> grit [[texture(5)]],
                               constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    if (in.local.y < 0.07) discard_fragment();          // the scans end in a ragged skirt of the ground they lay on
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 p = in.world;
    float t = length(p - from);
    float3 d = (p - from) / t;
    float3 sunDir = S.sunDepth.xyz;
    float3 N = normalize(in.normal), T = normalize(in.tangent.xyz - N * dot(N, in.tangent.xyz));
    float3 B = cross(N, T) * in.tangent.w;
    float3 nm = rockNormal.sample(tile, in.uv).xyz * 2.0 - 1.0;
    float3 n = normalize(T * nm.x + B * nm.y + N * nm.z);
    // The scans are of stones a hand wide: stretched over a boulder their detail is spread thin.
    // So a large rock also gets a fine grain of its own, the same size in the world whatever the rock's:
    // laid on from the three sides, each where the surface faces it.
    float large = smoothstep(0.12, 0.45, in.growth.z);
    float3 w3 = abs(N); w3 = w3 * w3; w3 /= (w3.x + w3.y + w3.z);
    float2 gx = grit.sample(tile, p.zy * 3.1).xy * 2.0 - 1.0, gy = grit.sample(tile, p.xz * 3.1).xy * 2.0 - 1.0, gz = grit.sample(tile, p.xy * 3.1).xy * 2.0 - 1.0;
    n = normalize(n + large * 0.85 * (float3(0.0, gx.y, gx.x) * w3.x + float3(gy.x, 0.0, gy.y) * w3.y + float3(gz.x, gz.y, 0.0) * w3.z));
    float3 stone = rock.sample(tile, in.uv).rgb;
    float3 albedo = min(stone * 1.8, float3(0.85));
    albedo *= 1.0 + large * 0.35 * (grit.sample(tile, p.xz * 2.3 + p.y * 1.7).b * 2.0 - 1.4);        // and a mottling of the bare stone
    // years under water: a film of algae on what faces up ...
    albedo = mix(albedo, albedo * float3(0.62, 0.86, 0.52), 0.45 * smoothstep(0.2, 0.9, n.y));
    // ... and on many rocks a living crust, in patches: purple and pink coralline algae, orange and red
    // sponge, green and yellow algae where the light is best, chalky white specks. How much is the rock's own.
    float grow = in.growth.x;
    float cover = 0.0;
    if (grow > 0.05) {
        // the patches are a hand wide on a boulder as on a pebble: more of them the larger the rock
        float3 q = in.local * (2.6 + 1.2 * fract(in.growth.y * 7.3)) * pow(max(in.growth.z / 0.15, 1.0), 0.8) + in.growth.y * 40.0;
        float fine = sbNoise3(q * 8.0), finer = sbNoise3(q * 21.0);
        float micro = sbNoise3(q * 57.0);                               // grain too small to matter on a small rock
        float crack = stone.g * 2.2;                                    // the scan's own light and dark: the crust follows the stone
        float a1 = sbFbm3(q), a2 = sbNoise3(q * 1.35 + 17.0), a3 = sbNoise3(q * 1.9 + 31.0);
        float coralline = smoothstep(0.62 - 0.46 * grow, 0.74 - 0.46 * grow, a1 + 0.20 * (fine - 0.5) + 0.14 * (finer - 0.5) + 0.12 * (crack - 0.5));
        float sponge = smoothstep(0.54, 0.62, a2 + 0.22 * (fine - 0.5) + 0.14 * (finer - 0.5) - 0.25 * (1.0 - grow));
        float algae = smoothstep(0.66, 0.76, a3 + 0.16 * n.y + 0.22 * (finer - 0.5) + 0.12 * (fine - 0.5) - 0.22 * (1.0 - grow));
        float3 purple = mix(float3(0.30, 0.07, 0.26), float3(0.72, 0.26, 0.46), smoothstep(0.25, 0.80, fine));
        float3 orange = mix(float3(0.60, 0.05, 0.03), float3(0.92, 0.36, 0.05), smoothstep(0.25, 0.75, finer));
        float3 green = mix(float3(0.16, 0.36, 0.08), float3(0.66, 0.62, 0.12), smoothstep(0.30, 0.75, fine));
        float3 crust = mix(purple, orange, sponge);
        crust = mix(crust, green, algae);
        crust *= 0.35 + 1.15 * crack;                                    // keeps the stone's pits and edges
        crust *= 1.0 + large * 0.5 * (micro - 0.5);
        crust = mix(crust, float3(0.88, 0.85, 0.80), 0.7 * smoothstep(0.78, 0.86, mix(finer, micro, large)) * smoothstep(0.5, 0.6, fine));
        cover = max(coralline, max(sponge, algae));
        albedo = mix(albedo, crust, 0.9 * cover);
        // the crust is knobbly: tilt the surface by its grain
        float bump = mix(fine, 0.5 * finer + 0.5 * micro, large) * cover;
        float3 dpx = dfdx(p), dpy = dfdy(p);
        float3 r1 = cross(dpy, n), r2 = cross(n, dpx);
        float det = dot(dpx, r1);
        float3 grad = sign(det) * (dfdx(bump) * r1 + dfdy(bump) * r2);
        n = normalize(abs(det) * n - grad * 0.005);
    }
    // ... and sand settled on the ledges near the floor
    float settled = smoothstep(0.55, 0.95, n.y) * (1.0 - smoothstep(0.10, 0.55, in.local.y));
    albedo = mix(albedo, float3(0.50, 0.47, 0.38), 0.75 * settled);
    float depth = max(S.sunDepth.w - p.y, 0.05);
    float3 sun = float3(1.0, 0.97, 0.90) * 2.5 * sbSun(S) * exp(-S.extEye.xyz * depth / sunDir.y);
    float3 sky = float3(0.10, 0.30, 0.36) * sbAmbient(S) * exp(-S.extEye.xyz * depth * 0.5) * (0.35 + 0.65 * (n.y * 0.5 + 0.5));
    sky += float3(0.16, 0.20, 0.16) * 0.5 * max(-n.y, 0.0) * exp(-S.extEye.xyz * depth);          // light thrown back up by the sand
    // Water takes the red out of sunlight within a couple of metres, and every reef would be blue-green.
    // The crust is shown as a diver's lamp shows it: most of its red given back.
    float3 white = float3(dot(sun, float3(0.25, 0.55, 0.20)));
    sun = mix(sun, white * float3(1.20, 0.95, 0.88), 0.65 * cover);
    sky = mix(sky, float3(dot(sky, float3(0.25, 0.55, 0.20))) * float3(1.15, 1.0, 0.92), 0.55 * cover);
    float lit = sbSunlit(p + N * 0.02, sunDir, shadows);
    return sbKeep(albedo * sun * max(dot(n, sunDir), 0.0) * lit, albedo * sky, t, S);
}

// The colours living corals wear, six to each kind: the common browns and tans (the algae in their flesh), and the
// bright ones a reef is known for (pigments of the coral's own: blue, purple, pink, green, yellow).
constant float3 sbCoralSkins[30] = {
    // staghorn: tan, golden, blue, purple, pink, green
    float3(0.66, 0.50, 0.26), float3(0.82, 0.62, 0.18), float3(0.28, 0.48, 0.92), float3(0.60, 0.36, 0.88), float3(0.95, 0.44, 0.62), float3(0.34, 0.78, 0.38),
    // brain and maze (the ridges): ochre, brown, olive, rust red, lilac, teal
    float3(0.74, 0.58, 0.22), float3(0.58, 0.42, 0.22), float3(0.64, 0.66, 0.28), float3(0.80, 0.30, 0.20), float3(0.62, 0.48, 0.76), float3(0.28, 0.66, 0.58),
    // cauliflower: rose, cream, lavender, magenta, lime, orange
    float3(0.92, 0.42, 0.54), float3(0.90, 0.78, 0.52), float3(0.62, 0.48, 0.90), float3(0.88, 0.26, 0.64), float3(0.60, 0.82, 0.28), float3(0.96, 0.56, 0.22),
    // lettuce: brown, olive, rust, yellow, green, purple
    float3(0.60, 0.42, 0.24), float3(0.48, 0.54, 0.20), float3(0.82, 0.40, 0.14), float3(0.94, 0.80, 0.20), float3(0.32, 0.70, 0.34), float3(0.58, 0.38, 0.74),
    // finger: mustard, lilac, yellow-green, pink, sky blue, orange
    float3(0.88, 0.70, 0.16), float3(0.60, 0.52, 0.86), float3(0.58, 0.76, 0.22), float3(0.94, 0.52, 0.62), float3(0.40, 0.64, 0.90), float3(0.95, 0.54, 0.20)
};
constant float3 sbBrainHollows[6] = { float3(0.16, 0.42, 0.16), float3(0.20, 0.72, 0.30), float3(0.30, 0.44, 0.14), float3(0.90, 0.60, 0.18), float3(0.30, 0.80, 0.50), float3(0.80, 0.84, 0.30) };
// The colour a colony glows with in the dark, where it is one that does.
static float3 sbNightGlow(float seed) {
    int g = min(int(fract(seed * 4.71) * 4.0), 3);
    // (pure colours, and not so strong that they burn out to white: the night-adapted eye pales everything it sees)
    return 0.6 * (g == 0 ? float3(0.0, 1.0, 0.18) : (g == 1 ? float3(0.0, 0.80, 1.0) : (g == 2 ? float3(1.0, 0.30, 0.0) : float3(1.0, 0.05, 0.55))));
}
// A colour as one colony of many wears it: turned a little round the colour wheel (`turn`: how far at most, each
// way), a little richer or paler, a little lighter or darker. No two colonies quite alike.
static float3 sbVary(float3 c, float seed, float turn) {
    float a = (fract(seed * 13.7) - 0.5) * 2.0 * turn, cs = cos(a), sn = sin(a);
    const float3 k = float3(0.57735);
    c = c * cs + cross(k, c) * sn + k * dot(k, c) * (1.0 - cs);
    float grey = dot(c, float3(0.3, 0.6, 0.1));
    return max(mix(float3(grey), c, 1.08 + 0.28 * fract(seed * 7.3)), 0.0) * (0.92 + 0.22 * fract(seed * 3.3));
}

// ---- corals ----
// Hard corals: scans of real colonies' skeletons (Smithsonian), drawn like the rocks. A skeleton is
// bone white; alive it wears a thin skin of colour, and that is put on here, following the scan's
// own light and dark so every cup and ridge of the real thing shows.
// growth: which coral (0 staghorn, 1 brain, 2 cauliflower, 3 lettuce, 4 finger, 5 maze), the colony's own colour, its height.
fragment SbKept sbCoralFragment(SbRockOut in [[stage_in]], texture2d<float> scan [[texture(0)]], texture2d<float> scanNormal [[texture(1)]],
                                depth2d<float> shadows [[texture(4)]],
                                constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 p = in.world;
    float t = length(p - from);
    float3 d = (p - from) / t;
    float3 sunDir = S.sunDepth.xyz;
    float kind = in.growth.x, seed = in.growth.y, height = max(in.growth.z, 0.2);
    float3 N = normalize(in.normal), T = normalize(in.tangent.xyz - N * dot(N, in.tangent.xyz));
    float3 B = cross(N, T) * in.tangent.w;
    float3 nm = scanNormal.sample(tile, in.uv).xyz * 2.0 - 1.0;
    float3 n = normalize(T * nm.x + B * nm.y + N * nm.z);
    float3 bone = scan.sample(tile, in.uv).rgb;
    float shade = clamp(dot(bone, float3(0.3, 0.6, 0.1)) * 3.0, 0.0, 1.25);      // the scan's light and dark, about 1 on open surface

    // the living colour: each kind has its own six (sbCoralSkins), a colony one of them, shifted a little its own way
    int pick = min(int(fract(seed * 5.37) * 6.0), 5);
    int row = kind == 0.0 ? 0 : ((kind == 1.0 || kind == 5.0) ? 1 : (kind == 2.0 ? 2 : (kind == 3.0 ? 3 : 4)));
    float3 skin = sbVary(sbCoralSkins[row * 6 + pick], seed, 0.5), hollow;
    if (row == 1) hollow = sbVary(sbBrainHollows[pick], seed, 0.5);       // brain and maze corals: the valleys between the ridges their own colour
    else hollow = skin * float3(0.55, 0.50, 0.44);
    float3 albedo = mix(hollow, skin, smoothstep(0.35, 0.95, shade)) * (0.36 + 0.62 * shade);
    // colonies are not evenly coloured: slow drifts of tone, and the newest growth pale
    float3 q = in.local * 3.0 + seed * 31.0;
    albedo *= 0.82 + 0.36 * sbNoise3(q);
    float fresh = (kind == 0.0 || kind == 4.0) ? smoothstep(0.72, 1.0, in.local.y / height) : 0.0;
    fresh = max(fresh, (kind == 3.0 ? 0.7 : 0.0) * smoothstep(0.80, 1.0, length(in.local.xz)));
    albedo = mix(albedo, mix(skin, float3(0.95, 0.94, 0.88), 0.6) * (0.40 + 0.45 * shade), fresh);

    float depth = max(S.sunDepth.w - p.y, 0.05);
    float3 sun = float3(1.0, 0.97, 0.90) * 2.5 * sbSun(S) * exp(-S.extEye.xyz * depth / sunDir.y);
    float3 sky = float3(0.10, 0.30, 0.36) * sbAmbient(S) * exp(-S.extEye.xyz * depth * 0.5) * (0.40 + 0.60 * (n.y * 0.5 + 0.5));
    // as a diver's lamp shows them: most of the red the water took given back (see the rocks' crust)
    float3 white = float3(dot(sun, float3(0.25, 0.55, 0.20)));
    sun = mix(sun, white * float3(1.25, 0.95, 0.82), 0.85);
    sky = mix(sky, float3(dot(sky, float3(0.25, 0.55, 0.20))) * float3(1.20, 1.0, 0.86), 0.80);
    float lit = sbSunlit(p + N * 0.02, sunDir, shadows);
    // By night some colonies glow of themselves, green, cyan, orange or pink: brightest where the polyps sit (a brain
    // coral's valleys, the others' tips and ridges), each polyp a point of it.
    float3 own = float3(0.0);
    if (S.night.x > 0.01 && fract(seed * 9.13) > 0.58) {
        float where = row == 1 ? 1.0 - 0.75 * smoothstep(0.35, 0.95, shade) : mix(0.30, 1.0, max(fresh, smoothstep(0.45, 1.0, shade)));
        own = sbNightGlow(seed) * 0.12 * S.night.x * where * (0.50 + 0.50 * sbNoise3(in.local * 45.0 + seed * 7.0));
    }
    return sbKeep(albedo * sun * (0.12 + 0.88 * max(dot(n, sunDir), 0.0)) * lit, albedo * sky + own, t, S);
}

// ---- soft animals ----
// A sea anemone, a bubble coral, a toadstool leather coral and a tree soft coral (Assets/make_soft.py). They have
// no skeleton to scan, so their shapes are made, and unlike the stony corals they move: every tentacle, bubble,
// polyp and branch knows where it is rooted and bends about that root as the water goes to and fro over the reef.
// A vertex carries, where a scan has its tangent and uv: the root (x, y, z), how far along the part it is (0 root ... 1 tip),
// the part's own number, and which tissue it is. growth: which animal (6 anemone, 7 bubble, 8 toadstool, 9 tree), its colour, its height.
vertex SbRockOut sbSoftVertex(uint vid [[vertex_id]], uint which [[instance_id]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]],
                              constant SbRockVertex *mesh [[buffer(2)]], constant SbRock *all [[buffer(3)]], constant SbHull *hulls [[buffer(4)]],
                              texture2d_array<float> shapes [[texture(5)]]) {
    constant SbRock &R = all[which];              // all that share a mesh are drawn at one go
    SbRockVertex v = mesh[vid];
    float3 q = float3(v.pos), nrm = float3(v.normal), root = float4(v.tangent).xyz;
    float along = float4(v.tangent).w, phase = float2(v.uv).x, tissue = float2(v.uv).y;
    int kind = clamp(int(R.r0.w) - 6, 0, 3);
    float seed = R.r1.w, height = R.r2.w, t = U.time;
    // the surge: a slow swell passing over the reef, mostly one way and back, so neighbours lean together
    float2 surge = float2(sin(t * 0.85 + R.place.x * 0.7 + R.place.z * 0.4) + 0.35 * sin(t * 0.37 + R.place.x * 0.3 + 2.0),
                          0.4 * sin(t * 0.61 + R.place.z * 0.9 + 1.7));
    surge *= S.weather.y;                                                   // a gale above drags the water to and fro down here
    float3 flow = R.r0.xyz * surge.x + R.r2.xyz * surge.y;                  // as the animal, turned its own way, feels it
    float2 own = float2(sin(t * 1.7 + phase * 50.0), cos(t * 1.3 + phase * 37.0));      // and each part a little by itself
    //                         anemone, bubble, toadstool, tree
    const float partSway[4] = { 0.40, 0.00, 0.50, 0.17 };
    const float partOwn[4]  = { 0.40, 0.30, 0.50, 0.30 };
    const float bodySway[4] = { 0.00, 0.00, 0.03, 0.06 };
    if (tissue >= 0.0) {
        if (kind == 1) q = root + (q - root) * (1.0 + 0.035 * sin(t * 0.7 + 40.0 * fract(sin(dot(root, float3(12.9898, 78.233, 37.719))) * 43758.5453)));      // bubbles swell and slacken
        if (kind == 2) {                                                                          // some toadstools have their polyps drawn in
            float open = mix(0.18, 1.0, smoothstep(0.10, 0.22, fract(seed * 7.31))) * (0.88 + 0.12 * sin(t * 0.05 + seed * 20.0));
            q = root + (q - root) * open;
        }
        float2 b = (flow.xz + partOwn[kind] * own) * along * partSway[kind];
        float ang = length(b);
        if (ang > 1e-5) {
            float3 k = float3(b.y, 0.0, -b.x) / ang;
            float cs = cos(ang), sn = sin(ang);
            float3 r = q - root;
            q = root + r * cs + cross(k, r) * sn + k * dot(k, r) * (1.0 - cs);
            nrm = nrm * cs + cross(k, nrm) * sn + k * dot(k, nrm) * (1.0 - cs);
        }
    }
    float up = clamp(q.y / height, 0.0, 1.0);
    q.xz += flow.xz * bodySway[kind] * up * up * height;
    float3 p = sbTurn(q * R.place.w, R) + R.place.xyz;
    if (tissue >= 0.0) p = sbClear(p, along, R.place.xyz, float3(R.r0.y, R.r1.y, R.r2.y), R.place.w, surge, hulls, which, shapes);       // its tentacles, bubbles, polyps and twigs
    SbRockOut o;
    o.pos = sbProject(p, U.aspect, S.extEye.w);
    o.world = p;
    o.normal = sbTurn(nrm, R);
    o.tangent = float4(root, along);
    o.uv = float2(phase, tissue);
    o.local = float3(v.pos);
    o.growth = float3(R.r0.w, R.r1.w, R.r2.w);
    return o;
}

fragment float4 sbSoftFragment(SbRockOut in [[stage_in]],
                               texture2d<float> caustic [[texture(2)]], texture2d<float> shafts [[texture(3)]], depth2d<float> shadows [[texture(4)]], depth2d<float> shoal [[texture(12)]],
                               texture2d<float> breakers [[texture(11)]],
                               constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 p = in.world;
    float t = length(p - from);
    float3 d = (p - from) / t;
    float3 sunDir = S.sunDepth.xyz;
    int kind = clamp(int(in.growth.x) - 6, 0, 3);
    float seed = in.growth.y, height = max(in.growth.z, 0.2);
    float phase = in.uv.x, tissue = in.uv.y;
    float3 N = normalize(in.normal), n = N;
    float3 q = in.local;
    float pick = fract(seed * 5.37) * 3.0;
    float blotch = sbNoise3(q * 6.0 + seed * 31.0), grain = sbNoise3(q * 130.0 + seed * 11.0);
    float3 albedo, glow = float3(0.0);
    float thin;                   // how much light comes through: flesh full of water lets a lot
    float bump = 0.0;
    float gloss = 0.0;            // how wet and smooth it looks
    float wide = 0.0;             // how far the light gets round it: all the way, for hair-fine and water-clear things
    if (kind == 0) {
        // anemone (after Heteractis magnifica): cream, peach or olive tentacles, paler at the blunt tip
        // (the olive kind's tips magenta), over a smooth brown, plum or red column
        float3 body = pick < 1.0 ? float3(0.95, 0.88, 0.72) : (pick < 2.0 ? float3(0.85, 0.52, 0.28) : float3(0.50, 0.52, 0.18));
        float3 tip = pick < 1.0 ? float3(1.0, 0.98, 0.94) : (pick < 2.0 ? float3(0.96, 0.84, 0.70) : float3(0.92, 0.25, 0.55));
        float3 column = pick < 1.0 ? float3(0.42, 0.28, 0.18) : (pick < 2.0 ? float3(0.46, 0.22, 0.34) : float3(0.70, 0.26, 0.12));
        if (tissue >= 0.0) {
            albedo = body * mix(0.28, 1.0, smoothstep(0.0, 0.5, tissue)) * (0.90 + 0.20 * fract(phase * 17.0));      // dark down among the roots
            albedo = mix(albedo, tip, smoothstep(0.84, 0.95, tissue));
            glow = pick >= 2.0 ? float3(0.30, 0.95, 0.35) * 0.5 : float3(0.0);
            thin = 0.9; gloss = 0.25; wide = 0.2;
        } else {
            albedo = mix(column * (0.80 + 0.40 * blotch), body * 0.32, smoothstep(-0.95, -0.55, tissue));      // the column, and the disc among the tentacles
            thin = 0.35; gloss = 0.35;
        }
    } else if (kind == 1) {
        // bubble coral (after Plerogyra sinuosa): pearl, pale green or pale tan bladders, each ruled with fine
        // lines from foot to crown, glossy, dark where they tuck under one another
        float3 pearl = pick < 1.0 ? float3(0.98, 0.91, 0.72) : (pick < 2.0 ? float3(0.72, 0.90, 0.62) : float3(0.95, 0.74, 0.50));
        if (tissue >= 0.0) {
            float2 e = float2(in.tangent.w, in.uv.x);                   // the bubble's long axis, folded into two numbers
            float3 ax = float3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));
            float back = max(-ax.z, 0.0);
            ax.x += ax.x >= 0.0 ? -back : back; ax.y += ax.y >= 0.0 ? -back : back;
            ax = normalize(ax);
            float3 r = q - in.tangent.xyz;
            float3 e1 = normalize(cross(ax, abs(ax.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0))), e2 = cross(ax, e1);
            float2 round = float2(dot(r, e1), dot(r, e2));
            float az = atan2(round.y, round.x);
            float fine = clamp(1.0 - 46.0 * length(float2(dfdx(length(round)), dfdy(length(round)))) / max(length(round), 1e-4) * 0.0 - 46.0 * fwidth(tissue) * 0.6, 0.0, 1.0);
            float line = 0.5 + 0.5 * sin(az * 64.0 + 3.0 * sbNoise3(q * 9.0));
            line = mix(0.5, line, fine * smoothstep(0.02, 0.2, tissue) * (1.0 - smoothstep(0.85, 1.0, tissue)));
            float own = fract(sin(dot(in.tangent.xyz, float3(12.9898, 78.233, 37.719))) * 43758.5453);
            albedo = pearl * mix(0.30, 1.0, smoothstep(0.0, 0.5, tissue)) * (0.90 + 0.10 * line) * (1.45 + 0.25 * own);
            glow = float3(0.45, 0.95, 0.55) * (pick >= 1.0 && pick < 2.0 ? 0.5 : 0.1);
            thin = 1.0; gloss = 0.9; wide = 0.45;
        } else { albedo = float3(0.30, 0.27, 0.20); thin = 0.0; bump = grain; }
    } else if (kind == 2) {
        // toadstool leather coral (after Sarcophyton): a cream, pinkish or yellow hide, its polyps' little stars paler
        float3 hide = pick < 1.0 ? float3(0.85, 0.66, 0.34) : (pick < 2.0 ? float3(0.82, 0.50, 0.46) : float3(0.90, 0.82, 0.20));
        bool green = fract(seed * 3.91) > 0.75;
        float3 polyp = green ? float3(0.66, 0.90, 0.52) : mix(hide, float3(1.0, 0.98, 0.90), 0.65);
        if (tissue >= 0.0) {
            albedo = mix(hide * 0.80, polyp, smoothstep(0.50, 0.85, tissue));
            glow = green ? float3(0.35, 0.95, 0.40) * smoothstep(0.5, 0.85, tissue) : float3(0.0);
            thin = 0.9; wide = 1.0;
        } else {
            // the top is dotted with the pits the polyps draw back into; the stalk and underside are smooth and greyer
            float top = smoothstep(-0.80, -0.55, tissue);
            float pit = smoothstep(0.58, 0.78, sbNoise3(q * 120.0));
            albedo = mix(mix(hide, float3(0.62, 0.62, 0.64), 0.45), hide, top) * (0.84 + 0.26 * blotch) * (1.0 - 0.22 * pit * top);
            thin = 0.30; bump = mix(grain, 1.0 - pit, top); gloss = 0.15;
        }
    } else {
        // tree soft coral (after Capnella): a pale, almost white fleshy trunk and arms, the twigs of polyps brown, pink, olive, crimson, orange or violet
        float3 flesh = pick < 0.5 ? float3(0.55, 0.30, 0.18) : (pick < 1.0 ? float3(0.90, 0.36, 0.50) : (pick < 1.5 ? float3(0.55, 0.55, 0.20) : (pick < 2.0 ? float3(0.88, 0.18, 0.24) : (pick < 2.5 ? float3(0.96, 0.50, 0.14) : float3(0.64, 0.34, 0.86)))));
        float3 trunk = mix(float3(0.95, 0.88, 0.78), flesh, 0.12);
        float a = atan2(q.z, q.x);
        albedo = mix(trunk, flesh, smoothstep(0.35, 0.95, tissue)) * (0.88 + 0.22 * blotch);
        albedo *= 1.0 - 0.14 * (1.0 - smoothstep(0.0, 0.5, tissue)) * (0.5 + 0.5 * sin(a * 34.0 + q.y * 2.0));      // the trunk's fine lengthwise ribs
        albedo *= mix(1.0, 0.75 + 0.5 * sbNoise3(q * 60.0), smoothstep(0.8, 1.0, tissue));                           // the twigs' polyps
        thin = mix(0.75, 0.6, tissue); gloss = 0.25 * (1.0 - tissue); wide = 0.5 * smoothstep(0.8, 1.0, tissue);
    }
    if (bump != 0.0) {            // the skin's own grain
        float3 dpx = dfdx(p), dpy = dfdy(p);
        float3 r1 = cross(dpy, n), r2 = cross(n, dpx);
        float det = dot(dpx, r1);
        float3 grad = sign(det) * (dfdx(bump) * r1 + dfdy(bump) * r2);
        n = normalize(abs(det) * n - grad * 0.0012);
    }
    albedo = sbVary(albedo, seed, 0.35) * 0.58;               // each animal its own shade; as much light as the stony corals' skin gives back

    float2 cuv = (p.xz - sunDir.xz / sunDir.y * p.y) / sbL;
    float3 c = caustic.sample(tile, cuv).rgb;
    c *= 0.70 + 0.30 * caustic.sample(tile, cuv * 0.23 + 0.4, level(4.0)).g;
    float depth = max(S.sunDepth.w - p.y, 0.05);
    float3 sun = float3(1.0, 0.97, 0.90) * 2.5 * sbSun(S) * exp(-S.extEye.xyz * depth / sunDir.y);
    float3 sky = float3(0.10, 0.30, 0.36) * sbAmbient(S) * exp(-S.extEye.xyz * depth * 0.5) * (0.40 + 0.60 * (n.y * 0.5 + 0.5));
    float3 blue = sky + 0.25 * sun;                                   // the water's own light, before the lamp: what makes them glow
    // as a diver's lamp shows them (see the rocks' crust)
    float3 white = float3(dot(sun, float3(0.25, 0.55, 0.20)));
    sun = mix(sun, white * float3(1.25, 0.95, 0.82), 0.85);
    sky = mix(sky, float3(dot(sky, float3(0.25, 0.55, 0.20))) * float3(1.20, 1.0, 0.86), 0.80);
    float lit = mix(sbSunlit(p + N * 0.02, sunDir, shadows), 1.0, min(0.30 * thin + 0.45 * wide, 0.8));
    lit *= sbShoalLit(p + N * 0.02, sunDir, shoal);
    // soft flesh: the light goes round it and through it, so its dark side is never black and its edges shine
    float wrap = 0.15 + 0.25 * thin + wide;
    float facing = clamp((dot(n, sunDir) + wrap) / (1.0 + wrap), 0.0, 1.0);
    float rim = pow(1.0 - clamp(dot(n, -d), 0.0, 1.0), 3.0);
    float3 col = albedo * (sun * facing * c * lit + sky);
    col += albedo * thin * rim * (0.6 * sky + 0.25 * sun * c * lit);
    col += glow * albedo * 0.35 * dot(blue, float3(0.05, 0.35, 0.60));
    // and by night of themselves: those that glow by day, and some of the others, most at the tips
    if (S.night.x > 0.01 && (fract(seed * 9.13) > 0.58 || dot(glow, glow) > 0.0)) {
        float3 own = dot(glow, glow) > 0.0 ? float3(0.0, 1.0, 0.18) * 0.6 : sbNightGlow(seed) * smoothstep(0.25, 0.9, tissue);
        col += own * 0.12 * S.night.x * (0.35 + 0.65 * dot(albedo, float3(0.6, 1.2, 0.2)));
    }
    // wet skin: a soft shine where it faces from the sun to the eye
    col += gloss * sun * c * lit * (0.30 * pow(max(dot(reflect(d, n), sunDir), 0.0), 24.0) + 0.05 * rim);
    float2 screen = in.pos.xy / float2(U.heightPx * U.aspect, U.heightPx);
    return sbFinish(col, d, t, screen, shafts, breakers, S);
}

// The plants (Assets/make_plants.py): turtle grass and neptune grass on the sand, feather seaweed, sargassum, a red
// seaweed, cactus seaweed and peacock's tail. Laid out as the soft animals are, and moved the same way, but by the water
// where each blade is rooted, so a swell is seen passing through a meadow. growth: which plant (0 to 6), its own number, its height.
vertex SbRockOut sbPlantVertex(uint vid [[vertex_id]], uint which [[instance_id]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]],
                               constant SbRockVertex *mesh [[buffer(2)]], constant SbRock *all [[buffer(3)]], constant SbHull *hulls [[buffer(4)]],
                               texture2d_array<float> shapes [[texture(5)]]) {
    constant SbRock &R = all[which];              // all that share a mesh are drawn at one go
    SbRockVertex v = mesh[vid];
    float3 q = float3(v.pos), nrm = float3(v.normal), root = float4(v.tangent).xyz;
    float along = float4(v.tangent).w, phase = float2(v.uv).x, tissue = float2(v.uv).y;
    int kind = clamp(int(R.r0.w), 0, 7);
    float t = U.time;
    float3 at = sbTurn(root * R.place.w, R) + R.place.xyz;
    // the water leans everything a little one way, the swell rocks it to and fro, and a quicker ripple runs through
    float2 surge = float2(0.40 + sin(t * 0.85 + at.x * 0.7 + at.z * 0.4) + 0.35 * sin(t * 0.37 + at.x * 0.3 + 2.0) + 0.20 * sin(t * 1.9 + at.x * 2.3 - at.z * 1.3),
                          0.4 * sin(t * 0.61 + at.z * 0.9 + 1.7));
    surge *= S.weather.y;
    float3 flow = R.r0.xyz * surge.x + R.r2.xyz * surge.y;
    float2 own = float2(sin(t * 1.7 + phase * 50.0), cos(t * 1.3 + phase * 37.0));
    //                     turtle, neptune, feather, sargassum, red, cactus, peacock, kelp
    const float sway[8] = { 0.40, 0.50, 0.30, 0.36, 0.22, 0.05, 0.06, 0.15 };
    const float alone[8] = { 0.30, 0.25, 0.35, 0.12, 0.10, 0.00, 0.20, 0.30 };
    if (kind == 7) {
        // kelp: a slow wave climbs each stipe, and every blade streams out down the current and ripples along its length
        own = float2(sin(t * 0.9 - along * 7.0 + phase * 50.0), cos(t * 0.7 - along * 5.0 + phase * 37.0));
        if (tissue > 0.0 && tissue < 1.5) {
            q.xz += flow.xz * tissue * 0.035;
            q += nrm * 0.022 * tissue * sin(t * 2.3 - tissue * 6.0 + along * 60.0 + phase * 50.0);
        }
    }
    float2 b = (flow.xz + alone[kind] * own) * along * sway[kind];
    float ang = length(b);
    if (ang > 1e-5) {
        float3 k = float3(b.y, 0.0, -b.x) / ang;
        float cs = cos(ang), sn = sin(ang);
        float3 r = q - root;
        q = root + r * cs + cross(k, r) * sn + k * dot(k, r) * (1.0 - cs);
        nrm = nrm * cs + cross(k, nrm) * sn + k * dot(k, nrm) * (1.0 - cs);
    }
    float3 p = sbTurn(q * R.place.w, R) + R.place.xyz;
    p = sbClear(p, along, R.place.xyz, float3(R.r0.y, R.r1.y, R.r2.y), R.place.w, surge, hulls, which, shapes);
    if (kind == 7) {
        // kelp that reaches the surface cannot rise out of it: the rest of it lies along under the surface, trailing down the current
        float top = S.sunDepth.w - 0.10 - 0.5 * (S.swell.x + S.swell.y + S.swell.z + S.swell.w), over = p.y - top;
        if (over > 0.0) {
            p.xz += normalize(float2(surge.x + 1.6 * S.weather.y, surge.y)) * over;
            p.y = top - 0.04 * over + 0.02 * sin(t * 1.3 + p.x * 3.0 + p.z * 2.0);
        }
    }
    if (kind == 7) {
        // A sea horse among the kelp is not to be hidden by it (Sources/SeaHorses.swift): what of the kelp lies before
        // one, as the eye sees it, is moved back along the eye's own line of sight to just behind it. So it is seen
        // exactly where it was, but the sea horse is before it.
        float3 eye = float3(0.0, S.extEye.w, 0.0);
        for (int i = 0; i < 12; i++) {
            float4 h = S.parted[i];
            if (h.w <= 0.0) break;
            float far = length(h.xyz - eye);
            float3 v = (h.xyz - eye) / far, a = normalize(cross(float3(0.0, 1.0, 0.0), v)), b = cross(v, a);
            float3 d = p - h.xyz;
            float before = -dot(d, v);
            if (before < 0.03 || before > 1.2) continue;
            float e = length(float2(dot(d, a) / (0.60 * h.w), dot(d, b) / (0.82 * h.w)));
            float back = smoothstep(1.0, 0.72, e) * (1.0 - smoothstep(0.8, 1.2, before));
            if (back <= 0.0) continue;
            float reach = dot(p - eye, v);
            p = eye + (p - eye) * mix(1.0, (far + 0.10 + 0.25 * h.w) / reach, back);
        }
    }
    SbRockOut o;
    o.pos = sbProject(p, U.aspect, S.extEye.w);
    o.world = p;
    o.normal = sbTurn(nrm, R);
    o.tangent = float4(root, along);
    o.uv = float2(phase, tissue);
    o.local = float3(v.pos);
    o.growth = float3(R.r0.w, R.r1.w, R.r2.w);
    return o;
}

fragment float4 sbPlantFragment(SbRockOut in [[stage_in]],
                                texture2d<float> caustic [[texture(2)]], texture2d<float> shafts [[texture(3)]], depth2d<float> shadows [[texture(4)]], depth2d<float> shoal [[texture(12)]],
                                texture2d<float> breakers [[texture(11)]],
                                constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 p = in.world;
    float t = length(p - from);
    float3 d = (p - from) / t;
    float3 sunDir = S.sunDepth.xyz;
    int kind = clamp(int(in.growth.x), 0, 7);
    float seed = in.growth.y;
    float along = in.tangent.w, phase = in.uv.x, tissue = in.uv.y;
    float3 n = normalize(in.normal);
    if (dot(n, d) > 0.0) n = -n;                     // a leaf has two sides
    float3 q = in.local;
    float pick = fract(seed * 5.37) * 3.0;
    float blotch = sbNoise3(q * 7.0 + seed * 31.0), fine = sbNoise3(q * 150.0 + seed * 11.0);
    float3 albedo;
    float thin = 0.8, gloss = 0.2, foot = 0.6;       // how much light comes through, how wet it shines, how dark it is down among its neighbours
    if (kind <= 1) {
        // seagrass: a pale sheath at the foot, green blades ruled lengthwise, the older ones browned and
        // crusted with chalky growth towards the tip
        float3 young = kind == 0 ? float3(0.34, 0.66, 0.14) : float3(0.22, 0.52, 0.17);
        float3 old = kind == 0 ? float3(0.20, 0.40, 0.10) : float3(0.11, 0.32, 0.12);
        float3 green = mix(young, old, phase) * (0.82 + 0.36 * blotch);
        albedo = mix(float3(0.78, 0.80, 0.52), green, smoothstep(0.0, 0.16, along));
        albedo *= 0.94 + 0.06 * sin(tissue * 16.0);
        albedo *= 1.0 - 0.14 * (1.0 - smoothstep(0.0, 0.16, abs(tissue)));
        float worn = smoothstep(0.35 - 0.25 * phase, 1.1, along + 0.3 * (blotch - 0.5)) * (0.25 + 0.75 * phase);
        albedo = mix(albedo, float3(0.50, 0.44, 0.20), worn * 0.7);
        albedo = mix(albedo, float3(0.78, 0.76, 0.66), 0.45 * worn * smoothstep(0.55, 0.80, fine));
        thin = 0.9; gloss = 0.35; foot = 0.40;
    } else if (kind == 2) {
        // feather seaweed: a clear bright green, the leaflets paler and almost glassy at their tips
        float3 g = pick < 1.5 ? float3(0.20, 0.60, 0.10) : float3(0.30, 0.66, 0.08);
        albedo = mix(g * 0.75, g + float3(0.16, 0.16, 0.04), tissue) * (0.85 + 0.30 * blotch);
        thin = 1.0; gloss = 0.3; foot = 0.55;
    } else if (kind == 3) {
        // sargassum: golden or olive brown leaflets with a dark midrib, wiry dark stems, paler shiny floats
        float3 leaf = pick < 1.2 ? float3(0.66, 0.46, 0.12) : (pick < 2.2 ? float3(0.50, 0.42, 0.12) : float3(0.56, 0.32, 0.10));
        if (tissue < 0.0) { albedo = leaf * 0.38; thin = 0.2; }
        else if (tissue > 1.5) { albedo = leaf * 1.15 + float3(0.06, 0.08, 0.02); thin = 0.9; gloss = 0.8; }
        else {
            albedo = mix(leaf * 0.50, leaf, smoothstep(0.05, 0.35, tissue)) * (0.80 + 0.40 * blotch) * (0.85 + 0.25 * fine);
            thin = 0.85; gloss = 0.3;
        }
        albedo *= mix(0.70, 1.08, smoothstep(0.1, 0.9, along));        // the newest growth at the tips is the brightest
    } else if (kind == 4) {
        // a red seaweed: wine, crimson or rose, paler towards the forked tips
        float3 r = pick < 1.0 ? float3(0.62, 0.07, 0.10) : (pick < 2.0 ? float3(0.74, 0.20, 0.34) : float3(0.40, 0.07, 0.17));
        albedo = mix(r * 0.60, r + float3(0.14, 0.08, 0.08), smoothstep(0.2, 1.0, tissue)) * (0.85 + 0.30 * blotch);
        thin = 0.8; gloss = 0.4;
    } else if (kind == 5) {
        // cactus seaweed: chalk-stiff green discs with a pale rim; the old ones at the foot have gone white
        float own = fract(phase * 9.7);
        float3 g = float3(0.26, 0.54, 0.15) * (0.80 + 0.40 * own);
        albedo = mix(g, float3(0.74, 0.84, 0.50), smoothstep(0.80, 0.98, tissue));
        albedo = mix(albedo, float3(0.86, 0.86, 0.76), 0.75 * (1.0 - smoothstep(0.10, 0.45, along + 0.2 * (own - 0.5))));
        albedo *= 0.88 + 0.24 * fine;
        thin = 0.3; gloss = 0.1;
    } else if (kind == 7) {
        // giant kelp: amber to olive blades, puckered and a little paler and worn at their tips, on a float each;
        // dark rubbery stipes
        float3 leaf = pick < 1.2 ? float3(0.54, 0.37, 0.07) : (pick < 2.2 ? float3(0.44, 0.36, 0.09) : float3(0.50, 0.30, 0.06));
        if (tissue < 0.0) { albedo = leaf * 0.42 * (0.8 + 0.4 * blotch); thin = 0.15; gloss = 0.5; }
        else if (tissue > 1.5) { albedo = leaf * 1.10 + float3(0.05, 0.07, 0.02); thin = 0.9; gloss = 0.9; }
        else {
            float pucker = sbNoise3(q * float3(60.0, 60.0, 60.0) + seed * 7.0);
            albedo = leaf * (0.72 + 0.36 * blotch) * (0.82 + 0.30 * pucker);
            albedo = mix(albedo, float3(0.70, 0.60, 0.26), 0.35 * smoothstep(0.55, 1.0, tissue + 0.3 * (fine - 0.5)));
            thin = 1.0; gloss = 0.40;
        }
        albedo *= mix(0.80, 1.06, smoothstep(0.1, 0.9, along));
        foot = 0.75;
    } else {
        // peacock's tail: tan fans ringed with bands of chalk, the rim pale
        float3 light = pick < 1.5 ? float3(0.86, 0.66, 0.36) : float3(0.70, 0.64, 0.32);
        float band = smoothstep(-0.95, -0.55, sin(tissue * 60.0 + phase * 20.0));          // fine dark rings between broader chalky ones
        albedo = mix(light * float3(0.74, 0.66, 0.56), light, band) * (0.90 + 0.20 * fine) * mix(0.75, 1.0, tissue);
        albedo = mix(albedo, float3(0.94, 0.92, 0.80), smoothstep(0.90, 0.98, tissue));
        thin = 0.6; gloss = 0.1;
    }
    albedo *= 0.50 * mix(foot, 1.0, smoothstep(0.0, 0.5, along));

    float2 cuv = (p.xz - sunDir.xz / sunDir.y * p.y) / sbL;
    float3 c = caustic.sample(tile, cuv).rgb;
    c *= 0.70 + 0.30 * caustic.sample(tile, cuv * 0.23 + 0.4, level(4.0)).g;
    float depth = max(S.sunDepth.w - p.y, 0.05);
    float3 sun = float3(1.0, 0.97, 0.90) * 2.5 * sbSun(S) * exp(-S.extEye.xyz * depth / sunDir.y);
    float3 sky = float3(0.10, 0.30, 0.36) * sbAmbient(S) * exp(-S.extEye.xyz * depth * 0.5) * (0.40 + 0.60 * (n.y * 0.5 + 0.5));
    // as a diver's lamp shows them (see the rocks' crust)
    float3 white = float3(dot(sun, float3(0.25, 0.55, 0.20)));
    sun = mix(sun, white * float3(1.25, 0.95, 0.82), 0.85);
    sky = mix(sky, float3(dot(sky, float3(0.25, 0.55, 0.20))) * float3(1.20, 1.0, 0.86), 0.80);
    float lit = mix(sbSunlit(p + float3(0.0, 0.03, 0.0), sunDir, shadows), 1.0, 0.55);
    lit *= sbShoalLit(p, sunDir, shoal);
    float wrap = 0.35;
    float facing = clamp((dot(n, sunDir) + wrap) / (1.0 + wrap), 0.0, 1.0);
    float through = clamp(-dot(n, sunDir), 0.0, 1.0) * thin;         // the sun behind a leaf lights it from within
    float rim = pow(1.0 - clamp(dot(n, -d), 0.0, 1.0), 3.0);
    float3 col = albedo * (sun * facing * c * lit + sky);
    col += albedo * sqrt(albedo * 2.0) * float3(1.15, 1.2, 0.7) * sun * c * lit * through * 0.9;
    col += albedo * thin * rim * 0.4 * sky;
    col += gloss * sun * c * lit * (0.30 * pow(max(dot(reflect(d, n), sunDir), 0.0), 24.0) + 0.04 * rim);
    float2 screen = in.pos.xy / float2(U.heightPx * U.aspect, U.heightPx);
    return sbFinish(col, d, t, screen, shafts, breakers, S);
}

// A fish bent into its turn: the head leads, and from three tenths of the way back the body lies along an arc of a
// circle, till the tail's heading is `bend` behind the head's (a barracuda: up to a right angle). `q`: a point of
// the straight fish, `s` how far back from the nose it is. Returns it on the bent fish; `turn`: how far the body's
// line has come round there.
static float3 sbFishArc(float3 q, float s, float bend, thread float &turn) {
    float back = max(s - 0.3, 0.0);
    turn = bend * back / 0.7;
    if (back <= 0.0 || abs(bend) < 0.002) { q.z += bend * back * back / 1.4; return q; }
    float r = 0.7 / bend, sn = sin(turn), cs = cos(turn);
    // (the middle line: back along the arc; the point: as far off it as it was, square to it)
    return float3(q.x + back - r * sn + q.z * sn, q.y, r * (1.0 - cs) + q.z * cs);
}

// A crab (Assets/make_crab.py, Sources/Crabs.swift), one shell's width to the unit. Its legs step: each foot stays
// where it is on the ground while the body goes on over it (so it moves back against the way the crab walks: way,
// an angle from straight ahead), then is lifted and carried forward; neighbouring legs, and the two sides, in turn.
// beat: where in the step; amp: how much it is walking. Feeding (feed), one claw then the other goes down to the
// ground before it and up to the mouth. A limb moves most at its tip (tangent x) and not at all at its root.
static float3 sbCrabMove(float3 q, float4 tg, float part, float beat, float way, float amp, float feed, float time, float seed) {
    float s = tg.x, limb = tg.w;
    if (part > 0.5 && part < 1.5) {
        float k = fmod(limb, 4.0), right = limb > 3.5 ? 1.0 : 0.0;
        float ph = beat + 3.14159 * fmod(k + right, 2.0) + 0.45 * k;
        ph -= 6.28318 * floor(ph / 6.28318);
        float on = ph / 3.14159;                       // under 1: on the ground; then in the air
        float along = on < 1.0 ? 0.5 - on : smoothstep(0.0, 1.0, on - 1.0) - 0.5;
        float lift = on < 1.0 ? 0.0 : sin((on - 1.0) * 3.14159);
        float w = s * s * (3.0 - 2.0 * s);
        q += w * amp * float3(cos(way) * 0.30 * along, 0.13 * lift, sin(way) * 0.30 * along);
    } else if (part > 1.5 && part < 2.5) {
        float side = limb < 8.5 ? 1.0 : -1.0;
        float ph = time * 2.6 + seed * 40.0 + (side > 0.0 ? 0.0 : 3.14159);
        float up = smoothstep(0.0, 1.0, 0.5 - 0.5 * cos(ph));           // 0 at the ground ... 1 at the mouth
        float w = smoothstep(0.10, 1.0, s);
        q += feed * w * mix(float3(0.03, -0.16, 0.02 * side), float3(-0.34, 0.01, -0.13 * side), up);
        q.y += (1.0 - feed) * w * 0.012 * sin(time * 1.3 + seed * 30.0 + side);
    }
    return q;
}

// A turn about an axis: w's direction the axis, its length the angle.
static float3 sbSpin(float3 v, float3 w) {
    float a = length(w);
    if (a < 1e-6) return v;
    float3 k = w / a;
    return v * cos(a) + cross(k, v) * sin(a) + k * dot(k, v) * (1.0 - cos(a));
}
// A sea horse's tail (Assets/make_seahorse.py: it hangs straight in the model, leaning back a little). Free, it is
// curled up forwards in a spiral, tighter towards its tip (curl: how tightly). Holding on (grip, 0 ... 1) it reaches
// forward and to its right side, and winds round what it holds: a turn about the upright, hold in radius, sinking a
// little as it goes. The middle line is walked from the root in twenty steps, turning as it goes. Returns where the
// middle line is at u (0 the root ... 1 the tip), from the root; d: the way the tail runs there; n: its belly side.
// (Sources/SeaHorses.swift walks the same line to know where the stipe must pass: the same numbers there.)
static float3 sbHorseTail(float u, float grip, float curl, float hold, thread float3 &d, thread float3 &n) {
    const float lean = 0.24, len = 0.72, reach = 0.40;
    d = float3(-sin(lean), -cos(lean), 0.0);
    n = float3(cos(lean), -sin(lean), 0.0);
    float3 p = float3(0.0);
    float du = u / 20.0;
    for (int i = 0; i < 20; i++) {
        float um = (float(i) + 0.5) * du;
        float3 free = float3(0.0, 0.0, curl * 21.8 * pow(max(um - 0.25, 0.0), 0.6));
        float3 held = um < reach ? float3(0.5701, -0.1395, 0.8096) * (1.5548 / reach) : float3(0.0, 0.9781 * len / hold, 0.0);
        float3 w = mix(free, held, grip) * (0.5 * du);
        d = sbSpin(d, w); n = sbSpin(n, w);
        p += d * (len * du);
        d = sbSpin(d, w); n = sbSpin(n, w);
    }
    return p;
}
// A sea horse (Assets/make_seahorse.py, Sources/SeaHorses.swift), its height to the unit. Its tail curls or holds
// on (sbHorseTail); the fan on its back flutters, a wave running up it (beat: where in it; amp: how hard), and its
// breast fins with it. across: which of a fin's rays.
static float3 sbHorseMove(float3 q, thread float3 &nrm, float4 tg, float part, float across, float beat, float amp, float grip, float hold, float time, float seed) {
    if (part < 0.5 && tg.w > 0.5) {
        float3 d, n;
        float curl = (1.0 - 0.22 * amp) * (1.0 + 0.05 * sin(time * 0.8 + seed * 30.0));
        float3 mid = sbHorseTail(tg.x, grip, curl, max(hold, 0.03), d, n);
        float3 b = cross(d, n);
        float3 off = float3(q.x + 0.050, 0.0, q.z);
        q = float3(-0.050, 0.400, 0.0) + mid + n * off.x + b * off.z;
        nrm = n * nrm.x - d * nrm.y + b * nrm.z;
    } else if (part > 1.5 && part < 2.5) {
        q.z += tg.w * (0.30 + 0.70 * amp) * 0.030 * sin(beat - 11.0 * across);
    } else if (part > 4.5 && part < 5.5) {
        float ph = beat * 1.0 + 4.0 * across + (q.z > 0.0 ? 0.0 : 2.1);
        q += float3(0.35 * sin(ph + 1.0), 0.0, sign(q.z) * 0.6 * sin(ph)) * tg.w * (0.30 + 0.70 * amp) * 0.022;
    }
    return q;
}

// The fish as the sun sees them, for their shadows.
vertex float4 sbFishShadowVertex(uint vid [[vertex_id]], uint which [[instance_id]], constant SbScene &S [[buffer(1)]],
                                 constant SbRockVertex *mesh [[buffer(2)]], constant SbRock *all [[buffer(3)]]) {
    constant SbRock &R = all[which];
    float3 at = float3(mesh[vid].pos);
    float turn;
    float4 tg = float4(mesh[vid].tangent);
    if (tg.z > 87.5) {                                          // (a sea horse: its tail as it is curled or wound)
        float3 unused = float3(0.0, 1.0, 0.0);
        at = sbHorseMove(at, unused, tg, tg.z - 88.0, 0.0, R.r0.w, fract(R.r1.w) * 2.0, fract(R.r2.w) / 0.99, floor(R.r2.w) / 1000.0, 0.0, 0.0);
    } else if (tg.z > 79.5) {                                   // (a crab: its legs as they step)
        at = sbCrabMove(at, tg, tg.z - 80.0, R.r0.w, R.r2.w, fract(R.r1.w) * 2.0, fmod(floor(R.r1.w), 10.0) / 9.0, 0.0, 0.0);
    } else at = sbFishArc(at, tg.x, R.r2.w, turn);              // (bent as it turns: sbFishVertex)
    float3 p = sbTurn(at * R.place.w, R) + R.place.xyz;
    float3 q = sbShoalPlace(p, S.sunDepth.xyz);
    return float4(q.x * 2.0 - 1.0, 1.0 - q.y * 2.0, q.z, 1.0);
}

// How a fish breathes: it opens its mouth to take water in, shuts it and lifts its gill covers to let the water out
// behind them, over and over; harder the harder it swims. For a kind of fish: how far back its jaw is hinged, how far
// the jaw drops (both in body lengths), how fast it breathes (radians a second), how far a gill cover lifts.
static float4 sbFishHead(float kind) {
    if (kind < 0.5) return float4(0.055, 0.020, 12.0, 0.009);              // a neon tetra
    if (kind > 8.5) return float4(0.140, 0.012, 4.2, 0.008);               // the barracuda: a long jaw
    if (kind > 1.5 && kind < 2.5) return float4(0.050, 0.018, 8.0, 0.011);  // a clownfish
    return float4(0.045, 0.014, 6.5, 0.010);                               // tangs, angelfish, the butterflyfish: a small mouth
}
// How far back the hind edge of the gill cover is, at this height round the body.
static float sbGillEdge(float kind, float h) {
    return kind < 0.5 ? 0.215 - 0.035 * h * h : (kind > 8.5 ? 0.262 - 0.014 * h * h : 0.235 - 0.050 * h * h);
}
// How much of a gill cover there is at this height: it ends below the back and under the throat; on a deep fish it
// is only the middle of the side.
static float sbGillSide(float kind, float h) {
    return kind > 0.5 && kind < 8.5 ? smoothstep(0.40, 0.15, h) * smoothstep(-0.70, -0.40, h) : smoothstep(0.55, 0.25, h) * smoothstep(-0.85, -0.55, h);
}

// The fish (Assets/make_fish.py, Sources/Fish.swift): neon tetras, each a body length across. A wave runs down the
// body from head to tail, small at the head and wide at the tail, in step with how fast it swims (r0.w: where in
// its beat; r1.w: its own number in thousands, and after the point half how hard it beats); and it bends into its
// turns (r2.w). mesh tangent: how far back from the nose, where round the body, which part, how freely it flutters.
vertex SbRockOut sbFishVertex(uint vid [[vertex_id]], uint which [[instance_id]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]],
                              constant SbRockVertex *mesh [[buffer(2)]], constant SbRock *all [[buffer(3)]]) {
    constant SbRock &R = all[which];
    SbRockVertex v = mesh[vid];
    float3 q = float3(v.pos), nrm = float3(v.normal);
    float4 tg = float4(v.tangent);
    // (a reef fish's part is 8 x its kind + the part: Assets/make_reef.py)
    float kind = floor(tg.z / 8.0 + 0.01);
    float s = tg.x, part = tg.z - 8.0 * kind, flex = tg.w;
    bool reef = kind > 0.5;
    float beat = R.r0.w, bend = R.r2.w, amp = fract(R.r1.w) * 2.0, seed = floor(R.r1.w) / 1000.0;
    float row = 0.0;
    if (reef) { seed = floor(R.r1.w / 10.0) / 100.0; row = fmod(floor(R.r1.w), 10.0) / 9.0; }
    bool crab = kind > 9.5 && kind < 10.5, horse = kind > 10.5;
    if (horse) {                                       // a sea horse (sbHorseMove): its tail and its fins, nothing of a fish's
        q = sbHorseMove(q, nrm, tg, part, float2(v.uv).y, beat, amp, fract(bend) / 0.99, floor(bend) / 1000.0, U.time, seed);
        amp = 0.0; bend = 0.0; flex = 0.0;
    }
    if (crab) {                                        // a crab walks and feeds (sbCrabMove): nothing of a fish's moves it
        q = sbCrabMove(q, tg, part, beat, bend, amp, row, U.time, seed);
        amp = 0.0; bend = 0.0; flex = 0.0;
    }
    if (kind > 7.5 && kind < 8.5) {                    // fishing tackle (Assets/make_tackle.py): nothing of a fish's moves it
        amp = 0.0; bend = 0.0;
        if (part > 2.5 && part < 3.5) {                // but the worm wriggles, its free end most
            q.z += 0.11 * s * sin(beat - 7.0 * s);
            q.y += 0.08 * s * sin(1.3 * beat - 5.0 * s + 1.0);
        }
    }
    // a reef fish is deep and stiff: only its hind part swings, and it swims with its breast fins (r0.w: where in their beat)
    float reach = reef ? 0.003 + 0.050 * pow(s, 2.6) : 0.008 + 0.100 * pow(s, 2.2);
    float wave = beat - (reef ? 4.6 : 6.3) * s;
    // Turning, the head leads: the body from three tenths of the way back curves round after it, till the tail's
    // heading is `bend` behind the head's.
    float back = max(s - 0.3, 0.0);
    float slope = (reef ? amp * (0.130 * pow(s, 1.6) * sin(wave) - 4.6 * reach * cos(wave))
                        : amp * (0.220 * pow(s, 1.2) * sin(wave) - 6.3 * reach * cos(wave)));
    q.z += amp * reach * sin(wave);
    if (part > 0.5 && part < 1.5) q.z += flex * amp * 0.022 * sin(wave - 1.3);            // the tail fin's edge trails behind its root
    if (reef && part > 1.5 && part < 3.5) q.z += flex * (0.25 + amp) * 0.010 * sin(wave - 0.9 + 9.0 * float(v.uv.y));      // a ripple down the back and anal fins
    if (part > 4.5 && part < 5.5) {
        if (!reef) {                                                                      // a tetra's breast fins scull all the time
            float scull = sin(U.time * 9.0 + seed * 40.0 + (q.z > 0.0 ? 0.0 : 1.9));
            q += float3(0.0, 0.25, sign(q.z)) * flex * 0.028 * scull;
        } else if (kind == 9.0) {
            // the barracuda swims with its body and tail: its breast fins only trim, held near its sides
            float ph = beat - 0.8 * flex;
            q += float3(0.0, 0.012 * sin(ph), sign(q.z) * (0.012 + 0.030 * row)) * flex;
        } else if (kind == 1.0 || kind == 3.0 || kind == 4.0) {
            // a tang flies with them: both together, up and down, the tips trailing the roots, opening from its sides as they come down
            float ph = beat - 1.1 * flex, wide = 0.020 + 0.085 * row;
            q += float3(0.0, sin(ph) * wide, sign(q.z) * (0.025 + 0.045 * row) * (0.6 - 0.4 * cos(ph))) * flex;
        } else {
            // the others row: forward close to the body, back spread wide; a clownfish one side then the other
            float ph = beat - 0.9 * flex + (kind == 2.0 && q.z < 0.0 ? 3.14159 : 0.0), wide = 0.020 + 0.060 * row;
            q += float3(sin(ph) * wide, 0.25 * sin(ph) * wide, sign(q.z) * (0.030 + 0.050 * row) * (0.55 + 0.45 * cos(ph))) * flex;
        }
    }
    // breathing (sbFishHead): the lower jaw drops about its hinge, then the gill covers lift as it shuts
    float mouth = 0.0, gill = 0.0;
    if (!(kind > 7.5 && kind < 8.5) && !crab && !horse) {
        float4 head = sbFishHead(kind);
        float breath = U.time * head.z * (0.85 + 0.30 * fract(seed * 13.7)) + seed * 40.0;
        float hard = 0.45 + 0.55 * clamp(amp * 0.7, 0.0, 1.0);
        mouth = hard * (0.5 + 0.5 * sin(breath));
        gill = hard * (0.5 + 0.5 * sin(breath - 2.2));
        float gape = head.y;
        // (the barracuda holds its jaws a little apart, and throws them wide as it strikes)
        if (kind > 8.5) { float strike = smoothstep(1.0, 1.6, amp); mouth = max(0.35 + 0.65 * mouth, strike); gape += 0.040 * strike; }
        if (part < 0.5) {
            float lower = tg.y < -0.01 ? 1.0 : (tg.y < 0.01 ? 0.5 : 0.0);
            if (s < head.x) q.y -= gape * mouth * lower * (1.0 - s / head.x);
            float u = s - sbGillEdge(kind, tg.y);
            float cover = u < 0.0005 ? smoothstep(-0.085, 0.0, u) : 0.0;
            q.z += sign(q.z) * head.w * gill * cover * sbGillSide(kind, tg.y);
        }
    }
    float m = -slope;                                  // the body's line here, turned from straight ahead by its beat
    nrm = normalize(float3(nrm.x - m * nrm.z, nrm.y, nrm.z + m * nrm.x));
    float turn;                                        // and by its turn (sbFishArc)
    q = sbFishArc(q, s, bend, turn);
    nrm = float3(nrm.x * cos(turn) + nrm.z * sin(turn), nrm.y, nrm.z * cos(turn) - nrm.x * sin(turn));
    float3 p = sbTurn(q * R.place.w, R) + R.place.xyz;
    SbRockOut o;
    o.pos = sbProject(p, U.aspect, S.extEye.w);
    o.world = p;
    o.normal = sbTurn(nrm, R);
    o.tangent = tg;
    o.uv = float2(v.uv);
    o.local = float3(v.pos);
    o.growth = float3(seed, amp, floor(clamp(mouth, 0.0, 1.0) * 99.0) + clamp(gill, 0.0, 1.0) * 0.99);
    return o;
}


// The reef fish (Assets/make_reef.py, Sources/Fish.swift), painted from the side: `q` is where on the fish, as it
// lies straight (x: 0.5 at the nose ... -0.5 at the tail's end; y up); `h` where round the body (-1 belly ... 1 back);
// `uv` on a fin: x from its foot to its edge, y from its first ray to its last.
static float3 sbReefPaint(int kind, float part, float2 q, float h, float2 uv, thread float &alpha, thread float &wet) {
    float sx = 0.5 - q.x, y = q.y;
    bool body = part < 0.5, tail = part > 0.5 && part < 1.5, back = part > 1.5 && part < 2.5, anal = part > 2.5 && part < 3.5;
    bool breast = part > 4.5 && part < 5.5, eye = part > 6.5, fin = !body && !eye;
    float across = abs(uv.y * 2.0 - 1.0);
    float rim = max(uv.x, smoothstep(0.84, 1.0, across));           // 1 at a fin's free edge
    float rays = 0.5 + 0.5 * sin(uv.y * (tail ? 150.0 : 110.0));
    float under = smoothstep(0.3, -0.9, h);                         // the belly, a little paler
    float3 black = float3(0.012, 0.012, 0.016), white = float3(0.90, 0.92, 0.90);
    float3 c, iris = float3(0.10, 0.09, 0.07);
    alpha = 1.0; wet = 0.55;
    if (kind == 1) {
        // blue tang: royal blue; black along the back from the eye to the tail and round an oval of blue behind the
        // breast fin (a painter's palette); the tail a yellow wedge between black edges
        float3 blue = mix(float3(0.015, 0.085, 0.80), float3(0.04, 0.20, 0.95), 0.6 * under), yellow = float3(0.98, 0.80, 0.03);
        c = blue;
        if (body) {
            float low = mix(mix(0.050, -0.014, smoothstep(0.185, 0.265, sx)), -0.034, smoothstep(0.52, 0.80, sx));
            float band = smoothstep(low - 0.005, low + 0.005, y) * smoothstep(0.128, 0.150, sx);
            float2 o = abs((float2(sx, y) - float2(0.375, 0.052)) / float2(0.130, 0.047));
            band *= smoothstep(0.82, 1.0, pow(pow(o.x, 2.6) + pow(o.y, 2.6), 1.0 / 2.6));
            c = mix(c, black, band);
            // the face: fine darker dots
            float2 g = float2(sx, y) * 150.0, gi = floor(g);
            float dot_ = step(0.60, fract(sin(dot(gi, float2(12.9898, 78.233))) * 43758.5453)) * smoothstep(0.42, 0.25, length(fract(g) - 0.5));
            c *= 1.0 - 0.35 * dot_ * (1.0 - smoothstep(0.09, 0.18, sx)) * smoothstep(0.02, 0.05, sx);
        } else if (tail) {
            c = mix(black, yellow, smoothstep(0.03, -0.03, across - (0.26 + 0.50 * uv.x)));
        } else if (breast) {
            c = mix(mix(blue, black, smoothstep(0.15, 0.45, uv.x)), yellow, smoothstep(0.50, 0.80, uv.x)); alpha = 0.9;
        } else {
            c = mix(blue, black, max(smoothstep(0.74, 0.84, rim), back ? smoothstep(0.30, 0.10, uv.x) : 0.0));
        }
        iris = float3(0.03, 0.05, 0.14);
    } else if (kind == 2) {
        // clownfish: orange; three white bands edged with black, the middle one bulging forward; every fin edged black
        float3 orange = mix(float3(1.0, 0.17, 0.0), float3(1.0, 0.30, 0.01), 0.7 * under);
        c = orange;
        if (body || back || anal || tail) {
            float d1 = abs(sx - (0.222 - 0.9 * y * y)) - 0.034;
            float d2 = max((0.462 - 0.058 * exp(-(y + 0.01) * (y + 0.01) / 0.0032)) - sx, sx - 0.548);
            float d3 = abs(sx - 0.768) - 0.024;
            float d = min(d1, min(d2, d3));
            c = mix(white, mix(black, c, smoothstep(0.011, 0.015, d)), smoothstep(-0.002, 0.002, d));
        }
        if (fin) c = mix(c, black, smoothstep(0.76, 0.86, rim));
        iris = float3(0.30, 0.10, 0.015);
    } else if (kind == 3) {
        // yellow tang: yellow all over, a white blade at the root of the tail, a paler line along the side
        float3 yellow = mix(float3(0.98, 0.76, 0.015), float3(1.0, 0.86, 0.08), 0.6 * under);
        c = yellow;
        if (body) {
            c = mix(c, float3(1.0, 0.93, 0.50), 0.40 * smoothstep(0.012, 0.0, abs(y - 0.012)) * smoothstep(0.20, 0.30, sx) * (1.0 - smoothstep(0.58, 0.74, sx)));
            c = mix(c, white, smoothstep(0.006, 0.003, abs(y)) * smoothstep(0.748, 0.760, sx) * (1.0 - smoothstep(0.795, 0.805, sx)));
        } else {
            c *= 0.80 + 0.20 * rays;
            alpha = breast ? 0.65 : mix(1.0, 0.86, smoothstep(0.3, 1.0, uv.x) * rays);
        }
        iris = float3(0.80, 0.50, 0.04);
    } else if (kind == 4) {
        // powder blue tang: powder blue; a black face, a white chest; the back fin and the root of the tail yellow;
        // anal and belly fins white; the tail white between black edges
        float3 blue = mix(float3(0.13, 0.40, 0.90), float3(0.30, 0.60, 0.98), 0.6 * under), yellow = float3(0.98, 0.82, 0.04);
        c = blue;
        if (body) {
            c = mix(c, black, smoothstep(0.008, -0.008, sx - 0.222 + 2.4 * y * y + 0.10 * min(y, 0.0)));
            c = mix(c, white, smoothstep(0.008, -0.008, y + 0.040 + 0.20 * sx) * smoothstep(0.30, 0.26, sx));
            c = mix(c, yellow, smoothstep(0.752, 0.772, sx));
        } else if (tail) {
            c = mix(float3(0.80, 0.88, 0.98), black, max(smoothstep(0.78, 0.86, across), smoothstep(0.82, 0.87, uv.x) * smoothstep(0.97, 0.94, uv.x)));
            c = mix(yellow, c, smoothstep(0.04, 0.14, uv.x));
        } else if (breast) {
            c = mix(yellow, white, 0.25); alpha = 0.55;
        } else {
            c = back ? yellow : white;
            c = mix(c, black, smoothstep(0.80, 0.84, rim) * smoothstep(0.93, 0.90, rim));
            c = mix(c, float3(0.75, 0.88, 1.0), smoothstep(0.90, 0.93, rim));
        }
        iris = float3(0.05, 0.05, 0.06);
    } else if (kind == 5) {
        // regal angelfish: orange; bars of blue-white edged with black, leaning back towards the top and on into the
        // back fin, whose hind part is deep blue; the anal fin lined with blue along its edge; a yellow tail
        float3 orange = mix(float3(1.0, 0.36, 0.0), float3(1.0, 0.50, 0.02), 0.6 * under), yellow = float3(0.98, 0.74, 0.02);
        float3 navy = float3(0.02, 0.04, 0.30), pale = float3(0.76, 0.86, 1.0);
        c = orange;
        if (body || back) {
            c = mix(yellow, orange, smoothstep(0.08, 0.24, sx));
            // (seven of them, from behind the head to before the tail's root; each bends back more the higher it is)
            float ph = (sx - 0.22 * y - 0.9 * max(y, 0.0) * max(y, 0.0) - 0.205) / 0.078, f = fract(ph);
            float in_ = step(0.0, ph) * step(ph, 6.6);
            float bar = smoothstep(0.03, 0.09, f) * smoothstep(0.42, 0.36, f);
            float edge = smoothstep(0.80, 0.86, f) + smoothstep(0.62, 0.56, f);
            c = mix(c, black, min(edge, 1.0) * in_);
            c = mix(c, pale, bar * in_);
            if (back) {
                float hind = smoothstep(0.63, 0.71, sx) * smoothstep(0.10, 0.30, uv.x);
                float2 g = float2(sx + 0.5 * floor(y * 95.0) / 95.0, y) * 95.0;
                c = mix(c, mix(navy, float3(0.10, 0.28, 0.85), smoothstep(0.30, 0.18, length(fract(g) - 0.5))), hind);
            }
        } else if (anal) {
            float f = fract(uv.x * 4.2 + 0.15);
            c = mix(yellow, float3(0.25, 0.45, 1.0), smoothstep(0.0, 0.08, f) * smoothstep(0.34, 0.26, f));
        } else if (tail) {
            c = yellow * (0.85 + 0.15 * rays);
        } else if (breast) {
            c = yellow; alpha = 0.6;
        }
        iris = float3(0.35, 0.16, 0.02);
    } else if (kind == 6) {
        // bicolor angelfish: the front half and the tail yellow, the hind half deep blue, a blue bar over the eye
        float3 yellow = mix(float3(0.98, 0.76, 0.02), float3(1.0, 0.86, 0.08), 0.6 * under);
        float3 navy = mix(float3(0.02, 0.04, 0.40), float3(0.04, 0.10, 0.62), 0.6 * under);
        c = yellow;
        if (body || back || anal) {
            c = mix(c, navy, smoothstep(-0.012, 0.012, sx - 0.405 - 0.12 * y));
            if (body) c = mix(c, navy, smoothstep(0.034, 0.024, abs(sx - 0.108 - 0.25 * (y - 0.08))) * smoothstep(0.072, 0.084, y));
            if (!body) c *= 0.88 + 0.12 * rays;
        } else if (breast) {
            alpha = 0.7;
        }
        iris = float3(0.06, 0.06, 0.12);
    } else if (kind == 9) {
        // great barracuda: silver, blue-grey along the back; dark bars leaning forward down the upper flank, a few black
        // blotches low on the hind flank; dark fins, the tail's tips pale
        float3 silver = mix(float3(0.50, 0.56, 0.60), float3(0.88, 0.90, 0.90), under), dark = float3(0.06, 0.09, 0.11);
        c = silver;
        if (body) {
            c = mix(c, float3(0.13, 0.21, 0.25), smoothstep(0.05, 0.85, h));
            float bar = 1.0 - smoothstep(0.10, 0.22, abs(fract((sx + 0.55 * abs(y - 0.004)) * 21.0) - 0.5));
            c = mix(c, dark, 0.55 * bar * smoothstep(-0.014, 0.004, y) * smoothstep(0.24, 0.30, sx) * (1.0 - smoothstep(0.80, 0.86, sx)));
            float cell = floor(sx * 9.0), r1 = fract(sin(cell * 12.9898) * 43758.5453), r2 = fract(sin(cell * 78.233) * 24634.6345);
            float2 at = float2((cell + 0.3 + 0.4 * r2) / 9.0, -0.022 - 0.022 * r1);
            float blot = step(0.45, r1) * smoothstep(0.44, 0.50, sx) * smoothstep(1.0, 0.6, length((float2(sx, y) - at) / float2(0.017, 0.010)));
            c = mix(c, black, 0.85 * blot);
            c *= 1.0 - 0.28 * (1.0 - smoothstep(0.0, 0.005, abs(sx - 0.262 + 4.0 * y * y)));                                  // the gill cover's edge
            c = mix(c, black, 0.75 * (1.0 - smoothstep(0.0010, 0.0022, abs(y + 0.011 + 0.035 * sx))) * (1.0 - smoothstep(0.13, 0.15, sx)));      // the mouth: a long line back under the eye
        } else if (tail) {
            c = mix(dark, float3(0.72, 0.76, 0.74), smoothstep(0.78, 0.98, uv.x) * smoothstep(0.55, 0.90, across));
        } else if (breast) {
            c = mix(silver, dark, 0.45); alpha = 0.75;
        } else {
            c = mix(dark, float3(0.66, 0.70, 0.68), 0.7 * smoothstep(0.82, 1.0, uv.x));
        }
        iris = float3(0.70, 0.66, 0.40);
    } else if (kind == 10) {
        // a crab (Assets/make_crab.py; uv on its shell: where on it, seen from above): a red-brown shell with pale
        // spots, paler underneath and round its rim; banded legs with dark feet; the claws' fingers pale, their tips dark
        float3 shell = float3(0.50, 0.11, 0.045), pale = float3(0.86, 0.66, 0.46), dark = float3(0.10, 0.035, 0.03);
        if (part < 0.5) {
            float2 g = float2(uv.x + 0.37 * uv.y, uv.y - 0.37 * uv.x) * 10.0, cell = floor(g);
            float chance = fract(sin(dot(cell, float2(12.9898, 78.233))) * 43758.5453), other = fract(chance * 37.7), third = fract(chance * 91.3);
            float wide = 0.10 + 0.20 * third;
            float spot = smoothstep(wide, 0.5 * wide, length(fract(g) - 0.5 - 0.5 * (float2(chance, other) - 0.5))) * step(0.55, chance);
            c = mix(shell, pale, 0.60 * spot * smoothstep(0.0, 0.4, h));
            c = mix(c, shell * 0.55, 0.5 * smoothstep(0.10, 0.30, -uv.x) * smoothstep(0.0, 0.4, h));      // darker behind
            c = mix(c, pale, 0.45 * smoothstep(0.35, 0.0, abs(h)) + 0.75 * smoothstep(-0.1, -0.6, h));
        } else if (part < 1.5) {
            c = mix(shell * 1.25, pale, 0.55 * smoothstep(0.6, 0.9, 0.5 + 0.5 * sin(uv.x * 30.0)));
            c = mix(c, dark, smoothstep(0.88, 0.97, uv.x));
        } else if (part < 2.5) {
            c = mix(shell * 1.35, pale * 1.05, smoothstep(0.74, 0.86, uv.x));
            c = mix(c, dark, smoothstep(0.955, 0.99, uv.x));
        } else if (part < 3.5) { c = shell * 0.8; }
        else { c = float3(0.006); wet = 2.4; return c; }
        wet = 1.1;
        return c;
    } else if (kind == 11) {
        // a sea horse (Assets/make_seahorse.py; uv on its body: how far along it from the tail's tip to the snout's, and
        // where round it; h: how far its bony rings and ridges stand out). Hot pink, paler between the rings, the
        // rings and ridges red, the back's thorns orange; the belly's keel pale blue; the neck's crest yellow to green;
        // the head orange-red, the snout green at its root, yellow, orange at the mouth; the tail banded green, yellow
        // and orange to its tip; dark red spots all over. Its eye a black pupil in a ring of gold.
        if (part > 6.5) {
            float r = uv.x;
            c = r < 0.38 ? float3(0.004) : mix(float3(1.0, 0.70, 0.08), float3(0.42, 0.03, 0.02), smoothstep(0.52, 0.86, r));
            wet = 2.4;
            return c;
        }
        if (part > 0.5) {
            float ray = 0.5 + 0.5 * sin(uv.y * (part < 2.5 ? 165.0 : 75.0));
            c = mix(float3(0.42, 0.04, 0.20), float3(0.98, 0.36, 0.46), 0.65 * ray);
            alpha = mix(0.34, 0.74, smoothstep(0.4, 0.9, ray)) * (1.0 - 0.35 * uv.x);
            wet = 0.4;
            return c;
        }
        float a = uv.x, round = uv.y, top = 0.5 - 0.5 * cos(6.28318 * round);         // top: 0 on the belly's keel ... 1 along the back
        float3 pink = float3(0.95, 0.13, 0.33), pale = float3(1.0, 0.66, 0.76), red = float3(0.78, 0.025, 0.03), orange = float3(1.0, 0.34, 0.03);
        float3 yellow = float3(1.0, 0.80, 0.10), green = float3(0.36, 0.84, 0.12), sky = float3(0.45, 0.90, 1.0), teal = float3(0.10, 0.56, 0.48);
        float tailward = 1.0 - smoothstep(0.26, 0.42, a), head = smoothstep(0.765, 0.80, a), snout = smoothstep(0.885, 0.91, a);
        float3 tailc = mix(mix(float3(0.40, 0.08, 0.04), green * 0.85, smoothstep(0.015, 0.10, a)), mix(yellow, orange, smoothstep(0.17, 0.27, a)), smoothstep(0.09, 0.17, a));
        tailc = mix(tailc, tailc * 0.62 + 0.38 * sky, 0.5 + 0.5 * sin(a * 250.0));                   // banded
        c = mix(pink, tailc, tailward);
        float neck = smoothstep(0.60, 0.70, a) * (1.0 - smoothstep(0.79, 0.84, a));
        c = mix(c, mix(yellow, green, smoothstep(0.45, 0.95, top)), neck * smoothstep(0.30, 0.75, top));
        float3 headc = mix(float3(0.96, 0.17, 0.03), orange, 0.6 * top);
        headc = mix(headc, mix(mix(teal, green, smoothstep(0.90, 0.925, a)), mix(yellow, orange, smoothstep(0.965, 1.0, a)), smoothstep(0.92, 0.955, a)), snout);
        c = mix(c, headc, head);
        float keel = smoothstep(0.22, 0.0, top) * smoothstep(0.16, 0.30, a) * (1.0 - smoothstep(0.60, 0.72, a));
        c = mix(c, sky, 0.70 * keel);
        float flank = smoothstep(0.12, 0.40, top) * (1.0 - smoothstep(0.78, 0.96, top));
        c = mix(c, pale, 0.28 * (1.0 - smoothstep(0.0, 0.32, h)) * flank * (1.0 - head) * (1.0 - 0.5 * tailward));
        c = mix(c, mix(red, orange, 0.55 * top * (1.0 - tailward)), 0.78 * smoothstep(0.28, 0.72, h) * (1.0 - snout));
        c = mix(c, float3(0.96, 0.11, 0.02), 0.6 * smoothstep(0.82, 1.0, top) * (1.0 - neck) * (1.0 - head) * (1.0 - tailward));
        float2 g = float2(a * 95.0, round * 22.0), cell = floor(g);
        float chance = fract(sin(dot(cell, float2(12.9898, 78.233))) * 43758.5453), other = fract(chance * 37.7);
        float spot = smoothstep(0.30, 0.12, length(fract(g) - 0.5 - 0.4 * (float2(chance, other) - 0.5))) * step(0.60, chance);
        c = mix(c, float3(0.33, 0.01, 0.02), 0.8 * spot * (1.0 - snout) * (1.0 - 0.7 * tailward));
        if (a > 0.999) c = float3(0.05, 0.01, 0.01);                                                 // the mouth
        wet = 0.9;
        return c;
    } else if (kind == 8) {
        // fishing tackle: a bobber red above and white below; the line; a steel hook; a worm; a lead shot
        if (part > 5.5) { c = mix(white, float3(0.85, 0.04, 0.03), smoothstep(0.02, 0.06, y)); wet = 1.6; }
        else if (part < 1.5) { c = float3(0.92, 0.95, 0.95); alpha = 0.85; wet = 2.0; }
        else if (part < 2.5) { c = float3(0.16, 0.16, 0.18); wet = 3.0; }
        else if (part < 3.5) {
            c = mix(float3(0.52, 0.20, 0.17), float3(0.74, 0.44, 0.36), smoothstep(0.07, 0.03, abs(uv.x - 0.30)));
            c *= 0.82 + 0.18 * sin(uv.x * 190.0);
            wet = 1.6;
        } else { c = float3(0.20, 0.21, 0.23); wet = 1.0; }
        return c;
    } else {
        // raccoon butterflyfish: yellow, browner on the back, with slanting stripes; a black mask over the eye, a white
        // band behind it, a black band rising from that to the back fin, a black spot at the root of the tail
        float3 yellow = mix(float3(0.96, 0.66, 0.03), float3(0.99, 0.80, 0.06), 0.7 * under);
        c = yellow;
        if (body) {
            c = mix(c, float3(0.40, 0.27, 0.05), 0.65 * smoothstep(0.00, 0.20, y) * smoothstep(0.24, 0.40, sx) * (1.0 - smoothstep(0.66, 0.76, sx)));
            c *= 1.0 - 0.28 * smoothstep(0.55, 0.9, 0.5 + 0.5 * sin((y - 0.40 * sx) * 270.0)) * smoothstep(0.26, 0.32, sx);
            float2 at = float2(sx, y), a = float2(0.232, 0.030), ab = float2(0.092, 0.165);
            float t = clamp(dot(at - a, ab) / dot(ab, ab), 0.0, 1.0);
            c = mix(c, black, smoothstep(0.008, -0.008, length(at - a - ab * t) - mix(0.016, 0.046, t)));
            float mask = 0.114 + 1.2 * y * y;
            c = mix(c, white, smoothstep(mask, mask + 0.012, sx) * smoothstep(0.212, 0.196, sx - 0.5 * max(y, 0.0)) * smoothstep(-0.060, -0.020, y));
            c = mix(c, black, smoothstep(0.042, 0.034, abs(sx - mask)) * smoothstep(-0.105, -0.075, y));
            c = mix(c, black, smoothstep(1.0, 0.8, length((float2(sx, y) - float2(0.778, 0.004)) / float2(0.026, 0.034))));
        } else if (breast) {
            alpha = 0.6;
        } else if (tail) {
            c = mix(c, black, smoothstep(0.66, 0.72, uv.x) * smoothstep(0.84, 0.78, uv.x));
            c = mix(c, float3(0.85, 0.88, 0.85), smoothstep(0.84, 0.90, uv.x));
        } else {
            c = mix(c, black, smoothstep(0.76, 0.80, rim) * smoothstep(0.90, 0.86, rim));
            c *= 0.88 + 0.12 * rays;
        }
        iris = float3(0.04, 0.04, 0.04);
    }
    if (body) {
        // scales, in rows each half a scale on from the last, each a little dark at its hind edge; a tang's are too
        // small to see (its skin is like velvet). Where they are too small on the screen they are left smooth.
        float fine = kind == 2 ? 120.0 : (kind == 9 ? 150.0 : 90.0), deep = kind == 1 || kind == 3 || kind == 4 ? 0.0 : (kind == 2 ? 0.5 : 1.0);
        float row = floor(y * fine);
        float2 cell = float2(sx * fine + 0.5 * row, y * fine), in_ = fract(cell) - 0.5;
        float glint = fract(sin(dot(floor(cell), float2(12.9898, 78.233))) * 43758.5453);
        float small = smoothstep(0.20, 0.70, fwidth(cell.x));
        float hind = smoothstep(0.26, 0.52, length(float2(in_.x - 0.16, in_.y * 0.9)));
        c *= mix((1.0 - 0.20 * hind) * (0.90 + 0.20 * glint), 1.0, max(small, 1.0 - deep));
        c *= mix(0.84, 1.0, smoothstep(-1.0, -0.3, h)) * mix(1.0, 0.88, smoothstep(0.5, 1.0, h));       // darker along the back, and under the belly
    }
    if (eye) {
        // a black pupil, the ring round it its kind's colour, dark at the rim, and wet
        float r = uv.x;
        c = r < 0.52 ? float3(0.004) : iris * (1.0 - 0.75 * smoothstep(0.78, 1.0, r)) * smoothstep(0.52, 0.58, r) + float3(0.5, 0.42, 0.2) * smoothstep(0.06, 0.0, abs(r - 0.60)) * 0.5;
        wet = 2.4;
    } else if (fin && kind != 3) {
        c *= 0.90 + 0.10 * rays;
    }
    return c;
}

// A neon tetra: an olive back you can half see through, a stripe of blue-green from the eye to the little fin before
// the tail that returns light like a mirror and changes colour with the angle, a silver belly, red from the middle
// of the body to the tail's root, and fins like glass. By night the stripe glows of itself, blue-green, a line of
// light along each fish in the dark (like the corals that glow), and the red faintly with it.
fragment float4 sbFishFragment(SbRockOut in [[stage_in]],
                               texture2d<float> caustic [[texture(2)]], texture2d<float> shafts [[texture(3)]], depth2d<float> shadows [[texture(4)]], depth2d<float> shoal [[texture(12)]],
                               texture2d<float> breakers [[texture(11)]],
                               constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 p = in.world;
    float t = length(p - from);
    float3 d = (p - from) / t;
    float3 sunDir = S.sunDepth.xyz;
    if (in.world.y > S.sunDepth.w) discard_fragment();          // (out of the water: a hooked fish, the top of a bobber)
    float kind = floor(in.tangent.z / 8.0 + 0.01);
    float s = in.tangent.x, h = in.tangent.y, part = in.tangent.z - 8.0 * kind;
    float seed = in.growth.x;
    float3 n = normalize(in.normal);
    float3 q = in.local;
    bool eye = part > 6.5, fin = part > 0.5 && !eye;
    if (fin && dot(n, d) > 0.0) n = -n;
    float alpha = 1.0, stripe = 0.0, red = 0.0, mirror = 0.0, wet = 0.25;
    float3 albedo;
    if (kind > 0.5) {
        albedo = sbReefPaint(int(kind), part, q.xy, h, in.uv, alpha, wet);
        // (each sea horse in colours of its own: the first as it was painted, the others turned a little way round the colour wheel, either way)
        if (kind > 10.5 && !eye && seed > 0.005) albedo = max(sbSpin(albedo, float3(0.57735) * 0.9 * (fract(seed * 7.3) - 0.5)), float3(0.0));
        mirror = eye ? (in.uv.x < 0.5 ? 0.0 : 0.4) : (kind > 8.5 && part < 0.5 ? 0.06 + 0.28 * smoothstep(0.6, -0.2, h) : 0.06);      // (the barracuda's flank: silver)
    } else if (eye) {
        // an eye of the finer model, standing out of the head: a black pupil, a silver ring that is blue-green above,
        // dark round its rim, and wet
        float r = in.uv.x, above = (q.y - 0.013) / 0.036;
        float spokes = 0.88 + 0.12 * sin(atan2(q.y - 0.013, q.x - 0.405) * 46.0 + seed * 20.0);
        float3 iris = mix(float3(0.84, 0.84, 0.76), float3(0.06, 0.66, 0.84), smoothstep(-0.05, 0.75, above)) * spokes;
        albedo = r < 0.50 ? float3(0.004) : iris * (1.0 - 0.80 * smoothstep(0.80, 1.0, r)) * smoothstep(0.50, 0.56, r);
        mirror = r < 0.50 ? 0.0 : 0.6; wet = 2.4;
    } else if (!fin) {
        float hc = mix(0.47, 0.30, smoothstep(0.06, 0.72, s)), w = mix(0.27, 0.11, smoothstep(0.10, 0.74, s));
        stripe = (1.0 - smoothstep(w * 0.62, w, abs(h - hc))) * smoothstep(0.045, 0.085, s) * (1.0 - smoothstep(0.655, 0.745, s));
        float back = smoothstep(hc + w * 0.8, hc + w * 1.35, h);
        float3 silver = mix(float3(0.74, 0.77, 0.80), float3(0.52, 0.57, 0.58), smoothstep(-0.3, 0.5, h));
        float3 olive = mix(float3(0.33, 0.31, 0.19), float3(0.15, 0.15, 0.09), smoothstep(0.70, 1.0, h));
        albedo = mix(silver, olive, back);
        mirror = 1.0 - back;
        red = smoothstep(0.40, 0.50, s - 0.05 * h + 0.02 * (fract(seed * 7.3) - 0.5))
            * (1.0 - smoothstep(hc - w * 1.10, hc - w * 0.75, h)) * smoothstep(-1.0, -0.78, h + 0.6 * smoothstep(0.58, 0.76, s));
        albedo = mix(albedo, float3(0.80, 0.03, 0.03), red);
        mirror *= 1.0 - 0.95 * red;
        // the scales: a faint net of them, each catching the light a little differently
        // (rows of them along the flank, each row half a scale on from the last; each a little dark at its hind edge.
        // Too small to make out, they are left smooth.)
        float row = h * 6.5 + 6.5, lane = floor(row);
        float2 cell = float2(s * 58.0 + 0.5 * lane, row);
        float2 scale = floor(cell), in_ = fract(cell) - 0.5;
        float glint = fract(sin(dot(scale, float2(12.9898, 78.233)) + seed * 40.0) * 43758.5453);
        float small = smoothstep(0.25, 0.9, fwidth(cell.x));
        float rim = smoothstep(0.30, 0.52, length(float2(in_.x + 0.18, in_.y * 0.9)));
        albedo *= mix((1.0 - 0.16 * rim) * (0.88 + 0.24 * glint), 1.0, small);
        // the belly and flank shine like mother of pearl: faint rose, green and blue, by scale and by angle
        float turnTo = dot(n, -d);
        float3 pearl = 0.5 + 0.5 * cos(6.2832 * (float3(0.0, 0.33, 0.67) + glint * 0.6 + turnTo * 1.3 + s * 2.0));
        albedo = mix(albedo, albedo * (0.80 + 0.40 * pearl), (1.0 - back) * 0.45 * (1.0 - small * 0.6));
        albedo *= mix(0.80, 1.0, smoothstep(-1.0, -0.2, h));                                          // under the belly, in its own shade
        albedo *= 1.0 - 0.20 * (1.0 - smoothstep(0.0, 0.010, abs(s - 0.215 + 0.035 * h * h))) * (1.0 - back) * smoothstep(-0.9, -0.6, h);      // the gill cover's edge
        // the eye: large, a silver ring that is blue-green above where the stripe runs through it, a black pupil
        float2 e = (q.xy - float2(0.405, 0.013)) / 0.036;
        float de = length(e);
        if (de < 1.0 && abs(q.z) > 0.004) {
            float3 iris = mix(float3(0.82, 0.84, 0.80), float3(0.08, 0.72, 0.84), smoothstep(0.0, 0.7, e.y));
            albedo = de < 0.58 ? float3(0.006) : iris * (1.0 - 0.75 * smoothstep(0.80, 1.0, de));
            stripe = 0.0; red = 0.0; mirror = de < 0.58 ? 0.0 : 0.7; wet = 1.2;
        }
    } else {
        // fins: clear, with fine rays; the tail's root still red, and a touch of white on the first rays
        float rays = 0.5 + 0.5 * sin(in.uv.y * (part < 1.5 ? 120.0 : 70.0));
        albedo = float3(0.80, 0.86, 0.90);
        alpha = mix(0.30, 0.62, smoothstep(0.55, 0.95, rays)) * (1.0 - 0.30 * in.uv.x);
        if (part < 1.5) {
            float root = 1.0 - smoothstep(0.0, 0.30, in.uv.x + 0.25 * abs(in.uv.y * 2.0 - 1.0));
            albedo = mix(albedo, float3(0.88, 0.10, 0.06), root); alpha = mix(alpha, 0.9, root);
        }
        if (part > 5.5) alpha = 0.7;
        if ((part > 1.5 && part < 3.5) || (part > 3.5 && part < 4.5)) alpha = mix(alpha, 0.65, (1.0 - smoothstep(0.0, 0.22, in.uv.y)) * 0.6);
    }
    if (!fin && !eye && !(kind > 7.5 && kind < 8.5) && kind < 9.5) {
        // breathing (sbFishVertex): the dark of the open mouth between the jaws, and the red gills behind a lifted cover
        float4 head = sbFishHead(kind);
        float mouth = floor(in.growth.z) / 99.0, gill = fract(in.growth.z) / 0.99;
        float inside = max((1.0 - smoothstep(0.05, 0.10, abs(h))) * (1.0 - smoothstep(0.70 * head.x, head.x, s)), 1.0 - smoothstep(0.0004, 0.0010, s))
                     * smoothstep(0.08, 0.40, mouth);
        float u = s - sbGillEdge(kind, h);
        float slit = smoothstep(-0.0005, 0.0010, u) * (1.0 - smoothstep(0.0030, 0.0075, u)) * sbGillSide(kind, h) * smoothstep(0.10, 0.70, gill);
        albedo = mix(albedo, float3(0.30, 0.035, 0.045), 0.80 * slit);
        albedo = mix(albedo, float3(0.09, 0.02, 0.025), inside);
        float plain = 1.0 - max(inside, slit);
        mirror *= plain; stripe *= plain; red *= plain;
    }
    float2 cuv = (p.xz - sunDir.xz / sunDir.y * p.y) / sbL;
    float3 c = caustic.sample(tile, cuv).rgb;
    c *= 0.70 + 0.30 * caustic.sample(tile, cuv * 0.23 + 0.4, level(4.0)).g;
    float depth = max(S.sunDepth.w - p.y, 0.05);
    float3 sun = float3(1.0, 0.97, 0.90) * 2.5 * sbSun(S) * exp(-S.extEye.xyz * depth / sunDir.y);
    float3 sky = float3(0.10, 0.30, 0.36) * sbAmbient(S) * exp(-S.extEye.xyz * depth * 0.5) * (0.45 + 0.55 * (n.y * 0.5 + 0.5));
    // as a diver's lamp shows them (see the rocks' crust)
    float3 white = float3(dot(sun, float3(0.25, 0.55, 0.20)));
    sun = mix(sun, white * float3(1.25, 0.95, 0.82), 0.85);
    sky = mix(sky, float3(dot(sky, float3(0.25, 0.55, 0.20))) * float3(1.20, 1.0, 0.86), 0.80);
    float lit = mix(sbSunlit(p + float3(0.0, 0.03, 0.0), sunDir, shadows), 1.0, 0.55);
    lit *= sbShoalLit(p, sunDir, shoal);
    float facing = clamp((dot(n, sunDir) + 0.35) / 1.35, 0.0, 1.0);
    float3 col = albedo * 0.55 * (sun * facing * c * lit + sky);
    // silver skin is a mirror of little plates: it flashes where it throws the sun at the eye, and shows the bright water above
    float flash = pow(max(dot(reflect(d, n), sunDir), 0.0), 10.0);
    col += mirror * (0.55 * flash * sun * c * lit + 0.20 * sky * (0.5 + 0.5 * n.y));
    col += wet * 0.25 * pow(max(dot(reflect(d, n), sunDir), 0.0), 40.0) * sun * c * lit;
    // the stripe: blue seen from the side, greener the more squarely it is looked at or lit
    float square = clamp(dot(n, -d), 0.0, 1.0);
    float2 plate = floor(float2(s * 90.0, h * 9.0));
    float spark = fract(sin(dot(plate, float2(41.3, 17.7)) + seed * 23.0) * 9631.7);
    float3 neon = mix(float3(0.02, 0.12, 1.00), float3(0.00, 0.58, 0.95), clamp(0.70 * square * square + 0.20 * facing + 0.35 * (spark - 0.5), 0.0, 1.0));
    col *= 0.62 + 0.38 * square;                       // round: darker where its side turns away
    col = mix(col, neon * (sun * c * lit * (0.40 + 0.60 * facing) + sky * 2.4) * (0.75 + 0.70 * spark * spark), stripe);
    col += red * float3(0.70, 0.02, 0.01) * (0.20 * sun * c * lit * facing + 0.45 * sky);
    // by night, of itself: the stripe brightest seen square on, each plate a little different; the red a dim ember
    if (S.night.x > 0.01) {
        float3 own = mix(float3(0.00, 0.30, 1.00), float3(0.00, 0.78, 0.95), 0.25 + 0.60 * square) * (0.70 + 0.60 * spark);
        col += S.night.x * (0.16 * own * stripe * (0.55 + 0.45 * square) + 0.035 * red * float3(1.0, 0.06, 0.03));
        // and the worm on a hook: a glow-worm's yellow-green, in rings along it, a slow pulse running to its free end
        if (kind > 7.5 && kind < 8.5 && part > 2.5 && part < 3.5) {
            float rings = 0.55 + 0.45 * sin(in.uv.x * 190.0), pulse = 0.72 + 0.28 * sin(U.time * 2.1 - in.uv.x * 5.0 + seed * 40.0);
            col += S.night.x * 0.42 * float3(0.42, 1.00, 0.12) * rings * pulse * (0.60 + 0.40 * square);
        }
    }
    if (kind > 10.5 && !eye) {
        // A sea horse is as bright as it was painted (the user's picture: colours that glow on black). So besides the
        // light that falls on it, it shows its colours of itself, stronger than they are, as bright as the water round
        // it is lit (a little by night too); and what the water between it and the eye would take of them, the red
        // first, is mostly put back.
        float3 vivid = max(mix(float3(dot(albedo, float3(0.30, 0.50, 0.20))), albedo, 1.55), float3(0.0));
        float level = 0.20 * dot(sun, float3(0.25, 0.55, 0.20)) + 1.1 * dot(sky, float3(0.25, 0.55, 0.20)) + 0.05 * S.night.x;
        col = (0.55 * col + vivid * level * (fin ? 0.55 : 1.0)) * exp(S.extEye.xyz * min(t, 7.0) * 0.75);
    }
    float2 screen = in.pos.xy / float2(U.heightPx * U.aspect, U.heightPx);
    float4 o = sbFinish(col, d, t, screen, shafts, breakers, S);
    return float4(o.rgb * alpha, alpha);
}

// Behind the floor: the underside of the surface above the horizon, open water below it.
fragment float4 sbSky(BlitOut in [[stage_in]], texture2d<float> shafts [[texture(3)]], texture2d<float> foamPic [[texture(6)]],
                      texture2d<float> rings [[texture(8)]], texture2d_array<float> plumes [[texture(9)]],
                      constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 d = sbRay(in.uv, U.aspect);
    float3 glow = sbGlow(d, S), col = glow;
    float dist = 60.0;
    if (d.y > 0.0005) {
        // a mirror at this angle, a window to the sky only steeply overhead
        float ts = (S.sunDepth.w - from.y) / d.y;
        // in wind the surface is no longer flat: it rises and falls overhead as the swell rolls through
        float wind = (S.weather.y - 1.0) / 1.6;
        float3 swell = float3(0.0);
        if (sbWindy && wind > 0.01) {
            // closing in on where the ray meets it; a low swell is met at the first try
            if (!sbRough) {
                swell = sbSwell((from + d * ts).xz, U.time, S.swell, false);
            } else {
                for (int i = 0; i < 2; i++) ts = max((S.sunDepth.w + sbSwellHeight((from + d * ts).xz, U.time, S.swell) - from.y) / d.y, 0.05);
                swell = sbSwell((from + d * ts).xz, U.time, S.swell, true);
            }
            ts = max((S.sunDepth.w + swell.x - from.y) / d.y, 0.05);
        }
        dist = min(ts, 60.0);
        float3 ps = from + d * ts;
        float2 g = sbSlope(ps.xz, U.time, S.look.x) * 1.6 + swell.yz;
        // the rain is drawn at three sizes, each for its own distance, so a drop shows as a drop near and far
        constexpr sampler tiled(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(16));
        float3 rainAt = sbRainy && S.weather.x > 0.001 ? float3(smoothstep(16.0, 7.0, ts), smoothstep(5.0, 11.0, ts) * smoothstep(42.0, 20.0, ts), smoothstep(16.0, 30.0, ts) * smoothstep(110.0, 60.0, ts)) : float3(0.0);
        const float3 rainSize = float3(1.0, 3.2, 9.0);
        if (sbRainy) for (int o = 0; o < 3; o++) { if (rainAt[o] > 0.0) g += rings.sample(tiled, ps.xz / (6.4 * rainSize[o]) + 0.37 * rainSize[o]).xy * 3.0 * rainAt[o]; }
        float3 n = normalize(float3(g.x, -1.0, g.y));
        float cosi = max(dot(d, -n), 0.0);
        float3 r = reflect(d, n);
        float3 mirror = sbGlow(r, S) * 1.25 + float3(0.050, 0.085, 0.070) * sbAmbient(S) * smoothstep(0.0, 0.5, -r.y);
        float3 window = float3(0.75, 1.0, 1.05) * 2.2 * sbAmbient(S);
        // the moon through the window: its disc broken up and thrown about by the waves
        float moon = S.night.z > 0.0 ? dot(normalize(d + 0.55 * float3(g.x, 0.0, g.y)), S.sunDepth.xyz) : 0.0;
        if (S.night.z > 0.0) window += S.night.z * float3(0.80, 0.90, 1.0) * (1.6 * smoothstep(0.9975, 0.9993, moon) + 0.10 * pow(max(moon, 0.0), 60.0));
        col = mix(mirror, window, smoothstep(0.64, 0.74, cosi));
        if (sbRainy && S.weather.x > 0.001) {
            // the drops' bubbles, hanging just under the surface: silver against the water
            constexpr sampler plain(filter::linear, address::repeat);
            float air = 0.0;
            for (int o = 0; o < 3; o++) {
                if (rainAt[o] <= 0.0) continue;
                float here = 0.0;
                for (int k = 0; k < 8; k++) {
                    float deep = (0.015 + 0.034 * float(k)) * rainSize[o];
                    float far = 3.0 * (1.0 - plumes.sample(plain, (ps.xz - d.xz * (deep / d.y)) / (6.4 * rainSize[o]) + 0.37 * rainSize[o], k, level(0.0)).r);
                    here = max(here, 1.0 - smoothstep(0.55, 1.0, far));
                }
                air = max(air, here * rainAt[o]);
            }
            col = mix(col, float3(0.80, 0.95, 1.0) * (2.0 * sbAmbient(S) + 0.4 * sbSun(S)), 0.85 * air);
        }
    }
    float3 through = exp(-S.extEye.xyz * dist);
    col = col * through + glow * (1.0 - through);
    if (sbFoamy && S.storm.y > 0.01) {               // the foam under the breakers, over everything behind it
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float4 f = foamPic.sample(smooth, in.uv);
        col = col * (1.0 - f.a) + f.rgb;
    }
    return sbTone(col, in.uv, shafts, S);
}

// The floor is a real surface: a fan of 320 x 256 squares spreading from under the eye to 48 m,
// finer near than far, so each is about as large on screen as the next.
struct SbTerrain { float4 pos [[position]]; float3 world; float2 slope; };

vertex SbTerrain sbTerrainVertex(uint vid [[vertex_id]], constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    const uint NX = 320u, NZ = 256u;
    uint cell = vid / 6u, c = vid % 6u;
    float2 corner = float2((c == 1u || c == 3u || c == 4u) ? 1.0 : 0.0, (c == 2u || c == 4u || c == 5u) ? 1.0 : 0.0);
    float fx = (float(cell % NX) + corner.x) / float(NX) * 2.0 - 1.0;
    float fz = (float(cell / NX) + corner.y) / float(NZ);
    float tanHalf = sbTan(U.aspect);
    float z = 0.10 * pow(480.0, fz);
    float x = fx * (z * U.aspect * tanHalf * 1.3 + 0.8);
    float3 p = float3(x, sbFloor(float2(x, z), S), z);
    SbTerrain o;
    o.pos = sbProject(p, U.aspect, S.extEye.w);
    o.world = p;
    o.slope = sbFloorSlope(float2(x, z), S);
    return o;
}

fragment SbKept sbTerrainFragment(SbTerrain in [[stage_in]], texture2d<float> sand [[texture(0)]], texture2d<float> sandNormal [[texture(1)]],
                                  depth2d<float> shadows [[texture(4)]],
                                  constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 from = float3(0.0, S.extEye.w, 0.0);
    float3 p = in.world;
    float t = length(p - from);
    float3 d = (p - from) / t;
    float3 sunDir = S.sunDepth.xyz;
    // the lie of the sand
    float fade = 1.0 / (1.0 + t * t * 0.12);
    float e = 0.004;
    float h0 = sbSand(p.xz, fade);
    float2 g = in.slope + float2(sbSand(p.xz + float2(e, 0.0), fade) - h0, sbSand(p.xz + float2(0.0, e), fade) - h0) / e;
    float2 uv = p.xz / 1.6;
    float3 nm = sandNormal.sample(tile, uv).xyz * 2.0 - 1.0;
    float3 n = normalize(float3(-g.x - nm.x * 0.9, 1.0, -g.y + nm.y * 0.9));
    // its colour: the photograph, paled towards coral sand, with slow patches so the tiles don't show
    float3 albedo = sand.sample(tile, uv).rgb;
    float patch = sand.sample(tile, uv * 0.137 + 0.31).g;
    float lum = dot(albedo, float3(0.3, 0.6, 0.1));
    albedo = mix(albedo, lum * float3(1.0, 0.94, 0.80), 0.40) * 2.0 * (0.75 + 1.3 * patch);
    albedo = min(albedo, float3(0.85));
    float depth = max(S.sunDepth.w - p.y, 0.05);
    float3 sun = float3(1.0, 0.97, 0.90) * 2.5 * sbSun(S) * exp(-S.extEye.xyz * depth / sunDir.y);
    float3 sky = float3(0.10, 0.30, 0.36) * sbAmbient(S) * exp(-S.extEye.xyz * depth * 0.5) * (0.6 + 0.4 * n.y);
    float lit = sbSunlit(p, sunDir, shadows);
    // a faint wet glitter of single grains in the sun
    float grain = fract(sin(dot(floor(p.xz * 2600.0), float2(12.9898, 78.233))) * 43758.5453);
    return sbKeep(albedo * sun * max(dot(n, sunDir), 0.0) * lit + sun * lit * 0.9 * step(0.9975, grain) * fade,
                  albedo * sky * (0.75 + 0.25 * lit), t, S);
}

// A screen-filling triangle as far away as anything can be: drawn only where the kept depth says there is scenery
// (sbScenery) or where nothing at all is in the way (sbSky).
vertex BlitOut sbFarVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    BlitOut o;
    o.pos = float4(p * 2.0 - 1.0, 1.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

// The kept scenery as it looks this moment: the caustics laid over what the sun lights (each colour bent a little
// differently), the sky's light added, then the water between and the way to the screen.
// The finished picture, its edges smoothed (after FXAA, by Timothy Lottes): where neighbouring pixels differ sharply,
// a blend along the edge that runs between them.
fragment float4 sbSmooth(BlitOut in [[stage_in]], texture2d<float> frame [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 px = 1.0 / float2(frame.get_width(), frame.get_height());
    float2 uv = in.pos.xy * px;
    const float3 L = float3(0.299, 0.587, 0.114);
    float3 m = frame.sample(s, uv).rgb;
    float nw = dot(frame.sample(s, uv + float2(-1.0, -1.0) * px).rgb, L), ne = dot(frame.sample(s, uv + float2(1.0, -1.0) * px).rgb, L);
    float sw = dot(frame.sample(s, uv + float2(-1.0, 1.0) * px).rgb, L), se = dot(frame.sample(s, uv + float2(1.0, 1.0) * px).rgb, L);
    float lm = dot(m, L);
    float lo = min(lm, min(min(nw, ne), min(sw, se))), hi = max(lm, max(max(nw, ne), max(sw, se)));
    if (hi - lo < max(0.04, hi * 0.14)) return float4(m, 1.0);
    float2 dir = float2(-((nw + ne) - (sw + se)), (nw + sw) - (ne + se));
    float less = max((nw + ne + sw + se) * 0.03125, 1.0 / 128.0);
    dir = clamp(dir / (min(abs(dir.x), abs(dir.y)) + less), -8.0, 8.0) * px;
    float3 a = 0.5 * (frame.sample(s, uv + dir * (1.0 / 3.0 - 0.5)).rgb + frame.sample(s, uv + dir * (2.0 / 3.0 - 0.5)).rgb);
    float3 b = a * 0.5 + 0.25 * (frame.sample(s, uv - dir * 0.5).rgb + frame.sample(s, uv + dir * 0.5).rgb);
    float lb = dot(b, L);
    return float4(lb < lo || lb > hi ? a : b, 1.0);
}

fragment float4 sbScenery(BlitOut in [[stage_in]], texture2d<float> direct [[texture(0)]], texture2d<float> ambient [[texture(1)]],
                          texture2d<float> caustic [[texture(2)]], texture2d<float> shafts [[texture(3)]], texture2d<float> breakers [[texture(11)]],
                          depth2d<float> shoal [[texture(12)]],
                          constant Uniforms &U [[buffer(0)]], constant SbScene &S [[buffer(1)]]) {
    constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    uint2 px = uint2(in.pos.xy);
    float4 a = direct.read(px), b = ambient.read(px);
    float dist = a.a + b.a;
    float3 d = sbRay(in.uv, U.aspect);
    float3 p = float3(0.0, S.extEye.w, 0.0) + d * dist;
    float3 sunDir = S.sunDepth.xyz;
    float2 cuv = (p.xz - sunDir.xz / sunDir.y * p.y) / sbL;
    // how much of the pattern one pixel takes in. Across an edge, where the neighbour is some other thing further
    // off, that cannot be read from the neighbours: there, as much as a surface facing the eye would take in.
    float2 gx = dfdx(cuv), gy = dfdy(cuv);
    if (max(abs(dfdx(dist)), abs(dfdy(dist))) > 0.06 * dist) {
        float one = dist * 2.0 * sbTan(U.aspect) / U.heightPx / sbL;
        gx = float2(one, 0.0); gy = float2(0.0, one);
    }
    float3 c = caustic.sample(tile, cuv, gradient2d(gx, gy)).rgb;
    c *= 0.70 + 0.30 * caustic.sample(tile, cuv * 0.23 + 0.4, level(4.0)).g;      // broad patches of brighter and dimmer water
    // (the kept sky's light is as without lightning: a stroke brightens it by as much as it brightens the sky)
    // (and the kept sun's light is as under a clear sky: the cloud takes its share here, and the stroke's is added in the same measure)
    float3 col = a.rgb * (S.cloud.x + S.storm.w * sbStroke / max(S.light.rgb, 0.002)) * c * sbShoalLit(p, sunDir, shoal) + b.rgb * (S.light.w / S.storm.z);
    // a roller passing overhead takes some of the light from what is under it
    if (sbFoamy && S.storm.y > 0.01) col *= 1.0 - 0.3 * min(sbReach(d.xz * dist, breakers) / 0.9, 1.0);
    col += sbGlow(d, S) * (1.0 - exp(-S.extEye.xyz * dist));
    return sbTone(col, in.uv, shafts, S);
}
"""

/// One sea floor: everything that differs from scene to scene. Saved as JSON under a name.
struct SeabedScene: Codable, Equatable {
    var seed: UInt64
    var terrain: [[Float]]        // eight swells: wave vector x, z (per metre), height (m), phase
    var sun: [Float]              // towards the sun, as seen under water
    var depth: Float              // of the water over the mean floor, metres
    var ext: [Float]              // what a metre of water takes from red, green, blue
    var eye: Float                // the eye's height over the sand under it
    var chop: Float               // the waves' height, 1 as designed
    var exposure: Float
    var green: Float, blue: Float // how green and how blue the water glows
    var relief: Float?            // how tall the floor's hills are, 1 as generated (the Terrain menu)
    var layout: Int?              // which rules its corals and plants were set out by (see layoutNow)
    /// The rules of today: a scene saved under older ones has its corals and plants set out anew when it is read.
    static let layoutNow = 7
    static var relaid = false     // a scene was read and set out anew: worth saving again, so it is not done at every start
    var corals: [[Float]]?        // each coral: x, z, size (m, centre to edge), turn, which coral, its colour, height over the sand, lean one way, the other
    var plants: [[Float]]?        // each plant, as a coral: x, z, size, turn, which plant, its own number, height over the sand, lean one way, the other
    var rocks: [[Float]]?         // each rock: x, z, size (m, centre to edge), turn, lean one way, lean the other, which rock, how deep it sits
    var hills: Float { relief ?? 1 }

    /// A new scene from a seed: the same seed always gives the same scene.
    static func generate(seed: UInt64) -> SeabedScene {
        var state = seed &* 0x9E3779B97F4A7C15 &+ 0xD1B54A32D192ED03
        func rnd() -> Float {                             // SplitMix64
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Float(z >> 40) / Float(1 << 24)
        }
        func between(_ a: Float, _ b: Float) -> Float { a + (b - a) * rnd() }
        let relief = between(0.85, 1.2)
        var terrain: [[Float]] = []
        for i in 0..<8 {
            let length = 14 * pow(0.62, Float(i)) * between(0.85, 1.15)       // 14 m hills down to half-metre hummocks
            let angle = between(0, 2 * .pi)
            let k = 2 * Float.pi / length
            terrain.append([k * cos(angle), k * sin(angle), relief * 0.024 * pow(length, 0.95) * between(0.6, 1.3), between(0, 2 * .pi)])
        }
        let zenith = between(0.22, 0.62), azimuth = between(0, 2 * .pi)
        let clarity = between(0.75, 1.30), g = between(0.80, 1.35), b = between(0.85, 1.15)
        var s = SeabedScene(seed: seed, terrain: terrain,
                            sun: [sin(zenith) * cos(azimuth), cos(zenith), sin(zenith) * sin(azimuth)],
                            depth: between(2.0, 3.2), ext: [0.48 * clarity, 0.135 * clarity * g, 0.095 * clarity * b],
                            eye: between(0.38, 0.60), chop: between(0.85, 1.20), exposure: 1.05,
                            green: pow(1 / g, 0.8), blue: pow(1 / b, 0.8))
        s.relief = seabedRelief
        s.rocks = SeabedScene.rocksWanted(seed: seed)
        s.layout = layoutNow
        s.corals = s.coralsWanted()
        s.plants = s.plantsWanted()
        return s
    }

    /// Rocks in a few groups, a large one with smaller ones about it, and some strays.
    static func scatterRocks(seed: UInt64, amount: Float) -> [[Float]] {
        var state = seed &* 0xA24BAED4963EE407 &+ 0x9FB21C651E98DF25
        func rnd() -> Float {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Float(z >> 40) / Float(1 << 24)
        }
        func between(_ a: Float, _ b: Float) -> Float { a + (b - a) * rnd() }
        func gauss() -> Float { (-2 * log(max(rnd(), 1e-6))).squareRoot() * cos(2 * .pi * rnd()) }
        var rocks: [[Float]] = []
        func add(_ x: Float, _ z: Float, _ size: Float) {
            guard rocks.count < Seabed.maxRocks, z > 1.3, z < 26, abs(x) < z * 1.1 + 1 else { return }
            let s = min(size, 0.30 * z)                                  // nothing huge right in front of the eye
            rocks.append([x, z, s, between(0, 2 * .pi), gauss() * 0.16, gauss() * 0.16, Float(Int(rnd() * 4) % 4), between(0.16, 0.36)])
        }
        // each step of the menu is several times the one before: Many is some 200 rocks, a Rock Field 700
        let amount = pow(amount, 1.3)
        let groups = Int((between(4, 6) * amount).rounded())
        for _ in 0..<groups {
            let z = 2.2 + 13 * pow(rnd(), 1.4), x = between(-1, 1) * (z * 0.75 + 0.5)
            let big = between(0.30, 0.85)
            add(x, z, big)
            for _ in 0..<Int(between(2, 7)) { add(x + gauss() * big * 1.6, z + gauss() * big * 1.6, big * between(0.15, 0.6)) }
        }
        for _ in 0..<Int((between(12, 18) * amount).rounded()) {
            let z = 1.6 + 16 * pow(rnd(), 1.3)
            add(between(-1, 1) * (z * 0.9 + 0.5), z, between(0.05, 0.22))
        }
        return rocks
    }
    /// How high each scanned rock stands, as a share of its size (see Assets/convert_rocks.py).
    static let rockHeights: [Float] = [1.43, 0.96, 0.55, 1.04]

    /// How high each scanned coral stands, as a share of its size (see Assets/convert_corals.py):
    /// staghorn, brain, cauliflower, lettuce, finger, maze. Then the soft animals (Assets/make_soft.py), which sway:
    /// anemone, bubble coral, toadstool leather coral, tree soft coral.
    static let coralHeights: [Float] = [1.61, 1.84, 1.33, 0.93, 1.63, 1.22, 0.89, 0.77, 0.93, 1.52]
    /// The first of the soft animals among the corals.
    static let softFrom = 6

    /// A rock's place in the world: where its foot is, its size, and the rows of its rotation.
    func rockFrame(_ r: [Float]) -> (place: SIMD3<Float>, size: Float, m0: SIMD3<Float>, m1: SIMD3<Float>, m2: SIMD3<Float>) {
        let (cy, sy) = (cos(r[3]), sin(r[3])), (cx, sx) = (cos(r[4]), sin(r[4])), (cz, sz) = (cos(r[5]), sin(r[5]))
        // lean about z, then about x, then turn about y
        let m0 = SIMD3<Float>(cy * cz + sy * sx * sz, -cy * sz + sy * sx * cz, sy * cx)
        let m1 = SIMD3<Float>(cx * sz, cx * cz, -sx)
        let m2 = SIMD3<Float>(-sy * cz + cy * sx * sz, sy * sz + cy * sx * cz, cy * cx)
        // the flat rock's scan spreads into a thin ragged fringe at its foot: that one sits deeper, the fringe under the sand
        let y = floor(r[0], r[1]) - (r[7] + (Int(r[6]) == 2 ? 0.16 : 0)) * r[2]
        return (SIMD3(r[0], y, r[1]), r[2], m0, m1, m2)
    }

    /// Where a rock's surface is, straight down from above (x, z): its height and which way it faces, or nil off the rock.
    /// Found on the rock's own triangles, so a coral stands on the stone and not in it or over it.
    func surface(of r: [Float], x: Float, z: Float) -> (y: Float, normal: SIMD3<Float>)? {
        let shapes = RockShapes.all
        let model = Int(r[6])
        guard model < shapes.count else { return nil }
        let f = rockFrame(r)
        let top = f.place.y + 3 * f.size
        // into the rock's own space: the rotation's rows are the world's axes seen from it
        func local(_ v: SIMD3<Float>) -> SIMD3<Float> { f.m0 * v.x + f.m1 * v.y + f.m2 * v.z }
        let o = local(SIMD3(x, top, z) - f.place) / f.size, d = local(SIMD3(0, -1, 0))
        let shape = shapes[model]
        var best: Float = .infinity
        var normal = SIMD3<Float>(0, 1, 0)
        for t in stride(from: 0, to: shape.indices.count, by: 3) {
            let a = shape.positions[Int(shape.indices[t])], b = shape.positions[Int(shape.indices[t + 1])], c = shape.positions[Int(shape.indices[t + 2])]
            let e1 = b - a, e2 = c - a
            let h = simd_cross(d, e2), det = simd_dot(e1, h)
            guard abs(det) > 1e-9 else { continue }
            let inv = 1 / det, s = o - a, u = simd_dot(s, h) * inv
            guard u >= 0, u <= 1 else { continue }
            let q = simd_cross(s, e1), v = simd_dot(d, q) * inv
            guard v >= 0, u + v <= 1 else { continue }
            let dist = simd_dot(e2, q) * inv
            guard dist > 0, dist < best, (o + d * dist).y > 0.07 else { continue }      // not the ragged skirt, which is not drawn
            best = dist
            normal = simd_normalize(simd_cross(e1, e2))
        }
        guard best.isFinite else { return nil }
        var n = SIMD3(simd_dot(f.m0, normal), simd_dot(f.m1, normal), simd_dot(f.m2, normal))       // back to the world
        if n.y < 0 { n = -n }
        return (top - best * f.size, n)
    }

    /// Which rocks lie over each square metre of the floor, for looking up what is on top at a place.
    func rockGrid() -> [SIMD2<Int32>: [Int]] {
        var grid: [SIMD2<Int32>: [Int]] = [:]
        for (i, r) in (rocks ?? []).enumerated() {
            let reach = 1.15 * r[2]
            for cx in Int32((r[0] - reach).rounded(.down))...Int32((r[0] + reach).rounded(.down)) {
                for cz in Int32((r[1] - reach).rounded(.down))...Int32((r[1] + reach).rounded(.down)) { grid[SIMD2(cx, cz), default: []].append(i) }
            }
        }
        return grid
    }
    /// What is on top at (x, z), looking straight down: the highest rock there, or the sand. Its height and which way it faces.
    func top(_ x: Float, _ z: Float, _ grid: [SIMD2<Int32>: [Int]]) -> (y: Float, normal: SIMD3<Float>, rock: Bool) {
        let e: Float = 0.02
        var best = (y: floor(x, z), normal: simd_normalize(SIMD3((floor(x - e, z) - floor(x + e, z)) / (2 * e), 1, (floor(x, z - e) - floor(x, z + e)) / (2 * e))), rock: false)
        let all = rocks ?? []
        for i in grid[SIMD2(Int32(x.rounded(.down)), Int32(z.rounded(.down)))] ?? [] {
            let r = all[i]
            guard hypot(x - r[0], z - r[1]) < 1.15 * r[2], let hit = surface(of: r, x: x, z: z), hit.y > best.y else { continue }
            best = (hit.y, hit.normal, true)
        }
        return best
    }
    /// Where something `size` across can stand at (x, z): on whatever is on top there, tilted as that surface is.
    /// Nil where it would hang out over an edge, be half buried in a neighbouring rock, or stand on a wall.
    /// `clear`: for a thing that is solid as wide as that (a coral), nothing may rise into it anywhere under it: not
    /// the rock beside the one it stands on, not a bulge of its own.
    func seat(_ x: Float, _ z: Float, _ size: Float, _ grid: [SIMD2<Int32>: [Int]], clear: Float? = nil) -> (y: Float, normal: SIMD3<Float>, rock: Bool)? {
        let c = top(x, z, grid)
        let r = 0.7 * size
        var around: [(dx: Float, dz: Float, y: Float)] = []
        var n = c.normal, rock = c.rock
        for k in 0..<6 {
            let a = Float(k) * 2 * .pi / 6 + 0.6, dx = cos(a) * r, dz = sin(a) * r
            let s = top(x + dx, z + dz, grid)
            around.append((dx, dz, s.y)); n += s.normal; rock = rock || s.rock
        }
        n = simd_normalize(n)
        guard n.y > 0.6 else { return nil }
        // against the plane it would stand on: the surface may not fall away under its rim, nor rise through it
        for s in around {
            let plane = c.y - (n.x * s.dx + n.z * s.dz) / n.y
            if plane - s.y > 0.30 * r || s.y - plane > 0.6 * r { return nil }
        }
        if let clear {
            for ring in [Float(1.0), 0.55] {
                for k in 0..<8 {
                    let a = Float(k) * 2 * .pi / 8 + ring, dx = cos(a) * clear * ring, dz = sin(a) * clear * ring
                    if top(x + dx, z + dz, grid).y - (c.y - (n.x * dx + n.z * dz) / n.y) > 0.14 * clear { return nil }
                }
            }
        }
        return (c.y, n, rock)
    }
    /// The two leans that stand a thing turned by `turn` upright on a surface facing `n` (see coralInstances).
    static func leans(_ n: SIMD3<Float>, turn: Float) -> (Float, Float) {
        let a = sin(turn) * n.x + cos(turn) * n.z, b = -cos(turn) * n.x + sin(turn) * n.z
        let lz = asin(min(max(b, -0.75), 0.75))
        return (asin(min(max(a / cos(lz), -0.75), 0.75)), lz)
    }

    /// Corals where they grow: on the rocks, at their feet, and in patches of their own on the sand.
    func scatterCorals(amount: Float) -> [[Float]] {
        let rocks = self.rocks ?? []
        var state = seed &* 0xC2B2AE3D27D4EB4F &+ 77
        func rnd() -> Float {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Float(z >> 40) / Float(1 << 24)
        }
        func between(_ a: Float, _ b: Float) -> Float { a + (b - a) * rnd() }
        var corals: [[Float]] = []
        guard amount > 0 else { return [] }
        let grid = rockGrid()
        /// One coral with its foot at height `y`, set a little into what it stands on. `colour` is shared by the pieces of one colony.
        // No two colonies grow through each other: each is taken as the rounded shape it fills (as wide and as tall as
        // it is), and a new one is set down only where its shape touches no other's. So they may stand side by side
        // and one over another on the rocks. (The pieces of one staghorn thicket are one colony, grown together.)
        var taken: [SIMD2<Int32>: [(at: SIMD3<Float>, wide: Float, tall: Float, colony: Int)]] = [:]
        var colonies = 0
        func add(_ x: Float, _ z: Float, _ size: Float, _ kind: Int, colour: Float, y: Float? = nil, lean: Float = 0.12, colony: Int? = nil) {
            guard corals.count < Seabed.maxCorals, z > 1.2 else { return }
            let fit = min(size, 0.20 * z)
            let ground = floor(x, z)
            // it stands on whatever is on top here, rock or sand, tilted as that is; not where it would overhang,
            // nor where a rock would rise into it
            guard let place = seat(x, z, fit, grid, clear: 0.92 * fit) else { return }
            let wide = 0.92 * fit, tall = 0.5 * SeabedScene.coralHeights[kind] * fit, mid = SIMD3(x, place.y + tall, z)
            let cell = SIMD2(Int32((x / 0.6).rounded(.down)), Int32((z / 0.6).rounded(.down)))
            for dx in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for o in taken[SIMD2(cell.x + dx, cell.y + dz)] ?? [] where colony == nil || o.colony != colony {
                    let across = hypot(o.at.x - x, o.at.z - z) / (o.wide + wide), up = (o.at.y - mid.y) / (o.tall + tall)
                    if across * across + up * up < 1 { return }
                }
            } }
            colonies += 1
            taken[cell, default: []].append((mid, wide, tall, colony ?? -colonies))
            let turn = between(0, 2 * .pi), tilt = SeabedScene.leans(place.normal, turn: turn)
            // a scan is set a little into what it stands on; a soft animal has a foot of its own
            let soft = kind - SeabedScene.softFrom      // an anemone's column is down in a hollow, only its crown out
            let s = soft < 0 ? fit : fit * [0.85, 0.7, 0.8, 0.7][soft]
            let sunk = (soft < 0 ? 0.09 : [0.10, 0.06, 0.22, 0.03][soft]) * SeabedScene.coralHeights[kind] * s
            corals.append([x, z, s, turn, Float(kind), colour, place.y - ground - sunk,
                           tilt.0 + between(-1, 1) * lean * 0.6, tilt.1 + between(-1, 1) * lean * 0.6])
        }
        /// A staghorn thicket: the scan is one branch of a colony, so several stand together, leaning apart.
        func thicket(_ x: Float, _ z: Float, _ size: Float, y: Float? = nil) {
            let colour = rnd()
            colonies += 1
            let own = colonies
            for _ in 0..<Int(between(3, 7.99)) {
                let a = between(0, 2 * .pi), off = between(0, 0.35) * size
                add(x + cos(a) * off, z + sin(a) * off, size * between(0.55, 1.0), 0, colour: colour, y: y, lean: 0.45, colony: own)
            }
        }
        let only = ProcessInfo.processInfo.environment["FLOW_KIND"].flatMap { Int($0) }      // for looking at one kind
        func kind(_ k: Float, domes: Bool) -> Int {
            if let only { return only }
            // three in ten are soft: anemone, bubble coral, toadstool, tree (anemones like the sand, trees the rock)
            if rnd() < 0.30 {
                let s = rnd()
                return SeabedScene.softFrom + (domes ? (s < 0.36 ? 0 : (s < 0.62 ? 1 : (s < 0.86 ? 2 : 3))) : (s < 0.22 ? 0 : (s < 0.46 ? 1 : (s < 0.72 ? 2 : 3))))
            }
            return domes ? (k < 0.42 ? 1 : (k < 0.72 ? 5 : (k < 0.88 ? 2 : 4))) : (k < 0.36 ? 2 : (k < 0.58 ? 3 : (k < 0.80 ? 4 : (k < 0.92 ? 1 : 5))))
        }
        if let only {             // three of the kind close to the eye, one of each colouring
            for (n, c) in [Float(0.03), 0.10, 0.17].enumerated() { add(Float(n - 1) * 0.75, 1.75 + 0.2 * Float(n % 2), 0.36, only, colour: c, lean: 0.03) }
        }
        // How many colonies the amount stands for: A Few about 50, Some 400, Many over 3000, which covers the floor.
        let target = min(Seabed.maxCorals, Int((400 * pow(amount, 2.3)).rounded()))
        func full(_ share: Float) -> Bool { corals.count >= Int(Float(target) * share) }
        /// One colony of whatever kind suits the place, if there is room for it.
        func colony(_ x: Float, _ z: Float, _ size: Float, domes: Bool, thickets: Float, y: Float? = nil) {
            guard z > 1.2, abs(x) < z * 0.92 + 0.4 else { return }
            if only == nil, rnd() < thickets { thicket(x, z, size, y: y) }
            else { add(x, z, size, kind(rnd(), domes: domes), colour: rnd(), y: y) }
        }
        // The eye sees far more of the near floor than of the far: places are spread evenly by distance, not by area,
        // so the foreground fills as fast as the distance does.
        func depth() -> Float { 1.4 + 15.6 * pow(rnd(), 1.15) }
        // on the rocks, wherever they are not too steep: more on the larger ones (four in ten of all, where there are rocks)
        let stones = rocks.filter { $0[2] > 0.10 }
        let weight = stones.reduce(Float(0)) { $0 + $1[2] * $1[2] }
        if weight > 0 {
            for r in stones where !full(0.42) {
                let wanted = max(1, Int((Float(target) * 0.42 * r[2] * r[2] / weight * between(0.7, 1.3)).rounded()))
                var tries = wanted * 14
                let before = corals.count
                while corals.count - before < wanted, tries > 0, !full(0.42) {
                    tries -= 1
                    let a = between(0, 2 * .pi), off = rnd().squareRoot() * 0.85 * r[2]
                    let (x, z) = (r[0] + cos(a) * off, r[1] + sin(a) * off)
                    guard let hit = surface(of: r, x: x, z: z), hit.normal.y > 0.5 else { continue }
                    colony(x, z, min(0.30, max(0.06, r[2] * between(0.14, 0.40))), domes: false, thickets: 0.3, y: hit.y)
                }
            }
            // at their feet, half in the sand (another fifth)
            var tries = target * 6
            while !full(0.62), tries > 0 {
                tries -= 1
                let r = stones[Int(rnd() * Float(stones.count)) % stones.count]
                let a = between(0, 2 * .pi), off = r[2] * between(1.0, 1.7)
                colony(r[0] + cos(a) * off, r[1] + sin(a) * off, between(0.08, 0.26), domes: true, thickets: 0.25)
            }
        }
        // the rest in patches of their own on the open sand, and singly between them
        var tries = target * 12
        while !full(1), tries > 0 {
            let cz = depth(), cx = between(-1, 1) * (cz * 0.85 + 0.3), wide = between(0.5, 1.5)
            for _ in 0..<Int(between(4, 16)) where !full(1) {
                tries -= 1
                colony(cx + between(-1, 1) * wide, cz + between(-1, 1) * wide, between(0.08, 0.30), domes: rnd() < 0.6, thickets: 0.25)
            }
            for _ in 0..<3 where !full(1) {
                tries -= 1
                let z = depth()
                colony(between(-1, 1) * (z * 0.85 + 0.3), z, between(0.07, 0.24), domes: rnd() < 0.6, thickets: 0.15)
            }
        }
        return corals
    }
    /// How high each plant stands, as a share of its size (Assets/make_plants.py): turtle grass, neptune grass,
    /// feather seaweed, sargassum, a red seaweed, cactus seaweed, peacock's tail, giant kelp.
    static let plantHeights: [Float] = [0.96, 1.99, 0.83, 1.95, 1.37, 0.94, 0.60, 3.06]

    /// Plants where they grow: seagrass in meadows on the open sand, seaweeds on the rocks, at their feet and in tufts between.
    /// Scattered after the rocks and corals, which they keep clear of.
    func scatterPlants(amount: Float) -> [[Float]] {
        guard amount > 0 else { return [] }
        let rocks = self.rocks ?? [], corals = self.corals ?? []
        var state = seed &* 0x8CB92BA72F3D8DD7 &+ 31
        func rnd() -> Float {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Float(z >> 40) / Float(1 << 24)
        }
        func between(_ a: Float, _ b: Float) -> Float { a + (b - a) * rnd() }
        var plants: [[Float]] = []
        let grid = rockGrid()
        let only = ProcessInfo.processInfo.environment["FLOW_PLANT"].flatMap { Int($0) }      // for looking at one kind
        // A Few about 55 tufts, Some 450, Many over 3500: meadows from the front edge to the distance.
        let target = min(Seabed.maxPlants, Int((450 * pow(amount, 2.3)).rounded()))
        func full(_ share: Float) -> Bool { plants.count >= Int(Float(target) * share) }
        // What is in the way: on the sand the rocks and corals, on a rock the corals; and every plant set down.
        typealias Taken = [SIMD2<Int32>: [SIMD3<Float>]]
        var sand: Taken = [:], stone: Taken = [:]
        func block(_ h: inout Taken, _ x: Float, _ z: Float, _ r: Float) {
            let a = SIMD2(Int32(((x - r) / 0.6).rounded(.down)), Int32(((z - r) / 0.6).rounded(.down)))
            let b = SIMD2(Int32(((x + r) / 0.6).rounded(.down)), Int32(((z + r) / 0.6).rounded(.down)))
            for cx in a.x...b.x { for cz in a.y...b.y { h[SIMD2(cx, cz), default: []].append(SIMD3(x, z, r)) } }
        }
        func clear(_ h: Taken, _ x: Float, _ z: Float, _ r: Float) -> Bool {
            let c = SIMD2(Int32((x / 0.6).rounded(.down)), Int32((z / 0.6).rounded(.down)))
            for dx in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for o in h[SIMD2(c.x + dx, c.y + dz)] ?? [] where hypot(o.x - x, o.y - z) < o.z + r { return false }
            } }
            return true
        }
        for r in rocks { block(&sand, r[0], r[1], 0.80 * r[2]) }
        for c in corals { block(&sand, c[0], c[1], 0.45 * c[2]); block(&stone, c[0], c[1], 0.45 * c[2]) }
        // A plant may stand right beside a coral, but is never rooted inside one: where the water then bends it
        // against the coral it lies on the coral's surface (see the plants' shader, and Seabed.hulls).
        var solid: Taken = [:]
        for c in corals { block(&solid, c[0], c[1], Seabed.hullWide * c[2]) }
        // ... by the coral's own shape, and a plant of the sand not inside a rock's either (SolidShapes)
        let standing = Seabed.hulls(of: self, corals: coralInstances), stony = standing.count - rocks.count
        var among: [SIMD2<Int32>: [Int]] = [:]
        for (n, h) in standing.enumerated() {
            let r = h.half.max()
            for cx in Int32((h.mid.x - r).rounded(.down))...Int32((h.mid.x + r).rounded(.down)) {
                for cz in Int32((h.mid.z - r).rounded(.down))...Int32((h.mid.z + r).rounded(.down)) { among[SIMD2(cx, cz), default: []].append(n) }
            }
        }
        func free(_ p: SIMD3<Float>, rock: Bool) -> Bool {
            for n in among[SIMD2(Int32(p.x.rounded(.down)), Int32(p.z.rounded(.down)))] ?? [] where n < stony || !rock {
                let h = standing[n]
                if simd_distance(p, h.mid) < h.half.max(), Seabed.depth(of: p, in: h) < 1.04 { return false }
            }
            return true
        }
        func add(_ x: Float, _ z: Float, _ size: Float, _ kind: Int, y: Float? = nil, lean: Float = 0.10) {
            guard plants.count < Seabed.maxPlants, z > 1.2, abs(x) < z * 0.92 + 0.4 else { return }
            let kind = only ?? kind
            let ground = floor(x, z)
            if kind == 7 {
                // kelp stands straight up, whatever it grips, and grows to the surface or nearly: the tallest lie along under it
                guard let place = seat(x, z, 0.12, grid), free(SIMD3(x, place.y + 0.01, z), rock: place.rock) else { return }
                let s = (waterDepth - place.y) * size / SeabedScene.plantHeights[7]
                plants.append([x, z, s, between(0, 2 * .pi), 7, rnd(), place.y - ground - 0.006 * s, between(-0.04, 0.04), between(-0.04, 0.04)])
                return
            }
            let s = min(size, 0.20 * z)
            // on whatever is on top here, tilted as that is; the grasses only on sand, and nothing hanging over an edge
            guard let place = seat(x, z, kind < 2 ? 0.6 * s : s, grid), kind >= 2 || !place.rock, free(SIMD3(x, place.y + 0.01, z), rock: place.rock) else { return }
            let turn = between(0, 2 * .pi), tilt = SeabedScene.leans(place.normal, turn: turn)
            plants.append([x, z, s, turn, Float(kind), rnd(), place.y - ground - 0.03 * s,
                           tilt.0 + between(-1, 1) * lean * 0.6, tilt.1 + between(-1, 1) * lean * 0.6])
        }
        if let only {             // three of the kind close to the eye
            for n in 0..<3 { add(Float(n - 1) * 0.75, (only == 7 ? 3.4 : 1.75) + 0.2 * Float(n % 2), only == 7 ? 0.9 : (only < 2 ? 0.27 : (only == 3 ? 0.22 : 0.15)), only, lean: 0.03) }
        }
        func depth() -> Float { 1.4 + 15.6 * pow(rnd(), 1.15) }
        let stones = rocks.filter { $0[2] > 0.10 }
        let grass: Float = stones.isEmpty ? 0.86 : 0.66
        // the kelp: in stands, a forest of a few to a dozen and more close together, on rock or sand, near the eye too
        if only == nil {
            var kelp: Taken = [:]
            let stands = max(1, Int((3.2 * amount).rounded()))
            var left = stands * 6
            var made = 0
            while made < stands, left > 0 {
                left -= 1
                let cz = between(1.6, 16), cx = between(-1, 1) * (cz * 0.85 + 0.3)
                let radius = between(0.45, 1.25), wanted = Int(between(5, 10) * (0.6 + radius))
                guard clear(kelp, cx, cz, radius + 1.5) else { continue }        // stands apart, with open water between
                block(&kelp, cx, cz, radius)
                made += 1
                var tries = wanted * 8, grown = 0
                var stems: [SIMD2<Float>] = []
                while grown < wanted, tries > 0 {
                    tries -= 1
                    let a = between(0, 2 * .pi), off = radius * rnd().squareRoot()
                    let (x, z) = (cx + cos(a) * off, cz + sin(a) * off)
                    guard !stems.contains(where: { simd_distance($0, SIMD2(x, z)) < 0.20 }), clear(solid, x, z, 0.05) else { continue }
                    let before = plants.count
                    add(x, z, between(0.62, 1.12) * (off < radius * 0.6 ? 1 : 0.85), 7)        // the middle of a stand is the oldest and tallest
                    guard plants.count > before else { continue }
                    stems.append(SIMD2(x, z)); grown += 1
                    block(&sand, x, z, 0.07); block(&stone, x, z, 0.07)
                }
            }
        }
        // the meadows: tufts set close enough for their blades to mingle, one grass to a meadow, ragged at the edge
        var tries = 400
        while !full(grass), tries > 0 {
            tries -= 1
            let radius = between(0.4, 1.3) * amount.squareRoot()
            let cz = depth(), cx = between(-1, 1) * (cz * 0.85 + 0.3)
            let tall = cz - radius > 3.6 && rnd() < 0.38         // the tall grass stays back from the eye
            let size = tall ? between(0.22, 0.29) : between(0.20, 0.30), step = size * 0.78
            let turn = between(0, 2 * .pi), lobes = Float(Int(between(2, 5.99)))
            var gz = -radius
            while gz <= radius {
                var gx = -radius
                while gx <= radius {
                    let x = cx + gx + between(-0.4, 0.4) * step, z = cz + gz + between(-0.4, 0.4) * step
                    let far = hypot(gx, gz) / radius, edge = 0.72 + 0.28 * sin(atan2(gz, gx) * lobes + turn)
                    gx += step
                    guard far < edge, far < edge * 0.72 || rnd() < 0.55, !full(grass), clear(sand, x, z, 0.36 * size), clear(solid, x, z, 0.04) else { continue }
                    block(&sand, x, z, 0.36 * size)
                    add(x, z, size * between(0.85, 1.15), tall ? 1 : 0)
                }
                gz += step
            }
        }
        // on the rocks, where they are not too steep: sargassum on the larger ones, red seaweed, peacock's tail and cactus seaweed
        let weight = stones.reduce(Float(0)) { $0 + $1[2] * $1[2] }
        if weight > 0 {
            for r in stones where !full(grass + 0.20) {
                let wanted = max(1, Int((Float(target) * 0.20 * r[2] * r[2] / weight * between(0.7, 1.3)).rounded()))
                var tries = wanted * 5
                let before = plants.count
                while plants.count - before < wanted, tries > 0 {
                    tries -= 1
                    let a = between(0, 2 * .pi), off = rnd().squareRoot() * 0.85 * r[2]
                    let (x, z) = (r[0] + cos(a) * off, r[1] + sin(a) * off)
                    let k = rnd()
                    let kind = k < 0.30 && r[2] > 0.25 ? 3 : (k < 0.55 ? 4 : (k < 0.82 ? 6 : 5))
                    let size = kind == 3 ? min(0.22, max(0.09, r[2] * between(0.20, 0.42))) : between(0.05, 0.10)
                    guard clear(stone, x, z, 0.5 * size), clear(solid, x, z, 0.04), let hit = surface(of: r, x: x, z: z), hit.normal.y > 0.45 else { continue }
                    block(&stone, x, z, 0.5 * size)
                    add(x, z, size, kind, y: hit.y)
                }
            }
        }
        // the rest in tufts of one kind: feather seaweed and cactus seaweed on the sand, red seaweed too by the rocks' feet
        tries = target * 3
        while !full(1), tries > 0 {
            var cz = depth(), cx = between(-1, 1) * (cz * 0.85 + 0.3)
            let by = !stones.isEmpty && rnd() < 0.5
            if by {
                let r = stones[Int(rnd() * Float(stones.count)) % stones.count]
                let a = between(0, 2 * .pi), off = r[2] * between(0.95, 1.4)
                (cx, cz) = (r[0] + cos(a) * off, r[1] + sin(a) * off)
            }
            let k = rnd()
            let kind = k < 0.50 ? 2 : (k < 0.80 ? 5 : 4)
            let wide = between(0.15, 0.45)
            for _ in 0..<Int(between(3, 9)) where !full(1) {
                tries -= 1
                let size = kind == 2 ? between(0.11, 0.19) : between(0.05, 0.11)
                let x = cx + between(-1, 1) * wide, z = cz + between(-1, 1) * wide
                guard clear(sand, x, z, 0.5 * size), clear(solid, x, z, 0.04) else { continue }
                block(&sand, x, z, 0.5 * size)
                add(x, z, size, kind)
            }
        }
        return plants
    }
    /// The plants as the shaders' SbRock, as the corals.
    var plantInstances: [(model: Int, data: [SIMD4<Float>])] {
        (plants ?? []).map { c in
            let (cy, sy) = (cos(c[3]), sin(c[3])), (cx, sx) = (cos(c[7]), sin(c[7])), (cz, sz) = (cos(c[8]), sin(c[8]))
            let m0 = SIMD3<Float>(cy * cz + sy * sx * sz, -cy * sz + sy * sx * cz, sy * cx)
            let m1 = SIMD3<Float>(cx * sz, cx * cz, -sx)
            let m2 = SIMD3<Float>(-sy * cz + cy * sx * sz, sy * sz + cy * sx * cz, cy * cx)
            let kind = Int(c[4]) % SeabedScene.plantHeights.count
            return (kind, [SIMD4(c[0], floor(c[0], c[1]) + c[6], c[1], c[2]),
                           SIMD4(m0, Float(kind)), SIMD4(m1, c[5]), SIMD4(m2, SeabedScene.plantHeights[kind])])
        }.sorted { $0.data[0].z < $1.data[0].z }
    }

    /// The corals as the shaders' SbRock: which coral, its colour and its height ride in the rotation's spare column.
    var coralInstances: [(model: Int, data: [SIMD4<Float>])] {
        (corals ?? []).map { c in
            let (cy, sy) = (cos(c[3]), sin(c[3])), (cx, sx) = (cos(c[7]), sin(c[7])), (cz, sz) = (cos(c[8]), sin(c[8]))
            let m0 = SIMD3<Float>(cy * cz + sy * sx * sz, -cy * sz + sy * sx * cz, sy * cx)
            let m1 = SIMD3<Float>(cx * sz, cx * cz, -sx)
            let m2 = SIMD3<Float>(-sy * cz + cy * sx * sz, sy * sz + cy * sx * cz, cy * cx)
            let kind = Int(c[4]) % SeabedScene.coralHeights.count
            return (kind, [SIMD4(c[0], floor(c[0], c[1]) + c[6], c[1], c[2]),
                           SIMD4(m0, Float(kind)), SIMD4(m1, c[5]), SIMD4(m2, SeabedScene.coralHeights[kind])])
        }.sorted { $0.data[0].z < $1.data[0].z }        // nearest first, as the rocks
    }

    /// The rocks as the shaders' SbRock, in the order they are drawn.
    var rockInstances: [(model: Int, data: [SIMD4<Float>])] {
        (rocks ?? []).map { r in
            let f = rockFrame(r)
            // how overgrown it is, and its own pattern, follow from where it lies: seven in ten carry a living crust
            let h = { (k: Float) -> Float in let v = sin(r[0] * 12.9898 + r[1] * 78.233 + k) * 43758.5453; return v - v.rounded(.down) }
            let growth = h(1) < 0.7 ? 0.45 + 0.55 * h(2) : 0.12 * h(2)
            return (Int(r[6]), [SIMD4(f.place, f.size), SIMD4(f.m0, growth * seabedGrowth), SIMD4(f.m1, h(3)), SIMD4(f.m2, 0)])
        }.sorted { $0.data[0].z < $1.data[0].z }        // nearest first: what is hidden behind is then never shaded
    }

    func floor(_ x: Float, _ z: Float) -> Float {
        hills * terrain.reduce(0) { $0 + $1[2] * sin($1[0] * x + $1[1] * z + $1[3]) }
    }
    /// The water is at least deep enough to cover the eye and all but the very tallest the hills could be.
    var waterDepth: Float {
        let tallest = hills * terrain.reduce(0) { $0 + abs($1[2]) }
        return max(depth, eyeHeight + 0.7, tallest * 0.7 + 0.6)
    }
    /// The eye's height in the world: over the sand under it, and clear of any rise just ahead.
    var eyeHeight: Float {
        var h = floor(0, 0) + eye
        for zi in 0...12 { for xi in -3...3 { h = max(h, floor(Float(xi) * 0.25, Float(zi) * 0.25) + 0.26) } }
        return h
    }
    /// As the shaders' SbScene.
    var uniforms: [SIMD4<Float>] {
        terrain.map { SIMD4($0[0], $0[1], $0[2] * hills, $0[3]) }
            + [SIMD4(sun[0], sun[1], sun[2], waterDepth), SIMD4(ext[0], ext[1], ext[2], eyeHeight), SIMD4(chop, exposure, green, blue)]
    }

    static func decode(_ json: String?) -> SeabedScene? {
        guard let d = json?.data(using: .utf8), var s = try? JSONDecoder().decode(SeabedScene.self, from: d), s.terrain.count == 8,
              s.terrain.allSatisfy({ $0.count == 4 }), s.sun.count == 3, s.ext.count == 3 else { return nil }
        if let r = s.rocks, !r.allSatisfy({ $0.count == 8 }) { s.rocks = nil }
        if s.rocks == nil { s.rocks = rocksWanted(seed: s.seed) }      // a scene saved before there were rocks
        if let c = s.corals, !c.allSatisfy({ $0.count == 9 }) { s.corals = nil }       // also the corals of before the scans
        if s.layout != layoutNow { if (s.layout ?? 0) < 4 { s.corals = nil }; s.plants = nil; s.layout = layoutNow; relaid = true }      // set out when things still grew through each other
        if s.corals == nil { s.corals = s.coralsWanted() }      // ... or corals
        if let p = s.plants, !p.allSatisfy({ $0.count == 9 }) { s.plants = nil }
        if s.plants == nil { s.plants = s.plantsWanted() }      // ... or plants
        return s
    }
    var json: String { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "" }
}

/// The scene the sea floor shows. The app keeps it between runs; the saver is given it when built.
/// How many corals new scenes are given, in hundredths of the usual number (the Corals menu).
let coralChoices = [(0, "None"), (40, "A Few"), (100, "Some"), (250, "Many")]
var seabedCorals: Float = {
    let stored = Int(ProcessInfo.processInfo.environment["FLOW_CORALS"] ?? "") ?? (flowDefaults.object(forKey: "seabedCorals") as? Int ?? 100)
    let now = stored == 50 ? 40 : (stored == 180 ? 250 : stored)      // amounts from the earlier list of choices
    return Float(now) / 100
}()
/// How much grows on new scenes' sand and rocks, in hundredths of the usual (the Vegetation menu).
let plantChoices = [(0, "None"), (40, "A Little"), (100, "Some"), (250, "Lush")]
var seabedPlants = Float(Int(ProcessInfo.processInfo.environment["FLOW_PLANTS"] ?? "") ?? (flowDefaults.object(forKey: "seabedPlants") as? Int ?? 100)) / 100
/// How many fish swim in the scene (the Fish menu).
let fishChoices = [(0, "None"), (60, "A Few"), (240, "Some"), (600, "Many")]
var seabedFish = Int(ProcessInfo.processInfo.environment["FLOW_FISH"] ?? "") ?? (flowDefaults.object(forKey: "seabedFish") as? Int ?? 240)
/// Whether fishing lines hang in the water (SeabedShoal.Line).
var seabedFishing = ProcessInfo.processInfo.environment["FLOW_FISHING"].map { $0 != "0" } ?? (flowDefaults.object(forKey: "seabedFishing") as? Bool ?? true)
/// Whether a barracuda hunts the other fish (Predator.swift).
var seabedPredator = ProcessInfo.processInfo.environment["FLOW_PREDATOR"].map { $0 != "0" } ?? (flowDefaults.object(forKey: "seabedPredator") as? Bool ?? true)
/// How overgrown the rocks are, in hundredths (the Growth menu): 0 bare stone.
let growthChoices = [(0, "Bare Stone"), (60, "Some Growth"), (100, "Overgrown")]
var seabedGrowth = Float(Int(ProcessInfo.processInfo.environment["FLOW_GROWTH"] ?? "") ?? (flowDefaults.object(forKey: "seabedGrowth") as? Int ?? 100)) / 100
/// How many rocks new scenes are given, in hundredths of the usual number (the Rocks menu).
let rockChoices = [(0, "None"), (50, "A Few"), (150, "Some"), (500, "Many"), (1200, "Rock Field")]
var seabedRocks: Float = {
    let stored = Int(ProcessInfo.processInfo.environment["FLOW_ROCKS"] ?? "") ?? (flowDefaults.object(forKey: "seabedRocks") as? Int ?? 150)
    // an amount from an earlier list of choices becomes the nearest of today's (the old "Many" was 200)
    let nearest = rockChoices.map { $0.0 }.min { abs($0 - (stored == 200 || stored == 600 ? 500 : stored)) < abs($1 - (stored == 200 || stored == 600 ? 500 : stored)) } ?? 150
    return Float(nearest) / 100
}()
/// The relief new scenes are given, in hundredths (the Terrain menu).
let reliefChoices = [(30, "Nearly Flat"), (60, "Gentle"), (100, "Rolling"), (150, "Hilly"), (220, "Dramatic")]
var seabedRelief = Float(Int(ProcessInfo.processInfo.environment["FLOW_RELIEF"] ?? "") ?? storedInt("seabedRelief", 100)) / 100
var seabedScene = ProcessInfo.processInfo.environment["FLOW_SEED"].flatMap { UInt64($0) }.map { SeabedScene.generate(seed: $0) }
    ?? SeabedScene.decode(flowDefaults.string(forKey: "seabedScene")) ?? SeabedScene.generate(seed: 7) {
    didSet { seabedUniforms = seabedScene.uniforms; seabedRockData = seabedScene.rockInstances; seabedCoralData = seabedScene.coralInstances; seabedPlantData = seabedScene.plantInstances }
}
/// Counts every change to what stands on the floor: the pictures drawn of it once and kept are drawn anew when it moves on.
var seabedVersion = 0
var seabedCoralData = seabedScene.coralInstances { didSet { seabedVersion += 1 } }
var seabedPlantData = seabedScene.plantInstances { didSet { seabedVersion += 1 } }
var seabedUniforms = seabedScene.uniforms
var seabedRockData = seabedScene.rockInstances { didSet { seabedVersion += 1 } }


/// The time of day the sea floor shows (the Time of Day menu): -1 follows the clock, -2 runs a whole day every minute,
/// otherwise a fixed hour of the sun's own day, in tenths (60 sunrise, 120 midday, 180 sunset, 0 midnight).
let hourChoices = [(-1, "Follow the Clock"), (65, "Sunrise"), (120, "Midday"), (174, "Sunset"), (183, "Dusk"), (0, "Night, Full Moon"), (-2, "A Day in a Minute")]
var seabedHour = Int(ProcessInfo.processInfo.environment["FLOW_HOUR"] ?? "") ?? storedInt("seabedHour", -1)

/// The hour of the sun's own day now: 6 at sunrise, 12 at midday, 18 at sunset, whatever the season.
/// Sunrise and sunset are those of the date at 45 degrees north (the app does not know where it is).
func seabedSunHour(_ date: Date = Date()) -> Float {
    if let h = filmHour { return h }
    if seabedHour >= 0 { return Float(seabedHour) / 10 }
    if seabedHour == -2 { return Float(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) / 60 * 24) }
    // by the clock: worked out once a second at most (the calendar is slow, and the light moves in steps of half a minute)
    let second = Int(date.timeIntervalSinceReferenceDate)
    if let c = sunHourKept, c.second == second, c.rise == liveSunTimes?.rise { return c.hour }
    let hour = seabedClockHour(date)
    sunHourKept = (second, liveSunTimes?.rise, hour)
    return hour
}
private var sunHourKept: (second: Int, rise: Double?, hour: Float)?
private func seabedClockHour(_ date: Date) -> Float {
    let cal = Calendar.current
    let c = cal.dateComponents([.hour, .minute, .second], from: date)
    let clock = Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
    let day = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 180)
    let tilt = -23.44 * cos(2 * Double.pi * (day + 10) / 365) * Double.pi / 180
    let daylight = 24 / Double.pi * acos(max(-1, min(1, -tan(45 * Double.pi / 180) * tan(tilt))))        // hours of daylight
    let noon = 12.2 + TimeZone.current.daylightSavingTimeOffset(for: date) / 3600
    var rise = noon - daylight / 2, set = noon + daylight / 2
    if let live = liveSunTimes { (rise, set) = live }            // the real ones, once the weather has been fetched
    if clock >= rise && clock <= set { return Float(6 + 12 * (clock - rise) / (set - rise)) }
    let since = clock > set ? clock - set : clock + 24 - set
    return Float((18 + 12 * since / (24 - (set - rise))).truncatingRemainder(dividingBy: 24))
}

extension SeabedScene {
    /// The light at an hour of the sun's day: where it comes from under water, and the shaders' `light` and `night`.
    /// By day the sun: white and high at midday (where the scene has it), low, weak and golden near the horizon.
    /// By night the full moon, which is up while the sun is down: a tenth of the light, blue, the eye opened wide to it.
    func light(hour: Float) -> (from: SIMD3<Float>, light: SIMD4<Float>, night: SIMD4<Float>) {
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        let high = sin(.pi * (hour - 6) / 12)                 // the sun's height: 1 at midday, 0 on the horizon, -1 at midnight
        let day = smooth(-0.02, 0.25, high), moon = smooth(0.05, 0.28, -high)
        let warm = smooth(0, 0.42, high)
        let sunLight = SIMD3<Float>(1, 0.55 + 0.45 * warm, 0.26 + 0.74 * warm) * day
        let moonLight = SIMD3<Float>(0.55, 0.68, 1.0) * 0.09 * moon
        let night = 1 - smooth(-0.20, 0.05, high)
        // under water nothing shines from lower than 48 degrees off straight up, however low it stands in the sky
        let moonUp = high < -0.035
        let zenith0 = acos(min(max(sun[1], 0.1), 1)), azimuth0 = atan2(sun[2], sun[0])
        let zenith = zenith0 + (0.84 - zenith0) * pow(1 - min(abs(high), 1), 2)
        let across = -1.1 * cos(.pi * ((moonUp ? hour + 12 : hour) - 6) / 12)       // from one side of the sky to the other
        let azimuth = azimuth0 + across + (moonUp ? 2.2 : 0)
        return (SIMD3(sin(zenith) * cos(azimuth), cos(zenith), sin(zenith) * sin(azimuth)),
                SIMD4(sunLight + moonLight, 0.08 + 0.92 * smooth(-0.18, 0.20, high)),
                SIMD4(night, 1 + 2.2 * night, moon, (1 - warm) * smooth(-0.15, 0.05, high)))
    }
    /// As the shaders' SbScene, lit as at that hour.
    /// `base`: the scene's own `uniforms`, where the caller has kept them.
    func uniforms(hour: Float, base: [SIMD4<Float>]? = nil) -> [SIMD4<Float>] {
        var u = base ?? uniforms
        let l = light(hour: hour)
        let w = weatherShown()
        u[8] = SIMD4(l.from, u[8].w)
        // cloud takes nearly all the direct light and half the sky's, and the eye opens to it; wind raises the waves
        // and stirs the sand into the water; lightning lights the whole sky for an instant
        var flash = flashShown ?? w.thunder * lightning(Date().timeIntervalSinceReferenceDate)
        if flash < 0.003 { flash = 0 }               // a stroke's last glimmer, far too faint to see      // FLOW_FLASH: to look at one
        var light = l.light, night = l.night
        // (the sun itself is all but gone behind rain cloud: no shadows, no caustics, until lightning throws its own)
        // (`light` keeps the sun as it would be: the shaders take the cloud's share off, see their `cloud`)
        let hidden = min(w.cloud * 1.12, 1)
        light.w *= 1 - 0.5 * w.cloud
        night.y *= 1 + 0.45 * w.cloud
        let calm = light.w
        light.w += flash * 0.45 / night.y            // a stroke shows the scene as on a dull day, however wide the eye had opened
        u[10].x *= 1 + 1.3 * w.wind
        let murk = 1 + 0.35 * w.wind * w.wind + 0.10 * w.rain
        u[9] = SIMD4(u[9].x * murk, u[9].y * murk, u[9].z * murk, u[9].w)
        // (no foam under the breakers: it never looked like the real thing. `seabedFoam` brings it back.)
        let breaking = seabedFoam ? min(max((w.wind - 0.35) / 0.55, 0), 1) : 0
        return u + [light, night, SIMD4(w.rain, 1 + 1.6 * w.wind, flash, w.cloud), SIMD4(0, breaking * breaking * (3 - 2 * breaking), calm, flash * 0.40 / night.y),
                    SeabedScene.swellHeights(wind: w.wind), SIMD4(1 - hidden, 0, 0, 0)]
            + [SIMD4<Float>](repeating: .zero, count: SeabedHorses.partings)       // (the shaders' parted: Renderer fills it in)
    }
    /// How high each of the swell's four waves (the shaders' sbSwells) runs in a wind of that strength (0 ... 1), metres.
    /// As in a real sea (the Phillips spectrum): a wind can raise waves no longer than its speed allows, so a light one
    /// raises only the short waves and the long ones come as it grows; in a full storm all four at their full height.
    /// A swell from far away always runs, a tenth of that.
    static func swellHeights(wind: Float) -> SIMD4<Float> {
        let full: [Float] = [0.30, 0.17, 0.10, 0.05], perMetre: [Float] = [0.6315061, 0.8919641, 1.4115594, 2.0988092]
        let longest: Float = 8                                   // the storm's reach: its speed squared over g, to this scene's scale
        let reach = max(longest * wind * wind, 0.01)
        var h = SIMD4<Float>(repeating: 0)
        for i in 0..<4 {
            let cut = exp(-(1 / pow(perMetre[i] * reach, 2) - 1 / pow(perMetre[i] * longest, 2)))
            h[i] = full[i] * max(wind.squareRoot() * min(cut, 1), min(wind, 0.1))
        }
        return h
    }
}

private let flashShown = ProcessInfo.processInfo.environment["FLOW_FLASH"].flatMap { Float($0) }
/// Whether breaking waves churn foam down under them (off: only the swell is seen).
let seabedFoam = ProcessInfo.processInfo.environment["FLOW_FOAM"] == "1"
/// The weather over the sea floor: how overcast, how hard it rains, how hard it blows (each 0 ... 1), and whether it thunders.
struct Weather: Equatable { var cloud: Float = 0, rain: Float = 0, wind: Float = 0.1, thunder: Float = 0 }
/// The Weather menu: -1 the weather outside (from open-meteo.com, for the place set), or one to look at.
let weatherChoices: [(Int, String, Weather)] = [
    (-1, "Live Weather", Weather()), (0, "Clear", Weather()), (1, "Overcast", Weather(cloud: 1, rain: 0, wind: 0.3, thunder: 0)),
    (2, "Rain", Weather(cloud: 0.9, rain: 0.55, wind: 0.55, thunder: 0)), (3, "Storm", Weather(cloud: 1, rain: 1, wind: 1, thunder: 1))]
var seabedWeather = Int(ProcessInfo.processInfo.environment["FLOW_WEATHER"] ?? "") ?? storedInt("seabedWeather", -1)
var liveWeather = Weather()              // as last fetched; clear until then
var liveWeatherNote = "Not fetched yet"  // what the menu says about it
var liveSunTimes: (rise: Double, set: Double)?      // today's sunrise and sunset there, in hours of the clock
private var shownWeather: Weather?, shownWeatherAt = 0.0
/// A film of the sea floor is recorded under one light and one weather, given to the recording by whoever asked for it
/// (FLOW_FILM_HOUR: the hour of the sun's day; FLOW_FILM_WEATHER: cloud, rain, wind, thunder).
let filmHour = ProcessInfo.processInfo.environment["FLOW_FILM_HOUR"].flatMap { Float($0) }
let filmWeather: Weather? = ProcessInfo.processInfo.environment["FLOW_FILM_WEATHER"].flatMap {
    let v = $0.split(separator: ",").compactMap { Float($0) }
    return v.count == 4 ? Weather(cloud: v[0], rain: v[1], wind: v[2], thunder: v[3]) : nil
}
/// The weather wanted now: the one chosen, or the one outside.
func weatherWanted() -> Weather { weatherChoices.first { $0.0 == seabedWeather && $0.0 >= 0 }?.2 ?? liveWeather }
/// The weather as drawn now: it follows what is chosen or fetched over some seconds, never at a jump.
func weatherShown() -> Weather {
    if let w = filmWeather { return w }
    let want = weatherChoices.first { $0.0 == seabedWeather && $0.0 >= 0 }?.2 ?? liveWeather
    let now = Date().timeIntervalSinceReferenceDate
    guard var w = shownWeather else { shownWeather = want; shownWeatherAt = now; return want }
    let k = Float(1 - exp(-min(max(now - shownWeatherAt, 0), 0.25) / 3))
    shownWeatherAt = now
    w.cloud += (want.cloud - w.cloud) * k; w.rain += (want.rain - w.rain) * k
    w.wind += (want.wind - w.wind) * k; w.thunder += (want.thunder - w.thunder) * k
    // arrived, as near as can be seen: then it rests there, and nothing that depends on it is worked out again
    if max(abs(want.cloud - w.cloud), abs(want.rain - w.rain), abs(want.wind - w.wind), abs(want.thunder - w.thunder)) < 0.002 { w = want }
    shownWeather = w
    return w
}
/// Lightning: now and then a flash, often with a second flicker after it. 0 dark ... 1 at the stroke.
func lightning(_ t: Double) -> Float {
    let slot = (t / 6).rounded(.down)
    func h(_ k: Double) -> Double { let v = sin(slot * 12.9898 + k) * 43758.5453; return v - v.rounded(.down) }
    guard h(1) < 0.55 else { return 0 }
    let dt = t - (slot * 6 + h(2) * 4.5)
    guard dt >= 0 else { return 0 }
    return Float(exp(-dt * 10) + (dt > 0.22 && h(3) < 0.6 ? 0.7 * exp(-(dt - 0.22) * 14) : 0))
}

/// The weather outside, from open-meteo.com (free, no account): asked for by place every quarter of an hour.
/// The place is a town's name, looked up there once; until one is set it is the town the Mac's time zone is named after.
enum LiveWeather {
    static var changed: () -> Void = {}
    static var timer: Timer?
    static var place: (name: String, lat: Double, lon: Double)? {
        let d = flowDefaults
        guard let n = d.string(forKey: "weatherPlace"), d.object(forKey: "weatherLat") != nil else { return nil }
        return (n, d.double(forKey: "weatherLat"), d.double(forKey: "weatherLon"))
    }
    static func start() {
        if let v = flowDefaults.array(forKey: "weatherLast") as? [Double], v.count == 7, abs(Date().timeIntervalSinceReferenceDate - v[6]) < 6 * 3600 {
            liveWeather = Weather(cloud: Float(v[0]), rain: Float(v[1]), wind: Float(v[2]), thunder: Float(v[3]))
            if v[5] > v[4], v[4] >= 0 { liveSunTimes = (v[4], v[5]) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { _ in fetch() }
        if place == nil { setPlace(TimeZone.current.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "London") } else { fetch() }
    }
    static func get(_ url: String, _ then: @escaping ([String: Any]?) -> Void) {
        guard let u = URL(string: url) else { then(nil); return }
        var r = URLRequest(url: u, timeoutInterval: 20)
        r.setValue("FlowWallpaper", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: r) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            DispatchQueue.main.async { then(json) }
        }.resume()
    }
    /// Looks a town up and makes it the place; `done` hears whether it was found.
    static func setPlace(_ name: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard let q = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { done(false); return }
        get("https://geocoding-api.open-meteo.com/v1/search?name=\(q)&count=1&format=json") { json in
            guard let r = (json?["results"] as? [[String: Any]])?.first, let lat = r["latitude"] as? Double, let lon = r["longitude"] as? Double else {
                if place == nil { liveWeatherNote = "Could not find a place"; changed() }
                done(false); return
            }
            let d = flowDefaults
            d.set([r["name"] as? String ?? name, r["country"] as? String].compactMap { $0 }.joined(separator: ", "), forKey: "weatherPlace")
            d.set((lat * 100).rounded() / 100, forKey: "weatherLat"); d.set((lon * 100).rounded() / 100, forKey: "weatherLon")
            done(true)
            fetch()
        }
    }
    static func fetch() {
        guard let p = place else { return }
        get("https://api.open-meteo.com/v1/forecast?latitude=\(p.lat)&longitude=\(p.lon)&current=weather_code,cloud_cover,precipitation,wind_speed_10m,wind_gusts_10m,temperature_2m&daily=sunrise,sunset&timezone=auto&forecast_days=1") { json in
            guard let c = json?["current"] as? [String: Any] else { liveWeatherNote = "\(p.name): no answer"; changed(); return }
            func num(_ k: String) -> Double { (c[k] as? NSNumber)?.doubleValue ?? 0 }
            let code = Int(num("weather_code")), mm = num("precipitation") * 4          // given for a quarter of an hour
            let wet = (51...67).contains(code) || (80...82).contains(code) || code >= 95, snow = (71...77).contains(code) || code == 85 || code == 86
            var w = Weather()
            w.cloud = Float(num("cloud_cover") / 100)
            w.rain = wet ? Float(min(1, max(0.2, (mm / 8).squareRoot()))) : (snow ? 0.15 : 0)
            w.wind = Float(min(1, max(0, (max(num("wind_speed_10m"), num("wind_gusts_10m") * 0.7) - 5) / 55)))
            w.thunder = code >= 95 ? 1 : 0
            liveWeather = w
            let sky = code >= 95 ? "thunderstorm" : (snow ? "snow" : (wet ? (mm > 4 ? "heavy rain" : "rain") : (code == 45 || code == 48 ? "fog" : (w.cloud > 0.8 ? "overcast" : (w.cloud > 0.3 ? "some cloud" : "clear")))))
            liveWeatherNote = "\(p.name): \(sky), \(Int(num("temperature_2m").rounded()))°, wind \(Int(num("wind_speed_10m").rounded())) km/h"
            if let day = json?["daily"] as? [String: Any], let r = (day["sunrise"] as? [String])?.first, let s = (day["sunset"] as? [String])?.first {
                func hours(_ iso: String) -> Double? {
                    let t = iso.split(separator: "T").last?.split(separator: ":").compactMap { Double($0) } ?? []
                    return t.count >= 2 ? t[0] + t[1] / 60 : nil
                }
                if let a = hours(r), let b = hours(s), b > a { liveSunTimes = (a, b) }
            }
            // (kept for the next start, so that it opens under the weather it closed under and not a clear sky)
            flowDefaults.set([Double(w.cloud), Double(w.rain), Double(w.wind), Double(w.thunder), liveSunTimes?.rise ?? -1, liveSunTimes?.set ?? -1,
                                       Date().timeIntervalSinceReferenceDate], forKey: "weatherLast")
            changed()
        }
    }
}

/// Named scenes, one JSON file each in Application Support/FlowWallpaper/Scenes.
enum SeabedLibrary {
    static var folder: URL {
        flowHome.appendingPathComponent("Scenes")
    }
    static func file(_ name: String) -> URL {
        let safe = name.map { "/:\\".contains($0) ? "-" : $0 }
        return folder.appendingPathComponent(String(safe) + ".json")
    }
    static var names: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    static func save(_ scene: SeabedScene, as name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try scene.json.write(to: file(name), atomically: true, encoding: .utf8)
    }
    static func load(_ name: String) -> SeabedScene? { SeabedScene.decode(try? String(contentsOf: file(name), encoding: .utf8)) }
    static func delete(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }
}

/// The scanned rocks' triangles, kept on this side too: corals are stood on them.
/// The rocks and corals as shapes a thing can be kept out of: for each scan, how far its surface reaches from a
/// point in its middle, in every direction (a table round the compass and from straight down to straight up).
/// Never less than the scan itself reaches: each entry is the farthest of its own and its neighbours' directions.
/// The four rocks first, then the corals in their order.
enum SolidShapes {
    static let wide = 64, high = 32, rocks = 4
    static let all: [(centre: SIMD3<Float>, far: [Float], most: Float)] = {
        let names = (0..<rocks).map { "rock\($0).mesh" } + (0..<SeabedScene.coralHeights.count).map { "coral\($0).mesh" }
        return names.map { name in
            guard let url = assetURL(name), let data = try? Data(contentsOf: url), data.count >= 8 else { return (.zero, [Float](repeating: 0.001, count: wide * high), 0.001) }
            return data.withUnsafeBytes { raw in
                let vc = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
                guard raw.count >= 8 + vc * 48, vc > 0 else { return (.zero, [Float](repeating: 0.001, count: wide * high), 0.001) }
                func point(_ v: Int) -> SIMD3<Float> {
                    SIMD3(raw.loadUnaligned(fromByteOffset: 8 + v * 48, as: Float.self), raw.loadUnaligned(fromByteOffset: 12 + v * 48, as: Float.self),
                          raw.loadUnaligned(fromByteOffset: 16 + v * 48, as: Float.self))
                }
                var lo = point(0), hi = lo
                for v in 1..<vc { let p = point(v); lo = simd_min(lo, p); hi = simd_max(hi, p) }
                let centre = SIMD3((lo.x + hi.x) / 2, lo.y + 0.4 * (hi.y - lo.y), (lo.z + hi.z) / 2)
                var far = [Float](repeating: 0, count: wide * high)
                for v in 0..<vc {
                    let r = point(v) - centre, l = simd_length(r)
                    guard l > 1e-5 else { continue }
                    let c = cell(r / l), i = min(Int(c.y), high - 1) * wide + Int(c.x) % wide
                    far[i] = max(far[i], l)
                }
                func around(_ t: [Float], _ x: Int, _ y: Int) -> Float {
                    var m: Float = 0
                    for dy in -1...1 { for dx in -1...1 {
                        let yy = y + dy
                        // (over a pole the neighbours are on the far side of it)
                        if yy < 0 || yy >= high { m = max(m, t[y * wide + (x + wide / 2 + dx + wide) % wide]) } else { m = max(m, t[yy * wide + (x + dx + wide) % wide]) }
                    } }
                    return m
                }
                // a direction no point of the scan lies in takes its neighbours'; then every one the farthest around it
                for _ in 0..<high where far.contains(0) {
                    let was = far
                    for y in 0..<high { for x in 0..<wide where was[y * wide + x] == 0 { far[y * wide + x] = around(was, x, y) } }
                }
                let was = far
                for y in 0..<high { for x in 0..<wide { far[y * wide + x] = max(around(was, x, y), 0.001) * 1.02 } }
                return (centre, far, far.max() ?? 0.001)
            }
        }
    }()
    /// Where in the table a direction falls: across, then down (straight up is 0).
    static func cell(_ dir: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2((atan2(dir.z, dir.x) / (2 * .pi) + 0.5) * Float(wide), acos(min(max(dir.y, -1), 1)) / .pi * Float(high))
    }
    /// How far the shape reaches that way: the farthest of the table's entries round the direction, never too little.
    static func reach(_ shape: Int, _ dir: SIMD3<Float>) -> Float {
        guard shape >= 0, shape < all.count else { return 0 }
        let c = cell(dir) - 0.5, x0 = Int(c.x.rounded(.down)), y0 = Int(c.y.rounded(.down))
        var m: Float = 0
        for dy in 0...1 { for dx in 0...1 {
            m = max(m, all[shape].far[min(max(y0 + dy, 0), high - 1) * wide + (x0 + dx + wide) % wide])
        } }
        return m
    }
    static func texture(_ device: MTLDevice) -> MTLTexture? {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .r16Float
        d.width = wide; d.height = high; d.arrayLength = all.count
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        for (n, s) in all.enumerated() {
            let half = s.far.map { Float16($0) }
            half.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, wide, high), mipmapLevel: 0, slice: n, withBytes: $0.baseAddress!, bytesPerRow: wide * 2, bytesPerImage: wide * high * 2) }
        }
        return t
    }
}

enum RockShapes {
    static let all: [(positions: [SIMD3<Float>], indices: [UInt32])] = (0..<4).compactMap { n in
        guard let url = assetURL("rock\(n)_far.mesh"), let data = try? Data(contentsOf: url), data.count >= 8 else { return nil }      // the light version: near enough, and quick
        return data.withUnsafeBytes { raw in
            let vc = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)), ic = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            guard raw.count == 8 + vc * 48 + ic * 4 else { return nil }
            let positions = (0..<vc).map { v in
                SIMD3(raw.loadUnaligned(fromByteOffset: 8 + v * 48, as: Float.self), raw.loadUnaligned(fromByteOffset: 12 + v * 48, as: Float.self),
                      raw.loadUnaligned(fromByteOffset: 16 + v * 48, as: Float.self))
            }
            let indices = (0..<ic).map { raw.loadUnaligned(fromByteOffset: 8 + vc * 48 + $0 * 4, as: UInt32.self) }
            return (positions, indices)
        }
    }
}

/// Where the wallpaper's picture files are: in the app or saver bundle, or beside a bare binary.
func assetURL(_ name: String) -> URL? {
    var dirs: [URL] = []
    if let env = ProcessInfo.processInfo.environment["FLOW_ASSETS"] { dirs.append(URL(fileURLWithPath: env)) }
    if let r = Bundle.main.resourceURL { dirs.append(r) }
    if let r = Bundle(for: Seabed.self).resourceURL { dirs.append(r) }
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    dirs.append(exe.deletingLastPathComponent().appendingPathComponent("Assets"))
    for d in dirs {
        let u = d.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: u.path) { return u }
    }
    return nil
}

/// The sea floor's pictures, for one screen size.
final class Seabed {
    static let causticSize = 1536
    static let causticVertices = 448 * 448 * 6
    static var causticIndex: MTLBuffer?           // the caustic mesh's squares, two triangles each, by their corners' numbers
    static let terrainVertices = 320 * 256 * 6
    static var sand: MTLTexture?, sandNormal: MTLTexture?
    /// Chance, worked out once: smooth noise in space for the foam (sbCloud), and three numbers a cell for the rain (sbRain).
    static var noise: MTLTexture?
    /// The rain, drawn anew for each frame while it rains (sbRainTile, sbPlumeTile).
    static let rainSize = 1024
    static var rings: MTLTexture?, plumes: MTLTexture?
    static var rainAt: Float?           // the moment they were last drawn for
    /// What is the same on every screen is drawn into the first screen's pictures, once for a moment.
    static var common: Seabed?
    static var commonAt: Float?
    var frameWhole = false              // whether `frame` holds a whole picture (then parts of it can be drawn anew)
    let foamRaw: MTLTexture
    let depthNow: MTLTexture            // the frame's own copy of the kept depth: the things that move are drawn into it
    let breakers: MTLTexture            // how deep the foam reaches over each place of the sea before the eye (sbBreakerMap)
    static let maxRocks = 1200
    static let maxCorals = 4000
    static let maxPlants = 4000
    static var plants: [Coral] = []
    static var fish: Mesh?, fishFine: Mesh?
    /// Every model of fish, as SeabedShoal's runs number them: the tetra, the finer tetra, then the reef fish, the
    /// fishing tackle, the crab and the sea horse.
    static var fishModels: [Mesh] = []
    /// The fish's shadows (see sbShoalLit), drawn every frame.
    static var shoalShadows: MTLTexture?
    static var shoalShaded = true          // whether anything is drawn in it (at first: not yet cleared)
    /// The picture before its edges are smoothed (sbSmooth).
    var frame: MTLTexture?
    /// The fish as this screen draws them this frame (SbRock, four numbers of four to a fish).
    var shoal: [MTLBuffer] = []
    var shoalTurn = 0
    /// The scanned corals: a mesh for near and a lighter one for far, and pictures.
    struct Coral { let near: Mesh, far: Mesh, tiny: Mesh, speck: Mesh, colour: MTLTexture?, normal: MTLTexture? }      // the soft animals have no pictures
    struct Mesh { let vertices: MTLBuffer, indices: MTLBuffer, count: Int }
    static var corals: [Coral] = []
    static func mesh(_ name: String, device: MTLDevice) -> Mesh? {
        guard let url = assetURL(name), let data = try? Data(contentsOf: url), data.count >= 8 else { return nil }
        let vc = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) })
        let ic = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
        guard data.count == 8 + vc * 48 + ic * 4,
              let vb = data.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress! + 8, length: vc * 48, options: .storageModeShared) }),
              let ib = data.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress! + 8 + vc * 48, length: ic * 4, options: .storageModeShared) }) else { return nil }
        return Mesh(vertices: vb, indices: ib, count: ic)
    }
    static let shadowSize = 4096
    /// The scanned rocks: vertices, indices and pictures.
    struct Rock { let near: Mesh, far: Mesh, colour: MTLTexture, normal: MTLTexture }
    static var rocks: [Rock] = []
    static var shadows: MTLTexture?
    static var shadowsOf: (sun: SIMD4<Float>, version: Int)?        // the sun and the things the shadow picture was drawn for
    let caustic: MTLTexture, causticRaw: MTLTexture, shafts: MTLTexture, shaftsRaw: MTLTexture, depth: MTLTexture, foam: MTLTexture
    /// The scenery that never moves, drawn once and kept (see sbKeep): its two pictures, and `depth` with them.
    let direct: MTLTexture, ambient: MTLTexture
    /// What the kept pictures were drawn of: the light and the water, and the rocks and corals.
    var keptOf: (light: [SIMD4<Float>], version: Int)?
    /// The things that move, as this screen draws them: all that share a mesh in one list, drawn at one go.
    struct Batch { let mesh: Mesh, places: MTLBuffer, count: Int, hulls: MTLBuffer? }
    /// A coral as the rounded shape it fills, which plants lie against: this share of its size wide (centre to edge).
    static let hullWide: Float = 0.88
    /// Everything that stands, for the things that move to lie against (the shaders' SbHull): every coral and every
    /// rock as its own shape (SolidShapes: how far its surface reaches from its middle, each way), turned and leant
    /// as it stands. A plant's heart is a plain rounded shape (`shape` -1), `half` its width along each axis.
    /// For a coral or rock `half` is the ball it fits in, `size` its scale and `at` where it stands.
    typealias Hull = (mid: SIMD3<Float>, axes: [SIMD3<Float>], half: SIMD3<Float>, bends: Float, shape: Int, size: Float, at: SIMD3<Float>)      // bends: how readily, for a plant; -1 for what stands
    static func hulls(of scene: SeabedScene, corals: [(model: Int, data: [SIMD4<Float>])]) -> [Hull] {
        let shapes = SolidShapes.all
        var all: [Hull] = corals.compactMap { c in
            let n = SolidShapes.rocks + c.model
            guard n < shapes.count else { return nil }
            let p = c.data[0], at = SIMD3(p.x, p.y, p.z), s = shapes[n]
            let axes = (0..<3).map { SIMD3(c.data[1][$0], c.data[2][$0], c.data[3][$0]) }
            let mid = at + p.w * (axes[0] * s.centre.x + axes[1] * s.centre.y + axes[2] * s.centre.z)
            return (mid, axes, SIMD3(repeating: s.most * p.w), -1, n, p.w, at)
        }
        for r in scene.rocks ?? [] where Int(r[6]) < min(SolidShapes.rocks, shapes.count) {
            let f = scene.rockFrame(r), s = shapes[Int(r[6])]
            let axes = (0..<3).map { SIMD3(f.m0[$0], f.m1[$0], f.m2[$0]) }
            let mid = f.place + f.size * (axes[0] * s.centre.x + axes[1] * s.centre.y + axes[2] * s.centre.z)
            all.append((mid, axes, SIMD3(repeating: s.most * f.size), -1, Int(r[6]), f.size, f.place))
        }
        return all
    }
    /// How deep `p` is in a coral or rock: under 1 inside it (0 at its middle), 1 on its surface, more outside.
    static func depth(of p: SIMD3<Float>, in h: Hull) -> Float {
        let r = p - h.mid, l = SIMD3(simd_dot(h.axes[0], r), simd_dot(h.axes[1], r), simd_dot(h.axes[2], r)) / h.size
        let far = simd_length(l)
        guard far > 1e-5 else { return 0 }
        return far / SolidShapes.reach(h.shape, l / far)
    }
    /// The hearts of the plants' tufts, which their neighbours' blades go round: a grass's narrow, a seaweed's wider.
    static func hearts(of plants: [(model: Int, data: [SIMD4<Float>])]) -> [Hull] {
        let wide: [Float] = [0.20, 0.20, 0.32, 0.34, 0.34, 0.36, 0.38, 0.09], bends: [Float] = [0.40, 0.50, 0.30, 0.36, 0.22, 0.05, 0.06, 0.15]      // (as the shader's `sway`)
        return plants.map { c in
            // (a kelp's: only the foot of its bundle of stipes, which the low plants round it meet)
            let p = c.data[0], kind = min(max(Int(c.data[1].w), 0), 7), tall = (kind == 7 ? 0.22 : 0.45 * SeabedScene.plantHeights[kind]) * p.w
            return (SIMD3(p.x, p.y + tall, p.z), [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)], SIMD3(wide[kind] * p.w, tall, wide[kind] * p.w), bends[kind], -1, p.w, SIMD3(p.x, p.y, p.z))
        }
    }
    /// The eight nearest a plant or soft animal that it could reach, as its shader takes them (fewer: the rest nought):
    /// up to six of what stands, the rest neighbouring plants. Not the one it is itself, nor one it is rooted on or in.
    static let hullsEach = 8
    static func hulls(for thing: [SIMD4<Float>], among standing: [Hull], plants: [Hull] = []) -> [SIMD4<Float>] {
        let at = SIMD3(thing[0].x, thing[0].y, thing[0].z), reach = thing[0].w * 2.2
        func nearest(_ all: [Hull], _ reach: Float, _ most: Int) -> [Hull] {
            var near: [(Float, Hull)] = []
            for h in all {
                let r = at - h.mid, far = h.half.max() + reach
                guard abs(r.x) < far, abs(r.z) < far, simd_length(r) < far, simd_distance(h.at, at) > 1e-4 else { continue }
                if h.shape >= 0 {
                    let deep = depth(of: at, in: h)
                    guard deep >= 1.0 else { continue }        // (what it grows on, or in: it lies on that by never bending below its own foot)
                    let gap = simd_length(r) * (1 - 1 / max(deep, 0.01))        // how far its root is from the surface, along the line from the middle
                    guard gap < reach else { continue }
                    near.append((gap, h))
                } else {
                    let d = SIMD3(simd_dot(h.axes[0], r), simd_dot(h.axes[1], r), simd_dot(h.axes[2], r)) / simd_max(h.half, SIMD3(repeating: 0.001))
                    guard simd_length(d) > 1.04 else { continue }
                    near.append((simd_length(r) - h.half.max(), h))
                }
            }
            return near.sorted { $0.0 < $1.0 }.prefix(most).map { $0.1 }
        }
        let solid = nearest(standing, reach, 6)
        var out: [SIMD4<Float>] = []
        for h in solid + nearest(plants, thing[0].w * 1.6, hullsEach - solid.count) {
            if h.shape >= 0 {
                out += [SIMD4(h.mid, 10 + Float(h.shape)), SIMD4(h.axes[0], h.size), SIMD4(h.axes[1], h.half.x), SIMD4(h.axes[2], h.size)]
            } else {
                out += [SIMD4(h.mid, h.bends < 0 ? 1 : 2 + h.bends), SIMD4(h.axes[0], h.half.x), SIMD4(h.axes[1], h.half.y), SIMD4(h.axes[2], h.half.z)]
            }
        }
        while out.count < 4 * hullsEach { out.append(.zero) }
        return out
    }
    /// The shapes of the rocks and corals, for the shaders: a layer for each (see SolidShapes).
    static var shapes: MTLTexture?
    var batches: (version: Int, soft: [Batch], plants: [Batch])?

    /// Lets go of everything loaded and drawn for the sea floor (a few gigabytes): while a film of it plays, none of
    /// it is used. It is all loaded again the next time a sea floor is made.
    static func forget() {
        sand = nil; sandNormal = nil; causticIndex = nil; noise = nil; rings = nil; plumes = nil
        rocks = []; corals = []; plants = []; fish = nil; fishFine = nil; fishModels = []; shapes = nil
        shadows = nil; shadowsOf = nil; shoalShadows = nil; shoalShaded = true
        common = nil; commonAt = nil; rainAt = nil
    }

    init?(device: MTLDevice, width: Int, height: Int) {
        if Seabed.sand == nil {
            let loader = MTKTextureLoader(device: device)
            func load(_ name: String, srgb: Bool) -> MTLTexture? {
                guard let url = assetURL(name) else { NSLog("FlowWallpaper: missing %@", name); return nil }
                return try? loader.newTexture(URL: url, options: [.SRGB: srgb, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue])
            }
            var squares = [UInt32](repeating: 0, count: Seabed.causticVertices)
            for j in 0..<448 {
                for i in 0..<448 {
                    let a = UInt32(j * 449 + i), b = a + 449, at = (j * 448 + i) * 6
                    squares[at] = a; squares[at + 1] = a + 1; squares[at + 2] = b; squares[at + 3] = a + 1; squares[at + 4] = b + 1; squares[at + 5] = b
                }
            }
            Seabed.causticIndex = squares.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
            let nd = MTLTextureDescriptor()
            nd.textureType = .type3D
            nd.pixelFormat = .r16Unorm
            nd.width = 64; nd.height = 64; nd.depth = 64
            if let t = device.makeTexture(descriptor: nd) {
                let v = (0..<64 * 64 * 64).map { _ in UInt16(truncatingIfNeeded: next()) }
                v.withUnsafeBytes { t.replace(region: MTLRegionMake3D(0, 0, 0, 64, 64, 64), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: 128, bytesPerImage: 128 * 64) }
                Seabed.noise = t
            }
            let rd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: Seabed.rainSize, height: Seabed.rainSize, mipmapped: true)
            rd.mipmapLevelCount = 7           // smaller than that it is all one grey, and each level costs a pass a frame
            rd.usage = [.renderTarget, .shaderRead]
            rd.storageMode = .private
            Seabed.rings = device.makeTexture(descriptor: rd)
            let pd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Seabed.rainSize, height: Seabed.rainSize, mipmapped: false)
            pd.textureType = .type2DArray
            pd.arrayLength = 8
            pd.usage = [.renderTarget, .shaderRead]
            pd.storageMode = .private
            Seabed.plumes = device.makeTexture(descriptor: pd)
            Seabed.sand = load("sand_diff.jpg", srgb: true)
            Seabed.sandNormal = load("sand_nor.jpg", srgb: false)
            for n in 0..<4 {
                guard let near = Seabed.mesh("rock\(n).mesh", device: device), let far = Seabed.mesh("rock\(n)_far.mesh", device: device),
                      let colour = load("rock\(n)_diff.jpg", srgb: true), let normal = load("rock\(n)_nor.jpg", srgb: false) else { continue }
                Seabed.rocks.append(Rock(near: near, far: far, colour: colour, normal: normal))
            }
            for n in 0..<SeabedScene.coralHeights.count {
                guard let near = Seabed.mesh("coral\(n).mesh", device: device), let far = Seabed.mesh("coral\(n)_far.mesh", device: device),
                      let tiny = Seabed.mesh("coral\(n)_tiny.mesh", device: device),
                      let speck = Seabed.mesh("coral\(n)_speck.mesh", device: device) else { break }
                let soft = n >= SeabedScene.softFrom
                let colour = soft ? nil : load("coral\(n)_diff.jpg", srgb: true), normal = soft ? nil : load("coral\(n)_nor.jpg", srgb: false)
                guard soft || (colour != nil && normal != nil) else { break }
                Seabed.corals.append(Coral(near: near, far: far, tiny: tiny, speck: speck, colour: colour, normal: normal))
            }
            for n in 0..<SeabedScene.plantHeights.count {
                guard let near = Seabed.mesh("plant\(n).mesh", device: device), let far = Seabed.mesh("plant\(n)_far.mesh", device: device),
                      let tiny = Seabed.mesh("plant\(n)_tiny.mesh", device: device),
                      let speck = Seabed.mesh("plant\(n)_speck.mesh", device: device) else { break }
                Seabed.plants.append(Coral(near: near, far: far, tiny: tiny, speck: speck, colour: nil, normal: nil))
            }
            Seabed.fish = Seabed.mesh("fish0.mesh", device: device)
            Seabed.fishFine = Seabed.mesh("fish1.mesh", device: device)
            Seabed.fishModels = [Seabed.fish, Seabed.fishFine ?? Seabed.fish].compactMap { $0 }
                + (1...SeabedShoal.reef.count).compactMap { Seabed.mesh("reef\($0).mesh", device: device) }
                + (0..<SeabedShoal.tackle).compactMap { Seabed.mesh("tackle\($0).mesh", device: device) }
                + (0..<SeabedShoal.crabModels).compactMap { Seabed.mesh("crab\($0).mesh", device: device) }
                + (0..<SeabedShoal.horseModels).compactMap { Seabed.mesh("seahorse\($0).mesh", device: device) }
            Seabed.shapes = SolidShapes.texture(device)
            let hd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth16Unorm, width: Seabed.shadowSize, height: Seabed.shadowSize, mipmapped: false)
            hd.usage = [.renderTarget, .shaderRead]
            hd.storageMode = .private
            Seabed.shadows = device.makeTexture(descriptor: hd)
            let fd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth16Unorm, width: 4096, height: 4096, mipmapped: false)
            fd.usage = [.renderTarget, .shaderRead]
            fd.storageMode = .private
            Seabed.shoalShadows = device.makeTexture(descriptor: fd)
        }
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Seabed.causticSize, height: Seabed.causticSize, mipmapped: true)
        cd.mipmapLevelCount = 7
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .private
        let crd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: Seabed.causticSize, height: Seabed.causticSize, mipmapped: false)
        crd.usage = [.renderTarget, .shaderRead]
        crd.storageMode = .private
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: max(1, width / 8), height: max(1, height / 8), mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: max(1, width), height: max(1, height), mipmapped: false)
        dd.usage = [.renderTarget]
        dd.storageMode = .private
        let fd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, width / 4), height: max(1, height / 4), mipmapped: false)
        fd.usage = [.renderTarget, .shaderRead]
        fd.storageMode = .private
        let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: 1024, height: 584, mipmapped: false)
        bd.usage = [.renderTarget, .shaderRead]
        bd.storageMode = .private
        let kd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, width), height: max(1, height), mipmapped: false)
        kd.usage = [.renderTarget, .shaderRead]
        kd.storageMode = .private
        guard Seabed.sand != nil, Seabed.sandNormal != nil, let c = device.makeTexture(descriptor: cd), let cr = device.makeTexture(descriptor: crd), let s = device.makeTexture(descriptor: sd), let sr = device.makeTexture(descriptor: sd),
              let d = device.makeTexture(descriptor: dd), let f = device.makeTexture(descriptor: fd), let fr = device.makeTexture(descriptor: fd),
              let k1 = device.makeTexture(descriptor: kd), let k2 = device.makeTexture(descriptor: kd), let br = device.makeTexture(descriptor: bd) else { return nil }
        guard let dn = device.makeTexture(descriptor: dd) else { return nil }
        breakers = br; depthNow = dn
        caustic = c; causticRaw = cr; shafts = s; shaftsRaw = sr; depth = d; foam = f; foamRaw = fr; direct = k1; ambient = k2
    }
}
