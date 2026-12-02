// === Orchestrator Photo Cam: pure logic (no DOM, no camera) ===
// Loaded in every page's MAIN world (photo-cam.js) and isolated world
// (photo-cam-bridge.js), and by `node --test` (test/photo-cam-core.test.js).
//
//   coverRect(sw, sh, dw, dh)    the source crop that fills dw×dh (faces sit
//                                in the upper part of a portrait, so a tall
//                                photo keeps its upper third)
//   fitWithin(w, h, max)         downscale to fit a max×max box
//   outputSize(video, last)      the frame size a photo track streams at
//   choiceFor(sites, origin)     the remembered choice for a site
//   base64 ↔ bytes               photos are stored as base64 JPEG

(function (root) {
  "use strict";

  const DEFAULT_W = 1280;
  const DEFAULT_H = 720;
  const MAX_SIDE = 1920;

  function coverRect(sw, sh, dw, dh) {
    const target = dw / dh, ar = sw / sh;
    if (ar > target) {
      const w = sh * target;
      return { sx: (sw - w) / 2, sy: 0, sw: w, sh };
    }
    const h = sw / target;
    // Portrait into landscape: centre a third of the way down, not halfway.
    const sy = Math.max(0, Math.min(sh - h, sh * 0.35 - h / 2));
    return { sx: 0, sy, sw, sh: h };
  }

  function fitWithin(w, h, max) {
    const s = Math.min(1, max / Math.max(w, h));
    return { w: Math.max(1, Math.round(w * s)), h: Math.max(1, Math.round(h * s)) };
  }

  // A number out of a constraint: 640, {ideal: 640}, {exact: 640}, {max: 640}, {min: 640}.
  function num(c) {
    if (typeof c === "number") return c;
    if (!c || typeof c !== "object") return null;
    for (const k of ["exact", "ideal", "max", "min"]) if (typeof c[k] === "number") return c[k];
    return null;
  }

  // The size a photo track streams at: the last real camera's size when we
  // had one, else what the site asked for, else 1280×720. Even numbers,
  // at most 1920 on the long side.
  function outputSize(video, last) {
    let w, h;
    if (last && last.width > 0 && last.height > 0) {
      w = last.width; h = last.height;
    } else {
      const v = video && typeof video === "object" ? video : {};
      w = num(v.width); h = num(v.height);
      const ar = num(v.aspectRatio) || DEFAULT_W / DEFAULT_H;
      if (w && !h) h = w / ar;
      else if (h && !w) w = h * ar;
      else if (!w && !h) { w = DEFAULT_W; h = DEFAULT_H; }
    }
    const f = fitWithin(w, h, MAX_SIDE);
    return { width: f.w - (f.w % 2), height: f.h - (f.h % 2) };
  }

  // { mode: "live" | "photo", photoId } — live unless this site has a photo
  // that still exists.
  function choiceFor(sites, origin, photoIds) {
    const c = sites && sites[origin];
    if (c && c.mode === "photo" && c.photoId && (!photoIds || photoIds.includes(c.photoId))) {
      return { mode: "photo", photoId: c.photoId };
    }
    return { mode: "live", photoId: null };
  }

  function bytesToBase64(bytes) {
    let s = "";
    const CH = 0x8000;
    for (let i = 0; i < bytes.length; i += CH) s += String.fromCharCode.apply(null, bytes.subarray(i, i + CH));
    return btoa(s);
  }

  function base64ToBytes(b64) {
    const s = atob(b64);
    const out = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  }

  const api = { coverRect, fitWithin, outputSize, choiceFor, bytesToBase64, base64ToBytes, MAX_SIDE };

  if (typeof module === "object" && module.exports) {
    module.exports = api;
  } else {
    const ns = root.__orcPhotoCam || (root.__orcPhotoCam = {});
    ns.core = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this);
