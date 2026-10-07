# Siri manual checklist

Run the Mac app (`MacHost/run-host.sh`), then say each phrase on each device. Start with one
question waiting (from Xcode: "Run the tests?" Allow / Deny) unless the row says otherwise.
Mark each cell ✓ or write what happened.

## Every kind of request

| Say "Hey Siri, ask OnAir…" | Siri says | Then | Watch | iPhone | Mac |
|---|---|---|---|---|---|
| "what's waiting" | "1 question waiting. From Xcode: Run the tests? Allow or Deny." | Nothing changes | | | |
| "how's my Mac doing" | "Your Mac is idle. 1 question is waiting." | Nothing changes | | | |
| "anything important today" | Up to three important titles, newest first | Nothing changes | | | |
| "mark the Xcode build important" | "Marked … important." | The item moves up in the feed | | | |
| "switch to Paper" | "Switched to Paper." | Watch and iPhone turn Paper; Mac: "Do that from your iPhone." | | | n/a |
| "reconnect my watch" | iPhone: "Reconnecting your watch."; watch: "Your watch is already connected." | iPhone shows reconnecting | | | n/a |
| "allow it" | "Xcode asks Run the tests? Answer Allow?" then, after "yes", "Answered Allow." | The question closes everywhere | | | |
| "open Notes" | "Open Notes?" then, after "yes", "Done: Open Notes" | Notes opens on the Mac | | | |
| "open Notes", answer "no" | "Cancelled." | Nothing opens; no card left | | | |

## When things go wrong

| Situation | Say | Siri says | Watch | iPhone | Mac |
|---|---|---|---|---|---|
| iPhone locked | "ask OnAir what's waiting" | Asks to unlock first, then answers | n/a | | n/a |
| Mac asleep or OnAir quit | "ask OnAir what's waiting" | "I couldn't reach your Mac…" within about 4 seconds | | | n/a |
| Apple Intelligence off on the Mac | "ask OnAir to open Notes" | The model setting's own problem, read plainly (no error codes) | | | |
| A high-risk request (a shortcut marked risky) | "ask OnAir to run Wipe" | Watch: "That one's risky. Approve it on your watch." and the question opens first | | | |
| Ambiguous feed item (two Xcode items) | "mark the Xcode build important" | "I found 2 items about xcode build. Say more of the title." | | | |
| Something unrelated | "ask OnAir to order a pizza" | "I can tell you what's waiting or what happened, answer a question, …" and nothing runs | | | |
| Tap and voice race | Say "allow it", and before answering "yes", tap Allow on the watch | "That was already answered." | | | |
| Siri waits too long for "yes" (over a minute) | "open Notes", wait, then "yes" | "That request expired." | | | |
| Siri gives up on "Approve?" | "open Notes", then dismiss Siri without answering | Nothing is denied: the question is still waiting on the watch and in OnAir, and a new "ask OnAir" works at once | | | |

## Without speaking

- [ ] In the Shortcuts app on the iPhone Simulator, "Ask OnAir" is listed and runs with typed text.
- [ ] In the Shortcuts app on the Mac, "Ask OnAir" is listed and runs with typed text.
- [ ] `scripts/check-appintents.sh` prints three `ok` lines.

## Release checks to run by hand

- [ ] On a Mac with Apple Intelligence, run `ONAIR_MODEL_EVAL=1 swift test --package-path MacHost --filter ModelEvalTests`. It checks the on-device model against the eval prompts and is skipped without the variable.
- [ ] Run `MacHost/run-host.sh`. It installs to /Applications/OnAir.app and kills the running app, so run it yourself.
- [ ] The Mac main window opens (launch OnAir from /Applications and confirm the window appears).
- [ ] iPhone Simulator Siri check (Task 12 Step 5): run the `OnAirPhone` scheme on an iPhone simulator paired with the running Mac app, open Shortcuts, find "Ask OnAir" and run it with `switch to Paper`. Expected: the app turns to Paper and the dialog says "Switched to Paper." Running it with `what's waiting` reads the waiting questions, or "Nothing is waiting."
