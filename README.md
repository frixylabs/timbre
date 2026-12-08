# Timbre

A native Mac companion for **Sony WH-1000XM6** and **WH-1000XM5** headphones, **AirPods**, and your Mac's own speakers, with an **iPhone remote**.

Control your headphones from the Mac, and shape what your Mac plays: clean bass, room and hall reverb, pitch, a 10-band equalizer, and spatial sound you can place anywhere around your head.

> Independent project. Not affiliated with or endorsed by Sony or Apple. Sony and WH-1000X are trademarks of Sony Group Corporation; AirPods is a trademark of Apple Inc.

## Features

**Headphones** (over Bluetooth, read back from the headphones themselves)
- Noise cancelling, Ambient sound, Normal
- Volume, battery, and the headphones' colour (the picture recolours to match)
- Equalizer: the XM6's presets and 10-band custom curve; the XM5's presets and Clear Bass + 5 bands
- XM6 Listening Mode (Background Music / Cinema) is detected; the equalizer tells you if it is bypassing the EQ

**AirPods** (Pro, Pro 3, 4, Max and others)
- Recognised automatically, shown with Apple's own product picture (read from macOS at run time, never bundled); AirPods with a case come out of it when Timbre opens
- Battery, volume, and every effect below, plus Timbre's own 10-band equalizer on the Mac
- Noise control isn't available to apps outside Apple's own, so switch it in Control Center as usual

**Your Mac's speakers**
- With no headphones in use, Timbre shows your Mac and all its effects and the equalizer work on the speakers

**Effects for anything your Mac plays**
- **Bass**: a clean low-shelf boost, up to +18 dB. When a kick would clip, only the added bass is held back, so vocals never pump; a true-peak limiter ends the chain
- **Reverb**: Room (a real recorded room) or Hall, in true stereo. Two engines, picked from the menu next to REVERB: Convolution, or Classic (the original, algorithmic)
- **Pitch**: ±6 semitones without changing speed. "Natural voice" keeps singers sounding like themselves instead of chipmunk-high
- **Spatial**: out-of-the-head sound with Apple's high-quality HRTF. Drag the source on a map of your head to put the music in front, behind, left, right or anywhere between, near or far. Presets: Studio, Surround, Behind, Orbit (with adjustable speed)

**Everyday**
- Connects by itself: at launch, when the headphones connect, and retries quietly
- Menu bar popup with the essentials, including Spatial
- Now-playing bar for Apple Music and Spotify: artwork, title, play/pause, skip, and a seekable progress bar
- With its Safari extension (included; turn it on in **⋯ → Turn On Timbre for Safari…**), the bar also shows YouTube Music, YouTube, Spotify, SoundCloud, Apple Music, Deezer, TIDAL, Bandcamp, Audiomack and other music sites playing in Safari, with the same controls
- **⋯ → Check for Updates…** says when a newer version is out
- Liquid Glass design for macOS 26, light theme, resizable window, Reduce Motion respected
- Follows the Mac's sound output: switch between Sony, AirPods and speakers and the window follows

**iPhone Remote** (optional, off until you turn it on in ⋯)
- An iPhone app with the same design and the same tabs: change noise control, volume, equalizer, bass, reverb, pitch and spatial from your phone, live
- Mac volume from Control Center, the Lock Screen or a Home Screen widget, without opening the app
- Pairs like Bluetooth: both screens show the same six-digit code and you allow it on the Mac. After that the connection is end-to-end encrypted (X25519 + ChaCha20-Poly1305) and stays between your iPhone and your Mac: over your Wi-Fi network, or, when they are near each other but not on the same network (on your iPhone's hotspot, say), directly over Wi-Fi the way AirDrop works. Nothing goes over the internet
- With iPhone Remote on, a small helper keeps the Mac reachable after you quit Timbre, so the iPhone can start it again

## Requirements

- macOS 26 or later, on Apple Silicon or Intel
- Sony WH-1000XM6 (tested) or WH-1000XM5 (supported from the community's reverse-engineered protocol; not yet tested on hardware), AirPods (tested with AirPods Pro 2), or no headphones at all
- iPhone Remote: iOS 26 or later, near the Mac (same Wi-Fi network, the iPhone's hotspot, or just Wi-Fi turned on)
- Music sites in Safari: Safari 26 or later

## Install

1. Download `Timbre.dmg` from the [Releases](../../releases) page.
2. Open it and drag **Timbre** onto **Applications**.
3. Open Timbre. macOS asks once whether to open an app downloaded from the internet: click **Open**. (Timbre is signed and notarized by Apple.)
4. Allow **Bluetooth** when asked. Effects ask for **audio recording** permission the first time you use them; Timbre only processes the sound live and never records or saves it.
5. Optional: to see what's playing on music sites in Safari, choose **⋯ → Turn On Timbre for Safari…** and tick **Timbre** in Safari's Extensions settings, then allow it on the music sites you use.

A short tutorial runs on first launch; reopen it from **⋯ → Show Tutorial**.

## Troubleshooting

- **"The headphones didn't answer"**: the headphones accept one controller at a time. Close Sony's Sound Connect app on your phone (or turn off its Bluetooth access in iPhone Settings → Sound Connect). Timbre retries every minute.
- **Still not connecting**: use **⋯ → Reset Connection**, or turn the headphones off and on.
- **Can't find the menu bar icon**: it may be hidden behind `«` in a full menu bar. ⌘-drag it into view, or enable Timbre in System Settings → Menu Bar.
- **Effects don't apply**: they work on everything the Mac plays, through headphones or its own speakers, after allowing audio recording in Privacy & Security → Screen & System Audio Recording.

## Privacy

No analytics, no accounts, no ads. Timbre talks to your headphones, to macOS, and to Music or Spotify (through their own scripting interfaces) for the now-playing bar. Effects process audio in memory and never record or save it.

- **Internet:** album artwork only (Spotify's image server for Spotify tracks; for a music site in Safari, the artwork that site names for its current track), fetched without cookies; and, only when you choose **⋯ → Check for Updates…**, one request to GitHub for the newest version number.
- **Safari extension:** runs only on the music and video sites listed in its manifest and reads only the details of the track playing (what those sites give macOS for Now Playing, or the same details from the site's player where they don't), and passes them to Timbre over the Mac's loopback interface, only while Timbre is running. Timbre checks the code signature of every connection and talks only to its own extension, so other apps can't feed it or listen in. Nothing about your browsing is kept or leaves the Mac.
- **iPhone Remote** (off until you turn it on): the Mac advertises itself by name on your local network and, like AirDrop, to Apple devices nearby over peer-to-peer Wi-Fi. Only iPhones you paired can connect. Settings, the track playing and its artwork go to the paired iPhone, end-to-end encrypted. While it's on, a small helper keeps running after you quit Timbre so the iPhone can start it. Pairing keys stay in the Keychain on both devices; remove them in ⋯ → Paired iPhones on the Mac and ⋯ → Unpair on the iPhone.
- **Diagnostics:** optional Bluetooth diagnostics (⋯ menu, off by default) are written only to `~/Library/Application Support/Timbre/protocol.log` on your Mac.

## Building from source

Requires Xcode 26 (Swift 6.2) on macOS 26.

```bash
./build.command      # builds dist/Timbre.app (universal)
./package.command    # also builds dist/Timbre.dmg
swift test -c release              # protocol, remote, Safari-link, app and audio-engine tests
```

Set `TIMBRE_SIGNING_IDENTITY` to a code-signing certificate so macOS keeps Bluetooth and audio permissions across rebuilds; without it the app is ad-hoc signed. Published builds use a Developer ID and are notarized: every binary is built with the hardened runtime, and `build.command` refuses to sign while a binary still contains the build folder's path. Debug symbols go to `dist/Timbre.dSYMs.zip`.

### iPhone Remote app

Open `iOS/TimbreRemote.xcodeproj` in Xcode, choose your iPhone as the destination, and pick your Apple ID's team under *Signing & Capabilities* (a free account works for your own phone). Press Run. On the Mac, turn on **⋯ → iPhone Remote**; the Mac appears in the app, and pairing asks you to compare a six-digit code on both screens. The protocol and its encryption live in `Sources/TimbreRemoteKit` (tested in `Tests/RemoteTests`), and both apps share the look in `Sources/TimbreDesign`.

### The Safari extension

`build.command` builds it into `Timbre.app` (`Contents/PlugIns`). Safari only loads extensions signed with an Apple-issued certificate, so a self-signed or ad-hoc Timbre's extension stays hidden. For trying it on your own Mac without a Developer ID, `Safari/build.command --install` builds a separate "Timbre for Safari" app signed with your *Apple Development* certificate; set `TIMBRE_SAFARI_IDENTITY` to choose another, or to `-` and turn on Safari → Settings → Developer → *Allow Unsigned Extensions*.

Tests for its logic run with Node: `node --test Safari/Tests/*.test.js`.

The extension (`Safari/Extension`) reads each site's Media Session, the standard API sites use to tell the system what's playing, and runs Timbre's controls through the site's own media handlers. Its native handler relays to Timbre on `127.0.0.1` (`Sources/TimbreWebLink`), and Timbre serves only connections from a process signed as its own extension by its own team (`Sources/Timbre/LinkPeer.swift`). An extension is needed because macOS keeps its own Now Playing information for Apple's apps.

### Promo mode

In a build made with `TIMBRE_DEV_TOOLS=1 ./build.command`, `open --env TIMBRE_DEMO=1 dist/Timbre.app` plays a ~29 s scripted promo in a borderless 1280×720 window and records it with ScreenCaptureKit to `~/Desktop/Timbre Promo.mov` (2560×1440), saving lossless stills to `~/Desktop/Timbre Screenshots`. It needs Screen Recording permission and restores every setting it touches.

### How it works

- `Sources/SonyHeadphonesKit`: Sony's Bluetooth (RFCOMM) control protocol: framing, commands for XM6 and XM5 (`HeadphoneModel`), and a reply-driven controller.
- `Sources/TimbreAudio`: the effects engine, with no UI: pitch → bass → spatial → reverb → master limiter. It runs on Core Audio's real-time thread without allocating or locking; settings are lock-free atomics that glide, and every effect crossfades in and out, so nothing clicks. Spatial uses `AVAudioEnvironmentNode` in real-time manual rendering mode.
- `Sources/Timbre`: the app. A process tap and a private aggregate device feed the engine everything the Mac plays through the headphones. Continuous animations (the floating headphones, the spatial map's orbit) run in Core Animation, so they cost the app nothing per frame.
- `Tests/AudioTests`: renders audio through the engine offline and checks that "off" is bit-exact, nothing exceeds −1 dBFS, switching and slider moves never click, and the CPU budget holds.
- `Icon/`: the Icon Composer app icon and the script that draws its layers.

## Credits

Pitch shifting: [Signalsmith Stretch](https://github.com/Signalsmith-Audio/signalsmith-stretch) with [Signalsmith Linear](https://github.com/Signalsmith-Audio/linear) (MIT; see `THIRD-PARTY-LICENSE.txt`), modified for Timbre to keep every note in tune and, with "Natural voice", to keep formants in place with a "true envelope" estimate (Röbel and Rodet, 2005). The Room reverb is a recording, [“Great Hall IR Reverb” by jaimage](https://freesound.org/people/jaimage/sounds/269619/) on Freesound (CC0), cleaned up for Timbre: direct sound removed and the recording's noise floor replaced by the room's own measured decay.

Bluetooth protocol library adapted from [ruimartins23/xm6-control](https://github.com/ruimartins23/xm6-control) (MIT; see `THIRD-PARTY-LICENSE.txt`). XM5 command details cross-checked against the open-source Gadgetbridge project. The headphone artwork is an illustrative AI-generated render (see `ARTWORK.md`).

## License

MIT. See `LICENSE`.
