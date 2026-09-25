import SwiftUI

/// "Ask your Mac" control. Tapping it opens watchOS text input (dictation first, plus
/// scribble and keyboard); the text goes to the Mac, whose on-device model proposes a plan
/// that comes back as a prompt to approve.
///
/// Self-contained so the screen that hosts it decides where it sits.
struct AskButton: View {
    let model: WatchModel
    var title = "Ask your Mac…"
    @State private var request = ""

    var body: some View {
        TextField(title, text: $request)
            .onSubmit {
                let text = request
                request = ""
                Task { await model.ask(text) }
            }
            .disabled(model.thinking)
    }
}
