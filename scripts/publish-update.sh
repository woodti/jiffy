#!/bin/bash
# Uploads the notarized DMG to dl.woodui.com and writes the signed update feed into the website repo.
# Installed apps see the update once the website is deployed.
#
#   VERSION=0.2.0 ./scripts/publish-update.sh
#
# Needs: dist/Jiffy-<version>-arm64.dmg, a "## <version>" section in docs/CHANGELOG.md,
#        the update signing key in Keychain, and a logged-in `cf`.
# For testing: SIGN_KEY_FILE, R2_PREFIX, FEED_OUT
set -euo pipefail
cd "$(dirname "$0")/.."

: "${VERSION:?set VERSION, e.g. VERSION=0.2.0}"
R2_PREFIX="${R2_PREFIX:-jiffy}"
FEED_OUT="${FEED_OUT:-../jiffy-site/public/appcast.xml}"
DMG="dist/Jiffy-$VERSION-arm64.dmg"
URL="https://dl.woodui.com/$R2_PREFIX/$(basename "$DMG")"
SIGN_UPDATE="$(find .build/artifacts -path '*/bin/sign_update' | head -1)"

NOTES="$(awk -v v="$VERSION" '/^## /{on=($2==v);next} on' docs/CHANGELOG.md | sed '/^$/d')"
[ -n "$NOTES" ] || { echo "docs/CHANGELOG.md has no notes for $VERSION" >&2; exit 1; }
xcrun stapler validate -q "$DMG"

if [ -n "${SIGN_KEY_FILE:-}" ]; then KEY=(--ed-key-file "$SIGN_KEY_FILE"); else KEY=(--account com.woodui.jiffy); fi
SIGNATURE="$("$SIGN_UPDATE" "${KEY[@]}" -p "$DMG")"

cf r2 objects put "$R2_PREFIX/$(basename "$DMG")" --bucket-name woodui-downloads \
  --content-type application/x-apple-diskimage --file "$DMG" >/dev/null
# 下载回来比对一遍，确认线上的就是签过名的这一份
[ "$(curl -fsSL "$URL" | shasum -a 256 | cut -d' ' -f1)" = "$(shasum -a 256 "$DMG" | cut -d' ' -f1)" ] \
  || { echo "Uploaded file differs from $DMG" >&2; exit 1; }

VERSION="$VERSION" URL="$URL" SIGNATURE="$SIGNATURE" NOTES="$NOTES" SIZE="$(stat -f %z "$DMG")" python3 - "$FEED_OUT" <<'PY'
import os, sys
from email.utils import formatdate
from xml.sax.saxutils import escape, quoteattr
e = os.environ
open(sys.argv[1], "w", encoding="utf-8").write(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>吉菲动图</title>
    <link>https://woodui.com/jiffy/</link>
    <item>
      <title>{e['VERSION']}</title>
      <pubDate>{formatdate()}</pubDate>
      <sparkle:version>{e['VERSION']}</sparkle:version>
      <sparkle:shortVersionString>{e['VERSION']}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown">{escape(e['NOTES'])}</description>
      <enclosure url={quoteattr(e['URL'])} length="{e['SIZE']}" type="application/x-apple-diskimage" sparkle:edSignature={quoteattr(e['SIGNATURE'])}/>
    </item>
  </channel>
</rss>
""")
PY
echo "Uploaded: $URL"
echo "Feed: $FEED_OUT (deploy the website to publish it)"
