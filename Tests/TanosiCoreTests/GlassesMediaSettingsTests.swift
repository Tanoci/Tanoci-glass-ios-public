import Foundation
import XCTest
@testable import TanosiCore

@MainActor private final class MediaPort: GlassesMediaSettingsPort {
    var device = UUID()
    var connected = true
    var calls: [(UUID, UUID, GlassesVideoSettings?)] = []
    var callbacks: [@MainActor (Result<GlassesVideoSettings, GlassesMediaFailure>) -> Void] = []
    var cancelled: [UUID] = []
    var failure: GlassesMediaFailure?
    var immediate: GlassesVideoSettings?
    func isMediaDeviceCurrent(_ id: UUID) -> Bool { connected && device == id }
    func mediaSettings(device: UUID, request: UUID, desired: GlassesVideoSettings?,
        complete: @escaping @MainActor (Result<GlassesVideoSettings, GlassesMediaFailure>) -> Void) throws {
        if let failure { throw failure }
        calls.append((device, request, desired)); callbacks.append(complete)
        if let immediate { complete(.success(immediate)) }
    }
    func cancelMediaSettings(request: UUID) { cancelled.append(request) }
}

final class GlassesMediaSettingsTests: XCTestCase {
    func testMediaSettingsChoicesAndDurationLabelsMatchAndroid() {
        XCTAssertEqual(GlassesVideoSettings.durations, [60, 120, 180, 240, 300, 360, 420, 480, 540, 600])
        XCTAssertFalse(GlassesVideoSettings(seconds: 30).selectable)
        XCTAssertTrue(GlassesVideoSettings(seconds: 240, fps: 24).selectable)
        XCTAssertEqual(GlassesVideoSettings(seconds: 240).durationLabel, "4분")
        XCTAssertEqual(GlassesVideoSettings.frameRates, [15, 24, 30])
        XCTAssertEqual(GlassesVideoSettings(seconds: 30).durationLabel, "30초")
        XCTAssertEqual(GlassesVideoSettings().durationLabel, "10분")
        XCTAssertFalse(GlassesVideoSettings(seconds: 10, fps: 60).selectable)
        XCTAssertTrue(GlassesVideoSettings(seconds: 10, fps: 60).validReadback)
        XCTAssertFalse(GlassesVideoSettings(seconds: 0).validReadback)
    }
    @MainActor func testMediaSettingsReadDoesNotPersistAndPreservesUnselectableActualValues() async {
        let port = MediaPort(), activities = ActivityCoordinator()
        let value = GlassesVideoSettings(seconds: 120, fps: 5)
        let controller = GlassesMediaSettingsController(port: port, activities: activities, persist: { _, _ in XCTFail() })
        controller.setDevice(port.device); controller.refresh()
        XCTAssertTrue(controller.state.busy); XCTAssertNil(controller.state.current)
        XCTAssertNil(port.calls[0].2)
        port.callbacks[0](.success(value))
        XCTAssertEqual(controller.state.current, value); XCTAssertEqual(controller.state.message, "현재 안경 설정")
        XCTAssertFalse(controller.state.busy); controller.reset()
    }
    @MainActor func testMediaSettingsWriteSuccessRequiresMatchingReadbackAndPersistsExactDeviceOnce() async {
        let port = MediaPort(), activities = ActivityCoordinator()
        var saved: [(UUID, GlassesVideoSettings)] = []
        let controller = GlassesMediaSettingsController(port: port, activities: activities, persist: { saved.append(($0, $1)) })
        controller.setDevice(port.device); controller.refresh(); port.callbacks[0](.success(.init()))
        let desired = GlassesVideoSettings(seconds: 60, fps: 24)
        controller.apply(desired)
        XCTAssertTrue(controller.state.busy); XCTAssertTrue(saved.isEmpty)
        XCTAssertEqual(port.calls[1].2, desired)
        port.callbacks[1](.success(desired)); port.callbacks[1](.success(desired))
        XCTAssertEqual(saved.count, 1); XCTAssertEqual(saved.first?.0, port.device); XCTAssertEqual(saved.first?.1, desired)
        XCTAssertEqual(controller.state.message, "적용 완료"); controller.reset()
    }
    @MainActor func testMediaSettingsRejectedValueDisplaysDeviceValueWithoutPersisting() async {
        let port = MediaPort(), activities = ActivityCoordinator()
        let controller = GlassesMediaSettingsController(port: port, activities: activities, persist: { _, _ in XCTFail() })
        controller.setDevice(port.device); controller.refresh(); port.callbacks[0](.success(.init()))
        controller.apply(.init(seconds: 60, fps: 15)); port.callbacks[1](.success(.init()))
        XCTAssertEqual(controller.state.current, GlassesVideoSettings())
        XCTAssertEqual(controller.state.message, "기기가 설정을 수락하지 않았어요. 현재 값을 표시합니다.")
        controller.reset()
    }
    @MainActor func testMediaSettingsCannotWriteBeforeReadOrUseInvalidChoices() async {
        let port = MediaPort()
        let controller = GlassesMediaSettingsController(port: port, activities: ActivityCoordinator())
        controller.setDevice(port.device); controller.apply(.init())
        XCTAssertEqual(controller.state.message, "설정값을 확인해 주세요."); XCTAssertTrue(port.calls.isEmpty)
        let shared = GlassesMediaSettingsController(port: port, activities: ActivityCoordinator())
        shared.setDevice(port.device); shared.refresh(); port.callbacks[0](.success(.init()))
        shared.apply(.init(seconds: 0, fps: 30)); XCTAssertEqual(port.calls.count, 1); shared.reset()
    }
    @MainActor func testMediaSettingsSerializesRequestsAndConflictsWithTranslationMediaLease() async throws {
        let port = MediaPort(), activities = ActivityCoordinator()
        let controller = GlassesMediaSettingsController(port: port, activities: activities)
        controller.setDevice(port.device)
        let translation = try activities.acquire(.translation, resources: [.glassesMedia])
        controller.refresh(); XCTAssertTrue(port.calls.isEmpty); XCTAssertFalse(controller.state.busy)
        activities.release(translation); controller.refresh(); controller.refresh(); controller.apply(.init())
        XCTAssertEqual(port.calls.count, 1)
        XCTAssertThrowsError(try activities.acquire(.live, resources: [.glassesMedia]))
        port.callbacks[0](.success(.init()))
        XCTAssertNoThrow(try activities.acquire(.live, resources: [.glassesMedia])); controller.reset()
    }
    @MainActor func testMediaSettingsDisconnectAndOldReadCannotOverwriteReplacementDevice() async {
        let port = MediaPort()
        let shared = GlassesMediaSettingsController(port: port, activities: ActivityCoordinator())
        shared.setDevice(port.device); shared.refresh()
        let oldRequest = port.calls[0].1
        shared.setDevice(nil); port.device = UUID(); shared.setDevice(port.device); shared.refresh()
        port.callbacks[0](.success(.init(seconds: 30, fps: 15)))
        XCTAssertTrue(shared.state.busy); XCTAssertNil(shared.state.current); XCTAssertTrue(port.cancelled.contains(oldRequest))
        port.callbacks[1](.success(.init(seconds: 60, fps: 24)))
        XCTAssertEqual(shared.state.current?.fps, 24); shared.reset()
    }
    @MainActor func testMediaSettingsTimeoutClearsActualAndRejectsLateSuccess() async {
        let port = MediaPort(), activities = ActivityCoordinator()
        let controller = GlassesMediaSettingsController(port: port, activities: activities, timeoutNanoseconds: 10_000_000)
        let timedOut = expectation(description: "timeout")
        controller.setDevice(port.device)
        controller.onChange = { if !controller.state.busy, controller.state.message?.contains("응답") == true { timedOut.fulfill() } }
        controller.refresh()
        await fulfillment(of: [timedOut], timeout: 2)
        let state = controller.state; port.callbacks[0](.success(.init()))
        XCTAssertEqual(controller.state, state); XCTAssertNil(state.current); XCTAssertEqual(port.cancelled.count, 1)
        XCTAssertNoThrow(try activities.acquire(.live, resources: [.glassesMedia])); controller.onChange = nil; controller.reset()
    }
    @MainActor func testMediaSettingsInvalidReadAndPortFailureDoNotReportApplied() async {
        let port = MediaPort()
        let shared = GlassesMediaSettingsController(port: port, activities: ActivityCoordinator())
        shared.setDevice(port.device); shared.refresh(); port.callbacks[0](.success(.init(seconds: 0)))
        XCTAssertNil(shared.state.current); XCTAssertEqual(shared.state.message, "설정을 읽지 못했어요.")
        port.failure = .reconnectRequired; shared.refresh()
        XCTAssertFalse(shared.state.busy); XCTAssertEqual(shared.state.message, GlassesMediaFailure.reconnectRequired.message)
        shared.reset()
    }
    @MainActor func testMediaSettingsPersistenceFailureKeepsConfirmedHardwareValue() async {
        let port = MediaPort()
        let controller = GlassesMediaSettingsController(port: port, activities: ActivityCoordinator(), persist: { _, _ in throw GlassesMediaFailure.write })
        controller.setDevice(port.device); controller.refresh(); port.callbacks[0](.success(.init()))
        let desired = GlassesVideoSettings(seconds: 180, fps: 24)
        controller.apply(desired); port.callbacks[1](.success(desired))
        XCTAssertEqual(controller.state.current, desired); XCTAssertEqual(controller.state.message, "기기에 적용됐지만 앱 저장에 실패했어요.")
        controller.reset()
    }
    @MainActor func testMediaSettingsSynchronousCompletionCannotBeOverwrittenByTimeout() async {
        let port = MediaPort(); port.immediate = .init()
        let controller = GlassesMediaSettingsController(port: port, activities: ActivityCoordinator())
        controller.setDevice(port.device); controller.refresh()
        XCTAssertFalse(controller.state.busy); XCTAssertEqual(controller.state.current, GlassesVideoSettings())
        controller.reset()
    }
    @MainActor func testMediaSettingsReentrantCancelPreventsDispatchAndReleasesLease() async throws {
        let port = MediaPort(), activities = ActivityCoordinator()
        let controller = GlassesMediaSettingsController(port: port, activities: activities)
        controller.setDevice(port.device)
        controller.onChange = { if controller.state.busy { controller.setDevice(nil) } }
        controller.refresh()
        XCTAssertTrue(port.calls.isEmpty); XCTAssertFalse(controller.state.busy); XCTAssertNil(controller.device)
        XCTAssertNoThrow(try activities.acquire(.translation, resources: [.glassesMedia]))
        controller.onChange = nil; controller.reset()
    }
}
