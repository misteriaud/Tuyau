# Tuyau

Tuyau (French for "pipe") is a small menu-bar app for Mac that pipes all your system audio through an effect plugin, live.

Think of it like this: everything your Mac plays — music, a video, whatever — normally goes straight to your speakers or headphones. Tuyau sits in between. It grabs that audio, runs it through an Audio Unit (AU) plugin of your choice, and sends the result out instead. So if you load a compressor, everything gets compressed. A reverb, everything gets reverb. A tape-saturation plugin, everything sounds like it's on tape. Whatever plugin you pick, that's what your whole Mac sounds like.

It lives entirely in the menu bar — no Dock icon, no main window cluttering your screen.

## Features

- **One-click plugin loading.** Click the menu bar icon, search your installed AU effect plugins, pick one, done.
- **The plugin's real UI.** Not a generic list of sliders — Tuyau shows the plugin's own interface, the same one you'd see in a DAW.
- **Remembers your plugin.** Quit and reopen Tuyau, and it automatically reloads whatever plugin you had running — no need to pick it again.
- **Favorites.** Star the plugins you use most; they float to the top of the list so you don't have to scroll or search for them every time.
- **Adjustable buffer size.** A dropdown lets you trade latency for stability — smaller buffers react faster but are more likely to glitch under load, bigger buffers are safer but add a bit of delay. Pick whatever suits your machine.
- **A keyboard shortcut to show/hide the plugin window.** Set any key combo you like (from the picker), and use it to pop the plugin's window open or closed from anywhere, without touching the mouse.
- **Pin the plugin window.** A right-click option keeps the plugin's window floating on top of everything else, so it doesn't get buried when you click into another app.

## Requirements

- macOS 14.4 or later
- At least one AU effect (AUv2) plugin installed. Apple's built-in ones always work; most third-party AU effects — Valhalla, Goodhertz, UADx, and similar — work too.

## Installation

1. Download the latest `Tuyau-*.zip` from [Releases](../../releases), unzip it, and drag `Tuyau.app` to `/Applications`.
2. Launch it. Since the app isn't notarized, Gatekeeper will refuse to open it the first time — right-click the app in Finder and choose **Open**, then confirm. (Alternatively: `xattr -dr com.apple.quarantine /Applications/Tuyau.app`.)
3. macOS will ask for permission to capture system audio — grant it in **System Settings → Privacy & Security**. Without this, no audio reaches the plugin.

## Using it

- **Left-click** the waveform icon in the menu bar:
  - Nothing loaded yet → opens the plugin picker.
  - A plugin is loaded → opens (or closes, if it's already open) that plugin's own window.
- **Right-click** the icon for **Unload Plugin**, **Pin Plugin Window**, and **Quit**.
- In the picker: search, star your favorites, pick a buffer size, optionally set a keyboard shortcut for showing/hiding the plugin window, then **Load Plugin**.

## Building from source

```sh
brew install xcodegen
xcodegen generate
open Tuyau.xcodeproj
```

Or from the command line:

```sh
xcodebuild -project Tuyau.xcodeproj -scheme Tuyau -configuration Debug build
```

### Running tests

```sh
xcodebuild test -project Tuyau.xcodeproj -scheme Tuyau -destination 'platform=macOS'
```

The test suite exercises real installed Audio Units and real Core Audio taps rather than mocking — expect it to take a few minutes.

## How it works

Tuyau creates a Core Audio process tap on the system output, combines it with the real output device into an aggregate device, and hosts the selected AudioUnit directly inside a single `AudioDeviceIOProc` — one hardware-clocked I/O cycle per render, with no intermediate engine or ring buffer.

## Apps and shared capture framework

This repository now contains two independent macOS apps:

- **Tuyau** — a menu-bar live Audio Unit effects host.
- **Spoken** — a local-first system-mix recorder that creates a searchable speech archive.

Both depend on **`SystemAudioCapture.framework`**. It owns the short-lived Core Audio process tap,
private aggregate device, hardware callback timing, and a fixed-capacity PCM handoff queue. It has
no UI, preferences, archive, ASR model, or network behavior.

`Spoken` observes the system mix without muting normal playback. Its real-time callback only copies
samples into preallocated queue storage. A background worker downmixes/resamples to 16 kHz mono,
atomically writes Handy-compatible WAV chunks, then transcribes finalized chunks locally. The archive is under:

```text
~/Library/Application Support/run.maria.spoken/
  archive.sqlite
  sessions/YYYY/MM/DD/<session-id>/chunks/<sequence>.wav
  staging/<session-id>/
```

The SQLite archive uses FTS5 for local transcript search. The frontmost app is stored only as a
**session context hint**; Spoken does not claim it is the source of captured audio.

### Handy + Parakeet local transcription

Spoken integrates with [Handy](https://github.com/cjpais/Handy), an offline speech-to-text app.
It does not bundle model weights or send audio to a network service.

1. Install Handy and select/download the model you want in Handy—for example, its current Parakeet Unified default.
2. Build/run Spoken. It discovers Handy automatically at:

   ```text
   /Applications/Handy.app/Contents/MacOS/Handy
   ```

   If Handy lives elsewhere, set **Handy executable path** in Spoken Settings. Leave Spoken's
   **Model override** blank to use the model currently selected in Handy. This is the default and
   follows Handy as its model defaults change. Set an override only to pin Spoken to a specific
   installed Handy model.

3. When recording starts, Spoken writes each accepted capture chunk as a **16 kHz, mono,
   signed-16-bit PCM WAV** file, then invokes Handy's selected model:

   ```sh
   Handy --transcribe-file /absolute/path/to/chunk.wav --json
   ```

   With an explicit Spoken override, it adds `--model <model-id>` to that command.

Handy returns one text result for the whole chunk. Spoken stores it as one chunk-wide transcript
segment, so search/playback lands at the start of the matching 10-second WAV. Exact word timings
are intentionally deferred.

V1 starts a separate Handy process for each chunk. This reloads the model each time and is less
efficient than a persistent worker, but it is local, failure-isolated, and enough to prove the
capture → Parakeet → archive journey. A later local worker protocol can preserve the same archive
contract while keeping Parakeet warm.

A Handy failure marks the WAV chunk as failed without interrupting capture. An empty Handy text
result becomes an empty chunk and is excluded from normal search.

### Building both apps

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project Tuyau.xcodeproj -scheme Tuyau -configuration Debug build
xcodebuild -project Tuyau.xcodeproj -scheme Spoken -configuration Debug build
```

### Tests

```sh
xcodebuild -project Tuyau.xcodeproj -scheme Tuyau -destination 'platform=macOS' test
xcodebuild -project Tuyau.xcodeproj -scheme Spoken -destination 'platform=macOS' test
```

The generic and Spoken tests are deterministic. Tuyau's real process-tap/Audio Unit integration
tests require the app/test host to have macOS audio-capture permission and are opt-in:

```sh
TUYAU_RUN_REALTIME_AUDIO_TESTS=1 xcodebuild -project Tuyau.xcodeproj -scheme Tuyau \
  -destination 'platform=macOS' test
```
