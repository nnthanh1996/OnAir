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
codesign --force --sign - "$APP" >/dev/null
pkill -x WatchClawHost 2>/dev/null || true
sleep 1
open "$APP"
echo "Started $APP"
