# Structural refactors before the client repos go public — design

Date: 2026-12-21. Status: draft, for Pete's approval.

## Why

The Mac and Windows apps are about to be published as `sampleimages-mac` and
`sampleimages-windows` (design: `2026-12-18-public-client-repos-design.md`). Those
repos are meant to show disciplined AI-assisted engineering. The review that ran
before publishing found code that works and is tested, but is hard to read: two
600–700-line engines, app models that do everything, a Mac core library that
depends on AppKit, and a Windows share exe that compiles files out of the app's
folder. Pete chose to fix the structure first and publish second, so the public
history shows the code in a good state.

Pete's decisions:

- **Depth B:** tidy what a reader sees, and also fix the architecture.
- **Approach 2:** one design for both apps, with the same shapes and names. I
  carry out the Mac plan here. The Windows agent carries out a Windows plan
  that I write, and builds and tests it on its own machine.

## Goals

1. A reader can open either repo and find each job in a file named for it,
   with nothing over about 350 lines except the Stitcher's algorithm core.
2. The two apps have the same shape: the same piece names, the same split
   between core and platform, and the same tests in the same places.
3. Mac `CaptureCore` imports no AppKit or Carbon. It can be read, and tested,
   as plain logic.
4. The Mac `AppModel` gets tests, like the Windows one already has.
5. Windows `Capture.Share` stops compiling files out of `Capture.App`.

## Non-goals

- No change in behaviour, UI, wording, API calls or stored data. Every
  existing test keeps passing. Where a test changes, it changes only its imports
  or how it builds the object it tests, never what it checks. One named
  exception, in §3: the engine tests stop reading the real pasteboard and read a
  recording fake instead, and the pasteboard checks they made move to new
  `ClipboardWriterTests`. Together the two sets check the same things as before.
- No renames from the root CLAUDE.md never-rename list (bundle ID, `Capture*`
  code names and namespaces, Velopack ID, `Capture.exe`, data folders).
- No new features and no new dependencies.
- No performance work (items deferred in the review stay deferred).

## Anti-goals

- A refactor that has to be taken on trust. Each step is either a pure file
  move or a code change covered by tests that were green before it and after it.
- Splitting files just to hit a line count. Each piece has to be a real job
  that can be named in one line.
- History that git can't follow. Pure moves go in commits of their own, so
  `git log --follow` and the public export keep each file's history.

## Approaches considered

1. **Façade engine plus helpers (chosen).** `CaptureEngine` keeps its public
   methods, and tests keep calling it. Behind it, focused helpers each own one
   job. Small risk, and existing tests guard every step.
2. **Replace the engine with separate services that the app model wires
   together.** Cleaner in theory, but every engine test would have to be
   rewritten, so for a while the change would have no safety net. Rejected.
3. **Tidy only (move files, split views), leave the architecture.** Cheapest,
   but it leaves AppKit in the core and the Mac app model untested, which are the
   things a reviewer of the public repo would notice. Pete chose B, not this.

## The design (my calls throughout, unless marked as Pete's)

### 1. Engine: a façade with three helpers (both apps)

`CaptureEngine` stays the single entry point, with the same public methods
and events. It keeps the record list, ingest, delete and search: the code
every other piece shares. Three helpers, internal to the core library, take
the rest:

| Piece | Job | Moves from the engine (Mac names; Windows uses the C# equivalents) |
|---|---|---|
| `DropBatcher` | Groups dropped images into batches, expires and settles them, announces the result | `ingestDropped`, `expireDropBatches`, `settleDropBatches` and their state |
| `LinkCopier` | The copy buttons and the hotkey's link feedback: picks what to copy, fetches a fresh remote record when a link has expired, writes the clipboard, runs the copy deadline | `copyImage/URL/ShareURL/AIPaste`, `copy`, `freshRemote`, `startHotkeyFeedback`, `hotkeyDeadlinePassed`, `copyExistingForHotkey`, `clearCopyDeadline`, and the copy part of `recordDidChange` |
| `RemoteSync` | Captures made on other devices: applies realtime events, catches up, adds, refreshes and removes remote records, tracks in-flight work | `apply`, `catchUp`, `waitForRemoteWork`, `track`, `hasRecord`, `addRemote`, `refreshRemote`, `removeRemote`, `dropRemoteCopies` |

- The helpers reach the engine's shared state through one small internal
  interface, `EngineContext`: records, `save`, `announce`, settings, api, store.
  This avoids each helper holding a back-pointer to the whole engine.
- The engine's public methods forward to the helpers in one line each.
- The Mac's nested `CaptureEngine.HUDMessage` moves to `HUDMessages.swift`
  (Windows already has `HudMessages.cs`). For source compatibility,
  `CaptureEngine.HUDMessage` stays as a typealias.
- `LinkCopy` and `CopyKind` move into `LinkCopier`'s file.
- Tests: the existing `CaptureEngineTests`, `DropIngestTests`, `RemoteSyncTests`
  and `DeleteCaptureTests` stay as they are and must pass unchanged. No new
  helper-level tests are needed, because the engine tests already cover the
  behaviour; a helper test is added only if a plan step finds a path the engine
  tests can't reach.
- The engine should end up under about 250 lines on both platforms.

### 2. App model: three pieces plus the model (both apps)

`AppModel` stays what the views bind to: the same properties and actions. It
gives three jobs to pieces it owns:

| Piece | Job |
|---|---|
| `AccountSession` | Sign in and out, load the account, refresh it when stale, sign out when the token is revoked, the extra-device hint in the error text |
| `RealtimeRunner` | Starts and stops the live-updates loop on sign-in and sign-out, and reports `liveUpdatesOn` |
| `ShortcutController` (Mac) / `SnipCoordinator` (Windows) | Mac: registers, pauses and resumes hotkeys, stores combos, reports shortcut messages. Windows: the hotkey-to-Snipping-Tool flow (`snipFront`, `snipExpiry`, `SnipSession`) |

The names differ on the last row because the jobs differ: the Mac has several
recordable shortcuts, and Windows has one hotkey that drives Snipping Tool.

**Mac:**

- `AppModel.init()` currently builds the whole object graph. That moves to
  `AppModel.live()`, a static factory in `AppModel+Live.swift`.
- The model gets an `init(dependencies: AppDependencies)`.
  `AppDependencies` is a struct holding the settings, token store, API, store,
  queue, engine, clipboard writer, pasteboard watcher, folder watcher,
  scrolling capture starter, hotkey factory, launch-at-login, front-app
  provider and a `now` clock. Every field is required. Tests build one from
  fakes.
- Platform things the model touches directly today (`NSWorkspace`,
  `SMAppService`, `NSPasteboard`) go behind small protocols defined in the app
  target, so tests can swap them.
- **Waiting in tests.** The model starts many `Task {}`s (start, sign-in,
  account load, delete, retry, realtime). It gets the same seam the engine
  already has with `waitForRemoteWork`. Every task the model starts goes
  through one `track(_:)` helper, and an internal `waitForIdle() async` awaits
  the ones still running. Views never call it. Nothing else about the model's
  API changes.
- **New `AppModelTests`** in a new test target, `CaptureTests`, that does
  `@testable import Capture`. They cover: sign-in success and failure (including
  the extra-device hint), sign-out stopping realtime, a revoked token signing
  out, the pause toggle, the folder-watch mode, setting a hotkey (taken and
  free), retry, and the delete confirmation flow.
- Fallback if SwiftPM won't let a test target import the executable target: move
  everything except `CaptureApp.swift` (`@main`) into a library target,
  `CaptureApp`, which the executable and the tests both depend on. The plan's
  first Mac task tries the import and picks one.

**Windows:**

- The 16-parameter constructor with optional defaults becomes
  `AppModel(AppServices services, Action<Action> post)`.
- `AppServices` is a record with three groups: `Core` (settings, tokens, api,
  store, queue, engine, fetcher, time), `Inputs` (clipboard, folder, context,
  hotkey, snips) and `Background` (realtime, updates).
- Every service that is always present today becomes a required member.
- The four that can be missing (realtime, hotkey, snips, updates) stay
  nullable members of `Background` and `Inputs`, with no default value. The
  caller has to pass `null` explicitly.
- No null-objects, because a `NoRealtime` would need a new interface on the
  sealed `RealtimeClient`. It could also change when "live updates" reads as
  off. Today `if (realtime is null) return;` is the behaviour, and it stays.
- `updates: null` still falls back to `DevBuildUpdates`, as now.
- `AppModelTests` change only how they build the model, through one helper
  (`TestServices.Build(...)`), not what they check.

### 3. Mac targets: a core with no UI framework

New target layout:

| Target | Contains | Imports |
|---|---|---|
| `CaptureCore` | Engine and helpers, API, store, queue, realtime, settings, image work (normalizer, analyzer, Stitcher), formatters, filters, protocols | Foundation, CoreGraphics, ImageIO, Vision, os, Security |
| `CapturePlatform` (new) | AppKit and Carbon adapters: `GlobalHotkey`, the AppKit parts of `KeyCombo`, `PasteboardWatcher`, `ClipboardWriter`, `DropReader`, `DropLoader` with its `NSFilePromiseReceiver` conformance, the `NSRunningApplication` parts of `CaptureContext` | CaptureCore, AppKit, Carbon |
| `Capture` | The app: SwiftUI views, `AppModel`, scrolling capture, updater | all of the above, Sparkle |

What changes in each of the 8 core files that import AppKit:

- **`CaptureEngine`**: uses no AppKit type. Drop the import. It writes the
  clipboard through a new `ClipboardWriting` protocol in core.
- **`ClipboardWriter`**: becomes the `CapturePlatform` implementation of
  `ClipboardWriting`. `selfTypeIdentifier` stays in core, on `PasteboardFilter`,
  which already uses it to skip the app's own writes. `ClipboardWriter` reads it
  from there.
- **`KeyCombo`**: the value type (key code and modifier numbers, `Codable`)
  and its two presets stay in core. The presets are written as plain numbers,
  with a comment naming the Carbon constant each one stands for. The `NSEvent`
  initializers and `display` (the table of about 70 key names) move to an
  extension in `CapturePlatform`. Only the app uses `display`; core never does.
  `KeyComboTests` moves to `CapturePlatformTests` with them.
- **`GlobalHotkey`**: moves whole to `CapturePlatform`, behind a core
  protocol, `GlobalHotkeyRegistering`.
- **`PasteboardWatcher`**: moves to `CapturePlatform`. Its filtering logic
  already lives in core's `PasteboardFilter`.
- **`DropReader`, `DropLoader`**: the pasteboard reading moves to
  `CapturePlatform`. The batching and file-loading logic, and the
  `PromiseReceiving` protocol, stay in core.
- **`CaptureContext`**: `FrontApp` and the window-list and script logic stay in
  core. `FrontApp.init(NSRunningApplication)` moves to a `CapturePlatform`
  extension.

Then:

- `bin/check.sh` gains a step that fails if any file in
  `Sources/CaptureCore` imports AppKit, Carbon, SwiftUI or Cocoa. It is a
  deny-list. Core's other imports (CryptoKit, UniformTypeIdentifiers,
  Observation, Darwin, and those in the table) are fine.
- Tests split to match the targets:
  - `CaptureCoreTests` has no AppKit.
  - `CapturePlatformTests` holds `KeyComboTests`, `PasteboardWatcherTests`,
    `DropReaderTests`, `DropLoaderTests` and a new `ClipboardWriterTests`.
  - `CaptureTests` holds the new `AppModelTests`.
- **Engine tests and the clipboard (the one exception to "tests change only
  how they build things").** Today `CaptureEngineTests`, `DropIngestTests`,
  `DeleteCaptureTests` and `RemoteSyncTests` build the engine with a real
  `NSPasteboard`. They check `changeCount` and the app's own type marker.
  - They switch to `RecordingClipboard`, a fake `ClipboardWriting` that
    records each write: its kind, contents and count. Each pasteboard check
    becomes the same check against the fake.
  - The new `ClipboardWriterTests` pin what was checked through the real
    pasteboard: each write sets the self-type marker, and bumps `changeCount`
    once.
  - The plan does this in two steps. First the writer tests are added and
    seen green against today's code. Then the engine tests are switched, so
    the coverage never has a gap.

### 4. Windows: a shared library for the two exes

- A new class library, `src/Capture.Shared/Capture.Shared.csproj`, targets
  `net10.0-windows10.0.19041.0` and references Capture.Core.
- It takes the 8 files `Capture.Share.csproj` now links from
  `Capture.App/Platform`: `DataFolder`, `FileLogSink`, `ISharedData`,
  `ShareHandoff`, `ShareInbox`, `ShareReceiver`, `ShareFlow`,
  `BreakawayProcess`.
- `Capture.App` and `Capture.Share` both reference it. The `<Compile Include>`
  links go.
- Namespaces stay as they are, so no `using` lines change.
- Build settings:
  - The library sets `AllowUnsafeBlocks`, because `BreakawayProcess` uses
    `[LibraryImport]`.
  - It has `InternalsVisibleTo` for `Capture.App.Tests`, as `Capture.App` has
    today.
  - `Capture.App.Tests` references it, because `ShareTests`,
    `ShareHardeningTests` and `FileLogSinkTests` stay where they are.
- The share package's identity rule still holds: only `Capture.Share.exe`
  carries the manifest identity, and a library carries none.
  `windows/CLAUDE.md` and `API-CHANGES.md` item 4 stay true; check the Velopack
  pack and the share packaging script still pick up the right files.

### 5. Tidying what a reader sees (both apps)

- **Mac `Sources/Capture` gets folders:** `App/` (CaptureApp, AppModel and its
  pieces, Updater), `Menu/` (MenuView, CaptureRow, LatestCard, Components,
  StatusItemDropTarget), `Settings/`, `Scrolling/` (ScrollingCapture,
  ScrollingOverlay, ScrollingPanel, FrameSink), `HUD/`, and `Design/`
  (DesignTokens). This mirrors Windows' `UI/`, `ViewModels/` and `Platform/`.
  It is a pure move, in its own commit.
- **One main type per file:**
  - Mac `Components.swift`: `CaptureImageCache` and the `CaptureRecord` view
    extension get their own files.
  - `SettingsView.swift` (426 lines) splits into `SettingsView` plus the tab
    bar and building blocks, and one file per pane: Account, Capture,
    Shortcut, General.
  - Windows `SettingsViewModel` (377 lines) splits the same way, as partial
    classes, one per tab.
  - `SettingsWindow.xaml` stays one file: XAML splitting would add
    UserControls and resource plumbing for little reading gain. That is my
    call.
- **Stitcher (858 lines):**
  - `StitchFrame` and `StitchOutcome` move to their own file.
  - The band matching (`same`, `sameShape`, `isUnchanged`, `isUniform`,
    `bandConsensus`, `bandOffset`, `correlation`, `mask`) moves to
    `BandMatcher`, a struct with no state beyond its inputs.
  - Chrome measurement (`placement`, `halfDrawn`, `measureChrome`,
    `strictChrome`, `overlapAgrees`) moves to `ChromeMeasure`.
  - Image output (`image`, `pngData`, `preview`, `rebuildPreview`,
    `makeImage`) moves to an extension in `Stitcher+Output.swift`.
  - `Stitcher.swift` keeps the frame state machine (`add`, `handle`, `hold`,
    `settle`, `take`, `place`).
  - `StitcherTests` and `StitcherRealFramesTests` pass unchanged. That is the
    whole safety net, and it is a good one: 738 lines of tests plus real
    frames.
  - The Stitcher is Mac-only; Windows uses Snipping Tool.
- **Test hygiene:**
  - `Fakes.swift` and `Fakes.cs` split into one file per fake, in a
    `Fakes/` folder.
  - On Windows, `Capture.App.Tests.csproj` stops linking
    `..\Capture.Core.Tests\Fakes.cs`. The fakes move to a small test-support
    library, `tests/Capture.TestSupport`, that both test projects reference.
    This is the same fix as item 4: no compiling another project's files.
  - The test-hygiene items deferred in the review ledger
    (`.superpowers/sdd/2026-12-18-public-client-repos/findings.md`) are done
    where they touch files this work already moves.
  - Test names follow each platform's existing convention.

## Order of work and history

- **Mac**, one plan and many small commits:
  1. Pure moves into folders.
  2. The target split, with the AppKit adapters.
  3. The engine helpers.
  4. The app model pieces, with the new tests.
  5. Settings and Stitcher splits.
  6. Test hygiene.
- `bin/check.sh` is green after every commit.
- **Windows**, a separate plan for the Windows agent, in the same order where
  it applies:
  1. Capture.Shared.
  2. Engine helpers.
  3. App model pieces and `AppServices`.
  4. SettingsViewModel partials.
  5. Test hygiene.
- `bin/check.ps1` is green locally, and CI is green on both architectures,
  after each push.
- Pure-move commits contain no content edits beyond namespace or `import`
  lines, so git detects the renames.
- Releases afterwards: Mac 1.0.10 (I do it), Windows 1.0.4 (the agent does it).
  Release notes say "internal restructuring, no visible change".
- This design and both plans are added to `mac/PUBLIC-DOCS.txt` and
  `windows/PUBLIC-DOCS.txt`. Then the public-repos plan resumes at Task 6.

## Constraints

- Swift 6 strict concurrency. Each new type states its isolation; `@MainActor`
  where the engine is today.
- Every new `@unchecked Sendable` or `assumeIsolated` needs a reason comment
  (existing rule).
- The logging rules (`LogText.describe`, the privacy check) apply to any
  moved line.
- C#: .NET 10, nullable on, warnings as errors as today. xUnit v3.
- The Windows code can only be built on Windows. The Windows plan has to be
  complete enough for the agent to follow without me.
- `git pull --rebase --autostash` before every commit, since both sides push
  to main.

## Left to the builder

- Exact helper member signatures, and whether `EngineContext` is a protocol
  or a small class, per platform idiom.
- File names inside the new folders, as long as they follow the type names.
- Whether a moved private member becomes `internal` or is passed in.
- Which test-hygiene items from findings.md are in reach.
