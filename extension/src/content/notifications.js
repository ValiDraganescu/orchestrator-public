// === Orchestrator Notification System ===
// Unified overlay/notification for all features

(function () {
  const browser = globalThis.browser || globalThis.chrome;

  let notificationTimer = null;

  function showNotification(message, options = {}) {
    const { isError = false, persistent = false, duration = 3000 } = options;
    removeNotification();

    const el = document.createElement("div");
    el.className = `orc-notification ${isError ? "error" : "success"}`;

    if (persistent) {
      const spinner = document.createElement("span");
      spinner.className = "orc-spinner";
      spinner.style.marginRight = "8px";
      el.appendChild(spinner);
    }

    const textNode = document.createElement("span");
    textNode.textContent = message;
    el.appendChild(textNode);

    document.body.appendChild(el);

    requestAnimationFrame(() => {
      el.classList.add("visible");
    });

    if (!persistent) {
      notificationTimer = setTimeout(() => {
        el.classList.remove("visible");
        setTimeout(() => el.remove(), 300);
      }, duration);
    }
  }

  function removeNotification() {
    if (notificationTimer) {
      clearTimeout(notificationTimer);
      notificationTimer = null;
    }
    document.querySelectorAll(".orc-notification").forEach((el) => el.remove());
  }

  // Export to global namespace
  window.Orchestrator = window.Orchestrator || {};
  window.Orchestrator.showNotification = showNotification;
  window.Orchestrator.removeNotification = removeNotification;
})();
