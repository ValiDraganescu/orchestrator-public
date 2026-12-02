// === Orchestrator Photo Cam: bridge + storage (isolated world, every site) ===
// Owns the photos and the per-site choice in chrome.storage.local and tells
// the page-world wrap (photo-cam.js) what to stream: { mode, photoId, photo }.
// Only the photo picked for this site ever goes to the page, and only on a
// site where it was picked. Shows the pill (photo-cam-panel.js) while the
// page has a camera track.
//
// Storage keys:
//   photoCam.index        [{ id, w, h, thumb (base64 JPEG ≤ 240 px), added }]
//   photoCam.photo.<id>   base64 JPEG ≤ 1920 px
//   photoCam.sites        { <origin>: { mode: "photo", photoId } } (live = no entry)
//   photoCam.ui           { pos }

(function () {
  "use strict";
  const ns = globalThis.__orcPhotoCam || {};
  const core = ns.core;
  const LOG = "[Orchestrator Photo Cam]";
  if (!core || !ns.Panel || typeof chrome === "undefined" || !chrome.storage) return;

  const ORIGIN = location.origin;
  const SITE = location.host || ORIGIN;
  const MAX_PHOTOS = 12;
  const K = { index: "photoCam.index", sites: "photoCam.sites", ui: "photoCam.ui", photo: (id) => "photoCam.photo." + id };
  const target = ORIGIN && ORIGIN !== "null" ? ORIGIN : "*";

  const S = {
    loaded: false,
    index: [],
    sites: {},
    ui: {},
    thumbs: new Map(),   // id → ImageBitmap
    active: { count: 0, live: 0, error: null },
    panel: null,
    flash: null,
    busy: false,
    sent: null,          // last choice key posted to the page
  };

  const store = chrome.storage.local;
  const get = (keys) => new Promise((res) => store.get(keys, (v) => res(v || {})));
  const set = (obj) => new Promise((res, rej) => store.set(obj, () => {
    const e = chrome.runtime.lastError;
    if (e) rej(new Error(e.message)); else res();
  }));
  const remove = (keys) => new Promise((res) => store.remove(keys, () => res()));

  function toPage(msg) {
    try { window.postMessage(Object.assign({ source: "orc-photo-bridge" }, msg), target); } catch (_e) { /* detached */ }
  }

  function choice() {
    return core.choiceFor(S.sites, ORIGIN, S.index.map((p) => p.id));
  }

  async function sendChoice(force) {
    if (!S.loaded) return;
    const c = choice();
    const key = c.mode + ":" + (c.photoId || "");
    if (!force && key === S.sent) return;
    S.sent = key;
    let photo = null;
    if (c.mode === "photo") {
      const v = await get(K.photo(c.photoId));
      const b64 = v[K.photo(c.photoId)];
      if (b64) photo = new Blob([core.base64ToBytes(b64)], { type: "image/jpeg" });
    }
    if (key !== S.sent) return; // a newer choice went out meanwhile
    toPage({ type: "choice", mode: photo ? "photo" : "live", photoId: photo ? c.photoId : null, photo });
  }

  // ------------------------------------------------------------ page

  window.addEventListener("message", (event) => {
    const d = event.data;
    if (event.source !== window || !d || d.source !== "orc-photo-page") return;
    if (d.type === "hello") sendChoice(true);
    else if (d.type === "active") {
      S.active = { count: d.count | 0, live: d.live | 0, error: typeof d.error === "string" ? d.error : null };
      render();
    }
  });

  // ------------------------------------------------------------ photos

  async function thumbsFor(index) {
    for (const p of index) {
      if (S.thumbs.has(p.id) || !p.thumb) continue;
      try {
        S.thumbs.set(p.id, await createImageBitmap(new Blob([core.base64ToBytes(p.thumb)], { type: "image/jpeg" })));
      } catch (_e) { /* skip a bad thumb */ }
    }
    for (const [id, bmp] of S.thumbs) {
      if (!index.some((p) => p.id === id)) { bmp.close(); S.thumbs.delete(id); }
    }
  }

  async function jpeg(bmp, max, quality) {
    const f = core.fitWithin(bmp.width, bmp.height, max);
    const c = new OffscreenCanvas(f.w, f.h);
    const ctx = c.getContext("2d");
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(bmp, 0, 0, f.w, f.h);
    const blob = await c.convertToBlob({ type: "image/jpeg", quality });
    return { w: f.w, h: f.h, b64: core.bytesToBase64(new Uint8Array(await blob.arrayBuffer())) };
  }

  async function addPhoto(file) {
    if (S.index.length >= MAX_PHOTOS) return flash(`${MAX_PHOTOS} photos at most. Remove one first.`);
    S.busy = true;
    render();
    try {
      let bmp;
      try {
        bmp = await createImageBitmap(file, { imageOrientation: "from-image" });
      } catch (_e) {
        throw new Error("Can't read that image. Try a JPEG or PNG.");
      }
      const full = await jpeg(bmp, core.MAX_SIDE, 0.9);
      const thumb = await jpeg(bmp, 240, 0.8);
      bmp.close();
      const id = Date.now().toString(36) + Math.random().toString(36).slice(2, 7);
      const index = S.index.concat([{ id, w: full.w, h: full.h, thumb: thumb.b64, added: Date.now() }]);
      const sites = Object.assign({}, S.sites, { [ORIGIN]: { mode: "photo", photoId: id } });
      await set({ [K.photo(id)]: full.b64, [K.index]: index, [K.sites]: sites });
      console.log(LOG, "photo added", id, full.w + "×" + full.h);
    } catch (e) {
      flash(e.message || String(e));
    } finally {
      S.busy = false;
      render();
    }
  }

  async function deletePhoto(id) {
    const index = S.index.filter((p) => p.id !== id);
    const sites = {};
    for (const [o, c] of Object.entries(S.sites)) if (c.photoId !== id) sites[o] = c;
    await set({ [K.index]: index, [K.sites]: sites });
    await remove(K.photo(id));
  }

  async function pick(id) {
    const sites = Object.assign({}, S.sites);
    if (id) sites[ORIGIN] = { mode: "photo", photoId: id };
    else delete sites[ORIGIN];
    await set({ [K.sites]: sites });
  }

  function flash(text) {
    S.flash = { text, until: Date.now() + 5000 };
    render();
    setTimeout(render, 5100);
  }

  // ------------------------------------------------------------ pill

  function render() {
    if (S.active.count <= 0) {
      if (S.panel) S.panel.unmount();
      return;
    }
    if (!S.panel) {
      S.panel = new ns.Panel({
        onPick: (id) => pick(id).catch((e) => flash(e.message)),
        onAdd: (f) => addPhoto(f),
        onDelete: (id) => deletePhoto(id).catch((e) => flash(e.message)),
        onMove: (pos) => set({ [K.ui]: Object.assign({}, S.ui, { pos }) }).catch(() => {}),
      });
    }
    S.panel.mount(S.ui.pos);
    const f = S.flash && S.flash.until > Date.now() ? S.flash.text : null;
    S.panel.render({
      site: SITE,
      choice: choice(),
      photos: S.index.map((p) => ({ id: p.id, bmp: S.thumbs.get(p.id) })),
      live: S.active.live > 0,
      error: f || S.active.error,
      busy: S.busy,
    });
  }

  // ------------------------------------------------------------ boot

  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== "local") return;
    let touched = false;
    if (changes[K.index]) { S.index = changes[K.index].newValue || []; touched = true; }
    if (changes[K.sites]) { S.sites = changes[K.sites].newValue || {}; touched = true; }
    if (changes[K.ui]) S.ui = changes[K.ui].newValue || {};
    if (!touched) return;
    thumbsFor(S.index).then(render);
    sendChoice(false);
  });

  get([K.index, K.sites, K.ui]).then(async (v) => {
    S.index = Array.isArray(v[K.index]) ? v[K.index] : [];
    S.sites = v[K.sites] && typeof v[K.sites] === "object" ? v[K.sites] : {};
    S.ui = v[K.ui] && typeof v[K.ui] === "object" ? v[K.ui] : {};
    S.loaded = true;
    await sendChoice(true);
    thumbsFor(S.index).then(render);
  });
})();
