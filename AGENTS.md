# AGENTS.md

Tuyau is a macOS 14.4+ menu-bar utility (SwiftUI/AppKit, Swift 6) that pipes all system audio
through a user-selected AUv2 effect plugin, live. See `README.md` for the user-facing overview.

## Build & test

The `.xcodeproj` is **generated and gitignored** — the source of truth is `project.yml`
(XcodeGen, path-based sources). Run `xcodegen generate` after adding/removing/renaming any file,
before building or opening the project.

```sh
brew install xcodegen
xcodegen generate

# build
xcodebuild -project Tuyau.xcodeproj -scheme Tuyau -configuration Debug build

# tests (slow: exercises real installed Audio Units and real Core Audio taps)
xcodebuild test -project Tuyau.xcodeproj -scheme Tuyau -destination 'platform=macOS'
```

You can run a single test class with `-only-testing:TuyauTests/LiveEffectHostTests`.

## Layout

- `Sources/Tuyau/` — app code (all one target; subfolders are organizational only)
  - `TuyauApp.swift`, `AppDelegate.swift` — entry point; no real window scene (`Settings` stub),
    `LSUIElement` hides the Dock icon. Everything is driven manually via AppKit.
  - `AppCoordinator.swift` — `@MainActor @Observable` owner of the session: current plugin,
    buffer size, favorites, pin state, shortcut; persists via the `*Store` enums and coordinates
    the `LiveEffectHost` + `PluginWindowController`. Shared by the menu bar and picker.
  - `MenuBarController.swift` — raw `NSStatusItem` (not `MenuBarExtra`): left-click = picker or
    toggle plugin window, right-click = context menu.
  - `PickerWindowController.swift` / `PluginPickerView.swift` — SwiftUI picker (search, favorites,
    buffer size, shortcut recording, load).
  - `PluginWindowController.swift` — floating `NSWindow` hosting a plugin's UI view; follows
    plugin-initiated view resizes (e.g. ValhallaFutureVerb); pin = `.floating` level.
  - `*Store.swift` — plain `enum`s wrapping `UserDefaults` keys (`Tuyau.*`), injectable
    `UserDefaults` for tests. Follow this shape for new persisted settings.
  - `GlobalHotKey.swift`, `PluginWindowShortcut*.swift` — Carbon global hot key behind the
    `GlobalHotKeyRegistering` protocol (the one mocked seam in tests).
  - `AudioUnit/` — `DiscoveredAudioUnit`/`AudioUnitDiscovery`, `PluginUIPresenter`
    (`kAudioUnitProperty_CocoaUI` custom view with `AUGenericView` fallback),
    `OfflinePluginRenderer` and `ToneGenerator` (test/diagnostic helpers).
  - `CoreAudio/` — `LiveEffectHost` (the live path) and `CoreAudioUtils`.
- `Tests/TuyauTests/` — XCTest, one file per source type.
- `scripts/build-dmg.sh` — builds the release `.dmg` installer (app + `/Applications`
  symlink); run with `scripts/build-dmg.sh <app> <out.dmg> [volume-name]`.
- `releasenotes/` — [reno](https://github.com/openstack/reno) release notes: `config.yaml`
  defines the `features`, `fixes`, and `other` sections plus the `reno new` template; per-PR
  note files live in `releasenotes/notes/`.

## Architecture gotchas

- **Live path is a single IOProc, not AVAudioEngine + ring buffer.** `LiveEffectHost` creates a
  Core Audio process tap on system output, an aggregate device (tap + real output device as main
  sub-device), and hosts the AudioUnit directly inside the aggregate device's `AudioDeviceIOProc`
  — input deinterleaved, rendered through the AU, re-interleaved into output in one
  hardware-clocked cycle. Do **not** reintroduce a ring buffer or a second AVFoundation connection
  to the device: the two clock domains drift, audible as periodic clicks (see git history).
- The IOProc and AU render callback are context-free C callbacks on the real-time thread; state
  reaches them only via `inClientData` + `Unmanaged`. Keep the render path allocation- and
  lock-free; add diagnostic peaks/counters rather than logging in the loop.
- `AudioTimeStamp.mSampleTime` passed to `AudioUnitRender` **must increase by `frameCount` every
  cycle**. A constant value makes AUs silently render silence.
- `kAudioUnitProperty_MaximumFramesPerSlice` must be set before `AudioUnitInitialize`, and the
  scratch buffers are sized `2 × bufferFrameSize` generously above the real per-cycle count.
- `LiveEffectHost.stop()` must be safe on a partially-started instance (it's the error cleanup
  path) and must be called **after** closing the plugin window — the window's view holds the
  AudioUnit being disposed. See `AppCoordinator.loadPlugin`/`unloadPlugin`.
- Failed `loadPlugin` does not persist the selection (avoids retrying a broken plugin every launch).
- Menu-bar clicks: never assign `statusItem.menu`; `NSMenu.popUp` at the button is used so
  left/right-click routing stays intact.
- Programmatic `NSWindow`s here set `isReleasedWhenClosed = false` (double-release crash otherwise).
- `AUCocoaUIBase` is redeclared with `@objc(...)` names because AudioToolbox's module map hides
  it; runtime ObjC names must match Apple's exactly or real plugin bundles won't conform.
- Logging via `OSLog` `Logger(subsystem: "Tuyau", category: ...)`; comment non-obvious workarounds
  with the observed symptom (the codebase does this consistently — match the style).

## Contribution workflow (issue-first)

This project is developed around **GitHub issues** (see `CONTRIBUTING.md`). Every bug fix or
feature must be tied to an issue:

1. Open a GitHub issue describing the bug/feature **before** writing code (or find the existing
   one).
2. Only then open a PR, referencing the issue (`Fixes #N` / `Closes #N` for bugs, `Refs #N` for
   features) in the PR description.
3. PRs without a linked issue should not be opened; if one is, ask for an issue first.

When asked to implement a change as an agent, check for a linked issue; if none exists, suggest
opening one (or draft the issue text) before/alongside the code change.

## Release notes (reno)

Every PR with a noticeable user-facing change must add a new YAML file under
`releasenotes/notes/` (filename `<slug>-<16 hex chars>.yaml`) so the change appears in the next
release's notes:

```sh
pipx install reno   # or: pip install --user reno
reno new my-change-slug
reno lint           # validate before committing
```

- Allowed sections are `features`, `fixes`, and `other` (see `releasenotes/config.yaml`); delete
  the ones you don't use and write a short, user-facing description.
- CI (`.github/workflows/release-notes.yml`) runs `reno lint` and fails PRs that change
  `Sources/` without adding a note. If the source change is not user-visible, apply the
  `skip-release-notes` label; docs-only PRs don't need a note.
- Never edit past notes or hand-write a changelog; reno groups notes by git tag and `reno
  report` renders them for a release.

## Conventions

- Swift 6 language mode and strict concurrency: UI/coordinator types are `@MainActor`;
  `LiveEffectHost` is `@unchecked Sendable` with its own discipline. Don't add `@MainActor` to
  protocol conformers of non-isolated protocols (e.g. `GlobalHotKeyRegistering`) — it trips
  cross-actor errors; use `MainActor.assumeIsolated` at the delivery point.
- The test suite favors **real** AUs and real Core Audio taps over mocks; expect slow, timing-
  sensitive tests (settle delays, `afplay` supplying audio so the IOProc fires). Only inject
  fakes where real system state is harmful (global hot key) or `UserDefaults` can be an isolated
  suite. Don't "fix" tests by mocking the audio stack.
- Tests use plain `XCTest` (`XCTestCase`), not swift-testing.
- Keep code and comments explanatory; there is no linter/formatter config — match existing style.
- Don't commit `Tuyau.xcodeproj/` (gitignored); change `project.yml` when build settings, Info.plist
  keys, or targets need to change. `Sources/Tuyau/Info.plist` is partly managed by XcodeGen
  properties in `project.yml`.
