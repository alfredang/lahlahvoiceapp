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
