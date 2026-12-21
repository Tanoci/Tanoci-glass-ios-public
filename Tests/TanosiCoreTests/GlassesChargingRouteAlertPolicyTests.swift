import XCTest
@testable import TanosiCore

final class GlassesChargingRouteAlertPolicyTests: XCTestCase {
    func testAlertsOncePerChargeWhileOnGlasses() {
        var policy = GlassesChargingRouteAlertPolicy()
        XCTAssertNil(policy.observe(charging: false, onGlasses: true, enabled: true))
        XCTAssertEqual(policy.observe(charging: true, onGlasses: true, enabled: true), .chargingOnGlasses)
        XCTAssertNil(policy.observe(charging: true, onGlasses: true, enabled: true))
    }

    func testNoAlertWhenOutputIsAlreadyIPhone() {
        var policy = GlassesChargingRouteAlertPolicy()
        XCTAssertNil(policy.observe(charging: true, onGlasses: false, enabled: true))
        XCTAssertNil(policy.observe(charging: false, onGlasses: false, enabled: true))
    }

    func testUnpluggedAfterAlertOffersGlassesAgain() {
        var policy = GlassesChargingRouteAlertPolicy()
        XCTAssertEqual(policy.observe(charging: true, onGlasses: true, enabled: true), .chargingOnGlasses)
        XCTAssertNil(policy.observe(charging: true, onGlasses: false, enabled: true))
        XCTAssertEqual(policy.observe(charging: false, onGlasses: false, enabled: true), .unplugged)
        XCTAssertNil(policy.observe(charging: false, onGlasses: false, enabled: true))
        XCTAssertEqual(policy.observe(charging: true, onGlasses: true, enabled: true), .chargingOnGlasses)
    }

    func testOutputMovedToGlassesLaterInSameChargeAlerts() {
        var policy = GlassesChargingRouteAlertPolicy()
        XCTAssertNil(policy.observe(charging: true, onGlasses: false, enabled: true))
        XCTAssertEqual(policy.observe(charging: true, onGlasses: true, enabled: true), .chargingOnGlasses)
    }

    func testDisabledSendsNothing() {
        var policy = GlassesChargingRouteAlertPolicy()
        XCTAssertNil(policy.observe(charging: true, onGlasses: true, enabled: false))
        XCTAssertNil(policy.observe(charging: false, onGlasses: true, enabled: false))
    }
}
