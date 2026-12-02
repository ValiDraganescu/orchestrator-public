// === Orchestrator Photo Cam (page world, every site) ===
// Stream a photo instead of your camera. When a site asks for the camera, it
// gets a MediaStreamTrackGenerator track instead of the real one. That track
// carries either the live camera (frames passed through untouched) or the
// photo you picked for this site (repainted 15 times a second), and it can
// switch either way mid-call without the site noticing. While a photo is on,
// the real camera is stopped (its light goes off). Coming back to live opens
// it again with the site's original constraints.
//
// The choice lives in the isolated world (photo-cam-bridge.js: storage, the
// pill), which posts it here as { mode, photoId, photo: Blob }.
//
// Not a security boundary: a hostile page can reach the native getUserMedia
// in other ways. It is a convenience for sites you use; the browser's camera
// indicator stays the truth.

(function () {
  "use strict";
  if (window.__orcPhotoCamPage) return;
  window.__orcPhotoCamPage = true;

  const LOG = "[Orchestrator Photo Cam]";
  const core = window.__orcPhotoCam && window.__orcPhotoCam.core;
  const md = window.MediaDevices && window.MediaDevices.prototype;
  if (!core || !md || typeof md.getUserMedia !== "function") return;
  if (typeof MediaStreamTrackGenerator !== "function" || typeof MediaStreamTrackProcessor !== "function") {
    console.log(LOG, "no insertable streams here; off");
    return;
  }

  const FPS = 15;
  const READY_MS = 1500; // how long a camera request waits for the stored choice
  const S = {
    choice: { mode: "live", photoId: null },
    photo: null,      // ImageBitmap of the chosen photo
    known: false,     // the bridge has answered once
    waiters: [],
    seq: 0,
    pipes: new Set(),
    error: null,
  };

  // ------------------------------------------------------------ bridge

  const target = location.origin && location.origin !== "null" ? location.origin : "*";
  function post(msg) {
    try { window.postMessage(Object.assign({ source: "orc-photo-page" }, msg), target); } catch (_e) { /* detached */ }
  }

  window.addEventListener("message", (event) => {
    const d = event.data;
    if (event.source !== window || !d || d.source !== "orc-photo-bridge") return;
    if (d.type === "choice") applyChoice(d);
  });

  async function applyChoice(d) {
    const seq = ++S.seq;
    let mode = d.mode === "photo" && d.photo instanceof Blob ? "photo" : "live";
    let bmp = null;
    if (mode === "photo") {
      try {
        bmp = await createImageBitmap(d.photo);
      } catch (e) {
        console.warn(LOG, "could not decode the photo; staying live", e);
        mode = "live";
      }
    }
    if (seq !== S.seq) { if (bmp) bmp.close(); return; }
    const old = S.photo;
    S.choice = { mode, photoId: mode === "photo" ? d.photoId || null : null };
    S.photo = bmp;
    S.known = true;
    S.error = null;
    for (const w of S.waiters.splice(0)) w();
    await Promise.all([...S.pipes].map((p) => p.apply()));
    if (old && old !== bmp) old.close();
    report();
  }

  function ready() {
    if (S.known) return Promise.resolve();
    post({ type: "hello" });
    return new Promise((resolve) => {
      S.waiters.push(resolve);
      setTimeout(resolve, READY_MS);
    });
  }

  function report() {
    let live = 0;
    for (const p of S.pipes) if (p.raw) live++;
    post({ type: "active", count: S.pipes.size, live, mode: S.choice.mode, photoId: S.choice.photoId, error: S.error });
  }

  // ---------------------------------------------------------- pipeline

  const inner = md.getUserMedia; // the native one, or Vanish Cam's wrap on Meet

  class Pipe {
    constructor(video) {
      this.video = video && typeof video === "object" ? video : {};
      this.applied = null;       // constraints the site applied since
      this.gen = new MediaStreamTrackGenerator({ kind: "video" });
      this.writer = this.gen.writable.getWriter();
      this.raw = null;
      this.reader = null;
      this.loop = 0;
      this.mode = null;          // "live" | "photo"
      this.last = null;          // last real camera settings
      this.caps = {};
      this.label = "";
      this.canvas = null;
      this.timer = null;
      this.pending = false;
      this.refs = 1;
      this.tracks = new Set();
      this.closed = false;
      this.queue = Promise.resolve();
      this.onRawEnded = () => this.rawEnded();
      this.track = this.decorate(this.gen);
      S.pipes.add(this);
    }

    want() {
      return S.choice.mode === "photo" && S.photo ? "photo" : "live";
    }

    // Serialised: a quick photo → live → photo never interleaves.
    apply() {
      this.queue = this.queue.then(() => this.applyNow()).catch((e) => console.warn(LOG, "switch failed", e));
      return this.queue;
    }

    async applyNow() {
      if (this.closed) return;
      if (this.want() === "photo") {
        this.stopRaw();
        this.paint(S.photo);
        this.mode = "photo";
        this.startTimer();
        console.log(LOG, "streaming a photo; camera off");
        return;
      }
      if (!this.raw) {
        try {
          await this.openRaw();
        } catch (e) {
          S.error = "Camera unavailable: " + ((e && e.name) || e);
          console.warn(LOG, "could not open the camera; keeping the photo", e);
          return;
        }
      }
      this.mode = "live";
      this.stopTimer();
      console.log(LOG, "streaming the live camera");
    }

    async openRaw() {
      const video = Object.assign({}, this.video, this.applied || {});
      const stream = await inner.call(navigator.mediaDevices, { video: Object.keys(video).length ? video : true });
      for (const a of stream.getAudioTracks()) a.stop();
      const raw = stream.getVideoTracks()[0];
      if (!raw) throw new Error("no video track");
      if (this.closed) { raw.stop(); return; }
      this.adopt(raw);
    }

    adopt(raw) {
      this.raw = raw;
      this.snapshot();
      raw.addEventListener("ended", this.onRawEnded);
      const id = ++this.loop;
      const reader = (this.reader = new MediaStreamTrackProcessor({ track: raw }).readable.getReader());
      (async () => {
        while (!this.closed && id === this.loop) {
          let r;
          try { r = await reader.read(); } catch (_e) { break; }
          if (r.done) break;
          const frame = r.value;
          if (id !== this.loop || this.mode === "photo") { frame.close(); continue; }
          try {
            await this.writer.write(frame);
          } catch (_e) {
            try { frame.close(); } catch (_e2) { /* already */ }
            this.end();
            break;
          }
        }
      })();
    }

    snapshot() {
      const r = this.raw;
      if (!r) return;
      try { this.last = r.getSettings(); } catch (_e) { /* keep */ }
      try { this.caps = r.getCapabilities ? r.getCapabilities() : {}; } catch (_e) { /* keep */ }
      this.label = r.label || this.label;
    }

    stopRaw() {
      const raw = this.raw;
      if (!raw) return;
      this.snapshot();
      this.loop++;
      this.raw = null;
      raw.removeEventListener("ended", this.onRawEnded);
      try { this.reader && this.reader.cancel().catch(() => {}); } catch (_e) { /* already */ }
      this.reader = null;
      try { raw.stop(); } catch (_e) { /* already */ }
    }

    // The device went away (unplugged, revoked) while live: end like a camera would.
    rawEnded() {
      if (this.closed) return;
      for (const t of this.tracks) {
        try { t.dispatchEvent(new Event("ended")); } catch (_e) { /* ignore */ }
      }
      this.end();
    }

    paint(bmp) {
      const size = core.outputSize(this.video, this.last);
      if (!this.canvas || this.canvas.width !== size.width || this.canvas.height !== size.height) {
        this.canvas = new OffscreenCanvas(size.width, size.height);
      }
      const ctx = this.canvas.getContext("2d");
      const r = core.coverRect(bmp.width, bmp.height, size.width, size.height);
      ctx.drawImage(bmp, r.sx, r.sy, r.sw, r.sh, 0, 0, size.width, size.height);
    }

    startTimer() {
      if (this.timer) return;
      const tick = () => {
        if (this.closed || this.mode !== "photo" || this.pending || !this.canvas) return;
        this.pending = true;
        let f;
        try {
          f = new VideoFrame(this.canvas, { timestamp: Math.round(performance.now() * 1000), duration: Math.round(1e6 / FPS) });
        } catch (e) {
          this.pending = false;
          console.warn(LOG, "photo frame failed", e);
          return;
        }
        this.writer.write(f)
          .catch(() => { try { f.close(); } catch (_e) { /* already */ } })
          .finally(() => { this.pending = false; });
      };
      tick();
      this.timer = setInterval(tick, Math.round(1000 / FPS));
    }

    stopTimer() {
      if (this.timer) clearInterval(this.timer);
      this.timer = null;
    }

    settings() {
      if (this.raw) return Object.assign({}, this.raw.getSettings());
      const s = Object.assign({}, this.last || {});
      if (this.canvas) {
        s.width = this.canvas.width;
        s.height = this.canvas.height;
        s.aspectRatio = this.canvas.width / this.canvas.height;
      }
      s.frameRate = FPS;
      if (!s.deviceId) s.deviceId = "orchestrator-photo-cam";
      return s;
    }

    // Make the generator look like the camera: label, settings and
    // constraints come from the real track (or the last one we had).
    decorate(track) {
      const nativeStop = track.stop.bind(track);
      const nativeClone = track.clone.bind(track);
      let stopped = false;
      try {
        Object.defineProperty(track, "label", {
          get: () => (this.raw ? this.raw.label : this.label || "Photo Cam"),
          configurable: true,
        });
      } catch (_e) { /* keep native */ }
      track.getSettings = () => this.settings();
      track.getCapabilities = () => (this.raw && this.raw.getCapabilities ? this.raw.getCapabilities() : Object.assign({}, this.caps));
      track.getConstraints = () => (this.raw ? this.raw.getConstraints() : Object.assign({}, this.video, this.applied || {}));
      track.applyConstraints = async (c) => {
        if (this.raw) await this.raw.applyConstraints(c);
        this.applied = Object.assign({}, this.applied || {}, c || {});
        this.snapshot();
        if (this.mode === "photo" && S.photo) this.paint(S.photo);
      };
      track.stop = () => {
        if (stopped) return;
        stopped = true;
        nativeStop();
        this.tracks.delete(track);
        if (--this.refs <= 0) this.end();
      };
      track.clone = () => {
        const c = nativeClone();
        this.refs++;
        return this.decorate(c);
      };
      this.tracks.add(track);
      return track;
    }

    end() {
      if (this.closed) return;
      this.closed = true;
      this.stopRaw();
      this.stopTimer();
      this.writer.close().catch(() => {});
      S.pipes.delete(this);
      report();
      console.log(LOG, "camera released");
    }
  }

  // ------------------------------------------------------- getUserMedia

  md.getUserMedia = async function getUserMedia(constraints) {
    const c = constraints && typeof constraints === "object" ? constraints : null;
    if (!c || !c.video) return inner.apply(this, arguments);
    await ready();

    if (S.choice.mode === "photo" && S.photo) {
      // The camera is never opened; the mic (if asked for) is.
      const stream = c.audio ? await inner.call(this, { audio: c.audio }) : new MediaStream();
      const p = new Pipe(c.video);
      await p.apply();
      stream.addTrack(p.track);
      report();
      return stream;
    }

    const stream = await inner.apply(this, arguments);
    let p = null;
    try {
      const raw = stream.getVideoTracks()[0];
      if (raw) {
        p = new Pipe(c.video);
        p.adopt(raw);
        p.mode = "live";
        stream.removeTrack(raw);
        stream.addTrack(p.track);
        report();
      }
    } catch (e) {
      console.warn(LOG, "could not wrap the camera; passing it through", e);
      if (p && !p.closed) {
        p.loop++;
        p.raw = null; // still in the stream: don't stop it
        p.end();
      }
    }
    return stream;
  };

  post({ type: "hello" });
})();
