#!/bin/sh
# Builds watchClaw Host as a real app bundle and (re)launches it.
#
# Why a bundle: macOS attributes privacy access (Bluetooth, local network, Apple Events) to
# the app that launched a bare executable, so `swift run` can crash on Bluetooth depending
# on which terminal started it. An app bundle launched with `open` is its own app.
set -e
cd "$(dirname "$0")"
swift build --product WatchClawHost
BIN="$(swift build --show-bin-path)"
APP="$BIN/watchClaw Host.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/WatchClawHost" "$APP/Contents/MacOS/WatchClawHost"
cp Support/WatchClawHost-Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Support/WatchClawHost.icns "$APP/Contents/Resources/"
# A stable signature lets macOS remember Keychain and privacy permissions across rebuilds:
# WATCHCLAW_SIGN_IDENTITY if set, else an Apple Development certificate, else a local one.
IDENTITY="${WATCHCLAW_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
    IDENTITY="watchClaw Local Signing"
    Support/make-signing-cert.sh "$IDENTITY"
fi
codesign --force --sign "$IDENTITY" "$APP"
pkill -x WatchClawHost 2>/dev/null || true
sleep 1
open "$APP"
echo "Started $APP"
