import XCTest
@testable import Tuyau

final class DefaultOutputDeviceMonitorTests: XCTestCase {
    func testStartAndStopRegistrationAreSafeAndRepeatable() {
        let monitor = DefaultOutputDeviceMonitor()
        monitor.startObserving {}
        monitor.startObserving {} // replaces the previous registration
        monitor.stopObserving()
        monitor.stopObserving() // no-op once stopped
    }
}
