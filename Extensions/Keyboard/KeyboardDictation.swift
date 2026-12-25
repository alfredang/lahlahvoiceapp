import AVFoundation
import NovaVoiceBridge
import NovaVoiceCore
import UIKit

/// Dictation that stays in the keyboard: it records, recognises and edits here, so nobody has to
/// leave their chat. Speech recognition and Apple Intelligence run on this iPhone.
@MainActor
final class KeyboardDictation {
    enum Phase { case idle, starting, listening, working }

    private(set) var phase: Phase = .idle { didSet { onPhase?(phase) } }
    private(set) var level: Float = 0
    var onPhase: ((Phase) -> Void)?
    var onText: ((String) -> Void)?
    /// The microphone wouldn't start here. The keyboard can ask the app for it instead.
    var onRefused: (() -> Void)?
    var onProblem: ((String) -> Void)?

    /// Long enough for any message, short enough not to be forgotten.
    private static let longest: Duration = .seconds(300)

    private let microphone = WebMicrophone()
    private let speech = SpeechEngine()
    private var limit: Task<Void, Never>?
    private var cancelling: Task<Void, Never>?
    /// Goes up when a dictation ends, so late work from an earlier one is ignored.
    private var turn = 0
    private var startedAt = Date()
    private var speechReady = false
    private var stopRequested = false

    /// The app asks for the microphone, because a keyboard can't show that question.
    static var isMicrophoneAllowed: Bool { AVAudioApplication.shared.recordPermission == .granted }

    init() {
        microphone.onBuffer = { [weak self] buffer in
            guard let self else { return }
            speech.append(buffer)
            level = AudioCapture.level(of: buffer)
        }
        microphone.onInterrupted = { [weak self] in self?.stop() }
    }

    /// Gets ready while the keyboard is only being typed on. The microphone stays off.
    func prepare(in container: UIView) {
        guard Self.isMicrophoneAllowed else { return }
        microphone.prepare(in: container)
    }

    func start(in container: UIView) {
        guard phase == .idle else { return }
        turn += 1
        let mine = turn
        phase = .starting
        speechReady = false
        stopRequested = false
        let cancelling = cancelling

        Task {
            // The last dictation must be gone first, or its ending would clear this one's audio.
            await cancelling?.value
            guard mine == turn else { return }
            // Holds the first words until the recognisers are ready for them.
            speech.beginBuffering()
            startRecognising(mine)
            do {
                try await microphone.start(in: container)
            } catch {
                guard mine == turn else { return }
                reset()
                onRefused?()
                return
            }
            guard mine == turn else { return }
            startedAt = Date()
            phase = .listening
            limit = Task { [weak self] in
                try? await Task.sleep(for: Self.longest)
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    private func startRecognising(_ mine: Int) {
        Task {
            let store = NovaStore()
            do {
                try await speech.start(
                    locales: await SpeechEngine.locales(for: store.settings),
                    vocabulary: store.dictionary.map(\.term))
                guard mine == turn else { return }
                speechReady = true
                if stopRequested { await finish(mine) }
            } catch {
                guard mine == turn else { return }
                reset()
                onProblem?(error.localizedDescription)
            }
        }
    }

    /// Finishes and writes the text.
    func stop() {
        guard phase == .listening, !stopRequested else { return }
        stopRequested = true
        let mine = turn
        guard speechReady else { return }
        Task { await finish(mine) }
    }

    func cancel() {
        guard phase != .idle else { return }
        reset()
    }

    /// The keyboard is going away.
    func close() {
        cancel()
        microphone.close()
    }

    private func reset() {
        turn += 1
        limit?.cancel()
        microphone.stop()
        level = 0
        cancelling = Task { [speech] in await speech.cancel() }
        phase = .idle
    }

    private func finish(_ mine: Int) async {
        // The last syllable is still on its way when the finger lands.
        try? await Task.sleep(for: .milliseconds(200))
        guard mine == turn, phase == .listening else { return }
        limit?.cancel()
        microphone.stop()
        level = 0
        phase = .working
        let duration = Date().timeIntervalSince(startedAt)
        let transcript = await speech.finishTranscript()
        guard mine == turn else { return }

        var text = ""
        if !transcript.text.isEmpty {
            let store = NovaStore()
            let result = await DictationPipeline(order: [.appleIntelligence]).process(
                transcript: transcript, style: SessionBridge.shared.style,
                fallbackLocale: Locale(identifier: store.settings.localeIdentifier),
                dictionary: store.dictionary, snippets: store.snippets,
                useAppleIntelligence: store.settings.useAppleIntelligence)
            text = result.text
            if !text.isEmpty, store.settings.keepHistory {
                NovaStore.leaveForApp(
                    DictationRecord(
                        raw: transcript.text, final: text, durationSeconds: duration,
                        usedAppleIntelligence: result.usedAppleIntelligence))
            }
        }
        guard mine == turn else { return }
        turn += 1
        phase = .idle
        if text.isEmpty { onProblem?("Didn't catch that. Tap the mic and try again.") } else { onText?(text) }
    }
}
