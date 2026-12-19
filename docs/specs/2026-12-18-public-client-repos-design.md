# Public client repos: design

Date: 2026-12-18. Follows the rebrand (docs/specs/2026-12-15-rebrand-sampleimages-design.md),
which settled that the apps go public under the final name.

## Why

The SampleImages Mac and Windows apps go public on Pete's GitHub for his résumé and profile. The
point is not only to show the code but to show **how it was built**: with Claude Code agents, under a
disciplined process (brainstorm, written spec, written plan, tests first, one review by report-only
agents, verified fixes). The repos are a showcase, not an open-source project.

## Goals

1. Two public repos, `petethered/sampleimages-mac` and `petethered/sampleimages-windows`, each with
   the client's real history, scrubbed of anything private.
2. Commits count on Pete's GitHub profile: every author and committer rewritten to Pete's GitHub
   noreply address (today all 135 client commits are authored by a `…@build-mac.example` address
   GitHub can't link to him).
3. A README in each that leads with the product (what it does, a screenshot, a link to the download
   page, test badges), then a "How this was built" section in Pete's voice that explains the
   agent-driven process and links to real specs, plans and CLAUDE.md in the repo.
4. The working documents ship, cleaned (see "What ships").
5. Green test badges from GitHub Actions in each public repo.
6. One repeatable command updates both public repos; it runs at each release, after the tag.
7. All rights reserved: a LICENSE reading "Copyright © 2026 Peter Azuolas. All rights reserved." and a
   README line saying the code is published to read, not to reuse.

## Non-goals

- Open-sourcing: no contribution guide, issues and PRs from others aren't a workflow.
- Moving development out: the private monorepo `capture-sampleimages` stays the source of truth;
  Pete and the Windows agent keep working there exactly as now.
- Publishing binaries as GitHub Releases: downloads stay on sampleimages.com; the public repos get tags.
- The website, API and server code, their specs and plans, the progress page.
- Rewriting the docs as conventional developer docs: they ship as written, cleaned only.

## Anti-goals (fails even if it works)

- Anything private reaching a public repo, in any commit, tag or commit message: a credential,
  Pete's email or home-folder path, the instructions about his personal accounts, the SSH host, key
  paths, the notary profile, the test account's address.
- A change to how the private repo builds, tests or releases that breaks either release flow or the
  Windows agent's setup.
- Public history that has to be rewritten later because the export wasn't deterministic.

## Constraints

- Creating the GitHub repos, making them public, and any force push of rewritten history each need
  Pete's explicit go. Repos are created **private** first; Pete reviews them; then he says go to flip
  them public.
- Never echo or log the private values the scrub removes. The scrub list itself lives in the
  gitignored `credentials/` folder, because it names those values.
- Tools already installed: git-filter-repo, gh.
- Commits subject + body, no AI attribution; `git pull --rebase --autostash` before committing.
- Never-rename list (root CLAUDE.md "Hosts and names"): bundle ID `com.meezer.capturesampleimages`,
  the `Capture*` code names and the rest stay as they are, in code and docs.

## Approaches

- **A. Private repo stays the source; an export script produces the public repos (chosen).** A script
  clones the private repo fresh, uses git-filter-repo to keep only one client's paths (plus its
  docs), scrubs text and authors, renames tags, checks the result, and pushes. Run at each release.
  Nothing about daily work changes. Cost: changing the scrub rules later rewrites public history
  (force push, needs Pete's go).
- B. Move the clients out; the public repos become where work happens. Rejected: the release
  scripts, credentials paths and the Windows agent's setup all assume the monorepo, and every
  future commit would need scrubbing discipline by hand.
- C. A one-off manual copy, refreshed occasionally. Rejected: drifts, and the badges and "real
  history" go stale.

## What ships

Each public repo's root is the client folder; shared docs are moved into its `docs/`.

**sampleimages-mac**
- Everything under `mac/` (paths moved to the root), minus build output.
- `mac/CLAUDE.md` → `CLAUDE.md`.
- From `docs/superpowers/` → `docs/specs/` and `docs/plans/`, with their history:
  specs `2026-12-14-capture-design.md`, `2026-12-15-scrolling-capture-design.md`,
  `2026-12-15-rebrand-sampleimages-design.md`, this design;
  plans `2026-12-14-capture-mac.md`, `-capture-release.md`, `-capture-realtime.md`,
  `2026-12-15-scrolling-capture.md`, `2026-12-15-rebrand-sampleimages.md`, and this plan.
  The scrolling-capture spec keeps its "Changed after Messages failed" section: the failure and the
  rethink are the strongest part of the story.
- Tags `mac-vX.Y.Z` → `vX.Y.Z`.

**sampleimages-windows**
- Everything under `windows/` (moved to the root), including `CLAUDE.md` and all of `docs/`, minus
  build output.
- From `docs/superpowers/`: spec `2026-12-14-capture-design.md`, this design; plans
  `2026-12-14-capture-windows.md` and the phase 2–6 plans, and this plan.
- Tags `windows-vX.Y.Z` → `vX.Y.Z`.

**Which docs ship** is listed in a plain file in each client folder (`mac/PUBLIC-DOCS.txt`,
`windows/PUBLIC-DOCS.txt`), one path per line; the lists above are their starting contents. A new
spec or plan is added by adding a line. A new doc's history starts after the published head, so this
stays a fast-forward; adding an old doc rewrites published history and needs Pete's go. [Claude's call]

**Which commits:** every commit that touches the client folder or a listed doc survives, including
docs-only commits whose messages mention API or web work. That is the real history, and the messages
are scrubbed like everything else. [Claude's call]

**Never ships:** `api/`, `web/`, `credentials/`, `docs/progress/`, the homepage/website specs and
plans, `.claude/`, root CLAUDE.md, WEB_DESIGN.md.

Where shipped docs describe how the server works (e.g. windows/docs/API.md), the description stays;
hostnames that aren't public, key paths and anything you'd need to operate the server go.
`api.sampleimages.com` and `sampleimages.com` are public and stay.

## Scrubbing

Applied to file contents, commit messages and author/committer of every exported commit:

- **Authors and committers** → "Peter Azuolas" (the name already on all commits) and Pete's GitHub
  noreply address (a mailmap; the address from `gh api user`).
- **Text replacements** (filter-repo `--replace-text` and `--replace-message`, from a list in
  `credentials/`): Pete's email addresses and username; `/Users/tester` paths; the SSH host
  `release-host`; `id_rsa` and `../credentials/...` paths; the notary profile name; the test
  account's email address; the instruction lines in CLAUDE.md files about Pete's personal accounts;
  server folder paths (`/srv/app/…`), the database host's IP address, and the invite code
  (these appear in the root CLAUDE.md and may appear in the shared specs and plans that ship).
  Each becomes a neutral stand-in (e.g. `user@example.com`, `~/`, `release-host`, `<ssh-key>`,
  `<notary-profile>`, `test@example.com`) so the text still reads sensibly.
- **Signing details stay** (Pete's decision): the Mac identity "MEEZER LLC (9D9QLD669R)", printed on
  every signed build, and the Windows Azure Artifact Signing endpoint, account and certificate profile
  in `windows/signing/metadata.json` and `docs/SIGNING.md`. None of them can sign without keys that
  aren't in the repo.
- **Going forward:** the current files in the private repo are also cleaned where cheap (fixtures use
  neutral names; release scripts read host, key path and notary profile from `credentials/` or the
  environment), so the replacement list mostly matters for history, and new commits don't add to it.

**Gate before any push:** after the rewrite, the script scans every blob, commit message and tag in
the exported repo for the scrub list plus generic patterns (`/Users/`, `.local>`, `BEGIN … PRIVATE
KEY`, key-like strings for Ably, B2, Postmark, and the Sparkle *private* key; the public `SUPublicEDKey` in Info.plist is expected and allowed). Any hit stops the script, reports the file
and commit (not the matched value), and pushes nothing.

## Source of the export

The script clones from GitHub (origin), not the local checkout, so it sees what the Windows agent has
pushed and nothing unpushed. A client whose release tag isn't on origin yet is skipped with a warning.
`all` republishes both; with a deterministic export an unchanged client is a no-op push. [Claude's call]

## Determinism

The export must produce identical hashes for already-published commits on every run, so regular
updates are fast-forward pushes. Same input commits + same filter rules ⇒ same output. The script
checks that the public repo's current head is an ancestor of the new head; if not (rules changed),
it stops and reports that a force push is needed, which waits for Pete's go.

## CI and badges

- The private repo's own CI stays exactly as it is (root `.github/workflows/windows.yml`, which the
  Windows agent relies on). The public workflows are separate files kept in each client folder,
  `windows/ci/windows.yml` (the existing template, paths adjusted for the repo root) and a new
  `mac/ci/mac.yml`; the export renames each to `.github/workflows/` in the public repo, so the badge
  workflow carries its own history there. Builder's note: the Windows public copy must be kept in
  step with the root one by hand (a comment at the top of each says so). [Claude's call]
- Windows: x64 and ARM64 runners, `bin/check.ps1`.
- Mac: new; runs the build and `swift test` on a macOS runner. Tests that need things a hosted runner
  can't give (the AppleScript test in CaptureContextTests, Screen Recording) skip on CI.
- Badges in the README point at these workflows.

## READMEs

Written fresh as `mac/README.md` and `windows/README.md` (the current windows/README.md is a
handoff note and is replaced). Order: product name and one-line pitch, screenshot, download link,
badges; what it does; "How this was built" (Pete's voice: built with Claude Code agents; the process;
links to CLAUDE.md, a spec, its plan, and a commit range that shows tests-first); how to build and
test; licence line. Pete reviews the wording before anything goes public.

## Release integration

One root script (e.g. `bin/publish-public-repos.sh [mac|windows|all]`), verbose and coloured like
the other release scripts, ending with a paste-back summary. `mac/bin/release.sh` and
`web/bin/publish-windows.sh` call it after tagging (or print the command), so it runs at each
release.

## Who changes `windows/`

The Mac session makes every change, under `windows/` too (Pete's decision), and pushes to main. It
then gives Pete a short prompt for the Windows agent: pull, and take in what changed (new README,
LICENSE, PUBLIC-DOCS.txt, public CI copy, cleaned files, and the rule that new commits must not add
private values).

## Review before publishing (Pete's request)

The clients get dedicated review agents, like the API's `php-code-reviewer` and
`php-static-analysis`, in `.claude/agents/`. All are REPORT ONLY, model sonnet, and use the same
output format (Critical / Important / Suggestions, file:line, how each was confirmed):

- **swift-code-reviewer**: Swift in `mac/` against mac/CLAUDE.md's rules: Swift 6 concurrency
  (actors, `@MainActor`, `Sendable`, no unchecked escapes without a reason), never logging secrets,
  tokens, OCR text, window titles or URLs; Keychain and permissions handling; the never-rename list;
  verbose script output; plus general quality (error paths, force unwraps, dead code, duplication,
  naming consistency across files).
- **swift-static-analysis**: runs `mac/bin/check.sh`, a strict-concurrency build, and
  `swift-format lint` (ships with Xcode), and triages every warning as real, false positive, or style.
- **csharp-code-reviewer**: C# and XAML in `windows/` against windows/CLAUDE.md's rules (async and
  threading on WPF's dispatcher, disposal, the same logging rule, the API contract in docs/API.md,
  the never-rename list), plus the same general quality.
- **csharp-static-analysis**: the Windows build can't run on this Mac (no .NET; WPF), so it reads
  the latest GitHub Actions run of the private Windows CI (build with warnings as errors, tests) with
  `gh`, triages any failure, and checks the analyzer settings in Directory.Build.props.
  The latest run failed; this agent finds out why. [Claude's call]

Unlike the usual end-of-plan pass over a diff, this first run covers **all** of `mac/` and
`windows/` (about 15,900 lines of Swift, C# and XAML), so each reviewer is split by area to stay
thorough. With the three general reviews (architecture, design consistency, code organization and naming,
run as general-purpose agents briefed with those roles) it stays under 10 agents, all in parallel.
The session verifies each finding against the code, then makes one fix pass, test-first where behaviour changes; the private repo's checks
must stay green. From then on the four agents join the final review pass of any plan that touches
`mac/` or `windows/` (root CLAUDE.md's Review section says so).

## Order of work

1. Add the four review agents; run the full review of `mac/` and `windows/`; verify; one fix pass.
2. Clean the current files, add the public workflow copies, write the READMEs and LICENSEs (private repo).
3. Write the export script with its scrub list and gate; run it locally into scratch folders; Pete
   reviews the output.
4. With Pete's go: create both repos private, push, confirm CI goes green.
5. With Pete's go: make them public.
6. Hook the script into both release flows.

## Left to the builder

Exact stand-in strings; how the scrub list file is formatted; build-output exclusions; the CI
runner images and Swift/.NET setup steps; how tests detect CI to skip; the screenshot used in each
README (from the existing site art); the script's name and flags.
