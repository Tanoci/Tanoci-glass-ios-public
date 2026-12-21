import XCTest
@testable import TanosiCore

final class GlassesBatteryAlertPolicyTests: XCTestCase {
    func testGeneralWarningAtTwentyOnlyOnce() {
        var policy = GlassesBatteryAlertPolicy()
        XCTAssertNil(policy.observe(percent: 21, charging: false, live: false))
        XCTAssertEqual(policy.observe(percent: 20, charging: false, live: false), .lowBattery)
        XCTAssertNil(policy.observe(percent: 19, charging: false, live: false))
        XCTAssertNil(policy.observe(percent: 0, charging: true, live: false))
        XCTAssertEqual(policy.observe(percent: 19, charging: false, live: false), .lowBattery)
    }

    func testLiveWarningAtThirtyWithoutGeneralDuplicate() {
        var policy = GlassesBatteryAlertPolicy()
        XCTAssertNil(policy.observe(percent: 31, charging: false, live: true))
        XCTAssertEqual(policy.observe(percent: 30, charging: false, live: true), .liveMayStop)
        XCTAssertNil(policy.observe(percent: 20, charging: false, live: true))
        XCTAssertNil(policy.observe(percent: 10, charging: false, live: true))
        XCTAssertEqual(policy.observe(percent: 20, charging: false, live: false), .lowBattery)
    }

    func testLiveStartWarnsIfAlreadyBelowThirty() {
        var policy = GlassesBatteryAlertPolicy()
        XCTAssertNil(policy.observe(percent: 25, charging: false, live: false))
        XCTAssertEqual(policy.observe(percent: 25, charging: false, live: true), .liveMayStop)
        XCTAssertNil(policy.observe(percent: 101, charging: false, live: true))
    }
}
