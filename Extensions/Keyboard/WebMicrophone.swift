import AVFoundation
import WebKit

/// The microphone, from inside the keyboard.
///
/// iOS refuses a keyboard's own audio engine, but lets a web view inside the keyboard record,
/// with the microphone permission the person gave LahLah Voice and the usual orange dot. The page
/// is a few lines written here. It loads nothing from the internet, and the sound goes straight
/// to Apple's speech recogniser on this iPhone and is never saved.
///
/// Lockdown Mode turns this off. Then the keyboard opens the app for the microphone instead.
@MainActor
final class WebMicrophone: NSObject {
    enum Failure: Error { case refused, timedOut, stopped }

    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// The microphone was taken away in the middle, for example by a phone call.
    var onInterrupted: (() -> Void)?

    private var webView: WKWebView?
    private var pageReady = false
    private var pageWaiters: [CheckedContinuation<Void, Never>] = []
    private var starting: CheckedContinuation<Void, Error>?
    private var timeout: Task<Void, Never>?
    private(set) var isRecording = false

    /// Loads the page ahead of time, so the microphone starts sooner. Doesn't use the microphone.
    func prepare(in container: UIView) {
        guard webView == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(WeakHandler(self), name: "mic")

        // WebKit pauses pages it thinks nobody can see, so this one is on screen, just.
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        web.alpha = 0.02
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        web.isOpaque = false
        web.uiDelegate = self
        web.navigationDelegate = self
        container.insertSubview(web, at: 0)
        webView = web
        pageReady = false
        // Recording needs a secure address. Nothing is fetched from it, and it can't exist.
        web.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard.lahlah.invalid/"))
    }

    /// Returns once sound is arriving.
    func start(in container: UIView) async throws {
        prepare(in: container)
        try? AVAudioSession.sharedInstance().setCategory(
            .playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
        if !pageReady { await withCheckedContinuation { pageWaiters.append($0) } }
        guard let webView else { throw Failure.stopped }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            starting = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.finishStarting(.failure(Failure.timedOut))
            }
            webView.evaluateJavaScript("start()", completionHandler: nil)
        }
    }

    func stop() {
        isRecording = false
        finishStarting(.failure(Failure.stopped))
        webView?.evaluateJavaScript("stop()", completionHandler: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Lets go of the page and its memory.
    func close() {
        stop()
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.removeFromSuperview()
        webView = nil
        pageLoaded()
        pageReady = false
    }

    private func pageLoaded() {
        pageReady = true
        let waiting = pageWaiters
        pageWaiters = []
        waiting.forEach { $0.resume() }
    }

    private func finishStarting(_ result: Result<Void, Error>) {
        timeout?.cancel()
        guard let starting else { return }
        self.starting = nil
        if case .success = result { isRecording = true }
        starting.resume(with: result)
    }

    fileprivate func receive(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "audio":
            guard let rate = message["rate"] as? Double, let encoded = message["data"] as? String,
                let data = Data(base64Encoded: encoded), let buffer = Self.buffer(from: data, rate: rate)
            else { return }
            finishStarting(.success(()))
            if isRecording { onBuffer?(buffer) }
        case "failed":
            #if DEBUG
            print("Web microphone failed:", message["reason"] ?? "")
            #endif
            finishStarting(.failure(Failure.refused))
        case "ended":
            interrupted()
        default:
            break
        }
    }

    private func interrupted() {
        finishStarting(.failure(Failure.stopped))
        guard isRecording else { return }
        isRecording = false
        onInterrupted?()
    }

    private static func buffer(from data: Data, rate: Double) -> AVAudioPCMBuffer? {
        let count = data.count / 2
        guard count > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
            let samples = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        data.withUnsafeBytes { raw in
            for (index, value) in raw.bindMemory(to: Int16.self).enumerated() {
                samples[index] = Float(Int16(littleEndian: value)) / 32768
            }
        }
        return buffer
    }

    private static let page = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
        <script>
        const send = m => webkit.messageHandlers.mic.postMessage(m);
        let context, stream, node, turn = 0;
        async function start() {
          const mine = ++turn;
          try {
            const opened = await navigator.mediaDevices.getUserMedia({ audio: {
              channelCount: 1, echoCancellation: false, noiseSuppression: false } });
            if (mine !== turn) { opened.getTracks().forEach(t => t.stop()); return; }
            stream = opened;
            stream.getAudioTracks()[0].onended = () => { if (mine === turn) send({ type: "ended" }); };
            context = new AudioContext();
            await context.resume();
            const source = context.createMediaStreamSource(stream);
            node = context.createScriptProcessor(2048, 1, 1);
            node.onaudioprocess = e => {
              if (mine !== turn) return;
              const input = e.inputBuffer.getChannelData(0);
              const pcm = new Int16Array(input.length);
              for (let i = 0; i < input.length; i++)
                pcm[i] = Math.max(-1, Math.min(1, input[i])) * 32767;
              const bytes = new Uint8Array(pcm.buffer);
              let text = "";
              for (let i = 0; i < bytes.length; i++) text += String.fromCharCode(bytes[i]);
              send({ type: "audio", rate: context.sampleRate, data: btoa(text) });
            };
            source.connect(node);
            node.connect(context.destination);
          } catch (error) {
            if (mine === turn) send({ type: "failed", reason: String(error) });
          }
        }
        function stop() {
          turn++;
          if (node) { node.onaudioprocess = null; node.disconnect(); node = null; }
          if (stream) { stream.getTracks().forEach(t => t.stop()); stream = null; }
          if (context) { context.close(); context = null; }
        }
        </script>
        """
}

extension WebMicrophone: WKUIDelegate, WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { pageLoaded() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        pageLoaded()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        interrupted()
        close()
    }

    /// The person already allowed the microphone for LahLah Voice, so the page needn't ask again.
    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }
}

/// WebKit keeps its message handler alive, so it only gets a weak link to the microphone.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var owner: WebMicrophone?

    init(_ owner: WebMicrophone) { self.owner = owner }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any] else { return }
        owner?.receive(body)
    }
}
