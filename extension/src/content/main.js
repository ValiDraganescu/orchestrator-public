// === Orchestrator Main Content Script ===
// Boot, message router, initialization

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const LOG_PREFIX = "[Orchestrator]";

  function log(...args) {
    console.log(LOG_PREFIX, ...args);
  }

  function logError(...args) {
    console.error(LOG_PREFIX, ...args);
  }

  // === Generic text insertion (kept for showNotification flows) ===

  function insertText(text) {
    const active = document.activeElement;
    log("insertText: activeElement =", active?.tagName, active?.id);

    if (active && (active.tagName === "INPUT" || active.tagName === "TEXTAREA")) {
      const start = active.selectionStart;
      const end = active.selectionEnd;
      const before = active.value.substring(0, start);
      const after = active.value.substring(end);
      active.value = before + text + after;
      active.selectionStart = active.selectionEnd = start + text.length;
      active.dispatchEvent(new Event("input", { bubbles: true }));
      active.dispatchEvent(new Event("change", { bubbles: true }));
      window.Orchestrator.showNotification("Response inserted.");
      return;
    }

    const editable = findContentEditable(active);
    if (editable) {
      editable.focus();
      document.execCommand("insertText", false, text);
      window.Orchestrator.showNotification("Response inserted.");
      return;
    }

    window.Orchestrator.showNotification("No focused input field found. Copied to clipboard.");
    navigator.clipboard.writeText(text).catch((err) => {
      logError("insertText: clipboard write failed:", err);
      window.Orchestrator.showNotification("Could not paste or copy response.", { isError: true });
    });
  }

  function findContentEditable(el) {
    let node = el;
    while (node && node !== document.body) {
      if (node.isContentEditable) return node;
      node = node.parentElement;
    }
    return null;
  }

  // === Message listener ===

  browser.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    log("received message:", msg.action);

    if (msg.action === "getSelection") {
      const text = window.getSelection().toString().trim();
      log("getSelection: length =", text.length);
      sendResponse({ text });
      return;
    }

    if (msg.action === "pasteResult") {
      log("pasteResult: response length =", msg.text.length);
      insertText(msg.text);
      return;
    }

    if (msg.action === "showError") {
      logError("showError:", msg.text);
      window.Orchestrator.showNotification(msg.text, { isError: true });
      return;
    }

    if (msg.action === "showLoading") {
      log("showLoading:", msg.text);
      window.Orchestrator.showNotification(msg.text, { persistent: true });
      return;
    }

    if (msg.action === "showNotification") {
      log("showNotification:", msg.message, "isError:", msg.isError);
      window.Orchestrator.showNotification(msg.message, { isError: msg.isError });
      if (sendResponse) sendResponse({ ok: true });
      return;
    }
  });

  // === Initialization ===

  function init() {
    log("content script loaded on", window.location.href);

    window.Orchestrator.detectPasswordFields();
    window.Orchestrator.detectFormSubmission();
    window.Orchestrator.recoverPendingCredentials();

    const observer = new MutationObserver(() => {
      window.Orchestrator.schedulePasswordDetection();
    });
    observer.observe(document.body, { childList: true, subtree: true });

    log("init complete");
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
