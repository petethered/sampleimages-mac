import Foundation
import Testing
@testable import CaptureCore

/// Records each script and answers with a canned string after an optional delay.
final class FakeScripts: ScriptRunning, @unchecked Sendable {
    let calls = Locked<[String]>([])
    let reply: String?
    let delay: Duration
    init(reply: String?, delay: Duration = .zero) { self.reply = reply; self.delay = delay }
    func run(_ source: String, timeout: Duration) async -> String? {
        calls.mutate { $0.append(source) }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return reply
    }
}

struct SourceContextTests {
    private func provider(_ scripts: FakeScripts, timeout: Duration = .seconds(2)) -> SourceContextProvider {
        SourceContextProvider(scripts: scripts, windowTitle: { _ in "ssh user@host" }, timeout: timeout)
    }

    @Test func safariScript() {
        #expect(SourceContextProvider.browserScript(bundleID: "com.apple.Safari")
                == #"tell application id "com.apple.Safari" to return URL of front document"#)
    }

    @Test func chromeScript() {
        for id in ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi"] {
            #expect(SourceContextProvider.browserScript(bundleID: id)
                    == #"tell application id "\#(id)" to return URL of active tab of front window"#)
        }
    }

    @Test func unknownBrowserNil() {
        #expect(SourceContextProvider.browserScript(bundleID: "org.mozilla.firefox") == nil)
    }

    @Test func urlOnlyForBrowsers() async {
        let scripts = FakeScripts(reply: "https://example.com/page")
        let info = await provider(scripts).capture(app: FrontApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 42))
        #expect(scripts.calls.get().isEmpty)
        #expect(info == SourceInfo(app: "Terminal", bundleID: "com.apple.Terminal", window: "ssh user@host", url: nil))
    }

    @Test func browserURLRecorded() async {
        let scripts = FakeScripts(reply: "https://example.com/page\n")
        let info = await provider(scripts).capture(app: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
        #expect(scripts.calls.get().count == 1)
        #expect(info.url == "https://example.com/page")
    }

    @Test func runnerTimeoutGivesNil() async {
        let scripts = FakeScripts(reply: "https://example.com", delay: .seconds(5))
        let start = ContinuousClock.now
        let info = await provider(scripts, timeout: .milliseconds(100)).capture(app: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
        #expect(info.url == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func nonURLOutputDropped() async {
        for reply in ["missing value", "file:///etc/passwd", "", "javascript:alert(1)"] {
            let info = await provider(FakeScripts(reply: reply)).capture(app: FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 7))
            #expect(info.url == nil, "\(reply)")
        }
    }

    @Test func noFrontAppGivesEmpty() async {
        #expect(await provider(FakeScripts(reply: nil)).capture(app: nil) == SourceInfo(app: nil, bundleID: nil, window: nil, url: nil))
    }

    @Test func osascriptRunnerReturnsOutput() async {
        #expect(await OsascriptRunner().run(#"return "hi""#, timeout: .seconds(5)) == "hi")
    }

    @Test func osascriptRunnerKillsAtTimeout() async {
        let start = ContinuousClock.now
        #expect(await OsascriptRunner().run("delay 10", timeout: .milliseconds(300)) == nil)
        #expect(ContinuousClock.now - start < .seconds(3))
    }
}
