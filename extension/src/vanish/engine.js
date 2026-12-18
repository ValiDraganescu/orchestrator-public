// === Orchestrator Vanish Cam: inference engine (extension iframe) ===
// A hidden chrome-extension:// iframe that vanish-cam.js puts on the Meet
// page. It runs at the extension's origin, so MediaPipe's WASM runs under
// the extension's CSP (not Meet's), in the extension's process (not Meet's
// main thread), with the models bundled in the extension (nothing fetched
// from the network). It also owns storage: the learned room per camera and
// the panel settings, in chrome.storage.local.
//
// Protocol (window.postMessage with the parent, origin-checked both ways):
//   ← {type:"frame", id, bitmap}           → {type:"result", id, hands, mask, mw, mh, ms}
//   ← {type:"loadRoom", key}               → {type:"room", key, room|null}
//   ← {type:"saveRoom", key, room}
//   ← {type:"loadSettings"}                → {type:"settings", settings}
//   ← {type:"saveSettings", settings}
//   ← {type:"seaStart"}                    → {type:"seaConfig", codec, w, h, fps, description}
//                                          → {type:"seaChunk", key, ts, data} …
//                                          → {type:"seaEnd", message}
//   ← {type:"seaStop"}
//   ← {type:"seaLure", x, y} | {type:"seaLure", off: true}   (a finger held up at that point of the sea's picture)
//                                          → {type:"ready", delegate} | {type:"error", message}
//
// The sea (the Orchestrator's Sea Floor wallpaper, live): a native-messaging
// port of its own to the app's host, which starts the wallpaper helper and
// lets it write the encoded frames straight onto the port. Closing the port
// stops the helper. The page world has no chrome.runtime, so it runs here.

import { HandLandmarker, ImageSegmenter } from "../../vendor/vanish/vision_bundle.mjs";

const PARENT_ORIGIN = "https://meet.google.com";
const LOG = "[Orchestrator Vanish engine]";
const url = (p) => chrome.runtime.getURL(p);

const FILESET = {
  wasmLoaderPath: url("vendor/vanish/vision_wasm_internal.js"),
  wasmBinaryPath: url("vendor/vanish/vision_wasm_internal.wasm"),
};

let hands = null;
let segmenter = null;
let lastTs = 0;

const NATIVE_HOST = "com.orchestrator.assistant";
let seaPort = null;

function bytesOf(b64) {
  if (typeof Uint8Array.fromBase64 === "function") return Uint8Array.fromBase64(b64);
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function seaStop() {
  const p = seaPort;
  seaPort = null;
  if (p) { try { p.disconnect(); } catch (_e) { /* already */ } }
}

function seaStart() {
  if (seaPort) return;
  let port;
  try {
    port = chrome.runtime.connectNative(NATIVE_HOST);
  } catch (e) {
    post({ type: "seaEnd", message: String((e && e.message) || e) });
    return;
  }
  seaPort = port;
  port.onMessage.addListener((m) => {
    if (seaPort !== port || !m) return;
    if (m.error) {
      post({ type: "seaEnd", message: m.error });
      seaStop();
    } else if (m.sea === "config") {
      const d = bytesOf(m.description).buffer;
      post({ type: "seaConfig", codec: m.codec, w: m.w, h: m.h, fps: m.fps, description: d }, [d]);
    } else if (m.sea === "frame") {
      const d = bytesOf(m.data).buffer;
      post({ type: "seaChunk", key: !!m.key, ts: m.ts, data: d }, [d]);
    }
  });
  port.onDisconnect.addListener(() => {
    const err = chrome.runtime.lastError;
    if (seaPort !== port) return;
    seaPort = null;
    post({ type: "seaEnd", message: (err && err.message) || "the stream ended" });
  });
  // (always midday under a clear sky in a call, whatever the desktop's hour and weather: hour in tenths of the
  // sun's day, 120 midday; weather 0 clear; FlowWallpaper's hourChoices / weatherChoices)
  port.postMessage({ event: "wallpaper_stream", width: 1280, height: 720, fps: 30, hour: 120, weather: 0 });
}

function post(msg, transfer) {
  window.parent.postMessage(msg, PARENT_ORIGIN, transfer || []);
}

async function create(delegate) {
  const h = await HandLandmarker.createFromOptions(FILESET, {
    baseOptions: { modelAssetPath: url("vendor/vanish/models/hand_landmarker.task"), delegate },
    runningMode: "VIDEO",
    numHands: 2,
    minHandDetectionConfidence: 0.5,
    minHandPresenceConfidence: 0.5,
    minTrackingConfidence: 0.5,
  });
  const s = await ImageSegmenter.createFromOptions(FILESET, {
    baseOptions: { modelAssetPath: url("vendor/vanish/models/selfie_segmenter_landscape.tflite"), delegate },
    runningMode: "VIDEO",
    outputConfidenceMasks: true,
    outputCategoryMask: false,
  });
  return { h, s };
}

async function boot() {
  let delegate = "GPU";
  try {
    ({ h: hands, s: segmenter } = await create("GPU"));
  } catch (e) {
    console.warn(LOG, "GPU delegate failed, using CPU", e);
    delegate = "CPU";
    ({ h: hands, s: segmenter } = await create("CPU"));
  }
  console.log(LOG, "ready", delegate);
  post({ type: "ready", delegate });
}

function nextTs() {
  // MediaPipe wants strictly increasing timestamps per task.
  const t = Math.max(performance.now(), lastTs + 1);
  lastTs = t;
  return t;
}

function analyse(id, bitmap) {
  const t0 = performance.now();
  const ts = nextTs();
  let handList = [];
  let mask = null, mw = 0, mh = 0;
  try {
    const r = hands.detectForVideo(bitmap, ts);
    handList = (r.landmarks || []).map((lm) => lm.map((p) => ({ x: p.x, y: p.y, z: p.z })));
  } catch (e) {
    console.warn(LOG, "hands failed", e);
  }
  try {
    segmenter.segmentForVideo(bitmap, ts, (res) => {
      const masks = res.confidenceMasks || [];
      // selfie_segmenter has one output: person confidence. A two-class
      // model puts the person second.
      const m = masks.length >= 2 ? masks[1] : masks[0];
      if (!m) return;
      const f = m.getAsFloat32Array();
      mw = m.width; mh = m.height;
      mask = new Uint8Array(f.length);
      for (let i = 0; i < f.length; i++) mask[i] = f[i] * 255;
    });
  } catch (e) {
    console.warn(LOG, "segmenter failed", e);
  }
  bitmap.close?.();
  const msg = { type: "result", id, hands: handList, mask, mw, mh, ms: performance.now() - t0 };
  post(msg, mask ? [mask.buffer] : []);
}

function toBitmapSource(msg) {
  if (msg.bitmap) return msg.bitmap;
  if (msg.pixels) return new ImageData(new Uint8ClampedArray(msg.pixels), msg.w, msg.h);
  return null;
}

window.addEventListener("message", async (event) => {
  if (event.origin !== PARENT_ORIGIN || event.source !== window.parent) return;
  const msg = event.data || {};
  try {
    switch (msg.type) {
      case "frame": {
        const src = toBitmapSource(msg);
        if (!src) return;
        if (!hands || !segmenter) {
          src.close?.();
          post({ type: "result", id: msg.id, hands: [], mask: null, mw: 0, mh: 0, ms: 0, notReady: true });
          return;
        }
        analyse(msg.id, src);
        break;
      }
      case "loadRoom": {
        const key = "vanishRoom:" + msg.key;
        const got = await chrome.storage.local.get(key);
        post({ type: "room", key: msg.key, room: got[key] || null });
        break;
      }
      case "saveRoom":
        await chrome.storage.local.set({ ["vanishRoom:" + msg.key]: msg.room });
        break;
      case "loadSettings": {
        const got = await chrome.storage.local.get("vanishSettings");
        post({ type: "settings", settings: got.vanishSettings || {} });
        break;
      }
      case "seaStart":
        seaStart();
        break;
      case "seaStop":
        seaStop();
        break;
      case "seaLure":
        if (seaPort) seaPort.postMessage(msg.off ? { event: "wallpaper_lure", off: true } : { event: "wallpaper_lure", x: msg.x, y: msg.y });
        break;
      case "saveSettings":
        await chrome.storage.local.set({ vanishSettings: msg.settings || {} });
        break;
    }
  } catch (e) {
    console.warn(LOG, msg.type, e);
  }
});

boot().catch((e) => {
  console.error(LOG, "boot failed", e);
  post({ type: "error", message: String(e && e.message || e) });
});
