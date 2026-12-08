// Keeps track of which tabs have a player, tells Timbre about the one that matters, and
// keeps a request open to Timbre so its play/pause, skip and seek arrive at once.
// Talks to Timbre through the app's native handler, which relays over the Mac's
// loopback interface; nothing leaves the Mac.
"use strict";
const api = globalThis.browser || globalThis.chrome;

/** tab ID → { player, seen, started, played } */
const players = new Map();
let reported;
let reportedAt = 0;
let listening = false;

/** After the extension restarts (a Timbre update, or switched off and on in Safari), tabs that
 *  were already open keep scripts that can't reach it any more, and Safari only adds new ones
 *  when a page loads. So each tab of a listed site that doesn't answer gets them again: no
 *  reload needed. A tab still loading gets them from Safari as usual. */
const SITES = api.runtime.getManifest ? api.runtime.getManifest().host_permissions || [] : [];
/** Tabs being checked now, so two checks never add the scripts twice. */
const checking = new Set();

async function reconnectOpenTabs() {
  if (!api.scripting || !api.tabs.query) return;
  let tabs = [];
  try {
    tabs = await api.tabs.query({ url: SITES });
  } catch {
    return;
  }
  for (const tab of tabs) await reconnect(tab);
}

/** Gives a tab of a listed site its scripts again if the ones it has don't answer. */
async function reconnect(tab) {
  if (!api.scripting || tab.id === undefined || tab.status === "loading" || checking.has(tab.id)) return;
  checking.add(tab.id);
  try {
    const connected = await api.tabs.sendMessage(tab.id, { type: "ping" }).then((reply) => reply === "timbre", () => false);
    if (connected) return;
    // page.js lives in the page, so it survives a restart; a page loaded while the extension
    // was off has none (page.js returns at once if it's already there).
    await api.scripting.executeScript({ target: { tabId: tab.id }, files: ["page.js"], world: "MAIN" }).catch(() => {});
    await api.scripting.executeScript({ target: { tabId: tab.id }, files: ["content.js"] }).catch(() => {});
  } finally {
    checking.delete(tab.id);
  }
}

/** Whether `url` is on a listed site ("https://host/*" or "https://*.host/*"). */
function listed(url) {
  let host;
  try { host = new URL(url).hostname; } catch { return false; }
  return SITES.some((pattern) => {
    const site = pattern.replace(/^https:\/\//, "").replace(/\/\*$/, "");
    return site.startsWith("*.") ? host === site.slice(2) || host.endsWith(site.slice(1)) : host === site;
  });
}

reconnectOpenTabs();
// Safari loads this page only for an event it listens to. These wake it after the extension
// is installed, updated or switched back on, and when Safari starts; the line above then
// reconnects the open tabs.
if (api.runtime.onInstalled) api.runtime.onInstalled.addListener(() => {});
if (api.runtime.onStartup) api.runtime.onStartup.addListener(() => {});
// And a music tab that changes (YouTube Music retitles its tab with every song) but isn't
// reporting is checked: this heals a tab even if neither of those came.
if (api.tabs.onUpdated) {
  api.tabs.onUpdated.addListener((id, change, tab) => {
    if (players.has(id) || !tab || tab.status !== "complete" || !(change.title || change.status === "complete")) return;
    if (listed(tab.url)) reconnect(tab);
  });
}

api.runtime.onMessage.addListener((message, sender) => {
  if (!message || message.type !== "player" || !sender.tab) return;
  update(sender.tab.id, message.player);
});

// Each page with a player holds a port open (content.js), which keeps this background
// loaded; when the page goes away (closed, navigated, crashed) its port closes.
api.runtime.onConnect.addListener((port) => {
  const tab = port.sender && port.sender.tab ? port.sender.tab.id : undefined;
  if (port.name !== "timbre-player" || tab === undefined) return;
  port.onDisconnect.addListener(() => {
    if (players.delete(tab)) report();
  });
  listen();
});

api.tabs.onRemoved.addListener((tab) => {
  if (players.delete(tab)) {
    report();
  } else if (reported === undefined) {
    // The background was unloaded meanwhile and forgot its tabs: Timbre clears the tab
    // only if it's the one it shows. Reporting "nothing" here would blank Timbre
    // whenever any tab closes.
    native({ kind: "closed", tab });
  }
});

function update(tab, player) {
  const entry = players.get(tab);
  if (!player) {
    if (entry) {
      players.delete(tab);
      report();
    }
    return;
  }
  const now = Date.now();
  const next = { player, seen: now, started: entry ? entry.started : 0, played: entry ? entry.played : 0 };
  if (player.playing) {
    if (!entry || !entry.player.playing) next.started = now;
  }
  // Played until now: also when this report is the one that says it stopped.
  if (player.playing || (entry && entry.player.playing)) next.played = now;
  players.set(tab, next);
  // Opened by a shortcut button: play what the page brought back (its last song).
  const until = startWhenReady.get(tab);
  if (until !== undefined) {
    startWhenReady.delete(tab);
    if (Date.now() < until && !player.playing) {
      api.tabs.sendMessage(tab, { type: "command", command: { action: "play" } }).catch(() => {});
    }
  }
  report();
  listen();
}

/** The tab playing (the one that started last), or else the one that played last, or
 *  else the one seen last (a page with a title that hasn't played). */
function current() {
  let best = null;
  for (const [tab, entry] of players) {
    const rank = entry.player.playing ? [2, entry.started] : entry.played ? [1, entry.played] : [0, entry.seen];
    if (!best || rank[0] > best.rank[0] || (rank[0] === best.rank[0] && rank[1] > best.rank[1])) best = { tab, rank, entry };
  }
  return best && { tab: best.tab, player: best.entry.player };
}

async function report() {
  const choice = current();
  const player = choice ? { ...choice.player, tab: choice.tab } : null;
  const text = JSON.stringify(player);
  // Timbre drops a playing player it hasn't heard from in 30 s, so a playing report that
  // doesn't change (a live stream at position 0) is repeated now and then.
  const heartbeat = player && player.playing && Date.now() - reportedAt > 10_000;
  if (text === reported && !heartbeat) return;
  reported = text;
  reportedAt = Date.now();
  const reply = await native({ kind: "update", player });
  if (!reply) reported = undefined; // Timbre isn't running: tell it again once it is.
  handle(reply);
}

/** Holds one request open at Timbre while any tab has a player. */
async function listen() {
  if (listening) return;
  listening = true;
  while (players.size > 0) {
    const reply = await native({ kind: "wait" });
    if (!reply) {
      reported = undefined;
      await new Promise((resolve) => setTimeout(resolve, 5000));
      continue;
    }
    // Timbre restarted and doesn't know the player yet.
    if (reply.hasPlayer === false && players.size > 0) {
      reported = undefined;
      report();
    }
    handle(reply);
  }
  listening = false;
}

/** Pages the iPhone's shortcut buttons may open: only these, never an address from a command. */
const SITE_PAGES = { "YouTube Music": "https://music.youtube.com/" };
/** Tabs opened by startSite, to play once their page reports what it loaded. tab → deadline */
const startWhenReady = new Map();

/** Plays the newest tab of `site`, or opens the site and plays when it has loaded. */
function startSite(site) {
  let best = null;
  for (const [tab, entry] of players) {
    if (entry.player.site === site && (!best || entry.seen > best.seen)) best = { tab, seen: entry.seen };
  }
  if (best) {
    api.tabs.sendMessage(best.tab, { type: "command", command: { action: "play" } }).catch(() => {});
    return;
  }
  const url = SITE_PAGES[site];
  if (!url) return;
  api.tabs.create({ url }).then((tab) => { startWhenReady.set(tab.id, Date.now() + 30_000); }).catch(() => {});
}

function handle(reply) {
  for (const command of (reply && reply.commands) || []) {
    if (command.action === "startSite") {
      startSite(command.site);
      continue;
    }
    // Only to the tab Timbre names: a command for a tab this background doesn't know (it
    // closed, or belongs to another Safari profile) must not start some other tab.
    if (players.has(command.tab)) api.tabs.sendMessage(command.tab, { type: "command", command }).catch(() => {});
  }
}

async function native(message) {
  // Safari's promise can stay unsettled if the native helper goes away mid-request; the wait
  // loop would then stop for good. Never wait past Timbre's own limits (a wait is answered
  // within 20 s, anything else at once).
  let timer;
  const giveUp = new Promise((resolve) => { timer = setTimeout(() => resolve(null), message.kind === "wait" ? 30_000 : 6_000); });
  try {
    const reply = await Promise.race([api.runtime.sendNativeMessage("app.timbre.safari", message), giveUp]);
    return reply && reply.timbre !== false ? reply : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}
