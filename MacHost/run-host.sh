#!/bin/sh
# Builds OnAir with Xcode (the OnAirMac target), installs it in /Applications and (re)launches it.
#
# Why Xcode: Siri finds the app's "Ask OnAir" through the App Intents metadata Xcode writes into
# the bundle; `swift build` doesn't. Why /Applications and `open`: macOS attributes privacy access
# (Bluetooth, local network, Apple Events) to the app, not to the terminal that started it.
set -e
cd "$(dirname "$0")"
(cd ../Apps && xcodegen)
xcodebuild -project ../Apps/OnAir.xcodeproj -scheme OnAirMac -configuration Debug \
    -derivedDataPath ../Apps/build CODE_SIGNING_ALLOWED=NO build
APP="../Apps/build/Build/Products/Debug/OnAir.app"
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
# The SwiftPM build's process was OnAirHost; the Xcode build's is OnAir.
pkill -x OnAirHost 2>/dev/null || true
pkill -x OnAir 2>/dev/null || true
sleep 1
# Installed like any app: the copy in /Applications is the one that runs (and that Open at login uses).
DEST="/Applications/OnAir.app"
rm -rf "$DEST" "/Applications/OnAir Host.app"
ditto "$APP" "$DEST"
open "$DEST"
echo "Installed and started $DEST"
