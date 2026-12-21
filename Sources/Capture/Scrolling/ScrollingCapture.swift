import AppKit
import CaptureCore
import CapturePlatform
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import os

/// ⌃⇧S: drag out an area, scroll it yourself, and get one tall stitched screenshot.
///
/// Frames of the area come from ScreenCaptureKit with this app's own windows (the overlays and
/// the panel) excluded, and are stitched on a background queue by `FrameSink`. Esc is a global
/// shortcut only for the length of the capture, so it cancels whichever app has the keyboard.
///
/// Every capture has a session number. Anything that resumes after an `await` (starting the
/// stream, finishing, the gap alert, stream errors) checks it first, so work left over from a
/// cancelled capture can never act on a newer one, or upload a capture the user cancelled.
@MainActor
final class ScrollingCapture: NSObject {
    /// The stitched PNG (nil if it couldn't be made), the app and window it came from, and the
    /// clipboard's change count when the user pressed Done.
    typealias Finish = (Data?, FrontApp?, Int) -> Void

    private let onFinish: Finish
    private let onDenied: () -> Void
    private var isActive = false
    private var session = 0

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
    private var alertShowing = false
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "scrolling")

    /// Areas smaller than this (points) are treated as a click: the capture is cancelled.
    private static let minimumSide: CGFloat = 40

    init(onFinish: @escaping Finish, onDenied: @escaping () -> Void) {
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
        session += 1
        isActive = true
        state = ScrollingState()
        displayID = id
        if !escape.register(.escape) {
            // Another app holds Esc system-wide; Cancel and the selection's own Esc still work.
            log.notice("scrolling capture: Esc is taken by another app")
        }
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
        source = appUnder(area, on: screen)
        previousApp?.activate()

        let dimmer = AreaDimmer(screen: screen, area: area)
        dimmer.show()
        self.dimmer = dimmer
        showPanel(beside: area, on: screen)

        let width = Int(area.width * scale), height = Int(area.height * scale)
        // ScreenCaptureKit's source rect is in the display's points, from its top left.
        let sourceRect = CGRect(x: area.minX, y: screen.frame.height - area.maxY, width: area.width, height: area.height)
        log.notice("scrolling capture: area \(width, privacy: .public)×\(height, privacy: .public) px")
        let session = self.session
        Task { await startStream(session: session, sourceRect: sourceRect, width: width, height: height) }
    }

    private func startStream(session: Int, sourceRect: CGRect, width: Int, height: Int) async {
        var started: SCStream?
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard isCurrent(session), let display = content.displays.first(where: { $0.displayID == displayID }) else {
                if isCurrent(session) { cancel() }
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
            // Up to 60 a second: the more frames, the less a fast scroll moves between two.
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.queueDepth = 4

            let state = self.state
            let sink = FrameSink(diagnostics: Self.diagnosticsFolder()) { snapshot in
                // One serial hop per snapshot keeps them in order.
                DispatchQueue.main.async {
                    // DispatchQueue.main runs on the main thread; a Task hop wouldn't keep the order.
                    MainActor.assumeIsolated {
                        state.height = snapshot.height
                        state.hasGap = snapshot.hasGap
                        state.gapAtTop = snapshot.gapAtTop
                        state.reachedLimit = snapshot.reachedLimit
                        state.moved = state.moved || snapshot.moved
                        state.preview = snapshot.preview.image
                    }
                }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
            started = stream
            try await stream.startCapture()
            guard isCurrent(session) else {
                await Self.stop(stream, log: log)
                return
            }
            self.sink = sink
            self.stream = stream
        } catch {
            log.error("scrolling capture: couldn't start: \(LogText.describe(error), privacy: .public)")
            if let started { await Self.stop(started, log: log) }
            if isCurrent(session) { cancel() }
        }
    }

    /// The diagnostics switch: `defaults write com.meezer.capturesampleimages scrollingDiagnostics -bool YES`
    /// saves every frame of each scrolling capture to a new folder under
    /// ~/Library/Caches/com.meezer.capturesampleimages/scrolling-diagnostics/, to replay with
    /// `STITCH_FRAMES_DIR=<folder> swift test --filter StitcherRealFrames`. Off by default.
    static let diagnosticsKey = "scrollingDiagnostics"

    private static func diagnosticsFolder() -> URL? {
        guard UserDefaults.standard.bool(forKey: diagnosticsKey) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "com.meezer.capturesampleimages/scrolling-diagnostics/\(stamp)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        Logger(subsystem: "com.meezer.capturesampleimages", category: "scrolling")
            .notice("scrolling capture: saving frames for diagnostics")
        return folder
    }

    private func isCurrent(_ session: Int) -> Bool { isActive && session == self.session }

    /// The topmost other app's window under the area's centre, so the capture says where it came from.
    private func appUnder(_ area: CGRect, on screen: NSScreen) -> FrontApp? {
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
        // Leave room for the title, the note and the buttons (about 140 pt) within the screen.
        let previewHeight = min(max(area.height - 140, DesignTokens.scrollingPreviewMin),
                                DesignTokens.scrollingPreviewMax, screen.visibleFrame.height - 180)
        let view = ScrollingPanelView(state: state, scale: screen.backingScaleFactor, previewHeight: previewHeight,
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrameOrigin(Self.panelOrigin(size: size, area: area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY),
                                              visible: screen.visibleFrame))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// To the right of the area if it fits, else the left, else inside its bottom right; top-aligned.
    private static func panelOrigin(size: CGSize, area: CGRect, visible: CGRect) -> CGPoint {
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
        let session = self.session
        state.finishing = true
        Task {
            // A frame held back when the scrolling stopped is settled first: it may be a gap.
            let gap = await sink.settleNow()
            guard isCurrent(session) else { return }
            if gap {
                state.finishing = false
                let keep = confirmKeepingAboveGap()
                // Esc, sleep or a stream error may have ended the capture while the alert was up.
                guard isCurrent(session), keep else { return }
                state.finishing = true
            }
            // Anything copied from here on wins over the link.
            let clipboard = NSPasteboard.general.changeCount
            if let stream = self.stream { await Self.stop(stream, log: log) }
            let png = await sink.finish()
            // Cancelled while the image was being made: drop it.
            guard isCurrent(session) else { return }
            log.notice("scrolling capture: done, \(self.state.height, privacy: .public) px tall")
            let source = self.source
            teardown()
            onFinish(png, source, clipboard)
        }
    }

    /// True to finish with what's captured so far, false to keep scrolling.
    private func confirmKeepingAboveGap() -> Bool {
        let alert = NSAlert()
        alert.messageText = "The capture has a gap"
        alert.informativeText = "You scrolled further than the area between two frames. Scroll back to where the preview ends to fill it, or keep what's captured so far."
        alert.addButton(withTitle: "Keep scrolling")
        alert.addButton(withTitle: "Keep what's captured")
        NSApp.activate()
        alertShowing = true
        let keep = alert.runModal() == .alertSecondButtonReturn
        alertShowing = false
        if !keep, isActive { previousApp?.activate() }
        return keep
    }

    /// Stops the stream; a failure is logged, since a stream left running keeps the recording indicator on.
    private static func stop(_ stream: SCStream, log: Logger) async {
        do { try await stream.stopCapture() } catch {
            log.error("scrolling capture: couldn't stop the stream: \(LogText.describe(error), privacy: .public)")
        }
    }

    func cancel() {
        guard isActive else { return }
        log.notice("scrolling capture: cancelled")
        let stream = self.stream, log = self.log
        Task { if let stream { await Self.stop(stream, log: log) } }
        teardown()
    }

    private func teardown() {
        if alertShowing { NSApp.abortModal() }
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
                // queue: .main delivers on the main thread.
                MainActor.assumeIsolated { self?.cancel() }
            }))
        }
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            // queue: .main delivers on the main thread.
            MainActor.assumeIsolated {
                guard let self, !NSScreen.screens.contains(where: { $0.displayID == self.displayID }) else { return }
                self.cancel()
            }
        }))
    }

    /// A stream that stopped on its own ends its capture, and only its own.
    fileprivate func streamStopped(_ stopped: SCStream) {
        guard stopped === stream else { return }
        cancel()
    }
}

extension ScrollingCapture: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stopped = SendableStream(stream: stream)
        Task { @MainActor in self.streamStopped(stopped.stream) }
    }
}

/// An SCStream reference handed to the main actor only for an identity check.
private struct SendableStream: @unchecked Sendable {
    let stream: SCStream
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
