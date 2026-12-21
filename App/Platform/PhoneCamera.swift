import AVFoundation
import SwiftUI
import TanosiCore

/// All session mutations and capture continuations are confined to queue.
/// The preview layer may reference the session on the main thread, as in AVCam.
private final class CameraEngine: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "tanoci.camera.session")
    private let output = AVCapturePhotoOutput()
    private var configured = false
    private var pending: (id: Int64, continuation: CheckedContinuation<Data, Error>)?
    private var result: Result<Data, Error>?

    func prepare() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if !configured {
                        session.beginConfiguration()
                        defer { session.commitConfiguration() }
                        session.sessionPreset = .photo
                        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw CameraFailure.unavailable }
                        let input = try AVCaptureDeviceInput(device: camera)
                        guard session.canAddInput(input) else { throw CameraFailure.unavailable }
                        session.addInput(input)
                        guard session.canAddOutput(output) else {
                            session.removeInput(input); throw CameraFailure.unavailable
                        }
                        session.addOutput(output); output.maxPhotoQualityPrioritization = .balanced
                        configured = true
                    }
                    session.startRunning()
                    guard session.isRunning else { throw CameraFailure.unavailable }
                    continuation.resume()
                } catch { continuation.resume(throwing: CameraFailure.unavailable) }
            }
        }
    }
    func capture(orientation: CameraOrientation) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard pending == nil, session.isRunning, output.availablePhotoCodecTypes.contains(.jpeg),
                      let connection = output.connection(with: .video), connection.isActive else {
                    continuation.resume(throwing: CameraFailure.capture); return
                }
                if connection.isVideoOrientationSupported { connection.videoOrientation = orientation.avOrientation }
                // Fresh settings per shot; never reuse an AVFoundation uniqueID.
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = .balanced
                settings.flashMode = .off
                pending = (settings.uniqueID, continuation); result = nil
                output.capturePhoto(with: settings, delegate: self)
            }
        }
    }
    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if session.isRunning { session.stopRunning() }
                let old = pending; pending = nil; result = nil
                old?.continuation.resume(throwing: CancellationError())
                continuation.resume()
            }
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        // File representation retains camera orientation. LocalPhotoProcessor
        // rotates upright and strips metadata before the app persists its copy.
        let bytes = error == nil ? photo.fileDataRepresentation() : nil
        queue.async { [self] in
            guard pending?.id == id else { return }
            if let bytes, bytes.count <= LocalLibrary.maximumPhotoBytes { result = .success(bytes) }
            else { result = .failure(CameraFailure.capture) }
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let id = resolvedSettings.uniqueID; let failed = error != nil
        queue.async { [self] in
            guard let shot = pending, shot.id == id else { return }
            pending = nil
            let completed = failed ? Result<Data, Error>.failure(CameraFailure.capture) : result ?? .failure(CameraFailure.capture)
            result = nil; shot.continuation.resume(with: completed)
        }
    }
}

@MainActor final class PhoneCameraHardware: CameraHardware {
    var onFailure: (@MainActor (CameraFailure) -> Void)?
    private let engine = CameraEngine()
    var session: AVCaptureSession { engine.session }
    private var observers: [NSObjectProtocol] = []
    private var generation = UUID()
    func prepare() async throws {
        let ticket = generation
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { throw CameraFailure.denied }
        case .authorized: break
        default: throw CameraFailure.denied
        }
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == ticket else { return }; self.onFailure?(.interrupted)
                }
            })
        }
        try await engine.prepare()
        try Task.checkCancellation()
    }
    func capture(orientation: CameraOrientation) async throws -> Data { try await engine.capture(orientation: orientation) }
    func stop() async {
        generation = UUID()
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers.removeAll()
        await engine.stop()
    }
}

@MainActor final class PhoneCameraModel: ObservableObject {
    @Published private(set) var phase: CameraPhase = .idle
    @Published private(set) var message = "촬영할 장면을 확인해 주세요."
    var orientation: CameraOrientation = .portrait
    private let hardware: PhoneCameraHardware
    private let controller: CameraController
    var session: AVCaptureSession { hardware.session }
    init(activities: ActivityCoordinator) {
        let hardware = PhoneCameraHardware(); self.hardware = hardware
        controller = CameraController(hardware: hardware, activities: activities)
        controller.onChange = { [weak self] in
            guard let self else { return }; self.phase = self.controller.phase; self.message = self.controller.message
        }
    }
    func open(onPhoto: @escaping @MainActor (Data) -> Void) { controller.onPhoto = onPhoto; controller.start() }
    func capture() { controller.capture(orientation: orientation) }
    func stop() { controller.stop() }
}

private extension CameraOrientation {
    var avOrientation: AVCaptureVideoOrientation {
        switch self {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }
}

@MainActor struct PhoneCameraPreview: UIViewRepresentable {
    @ObservedObject var camera: PhoneCameraModel
    /// 사진 번역 전체 화면(#373)은 화면을 꽉 채운다. 기본은 기존처럼 비율 유지.
    var fills = false
    /// 사진 번역(#373): 셔터를 누른 순간 미리보기를 그 장면에서 멈춘다(휴대폰을 움직여도 화면이 따라가지 않음).
    var frozen = false
    func makeUIView(context: Context) -> CameraPreviewSurface {
        let view = CameraPreviewSurface()
        view.preview.session = camera.session; view.preview.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        view.backgroundColor = .black
        view.orientationChanged = { [weak camera] in camera?.orientation = $0 }
        return view
    }
    func updateUIView(_ view: CameraPreviewSurface, context: Context) {
        // 미리보기 연결을 끄면 마지막 장면이 그대로 멈춰 보인다. 다시 켜면 이어서 움직인다.
        if let connection = view.preview.connection, connection.isEnabled == frozen { connection.isEnabled = !frozen }
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: CameraPreviewSurface, coordinator: ()) { view.preview.session = nil }
}

@MainActor final class CameraPreviewSurface: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var orientationChanged: ((CameraOrientation) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        let orientation: CameraOrientation
        switch window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: orientation = .landscapeLeft
        case .landscapeRight: orientation = .landscapeRight
        case .portraitUpsideDown: orientation = .portraitUpsideDown
        default: orientation = .portrait
        }
        if let connection = preview.connection, connection.isVideoOrientationSupported { connection.videoOrientation = orientation.avOrientation }
        orientationChanged?(orientation)
    }
}
