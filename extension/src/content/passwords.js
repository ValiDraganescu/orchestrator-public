// === Orchestrator Password Manager ===
// Field detection, picker modal, fill, save prompt

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const LOG_PREFIX = "[Orchestrator Passwords]";

  function log(...args) {
    console.log(LOG_PREFIX, ...args);
  }

  function logError(...args) {
    console.error(LOG_PREFIX, ...args);
  }

  // === Domain extraction ===

  function getRootDomain(url) {
    try {
      const hostname = new URL(url).hostname.toLowerCase();
      const parts = hostname.split(".");

      if (parts.length <= 2) return hostname;

      const knownSLDs = ["co", "com", "net", "org", "gov", "edu", "ac"];
      if (parts.length >= 3 && knownSLDs.includes(parts[parts.length - 2])) {
        return parts.slice(-3).join(".");
      }

      return parts.slice(-2).join(".");
    } catch (e) {
      logError("getRootDomain error:", e);
      return "";
    }
  }

  // The host a password is suggested for: the URL's host, lower-case,
  // without a leading "www." (foo.com and www.foo.com are one site) and
  // without the port. Any other subdomain is its own site: staging.foo.com
  // never gets prod.foo.com's passwords. An entry's URL may be saved without
  // a scheme ("prod.foo.com/login"), so one is assumed.
  function siteHost(url) {
    let s = (url || "").trim().toLowerCase();
    if (!s) return "";
    if (!/^[a-z][a-z0-9+.-]*:\/\//.test(s)) s = "https://" + s;
    try {
      let host = new URL(s).hostname.replace(/\.$/, "");
      if (host.startsWith("www.")) host = host.slice(4);
      return host;
    } catch (e) {
      return "";
    }
  }

  // === Password field detection ===

  let observerTimeout = null;

  function scheduleDetection() {
    if (observerTimeout) clearTimeout(observerTimeout);
    observerTimeout = setTimeout(detectPasswordFields, 250);
  }

  function detectPasswordFields() {
    const passwordFields = document.querySelectorAll('input[type="password"]');
    log("detectPasswordFields: found", passwordFields.length, "password field(s)");

    passwordFields.forEach((field) => {
      if (field.dataset.orcInjected) return;
      field.dataset.orcInjected = "true";
      field.dataset.orcFieldType = "password";

      injectPickerButton(field);
    });

    // Detect special username-only fields (multi-step logins like AWS)
    const usernameOnlySelectors = [
      'input#resolving_input'
    ];

    for (const selector of usernameOnlySelectors) {
      const field = document.querySelector(selector);
      if (field && !field.dataset.orcInjected && isVisible(field)) {
        field.dataset.orcInjected = "true";
        field.dataset.orcFieldType = "username";
        injectPickerButton(field);
        log("detectPasswordFields: injected button for username-only field:", selector);
      }
    }

    // Reposition (and prune orphaned) button overlays after every
    // detection pass — the MutationObserver that drives detection also
    // fires on layout-affecting DOM changes.
    repositionAllButtonGroups();
  }

  // === In-field button overlay ===
  //
  // The buttons live in an absolutely-positioned group appended to
  // <body>, anchored to the INSIDE right edge of the input — never as
  // a sibling of the field, which pushes the page layout around and
  // renders the key below the input on flex/grid forms.

  const buttonGroups = []; // [{ field, group }]
  let repositionListenersInstalled = false;

  function installRepositionListeners() {
    if (repositionListenersInstalled) return;
    repositionListenersInstalled = true;
    window.addEventListener("scroll", repositionAllButtonGroups, true);
    window.addEventListener("resize", repositionAllButtonGroups);
  }

  function positionButtonGroup(field, group) {
    if (!document.contains(field) || !isVisible(field)) {
      group.style.display = "none";
      return;
    }
    group.style.display = "flex";
    const rect = field.getBoundingClientRect();
    group.style.top =
      rect.top + window.scrollY + (rect.height - group.offsetHeight) / 2 + "px";
    group.style.left =
      rect.right + window.scrollX - group.offsetWidth - 6 + "px";
  }

  function repositionAllButtonGroups() {
    for (let i = buttonGroups.length - 1; i >= 0; i--) {
      const { field, group } = buttonGroups[i];
      if (!document.contains(field)) {
        log("removing orphaned button group");
        group.remove();
        buttonGroups.splice(i, 1);
        continue;
      }
      positionButtonGroup(field, group);
    }
  }

  function makeFieldButton(className, label, title) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "orc-field-btn " + className;
    btn.textContent = label;
    btn.title = title;
    return btn;
  }

  function injectPickerButton(passwordField) {
    if (!passwordField.id) {
      passwordField.id = "orc-pw-" + Math.random().toString(36).substr(2, 9);
    }

    const group = document.createElement("div");
    group.className = "orc-field-buttons";
    group.dataset.targetId = passwordField.id;

    const pickBtn = makeFieldButton("orc-password-btn", "\u{1F511}", "Pick password from vault");
    pickBtn.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      handlePickerClick(pickBtn, passwordField);
    });
    group.appendChild(pickBtn);

    if (passwordField.dataset.orcFieldType === "password") {
      const genBtn = makeFieldButton("orc-generate-btn", "✨", "Generate strong password");
      genBtn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        handleGenerateClick(passwordField);
      });
      group.appendChild(genBtn);
    }

    // Keep focus in the field while clicking our buttons.
    group.addEventListener("mousedown", (e) => e.preventDefault());

    document.body.appendChild(group);
    buttonGroups.push({ field: passwordField, group });
    positionButtonGroup(passwordField, group);
    installRepositionListeners();

    log("injected in-field buttons for field:", passwordField.id);
  }

  // === Strong password generation ===
  // Mirrors the Orchestrator app's generator (EntryEditSheet.generatePassword):
  // 20 chars, at least one lower / upper / digit / symbol, shuffled.

  function secureRandomInt(maxExclusive) {
    const limit = Math.floor(4294967296 / maxExclusive) * maxExclusive;
    const buf = new Uint32Array(1);
    do {
      crypto.getRandomValues(buf);
    } while (buf[0] >= limit);
    return buf[0] % maxExclusive;
  }

  function generateStrongPassword() {
    const lower = "abcdefghijklmnopqrstuvwxyz";
    const upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    const digits = "0123456789";
    const symbols = "!@#$%^&*()_+-=[]{}|;:,.<>?";
    const all = lower + upper + digits + symbols;

    const pick = (set) => set[secureRandomInt(set.length)];
    const chars = [pick(lower), pick(upper), pick(digits), pick(symbols)];
    for (let i = 0; i < 16; i++) chars.push(pick(all));

    for (let i = chars.length - 1; i > 0; i--) {
      const j = secureRandomInt(i + 1);
      [chars[i], chars[j]] = [chars[j], chars[i]];
    }
    return chars.join("");
  }

  function handleGenerateClick(passwordField) {
    const password = generateStrongPassword();
    setInputValue(passwordField, password);

    // Fill confirm-password fields: visible password inputs in the same
    // form/container that come AFTER the trigger field. Never earlier
    // ones — on a change-password form that would clobber the
    // "current password" field.
    const container = passwordField.closest("form")
      || passwordField.closest('[role="dialog"]')
      || passwordField.closest('[class*="modal"]')
      || passwordField.closest('[class*="form"]')
      || document;
    container.querySelectorAll('input[type="password"]').forEach((other) => {
      if (other === passwordField || !isVisible(other)) return;
      const position = passwordField.compareDocumentPosition(other);
      if (position & Node.DOCUMENT_POSITION_FOLLOWING) {
        setInputValue(other, password);
        log("handleGenerateClick: filled confirm field", other.id || other.name || "");
      }
    });

    // Deliberately do NOT touch lastFilledFromVaultAt — the generated
    // password isn't in the vault yet, so the submit-capture path must
    // stay armed to offer saving it.
    window.Orchestrator.showNotification("Strong password generated");
    log("handleGenerateClick: generated password filled");
  }

  // === Picker modal ===

  async function handlePickerClick(btn, passwordField) {
    // Asked for by root domain (the app substring-matches entry URLs), then
    // narrowed here to entries for this exact site (`siteHost`).
    const domain = getRootDomain(window.location.href);
    const pageHost = siteHost(window.location.href);
    log("handlePickerClick: domain =", domain, "site =", pageHost);

    const originalHTML = btn.innerHTML;
    btn.innerHTML = '<span class="orc-spinner"></span>';
    btn.disabled = true;

    try {
      let entries = [];

      if (domain) {
        const response = await browser.runtime.sendMessage({
          action: "searchPasswords",
          domain: domain
        });

        log("searchPasswords response (domain):", response);

        if (response.error) {
          window.Orchestrator.showNotification(response.error, { isError: true });
          return;
        }

        entries = (response.entries || []).filter((e) => pageHost && siteHost(e.url) === pageHost);
      }
      const matchedSite = entries.length > 0 ? pageHost : null;

      if (entries.length === 0) {
        log("handlePickerClick: no entries for this site, loading all passwords");
        const allResponse = await browser.runtime.sendMessage({
          action: "searchPasswords",
          domain: ""
        });

        log("searchPasswords response (all):", allResponse);

        if (allResponse.error) {
          window.Orchestrator.showNotification(allResponse.error, { isError: true });
          return;
        }

        entries = allResponse.entries || [];
      }

      if (entries.length === 0) {
        window.Orchestrator.showNotification("No passwords in vault", { isError: true });
        return;
      }

      showPasswordPicker(entries, passwordField, matchedSite);

    } catch (error) {
      logError("handlePickerClick error:", error);
      window.Orchestrator.showNotification(error.message || "Failed to search passwords", { isError: true });
    } finally {
      btn.innerHTML = originalHTML;
      btn.disabled = false;
    }
  }

  function showPasswordPicker(entries, passwordField, matchedDomain = null) {
    log("showPasswordPicker:", entries.length, "entries, matchedDomain:", matchedDomain);

    const backdrop = document.createElement("div");
    backdrop.className = "orc-picker-backdrop";

    const panel = document.createElement("div");
    panel.className = "orc-picker-panel";

    // Header
    const header = document.createElement("div");
    header.className = "orc-picker-header";

    const title = document.createElement("h2");
    title.textContent = matchedDomain ? `Passwords for ${matchedDomain}` : "All Passwords";

    const closeBtn = document.createElement("button");
    closeBtn.className = "orc-picker-close";
    closeBtn.textContent = "×";
    closeBtn.title = "Close";

    header.appendChild(title);
    header.appendChild(closeBtn);
    panel.appendChild(header);

    // Search input
    const searchContainer = document.createElement("div");
    searchContainer.className = "orc-picker-search";

    const searchInput = document.createElement("input");
    searchInput.type = "text";
    searchInput.placeholder = "Filter by name, username, or URL...";
    searchInput.className = "orc-picker-search-input";

    searchContainer.appendChild(searchInput);
    panel.appendChild(searchContainer);

    // Cards container
    const cardsContainer = document.createElement("div");
    cardsContainer.className = "orc-picker-cards";
    panel.appendChild(cardsContainer);

    function renderCards(filteredEntries) {
      cardsContainer.innerHTML = "";

      if (filteredEntries.length === 0) {
        const empty = document.createElement("div");
        empty.className = "orc-picker-empty";
        empty.textContent = "No matching passwords";
        cardsContainer.appendChild(empty);
        return;
      }

      for (const entry of filteredEntries) {
        const card = document.createElement("div");
        card.className = "orc-picker-card";

        // Username leads: entry titles are usually just the site name, and one
        // site can have many accounts — the email is what disambiguates them.
        const username = document.createElement("div");
        username.className = "orc-picker-title";
        username.textContent = entry.username || entry.title || "(no username)";

        const entryTitle = document.createElement("div");
        entryTitle.className = "orc-picker-username";
        entryTitle.textContent = entry.title || "(no title)";

        const url = document.createElement("div");
        url.className = "orc-picker-url";
        url.textContent = entry.url || "";

        card.appendChild(username);
        card.appendChild(entryTitle);
        card.appendChild(url);

        if (entry.hasTOTP) {
          const totpBadge = document.createElement("span");
          totpBadge.className = "orc-totp-badge";
          totpBadge.textContent = "2FA";
          totpBadge.title = "MFA code will be copied to clipboard";
          card.appendChild(totpBadge);
        }

        card.addEventListener("click", () => {
          handleEntrySelect(entry.id, passwordField, dismissPicker);
        });

        cardsContainer.appendChild(card);
      }
    }

    function filterEntries(query) {
      if (!query.trim()) return entries;
      const lowerQuery = query.toLowerCase();
      return entries.filter((entry) => {
        const t = (entry.title || "").toLowerCase();
        const u = (entry.username || "").toLowerCase();
        const url = (entry.url || "").toLowerCase();
        return t.includes(lowerQuery) || u.includes(lowerQuery) || url.includes(lowerQuery);
      });
    }

    renderCards(entries);

    // Picker filter input: when the user types, fire a fresh server-side
    // keyword search so entries beyond the initial domain set become
    // reachable (e.g. typing "aws acme" on aws.amazon.com surfaces an
    // entry titled "AWS OBG" whose URL doesn't contain "obg"). Empty
    // input restores the initial domain-scoped result.
    let searchToken = 0;
    let searchDebounce = null;

    searchInput.addEventListener("input", () => {
      const q = searchInput.value.trim();
      if (searchDebounce) clearTimeout(searchDebounce);

      if (!q) {
        renderCards(entries);
        return;
      }

      // Don't re-render with a local filter pass here: the initial set
      // is domain-scoped and usually doesn't contain the keyword the
      // user just typed, so a local pass would flash "no matches" until
      // the server reply lands. Keep the previously-rendered list on
      // screen until we have authoritative results from the server.

      const myToken = ++searchToken;
      searchDebounce = setTimeout(async () => {
        try {
          const response = await browser.runtime.sendMessage({
            action: "searchPasswords",
            domain: q,
            mode: "keyword"
          });
          if (myToken !== searchToken) return; // stale
          if (response.error) {
            log("keyword search error:", response.error);
            return;
          }
          // Render the server result directly (already keyword-filtered).
          renderCards(response.entries || []);
        } catch (err) {
          if (myToken !== searchToken) return;
          logError("keyword search failed:", err);
        }
      }, 150);
    });

    function dismissPicker() {
      backdrop.remove();
      panel.remove();
      document.removeEventListener("keydown", onEscape);
    }

    backdrop.addEventListener("click", dismissPicker);
    closeBtn.addEventListener("click", dismissPicker);

    function onEscape(e) {
      if (e.key === "Escape") dismissPicker();
    }
    document.addEventListener("keydown", onEscape);

    document.body.appendChild(backdrop);
    document.body.appendChild(panel);
    searchInput.focus();
  }

  async function handleEntrySelect(entryId, passwordField, dismissPicker) {
    log("handleEntrySelect:", entryId);

    try {
      const response = await browser.runtime.sendMessage({
        action: "fillPassword",
        entryId: entryId
      });

      log("fillPassword response received");

      if (response.error) {
        window.Orchestrator.showNotification(response.error, { isError: true });
        return;
      }

      const credentials = response.credentials;
      if (!credentials) {
        window.Orchestrator.showNotification("No credentials returned", { isError: true });
        return;
      }

      fillCredentials(credentials.username, credentials.password, credentials.customFields || {}, passwordField);
      lastFilledFromVaultAt = Date.now();
      dismissPicker();

      if (credentials.totpCode) {
        try {
          await navigator.clipboard.writeText(credentials.totpCode);
          window.Orchestrator.showNotification("Filled + MFA code copied");
          log("handleEntrySelect: TOTP code copied to clipboard");
        } catch (clipboardError) {
          logError("handleEntrySelect: clipboard error:", clipboardError);
          window.Orchestrator.showNotification("Filled (MFA copy failed)");
        }
      } else {
        window.Orchestrator.showNotification("Credentials filled");
      }

    } catch (error) {
      logError("handleEntrySelect error:", error);
      window.Orchestrator.showNotification(error.message || "Failed to fill credentials", { isError: true });
    }
  }

  // === Form filling ===

  function fillCredentials(username, password, customFields, triggerField) {
    log("fillCredentials: filling form");

    const fieldType = triggerField?.dataset?.orcFieldType || "password";

    if (fieldType === "username") {
      if (triggerField && username) {
        setInputValue(triggerField, username);
        log("fillCredentials: username filled (username-only field)");
      }
    } else {
      if (triggerField && password) {
        setInputValue(triggerField, password);
        log("fillCredentials: password filled");
      }

      if (username) {
        const usernameField = findUsernameField(triggerField);
        if (usernameField) {
          setInputValue(usernameField, username);
          log("fillCredentials: username filled");
        } else {
          log("fillCredentials: username field not found");
        }
      }
    }

    if (customFields && typeof customFields === "object") {
      for (const [elementId, value] of Object.entries(customFields)) {
        if (!elementId || !value) continue;

        let element = document.getElementById(elementId);
        if (!element) element = document.querySelector(`input[name="${CSS.escape(elementId)}"]`);
        if (!element) element = document.querySelector(`select[name="${CSS.escape(elementId)}"]`);

        if (element && isVisible(element)) {
          setInputValue(element, value);
          log("fillCredentials: custom field filled:", elementId);
        } else {
          log("fillCredentials: custom field element not found:", elementId);
        }
      }
    }
  }

  function setInputValue(input, value) {
    input.focus();
    input.value = value;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));

    const nativeInputValueSetter = Object.getOwnPropertyDescriptor(
      window.HTMLInputElement.prototype,
      "value"
    )?.set;
    if (nativeInputValueSetter) {
      nativeInputValueSetter.call(input, value);
      input.dispatchEvent(new Event("input", { bubbles: true }));
    }
  }

  // The nearest username input to the password field (username-field.js:
  // a form-wide search filled namecheap's footer newsletter box).
  function findUsernameField(passwordField) {
    const field = window.OrchestratorUsernameField.findUsernameField(passwordField, { isVisible });
    log("findUsernameField:", field ? `found ${field.name || field.id || field.type}` : "no username field found");
    return field;
  }

  function isVisible(element) {
    const style = window.getComputedStyle(element);
    return (
      style.display !== "none" &&
      style.visibility !== "hidden" &&
      element.offsetParent !== null
    );
  }

  // === Save Password Detection ===

  let pendingCredentials = null;
  let lastFilledFromVaultAt = 0;

  function detectFormSubmission() {
    log("detectFormSubmission: setting up form submission listeners");

    document.addEventListener("submit", handleFormSubmit, true);

    const submitTextPatterns = [
      /^(log\s*in|sign\s*in|submit|enter|continue|next|go|kirjaudu|anmelden|connexion|accedi|entrar)$/i,
      /^(log\s*in|sign\s*in|submit)/i
    ];

    function looksLikeSubmitButton(element) {
      const text = (element.textContent || element.value || "").trim().toLowerCase();
      for (const pattern of submitTextPatterns) {
        if (pattern.test(text)) return true;
      }
      const ariaLabel = (element.getAttribute("aria-label") || "").toLowerCase();
      for (const pattern of submitTextPatterns) {
        if (pattern.test(ariaLabel)) return true;
      }
      return false;
    }

    document.addEventListener("click", (e) => {
      const target = e.target;
      const clickedElement = target.closest('button, input[type="submit"], [role="button"], div, span, a');
      if (!clickedElement) return;

      const isButtonLike = clickedElement.matches('button, input[type="submit"], [role="button"]');
      const hasSubmitText = looksLikeSubmitButton(clickedElement);

      if (!isButtonLike && !hasSubmitText) return;

      const passwordField = document.querySelector('input[type="password"]');
      if (passwordField && passwordField.value) {
        log("detectFormSubmission: password field has value, capturing credentials");
        captureFormCredentialsFromField(passwordField);
      } else {
        // No password on the page — this click may be advancing the
        // email step of a two-step login. Stash the email if present.
        captureEmailStep(document);
      }
    }, true);

    document.addEventListener("keydown", (e) => {
      if (e.key === "Enter") {
        const target = e.target;
        if (target.matches('input[type="password"], input[type="text"], input[type="email"]')) {
          const passwordField = document.querySelector('input[type="password"]');
          if (passwordField && passwordField.value) {
            log("detectFormSubmission: Enter key pressed, capturing credentials");
            captureFormCredentialsFromField(passwordField);
          } else {
            // Enter on an email field with no password on the page →
            // email step of a two-step login.
            captureEmailStep(document);
          }
        }
      }
    }, true);
  }

  function handleFormSubmit(e) {
    log("handleFormSubmit: form submitted");
    const form = e.target;
    if (form && form.querySelector && form.querySelector('input[type="password"]')) {
      captureFormCredentials(form);
    } else {
      // No password field in the submitted form — this may be the
      // email step of a two-step login. Stash the email so the
      // password page can pair it with the password.
      captureEmailStep(form);
    }
  }

  // === Email step (two-step login) ===
  //
  // Multi-step logins (Google, Microsoft, many SSO flows) ask for the
  // email on page A, validate it, then redirect to page B for the
  // password. Page A has no password field, so the normal capture path
  // never fires and the email is lost when the page navigates away.
  //
  // captureEmailStep recognises a "clean" email step — exactly one
  // visible email-ish field with a value, and no password field
  // anywhere on the page — and stashes { username: <email> } in the
  // service worker keyed by tab + root domain. When the password page
  // loads, captureFormCredentials* pulls the stashed email back in.

  function findEmailStepField(scope) {
    const root = scope && scope.querySelectorAll ? scope : document;
    // If a password field exists, this is not an email-only step.
    if (document.querySelector('input[type="password"]')) return null;

    const candidates = Array.from(
      root.querySelectorAll(
        'input[type="email"], input[autocomplete="username"], input[autocomplete="email"], ' +
        'input[name*="user" i], input[name*="login" i], input[name*="email" i], ' +
        'input[id*="user" i], input[id*="login" i], input[id*="email" i], ' +
        'input#resolving_input'
      )
    ).filter((el) => isVisible(el) && el.type !== "password" && el.type !== "hidden");

    // Exactly one email-ish field with a value → unambiguous email step.
    const withValue = candidates.filter((el) => (el.value || "").trim());
    if (withValue.length === 1) return withValue[0];
    return null;
  }

  function captureEmailStep(scope) {
    const emailField = findEmailStepField(scope);
    if (!emailField) {
      log("captureEmailStep: no clean email-step field, skipping");
      return;
    }

    const email = emailField.value.trim();
    const domain = getRootDomain(window.location.href);
    if (!email || !domain) return;

    log("captureEmailStep: stashing email step for", domain);
    stashEmailStepInBackground({
      username: email,
      url: window.location.href,
      domain: domain,
      hostname: getHostname(window.location.href)
    });
  }

  function stashEmailStepInBackground(record) {
    try {
      browser.runtime.sendMessage({ action: "stashEmailStep", record }).then(
        (resp) => {
          if (resp?.error) log("stashEmailStep error:", resp.error);
          else log("stashEmailStep ok");
        },
        (err) => log("stashEmailStep rejected:", err?.message || err)
      );
    } catch (err) {
      log("stashEmailStep threw:", err?.message || err);
    }
  }

  async function getStashedEmailStep(domain) {
    if (!domain) return "";
    try {
      const resp = await browser.runtime.sendMessage({
        action: "getEmailStep",
        domain: domain
      });
      if (resp?.error) {
        log("getStashedEmailStep error:", resp.error);
        return "";
      }
      return resp?.record?.username || "";
    } catch (err) {
      log("getStashedEmailStep threw:", err?.message || err);
      return "";
    }
  }

  function getHostname(url) {
    try {
      return new URL(url).hostname;
    } catch (e) {
      return "";
    }
  }

  // Resolve the username for a captured password. Prefer a username
  // field present on the same page; fall back to the email stashed
  // from a two-step login's email step (page A). Returns "" when
  // neither is available — the save prompt then asks the user.
  async function resolveUsername(passwordField) {
    const onPage = findUsernameField(passwordField)?.value || "";
    if (onPage.trim()) return onPage.trim();

    const stashed = await getStashedEmailStep(getRootDomain(window.location.href));
    if (stashed.trim()) {
      log("resolveUsername: using email stashed from the email step:", stashed);
      return stashed.trim();
    }
    return "";
  }

  async function captureFormCredentialsFromField(passwordField) {
    const timeSinceFill = Date.now() - lastFilledFromVaultAt;
    if (lastFilledFromVaultAt > 0 && timeSinceFill < 60000) {
      log("captureFormCredentialsFromField: skipping - filled from vault recently");
      return;
    }

    const password = passwordField.value;
    if (!password) return;

    const username = await resolveUsername(passwordField);
    const hostname = getHostname(window.location.href);

    pendingCredentials = {
      username: username,
      password: password,
      url: window.location.href,
      domain: getRootDomain(window.location.href),
      hostname: hostname
    };

    log("captureFormCredentialsFromField: captured credentials for hostname", hostname);
    stashCredentialsInBackground(pendingCredentials);
    checkAndPromptSave();
  }

  async function captureFormCredentials(form) {
    const timeSinceFill = Date.now() - lastFilledFromVaultAt;
    if (lastFilledFromVaultAt > 0 && timeSinceFill < 60000) {
      log("captureFormCredentials: skipping - filled from vault recently");
      return;
    }

    const passwordField = form.querySelector('input[type="password"]');
    if (!passwordField || !passwordField.value) return;

    const password = passwordField.value;
    const username = await resolveUsername(passwordField);

    pendingCredentials = {
      username: username,
      password: password,
      url: window.location.href,
      domain: getRootDomain(window.location.href),
      hostname: getHostname(window.location.href)
    };

    log("captureFormCredentials: captured credentials for domain", pendingCredentials.domain);
    stashCredentialsInBackground(pendingCredentials);
    checkAndPromptSave();
  }

  // Fire-and-forget: stash the captured creds in the service worker
  // immediately, so a navigation that tears down this page doesn't lose
  // them. The user can then click Save on the banner that re-renders on
  // the next page. Errors are logged but don't block the synchronous
  // banner attempt — best-effort persistence on top of the in-page
  // banner, not a replacement for it.
  function stashCredentialsInBackground(creds) {
    try {
      browser.runtime.sendMessage({ action: "stashPendingCreds", creds }).then(
        (resp) => {
          if (resp?.error) log("stashPendingCreds error:", resp.error);
          else log("stashPendingCreds ok");
        },
        (err) => log("stashPendingCreds rejected:", err?.message || err)
      );
    } catch (err) {
      log("stashPendingCreds threw:", err?.message || err);
    }
  }

  async function checkAndPromptSave() {
    if (!pendingCredentials) return;

    const { username, password, url, domain, hostname } = pendingCredentials;

    try {
      const response = await browser.runtime.sendMessage({
        action: "searchPasswords",
        domain: domain
      });

      if (response.error) {
        setTimeout(() => showSavePrompt(username, password, url, hostname), 1000);
        return;
      }

      // Only an entry for the same site counts (`siteHost`): a login on
      // staging.foo.com is new even when prod.foo.com has that username.
      const site = siteHost(url);
      const entries = (response.entries || []).filter((e) => site && siteHost(e.url) === site);
      // Only treat the credentials as already-saved when we have a
      // concrete username to match on. An empty username must NOT
      // match a vault entry that happens to have a blank username —
      // that false positive silently suppresses the save prompt on
      // two-step logins where the email lived on a prior page.
      const existingEntry = username
        ? entries.find(
            (entry) =>
              (entry.username || "").toLowerCase() === username.toLowerCase()
          )
        : null;

      if (existingEntry) {
        log("checkAndPromptSave: credentials already exist for", username);
        pendingCredentials = null;
        return;
      }

      setTimeout(() => showSavePrompt(username, password, url, hostname), 500);

    } catch (error) {
      logError("checkAndPromptSave error:", error);
      setTimeout(() => showSavePrompt(username, password, url, hostname), 1000);
    }
  }

  function showSavePrompt(username, password, url, hostname) {
    log("showSavePrompt: showing save prompt for", hostname);
    removeSavePrompt();

    const prompt = document.createElement("div");
    prompt.className = "orc-save-prompt";
    prompt.id = "orc-save-prompt";

    const icon = document.createElement("span");
    icon.className = "orc-save-icon";
    icon.textContent = "🔒";

    const content = document.createElement("div");
    content.className = "orc-save-content";

    const title = document.createElement("div");
    title.className = "orc-save-title";
    title.textContent = "Save password?";

    content.appendChild(title);

    // When the username couldn't be inferred (two-step login whose
    // email step we never saw, no field on this page), show an
    // editable input so the user can supply the email/username for
    // this site instead of saving a half-blank entry.
    let emailInput = null;
    if (username) {
      const details = document.createElement("div");
      details.className = "orc-save-details";
      details.textContent = `${username} on ${hostname}`;
      content.appendChild(details);
    } else {
      emailInput = document.createElement("input");
      emailInput.type = "text";
      emailInput.className = "orc-save-email-input";
      emailInput.placeholder = "email / username";
      emailInput.autocomplete = "off";
      emailInput.spellcheck = false;
      content.appendChild(emailInput);

      const details = document.createElement("div");
      details.className = "orc-save-details";
      details.textContent = `on ${hostname}`;
      content.appendChild(details);
    }

    const buttons = document.createElement("div");
    buttons.className = "orc-save-buttons";

    const saveBtn = document.createElement("button");
    saveBtn.className = "orc-save-btn primary";
    saveBtn.textContent = "Save";
    saveBtn.addEventListener("click", () => {
      const finalUsername = emailInput ? emailInput.value.trim() : username;
      handleSavePassword(finalUsername, password, url, hostname);
    });

    if (emailInput) {
      emailInput.addEventListener("keydown", (e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          handleSavePassword(emailInput.value.trim(), password, url, hostname);
        }
      });
    }

    const dismissBtn = document.createElement("button");
    dismissBtn.className = "orc-save-btn secondary";
    dismissBtn.textContent = "Don't Save";
    dismissBtn.addEventListener("click", () => {
      removeSavePrompt();
      pendingCredentials = null;
      const domain = getRootDomain(url);
      if (domain) {
        browser.runtime.sendMessage({ action: "clearPendingCreds", domain }).catch(() => {});
      }
    });

    buttons.appendChild(saveBtn);
    buttons.appendChild(dismissBtn);

    prompt.appendChild(icon);
    prompt.appendChild(content);
    prompt.appendChild(buttons);

    document.body.appendChild(prompt);

    if (emailInput) emailInput.focus();

    setTimeout(() => {
      if (document.getElementById("orc-save-prompt")) {
        removeSavePrompt();
        pendingCredentials = null;
      }
    }, 30000);
  }

  function removeSavePrompt() {
    const existing = document.getElementById("orc-save-prompt");
    if (existing) existing.remove();
  }

  async function handleSavePassword(username, password, url, hostname) {
    log("handleSavePassword: saving for hostname", hostname);
    const saveBtn = document.querySelector(".orc-save-btn.primary");
    if (saveBtn) {
      saveBtn.disabled = true;
      saveBtn.innerHTML = '<span class="orc-spinner"></span>';
    }

    try {
      const response = await browser.runtime.sendMessage({
        action: "savePassword",
        entryData: {
          title: hostname,
          username: username,
          password: password,
          url: url,
          domain: getRootDomain(url)
        }
      });

      if (response.error) {
        window.Orchestrator.showNotification(response.error, { isError: true });
        // Keep the prompt up so the user can retry / fix the email.
        if (saveBtn) {
          saveBtn.disabled = false;
          saveBtn.textContent = "Save";
        }
        return;
      }

      window.Orchestrator.showNotification("Password saved");

      const domain = getRootDomain(url);
      if (domain) {
        browser.runtime.sendMessage({ action: "clearEmailStep", domain }).catch(() => {});
      }
      removeSavePrompt();
      pendingCredentials = null;

    } catch (error) {
      logError("handleSavePassword error:", error);
      window.Orchestrator.showNotification(error.message || "Failed to save password", { isError: true });
      removeSavePrompt();
      pendingCredentials = null;
    }
  }

  // === Pending creds recovery (post-navigation banner) ===
  //
  // On page load, ask the service worker whether the previous page on
  // this tab captured credentials that haven't been saved yet for our
  // current root domain. If yes, re-render the Save banner here. This
  // is the only reliable way to survive the form-submit navigation:
  // the banner that was injected pre-submit is destroyed with the
  // outgoing document, but the SW kept the creds in storage.session.

  async function recoverPendingCredentials() {
    const domain = getRootDomain(window.location.href);
    if (!domain) return;

    try {
      const response = await browser.runtime.sendMessage({
        action: "getPendingCreds",
        domain: domain
      });

      if (response?.error) {
        log("recoverPendingCredentials: error", response.error);
        return;
      }

      const record = response?.pending;
      if (!record) return;

      log("recoverPendingCredentials: found stashed creds for", domain);

      // If the password was captured without a username (two-step
      // login), try to backfill from the email stashed on the email
      // step before deciding whether to re-prompt.
      if (!(record.username || "").trim()) {
        const stashedEmail = await getStashedEmailStep(domain);
        if (stashedEmail) {
          log("recoverPendingCredentials: backfilled username from email step");
          record.username = stashedEmail;
        }
      }

      // Re-check the vault: if the user already has this exact entry
      // saved (e.g. they hit Save on the banner before the page swap
      // completed and the success arrived after navigation started),
      // don't re-prompt.
      const search = await browser.runtime.sendMessage({
        action: "searchPasswords",
        domain: domain
      });
      if (!search?.error && (record.username || "").trim()) {
        // Same site only (`siteHost`), against the page the login was typed on.
        const site = siteHost(record.url);
        const entries = (search.entries || []).filter((e) => site && siteHost(e.url) === site);
        const dup = entries.find(
          (e) => (e.username || "").toLowerCase() === (record.username || "").toLowerCase()
        );
        if (dup) {
          log("recoverPendingCredentials: entry already exists, clearing stash");
          browser.runtime.sendMessage({ action: "clearPendingCreds", domain });
          return;
        }
      }

      pendingCredentials = {
        username: record.username,
        password: record.password,
        url: record.url,
        domain: record.domain,
        hostname: record.hostname
      };
      // Small delay so the new page has a chance to settle before the
      // banner appears — matches the timing in checkAndPromptSave.
      setTimeout(
        () => showSavePrompt(record.username, record.password, record.url, record.hostname),
        500
      );
    } catch (error) {
      logError("recoverPendingCredentials error:", error);
    }
  }

  // Export to global namespace
  window.Orchestrator = window.Orchestrator || {};
  window.Orchestrator.detectPasswordFields = detectPasswordFields;
  window.Orchestrator.schedulePasswordDetection = scheduleDetection;
  window.Orchestrator.detectFormSubmission = detectFormSubmission;
  window.Orchestrator.fillCredentials = fillCredentials;
  window.Orchestrator.recoverPendingCredentials = recoverPendingCredentials;
})();
