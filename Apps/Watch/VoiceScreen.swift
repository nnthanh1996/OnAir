import AVFoundation
import Observation
import SwiftUI
import WatchClawKit

/// Records a short spoken request. watchOS has no speech recognition API, so the watch sends
/// the audio and the Mac transcribes it on-device.
@MainActor @Observable
final class VoiceRecorder {
    enum State: Equatable {
        case starting
        case recording
        /// Hit `maxDuration`: the recording is ready to send.
        case finished
        case denied
        case failed(String)
    }

    /// Longest recording; keeps the audio (~2 KB/s) well within one message.
    static let maxDuration: TimeInterval = 10

    private(set) var state: State = .starting
    /// Smoothed input level, 0…1, for the wave.
    private(set) var level = 0.0
    private(set) var elapsed: TimeInterval = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var meter: Task<Void, Never>?
    @ObservationIgnored private let file = URL.temporaryDirectory.appending(path: "watchclaw-request.m4a")

    func start() async {
        guard await AVAudioApplication.requestRecordPermission() else { return state = .denied }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            // Small AAC: plenty for speech recognition, ~20 KB for 10 seconds.
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 16_000,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ])
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: Self.maxDuration) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            state = .recording
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                    self?.sample()
                }
            }
        } catch {
            state = .failed("Couldn't start the microphone")
        }
    }

    private func sample() {
        guard let recorder else { return }
        guard recorder.isRecording else {
            if state == .recording { state = .finished }
            return
        }
        recorder.updateMeters()
        // dBFS (-160…0) → 0…1 over the range where speech happens (-50…0 dB).
        let power = Double(recorder.averagePower(forChannel: 0))
        let target = min(1, max(0, (power + 50) / 50))
        level = level * 0.6 + target * 0.4
        elapsed = recorder.currentTime > 0 ? recorder.currentTime : elapsed
    }

    /// Stops and returns the recording, if there is one worth sending.
    func finish() -> Data? {
        let recorded = elapsed
        stopRecording()
        guard recorded >= 0.5, let data = try? Data(contentsOf: file), data.count > 1_000 else { return nil }
        try? FileManager.default.removeItem(at: file)
        return data
    }

    func cancel() {
        stopRecording()
        try? FileManager.default.removeItem(at: file)
    }

    private func stopRecording() {
        meter?.cancel()
        meter = nil
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// "Ask your Mac": records while a wave follows your voice; Send (or 10 s) sends it.
struct VoiceScreen: View {
    let model: WatchModel
    let close: () -> Void

    @State private var recorder = VoiceRecorder()
    @State private var hint: String?
    @Environment(\.watchTheme) private var theme

    var body: some View {
        let glow = theme.glow(.idle)
        VStack(spacing: 6) {
            HStack {
                Button {
                    recorder.cancel()
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                        .glassEffect(.clear.tint(.white.opacity(0.12)), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
                Spacer()
                Text(timeText).font(.system(size: 11, weight: .semibold).monospacedDigit()).opacity(0.7)
            }
            .padding(.horizontal, 14)

            Spacer(minLength: 0)
            VoiceWave(level: recorder.state == .recording ? recorder.level : 0, color: .white)
                .frame(height: 60)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(hint ?? subtitle)
                .font(.system(size: 11))
                .opacity(0.6)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 16)
            Spacer(minLength: 0)

            Button { send() } label: {
                Label("Send", systemImage: "arrow.up").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.glassProminent)
            .tint(glow)
            .fixedSize()
            .disabled(recorder.state != .recording && recorder.state != .finished)
        }
        .foregroundStyle(.white)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Backdrop(glow: glow))
        .task { await recorder.start() }
        .onChange(of: recorder.state) { _, state in
            if state == .finished { send() } // reached the time limit
        }
    }

    private var title: String {
        switch recorder.state {
        case .starting: "Getting ready…"
        case .recording, .finished: "Listening…"
        case .denied: "Microphone off"
        case .failed: "Can't record"
        }
    }

    private var subtitle: String {
        switch recorder.state {
        case .denied: "Allow the microphone for watchClaw in the Watch app's settings"
        case .failed(let reason): reason
        default: "Tell your Mac what to do"
        }
    }

    private var timeText: String {
        let seconds = Int(recorder.elapsed)
        return "0:\(String(format: "%02d", seconds)) / 0:\(Int(VoiceRecorder.maxDuration))"
    }

    private func send() {
        guard let audio = recorder.finish() else {
            hint = "Didn't hear anything. Tap ✕ and try again."
            WKInterfaceDevice.current().play(.failure)
            return
        }
        WKInterfaceDevice.current().play(.start)
        Task { await model.ask(audio: audio) }
        close()
    }
}

/// Three layered sine waves whose height follows the voice level.
struct VoiceWave: View {
    let level: Double
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let layers: [(frequency: Double, speed: Double, amplitude: Double, opacity: Double)] = [
                    (1.6, 2.4, 1.0, 1.0), (2.3, -1.7, 0.7, 0.55), (1.1, 1.2, 0.5, 0.3),
                ]
                let quiet = 0.06 // a gentle ripple even when silent
                for layer in layers {
                    var path = Path()
                    let height = size.height / 2 * (quiet + level * (1 - quiet)) * layer.amplitude
                    for step in 0...80 {
                        let progress: Double = Double(step) / 80
                        let x: Double = size.width * progress
                        // Taper to the edges so the wave floats in the middle.
                        let envelope: Double = sin(progress * Double.pi)
                        let phase: Double = progress * Double.pi * 2 * layer.frequency + t * layer.speed
                        let y: Double = size.height / 2 + sin(phase) * height * envelope
                        let point = CGPoint(x: x, y: y)
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.stroke(path, with: .color(color.opacity(layer.opacity)),
                                   style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .animation(.easeOut(duration: 0.1), value: level)
    }
}
