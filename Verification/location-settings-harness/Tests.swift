import XCTest
import CoreLocation
import UIKit
@testable import LocationSettingsHarness

@MainActor final class LocationSettingsTests: XCTestCase {
    func reset(_ status: CLAuthorizationStatus = .authorizedWhenInUse, accuracy: CLAccuracyAuthorization = .fullAccuracy) {
        CLLocationManager.instances = []; CLLocationManager.status = status; CLLocationManager.accuracy = accuracy
        CLLocationManager.enabled = true; CLLocationManager.serviceProbe = nil
        UIApplication.shared.applicationState = .active
    }
    func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<1000 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Expected operation did not settle")
    }
    func testRefreshPreciseReadsWithoutPrompt() async {
        reset(); let model = PhoneLocationSettings(); model.refresh(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .precise); XCTAssertEqual(CLLocationManager.instances.count, 1)
        XCTAssertEqual(CLLocationManager.instances[0].prompts, 0); XCTAssertTrue(CLLocationManager.instances[0].precisionPrompts.isEmpty)
    }
    func testRefreshReducedReadsWithoutPrompt() async {
        reset(accuracy: .reducedAccuracy); let model = PhoneLocationSettings(); model.refresh(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .approximate); XCTAssertTrue(CLLocationManager.instances[0].precisionPrompts.isEmpty)
    }
    func testRefreshUnavailableDistinguishesDisabledServices() async {
        reset(); CLLocationManager.enabled = false
        let model = PhoneLocationSettings(); model.refresh(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .unavailable); XCTAssertNil(model.message)
    }
    func testUndecidedOnlyPromptsOnExplicitTap() async {
        reset(.notDetermined); let model = PhoneLocationSettings(); model.refresh(); await waitUntil { !model.busy }
        XCTAssertEqual(CLLocationManager.instances[0].prompts, 0)
        model.improvePrecision(); await waitUntil { CLLocationManager.instances.last?.prompts == 1 }
        let source = CLLocationManager.instances.last!; source.authorize(.notDetermined)
        XCTAssertTrue(model.busy)
        source.authorize(.authorizedWhenInUse, accuracy: .reducedAccuracy)
        XCTAssertFalse(model.busy); XCTAssertEqual(model.state, .approximate)
        XCTAssertTrue(source.precisionPrompts.isEmpty, "No chained second permission alert")
    }
    func testDeniedDoesNotReprompt() async {
        reset(.denied); let model = PhoneLocationSettings(); model.improvePrecision(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .unavailable); XCTAssertNotNil(model.message)
        XCTAssertEqual(CLLocationManager.instances[0].prompts, 0); XCTAssertTrue(CLLocationManager.instances[0].precisionPrompts.isEmpty)
    }
    func testRestrictedDoesNotReprompt() async {
        reset(.restricted); let model = PhoneLocationSettings(); model.improvePrecision(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .unavailable); XCTAssertEqual(CLLocationManager.instances[0].prompts, 0)
    }
    func testServicesDisabledDoesNotPrompt() async {
        reset(.notDetermined); CLLocationManager.enabled = false
        let model = PhoneLocationSettings(); model.improvePrecision(); await waitUntil { !model.busy }
        XCTAssertEqual(CLLocationManager.instances[0].prompts, 0); XCTAssertTrue(model.message?.contains("위치 서비스") == true)
    }
    func testAlreadyPreciseDoesNotRequestUpgrade() async {
        reset(); let model = PhoneLocationSettings(); model.improvePrecision(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .precise); XCTAssertTrue(CLLocationManager.instances[0].precisionPrompts.isEmpty)
    }
    func testReducedUsesDeclaredPurposeAndNilErrorDoesNotMeanGranted() async {
        reset(accuracy: .reducedAccuracy); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.completion != nil }
        let source = CLLocationManager.instances.last!; XCTAssertEqual(source.precisionPrompts, ["NearbySearchPrecision"])
        source.authorize(.authorizedWhenInUse, accuracy: .reducedAccuracy); XCTAssertTrue(model.busy)
        source.completion?(nil); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .approximate); XCTAssertNil(model.message); XCTAssertNil(source.delegate)
    }
    func testPrecisionCompletionReadsActualFacts() async {
        reset(.authorizedAlways, accuracy: .reducedAccuracy); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.completion != nil }
        let source = CLLocationManager.instances.last!; source.accuracyAuthorization = .fullAccuracy
        source.completion?(nil); await waitUntil { !model.busy }; XCTAssertEqual(model.state, .precise)
    }
    func testDelegateGrantFinishesEvenWhenPromptMakesAppInactive() async {
        reset(.notDetermined); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.prompts == 1 }
        UIApplication.shared.applicationState = .inactive
        CLLocationManager.instances.last!.authorize(.authorizedWhenInUse)
        XCTAssertFalse(model.busy); XCTAssertEqual(model.state, .precise)
    }
    func testPrecisionErrorKeepsReducedState() async {
        reset(accuracy: .reducedAccuracy); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.completion != nil }
        CLLocationManager.instances.last!.completion?(NSError(domain: "test", code: 1))
        await waitUntil { !model.busy }; XCTAssertEqual(model.state, .approximate); XCTAssertNotNil(model.message)
    }
    func testDoubleTapAndRefreshDoNotOverlapPrompt() async {
        reset(.notDetermined); let model = PhoneLocationSettings(); model.improvePrecision(); model.improvePrecision(); model.refresh()
        await waitUntil { CLLocationManager.instances.last?.prompts == 1 }
        XCTAssertEqual(CLLocationManager.instances.count, 1); model.cancel()
    }
    func testBackgroundAndInactiveCannotStartRequests() async {
        reset(); let model = PhoneLocationSettings()
        for value in [UIApplication.State.background, .inactive] {
            UIApplication.shared.applicationState = value; model.improvePrecision(); model.refresh()
        }
        XCTAssertTrue(CLLocationManager.instances.isEmpty); XCTAssertFalse(model.busy)
    }
    func testCancellationDropsOldCompletionDuringNewRequest() async {
        reset(accuracy: .reducedAccuracy); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.completion != nil }
        let old = CLLocationManager.instances.last!; model.cancel(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.count == 2 && CLLocationManager.instances.last?.completion != nil }
        old.accuracyAuthorization = .fullAccuracy; old.completion?(nil)
        model.locationManagerDidChangeAuthorization(old)
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertTrue(model.busy); XCTAssertEqual(model.state, .approximate); XCTAssertNil(old.delegate)
        let current = CLLocationManager.instances.last!; current.authorize(.authorizedWhenInUse)
        XCTAssertEqual(model.state, .precise); XCTAssertFalse(model.busy)
    }
    func testBackgroundCallbackRetiresOwner() async {
        reset(.notDetermined); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.prompts == 1 }
        UIApplication.shared.applicationState = .background
        let source = CLLocationManager.instances.last!; source.authorize(.authorizedWhenInUse)
        XCTAssertFalse(model.busy); XCTAssertNil(source.delegate); XCTAssertEqual(model.state, .unavailable)
    }
    func testBackgroundPrecisionCompletionDoesNotPublishGrant() async {
        reset(accuracy: .reducedAccuracy); let model = PhoneLocationSettings(); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.completion != nil }
        UIApplication.shared.applicationState = .background
        let source = CLLocationManager.instances.last!; source.accuracyAuthorization = .fullAccuracy; source.completion?(nil)
        await waitUntil { !model.busy }; XCTAssertEqual(model.state, .approximate); XCTAssertNil(source.delegate)
    }
    func testTimeoutRetiresUnansweredRequestAndLateDelegate() async {
        reset(.notDetermined); let model = PhoneLocationSettings(timeoutNanoseconds: 50_000_000); model.improvePrecision()
        await waitUntil { CLLocationManager.instances.last?.prompts == 1 }
        let source = CLLocationManager.instances.last!; await waitUntil { !model.busy }
        XCTAssertTrue(model.message?.contains("시간") == true); XCTAssertNil(source.delegate)
        source.authorizationStatus = .authorizedWhenInUse; model.locationManagerDidChangeAuthorization(source)
        XCTAssertEqual(model.state, .unavailable)
    }
    func testCancelBeforeServiceProbeCannotPrompt() async {
        reset(.notDetermined); let model = PhoneLocationSettings(); model.improvePrecision(); model.cancel()
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertFalse(model.busy); XCTAssertEqual(CLLocationManager.instances[0].prompts, 0)
    }
    func testReturnFromSettingsReadsRevokedPermission() async {
        reset(); let model = PhoneLocationSettings(); model.refresh(); await waitUntil { !model.busy }
        model.cancel(); CLLocationManager.status = .denied
        model.refresh(); await waitUntil { !model.busy }
        XCTAssertEqual(model.state, .unavailable); XCTAssertNil(model.message)
    }
}
