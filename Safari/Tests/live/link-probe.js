// Talks to the running Timbre on 127.0.0.1:52731 the way the extension's native handler
// does ("TMBW" + 4-byte big-endian length + JSON). Timbre checks the code signature of
// every connection and only serves its own Safari extension, so against a current Timbre
// this shows the refusal; against a test build without that check, what it sends shows on
// the Mac's now-playing bar and the paired iPhone.
//
//   node Safari/Tests/live/link-probe.js frames         malformed frames (no state change)
//   node Safari/Tests/live/link-probe.js send '<json>'  one message, prints the reply
//   node Safari/Tests/live/link-probe.js pingpong 2000  a second "background page" holding waits
"use strict";
const net = require("node:net");
const PORT = 52731;

function frame(object) {
  const json = Buffer.from(typeof object === "string" ? object : JSON.stringify(object));
  const header = Buffer.alloc(8);
  header.write("TMBW", 0, "latin1");
  header.writeUInt32BE(json.length, 4);
  return Buffer.concat([header, json]);
}

/** Sends raw bytes; resolves with what came back and how the connection ended. */
function raw(bytes, { wait = 7000, hold = false } = {}) {
  return new Promise((resolve) => {
    const started = Date.now();
    const socket = net.connect(PORT, "127.0.0.1");
    const chunks = [];
    let done = false;
    const finish = (how) => {
      if (done) return;
      done = true;
      socket.destroy();
      const data = Buffer.concat(chunks);
      let reply = null;
      if (data.length >= 8 && data.subarray(0, 4).toString("latin1") === "TMBW") {
        try { reply = JSON.parse(data.subarray(8, 8 + data.readUInt32BE(4)).toString()); } catch { reply = "unparsable"; }
      }
      resolve({ how, ms: Date.now() - started, bytes: data.length, reply });
    };
    socket.on("connect", () => { if (bytes.length) socket.write(bytes); if (!hold) {} });
    socket.on("data", (d) => chunks.push(d));
    socket.on("end", () => finish("closed by Timbre"));
    socket.on("close", () => finish("closed by Timbre"));
    socket.on("error", (e) => finish("error " + e.code));
    setTimeout(() => finish("still open after " + wait + " ms"), wait);
  });
}

async function frames() {
  const cases = [
    ["HTTP request (a web page knocking)", Buffer.from("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")],
    ["wrong magic", Buffer.concat([Buffer.from("XXXX"), Buffer.from([0, 0, 0, 2]), Buffer.from("{}")])],
    ["length over the 2 MiB cap", Buffer.concat([Buffer.from("TMBW"), Buffer.from([0x00, 0x30, 0x00, 0x00])])],
    ["zero length", Buffer.concat([Buffer.from("TMBW"), Buffer.from([0, 0, 0, 0])])],
    ["not JSON", frame("not json")],
    ["JSON without kind", frame({ hello: 1 })],
    ["unknown kind", frame({ kind: "launch-missiles" })],
    ["half a header, then nothing", Buffer.from("TMB")],
    ["header promising 100 bytes, sending 10", Buffer.concat([Buffer.from("TMBW"), Buffer.from([0, 0, 0, 100]), Buffer.from("{\"kind\":\"u")])],
    ["closed for a tab Timbre doesn't show", frame({ kind: "closed", tab: 987654321 })],
    ["closed with a string tab", frame({ kind: "closed", tab: "1" })],
  ];
  for (const [name, bytes] of cases) {
    const result = await raw(bytes);
    console.log(name.padEnd(42), JSON.stringify(result));
  }
}

async function send(json) {
  console.log(JSON.stringify(await raw(frame(json), { wait: 25000 })));
}

/** Holds waits in a loop like a second background page would, for `ms`. */
async function pingpong(ms) {
  const end = Date.now() + Number(ms || 2000);
  let exchanges = 0;
  const commands = [];
  while (Date.now() < end) {
    const result = await raw(frame({ kind: "wait" }), { wait: Math.max(100, end - Date.now()) });
    if (result.reply) { exchanges++; commands.push(...(result.reply.commands || [])); }
    else break;
  }
  console.log(JSON.stringify({ exchanges, ms: Number(ms), commands }));
}

const [mode, arg] = process.argv.slice(2);
({ frames, send, pingpong })[mode](arg).catch((e) => { console.error(e); process.exit(1); });
