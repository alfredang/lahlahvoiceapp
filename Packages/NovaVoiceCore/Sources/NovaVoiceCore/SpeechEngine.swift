@preconcurrency import AVFoundation
import Foundation
import NaturalLanguage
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
    /// A stretch of speech in one language.
    public struct Part: Sendable, Equatable {
        public let text: String
        public let locale: Locale
    }

    public let text: String
    /// The language most of it was heard in. Nil only when nothing was started.
    public let locale: Locale?
    /// One part per change of language, in order. Usually just one.
    public let parts: [Part]

    /// Speech in one language.
    public init(text: String, locale: Locale) {
        self.text = Self.isSilence(text) ? "" : text
        self.locale = locale
        parts = self.text.isEmpty ? [] : [Part(text: text, locale: locale)]
    }

    init(parts: [Part]) {
        locale = parts.max { $0.text.count < $1.text.count }?.locale
        self.parts = parts.filter { !Self.isSilence($0.text) }
        text = self.parts.map(\.text).joined(separator: " ")
    }

    /// A recogniser that heard only a pause can still write a lone "。". That isn't a dictation.
    /// "?" and "!" stay, because a speaker can dictate them on their own.
    static func isSilence(_ text: String) -> Bool {
        text.allSatisfy { $0.isWhitespace || "。．.，,、…·;；:：".contains($0) }
    }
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
/// but it is far less sure of them than the Mandarin recogniser is of its own. When the speaker
/// changes language between sentences, each sentence is taken from the recogniser that knows it.
///
/// **Two at a time.** An iPhone refuses a third recogniser ("Maximum number of recognizers
/// reached", measured on iOS 27.2.1). So the first two languages listen live, and any other hears
/// the recording right after the speaker stops, which takes a fraction of a second.
public final class SpeechEngine: @unchecked Sendable {
    public enum Module { case transcriber(SpeechTranscriber), dictation(DictationTranscriber) }

    /// More recognisers would cost battery and memory for little gain.
    public static let maximumLanguages = 3
    /// How many recognisers iOS lets run at the same time.
    static let maximumLive = 2

    /// One recogniser for one language, fed the same audio as the others.
    private final class Lane: @unchecked Sendable {
        let locale: Locale
        let analyzer: SpeechAnalyzer
        let format: AVAudioFormat
        let continuation: AsyncStream<AnalyzerInput>.Continuation
        let stream: AsyncStream<AnalyzerInput>
        var resultsTask: Task<Void, Never>?
        let converter: Converter
        // Guarded by the engine's lock.
        var results: [Heard] = []
        var finalized = ""
        var volatile = ""
        var finalScore = Confidence()
        var volatileScore = Confidence()

        init(locale: Locale, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
            self.locale = locale
            self.analyzer = analyzer
            self.format = format
            converter = Converter(to: format)
            (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        }

        var text: String { finalized + volatile }
        var score: Confidence { finalScore + volatileScore }
    }

    /// One finished result: a sentence or so, with each word's time and confidence.
    struct Heard: Sendable {
        var start: Double
        var end: Double
        var words: [Word]
    }

    struct Word: Sendable {
        var text: String
        var start: Double
        var end: Double
        var score: Confidence
    }

    /// What one language's recogniser heard.
    struct Candidate: Sendable {
        var locale: Locale
        var text: String
        var score: Confidence
        var results: [Heard] = []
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
    /// Languages that hear the recording after the speaker stops, and the recording itself
    /// (16 kHz mono, about 2 MB a minute, in memory only and dropped as soon as it's been heard).
    private var laterLocales: [Locale] = []
    private var recording: [AVAudioPCMBuffer] = []
    private var recorder: Converter?
    private var vocabulary: [String] = []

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
                attributeOptions: [.transcriptionConfidence, .audioTimeRange])
            return (module, .transcriber(module))
        }
        let dictatable = await DictationTranscriber.supportedLocales
        if let match = dictatable.first(where: { $0.identifier(.bcp47) == wanted }) {
            let preset = DictationTranscriber.Preset.progressiveShortDictation
            let module = DictationTranscriber(
                locale: match, contentHints: preset.contentHints,
                transcriptionOptions: preset.transcriptionOptions,
                reportingOptions: preset.reportingOptions,
                attributeOptions: preset.attributeOptions.union([
                    .transcriptionConfidence, .audioTimeRange,
                ]))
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
    /// start it is an error. The others join if they're on the device, and are downloaded in the
    /// background for next time otherwise.
    public func start(locales requested: [Locale], vocabulary: [String] = []) async throws {
        await cancelCurrentAnalyzers()
        guard let main = requested.first else { throw SpeechEngineError.unsupportedLocale("") }
        let others = Array(requested.dropFirst().prefix(Self.maximumLanguages - 1))

        try await Self.ensureInstalled(main)
        var ready: [Locale] = []
        for locale in others {
            if await Self.isInstalled(locale) {
                ready.append(locale)
            } else {
                Task.detached(priority: .utility) { try? await Self.ensureInstalled(locale) }
            }
        }

        var started = [try await makeLaneRetrying(for: main, vocabulary: vocabulary)]
        var later: [Locale] = []
        for locale in ready {
            if started.count < Self.maximumLive,
                let lane = try? await makeLane(for: locale, vocabulary: vocabulary)
            {
                started.append(lane)
            } else {
                // Refused, or no room: it hears the recording afterwards instead.
                later.append(locale)
            }
        }

        lock.withLock {
            lanes = started
            laterLocales = later
            self.vocabulary = vocabulary
            recording = []
            recorder = later.isEmpty ? nil : Self.recordingFormat.map(Converter.init(to:))
        }

        // The recognisers are live. Send what was said while they were starting, in order.
        let early: [AVAudioPCMBuffer] = lock.withLock {
            let buffers = earlyBuffers
            earlyBuffers = []
            isBufferingEarly = false
            return buffers
        }
        for buffer in early { append(buffer) }
    }

    private static let recordingFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)

    /// iOS can take a moment to release the last dictation's recognisers.
    private func makeLaneRetrying(for locale: Locale, vocabulary: [String]) async throws -> Lane {
        for delay in [100, 300, 600] {
            if let lane = try? await makeLane(for: locale, vocabulary: vocabulary) { return lane }
            try await Task.sleep(for: .milliseconds(delay))
        }
        return try await makeLane(for: locale, vocabulary: vocabulary)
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
                        self?.receive(result.text, range: result.range, isFinal: result.isFinal, in: lane)
                    }
                } catch {}
            case .dictation(let dictation):
                do {
                    for try await result in dictation.results {
                        guard let lane else { return }
                        self?.receive(result.text, range: result.range, isFinal: result.isFinal, in: lane)
                    }
                } catch {}
            }
        }

        do {
            try await lane.analyzer.prepareToAnalyze(in: format)
            if !vocabulary.isEmpty {
                // Made no difference in tests with SpeechTranscriber; `MisheardWords` does the work.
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

    private func receive(
        _ text: AttributedString, range: CMTimeRange, isFinal: Bool, in lane: Lane
    ) {
        let words = String(text.characters)
        let score = Self.confidence(of: text)
        let heard = isFinal ? Self.heard(text, range: range) : nil
        let transcript: String = lock.withLock {
            if isFinal {
                lane.finalized += words
                if let heard { lane.results.append(heard) }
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

    /// A finished result word by word, each with when it was said.
    private static func heard(_ text: AttributedString, range: CMTimeRange) -> Heard {
        var last = range.start.seconds
        let words = text.runs.map { run in
            let part = AttributedString(text[run.range])
            let time = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]
            let start = time?.start.seconds ?? last
            last = time?.end.seconds ?? last
            return Word(
                text: String(part.characters), start: start, end: last, score: confidence(of: part))
        }
        return Heard(start: range.start.seconds, end: range.end.seconds, words: words)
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
        // Some languages (Malay, Croatian, Thai…) come from Apple's older recogniser, which gives
        // no confidence. One of those wins only when every other language is guessing, and what it
        // wrote really reads as its language.
        let scored = pool.filter { candidates[$0].score.mean != nil }
        let unscored = pool.filter { candidates[$0].score.mean == nil }
        if let surest = scored.compactMap({ candidates[$0].score.mean }).max(), !unscored.isEmpty {
            if surest < unsure,
                let native = unscored.first(where: { reads(candidates[$0].text, as: candidates[$0].locale) })
            {
                return native
            }
            return best(of: scored, in: candidates)
        }
        return best(of: pool, in: candidates)
    }

    /// Below this, a recogniser is guessing at another language. Measured on an iPhone: 0.15–0.25
    /// for English hearing Mandarin, and 0.9 or more for the right language.
    static let unsure = 0.5

    /// Whether text reads as this language, judged by the words themselves.
    static func reads(_ text: String, as locale: Locale) -> Bool {
        let recogniser = NLLanguageRecognizer()
        recogniser.processString(text)
        guard let code = locale.language.languageCode?.identifier else { return false }
        // Written so alike that the language recogniser mixes them up.
        let alike = [["ms", "id"], ["hr", "bs", "sr", "sl"], ["nb", "no", "nn", "da"]]
        let accepted = alike.first { $0.contains(code) } ?? [code]
        return recogniser.languageHypotheses(withMaximum: 3).keys.contains {
            accepted.contains(Locale(identifier: $0.rawValue).language.languageCode?.identifier ?? "")
        }
    }

    private static func best(
        of pool: [Int], in candidates: [(locale: Locale, text: String, score: Confidence)]
    ) -> Int {
        var best = pool[0]
        for index in pool.dropFirst() where pick(candidates[index].score, over: candidates[best].score) {
            best = index
        }
        return best
    }

    /// The transcript to keep.
    ///
    /// Most dictations are in one language, and that recogniser's text is kept as it is. When the
    /// speaker moved between Chinese or Japanese and another language, each stretch comes from the
    /// recogniser that knows it. A few English words inside a sentence ("帮我 book 一个 room")
    /// stay with the sentence.
    ///
    /// The Chinese recogniser writes English in Latin letters, so the change of script shows where
    /// the language changed. Pauses don't: recognisers disagree on word times by half a second.
    static func parts(of candidates: [Candidate]) -> [Transcript.Part] {
        guard let main = bestIndex(candidates.map { ($0.locale, $0.text, $0.score) }) else { return [] }
        let whole = [Transcript.Part(text: trimmed(candidates[main].text), locale: candidates[main].locale)]

        guard
            let native = candidates.first(where: { isWrittenInCharacters($0.locale) && $0.score.words > 0 }),
            let other = candidates.first(where: { !isWrittenInCharacters($0.locale) && $0.score.words > 0 })
        else { return whole }
        let otherWords = other.results.flatMap(\.words)

        // Each stretch in the language it was said in, with the words to keep.
        var stretches: [(locale: Locale, words: [Word])] = []
        for run in scriptRuns(native.results.flatMap(\.words)) {
            guard let start = run.words.first?.start, let end = run.words.last?.end, end > start else {
                return whole
            }
            var match = otherWords.filter {
                let middle = ($0.start + $0.end) / 2
                return middle > start - 0.3 && middle < end + 0.3
            }
            var words = run.words
            var locale = native.locale
            if run.isNative {
                // Characters written for English speech are guesses, and English was sure of itself.
                if mean(words) < 0.8, mean(match) >= 0.6 { (words, locale) = (match, other.locale) }
            } else {
                // Words at the edges may belong to the Chinese next to them.
                while let first = match.first, mean([first]) < 0.6 { match.removeFirst() }
                while let last = match.last, mean([last]) < 0.6 { match.removeLast() }
                if match.count >= 3, mean(match) >= 0.7 { (words, locale) = (match, other.locale) }
            }
            if stretches.last?.locale == locale {
                stretches[stretches.count - 1].words += words
            } else {
                stretches.append((locale, words))
            }
        }
        guard stretches.count > 1 else { return whole }
        return stretches.map { stretch in
            Transcript.Part(text: trimmed(stretch.words.map(\.text).joined()), locale: stretch.locale)
        }
    }

    /// Splits a Chinese or Japanese transcript where its script changes. One or two Latin words
    /// are part of the sentence around them.
    private static func scriptRuns(_ words: [Word]) -> [(isNative: Bool, words: [Word])] {
        var runs: [(isNative: Bool, words: [Word])] = []
        for word in words {
            let letters = word.text.unicodeScalars.filter { $0.properties.isAlphabetic }
            // Punctuation and digits stay with what came before.
            let isNative = letters.isEmpty ? runs.last?.isNative ?? true : letters.contains { !$0.isASCII }
            if runs.last?.isNative == isNative {
                runs[runs.count - 1].words.append(word)
            } else {
                runs.append((isNative, [word]))
            }
        }
        var merged: [(isNative: Bool, words: [Word])] = []
        for run in runs {
            let isNative = run.isNative || run.words.filter { $0.score.words > 0 }.count < 3
            if merged.last?.isNative == isNative {
                merged[merged.count - 1].words += run.words
            } else {
                merged.append((isNative, run.words))
            }
        }
        return merged
    }

    private static func mean(_ words: [Word]) -> Double {
        words.reduce(Confidence()) { $0 + $1.score }.mean ?? 0
    }

    private static func isWrittenInCharacters(_ locale: Locale) -> Bool {
        ["zh", "yue", "ja"].contains(locale.language.languageCode?.identifier ?? "")
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a transcript is written the way its language is. Only checked for languages
    /// written in Chinese characters or kana, where the difference from English is plain.
    static func writingFits(_ text: String, _ locale: Locale) -> Bool {
        guard isWrittenInCharacters(locale) else { return true }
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
        if let recorder, let kept = recorder.convert(buffer) { recording.append(kept) }
        lock.unlock()

        for lane in current {
            guard let converted = lane.converter.convert(buffer) else { continue }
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

    /// Converts audio to one format. Used from one thread at a time.
    private final class Converter {
        private let format: AVAudioFormat
        private var converter: AVAudioConverter?
        private var inputFormat: AVAudioFormat?

        init(to format: AVAudioFormat) { self.format = format }

        /// The result is always safe to keep: never the caller's own buffer.
        func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            if inputFormat != buffer.format || converter == nil {
                converter = AVAudioConverter(from: buffer.format, to: format)
                // Don't prime with silence: the first syllable matters when dictation starts mid-breath.
                converter?.primeMethod = .none
                inputFormat = buffer.format
            }
            guard let converter else { return nil }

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
    }

    /// Ends the session and returns the final transcript.
    @discardableResult
    public func finish() async -> String {
        await finishTranscript().text
    }

    /// Ends the session and returns what was said, in the language or languages it was said in.
    public func finishTranscript() async -> Transcript {
        let current = lock.withLock { lanes }
        await Self.close(current)

        let (later, audio, words) = lock.withLock { (laterLocales, recording, vocabulary) }
        var candidates = lock.withLock { current.map(Self.candidate(from:)) }
        lock.withLock {
            lanes = []
            laterLocales = []
            recording = []
            recorder = nil
        }
        for locale in later {
            if let heard = await hear(audio, in: locale, vocabulary: words) { candidates.append(heard) }
        }
        #if DEBUG
        if candidates.count > 1 {
            for heard in candidates {
                let mean = heard.score.mean.map { String(format: "%.3f", $0) } ?? "-"
                print("Heard as \(heard.locale.identifier): \(mean) over \(heard.score.words): \(heard.text)")
            }
        }
        #endif
        return Transcript(parts: Self.parts(of: candidates))
    }

    private static func close(_ lanes: [Lane]) async {
        await withTaskGroup(of: Void.self) { group in
            for lane in lanes {
                group.addTask {
                    lane.continuation.finish()
                    do {
                        try await lane.analyzer.finalizeAndFinishThroughEndOfInput()
                    } catch {
                        // Otherwise it keeps one of the two places, and the next dictation fails.
                        await lane.analyzer.cancelAndFinishNow()
                    }
                    await lane.resultsTask?.value
                }
            }
        }
    }

    private static func candidate(from lane: Lane) -> Candidate {
        Candidate(locale: lane.locale, text: lane.text, score: lane.score, results: lane.results)
    }

    /// Plays the recording to one more language's recogniser.
    private func hear(
        _ audio: [AVAudioPCMBuffer], in locale: Locale, vocabulary: [String]
    ) async -> Candidate? {
        guard !audio.isEmpty,
            let lane = try? await makeLaneRetrying(for: locale, vocabulary: vocabulary)
        else { return nil }
        for buffer in audio {
            guard let converted = lane.converter.convert(buffer) else { continue }
            lane.continuation.yield(AnalyzerInput(buffer: converted))
        }
        await Self.close([lane])
        return lock.withLock { Self.candidate(from: lane) }
    }

    /// Throws away the current session without producing a transcript.
    public func cancel() async {
        lock.withLock {
            earlyBuffers = []
            isBufferingEarly = false
            laterLocales = []
            recording = []
            recorder = nil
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
