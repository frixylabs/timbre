// page.js and content.js: what a site's Media Session and media elements turn into, and
// how Timbre's commands reach the site.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { Safari } = require("./harness");

const ART = [
  { src: "https://img.example/96.jpg", sizes: "96x96" },
  { src: "https://img.example/512.jpg", sizes: "512x512" },
  { src: "https://img.example/256.jpg", sizes: "256x256" },
];

/** A tab on `url` playing `title` from an <audio> in the page. */
async function playing(safari, url = "https://music.youtube.com/watch?v=1", title = "Song") {
  const page = safari.open(url);
  const audio = page.media("audio", { duration: 200 });
  page.metadata({ title, artist: "Artist", album: "Album", artwork: ART });
  page.sitePlay(audio);
  await safari.clock.advance(1000);
  return { page, audio };
}

test("a playing track reaches Timbre within a second, with every detail", async () => {
  const safari = new Safari();
  const page = safari.open("https://music.youtube.com/watch?v=1");
  const audio = page.media("audio", { duration: 213.5 });
  audio._time = 12;
  page.metadata({ title: "Song", artist: "Artist", album: "Album", artwork: ART });
  page.sitePlay(audio);
  await safari.clock.advance(1000);
  assert.deepEqual(safari.timbre.state, {
    title: "Song", artist: "Artist", album: "Album", artwork: "https://img.example/512.jpg",
    duration: 213.5, position: 12, playing: true, site: "YouTube Music", tab: page.tab,
  });
});

test("pausing in the page reaches Timbre at once", async () => {
  const safari = new Safari();
  const { audio } = await playing(safari);
  audio.pause();
  await safari.clock.advance(400);
  assert.equal(safari.timbre.state.playing, false);
});

test("a new track reaches Timbre at once", async () => {
  const safari = new Safari();
  const { page } = await playing(safari);
  page.session.metadata = new page.dom.MediaMetadata({ title: "Next song", artist: "B" });
  await safari.clock.advance(400);
  assert.equal(safari.timbre.state.title, "Next song");
  assert.equal(safari.timbre.state.artwork, null);
});

test("no Media Session title means no player", async () => {
  const safari = new Safari();
  const page = safari.open("https://soundcloud.com/a/b");
  const audio = page.media();
  page.sitePlay(audio);
  await safari.clock.advance(2000);
  assert.equal(safari.timbre.state, null);
  assert.equal(safari.timbre.kinds().filter((k) => k === "update").length, 0, "nothing is sent for a page without a player");
});

test("a title that goes away removes the player", async () => {
  const safari = new Safari();
  const { page } = await playing(safari);
  page.metadata(null);
  await safari.clock.advance(400);
  assert.equal(safari.timbre.state, null);
});

test("artwork: the largest https image, data: as is, blob: sent as data once read", async () => {
  const safari = new Safari();
  const { page } = await playing(safari);
  assert.equal(safari.timbre.state.artwork, "https://img.example/512.jpg");

  page.session.metadata = new page.dom.MediaMetadata({ title: "Data", artwork: [{ src: "data:image/png;base64,AAAA" }] });
  await safari.clock.advance(400);
  assert.equal(safari.timbre.state.artwork, "data:image/png;base64,AAAA");

  page.blobs.set("blob:https://music.youtube.com/1", { type: "image/png", size: 3, bytes: [1, 2, 3] });
  page.session.metadata = new page.dom.MediaMetadata({ title: "Blob", artwork: [{ src: "blob:https://music.youtube.com/1" }] });
  await safari.clock.advance(400);
  assert.equal(safari.timbre.state.title, "Blob");
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.artwork, "data:image/png;base64,AQID");
});

test("a blob: artwork that's too large or can't be read is left out", async () => {
  const safari = new Safari();
  const { page } = await playing(safari);
  page.blobs.set("blob:https://music.youtube.com/big", { type: "image/png", size: 2_000_000, bytes: [] });
  page.session.metadata = new page.dom.MediaMetadata({ title: "Big", artwork: [{ src: "blob:https://music.youtube.com/big" }] });
  await safari.clock.advance(1500);
  assert.equal(safari.timbre.state.title, "Big");
  assert.equal(safari.timbre.state.artwork, null);
  page.session.metadata = new page.dom.MediaMetadata({ title: "Gone", artwork: [{ src: "blob:https://music.youtube.com/revoked" }] });
  await safari.clock.advance(1500);
  assert.equal(safari.timbre.state.artwork, null);
});

test("a detached <audio> the site never adds to the page is found through play()", async () => {
  const safari = new Safari();
  const page = safari.open("https://open.spotify.com/track/1");
  const audio = page.media("audio", { attach: false, duration: 180 });
  audio._time = 30;
  page.metadata({ title: "Detached", artist: "A" });
  page.sitePlay(audio);
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.playing, true);
  assert.equal(safari.timbre.state.duration, 180);
  assert.equal(safari.timbre.state.position, 30);
});

test("position from setPositionState when the audio isn't an element", async () => {
  const safari = new Safari();
  const page = safari.open("https://open.spotify.com/track/1");
  page.metadata({ title: "Web Audio", artist: "A" });
  page.session.playbackState = "playing";
  page.session.setPositionState({ duration: 240, position: 60, playbackRate: 1 });
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.playing, true);
  assert.equal(safari.timbre.state.duration, 240);
  assert.ok(Math.abs(safari.timbre.state.position - 60) < 1.5);
  page.session.playbackState = "paused";
  await safari.clock.advance(400);
  assert.equal(safari.timbre.state.playing, false);
});

test("a muted autoplay preview doesn't hide the audible track", async () => {
  const safari = new Safari();
  const page = safari.open("https://www.youtube.com/watch?v=1");
  const preview = page.media("video", { duration: 30 });
  preview.muted = true;
  const main = page.media("video", { duration: 300 });
  main._time = 100;
  page.metadata({ title: "Main" });
  page.sitePlay(preview);
  page.sitePlay(main);
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.duration, 300);
  assert.equal(safari.timbre.state.position, 100);
});

test("a live stream (no duration) reports 0", async () => {
  const safari = new Safari();
  const page = safari.open("https://www.youtube.com/watch?v=live");
  const video = page.media("video", { duration: Infinity });
  video._time = 5000;
  page.metadata({ title: "Live" });
  page.sitePlay(video);
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.duration, 0);
  assert.equal(safari.timbre.state.position, 0);
});

test("while playing, reports go every few seconds; while paused, rarely", async () => {
  const safari = new Safari();
  const { audio } = await playing(safari);
  const from = safari.timbre.log.length;
  for (let i = 0; i < 20; i++) { audio._time += 1; await safari.clock.advance(1000); }
  const updates = safari.timbre.kinds(from).filter((k) => k === "update").length;
  assert.ok(updates >= 3 && updates <= 5, `${updates} updates in 20 s of playback`);
  audio.pause();
  await safari.clock.advance(1000);
  const paused = safari.timbre.log.length;
  await safari.clock.advance(60_000);
  assert.equal(safari.timbre.kinds(paused).filter((k) => k === "update").length, 0, "an unchanged paused player isn't re-sent to Timbre");
});

// MARK: Commands

test("play/pause, next, previous and seek go through the site's own handlers", async () => {
  const safari = new Safari();
  const { page, audio } = await playing(safari);
  const calls = [];
  for (const action of ["play", "pause", "nexttrack", "previoustrack", "seekto"]) {
    page.session.setActionHandler(action, (details) => calls.push(details));
  }
  safari.timbre.send("playpause");
  await safari.clock.advance(100);
  safari.timbre.send("next");
  await safari.clock.advance(100);
  safari.timbre.send("previous");
  await safari.clock.advance(100);
  safari.timbre.send("seek", 42.5);
  await safari.clock.advance(100);
  assert.deepEqual(JSON.parse(JSON.stringify(calls)), [
    { action: "pause" },
    { action: "nexttrack" },
    { action: "previoustrack" },
    { action: "seekto", seekTime: 42.5, fastSeek: false },
  ]);
  assert.equal(audio.pauseCalls, 0, "the element is left to the site");
});

test("without handlers, the media element is driven directly", async () => {
  const safari = new Safari();
  const { audio } = await playing(safari, "https://bandcamp.com/x");
  audio._time = 50;
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(audio.paused, true);
  assert.equal(safari.timbre.state.playing, false);
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(audio.paused, false);
  safari.timbre.send("seek", 120);
  await safari.clock.advance(500);
  assert.equal(audio.currentTime, 120);
  safari.timbre.send("previous");
  await safari.clock.advance(500);
  assert.equal(audio.currentTime, 0);
});

test("a seek with no time is ignored", async () => {
  const safari = new Safari();
  const { audio } = await playing(safari);
  audio._time = 50;
  safari.timbre.pending.push({ command: { action: "seek", time: null, tab: 1 }, at: safari.clock.now });
  safari.timbre.send("next"); // flushes the queue to the page
  await safari.clock.advance(500);
  assert.equal(audio.currentTime, 50);
});

test("YouTube's next and previous buttons when the site registers no handler", async () => {
  const safari = new Safari();
  const { page } = await playing(safari, "https://www.youtube.com/watch?v=1");
  const next = page.document.addButton(".ytp-next-button");
  const previous = page.document.addButton(".ytp-prev-button");
  safari.timbre.send("next");
  await safari.clock.advance(200);
  safari.timbre.send("previous");
  await safari.clock.advance(200);
  assert.equal(next.clicks, 1);
  assert.equal(previous.clicks, 1);
});

test("a site's handler that throws falls back to the element", async () => {
  const safari = new Safari();
  const { page, audio } = await playing(safari);
  page.session.setActionHandler("pause", () => { throw new Error("site bug"); });
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(audio.paused, true);
});

test("a cleared handler isn't called", async () => {
  const safari = new Safari();
  const { page, audio } = await playing(safari);
  let called = 0;
  page.session.setActionHandler("pause", () => called++);
  page.session.setActionHandler("pause", null);
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.equal(called, 0);
  assert.equal(audio.paused, true);
});

test("messages from other sources are ignored in both directions", async () => {
  const safari = new Safari();
  const { page, audio } = await playing(safari);
  const before = safari.timbre.log.length;
  page.run(`window.postMessage({ source: "timbre:command" }, "*")`); // no command
  page.run(`window.postMessage({ source: "something-else", command: { action: "playpause" } }, "*")`);
  await safari.clock.advance(500);
  assert.equal(audio.paused, false);
  assert.equal(safari.timbre.kinds(before).filter((k) => k === "update").length, 0);
});

// MARK: content.js

test("site names", async () => {
  const cases = {
    "https://music.youtube.com/": "YouTube Music",
    "https://www.youtube.com/": "YouTube",
    "https://m.youtube.com/": "YouTube",
    "https://open.spotify.com/": "Spotify",
    "https://soundcloud.com/": "SoundCloud",
    "https://music.apple.com/": "Apple Music",
    "https://www.deezer.com/": "Deezer",
    "https://listen.tidal.com/": "TIDAL",
    "https://music.amazon.com/": "Amazon Music",
    "https://music.amazon.co.uk/": "Amazon Music",
    "https://music.amazon.com.au/": "Amazon Music",
    "https://artist.bandcamp.com/": "Bandcamp",
    "https://play.anghami.com/": "Anghami",
    "https://play.qobuz.com/": "Qobuz",
    "https://www.pandora.com/": "Pandora",
    "https://audiomack.com/": "Audiomack",
    "https://www.mixcloud.com/": "Mixcloud",
  };
  for (const [url, name] of Object.entries(cases)) {
    const safari = new Safari();
    await playing(safari, url);
    assert.equal(safari.timbre.state.site, name, url);
  }
});

test("leaving the page ends its player", async () => {
  const safari = new Safari();
  const { page } = await playing(safari);
  safari.navigate(page, "https://music.youtube.com/");
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state, null);
});

test("a page without a Media Session is left alone", async () => {
  const safari = new Safari();
  const page = safari.open("https://www.mixcloud.com/x", { mediaSession: false });
  assert.doesNotThrow(() => page.run("1"));
  await safari.clock.advance(2000);
  assert.equal(safari.timbre.state, null);
});

test("page.js running twice in a page installs once", async () => {
  const safari = new Safari();
  const page = safari.open("https://music.youtube.com/");
  page.load({ withContent: false });
  const audio = page.media();
  page.metadata({ title: "Once" });
  page.sitePlay(audio);
  await safari.clock.advance(1000);
  const calls = [];
  page.session.setActionHandler("pause", () => calls.push("pause"));
  safari.timbre.send("playpause");
  await safari.clock.advance(500);
  assert.deepEqual(calls, ["pause"]);
});

// MARK: Found on real sites (Safari, 2026-10-20)

test("a page whose video never started isn't reported as playing (YouTube 'Video unavailable')", async () => {
  // YouTube left playbackState "playing" with the title set while the page showed an error.
  const safari = new Safari();
  const page = safari.open("https://www.youtube.com/watch?v=gone");
  page.media("video", { duration: NaN });
  page.metadata({ title: "A stream that's gone", artist: "Channel" });
  page.session.playbackState = "playing";
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.playing, false);
});

test("a site playing outside the page's elements is believed (Deezer plays from another realm)", async () => {
  const safari = new Safari();
  const page = safari.open("https://www.deezer.com/en/album/1");
  page.metadata({ title: "Aerodynamic", artist: "Daft Punk", album: "Discovery" });
  page.session.playbackState = "playing";
  page.session.setPositionState({ duration: 30, position: 2, playbackRate: 1 });
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state.playing, true);
  assert.equal(safari.timbre.state.duration, 30);
});

test("YouTube's disabled previous button: previous restarts the video", async () => {
  const safari = new Safari();
  const { page, audio } = await playing(safari, "https://www.youtube.com/watch?v=1");
  const previous = page.document.addButton(".ytp-prev-button", { "aria-disabled": "true" });
  audio._time = 318;
  safari.timbre.send("previous");
  await safari.clock.advance(500);
  assert.equal(previous.clicks, 0);
  assert.equal(audio.currentTime, 0);
});

test("Bandcamp, which has no Media Session: what's playing comes from its page", async () => {
  const safari = new Safari();
  const page = safari.open("https://c418.bandcamp.com/album/minecraft-volume-alpha");
  page.document.addElement(".track_info .title", { textContent: "Key" });
  page.document.addElement("#name-section .trackTitle", { textContent: "\n  Minecraft - Volume Alpha\n" });
  page.document.addElement("#name-section h3 span a", { textContent: "C418" });
  page.document.addElement("#tralbumArt img", { src: "https://f4.bcbits.com/img/a3390257927_2.jpg" });
  await safari.clock.advance(1000);
  assert.equal(safari.timbre.state, null, "nothing before anything plays");
  const audio = page.media("audio", { duration: 65 });
  page.sitePlay(audio);
  await safari.clock.advance(1000);
  assert.deepEqual({ ...safari.timbre.state, position: 0 }, {
    title: "Key", artist: "C418", album: "Minecraft - Volume Alpha", artwork: "https://f4.bcbits.com/img/a3390257927_2.jpg",
    duration: 65, position: 0, playing: true, site: "Bandcamp", tab: page.tab,
  });
});

test("an unchanging playing report (a live stream at 0:00) isn't dropped by Timbre's 30 s check", async () => {
  const safari = new Safari();
  const page = safari.open("https://www.youtube.com/watch?v=live");
  const video = page.media("video", { duration: Infinity });
  page.metadata({ title: "Live radio" });
  page.sitePlay(video);
  await safari.clock.advance(1000);
  for (let i = 0; i < 12; i++) {
    await safari.clock.advance(10_000);
    assert.ok(safari.timbre.state && safari.timbre.state.title === "Live radio", `shown after ${(i + 1) * 10} s`);
  }
});
