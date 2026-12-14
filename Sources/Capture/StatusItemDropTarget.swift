import AppKit
import CaptureCore
import os
import SwiftUI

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
/// Over the status button it also highlights the icon and opens the menu on a held drag;
/// over the open menu (MenuDropTarget) it only takes the drop.
/// Logs only that a drag arrived or dropped, never what it carried.
final class DropCatcher: NSView {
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
    /// Where this catcher sits, for the log.
    private var place: String { button == nil ? "open menu" : "menu-bar icon" }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let usable = DropReader.mightAccept(sender.draggingPasteboard)
        accepted = usable ? Self.operation(allowedBy: sender.draggingSourceOperationMask) : []
        log.notice("drag entered the \(self.place, privacy: .public) (usable: \(usable, privacy: .public), source allows: \(sender.draggingSourceOperationMask.rawValue, privacy: .public))")
        if !accepted.isEmpty {
            button?.highlight(true)
            springOpen()
        }
        return accepted
    }

    /// Some sources (Dock stacks) never deliver a drop to a menu-bar icon: macOS reports the
    /// drag as leaving the icon when it's released. Hovering for a moment opens the menu
    /// instead, and the open menu takes the drop like any window.
    private var springTask: Task<Void, Never>?
    private static let springDelay: Duration = .milliseconds(600)

    private func springOpen() {
        springTask?.cancel()
        springTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.springDelay)
            guard let self, !Task.isCancelled, !self.accepted.isEmpty else { return }
            self.log.notice("opening the menu for a drag held over the icon")
            self.button?.highlight(false)
            self.button?.performClick(nil)
        }
    }

    /// What draggingEntered accepted, answered on every move. (Asking the button whether it's
    /// highlighted doesn't work: macOS can reset a status button's highlight mid-drag.)
    private var accepted: NSDragOperation = []

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { accepted }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        log.notice("drop about to happen on the \(self.place, privacy: .public)")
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
        log.notice("drag left the \(self.place, privacy: .public)")
        springTask?.cancel()
        accepted = []
        button?.highlight(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        log.notice("drag ended (operation: \(sender.draggingSourceOperationMask.rawValue, privacy: .public))")
        springTask?.cancel()
        accepted = []
        button?.highlight(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        log.notice("drop on the \(self.place, privacy: .public)")
        springTask?.cancel()
        onDrop(sender.draggingPasteboard)
        return true
    }
}

/// The open menu's drop target: the same AppKit catcher, laid over the whole menu. SwiftUI's
/// `.onDrop` on the MenuBarExtra window didn't receive drags from a Dock stack (seen live).
struct MenuDropTarget: NSViewRepresentable {
    let onDrop: @MainActor (NSPasteboard) -> Void

    func makeNSView(context: Context) -> DropCatcher { DropCatcher(frame: .zero, onDrop: onDrop) }
    func updateNSView(_ view: DropCatcher, context: Context) {}
}
