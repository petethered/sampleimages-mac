import AppKit

/// A borderless panel that can take key status (borderless windows can't by default).
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Step 1 of a scrolling capture: the whole display dims and the user drags out the area.
/// `onPick` gets the rect in screen-local points (origin at the screen's bottom left).
@MainActor
final class SelectionOverlay {
    private let window: KeyablePanel

    init(screen: NSScreen, onPick: @escaping (CGRect) -> Void, onCancel: @escaping () -> Void) {
        window = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.setFrame(screen.frame, display: false)
        window.contentView = SelectionView(onPick: onPick, onCancel: onCancel)
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
        NSCursor.crosshair.set()
    }

    func close() {
        window.orderOut(nil)
        NSCursor.arrow.set()
    }
}

private final class SelectionView: NSView {
    private let onPick: (CGRect) -> Void
    private let onCancel: () -> Void
    private var start: CGPoint?
    private var current: CGPoint?

    init(onPick: @escaping (CGRect) -> Void, onCancel: @escaping () -> Void) {
        self.onPick = onPick
        self.onCancel = onCancel
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: CGRect? {
        guard let start, let current else { return nil }
        return CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                      width: abs(start.x - current.x), height: abs(start.y - current.y))
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        let picked = selection
        start = nil
        current = nil
        needsDisplay = true
        if let picked { onPick(picked) } else { onCancel() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel() } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds)
        if let selection {
            path.append(NSBezierPath(rect: selection))
            path.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(ScrollingStyle.dim).setFill()
        path.fill()
        if let selection {
            ScrollingStyle.accent.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -1, dy: -1))
            border.lineWidth = ScrollingStyle.border
            border.stroke()
        }
    }
}

/// Step 2: dims everything but the area and outlines it. It ignores the mouse entirely, so
/// scrolls and clicks reach the app underneath.
@MainActor
final class AreaDimmer {
    private let window: NSPanel

    /// `area` in screen-local points.
    init(screen: NSScreen, area: CGRect) {
        window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.setFrame(screen.frame, display: false)
        window.contentView = DimView(area: area)
    }

    func show() { window.orderFrontRegardless() }
    func close() { window.orderOut(nil) }
}

private final class DimView: NSView {
    private let area: CGRect

    init(area: CGRect) {
        self.area = area
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: area))
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(ScrollingStyle.dim).setFill()
        path.fill()
        // Drawn just outside the area, so it never shows in the frames.
        ScrollingStyle.accent.setStroke()
        let inset = -ScrollingStyle.border / 2
        let border = NSBezierPath(rect: area.insetBy(dx: inset, dy: inset))
        border.lineWidth = ScrollingStyle.border
        border.stroke()
    }
}

/// AppKit values for the overlays, matching DesignTokens.
enum ScrollingStyle {
    static let dim: CGFloat = 0.3
    static let border: CGFloat = 2
    static let accent = NSColor(DesignTokens.accent)
}
