import Foundation
import XCTest
@testable import TanosiCore

@MainActor private final class TestCameraHardware: CameraHardware {
    var onFailure: (@MainActor (CameraFailure) -> Void)?
    var prepareCount = 0
    var captureCount = 0
    var stopCount = 0
    var orientation: CameraOrientation?
    var prepareResult: CheckedContinuation<Void, Error>?
    var captureResult: CheckedContinuation<Data, Error>?
    var stopResult: CheckedContinuation<Void, Never>?
    var holdStop = false
    func prepare() async throws {
        prepareCount += 1
        try await withCheckedThrowingContinuation { prepareResult = $0 }
    }
    func capture(orientation: CameraOrientation) async throws -> Data {
        captureCount += 1; self.orientation = orientation
        return try await withCheckedThrowingContinuation { captureResult = $0 }
    }
    func stop() async {
        stopCount += 1
        if holdStop { await withCheckedContinuation { stopResult = $0 } }
    }
    func ready() { let value = prepareResult; prepareResult = nil; value?.resume() }
    func denied() { let value = prepareResult; prepareResult = nil; value?.resume(throwing: CameraFailure.denied) }
    func photo(_ data: Data) { let value = captureResult; captureResult = nil; value?.resume(returning: data) }
}

@MainActor final class CameraControllerTests: XCTestCase {
    private let jpeg = Data([0xff, 0xd8, 0, 0, 0xff, 0xd9])
    private func eventually(_ predicate: @escaping @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1_000 { if predicate() { return }; await Task.yield() }
        XCTFail("Expected lifecycle transition", file: file, line: line)
    }
    private func preview(_ camera: CameraController, _ hardware: TestCameraHardware) async {
        camera.start(); await eventually { hardware.prepareResult != nil }
        hardware.ready(); await eventually { camera.phase == .preview }
    }

    func testCameraDoesNotStartOrCaptureUntilExplicitlyRequested() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        camera.capture()
        XCTAssertEqual(hardware.prepareCount, 0); XCTAssertEqual(hardware.captureCount, 0)
        XCTAssertEqual(camera.phase, .idle)
    }

    func testCameraDuplicateStartDoesNotCreateSecondPermissionOrSessionTask() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        camera.start(); camera.start()
        await eventually { hardware.prepareResult != nil }
        XCTAssertEqual(hardware.prepareCount, 1); XCTAssertEqual(camera.phase, .preparing)
        camera.capture(); XCTAssertEqual(hardware.captureCount, 0)
        hardware.ready(); await eventually { camera.phase == .preview }
        camera.stop(); await eventually { camera.phase == .idle }
    }

    func testCameraPermissionDeniedShowsFailureAndReleasesLease() async throws {
        let hardware = TestCameraHardware(); let activities = ActivityCoordinator()
        let camera = CameraController(hardware: hardware, activities: activities)
        camera.start(); await eventually { hardware.prepareResult != nil }; hardware.denied()
        await eventually { camera.phase == .failed }
        XCTAssertEqual(camera.message, CameraFailure.denied.message)
        let lease = try activities.acquire(.live, resources: [.camera]); activities.release(lease)
    }

    func testCameraLatePermissionCannotReviveStoppedScreen() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        camera.start(); await eventually { hardware.prepareResult != nil }
        camera.stop(); await eventually { camera.phase == .idle }
        hardware.ready()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(camera.phase, .idle)
    }

    func testCameraCaptureIsSingleFlightAndStopsAfterDeliveringPhoto() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        var photos: [Data] = []; camera.onPhoto = { photos.append($0) }
        await preview(camera, hardware)
        camera.capture(orientation: .landscapeRight); camera.capture()
        await eventually { hardware.captureResult != nil }
        XCTAssertEqual(hardware.captureCount, 1)
        hardware.photo(jpeg); await eventually { camera.phase == .idle }
        XCTAssertEqual(photos, [jpeg]); XCTAssertEqual(hardware.stopCount, 1)
    }

    func testCameraLatePhotoAfterStopCannotEnterLibrary() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        var delivered = false; camera.onPhoto = { _ in delivered = true }
        await preview(camera, hardware); camera.capture()
        await eventually { hardware.captureResult != nil }
        camera.stop(); await eventually { camera.phase == .idle }; hardware.photo(jpeg)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(delivered)
    }

    func testCameraLeaseIsHeldUntilPhysicalStopCompletes() async throws {
        let hardware = TestCameraHardware(); let activities = ActivityCoordinator()
        let camera = CameraController(hardware: hardware, activities: activities)
        await preview(camera, hardware); hardware.holdStop = true
        camera.stop(); await eventually { hardware.stopResult != nil }
        camera.start(); XCTAssertEqual(hardware.prepareCount, 1)
        XCTAssertThrowsError(try activities.acquire(.live, resources: [.camera]))
        hardware.stopResult?.resume(); hardware.stopResult = nil
        await eventually { camera.phase == .idle }
        let lease = try activities.acquire(.live, resources: [.camera]); activities.release(lease)
    }

    func testCameraConflictingLeaseDoesNotRequestPermission() async throws {
        let hardware = TestCameraHardware(); let activities = ActivityCoordinator()
        let owned = try activities.acquire(.live, resources: [.camera])
        let camera = CameraController(hardware: hardware, activities: activities)
        camera.start()
        XCTAssertEqual(camera.phase, .failed); XCTAssertEqual(camera.message, CameraFailure.busy.message)
        XCTAssertEqual(hardware.prepareCount, 0); activities.release(owned)
    }

    func testCameraRejectsMalformedImageInsteadOfReportingSaved() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        var delivered = false; camera.onPhoto = { _ in delivered = true }
        await preview(camera, hardware); camera.capture()
        await eventually { hardware.captureResult != nil }; hardware.photo(Data([1, 2, 3, 4]))
        await eventually { camera.phase == .failed }
        XCTAssertEqual(camera.message, CameraFailure.invalidImage.message); XCTAssertFalse(delivered)
    }

    func testCameraInterruptedCaptureStopsAndDiscardsLaterReceipt() async {
        let hardware = TestCameraHardware()
        let camera = CameraController(hardware: hardware, activities: ActivityCoordinator())
        var delivered = false; camera.onPhoto = { _ in delivered = true }
        await preview(camera, hardware); camera.capture()
        await eventually { hardware.captureResult != nil }
        hardware.onFailure?(.interrupted); await eventually { camera.phase == .failed }
        hardware.photo(jpeg)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(delivered); XCTAssertEqual(camera.message, CameraFailure.interrupted.message)
    }
}
