import CoreGraphics
import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// Records each script and answers with a canned string after an optional delay.
final class FakeScripts: ScriptRunning, @unchecked Sendable {
    let calls = Locked<[String]>([])
    let reply: String?
    let delay: Duration
    let ignoresCancellation: Bool
    init(reply: String?, delay: Duration = .zero, ignoresCancellation: Bool = false) {
        self.reply = reply; self.delay = delay; self.ignoresCancellation = ignoresCancellation
    }
    func run(_ source: String, timeout: Duration) async -> String? {
        calls.mutate { $0.append(source) }
        if ignoresCancellation {
            // Like a runner stuck in a system call: cancellation can't end it early.
            let seconds = Double(delay.components.seconds)
            await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { c.resume() } }
        } else if delay > .zero {
            try? await Task.sleep(for: delay)
        }
        return reply
    }
}

struct CaptureContextTests {
    private func provider(_ scripts: FakeScripts, timeout: Duration = .seconds(2)) -> ContextProvider {
        ContextProvider(scripts: scripts, windowTitle: { _ in "ssh user@host" }, timeout: timeout)
    }

    @Test func safariScript() {
        #expect(ContextProvider.browserScript(bundleID: "com.apple.Safari")
                == #"tell application id "com.apple.Safari" to return URL of front document"#)
    }

    @Test func chromeScript() {
        for id in ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi"] {
            #expect(ContextProvider.browserScript(bundleID: id)
                    == #"tell application id "\#(id)" to return URL of active tab of front window"#)
        }
    }

    @Test func unknownBrowserNil() {
        #expect(ContextProvider.browserScript(bundleID: "org.mozilla.firefox") == nil)
    }

    @Test func urlOnlyForBrowsers() async {
        let scripts = FakeScripts(reply: "https://example.com/page")
        let info = await provider(scripts).context(for: FrontApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 42))
        #expect(scripts.calls.get().isEmpty)
        #expect(info == CaptureContext(app: "Terminal", bundleID: "com.apple.Terminal", window: "ssh user@host", url: nil))
    }

    @Test func browserURLRecorded() async {
        let scripts = FakeScripts(reply: "https://example.com/page\n")
        let info = await provider(scripts).context(for: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
        #expect(scripts.calls.get().count == 1)
        #expect(info.url == "https://example.com/page")
    }

    // The timing tests prove the timeout ends the wait long before the runner would answer. The
    // margins are wide because other suites (the stitcher's parallel fuzz test) can stall the whole
    // test process for several seconds on a busy machine.
    @Test func runnerTimeoutGivesNil() async {
        let scripts = FakeScripts(reply: "https://example.com", delay: .seconds(60))
        let start = ContinuousClock.now
        let info = await provider(scripts, timeout: .milliseconds(100)).context(for: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
        #expect(info.url == nil)
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func stuckRunnerStillTimesOut() async {
        let scripts = FakeScripts(reply: "https://example.com", delay: .seconds(60), ignoresCancellation: true)
        let start = ContinuousClock.now
        let info = await provider(scripts, timeout: .milliseconds(100)).context(for: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
        #expect(info.url == nil)
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func nonURLOutputDropped() async {
        for reply in ["missing value", "file:///etc/passwd", "", "javascript:alert(1)"] {
            let info = await provider(FakeScripts(reply: reply)).context(for: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
            #expect(info.url == nil, "\(reply)")
        }
    }

    @Test func noFrontAppGivesEmpty() async {
        #expect(await provider(FakeScripts(reply: nil)).context(for: nil) == CaptureContext(app: nil, bundleID: nil, window: nil, url: nil))
    }

    @Test func osascriptRunnerReturnsOutput() async {
        #expect(await OsascriptRunner().run(#"return "hi""#, timeout: .seconds(5)) == "hi")
    }

    @Test func osascriptRunnerKillsAtTimeout() async {
        let start = ContinuousClock.now
        #expect(await OsascriptRunner().run("delay 60", timeout: .milliseconds(300)) == nil)
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func explicitWindowTitleWins() async {
        let app = FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 9, windowTitle: "Doc")
        let context = await provider(FakeScripts(reply: nil)).context(for: app)
        #expect(context.window == "Doc")
    }

    @Test func windowUnderPointSkipsOwnAndOtherLayers() {
        func window(_ pid: pid_t, layer: Int, title: String, _ rect: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowName as String: title,
             kCGWindowBounds as String: ["X": rect.minX, "Y": rect.minY, "Width": rect.width, "Height": rect.height]]
        }
        let windows = [
            window(1, layer: 0, title: "Own", CGRect(x: 0, y: 0, width: 800, height: 800)),
            window(2, layer: 25, title: "Status", CGRect(x: 0, y: 0, width: 800, height: 800)),
            window(3, layer: 0, title: "Elsewhere", CGRect(x: 900, y: 0, width: 300, height: 300)),
            window(4, layer: 0, title: "Target", CGRect(x: 100, y: 100, width: 600, height: 600)),
        ]
        let found = ContextProvider.windowUnder(CGPoint(x: 300, y: 300), in: windows, excludingPID: 1)
        #expect(found?.pid == 4)
        #expect(found?.title == "Target")
        #expect(ContextProvider.windowUnder(CGPoint(x: 2000, y: 2000), in: windows, excludingPID: 1) == nil)
    }
}
