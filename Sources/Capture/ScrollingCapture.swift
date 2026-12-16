import AppKit
import CaptureCore
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import os

/// ⌃⇧S: drag out an area, scroll it yourself, and get one tall stitched screenshot.
///
/// Frames of the area come from ScreenCaptureKit with this app's own windows (the overlays and
/// the panel) excluded, and are stitched on a background queue by `Stitcher`. Esc is a global
/// shortcut only for the length of the capture, so it cancels whichever app has the keyboard.
@MainActor
final class ScrollingCapture: NSObject {
    private let onFinish: (Data, FrontApp?) -> Void
    private let onDenied: () -> Void
    private(set) var isActive = false

    private var escape: GlobalHotkey!
    private var selection: SelectionOverlay?
    private var dimmer: AreaDimmer?
    private var panel: KeyablePanel?
    private var stream: SCStream?
    private var sink: FrameSink?
    private var state = ScrollingState()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var displayID: CGDirectDisplayID?
    private var previousApp: NSRunningApplication?
    /// The app and window under the area, for the capture's context.
    private var source: FrontApp?
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "scrolling")

    /// Areas smaller than this (points) are treated as a click: the capture is cancelled.
    static let minimumSide: CGFloat = 40

    init(onFinish: @escaping (Data, FrontApp?) -> Void, onDenied: @escaping () -> Void) {
        self.onFinish = onFinish
        self.onDenied = onDenied
        super.init()
        escape = GlobalHotkey { [weak self] in self?.cancel() }
    }

    func start() {
        guard !isActive else { return }
        guard CGPreflightScreenCaptureAccess() else {
            onDenied()
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main,
              let id = screen.displayID else { return }
        isActive = true
        state = ScrollingState()
        displayID = id
        escape.register(.escape)
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? nil : front
        watchForLostDisplay()
        log.notice("scrolling capture: picking an area")

        let overlay = SelectionOverlay(screen: screen, onPick: { [weak self] rect in
            self?.picked(rect, on: screen)
        }, onCancel: { [weak self] in self?.cancel() })
        selection = overlay
        NSApp.activate()
        overlay.show()
    }

    // MARK: - Picking and starting the stream

    private func picked(_ rect: CGRect, on screen: NSScreen) {
        selection?.close()
        selection = nil
        let scale = screen.backingScaleFactor
        // Whole pixels, so frames are never resampled.
        let area = CGRect(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale,
                          width: (rect.width * scale).rounded() / scale, height: (rect.height * scale).rounded() / scale)
        guard area.width >= Self.minimumSide, area.height >= Self.minimumSide else {
            cancel()
            return
        }
        source = windowUnder(area, on: screen)
        previousApp?.activate()

        let dimmer = AreaDimmer(screen: screen, area: area)
        dimmer.show()
        self.dimmer = dimmer
        showPanel(beside: area, on: screen)

        let width = Int(area.width * scale), height = Int(area.height * scale)
        // ScreenCaptureKit's source rect is in the display's points, from its top left.
        let sourceRect = CGRect(x: area.minX, y: screen.frame.height - area.maxY, width: area.width, height: area.height)
        log.notice("scrolling capture: area \(width, privacy: .public)×\(height, privacy: .public) px")
        Task { await startStream(sourceRect: sourceRect, width: width, height: height) }
    }

    private func startStream(sourceRect: CGRect, width: Int, height: Int) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard isActive, let display = content.displays.first(where: { $0.displayID == displayID }) else {
                cancel()
                return
            }
            let own = content.applications.filter { $0.processID == getpid() }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = width
            config.height = height
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            config.showsCursor = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 20)
            config.queueDepth = 4

            let state = self.state
            let sink = FrameSink { snapshot in
                Task { @MainActor in
                    state.height = snapshot.height
                    state.hasGap = snapshot.hasGap
                    state.reachedLimit = snapshot.reachedLimit
                    state.moved = state.moved || snapshot.moved
                    state.preview = snapshot.preview.image
                }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
            try await stream.startCapture()
            guard isActive else {
                try? await stream.stopCapture()
                return
            }
            self.sink = sink
            self.stream = stream
        } catch {
            log.error("scrolling capture: couldn't start: \(error.localizedDescription, privacy: .public)")
            cancel()
        }
    }

    /// The topmost other app's window under the area's centre, so the capture says where it came from.
    private func windowUnder(_ area: CGRect, on screen: NSScreen) -> FrontApp? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let centre = CGPoint(x: screen.frame.minX + area.midX, y: primaryHeight - (screen.frame.minY + area.midY))
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                       as? [[String: Any]]) ?? []
        guard let found = ContextProvider.windowUnder(centre, in: windows, excludingPID: getpid()),
              let app = NSRunningApplication(processIdentifier: found.pid) else { return nil }
        var front = FrontApp(app)
        front.windowTitle = found.title
        return front
    }

    private func showPanel(beside area: CGRect, on screen: NSScreen) {
        let view = ScrollingPanelView(state: state, scale: screen.backingScaleFactor,
                                      onDone: { [weak self] in self?.done() },
                                      onCancel: { [weak self] in self?.cancel() })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = KeyablePanel(contentRect: CGRect(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrameOrigin(Self.panelOrigin(size: size, area: area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY),
                                              visible: screen.visibleFrame))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// To the right of the area if it fits, else the left, else inside its bottom right; top-aligned.
    static func panelOrigin(size: CGSize, area: CGRect, visible: CGRect) -> CGPoint {
        let gap = DesignTokens.space12
        let x: CGFloat
        if area.maxX + gap + size.width <= visible.maxX {
            x = area.maxX + gap
        } else if area.minX - gap - size.width >= visible.minX {
            x = area.minX - gap - size.width
        } else {
            x = area.maxX - gap - size.width
        }
        let y = max(visible.minY, min(area.maxY, visible.maxY) - size.height)
        return CGPoint(x: x, y: y)
    }

    // MARK: - Finishing

    func done() {
        guard isActive, !state.finishing else { return }
        guard let sink, state.height > 0 else {
            cancel()
            return
        }
        if state.hasGap, !confirmKeepingAboveGap() { return }
        state.finishing = true
        let stream = self.stream
        Task {
            try? await stream?.stopCapture()
            let png = await sink.finish()
            let source = self.source
            log.notice("scrolling capture: done, \(self.state.height, privacy: .public) px tall")
            teardown()
            if let png { onFinish(png, source) }
        }
    }

    /// True to finish with what's above the gap, false to keep scrolling.
    private func confirmKeepingAboveGap() -> Bool {
        let alert = NSAlert()
        alert.messageText = "The capture has a gap"
        alert.informativeText = "You scrolled further than the area between two frames. Scroll back up to fill it, or keep only the part above the gap."
        alert.addButton(withTitle: "Keep scrolling")
        alert.addButton(withTitle: "Keep the part above the gap")
        NSApp.activate()
        let keep = alert.runModal() == .alertSecondButtonReturn
        if !keep { previousApp?.activate() }
        return keep
    }

    func cancel() {
        guard isActive else { return }
        log.notice("scrolling capture: cancelled")
        let stream = self.stream
        Task { try? await stream?.stopCapture() }
        teardown()
    }

    private func teardown() {
        escape.unregister()
        selection?.close()
        dimmer?.close()
        panel?.orderOut(nil)
        selection = nil
        dimmer = nil
        panel = nil
        stream = nil
        sink = nil
        source = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        isActive = false
    }

    /// Sleep, a locked screen or the display going away end the capture: the overlay must never be stuck.
    private func watchForLostDisplay() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }))
        }
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !NSScreen.screens.contains(where: { $0.displayID == self.displayID }) else { return }
                self.cancel()
            }
        }))
    }
}

extension ScrollingCapture: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.cancel() }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// A CGImage that can cross to the main actor (it's immutable).
struct SendableImage: @unchecked Sendable {
    let image: CGImage?
}

/// What the panel needs after a frame.
struct StitchSnapshot: Sendable {
    let height: Int
    let hasGap: Bool
    let reachedLimit: Bool
    let moved: Bool
    let preview: SendableImage
}

/// Receives ScreenCaptureKit frames on its own queue and stitches them. All stitcher access
/// happens on `queue`.
final class FrameSink: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.meezer.capturesampleimages.stitch", qos: .userInitiated)
    private let publish: @Sendable (StitchSnapshot) -> Void
    private var stitcher: Stitcher?
    private var lastPublished = Date.distantPast
    private var moved = false
    /// Preview refreshes at most this often (gap and limit changes go at once).
    static let publishInterval: TimeInterval = 0.125
    static let previewRows = 600

    init(publish: @escaping @Sendable (StitchSnapshot) -> Void) {
        self.publish = publish
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let frame = Self.frame(from: sampleBuffer) else { return }
        let stitcher = self.stitcher ?? Stitcher(width: frame.width, height: frame.height)
        self.stitcher = stitcher
        guard frame.width == stitcher.width, frame.height == stitcher.frameHeight else { return }
        let hadGap = stitcher.hasGap, wasLimited = stitcher.reachedLimit
        let outcome = stitcher.add(frame)
        if case .appended = outcome { moved = true }
        if outcome == .scrolledBack { moved = true }
        let now = Date()
        let urgent = outcome == .started || hadGap != stitcher.hasGap || wasLimited != stitcher.reachedLimit
        guard urgent || now.timeIntervalSince(lastPublished) >= Self.publishInterval else { return }
        lastPublished = now
        publish(StitchSnapshot(height: stitcher.height, hasGap: stitcher.hasGap, reachedLimit: stitcher.reachedLimit,
                               moved: moved, preview: SendableImage(image: stitcher.tail(rows: Self.previewRows))))
    }

    /// The stitched PNG, made on the stitching queue after the last frame.
    func finish() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.stitcher?.pngData()) }
        }
    }

    /// A complete frame's pixels, row by row (the buffer's rows can be padded).
    private static func frame(from sampleBuffer: CMSampleBuffer) -> StitchFrame? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        pixels.withUnsafeMutableBytes { dst in
            for row in 0..<height {
                memcpy(dst.baseAddress! + row * rowBytes, base + row * stride, rowBytes)
            }
        }
        return StitchFrame(width: width, height: height, pixels: pixels)
    }
}
