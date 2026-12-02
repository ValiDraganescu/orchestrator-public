// The Horsehead Nebula wallpaper. Appended after `sceneShaderSource`, whose helpers it shares.
//
// The picture is laid out in the pixels of a 2048 x 1368 reference photograph and converted
// to height units. Glowing red gas lies to the upper left of a long edge; the cloud below
// and right of it is dark, and the horse's head is a dark shape standing up from that edge.
let nebulaShaderSource = """

static float2 hhPx(float2 px) { return float2(px.x - 1024.0, 684.0 - px.y) / 1368.0; }

// The edge of the dark cloud, from below the screen at the left up to the far right.
// Walking along it, the glowing gas is on the left.
constant float2 HH[18] = {
    float2(480, 2000), float2(505, 1640), float2(522, 1380), float2(532, 1160), float2(556, 1000),
    float2(630, 890), float2(770, 818), float2(885, 768), float2(990, 700), float2(1100, 618),
    float2(1200, 498), float2(1320, 362), float2(1480, 258), float2(1660, 200), float2(1880, 150),
    float2(2250, 80), float2(2900, -30), float2(3700, -170)
};

static float2 hhSpine(float t, thread float2 &tan) {
    float f = clamp(t, 0.0, 0.99999) * 15.0;
    int i = int(f);
    float u = f - float(i);
    float2 a = hhPx(HH[i]), b = hhPx(HH[i + 1]), c = hhPx(HH[i + 2]), d = hhPx(HH[i + 3]);
    float2 c1 = -a + c, c2 = 2.0 * a - 5.0 * b + 4.0 * c - d, c3 = -a + 3.0 * b - 3.0 * c + d;
    tan = 0.5 * (c1 + 2.0 * c2 * u + 3.0 * c3 * u * u);
    return 0.5 * (2.0 * b + c1 * u + c2 * u * u + c3 * u * u * u);
}

static float hhCapsule(float2 p, float2 a, float2 b, float r) {
    float2 pa = p - a, ba = b - a;
    return length(pa - ba * clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0)) - r;
}
static float hhSmin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}
// Distance (height units) outside the horse's head; negative inside it.
static float hhHead(float2 p) {
    float2 q = float2(p.x * 1368.0 + 1024.0, 684.0 - p.y * 1368.0);
    q = float2(1070, 700) + (q - float2(1070, 700)) / 1.55;      // drawn larger than life
    float d = length(q - float2(1032, 614)) - 40.0;                                   // crown
    d = hhSmin(d, hhCapsule(q, float2(1012, 610), float2(984, 628), 25.0), 10.0);     // forehead
    d = hhSmin(d, hhCapsule(q, float2(980, 632), float2(972, 652), 13.0), 6.0);       // muzzle
    d = hhSmin(d, hhCapsule(q, float2(1050, 640), float2(1068, 700), 44.0), 14.0);    // neck
    d = hhSmin(d, hhCapsule(q, float2(1010, 735), float2(1150, 690), 52.0), 20.0);    // shoulders
    return d * 1.55 / 1368.0;
}

static float hhHash(int2 c) {
    return float(pcg(uint(c.x) * 73856093u ^ uint(c.y) * 19349663u)) * (1.0 / 4294967295.0);
}
static float hhNoise(float2 p) {
    float2 fl = floor(p), f = p - fl;
    int2 i = int2(fl);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hhHash(i), hhHash(i + int2(1, 0)), f.x),
               mix(hhHash(i + int2(0, 1)), hhHash(i + int2(1, 1)), f.x), f.y);
}
static float hhFbm(float2 p) {
    return 0.5 * hhNoise(p) + 0.3 * hhNoise(p * 2.13 + 17.0) + 0.2 * hhNoise(p * 4.31 + 41.0);
}

// The bright stars of the photograph: position (px), size, colour, share of the particles.
constant float4 hhStars[8] = {          // x, y, radius px, weight (cumulative)
    float4(355, 1100, 30, 0.30), float4(960, 1020, 46, 0.55), float4(1345, 128, 9, 0.63),
    float4(1707, 358, 9, 0.71), float4(818, 458, 7, 0.78), float4(855, 800, 7, 0.85),
    float4(1330, 365, 7, 0.92), float4(1648, 522, 7, 1.0)
};

vertex VOut nebulaVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    // kinds are ranges of ids, the haze last (it is drawn apart, at a quarter of the size)
    float ord = (float(iid) + 0.5) / float(U.count);
    float sel; bool flameHaze = false;
    if (ord >= 0.972) {
        float pick = rnd(iid, 30u);
        sel = pick < 0.50 ? 0.93 : (pick < 0.85 ? 0.945 : 0.96);
        flameHaze = true;
    } else if (ord < 0.078) sel = ord;
    else if (ord < 0.125) sel = 0.96;                                   // the Flame Nebula's dots
    else sel = 0.078 + (ord - 0.125) / 0.847 * 0.847;
    if (sel < 0.07) {
        VOut s = starField(iid, corner, U, float3(1.0, 0.86, 0.80), 1.0);
        if (rnd(iid, 26u) < 0.3) s.color.rgb = float3(1.0, 0.45, 0.35);        // red field stars
        return s;
    }

    float t = U.time;
    float S = clamp(U.aspect / 1.6, 1.0, 1.22);            // wide screens: a larger picture
    float H = U.heightPx * S;            // dots grow with the picture
    float u0 = rnd(iid, 0u), u1 = rnd(iid, 1u), u2 = rnd(iid, 2u), u3 = rnd(iid, 3u);
    float twinkle = 0.75 + 0.25 * sin(t * (0.5 + 2.0 * u3) + u2 * 60.0);

    if (sel < 0.078) {
        // a bright star: a tight swarm of dots, a soft glow, and for the largest two spikes
        int k = 0;
        while (k < 7 && u0 > hhStars[k].w) k++;
        float4 st = hhStars[k];
        float2 c = hhPx(st.xy);
        float r = st.z / 1368.0;
        float3 col = k == 1 ? float3(0.30, 0.62, 1.0) : float3(0.80, 0.90, 1.0);
        if (u1 < 0.12) {
            float a = (k == 1 ? 0.035 : 0.05) * (0.8 + 0.2 * sin(t * 0.3 + u2 * 9.0));
            return emit(corner, c * S, r * (1.5 + 2.5 * u2) * H, float2(1, 0), 1.0, col, a, true, U);
        }
        float2 o = float2(gauss(iid, 5u), gauss(iid, 7u)) * r * (k == 1 ? 0.9 : 0.45) * (0.3 + u2);
        float a = 0.5 * exp(-length(o) / r * 1.2) * twinkle;
        if (k == 0 && u1 > 0.72) {                                  // diffraction spikes
            float2 dir = u1 > 0.86 ? float2(0.20, -0.98) : float2(0.98, 0.20);
            o = dir * gauss(iid, 9u) * r * 2.2; a = 0.35 * exp(-length(o) / r * 0.7) * twinkle;
        }
        if (k == 1) { a *= 0.6; if (u1 > 0.9) { o *= 0.12; col = float3(1.0, 0.8, 0.7); a = 0.6; } }
        return emit(corner, (c + o) * S, H * (0.0006 + 0.0010 * u3 * u3), float2(1, 0), 1.0, col, a, false, U);
    }

    if (sel > 0.95) {
        // the Flame Nebula's corner at the lower left: orange-red, with dark lanes
        float2 o = float2(gauss(iid, 5u) * 0.125, gauss(iid, 7u) * 0.075);
        float2 p = hhPx(float2(400, 1330)) + o;
        float lanes = hhFbm(p * 16.0 + float2(t * 0.006, 0.0));
        float a = 0.42 * smoothstep(0.30, 0.62, lanes) * exp(-dot(o, o) * 18.0) * twinkle;
        float3 col = mix(float3(1.0, 0.16, 0.06), float3(1.0, 0.58, 0.20), smoothstep(0.35, 0.8, lanes));
        bool hz = flameHaze;
        if (hz) a = 0.035 * exp(-dot(o, o) * 30.0);
        return emit(corner, p * S, hz ? H * 0.035 : H * (0.0006 + 0.0012 * u3 * u3), float2(1, 0), 1.0, col, a, hz, U);
    }

    // gas along the edge: it drifts slowly up the edge, towards the upper right
    float lin = fract(u0 + t * 0.0016 * (0.6 + 0.8 * u1));
    float2 tan;
    float2 c = hhSpine(lin, tan);
    float2 dir = normalize(tan);
    float2 nrm = float2(-dir.y, dir.x);                    // into the glowing gas
    float sArc = lin * 15.0;
    float ends = smoothstep(0.0, 0.03, lin) * (1.0 - smoothstep(0.95, 1.0, lin));
    float dens = clamp(length(tan) / 0.1, 0.5, 2.5);       // even out the uneven spacing of the spline

    float d, a, rpx; float3 col; bool haze = false;
    float3 salmon = float3(1.0, 0.40, 0.30), red = float3(1.0, 0.08, 0.09);
    float3 magenta = float3(0.62, 0.07, 0.42), blue = float3(0.16, 0.26, 0.80);
    if (sel < 0.36) {
        // the bright ridge, in thin strands that follow the edge
        d = -log(1.0 - 0.98 * u2) * 0.022 + 0.0015;
        float strand = hhFbm(float2(sArc * 5.0, d * 140.0 + t * 0.004));
        a = 0.60 * (0.35 + 1.3 * smoothstep(0.25, 0.75, strand)) * exp(-d * 8.0);
        col = mix(salmon, red, smoothstep(0.0, 0.06, d));
        rpx = H * (0.00055 + 0.0011 * u3 * u3);
    } else if (sel < 0.44) {
        // dust inside the dark cloud: faint brown near the edge, cold blue further in
        d = -(0.012 + 0.55 * pow(u2, 1.3));
        float2 q = c + nrm * d;
        float cloud = hhFbm(q * 4.0 + float2(-t * 0.002, t * 0.001));
        a = 0.50 * smoothstep(0.38, 0.75, cloud) * exp(d * 2.2);
        col = mix(float3(0.55, 0.26, 0.12), float3(0.14, 0.30, 0.45), smoothstep(0.03, 0.30, -d));
        rpx = H * (0.0005 + 0.0010 * u3 * u3);
    } else if (sel < 0.925) {
        // the wide glow behind it, in clouds and wisps: red, then magenta, blue at its far fringe
        d = 0.012 + 0.60 * pow(u2, 1.35);
        float2 q = c + nrm * d;
        float cloud = hhFbm(q * 3.2 + float2(t * 0.0025, -t * 0.0015));
        float wisp = hhFbm(float2(sArc * 3.0, d * 26.0 - t * 0.003));
        a = 0.95 * exp(-d * 2.6) * (0.30 + 1.4 * smoothstep(0.28, 0.72, cloud)) * (0.55 + 0.9 * wisp);
        col = mix(red, magenta, smoothstep(0.08, 0.36, d + 0.10 * (cloud - 0.5)));
        col = mix(col, blue, smoothstep(0.30, 0.58, d + 0.16 * (wisp - 0.5)));
        rpx = H * (0.00055 + 0.0013 * u3 * u3);
    } else if (sel < 0.94) {
        // soft light over the ridge
        d = -log(1.0 - 0.95 * u2) * 0.05 + 0.02;
        a = 0.050 * exp(-d * 6.0);
        col = float3(1.0, 0.10, 0.07);
        rpx = H * (0.018 + 0.030 * u3);
        haze = true;
    } else {
        // and a broad, faint glow that fills the gas
        d = 0.04 + 0.5 * pow(u2, 1.3);
        float2 q = c + nrm * d;
        float cloud = hhFbm(q * 3.2 + float2(t * 0.0025, -t * 0.0015));
        a = 0.075 * exp(-d * 3.0) * (0.3 + 1.3 * smoothstep(0.28, 0.72, cloud));
        col = mix(float3(0.9, 0.06, 0.08), magenta, smoothstep(0.10, 0.40, d));
        col = mix(col, blue, smoothstep(0.34, 0.60, d));
        rpx = H * (0.045 + 0.05 * u3);
        haze = true;
    }

    float2 p = c + nrm * d + dir * gauss(iid, 9u) * 0.004;
    float head = hhHead(p);
    if (haze) a *= smoothstep(0.0, 0.03, head);
    else {
        a *= smoothstep(0.0, 0.004, head);                       // the head and neck stay dark
        a *= 1.0 + 1.2 * exp(-max(head, 0.0) / 0.035);           // and are rimmed with light
        a *= twinkle;
    }
    a *= ends * dens;
    return emit(corner, p * S, rpx, float2(1, 0), 1.0, col, a, haze, U);
}

// MARK: California Nebula
//
// A long band of gas crossing the screen from the left and bending down to the right, with
// a bright upper rim, ragged lower filaments, dark lanes and one dark globule. Laid out in
// the pixels of a 2048 x 1368 reference photograph.
constant float2 CA[12] = {
    float2(-1900, 470), float2(-1300, 490), float2(-700, 510), float2(-100, 535), float2(450, 560),
    float2(950, 625), float2(1350, 790), float2(1750, 985), float2(2150, 1160), float2(2650, 1330),
    float2(3200, 1470), float2(3800, 1600)
};

static float2 caSpine(float t, thread float2 &tan) {
    float f = clamp(t, 0.0, 0.99999) * 9.0;
    int i = int(f);
    float u = f - float(i);
    float2 a = hhPx(CA[i]), b = hhPx(CA[i + 1]), c = hhPx(CA[i + 2]), d = hhPx(CA[i + 3]);
    float2 c1 = -a + c, c2 = 2.0 * a - 5.0 * b + 4.0 * c - d, c3 = -a + 3.0 * b - 3.0 * c + d;
    tan = 0.5 * (c1 + 2.0 * c2 * u + 3.0 * c3 * u * u);
    return 0.5 * (2.0 * b + c1 * u + c2 * u * u + c3 * u * u * u);
}

vertex VOut californiaVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float sel = (float(iid) + 0.5) / float(U.count);     // kinds are ranges of ids; the haze comes last
    if (sel < 0.09) {
        VOut s = starField(iid, corner, U, float3(0.80, 0.90, 1.0), 1.0);
        if (rnd(iid, 26u) < 0.2) s.color.rgb = float3(1.0, 0.5, 0.4);
        return s;
    }
    float t = U.time;
    float S = clamp(U.aspect / 1.6, 1.0, 1.22);
    float H = U.heightPx * S;            // dots grow with the picture
    float u0 = rnd(iid, 0u), u1 = rnd(iid, 1u), u2 = rnd(iid, 2u), u3 = rnd(iid, 3u);
    float twinkle = 0.75 + 0.25 * sin(t * (0.5 + 2.0 * u3) + u2 * 60.0);

    if (sel < 0.096) {
        // Xi Persei, the hot blue star that makes the gas glow
        float2 c = hhPx(float2(1600, 118));
        c.y = min(c.y, 0.40 / S);
        float r = 11.0 / 1368.0;
        float3 col = float3(0.62, 0.80, 1.0);
        if (u1 < 0.12)
            return emit(corner, c * S, r * (2.0 + 4.0 * u2) * H, float2(1, 0), 1.0, float3(0.35, 0.55, 1.0),
                        0.045 * (0.8 + 0.2 * sin(t * 0.3 + u2 * 9.0)), true, U);
        float2 o = float2(gauss(iid, 5u), gauss(iid, 7u)) * r * 0.45 * (0.3 + u2);
        float a = 0.5 * exp(-length(o) / r * 1.2) * twinkle;
        if (u1 > 0.6) {
            float2 dir = u1 > 0.8 ? float2(0.0, 1.0) : float2(1.0, 0.0);
            o = dir * gauss(iid, 9u) * r * 2.6; a = 0.35 * exp(-length(o) / r * 0.6) * twinkle;
        }
        return emit(corner, (c + o) * S, H * (0.0006 + 0.0010 * u3 * u3), float2(1, 0), 1.0, col, a, false, U);
    }

    float lin = fract(u0 + t * 0.0011 * (0.6 + 0.8 * u1));
    float2 tan;
    float2 c = caSpine(lin, tan);
    float2 dir = normalize(tan);
    float2 nrm = float2(-dir.y, dir.x);                    // towards the upper rim
    float sArc = lin * 9.0;
    float ends = smoothstep(0.0, 0.03, lin) * (1.0 - smoothstep(0.95, 1.0, lin));
    float dens = clamp(length(tan) / 0.35, 0.5, 2.0);
    float w = 0.235 * (0.85 + 0.35 * hhNoise(float2(sArc * 1.3, 9.0)));        // half width of the band
    float wob = 0.20 * (hhFbm(float2(sArc * 1.9, 3.0)) * 2.0 - 1.0);           // its outline wanders

    float3 gold = float3(1.0, 0.50, 0.22), red = float3(1.0, 0.08, 0.08), crimson = float3(0.80, 0.05, 0.14);
    float3 teal = float3(0.04, 0.60, 0.92), violet = float3(0.45, 0.12, 0.70);
    float v, a, rpx; float3 col; bool haze = false;
    if (sel < 0.31) {
        // the upper rim: bright strands, sharp on the outside
        float e = -log(1.0 - 0.97 * u2) * 0.08;
        v = 1.0 - e;
        float strand = hhFbm(float2(sArc * 6.0, e * 26.0 + t * 0.003));
        float lit = hhFbm(float2(sArc * 1.4 + 20.0, 1.0));
        a = 0.95 * (0.25 + 1.4 * smoothstep(0.25, 0.75, strand)) * exp(-e * 2.2) * (0.35 + 1.3 * lit);
        col = mix(gold, red, smoothstep(0.0, 0.30, e));
    } else if (sel < 0.47) {
        // the lower edge: broken, curling filaments
        float e = -log(1.0 - 0.97 * u2) * 0.13;
        v = -1.0 + e;
        float curl = hhFbm(float2(sArc * 7.0 + 3.0 * hhNoise(float2(sArc * 3.0, e * 6.0)), e * 14.0 - t * 0.003));
        float patchy = hhFbm(float2(sArc * 2.1 + 70.0, 2.0));
        a = 1.1 * smoothstep(0.40, 0.66, curl) * smoothstep(0.25, 0.55, patchy) * exp(-e * 1.4);
        col = mix(float3(1.0, 0.30, 0.22), mix(crimson, violet, 0.45), smoothstep(0.1, 0.6, e));
    } else if (sel < 0.975) {
        // the body: red clouds cut by dark lanes, with blue-green oxygen light in its heart
        v = (u2 * 2.0 - 1.0);
        float2 q = c + nrm * (v + wob) * w;
        float cloud = hhFbm(q * 4.6 + float2(t * 0.002, -t * 0.0012));
        float wisp = hhFbm(float2(sArc * 4.0, v * 13.0 - t * 0.002));
        a = 0.85 * (0.10 + 1.6 * smoothstep(0.30, 0.70, cloud)) * (0.20 + 1.7 * smoothstep(0.32, 0.72, wisp));
        a *= 1.0 - 0.55 * smoothstep(0.75, 1.0, abs(v));
        float o3 = smoothstep(0.46, 0.72, hhFbm(q * 2.1 + 50.0)) * (1.0 - v * v);
        col = mix(mix(red, crimson, smoothstep(0.3, 0.7, wisp)), teal, o3);
        a *= 1.0 + 0.5 * o3;
        col = mix(col, violet, 0.5 * smoothstep(-0.3, -1.0, v) * (1.0 - o3));
    } else {
        v = clamp(gauss(iid, 5u) * 0.5, -1.0, 1.0);
        float2 q = c + nrm * (v + wob) * w;
        float cloud = hhFbm(q * 4.6 + float2(t * 0.002, -t * 0.0012));
        float o3 = smoothstep(0.46, 0.72, hhFbm(q * 2.1 + 50.0)) * (1.0 - v * v);
        a = 0.032 * (0.3 + 1.2 * smoothstep(0.30, 0.70, cloud));
        col = mix(float3(0.9, 0.06, 0.08), teal, o3);
        rpx = H * (0.025 + 0.035 * u3);
        haze = true;
    }
    if (!haze) { rpx = H * (0.00055 + 0.0013 * u3 * u3); a *= twinkle; }

    float2 p = c + nrm * (v + wob) * w + dir * gauss(iid, 9u) * 0.004;
    float2 g = (p - hhPx(float2(1330, 700))) * 1368.0 / float2(58.0, 72.0);     // the dark globule
    a *= smoothstep(0.75, 1.25, length(g) + 0.3 * (hhNoise(p * 60.0) - 0.5));
    a *= ends * dens;
    return emit(corner, p * S, rpx, float2(1, 0), 1.0, col, a, haze, U);
}
"""
