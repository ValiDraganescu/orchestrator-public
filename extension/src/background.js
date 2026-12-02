const browser = globalThis.browser || globalThis.chrome;
const NATIVE_HOST = "com.orchestrator.assistant";
const LOG = "[Orchestrator bg]";

// === Pending credentials stash ===
//
// Captured at form submit, BEFORE the navigation lands. The page that
// captured them is about to be torn down, so we cannot rely on the
// content script to re-show the banner. Instead we hold the creds in
// chrome.storage.session keyed by tabId + rootDomain; the content
// script on the next page asks us for them and renders the banner.
// TTL: 5 min, so a typo'd login that lands you on a different domain
// doesn't haunt the next site you visit in that tab.

const PENDING_TTL_MS = 5 * 60 * 1000;

function pendingKey(tabId, domain) {
  return `pending:${tabId}:${domain}`;
}

async function stashPending(tabId, creds) {
  if (typeof tabId !== "number" || !creds || !creds.domain) return;
  const key = pendingKey(tabId, creds.domain);
  const record = { ...creds, tabId, stashedAt: Date.now() };
  await browser.storage.session.set({ [key]: record });
  console.log(LOG, "stashed pending creds:", key);
}

async function getPending(tabId, domain) {
  if (typeof tabId !== "number" || !domain) return null;
  const key = pendingKey(tabId, domain);
  const result = await browser.storage.session.get(key);
  const record = result[key];
  if (!record) return null;
  if (Date.now() - record.stashedAt > PENDING_TTL_MS) {
    await browser.storage.session.remove(key);
    console.log(LOG, "pending creds expired:", key);
    return null;
  }
  return record;
}

async function clearPending(tabId, domain) {
  if (typeof tabId !== "number" || !domain) return;
  const key = pendingKey(tabId, domain);
  await browser.storage.session.remove(key);
  console.log(LOG, "cleared pending creds:", key);
}

// === Email step stash (two-step logins) ===
//
// Multi-step logins collect the email on page A, then redirect to
// page B for the password. Page A has no password field, so the
// content script stashes just the email here, keyed by tab + root
// domain. When the password page captures the password, it pulls the
// email back so the saved entry has a real username. Same 5-min TTL
// as pending creds — a stale email step shouldn't haunt a later login.

function emailStepKey(tabId, domain) {
  return `emailstep:${tabId}:${domain}`;
}

async function stashEmailStep(tabId, record) {
  if (typeof tabId !== "number" || !record || !record.domain) return;
  const key = emailStepKey(tabId, record.domain);
  const stored = { ...record, tabId, stashedAt: Date.now() };
  await browser.storage.session.set({ [key]: stored });
  console.log(LOG, "stashed email step:", key);
}

async function getEmailStep(tabId, domain) {
  if (typeof tabId !== "number" || !domain) return null;
  const key = emailStepKey(tabId, domain);
  const result = await browser.storage.session.get(key);
  const record = result[key];
  if (!record) return null;
  if (Date.now() - record.stashedAt > PENDING_TTL_MS) {
    await browser.storage.session.remove(key);
    console.log(LOG, "email step expired:", key);
    return null;
  }
  return record;
}

async function clearEmailStep(tabId, domain) {
  if (typeof tabId !== "number" || !domain) return;
  const key = emailStepKey(tabId, domain);
  await browser.storage.session.remove(key);
  console.log(LOG, "cleared email step:", key);
}

// When a tab closes, evict any pending creds for it. storage.session is
// already process-scoped (survives SW restart but dies with the browser)
// so this is just hygiene — keeps the keyspace from accumulating during
// long browser sessions.
browser.tabs.onRemoved.addListener(async (tabId) => {
  const all = await browser.storage.session.get(null);
  const prefixes = [`pending:${tabId}:`, `emailstep:${tabId}:`];
  const stale = Object.keys(all).filter((k) =>
    prefixes.some((p) => k.startsWith(p))
  );
  if (stale.length > 0) {
    await browser.storage.session.remove(stale);
    console.log(LOG, "evicted", stale.length, "stashed entries for closed tab", tabId);
  }
});

browser.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  console.log(LOG, "received message:", msg.action, "from tab:", sender.tab?.id);

  if (msg.action === "stashPendingCreds") {
    stashPending(sender.tab?.id, msg.creds)
      .then(() => sendResponse({ ok: true }))
      .catch((error) => {
        console.error(LOG, "stashPending error:", error);
        sendResponse({ error: error.message || "stash failed" });
      });
    return true;
  }

  if (msg.action === "getPendingCreds") {
    getPending(sender.tab?.id, msg.domain)
      .then((record) => sendResponse({ pending: record || null }))
      .catch((error) => {
        console.error(LOG, "getPending error:", error);
        sendResponse({ error: error.message || "get failed" });
      });
    return true;
  }

  if (msg.action === "clearPendingCreds") {
    clearPending(sender.tab?.id, msg.domain)
      .then(() => sendResponse({ ok: true }))
      .catch((error) => {
        console.error(LOG, "clearPending error:", error);
        sendResponse({ error: error.message || "clear failed" });
      });
    return true;
  }

  if (msg.action === "stashEmailStep") {
    stashEmailStep(sender.tab?.id, msg.record)
      .then(() => sendResponse({ ok: true }))
      .catch((error) => {
        console.error(LOG, "stashEmailStep error:", error);
        sendResponse({ error: error.message || "stash failed" });
      });
    return true;
  }

  if (msg.action === "getEmailStep") {
    getEmailStep(sender.tab?.id, msg.domain)
      .then((record) => sendResponse({ record: record || null }))
      .catch((error) => {
        console.error(LOG, "getEmailStep error:", error);
        sendResponse({ error: error.message || "get failed" });
      });
    return true;
  }

  if (msg.action === "clearEmailStep") {
    clearEmailStep(sender.tab?.id, msg.domain)
      .then(() => sendResponse({ ok: true }))
      .catch((error) => {
        console.error(LOG, "clearEmailStep error:", error);
        sendResponse({ error: error.message || "clear failed" });
      });
    return true;
  }

  if (msg.action === "searchPasswords") {
    const domain = msg.domain;
    const mode = msg.mode || "url";
    console.log(LOG, "searching passwords:", { domain, mode });

    browser.runtime.sendNativeMessage(NATIVE_HOST, {
      event: "password_search",
      text: domain,
      mode: mode
    }).then((response) => {
      console.log(LOG, "native host response for password search");

      if (response.error) {
        sendResponse({ error: response.error });
        return;
      }

      if (response.result) {
        const entries = response.result.entries || [];
        console.log(LOG, "found", entries.length, "entries");
        sendResponse({ entries });
        return;
      }

      sendResponse({ entries: [] });
    }).catch((error) => {
      console.error(LOG, "native messaging error:", error);
      sendResponse({ error: error.message || "Native messaging error" });
    });

    return true;
  }

  if (msg.action === "fillPassword") {
    const entryId = msg.entryId;
    console.log(LOG, "fetching credentials for entry:", entryId);

    browser.runtime.sendNativeMessage(NATIVE_HOST, {
      event: "password_fill",
      text: entryId
    }).then((response) => {
      console.log(LOG, "native host response for fill");

      if (response.error) {
        sendResponse({ error: response.error });
        return;
      }

      if (response.result) {
        const credentials = response.result;
        console.log(LOG, "got credentials for user:", credentials.username);
        sendResponse({ credentials });
        return;
      }

      sendResponse({ error: "No credentials returned" });
    }).catch((error) => {
      console.error(LOG, "native messaging error:", error);
      sendResponse({ error: error.message || "Native messaging error" });
    });

    return true;
  }

  if (msg.action === "savePassword") {
    const entryData = msg.entryData;
    const tabId = sender.tab?.id;
    console.log(LOG, "saving password for:", entryData.title);

    browser.runtime.sendNativeMessage(NATIVE_HOST, {
      event: "password_save",
      data: entryData
    }).then(async (response) => {
      console.log(LOG, "native host response for save:", JSON.stringify(response));

      if (response.error) {
        sendResponse({ error: response.error });
        return;
      }

      if (response.result) {
        const result = response.result;
        console.log(LOG, "password saved successfully, entry ID:", result.id);
        if (entryData.domain) {
          await clearPending(tabId, entryData.domain);
        }
        sendResponse({ success: true, id: result.id });
        return;
      }

      sendResponse({ error: "No result returned" });
    }).catch((error) => {
      console.error(LOG, "native messaging error:", error);
      sendResponse({ error: error.message || "Native messaging error" });
    });

    return true;
  }

  return false;
});

// X drafts relay (own file). Chrome's service worker pulls it in here;
// Firefox lists it in manifest background.scripts.
if (typeof importScripts === "function") {
  importScripts("background-xdrafts.js");
}

console.log(LOG, "background script loaded");
