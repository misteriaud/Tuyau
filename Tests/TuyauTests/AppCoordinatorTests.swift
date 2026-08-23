import XCTest
import AppKit
import AudioToolbox
@testable import Tuyau

/// Records what `AppCoordinator` asks it to register, without touching the real Carbon global
/// hot key APIs — registering an actual systemwide shortcut on every `xcodebuild test` run would
/// risk briefly hijacking that key combo on whatever Mac happens to be running the suite. Not
/// `@MainActor` itself, matching the real `GlobalHotKey`: a main-actor-isolated conformer to this
/// (nonisolated) protocol trips "crosses into main actor-isolated code" under Swift 6 strict
/// concurrency.
private final class FakeGlobalHotKey: GlobalHotKeyRegistering {
    private(set) var registeredKeyCode: UInt32?
    private(set) var registeredModifiers: UInt32?
    private(set) var unregisterCallCount = 0
    private var action: (@MainActor () -> Void)?

    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        registeredKeyCode = keyCode
        registeredModifiers = modifiers
        self.action = action
    }

    func unregister() {
        unregisterCallCount += 1
        registeredKeyCode = nil
        registeredModifiers = nil
        action = nil
    }

    /// Only ever called from this file's `@MainActor` test methods, same as the real
    /// `GlobalHotKey.invoke()` (called from Carbon's main-run-loop-delivered callback).
    func trigger() {
        guard let action else { return }
        MainActor.assumeIsolated { action() }
    }
}

/// Exercises AppCoordinator's session-management logic against the real LiveEffectHost/real
/// installed AUs — matching the rest of this suite's "no mocking" approach — with an isolated
/// UserDefaults suite so these never touch the real app's persisted selection.
@MainActor
final class AppCoordinatorTests: XCTestCase {
    private var defaults: UserDefaults!

    private let auDelay = DiscoveredAudioUnit(
        name: "Delay",
        manufacturerName: "Apple",
        componentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_Delay,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    )

    private let auHighpass = DiscoveredAudioUnit(
        name: "High Pass",
        manufacturerName: "Apple",
        componentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_HighPassFilter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    )

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "AppCoordinatorTests")
        defaults.removePersistentDomain(forName: "AppCoordinatorTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "AppCoordinatorTests")
        defaults = nil
        super.tearDown()
    }

    /// Core Audio taps/aggregate devices are real system objects — give teardown a moment to
    /// settle between tests, matching LiveEffectHostTests' own tearDown.
    private func settle() {
        let expectation = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { expectation.fulfill() }
        wait(for: [expectation], timeout: 2)
    }

    func testLoadPluginStartsEngineAndPersistsSelection() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.loadPlugin(auDelay)

        XCTAssertEqual(coordinator.loadedPlugin, auDelay)
        XCTAssertTrue(coordinator.liveEngine.isRunning)
        XCTAssertEqual(PluginSelectionStore.load(from: defaults), auDelay.id)

        coordinator.unloadPlugin()
        settle()
    }

    func testUnloadPluginStopsEngineAndClearsPersistedSelection() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.loadPlugin(auDelay)
        XCTAssertTrue(coordinator.liveEngine.isRunning)

        coordinator.unloadPlugin()

        XCTAssertNil(coordinator.loadedPlugin)
        XCTAssertFalse(coordinator.liveEngine.isRunning)
        XCTAssertNil(PluginSelectionStore.load(from: defaults))
        settle()
    }

    /// The critical ordering correction from design review: LiveEffectHost.start() silently
    /// no-ops if already running, so loading a second plugin while one is active must explicitly
    /// stop the first — otherwise loadedPlugin would claim the new plugin while the old one is
    /// still actually the one running.
    func testLoadingASecondPluginWhileRunningStopsAndSwitchesCleanly() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.loadPlugin(auDelay)
        XCTAssertEqual(coordinator.loadedPlugin, auDelay)

        coordinator.loadPlugin(auHighpass)

        XCTAssertEqual(coordinator.loadedPlugin, auHighpass)
        XCTAssertTrue(coordinator.liveEngine.isRunning)
        XCTAssertEqual(PluginSelectionStore.load(from: defaults), auHighpass.id)

        coordinator.unloadPlugin()
        settle()
    }

    func testRestoreSavedSelectionAutoStartsAValidSavedPlugin() {
        PluginSelectionStore.save(auDelay.id, in: defaults)

        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.restoreSavedSelection()

        XCTAssertEqual(coordinator.loadedPlugin, auDelay)
        XCTAssertTrue(coordinator.liveEngine.isRunning)

        coordinator.unloadPlugin()
        settle()
    }

    func testRestoreSavedSelectionWithNothingSavedDoesNothing() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.restoreSavedSelection()

        XCTAssertNil(coordinator.loadedPlugin)
        XCTAssertFalse(coordinator.liveEngine.isRunning)
    }

    func testRestoreSavedSelectionWithAnUninstalledIDClearsItselfWithoutCrashing() {
        PluginSelectionStore.save("0-0-0", in: defaults) // no real AU has this triple

        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.restoreSavedSelection()

        XCTAssertNil(coordinator.loadedPlugin)
        XCTAssertFalse(coordinator.liveEngine.isRunning)
        XCTAssertNil(PluginSelectionStore.load(from: defaults))
    }

    func testFailingLoadDoesNotPersistOrSetLoadedPlugin() {
        let bogus = DiscoveredAudioUnit(
            name: "Bogus",
            manufacturerName: "Nobody",
            componentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect,
                componentSubType: 0xDEAD_BEEF,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
        )

        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.loadPlugin(bogus)

        XCTAssertNil(coordinator.loadedPlugin)
        XCTAssertFalse(coordinator.liveEngine.isRunning)
        XCTAssertNotNil(coordinator.liveEngine.errorMessage)
        XCTAssertNil(PluginSelectionStore.load(from: defaults))
    }

    func testShowPluginWindowWithNothingLoadedDoesNotCrash() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.showPluginWindow() // should just no-op
        XCTAssertFalse(coordinator.pluginWindowController.isShowing)
    }

    func testInitLoadsTheDefaultBufferFrameSizeWhenNothingIsSaved() {
        let coordinator = AppCoordinator(defaults: defaults)
        XCTAssertEqual(coordinator.bufferFrameSize, BufferSizeStore.defaultValue)
    }

    func testSetBufferFrameSizePersistsAndIsPickedUpByTheNextLoad() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.setBufferFrameSize(1024)

        XCTAssertEqual(coordinator.bufferFrameSize, 1024)
        XCTAssertEqual(BufferSizeStore.load(from: defaults), 1024)

        // A fresh coordinator (simulating the next launch) should restore the saved size.
        let relaunched = AppCoordinator(defaults: defaults)
        XCTAssertEqual(relaunched.bufferFrameSize, 1024)
    }

    func testInitLoadsPinPluginWindowAsFalseWhenNothingIsSaved() {
        let coordinator = AppCoordinator(defaults: defaults)
        XCTAssertFalse(coordinator.isPluginWindowPinned)
        XCTAssertFalse(coordinator.pluginWindowController.isPinned)
    }

    func testToggleIsPluginWindowPinnedPersistsAndAppliesImmediately() {
        let coordinator = AppCoordinator(defaults: defaults)

        coordinator.toggleIsPluginWindowPinned()
        XCTAssertTrue(coordinator.isPluginWindowPinned)
        XCTAssertTrue(coordinator.pluginWindowController.isPinned)
        XCTAssertTrue(PinPluginWindowStore.load(from: defaults))

        coordinator.toggleIsPluginWindowPinned()
        XCTAssertFalse(coordinator.isPluginWindowPinned)
        XCTAssertFalse(coordinator.pluginWindowController.isPinned)

        // A fresh coordinator (simulating the next launch) should restore the saved value.
        coordinator.toggleIsPluginWindowPinned()
        let relaunched = AppCoordinator(defaults: defaults)
        XCTAssertTrue(relaunched.isPluginWindowPinned)
    }

    func testInitLoadsNoFavoritesWhenNothingIsSaved() {
        let coordinator = AppCoordinator(defaults: defaults)
        XCTAssertTrue(coordinator.favoritePluginIDs.isEmpty)
    }

    func testToggleFavoriteStarsAndUnstarsAPluginAndPersists() {
        let coordinator = AppCoordinator(defaults: defaults)

        coordinator.toggleFavorite(auDelay)
        XCTAssertTrue(coordinator.favoritePluginIDs.contains(auDelay.id))
        XCTAssertEqual(FavoritePluginsStore.load(from: defaults), [auDelay.id])

        coordinator.toggleFavorite(auDelay)
        XCTAssertFalse(coordinator.favoritePluginIDs.contains(auDelay.id))
        XCTAssertTrue(FavoritePluginsStore.load(from: defaults).isEmpty)
    }

    func testFavoritesPersistAcrossRelaunch() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.toggleFavorite(auDelay)
        coordinator.toggleFavorite(auHighpass)

        let relaunched = AppCoordinator(defaults: defaults)
        XCTAssertEqual(relaunched.favoritePluginIDs, [auDelay.id, auHighpass.id])
    }

    private func makeShortcut(keyCode: UInt16 = 35, modifiers: NSEvent.ModifierFlags = .command) -> PluginWindowShortcut {
        PluginWindowShortcut(keyCode: keyCode, modifierFlags: modifiers.rawValue, displayString: "shortcut")
    }

    func testInitWithNoSavedShortcutDoesNotRegisterAHotKey() {
        let hotKey = FakeGlobalHotKey()
        _ = AppCoordinator(defaults: defaults, globalHotKey: hotKey)
        XCTAssertNil(hotKey.registeredKeyCode)
    }

    func testSetPluginWindowShortcutRegistersAndPersists() {
        let hotKey = FakeGlobalHotKey()
        let coordinator = AppCoordinator(defaults: defaults, globalHotKey: hotKey)
        let shortcut = makeShortcut()

        coordinator.setPluginWindowShortcut(shortcut)

        XCTAssertEqual(coordinator.pluginWindowShortcut, shortcut)
        XCTAssertEqual(hotKey.registeredKeyCode, UInt32(shortcut.keyCode))
        XCTAssertEqual(hotKey.registeredModifiers, shortcut.carbonModifiers)
        XCTAssertEqual(PluginWindowShortcutStore.load(from: defaults), shortcut)
    }

    func testClearingPluginWindowShortcutUnregisters() {
        let hotKey = FakeGlobalHotKey()
        let coordinator = AppCoordinator(defaults: defaults, globalHotKey: hotKey)
        coordinator.setPluginWindowShortcut(makeShortcut())

        coordinator.setPluginWindowShortcut(nil)

        XCTAssertNil(coordinator.pluginWindowShortcut)
        XCTAssertNil(PluginWindowShortcutStore.load(from: defaults))
        XCTAssertNil(hotKey.registeredKeyCode)
        XCTAssertGreaterThanOrEqual(hotKey.unregisterCallCount, 1)
    }

    func testSavedShortcutIsReRegisteredOnRelaunch() {
        let hotKey = FakeGlobalHotKey()
        let coordinator = AppCoordinator(defaults: defaults, globalHotKey: hotKey)
        coordinator.setPluginWindowShortcut(makeShortcut())

        let relaunchedHotKey = FakeGlobalHotKey()
        let relaunched = AppCoordinator(defaults: defaults, globalHotKey: relaunchedHotKey)

        XCTAssertEqual(relaunched.pluginWindowShortcut, coordinator.pluginWindowShortcut)
        XCTAssertEqual(relaunchedHotKey.registeredKeyCode, UInt32(35))
    }

    func testTriggeringTheRegisteredHotKeyTogglesThePluginWindow() {
        let hotKey = FakeGlobalHotKey()
        let coordinator = AppCoordinator(defaults: defaults, globalHotKey: hotKey)
        coordinator.loadPlugin(auDelay)
        coordinator.setPluginWindowShortcut(makeShortcut())
        coordinator.showPluginWindow()
        XCTAssertTrue(coordinator.pluginWindowController.isShowing)

        hotKey.trigger()
        XCTAssertFalse(coordinator.pluginWindowController.isShowing)

        hotKey.trigger()
        XCTAssertTrue(coordinator.pluginWindowController.isShowing)

        coordinator.unloadPlugin()
        settle()
    }

    func testToggleShowHidePluginWindowWithNothingLoadedDoesNotCrash() {
        let coordinator = AppCoordinator(defaults: defaults)
        coordinator.toggleShowHidePluginWindow()
        XCTAssertFalse(coordinator.pluginWindowController.isShowing)
    }
}
