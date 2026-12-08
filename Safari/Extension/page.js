// Runs inside the website. Reads what the site tells the system is playing (its Media
// Session: title, artist, album, artwork, position) and carries out Timbre's play/pause,
// skip and seek through the site's own media handlers, so the site stays in charge.
// Talks only to content.js, through window messages.
(() => {
  "use strict";
  const session = navigator.mediaSession;
  if (window.__timbreWebPlayer || !session) return;
  window.__timbreWebPlayer = true;

  const FROM_PAGE = "timbre:player";
  const TO_PAGE = "timbre:command";

  // The handlers the site registers for the system's media controls.
  const handlers = new Map();
  const setActionHandler = session.setActionHandler;
  session.setActionHandler = function (action, handler) {
    if (handler) handlers.set(action, handler);
    else handlers.delete(action);
    return setActionHandler.apply(this, arguments);
  };

  // Some sites only give their position this way (their audio isn't a page element).
  let positionState = null;
  const setPositionState = session.setPositionState;
  if (setPositionState) {
    session.setPositionState = function (state) {
      positionState = state && Number.isFinite(state.duration)
        ? { duration: state.duration, position: state.position || 0, rate: state.playbackRate || 1, at: performance.now() }
        : null;
      soon();
      return setPositionState.apply(this, arguments);
    };
  }

  // Report a new track or play state right away.
  for (const name of ["metadata", "playbackState"]) {
    const property = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(session), name);
    if (!property || !property.set) continue;
    Object.defineProperty(session, name, {
      configurable: true,
      get() { return property.get.call(this); },
      set(value) { property.set.call(this, value); soon(); },
    });
  }

  // Media elements, including ones the site never adds to the page.
  let lastMedia = null;
  const watched = new WeakSet();
  const EVENTS = ["play", "pause", "playing", "ended", "seeked", "durationchange", "emptied"];
  function watch(media) {
    lastMedia = media;
    if (watched.has(media)) return;
    watched.add(media);
    for (const type of EVENTS) media.addEventListener(type, soon);
  }
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    watch(this);
    return play.apply(this, arguments);
  };
  document.addEventListener("play", (event) => {
    if (event.target instanceof HTMLMediaElement) watch(event.target);
  }, true);

  /// The element making sound: a playing, unmuted one first (not a muted preview).
  function currentMedia() {
    const all = [...document.querySelectorAll("video, audio")];
    if (lastMedia && !all.includes(lastMedia)) all.push(lastMedia);
    const audible = (media) => !media.paused && !media.muted && media.volume > 0;
    // Nothing has played yet (a page just opened with its last song paused): the page's player.
    return all.find(audible) || all.find((media) => !media.paused) || lastMedia
      || all.find((media) => media.currentSrc || media.src) || all[0];
  }

  function isPlaying(media = currentMedia()) {
    if (media) return !media.paused;
    // No element has played here. The site's own word counts only if it also gives a
    // position, or plays outside the page's elements (none on the page at all): a page
    // whose video failed to load can still say "playing".
    return session.playbackState === "playing" && (positionState !== null || !document.querySelector("video, audio"));
  }

  function largestArtwork(images) {
    let best = null;
    let bestSize = -1;
    for (const image of images || []) {
      const size = Math.max(0, ...String(image.sizes || "").split(/\s+/).map((value) => parseInt(value, 10) || 0));
      if (size > bestSize) { best = image.src; bestSize = size; }
    }
    return best;
  }

  // Artwork the page made itself (blob:) can't be fetched by Timbre, so it goes as data.
  const artworkData = new Map();
  function artworkAddress(src) {
    if (!src || !src.startsWith("blob:")) return src;
    if (artworkData.has(src)) return artworkData.get(src);
    artworkData.set(src, null);
    fetch(src).then((response) => response.blob()).then((blob) => {
      if (blob.size > 1_500_000) return;
      const reader = new FileReader();
      reader.onload = () => { artworkData.set(src, reader.result); soon(); };
      reader.readAsDataURL(blob);
    }).catch(() => {});
    return null;
  }

  // Sites that play without filling in the Media Session: their page says what's playing.
  const text = (selector) => ((document.querySelector(selector) || {}).textContent || "").trim();
  const PAGE_METADATA = [
    ["bandcamp.com", () => {
      const track = text(".track_info .title");
      const image = document.querySelector("#tralbumArt img");
      return {
        title: track || text("#name-section .trackTitle"),
        artist: text("#name-section h3 span a"),
        album: track ? text("#name-section .trackTitle") : "",
        artwork: image && image.src ? [{ src: image.src }] : [],
      };
    }],
    ["audiomack.com", () => {
      // The player's cover is described as "<title> by <artist> cover art".
      const image = document.querySelector(".am-player-area img[alt$=' cover art']");
      const described = image ? image.alt.replace(/ cover art$/, "") : "";
      const by = described.lastIndexOf(" by ");
      return {
        title: by > 0 ? described.slice(0, by) : described,
        artist: by > 0 ? described.slice(by + 4) : "",
        album: "",
        artwork: image && image.src ? [{ src: image.src.replace(/([?&]width=)\d+/, "$1600") }] : [],
      };
    }],
  ];
  function pageMetadata() {
    const host = location.hostname;
    const entry = PAGE_METADATA.find(([domain]) => host === domain || host.endsWith("." + domain));
    return entry && lastMedia ? entry[1]() : null;
  }

  function snapshot() {
    let metadata = session.metadata;
    if (!metadata || !metadata.title) metadata = pageMetadata();
    if (!metadata || !metadata.title) return null;
    const media = currentMedia();
    const playing = isPlaying(media);
    let duration = 0;
    let position = 0;
    const mediaDuration = media && Number.isFinite(media.duration) && media.duration > 0 ? media.duration : 0;
    if (mediaDuration && (!positionState || Math.abs(positionState.duration - mediaDuration) < 2)) {
      duration = mediaDuration;
      position = media.currentTime;
    } else if (positionState) {
      duration = positionState.duration;
      const elapsed = playing ? (performance.now() - positionState.at) / 1000 * positionState.rate : 0;
      position = Math.min(duration, positionState.position + elapsed);
    }
    return {
      title: metadata.title,
      artist: metadata.artist || "",
      album: metadata.album || "",
      artwork: artworkAddress(largestArtwork(metadata.artwork)),
      duration,
      position,
      playing,
    };
  }

  // Sends a report when something changes, and the position every few seconds while
  // playing (and now and then while paused, so a reloaded extension finds the tab).
  let last = "";
  let lastSent = 0;
  let timer = 0;
  function report() {
    timer = 0;
    const state = snapshot();
    const key = JSON.stringify(state && { ...state, position: Math.round(state.position / 5) });
    const now = Date.now();
    const due = state ? now - lastSent > (state.playing ? 5000 : 15000) : false;
    if (key === last && !due) return;
    last = key;
    lastSent = now;
    window.postMessage({ source: FROM_PAGE, state }, location.origin);
  }
  function soon() {
    if (!timer) timer = setTimeout(report, 150);
  }
  setInterval(report, 1000);

  function click(selector) {
    const button = selector && document.querySelector(selector);
    // YouTube keeps a disabled "previous" in the page for videos outside a playlist.
    if (!button || button.disabled || button.getAttribute("aria-disabled") === "true") return false;
    button.click();
    return true;
  }

  // For sites that don't register next/previous with the system.
  const BUTTONS = {
    "www.youtube.com": { next: ".ytp-next-button", previous: ".ytp-prev-button" },
    "music.youtube.com": { next: ".next-button", previous: ".previous-button" },
    "audiomack.com": { next: ".am-player-area button[aria-label='Next']", previous: ".am-player-area button[aria-label='Previous']" },
  };

  function perform(command) {
    const media = currentMedia();
    const run = (action, details) => {
      const handler = handlers.get(action);
      if (!handler) return false;
      try {
        handler({ action, ...details });
        return true;
      } catch {
        return false;
      }
    };
    const buttons = BUTTONS[location.hostname] || {};
    switch (command.action) {
      case "playpause":
        if (isPlaying(media)) {
          if (!run("pause") && media) media.pause();
        } else if (!run("play") && media) {
          media.play().catch(() => {});
        }
        break;
      case "play":
        // Only ever starts: a shortcut button pressed twice mustn't pause the music.
        if (!isPlaying(media) && !run("play") && media) media.play().catch(() => {});
        break;
      case "next":
        if (!run("nexttrack")) click(buttons.next);
        break;
      case "previous":
        if (!run("previoustrack") && !click(buttons.previous) && media) media.currentTime = 0;
        break;
      case "seek":
        if (!Number.isFinite(command.time)) break;
        if (!run("seekto", { seekTime: command.time, fastSeek: false }) && media) media.currentTime = command.time;
        break;
      // "report" (from a content script that just arrived) only asks for the report below.
    }
    setTimeout(() => { lastSent = 0; report(); }, 300);
  }

  window.addEventListener("message", (event) => {
    if (event.source !== window || !event.data || event.data.source !== TO_PAGE) return;
    perform(event.data.command || {});
  });
})();
