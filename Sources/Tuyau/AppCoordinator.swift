import AppKit
import AudioToolbox
import OSLog

/// App-level owner of the live-processing session, shared by the menu-bar controller and the
/// plugin picker window — needs to outlive any single transient window, unlike the `@State`
/// instances `PluginPickerView` used to own itself.
@MainActor
@Observable
final class AppCoordinator {
    private let logger = Logger(subsystem: "Tuyau", category: "AppCoordinator")

    let liveEngine = LiveEffectHost()
    let pluginWindowController = PluginWindowController()
    private let defaults: UserDefaults
    private let globalHotKey: GlobalHotKeyRegistering

    private(set) var loadedPlugin: DiscoveredAudioUnit?
    private(set) var bufferFrameSize: UInt32
    private(set) var isPluginWindowPinned: Bool
    private(set) var favoritePluginIDs: Set<String>
    private(set) var pluginWindowShortcut: PluginWindowShortcut?

    /// `defaults` and `globalHotKey` are injectable so tests can exercise persistence — and the
    /// shortcut-triggers-the-toggle wiring — without touching the real app's `UserDefaults` or
    /// registering an actual systemwide keyboard shortcut.
    init(defaults: UserDefaults = .standard, globalHotKey: GlobalHotKeyRegistering = GlobalHotKey()) {
        self.defaults = defaults
        self.globalHotKey = globalHotKey
        self.bufferFrameSize = BufferSizeStore.load(from: defaults)
        self.isPluginWindowPinned = PinPluginWindowStore.load(from: defaults)
        self.favoritePluginIDs = FavoritePluginsStore.load(from: defaults)
        self.pluginWindowShortcut = PluginWindowShortcutStore.load(from: defaults)
        pluginWindowController.isPinned = isPluginWindowPinned
        // The plugin window's view holds a reference to the hosted AudioUnit, so close it before
        // the engine disposes that AudioUnit (only relevant on a failed device-switch rebuild —
        // load/unload already close the window explicitly before stopping).
        liveEngine.onWillDisposeAudioUnit = { [weak self] in
            self?.pluginWindowController.close()
        }
        applyPluginWindowShortcut()
    }

    private func applyPluginWindowShortcut() {
        guard let shortcut = pluginWindowShortcut else {
            globalHotKey.unregister()
            return
        }
        globalHotKey.register(keyCode: UInt32(shortcut.keyCode), modifiers: shortcut.carbonModifiers) { [weak self] in
            self?.toggleShowHidePluginWindow()
        }
    }

    func setPluginWindowShortcut(_ shortcut: PluginWindowShortcut?) {
        pluginWindowShortcut = shortcut
        PluginWindowShortcutStore.save(shortcut, in: defaults)
        applyPluginWindowShortcut()
    }

    /// Same toggle the menu-bar icon's left-click uses: closes an already-open plugin window,
    /// opens it (activating the app) if one's loaded but not showing, no-ops if nothing's loaded.
    func toggleShowHidePluginWindow() {
        guard loadedPlugin != nil else { return }
        if pluginWindowController.isShowing {
            pluginWindowController.close()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            showPluginWindow()
        }
    }

    /// Applies immediately (the picker's list ordering reads this directly), same as pinning.
    func toggleFavorite(_ unit: DiscoveredAudioUnit) {
        if favoritePluginIDs.contains(unit.id) {
            favoritePluginIDs.remove(unit.id)
        } else {
            favoritePluginIDs.insert(unit.id)
        }
        FavoritePluginsStore.save(favoritePluginIDs, in: defaults)
    }

    /// Takes effect on the next `loadPlugin` call — doesn't restart an already-running engine,
    /// since changing it mid-session isn't part of the picker flow (the picker only shows this
    /// control while nothing is loaded).
    func setBufferFrameSize(_ size: UInt32) {
        bufferFrameSize = size
        BufferSizeStore.save(size, in: defaults)
    }

    /// Unlike buffer size, this applies immediately — if the plugin window is already open,
    /// toggling "Pin Plugin Window" in the context menu should visibly change its behavior right
    /// away, not wait for the next load.
    func toggleIsPluginWindowPinned() {
        isPluginWindowPinned.toggle()
        PinPluginWindowStore.save(isPluginWindowPinned, in: defaults)
        pluginWindowController.isPinned = isPluginWindowPinned
    }

    /// Starts live processing with `unit`. If a different plugin is already running, `start()`
    /// on `LiveEffectHost` would otherwise silently no-op (it only guards `!isRunning`) — so this
    /// explicitly closes the plugin window and stops the current session first, in the same order
    /// `PluginWindowController` already requires (close before dispose, since the window's view
    /// holds a reference to the AudioUnit that `stop()` disposes).
    func loadPlugin(_ unit: DiscoveredAudioUnit) {
        if liveEngine.isRunning {
            pluginWindowController.close()
            liveEngine.stop()
        }

        liveEngine.start(effect: unit.componentDescription, bufferFrameSize: bufferFrameSize)

        guard liveEngine.isRunning else {
            // start() already logged/set liveEngine.errorMessage for the UI to show — don't
            // persist a selection that didn't actually start, or restoreSavedSelection() would
            // keep retrying a broken plugin on every future launch with nothing to show why.
            loadedPlugin = nil
            PluginSelectionStore.clear(in: defaults)
            return
        }

        loadedPlugin = unit
        PluginSelectionStore.save(unit.id, in: defaults)
        logger.info("Loaded plugin: \(unit.name, privacy: .public)")
    }

    func unloadPlugin() {
        pluginWindowController.close()
        liveEngine.stop()
        loadedPlugin = nil
        PluginSelectionStore.clear(in: defaults)
    }

    /// `liveEngine`, not the cached `loadedPlugin`, is the source of truth — if the engine ever
    /// died unexpectedly (sleep/wake, output device change) while this app sits backgrounded with
    /// no window open to notice, `loadedPlugin` could still look set.
    func showPluginWindow() {
        guard liveEngine.isRunning, let audioUnit = liveEngine.audioUnit, let unit = loadedPlugin else { return }
        NSApp.activate(ignoringOtherApps: true)
        let view = PluginUIPresenter.makeView(for: audioUnit)
        pluginWindowController.show(view: view, title: unit.name)
    }

    /// Called once at launch: auto-resumes whatever was loaded last session, if it's still
    /// installed.
    func restoreSavedSelection() {
        guard let savedID = PluginSelectionStore.load(from: defaults) else { return }
        guard let unit = AudioUnitDiscovery.discoverEffects().first(where: { $0.id == savedID }) else {
            logger.warning("Saved plugin \(savedID, privacy: .public) is no longer installed")
            PluginSelectionStore.clear(in: defaults)
            return
        }
        loadPlugin(unit)
    }
}
