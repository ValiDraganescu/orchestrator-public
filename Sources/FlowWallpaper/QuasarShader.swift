// The quasar wallpaper. Appended after `nebulaShaderSource`, whose noise it shares.
//
// A galaxy seen almost edge-on, lying from the upper left to the lower right, with a dark
// dust lane and a blazing core. Two outflows of hot gas leave the core at right angles to
// the disc: a tighter, brighter one to the upper right and a ragged red one to the lower left.
let quasarShaderSource = """

// How far the picture is spread for a wide screen: 0 on a laptop, 1 on an ultrawide.
static float qsWide(float aspect) { return smoothstep(1.8, 3.2, aspect); }
constant float qsTilt = 1.27;       // its inclination: nearly edge-on

// From the galaxy's own frame (x along the disc, y along the outflows) to the screen.
// The disc's angle on screen flattens on a wide screen, so that the disc runs across it.
static float2 qsRot(float2 q, float wide) {
    float pa = mix(-0.75, -0.30, wide);
    float c = cos(pa), s = sin(pa);
    return float2(q.x * c - q.y * s, q.x * s + q.y * c);
}

// How much the dust lane, in front of the near side of the disc, dims a point.
static float qsLane(float2 q) {
    float band = exp(-(q.y + 0.030) * (q.y + 0.030) / (0.017 * 0.017));
    float clumps = 0.45 + 0.75 * smoothstep(0.25, 0.65, hhFbm(float2(q.x * 16.0, q.y * 50.0)));
    return 1.0 - clamp(band * clumps, 0.0, 0.93) * (1.0 - smoothstep(0.55, 0.95, abs(q.x)));
}

vertex VOut quasarVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float sel = (float(iid) + 0.5) / float(U.count);     // kinds are ranges of ids; the haze comes last
    if (sel < 0.06) return starField(iid, corner, U, float3(0.75, 0.80, 1.0), 1.0);

    float t = U.time;
    float S = clamp(U.aspect / 1.6, 1.0, 1.2);
    float H = U.heightPx * S;
    float u0 = rnd(iid, 0u), u1 = rnd(iid, 1u), u2 = rnd(iid, 2u), u3 = rnd(iid, 3u);
    float twinkle = 0.78 + 0.22 * sin(t * (0.5 + 2.0 * u3) + u2 * 60.0);
    float ct = cos(qsTilt), st = sin(qsTilt);
    float wide = qsWide(U.aspect);
    float DS = mix(1.0, 1.75, wide);                     // the disc's length on a wide screen

    float2 q; float3 col; float a; float rpx = H * (0.00055 + 0.0012 * u3 * u3);
    float2 dir = float2(1, 0); float stretch = 1.0; bool haze = false;

    if (sel < 0.15) {
        // the core: a small, dense, white-hot bulge
        float3 g = float3(gauss(iid, 5u), gauss(iid, 7u), gauss(iid, 9u)) * 0.030 * (0.25 + 1.3 * u2 * u2);
        q = float2(g.x, g.y * ct + g.z * st * 0.8);
        float d = length(g) / 0.03;
        col = mix(float3(1.0, 0.97, 1.0), float3(0.80, 0.72, 1.0), smoothstep(0.2, 1.6, d));
        a = 0.50 * exp(-d * 0.8) * (0.9 + 0.1 * sin(t * 1.3 + u0 * 30.0)) * qsLane(q) * twinkle;
    } else if (sel < 0.62) {
        // the disc: blue-violet stars in two wound arms, turning slowly
        float r = min(0.05 + 0.27 * -log(1.0 - 0.97 * u0), 1.2);
        float th;
        if (u1 < 0.65) th = floor(u2 * 2.0) * 3.14159 + 2.0 * log(r / 0.08) + gauss(iid, 11u) * (0.22 + 0.04 / r);
        else th = u2 * 6.28318;
        th += t * 0.012 * pow(0.25 / max(r, 0.08), 0.6);
        float z = gauss(iid, 13u) * (0.006 + 0.013 * r);
        q = float2(r * cos(th) * DS, r * sin(th) * ct * mix(1.0, 1.25, wide) + z * st);
        col = mix(float3(0.86, 0.82, 1.0), float3(0.44, 0.46, 1.0), smoothstep(0.05, 0.35, r));
        col = mix(col, float3(0.30, 0.24, 0.80), smoothstep(0.4, 1.1, r));
        if (u3 > 0.99) { col = float3(1.0, 0.55, 0.75); rpx *= 1.4; }           // star-forming knots
        a = 0.85 * (1.0 - smoothstep(0.65, 1.2, r)) * qsLane(float2(q.x / DS, q.y)) * twinkle * mix(1.0, 1.6, wide);
        rpx *= mix(1.0, 1.25, wide);
    } else if (sel < 0.965) {
        // the outflows: gas streaming away from the core, widening and cooling as it goes
        float side = u1 < 0.56 ? 1.0 : -1.0;
        float L = side > 0.0 ? 0.82 : 0.64;
        float lin = fract(u0 + t * 0.016 * (0.7 + 0.6 * u2));
        float f = pow(lin, 1.25);
        float s = L * f;
        float width = (0.010 + s * (side > 0.0 ? 0.17 : 0.30)) * mix(1.0, 1.9, wide);
        float g = gauss(iid, 5u);
        float lat = g * width * 0.5 + 0.22 * width * sin(s * 18.0 - t * 0.3 + floor(u3 * 5.0) * 1.3);
        float fil = hhFbm(float2(s * 9.0 - t * 0.02 + side * 7.0, lat / width * 3.0 + side * 3.0));
        a = (0.25 + 1.5 * smoothstep(0.30, 0.70, fil)) * exp(-g * g * 0.25);
        if (side < 0.0) a *= 1.5 * smoothstep(0.30, 0.62, hhFbm(float2(s * 6.0 + 3.0, lat * 16.0)));   // torn into shreds
        a *= (side > 0.0 ? 0.75 : 0.62) * smoothstep(0.0, 0.03, lin) * (1.0 - smoothstep(0.55, 1.0, lin)) * twinkle;
        float3 hot = float3(1.0, 0.90, 0.97), pink = float3(1.0, 0.45, 0.62), ember = float3(1.0, 0.30, 0.10);
        col = mix(hot, pink, smoothstep(0.0, side > 0.0 ? 0.30 : 0.15, f));
        col = mix(col, ember, smoothstep(side > 0.0 ? 0.40 : 0.25, 0.95, f + 0.15 * (fil - 0.5)));
        q = float2(lat, side * (0.012 + s));
        dir = qsRot(normalize(float2(lat * 0.6 / max(s, 0.02), side)), wide);
        stretch = 2.6;
        rpx = H * (0.00050 + 0.0010 * u3 * u3);
        if (u3 > 0.995) {                                                       // bright knots in the flow
            rpx = H * (0.0015 + 0.0022 * u2); stretch = 1.0;
            col = mix(float3(1.0, 0.80, 0.90), col, 0.35);
            a = 0.85 * smoothstep(0.02, 0.10, lin) * (1.0 - smoothstep(0.6, 1.0, lin));
        }
    } else {
        haze = true;
        float pick = rnd(iid, 30u);
        if (pick < 0.22) {
            // the glare of the core
            q = float2(gauss(iid, 5u), gauss(iid, 7u)) * 0.022;
            rpx = H * (0.02 + 0.05 * u3);
            col = float3(0.88, 0.84, 1.0);
            a = 0.012 * (0.9 + 0.1 * sin(t * 0.9 + u0 * 20.0));
        } else if (pick < 0.62) {
            float side = u1 < 0.56 ? 1.0 : -1.0;
            float L = side > 0.0 ? 0.82 : 0.64;
            float f = pow(u0, 1.3);
            float s = L * f;
            q = float2(gauss(iid, 5u) * (0.010 + s * 0.12) * mix(1.0, 1.9, wide), side * (0.012 + s));
            rpx = H * (0.018 + 0.035 * f + 0.01 * u3);
            col = mix(float3(1.0, 0.70, 0.85), float3(1.0, 0.25, 0.14), smoothstep(0.1, 0.9, f));
            a = 0.050 * (1.0 - f) * (side > 0.0 ? 1.0 : 0.7);
        } else {
            q = float2(gauss(iid, 5u) * 0.36 * DS, gauss(iid, 7u) * 0.035 + 0.012);
            rpx = H * (0.02 + 0.035 * u3);
            col = float3(0.36, 0.40, 1.0);
            a = 0.016 * mix(1.0, 1.5, wide);
        }
    }
    return emit(corner, qsRot(q, wide) * S, rpx, dir, stretch, col, a, haze, U);
}
"""
