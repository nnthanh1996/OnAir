import Foundation
import Speech

/// Turns a watch's recorded request into text on this Mac. watchOS has no speech recognition
/// API, so the watch sends audio and the Mac transcribes it, on-device when the Mac supports it,
/// so the recording doesn't leave the Mac.
public enum VoiceTranscription {
    public enum Failure: LocalizedError {
        case notAllowed
        case unavailable
        case nothingHeard

        public var errorDescription: String? {
            switch self {
            case .notAllowed: "Allow Speech Recognition for watchClaw Host in System Settings › Privacy & Security"
            case .unavailable: "Speech recognition isn't available on this Mac right now"
            case .nothingHeard: "Didn't catch that. Try again a little closer to the watch."
            }
        }
    }

    public static func transcribe(_ audio: Data) async throws -> String {
        guard await authorized() else { throw Failure.notAllowed }
        guard let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable
        else { throw Failure.unavailable }

        let file = URL.temporaryDirectory.appending(path: "watchclaw-\(UUID().uuidString).m4a")
        try audio.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true

        let text: String = try await withCheckedThrowingContinuation { continuation in
            var finished = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !finished else { return }
                if let result, result.isFinal {
                    finished = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                } else if let error {
                    finished = true
                    continuation.resume(throwing: error)
                }
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.nothingHeard }
        return trimmed
    }

    private static func authorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }
}
