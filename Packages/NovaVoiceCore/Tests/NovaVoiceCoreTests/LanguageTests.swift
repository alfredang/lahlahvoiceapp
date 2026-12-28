import Foundation
import Testing

@testable import NovaVoiceCore

/// Listening in several languages, and keeping Chinese dictation intact through the pipeline.
@Suite struct LanguageTests {
    let cleaner = TranscriptCleaner()
    let mandarin = Locale(identifier: "zh_CN")
    let english = Locale(identifier: "en_SG")

    // MARK: - Picking the language

    typealias Score = SpeechEngine.Confidence

    @Test func confidentLanguageWins() {
        let index = SpeechEngine.bestIndex([
            (english, "Wo Xiang chi shui Jong wen.", Score(total: 0.177 * 17, words: 17)),
            (mandarin, "我想去学中文。", Score(total: 0.899 * 5, words: 5)),
        ])
        #expect(index == 1)
    }

    @Test func mainLanguageWinsATie() {
        let index = SpeechEngine.bestIndex([
            (english, "Can you send me the report?", Score(total: 0.88, words: 1)),
            (mandarin, "你能把报告发给我吗", Score(total: 0.89, words: 1)),
        ])
        #expect(index == 0)
    }

    @Test func chineseRecogniserWritingEnglishYields() {
        // A short English "Yes" scored higher in Mandarin, which also wrote "Yes".
        let index = SpeechEngine.bestIndex([
            (english, "Yes.", Score(total: 0.719, words: 1)),
            (mandarin, "Yes", Score(total: 0.890, words: 1)),
        ])
        #expect(index == 0)
    }

    @Test func englishWordsInsideMandarinStillFit() {
        #expect(SpeechEngine.writingFits("我今天要 send 一个 email 给 John。", mandarin))
        #expect(!SpeechEngine.writingFits("Yes", mandarin))
        #expect(SpeechEngine.writingFits("Wo Xiang", english))
    }

    @Test func somethingHeardBeatsNothing() {
        let index = SpeechEngine.bestIndex([
            (english, " ", Score()),
            (mandarin, "请帮我把报告发给老板。", Score(total: 0.9 * 12, words: 12)),
        ])
        #expect(index == 1)
    }

    @Test @MainActor func historyFromTheKeyboardIsCollectedOnce() {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = NovaStore(directory: folder)
        let inbox = folder.appending(path: "Inbox")
        NovaStore.leaveForApp(DictationRecord(raw: "你好", final: "你好。", durationSeconds: 1, usedAppleIntelligence: true), in: inbox)
        store.collectFromKeyboard(in: inbox)
        store.collectFromKeyboard(in: inbox)
        #expect(store.history.map(\.final) == ["你好。"])
    }

    // MARK: - Nothing said

    @Test(arguments: ["。", ".", " 。 ", "，", "…", "。。", ""])
    func pausesAloneAreNotSpeech(_ text: String) {
        let transcript = Transcript(text: text, locale: mandarin)
        #expect(transcript.text.isEmpty)
        #expect(transcript.parts.isEmpty)
        #expect(Transcript(parts: [.init(text: text, locale: mandarin)]).text.isEmpty)
    }

    @Test(arguments: ["好。", "OK", "5", "?", "！", "👍"])
    func shortDictationsStay(_ text: String) {
        #expect(Transcript(text: text, locale: mandarin).text == text)
    }

    @Test func aPauseBetweenLanguagesIsDropped() {
        let transcript = Transcript(parts: [
            .init(text: "好的。", locale: mandarin), .init(text: ".", locale: english),
            .init(text: "谢谢。", locale: mandarin),
        ])
        #expect(transcript.text == "好的。 谢谢。")
        #expect(transcript.parts.map(\.text) == ["好的。", "谢谢。"])
    }

    @Test(arguments: ["。", "嗯。", "呃，嗯。"])
    func hesitationAloneWritesNothing(_ raw: String) async {
        let result = await DictationPipeline().process(
            raw: raw, style: .casual, locale: mandarin, dictionary: [], snippets: [],
            useAppleIntelligence: false)
        #expect(result.text.isEmpty)
    }

    @Test func aSpokenQuestionMarkStays() async {
        let result = await DictationPipeline().process(
            raw: "Question mark", style: .casual, locale: english, dictionary: [], snippets: [],
            useAppleIntelligence: false)
        #expect(result.text == "?")
    }

    @Test func partsJoinWithoutAGapAfterChinesePunctuation() {
        #expect(DictationPipeline.joined(["好的。", "Can you come?", "谢谢。"]) == "好的。Can you come? 谢谢。")
    }

    @Test func languageWithoutConfidenceWinsOnlyOverGuesses() {
        let malay = Locale(identifier: "ms_MY")
        // Malay comes from the older recogniser, which gives no confidence.
        let spokenMalay = SpeechEngine.bestIndex([
            (english, "Say ya nuck pergi kay pay jabat.", Score(total: 0.2 * 7, words: 7)),
            (malay, "Saya hendak pergi ke pejabat sekarang.", Score()),
        ])
        #expect(spokenMalay == 1)
        let spokenEnglish = SpeechEngine.bestIndex([
            (english, "I will go to the office now.", Score(total: 0.93 * 7, words: 7)),
            (malay, "Ai wil go tu di ofis nau.", Score()),
        ])
        #expect(spokenEnglish == 0)
    }

    // MARK: - Changing language between sentences

    /// Words spread evenly over a sentence, all heard with the same confidence.
    private func sentence(_ words: [String], _ start: Double, _ end: Double, _ sure: Double) -> SpeechEngine.Heard {
        let step = (end - start) / Double(words.count)
        return SpeechEngine.Heard(
            start: start, end: end,
            words: words.enumerated().map { index, word in
                SpeechEngine.Word(
                    text: word, start: start + Double(index) * step,
                    end: start + Double(index + 1) * step, score: Score(total: sure, words: 1))
            })
    }

    private func candidate(_ locale: Locale, _ results: [SpeechEngine.Heard]) -> SpeechEngine.Candidate {
        let words = results.flatMap(\.words)
        return SpeechEngine.Candidate(
            locale: locale, text: words.map(\.text).joined(),
            score: words.reduce(Score()) { $0 + $1.score }, results: results)
    }

    @Test func eachSentenceKeepsItsLanguage() {
        let parts = SpeechEngine.parts(of: [
            candidate(english, [
                sentence(["Thanks ", "for ", "coming."], 0, 2, 0.95),
                sentence([" Well ", "me ", "sian."], 2.5, 5, 0.2),
            ]),
            candidate(mandarin, [
                sentence(["Thanks ", "foll ", "coming."], 0, 2, 0.75),
                sentence(["我们", "先", "讨论。"], 2.5, 5, 0.98),
            ]),
        ])
        #expect(parts.map(\.text) == ["Thanks for coming.", "我们先讨论。"])
        #expect(parts.map(\.locale) == [english, mandarin])
    }

    @Test func englishWordsStayInsideAMandarinSentence() {
        let parts = SpeechEngine.parts(of: [
            candidate(english, [sentence(["Wo ", "yao ", "meeting."], 0, 3, 0.2)]),
            candidate(mandarin, [sentence(["我", "要去 ", "meeting。"], 0, 3, 0.97)]),
        ])
        #expect(parts.map(\.text) == ["我要去 meeting。"])
    }

    // MARK: - Default languages

    @Test func suggestsDeviceLanguagesAndMandarinInSingapore() {
        #expect(
            NovaSettings.suggestedExtraLanguages(
                besides: "en_SG", preferred: ["en-SG"], region: "SG") == ["zh-CN"])
        #expect(
            NovaSettings.suggestedExtraLanguages(
                besides: "en_US", preferred: ["en-US", "zh-Hans-US"], region: "US") == ["zh-Hans-US"])
        #expect(
            NovaSettings.suggestedExtraLanguages(
                besides: "en_US", preferred: ["en-US"], region: "US").isEmpty)
        #expect(
            NovaSettings.suggestedExtraLanguages(
                besides: "zh_CN", preferred: ["zh-Hans-SG", "en-SG"], region: "SG") == ["en-SG"])
    }

    @Test func oldSettingsGetExtraLanguages() throws {
        let saved = #"{"localeIdentifier":"en_US"}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(NovaSettings.self, from: saved)
        #expect(settings.localeIdentifier == "en_US")
        #expect(settings.extraLocaleIdentifiers.count <= 2)
    }

    // MARK: - Chinese rules

    @Test(arguments: [
        ("嗯那个我们的会议改到星期三不对星期四。", "我们的会议改到星期四。"),
        ("我想买两杯咖啡不对三杯", "我想买三杯咖啡"),
        ("我们明天见，我是说后天见。", "我们后天见。"),
        ("请帮我把这个报告发给老板 ，谢谢。", "请帮我把这个报告发给老板，谢谢。"),
        ("我今天要 send 一个 email 给 John。", "我今天要 send 一个 email 给 John。"),
        // Real uses stay
        ("那个人很好。", "那个人很好。"),
        ("这样不对。", "这样不对。"),
        ("这个答案不对我们再想想", "这个答案不对我们再想想"),
    ])
    func chineseCleanup(input: String, expected: String) {
        #expect(cleaner.clean(input, locale: mandarin) == expected)
    }

    @Test func traditionalChineseCorrection() {
        #expect(
            cleaner.clean("我們的會議改到星期三不對星期四", locale: Locale(identifier: "zh_TW"))
                == "我們的會議改到星期四")
    }

    // MARK: - Faithfulness in Chinese

    @Test func chineseEditsAreKept() {
        let said = "那个我们的会议改到星期三不对星期四。"
        #expect(AppleIntelligenceEditor.isFaithful("我们的会议改到星期四。", to: said, style: .casual))
        #expect(
            AppleIntelligenceEditor.isFaithful(
                "请帮我把这个报告发给老板，谢谢。", to: "请帮我把这个报告发给老板 ，谢谢。", style: .casual))
    }

    @Test func translationsAreRejected() {
        #expect(
            !AppleIntelligenceEditor.isFaithful(
                "Please send this report to the boss, thank you.", to: "请帮我把这个报告发给老板，谢谢。",
                style: .casual))
        // The model copying an example instead of editing.
        #expect(
            !AppleIntelligenceEditor.isFaithful(
                "我们明天的会议改到四点。", to: "那个我们的会议改到星期三不对星期四。", style: .casual))
    }

    @Test func chineseCountsEachCharacter() {
        #expect(AppleIntelligenceEditor.contentWords("我今天要send") == ["我", "今", "天", "要", "send"])
        #expect(AppleIntelligenceEditor.contentWords("三杯") == ["3", "杯"])
    }

    @Test func borrowedEnglishWordsStay() {
        let said = "我明天要去 meeting，你可以帮我 book 一个 room 吗？"
        #expect(AppleIntelligenceEditor.borrowedWords(in: said, locale: mandarin) == ["meeting", "book", "room"])
        #expect(!AppleIntelligenceEditor.keepsBorrowedWords("我明天要去会议，你能帮我订一个房间吗？", from: said, locale: mandarin))
        #expect(AppleIntelligenceEditor.keepsBorrowedWords("我明天要去 meeting，你能帮我 book 一个 room 吗？", from: said, locale: mandarin))
        // Short messages gain nothing but punctuation.
        #expect(!AppleIntelligenceEditor.keepsBorrowedWords("你现在在哪里？", from: "你在哪里", locale: mandarin))
        #expect(AppleIntelligenceEditor.keepsBorrowedWords("你在哪里？", from: "你在哪里", locale: mandarin))
    }

    @Test func languageNames() {
        #expect(AppleIntelligenceEditor.languageName(english) == nil)
        #expect(AppleIntelligenceEditor.languageName(mandarin) == "Simplified Chinese")
        #expect(AppleIntelligenceEditor.languageName(Locale(identifier: "zh_TW")) == "Traditional Chinese")
        #expect(
            AppleIntelligenceEditor.languageName(Locale(identifier: "zh-HK"))
                == "Traditional Chinese (Cantonese)")
        #expect(AppleIntelligenceEditor.languageName(Locale(identifier: "ms_MY")) == "Malay")
    }
}
