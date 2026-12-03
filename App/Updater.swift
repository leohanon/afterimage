import AppKit

#if canImport(Sparkle)
import Sparkle

/// Self-updating for the downloadable build, using Sparkle. The feed and the
/// public signing key are in App/Updates-Info.plist; the App Store build has no
/// Sparkle and gets the stub below.
final class Updater: NSObject, SPUStandardUserDriverDelegate {
    static let isAvailable = true
    private var controller: SPUStandardUpdaterController!

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var checksAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    // Afterimage lives in the menu bar with no Dock icon, so an update found in
    // the background would open behind other windows. Bring it forward.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard handleShowingUpdate, !state.userInitiated else { return }
        // macOS no longer lets an app pull itself in front of the one you're using,
        // so float Sparkle's window (shown right after this returns) above the others.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for window in NSApp.windows where window.isVisible
                && String(describing: type(of: window.windowController as Any)).contains("SUUpdateAlert") {
                window.level = .floating
                window.orderFrontRegardless()
            }
        }
    }
}

#else

/// The App Store build: the App Store handles updates.
final class Updater {
    static let isAvailable = false
    func checkForUpdates() {}
    var checksAutomatically = false
}

#endif
