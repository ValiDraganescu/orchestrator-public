// === Orchestrator Vanish Cam: pure logic (no DOM, no camera) ===
// Loaded in meet.google.com's MAIN world before vanish-gl.js / vanish-cam.js,
// and by `node --test` (test/vanish-core.test.js). Holds everything that can
// be checked without a camera:
//
//   isShaka(landmarks, aspect)   🤙 from MediaPipe's 21 hand landmarks
//   GestureGate                  hold ~0.6 s to fire, lower the hand to re-arm
//   RoomModel                    the empty room, learned from the pixels the
//                                person mask says are background; the parts
//                                never seen are guessed (push-pull inpaint)
//   resampleMask / dilateMask / maxInto   person-mask plumbing
//   Transition                   0 → 1 vanish progress over time

(function (root) {
  "use strict";

  // ---------------------------------------------------------------- 🤙

  // MediaPipe hand landmark indices.
  const WRIST = 0;
  const THUMB = [1, 2, 3, 4];
  const INDEX = [5, 6, 7, 8];
  const MIDDLE = [9, 10, 11, 12];
  const RING = [13, 14, 15, 16];
  const PINKY = [17, 18, 19, 20];

  function sub(a, b) { return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]; }
  function len(v) { return Math.hypot(v[0], v[1], v[2]); }
  function dist(a, b) { return len(sub(a, b)); }
  // Angle at b (degrees) of the chain a-b-c; 180 = straight.
  function angle(a, b, c) {
    const u = sub(a, b), v = sub(c, b);
    const lu = len(u), lv = len(v);
    if (lu === 0 || lv === 0) return 180;
    const cos = (u[0] * v[0] + u[1] * v[1] + u[2] * v[2]) / (lu * lv);
    return (Math.acos(Math.max(-1, Math.min(1, cos))) * 180) / Math.PI;
  }

  // Landmarks come normalised to the image (x by width, y by height, z on
  // roughly x's scale). Multiply x and z by the aspect so distances and
  // angles are measured in one unit.
  function toPoints(landmarks, aspect) {
    const a = aspect > 0 ? aspect : 1;
    return landmarks.map((p) => [p.x * a, p.y, (p.z || 0) * a]);
  }

  function fingerExtended(P, f) {
    const [mcp, pip, dip, tip] = f.map((i) => P[i]);
    return angle(mcp, pip, dip) > 145 &&
      angle(pip, dip, tip) > 135 &&
      dist(P[WRIST], tip) > dist(P[WRIST], pip) * 1.1;
  }

  function fingerFolded(P, f) {
    const [mcp, pip, dip, tip] = f.map((i) => P[i]);
    return dist(P[WRIST], tip) < dist(P[WRIST], pip) * 1.05 || angle(mcp, pip, dip) < 115;
  }

  function thumbExtended(P, palm) {
    const [, mcp, ip, tip] = THUMB.map((i) => P[i]);
    return angle(mcp, ip, tip) > 135 &&
      dist(tip, P[INDEX[0]]) > palm * 0.6 &&
      dist(tip, P[MIDDLE[0]]) > palm * 0.85;
  }

  // 🤙: thumb and pinky out, index / middle / ring curled in, thumb and pinky
  // spread apart (so a loose fist with a lazy pinky does not count).
  function shakaDetail(landmarks, aspect) {
    if (!landmarks || landmarks.length < 21) return { shaka: false, reason: "no-hand" };
    const P = toPoints(landmarks, aspect);
    const palm = dist(P[WRIST], P[MIDDLE[0]]);
    if (!(palm > 1e-4)) return { shaka: false, reason: "tiny" };
    const detail = {
      thumb: thumbExtended(P, palm),
      pinky: fingerExtended(P, PINKY),
      indexFolded: fingerFolded(P, INDEX),
      middleFolded: fingerFolded(P, MIDDLE),
      ringFolded: fingerFolded(P, RING),
      spread: dist(P[THUMB[3]], P[PINKY[3]]) / palm,
    };
    detail.shaka = detail.thumb && detail.pinky && detail.indexFolded &&
      detail.middleFolded && detail.ringFolded && detail.spread > 1.25;
    return detail;
  }

  function isShaka(landmarks, aspect) {
    return shakaDetail(landmarks, aspect).shaka;
  }

  // 👍: thumb out and pointing up (within ~40° of vertical, its tip the
  // highest point of the hand), all four fingers curled. A thumbs-down or a
  // sideways thumb does not count.
  function thumbsUpDetail(landmarks, aspect) {
    if (!landmarks || landmarks.length < 21) return { thumbsUp: false, reason: "no-hand" };
    const P = toPoints(landmarks, aspect);
    const palm = dist(P[WRIST], P[MIDDLE[0]]);
    if (!(palm > 1e-4)) return { thumbsUp: false, reason: "tiny" };
    const tip = P[THUMB[3]], base = P[THUMB[1]];
    const dx = tip[0] - base[0], dy = tip[1] - base[1]; // image y grows down
    let highest = true;
    for (const f of [INDEX, MIDDLE, RING, PINKY]) {
      for (const i of f) if (P[i][1] <= tip[1]) highest = false;
    }
    const detail = {
      thumb: thumbExtended(P, palm),
      up: dy < -0.45 * palm && -dy > Math.abs(dx) * 1.2,
      highest,
      indexFolded: fingerFolded(P, INDEX),
      middleFolded: fingerFolded(P, MIDDLE),
      ringFolded: fingerFolded(P, RING),
      pinkyFolded: fingerFolded(P, PINKY),
    };
    detail.thumbsUp = detail.thumb && detail.up && detail.highest && detail.indexFolded &&
      detail.middleFolded && detail.ringFolded && detail.pinkyFolded;
    return detail;
  }

  function isThumbsUp(landmarks, aspect) {
    return thumbsUpDetail(landmarks, aspect).thumbsUp;
  }

  // ✋: an open hand held up, the "bye" wave. Index, middle, ring and pinky
  // straight; the hand upright (wrist → middle knuckle within ~45° of
  // vertical, fingertips well above the wrist). The thumb may be in or out,
  // so a relaxed palm still counts. Either side of the hand.
  function openPalmDetail(landmarks, aspect) {
    if (!landmarks || landmarks.length < 21) return { openPalm: false, reason: "no-hand" };
    const P = toPoints(landmarks, aspect);
    const palm = dist(P[WRIST], P[MIDDLE[0]]);
    if (!(palm > 1e-4)) return { openPalm: false, reason: "tiny" };
    const dx = P[MIDDLE[0]][0] - P[WRIST][0], dy = P[MIDDLE[0]][1] - P[WRIST][1];
    const detail = {
      index: fingerExtended(P, INDEX),
      middle: fingerExtended(P, MIDDLE),
      ring: fingerExtended(P, RING),
      pinky: fingerExtended(P, PINKY),
      upright: dy < 0 && -dy >= Math.abs(dx) && P[MIDDLE[3]][1] < P[WRIST][1] - palm,
    };
    detail.openPalm = detail.index && detail.middle && detail.ring && detail.pinky && detail.upright;
    return detail;
  }

  function isOpenPalm(landmarks, aspect) {
    return openPalmDetail(landmarks, aspect).openPalm;
  }

  // ☝️ an index finger held up: index straight with its tip above its
  // knuckle and well above the wrist; middle, ring and pinky curled. The
  // thumb may be in or out. Returns the fingertip { x, y } normalised to the
  // image, or null.
  function pointingFinger(landmarks, aspect) {
    if (!landmarks || landmarks.length < 21) return null;
    const P = toPoints(landmarks, aspect);
    const palm = dist(P[WRIST], P[MIDDLE[0]]);
    if (!(palm > 1e-4)) return null;
    if (!fingerExtended(P, INDEX)) return null;
    if (!fingerFolded(P, MIDDLE) || !fingerFolded(P, RING) || !fingerFolded(P, PINKY)) return null;
    const tip = P[INDEX[3]];
    if (!(tip[1] < P[INDEX[0]][1] - palm * 0.5 && tip[1] < P[WRIST][1] - palm)) return null;
    return { x: landmarks[INDEX[3]].x, y: landmarks[INDEX[3]].y };
  }

  // 👋 a hand that could be waving: at least three of the four fingers
  // straight and the fingertips above the wrist (a wave tilts the hand, so
  // this is looser than isOpenPalm). Returns { x, palm } in aspect-corrected
  // units (x = palm centre), or null.
  function wavingHand(landmarks, aspect) {
    if (!landmarks || landmarks.length < 21) return null;
    const P = toPoints(landmarks, aspect);
    const palm = dist(P[WRIST], P[MIDDLE[0]]);
    if (!(palm > 1e-4)) return null;
    let straight = 0;
    for (const f of [INDEX, MIDDLE, RING, PINKY]) if (fingerExtended(P, f)) straight++;
    if (straight < 3) return null;
    if (!(P[MIDDLE[3]][1] < P[WRIST][1] - palm * 0.6)) return null;
    const x = (P[WRIST][0] + P[INDEX[0]][0] + P[PINKY[0]][0]) / 3;
    return { x, palm };
  }

  // Counts side-to-side direction changes of a waving hand. A swing only
  // counts once the hand has moved `minAmp` palms back from the last
  // extreme. `reversals` direction changes within `windowMs` = a wave.
  // Losing the hand for more than `gapMs` starts over.
  class WaveDetector {
    constructor(opts) {
      const o = opts || {};
      this.windowMs = o.windowMs ?? 1600;
      this.reversals = o.reversals ?? 2;
      this.minAmp = o.minAmp ?? 0.3;
      this.gapMs = o.gapMs ?? 350;
      this.reset();
    }
    reset() {
      this.extreme = null; // x of the current swing's far end
      this.dir = 0;        // +1 moving right, -1 moving left, 0 unknown
      this.turns = [];     // times of direction changes
      this.last = null;
    }
    // sample: { x, palm } from wavingHand, or null. Returns true on a wave.
    update(sample, now) {
      if (!sample) {
        if (this.last !== null && now - this.last > this.gapMs) this.reset();
        return false;
      }
      if (this.last !== null && now - this.last > this.gapMs) this.reset();
      this.last = now;
      const amp = this.minAmp * sample.palm;
      if (this.extreme === null) { this.extreme = sample.x; return false; }
      const d = sample.x - this.extreme;
      if (this.dir === 0) {
        if (Math.abs(d) >= amp) { this.dir = Math.sign(d); this.extreme = sample.x; }
        return false;
      }
      if (Math.sign(d) === this.dir) { this.extreme = sample.x; return false; } // still going
      if (Math.abs(d) < amp) return false;                                      // jitter
      this.dir = -this.dir;
      this.extreme = sample.x;
      this.turns.push(now);
      this.turns = this.turns.filter((t) => now - t <= this.windowMs);
      if (this.turns.length >= this.reversals) {
        this.reset();
        return true;
      }
      return false;
    }
  }

  // Hold the gesture `holdMs` to fire. A missed detection shorter than
  // `gapMs` does not reset the hold (the landmarker drops frames). After a
  // fire the gate stays shut until the gesture has been gone `releaseMs` AND
  // `cooldownMs` has passed, so one long 🤙 never toggles twice.
  class GestureGate {
    constructor(opts) {
      const o = opts || {};
      this.holdMs = o.holdMs ?? 600;
      this.gapMs = o.gapMs ?? 250;
      this.releaseMs = o.releaseMs ?? 400;
      this.cooldownMs = o.cooldownMs ?? 1500;
      this.reset();
    }
    reset() {
      this.holdStart = null;
      this.missStart = null; // first "not seen" of the current miss streak
      this.lastBusy = null;  // last time a hand was still up (see update's `busy`)
      this.armed = true;
      this.lastFire = -Infinity;
    }
    // Fire now (a wave), if armed. Same disarm rules as a completed hold.
    trigger(now) {
      if (!this.armed) return false;
      this.armed = false;
      this.lastFire = now;
      this.holdStart = null;
      return true;
    }
    // Returns { fired, hold } where hold is 0…1 progress toward firing.
    // Only observed misses count against a hold; a pause in sampling (a
    // hidden tab, a slow frame) does not. `busy` = a hand is still up (e.g.
    // still waving): it never fires anything but keeps the gate from
    // re-arming, so one long gesture can't toggle twice.
    update(seen, now, busy) {
      if (seen || busy) this.lastBusy = now;
      if (seen) {
        if (this.holdStart === null || (this.missStart !== null && now - this.missStart > this.gapMs)) {
          this.holdStart = now;
        }
        this.missStart = null;
      } else {
        if (this.missStart === null) this.missStart = now;
        if (now - this.missStart > this.gapMs) this.holdStart = null;
      }
      if (!this.armed) {
        const gone = this.missStart !== null && now - this.missStart >= this.releaseMs &&
          (this.lastBusy === null || now - this.lastBusy >= this.releaseMs);
        if (gone && now - this.lastFire >= this.cooldownMs) this.armed = true;
        return { fired: false, hold: 0 };
      }
      if (this.holdStart === null) return { fired: false, hold: 0 };
      const held = now - this.holdStart;
      if (held >= this.holdMs) {
        this.armed = false;
        this.lastFire = now;
        this.holdStart = null;
        return { fired: true, hold: 1 };
      }
      return { fired: false, hold: held / this.holdMs };
    }
  }

  // ---------------------------------------------------------- masks

  // Bilinear resample of a 0…255 single-channel mask.
  function resampleMask(src, sw, sh, dw, dh) {
    const out = new Uint8Array(dw * dh);
    const sx = sw / dw, sy = sh / dh;
    for (let y = 0; y < dh; y++) {
      const fy = Math.max(0, (y + 0.5) * sy - 0.5);
      const y0 = Math.min(sh - 1, Math.floor(fy)), y1 = Math.min(sh - 1, y0 + 1), ty = fy - y0;
      for (let x = 0; x < dw; x++) {
        const fx = Math.max(0, (x + 0.5) * sx - 0.5);
        const x0 = Math.min(sw - 1, Math.floor(fx)), x1 = Math.min(sw - 1, x0 + 1), tx = fx - x0;
        const a = src[y0 * sw + x0], b = src[y0 * sw + x1];
        const c = src[y1 * sw + x0], d = src[y1 * sw + x1];
        out[y * dw + x] = Math.round((a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty);
      }
    }
    return out;
  }

  // Square max filter of radius r (separable), so the mask covers the
  // person's edge and a little motion.
  function dilateMask(src, w, h, r) {
    if (r <= 0) return Uint8Array.from(src);
    const tmp = new Uint8Array(w * h);
    const out = new Uint8Array(w * h);
    for (let y = 0; y < h; y++) {
      const row = y * w;
      for (let x = 0; x < w; x++) {
        let m = 0;
        const a = Math.max(0, x - r), b = Math.min(w - 1, x + r);
        for (let k = a; k <= b; k++) if (src[row + k] > m) m = src[row + k];
        tmp[row + x] = m;
      }
    }
    for (let x = 0; x < w; x++) {
      for (let y = 0; y < h; y++) {
        let m = 0;
        const a = Math.max(0, y - r), b = Math.min(h - 1, y + r);
        for (let k = a; k <= b; k++) if (tmp[k * w + x] > m) m = tmp[k * w + x];
        out[y * w + x] = m;
      }
    }
    return out;
  }

  // dst = max(dst, src * keep) elementwise; used to hold the last mask a
  // moment so a fast move does not leave a sliver of person showing.
  function maxInto(dst, src, keep) {
    for (let i = 0; i < dst.length; i++) {
      const v = src[i] * keep;
      if (v > dst[i]) dst[i] = v;
    }
    return dst;
  }

  // ----------------------------------------------------------- room

  // The empty room at w×h, learned from the background pixels of camera
  // frames. Each pixel keeps a running mean whose weight is capped at `cap`
  // (so with a small cap it turns into a moving average that follows the
  // light). Pixels the person always covered are guessed by `render()`.
  class RoomModel {
    constructor(w, h) {
      this.w = w;
      this.h = h;
      this.rgb = new Float32Array(w * h * 3);
      this.weight = new Float32Array(w * h);
    }
    reset() {
      this.rgb.fill(0);
      this.weight.fill(0);
    }
    // rgba: Uint8ClampedArray w*h*4 of the frame; person: Uint8Array w*h,
    // 0…255 person confidence (already dilated), or null = all background.
    update(rgba, person, cap, threshold) {
      const thr = threshold ?? 40;
      const n = this.w * this.h;
      const rgb = this.rgb, weight = this.weight;
      for (let i = 0; i < n; i++) {
        if (person && person[i] >= thr) continue;
        const wt = Math.min(weight[i] + 1, cap);
        const k = 1 / wt;
        const j = i * 3, q = i * 4;
        rgb[j] += (rgba[q] - rgb[j]) * k;
        rgb[j + 1] += (rgba[q + 1] - rgb[j + 1]) * k;
        rgb[j + 2] += (rgba[q + 2] - rgb[j + 2]) * k;
        weight[i] = wt;
      }
    }
    // Start from a saved room image; `weight` is how many frames it counts as.
    seed(rgba, weight) {
      const n = this.w * this.h;
      for (let i = 0; i < n; i++) {
        this.rgb[i * 3] = rgba[i * 4];
        this.rgb[i * 3 + 1] = rgba[i * 4 + 1];
        this.rgb[i * 3 + 2] = rgba[i * 4 + 2];
        this.weight[i] = weight;
      }
    }
    seenFraction() {
      let seen = 0;
      for (let i = 0; i < this.weight.length; i++) if (this.weight[i] > 0) seen++;
      return seen / this.weight.length;
    }
    // { rgba, guessed }: the room with the never-seen pixels filled from
    // their surroundings (push-pull: average the seen pixels down a
    // pyramid, then pull the coarse colour back up into the holes).
    render() {
      const w = this.w, h = this.h, n = w * h;
      const levels = [];
      let col = new Float32Array(n * 3);
      let wt = new Float32Array(n);
      for (let i = 0; i < n; i++) {
        if (this.weight[i] > 0) {
          wt[i] = 1;
          col[i * 3] = this.rgb[i * 3];
          col[i * 3 + 1] = this.rgb[i * 3 + 1];
          col[i * 3 + 2] = this.rgb[i * 3 + 2];
        }
      }
      let lw = w, lh = h;
      levels.push({ col, wt, w: lw, h: lh });
      while (lw > 1 || lh > 1) {
        const nw = Math.max(1, Math.ceil(lw / 2)), nh = Math.max(1, Math.ceil(lh / 2));
        const ncol = new Float32Array(nw * nh * 3);
        const nwt = new Float32Array(nw * nh);
        for (let y = 0; y < lh; y++) {
          for (let x = 0; x < lw; x++) {
            const s = y * lw + x, d = (y >> 1) * nw + (x >> 1);
            nwt[d] += wt[s];
            ncol[d * 3] += col[s * 3];
            ncol[d * 3 + 1] += col[s * 3 + 1];
            ncol[d * 3 + 2] += col[s * 3 + 2];
          }
        }
        col = ncol; wt = nwt; lw = nw; lh = nh;
        levels.push({ col, wt, w: lw, h: lh });
      }
      // Pull: coarsest level is a plain average (grey when nothing seen).
      const top = levels[levels.length - 1];
      let val = new Float32Array(3);
      if (top.wt[0] > 0) for (let c = 0; c < 3; c++) val[c] = top.col[c] / top.wt[0];
      else val.fill(128);
      let vw = 1, vh = 1;
      for (let L = levels.length - 2; L >= 0; L--) {
        const { col: lc, wt: lwt, w: W, h: H } = levels[L];
        const next = new Float32Array(W * H * 3);
        for (let y = 0; y < H; y++) {
          // Bilinear sample of the coarser filled level.
          const fy = Math.min(vh - 1, Math.max(0, (y + 0.5) / 2 - 0.5));
          const y0 = Math.floor(fy), y1 = Math.min(vh - 1, y0 + 1), ty = fy - y0;
          for (let x = 0; x < W; x++) {
            const fx = Math.min(vw - 1, Math.max(0, (x + 0.5) / 2 - 0.5));
            const x0 = Math.floor(fx), x1 = Math.min(vw - 1, x0 + 1), tx = fx - x0;
            const i = y * W + x;
            const a = Math.min(lwt[i], 1);
            for (let c = 0; c < 3; c++) {
              const p00 = val[(y0 * vw + x0) * 3 + c], p01 = val[(y0 * vw + x1) * 3 + c];
              const p10 = val[(y1 * vw + x0) * 3 + c], p11 = val[(y1 * vw + x1) * 3 + c];
              const coarse = (p00 + (p01 - p00) * tx) * (1 - ty) + (p10 + (p11 - p10) * tx) * ty;
              const own = lwt[i] > 0 ? lc[i * 3 + c] / lwt[i] : 0;
              next[i * 3 + c] = own * a + coarse * (1 - a);
            }
          }
        }
        val = next; vw = W; vh = H;
      }
      const rgba = new Uint8ClampedArray(n * 4);
      for (let i = 0; i < n; i++) {
        rgba[i * 4] = val[i * 3];
        rgba[i * 4 + 1] = val[i * 3 + 1];
        rgba[i * 4 + 2] = val[i * 3 + 2];
        rgba[i * 4 + 3] = 255;
      }
      return { rgba, guessed: 1 - this.seenFraction() };
    }
  }

  // ------------------------------------------------------ transition

  // progress 0 = you are there, 1 = gone. Times in ms.
  class Transition {
    constructor(opts) {
      const o = opts || {};
      this.vanishMs = o.vanishMs ?? 1800;
      this.appearMs = o.appearMs ?? 1300;
      this.progress = 0;
      this.direction = 0; // +1 vanishing, -1 appearing, 0 at rest
      this.last = null;
    }
    get state() {
      if (this.direction > 0) return "vanishing";
      if (this.direction < 0) return "appearing";
      return this.progress >= 1 ? "vanished" : "visible";
    }
    get gone() { return this.direction > 0 || (this.direction === 0 && this.progress >= 1); }
    vanish(now) { if (this.progress < 1) { this.direction = 1; this.last = now; } }
    appear(now) { if (this.progress > 0) { this.direction = -1; this.last = now; } }
    toggle(now) { if (this.gone) this.appear(now); else this.vanish(now); }
    tick(now) {
      if (this.direction === 0) { this.last = now; return this.progress; }
      const dt = Math.max(0, now - (this.last ?? now));
      this.last = now;
      if (this.direction > 0) {
        this.progress = Math.min(1, this.progress + dt / this.vanishMs);
        if (this.progress >= 1) this.direction = 0;
      } else {
        this.progress = Math.max(0, this.progress - dt / this.appearMs);
        if (this.progress <= 0) this.direction = 0;
      }
      return this.progress;
    }
  }

  const api = {
    isShaka, shakaDetail, isThumbsUp, thumbsUpDetail, isOpenPalm, openPalmDetail, pointingFinger, wavingHand, WaveDetector, GestureGate,
    resampleMask, dilateMask, maxInto,
    RoomModel, Transition,
  };

  if (typeof module === "object" && module.exports) {
    module.exports = api;
  } else {
    const ns = root.__orcVanish || (root.__orcVanish = {});
    ns.core = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this);
