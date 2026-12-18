// === Orchestrator Vanish Cam (page world, meet.google.com) ===
// "Log off" a meeting with a 🤙: hold it ~0.6 s and you dissolve into teal
// particles; the others see your empty room. Hold it again to come back. You
// stay in the call the whole time.
//
// How: this script runs in Meet's MAIN world at document_start and wraps
// navigator.mediaDevices.getUserMedia. Every camera track Meet gets is
// replaced by a MediaStreamTrackGenerator fed from the real camera through
// a WebGL compositor (vanish-gl.js). Small frames go to a hidden
// extension iframe (engine.html) that runs MediaPipe's hand landmarker
// (🤙) and selfie segmenter (where you are). The room is learned from the
// pixels the segmenter says are background (vanish-core.js RoomModel), so
// you can stay seated: lean left and right during "Learn room" and it sees
// behind you; what it never saw is guessed. Rooms are saved per camera.
//
// Safety: anything that fails falls back to passing the real camera
// through untouched. Audio is never replaced (only optionally disabled
// while you are gone). The panel is page DOM, never in the video.

(function () {
  "use strict";
  if (window.__orcVanishCam) return;
  window.__orcVanishCam = true;

  const ns = window.__orcVanish || {};
  const core = ns.core;
  const LOG = "[Orchestrator Vanish]";
  if (!core || !ns.Compositor || !ns.Panel || !ns.SeaFeed) {
    console.warn(LOG, "modules missing; Vanish Cam off");
    return;
  }
  const md = window.MediaDevices && window.MediaDevices.prototype;
  if (!md || typeof md.getUserMedia !== "function") return;

  const ROOM_W = 640;         // learned room resolution (width)
  const SAMPLE_W = 384;       // frames sent to the engine (width)
  const SAMPLE_MS = 50;       // at most ~20 analyses a second (a wave swing is ~250 ms)
  const LEARN_MS = 4000;      // "Learn room" window
  const REFRESH_MS = 300;     // passive room refresh cadence
  const MASK_STALE_MS = 1200; // older person mask → hide the whole frame
  const MIN_SEEN = 0.3;       // need this much of the room to vanish
  const LEARN_MIN_SAMPLES = 8; // learning runs on until this many masked frames…
  const LEARN_MAX_MS = 12000;  // …or this long, whichever comes first

  const S = {
    transition: new core.Transition(),
    gate: new core.GestureGate({ cooldownMs: 2500 }),
    wave: new core.WaveDetector(),
    // gesture = 🤙, thumbs = 👍, palm = ✋ (held), wave = 👋 (bye wave)
    settings: { gesture: true, thumbs: true, palm: true, wave: true, mute: false, fish: false, sea: false, collapsed: false, pos: null },
    engine: { url: null, origin: null, iframe: null, ready: false, error: null, inflight: 0, seq: 0, pending: new Map(), delegate: null },
    rooms: new Map(),
    learning: null,
    mask: null,
    prevMask: null,
    tightMask: null, // the person mask as the segmenter gave it: the edge of a background (the sea)
    // 🌊 the Sea Floor behind you: the feed (vanish-sea.js) and the stream's state
    sea: { feed: new ns.SeaFeed(), running: false, error: null, tries: 0, retryAt: 0 },
    hold: 0,
    pipelines: new Set(),
    primary: null,
    audio: new Set(),
    muted: new Set(),
    panel: null,
    flash: null,
    lastPanel: 0,
    lastPreview: 0,
    stats: { n: 0, ms: 0, since: 0 },
  };

  // ------------------------------------------------------- bridge
  // The isolated-world bridge (vanish-bridge.js) tells us the engine URL;
  // this world has no chrome.runtime.

  window.addEventListener("message", (event) => {
    const d = event.data;
    if (event.source !== window || !d || d.source !== "orc-vanish-bridge") return;
    if (typeof d.engine === "string" && d.engine.startsWith("chrome-extension://")) S.engine.url = d.engine;
  });

  function engineUrl() {
    if (S.engine.url) return S.engine.url;
    const a = document.documentElement && document.documentElement.dataset.orcVanishEngine;
    if (a && a.startsWith("chrome-extension://")) S.engine.url = a;
    return S.engine.url;
  }

  // ------------------------------------------------------- engine

  function ensureEngine() {
    if (S.engine.iframe || S.engine.error) return;
    const url = engineUrl();
    if (!url) {
      window.postMessage({ source: "orc-vanish-page", type: "hello" }, location.origin);
      return; // retried on the next frame
    }
    S.engine.origin = new URL(url).origin;
    const f = document.createElement("iframe");
    f.setAttribute("aria-hidden", "true");
    f.tabIndex = -1;
    f.style.cssText = "position:fixed;left:-20px;top:-20px;width:2px;height:2px;border:0;opacity:0;pointer-events:none;";
    f.src = url;
    S.engine.iframe = f;
    (document.body || document.documentElement).appendChild(f);
    console.log(LOG, "engine iframe", url);
  }

  function toEngine(msg, transfer) {
    const w = S.engine.iframe && S.engine.iframe.contentWindow;
    if (!w) return false;
    w.postMessage(msg, S.engine.origin, transfer || []);
    return true;
  }

  window.addEventListener("message", (event) => {
    if (!S.engine.iframe || event.source !== S.engine.iframe.contentWindow || event.origin !== S.engine.origin) return;
    const m = event.data || {};
    switch (m.type) {
      case "ready":
        S.engine.ready = true;
        S.engine.delegate = m.delegate;
        toEngine({ type: "loadSettings" });
        for (const p of S.pipelines) requestRoom(p.deviceId);
        break;
      case "error":
        S.engine.error = m.message || "engine failed";
        console.warn(LOG, "engine error", S.engine.error);
        break;
      case "result":
        onResult(m);
        break;
      case "room":
        onSavedRoom(m.key, m.room);
        break;
      case "settings":
        S.settings = Object.assign(S.settings, m.settings || {});
        if (S.panel) S.panel.applySettings(S.settings);
        syncSea(performance.now());
        break;
      case "seaConfig":
        if (!S.sea.running) break;
        try { S.sea.feed.configure(m); } catch (e) { S.sea.feed.error = String((e && e.message) || e); }
        break;
      case "seaChunk":
        if (S.sea.running) S.sea.feed.chunk(m);
        break;
      case "seaEnd":
        seaEnded(m.message);
        break;
    }
  });

  // ------------------------------------------------------- the sea
  // The stream runs while 🌊 is ticked and a camera is on. It is asked for
  // through the engine iframe (the native port lives there) and stopped
  // when either ends. A stream that ends by itself is tried again twice.

  function syncSea(now) {
    const want = !!S.settings.sea && S.pipelines.size > 0 && S.engine.ready;
    if (want && !S.sea.running && !S.sea.error && now >= S.sea.retryAt) {
      if (toEngine({ type: "seaStart" })) {
        S.sea.running = true;
        console.log(LOG, "sea floor asked for");
      }
    } else if (!want && S.sea.running) {
      toEngine({ type: "seaStop" });
      S.sea.running = false;
      S.sea.feed.close();
      console.log(LOG, "sea floor stopped");
    }
  }

  // ☝️ with the sea behind you: the fingertip is bait, and the helper sends
  // its tetras to it. The point is given in the sea's own picture (the sea
  // is cropped to fill the frame), a little above the tip so the fish
  // gather over the finger and not behind the hand.
  function seaLure(hands, aspect, now) {
    const L = S.sea;
    if (!L.running || !S.settings.sea) { L.lureAt = 0; return; }
    let tip = null;
    for (const lm of hands) { tip = core.pointingFinger(lm, aspect); if (tip) break; }
    if (tip) {
      const ra = (aspect > 0 ? aspect : 16 / 9) / (16 / 9); // the stream is asked for at 16:9
      const sx = Math.min(1, ra), sy = Math.min(1, 1 / ra);
      const x = (tip.x - 0.5) * sx + 0.5, y = (tip.y - 0.06 - 0.5) * sy + 0.5;
      L.lureAt = now;
      toEngine({ type: "seaLure", x: Math.min(1, Math.max(0, x)), y: Math.min(1, Math.max(0, y)) });
    } else if (L.lureAt && now - L.lureAt > 400) {
      L.lureAt = 0;
      toEngine({ type: "seaLure", off: true });
    }
  }

  function seaEnded(message) {
    if (!S.sea.running) return;
    S.sea.running = false;
    S.sea.feed.close();
    S.sea.tries++;
    console.warn(LOG, "sea floor ended:", message);
    // A reloaded extension leaves this page's engine without its APIs: asking again can't work.
    if (/context invalidated/i.test(message || "")) S.sea.error = "reload";
    else if (S.sea.tries >= 3) S.sea.error = message || "the stream ended";
    else S.sea.retryAt = performance.now() + 3000;
    renderPanel(true);
  }

  // The sea's picture now, or null: 🌊 off, not started yet, or stalled.
  function seaPicture(now) {
    return S.settings.sea ? S.sea.feed.picture(now) : null;
  }

  function saveSettings() {
    toEngine({ type: "saveSettings", settings: S.settings });
  }

  // ------------------------------------------------------- rooms

  function roomFor(deviceId, w, h) {
    const rw = Math.min(ROOM_W, w);
    const rh = Math.max(2, Math.round((rw * h) / w));
    let r = S.rooms.get(deviceId);
    if (r && r.w === rw && r.h === rh) return r;
    r = {
      deviceId, w: rw, h: rh,
      model: new core.RoomModel(rw, rh),
      image: null, version: 0, guessed: 1,
      source: "none", dirty: false, lastRender: 0, lastRefresh: 0,
      ctx: null, savedRequested: false,
    };
    S.rooms.set(deviceId, r);
    requestRoom(deviceId);
    return r;
  }

  function requestRoom(deviceId) {
    const r = S.rooms.get(deviceId);
    if (!r || r.savedRequested || !S.engine.ready) return;
    r.savedRequested = true;
    toEngine({ type: "loadRoom", key: deviceId });
  }

  function grab(room, source) {
    if (!room.ctx) room.ctx = new OffscreenCanvas(room.w, room.h).getContext("2d", { willReadFrequently: true });
    room.ctx.drawImage(source, 0, 0, room.w, room.h);
    return room.ctx.getImageData(0, 0, room.w, room.h).data;
  }

  function renderRoom(room, now) {
    const { rgba, guessed } = room.model.render();
    room.image = rgba;
    room.guessed = guessed;
    room.version++;
    room.dirty = false;
    room.lastRender = now;
  }

  async function saveRoom(room) {
    if (!room.image) return;
    try {
      const c = new OffscreenCanvas(room.w, room.h);
      c.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(room.image), room.w, room.h), 0, 0);
      const blob = await c.convertToBlob({ type: "image/jpeg", quality: 0.9 });
      const buf = new Uint8Array(await blob.arrayBuffer());
      let bin = "";
      for (let i = 0; i < buf.length; i += 0x8000) bin += String.fromCharCode.apply(null, buf.subarray(i, i + 0x8000));
      toEngine({
        type: "saveRoom", key: room.deviceId,
        room: { jpeg: btoa(bin), w: room.w, h: room.h, guessed: room.guessed, savedAt: Date.now() },
      });
    } catch (e) {
      console.warn(LOG, "save room failed", e);
    }
  }

  async function onSavedRoom(deviceId, saved) {
    const room = S.rooms.get(deviceId);
    if (!room || !saved || !saved.jpeg || room.source === "learned" || S.learning) return;
    try {
      const bin = atob(saved.jpeg);
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      const bmp = await createImageBitmap(new Blob([bytes], { type: "image/jpeg" }));
      const c = new OffscreenCanvas(room.w, room.h).getContext("2d", { willReadFrequently: true });
      c.drawImage(bmp, 0, 0, room.w, room.h);
      bmp.close();
      if (room.source === "learned" || S.learning) return;
      room.model.seed(c.getImageData(0, 0, room.w, room.h).data, 3);
      renderRoom(room, performance.now());
      room.guessed = typeof saved.guessed === "number" ? saved.guessed : 0;
      room.source = "saved";
      console.log(LOG, "room restored", deviceId.slice(0, 8));
    } catch (e) {
      console.warn(LOG, "restore room failed", e);
    }
  }

  // ------------------------------------------------------- analysis

  function sample(p, source, w, h, now) {
    if (S.engine.error && S.learning && S.learning.deviceId === p.deviceId && now - p.lastSample >= 150) {
      // No segmenter: learn the whole frame (works with you out of it).
      p.lastSample = now;
      const room = roomFor(p.deviceId, w, h);
      room.model.update(grab(room, source), null, Infinity);
      room.dirty = true;
      S.learning.samples++;
      return;
    }
    if (!S.engine.ready || S.engine.inflight || now - p.lastSample < SAMPLE_MS) return;
    p.lastSample = now;
    const room = roomFor(p.deviceId, w, h);
    const id = ++S.engine.seq;
    const learnDue = (S.learning && S.learning.deviceId === p.deviceId) || now - room.lastRefresh >= REFRESH_MS;
    let learnImg = null;
    if (learnDue) {
      learnImg = grab(room, source);
      room.lastRefresh = now;
    }
    S.engine.inflight = id;
    S.engine.pending.set(id, { deviceId: p.deviceId, learnImg, aspect: w / h, learning: !!S.learning });
    setTimeout(() => {
      if (S.engine.inflight === id) { S.engine.inflight = 0; S.engine.pending.delete(id); }
    }, 2000);
    const sh = Math.max(2, Math.round((SAMPLE_W * h) / w));
    const opts = { resizeWidth: SAMPLE_W, resizeHeight: sh, resizeQuality: "low" };
    const isFrame = typeof VideoFrame === "function" && source instanceof VideoFrame;
    const src = isFrame ? source.clone() : source;
    createImageBitmap(src, opts).then((bmp) => {
      if (isFrame) src.close();
      try {
        toEngine({ type: "frame", id, bitmap: bmp }, [bmp]);
      } catch (_e) {
        // Fallback when an ImageBitmap cannot cross: raw pixels.
        const c = new OffscreenCanvas(bmp.width, bmp.height).getContext("2d");
        c.drawImage(bmp, 0, 0);
        const px = c.getImageData(0, 0, bmp.width, bmp.height).data.buffer;
        bmp.close();
        toEngine({ type: "frame", id, pixels: px, w: SAMPLE_W, h: sh }, [px]);
      }
    }).catch((e) => {
      if (isFrame) src.close();
      if (S.engine.inflight === id) S.engine.inflight = 0;
      S.engine.pending.delete(id);
      console.warn(LOG, "sample failed", e);
    });
  }

  function onResult(m) {
    if (S.engine.inflight === m.id) S.engine.inflight = 0;
    const pend = S.engine.pending.get(m.id);
    S.engine.pending.delete(m.id);
    if (!pend || m.notReady) return;
    const now = performance.now();
    S.stats.n++;
    S.stats.ms += m.ms || 0;
    if (now - S.stats.since > 15000) {
      if (S.stats.since) {
        console.log(LOG, `engine ${(S.stats.ms / S.stats.n).toFixed(0)} ms/frame, ${(S.stats.n * 1000 / (now - S.stats.since)).toFixed(1)} analyses/s (${S.engine.delegate})`);
      }
      S.stats = { n: 0, ms: 0, since: now };
    }

    const useShaka = S.settings.gesture !== false, useThumbs = S.settings.thumbs !== false;
    const usePalm = S.settings.palm !== false, useWave = S.settings.wave !== false;
    let seen = null;
    for (const lm of m.hands || []) {
      if (useShaka && core.isShaka(lm, pend.aspect)) seen = "🤙";
      else if (useThumbs && core.isThumbsUp(lm, pend.aspect)) seen = "👍";
      else if (usePalm && core.isOpenPalm(lm, pend.aspect)) seen = "✋";
      if (seen) break;
    }
    seaLure(m.hands || [], pend.aspect, now);
    let waving = null;
    if (useWave) {
      for (const lm of m.hands || []) {
        waving = core.wavingHand(lm, pend.aspect);
        if (waving) break;
      }
    }
    if (useShaka || useThumbs || usePalm || useWave) {
      if (seen) S.lastGesture = seen; // a hold can complete on a briefly missed frame
      // An open hand still up keeps the gate shut after it fires, so a long
      // bye wave can't vanish you and bring you straight back.
      const g = S.gate.update(!!seen, now, !!waving);
      S.hold = g.hold;
      const waved = useWave && S.wave.update(waving, now);
      if (g.fired) toggle(S.lastGesture || "gesture");
      else if (waved && S.gate.trigger(now)) toggle("👋");
    } else {
      S.hold = 0;
    }

    let dilated = null;
    if (m.mask && m.mw > 0 && m.mh > 0) {
      S.tightMask = { bytes: m.mask, w: m.mw, h: m.mh, at: now, version: (S.tightMask ? S.tightMask.version : 0) + 1 };
      dilated = core.dilateMask(m.mask, m.mw, m.mh, 7);
      const held = S.prevMask && S.prevMask.length === dilated.length
        ? core.maxInto(Uint8Array.from(dilated), S.prevMask, 0.9)
        : dilated;
      S.prevMask = dilated;
      S.mask = { bytes: held, w: m.mw, h: m.mh, at: now, version: (S.mask ? S.mask.version : 0) + 1 };
    }

    if (pend.learnImg) {
      const room = S.rooms.get(pend.deviceId);
      if (room && pend.learnImg.length === room.w * room.h * 4) {
        const learning = S.learning && S.learning.deviceId === pend.deviceId;
        if (dilated) {
          const person = core.resampleMask(dilated, m.mw, m.mh, room.w, room.h);
          if (learning) room.model.update(pend.learnImg, person, Infinity, 40);
          else room.model.update(pend.learnImg, person, 40, 20);
          room.dirty = true;
          if (learning) S.learning.samples++;
        }
      }
    }
  }

  // ------------------------------------------------------- state

  function primaryRoom() {
    const p = S.primary;
    return p ? S.rooms.get(p.deviceId) : null;
  }

  function canVanish() {
    const r = primaryRoom();
    if (seaPicture(performance.now())) return !S.learning; // you vanish into the sea: no room needed
    return !!(r && r.image && !S.learning && r.model.seenFraction() >= MIN_SEEN);
  }

  function setFlash(text, ms) {
    S.flash = { text, until: performance.now() + (ms || 3500) };
  }

  function toggle(why) {
    const now = performance.now();
    if (S.transition.gone) {
      S.transition.appear(now);
      setMuted(false);
      console.log(LOG, "come back", why);
    } else {
      if (!canVanish()) {
        setFlash(S.learning ? "Still learning the room…" : "Learn the room first: press Learn room, then lean left and right.");
        return;
      }
      S.transition.vanish(now);
      if (S.settings.mute) setMuted(true);
      console.log(LOG, "vanish", why);
    }
    renderPanel(true);
  }

  function startLearning() {
    const p = S.primary;
    if (!p || S.transition.gone || S.learning) return;
    const room = roomFor(p.deviceId, p.width || 1280, p.height || 720);
    room.model.reset();
    room.image = null;
    room.source = "learning";
    const now = performance.now();
    S.learning = { deviceId: p.deviceId, start: now, until: now + LEARN_MS, samples: 0 };
    renderPanel(true);
  }

  function finishLearning(now) {
    const room = S.rooms.get(S.learning.deviceId);
    S.learning = null;
    if (!room) return;
    renderRoom(room, now);
    room.source = "learned";
    saveRoom(room);
    console.log(LOG, "room learned, guessed", (room.guessed * 100).toFixed(1) + "%");
  }

  function setMuted(on) {
    if (on) {
      for (const t of S.audio) {
        if (t.readyState === "live" && t.enabled) { t.enabled = false; S.muted.add(t); }
      }
    } else {
      for (const t of S.muted) if (t.readyState === "live") t.enabled = true;
      S.muted.clear();
    }
  }

  function tick(now) {
    S.transition.tick(now);
    if (S.learning && now >= S.learning.until &&
        (S.learning.samples >= LEARN_MIN_SAMPLES || now - S.learning.start >= LEARN_MAX_MS)) {
      finishLearning(now);
    }
    for (const room of S.rooms.values()) {
      if (!room.dirty) continue;
      const every = S.learning && S.learning.deviceId === room.deviceId ? 400 : 1500;
      if (now - room.lastRender >= every) renderRoom(room, now);
    }
    syncSea(now);
    renderPanel(false);
  }

  // "🤙 or 👍", "🤙", "👍" or null, from the gesture toggles.
  function gestures() {
    const g = [];
    if (S.settings.gesture !== false) g.push("🤙");
    if (S.settings.thumbs !== false) g.push("👍");
    if (S.settings.palm !== false) g.push("✋");
    const held = g.length < 2 ? g[0] || null : g.slice(0, -1).join(", ") + " or " + g[g.length - 1];
    if (S.settings.wave === false) return held ? "Hold " + held : null;
    return held ? `Hold ${held}, or wave 👋,` : "Wave 👋";
  }

  function statusText(now) {
    const pct = (x) => Math.round(x * 100) + "%";
    const hint = gestures() ? `${gestures()} to vanish.` : "Press Vanish.";
    if (S.engine.error) return { text: "Hand tracker failed: " + S.engine.error, error: true };
    if (S.flash && now < S.flash.until) return { text: S.flash.text };
    const st = S.transition.state;
    if (st === "vanishing") return { text: "Vanishing…" };
    if (st === "vanished") return { text: gestures() ? `You're gone. ${gestures()} to come back.` : "You're gone." };
    if (st === "appearing") return { text: "Coming back…" };
    if (S.settings.sea && !S.learning) {
      const why = S.sea.error || S.sea.feed.error;
      if (why === "reload") return { text: "The extension was reloaded after this page opened. Reload this page to get the sea floor.", error: true };
      if (why) return { text: "Sea floor: " + String(why).replace(/[.\s]+$/, "") + ". Untick 🌊 and tick it again to retry.", error: true };
      if (!seaPicture(now)) return { text: "Starting the sea floor…" };
      if (S.sea.lureAt) return { text: "The tetras are coming to your finger ☝️." };
      return { text: `The sea floor is behind you. Hold up a finger ☝️ and the tetras come to it. ${hint}` };
    }
    if (S.learning) {
      const left = Math.max(0, Math.ceil((S.learning.until - now) / 1000));
      if (left === 0) return { text: "Learning the room… almost done. Keep leaning." };
      return { text: `Learning the room… ${left}s. Lean left and right so it sees behind you.` };
    }
    if (!S.engine.ready) return { text: "Loading the hand tracker…" };
    const r = primaryRoom();
    if (!r || !r.image) return { text: "Learn the room first: press Learn room, then lean left and right." };
    if (r.source === "learned") return { text: `Room learned. ${pct(r.guessed)} was never seen and is guessed. ${hint}` };
    if (r.source === "saved") return { text: `Room from your last call (${pct(r.guessed)} guessed). Learn again if the camera moved. ${hint}` };
    const seen = r.model.seenFraction();
    if (seen < MIN_SEEN) return { text: "Learn the room first: press Learn room, then lean left and right." };
    return { text: `Room ${pct(seen)} seen. Learn room for a cleaner vanish. ${hint}` };
  }

  function renderPanel(force) {
    if (!S.panel) return;
    const now = performance.now();
    if (!force && now - S.lastPanel < 100) return;
    S.lastPanel = now;
    const s = statusText(now);
    S.panel.render({
      status: s.text,
      error: s.error,
      hold: S.hold,
      gone: S.transition.gone,
      learning: !!S.learning,
      canVanish: canVanish(),
      canLearn: !!S.primary && !S.transition.gone,
    });
  }

  function ensurePanel() {
    if (!S.panel) {
      S.panel = new ns.Panel({
        onLearn: startLearning,
        onToggle: () => toggle("button"),
        onSetting: (key, value) => {
          S.settings[key] = value;
          S.panel.applySettings(S.settings);
          saveSettings();
          if (key === "mute" && S.transition.gone) setMuted(!!value);
          if (key === "sea") {
            S.sea.error = null; S.sea.tries = 0; S.sea.retryAt = 0; S.sea.feed.error = null;
            syncSea(performance.now());
          }
          if (key === "gesture" || key === "thumbs" || key === "palm" || key === "wave") { S.gate.reset(); S.wave.reset(); }
          renderPanel(true);
        },
      });
      S.panel.applySettings(S.settings);
    }
    const mount = () => {
      if (S.pipelines.size === 0) return;
      if (!document.body) { setTimeout(mount, 200); return; }
      S.panel.mount();
      renderPanel(true);
    };
    mount();
  }

  window.addEventListener("keydown", (e) => {
    if (!e.altKey || !e.shiftKey || e.code !== "KeyV" || S.pipelines.size === 0) return;
    e.preventDefault();
    e.stopPropagation();
    toggle("shortcut");
  }, true);

  // ------------------------------------------------------- pipelines

  // While you are (partly) gone and the compositor can't run, the frame
  // shows the room (or black), never the real camera.
  function hideFrame(p, w, h) {
    if (!p.hideCanvas || p.hideCanvas.width !== w || p.hideCanvas.height !== h) p.hideCanvas = new OffscreenCanvas(w, h);
    const c = p.hideCanvas.getContext("2d");
    const room = S.rooms.get(p.deviceId);
    if (room && room.image) {
      if (p.hideVersion !== room.version) {
        p.hideRoom = new OffscreenCanvas(room.w, room.h);
        p.hideRoom.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(room.image), room.w, room.h), 0, 0);
        p.hideVersion = room.version;
      }
      c.drawImage(p.hideRoom, 0, 0, w, h);
    } else {
      c.fillStyle = "#000";
      c.fillRect(0, 0, w, h);
    }
    return p.hideCanvas;
  }

  // The canvas to send instead of the camera frame, or null to pass it through.
  function compositeFor(p, source, w, h, now, force) {
    const prog = S.transition.progress;
    const fish = !!S.settings.fish;
    const sea = seaPicture(now);
    if (!force && prog <= 0 && !fish && !sea && !(p.comp && p.comp.busy)) return null;
    if (p.compFailed) return prog > 0 ? hideFrame(p, w, h) : null;
    if (!p.comp) {
      try {
        p.comp = new ns.Compositor(p.canvas || new OffscreenCanvas(w, h));
      } catch (e) {
        p.compFailed = true;
        console.warn(LOG, "WebGL compositor unavailable; vanishing shows the still room", e);
        return prog > 0 ? hideFrame(p, w, h) : null;
      }
    }
    const room = S.rooms.get(p.deviceId);
    if (room && room.image && room.version !== p.roomVersion) {
      p.comp.setRoom(room.image, room.w, room.h);
      p.roomVersion = room.version;
    }
    // Behind you the sea wants the mask as it is (a close edge); a vanish
    // wants it widened and held, so no sliver of you is left.
    const tight = !!sea && prog <= 0 && !!S.tightMask;
    const mask = tight ? S.tightMask : S.mask;
    const fresh = mask && now - mask.at < MASK_STALE_MS && Math.abs(mask.w / mask.h - w / h) < 0.05;
    const maskKey = fresh ? (tight ? "t" : "w") + mask.version : -1;
    p.comp.tight = tight;
    p.comp.setSea(sea, S.sea.feed.version);
    if (fresh && maskKey !== p.maskVersion) {
      p.comp.setMask(mask.bytes, mask.w, mask.h, true);
      p.maskVersion = maskKey;
    } else if (!fresh) {
      p.comp.setMask(null, 0, 0, false);
      p.maskVersion = -1;
    }
    p.comp.fishOn = fish;
    p.comp.render(source, w, h, prog, now);
    return p.comp.canvas;
  }

  function step(p, source, w, h, now, force) {
    p.width = w;
    p.height = h;
    ensureEngine();
    if (S.primary === p) {
      sample(p, source, w, h, now);
      tick(now);
    }
    return compositeFor(p, source, w, h, now, force);
  }

  function preview(p, source, w, h, now) {
    if (S.primary !== p || !S.panel || now - S.lastPreview < 120) return;
    S.lastPreview = now;
    try { S.panel.drawPreview(source, w, h); } catch (_e) { /* preview is cosmetic */ }
  }

  function decorate(track, p) {
    const nativeStop = track.stop.bind(track);
    const nativeClone = track.clone.bind(track);
    let stopped = false;
    try {
      Object.defineProperty(track, "label", { get: () => p.raw.label, configurable: true });
    } catch (_e) { /* keep native */ }
    track.getSettings = () => Object.assign({}, p.raw.getSettings());
    track.getCapabilities = () => (p.raw.getCapabilities ? p.raw.getCapabilities() : {});
    track.getConstraints = () => p.raw.getConstraints();
    track.applyConstraints = (c) => p.raw.applyConstraints(c);
    track.stop = () => {
      if (stopped) return;
      stopped = true;
      nativeStop();
      release(p);
    };
    track.clone = () => {
      const c = nativeClone();
      p.refs++;
      decorate(c, p);
      return c;
    };
    p.tracks.add(track);
    return track;
  }

  function release(p) {
    p.refs--;
    if (p.refs <= 0) shutdown(p);
  }

  function shutdown(p) {
    if (p.closed) return;
    p.closed = true;
    S.pipelines.delete(p);
    try { p.raw.stop(); } catch (_e) { /* already */ }
    try { p.cleanup && p.cleanup(); } catch (_e) { /* already */ }
    if (S.primary === p) {
      S.primary = [...S.pipelines].pop() || null;
    }
    const room = S.rooms.get(p.deviceId);
    if (room && room.source !== "none" && room.source !== "learning" && !S.primary) saveRoom(room);
    if (S.pipelines.size === 0 && S.panel) S.panel.host.remove();
    syncSea(performance.now());
    console.log(LOG, "camera released");
  }

  function newPipeline(raw) {
    const settings = raw.getSettings ? raw.getSettings() : {};
    return {
      raw, deviceId: settings.deviceId || raw.label || "default",
      comp: null, canvas: null, roomVersion: -1, maskVersion: -1,
      refs: 1, tracks: new Set(), closed: false, lastSample: 0, width: 0, height: 0, cleanup: null,
    };
  }

  function start(p, track) {
    decorate(track, p);
    try { track.contentHint = p.raw.contentHint; } catch (_e) { /* optional */ }
    p.raw.addEventListener("ended", () => {
      for (const t of p.tracks) {
        try { t.dispatchEvent(new Event("ended")); } catch (_e) { /* ignore */ }
      }
      shutdown(p);
    });
    S.pipelines.add(p);
    S.primary = p;
    ensureEngine();
    ensurePanel();
    console.log(LOG, "camera wrapped", p.deviceId.slice(0, 8));
  }

  function frameInit(frame) {
    const init = { timestamp: frame.timestamp };
    if (typeof frame.duration === "number") init.duration = frame.duration;
    return init;
  }

  // Chrome: frames in, frames out, no timers (keeps running in a background tab).
  function insertablePipeline(raw) {
    const p = newPipeline(raw);
    const processor = new MediaStreamTrackProcessor({ track: raw });
    const gen = new MediaStreamTrackGenerator({ kind: "video" });
    const reader = processor.readable.getReader();
    const writer = gen.writable.getWriter();
    p.cleanup = () => {
      reader.cancel().catch(() => {});
      writer.close().catch(() => {});
    };
    let warned = false;
    (async () => {
      while (!p.closed) {
        let r;
        try { r = await reader.read(); } catch (_e) { break; }
        if (r.done) break;
        const frame = r.value;
        let out = frame;
        try {
          const w = frame.displayWidth, h = frame.displayHeight, now = performance.now();
          const canvas = step(p, frame, w, h, now, false);
          if (canvas) out = new VideoFrame(canvas, frameInit(frame));
          preview(p, out, w, h, now);
        } catch (e) {
          if (!warned) { warned = true; console.warn(LOG, "frame failed", e); }
          if (out !== frame) { try { out.close(); } catch (_e) { /* ignore */ } }
          out = frame;
          if (S.transition.progress > 0) {
            // Never show the real camera while you are meant to be gone.
            try { out = new VideoFrame(hideFrame(p, frame.displayWidth, frame.displayHeight), frameInit(frame)); } catch (_e) { /* pass */ }
          }
        }
        try {
          await writer.write(out);
        } catch (_e) {
          if (out !== frame) { try { out.close(); } catch (_e2) { /* ignore */ } }
          try { frame.close(); } catch (_e2) { /* ignore */ }
          break;
        }
        if (out !== frame) frame.close();
      }
    })();
    start(p, gen);
    return gen;
  }

  // Fallback without insertable streams: <video> → WebGL canvas → captureStream.
  function canvasPipeline(raw) {
    const p = newPipeline(raw);
    const video = document.createElement("video");
    video.muted = true;
    video.playsInline = true;
    video.srcObject = new MediaStream([raw]);
    p.canvas = document.createElement("canvas");
    p.canvas.width = 640;
    p.canvas.height = 360;
    p.comp = new ns.Compositor(p.canvas);
    const out = p.canvas.captureStream(30).getVideoTracks()[0];
    const loop = () => {
      if (p.closed) return;
      const w = video.videoWidth, h = video.videoHeight;
      if (w && h) {
        try {
          step(p, video, w, h, performance.now(), true);
          preview(p, p.canvas, w, h, performance.now());
        } catch (e) { console.warn(LOG, "frame failed", e); }
      }
      if (video.requestVideoFrameCallback) video.requestVideoFrameCallback(loop);
      else setTimeout(loop, 33);
    };
    p.cleanup = () => { video.srcObject = null; };
    video.play().then(loop).catch((e) => console.warn(LOG, "fallback video failed", e));
    start(p, out);
    return out;
  }

  function wrapVideo(stream) {
    const raw = stream.getVideoTracks()[0];
    if (!raw) return stream;
    let track;
    try {
      track = typeof MediaStreamTrackProcessor === "function" && typeof MediaStreamTrackGenerator === "function"
        ? insertablePipeline(raw)
        : canvasPipeline(raw);
    } catch (e) {
      console.warn(LOG, "could not wrap the camera; passing it through", e);
      return stream;
    }
    stream.removeTrack(raw);
    stream.addTrack(track);
    return stream;
  }

  const nativeGUM = md.getUserMedia;
  md.getUserMedia = async function getUserMedia(constraints) {
    const stream = await nativeGUM.apply(this, arguments);
    try {
      for (const a of stream.getAudioTracks()) S.audio.add(a);
      if (constraints && constraints.video) wrapVideo(stream);
    } catch (e) {
      console.warn(LOG, "wrap failed", e);
    }
    return stream;
  };

  console.log(LOG, "ready");
})();
