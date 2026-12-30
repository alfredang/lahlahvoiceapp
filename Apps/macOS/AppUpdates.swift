#if os(macOS)
import Combine
import Sparkle
import SwiftUI

/// Keeps the Mac app up to date from the latest GitHub release (Sparkle reads `appcast.xml` there, and installs an
/// update only when it carries our EdDSA signature and our Developer ID).
///
/// With the switch on, a newer version is downloaded in the background and installed when the app quits, or at once
/// with "Restart to update". The app never restarts by itself.
@MainActor
final class AppUpdates: NSObject, ObservableObject {
    static let shared = AppUpdates()

    /// The version that is downloaded and waits for a restart.
    @Published private(set) var ready: String?
    @Published private(set) var canCheck = false
    /// "Update automatically". Off, Sparkle's own window says that a version is available.
    @Published var automatic = true {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyDownloadsUpdates != automatic else { return }
            updater.automaticallyDownloadsUpdates = automatic
        }
    }

    private var controller: SPUStandardUpdaterController?
    private var installNow: (() -> Void)?

    /// "Version 1.2.0 (17)".
    static let versionLabel: String = {
        let info = Bundle.main.infoDictionary
        return "Version \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }()

    var status: String {
        if controller == nil { return "Updates come with the installed app." }
        if let ready { return "New version \(ready) is available. Restart to update." }
        return automatic ? "New versions are downloaded in the background." : "You are told when a new version is available."
    }

    /// Called once, when the app starts. A debug build is not updated.
    func start() {
        #if !DEBUG
        guard controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        automatic = controller.updater.automaticallyDownloadsUpdates
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        #endif
    }

    func check() { controller?.checkForUpdates(nil) }

    func restart() { installNow?() }
}

extension AppUpdates: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            installNow = immediateInstallHandler
            ready = version
        }
        return true
    }
}

/// The buttons for the app menu.
struct UpdateCommands: View {
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        if let ready = updates.ready {
            Button("Restart to Update to \(ready)") { updates.restart() }
        } else {
            Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck)
        }
        Toggle("Update Automatically", isOn: $updates.automatic)
    }
}
#endif
