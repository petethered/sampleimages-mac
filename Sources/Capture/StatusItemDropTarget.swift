import AppKit
import CaptureCore
import os

/// Makes the menu-bar icon take dropped images. SwiftUI's `MenuBarExtra` has no drop API,
/// so this finds the icon's `NSStatusBarButton` (in this app's `NSStatusBarWindow`) and lays
/// a transparent view over it. The view ignores clicks (`hitTest` returns nil), so the menu
/// still opens as before; AppKit routes drags by registered types, not by hit-testing.
private let dropLog = Logger(subsystem: "com.meezer.capturesampleimages", category: "drop")

@MainActor
enum StatusItemDropTarget {
    private static var log: Logger { dropLog }

    /// Installs the drop catcher, retrying for up to 30 s while the status item appears.
    /// `onDrop` runs during the drop itself, while the drag's data and promises are live.
    static func install(onDrop: @escaping @MainActor (NSPasteboard) -> Void) {
        Task { @MainActor in
            for _ in 0..<60 {
                if let button = statusButton() {
                    guard !button.subviews.contains(where: { $0 is DropCatcher }) else { return }
                    let catcher = DropCatcher(frame: button.bounds, onDrop: onDrop)
                    catcher.autoresizingMask = [.width, .height]
                    button.addSubview(catcher)
                    log.notice("drop target installed on the menu-bar icon")
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            log.error("couldn't find the menu-bar icon to accept drops")
        }
    }

    private static func statusButton() -> NSStatusBarButton? {
        for window in NSApp.windows where String(describing: type(of: window)).contains("NSStatusBarWindow") {
            if let button = find(in: window.contentView) { return button }
        }
        return nil
    }

    private static func find(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for sub in view.subviews { if let found = find(in: sub) { return found } }
        return nil
    }
}

/// Transparent, click-through view that accepts drags carrying something DropReader can use.
/// Logs only that a drag arrived or dropped, never what it carried.
private final class DropCatcher: NSView {
    private var log: Logger { dropLog }
    let onDrop: @MainActor (NSPasteboard) -> Void

    init(frame: NSRect, onDrop: @escaping @MainActor (NSPasteboard) -> Void) {
        self.onDrop = onDrop
        super.init(frame: frame)
        registerForDraggedTypes(DropReader.draggedTypes)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var button: NSStatusBarButton? { superview as? NSStatusBarButton }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let usable = DropReader.mightAccept(sender.draggingPasteboard)
        accepted = usable ? Self.operation(allowedBy: sender.draggingSourceOperationMask) : []
        log.notice("drag entered the menu-bar icon (usable: \(usable, privacy: .public), source allows: \(sender.draggingSourceOperationMask.rawValue, privacy: .public))")
        if !accepted.isEmpty { button?.highlight(true) }
        return accepted
    }

    /// What draggingEntered accepted, answered on every move. (Asking the button whether it's
    /// highlighted doesn't work: macOS can reset a status button's highlight mid-drag.)
    private var accepted: NSDragOperation = []

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { accepted }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        log.notice("drop about to happen on the menu-bar icon")
        return !accepted.isEmpty
    }

    /// Capture only ever reads what's dropped, so any operation the source allows will do:
    /// copy when offered (Finder), else generic or link. A Dock stack offers only some of
    /// these, and answering an operation the source doesn't allow makes the drop fail.
    /// Never `.move`: a source could take that as leave to delete its copy.
    static func operation(allowedBy mask: NSDragOperation) -> NSDragOperation {
        for op: NSDragOperation in [.copy, .generic, .link] where mask.contains(op) { return op }
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        log.notice("drag left the menu-bar icon")
        button?.highlight(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        log.notice("drag ended (operation: \(sender.draggingSourceOperationMask.rawValue, privacy: .public))")
        button?.highlight(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        log.notice("drop on the menu-bar icon")
        onDrop(sender.draggingPasteboard)
        return true
    }
}
