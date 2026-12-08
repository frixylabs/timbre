#!/bin/zsh
# Builds Timbre for Safari into dist/Timbre for Safari.app.
#
#   Safari/build.command             build
#   Safari/build.command --install   build, then install to /Applications and register with Safari
#
# This separate app is for trying the extension on your own Mac (the published one is built
# into Timbre.app). Safari loads it signed with your "Apple Development" certificate, the
# default here. A Developer ID signature isn't enough on its own: Safari only loads those
# once notarized. Choose another identity with TIMBRE_SAFARI_IDENTITY=<name or SHA-1>; to
# build without one, use TIMBRE_SAFARI_IDENTITY=- and turn on Safari → Settings →
# Developer → Allow Unsigned Extensions.
set -euo pipefail
cd "${0:A:h}/.."

INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1
IDENTITY="${TIMBRE_SAFARI_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')}"
if [[ -z "$IDENTITY" ]]; then
  echo "No Apple Development certificate in the keychain; set TIMBRE_SAFARI_IDENTITY (see the top of this file)." >&2
  exit 1
fi

NAME="Timbre for Safari"
# Assembled and signed outside the project folder (see build.command).
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
EXT="$APP/Contents/PlugIns/$NAME Extension.appex"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$EXT/Contents/MacOS" "$EXT/Contents/Resources/images"

for ARCH in arm64 x86_64; do
  # The extension's handler: entered through NSExtensionMain, with the link to Timbre compiled in.
  xcrun swiftc -O -swift-version 6 -target "$ARCH-apple-macos26.0" -module-name TimbreSafariExtension -file-prefix-map "$PWD=." \
    -application-extension -Xlinker -application_extension -Xlinker -e -Xlinker _NSExtensionMain \
    Safari/Extension/SafariWebExtensionHandler.swift Sources/TimbreWebLink/WebPlayerLink.swift \
    -o "$STAGE/extension-$ARCH"
  # The setup window, in Timbre's design.
  xcrun swiftc -O -swift-version 6 -target "$ARCH-apple-macos26.0" -module-name TimbreForSafari -parse-as-library -file-prefix-map "$PWD=." \
    Safari/App/TimbreForSafari.swift Sources/TimbreDesign/Design.swift \
    -o "$STAGE/app-$ARCH"
done
lipo -create "$STAGE"/extension-* -output "$EXT/Contents/MacOS/$NAME Extension"
lipo -create "$STAGE"/app-* -output "$APP/Contents/MacOS/$NAME"

cp Safari/App/Info.plist "$APP/Contents/Info.plist"
cp Safari/Extension/Info.plist "$EXT/Contents/Info.plist"
cp Safari/Extension/manifest.json Safari/Extension/*.js "$EXT/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

# Timbre's icon, for the app and the extension.
ICON_OUT="$STAGE/icon"
mkdir -p "$ICON_OUT"
xcrun actool "$PWD/Icon/AppIcon.icon" --compile "$ICON_OUT" --platform macosx --minimum-deployment-target 26.0 \
  --app-icon AppIcon --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null
cp "$ICON_OUT/Assets.car" "$ICON_OUT/AppIcon.icns" "$APP/Contents/Resources/"
for SIZE in 48 96 128 256 512; do
  sips -s format png -Z "$SIZE" "$ICON_OUT/AppIcon.icns" --out "$EXT/Contents/Resources/images/icon-$SIZE.png" >/dev/null
done

xattr -cr "$APP"
# Inside out: the extension first, then the app around it.
SIGN=(codesign --force --options runtime --sign "$IDENTITY")
[[ "$IDENTITY" != "-" ]] && SIGN+=(--timestamp)
"${SIGN[@]}" --entitlements Safari/Extension/Extension.entitlements "$EXT"
"${SIGN[@]}" --entitlements Safari/App/App.entitlements "$APP"
codesign --verify --deep --strict "$APP"

DIST="$PWD/dist/$NAME.app"
rm -rf "$DIST" && mkdir -p "$(dirname "$DIST")"
ditto --noextattr --noqtn "$APP" "$DIST"
echo "Built: $DIST"

if (( INSTALL )); then
  DEST="/Applications/$NAME.app"
  pkill -x "$NAME" 2>/dev/null || true
  # Updated in place: if the app disappears even briefly, Safari turns the extension off.
  mkdir -p "$DEST"
  rsync -a --delete "$APP/" "$DEST/"
  codesign --verify --deep --strict "$DEST"
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -f -R "$DEST"
  pluginkit -a "$DEST/Contents/PlugIns/$NAME Extension.appex"
  # Opening the app once registers the extension with Safari.
  open "$DEST"
  echo "Installed: $DEST"
fi
