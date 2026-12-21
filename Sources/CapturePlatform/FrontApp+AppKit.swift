import AppKit
import CaptureCore

extension FrontApp {
    @MainActor
    public init(_ app: NSRunningApplication) {
        self.init(name: app.localizedName, bundleID: app.bundleIdentifier, pid: app.processIdentifier)
    }
}
