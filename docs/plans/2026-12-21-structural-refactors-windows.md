# Structural refactors (Windows) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restructure the Windows app the same way as the Mac app: one job per file, a shared library for the two exes, and an `AppModel` built from grouped services. Behaviour does not change.

**Architecture:**
- `CaptureEngine` stays a façade over `DropBatcher`, `LinkCopier` and `RemoteSync`.
- A new `Capture.Shared` library holds the files `Capture.App` and `Capture.Share` both compile.
- `AppModel` takes an `AppServices` record. Three pieces own its jobs: `AccountSession`, `RealtimeRunner` and `SnipCoordinator`.
- A `Capture.TestSupport` project holds the fakes, so no test project compiles another's files.

**Tech Stack:** .NET 10, C#, WPF, xUnit v3 on Microsoft.Testing.Platform, Velopack.

**Spec:** `docs/specs/2026-12-21-structural-refactors-design.md`. Read it first; the Mac plan, `2026-12-21-structural-refactors-mac.md`, is the sister plan and uses the same names.

**Who runs this:** the agent on the Windows PC, from `windows/CLAUDE.md`. It builds and tests locally with `windows\bin\check.ps1`, pushes, and checks that CI passes on x64 and arm64.

## Global Constraints

- No change in behaviour, UI, wording, API calls, stored data or packaging output.
- An existing test changes only its `using` lines or how it builds the object it tests, never what it checks.
- Never rename: namespaces `Capture.*`, `Capture.exe`, `Capture.Share.exe`, the Velopack package ID and channels, the data folder, the Run-key value, and the share package identity.
- Only `Capture.Share.exe` carries the share package identity (its `app.manifest`). The new library has no manifest. API-CHANGES.md item 4 must stay true.
- Pure-move commits contain only moves, plus project-file and `using` lines. Content changes go in separate commits.
- `bin\check.ps1` passes locally before every push. CI passes on both architectures after every push.
- Nullable stays on and warnings stay errors.
- `git pull --rebase --autostash` before each commit. The Mac session also pushes to main. Commit messages are a subject plus a body, with no AI attribution.

## Review Focus

1. **The share flow must still work end to end** once its files come from `Capture.Shared`:
   - a share from the Windows share sheet lands in the inbox;
   - it is handed to a running `Capture.exe` over the pipe;
   - it is ingested.

   Pinned by the existing `ShareTests` and `ShareHardeningTests`, which must still run against the library. They are not removed or skipped. Task 6 includes a hand check with a real share.
2. **The packaging output must not change.** The Velopack pack and `packaging/share` must contain the same files as before, plus `Capture.Shared.dll`. Pinned by the file-list comparison in Task 1, Step 5.
3. **Without realtime, live updates must still read as off.** `AppServices.Background.Realtime == null` behaves as `null` does today. Pinned by `AppModelTests.NoRealtimeLeavesLiveOff` (Task 3).
4. **A quick sign-out and sign-in must keep live updates on** after `RealtimeRunner` is extracted. Pinned by the existing `QuickSignOutAndInKeepsLive`, unchanged.
5. **A snip cancelled while paused must still pause the clipboard again** after `SnipCoordinator` is extracted. Pinned by the existing snip-expiry tests in `AppModelTests` (find them by `snipExpiry`/`SnipSession`). If none covers the paused case, add `SnipCancelledWhilePausedRepauses` before extracting.

---

### Task 1: Capture.Shared library

**Files:**
- Create `src/Capture.Shared/Capture.Shared.csproj` with:
  - `TargetFramework net10.0-windows10.0.19041.0`
  - `RootNamespace Capture.App` (the namespaces stay as they are)
  - `AssemblyName Capture.Shared`
  - `AllowUnsafeBlocks true` (`BreakawayProcess` uses `[LibraryImport]`)
  - `RuntimeIdentifiers win-x64;win-arm64`
  - a `ProjectReference` to Capture.Core
  - `<InternalsVisibleTo Include="Capture.App.Tests" />`
  - no manifest and no `ApplicationIcon`
- Move these files from `src/Capture.App/Platform/` to `src/Capture.Shared/`:
  - `DataFolder.cs`
  - `FileLogSink.cs`
  - `ISharedData.cs`
  - `ShareHandoff.cs`
  - `ShareInbox.cs`
  - `ShareReceiver.cs`
  - `ShareFlow.cs`
  - `BreakawayProcess.cs`
- Modify:
  - `src/Capture.App/Capture.App.csproj`: add a reference to Capture.Shared.
  - `src/Capture.Share/Capture.Share.csproj`: remove the eight `<Compile Include ... Link="Shared\...">` lines and their comment, and add a reference to Capture.Shared.
  - `tests/Capture.App.Tests/Capture.App.Tests.csproj`: add a reference to Capture.Shared.
  - `Capture.slnx`: add the project.
- Check `bin/release.ps1`, `bin/sign.ps1` and the share packaging step for file lists that need `Capture.Shared.dll`.

**Interfaces:**
- Produces: the `Capture.Shared` assembly. Its types keep their namespaces, so no `using` lines change anywhere.

- [ ] **Step 1:** Before changing anything, record the current output file lists:
  - Run `bin\release.ps1`'s pack step in a dry or local mode (or `dotnet publish` both exes as release does).
  - Save `dir /s /b` of each publish folder to `%TEMP%\before-*.txt`.
  - If release has no local mode, publish both projects with the same arguments `release.ps1` uses.
- [ ] **Step 2:** Run `git mv` for the eight files, then make the project-file edits.
- [ ] **Step 3:** Run `bin\check.ps1`. Expected: it passes with the same test count as before. `ShareTests`, `ShareHardeningTests` and `FileLogSinkTests` run and pass.
- [ ] **Step 4:** Check that `internal` members the app still uses across the boundary compile. If one doesn't, make it `public` only if it is used from `Capture.App`; otherwise it stays internal. Record a ledger ruling for each one made public.
- [ ] **Step 5:** Publish again and compare the file lists. Expected: the same files, plus `Capture.Shared.dll` (and its `.pdb` if pdbs are shipped) in both outputs. Neither the `Capture.exe` nor the `Capture.Share.exe` manifest has changed (compare with `mt.exe -inputresource` or by extracting with the SDK tool `release.ps1` uses).
- [ ] **Step 6:** Commit: "Windows: Capture.Shared library for the files both exes compile". The body says the share identity stays only on `Capture.Share.exe`. Push, and wait for CI to pass on both architectures.

### Task 2: Engine helpers

**Files:**
- Create in `src/Capture.Core/Engine/`:
  - `EngineContext.cs`
  - `DropBatcher.cs`
  - `LinkCopier.cs` (with `HotkeyCopies` and the copy kinds)
  - `RemoteSync.cs`
- Move `CaptureEngine.cs` and `HudMessages.cs` into `Engine/` first, as a pure move. The namespace stays `Capture.Core`.

**Interfaces:**
- Produces:

```csharp
/// What the helpers share with the engine. CaptureEngine implements it explicitly.
internal interface IEngineContext
{
    IReadOnlyList<CaptureRecord> Records { get; }
    bool SignedIn { get; }
    AppSettings Settings { get; }
    LocalStore Store { get; }
    UploadQueue Queue { get; }
    ICaptureApi Api { get; }
    IClipboardWriter Writer { get; }
    TimeProvider Time { get; }
    void Announce(string message);
    void RaiseRecordsChanged();
}
internal sealed class DropBatcher(IEngineContext ctx)  { /* IngestDroppedAsync(... same signature), ExpireDropBatches(), settle logic, dropBatches, dropTimers */ }
internal sealed class LinkCopier(IEngineContext ctx)   { /* CopyAsync(kind,id), CopyImageAsync, hotkey feedback, HotkeyDeadlinePassedAsync, RecordDidChange copy part, hotkeyWaiting, hotkeyTimers */ }
internal sealed class RemoteSync(IEngineContext ctx, Func<TimeSpan, Task> settle) { /* ApplyAsync, CatchUpAsync, WaitForRemoteWorkAsync, remoteWork, deletedRemote, fetchingRemote, downloads, BeforeRemoteSave */ }
```

  The builder may narrow `IEngineContext` to what the helpers really use. Record a ledger ruling if its shape differs.
- The engine keeps:
  - the constants
  - `Records`, `SignedIn`, the events, `inFlight`, `gate`
  - capture ingest, `ReloadAsync`, `Announce`, save, delete and `Search`
  - one-line forwarders for every public or internal member that moved, so tests reach `ExpireDropBatches` and `BeforeRemoteSave` as before.

  Locking: anything a helper's state shared with the engine under `gate` keeps sharing the same `gate`, passed through the context. Don't add a second lock around state that one lock covers today.
- [ ] **Step 1:** Pure move into `Engine/`. Run check (passes, same count). Commit.
- [ ] **Step 2: Write the cross-helper test.** In `DropTests` (or `RemoteSyncTests`), add `BatchCopiesWhileRemoteSyncRuns`:
  - Drop two images.
  - While they upload, apply a `capture.created` from elsewhere.
  - Finish the uploads.
  - Expect the clipboard writer to hold both drop links joined by a newline, and `Records.Count == 3`.

  Run it. Expected: it passes, because this pins today's behaviour. If it fails, that is a real bug today: stop and report it in `API-CHANGES.md` for the Mac session.
- [ ] **Step 3:** Extract `DropBatcher`, then `LinkCopier`, then `RemoteSync`, running `bin\check.ps1` after each. Expected: it passes with the same count each time, and no existing test changes.
- [ ] **Step 4:** Check the line counts. Expected: `CaptureEngine.cs` is 250 lines or fewer, and each helper is under 250.
- [ ] **Step 5:** Commit: "Windows: CaptureEngine delegates to DropBatcher, LinkCopier and RemoteSync". Push, and wait for CI to pass.

### Task 3: AppModel from AppServices; AccountSession, RealtimeRunner and SnipCoordinator

**Files:**
- Create in `src/Capture.App/Model/`:
  - `AppServices.cs`
  - `AccountSession.cs`
  - `RealtimeRunner.cs`
  - `SnipCoordinator.cs`
- Move `AppModel.cs` into `Model/` first, as a pure move. The namespace stays the same.
- Modify `App.xaml.cs` (the composition root) and `tests/Capture.App.Tests/AppModelTests.cs` (its builder only).
- Create `tests/Capture.App.Tests/TestServices.cs`.

**Interfaces:**
- Produces:

```csharp
public sealed record AppServices(AppServices.CoreServices Core, AppServices.InputServices Inputs, AppServices.BackgroundServices Background)
{
    public sealed record CoreServices(AppSettings Settings, ITokenStore Tokens, ICaptureApi Api, LocalStore Store, UploadQueue Queue,
        CaptureEngine Engine, IRemoteImageFetcher Fetcher, TimeProvider Time);
    public sealed record InputServices(IClipboardSource Clipboard, IScreenshotFolder Folder, IContextReader Context,
        IGlobalHotkey? Hotkey, ISnipLauncher? Snips);
    public sealed record BackgroundServices(RealtimeClient? Realtime, IUpdateSource? Updates);
}
public AppModel(AppServices services, Action<Action> post)   // replaces the 16-parameter constructor

// tests/Capture.App.Tests/TestServices.cs
internal static class TestServices
{
    /// Today's AppModelTests defaults, in one place. Named arguments override each piece.
    public static AppServices Build(Harness h, IContextReader? context = null, RealtimeClient? realtime = null,
        IGlobalHotkey? hotkey = null, ISnipLauncher? snips = null, IUpdateSource? updates = null);
}
```

- Every service that is always present today is required (non-nullable) in its record.
- `Hotkey`, `Snips`, `Realtime` and `Updates` stay nullable, with no default value: callers write `null` explicitly. `Updates: null` still falls back to `DevBuildUpdates`.
- `post` is required. Tests pass `a => a()`, which today's default does.
- `AccountSession` owns:
  - `SignInAsync`, `SignOut`, `LoadAccountAsync`, `SignOutIfTokenRevokedAsync`, `RefreshAccountIfStaleAsync`, `OnResumeAsync`'s account part
  - `SignInMessage`, `TokenSaveFailed`, `SetSignedIn`
- `RealtimeRunner` owns:
  - `StartRealtime`, `StopRealtimeAsync`, `SetLive`
  - `realtimeGate`, `realtimeRun`, `realtimeLoop`
  - the `if (realtime is null) return;` guard, unchanged
- `SnipCoordinator` owns:
  - `OnHotkeyPressed`, `SetHotkey`, `SuspendHotkey`, `ResumeHotkey`, `TakenNotice`
  - `snipFront`, `snipExpiry`, `snip` (`SnipSession`)
- `AppModel` keeps every public member the view models and `App.xaml.cs` use, each forwarding to its piece, so no view model changes. It also keeps capture ingest, drops and shares, `Fire`, the tray state and `Start`/`StopAsync`.

- [ ] **Step 1:** Pure move into `Model/`. Run check (passes). Commit.
- [ ] **Step 2: Write the failing tests first.**
  - Change `AppModelTests`' builder (around line 78) to `new AppModel(TestServices.Build(h, context: ..., realtime: realtime, ...), a => a())`.
  - Add `NoRealtimeLeavesLiveOff`: build with `realtime: null`, sign in, and expect `LiveUpdatesOn == false` (use the real property name).
  - Add `SnipCancelledWhilePausedRepauses` if Review Focus 5 found it missing.
  - Run `bin\check.ps1`. Expected: a build failure, because the `AppModel(AppServices, Action<Action>)` constructor doesn't exist yet.
- [ ] **Step 3:** Add `AppServices`, the new constructor and `App.xaml.cs`'s construction. Then extract `AccountSession`, `RealtimeRunner` and `SnipCoordinator`.
- [ ] **Step 4:** Run `bin\check.ps1`. Expected: it passes. Every existing `AppModelTests` test passes unchanged except for the builder line, along with the new ones. `AppModel.cs` is under 300 lines.
- [ ] **Step 5:** Run the app (`dotnet run --project src\Capture.App`) and check:
  - the tray icon appears;
  - the flyout opens;
  - Settings opens on all four tabs;
  - the hotkey still opens Snipping Tool.

  Sign in only with the test account in `credentials\capture-test-account.txt`, and sign out after.
- [ ] **Step 6:** Commit: "Windows: AppModel built from AppServices, with AccountSession, RealtimeRunner and SnipCoordinator". Push, and wait for CI to pass.

### Task 4: SettingsViewModel partials and UI folders

**Files:**
- `src/Capture.App/ViewModels/SettingsViewModel.cs` (377 lines) becomes `partial` and is split:
  - `SettingsViewModel.cs`: shared state, the constructor and the tab selection
  - `SettingsViewModel.Account.cs`
  - `SettingsViewModel.Capture.cs`
  - `SettingsViewModel.Shortcut.cs`
  - `SettingsViewModel.General.cs`

  Match the four tabs `SettingsWindow.xaml` shows.
- `SettingsWindow.xaml` stays one file (design §5).

- [ ] **Step 1:** Split the file. CommunityToolkit.Mvvm source generators work across partial files; keep `[ObservableProperty]` fields in the file of the tab that owns them.
- [ ] **Step 2:** Run `bin\check.ps1`. Expected: it passes, and `SettingsViewModelTests` is unchanged. Each partial is under 150 lines.
- [ ] **Step 3:** Commit: "Windows: SettingsViewModel split by tab". Push.

### Task 5: Capture.TestSupport and test hygiene

**Files:**
- Create `tests/Capture.TestSupport/Capture.TestSupport.csproj`: a class library, not a test project. It has the same TFM as the tests, and references Capture.Core and the `Microsoft.Extensions.TimeProvider.Testing` package if the fakes use it.
- Move `tests/Capture.Core.Tests/Fakes.cs` and `Fixtures.cs` there, split one type per file under `Fakes/`:
  - `StubReply.cs` (with `RecordedRequest`)
  - `StubHandler.cs`
  - `Json.cs`
  - `Samples.cs`
  - `FakeApi.cs`
  - `FakeNormalizer.cs`
  - `FakeAnalyzer.cs`
  - `FakeWriter.cs`
  - `FakeContext.cs`
- Modify both test `.csproj` files: reference `Capture.TestSupport`, and remove the two `<Compile Include="..\Capture.Core.Tests\..." Link=...>` lines from `Capture.App.Tests.csproj`.
- Add the project to `Capture.slnx`.

- [ ] **Step 1:** Run `git mv` for the two files into the new project, and make the project edits. Run check. Expected: it passes with the same count. The fakes are already `public`; if any isn't, make it public.
- [ ] **Step 2:** Commit A: "Windows tests: shared fakes in Capture.TestSupport". Then split into one type per file, run check (passes), and commit B: "Windows tests: one fake per file".
- [ ] **Step 3: Work the deferred Windows test-hygiene findings** from the pre-publication review. The line numbers are from commit a7414dc; find each by name if it has moved.
  - **Tests that can't fail:**
    - `InstallHooksTests.cs:51-60`
    - `HudTests.cs:57`
    - `ImageAnalyzerTests.cs:40-49`
    - `AppIconArtTests.cs:36-50`

    For each: break the code it covers locally, confirm it still passes (the finding), fix the test so it fails, restore the code, and confirm it passes.
  - **Mac-only skip stubs, 14 in total:**
    - `FolderWatcherTests.cs:68,177-185`
    - `CaptureContextTests.cs:43-44,149-150`
    - `ImageNormalizerTests.cs:105-109`
    - `DropTests.cs:325`

    Delete them. They test nothing on Windows.
  - **Mac-port names, renamed to say what they test on Windows:**

    | Old name | New name |
    |---|---|
    | `KeychainRoundTrip` | `CredentialManagerRoundTrip` |
    | `UsesTheMacsTargetByDefault` | by what it checks |
    | `CurrentReadsThisMac` | `CurrentReadsThisPc` |
    | `IgnoresFilesOlderThanSince` | keep it if accurate |
    | `GarbageThrows` | `NotAnImageThrows` |
    | `TiffBecomesPNG` | `TiffBecomesPng` |
    | `ReadsImageFileURL` | `ReadsImageFileUri` |
    | `UnknownBrowserNil` | `UnknownBrowserGivesNull` |

    Also rename the classes: `PasteboardWatcherTests` → `ClipboardListenerTests`, and `ImageNormalizerTests` → `WicImageNormalizerTests`. Renames are moves: rename the file in its own commit.
  - **Timing:**
    - `RemoteSyncTests.cs:195,246` and `UploadQueueTests.cs:148-150,249`: replace real sleeps with `FakeTimeProvider` advances, or widen the bounds the way the Mac fixed its timing tests (long fake delays, wide bounds).
    - `Fixtures.cs:16`: replace `UtcNow` with a fixed time.
  - **Cleanup:** temp folders are removed in `finally`, or in a `Dispose` that guards `Directory.Delete` with try/catch.
  - **Names:**
    - `RemoteSyncTests.cs:288` uses an `XXXX` token name; give it a real one.
    - `SmokeTests`: delete if trivial, or give it a real assertion.
    - Test helpers go in `Capture.TestSupport`.
  - **One type per file in production code** (design §5):
    - Split `Drops.cs`, `Context.cs`, `Imaging.cs`, `CaptureStatus.cs`, `Log.cs`, `Converters.cs` and `Monitors.cs` so each file holds one main type.
    - Small private helper types may stay with their user.
    - Move `SnipSession` from `Hotkey/` to `Model/`, next to `SnipCoordinator`. It stays in Capture.Core if the App model needs it there; then use `Core/Snip/`.
    - Each move goes in its own commit.

  Run check after each group.
- [ ] **Step 4:** Commit: "Windows tests: hygiene fixes from the pre-publication review". Push, and wait for CI to pass.

### Task 6: Docs, review, release 1.0.4

- [ ] **Step 1:** Update `windows/CLAUDE.md`: the layout (`Capture.Shared`, `Engine/`, `Model/`, `Capture.TestSupport`), the `AppServices` composition, and the shared-library rule that replaces the `<Compile Include>` note. Update `windows/README.md`'s architecture section if it names these files.
- [ ] **Step 2: Final review.** Run these agents in parallel, each REPORT ONLY:
  - architecture-review
  - design-consistency
  - code-organization-naming
  - csharp-code-reviewer
  - csharp-static-analysis

  They review the diff from this plan's first commit. They are defined in `.claude/agents/`; if they aren't registered as agent types, run general-purpose agents told to follow those files. Check each finding against the code. Apply them in one pass, with a failing test first for anything that changes behaviour.
- [ ] **Step 3:** Hand check with a real share:
  1. Install the locally built package as release does.
  2. Share an image from Photos or File Explorer to SampleImages.
  3. Confirm it appears in the flyout and uploads, signed in to the test account.
  4. Delete the test capture afterwards.
- [ ] **Step 4:** Release 1.0.4 the usual way (`bin\release.ps1`), with the notes "Internal restructuring; no visible change."
- [ ] **Step 5:** Add a line to `docs/API-CHANGES.md` asking the Mac session to publish windows-v1.0.4 (as was done for 1.0.3). Commit and push.
