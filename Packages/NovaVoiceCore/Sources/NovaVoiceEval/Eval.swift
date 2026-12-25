import Foundation
import NovaVoiceCore
import NovaVoiceLocalModel

// Runs NovaVoice's real pipeline from the command line, so the editing can be measured.
//   novavoice-eval                    Run the intent fixtures through rules + Apple Intelligence.
//     Add --clear to measure the Clear and concise style on rambling speech.
//   novavoice-eval --file audio.aiff  Transcribe a file with SpeechAnalyzer, then run the pipeline.
//     Add --languages en-SG,zh-CN to listen in several languages and keep the one heard best.
//   novavoice-eval --text "…" [--style clear]  Run typed text through the pipeline in one style.
//   Add --model <Hugging Face id> to any of these to use an open model instead of Apple's.
//   With --text, add --note "…" (repeatable) to test About you notes.

@main
struct Eval {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let locale = Locale(identifier: "en_SG")

        var localModel: MLXCleanupModel?
        if let index = arguments.firstIndex(of: "--model"), arguments.count > index + 1 {
            let model = MLXCleanupModel(modelID: arguments[index + 1])
            let start = Date()
            print("Loading", model.modelID, "…")
            try await model.load { fraction in
                let percent = Int(fraction * 100)
                if percent % 10 == 0 { print("  download \(percent)%") }
            }
            print("Loaded in", String(format: "%.1fs", Date().timeIntervalSince(start)))
            localModel = model
        } else {
            print("Apple Intelligence:", AppleIntelligenceEditor.status.title)
        }
        let pipeline = DictationPipeline(localModel: localModel)
        let engine = localModel?.modelID ?? "Apple Intelligence"

        if let index = arguments.firstIndex(of: "--text"), arguments.count > index + 1 {
            let style = arguments.firstIndex(of: "--style").flatMap { i in
                arguments.count > i + 1 ? WritingStyle(rawValue: arguments[i + 1]) : nil
            } ?? .clear
            // --note "I teach group theory" (repeatable) adds an About you note.
            let notes = arguments.indices.filter { arguments[$0] == "--note" && $0 + 1 < arguments.count }
                .map { PersonalNote(text: arguments[$0 + 1]) }
            let context = PersonalContext.instructions(
                notes: notes, writingSample: "", category: .ai, style: style)
            let start = Date()
            let result = await pipeline.process(
                raw: arguments[index + 1], style: style, category: .ai, locale: locale, dictionary: [],
                snippets: [], useAppleIntelligence: true, personalContext: context)
            print("STYLE:", style.title)
            print("FINAL:", result.text)
            print("Used \(engine):", result.usedAppleIntelligence,
                  String(format: "(%.1fs)", Date().timeIntervalSince(start)))
            return
        }

        if let index = arguments.firstIndex(of: "--file"), arguments.count > index + 1 {
            let url = URL(fileURLWithPath: arguments[index + 1])
            // --languages en-SG,zh-CN listens in each and keeps the one heard best.
            let requested = arguments.firstIndex(of: "--languages").flatMap { i in
                arguments.count > i + 1 ? arguments[i + 1].split(separator: ",").map(String.init) : nil
            } ?? [locale.identifier]
            var locales: [Locale] = []
            for identifier in requested {
                let wanted = Locale(identifier: identifier)
                locales.append(await SpeechEngine.bestLocale(for: wanted) ?? wanted)
            }
            print("Listening for:", locales.map(\.identifier).joined(separator: ", "))
            try await SpeechEngine.ensureInstalled(locales)
            let start = Date()
            let transcript = try await SpeechEngine().transcribe(file: url, locales: locales)
            let raw = transcript.text
            let chosen = transcript.locale ?? locales[0]
            print("LANGUAGE:", transcript.parts.map(\.locale.identifier).joined(separator: " + "),
                  String(format: "(%.1fs)", Date().timeIntervalSince(start)))
            print("HEARD:", raw)
            let style: WritingStyle = arguments.contains("--clear") ? .clear : .casual
            let result = await pipeline.process(
                transcript: transcript, style: style, fallbackLocale: chosen, dictionary: [], snippets: [],
                useAppleIntelligence: true)
            print("FINAL:", result.text)
            print("Used \(engine):", result.usedAppleIntelligence)
            return
        }

        let style: WritingStyle = arguments.contains("--clear") ? .clear : .casual
        let report = await IntentEvaluation.run(locale: locale, localModel: localModel, style: style)
        print(report.text)
        if report.passed != report.total { exit(1) }
    }
}
