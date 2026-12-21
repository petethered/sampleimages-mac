import AppKit
import CaptureCore
import CapturePlatform
import os
import SwiftUI

/// Makes the menu-bar icon take dropped images. SwiftUI's `MenuBarExtra` has no drop API,
/// so this finds the icon's `NSStatusBarButton` (in this app's `NSStatusBarWindow`) and lays
/// a transparent view over it. The view ignores clicks (`hitTest` returns nil), so the menu
/// still opens as before; AppKit routes drags by registered types, not by hit-testing.
///
/// Drags from a Dock stack never drop on the icon itself: macOS reports them as leaving it
/// at release (seen live 2026-12-14). So a drag over the icon also shows `DropPanel`, a
/// small "Drop here" window just below it, made at launch so it's a known drop target before
/// any drag starts.
private let dropLog = Logger(subsystem: "com.meezer.capturesampleimages", category: "drop")

@MainActor
enum StatusItemDropTarget {
    private static var log: Logger { dropLog }

    /// Installs the drop catcher and the drop panel, retrying for up to 30 s while the status
    /// item appears. `onDrop` runs during the drop itself, while the drag's data is live.
    static func install(onDrop: @escaping @MainActor (NSPasteboard) -> Void) {
        Task { @MainActor in
            for _ in 0..<60 {
                if let button = statusButton() {
                    guard !button.subviews.contains(where: { $0 is DropCatcher }) else { return }
                    let panel = DropPanel(onDrop: onDrop)
                    let catcher = DropCatcher(frame: button.bounds, place: .icon, onDrop: onDrop) { [weak button] in
                        if let button { panel.show(below: button) }
                    }
                    catcher.autoresizingMask = [.width, .height]
                    button.addSubview(catcher)
                    log.notice("drop target installed on the menu-bar icon")
                    // MenuBarExtra opens only on a left click; a right click on the icon opens it too.
                    NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak button] event in
                        guard let button, event.window === button.window else { return event }
                        button.performClick(nil)
                        return nil
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            log.error("couldn't find the menu-bar icon to accept drops")
        }
    }

    /// Opens the menu as a click on the icon would (the `-openMenuOnLaunch YES` development hook).
    static func clickIcon() {
        statusButton()?.performClick(nil)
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

/// Transparent, click-through view that accepts drags carrying something DropReader can use:
/// over the status button, over the open menu (MenuDropTarget), and filling the drop panel.
/// Logs only that a drag arrived or dropped, and where, never what it carried.
final class DropCatcher: NSView {
    enum Place: String { case icon = "menu-bar icon", menu = "open menu", panel = "drop panel" }

    private var log: Logger { dropLog }
    let place: Place
    let onDrop: @MainActor (NSPasteboard) -> Void
    /// Runs when a usable drag arrives (the icon uses it to show the drop panel).
    let onEnter: (@MainActor () -> Void)?

    init(frame: NSRect, place: Place, onDrop: @escaping @MainActor (NSPasteboard) -> Void,
         onEnter: (@MainActor () -> Void)? = nil) {
        self.place = place
        self.onDrop = onDrop
        self.onEnter = onEnter
        super.init(frame: frame)
        registerForDraggedTypes(DropReader.draggedTypes)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var button: NSStatusBarButton? { superview as? NSStatusBarButton }

    /// What draggingEntered accepted, answered on every move. (Asking the button whether it's
    /// highlighted doesn't work: macOS can reset a status button's highlight mid-drag.)
    private var accepted: NSDragOperation = []

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let usable = DropReader.mightAccept(sender.draggingPasteboard)
        accepted = usable ? Self.operation(allowedBy: sender.draggingSourceOperationMask) : []
        log.notice("drag entered the \(self.place.rawValue, privacy: .public) (usable: \(usable, privacy: .public))")
        if !accepted.isEmpty {
            button?.highlight(true)
            onEnter?()
        }
        return accepted
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { accepted }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !accepted.isEmpty }

    /// Capture only ever reads what's dropped, so any operation the source allows will do:
    /// copy when offered, else generic or link. Never `.move`: a source could take that as
    /// leave to delete its copy.
    static func operation(allowedBy mask: NSDragOperation) -> NSDragOperation {
        for op: NSDragOperation in [.copy, .generic, .link] where mask.contains(op) { return op }
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        log.notice("drag left the \(self.place.rawValue, privacy: .public)")
        accepted = []
        button?.highlight(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        accepted = []
        button?.highlight(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        log.notice("drop on the \(self.place.rawValue, privacy: .public)")
        onDrop(sender.draggingPasteboard)
        return true
    }
}

/// The small "Drop here to upload" window that appears just below the icon while something
/// droppable is dragged over it. It's created once, at launch, and only ordered in and out,
/// so the window server already knows it as a drop target when a drag begins. It hides when
/// the mouse button is released, whether or not the drop landed on it.
@MainActor
final class DropPanel {
    private static let size = CGSize(width: 220, height: 64)
    private let panel: NSPanel
    private var watch: Task<Void, Never>?

    init(onDrop: @escaping @MainActor (NSPasteboard) -> Void) {
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let host = NSHostingView(rootView: DropPanelView())
        host.frame = CGRect(origin: .zero, size: Self.size)
        let catcher = DropCatcher(frame: host.bounds, place: .panel, onDrop: { [weak panel] pasteboard in
            panel?.orderOut(nil)
            onDrop(pasteboard)
        })
        catcher.autoresizingMask = [.width, .height]
        host.addSubview(catcher)
        panel.contentView = host
        // Put it on screen once, invisibly, so it's registered as a drop target from the start.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// Shows the panel centred under the icon and hides it when the drag is over.
    func show(below button: NSStatusBarButton) {
        guard let window = button.window else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = icon.midX - Self.size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - Self.size.width - 8)
        panel.setFrameOrigin(CGPoint(x: x, y: icon.minY - Self.size.height - 6))
        panel.orderFrontRegardless()
        dropLog.notice("drop panel shown")
        watch?.cancel()
        watch = Task { @MainActor [weak self] in
            // Wait for the button to be released, then a moment for the drop to land.
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }
}

/// What the drop panel looks like: the accent's dashed outline on the system material.
private struct DropPanelView: View {
    var body: some View {
        Label("Drop here to upload", systemImage: "arrow.down.doc")
            .font(DesignTokens.bodyStrong)
            .foregroundStyle(DesignTokens.accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial, in: .rect(cornerRadius: DesignTokens.radiusCard))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.radiusCard)
                    .strokeBorder(DesignTokens.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            )
    }
}

/// The open menu's drop target: the same AppKit catcher, laid over the whole menu.
struct MenuDropTarget: NSViewRepresentable {
    let onDrop: @MainActor (NSPasteboard) -> Void

    func makeNSView(context: Context) -> DropCatcher { DropCatcher(frame: .zero, place: .menu, onDrop: onDrop) }
    func updateNSView(_ view: DropCatcher, context: Context) {}
}
