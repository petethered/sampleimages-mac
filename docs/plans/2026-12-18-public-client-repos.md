# Public client repos: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Review and clean the Mac and Windows clients, then publish each as a public GitHub repo
(`sampleimages-mac`, `sampleimages-windows`) with real, scrubbed history, the agent workflow docs,
READMEs and CI badges, refreshed by one script at every release.

**Architecture:** The private monorepo stays the source. `bin/publish-public-repos.sh` clones it
from GitHub into scratch, runs git-filter-repo per client (paths from `PUBLIC-DOCS.txt`, renames,
mailmap, text and message replacements from a gitignored scrub list, tag renames), runs a scan gate,
checks the public head is an ancestor of the new one, and only then pushes.

**Tech Stack:** bash, git-filter-repo, gh, GitHub Actions (macOS and Windows runners), Swift 6 /
SwiftPM (Swift Testing), .NET 10 / WPF.

**Spec:** docs/specs/2026-12-18-public-client-repos-design.md

## Global Constraints

- Creating the GitHub repos, making them public, and any force push each need Pete's explicit go. Repos are created **private** first.
- Never echo or log the private values the scrub removes; the scrub list lives in the gitignored `credentials/`.
- Authors and committers → "Peter Azuolas" + Pete's GitHub noreply address (from `gh api user`).
- LICENSE text: "Copyright © 2026 Peter Azuolas. All rights reserved."
- Public tags: `mac-vX.Y.Z` / `windows-vX.Y.Z` → `vX.Y.Z`; the other client's tags never ship.
- Signing details (MEEZER LLC (9D9QLD669R), Azure signing endpoint/account/profile) stay.
- The private repo's own CI (root `.github/workflows/windows.yml`) is not changed.
- Never-rename list (root CLAUDE.md "Hosts and names") holds in code and docs.
- Commits: subject + body, no AI attribution; `git pull --rebase --autostash` before each commit.
- Script output: verbose and coloured through `mac/bin/lib.sh`-style helpers (cyan/green/yellow/red), figlet banner if present, ending `===== SUMMARY (paste back to Claude) =====`.
- Review agents are REPORT ONLY, model sonnet, tools Read, Grep, Glob, Bash.

## Review Focus

1. A private value that appears in a form the scrub list didn't anticipate (URL-encoded, split across a line, in a binary fixture, in a tag message) → the gate must still stop the push.
2. A Windows commit pushed between two exports, or a doc newly added to PUBLIC-DOCS.txt → the second export is a fast-forward of the first (no force push).
3. A run with the scrub list missing or empty → the script refuses, never exports unscrubbed.
4. A release tag not yet on origin → that client is skipped with a warning; the other still runs.
5. A rename in history (a file that lived elsewhere before moving under `mac/` or `windows/`) → its earlier history is either kept consistently or dropped consistently between runs.

Tests for 1–4 are in Task 5; 5 is checked in Task 5's scratch run review.

---

### Task 1: Review agents and the full review

**Files:**
- Create: `.claude/agents/swift-code-reviewer.md`, `.claude/agents/swift-static-analysis.md`, `.claude/agents/csharp-code-reviewer.md`, `.claude/agents/csharp-static-analysis.md`
- Modify: `CLAUDE.md` (Review section)

**Interfaces:**
- Produces: four agent names used by Task 2 and by every later plan's final review; a findings list in the ledger (`.superpowers/sdd/2026-12-18-public-client-repos/progress.md`).

- [ ] **Step 1: Write the four agents**, modelled on `.claude/agents/php-code-reviewer.md` and `php-static-analysis.md` (same frontmatter shape, REPORT ONLY paragraph, Scope, project rules, the same Output block with Critical 🔴 / Important 🟠 / Suggestions 🟡, file:line, how confirmed, no praise). Scope: the diff given, or a named file list when one is given (first run: whole areas).
  - swift-code-reviewer rules: read `CLAUDE.md`, `mac/CLAUDE.md`; Swift 6 concurrency (actor isolation, `@MainActor` UI, `Sendable`, `@unchecked Sendable` / `nonisolated(unsafe)` only with a stated reason); never log secrets, tokens, OCR text, window titles or URLs; Keychain and permission handling; the never-rename list; scripts verbose through `bin/lib.sh`; general quality (error paths, force unwraps/`try!`, dead code, duplication, naming consistency across files, comments that lie).
  - swift-static-analysis steps: `mac/bin/check.sh`; `swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warn-concurrency` into a scratch build path; `xcrun swift-format lint -r Sources Tests`; triage each as real / false positive / style-only (summarise style counts by rule, don't list every one).
  - csharp-code-reviewer rules: read `windows/CLAUDE.md`, `windows/docs/API.md`, `windows/docs/BEHAVIOR.md`; async/await and WPF dispatcher threading, `async void` only on event handlers, `IDisposable`/`CancellationToken` use; the logging rule; API contract matches API.md; never-rename list; general quality as above.
  - csharp-static-analysis steps: `gh run list --workflow windows.yml -L 5`, `gh run view <id> --log-failed` for the newest failure, read `Directory.Build.props` analyzer settings; triage the failure to a cause in the code or the runner.
- [ ] **Step 2: Add them to root `CLAUDE.md` "Review"**: when Swift changed add swift-code-reviewer + swift-static-analysis; when C#/XAML changed add csharp-code-reviewer + csharp-static-analysis.
- [ ] **Step 3: Run the full review** in one message, all in parallel, each REPORT ONLY:
  swift-code-reviewer ×2 (split: `mac/Sources/CaptureCore/` | `mac/Sources/Capture/` + `mac/bin/`), swift-static-analysis ×1, csharp-code-reviewer ×2 (split: `windows/src/Capture.Core` + tests | the WPF app project + `windows/bin/`), csharp-static-analysis ×1, plus general-purpose agents briefed as architecture-review, design-consistency, code-organization-naming over both clients (3). Total 9.
- [ ] **Step 4: Verify every finding** against the code (read the cited lines). Ledger each as `Finding <id>: <file:line> — <verdict: real | false | style> — <fix planned>`.
- [ ] **Step 5: Commit** the agents and CLAUDE.md: `Review agents for the Mac and Windows apps`.

### Task 2: One fix pass

**Files:** decided by Task 1's verified findings.

- [ ] **Step 1:** For each real Critical/Important finding that changes behaviour: write the failing test (Swift Testing in `mac/Tests/…`; xUnit in `windows/tests/…`), run it and see it fail, fix, see it pass. Findings that don't change behaviour (naming, dead code, comments) are fixed directly. Suggestions: fix the cheap ones; ledger the rest as deferred.
- [ ] **Step 2:** Fix the cause of the failed private Windows CI run found by csharp-static-analysis.
- [ ] **Step 3: Verify:** `mac/bin/check.sh` → SUMMARY OK. Windows: push, then `gh run watch` on the private Windows CI → success (C# can't be built here).
- [ ] **Step 4: Commit** per area (`Mac: fixes from the full review`, `Windows: fixes from the full review`) with what changed in the body.

### Task 3: The scan gate

**Files:**
- Create: `bin/public-lib.sh` (shared helpers: colours, banner, summary, `load_scrub_list`)
- Create: `bin/public-scan.sh`
- Create: `bin/test-public-export.sh` (tests for Tasks 3 and 5)
- Create (gitignored, not committed): `credentials/public-scrub.txt`

**Interfaces:**
- Produces: `bin/public-scan.sh <repo-dir> [--tree-only <path>...]` → exit 0 clean, exit 1 with lines `HIT <kind> <commit7|-> <path|message|tag> <pattern-name>`; never prints matched text. `credentials/public-scrub.txt` format = git-filter-repo `--replace-text` format (`literal==>replacement`, `regex:…==>…`), one `# name: <pattern-name>` comment before each rule; the scanner uses the left sides plus its built-in generic patterns.

- [ ] **Step 1: Write failing tests** in `bin/test-public-export.sh` (builds throwaway repos under `$TMPDIR`):
  - `scan_clean_repo_passes`: repo with ordinary files → exit 0.
  - `scan_finds_literal_in_old_commit`: a scrub-list value added then deleted two commits later → exit 1, one HIT naming that commit and path.
  - `scan_finds_value_in_commit_message` and `scan_finds_value_in_tag_message`.
  - `scan_never_prints_value`: output of the above contains no scrub-list value.
  - `scan_generic_patterns`: `/Users/tester/x`, `a@b-Mac-mini.example`, `(an OpenSSH private-key header)` each → HIT; `SUPublicEDKey` value in an Info.plist → no HIT.
  - `scan_refuses_missing_list`: no scrub list → exit 2, message "scrub list missing".
  - `scan_tree_only`: `--tree-only mac windows` checks just the working tree of those paths.
- [ ] **Step 2:** Run `bin/test-public-export.sh` → FAIL (scanner missing).
- [ ] **Step 3: Implement** `public-scan.sh`: blobs via `git rev-list --all --objects | git cat-file --batch`, messages via `git log --all --format=%H%x00%B`, tags via `git for-each-ref refs/tags --format=…%(contents)`; match with `grep -F -f` / `grep -E -f` from generated pattern files in a `mktemp -d` that's deleted on exit.
- [ ] **Step 4:** Write `credentials/public-scrub.txt` with the spec's list (Pete's emails and username, home paths, the SSH host, key and credentials paths, notary profile, test account address, the CLAUDE.md personal-account lines, server folder paths, database IP, invite code) and neutral stand-ins (`user@example.com`, `~/`, `release-host`, `<ssh-key>`, `<notary-profile>`, `test@example.com`, `/srv/app`, `<db-host>`, `<invite-code>`).
- [ ] **Step 5:** Run tests → PASS.
- [ ] **Step 6: Commit** `bin/public-lib.sh`, `bin/public-scan.sh`, `bin/test-public-export.sh`: `Scan gate for the public repos`.

### Task 4: Clean the current tree, READMEs, LICENSEs, public CI

**Files:**
- Modify: `mac/bin/release.sh` (HOST, KEY, NOTARY_PROFILE from env, else from `../credentials/release.env`; stop with a clear message if neither), `mac/CLAUDE.md`, `mac/Tests/CaptureCoreTests/Fakes.swift`
- Modify: `windows/bin/setup.ps1`, `windows/bin/live-cleanup.ps1`, `windows/CLAUDE.md`, `windows/docs/API-CHANGES.md`, `windows/docs/API.md`, `windows/docs/SETUP.md`, `windows/tests/Capture.Core.Tests/Fakes.cs`
- Create: `mac/README.md`, `mac/LICENSE`, `mac/PUBLIC-DOCS.txt`, `mac/ci/mac.yml`; `windows/LICENSE`, `windows/PUBLIC-DOCS.txt`
- Replace: `windows/README.md`
- Modify: `windows/ci/windows.yml` (paths for the repo root; header comment: "public copy; keep in step with .github/workflows/windows.yml in the private repo"), root `.github/workflows/windows.yml` (matching comment only)
- Create (gitignored): `credentials/release.env`

- [ ] **Step 1: Failing check:** `bin/public-scan.sh . --tree-only mac windows` → exit 1 (lists the files above).
- [ ] **Step 2:** Clean each file: fixtures use `user@example.com` / `test@example.com` / `/Users/tester`; docs say "the test account (see credentials/)" without the address; CLAUDE.md personal-account lines become "Use only the test account; never a personal one"; scripts read host and key from `credentials/release.env` / env. Keep `../credentials/` as a folder reference only where it names no file holding a secret value. Add to `mac/bin/test-release.sh` a case: `release.sh` with no env and no `release.env` stops with "release settings missing" before doing anything.
- [ ] **Step 3:** `bin/public-scan.sh . --tree-only mac windows` → exit 0; `mac/bin/check.sh` → SUMMARY OK.
- [ ] **Step 4:** Write `PUBLIC-DOCS.txt` files with the spec's "What ships" lists (paths in the private repo, one per line, `#` comments allowed; this plan and the design included in both).
- [ ] **Step 5:** Write READMEs per the spec's README order. Screenshot: an existing PNG from `web/public/` art, copied into `mac/docs/` / `windows/docs/`. Badges: `https://github.com/petethered/sampleimages-mac/actions/workflows/mac.yml/badge.svg` (and `-windows/…/windows.yml`). "How this was built" links to `CLAUDE.md`, `docs/specs/2026-12-15-scrolling-capture-design.md` + `docs/plans/2026-12-15-scrolling-capture.md` (Mac) and the Windows phase plans + `docs/BEHAVIOR.md` (Windows). LICENSE: the Global Constraints text plus "No licence is granted to copy, modify or distribute this code."
- [ ] **Step 6:** `mac/ci/mac.yml`: `macos-26` (or the newest macOS runner with Xcode 26), `swift build` + `swift test` from the repo root, `CI=true`. Tests that can't run on a hosted runner get `.disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "needs <permission>")` only after Task 6 shows them failing there.
- [ ] **Step 7: Commit** in three commits (Mac cleanup + release env; Windows cleanup; READMEs/LICENSEs/PUBLIC-DOCS/CI). Then give Pete the Windows-agent prompt (pull; what changed; new commits must pass `bin/public-scan.sh . --tree-only windows`).

### Task 5: The export script

**Files:**
- Create: `bin/publish-public-repos.sh`
- Modify: `bin/test-public-export.sh`, `.gitignore` (`.public-export/`)

**Interfaces:**
- Consumes: `bin/public-scan.sh`, `bin/public-lib.sh`, `credentials/public-scrub.txt`, `<client>/PUBLIC-DOCS.txt`.
- Produces: `bin/publish-public-repos.sh <mac|windows|all> [--source <git-url-or-path>] [--out <dir>] [--push] [--force]`. Default source: the private repo's origin URL; default out: `.public-export/<client>`. Without `--push` it stops after the gate and prints the summary (commits, tags, files, newest public commit). `--force` only matters with `--push` and is required when the public head isn't an ancestor.

- [ ] **Step 1: Failing tests** in `bin/test-public-export.sh`, against a synthetic monorepo fixture (`mac/`, `windows/`, `api/`, `docs/specs/x.md`, PUBLIC-DOCS.txt, tags `mac-v1.0.0`, `windows-v1.0.0`, a scrub list in a temp credentials dir via `PUBLIC_SCRUB=<path>`):
  - `export_keeps_only_listed_paths`: mac export has `Sources…` at root and `docs/specs/x.md`; no `api/`, no `windows/`.
  - `export_rewrites_authors`: every author/committer = `Peter Azuolas <noreply>` (noreply from `PUBLIC_NOREPLY` env in tests).
  - `export_replaces_text_and_messages`: planted value in a file and a commit message → stand-in.
  - `export_renames_tags`: mac export has `v1.0.0`, no `windows-v1.0.0`, no `mac-v1.0.0`.
  - `export_is_deterministic`: two exports → identical head hash.
  - `export_fast_forwards_after_new_commit`: export, then add a commit under `windows/` and a commit creating a new doc listed in PUBLIC-DOCS.txt, export again → old head is an ancestor of the new head.
  - `export_refuses_without_scrub_list` → exit 2, nothing in out dir.
  - `export_gate_blocks_push`: a value missing from the replacements but in a scan pattern → exit 1, push not attempted (bare "public" remote unchanged).
  - `export_skips_client_without_tag`: windows fixture with no tag → warning, exit 0, mac still exported.
  - `export_needs_force_when_not_ancestor`: change a replacement, re-export with `--push` → exit 1 "history would be rewritten; rerun with --force after Pete's go"; with `--force` → pushed.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3: Implement.** Per client: `git clone --mirror <source>` into scratch; `git filter-repo --force --paths-from-file <generated> --path-rename <client>/: --path-rename docs/specs/:docs/specs/ --path-rename docs/plans/:docs/plans/ (the `ci/<name>.yml` → `.github/workflows/<name>.yml` rename listed before the `<client>/:` one) --mailmap <generated> --replace-text <scrub> --replace-message <scrub> --tag-rename <client>-v:v`; then delete any tag not starting `v`; drop refs except `main` and tags; run the gate; compare with the public remote (`git ls-remote`); push `main` and tags. Generated files go in a `mktemp -d` removed on exit. PUBLIC-DOCS.txt is read from the source's `main` at export time.
- [ ] **Step 4:** Run → PASS. Then run for real without `--push`: `bin/publish-public-repos.sh all` → both pass the gate. Check Review Focus 5 by comparing `git log --follow` of two moved files against the private repo.
- [ ] **Step 5: Pete reviews** `.public-export/mac` and `.public-export/windows` (file tree, `git log`, READMEs). Stop for his go.
- [ ] **Step 6: Commit** `Export script for the public repos`.

### Task 6: Create the repos private and push (needs Pete's go)

- [ ] **Step 1:** `gh repo create petethered/sampleimages-mac --private --description "SampleImages for Mac: every screenshot becomes a link"` and the same for `-windows` (description: "SampleImages for Windows: …"). Add each as the export's public remote (`PUBLIC_REMOTE_MAC`, `PUBLIC_REMOTE_WINDOWS` in `credentials/release.env`, or flags).
- [ ] **Step 2:** `bin/publish-public-repos.sh all --push` → SUMMARY OK.
- [ ] **Step 3:** `gh run watch` both → success. A Mac test that fails only on the runner gets the CI disable from Task 4 Step 6; re-export.
- [ ] **Step 4:** Pete looks at both repos on GitHub. Stop for his go to make them public.

### Task 7: Make them public (needs Pete's go)

- [ ] **Step 1:** `gh repo edit petethered/sampleimages-mac --visibility public --accept-visibility-change-consequences`; same for Windows. Set topics (`swift`, `macos`, `screenshot`, `claude-code` / `csharp`, `wpf`, `windows`, `claude-code`) and homepage `https://sampleimages.com`.
- [ ] **Step 2:** Signed out (`curl -sI`), both repo pages and badge SVGs return 200.

### Task 8: Hook into the releases, docs, progress

**Files:**
- Modify: `mac/bin/release.sh` (last step: `../bin/publish-public-repos.sh mac --push`, warn but don't fail the release if it stops), `web/bin/publish-windows.sh` (same for `windows`), root `CLAUDE.md` (a "Public repos" paragraph: what ships, the script, the scan rule), `mac/CLAUDE.md` and `windows/CLAUDE.md` (new commits must pass `bin/public-scan.sh . --tree-only <client>`), `mac/bin/test-release.sh` (case: release calls the export step).
- [ ] **Step 1:** Failing test case in `mac/bin/test-release.sh` → FAIL; wire the call; → PASS; `mac/bin/check.sh` → OK.
- [ ] **Step 2:** Final review pass over the whole plan's diff (Task 1's agents for Swift/C# plus the three general reviews, REPORT ONLY), verify, one fix pass.
- [ ] **Step 3: Commit**; update the progress page (item 10 done) and publish it; give Pete the Windows-agent prompt for the release hook.
