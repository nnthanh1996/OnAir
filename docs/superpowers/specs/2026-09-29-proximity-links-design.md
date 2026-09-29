# Proximity links: Bluetooth nearby, pairing nearby, iPhone as a device

Status: approved design, 2026-09-29.

## Goals

1. When a device is close to the Mac, questions and answers travel over **Bluetooth LE**. Wi‑Fi is used when the Mac is out of Bluetooth range.
2. When Wi‑Fi turns off or drops, the device moves to Bluetooth **immediately**. Today it waits up to about 30 s for a ping timeout.
3. An unpaired iPhone near the Mac offers to pair **without a QR code**. You approve once on the Mac, and the watch is paired through the iPhone with no second approval.
4. The **iPhone becomes a paired device** that receives and answers questions. It stays connected over Bluetooth in the background, and delivers questions as local notifications that iOS mirrors to the watch.

## Non-goals

- The iPhone relaying traffic for the watch.
- Keeping Wi‑Fi and Bluetooth open at the same time.
- Changing the watch app's background behaviour. It still disconnects when it leaves the foreground.
- Reaching the Mac over the internet.
- Making the proximity thresholds user settings.

## Unchanged invariants

- **Signed frames:** every frame is ECDSA-signed. Replay protection has a 30 s window and a nonce cache.
- **Keys:** private keys stay in the Keychain.
- **Encrypted Bluetooth:** the `rx` and `tx` characteristics still require encryption (LE Secure Connections).
- **First answer wins:** a question takes the first valid answer, from any device.
- **The model never executes:** only allowlisted actions run, and only after approval.
- **QR pairing** keeps working as the fallback, for the Simulator and when Bluetooth is off.

---

## 1. Choosing and switching links (approach A: one link at a time)

The new types live in `Shared/WatchClawKit`, so the watch and the iPhone share them.

### `MacProximity`

- **What it watches:** the paired Mac's broadcast, `BLEProtocol.localName(macKeyId:)` (the Mac's key, first 8 characters).
- **Smoothing:** signal strength (RSSI) is smoothed with an exponential moving average, `α = 0.3`.
- **Near and far:** the gap between the two thresholds keeps a device on the boundary from flipping back and forth.

  | State | Signal strength | Held for |
  |---|---|---|
  | **near** | ≥ −75 dBm | 10 s |
  | **far** | ≤ −85 dBm | 10 s |

  In between, the previous state holds.
- **Inputs:** RSSI samples and a clock. The state machine takes these as inputs, with no CoreBluetooth inside it, so it can be tested.
- **Sampling:**

  | Current link | How RSSI is sampled |
  |---|---|
  | Wi‑Fi | A 3 s scan every 30 s. |
  | Bluetooth | `peripheral.readRSSI()` on the open connection every 10 s. No scan. |

### `LinkPolicy`

A pure function: `(wifiUp: Bool, macNear: Bool, current: LinkKind?) -> LinkKind`.

| Wi‑Fi up | Mac near | Result |
|---|---|---|
| any | yes | bluetooth |
| yes | no | wifi |
| no | no | bluetooth (it may still answer at the edge of range) |

### Wi‑Fi monitoring

- `NWPathMonitor(requiredInterfaceType: .wifi)`.
- When the path becomes unsatisfied, the Wi‑Fi link closes immediately, and the session loop reconnects using `LinkPolicy`.

### Session loop changes (in `MacClient`, see §3.1)

- `reach()` tries the link `LinkPolicy` chooses first, with the other link as the fallback.
- **Handover in both directions** reuses today's `upgrade` mechanism:
  1. Open the new link in the background.
  2. Store it in `upgrade`.
  3. Close the current link.
  4. The next session adopts `upgrade` and sends `sync`.

  There's no gap, and the Mac treats it as a new session from the same device.
- **Moves:**
  - Wi‑Fi → Bluetooth when `MacProximity` reports **near**.
  - Bluetooth → Wi‑Fi when it reports **far** and Wi‑Fi is up.
- The 20 s ping with a 10 s deadline stays on both links.

### Mac side

No changes for link selection. `SessionRouter` is transport-neutral, and `connected[keyId]` already shows the link type.

### Known limit

A 10 s voice request (about 20 KB) takes 1 to 3 s to send over Bluetooth. That's accepted, with no special handling.

---

## 2. Pairing nearby

### 2.1 Finding the Mac

- **New characteristic on the Mac's GATT service:** `info` (`8C0E6B1E-…-9A04`).
  - Readable and **unencrypted**, so reading it doesn't trigger the iOS Bluetooth pairing prompt.
  - It holds only public data, as `NearbyMacInfo { macName, macPublicKey, hosts, port }` (JSON).
- **Scanning:** the unpaired iPhone app, while in the foreground, scans for `BLEProtocol.service`.
- **Offering a Mac:** only when its RSSI is ≥ −60 dBm (about 1 m) for 3 s.
- **What the iPhone does:**
  - reads `info`;
  - checks that `macPublicKey` matches the key in the advertised name;
  - shows the card "Pair with ‹macName›?", with the Mac's fingerprint (the first 8 characters of its key).

### 2.2 Request, approved on the Mac

1. You tap Pair. The iPhone connects to `rx` and `tx`, and iOS shows its Bluetooth pairing prompt once.
2. The iPhone sends `register` with `pairingToken: ""` and `kind: .phone`.
3. `SessionRouter` accepts a `register` **without a code** only when:
   - the session's `channel.kind == .bluetooth`; and
   - the new setting **"Allow pairing from nearby devices"** is on (default on, in Settings › Watches).

   Otherwise it closes with `pairing`. Registering over Wi‑Fi still requires a valid code.
4. `Pairing.requestApproval` gains:
   - `origin: .nearby`, shown as "iPhone · nearby";
   - the device's key fingerprint.

   The iPhone shows the same fingerprint, so you can check they match.
5. **Protection against abuse:**
   - **Busy:** while an approval is waiting, other requests are refused with `busy`.
   - **Cooldown:** after Cancel, or after the 60 s timeout, that device key is refused for 5 min. The block list is kept in memory.

### 2.3 The watch pairs through the iPhone

1. The paired iPhone sends a signed `watchOffer`.
2. The Mac replies with `pairingOffer(PairingInfo)`:
   - a fresh single-use code, valid for 120 s;
   - recorded as **vouched for by** the iPhone's `keyId`.
3. The iPhone passes the `PairingInfo` to the watch through the existing WatchConnectivity bridge.
4. The watch registers as it does today.
5. When `Pairing.consume` finds a vouched code, the Mac skips the approval popup and saves the watch with `pairedVia = <iPhone keyId>`. The devices list shows "Paired via ‹iPhone name›".
6. Removing the iPhone later leaves the watch paired.
7. Each iPhone can have at most one vouched code outstanding. A new request replaces the old one.

### 2.4 Data and messages

| Change | Detail |
|---|---|
| `Device` | Adds `kind: DeviceKind` (`watch` or `phone`) and `pairedVia: String?`. Both decode with defaults, so older `devices.json` files still load. |
| `register` | Adds `kind: DeviceKind`. A `register` without it decodes as `.watch`. |
| New device → Mac message | `watchOffer`. |
| New Mac → device message | `pairingOffer(PairingInfo)`. |

### 2.5 Trade-off (accepted)

Without a QR code, the iPhone trusts the first Mac it pairs with. Someone nearby could fake a Mac's broadcast, but pairing still needs your approval on **your** Mac. The two screens also show fingerprints you can compare.

---

## 3. The iPhone as a device

### 3.1 `MacClient` (shared refactor)

**What moves** from `Apps/Watch/WatchModel.swift` into `WatchClawKit.MacClient`:
- the connect and reconnect loop;
- `runSession`;
- `reach()` with `LinkPolicy`;
- the handover;
- signing and checking frames;
- the pending question list;
- the status;
- the paired-Mac state.

**Device key:** moves from `Apps/Watch/DeviceKey.swift` into the kit.

**Callbacks** to the app:
- `questionArrived(Prompt)`;
- `questionClosed(UUID)`;
- `statusChanged`;
- `message(Message)`, for results, thinking and activity.

**What stays in each app:**

| App | Keeps |
|---|---|
| Watch (`WatchModel`) | haptics, the voice request and the `WatchSnapshot` to the iPhone |
| iPhone (`PhoneModel`, new) | notifications and the pairing card |

This step must not change the watch's behaviour. Its existing tests move with the code.

### 3.2 Background delivery on the iPhone

- **Background mode:** `Info.plist` gets `UIBackgroundModes: [bluetooth-central]`.
- **Relaunch:** `CBCentralManager` is created with `CBCentralManagerOptionRestoreIdentifierKey`, so iOS relaunches the app for Mac notifications after it was ended by the system.
- **Going to the background:**
  - on Wi‑Fi, hand over to Bluetooth if the Mac is in range (any RSSI);
  - otherwise disconnect.
- **When a question arrives in the background,** post a local notification:
  - `identifier = prompt.id`;
  - the title and body from the question;
  - a category registered per question (`q.<id>`), with one action per option, up to 4.
  - Categories are tidied up when questions close.
- **Answering from an action:**
  - send a signed `choose` over the open Bluetooth link, inside a `beginBackgroundTask`;
  - if the send fails, open the app.
- **High-risk questions:** the notification has no answer actions, only "Open to review". Answering in the app needs a confirmation.
- **Question closed** (`promptClosed`): remove the delivered and pending notifications with that identifier. The copy mirrored to the watch disappears too.
- **Privacy:** the text is generated on the device. It reaches the watch through iOS mirroring over the phone–watch link, and never through APNs. Lock-screen visibility follows the user's "Show Previews" setting.

### 3.3 In the iPhone app

- **Watch tab:**
  - a new **Questions** list, live from the iPhone's own `MacClient`, where you can answer each question;
  - the existing watch status card, which stays.
- **Status line:** shows the iPhone's own link (for example "Connected · Bluetooth") alongside the watch's.

### 3.4 On the Mac

- **Devices list:** shows each device's kind, with icon `iphone` or `applewatch`.
- **Push topic:** chosen per device kind.
  - `PushSettings.topic` becomes a function of `DeviceKind`.
  - The watch keeps `com.alannguyen.watchclaw.watch`.
  - The iPhone uses the phone app's bundle ID.
- **Delivery:** unchanged. The Mac already sends questions to every connected device, and the first answer wins.

### 3.5 Known limits

- **Force-quit:** after the user force-quits the iPhone app, iOS doesn't relaunch it until it's opened again.
- **Duplicates:** if the watch app is open **and** the iPhone notification is showing, the question can appear twice. The first answer wins, and the other copy clears when the question closes.
- **Out of Bluetooth range:** a closed app gets nothing without the optional APNs key.

---

## 4. Testing

### Automated tests (Swift Testing)

| Area | What's tested |
|---|---|
| `LinkPolicy` | Every combination of inputs. The thresholds don't flip when the signal hovers at the boundary. |
| `MacProximity` | Smoothing and the 10 s hold, using recorded RSSI sequences and a fake clock. |
| Pairing on the Mac | A register with no code is accepted only over Bluetooth, and refused over Wi‑Fi or with the setting off. A second request gets `busy`. The 5-minute cooldown applies after Cancel or timeout. |
| Watch pairing through the iPhone | A vouched code skips approval, works only once, and expires after 120 s. Only a paired device can ask for `watchOffer`. `pairedVia` is saved. |
| Compatibility | An old `register` with no `kind` decodes as `.watch`. An old `devices.json` loads. |
| `MacClient` | The existing session tests move with it and still pass. New tests cover handing over from Wi‑Fi to Bluetooth and back, with fake `DeviceLink`s. |
| iPhone notifications | A pure builder for the content and the up-to-4 actions, with no actions for high-risk questions. |

### Manual tests (need real hardware; the Simulator has no Bluetooth)

1. **Pairing:**
   1. Unpaired iPhone near the Mac: the card appears.
   2. Tap Pair: the iOS Bluetooth prompt appears.
   3. The Mac popup opens, with fingerprints that match the iPhone's.
   4. Approve: the watch pairs too, with no second popup.
2. **Switching links:**
   - leave Bluetooth range and the link moves to Wi‑Fi within about 10–20 s;
   - come back and it returns to Bluetooth;
   - turn Wi‑Fi off near the Mac and it moves to Bluetooth immediately.
3. **Background delivery:**
   1. Lock the iPhone and close the watch app.
   2. Run `watchclaw ask "Test?" --options "A,B"`.
   3. The notification appears on the watch.
   4. Tap A: the command prints `A`.
4. **High-risk question:** the notification has no answer buttons.
5. **Removing the iPhone on the Mac:** it stops receiving questions, and the watch keeps working.

## 5. Build order (each step can be tested and committed on its own)

1. `LinkPolicy`, `MacProximity` and the Wi‑Fi path monitor, with tests.
2. Move the watch connection code into `MacClient`, with no change in behaviour.
3. Use Bluetooth first when the Mac is near, on the watch, with the handover in both directions.
4. On the Mac:
   - the `info` characteristic;
   - accepting nearby registers over Bluetooth, with the busy and cooldown rules;
   - the setting;
   - `DeviceKind` and `pairedVia`;
   - `watchOffer` and `pairingOffer`.
5. On the iPhone:
   - the device key;
   - `PhoneModel` built on `MacClient`;
   - scanning for the Mac nearby, and the pairing card;
   - handing the pairing to the watch;
   - the Questions list.
6. On the iPhone: background Bluetooth, state restoration, local notifications with actions, and clearing them when a question closes.
7. On the Mac: the push topic per device kind, and icons for each device kind.
