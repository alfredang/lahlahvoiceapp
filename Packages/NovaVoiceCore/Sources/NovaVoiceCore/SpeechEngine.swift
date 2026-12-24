@preconcurrency import AVFoundation
import Foundation
import Speech

public enum SpeechEngineError: LocalizedError {
    case unsupportedLocale(String)
    case noAudioFormat

    public var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let identifier):
            "On-device speech recognition isn't available for \(identifier)."
        case .noAudioFormat:
            "The speech recogniser couldn't find a compatible audio format."
        }
    }
}

/// What was said, and the language it was heard in.
public struct Transcript: Sendable {
    public let text: String
    /// The language whose recogniser won. Nil only when nothing was started.
    public let locale: Locale?
}

/// On-device speech recognition with Apple's SpeechAnalyzer. Audio never leaves the device.
///
/// Uses `SpeechTranscriber` where the language supports it, and `DictationTranscriber`, which covers
/// more languages, for the rest.
///
/// **Detecting the language.** Apple's recognisers work in one language each and can't identify
/// the language being spoken. So, like Wispr Flow's language list, the speaker chooses up to three
/// languages, one recogniser per language hears the same audio, and the transcript the recognisers
/// are most confident in wins. An English recogniser hearing Mandarin still writes English words,
/// but it is far less sure of them than the Mandarin recogniser is of its own.
public final class SpeechEngine: @unchecked Sendable {
    public enum Module { case transcriber(SpeechTranscriber), dictation(DictationTranscriber) }

    /// More recognisers would cost battery and memory for little gain.
    public static let maximumLanguages = 3

    /// One recogniser for one language, fed the same audio as the others.
    private final class Lane: @unchecked Sendable {
        let locale: Locale
        let analyzer: SpeechAnalyzer
        let format: AVAudioFormat
        let continuation: AsyncStream<AnalyzerInput>.Continuation
        let stream: AsyncStream<AnalyzerInput>
        var resultsTask: Task<Void, Never>?
        // Touched only on the audio thread's serial tap (or the file reader).
        var converter: AVAudioConverter?
        var converterInputFormat: AVAudioFormat?
        // Guarded by the engine's lock.
        var finalized = ""
        var volatile = ""
        var finalScore = Confidence()
        var volatileScore = Confidence()

        init(locale: Locale, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
            self.locale = locale
            self.analyzer = analyzer
            self.format = format
            (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        }

        var text: String { finalized + volatile }
        var score: Confidence { finalScore + volatileScore }
    }

    /// Average word confidence of a transcript.
    struct Confidence: Sendable {
        var total = 0.0
        var words = 0

        static func + (a: Confidence, b: Confidence) -> Confidence {
            Confidence(total: a.total + b.total, words: a.words + b.words)
        }

        /// Nil when nothing was heard, so an empty transcript can't win.
        var mean: Double? { words == 0 ? nil : total / Double(words) }
    }

    private let lock = NSLock()
    private var lanes: [Lane] = []
    /// Audio that arrives while the recogniser is still starting, so the first word isn't lost.
    private var earlyBuffers: [AVAudioPCMBuffer] = []
    private var isBufferingEarly = false

    /// Called with the running transcript, including words still being refined. With several
    /// languages, it's the transcript of whichever is ahead so far.
    public var onPartial: (@Sendable (String) -> Void)?

    public init() {}

    // MARK: - Languages

    public static func supportedLocales() async -> [Locale] {
        let transcriber = await SpeechTranscriber.supportedLocales
        let dictation = await DictationTranscriber.supportedLocales
        var seen = Set<String>()
        return (transcriber + dictation)
            .filter { seen.insert($0.identifier(.bcp47)).inserted }
            .sorted {
                displayName(for: $0).localizedCaseInsensitiveCompare(displayName(for: $1))
                    == .orderedAscending
            }
    }

    public static func displayName(for locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Picks the closest supported locale for what the user asked for.
    public static func bestLocale(for requested: Locale) async -> Locale? {
        let supported = await supportedLocales()
        let wanted = requested.identifier(.bcp47)
        if let exact = supported.first(where: { $0.identifier(.bcp47) == wanted }) { return exact }
        let language = requested.language.languageCode
        // Same language and script first, so zh-Hant-SG doesn't become Simplified Chinese.
        if let script = requested.language.script,
            let match = supported.first(where: {
                $0.language.languageCode == language && $0.language.script == script
            })
        {
            return match
        }
        return supported.first { $0.language.languageCode == language }
    }

    /// The languages to listen for: the main language first, then the others, each matched to
    /// one the recogniser supports. Duplicates and unsupported languages are dropped.
    public static func locales(for settings: NovaSettings) async -> [Locale] {
        var result: [Locale] = []
        var seen = Set<String>()
        for identifier in [settings.localeIdentifier] + settings.extraLocaleIdentifiers {
            let requested = Locale(identifier: identifier)
            guard let locale = await bestLocale(for: requested),
                seen.insert(locale.identifier(.bcp47)).inserted
            else { continue }
            result.append(locale)
            if result.count == maximumLanguages { break }
        }
        if result.isEmpty { result = [Locale(identifier: settings.localeIdentifier)] }
        return result
    }

    private static func makeModule(for locale: Locale) async throws -> (any SpeechModule, Module) {
        let wanted = locale.identifier(.bcp47)
        let transcribable = await SpeechTranscriber.supportedLocales
        if let match = transcribable.first(where: { $0.identifier(.bcp47) == wanted }) {
            let module = SpeechTranscriber(
                locale: match, transcriptionOptions: [], reportingOptions: [.volatileResults],
                attributeOptions: [.transcriptionConfidence])
            return (module, .transcriber(module))
        }
        let dictatable = await DictationTranscriber.supportedLocales
        if let match = dictatable.first(where: { $0.identifier(.bcp47) == wanted }) {
            let preset = DictationTranscriber.Preset.progressiveShortDictation
            let module = DictationTranscriber(
                locale: match, contentHints: preset.contentHints,
                transcriptionOptions: preset.transcriptionOptions,
                reportingOptions: preset.reportingOptions,
                attributeOptions: preset.attributeOptions.union([.transcriptionConfidence]))
            return (module, .dictation(module))
        }
        throw SpeechEngineError.unsupportedLocale(locale.identifier)
    }

    // MARK: - Language pack

    /// Whether the recognition model for this language is already on the device.
    public static func isInstalled(_ locale: Locale) async -> Bool {
        guard let (module, _) = try? await makeModule(for: locale) else { return false }
        return await AssetInventory.status(forModules: [module]) == .installed
    }

    /// Downloads the on-device model for this language if needed. Safe to call repeatedly.
    public static func ensureInstalled(
        _ locale: Locale, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let (module, _) = try await makeModule(for: locale)
        guard
            let request = try await AssetInventory.assetInstallationRequest(supporting: [module])
        else {
            progress?(1)
            return
        }
        let observer: Task<Void, Never>? = progress.map { report in
            Task {
                while !Task.isCancelled {
                    report(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        defer { observer?.cancel() }
        try await request.downloadAndInstall()
        progress?(1)
    }

    /// Downloads every language in the list, one after another. Progress covers them all.
    public static func ensureInstalled(
        _ locales: [Locale], progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let count = Double(max(locales.count, 1))
        for (index, locale) in locales.enumerated() {
            try await ensureInstalled(locale) { fraction in
                progress?((Double(index) + fraction) / count)
            }
        }
    }

    // MARK: - Session

    /// Call just before the microphone starts forwarding. Audio is held until `start` is ready.
    public func beginBuffering() {
        lock.withLock {
            earlyBuffers = []
            isBufferingEarly = true
        }
    }

    /// Starts a recognition session in one language. Feed audio with `append`, then call `finish`.
    public func start(locale: Locale, vocabulary: [String] = []) async throws {
        try await start(locales: [locale], vocabulary: vocabulary)
    }

    /// Starts a session that listens in each language at once and keeps the one heard best.
    ///
    /// The first language is the main one: it's downloaded now if it has to be, and a failure to
    /// start it is an error. The others join only if they're already on the device, and are
    /// downloaded in the background for next time otherwise.
    public func start(locales requested: [Locale], vocabulary: [String] = []) async throws {
        await cancelCurrentAnalyzers()
        guard let main = requested.first else { throw SpeechEngineError.unsupportedLocale("") }
        let others = Array(requested.dropFirst().prefix(Self.maximumLanguages - 1))

        try await Self.ensureInstalled(main)
        var ready = [main]
        for locale in others {
            if await Self.isInstalled(locale) {
                ready.append(locale)
            } else {
                Task.detached(priority: .utility) { try? await Self.ensureInstalled(locale) }
            }
        }

        // Start the recognisers together, so a second language doesn't double the wait.
        let started = try await withThrowingTaskGroup(of: (Int, Lane?).self) { group in
            for (index, locale) in ready.enumerated() {
                group.addTask {
                    do {
                        return (index, try await self.makeLane(for: locale, vocabulary: vocabulary))
                    } catch {
                        // Only the main language is required.
                        if index == 0 { throw error }
                        return (index, nil)
                    }
                }
            }
            var lanes: [(Int, Lane)] = []
            for try await (index, lane) in group {
                if let lane { lanes.append((index, lane)) }
            }
            return lanes.sorted { $0.0 < $1.0 }.map(\.1)
        }

        lock.withLock { lanes = started }

        // The recognisers are live. Send what was said while they were starting, in order.
        let early: [AVAudioPCMBuffer] = lock.withLock {
            let buffers = earlyBuffers
            earlyBuffers = []
            isBufferingEarly = false
            return buffers
        }
        for buffer in early { append(buffer) }
    }

    private func makeLane(for locale: Locale, vocabulary: [String]) async throws -> Lane {
        let (module, kind) = try await Self.makeModule(for: locale)
        guard
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        else { throw SpeechEngineError.noAudioFormat }

        let lane = Lane(locale: locale, analyzer: SpeechAnalyzer(modules: [module]), format: format)
        lane.resultsTask = Task { [weak self, weak lane] in
            switch kind {
            case .transcriber(let transcriber):
                do {
                    for try await result in transcriber.results {
                        guard let lane else { return }
                        self?.receive(result.text, isFinal: result.isFinal, in: lane)
                    }
                } catch {}
            case .dictation(let dictation):
                do {
                    for try await result in dictation.results {
                        guard let lane else { return }
                        self?.receive(result.text, isFinal: result.isFinal, in: lane)
                    }
                } catch {}
            }
        }

        do {
            try await lane.analyzer.prepareToAnalyze(in: format)
            if !vocabulary.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = Array(vocabulary.prefix(100))
                try? await lane.analyzer.setContext(context)
            }
            try await lane.analyzer.start(inputSequence: lane.stream)
        } catch {
            lane.continuation.finish()
            await lane.analyzer.cancelAndFinishNow()
            lane.resultsTask?.cancel()
            throw error
        }
        return lane
    }

    private func receive(_ text: AttributedString, isFinal: Bool, in lane: Lane) {
        let words = String(text.characters)
        let score = Self.confidence(of: text)
        let transcript: String = lock.withLock {
            if isFinal {
                lane.finalized += words
                lane.finalScore = lane.finalScore + score
                lane.volatile = ""
                lane.volatileScore = Confidence()
            } else {
                lane.volatile = words
                lane.volatileScore = score
            }
            return Self.leader(of: lanes)?.text ?? lane.text
        }
        onPartial?(transcript)
    }

    /// The mean confidence the recogniser reported for each word (or character, in Chinese).
    static func confidence(of text: AttributedString) -> Confidence {
        var score = Confidence()
        for run in text.runs {
            guard let value = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self]
            else { continue }
            let spoken = text[run.range].characters.contains { $0.isLetter || $0.isNumber }
            guard spoken else { continue }
            score.total += value
            score.words += 1
        }
        return score
    }

    /// The language heard best. The main language wins a tie, and anything heard beats nothing.
    private static func leader(of lanes: [Lane]) -> Lane? {
        bestIndex(lanes.map { ($0.locale, $0.text, $0.score) }).map { lanes[$0] }
    }

    /// Picks the transcript to keep, from candidates in order of preference (main language first).
    ///
    /// 1. Something heard beats nothing.
    /// 2. A recogniser for a language written in Chinese characters or kana that wrote mostly
    ///    Latin letters really heard another language ("Yes" heard by Mandarin), so it yields to
    ///    one whose writing fits its language.
    /// 3. Otherwise the most confident wins, by a clear margin over the one before it.
    static func bestIndex(_ candidates: [(locale: Locale, text: String, score: Confidence)]) -> Int? {
        guard !candidates.isEmpty else { return nil }
        let heard = candidates.indices.filter {
            !candidates[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !heard.isEmpty else { return 0 }
        let fitting = heard.filter { writingFits(candidates[$0].text, candidates[$0].locale) }
        let pool = fitting.isEmpty ? heard : fitting
        var best = pool[0]
        for index in pool.dropFirst() where pick(candidates[index].score, over: candidates[best].score) {
            best = index
        }
        return best
    }

    /// Whether a transcript is written the way its language is. Only checked for languages
    /// written in Chinese characters or kana, where the difference from English is plain.
    static func writingFits(_ text: String, _ locale: Locale) -> Bool {
        let code = locale.language.languageCode?.identifier ?? ""
        guard ["zh", "yue", "ja"].contains(code) else { return true }
        let native = text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                0x20000...0x3134F:
                true
            default:
                false
            }
        }.count
        // Each Chinese character is a word, so compare against Latin words, not letters.
        let latinWords = text.split { !$0.isASCII || !$0.isLetter }.count
        return native >= latinWords
    }

    /// Whether a challenger's confidence beats the current leader's by a clear margin.
    static func pick(_ challenger: Confidence, over leader: Confidence) -> Bool {
        guard let challenge = challenger.mean else { return false }
        guard let lead = leader.mean else { return true }
        return challenge > lead + 0.02
    }

    /// Converts a microphone buffer to the format each recogniser wants and queues it.
    /// Safe to call from the real-time audio thread's serial tap.
    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if isBufferingEarly {
            // Tap buffers are reused by the engine, so keep a copy. Capped at about a minute.
            if earlyBuffers.count < 1500, let copy = Self.copy(buffer) { earlyBuffers.append(copy) }
            lock.unlock()
            return
        }
        let current = lanes
        lock.unlock()

        for lane in current {
            guard let converted = convert(buffer, for: lane) else { continue }
            lane.continuation.yield(AnalyzerInput(buffer: converted))
        }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard
            let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
            let source = buffer.floatChannelData, let target = copy.floatChannelData
        else { return nil }
        copy.frameLength = buffer.frameLength
        let samples = Int(buffer.frameLength) * MemoryLayout<Float>.size
        for channel in 0..<Int(buffer.format.channelCount) {
            memcpy(target[channel], source[channel], samples)
        }
        return copy
    }

    private func convert(_ buffer: AVAudioPCMBuffer, for lane: Lane) -> AVAudioPCMBuffer? {
        let format = lane.format
        if buffer.format == format { return buffer }
        if lane.converterInputFormat != buffer.format || lane.converter == nil {
            lane.converter = AVAudioConverter(from: buffer.format, to: format)
            // Don't prime with silence: the first syllable matters when dictation starts mid-breath.
            lane.converter?.primeMethod = .none
            lane.converterInputFormat = buffer.format
        }
        guard let converter = lane.converter else { return nil }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }

    /// Ends the session and returns the final transcript.
    @discardableResult
    public func finish() async -> String {
        await finishTranscript().text
    }

    /// Ends the session and returns the transcript in the language that was heard best.
    public func finishTranscript() async -> Transcript {
        let current = lock.withLock { lanes }
        await withTaskGroup(of: Void.self) { group in
            for lane in current {
                group.addTask {
                    lane.continuation.finish()
                    try? await lane.analyzer.finalizeAndFinishThroughEndOfInput()
                    await lane.resultsTask?.value
                }
            }
        }
        return lock.withLock {
            let winner = Self.leader(of: lanes)
            #if DEBUG
            if lanes.count > 1 {
                for lane in lanes {
                    let mean = lane.score.mean.map { String(format: "%.3f", $0) } ?? "-"
                    print("Heard as \(lane.locale.identifier): \(mean) over \(lane.score.words): \(lane.text)")
                }
            }
            #endif
            let text = (winner?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let transcript = Transcript(text: text, locale: winner?.locale)
            lanes = []
            return transcript
        }
    }

    /// Throws away the current session without producing a transcript.
    public func cancel() async {
        lock.withLock {
            earlyBuffers = []
            isBufferingEarly = false
        }
        await cancelCurrentAnalyzers()
    }

    private func cancelCurrentAnalyzers() async {
        let current = lock.withLock {
            let current = lanes
            lanes = []
            return current
        }
        for lane in current {
            lane.continuation.finish()
            await lane.analyzer.cancelAndFinishNow()
            lane.resultsTask?.cancel()
        }
    }

    // MARK: - Files

    /// Transcribes an audio file through the same path as the microphone. Used for testing.
    public func transcribe(file url: URL, locale: Locale, vocabulary: [String] = []) async throws -> String {
        try await transcribe(file: url, locales: [locale], vocabulary: vocabulary).text
    }

    /// Transcribes an audio file, listening for each language like the microphone does.
    public func transcribe(
        file url: URL, locales: [Locale], vocabulary: [String] = []
    ) async throws -> Transcript {
        try await start(locales: locales, vocabulary: vocabulary)
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { break }
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            append(buffer)
        }
        return await finishTranscript()
    }
}
