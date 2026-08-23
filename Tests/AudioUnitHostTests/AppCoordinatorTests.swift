import XCTest
import AudioToolbox
@testable import AudioUnitHost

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
}
