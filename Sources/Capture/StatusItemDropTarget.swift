import AppKit
import CaptureCore
import os
import UniformTypeIdentifiers

/// Makes the menu-bar icon take dropped images. SwiftUI's `MenuBarExtra` has no drop API,
/// so this finds the icon's `NSStatusBarButton` (in this app's `NSStatusBarWindow`) and lays
/// a transparent view over it. The view ignores clicks (`hitTest` returns nil), so the menu
/// still opens as before; AppKit routes drags by registered types, not by hit-testing.
@MainActor
enum StatusItemDropTarget {
    private static let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "drop")

    /// Installs the drop catcher, retrying for up to 30 s while the status item appears.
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
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "drop")
    let onDrop: @MainActor (NSPasteboard) -> Void

    init(frame: NSRect, onDrop: @escaping @MainActor (NSPasteboard) -> Void) {
        self.onDrop = onDrop
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .URL, .png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier)]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var button: NSStatusBarButton? { superview as? NSStatusBarButton }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let usable = !DropReader.items(from: sender.draggingPasteboard).items.isEmpty
        log.notice("drag entered the menu-bar icon (usable: \(usable, privacy: .public))")
        guard usable else { return [] }
        button?.highlight(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { button?.highlight(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { button?.highlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        log.notice("drop on the menu-bar icon")
        onDrop(sender.draggingPasteboard)
        return true
    }
}
