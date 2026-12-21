import Foundation

/// The frontmost app, as plain values that can cross into async work.
public struct FrontApp: Sendable, Equatable {
    public var name: String?
    public var bundleID: String?
    public var pid: pid_t
    /// The window the capture came from, when it's known (a scrolling capture's area);
    /// otherwise the app's frontmost window is used.
    public var windowTitle: String?

    public init(name: String?, bundleID: String?, pid: pid_t, windowTitle: String? = nil) {
        self.name = name; self.bundleID = bundleID; self.pid = pid; self.windowTitle = windowTitle
    }
}
