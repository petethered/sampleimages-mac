import AppKit
import Observation
import Sparkle

/// Sparkle updates. The feed (`SUFeedURL`) and the signing key (`SUPublicEDKey`) are in Info.plist;
/// `bin/release.sh` publishes the feed. Capture is a menu-bar app with no Dock icon, so a
/// scheduled check that finds an update doesn't open a window over the user's work ("gentle
/// reminders"): it sets `availableVersion`, and the menu shows a notice with an Install… button.
/// A check the user starts shows Sparkle's window straight away.
@MainActor @Observable
final class Updater: NSObject, SPUStandardUserDriverDelegate {
    /// The version a scheduled check found, until the user deals with it.
    private(set) var availableVersion: String?

    @ObservationIgnored private var controller: SPUStandardUpdaterController!

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// Shows Sparkle's window. A menu-bar app's windows open behind the frontmost app unless it activates first.
    func checkForUpdates() {
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    // MARK: - SPUStandardUserDriverDelegate (gentle reminders)

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Only show Sparkle's window if it would come up in focus anyway (just after launch).
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        // Sparkle calls its user-driver delegate on the main thread; staying synchronous keeps
        // the set and the clear below in order.
        let quiet = !handleShowingUpdate && !state.userInitiated
        MainActor.assumeIsolated { if quiet { availableVersion = update.displayVersionString } }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { availableVersion = nil }
    }
}
