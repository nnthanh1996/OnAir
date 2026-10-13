#!/bin/zsh
# Builds the Mac, watch and iPhone apps and checks each ships its App Intents metadata, without
# which Siri never offers "Ask OnAir". Run from the repository root.
set -euo pipefail

cd "$(dirname "$0")/.."
(cd Apps && xcodegen)
products=Apps/build/Build/Products

build() { # scheme, destination
    xcodebuild -project Apps/OnAir.xcodeproj -scheme "$1" -destination "$2" -configuration Debug \
        -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build -quiet
}

check() { # name, Metadata.appintents directory
    if grep -rq "AskOnAirIntent" "$2" 2>/dev/null; then
        print "ok    $1"
    else
        print "FAIL  $1: no AskOnAirIntent in $2"
        failed=1
    fi
}

failed=0
build OnAirMac 'platform=macOS'
build OnAir 'generic/platform=watchOS Simulator'
build OnAirPhone 'generic/platform=iOS Simulator'

check Mac "$products/Debug/OnAir.app/Contents/Resources/Metadata.appintents"
check watch "$products/Debug-watchsimulator/OnAir.app/Metadata.appintents"
check iPhone "$products/Debug-iphonesimulator/OnAirPhone.app/Metadata.appintents"
exit $failed
