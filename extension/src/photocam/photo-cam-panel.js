// === Orchestrator Photo Cam: the pill + picker (isolated world) ===
// Shows while a site uses the camera. A round pill (📷 with a red dot when
// live, the photo itself when a photo is on); click it for the picker:
//
//   Camera on meet.google.com            ×
//   [📷 Live] [photo] [photo] [+ Photo]
//   Others see this photo. Your camera is off.
//
// Closed shadow root built by the isolated world, so the page can't read
// the photos. Thumbnails are canvases (no data: URLs, which a page CSP may
// block). Drag the pill to move it.

(function (root) {
  "use strict";
  const ns = root.__orcPhotoCam || (root.__orcPhotoCam = {});

  const CSS = `
  :host { all: initial; }
  .wrap { position: fixed; z-index: 2147483000; right: 16px; bottom: 96px; width: 40px; height: 40px;
    font: 12px/1.35 "Google Sans", Roboto, -apple-system, system-ui, sans-serif; }
  .pill { all: unset; box-sizing: border-box; width: 40px; height: 40px; border-radius: 20px; cursor: pointer;
    background: #1d2127; box-shadow: 0 6px 20px rgba(0,0,0,.45); display: grid; place-items: center;
    font-size: 19px; position: relative; overflow: hidden; touch-action: none; user-select: none;
    border: 2px solid #1d2127; }
  .pill canvas { position: absolute; inset: 0; width: 100%; height: 100%; }
  .pill.photo { border-color: #5ce1d5; }
  .dot { position: absolute; right: 5px; top: 5px; width: 7px; height: 7px; border-radius: 4px; background: #ea4335; }
  .card { position: absolute; width: 288px; background: #1d2127; color: #f1f3f4; border-radius: 14px;
    box-shadow: 0 8px 28px rgba(0,0,0,.45); padding: 10px; user-select: none; }
  .head { display: flex; align-items: center; gap: 6px; margin-bottom: 8px; }
  .title { font-weight: 600; font-size: 13px; flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .x { all: unset; cursor: pointer; width: 22px; height: 22px; border-radius: 6px; display: grid; place-items: center; color: #9aa0a6; font-size: 15px; }
  .x:hover { background: rgba(255,255,255,.08); color: #fff; }
  .grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 6px; max-height: 220px; overflow-y: auto; }
  .tile { all: unset; box-sizing: border-box; position: relative; aspect-ratio: 16 / 9; border-radius: 8px; cursor: pointer;
    background: #0b0d10; border: 2px solid transparent; display: grid; place-items: center; overflow: hidden;
    color: #bdc1c6; font-size: 11px; text-align: center; }
  .tile:hover { border-color: rgba(92,225,213,.45); }
  .tile.on { border-color: #5ce1d5; }
  .tile canvas { position: absolute; inset: 0; width: 100%; height: 100%; }
  .tile .del { all: unset; position: absolute; right: 3px; top: 3px; width: 18px; height: 18px; border-radius: 9px;
    background: rgba(0,0,0,.65); color: #fff; font-size: 11px; display: none; place-items: center; cursor: pointer; }
  .tile:hover .del { display: grid; }
  .tile.add { border: 1px dashed rgba(255,255,255,.25); }
  .note { margin: 8px 2px 0; color: #bdc1c6; }
  .note.err { color: #f28b82; }
  .hidden { display: none !important; }
  `;

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  function drawCover(canvas, bmp) {
    const ctx = canvas.getContext("2d");
    if (!ctx || !bmp) return;
    const r = ns.core.coverRect(bmp.width, bmp.height, canvas.width, canvas.height);
    ctx.drawImage(bmp, r.sx, r.sy, r.sw, r.sh, 0, 0, canvas.width, canvas.height);
  }

  class Panel {
    // handlers: { onPick(photoId | null), onAdd(File), onDelete(photoId), onMove(pos) }
    constructor(handlers) {
      this.h = handlers;
      this.open = false;
      this.pos = null;
      this.view = null;
      this.host = document.createElement("orc-photo-cam");
      const shadow = this.host.attachShadow({ mode: "closed" });
      try {
        const sheet = new CSSStyleSheet();
        sheet.replaceSync(CSS);
        shadow.adoptedStyleSheets = [sheet];
      } catch (_e) {
        shadow.appendChild(el("style", null, CSS));
      }

      this.wrap = el("div", "wrap");
      this.pill = el("button", "pill");
      this.pill.title = "Photo Cam: stream a photo instead of your camera";
      this.wrap.appendChild(this.pill);

      this.card = el("div", "card hidden");
      const head = el("div", "head");
      this.title = el("div", "title", "Camera");
      const close = el("button", "x", "×");
      close.title = "Close";
      close.addEventListener("click", () => this.setOpen(false));
      head.appendChild(this.title);
      head.appendChild(close);
      this.card.appendChild(head);
      this.grid = el("div", "grid");
      this.card.appendChild(this.grid);
      this.note = el("div", "note");
      this.card.appendChild(this.note);
      this.file = el("input");
      this.file.type = "file";
      this.file.accept = "image/*";
      this.file.className = "hidden";
      this.file.addEventListener("change", () => {
        const f = this.file.files && this.file.files[0];
        this.file.value = "";
        if (f) this.h.onAdd(f);
      });
      this.card.appendChild(this.file);
      this.wrap.appendChild(this.card);
      shadow.appendChild(this.wrap);

      this.drag();
      this.onKey = (e) => { if (e.key === "Escape" && this.open) this.setOpen(false); };
      this.onDown = (e) => { if (this.open && !e.composedPath().includes(this.host)) this.setOpen(false); };
    }

    drag() {
      let start = null;
      this.pill.addEventListener("pointerdown", (e) => {
        const r = this.wrap.getBoundingClientRect();
        start = { x: e.clientX, y: e.clientY, dx: e.clientX - r.left, dy: e.clientY - r.top, moved: false };
        this.pill.setPointerCapture(e.pointerId);
      });
      this.pill.addEventListener("pointermove", (e) => {
        if (!start) return;
        if (!start.moved && Math.abs(e.clientX - start.x) + Math.abs(e.clientY - start.y) <= 4) return;
        start.moved = true;
        this.place({ x: e.clientX - start.dx, y: e.clientY - start.dy });
      });
      this.pill.addEventListener("pointerup", () => {
        if (!start) return;
        const moved = start.moved;
        start = null;
        if (moved) this.h.onMove(this.pos);
        else this.setOpen(!this.open);
      });
    }

    place(pos) {
      const vw = window.innerWidth, vh = window.innerHeight;
      this.pos = { x: Math.max(4, Math.min(vw - 44, pos.x)), y: Math.max(4, Math.min(vh - 44, pos.y)) };
      Object.assign(this.wrap.style, { left: this.pos.x + "px", top: this.pos.y + "px", right: "auto", bottom: "auto" });
      this.anchorCard();
    }

    // The card opens away from the nearest screen edges.
    anchorCard() {
      const r = this.wrap.getBoundingClientRect();
      const up = r.top > window.innerHeight / 2, left = r.left > window.innerWidth / 2;
      Object.assign(this.card.style, {
        bottom: up ? "48px" : "auto", top: up ? "auto" : "48px",
        right: left ? "0" : "auto", left: left ? "auto" : "0",
      });
    }

    setOpen(open) {
      this.open = open;
      this.card.classList.toggle("hidden", !open);
      if (open) {
        this.anchorCard();
        document.addEventListener("keydown", this.onKey, true);
        document.addEventListener("pointerdown", this.onDown, true);
      } else {
        document.removeEventListener("keydown", this.onKey, true);
        document.removeEventListener("pointerdown", this.onDown, true);
      }
    }

    mount(pos) {
      if (!this.host.isConnected) (document.body || document.documentElement).appendChild(this.host);
      if (pos && !this.pos) this.place(pos);
    }

    unmount() {
      this.setOpen(false);
      this.host.remove();
    }

    // view: { site, choice: {mode, photoId}, photos: [{id, bmp}], live, error, busy }
    render(view) {
      this.view = view;
      const photoOn = view.choice.mode === "photo";
      const chosen = photoOn && view.photos.find((p) => p.id === view.choice.photoId);

      this.pill.textContent = "";
      this.pill.classList.toggle("photo", !!chosen);
      if (chosen && chosen.bmp) {
        const c = el("canvas");
        c.width = 80; c.height = 80;
        drawCover(c, chosen.bmp);
        this.pill.appendChild(c);
      } else {
        this.pill.appendChild(document.createTextNode("📷"));
        if (view.live) this.pill.appendChild(el("span", "dot"));
      }

      this.title.textContent = "Camera on " + view.site;
      this.grid.textContent = "";
      const live = el("button", "tile" + (photoOn ? "" : " on"), "📷 Live");
      live.title = "Your real camera";
      live.addEventListener("click", () => this.h.onPick(null));
      this.grid.appendChild(live);
      for (const p of view.photos) {
        const t = el("button", "tile" + (chosen && chosen.id === p.id ? " on" : ""));
        t.title = "Stream this photo";
        const c = el("canvas");
        c.width = 160; c.height = 90;
        drawCover(c, p.bmp);
        t.appendChild(c);
        const del = el("span", "del", "✕");
        del.title = "Remove this photo";
        del.addEventListener("click", (e) => { e.stopPropagation(); this.h.onDelete(p.id); });
        t.appendChild(del);
        t.addEventListener("click", () => this.h.onPick(p.id));
        this.grid.appendChild(t);
      }
      const add = el("button", "tile add", view.busy ? "Adding…" : "+ Photo");
      add.title = "Add a photo from your computer";
      add.addEventListener("click", () => { if (!view.busy) this.file.click(); });
      this.grid.appendChild(add);

      this.note.classList.toggle("err", !!view.error);
      this.note.textContent = view.error
        || (chosen ? "Others see this photo. Your camera is off."
          : view.photos.length ? "Others see your camera. Pick a photo to stream it instead."
            : "Others see your camera. Add a photo to stream it instead.");
    }
  }

  ns.Panel = Panel;
})(typeof globalThis !== "undefined" ? globalThis : this);
