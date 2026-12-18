// === Orchestrator Vanish Cam: the Sea Floor behind you (page world) ===
// The Orchestrator's Sea Floor wallpaper, live, as the background of the
// camera. The wallpaper helper draws it and encodes it (H.264); the frames
// come through the extension's native host to the engine iframe, which
// hands them here as ArrayBuffers ("seaConfig", "seaChunk"). This decodes
// them (WebCodecs) and keeps the latest picture for the compositor.
//
//   feed.configure({codec, w, h, description})
//   feed.chunk({key, ts, data})
//   feed.picture(now)   the latest VideoFrame, or null when there is none
//                       or it is older than STALE_MS (the stream stalled)
//   feed.close()

(function (root) {
  "use strict";
  const ns = root.__orcVanish || (root.__orcVanish = {});
  const STALE_MS = 1500;
  const MAX_QUEUE = 8; // frames waiting to be decoded before we skip to a key frame

  class SeaFeed {
    constructor() {
      this.decoder = null;
      this.frame = null;
      this.at = 0;
      this.version = 0;
      this.waitKey = true;
      this.error = null;
    }

    get supported() { return typeof VideoDecoder === "function" && typeof EncodedVideoChunk === "function"; }

    configure(m) {
      this.close();
      if (!this.supported) { this.error = "this browser cannot decode video here"; return; }
      this.error = null;
      const decoder = new VideoDecoder({
        output: (f) => {
          if (this.decoder !== decoder) { f.close(); return; }
          if (this.frame) this.frame.close();
          this.frame = f;
          this.at = performance.now();
          this.version++;
        },
        error: (e) => {
          if (this.decoder === decoder) this.error = String((e && e.message) || e);
        },
      });
      decoder.configure({
        codec: m.codec, codedWidth: m.w, codedHeight: m.h,
        description: m.description, optimizeForLatency: true,
      });
      this.decoder = decoder;
      this.waitKey = true;
    }

    chunk(m) {
      const d = this.decoder;
      if (!d || d.state !== "configured") return;
      // Behind (a background tab, a busy page): drop up to the next key frame.
      if (!m.key && d.decodeQueueSize > MAX_QUEUE) this.waitKey = true;
      if (this.waitKey && !m.key) return;
      this.waitKey = false;
      try {
        d.decode(new EncodedVideoChunk({ type: m.key ? "key" : "delta", timestamp: m.ts, data: m.data }));
      } catch (e) {
        this.error = String((e && e.message) || e);
      }
    }

    picture(now) {
      return this.frame && now - this.at < STALE_MS ? this.frame : null;
    }

    close() {
      const d = this.decoder;
      this.decoder = null;
      if (d && d.state !== "closed") { try { d.close(); } catch (_e) { /* already */ } }
      if (this.frame) { try { this.frame.close(); } catch (_e) { /* already */ } }
      this.frame = null;
      this.at = 0;
    }
  }

  ns.SeaFeed = SeaFeed;
})(typeof window !== "undefined" ? window : globalThis);
