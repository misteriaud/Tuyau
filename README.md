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

## Releasing

Pushing a tag matching `v*.*.*` triggers [`.github/workflows/release.yml`](.github/workflows/release.yml), which runs the test suite, builds a Release build, zips it, and attaches it to a new GitHub Release. Builds are ad-hoc signed (there's no Apple Developer account behind this project), which is why Gatekeeper flags the app on first launch.
