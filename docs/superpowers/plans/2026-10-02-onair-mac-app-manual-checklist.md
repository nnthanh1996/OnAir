# OnAir Mac app: manual verification checklist

Needs the real app, real notifications, Full Disk Access (FDA), a paired watch and an iPhone. Tick each box and fill in the result line.

## Full Disk Access and the reader

- [ ] Without FDA: Activity shows the banner; the Permissions item opens the right System Settings page; OnAir appears in the FDA list after the first attempt.
  Result:
- [ ] Before granting FDA, Permissions shows Denied; after granting, it shows Allowed.
  Result:
- [ ] After granting FDA and relaunching: a real notification (e.g. send yourself an iMessage) appears in Activity within ~5 s with the right app icon and a summary of 80 characters or fewer.
  Result:
- [ ] First launch does not import old notifications (only ones arriving after launch appear).
  Result:
- [ ] Paste-verify the real notification DB schema (table and column names) and record it in the spec's Open items.
  Result:
- [ ] OnAir's own notifications never appear; per-app and per-source switches stop new items immediately.
  Result:

## Model

- [ ] Real Apple model: with Apple Intelligence enabled the status line says it is in use; with it off it says "Rules only"; no crash with 100+ items.
  Result:
- [ ] Latency: a 20-item batch took 6.8 s cold against the 10 s timeout. Note any "model timed out" status seen in normal use.
  Result:

## Pairing and devices

- [ ] iPhone: scan one QR, get two approval windows on the Mac (iPhone, then watch); both devices appear in Devices with roles; the watch still answers an `onair ask` prompt; the iPhone never receives prompts.
  Result:
- [ ] Watch re-pair check: install on the paired watch from Xcode without resetting; it reconnects without re-pairing and `onair ask "Test?" --options "A,B"` still answers.
  Result:
- [ ] Existing watch pairing from before this work still connects without re-pairing.
  Result:

## iPhone Activity

- [ ] Over Wi-Fi and over Bluetooth (Wi-Fi off): the feed appears; swipe right/left changes the "why" chip after 5 or more swipes on the same sender.
  Result:
- [ ] Airplane-mode swipes queue and flush on reconnect; offline shows "As of ...".
  Result:
- [ ] Restart the Mac app: the phone reconnects and shows a fresh snapshot (version reset accepted).
  Result:

## Window, Dock and menu bar

- [ ] The Dock icon appears with the window and disappears on close (menu bar on); with "Keep running in the menu bar" off, closing quits; "Open at login" toggles the login item.
  Result:
- [ ] Minimising the window with "Keep running in the menu bar" off does NOT quit the app.
  Result:
- [ ] The menu bar item and Cmd-, work after the Dock icon appears.
  Result:
- [ ] Launch at login with "Keep running in the menu bar" off presents the window; confirm this is intended.
  Result:

## Preferences

- [ ] Toggles persist across relaunch (`defaults read` the app domain and check the `feed.*` keys).
  Result:
- [ ] Reset learning empties feedback.json.
  Result:
- [ ] "Open at login" appears in System Settings > General > Login Items.
  Result:
- [ ] The FDA banner clears after granting access.
  Result:
- [ ] The empty "Advanced" section header renders acceptably.
  Result:
