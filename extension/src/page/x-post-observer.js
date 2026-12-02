// === Orchestrator X drafts: CreateTweet observer (page world) ===
// Runs in x.com's MAIN world at document_start (manifest "world": "MAIN")
// so it can see the page's own network calls, which an isolated content
// script cannot. It wraps fetch and XMLHttpRequest, and when x.com's
// GraphQL CreateTweet / CreateNoteTweet call succeeds it posts the request
// body + response to the isolated content script (x-drafts-posted.js),
// which decides whether the new post belongs to a draft. An article
// publish goes to x-articles-compose.js the same way.
//
// It reads; it never changes a request or a response. Anything unexpected
// is swallowed so x.com keeps working if its client changes.

(function () {
  if (window.__orcXPostObserver) return;
  window.__orcXPostObserver = true;

  const TAG = "orc-x-create-tweet";
  const ARTICLE_TAG = "orc-x-article-publish";
  const TWEET = /\/graphql\/[^/]+\/(CreateTweet|CreateNoteTweet)(\?|$)/;
  // Article publish: the operation name is UNVERIFIED (no live capture);
  // keep in step with PUBLISH_OPERATION in x-articles-core.js.
  const ARTICLE = /\/graphql\/[^/]+\/(\w*Article\w*Publish\w*|\w*Publish\w*Article\w*)(\?|$)/;
  const PATH = { test: (url) => TWEET.test(url) || ARTICLE.test(url) };

  function emit(url, bodyText, responseText) {
    try {
      const body = typeof bodyText === "string" ? JSON.parse(bodyText) : null;
      const response = JSON.parse(responseText);
      const source = ARTICLE.test(String(url)) ? ARTICLE_TAG : TAG;
      window.postMessage({ source, url: String(url), body, response }, window.location.origin);
    } catch (_e) { /* not JSON — ignore */ }
  }

  const origFetch = window.fetch;
  if (typeof origFetch === "function") {
    window.fetch = function (input, init) {
      const url = typeof input === "string" ? input : (input && input.url) || "";
      const p = origFetch.apply(this, arguments);
      if (!PATH.test(url)) return p;
      const bodyText = init && typeof init.body === "string" ? init.body : null;
      return p.then((res) => {
        try {
          if (res && res.ok) res.clone().text().then((t) => emit(url, bodyText, t)).catch(() => {});
        } catch (_e) { /* ignore */ }
        return res;
      });
    };
  }

  const XHR = window.XMLHttpRequest;
  if (XHR && XHR.prototype) {
    const open = XHR.prototype.open;
    const send = XHR.prototype.send;
    XHR.prototype.open = function (method, url) {
      this.__orcUrl = url;
      return open.apply(this, arguments);
    };
    XHR.prototype.send = function (body) {
      if (this.__orcUrl && PATH.test(String(this.__orcUrl))) {
        const url = this.__orcUrl;
        const bodyText = typeof body === "string" ? body : null;
        this.addEventListener("load", () => {
          try {
            if (this.status >= 200 && this.status < 300) {
              const text = this.responseType === "" || this.responseType === "text"
                ? this.responseText
                : JSON.stringify(this.response);
              emit(url, bodyText, text);
            }
          } catch (_e) { /* ignore */ }
        });
      }
      return send.apply(this, arguments);
    };
  }
})();
