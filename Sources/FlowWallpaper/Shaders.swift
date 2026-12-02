// Metal source, compiled once at launch. Every particle is computed on the GPU
// from its instance id and the time: the CPU only sends one small uniform per frame.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float time;
    float aspect;     // width / height
    float heightPx;   // drawable height in pixels
    uint  count;      // particles drawn
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
    float4 color;     // rgb, alpha
    float  edge;      // > 0: disc with this AA edge width; < 0: soft haze
};

static uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
static float rnd(uint id, uint k) { return float(pcg(pcg(id) + k * 0x9E3779B9u)) * (1.0 / 4294967295.0); }
static float gauss(uint id, uint k) {
    float a = max(rnd(id, k), 1e-6), b = rnd(id, k + 1u);
    return sqrt(-2.0 * log(a)) * cos(6.2831853 * b);
}

// The band's spine in screen uv (x right, y down), from off-screen top right
// to off-screen bottom left. Catmull-Rom through these points.
constant float2 P[13] = {
    float2(0.990, -0.180), float2(0.972, -0.020), float2(0.945, 0.180),
    float2(0.895, 0.345), float2(0.800, 0.460), float2(0.660, 0.520),
    float2(0.500, 0.520), float2(0.370, 0.515), float2(0.240, 0.565),
    float2(0.130, 0.670), float2(0.050, 0.840), float2(-0.010, 1.040),
    float2(-0.090, 1.220)
};

static float2 ctrl(int i, float time) {
    // slow breathing of the whole ribbon
    float ph = float(i) * 0.9;
    float amp = 0.004 + 0.0025 * float(i);
    return P[i] + amp * float2(sin(time * 0.050 + ph), cos(time * 0.037 + ph * 1.3));
}

static float2 spine(float t, float time, thread float2 &tan) {
    float f = clamp(t, 0.0, 0.99999) * 10.0;
    int i = int(f);
    float u = f - float(i);
    float2 a = ctrl(i, time), b = ctrl(i + 1, time), c = ctrl(i + 2, time), d = ctrl(i + 3, time);
    float2 c1 = -a + c, c2 = 2.0 * a - 5.0 * b + 4.0 * c - d, c3 = -a + 3.0 * b - 3.0 * c + d;
    tan = 0.5 * (c1 + 2.0 * c2 * u + 3.0 * c3 * u * u);
    return 0.5 * (2.0 * b + c1 * u + c2 * u * u + c3 * u * u * u);
}

vertex VOut particleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant Uniforms &U [[buffer(0)]]) {
    float2 corner = float2((vid & 1u) ? 1.0 : -1.0, (vid & 2u) ? 1.0 : -1.0);

    float r0 = rnd(iid, 0u), r1 = rnd(iid, 1u), r2 = rnd(iid, 2u), r3 = rnd(iid, 3u);
    float kindSel = (float(iid) + 0.5) / float(U.count);         // kinds are ranges of ids: the haze is drawn apart
    int kind = kindSel < 0.42 ? 0 : (kindSel < 0.993 ? 1 : 2);   // 0 core, 1 halo, 2 haze

    // Flow: linear phase, warped so particles start far (small, dense, slow)
    // and speed up as they come towards the viewer.
    float speed = 0.0105 * (0.8 + 0.4 * r1);
    float lin = fract(r0 + U.time * speed);
    float t = pow(lin, 1.45);

    float2 tan;
    float2 c = spine(t, U.time, tan);
    float2 tanH = normalize(float2(tan.x * U.aspect, tan.y));   // in height units
    float2 nrm = float2(-tanH.y, tanH.x);                         // points up-left of the flow

    float g = gauss(iid, 5u);
    float along = gauss(iid, 7u);
    float near = t;                         // 0 far (top right) .. 1 near (bottom left)
    float mid = exp(-((t - 0.55) / 0.25) * ((t - 0.55) / 0.25));

    float off, width;
    float3 col;
    float alpha, radius;

    float3 peach  = float3(1.00, 0.74, 0.60);
    float3 rose   = float3(0.86, 0.56, 0.78);
    float3 violet = float3(0.46, 0.34, 0.98);
    float3 indigo = float3(0.33, 0.25, 0.86);

    if (kind == 0) {
        width = mix(0.005, 0.048, pow(near, 1.15));
        off = g * width;
        col = mix(peach, rose, smoothstep(0.5, 1.7, abs(g)));
        col = mix(col, float3(1.0, 0.86, 0.80), 0.35 * (1.0 - smoothstep(0.0, 0.25, t)));
        alpha = 0.60 * mix(1.0, 0.55, near) * (1.0 + 1.6 * (1.0 - smoothstep(0.0, 0.30, t)));
        radius = mix(0.00075, 0.0040, pow(near, 1.6)) * (0.55 + 0.9 * r2 * r2);
    } else if (kind == 1) {
        width = mix(0.030, 0.26, pow(near, 1.0));
        float gg = g;
        if (gg > 0.0) gg *= mix(0.75, 1.7, mid);              // more cloud above the middle of the band
        off = gg * width;
        float fr = abs(g);
        col = mix(rose, violet, smoothstep(0.05, 0.55, fr));
        col = mix(col, indigo, r3 * 0.6);
        alpha = 0.42 * (1.0 - 0.45 * smoothstep(1.0, 2.5, fr));
        radius = mix(0.00070, 0.0042, pow(near, 1.4)) * (0.5 + 1.0 * r2 * r2);
        if (r3 > 0.965) { radius *= 2.4; alpha *= 0.55; }  // a few large bokeh discs
    } else {
        width = mix(0.012, 0.12, near);
        off = g * width;
        col = mix(peach, violet, smoothstep(0.0, 1.5, abs(g)) * 0.7 + 0.3 * smoothstep(0.2, 0.7, t));
        alpha = 0.040 * (1.0 + 2.5 * (1.0 - smoothstep(0.0, 0.3, t)));
        radius = mix(0.016, 0.045, near) * (0.7 + 0.6 * r2);
    }

    // drift and shimmer
    off += 0.0035 * (0.3 + near) * sin(U.time * 0.45 + r1 * 40.0);
    float2 o = nrm * off + tanH * along * width * 0.35;
    float2 center = c + float2(o.x / U.aspect, o.y);

    float rpx = radius * U.heightPx;
    if (kind != 2) {
        alpha *= 0.72 + 0.28 * sin(U.time * (0.8 + 2.5 * r3) + r2 * 60.0);
        if (rpx < 1.0) { alpha *= rpx; rpx = 1.0; }        // keep sub-pixel dots stable
    }
    // fade in/out at the ends of the path
    alpha *= smoothstep(0.0, 0.02, lin) * (1.0 - smoothstep(0.96, 1.0, lin));

    float quad = rpx + 1.0;                                 // one pixel margin for AA
    float2 clip = float2(center.x * 2.0 - 1.0, 1.0 - center.y * 2.0);
    float s = quad / U.heightPx * 2.0;
    clip += corner * float2(s / U.aspect, s);

    VOut out;
    out.pos = float4(clip, 0.0, 1.0);
    out.uv = corner * (quad / rpx);
    out.color = float4(col, alpha);
    out.edge = kind == 2 ? -1.0 : min(1.0, 1.4 / rpx);
    return out;
}

fragment float4 particleFragment(VOut in [[stage_in]]) {
    float d = length(in.uv);
    float a;
    if (in.edge > 0.0) {
        a = 1.0 - smoothstep(1.0 - in.edge, 1.0, d);
        a *= 0.82 + 0.18 * smoothstep(0.4, 0.95, d);      // faint bokeh rim
    } else {
        if (d > 1.0) discard_fragment();
        a = exp(-d * d * 3.5) * (1.0 - d);
    }
    float k = in.color.a * a;
    return float4(in.color.rgb * k, k);
}

// The soft haze is drawn into a quarter-size picture and laid over the dots with this.
struct BlitOut { float4 pos [[position]]; float2 uv; };
vertex BlitOut blitVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    BlitOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}
fragment float4 blitFragment(BlitOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return tex.sample(s, in.uv);
}
"""
