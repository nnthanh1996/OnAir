# OnAir

An Apple Watch (and iPhone) that answers your Mac's questions. The Mac shows a pairing QR code,
paired devices talk to it over signed frames on Wi-Fi or Bluetooth, and the Mac app shows a ranked
feed of what is waiting.

## Layout

| Path | What it is | Built with |
| --- | --- | --- |
| `Shared/OnAirKit` | Code shared by every app: `Message`/`Frame` wire format, `MacSession`, `DeviceKey`, `PairingInfo` (the QR payload), `CompanionKey` (iPhone to watch WatchConnectivity keys), `SiriDialog` (the "Ask OnAir" helpers), feed cache, themes. | `swift test` |
| `MacHost/Sources/HostCore` | The Mac's testable logic: `SessionRouter`, `RolePolicy` (who may send which message, who gets which broadcast), `Pairing`, `FeedEngine`, agent and OpenClaw integrations. | `swift test` |
| `MacHost/Sources/onair` | The `onair` command-line tool. | `swift build` |
| `MacHost/Sources/OnAirHost` | The Mac app's SwiftUI and AppKit code. Not a SwiftPM target: it is the `OnAirMac` target in `Apps/project.yml`, so `swift build` does not compile it. | Xcode |
| `Apps/Watch`, `Apps/Phone` | The watch app (`OnAir`) and iPhone app (`OnAirPhone`). | Xcode |
| `Apps/project.yml` | XcodeGen spec for all three apps. The generated `Apps/OnAir.xcodeproj` is not committed. | `cd Apps && xcodegen` |
| `docs/superpowers` | Design specs and implementation plans. | |

## Rule flows

The Mac runs the user's rule flows from `flows.json` in Application Support (a private file, mode 0600).
Draft flows never run; a flow runs only after it is enabled on the Mac. The engine is the `OnAirFlow`
library. A flow can auto-allow an approval only when its risk is not high; high-risk questions
always go to the watch. A `flows.json` that can't be read is set aside and shown in the menu bar problems.

## Build and test

- `cd Shared/OnAirKit && swift test`
- `cd MacHost && swift test`
- `scripts/check-appintents.sh` builds the Mac, watch and iPhone apps and checks that each ships its App Intents metadata, which Siri needs to offer "Ask OnAir".
- `MacHost/run-host.sh` builds the Mac app with Xcode, installs it in `/Applications` and relaunches it.
