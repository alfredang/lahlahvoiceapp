import NovaVoiceCore
import SwiftUI

/// Languages to listen for besides the main one, like Wispr Flow's language list. Each dictation
/// is written in whichever of them was heard best, so an English and Mandarin speaker never has
/// to switch.
struct AlsoDetectLanguages: View {
    @Environment(NovaStore.self) private var store
    /// Every language the recogniser supports.
    let supported: [Locale]

    private var extras: [String] { store.settings.extraLocaleIdentifiers }

    /// Languages that aren't already the main one or in the list.
    private var addable: [Locale] {
        let taken = Set(
            ([store.settings.localeIdentifier] + extras).map {
                Locale(identifier: $0).identifier(.bcp47)
            })
        return supported.filter { !taken.contains($0.identifier(.bcp47)) }
    }

    var body: some View {
        ForEach(extras, id: \.self) { identifier in
            HStack {
                Text("Also detect")
                Spacer()
                Text(SpeechEngine.displayName(for: Locale(identifier: identifier)))
                    .foregroundStyle(.secondary)
                Button {
                    store.settings.extraLocaleIdentifiers.removeAll { $0 == identifier }
                } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    "Stop detecting \(SpeechEngine.displayName(for: Locale(identifier: identifier)))")
            }
        }
        if extras.count < SpeechEngine.maximumLanguages - 1, !supported.isEmpty {
            Menu("Also detect another language…") {
                ForEach(addable, id: \.identifier) { locale in
                    Button(SpeechEngine.displayName(for: locale)) {
                        store.settings.extraLocaleIdentifiers.append(locale.identifier)
                        // Download it now, so it joins the next dictation.
                        Task.detached(priority: .utility) {
                            try? await SpeechEngine.ensureInstalled(locale)
                        }
                    }
                }
            }
        }
    }

    /// Matches saved languages (often device languages such as zh-Hans-SG) to ones the
    /// recogniser supports, and drops duplicates of the main language.
    @MainActor static func normalise(_ store: NovaStore) async {
        guard
            let main = await SpeechEngine.bestLocale(
                for: Locale(identifier: store.settings.localeIdentifier))
        else { return }
        var seen: Set<String> = [main.identifier(.bcp47)]
        var result: [String] = []
        for identifier in store.settings.extraLocaleIdentifiers {
            guard let locale = await SpeechEngine.bestLocale(for: Locale(identifier: identifier)),
                seen.insert(locale.identifier(.bcp47)).inserted
            else { continue }
            result.append(locale.identifier)
        }
        result = Array(result.prefix(SpeechEngine.maximumLanguages - 1))
        if result != store.settings.extraLocaleIdentifiers {
            store.settings.extraLocaleIdentifiers = result
        }
    }
}
