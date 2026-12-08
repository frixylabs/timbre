// background.js with several tabs, and Timbre coming and going.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { Safari } = require("./harness");

async function tab(safari, url, title, { play = true, duration = 200 } = {}) {
  const page = safari.open(url);
  const audio = page.media("audio", { duration });
  page.metadata({ title, artist: "Artist" });
  if (play) page.sitePlay(audio);
  await safari.clock.advance(1000);
  return { page, audio };
}

test("the tab that started playing last is shown", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  await safari.clock.advance(3000);
  const b = await tab(safari, "https://soundcloud.com/b", "B");
  assert.equal(safari.timbre.state.title, "B");
  // A keeps reporting while it plays, but B started later.
  await safari.clock.advance(12_000);
  assert.equal(safari.timbre.state.title, "B");
  // Pausing B: A is the one playing.
  b.audio.pause();
  await safari.clock.advance(500);
  assert.equal(safari.timbre.state.title, "A");
  assert.equal(safari.timbre.state.tab, a.page.tab);
});

test("with nothing playing, the tab that played last is shown", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  const b = await tab(safari, "https://soundcloud.com/b", "B");
  b.audio.pause();
  await safari.clock.advance(500);
  a.audio.pause();
  await safari.clock.advance(500);
  assert.equal(safari.timbre.state.title, "A");
  await safari.clock.advance(60_000);
  assert.equal(safari.timbre.state.title, "A", "periodic reports of paused tabs don't change the choice");
});

test("a tab that never played doesn't take over from the one that did", async () => {
  // E.g. a second YouTube tab opened in the background: it has a title but never played.
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "Listening");
  a.audio.pause();
  await safari.clock.advance(500);
  await tab(safari, "https://www.youtube.com/b", "Opened, never played", { play: false });
  await safari.clock.advance(30_000);
  assert.equal(safari.timbre.state.title, "Listening");
});

test("commands reach the tab Timbre shows", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  const b = await tab(safari, "https://soundcloud.com/b", "B");
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(b.audio.paused, true);
  assert.equal(a.audio.paused, false);
});

test("a command for a tab the extension doesn't know isn't sent to another tab", async () => {
  // Timbre still shows tab 99 (say it went away while the background was unloaded);
  // pressing play must not start whatever else is open.
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.audio.pause();
  await safari.clock.advance(500);
  safari.timbre.state = { ...safari.timbre.state, tab: 99, title: "Gone" };
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(a.audio.paused, true, "the other tab didn't start playing");
});

test("closing the shown tab shows the other one; closing the last clears Timbre", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  const b = await tab(safari, "https://soundcloud.com/b", "B");
  safari.close(b.page);
  await safari.clock.advance(100);
  assert.equal(safari.timbre.state.title, "A");
  safari.close(a.page);
  await safari.clock.advance(100);
  assert.equal(safari.timbre.state, null);
});

test("navigating away or reloading ends the player; the reloaded page reports again", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  const reloaded = safari.navigate(a.page, "https://music.youtube.com/a");
  await safari.clock.advance(300);
  assert.equal(safari.timbre.state, null);
  const audio = reloaded.media();
  reloaded.metadata({ title: "A again" });
  reloaded.sitePlay(audio);
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.title, "A again");
});

test("Timbre not running, then started: the player appears", async () => {
  const safari = new Safari();
  safari.timbre.quit();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  assert.equal(safari.timbre.state, null);
  await safari.clock.advance(10_000);
  safari.timbre.start();
  await safari.clock.advance(6_000);
  assert.equal(safari.timbre.state && safari.timbre.state.title, "A");
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(a.audio.paused, true, "commands work after Timbre starts");
});

test("Timbre quits and comes back while a tab is paused: the player reappears", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.audio.pause();
  await safari.clock.advance(500);
  safari.timbre.quit();
  await safari.clock.advance(3_000);
  safari.timbre.start();
  await safari.clock.advance(25_000);
  assert.equal(safari.timbre.state && safari.timbre.state.title, "A");
});

test("Timbre restarts while the extension holds a player: it reports again", async () => {
  const safari = new Safari();
  await tab(safari, "https://music.youtube.com/a", "A");
  // A new Timbre that knows nothing, without a gap the extension would notice.
  safari.timbre.state = null;
  await safari.clock.advance(21_000);
  assert.equal(safari.timbre.state && safari.timbre.state.title, "A");
});

test("the background page is unloaded and loaded again: tabs report themselves again", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.audio.pause();
  await safari.clock.advance(500);
  safari.unloadBackground();
  await safari.clock.advance(16_000); // a paused page re-reports every 15 s
  assert.equal(safari.background.players.size, 1);
  assert.equal(safari.timbre.state.title, "A");
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(a.audio.paused, false, "commands reach the tab again");
});

test("after an unload, closing an unrelated tab doesn't blank Timbre", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.audio.pause();
  await safari.clock.advance(500);
  safari.unloadBackground();
  await safari.clock.advance(1_000);
  safari.closeOther(4242); // any tab, e.g. a news site
  await safari.clock.advance(100);
  assert.equal(safari.timbre.state && safari.timbre.state.title, "A");
});

test("after an unload, closing the shown tab clears it", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.audio.pause();
  await safari.clock.advance(500);
  safari.unloadBackground();
  await safari.clock.advance(1_000);
  safari.close(a.page);
  await safari.clock.advance(100);
  assert.equal(safari.timbre.state, null);
});

test("a playing tab that goes silent is dropped by Timbre after 30 s", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.page.closed = true; // the tab crashed: no pagehide, no onRemoved
  await safari.clock.advance(31_000);
  assert.equal(safari.timbre.state, null);
});

test("only one wait is held open at a time", async () => {
  const safari = new Safari();
  await tab(safari, "https://music.youtube.com/a", "A");
  await tab(safari, "https://soundcloud.com/b", "B");
  const from = safari.timbre.log.length;
  await safari.clock.advance(60_000);
  const waits = safari.timbre.kinds(from).filter((k) => k === "wait").length;
  assert.ok(waits <= 4, `${waits} waits in a minute`);
});

test("the wait loop stops when no tab has a player", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  safari.close(a.page);
  await safari.clock.advance(25_000);
  const from = safari.timbre.log.length;
  await safari.clock.advance(60_000);
  assert.equal(safari.timbre.kinds(from).length, 0);
});

test("two background pages (two Safari profiles) don't keep Timbre busy", async () => {
  const one = new Safari();
  const two = new Safari({ clock: one.clock, timbre: one.timbre, firstTab: 100 });
  await tab(one, "https://music.youtube.com/a", "A");
  const b = await tab(two, "https://soundcloud.com/b", "B");
  b.audio.pause();
  await one.clock.advance(500);
  const from = one.timbre.log.length;
  await one.clock.advance(60_000);
  const waits = one.timbre.kinds(from).filter((k) => k === "wait").length;
  // Stop both, or a ping-pong between them would outlive the test.
  one.unloadBackground();
  two.unloadBackground();
  assert.ok(waits <= 12, `${waits} waits in a minute from two background pages`);
});

test("with two background pages, a command reaches only the tab it names", async () => {
  const one = new Safari();
  const two = new Safari({ clock: one.clock, timbre: one.timbre, firstTab: 100 });
  try {
    const a = await tab(one, "https://music.youtube.com/a", "A");
    a.audio.pause();
    await one.clock.advance(500);
    const b = await tab(two, "https://soundcloud.com/b", "B");
    b.audio.pause();
    await one.clock.advance(500);
    assert.equal(one.timbre.state.title, "B");
    one.timbre.send("playpause");
    await one.clock.advance(500);
    assert.equal(b.audio.paused, false, "B played");
    assert.equal(a.audio.paused, true, "A in the other profile was left alone");
  } finally {
    one.unloadBackground();
    two.unloadBackground();
  }
});

test("a page with a player keeps a port open, so a paused hidden tab still gets Play", async () => {
  // Safari unloads an idle background; a hidden tab's own timers are suspended, so it
  // can't re-report. The port brings the player back within a moment, without the page.
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.audio.pause();
  await safari.clock.advance(500);
  safari.unloadBackground();
  await safari.clock.advance(1_000); // well under the page's 15 s re-report
  assert.equal(safari.background.players.size, 1, "the page reconnected and told the new background");
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(a.audio.paused, false, "Play reached the paused tab");
});

test("a page that goes away without pagehide (a crash) ends its player", async () => {
  const safari = new Safari();
  const a = await tab(safari, "https://music.youtube.com/a", "A");
  a.page.closed = true;
  a.page.dropPorts();
  await safari.clock.advance(100);
  assert.equal(safari.background.players.size, 0);
  assert.equal(safari.timbre.state, null);
});

test("the iPhone's YouTube Music button plays the YouTube Music tab, not the one Timbre shows", async () => {
  const safari = new Safari();
  const music = await tab(safari, "https://music.youtube.com/", "Last song");
  music.audio.pause();
  await safari.clock.advance(500);
  const video = await tab(safari, "https://www.youtube.com/watch?v=x", "A video");
  assert.equal(safari.timbre.state.title, "A video");
  safari.timbre.send("startSite", undefined, "YouTube Music");
  await safari.clock.advance(500);
  assert.equal(music.audio.paused, false, "the YouTube Music tab resumed");
  assert.equal(video.audio.paused, false, "the video tab was left alone");
  assert.deepEqual(safari.createdURLs, [], "no new tab");
});

test("pressing it again while that tab plays doesn't pause it", async () => {
  const safari = new Safari();
  const music = await tab(safari, "https://music.youtube.com/", "Playing");
  safari.timbre.send("startSite", undefined, "YouTube Music");
  await safari.clock.advance(500);
  assert.equal(music.audio.paused, false);
});

test("with no YouTube Music tab, it opens the site and plays the song it brings back", async () => {
  const safari = new Safari();
  // Something else is open, so the extension is listening.
  const other = await tab(safari, "https://soundcloud.com/x", "Elsewhere");
  other.audio.pause();
  await safari.clock.advance(500);
  let opened = null;
  safari.onTabCreated = (page) => {
    // YouTube Music restores the last song, paused.
    const audio = page.media("audio", { duration: 180 });
    page.metadata({ title: "Last song", artist: "Artist" });
    opened = { page, audio };
  };
  safari.timbre.send("startSite", undefined, "YouTube Music");
  await safari.clock.advance(2000);
  assert.deepEqual(safari.createdURLs, ["https://music.youtube.com/"]);
  assert.ok(opened, "the page opened");
  assert.equal(opened.audio.paused, false, "and plays its last song");
});

test("a command can't make the extension open just any address", async () => {
  const safari = new Safari();
  const other = await tab(safari, "https://soundcloud.com/x", "Elsewhere");
  safari.timbre.send("startSite", undefined, "https://evil.example/");
  await safari.clock.advance(1000);
  assert.deepEqual(safari.createdURLs, []);
  assert.equal(other.audio.paused, false);
});

test("after the extension restarts (an update), an open tab reports again without a reload", async () => {
  const safari = new Safari();
  const { page, audio } = await tab(safari, "https://music.youtube.com/a", "A");
  assert.equal(safari.timbre.state.title, "A");
  safari.restartExtension();
  await safari.clock.advance(2000);
  // The tab's new scripts carry the next song and Timbre's commands.
  page.metadata({ title: "B", artist: "Artist" });
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.title, "B");
  safari.timbre.send("playpause");
  await safari.clock.advance(1000);
  assert.equal(audio.paused, true);
});

test("a YouTube tab opened before the restart takes over when its video plays", async () => {
  const safari = new Safari();
  const music = await tab(safari, "https://music.youtube.com/a", "Song");
  const video = await tab(safari, "https://www.youtube.com/watch?v=1", "Video", { play: false });
  music.audio.pause();
  await safari.clock.advance(1000);
  safari.restartExtension();
  await safari.clock.advance(2000);
  video.page.sitePlay(video.audio);
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.title, "Video");
});

test("a tab whose scripts still reach the extension isn't given them twice", async () => {
  const safari = new Safari();
  const { audio } = await tab(safari, "https://music.youtube.com/a", "A");
  // Safari unloads the idle background; the next event loads it again.
  safari.unloadBackground();
  safari.closeOther();
  await safari.clock.advance(2000);
  assert.deepEqual(safari.injected, []);
  // One play/pause pauses (two content scripts would pause and play again).
  safari.timbre.send("playpause");
  await safari.clock.advance(1000);
  assert.equal(audio.paused, true);
});

test("a music tab opened while the extension was off gets both scripts; other sites none", async () => {
  const safari = new Safari();
  const page = safari.open("https://soundcloud.com/x", { withPage: false, withContent: false });
  const audio = page.media("audio", { duration: 200 });
  page.metadata({ title: "Track", artist: "Artist" });
  page.sitePlay(audio);
  safari.open("https://example.com/", { withPage: false, withContent: false });
  safari.restartExtension();
  await safari.clock.advance(2000);
  assert.equal(safari.timbre.state.title, "Track");
  assert.deepEqual(safari.injected.map((call) => call.tab), [page.tab, page.tab]);
});

test("a tab still loading when the extension restarts is reconnected once it has loaded", async () => {
  const safari = new Safari();
  const { page, audio } = await tab(safari, "https://music.youtube.com/a", "A");
  page.status = "loading";
  safari.restartExtension();
  await safari.clock.advance(3000);
  // Skipped while loading; its next update (loaded, or YouTube Music retitling it) reconnects it.
  page.status = "complete";
  page.metadata({ title: "B", artist: "Artist" });
  safari.updateTab(page, { title: "B - YouTube Music" });
  await safari.clock.advance(2000);
  assert.equal(safari.timbre.state.title, "B");
  safari.timbre.send("playpause");
  await safari.clock.advance(1000);
  assert.equal(audio.paused, true);
});

test("a tab change in a connected tab adds nothing; other sites are ignored", async () => {
  const safari = new Safari();
  const { page } = await tab(safari, "https://music.youtube.com/a", "A");
  const other = safari.open("https://example.com/", { withPage: false, withContent: false });
  safari.updateTab(page, { title: "Another title" });
  safari.updateTab(other, { status: "complete" });
  await safari.clock.advance(2000);
  assert.deepEqual(safari.injected, []);
});

test("a request Safari never answers doesn't stop the extension for good", async () => {
  const safari = new Safari();
  await tab(safari, "https://music.youtube.com/a", "A");
  safari.timbre.hang = true;
  await safari.clock.advance(40_000);
  safari.timbre.hang = false;
  await safari.clock.advance(35_000);
  // The extension holds a request open at Timbre again, so commands arrive at once.
  assert.ok(safari.timbre.waiting.length > 0, "no request held open at Timbre");
});
