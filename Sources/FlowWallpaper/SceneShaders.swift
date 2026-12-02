// The galaxy and black hole wallpapers. Appended to `shaderSource`, whose helpers
// (Uniforms, VOut, rnd, gauss, particleFragment) they share.
//
// Positions here are in "height units": origin at the screen centre, y up, the screen
// height spans -0.5...0.5 (its width ±aspect/2).
let sceneShaderSource = """

// A particle as a quad: `p` its centre, `rpx` its radius in pixels, stretched `stretch`
// times along `dir` (a streak). `haze` draws a soft glow instead of a disc.
static VOut emit(float2 corner, float2 p, float rpx, float2 dir, float stretch,
                 float3 col, float alpha, bool haze, constant Uniforms &U) {
    VOut o;
    if (alpha <= 0.0005) {                  // nothing to draw: a degenerate quad off screen
        o.pos = float4(4.0, 4.0, 0.0, 1.0); o.uv = 0; o.color = 0; o.edge = 1; return o;
    }
    if (!haze && rpx < 1.0) { alpha *= rpx; rpx = 1.0; }
    float la = rpx * stretch + 1.0, lb = rpx + 1.0;
    float2 a = dir * la, b = float2(-dir.y, dir.x) * lb;
    float2 offPx = corner.x * a + corner.y * b;
    float2 clip = float2(p.x * 2.0 / U.aspect, p.y * 2.0) + float2(offPx.x / U.aspect, offPx.y) * (2.0 / U.heightPx);
    o.pos = float4(clip, 0.0, 1.0);
    o.uv = float2(corner.x * la / (rpx * stretch), corner.y * lb / rpx);
    o.color = float4(col, alpha);
    o.edge = haze ? -1.0 : min(1.0, 1.4 / rpx);
    return o;
}

static float2 cornerOf(uint vid) { return float2((vid & 1u) ? 1.0 : -1.0, (vid & 2u) ? 1.0 : -1.0); }

// A field of still stars over the whole screen.
static VOut starField(uint iid, float2 corner, constant Uniforms &U, float3 tint, float density) {
    float2 p = float2((rnd(iid, 20u) - 0.5) * U.aspect, rnd(iid, 21u) - 0.5);
    float m = pow(rnd(iid, 22u), 6.0);                     // a few bright, most faint
    float rpx = U.heightPx * (0.00035 + 0.0011 * m);
    float3 col = mix(tint, float3(1.0, 0.92, 0.82), rnd(iid, 23u) * 0.6);
    float a = (0.25 + 0.9 * m) * density;
    a *= 0.75 + 0.25 * sin(U.time * (0.5 + 2.0 * rnd(iid, 24u)) + rnd(iid, 25u) * 50.0);
    return emit(corner, p, rpx, float2(1, 0), 1.0, col, a, false, U);
}

// MARK: Galaxy

constant float galTilt = 1.08;      // inclination of the disc to the screen (radians)
constant float galPA = -0.33;       // its position angle on screen

static float2 galaxyToScreen(float3 g) {          // g: x, y in the disc plane, z its thickness
    float ci = cos(galTilt), si = sin(galTilt);
    float2 q = float2(g.x, g.y * ci + g.z * si);
    float c = cos(galPA), s = sin(galPA);
    return float2(q.x * c - q.y * s, q.x * s + q.y * c) * 1.3;
}

vertex VOut galaxyVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float sel = (float(iid) + 0.5) / float(U.count);     // kinds are ranges of ids; the haze comes last
    if (sel < 0.06) return starField(iid, corner, U, float3(0.70, 0.78, 1.0), 1.0);

    float t = U.time;
    float rot = t * 0.0055;                                     // the arm pattern turns once in ~19 min
    float u0 = rnd(iid, 0u), u1 = rnd(iid, 1u), u2 = rnd(iid, 2u), u3 = rnd(iid, 3u);
    float3 col; float a; float rpx; bool haze = false;
    float r, th, z;

    if (sel < 0.27) {
        // bulge: a warm, dense, nearly round core
        float3 g = float3(gauss(iid, 5u), gauss(iid, 7u), gauss(iid, 9u)) * float3(0.065, 0.065, 0.075);
        g *= 0.5 + 1.0 * u2 * u2;
        float ang = rot * 1.4;
        float c = cos(ang), s = sin(ang);
        float2 p = galaxyToScreen(float3(g.x * c - g.y * s, g.x * s + g.y * c, g.z));
        float d = length(g) / 0.08;
        col = mix(float3(1.0, 0.95, 0.85), float3(1.0, 0.80, 0.55), smoothstep(0.0, 1.8, d));
        a = 0.85 * exp(-d * 0.9);
        rpx = U.heightPx * (0.0007 + 0.0012 * u3);
        a *= 0.8 + 0.2 * sin(t * (0.6 + u1) + u0 * 40.0);
        return emit(corner, p, rpx, float2(1, 0), 1.0, col, a, false, U);
    }

    // the disc: exponential in radius, starting outside the bulge
    r = 0.03 + 0.23 * -log(1.0 - 0.97 * u0);
    r = min(r, 0.85);
    bool arm = u1 < 0.75;
    float which = floor(u2 * 4.0);                              // two main arms and two fainter spurs
    if (arm) {
        float off = which < 2.0 ? which * 3.14159 : which * 3.14159 + 1.3;
        float spread = 0.035 / r + 0.08 + (which < 2.0 ? 0.0 : 0.08);
        th = off + 2.3 * log(r / 0.08) + gauss(iid, 11u) * spread;
    } else {
        th = u2 * 6.28318;
    }
    // stars drift a little along and across their orbit
    th += rot + 0.015 * sin(t * 0.07 + u3 * 30.0);
    r *= 1.0 + 0.008 * sin(t * 0.09 + u0 * 50.0);
    z = gauss(iid, 13u) * (0.005 + 0.01 * r);
    float2 p = galaxyToScreen(float3(r * cos(th), r * sin(th), z));

    float rn = r / 0.85;
    float young = arm ? exp(-gauss(iid, 11u) * gauss(iid, 11u) * 0.7) : 0.0;     // arm centres are young and blue
    float3 old = mix(float3(1.0, 0.86, 0.66), float3(0.92, 0.82, 0.76), rn);
    float3 blue = float3(0.60, 0.73, 1.0);
    col = mix(old, blue, young * smoothstep(0.1, 0.3, r));
    a = (arm ? (which < 2.0 ? 0.75 : 0.5) : 0.18) * (1.0 - smoothstep(0.6, 1.0, rn)) * (1.2 - 0.5 * rn);
    a *= smoothstep(0.03, 0.17, r);                            // the disc thins out into the bulge
    rpx = U.heightPx * (0.0005 + 0.0012 * u3 * u3);

    if (sel > 0.98) {
        // soft glow along the arms and around the core
        haze = true;
        rpx = U.heightPx * (0.012 + 0.016 * u3);
        col = mix(float3(1.0, 0.84, 0.64), float3(0.55, 0.64, 1.0), smoothstep(0.1, 0.4, r));
        a = (arm ? 0.06 : 0.03) * (1.0 - smoothstep(0.4, 1.0, rn));
        if (u1 > 0.82) { p = galaxyToScreen(float3(gauss(iid, 15u), gauss(iid, 17u), gauss(iid, 19u)) * 0.055); a = 0.16; col = float3(1.0, 0.86, 0.66); }
    } else if (arm && u3 > 0.992 && r > 0.15) {
        // pink star-forming knots
        col = float3(1.0, 0.48, 0.70);
        rpx *= 1.3;
        a *= 1.5;
    }
    a *= 0.8 + 0.2 * sin(t * (0.5 + 2.0 * u1) + u2 * 60.0);
    return emit(corner, p, rpx, float2(1, 0), 1.0, col, a, haze, U);
}

// MARK: Black hole

constant float bhIncl = 0.12;       // camera height above the disc plane (radians)
constant float bhShadow = 0.175;    // radius of the black shadow, height units
constant float bhLens = 0.12;       // Einstein radius² per unit of depth behind the hole
constant float bhIn = 0.24, bhOut = 0.98;

// Where a point of the disc (x, y up, z away from the viewer) shows on screen.
// image 0: the direct image; image 1: the second image on the other side of the hole.
// Light from behind the hole is bent with the point-mass lens equation, which lifts the far
// side of the disc over the top of the hole and shows it again underneath.
static float2 bhProject(float3 w, int image, thread bool &ok, thread float &gain) {
    float ci = cos(bhIncl), si = sin(bhIncl);
    float2 p = float2(w.x, w.y * ci + w.z * si);
    float depth = w.z * ci - w.y * si;
    ok = true; gain = 1.0;
    if (depth <= 0.0) { ok = image == 0; return p; }
    float th2 = bhLens * depth;
    float b = max(length(p), 1e-4);
    float s = sqrt(b * b + 4.0 * th2);
    float bi = image == 0 ? (b + s) * 0.5 : (b - s) * 0.5;      // negative: the other side
    if (abs(bi) < bhShadow * 1.02) ok = false;
    // a lensed image is stretched along the arc and brightened by the same factor
    float u = b / sqrt(th2), uu = u * u;
    float mu = (uu + 2.0) / (2.0 * u * sqrt(uu + 4.0));
    gain = clamp(image == 0 ? mu + 0.5 : mu - 0.5, 0.0, 3.5);
    return p * (bi / b);
}

vertex VOut blackholeVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &U [[buffer(0)]]) {
    float2 corner = cornerOf(vid);
    float sel = (float(iid) + 0.5) / float(U.count);     // kinds are ranges of ids; the haze comes last
    float t = U.time;

    if (sel < 0.05) {
        // stars, bent around the hole too
        VOut o = starField(iid, corner, U, float3(0.62, 0.76, 1.0), 0.8);
        float2 p = float2((rnd(iid, 20u) - 0.5) * U.aspect, rnd(iid, 21u) - 0.5);
        float b = max(length(p), 1e-4);
        float bi = (b + sqrt(b * b + 4.0 * bhLens * 1.2)) * 0.5;
        float2 shift = p * (bi / b) - p;
        o.pos.xy += float2(shift.x * 2.0 / U.aspect, shift.y * 2.0);
        return o;
    }
    if (sel < 0.085) {
        // the photon ring: a thin bright circle just outside the shadow
        float ang = rnd(iid, 0u) * 6.28318 + t * 0.4;
        float rr = bhShadow * (1.035 + 0.006 * gauss(iid, 5u));
        float2 p = rr * float2(cos(ang), sin(ang));
        float bright = 0.6 + 0.4 * (-cos(ang - 0.6));               // brighter on the approaching side
        bright *= smoothstep(0.02, 0.07, abs(p.y + 0.035));         // hidden behind the near side of the disc
        float rpx = U.heightPx * 0.0006;
        return emit(corner, p, rpx, float2(-sin(ang), cos(ang)), 4.0,
                    float3(1.0, 0.88, 0.72), 0.45 * bright, false, U);
    }

    // the accretion disc
    float u0 = rnd(iid, 0u), u1 = rnd(iid, 1u), u2 = rnd(iid, 2u), u3 = rnd(iid, 3u);
    float r = bhIn + (bhOut - bhIn) * pow(u0, 1.7);
    float tr = (r - bhIn) / (bhOut - bhIn);                        // 0 inner .. 1 outer
    float w = 0.55 * pow(bhIn / r, 1.5);                            // Keplerian: inner orbits fastest
    float phi = u1 * 6.28318 + t * w;
    float h = gauss(iid, 5u) * (0.004 + 0.03 * tr * tr);             // the disc puffs up outwards
    int image = u2 < 0.35 ? 1 : 0;
    bool haze = sel > 0.97;

    float3 wp = float3(r * cos(phi), h, r * sin(phi));
    bool ok; float gain;
    float2 p = bhProject(wp, image, ok, gain);
    // the streak follows the orbit on screen
    bool ok2; float g2;
    float2 p2 = bhProject(float3(r * cos(phi + 0.03), h, r * sin(phi + 0.03)), image, ok2, g2);
    float2 dv = p2 - p;
    float2 dir = length(dv) > 1e-6 ? normalize(dv) : float2(1, 0);
    if (!ok) return emit(corner, p, 1, dir, 1, 0, 0, false, U);

    // filaments: thin rings of brighter and darker gas, slowly sheared by the rotation
    float ring = 0.55 + 0.45 * sin(r * 140.0 + 3.0 * sin(phi * 2.0 + r * 30.0 - t * 0.2));
    float clump = 0.6 + 0.4 * sin(phi * 7.0 + r * 60.0 + u3 * 2.0);
    float beam = 1.0 + 0.45 * (-cos(phi));                          // the side moving towards us is brighter

    float3 hot = float3(1.0, 0.95, 0.84), warm = float3(1.0, 0.62, 0.30), cool = float3(0.88, 0.40, 0.16);
    float3 col = mix(hot, warm, smoothstep(0.0, 0.35, tr));
    col = mix(col, cool, smoothstep(0.35, 1.0, tr));
    float a = 0.32 * beam * ring * clump * gain * (1.0 - smoothstep(0.8, 1.0, tr)) * (1.5 - 0.4 * tr);
    float rpx = U.heightPx * (0.00045 + 0.0008 * u3 * u3) * (0.8 + 0.5 * tr);
    float stretch = 5.0 + 9.0 * (1.0 - tr);

    if (haze) {
        // glowing gas: wide soft streaks along the orbit
        rpx = U.heightPx * (0.007 + 0.012 * tr);
        a = 0.10 * beam * min(gain, 2.0) * (0.5 + 0.5 * ring) * (1.0 - smoothstep(0.7, 1.0, tr)) * (1.3 - 0.6 * tr);
        col = mix(mix(hot, warm, 0.5), cool, tr);
        stretch = 3.0;
    }
    return emit(corner, p, rpx, dir, stretch, col, a, haze, U);
}
"""
