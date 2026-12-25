import AppIntents
import AVFoundation
#if DEBUG
import MediaPlayer
#endif
import NovaVoiceCore
import SwiftUI

@main
struct NovaVoiceApp: App {
    @State private var session = VoiceSession.shared
    @State private var demo = DemoMode.current
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView(initialTab: demo?.tab ?? .home)
                .environment(session.store)
                .environment(session)
                .tint(Brand.accent)
                .preferredColorScheme(.light)
                .onAppear { demo?.seed(session.store) }
                .overlay {
                    if session.isHandingOff { HandoffView().environment(session).tint(Brand.accent) }
                }
                .onOpenURL { url in
                    guard url == SessionBridge.handoffURL, SessionBridge.shared.wasJustAskedForHandoff()
                    else { return }
                    Task { await session.beginHandoff() }
                }
                .onChange(of: scenePhase) {
                    if scenePhase == .background { session.finishHandoff() }
                    if scenePhase == .active { session.store.collectFromKeyboard() }
                }
                #if DEBUG
                .task { await DebugEvaluation.runIfRequested() }
                #endif
        }
    }
}

struct NovaVoiceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartVoiceSessionIntent(),
            phrases: [
                "Start a voice session in \(.applicationName)",
                "Start \(.applicationName)",
            ],
            shortTitle: "Start Voice Session",
            systemImageName: "mic.badge.plus")
        AppShortcut(
            intent: EndVoiceSessionIntent(),
            phrases: ["End my voice session in \(.applicationName)"],
            shortTitle: "End Voice Session",
            systemImageName: "mic.slash")
    }
}

/// Sample content for App Store screenshots, enabled only by a launch argument.
/// The sample data stays in memory and is never saved.
struct DemoMode {
    let tab: MainTabView.Tab

    static var current: DemoMode? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-NVDemoTab"), arguments.count > index + 1,
            let tab = MainTabView.Tab(rawValue: arguments[index + 1])
        else { return nil }
        return DemoMode(tab: tab)
    }

    static var isActive: Bool { current != nil }

    @MainActor
    func seed(_ store: NovaStore) {
        let now = Date()
        store.seedForScreenshots(
            history: [
                DictationRecord(
                    date: now.addingTimeInterval(-240),
                    raw: "um so can you uh can you send me the report by tuesday no wait wednesday morning",
                    final: "Can you send me the report by Wednesday morning?",
                    durationSeconds: 6, usedAppleIntelligence: true),
                DictationRecord(
                    date: now.addingTimeInterval(-1900),
                    raw: "hey I'm running like ten minutes late I I'll be there at three actually no quarter past three",
                    final: "Hey, I'm running ten minutes late. I'll be there at quarter past three.",
                    durationSeconds: 7, usedAppleIntelligence: true),
                DictationRecord(
                    date: now.addingTimeInterval(-5400),
                    raw: "we need three things first the budget second the timeline third the team",
                    final: "We need three things:\n1. The budget\n2. The timeline\n3. The team",
                    durationSeconds: 5, usedAppleIntelligence: true),
            ],
            notes: [
                VoiceNote(
                    date: now.addingTimeInterval(-7200), title: "Product launch planning",
                    transcript: "We talked through the launch timeline and who owns each part of it.",
                    summary: "The team agreed the launch timeline and assigned an owner to each part.\n\nAction items:\n• Share the timeline\n• Confirm owners by Friday",
                    durationSeconds: 620),
                VoiceNote(
                    date: now.addingTimeInterval(-90000), title: "Ideas for the workshop",
                    transcript: "A few ideas for making the workshop more hands-on.",
                    summary: "Ideas for making the workshop more hands-on.",
                    durationSeconds: 184),
            ],
            dictionary: [
                DictionaryEntry(term: "LahLah Voice", soundsLike: ["la la voice"]),
                DictionaryEntry(term: "Tertiary Infotech"),
                DictionaryEntry(term: "SkillsFuture", soundsLike: ["skills future"]),
            ],
            snippets: [
                Snippet(cue: "my calendar link", expansion: "https://calendar.example.com/meet"),
                Snippet(cue: "my sign off", expansion: "Thanks and best regards,\nAlex"),
            ])
    }
}

#if DEBUG
/// `-NVEval` runs the intent fixtures through the real on-device model and exits.
/// `-NVEvalHandoff` opens a session and listens briefly, as the keyboard's mic does.
/// `-NVEvalFile <path>` does the same for an audio file, through the real recogniser.
enum DebugEvaluation {
    @MainActor static func runIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(where: { $0.hasPrefix("-NVEval") }) else { return }
        // Simulator stdout redirection is unreliable, so results go to a file in Documents.
        let output = URL.documentsDirectory.appending(path: "eval.txt")
        freopen(output.path, "w", stdout)
        setbuf(stdout, nil)
        let locale = Locale(identifier: "en_US")
        UIApplication.shared.isIdleTimerDisabled = true
        if arguments.contains("-NVEval") || arguments.contains("-NVEvalClear") {
            let report = await IntentEvaluation.run(
                locale: locale, style: arguments.contains("-NVEvalClear") ? .clear : .casual)
            print(report.text)
            exit(0)
        }
        if arguments.contains("-NVEvalHandoff") {
            // The whole trip the keyboard's mic makes, with the real microphone. Nothing is kept.
            let session = VoiceSession.shared
            let bridge = SessionBridge.shared
            bridge.askForHandoff()
            await session.beginHandoff()
            print("AFTER HANDOFF:", session.state, session.lastFailure ?? "no failure")
            session.finishHandoff()
            print("KEYBOARD MAY START:", bridge.state, bridge.takeReturnedHandoff())
            bridge.post(.startRequested)
            for second in 1...4 {
                try? await Task.sleep(for: .seconds(1))
                print("LISTENING \(second)s:", bridge.state, "level", bridge.level, session.lastFailure ?? "no failure")
            }
            bridge.post(.cancelRequested)
            try? await Task.sleep(for: .seconds(1))
            print("AFTER CANCEL:", bridge.state)
            await session.endSession()
            print("ENDED:", bridge.state)
            exit(0)
        }
        if let index = arguments.firstIndex(of: "-NVEvalKeyboard"), arguments.count > index + 1 {
            await KeyboardCheck.run(playing: Array(arguments[(index + 1)...]))
            exit(0)
        }
        if arguments.contains("-NVEvalLanguages") {
            await reportLanguages()
            exit(0)
        }
        if let index = arguments.firstIndex(of: "-NVEvalFile"), arguments.count > index + 1 {
            // Several files may follow, by name in Documents. Heard with the saved languages.
            let store = VoiceSession.shared.store
            let locales = await SpeechEngine.locales(for: store.settings)
            print("LISTENING FOR:", locales.map(\.identifier).joined(separator: ", "))
            for name in arguments[(index + 1)...] {
                print("\n== \(name)")
                do {
                    let start = Date()
                    let transcript = try await SpeechEngine().transcribe(
                        file: URL.documentsDirectory.appending(path: name), locales: locales)
                    print("LANGUAGE:", transcript.parts.map(\.locale.identifier).joined(separator: " + "))
                    print("HEARD:", transcript.text, String(format: "(%.1fs)", -start.timeIntervalSinceNow))
                    let result = await DictationPipeline().process(
                        transcript: transcript, style: store.settings.defaultStyle,
                        fallbackLocale: locale, dictionary: [], snippets: [],
                        useAppleIntelligence: true)
                    print("FINAL:", result.text, String(format: "(%.1fs)", -start.timeIntervalSinceNow))
                    print("AI:", result.usedAppleIntelligence)
                } catch {
                    print("ERROR:", error)
                }
            }
            exit(0)
        }
    }

    /// What this iPhone is set to listen for, and which speech models it has.
    @MainActor private static func reportLanguages() async {
        let store = VoiceSession.shared.store
        let folder = NovaStore.defaultDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        print("FOLDER EXISTS:", FileManager.default.fileExists(atPath: folder.path), files.sorted())
        print("IPHONE LANGUAGES:", Locale.preferredLanguages, "REGION:", Locale.current.region?.identifier ?? "-")
        print("MAIN:", store.settings.localeIdentifier, "ALSO:", store.settings.extraLocaleIdentifiers)
        print("STYLE:", store.settings.defaultStyle.rawValue, "HISTORY COUNT:", store.history.count)
        for identifier in [store.settings.localeIdentifier] + store.settings.extraLocaleIdentifiers + ["zh-CN"] {
            guard let locale = await SpeechEngine.bestLocale(for: Locale(identifier: identifier)) else {
                print(identifier, "-> not supported")
                continue
            }
            print(identifier, "->", locale.identifier, "installed:", await SpeechEngine.isInstalled(locale))
        }
        print("APPLE INTELLIGENCE:", AppleIntelligenceEditor.status.title)
    }
}

/// `-NVEvalKeyboard <clips>`: the real keyboard in a real text box. It taps its own mic while the
/// iPhone plays each clip, and the text box's contents are printed.
@MainActor private enum KeyboardCheck {
    /// A text box that asks for the LahLah Voice keyboard, whichever one was used last.
    final class Box: UITextView {
        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first {
                ($0.value(forKey: "identifier") as? String)?.hasPrefix("com.tertiaryinfotech.novavoice") == true
            } ?? super.textInputMode
        }
    }

    static func run(playing clips: [String]) async {
        let shared = UserDefaults(suiteName: SessionBridge.appGroup)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return print("no window") }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .white
        let box = Box(frame: CGRect(x: 20, y: 120, width: 340, height: 200))
        box.font = .systemFont(ofSize: 20)
        controller.view.addSubview(box)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        // Must mix, or playing a clip would silence the keyboard's recording.
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        // Loud enough to hear itself, and put back afterwards.
        let volume = AVAudioSession.sharedInstance().outputVolume
        let control = MPVolumeView(frame: CGRect(x: 20, y: 60, width: 300, height: 40))
        controller.view.addSubview(control)
        try? await Task.sleep(for: .milliseconds(500))
        let slider = control.subviews.compactMap { $0 as? UISlider }.first
        slider?.setValue(0.6, animated: false)
        try? await Task.sleep(for: .milliseconds(500))
        print("VOLUME:", volume, "->", AVAudioSession.sharedInstance().outputVolume)
        for clip in clips {
            let url = URL.documentsDirectory.appending(path: clip)
            guard let player = try? AVAudioPlayer(contentsOf: url) else { print("no clip", clip); continue }
            box.text = ""
            shared?.removeObject(forKey: "debug.log")
            shared?.removeObject(forKey: "debug.done")
            shared?.set(player.duration + 1, forKey: "debug.dictate")
            box.becomeFirstResponder()
            var played = false
            for _ in 0..<450 {
                try? await Task.sleep(for: .milliseconds(100))
                if !played, shared?.string(forKey: "debug.log")?.contains("listening") == true {
                    played = true
                    player.volume = 1
                    player.play()
                }
                if shared?.bool(forKey: "debug.done") == true { break }
            }
            try? await Task.sleep(for: .milliseconds(500))
            print("\n== \(clip)")
            print(shared?.string(forKey: "debug.log") ?? "the keyboard didn't run")
            print("TEXT BOX:", box.text ?? "")
            box.resignFirstResponder()
            try? await Task.sleep(for: .seconds(1))
        }
        shared?.removeObject(forKey: "debug.dictate")
        slider?.setValue(volume, animated: false)
        try? await Task.sleep(for: .milliseconds(500))
        window.isHidden = true
    }
}
#endif
