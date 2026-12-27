import NovaVoiceCore
import SwiftUI

/// Languages to listen for besides the main one, like Wispr Flow's language list. Each dictation
/// is written in whichever of them was heard best, so an English and Mandarin speaker never has
/// to switch.
struct AlsoDetectLanguages: View {
    @Environment(NovaStore.self) private var store
    /// Every language the recogniser supports.
    let supported: [Locale]
    /// Languages whose speech model is still on its way. They can't be heard until it's here.
    @State private var downloading: Set<String> = []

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
                VStack(alignment: .leading, spacing: 2) {
                    Text("Also detect")
                    if downloading.contains(identifier) {
                        Text("Downloading, not heard yet").font(.caption).foregroundStyle(Brand.accent)
                    }
                }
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
            .task { await download(identifier) }
        }
        if extras.count < SpeechEngine.maximumLanguages - 1, !supported.isEmpty {
            Menu("Also detect another language…") {
                ForEach(addable, id: \.identifier) { locale in
                    Button(SpeechEngine.displayName(for: locale)) {
                        store.settings.extraLocaleIdentifiers.append(locale.identifier)
                    }
                }
            }
        }
    }

    /// Fetches a language's speech model now, so it joins the next dictation.
    private func download(_ identifier: String) async {
        #if DEBUG && os(iOS)
        // The simulator used for App Store screenshots has no speech models.
        if ProcessInfo.processInfo.arguments.contains("-NVDemoTab") { return }
        #endif
        guard let locale = await SpeechEngine.bestLocale(for: Locale(identifier: identifier)),
            await !SpeechEngine.isInstalled(locale)
        else { return }
        downloading.insert(identifier)
        // Not tied to this screen: leaving it doesn't stop the download.
        await Task.detached(priority: .utility) { try? await SpeechEngine.ensureInstalled(locale) }.value
        if await SpeechEngine.isInstalled(locale) { downloading.remove(identifier) }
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
