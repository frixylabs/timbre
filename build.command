#!/bin/zsh
# Builds dist/Timbre.app: a universal (Apple Silicon + Intel) app for macOS 26+.
#
# Signing: set TIMBRE_SIGNING_IDENTITY to a code-signing certificate (a Developer ID,
# or a self-signed one from Keychain Access → Certificate Assistant) so macOS keeps
# Bluetooth and audio permissions across rebuilds. Without it the app is ad-hoc signed,
# which works but asks for permissions again after every rebuild.
#
# Every binary is signed with the hardened runtime, and with a secure timestamp when the
# identity is a real certificate, as notarization requires. Timbre for Safari's extension
# is built into Timbre.app (Contents/PlugIns), so one download has everything. Debug symbols,
# which carry the build folder's path, go to dist/Timbre.dSYMs.zip and are stripped from the app.
set -eu
cd "${0:A:h}"
IDENTITY="${TIMBRE_SIGNING_IDENTITY:--}"
[[ "$IDENTITY" == "-" ]] && echo "Note: ad-hoc signing (set TIMBRE_SIGNING_IDENTITY to keep permissions across rebuilds)." >&2

export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
# Paths in the binaries are relative to the project, not this Mac's folders.
PREFIX_MAP=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcc "-ffile-prefix-map=$PWD=.")
# TIMBRE_DEV_TOOLS=1 keeps promo mode and the intro replay hook (never in a published build).
[[ "${TIMBRE_DEV_TOOLS:-0}" == "1" ]] && PREFIX_MAP+=(-Xswiftc -DTIMBRE_DEV_TOOLS)
swift build --disable-sandbox -c release --product Timbre --arch arm64 --arch x86_64 "${PREFIX_MAP[@]}"
swift build --disable-sandbox -c release --product TimbreHelper --arch arm64 --arch x86_64 "${PREFIX_MAP[@]}"

# Assembled and signed outside the project folder: iCloud Drive (a project on the Desktop or
# in Documents) keeps attaching attributes to folders that codesign refuses to sign.
DIST="$PWD/dist/Timbre.app"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Timbre.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Timbre "$APP/Contents/MacOS/Timbre"
for RESOURCE in .build/release/*.bundle; do
  [[ -d "$RESOURCE" ]] && cp -R "$RESOURCE" "$APP/Contents/Resources/"
done
cp Sources/Timbre/Resources/headphones-hero.png Sources/Timbre/Resources/ir-*.wav "$APP/Contents/Resources/"
cp Info.plist "$APP/Contents/Info.plist"
# The launch agents behind ⋯ → Open at Login and iPhone Remote (registered with SMAppService),
# and the small helper that keeps iPhone Remote reachable after Timbre is quit.
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp LaunchAgents/*.plist "$APP/Contents/Library/LaunchAgents/"
HELPER="$APP/Contents/Library/LoginItems/Timbre Remote Helper.app"
mkdir -p "$HELPER/Contents/MacOS"
cp .build/apple/Products/Release/TimbreHelper "$HELPER/Contents/MacOS/TimbreHelper" 2>/dev/null || cp .build/release/TimbreHelper "$HELPER/Contents/MacOS/TimbreHelper"
cp HelperInfo.plist "$HELPER/Contents/Info.plist"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

# Timbre for Safari: the web extension, with its native handler that relays to Timbre.
EXT_NAME="Timbre for Safari"
EXT="$APP/Contents/PlugIns/$EXT_NAME.appex"
mkdir -p "$EXT/Contents/MacOS" "$EXT/Contents/Resources/images"
for ARCH in arm64 x86_64; do
  xcrun swiftc -O -swift-version 6 -target "$ARCH-apple-macos26.0" -module-name TimbreSafariExtension -file-prefix-map "$PWD=." \
    -application-extension -Xlinker -application_extension -Xlinker -e -Xlinker _NSExtensionMain \
    Safari/Extension/SafariWebExtensionHandler.swift Sources/TimbreWebLink/WebPlayerLink.swift \
    -o "$STAGE/extension-$ARCH"
done
lipo -create "$STAGE"/extension-* -output "$EXT/Contents/MacOS/$EXT_NAME"
rm -f "$STAGE"/extension-*
cp Safari/Extension/Info.plist "$EXT/Contents/Info.plist"
# An extension's ID starts with its app's.
plutil -replace CFBundleIdentifier -string app.timbre.mac.safari "$EXT/Contents/Info.plist"
plutil -replace CFBundleExecutable -string "$EXT_NAME" "$EXT/Contents/Info.plist"
plutil -replace CFBundleName -string "$EXT_NAME" "$EXT/Contents/Info.plist"
# The extension carries the app's version.
for KEY in CFBundleShortVersionString CFBundleVersion; do
  plutil -replace "$KEY" -string "$(plutil -extract "$KEY" raw Info.plist)" "$EXT/Contents/Info.plist"
done
cp Safari/Extension/manifest.json Safari/Extension/*.js "$EXT/Contents/Resources/"
cp THIRD-PARTY-LICENSE.txt "$APP/Contents/Resources/THIRD-PARTY-LICENSE.txt"

# Liquid Glass app icon from Icon Composer's format (Assets.car), with an .icns fallback.
ICON_OUT="$PWD/.build/icon"
rm -rf "$ICON_OUT" && mkdir -p "$ICON_OUT"
xcrun actool "$PWD/Icon/AppIcon.icon" --compile "$ICON_OUT" --platform macosx --minimum-deployment-target 26.0 \
  --app-icon AppIcon --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null
cp "$ICON_OUT/Assets.car" "$ICON_OUT/AppIcon.icns" "$APP/Contents/Resources/"
for SIZE in 48 96 128 256 512; do
  sips -s format png -Z "$SIZE" "$ICON_OUT/AppIcon.icns" --out "$EXT/Contents/Resources/images/icon-$SIZE.png" >/dev/null
done

# Symbols for crash reports stay here; the shipped binaries lose their debug map
# (which names every object file under this Mac's home folder).
SYMBOLS="$STAGE/Timbre.dSYMs"
mkdir -p "$SYMBOLS"
BINARIES=("$APP/Contents/MacOS/Timbre" "$HELPER/Contents/MacOS/TimbreHelper" "$EXT/Contents/MacOS/$EXT_NAME")
for BINARY in "${BINARIES[@]}"; do
  dsymutil "$BINARY" -o "$SYMBOLS/${BINARY:t}.dSYM" 2>/dev/null || true
done
strip -S "${BINARIES[@]}"
if LC_ALL=C grep -q -a -F -e "$HOME/" -e "$PWD" "${BINARIES[@]}"; then
  echo "The binaries still contain this Mac's folder paths; not signing." >&2
  exit 1
fi

xattr -cr "$APP"
# A secure timestamp (needed for notarization) only for a Developer ID; it isn't available
# for ad-hoc or self-signed signatures.
SIGN=(codesign --force --sign "$IDENTITY" --options runtime --timestamp=none)
if [[ "$IDENTITY" != "-" ]] && security find-identity -v -p codesigning | grep -F -- "$IDENTITY" | grep -q '"Developer ID Application'; then
  SIGN[-1]=--timestamp
fi
# Inside out: the extension and the helper first, then the app around them.
"${SIGN[@]}" --entitlements Safari/Extension/Extension.entitlements "$EXT"
"${SIGN[@]}" "$HELPER"
"${SIGN[@]}" --entitlements Entitlements/Timbre.entitlements "$APP"
codesign --verify --deep --strict "$APP"
# A debugging entitlement would make notarization fail.
for CODE in "$APP" "$HELPER" "$EXT"; do
  if codesign -d --entitlements - --xml "$CODE" 2>/dev/null | grep -q get-task-allow; then
    echo "get-task-allow found in $CODE" >&2; exit 1
  fi
done
rm -rf "$DIST" && mkdir -p "$(dirname "$DIST")"
ditto --noextattr --noqtn "$APP" "$DIST"
rm -f "$PWD/dist/Timbre.dSYMs.zip"
ditto -c -k --keepParent "$SYMBOLS" "$PWD/dist/Timbre.dSYMs.zip"
echo "Built: $DIST"
