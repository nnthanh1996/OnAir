#!/bin/sh
# Builds OnAir as a real app bundle, installs it in /Applications and (re)launches it.
#
# Why a bundle: macOS attributes privacy access (Bluetooth, local network, Apple Events) to
# the app that launched a bare executable, so `swift run` can crash on Bluetooth depending
# on which terminal started it. An app bundle launched with `open` is its own app.
set -e
cd "$(dirname "$0")"
swift build --product OnAirHost
BIN="$(swift build --show-bin-path)"
APP="$BIN/OnAir.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/OnAirHost" "$APP/Contents/MacOS/OnAirHost"
cp Support/OnAirHost-Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Support/OnAirHost.icns "$APP/Contents/Resources/"
# A stable signature lets macOS remember Keychain and privacy permissions across rebuilds:
# ONAIR_SIGN_IDENTITY if set, else an Apple Development certificate, else a local one.
IDENTITY="${ONAIR_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
    IDENTITY="watchClaw Local Signing"
    Support/make-signing-cert.sh "$IDENTITY"
fi
codesign --force --sign "$IDENTITY" "$APP"
pkill -x OnAirHost 2>/dev/null || true
sleep 1
# Installed like any app: the copy in /Applications is the one that runs (and that Open at login uses).
DEST="/Applications/OnAir.app"
rm -rf "$DEST" "/Applications/OnAir Host.app"
ditto "$APP" "$DEST"
open "$DEST"
echo "Installed and started $DEST"
