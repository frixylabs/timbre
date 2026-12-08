#!/bin/zsh
# Builds the app, then wraps it in dist/Timbre.dmg to share: the app, an
# Applications shortcut to drag onto, and first-launch instructions.
set -eu
cd "${0:A:h}"
./build.command
IDENTITY="${TIMBRE_SIGNING_IDENTITY:--}"
APP="$PWD/dist/Timbre.app"
DMG="$PWD/dist/Timbre.dmg"
# Stage outside iCloud-synced folders: File Provider adds Finder metadata there,
# which breaks the signature and makes macOS call the app damaged.
STAGE="$(mktemp -d)/Timbre"
rm -f "$DMG" && mkdir -p "$STAGE"
ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/Timbre.app"
xattr -cr "$STAGE/Timbre.app"
codesign --verify --deep --strict "$STAGE/Timbre.app"
ln -s /Applications "$STAGE/Applications"
cp "Open Timbre.txt" "$STAGE/"
TMPDMG="$(mktemp -d)/Timbre.dmg"
hdiutil create -volname "Timbre" -srcfolder "$STAGE" -fs APFS -format UDZO -quiet "$TMPDMG"
if [[ "$IDENTITY" != "-" ]] && security find-identity -v -p codesigning | grep -F -- "$IDENTITY" | grep -q '"Developer ID Application'; then
  codesign --force --sign "$IDENTITY" --timestamp "$TMPDMG"
else
  codesign --force --sign "$IDENTITY" "$TMPDMG"
fi
cp "$TMPDMG" "$DMG"
rm -rf "${STAGE:h}" "${TMPDMG:h}"
echo "Packaged: $DMG"
