# Contributing to Tuyau

Tuyau is developed issue-first. **Every bug report and feature request starts as a GitHub issue,
and every pull request must reference the issue it resolves.** This keeps the reasoning for each
change discoverable and makes release notes meaningful.

## Workflow

1. **Open an issue first.** Before writing any code, open a GitHub issue describing the bug
   (with reproduction steps and your macOS version) or the feature you want. If one already
   exists, comment on it rather than opening a duplicate.
2. **Discuss / get the go-ahead.** Wait for maintainer feedback on the issue so the approach is
   agreed before you invest time in an implementation.
3. **Fork and branch.** Branch from `main` with a descriptive name, e.g.
   `fix/plugin-window-crash` or `feat/buffer-size-picker`.
4. **Open a pull request** that references the issue — use `Fixes #123` / `Closes #123` (for
   bugs) or `Refs #123` (for features) in the PR description so the link is automatic. Describe
   what changed and why, and note anything you could not verify.
5. **CI and review.** The release workflow builds on every tag; make sure the project builds and
   the test suite passes locally before requesting review.

PRs without a linked issue may be closed with a request to open one first.

## Development setup

```sh
brew install xcodegen
xcodegen generate
open Tuyau.xcodeproj
```

The Xcode project is **generated** and gitignored — `project.yml` is the source of truth.
Re-run `xcodegen generate` after adding, removing, or renaming any file, and don't commit
`Tuyau.xcodeproj/`.

Building from the command line:

```sh
xcodebuild -project Tuyau.xcodeproj -scheme Tuyau -configuration Debug build
```

### Tests

```sh
xcodebuild test -project Tuyau.xcodeproj -scheme Tuyau -destination 'platform=macOS'
```

The suite exercises real installed Audio Units and real Core Audio taps rather than mocks, so it
takes a few minutes and is timing-sensitive. You need at least one AUv2 effect installed (Apple's
built-in ones always work) and a real audio output device.

## Guidelines

- Target macOS 14.4+ and Swift 6 (strict concurrency). Match the existing style; there is no
  linter or formatter configured.
- The live audio path is a single Core Audio IOProc — please read the comments in
  `Sources/Tuyau/CoreAudio/LiveEffectHost.swift` before touching it, and don't reintroduce
  AVAudioEngine or a ring buffer (they caused audible clock-drift artifacts; see git history).
- Keep the audio render path free of allocations, locks, and logging.
- Add tests for new behavior where practical. Favor real Audio Units / real Core Audio over
  mocking; only inject fakes where real system state would be harmful (global hot keys) or where
  `UserDefaults` can use an isolated suite.
- Explain non-obvious workarounds in code comments with the symptom they avoid.
- Update `README.md` if you add or change user-facing behavior.

## Reporting bugs

Include:

- Your macOS version and Mac model
- The plugin(s) involved (name, manufacturer, version), if relevant
- Exact steps to reproduce, what you expected, and what happened
- Console logs if you can capture them (`log stream --predicate 'subsystem == "Tuyau"'`)
