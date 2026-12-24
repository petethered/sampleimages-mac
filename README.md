# SampleImages for Mac

Every screenshot becomes a link you can paste anywhere, including into an AI coding session running over SSH, where you can't paste an image.

[![mac](https://github.com/petethered/sampleimages-mac/actions/workflows/mac.yml/badge.svg)](https://github.com/petethered/sampleimages-mac/actions/workflows/mac.yml)

<img src="docs/menu.png" alt="The SampleImages menu: the latest capture with Copy for AI paste, and earlier captures below" width="380">

**Download:** [sampleimages.com/download](https://sampleimages.com/download) (macOS 14 or later, signed and notarized, updates itself).
A Windows version lives in [sampleimages-windows](https://github.com/petethered/sampleimages-windows).

## What it does

- **Captures without changing how you work.** Screenshots (⌘⇧3, ⌘⇧4, the Screenshots folder), images you copy, and images you drop on the menu-bar icon are uploaded in the background.
- **Copies a link, not a file.** Control-Shift-4 takes a screenshot and puts its link on the clipboard. "Copy for AI paste" adds the app, the window title, the page address and the text in the image, so a model gets the context too.
- **Reads the text in every capture** on the Mac (Apple's Vision framework), so captures are searchable.
- **Scrolling capture** (Control-Shift-S) stitches a tall page or chat into one image as you scroll.
- **Stays in sync**: captures from your other devices appear within a couple of seconds.
- **Private by default**: links are signed and private unless you share them; text from captures is never logged.

## How this was built

I built SampleImages with [Claude Code](https://claude.com/claude-code) agents doing most of the typing, and me deciding what gets built and checking that it's right. What makes that work is the process around the agents, and this repo keeps the real working documents so you can see it:

1. **Brainstorm** the feature until what it's for is clear.
2. **Write a spec** ([docs/specs/](docs/specs/)): goals, non-goals, anti-goals, the approaches considered and which one was picked.
3. **Write a plan** ([docs/plans/](docs/plans/)): tasks with the exact tests that prove each one.
4. **Tests first**: every behaviour change starts with a test that fails.
5. **One review at the end** by independent agents that only report, never edit ([.claude/agents/](.claude/agents/)), then every finding is checked against the code before one fix pass.

A good example is scrolling capture: its [spec](docs/specs/2026-12-15-scrolling-capture-design.md) ends with a section on what changed after the first version failed in Messages, and why the matcher was rebuilt, and its [plan](docs/plans/2026-12-15-scrolling-capture.md) shows the task-by-task build. For tests first, see [Mac: final review fixes for the restructuring](https://github.com/petethered/sampleimages-mac/commit/7bd3108): each fix has a test that was seen to fail before it (one reproduced a crash), and its message says which. [CLAUDE.md](CLAUDE.md) is what the agents read before touching the code: the rules that aren't obvious from the code itself. It's written for the private repo this one is exported from, so `mac/` there means this repo's root, and `credentials/` is a private folder that isn't here.

The history is the real one, with private details (accounts, server names) replaced.

## Build and test

Requires Xcode 26 (Swift 6) on macOS 14 or later.

```sh
bin/check.sh            # build, privacy check on log calls, release helper tests, unit tests
bin/build.sh --install  # build, sign and install to /Applications (needs a Developer ID identity)
```

The code is in three targets: `CaptureCore` (the logic, with no UI framework: capture pipeline, upload queue, image handling, the scrolling-capture stitcher, realtime), `CapturePlatform` (the AppKit and Carbon adapters: pasteboard, global shortcuts, drops) and `Capture` (the menu-bar app, whose model is built from injected dependencies so it's tested too). "Capture" was the product's name before it became SampleImages; code names, the bundle ID and storage folders kept it so installed copies keep their settings and sign-in.

## Licence

Copyright © 2026 Peter Azuolas. All rights reserved. The code is published to be read, not reused; see [LICENSE](LICENSE).
