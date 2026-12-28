import Foundation
import Testing

@testable import NovaVoiceCore

/// Words the recogniser nearly got right. The transcripts are real ones from Apple's recogniser.
@MainActor
@Suite struct MisheardWordsTests {
    let mandarin = Locale(identifier: "zh_CN")
    let english = Locale(identifier: "en_SG")
    let terms = [
        "Tertiary Infotech", "Claude Code", "agentic AI", "SkillsFuture", "Paya Lebar", "Python",
        "Copilot Studio", "Woods Square", "Workforce Singapore", "TRAQOM", "Tampines",
    ]

    private func repair(_ text: String, terms: [String], locale: Locale) -> String {
        MisheardWords.repair(
            text, terms: terms, locale: locale, isWord: EnglishSpelling.isWord,
            guesses: EnglishSpelling.guesses)
    }

    private func process(_ raw: String, terms: [String], locale: Locale) async -> String {
        await DictationPipeline().process(
            raw: raw, style: .casual, locale: locale, dictionary: terms.map { DictionaryEntry(term: $0) },
            snippets: [], useAppleIntelligence: false
        ).text
    }

    @Test(arguments: [
        ("I will be at Bai Lebar in the morning.", "I will be at Paya Lebar in the morning."),
        ("Tertiary impotech runs a class on legentic AI.", "Tertiary Infotech runs a class on agentic AI."),
        ("It is for skilled future learners.", "It is for SkillsFuture learners."),
        ("The auditor from work for Singapore is here.", "The auditor from Workforce Singapore is here."),
        ("Please send the trackum survey.", "Please send the TRAQOM survey."),
        ("We are meeting at Tamponese.", "We are meeting at Tampines."),
        ("The co-pilot studio class at Woods Square is full.", "The Copilot Studio class at Woods Square is full."),
    ])
    func findsDictionaryWords(heard: String, meant: String) {
        #expect(repair(heard, terms: terms, locale: english) == meant)
    }

    @Test(arguments: [
        "President Biden gave a speech about skilled workers and their future.",
        "Press the button and check the clear code by the clock.",
        "Write to enquiry@tertiaryinfotech.com or see www.skillsfuture.gov.sg today.",
        "Tertiary Infotech's trainers use Python at Paya Lebar.",
        "The rough places in the road were fixed.",
        "Switch Claude mode off, please.",
    ])
    func leavesOtherWordsAlone(text: String) {
        #expect(repair(text, terms: terms, locale: english) == text)
    }

    @Test(arguments: [
        ("明天的 meeding改到下午。", "明天的 meeting改到下午。"),
        ("这个 app的 updit已经 appove了。", "这个 app的 update已经 approve了。"),
        ("你帮我查一下 buget。", "你帮我查一下 budget。"),
        ("我已经把 invoce发给 Costomer了。", "我已经把 invoice发给 customer了。"),
        ("这个 project的 deataline是星期三。", "这个 project的 deadline是星期三。"),
    ])
    func respellsEnglishInMandarin(heard: String, meant: String) {
        #expect(repair(heard, terms: [], locale: mandarin) == meant)
    }

    /// A wrong word that reads well is worse than a misspelling, so doubtful ones stay.
    @Test(arguments: [
        "你准备一下 cordation。", "然后 pring出来给我。", "我用 openai的 model。", "请看 notebooklm。",
        "这个 licence要 renew。", "我在准备 TPQA的文件。", "我跟 Hermawan开会。",
    ])
    func leavesDoubtfulEnglishInMandarin(text: String) {
        #expect(repair(text, terms: [], locale: mandarin) == text)
    }

    @Test func englishSpeechIsNotRespelled() {
        #expect(repair("My meeding is at two.", terms: [], locale: english) == "My meeding is at two.")
    }

    @Test func theModelOnlySeesWordsThatWereSaid() {
        #expect(MisheardWords.present(terms, in: "我在 Paya Lebar教Python。") == ["Paya Lebar", "Python"])
    }

    @Test func anInsertedDictionaryWordIsCaught() {
        let said = "他们对新的 dashboard 很满意。"
        #expect(MisheardWords.addsTerm("他们对新的 Tertiary Infotech 很满意。", to: said, terms: terms))
        #expect(!MisheardWords.addsTerm("他们对新的 dashboard 很满意。", to: said, terms: terms))
    }

    @Test func repairsRunInThePipeline() async {
        let text = await process("um I teach python at Bai Lebar", terms: terms, locale: english)
        #expect(text == "I teach Python at Paya Lebar.")
    }
}
