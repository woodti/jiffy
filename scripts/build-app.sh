#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
DIST="$PWD/dist"
APP="$DIST/Jiffy.app"

if [[ ! -f Resources/AppIcon.icns && -f scripts/make-icon.swift ]]; then
    swift scripts/make-icon.swift
fi

swift build -c "$CONFIG" --arch arm64 --product Jiffy
swift build -c "$CONFIG" --arch arm64 --product jiffy-cli
BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Jiffy" "$APP/Contents/MacOS/Jiffy"
cp "$BIN_DIR/jiffy-cli" "$APP/Contents/MacOS/jiffy-cli"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
cp -R Resources/zh-Hans.lproj Resources/en.lproj "$APP/Contents/Resources/"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"' || true)"
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
    SIGN_ARGS=(--force --options runtime --sign "$SIGN_IDENTITY")
    [[ "$CONFIG" == release ]] && SIGN_ARGS=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
    codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/jiffy-cli"
    codesign "${SIGN_ARGS[@]}" "$APP"
    echo "签名：$SIGN_IDENTITY"
else
    codesign --force --deep --sign - "$APP"
    echo "签名：ad-hoc"
fi
codesign --verify --deep --strict "$APP"

notarize_item() {
    local target="$1"
    local out id
    out="$(xcrun notarytool submit "$target" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
    echo "$out" | grep -E "id:|status:" | head -n 4 || true
    if ! echo "$out" | grep -q "status: Accepted"; then
        id="$(echo "$out" | sed -n 's/^ *id: //p' | head -n 1)"
        [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || echo "$out" >&2
        exit 1
    fi
}

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ -n "$SIGN_IDENTITY" ]] || { echo "公证需要 Developer ID Application 证书" >&2; exit 1; }
    ZIP="$DIST/Jiffy-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    notarize_item "$ZIP"
    xcrun stapler staple -q "$APP"
    rm -f "$ZIP"

    STAGE="$(mktemp -d)"
    trap 'rm -rf "$STAGE"' EXIT
    ditto "$APP" "$STAGE/Jiffy.app"
    ln -s /Applications "$STAGE/Applications"
    DMG="$DIST/Jiffy-$VERSION-arm64.dmg"
    rm -f "$DMG"
    hdiutil create -quiet -volname "吉菲动图 $VERSION" -srcfolder "$STAGE" -format UDZO -ov "$DMG"
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
    notarize_item "$DMG"
    xcrun stapler staple -q "$DMG"
    shasum -a 256 "$DMG" | tee "$DMG.sha256"
fi

echo "产物：$APP"
du -sh "$APP"
