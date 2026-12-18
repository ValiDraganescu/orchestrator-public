// === Orchestrator Vanish Cam: the floating panel (page world) ===
// A small draggable card on the Meet page, in a closed shadow root. Only you
// see it: it is page DOM, never drawn into the outgoing camera frame.
//
//   Vanish Cam 🤙                         [–]
//   [ preview of what the others see ]
//   Room learned. 4% was never seen and is guessed. Hold 🤙, 👍 or ✋ or wave 👋 to vanish.
//   ▓▓▓▓░░░░  (gesture hold meter)
//   [ Learn room ]  [ Vanish | Come back ]
//   ☑ 🤙  ☑ 👍  ☑ ✋  ☑ 👋  ☐ 🐟  ☐ Mute mic while gone    ⌥⇧V
//
// Collapsed it is a round 🤙 button. DOM is built with createElement and
// styles with a constructed stylesheet: Meet enforces Trusted Types and a
// strict CSP, which both leave these alone.

(function (root) {
  "use strict";
  const ns = root.__orcVanish || (root.__orcVanish = {});

  const CSS = `
  :host { all: initial; }
  .card {
    position: fixed; z-index: 2147483000; width: 236px;
    background: #1d2127; color: #f1f3f4; border-radius: 14px;
    box-shadow: 0 8px 28px rgba(0,0,0,.45); padding: 10px 10px 9px;
    font: 12px/1.35 "Google Sans", Roboto, -apple-system, system-ui, sans-serif;
    user-select: none;
  }
  .head { display: flex; align-items: center; gap: 6px; cursor: grab; margin-bottom: 8px; }
  .head:active { cursor: grabbing; }
  .title { font-weight: 600; font-size: 13px; flex: 1; }
  .icon-btn {
    all: unset; cursor: pointer; width: 22px; height: 22px; border-radius: 6px;
    display: grid; place-items: center; color: #9aa0a6; font-size: 14px;
  }
  .icon-btn:hover { background: rgba(255,255,255,.08); color: #fff; }
  canvas.preview {
    display: block; width: 100%; aspect-ratio: 16 / 9; border-radius: 8px;
    background: #0b0d10; object-fit: cover;
  }
  .status { margin: 8px 2px 6px; font-weight: 600; min-height: 32px; }
  .status.err { color: #f28b82; }
  .meter { height: 4px; border-radius: 2px; background: rgba(255,255,255,.08); overflow: hidden; margin: 0 2px 8px; }
  .meter > div { height: 100%; width: 0; background: #5ce1d5; transition: width 80ms linear; }
  .row { display: flex; gap: 6px; }
  .btn {
    all: unset; flex: 1; text-align: center; cursor: pointer; padding: 7px 0;
    border-radius: 8px; background: #5ce1d5; color: #062a27; font-weight: 600;
  }
  .btn:hover { filter: brightness(1.08); }
  .btn[disabled] { opacity: .45; cursor: default; filter: none; }
  .btn.ghost { background: rgba(92,225,213,.14); color: #5ce1d5; }
  .opts { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 10px; margin-top: 8px; color: #bdc1c6; font-size: 11px; }
  .opts label { display: inline-flex; align-items: center; gap: 4px; cursor: pointer; }
  .opts input { margin: 0; accent-color: #5ce1d5; }
  .kbd { margin-left: auto; color: #80868b; }
  .pill {
    position: fixed; z-index: 2147483000; width: 44px; height: 44px; border-radius: 22px;
    background: #1d2127; box-shadow: 0 6px 20px rgba(0,0,0,.45); display: grid; place-items: center;
    font-size: 22px; cursor: pointer; user-select: none;
  }
  .pill.gone { background: #5ce1d5; }
  .hidden { display: none !important; }
  `;

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  class Panel {
    constructor(handlers) {
      this.h = handlers;
      this.host = document.createElement("orc-vanish-cam");
      const shadow = this.host.attachShadow({ mode: "closed" });
      try {
        const sheet = new CSSStyleSheet();
        sheet.replaceSync(CSS);
        shadow.adoptedStyleSheets = [sheet];
      } catch (_e) {
        shadow.appendChild(el("style", null, CSS));
      }

      const card = (this.card = el("div", "card"));
      const head = el("div", "head");
      head.appendChild(el("div", "title", "Vanish Cam 🤙"));
      const collapse = el("button", "icon-btn", "–");
      collapse.title = "Collapse";
      head.appendChild(collapse);
      card.appendChild(head);

      this.preview = el("canvas", "preview");
      this.preview.width = 320;
      this.preview.height = 180;
      card.appendChild(this.preview);

      this.status = el("div", "status", "Starting…");
      card.appendChild(this.status);
      const meter = el("div", "meter");
      this.meterFill = el("div");
      meter.appendChild(this.meterFill);
      card.appendChild(meter);

      const row = el("div", "row");
      this.learnBtn = el("button", "btn ghost", "Learn room");
      this.toggleBtn = el("button", "btn", "Vanish");
      row.appendChild(this.learnBtn);
      row.appendChild(this.toggleBtn);
      card.appendChild(row);

      const opts = el("div", "opts");
      const mk = (key, text) => {
        const l = el("label");
        const i = el("input");
        i.type = "checkbox";
        i.addEventListener("change", () => this.h.onSetting(key, i.checked));
        l.appendChild(i);
        l.appendChild(document.createTextNode(text));
        opts.appendChild(l);
        return i;
      };
      this.gestureBox = mk("gesture", "🤙");
      this.gestureBox.parentElement.title = "Hold a shaka (thumb + pinky) to vanish / come back";
      this.thumbsBox = mk("thumbs", "👍");
      this.thumbsBox.parentElement.title = "Hold a thumbs up to vanish / come back";
      this.palmBox = mk("palm", "✋");
      this.palmBox.parentElement.title = "Hold up an open palm to vanish / come back";
      this.waveBox = mk("wave", "👋");
      this.waveBox.parentElement.title = "Wave bye (open hand, side to side) to vanish / come back";
      this.fishBox = mk("fish", "🐟");
      this.fishBox.parentElement.title = "Fish swim across your camera, in front of you and behind you";
      this.seaBox = mk("sea", "🌊");
      this.seaBox.parentElement.title = "Your Orchestrator Sea Floor wallpaper, live, as your background";
      this.muteBox = mk("mute", "Mute mic while gone");
      opts.appendChild(el("span", "kbd", "⌥⇧V"));
      card.appendChild(opts);

      this.pill = el("div", "pill hidden", "🤙");
      this.pill.title = "Vanish Cam";

      shadow.appendChild(card);
      shadow.appendChild(this.pill);

      this.learnBtn.addEventListener("click", () => this.h.onLearn());
      this.toggleBtn.addEventListener("click", () => this.h.onToggle());
      collapse.addEventListener("click", () => this.h.onSetting("collapsed", true));
      let pillDragged = false;
      this.pill.addEventListener("click", () => {
        if (!pillDragged) this.h.onSetting("collapsed", false);
      });
      this.drag(head, card, () => {});
      this.drag(this.pill, this.pill, (moved) => { pillDragged = moved; });
      this.pos = null;
    }

    drag(handle, box, onEnd) {
      handle.addEventListener("pointerdown", (e) => {
        if (e.target !== handle && e.target.closest(".icon-btn")) return;
        const r = box.getBoundingClientRect();
        const dx = e.clientX - r.left, dy = e.clientY - r.top;
        const sx = e.clientX, sy = e.clientY;
        let moved = false;
        handle.setPointerCapture(e.pointerId);
        const move = (ev) => {
          if (Math.abs(ev.clientX - sx) + Math.abs(ev.clientY - sy) > 3) moved = true;
          if (!moved) return;
          this.place({ x: ev.clientX - dx, y: ev.clientY - dy });
        };
        const up = () => {
          handle.removeEventListener("pointermove", move);
          handle.removeEventListener("pointerup", up);
          onEnd(moved);
          if (moved) this.h.onSetting("pos", this.pos);
        };
        handle.addEventListener("pointermove", move);
        handle.addEventListener("pointerup", up);
      });
    }

    place(pos) {
      const vw = window.innerWidth, vh = window.innerHeight;
      const x = Math.max(4, Math.min(vw - 60, pos.x));
      const y = Math.max(4, Math.min(vh - 60, pos.y));
      this.pos = { x, y };
      for (const b of [this.card, this.pill]) {
        b.style.left = x + "px";
        b.style.top = y + "px";
        b.style.right = "auto";
        b.style.bottom = "auto";
      }
    }

    mount() {
      if (this.host.isConnected) return;
      const parent = document.body || document.documentElement;
      parent.appendChild(this.host);
      if (!this.pos) {
        for (const b of [this.card, this.pill]) {
          b.style.left = "16px";
          b.style.bottom = "96px";
        }
      }
    }

    applySettings(s) {
      this.gestureBox.checked = s.gesture !== false;
      this.thumbsBox.checked = s.thumbs !== false;
      this.palmBox.checked = s.palm !== false;
      this.waveBox.checked = s.wave !== false;
      this.fishBox.checked = !!s.fish;
      this.seaBox.checked = !!s.sea;
      this.muteBox.checked = !!s.mute;
      if (s.pos) this.place(s.pos);
      this.card.classList.toggle("hidden", !!s.collapsed);
      this.pill.classList.toggle("hidden", !s.collapsed);
    }

    // view: { status, error, hold, gone, learning, canVanish, canLearn }
    render(view) {
      this.status.textContent = view.status;
      this.status.classList.toggle("err", !!view.error);
      this.meterFill.style.width = Math.round((view.hold || 0) * 100) + "%";
      this.toggleBtn.textContent = view.gone ? "Come back" : "Vanish";
      this.toggleBtn.disabled = !view.gone && !view.canVanish;
      this.learnBtn.textContent = view.learning ? "Learning…" : "Learn room";
      this.learnBtn.disabled = !!view.learning || !view.canLearn;
      this.pill.classList.toggle("gone", !!view.gone);
    }

    drawPreview(source, w, h) {
      const c = this.preview.getContext("2d");
      if (!c) return;
      // cover-fit into 16:9
      const target = 16 / 9, ar = w / h;
      let sx = 0, sy = 0, sw = w, sh = h;
      if (ar > target) { sw = h * target; sx = (w - sw) / 2; } else { sh = w / target; sy = (h - sh) / 2; }
      c.drawImage(source, sx, sy, sw, sh, 0, 0, this.preview.width, this.preview.height);
    }
  }

  ns.Panel = Panel;
})(typeof globalThis !== "undefined" ? globalThis : this);
