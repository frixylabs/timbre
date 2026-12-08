// A fake Safari for Timbre for Safari's scripts: page.js (the site's world), content.js
// (the extension's world in the same page), background.js, and a fake Timbre that answers
// the native messages the way Sources/Timbre/WebPlayers.swift does. Everything runs on a
// fake clock, so tests are fast and repeatable.
//
//   node --test Safari/Tests/*.test.js
//   TIMBRE_SINGLE_WAIT=1 node --test Safari/Tests/*.test.js   (Timbre before the several-waits change)
"use strict";
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const EXTENSION = path.join(__dirname, "..", "Extension");
const source = (name) => fs.readFileSync(path.join(EXTENSION, name), "utf8");
const clone = (value) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)));

// MARK: Clock

class Clock {
  constructor() {
    this.now = 1_000_000;
    this.timers = new Map();
    this.nextID = 1;
  }
  setTimeout(fn, ms = 0, ...args) {
    const id = this.nextID++;
    this.timers.set(id, { at: this.now + Math.max(0, ms), fn, args, every: 0 });
    return id;
  }
  setInterval(fn, ms = 0, ...args) {
    const id = this.nextID++;
    this.timers.set(id, { at: this.now + Math.max(1, ms), fn, args, every: Math.max(1, ms) });
    return id;
  }
  clear(id) { this.timers.delete(id); }
  /** Lets promise chains (and the real event loop) settle. */
  async settle() {
    for (let i = 0; i < 6; i++) await new Promise((resolve) => setImmediate(resolve));
  }
  /** Runs every timer due in the next `ms` milliseconds, in order. */
  async advance(ms) {
    const end = this.now + ms;
    await this.settle();
    for (;;) {
      let due = null;
      for (const [id, timer] of this.timers) {
        if (timer.at <= end && (!due || timer.at < due.timer.at || (timer.at === due.timer.at && id < due.id))) due = { id, timer };
      }
      if (!due) break;
      this.now = Math.max(this.now, due.timer.at);
      if (due.timer.every) due.timer.at += due.timer.every;
      else this.timers.delete(due.id);
      try { due.timer.fn(...due.timer.args); } catch (error) { this.errors.push(error); }
      await this.settle();
    }
    this.now = end;
    await this.settle();
  }
  globals() {
    const clock = this;
    class FakeDate extends Date {
      constructor(...args) { super(...(args.length ? args : [clock.now])); }
      static now() { return clock.now; }
    }
    return {
      setTimeout: (fn, ms, ...args) => clock.setTimeout(fn, ms, ...args),
      setInterval: (fn, ms, ...args) => clock.setInterval(fn, ms, ...args),
      clearTimeout: (id) => clock.clear(id),
      clearInterval: (id) => clock.clear(id),
      Date: FakeDate,
      performance: { now: () => clock.now },
    };
  }
}
Clock.prototype.errors = [];

// MARK: DOM

class Target {
  constructor() { this.listeners = []; }
  addEventListener(type, fn, options) {
    const capture = options === true || (options && options.capture) || false;
    this.listeners.push({ type, fn, capture });
  }
  removeEventListener(type, fn) { this.listeners = this.listeners.filter((l) => l.type !== type || l.fn !== fn); }
  fire(type, event = {}, { capture } = {}) {
    for (const l of [...this.listeners]) {
      if (l.type !== type || (capture !== undefined && l.capture !== capture)) continue;
      try { l.fn.call(this, { type, ...event }); } catch (error) { Clock.prototype.errors.push(error); }
    }
  }
}

function makeDOM(page) {
  class HTMLMediaElement extends Target {
    constructor(kind = "audio") {
      super();
      this.kind = kind;
      this.paused = true;
      this.muted = false;
      this.volume = 1;
      this.duration = NaN;
      this._time = 0;
      this.connected = false;
      this.playCalls = 0;
      this.pauseCalls = 0;
    }
    get currentTime() { return this._time; }
    set currentTime(value) { this._time = value; this.event("seeked"); }
    event(type) {
      // Media events don't bubble; the document sees them only in its capture phase.
      if (this.connected) page.document.fire(type, { target: this }, { capture: true });
      this.fire(type, { target: this });
    }
    play() {
      this.playCalls++;
      if (page.blockPlay) return Promise.reject(new Error("NotAllowedError"));
      if (this.paused) { this.paused = false; this.event("play"); this.event("playing"); }
      return Promise.resolve();
    }
    pause() {
      this.pauseCalls++;
      if (!this.paused) { this.paused = true; this.event("pause"); }
    }
  }

  class Document extends Target {
    constructor() { super(); this.media = []; this.buttons = new Map(); }
    querySelectorAll(selector) {
      if (selector !== "video, audio") throw new Error("unexpected selector " + selector);
      return this.media.filter((m) => m.connected);
    }
    querySelector(selector) {
      if (selector === "video, audio") return this.media.find((m) => m.connected) || null;
      return this.buttons.get(selector) || null;
    }
    append(media) { media.connected = true; this.media.push(media); return media; }
    remove(media) { media.connected = false; this.media = this.media.filter((m) => m !== media); }
    addButton(selector, attributes = {}) {
      const button = { clicks: 0, disabled: false, click() { this.clicks++; }, getAttribute: (name) => (name in attributes ? attributes[name] : null) };
      this.buttons.set(selector, button);
      return button;
    }
    /** An element the page shows, e.g. a track title. */
    addElement(selector, properties) {
      const element = { getAttribute: () => null, ...properties };
      this.buttons.set(selector, element);
      return element;
    }
  }

  class MediaMetadata {
    constructor(init = {}) {
      this.title = init.title || "";
      this.artist = init.artist || "";
      this.album = init.album || "";
      this.artwork = init.artwork || [];
    }
  }

  class MediaSession {
    constructor() {
      this._metadata = null;
      this._playbackState = "none";
      this.handlers = new Map();
      this.positionState = null;
    }
    get metadata() { return this._metadata; }
    set metadata(value) { this._metadata = value; }
    get playbackState() { return this._playbackState; }
    set playbackState(value) { this._playbackState = value; }
    setActionHandler(action, handler) {
      if (handler) this.handlers.set(action, handler); else this.handlers.delete(action);
    }
    setPositionState(state) { this.positionState = state || null; }
  }

  return { HTMLMediaElement, Document, MediaMetadata, MediaSession };
}

// MARK: Pages

/** One tab: the site's world (page.js) and the extension's world (content.js). */
class Page {
  constructor(safari, tab, url, { mediaSession = true } = {}) {
    this.safari = safari;
    this.tab = tab;
    this.url = new URL(url);
    this.blockPlay = false;
    const dom = makeDOM(this);
    this.dom = dom;
    this.document = new dom.Document();
    this.session = mediaSession ? new dom.MediaSession() : undefined;
    this.blobs = new Map();
    this.closed = false;
    const clock = safari.clock;

    const location = { hostname: this.url.hostname, origin: this.url.origin, href: this.url.href };
    const page = this;
    const makeWindow = () => {
      const target = new Target();
      const window = {
        addEventListener: (...a) => target.addEventListener(...a),
        removeEventListener: (...a) => target.removeEventListener(...a),
        postMessage: (data, origin) => page.post(data, origin),
        _target: target,
      };
      return window;
    };
    this.worlds = [];
    const timers = clock.globals();

    // The site's world.
    const mainWindow = makeWindow();
    this.main = vm.createContext({
      ...timers,
      window: mainWindow,
      navigator: { mediaSession: this.session },
      document: this.document,
      HTMLMediaElement: dom.HTMLMediaElement,
      MediaMetadata: dom.MediaMetadata,
      location,
      console,
      fetch: (src) => {
        const blob = page.blobs.get(src);
        if (!blob) return Promise.reject(new TypeError("Load failed"));
        return Promise.resolve({ blob: () => Promise.resolve(blob) });
      },
      FileReader: class {
        readAsDataURL(blob) {
          clock.setTimeout(() => { this.result = "data:" + blob.type + ";base64," + Buffer.from(blob.bytes).toString("base64"); this.onload && this.onload(); }, 5);
        }
      },
    });
    mainWindow.self = mainWindow;
    this.worlds.push(mainWindow);

    this.makeWindow = makeWindow;
    this.timers = timers;
    this.location = location;
    /** The extension's worlds in this page, one per extension instance that put content.js
     *  here. After the extension restarts, the old one's scripts still run but can't reach it. */
    this.contentWorlds = [];
    /** Ports this page opened (runtime.connect). */
    this.ports = [];
  }

  /** The extension's world for the extension instance running now: same page, its own globals. */
  contentWorld() {
    const safari = this.safari;
    const generation = safari.generation;
    const existing = this.contentWorlds.find((world) => world.generation === generation);
    if (existing) return existing;
    const window = this.makeWindow();
    const world = { generation, window, listeners: [] };
    const live = () => safari.generation === generation;
    const orphaned = () => new Error("Extension context invalidated.");
    world.context = vm.createContext({
      ...this.timers,
      window,
      location: this.location,
      console,
      browser: {
        runtime: {
          sendMessage: (message) => (live() ? safari.toBackground(clone(message), { tab: { id: this.tab } }) : Promise.reject(orphaned())),
          onMessage: { addListener: (fn) => world.listeners.push(fn) },
          connect: ({ name } = {}) => { if (!live()) throw orphaned(); return safari.connect(this, name); },
        },
      },
    });
    this.contentWorlds.push(world);
    this.worlds.push(window);
    return world;
  }

  get messageListeners() { return this.contentWorld().listeners; }

  runPage() { vm.runInContext(source("page.js"), this.main, { filename: "page.js" }); }
  runContent() { vm.runInContext(source("content.js"), this.contentWorld().context, { filename: "content.js" }); }

  load({ withPage = true, withContent = true } = {}) {
    if (withPage) this.runPage();
    if (withContent) this.runContent();
    return this;
  }

  /** window.postMessage: delivered a moment later to the listeners in both worlds. */
  post(data, origin) {
    if (origin !== "*" && origin !== this.url.origin) return;
    const copy = clone(data);
    this.safari.clock.setTimeout(() => {
      if (this.closed) return;
      for (const world of this.worlds) world._target.fire("message", { data: copy, source: world, origin: this.url.origin });
    }, 0);
  }

  /** Runs `code` in the site's world, e.g. a site posting its own messages. */
  run(code) { return vm.runInContext(code, this.main); }

  /** A message from the background (tabs.sendMessage): only the running extension's
   *  content script hears it, and its answer comes back. */
  deliver(message) {
    const world = this.contentWorlds.find((w) => w.generation === this.safari.generation);
    if (this.closed || !world || world.listeners.length === 0) {
      return Promise.reject(new Error("Could not establish connection. Receiving end does not exist."));
    }
    const replies = world.listeners.map((fn) => fn(clone(message)));
    return Promise.resolve(replies.find((reply) => reply !== undefined));
  }

  // Site helpers.
  media(kind = "audio", { attach = true, duration = 200 } = {}) {
    const media = new this.dom.HTMLMediaElement(kind);
    media.duration = duration;
    if (attach) this.document.append(media);
    return media;
  }
  metadata(init) {
    this.session.metadata = init ? new this.dom.MediaMetadata(init) : null;
  }
  /** The site's media buttons calling into the page (as if the site's code did it). */
  sitePlay(media) { return vm.runInContext("(m) => m.play()", this.main)(media); }

  pagehide() {
    for (const world of this.worlds) world._target.fire("pagehide", {});
  }

  /** The page is gone: Safari closes its ports, and the background hears it. */
  dropPorts() {
    for (const pair of this.ports) pair.close({ fromPage: true });
    this.ports = [];
  }
}

// MARK: Background

class Background {
  constructor(safari) {
    this.safari = safari;
    this.messageListeners = [];
    this.removedListeners = [];
    this.connectListeners = [];
    this.updatedListeners = [];
    this.installedListeners = [];
    this.alive = true;
    const timers = safari.clock.globals();
    // An unloaded background page runs nothing more: its pending replies never arrive.
    const ifAlive = (promise) => promise.then((value) => (this.alive ? value : new Promise(() => {})));
    this.context = vm.createContext({
      ...timers,
      console,
      URL,
      browser: {
        runtime: {
          getManifest: () => JSON.parse(source("manifest.json")),
          onInstalled: { addListener: (fn) => this.installedListeners.push(fn) },
          onStartup: { addListener: () => {} },
          onMessage: { addListener: (fn) => this.messageListeners.push(fn) },
          onConnect: { addListener: (fn) => this.connectListeners.push(fn) },
          sendNativeMessage: (id, message) => (this.alive ? ifAlive(safari.timbre.native(id, clone(message))) : new Promise(() => {})),
        },
        scripting: {
          executeScript: ({ target, files, world }) => {
            safari.injected.push({ tab: target.tabId, files, world });
            const page = safari.tabs.get(target.tabId);
            if (!page || page.closed) return Promise.reject(new Error("No tab"));
            for (const file of files) {
              if (file === "page.js" && world === "MAIN") page.runPage();
              else if (file === "content.js" && !world) page.runContent();
            }
            return Promise.resolve([]);
          },
        },
        tabs: {
          // Open tabs of the listed sites (the patterns are "https://host/*" or "https://*.host/*").
          query: ({ url } = {}) => {
            const allowed = (href) => (url || []).some((pattern) => {
              const host = pattern.replace(/^https:\/\//, "").replace(/\/\*$/, "");
              const tabHost = new URL(href).hostname;
              return host.startsWith("*.") ? tabHost === host.slice(2) || tabHost.endsWith(host.slice(1)) : tabHost === host;
            });
            const tabs = [...safari.tabs.values()].filter((page) => !page.closed && allowed(page.url.href));
            return Promise.resolve(tabs.map((page) => ({ id: page.tab, url: page.url.href, status: page.status || "complete" })));
          },
          onRemoved: { addListener: (fn) => this.removedListeners.push(fn) },
          onUpdated: { addListener: (fn) => this.updatedListeners.push(fn) },
          sendMessage: (tab, message) => (this.alive ? safari.toTab(tab, message) : new Promise(() => {})),
          // Opens a page as Safari would; the test site's media is set up by `onTabCreated`.
          create: ({ url }) => {
            safari.createdURLs.push(url);
            const page = safari.open(url);
            if (safari.onTabCreated) safari.onTabCreated(page);
            return Promise.resolve({ id: page.tab });
          },
        },
      },
    });
    vm.runInContext(source("background.js"), this.context, { filename: "background.js" });
  }
  get players() { return vm.runInContext("players", this.context); }
}

// MARK: Timbre

/** Answers like WebPlayerBridge (Sources/Timbre/WebPlayers.swift, with the several-waits
 *  change from this patch) and the native handler. */
class FakeTimbre {
  constructor(clock) {
    this.clock = clock;
    this.running = true;
    this.state = null;
    this.pending = [];
    this.waiting = [];
    this.log = [];
    this.updates = [];
    this.staleTimer = 0;
  }
  native(id, message) {
    this.log.push(message);
    if (id !== "app.timbre.safari") return Promise.resolve({ timbre: false });
    if (!this.running) return Promise.resolve({ timbre: false });
    // The native helper went away mid-request: Safari's promise never settles.
    if (this.hang) return new Promise(() => {});
    // A round trip through the native handler and the loopback socket: never synchronous.
    return new Promise((resolve) => setImmediate(() => this.handle(message, (reply) => setImmediate(() => resolve(reply)))));
  }
  decode(player) {
    if (!player || typeof player !== "object") return null;
    const title = String(player.title || "").slice(0, 300);
    if (!title || !Number.isInteger(player.tab)) return null;
    const seconds = (v) => (typeof v === "number" && Number.isFinite(v) ? Math.max(0, v) : 0);
    return {
      title, artist: String(player.artist || "").slice(0, 300), album: String(player.album || "").slice(0, 300),
      artwork: player.artwork || null, duration: seconds(player.duration), position: seconds(player.position),
      playing: player.playing === true, site: String(player.site || "").slice(0, 60), tab: player.tab,
    };
  }
  handle(message, resolve) {
    switch (message.kind) {
      case "update": this.set(this.decode(message.player)); this.reply(resolve); break;
      case "closed": if (this.state && message.tab === this.state.tab) this.set(null); this.reply(resolve); break;
      case "wait": {
        this.dropStale();
        if (this.pending.length) return this.reply(resolve);
        const entry = { resolve };
        entry.timer = this.clock.setTimeout(() => {
          const index = this.waiting.indexOf(entry);
          if (index >= 0) { this.waiting.splice(index, 1); this.reply(resolve); }
        }, 20_000);
        this.waiting.push(entry);
        // TIMBRE_SINGLE_WAIT=1 answers like WebPlayers.swift before this patch: one held wait.
        const most = process.env.TIMBRE_SINGLE_WAIT === "1" ? 1 : 4;
        while (this.waiting.length > most) { const oldest = this.waiting.shift(); this.clock.clear(oldest.timer); this.reply(oldest.resolve); }
        break;
      }
      default: resolve({ timbre: false });
    }
  }
  reply(resolve, commands = this.take()) {
    resolve({ commands, hasPlayer: this.state !== null });
  }
  take() {
    this.dropStale();
    const commands = this.pending.map((p) => p.command);
    this.pending = [];
    return commands;
  }
  dropStale() { this.pending = this.pending.filter((p) => this.clock.now - p.at <= 5000); }
  set(state) {
    this.clock.clear(this.staleTimer);
    if (JSON.stringify(state) !== JSON.stringify(this.state)) { this.state = state; this.updates.push(state); }
    if (state && state.playing) this.staleTimer = this.clock.setTimeout(() => this.set(null), 30_000);
  }
  /** Timbre's play/pause, next, previous and seek. */
  send(action, time, site) {
    if (!this.state && action !== "startSite") return;
    this.pending.push({ command: { action, time: time === undefined ? null : time, tab: this.state ? this.state.tab : 0, site }, at: this.clock.now });
    if (!this.waiting.length) return;
    const held = this.waiting;
    this.waiting = [];
    const commands = this.take();
    for (const entry of held) { this.clock.clear(entry.timer); this.reply(entry.resolve, commands); }
  }
  quit() {
    this.running = false;
    this.state = null;
    this.pending = [];
    for (const entry of this.waiting) { this.clock.clear(entry.timer); entry.resolve({ timbre: false }); }
    this.waiting = [];
  }
  start() { this.running = true; }
  /** The kinds of messages sent since `from`. */
  kinds(from = 0) { return this.log.slice(from).map((m) => m.kind); }
}

// MARK: Safari

class Safari {
  /** Pass another Safari's `timbre` to model a second profile (or Safari Technology Preview). */
  constructor({ clock, timbre, firstTab = 1 } = {}) {
    this.clock = clock || new Clock();
    this.timbre = timbre || new FakeTimbre(this.clock);
    this.tabs = new Map();
    this.nextTab = firstTab;
    /** Pages the extension opened with tabs.create. */
    this.createdURLs = [];
    /** Which extension instance is running: bumped when it restarts. */
    this.generation = 1;
    /** scripting.executeScript calls. */
    this.injected = [];
    this.background = new Background(this);
    this.backgroundAlive = true;
  }
  open(url, options) {
    const tab = this.nextTab++;
    const page = new Page(this, tab, url, options);
    this.tabs.set(tab, page);
    return page.load(options);
  }
  /** Navigates or reloads: the old page hides, a new one loads in the same tab. */
  navigate(page, url, options) {
    page.pagehide();
    page.closed = true;
    page.dropPorts();
    const next = new Page(this, page.tab, url, options);
    this.tabs.set(page.tab, next);
    return next.load(options);
  }
  close(page) {
    page.closed = true;
    page.dropPorts();
    this.tabs.delete(page.tab);
    this.wakeBackground();
    for (const fn of this.background.removedListeners) fn(page.tab, { windowId: 1, isWindowClosing: false });
  }
  /** Closes a tab that has no player (a non-music site). */
  closeOther(tab = 9999) {
    this.wakeBackground();
    for (const fn of this.background.removedListeners) fn(tab, { windowId: 1, isWindowClosing: false });
  }
  /** Safari unloads the non-persistent background page; the next event loads it afresh.
   *  Its ports close, and the pages hear it. */
  unloadBackground() {
    this.backgroundAlive = false;
    this.background.alive = false;
    for (const page of this.tabs.values()) {
      for (const pair of page.ports) pair.close({ fromPage: false });
      page.ports = [];
    }
  }
  /** The extension restarts (an update, or switched off and on): its background starts
   *  afresh, and the content scripts in open tabs can no longer reach it. Pages keep running. */
  restartExtension({ wake = true } = {}) {
    this.unloadBackground();
    this.generation += 1;
    if (wake) this.wakeBackground();
  }

  /** A tab changes (Safari's tabs.onUpdated): its title, or it finished loading. */
  updateTab(page, change = { title: "New title" }) {
    this.wakeBackground();
    for (const fn of this.background.updatedListeners) fn(page.tab, change, { id: page.tab, url: page.url.href, status: "complete" });
  }

  /** runtime.connect from a page: a pair of ports, the background's carrying the sender. */
  connect(page, name) {
    this.wakeBackground();
    const background = this.background;
    const clock = this.clock;
    const listeners = { page: [], background: [] };
    let open = true;
    const pair = {
      close({ fromPage }) {
        if (!open) return;
        open = false;
        // The side that didn't disconnect hears onDisconnect.
        const heard = fromPage ? listeners.background : listeners.page;
        clock.setTimeout(() => { if (fromPage && !background.alive) return; for (const fn of heard) fn(); }, 0);
      },
    };
    const pagePort = {
      name,
      onDisconnect: { addListener: (fn) => listeners.page.push(fn) },
      disconnect: () => pair.close({ fromPage: true }),
    };
    const backgroundPort = {
      name,
      sender: { tab: { id: page.tab } },
      onDisconnect: { addListener: (fn) => listeners.background.push(fn) },
      disconnect: () => pair.close({ fromPage: false }),
    };
    page.ports.push(pair);
    for (const fn of background.connectListeners) fn(backgroundPort);
    return pagePort;
  }
  wakeBackground() {
    if (this.backgroundAlive) return;
    this.background = new Background(this);
    this.backgroundAlive = true;
  }
  toBackground(message, sender) {
    this.wakeBackground();
    for (const fn of this.background.messageListeners) fn(message, sender);
    return Promise.resolve();
  }
  toTab(tab, message) {
    const page = this.tabs.get(tab);
    if (!page) return Promise.reject(new Error("Could not establish connection. Receiving end does not exist."));
    return page.deliver(message);
  }
}

module.exports = { Safari, Clock, FakeTimbre, source };
