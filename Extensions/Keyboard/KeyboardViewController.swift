import NovaVoiceBridge
import SwiftUI
import UIKit

/// The LahLah Voice keyboard: a normal typing keyboard with a mic.
///
/// Typing works on its own, with no Full Access and no network. Speaking needs Full Access, and
/// happens right here in the keyboard (`KeyboardDictation`). Only when the microphone won't start
/// here, or was never allowed, does the mic open the app and use its voice session.
final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardModel()
    private let bridge = SessionBridge.shared
    private var host: UIHostingController<KeyboardView>?
    /// Set when this keyboard asked for dictation, so it only ever inserts its own result.
    private var awaitingResult = false
    private var levelTimer: Timer?
    private var startCheck: Task<Void, Never>?
    private let dictation = KeyboardDictation()
    /// The microphone wouldn't start in the keyboard (Lockdown Mode, for example).
    private var needsApp = false

    override func viewDidLoad() {
        super.viewDidLoad()
        configureModel()
        configureDictation()

        let host = UIHostingController(rootView: KeyboardView(model: model))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        self.host = host

        if hasFullAccess {
            bridge.observe(.stateChanged) { [weak self] in
                DispatchQueue.main.async { self?.refreshSession() }
            }
            bridge.observe(.resultReady) { [weak self] in
                DispatchQueue.main.async { self?.insertResult() }
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.hasFullAccess = hasFullAccess
        if hasFullAccess {
            bridge.markKeyboardSeen()
            model.style = bridge.style
        }
        refreshSession()
    }

    /// Nothing before this point may ask about the text field or the globe key: iOS hasn't always
    /// finished connecting the keyboard to the app yet, and crashes (seen on iOS 27.2.1).
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateNextKeyboardKey()
        updateReturnKey()
        model.updateAutoShift()
        refreshSession()
        if hasFullAccess { dictation.prepare(in: view) }
        #if DEBUG
        runCheckIfRequested()
        #endif
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateNextKeyboardKey()
    }

    private func updateNextKeyboardKey() {
        guard view.window != nil else { return }
        let needed = needsInputModeSwitchKey
        if model.showsNextKeyboard != needed { model.showsNextKeyboard = needed }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        dictation.close()
        levelTimer?.invalidate()
        levelTimer = nil
        // Leaving the text field ends any dictation that's still listening.
        if awaitingResult, bridge.state == .listening { bridge.post(.cancelRequested) }
        awaitingResult = false
        startCheck?.cancel()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        updateReturnKey()
        model.updateAutoShift()
    }

    private func configureModel() {
        model.insert = { [weak self] in self?.textDocumentProxy.insertText($0) }
        model.deleteBackward = { [weak self] in self?.textDocumentProxy.deleteBackward() }
        model.nextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        model.textBeforeCursor = { [weak self] in self?.textDocumentProxy.documentContextBeforeInput }
        model.micTapped = { [weak self] in self?.micTapped() }
        model.cancelTapped = { [weak self] in
            guard let self else { return }
            if dictation.phase != .idle { return dictation.cancel() }
            awaitingResult = false
            bridge.post(.cancelRequested)
        }
        model.styleChanged = { [weak self] style in
            guard let self, self.hasFullAccess else { return }
            self.bridge.style = style
        }
    }

    private func updateReturnKey() {
        switch textDocumentProxy.returnKeyType {
        case .send: model.returnTitle = "send"
        case .search, .google, .yahoo: model.returnTitle = "search"
        case .go: model.returnTitle = "go"
        case .done: model.returnTitle = "done"
        case .next: model.returnTitle = "next"
        default: model.returnTitle = "return"
        }
    }

    #if DEBUG
    /// The app's `-NVEvalKeyboard` check asks for one dictation of so many seconds, and reads what
    /// happened from the shared folder.
    private func runCheckIfRequested() {
        let shared = UserDefaults(suiteName: SessionBridge.appGroup)
        guard let seconds = shared?.double(forKey: "debug.dictate"), seconds > 0 else { return }
        shared?.removeObject(forKey: "debug.dictate")
        let began = Date()
        func note(_ text: String) {
            let free = os_proc_available_memory() / 1_048_576
            let log = (shared?.string(forKey: "debug.log") ?? "")
                + String(format: "%.1fs %@ (%d MB free)\n", -began.timeIntervalSinceNow, text, free)
            shared?.set(log, forKey: "debug.log")
        }
        Task {
            note("keyboard ready, full access \(hasFullAccess), mic allowed \(KeyboardDictation.isMicrophoneAllowed)")
            try? await Task.sleep(for: .seconds(1))
            micTapped()
            var last = "\(dictation.phase)"
            note(last)
            var loudest: Float = 0
            var heardFor = 0.0
            while -began.timeIntervalSinceNow < seconds + 25 {
                try? await Task.sleep(for: .milliseconds(100))
                loudest = max(loudest, dictation.level)
                if dictation.phase == .listening {
                    heardFor += 0.1
                    if heardFor > seconds { note("loudest \(loudest)"); micTapped(); heardFor = -100 }
                }
                let now = "\(dictation.phase)"
                if now != last { note(now); last = now }
                if now == "idle", heardFor != 0 || model.hint != nil { break }
            }
            note("hint: \(model.hint ?? "none")")
            shared?.set(true, forKey: "debug.done")
        }
    }
    #endif

    // MARK: - Dictation

    private func configureDictation() {
        dictation.onPhase = { [weak self] _ in self?.refreshSession() }
        dictation.onText = { [weak self] in self?.insert($0) }
        dictation.onProblem = { [weak self] in self?.model.hint = $0 }
        dictation.onRefused = { [weak self] in
            self?.needsApp = true
            self?.model.hint =
                "The microphone couldn't start here. Tap the mic again to turn it on in the LahLah Voice app."
        }
    }

    private func micTapped() {
        guard hasFullAccess else {
            model.hint = "To speak, turn on Full Access: Settings › General › Keyboard › Keyboards › LahLah Voice. You can keep typing without it."
            return
        }
        if dictation.phase != .idle { return dictation.stop() }
        switch bridge.state {
        case .inactive:
            if !needsApp, KeyboardDictation.isMicrophoneAllowed {
                model.hint = nil
                dictation.start(in: view)
            } else {
                openAppForMicrophone()
            }
        case .ready:
            startListening(tapped: true)
        case .listening:
            bridge.post(.stopRequested)
        case .working:
            break
        }
    }

    /// Only a tap on the mic may open the app. Starting by itself after a handoff never does.
    private func startListening(tapped: Bool) {
        model.hint = nil
        awaitingResult = true
        bridge.post(.startRequested)
        // iOS may have suspended the app since its last heartbeat. Then only opening it helps.
        startCheck?.cancel()
        startCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.awaitingResult, self.bridge.state != .listening,
                self.bridge.state != .working
            else { return }
            self.awaitingResult = false
            if tapped {
                self.openAppForMicrophone()
            } else {
                self.model.hint = "LahLah Voice couldn't start listening. Tap the mic to try again."
            }
        }
    }

    /// The way in when the keyboard can't record: the app turns the microphone on and keeps it for
    /// the session. The first time, it also asks for permission, which a keyboard can't.
    private func openAppForMicrophone() {
        bridge.askForHandoff()
        let failed = { [weak self] in
            self?.bridge.cancelHandoff()
            self?.model.hint = "Open LahLah Voice and tap Start voice session. Then come back and tap the mic."
        }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(SessionBridge.handoffURL, options: [:]) { opened in
                    if !opened { failed() }
                }
                return
            }
            responder = current.next
        }
        guard let extensionContext else { return failed() }
        extensionContext.open(SessionBridge.handoffURL) { opened in
            if !opened { DispatchQueue.main.async(execute: failed) }
        }
    }

    private func refreshSession() {
        guard hasFullAccess else {
            model.sessionState = .inactive
            return
        }
        model.isStarting = dictation.phase == .starting
        let state: SessionState
        switch dictation.phase {
        case .idle, .starting: state = bridge.state
        case .listening: state = .listening
        case .working: state = .working
        }
        model.sessionState = state
        if state != .inactive { model.hint = nil }
        if state == .ready, !awaitingResult, viewIfLoaded?.window != nil, bridge.takeReturnedHandoff() {
            startListening(tapped: false)
        }

        if state == .listening, levelTimer == nil {
            levelTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.model.level =
                    self.dictation.phase == .listening ? self.dictation.level : self.bridge.level
            }
        } else if state != .listening {
            levelTimer?.invalidate()
            levelTimer = nil
            model.level = 0
        }
    }

    private func insertResult() {
        guard awaitingResult, let text = bridge.takeResult() else { return }
        awaitingResult = false
        insert(text)
    }

    private func insert(_ text: String) {
        // Dictation that carries on from typed text needs a space first.
        if let last = textDocumentProxy.documentContextBeforeInput?.last, !last.isWhitespace,
            text.first?.isLetter == true || text.first?.isNumber == true
        {
            textDocumentProxy.insertText(" ")
        }
        textDocumentProxy.insertText(text)
        model.updateAutoShift()
    }
}
