// Passes page.js's reports to the extension's background, and Timbre's commands back.
(() => {
  "use strict";
  const api = globalThis.browser || globalThis.chrome;
  const FROM_PAGE = "timbre:player";
  const TO_PAGE = "timbre:command";

  const SITES = [
    ["music.youtube.com", "YouTube Music"],
    ["youtube.com", "YouTube"],
    ["open.spotify.com", "Spotify"],
    ["soundcloud.com", "SoundCloud"],
    ["music.apple.com", "Apple Music"],
    ["deezer.com", "Deezer"],
    ["tidal.com", "TIDAL"],
    ["music.amazon.", "Amazon Music"],
    ["bandcamp.com", "Bandcamp"],
    ["anghami.com", "Anghami"],
    ["qobuz.com", "Qobuz"],
    ["pandora.com", "Pandora"],
    ["audiomack.com", "Audiomack"],
    ["mixcloud.com", "Mixcloud"],
  ];
  const host = location.hostname;
  // A domain ending in "." matches any ending ("music.amazon." → .com, .co.uk…).
  const matches = (domain) => domain.endsWith(".") ? host.startsWith(domain) : host === domain || host.endsWith("." + domain);
  const site = (SITES.find(([domain]) => matches(domain)) || [null, host.replace(/^www\./, "")])[1];

  const send = (player) => api.runtime.sendMessage({ type: "player", player }).catch(() => {});

  // While this page has a player it keeps a port open to the background. Safari otherwise
  // unloads an idle background after a while, and then Timbre's Play can't reach a paused
  // tab. The port closing also tells the background, reliably, that the page is gone.
  let port = null;
  let latest = null;
  function connect() {
    if (port || !latest) return;
    try {
      port = api.runtime.connect({ name: "timbre-player" });
    } catch {
      return; // the extension was turned off or updated: this page's scripts are orphaned
    }
    port.onDisconnect.addListener(() => {
      port = null;
      // The background was unloaded or restarted: tell the new one about this player.
      if (latest) setTimeout(() => { send(latest); connect(); }, 250);
    });
  }

  window.addEventListener("message", (event) => {
    if (event.source !== window || !event.data || event.data.source !== FROM_PAGE) return;
    const state = event.data.state;
    latest = state ? { ...state, site } : null;
    send(latest);
    if (latest) connect();
    else if (port) { port.disconnect(); port = null; }
  });

  api.runtime.onMessage.addListener((message) => {
    // The background checking this tab is connected (see reconnectOpenTabs in background.js).
    if (message && message.type === "ping") return Promise.resolve("timbre");
    if (!message || message.type !== "command" || !message.command) return;
    // Only what page.js needs: the page doesn't learn its Safari tab ID.
    const { action, time } = message.command;
    window.postMessage({ source: TO_PAGE, command: { action, time } }, location.origin);
  });

  // Put in after the page loaded (the extension restarted): ask page.js to report now rather
  // than at its next periodic report. On a fresh page it reports nothing yet, which is fine.
  window.postMessage({ source: TO_PAGE, command: { action: "report" } }, location.origin);

  // Leaving the page (or reloading it) ends its player.
  window.addEventListener("pagehide", () => {
    latest = null;
    send(null);
    if (port) { port.disconnect(); port = null; }
  });
})();
