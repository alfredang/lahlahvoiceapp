#!/bin/zsh
# Builds, signs, notarizes and staples dist/LahLah-Voice-mac.dmg.
set -euo pipefail
cd "$(dirname "$0")/.."
# The Developer ID certificate, by SHA-1: an older, unusable one has the same name.
ID="${MAC_SIGN_ID:-556D9C3C4A651A3F8A19EB6700D6957A2A040AB2}"
DMG=dist/LahLah-Voice-mac.dmg
set -a; source ./.env; set +a
KEY=(--key "$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")

SIGNING="$HOME/.config/tertiary/ios-signing/keychain.pass"
[ -r "$SIGNING" ] && security unlock-keychain -p "$(cat "$SIGNING")" "$HOME/Library/Keychains/tia-signing.keychain-db"

# Built unsigned, then signed below with the certificate chosen above.
mkdir -p build dist
xcodebuild -project NovaVoice.xcodeproj -scheme NovaVoiceMac -configuration Release \
  -derivedDataPath build/ddr -skipMacroValidation CODE_SIGNING_ALLOWED=NO build > build/mac-build.log 2>&1 \
  || { grep -E 'error:' build/mac-build.log; exit 1; }

APP="build/ddr/Build/Products/Release/LahLah Voice.app"
# Notarization needs a secure timestamp and no debug entitlements on every signed item.
# Sparkle's own programs first, from the inside out: notarization refuses anything not signed by us.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
for part in XPCServices/Downloader.xpc XPCServices/Installer.xpc Autoupdate Updater.app; do
  codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$ID" "$SPARKLE/Versions/B/$part"
done
codesign --force --options runtime --timestamp --sign "$ID" "$SPARKLE"
codesign --force --options runtime --timestamp --entitlements Apps/macOS/NovaVoice.entitlements --sign "$ID" "$APP"
codesign --verify --deep --strict "$APP"

STAGE=build/dmg
rm -rf "$STAGE" && mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "LahLah Voice" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --sign "$ID" --timestamp "$DMG"

xcrun notarytool submit "$DMG" "${KEY[@]}" --wait
xcrun stapler staple "$DMG"
spctl -a -vv -t open --context context:primary-signature "$DMG"

# What installed apps read to update themselves. It belongs on the same release as the DMG, tagged v<version>, and
# the DMG must not change after this: the signature is of this exact file.
scripts/make_appcast.sh "LahLah Voice" lahlahvoiceapp "$APP" "$DMG"
