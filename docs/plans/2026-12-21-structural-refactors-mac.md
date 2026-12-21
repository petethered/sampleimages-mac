# Structural refactors (Mac) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restructure the Mac app so each job has its own file, `CaptureCore` imports no AppKit, and `AppModel` is tested, with no change in behaviour.

**Architecture:** `CaptureEngine` stays a façade over `DropBatcher`, `LinkCopier` and `RemoteSync`. A new `CapturePlatform` target holds the AppKit/Carbon adapters. `AppModel` takes an `AppDependencies` value, and three pieces own its jobs: `AccountSession`, `RealtimeRunner` and `ShortcutController`. A `CaptureTestSupport` target shares the fakes between the three test targets.

**Tech Stack:** Swift 6.3 (strict concurrency), SwiftPM, Swift Testing, AppKit/SwiftUI, Sparkle.

**Spec:** `docs/specs/2026-12-21-structural-refactors-design.md`

## Global Constraints

- No change in behaviour, UI, wording, API calls or stored data.
- An existing test changes only its imports or how it builds the thing it tests. The one exception is the engine tests' clipboard checks (Task 3).
- Never rename: the bundle ID `com.meezer.capturesampleimages`, the Logger subsystem, the `Capture*` code names, the executable `Capture`, or the Application Support folder.
- Pure-move commits contain only moves, plus `import` lines and `Package.swift`. Content changes go in separate commits.
- `bin/check.sh` passes after every commit (build, privacy check, release helpers, tests). Today's count is 292 tests; the count only grows.
- Every new `@unchecked Sendable` or `MainActor.assumeIsolated` gets a reason comment. Log errors with `LogText.describe(error)`.
- `CaptureCore` may not import AppKit, Carbon, SwiftUI or Cocoa (enforced from Task 4).
- No new third-party dependencies.
- `git pull --rebase --autostash` before each commit. Commit messages are a subject plus a body, with no AI attribution.

## Review Focus

1. **The pasteboard watcher must still ignore the app's own clipboard writes**, after `selfTypeIdentifier` moves to `PasteboardFilter` (Task 4). Otherwise every copied link would be captured again. Pinned by `PasteboardWatcherTests.ignoresOwnWrites` (Task 4, Step 1).
2. **A shortcut the system refuses at launch must still show the "taken" message**, after the hotkey code moves to `ShortcutController` (Task 6). Pinned by `AppModelTests.refusedShortcutAtLaunchSaysTaken`.
3. **Sign out then sign in quickly must leave live updates on.** The old listener ending must not clear the new one (Task 6, `RealtimeRunner`). Pinned by `AppModelTests.quickSignOutAndInKeepsLive`.
4. **A drop batch, a hotkey copy and remote sync running at once must not lose a record save**, now that they live in three helpers sharing `EngineContext` (Task 5). Pinned by `DropIngestTests.batchCopiesWhileRemoteSyncRuns`.
5. **Saved shortcuts must still decode from existing settings** after `KeyCombo` loses its Carbon constants (Task 4). Pinned by `KeyComboCodingTests.decodesStoredPresetBytes` in `CaptureCoreTests`.

---

### Task 1: App target folders and one type per file

**Files:**
- Move (pure, commit A), all under `mac/Sources/Capture/`:
  - `App/`: `CaptureApp.swift`, `AppModel.swift`, `Updater.swift`
  - `Menu/`: `MenuView.swift`, `CaptureRow.swift`, `LatestCard.swift`, `Components.swift`, `StatusItemDropTarget.swift`
  - `Settings/`: `SettingsView.swift`, `ShortcutRecorder.swift`
  - `Scrolling/`: `ScrollingCapture.swift`, `ScrollingOverlay.swift`, `ScrollingPanel.swift`, `FrameSink.swift`
  - `HUD/`: `HUD.swift`
  - `Design/`: `DesignTokens.swift`
- Split (commit B):
  - `Menu/Components.swift` → `Menu/CaptureImageCache.swift` (the `CaptureImageCache` enum) and `Menu/CaptureRecord+View.swift` (the `extension CaptureRecord`).
  - `Settings/SettingsView.swift` → `SettingsView.swift` (with `SettingsTab` and `SettingsTabBar`), `SettingsBlocks.swift` (`SettingsGrid`, `SettingsRow`, `Hint`), `AccountPane.swift` (with `AccountHeader`), `CapturePane.swift` (with `ExcludedApps` and `AppIcon`), `ShortcutPane.swift`, `GeneralPane.swift`.
- The building blocks change from `private` to `fileprivate`-free internal (plain `struct`), because they are now used across files.

**Interfaces:**
- Produces: the folder layout that Tasks 6 and 9 refer to.

- [ ] **Step 1:** `git mv` each file into its folder. SwiftPM picks up subfolders with no `Package.swift` change.
- [ ] **Step 2:** Run `mac/bin/check.sh`. Expected: `SUMMARY` OK, 292 tests.
- [ ] **Step 3:** Commit A: "Mac: sort the app's source files into folders".
- [ ] **Step 4:** Do the two splits. Only the access level of the moved private views changes.
- [ ] **Step 5:** Run `mac/bin/check.sh`. Expected: OK, 292 tests. `wc -l Sources/Capture/Settings/*.swift` shows every file under 150 lines.
- [ ] **Step 6:** Commit B: "Mac: one view per file in Settings and the menu components".

### Task 2: Shared test support target

**Files:**
- Create the target `mac/Tests/CaptureTestSupport/`. It is a plain `.target` (not a test target) depending on `CaptureCore`, and it never ships.
- Move `Tests/CaptureCoreTests/Fakes.swift` there, split one type per file under `Fakes/`:
  - `Locked.swift`
  - `StubURLProtocol.swift` (with `StubReply` and `RecordedRequest`)
  - `FakeAPI.swift`
  - `MemoryTokenStore.swift`
  - `FakeFetcher.swift`
  - `FakePromise.swift` (with `StalledPromise`)
- Move `Tests/CaptureCoreTests/Fixtures.swift` to `Tests/CaptureTestSupport/Fixtures.swift`.
- Modify `mac/Package.swift`: add `.target(name: "CaptureTestSupport", dependencies: ["CaptureCore"], path: "Tests/CaptureTestSupport")`, and add it as a dependency of `CaptureCoreTests`.
- Change the moved types from internal to `public`, with `public init`s. Test files gain `import CaptureTestSupport`.

**Interfaces:**
- Produces: `CaptureTestSupport`, with `Locked`, `FakeAPI`, `MemoryTokenStore`, `FakeFetcher`, `FakePromise`, `StalledPromise`, `StubURLProtocol` and `Fixtures`. Tasks 3, 4 and 6 add to it.

- [ ] **Step 1:** Run `git mv` for the two files (commit A, a pure move), then make the `Package.swift` change.
- [ ] **Step 2:** Run `mac/bin/check.sh`. Expected: it fails to build, because the moved types are internal to another module. This confirms the move took effect.
- [ ] **Step 3:** Make the types and their used members `public`, and add `import CaptureTestSupport` to the test files that use them.
- [ ] **Step 4:** Run `mac/bin/check.sh`. Expected: OK, 292 tests.
- [ ] **Step 5:** Commit A, with the move and the access changes together, because the move alone doesn't build: "Mac tests: shared fakes and fixtures in a CaptureTestSupport target". Then split `Fakes.swift` into `Fakes/*.swift`, run check (OK, 292), and commit B: "Mac tests: one fake per file".

### Task 3: The engine writes the clipboard through a protocol

**Files:**
- Create `Sources/CaptureCore/Clipboard/ClipboardWriting.swift`.
- Modify `Sources/CaptureCore/Clipboard/ClipboardWriter.swift` (it conforms) and `Sources/CaptureCore/CaptureEngine.swift` (`writer: ClipboardWriting`).
- Create `Tests/CaptureTestSupport/Fakes/RecordingClipboard.swift`.
- Move `ClipboardWriterTests` out of `PasteboardWatcherTests.swift` into `Tests/CaptureCoreTests/ClipboardWriterTests.swift`.
- Modify `CaptureEngineTests.swift` (its harness), `DropIngestTests.swift`, `DeleteCaptureTests.swift` and `RemoteSyncTests.swift`.

**Interfaces:**
- Produces:

```swift
@MainActor public protocol ClipboardWriting: AnyObject {
    /// Bumps on every clipboard write, by anyone.
    var changeCount: Int { get }
    func copyImage(_ png: Data)
    func copyString(_ string: String)
}

@MainActor public final class RecordingClipboard: ClipboardWriting {
    public enum Write: Equatable { case image(Data), string(String) }
    public private(set) var writes: [Write]
    public private(set) var changeCount: Int      // +1 per write, and per userCopied
    public var string: String?                    // last string written (by app or user), nil after an image
    public var png: Data?                         // last image written, nil after a string
    public init()
    /// Something else wrote the clipboard (the user copied).
    public func userCopied(_ string: String)
}
```

- [ ] **Step 1: Pin the writer before the engine stops using it.** In the new `ClipboardWriterTests.swift`, keep `markedAsSelf` and add:

```swift
@Test func eachWriteBumpsChangeCountOnce() {
    // fresh named pasteboard, as in markedAsSelf
    let before = pasteboard.changeCount
    writer.copyString("a")
    #expect(pasteboard.changeCount == before + 1)
    writer.copyImage(Fixtures.encode(Fixtures.blocks(), as: .png))
    #expect(pasteboard.changeCount == before + 2)
}
```

  Run it with `mac/bin/check.sh --filter ClipboardWriterTests`. Expected: PASS. It pins today's behaviour; it isn't new behaviour, so seeing it pass first is right. Note in the ledger that the test passed before any change, as intended.

- [ ] **Step 2: Write `RecordingClipboard` and switch the engine tests' harness to it.**
  - The harness gets `let clipboard = RecordingClipboard()` in place of `pasteboard`, and `clipboardString` becomes `clipboard.string`.
  - Rewrite each clipboard line in these four files:
    - `h.pasteboard.changeCount` becomes `h.clipboard.changeCount`.
    - `h.pasteboard.clearContents(); h.pasteboard.setString(x, forType: .string)` becomes `h.clipboard.userCopied(x)`.
    - A bare `h.pasteboard.clearContents()` becomes `h.clipboard.userCopied("")`.
    - `h.pasteboard.data(forType: .png) == h.png` becomes `h.clipboard.png == h.png`.
    - In `CaptureEngineTests.swift:262`, `h.pasteboard.types?.contains(ClipboardWriter.selfType) == true` becomes `h.clipboard.writes.last == .image(h.png)`. Step 1 covers the marker.
- [ ] **Step 3:** Run `mac/bin/check.sh`. Expected: it fails to build, because `CaptureEngine.init` wants a `ClipboardWriter` and gets a `RecordingClipboard`.
- [ ] **Step 4:** Add `ClipboardWriting`, make `ClipboardWriter` conform, and change the engine's `writer` parameter and property to `ClipboardWriting`.
- [ ] **Step 5:** Run `mac/bin/check.sh`. Expected: OK, 293 tests.
- [ ] **Step 6:** Commit: "Mac: the engine writes the clipboard through ClipboardWriting".

  The body explains that the engine tests now read a recording fake, and that `ClipboardWriterTests` pins the real pasteboard marker and the change count.

### Task 4: CapturePlatform target; CaptureCore without AppKit

**Files:**
- Create the target `Sources/CapturePlatform/`.
- Move to it (commit A, pure):
  - `Hotkey/GlobalHotkey.swift`
  - `Inputs/PasteboardWatcher.swift`
  - `Clipboard/ClipboardWriter.swift`
  - `Inputs/DropReader.swift`
- Split (commit B):
  - `KeyCombo.swift`:
    - Core keeps the struct, `Codable`/`Hashable`, and the presets as numbers with Carbon-name comments (`kVK_ANSI_4 = 0x15`, `kVK_ANSI_S = 0x01`, `controlKey = 0x1000`, `shiftKey = 0x0200`).
    - New `Sources/CapturePlatform/KeyCombo+AppKit.swift` takes `init?(keyCode:flags:)`, `init?(event:)` and `display`.
  - `DropLoader.swift`:
    - Core keeps `PromiseReceiving`, `DropLoader` and `PendingPromise`.
    - New `Sources/CapturePlatform/NSFilePromiseReceiver+Promise.swift` takes the `NSFilePromiseReceiver` conformance and its `@retroactive @unchecked Sendable` line, with its reason comment.
  - `CaptureContext.swift`: `FrontApp.init(_ app: NSRunningApplication)` moves to `Sources/CapturePlatform/FrontApp+AppKit.swift`.
  - `ClipboardWriter.selfTypeIdentifier` moves to `PasteboardFilter.selfTypeIdentifier` in core. `ClipboardWriter.selfType` stays, built from it.
- Create `Sources/CaptureCore/Hotkey/GlobalHotkeyRegistering.swift`. `GlobalHotkey` conforms.
- Remove `import AppKit` from `CaptureEngine.swift` and `CaptureContext.swift` (it keeps CoreGraphics).
- Modify `Package.swift`:
  - `.target(name: "CapturePlatform", dependencies: ["CaptureCore"])`
  - the `Capture` executable depends on `CapturePlatform`
  - `.testTarget(name: "CapturePlatformTests", dependencies: ["CapturePlatform", "CaptureTestSupport"])`
- Move these tests to `Tests/CapturePlatformTests/`: `KeyComboTests`, `PasteboardWatcherTests`, `DropReaderTests`, `ClipboardWriterTests`. `DropLoaderTests` stays in core, because it uses `FakePromise` only.
- Modify `bin/check.sh`: add the "core imports" step after the privacy check.

**Interfaces:**
- Consumes: `ClipboardWriting` (Task 3).
- Produces:

```swift
// CaptureCore
@MainActor public protocol GlobalHotkeyRegistering: AnyObject {
    @discardableResult func register(_ combo: KeyCombo) -> Bool
    func unregister()
}
extension PasteboardFilter { public static let selfTypeIdentifier: String } // "com.meezer.capturesampleimages.self"
// CapturePlatform
extension KeyCombo { public init?(keyCode: UInt32, flags: NSEvent.ModifierFlags); public init?(event: NSEvent); public var display: String }
extension FrontApp { public init(_ app: NSRunningApplication) }
```

- [ ] **Step 1: Failing tests first.**
  - Add `Tests/CaptureCoreTests/KeyComboCodingTests.swift`:

```swift
@Test func decodesStoredPresetBytes() throws {
    // The JSON AppSettings has stored since 1.0.0 for ⌃⇧4 and ⌃⇧S.
    let four = try JSONDecoder().decode(KeyCombo.self, from: Data(#"{"keyCode":21,"modifiers":4608}"#.utf8))
    #expect(four == .controlShift4)
    let s = try JSONDecoder().decode(KeyCombo.self, from: Data(#"{"keyCode":1,"modifiers":4608}"#.utf8))
    #expect(s == .controlShiftS)
}
```

    Before writing it, check the JSON keys against `KeyCombo`'s `Codable` and `AppSettingsTests`, and use the real stored form.
  - Add to `PasteboardWatcherTests` (it moves in commit A):

```swift
@Test func ignoresOwnWrites() // a ClipboardWriter write on the watched pasteboard is never ingested; a plain write is
```

    If an existing test already pins this, name it in the ledger instead of adding a duplicate.
  - Add a check-script test, `mac/bin/test-core-imports.sh`. It copies `bin/check.sh`'s core-imports function onto a temp tree containing `Sources/CaptureCore/X.swift` with `import AppKit`, and expects exit 1. On a clean temp tree it expects exit 0. The test prints one result line, like `test-release.sh`.
  - Run `bin/test-core-imports.sh`. Expected: FAIL, because the function doesn't exist yet. Run `bin/check.sh --filter KeyComboCoding`. Expected: PASS. This pins today's behaviour before the constants change.
- [ ] **Step 2:** Add the core-imports function to `bin/check.sh`:

```
grep -rlE '^\s*(@preconcurrency\s+)?import\s+(AppKit|Carbon|SwiftUI|Cocoa)\b' Sources/CaptureCore
```

  The step fails, listing the files, if this finds any. Call it from check, and from `test-core-imports.sh` by sourcing a shared function in `bin/lib.sh`. Run `bin/test-core-imports.sh`. Expected: PASS.
- [ ] **Step 3: Commit A (pure moves, new target).** Run `git mv` for the four whole files, and move the four test files. Then update `Package.swift`, and add `import CapturePlatform` where the app and the tests now need it. Run `bin/check.sh`. Expected: the build still fails on the files that are not split yet, or the core-imports step fails listing `KeyCombo`, `DropLoader`, `CaptureContext` and `CaptureEngine`. Both are fine at this point. Commit A only when the build passes. If it can't, fold A into B and record a ledger ruling that the pure move couldn't build alone.
- [ ] **Step 4: Commit B.** Do the splits listed under Files, add `GlobalHotkeyRegistering`, and move `selfTypeIdentifier`. Run `bin/check.sh`. Expected: OK, the core-imports step reports "CaptureCore imports no AppKit, Carbon, SwiftUI or Cocoa", and there are about 296 tests.
- [ ] **Step 5:** Commit: "Mac: CaptureCore without AppKit; adapters in CapturePlatform". The body lists what moved, and the new check step.

### Task 5: Engine helpers

**Files:**
- Create in `Sources/CaptureCore/Engine/`:
  - `HUDMessages.swift`
  - `EngineContext.swift`
  - `DropBatcher.swift`
  - `LinkCopier.swift` (with `LinkCopy` and `CopyKind`)
  - `RemoteSync.swift`
- Move `CaptureEngine.swift` into `Engine/`, in its own pure-move commit first.
- Test: `Tests/CaptureCoreTests/DropIngestTests.swift` (one new test).

**Interfaces:**
- Produces:

```swift
public enum HUDMessage { /* the same constants, moved verbatim */ }
extension CaptureEngine { public typealias HUDMessage = CaptureCore.HUDMessage }

/// What the helpers share with the engine. CaptureEngine conforms.
@MainActor protocol EngineContext: AnyObject {
    var records: [CaptureRecord] { get }
    var signedIn: Bool { get }
    var settings: AppSettings { get }
    var store: LocalStore { get }
    var queue: UploadQueue { get }
    var api: CaptureAPI { get }
    var writer: ClipboardWriting { get }
    var now: Date { get }
    func announce(_ message: String)
    func reload() async
    func ingestRemote(_ data: Data, remote: RemoteCapture) async   // the remote-add path the engine owns today
}

@MainActor final class DropBatcher { init(context: EngineContext); func ingestDropped(...) async /* same signature as the engine's */; func expire() async; func settle() async }
@MainActor final class LinkCopier { init(context: EngineContext); func copy(_ kind: CopyKind, id: UUID) async; func copyImage(_ id: UUID) async; func startHotkeyFeedback(_ id: UUID) async; func hotkeyDeadlinePassed(_ id: UUID) async; func recordDidChange(_ record: CaptureRecord) async }
@MainActor final class RemoteSync { init(context: EngineContext, settle: @escaping @Sendable (Duration) async -> Void); func apply(_ event: RealtimeEvent) async; func catchUp() async; func waitForRemoteWork() async }
```

  `ingestRemote` is a guide. The builder may cut `EngineContext` down to what the helpers really use, and should record a ledger ruling if its shape differs.
- The engine keeps:
  - `records`, `hudMessage`, `hudMessageID`, `signedIn`, `inFlight`
  - `ingest`, `reload`, `announce`, `save`, `delete`, `search`
  - one-line forwarders for every public method that moved

  `@ObservationIgnored` stays on each moved property. Moved state goes into the helper that owns it.
- [ ] **Step 1:** Run `git mv Sources/CaptureCore/CaptureEngine.swift Sources/CaptureCore/Engine/`, check (OK), and commit as a pure move.
- [ ] **Step 2: Write the Review Focus 4 test.** In `DropIngestTests`, add `batchCopiesWhileRemoteSyncRuns`:
  - Drop two images.
  - While they upload, apply a `capture.created` from elsewhere through `engine.apply`.
  - Finish the uploads.
  - Expect the clipboard to hold both drop links joined by `\n`, and `engine.records.count == 3`.

  Run it. Expected: PASS, because this pins today's behaviour. If it fails, that is a real bug today: stop and bring it to Pete.
- [ ] **Step 3:** Move `HUDMessage`. Run check. Expected: OK.
- [ ] **Step 4:** Extract `DropBatcher`, then `LinkCopier`, then `RemoteSync`, running `bin/check.sh` after each. Expected: OK, the same count each time.
- [ ] **Step 5:** Run `wc -l Sources/CaptureCore/Engine/*.swift`. Expected: `CaptureEngine.swift` is 250 lines or fewer, and every helper is under 250.
- [ ] **Step 6:** Commit: "Mac: CaptureEngine delegates to DropBatcher, LinkCopier and RemoteSync". The body says every engine test passed unchanged.

### Task 6: Testable AppModel with AccountSession, RealtimeRunner and ShortcutController

**Files:**
- Create in `Sources/Capture/App/`:
  - `AppDependencies.swift`
  - `AppModel+Live.swift`
  - `AccountSession.swift`
  - `RealtimeRunner.swift`
  - `ShortcutController.swift`
  - `SystemServices.swift` (protocol plus the live type)
- Modify `App/AppModel.swift` and `App/CaptureApp.swift` (`AppModel.live()`).
- Create `Sources/CaptureCore/Realtime/RealtimeListening.swift`. `RealtimeClient` conforms.
- Create the test target `Tests/CaptureTests/`: `AppModelTests.swift`, plus a `Fakes/` folder for the app-level fakes (`FakeSystem`, `FakeHotkey`, `FakeRealtime`, `FakeFolderWatcher`).
- Modify `Package.swift`: `.testTarget(name: "CaptureTests", dependencies: ["Capture", "CaptureTestSupport"])`.

**Interfaces:**
- Consumes: `GlobalHotkeyRegistering` and `ClipboardWriting` (Tasks 3 and 4), `KeyCombo.display` (CapturePlatform), and the engine (Task 5).
- Produces:

```swift
// CaptureCore
public protocol RealtimeListening: Sendable {
    func run(onEvent: @escaping @Sendable (RealtimeEvent) async -> Void,
             onConnect: @escaping @Sendable (_ isReconnect: Bool) async -> Void) async
}
// Capture (app target)
@MainActor protocol SystemServices: AnyObject {
    func frontApp() -> FrontApp?
    func open(_ url: URL)
    func appURL(bundleID: String) -> URL?
    var screenCaptureAllowed: Bool { get }
    var launchAtLogin: Bool { get set }      // SMAppService; failures logged inside
    var computerName: String { get }
    func onWake(_ handler: @escaping @MainActor () -> Void)
    func screenshotSettings() -> ScreenshotSettings
}
@MainActor protocol FolderWatching: AnyObject { func start() -> Bool; func stop() }
@MainActor protocol ClipboardWatching: AnyObject { func start() }    // PasteboardWatcher conforms

struct AppDependencies {
    let settings: AppSettings
    let tokens: TokenStoring
    let api: CaptureAPI
    let store: LocalStore
    let queue: UploadQueue
    let engine: CaptureEngine
    let system: SystemServices
    let makeClipboardWatcher: (@escaping (Data) -> Void) -> ClipboardWatching
    let makeFolderWatcher: (URL, Date, @escaping @Sendable (URL) -> Void) -> FolderWatching
    let makeHotkey: (@escaping () -> Void) -> GlobalHotkeyRegistering
    let makeRealtime: () -> RealtimeListening
    let interactiveCapture: () async -> URL?
    let startScrollingCapture: () -> Void
    let startTimers: Bool          // false in tests: no 60 s folder refresh timer
}

extension AppModel { static func live() -> AppModel }     // today's init() graph, moved verbatim
init(dependencies: AppDependencies)                        // AppModel

/// Every Task the model and its pieces start goes through this, so tests can wait.
func track(_ work: @escaping @MainActor () async -> Void)
func waitForIdle() async                                   // internal; awaits tracked work until none is left
```

- `AccountSession` owns:
  - `account`, `signInError`, `signingIn`
  - `signIn`, `signOut`, `loadAccount`, `signOutIfTokenRevoked`, `refreshAccountIfStale`, `signInMessage`
- `RealtimeRunner` owns `start()`, `stop()`, `isOn`, and the realtime-ID guard against an old listener ending.
- `ShortcutController` owns:
  - `hotkeys`, `shortcutMessages`, `shortcutUnavailable`
  - `combo(for:)`, `setHotkey`, `pause`, `resume`, `registerSaved()`, `takenMessage`
- `AppModel` keeps its current properties and methods for the views, each forwarding to its piece, so no view changes.
- `ScrollingCapture` keeps being built in `live()`. The model only sees `startScrollingCapture`.

- [ ] **Step 1: Check that a test target can import the executable.**
  - Add `Tests/CaptureTests/ProbeTests.swift` with `@testable import Capture` and one `#expect(ShortcutAction.allCases.count == 2)`.
  - Run `swift test --filter ProbeTests`. Expected: PASS.
  - If it fails to link because of `@main`, use the fallback:
    1. Create a library target `CaptureApp` holding everything except `App/CaptureApp.swift`.
    2. Keep the executable `Capture` with `CaptureApp.swift` only, depending on `CaptureApp`.
    3. Point the tests at `CaptureApp`.

    Record which one was used as a ledger ruling. Delete the probe file afterwards.
- [ ] **Step 2: Write `AppModelTests` against `init(dependencies:)`.**
  - It doesn't compile yet; that is the red step.
  - Build the model from fakes through `AppModelTests.make(...)`. Call `await model.waitForIdle()` before each expectation.
  - The tests, with their exact expectations:
    - `signInSuccessShowsAccountAndStartsLive`: `FakeAPI` signs in `("tok", verified: true)`. Expect `account == Account(email: "a@example.com", verified: true)`, `tokens.read() == "tok"`, `liveUpdatesOn == true`, and `FakeRealtime.runs == 1`.
    - `signInWrongPasswordSaysSo`: API throws `.invalidLogin`. Expect `signInError == "That email and password don't match an account."`, `account == nil`, and `liveUpdatesOn == false`.
    - `signInKeychainFailureMentionsExtraDevice`: a `MemoryTokenStore` whose writes throw (add `public var failWrites = false` to it in Task 2's support target). Expect `signInError` to contain `"remove the extra device under Devices on sampleimages.com"`.
    - `signOutStopsLive`: signed in, then `signOut()`. Expect `liveUpdatesOn == false`, `tokens.read() == nil`, and `FakeRealtime.cancelled == true`.
    - `quickSignOutAndInKeepsLive`: sign in, sign out, sign in. The first `FakeRealtime` run then returns. Expect `liveUpdatesOn == true`.
    - `revokedTokenSignsOutAndSays`: the queue reports signed out, and `me()` throws `.unauthorized`. After a record change, expect `account == nil` and `engine.hudMessage == "Signed out. Sign in again to upload."`.
    - `togglePauseFlipsSetting`
    - `folderWatchOffStopsWatcher`: `setFolderWatch(.on)` gives `folderWatching == true`. `setFolderWatch(.off)` gives `FakeFolderWatcher.stopped == true` and `folderWatching == false`.
    - `setHotkeyTakenKeepsOld`: `FakeHotkey` refuses `⌘K`. Expect `shortcutMessage(for: .capture) == "⌘K is taken by another app. Choose another shortcut in Settings."`, and that the settings still hold the old combo.
    - `setHotkeyClashWithOtherAction`: setting the scrolling combo to the capture combo gives `"⌃⇧4 is already the capture shortcut."`.
    - `refusedShortcutAtLaunchSaysTaken`: `FakeHotkey` refuses everything at launch. Expect `shortcutUnavailable == AppModel.takenMessage(.controlShift4)`.
    - `confirmDeleteFailureKeepsConfirmation`: `FakeAPI.deleteCapture` throws. Expect `confirmingDelete != nil` and `deleteFailed == true`. On success, expect `confirmingDelete == nil`.
    - `retryRequeues`: a failed record gets `retry(id)`. Expect its status to be `.queued` or `.uploading`.
  - Copy strings from the current code, not from this plan, if they differ. The code is the reference.
- [ ] **Step 3:** Run `swift test --filter AppModelTests`. Expected: a compile failure (`init(dependencies:)` doesn't exist).
- [ ] **Step 4:** Add `RealtimeListening`, `SystemServices` with `LiveSystem`, `AppDependencies`, `AppModel.live()` and `init(dependencies:)`. Then extract `AccountSession`, `RealtimeRunner` and `ShortcutController`. Route every `Task {}` in the model and its pieces through `track`.
- [ ] **Step 5:** Run `mac/bin/check.sh`. Expected: OK, about 309 tests, including all 13 `AppModelTests`. `wc -l Sources/Capture/App/AppModel.swift` is under 250.
- [ ] **Step 6:** Run `mac/bin/build.sh --install` to build and install. Then check by hand, through the menu only (Pete is signed out; don't sign in):
  - the menu opens;
  - Settings opens on each tab;
  - the shortcut recorders show their combos.
- [ ] **Step 7:** Commit: "Mac: AppModel built from AppDependencies, with AccountSession, RealtimeRunner, ShortcutController and tests".

### Task 7: Stitcher split

**Files:**
- Create in `Sources/CaptureCore/Image/Stitch/`:
  - `StitchFrame.swift` (with `StitchOutcome`)
  - `BandMatcher.swift`
  - `ChromeMeasure.swift`
  - `Stitcher+Output.swift`
- Move `Stitcher.swift` and `StitchFeatures.swift` into `Stitch/`, as a pure move first.

**Interfaces:**
- Produces, all internal:
  - `struct BandMatcher`: built from the two frames' rows and features. Holds `same`, `sameShape`, `isUnchanged`, `isUniform`, `bandConsensus`, `bandOffset`, `correlation` and `mask(for:_:)`.
  - `struct ChromeMeasure`: holds `placement`, `halfDrawn`, `measureChrome`, `strictChrome` and `overlapAgrees`.
  - `Stitcher` keeps the state machine and calls both.
  - The builder chooses the exact stored inputs, as long as neither struct holds a reference to `Stitcher`.
- [ ] **Step 1:** Pure move into `Stitch/`. Run check (OK) and commit.
- [ ] **Step 2:** Extract `StitchFrame` and `StitchOutcome`, then the output extension, then `BandMatcher`, then `ChromeMeasure`. Run `bin/check.sh --filter Stitch` after each. Expected: every `StitcherTests` and `StitcherRealFramesTests` test passes, with none skipped.
- [ ] **Step 3:** Run `bin/check.sh` (OK) and `wc -l Sources/CaptureCore/Image/Stitch/*.swift`. Expected: `Stitcher.swift` is under 400 lines.
- [ ] **Step 4:** Commit: "Mac: Stitcher split into frame handling, band matching, chrome measurement and output".

### Task 8: Test hygiene

**Files:** the test files under `mac/Tests/`.

- [ ] **Step 1: Do the deferred Mac findings** from the pre-publication review (`.superpowers/sdd/2026-12-18-public-client-repos/findings.md`):
  - **`APIClient.swift` was counted at 11 types.** It has 3 at top level, `CaptureAPI`, `Envelope` and `APIClient`; the rest are private response shapes nested in `APIClient`. Move the nested shapes, which only decode responses, to `API/APIClient+Responses.swift` as a `private`-to-module extension. If they are each used by a single method, leave them where they are and record a ledger ruling.
  - **`StitcherRealFramesTests` prints.** It is gated, which is fine, but add a comment saying why the prints are there and what gates them.
  - **Mac `"ssh user@host"` fixtures:** check that none is left (Task 4 of the public-repos plan replaced them).
  - **Any test that can't fail:** for each Mac suite whose assertions only check a fake's own output, break the code under test locally and confirm the test fails. Fix the ones that don't fail, then restore the code.
- [ ] **Step 2:** Run `bin/check.sh --filter <suite>` after each fix.
- [ ] **Step 3:** Move `CaptureEngineTests`' harness, used by four suites, to `Tests/CaptureTestSupport/EngineHarness.swift`.
- [ ] **Step 4:** Run `bin/check.sh`. Expected: OK. Commit: "Mac tests: hygiene fixes from the pre-publication review".

### Task 9: Docs, release 1.0.10

**Files:**
- `mac/CLAUDE.md`: the layout section, the targets, the core-imports rule, `AppModel.live()`, and the test targets.
- `mac/README.md`: its architecture paragraph, if there is one.
- `mac/PUBLIC-DOCS.txt` and `windows/PUBLIC-DOCS.txt`: add the design and the two plans.
- The progress page `docs/progress/index.html`.

- [ ] **Step 1:** Update the docs. Run `bin/test-public-export.sh`. Expected: all pass. Run `bin/public-scan.sh . --tree-only mac windows`. Expected: clean.
- [ ] **Step 2:** Run the final review (below) before the release.
- [ ] **Step 3:** Run `mac/bin/release.sh 1.0.10` with the notes "Internal restructuring; no visible change." Expected: the SUMMARY shows the dmg notarized, the appcast updated and `latest.json` at 1.0.10.
- [ ] **Step 4:** Commit and push. Publish the progress page.

## Final review

After Task 8, run these agents in parallel, each told REPORT ONLY:
- architecture-review
- design-consistency
- code-organization-naming
- swift-code-reviewer
- swift-static-analysis

They review the whole diff from this plan's first commit. Check every finding against the code. Apply them in one pass, with a test first for anything that changes behaviour. Then Task 9.
