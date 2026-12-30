#!/bin/zsh
# Writes appcast.xml beside a finished DMG:  make_appcast.sh <app name> <GitHub repo> <built app> <DMG>
# Installed apps fetch it from releases/latest/download/appcast.xml, so the latest release must always carry it.
# The private key is not in this repository. Without the same key, installed apps refuse every later update.
set -euo pipefail
NAME="$1" REPO="$2" APP="$3" DMG="$4"
KEY="${SPARKLE_KEY_FILE:-$HOME/.config/tertiary/updates/sparkle_ed25519.key}"
[ -r "$KEY" ] || { echo "No Sparkle signing key at $KEY"; exit 1; }
SIGN="$(find build/ddr/SourcePackages/artifacts -path '*/bin/sign_update' | head -1)"
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(info CFBundleShortVersionString)"
[ "$(info SUPublicEDKey)" = "$(cat "${KEY%.key}.pub")" ] || { echo "The app's SUPublicEDKey does not match $KEY"; exit 1; }
SIGNATURE="$("$SIGN" --ed-key-file "$KEY" -p "$DMG")"
OUT="$(dirname "$DMG")/appcast.xml"
cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>$NAME</title>
    <item>
      <title>$NAME $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$(info CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(info LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/alfredang/$REPO/releases</sparkle:fullReleaseNotesLink>
      <enclosure url="https://github.com/alfredang/$REPO/releases/download/v$VERSION/$(basename "$DMG")" length="$(stat -f %z "$DMG")" type="application/octet-stream" sparkle:edSignature="$SIGNATURE"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "$OUT"
echo "Wrote $OUT for v$VERSION"
