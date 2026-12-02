// === Orchestrator on YouTube: download buttons ===
// A split pill in the watch page's action bar, styled like YouTube's own
// like / dislike pill: "⬇ MP3 | MP4". A click asks the app (background
// relay → native host `orc` → control socket `youtube_download`) to download
// the video into the Audio tab's folder for that format; the half then shows
// the progress (`youtube_download_status`, polled every second) and "Saved".
//
// YouTube is a single-page app that re-renders the action bar: the pill is
// put back by a MutationObserver and on `yt-navigate-finish`, and the jobs
// are kept per video + format, so coming back to a video shows its download.
//
// A half whose format is already in the library (`youtube_library`: a file
// carrying this video's link, in the Audio tab's playlist or download
// folder) shows a check and says where the file is; asked once per video.

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const LOG = "[Orchestrator youtube]";
  const PILL_ID = "orc-yt-download";
  const POLL_MS = 1000;
  const DONE_SHOW_MS = 6000;

  // One fix point when YouTube moves its action bar.
  const SELECTORS = {
    actionBar: "ytd-watch-metadata #top-level-buttons-computed",
    neighbourButton: "ytd-watch-metadata #top-level-buttons-computed button:not(.orc-yt-button)",
  };

  const FORMATS = [
    { format: "audio", label: "MP3", title: "Download the audio as MP3 with Orchestrator" },
    { format: "video", label: "MP4", title: "Download the video as MP4 with Orchestrator" },
  ];

  // 24px glyphs at YouTube's weight (Material Symbols). Built with DOM calls, never innerHTML:
  // the page enforces Trusted Types.
  const ICONS = {
    download: "M12 16 7 11l1.4-1.45 2.6 2.6V4h2v8.15l2.6-2.6L17 11l-5 5Zm-6 4q-.825 0-1.413-.588T4 18v-3h2v3h12v-3h2v3q0 .825-.588 1.413T18 20H6Z",
    check: "m9 16.2-3.5-3.5-1.4 1.4L9 19 20 8l-1.4-1.4z",
  };
  const SVG_NS = "http://www.w3.org/2000/svg";

  function icon(doc, name) {
    const svg = doc.createElementNS(SVG_NS, "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("width", "24");
    svg.setAttribute("height", "24");
    svg.setAttribute("aria-hidden", "true");
    svg.setAttribute("focusable", "false");
    const path = doc.createElementNS(SVG_NS, "path");
    path.setAttribute("fill", "currentColor");
    path.setAttribute("d", ICONS[name]);
    svg.appendChild(path);
    return svg;
  }

  /** The video id of a watch / shorts URL, or null. */
  function videoId(href) {
    let url;
    try {
      url = new URL(href);
    } catch (_e) {
      return null;
    }
    if (url.pathname === "/watch") return url.searchParams.get("v");
    const shorts = url.pathname.match(/^\/(?:shorts|live)\/([\w-]{6,})/);
    return shorts ? shorts[1] : null;
  }

  /** What a half of the pill says for a job state (`youtube_download_status`),
   *  or, with no job, whether the library has it (`owned`). */
  function labelFor(status, idleLabel, owned) {
    if (!status) return owned
      ? { text: idleLabel, busy: false, icon: "check", owned: true }
      : { text: idleLabel, busy: false, icon: "download" };
    switch (status.state) {
      case "starting":
        return { text: "Starting…", busy: true, icon: "download" };
      case "installing":
        return { text: "Preparing…", busy: true, icon: "download" };
      case "downloading": {
        const pct = Math.max(0, Math.min(99, Math.round((status.progress || 0) * 100)));
        return { text: `${pct}%`, busy: true, icon: "download" };
      }
      case "converting":
        return { text: idleLabel === "MP3" ? "Converting…" : "Merging…", busy: true, icon: "download" };
      case "done":
        return { text: "Saved", busy: false, icon: "check" };
      case "failed":
        return { text: "Failed", busy: false, icon: "download", failed: true };
      default:
        return labelFor(null, idleLabel, owned);
    }
  }

  function call(event, args) {
    return new Promise((resolve, reject) => {
      try {
        browser.runtime.sendMessage({ kind: "youtube", event, args: args || {} }, (response) => {
          const lastErr = browser.runtime.lastError;
          if (lastErr) return reject(new Error(lastErr.message));
          if (!response) return reject(new Error("no response from the extension"));
          if (!response.ok) return reject(new Error(response.error || "request failed"));
          resolve(response.result);
        });
      } catch (e) {
        reject(e);
      }
    });
  }

  // "<videoId>:<format>" → { status, error, timer, doneAt }
  const jobs = new Map();

  function jobKey(id, format) {
    return `${id}:${format}`;
  }

  // videoId → { audio?: {path, in_playlist}, video?: {…} } once asked;
  // a video being asked is in `asking`.
  const library = new Map();
  const asking = new Set();

  async function askLibrary(id) {
    if (!id || library.has(id) || asking.has(id) || !(browser && browser.runtime)) return;
    asking.add(id);
    try {
      const result = await call("youtube_library", { url: `https://www.youtube.com/watch?v=${id}` });
      library.set(id, result || {});
    } catch (e) {
      console.warn(LOG, "library lookup failed:", e.message);
    } finally {
      asking.delete(id);
    }
    render();
  }

  /** The tooltip of a half the library already has. */
  function ownedTitle(file) {
    return file.in_playlist
      ? `Already in your library: ${file.path}`
      : `Already downloaded: ${file.path} (not in the playlist; a click adds it back)`;
  }

  function render() {
    const pill = document.getElementById(PILL_ID);
    if (!pill) return;
    const id = videoId(location.href);
    for (const spec of FORMATS) {
      const button = pill.querySelector(`[data-format="${spec.format}"]`);
      if (!button) continue;
      const job = id ? jobs.get(jobKey(id, spec.format)) : null;
      const owned = id ? (library.get(id) || {})[spec.format] : null;
      let view = labelFor(job && job.status, spec.label, owned);
      if (job && job.status && job.status.state === "done" && Date.now() - job.doneAt > DONE_SHOW_MS) {
        view = labelFor(null, spec.label, owned);
      }
      if (job && job.error) view = { text: "Failed", busy: false, icon: "download", failed: true };
      button.querySelector(".orc-yt-label").textContent = view.text;
      const iconBox = button.querySelector(".orc-yt-icon");
      if (iconBox.dataset.icon !== view.icon) {
        iconBox.replaceChildren(icon(document, view.icon));
        iconBox.dataset.icon = view.icon;
      }
      button.classList.toggle("orc-yt-busy", view.busy);
      button.classList.toggle("orc-yt-failed", !!view.failed);
      button.classList.toggle("orc-yt-owned", !!view.owned);
      button.disabled = view.busy;
      const status = job && job.status;
      button.title = job && job.error
        ? job.error
        : status && status.state === "failed"
          ? status.error || "The download failed"
          : status && status.state === "done"
            ? `Saved to ${status.path || status.folder}`
            : status && status.title && view.busy
              ? `Downloading “${status.title}” into ${status.folder}`
              : owned
                ? ownedTitle(owned)
                : spec.title;
    }
  }

  function poll(key) {
    const job = jobs.get(key);
    if (!job || !job.status || !job.status.id) return;
    clearTimeout(job.timer);
    job.timer = setTimeout(async () => {
      try {
        job.status = await call("youtube_download_status", { id: job.status.id });
        job.error = null;
      } catch (e) {
        job.error = e.message;
      }
      const state = job.status && job.status.state;
      if (state === "done") {
        job.doneAt = Date.now();
        const id = key.slice(0, key.lastIndexOf(":"));
        const format = key.slice(key.lastIndexOf(":") + 1);
        if (job.status.path) library.set(id, Object.assign({}, library.get(id), { [format]: { path: job.status.path, in_playlist: true } }));
        setTimeout(render, DONE_SHOW_MS + 50);
      }
      render();
      if (!job.error && state !== "done" && state !== "failed" && state !== "gone") poll(key);
    }, POLL_MS);
  }

  async function start(format) {
    const id = videoId(location.href);
    if (!id) return;
    const key = jobKey(id, format);
    const job = { status: { state: "starting" }, error: null, timer: null, doneAt: 0 };
    jobs.set(key, job);
    render();
    try {
      job.status = await call("youtube_download", { url: location.href, format });
      console.log(LOG, "started", format, id, job.status && job.status.id);
    } catch (e) {
      job.status = null;
      job.error = /not running|native host/i.test(e.message)
        ? "Orchestrator isn't running (or the extension isn't connected to it)."
        : e.message;
      console.warn(LOG, "start failed:", e.message);
    }
    render();
    poll(key);
  }

  function buildPill(doc) {
    const pill = doc.createElement("div");
    pill.id = PILL_ID;
    pill.className = "orc-yt-pill";
    FORMATS.forEach((spec, i) => {
      if (i > 0) {
        const divider = doc.createElement("div");
        divider.className = "orc-yt-divider";
        pill.appendChild(divider);
      }
      const button = doc.createElement("button");
      button.type = "button";
      button.className = "orc-yt-button";
      button.dataset.format = spec.format;
      button.setAttribute("aria-label", spec.title);
      const iconBox = doc.createElement("span");
      iconBox.className = "orc-yt-icon";
      iconBox.dataset.icon = "download";
      iconBox.appendChild(icon(doc, "download"));
      const label = doc.createElement("span");
      label.className = "orc-yt-label";
      label.textContent = spec.label;
      button.append(iconBox, label);
      button.addEventListener("click", (event) => {
        event.preventDefault();
        event.stopPropagation();
        start(spec.format);
      });
      pill.appendChild(button);
    });
    return pill;
  }

  /** Puts the pill first in the action bar (once), sized like its neighbours. */
  function ensurePill(doc) {
    if (!videoId(doc.location ? doc.location.href : location.href)) {
      const stale = doc.getElementById(PILL_ID);
      if (stale) stale.remove();
      return null;
    }
    const bar = doc.querySelector(SELECTORS.actionBar);
    if (!bar) return null;
    let pill = doc.getElementById(PILL_ID);
    if (pill && pill.parentElement === bar && bar.firstElementChild === pill) return pill;
    if (pill) pill.remove();
    const neighbour = doc.querySelector(SELECTORS.neighbourButton);
    const height = neighbour && neighbour.getBoundingClientRect().height;
    pill = buildPill(doc);
    if (height >= 28 && height <= 56) pill.style.setProperty("--orc-yt-height", `${Math.round(height)}px`);
    bar.insertBefore(pill, bar.firstElementChild);
    render();
    askLibrary(videoId(doc.location ? doc.location.href : location.href));
    return pill;
  }

  const api = { videoId, labelFor, ownedTitle, ensurePill, buildPill, render, library, SELECTORS, PILL_ID };

  if (typeof module !== "undefined" && module.exports) {
    module.exports = api;
  }
  if (typeof window !== "undefined" && window.__orcSkipAutoBoot) return;

  let scheduled = false;
  function schedule() {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => {
      scheduled = false;
      ensurePill(document);
    });
  }
  new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
  window.addEventListener("yt-navigate-finish", () => {
    const id = videoId(location.href);
    // Asked again on every visit: the file may have been added or removed since.
    if (id && !asking.has(id)) library.delete(id);
    ensurePill(document);
    render();
    askLibrary(id);
  });
  schedule();
  console.log(LOG, "loaded");
})();
