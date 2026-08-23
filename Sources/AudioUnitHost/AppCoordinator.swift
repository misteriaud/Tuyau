import AppKit
import AudioToolbox
import OSLog

/// App-level owner of the live-processing session, shared by the menu-bar controller and the
/// plugin picker window — needs to outlive any single transient window, unlike the `@State`
/// instances `PluginPickerView` used to own itself.
@MainActor
@Observable
final class AppCoordinator {
    private let logger = Logger(subsystem: "AudioUnitHost", category: "AppCoordinator")

    let liveEngine = LiveEffectHost()
    let pluginWindowController = PluginWindowController()
    private let defaults: UserDefaults

    private(set) var loadedPlugin: DiscoveredAudioUnit?

    /// `defaults` is injectable so tests can exercise persistence without touching the real
    /// app's `UserDefaults.standard`.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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

        liveEngine.start(effect: unit.componentDescription)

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
