@preconcurrency import Vision
@preconcurrency import CoreGraphics
@preconcurrency import CoreMedia
import Foundation
import TanosiCore

/// The only image type intended for the live preview/publisher. The image is
/// materialized AFTER the region blur and full-frame privacy gate.
struct ProtectedLiveFrame: @unchecked Sendable {
    let image: CGImage
    let plan: LivePrivacyPlan
    let presentationTime: CMTime
    let sourceReceivedAt: TimeInterval
}

@MainActor final class LivePrivacyProcessor {
    enum Event { case frame(ProtectedLiveFrame), blocked }
    private let worker: LivePrivacyWorker
    private var receive: (@MainActor (Event) -> Void)?
    private var active = true
    private var busy = false
    private var pending: GlassesDecodedFrame?
    private var generation = UUID()
    private var lastOutputAt: TimeInterval?
    private var watchdog: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    init(mode: BroadcastPrivacy, receive: @escaping @MainActor (Event) -> Void) {
        self.receive = receive; worker = LivePrivacyWorker(mode: mode)
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, self.active else { return }
                if let last = self.lastOutputAt, ProcessInfo.processInfo.systemUptime - last > LiveFacePrivacyPolicy.staleSeconds {
                    self.lastOutputAt = nil; self.receive?(.blocked)
                }
            }
        }
    }
    func submit(_ frame: GlassesDecodedFrame) {
        guard active else { return }
        pending = frame // One latest frame; no unbounded Vision/CPU work queue.
        processNext()
    }
    func select(_ mode: BroadcastPrivacy) {
        guard active else { return }
        generation = UUID(); pending = nil; lastOutputAt = nil
        worker.select(mode); receive?(.blocked)
    }
    func interruptTracking() {
        guard active else { return }
        generation = UUID(); pending = nil; lastOutputAt = nil
        worker.interruptTracking(); receive?(.blocked)
    }
    func refreshDetection() {
        guard active else { return }
        generation = UUID(); pending = nil; lastOutputAt = nil
        worker.refreshDetection(); receive?(.blocked)
    }
    func close() async {
        if closing == nil {
            active = false; generation = UUID(); pending = nil; receive = nil
            watchdog?.cancel(); watchdog = nil
            let worker = worker; closing = Task { await worker.close() }
        }
        await closing?.value
    }
    private func processNext() {
        guard active, !busy, let frame = pending else { return }
        pending = nil; busy = true; let ticket = generation
        worker.render(frame) { [weak self] output in
            guard let self else { return }
            self.busy = false
            guard self.active else { return }
            if ticket == self.generation {
                let now = ProcessInfo.processInfo.systemUptime
                if let output, output.sourceReceivedAt <= now, now - output.sourceReceivedAt <= LiveFacePrivacyPolicy.staleSeconds {
                    self.lastOutputAt = output.sourceReceivedAt; self.receive?(.frame(output))
                } else {
                    self.lastOutputAt = nil; self.receive?(.blocked)
                }
            }
            self.processNext()
        }
    }
}

private final class LivePrivacyWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.tanoci.live.privacy", qos: .userInitiated)
    private var sequence = VNSequenceRequestHandler()
    private var policy: LiveFacePrivacyPolicy
    private struct Track { let id: Int; let request: VNTrackObjectRequest; let face: LiveDetectedFace }
    private var tracks: [Track] = []
    private var nextID = 1
    private var lastDetection: TimeInterval?
    private var lastNonemptyAt: TimeInterval?
    private var heldFaces: [LiveDetectedFace] = []
    private var closed = false
    init(mode: BroadcastPrivacy) { policy = LiveFacePrivacyPolicy(mode: mode) }
    func select(_ mode: BroadcastPrivacy) {
        queue.async { [self] in policy.select(mode); resetTracker() }
    }
    func interruptTracking() {
        queue.async { [self] in policy.interruptTracking(); resetTracker() }
    }
    func refreshDetection() {
        // The camera/tracker stayed alive during RTMPS recovery. Keep its locked
        // identity, but require fresh detection before revealing another frame.
        queue.async { [self] in policy.invalidateDetection(); lastDetection = nil }
    }
    func close() async {
        await withCheckedContinuation { done in
            queue.async { [self] in closed = true; resetTracker(); done.resume() }
        }
    }
    private func resetTracker() {
        tracks = []; sequence = VNSequenceRequestHandler(); lastDetection = nil
        heldFaces = []; lastNonemptyAt = nil
    }
    func render(_ frame: GlassesDecodedFrame, complete: @escaping @MainActor (ProtectedLiveFrame?) -> Void) {
        queue.async { [self] in
            let output: ProtectedLiveFrame? = autoreleasepool {
                guard !closed else { return nil }
                let now = ProcessInfo.processInfo.systemUptime
                guard frame.receivedAt <= now, now - frame.receivedAt <= LiveFacePrivacyPolicy.staleSeconds else {
                    policy.invalidateDetection(); return nil
                }
                let image: CGImage
                let plan: LivePrivacyPlan
                do {
                    let input = try LiveCPUBitmap.copy(frame.pixels)
                    if lastDetection == nil || now - lastDetection! >= 0.25 {
                        do { try detect(input, sourceReceivedAt: frame.receivedAt) }
                        catch { policy.invalidateDetection(); resetTracker() }
                    }
                    plan = policy.plan(now: ProcessInfo.processInfo.systemUptime)
                    let raster = try LiveCPUBitmap.resized(input, maximum: 1280)
                    let protected = try LivePrivacyRaster.render(raster.bytes, width: raster.width, height: raster.height, plan: plan)
                    image = try LiveCPUBitmap.image(Data(protected), width: raster.width, height: raster.height, stride: raster.width * 4)
                } catch {
                    policy.invalidateDetection(); return nil
                }
                return ProtectedLiveFrame(image: image, plan: plan, presentationTime: frame.presentationTime, sourceReceivedAt: frame.receivedAt)
            }
            Task { @MainActor in complete(output) }
        }
    }
    private func detect(_ input: CGImage, sourceReceivedAt: TimeInterval) throws {
        let image = try LiveCPUBitmap.resizedImage(input, maximum: 640)
        if !tracks.isEmpty { try sequence.perform(tracks.map(\.request), on: image, orientation: .up) }
        let request = VNDetectFaceRectanglesRequest()
        request.usesCPUOnly = true
        try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
        let observations = request.results ?? []
        guard observations.count <= 32 else { throw GlassesStreamFailure.tooLarge }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - sourceReceivedAt <= LiveFacePrivacyPolicy.staleSeconds else { throw GlassesStreamFailure.lostStream }
        lastDetection = now
        if observations.isEmpty {
            if !heldFaces.isEmpty, let lastNonemptyAt, now - lastNonemptyAt <= 0.4 {
                policy.update(heldFaces, observedAt: now, now: now, heldFromPreviousFrame: true)
            } else {
                tracks = []; sequence = VNSequenceRequestHandler(); heldFaces = []; lastNonemptyAt = nil
                policy.update([], observedAt: now, now: now)
            }
            return
        }
        let detected = try observations.map { try face($0.boundingBox, id: nil) }
        let predictions: [(Track, LiveDetectedFace)] = try tracks.compactMap { track in
            guard let observation = track.request.results?.first as? VNDetectedObjectObservation,
                  observation.confidence >= 0.5 else { return nil }
            return (track, try face(observation.boundingBox, id: track.id))
        }
        // A tracked region must have exactly one unambiguous fresh face match.
        // Ambiguous crossings get new IDs; a locked presenter then requires a
        // user relock rather than following a guessed identity to another face.
        var proposals: [Int: Int] = [:]
        for (index, face) in detected.enumerated() {
            let ranked = predictions.enumerated().map { ($0.offset, face.intersectionOverUnion($0.element.1)) }
                .filter { $0.1 >= 0.2 }.sorted { $0.1 > $1.1 }
            if let best = ranked.first, ranked.count == 1 || best.1 - ranked[1].1 >= 0.1 { proposals[index] = best.0 }
        }
        var output: [LiveDetectedFace] = []; var next: [Track] = []
        for (index, box) in detected.enumerated() {
            let proposal = proposals[index]
            let match = proposal.flatMap { value in proposals.values.filter { $0 == value }.count == 1 ? predictions[value].0 : nil }
            let id: Int
            if let match { id = match.id }
            else {
                guard nextID < Int.max else { throw GlassesStreamFailure.tooLarge }
                id = nextID; nextID += 1
            }
            let movement = match.map { hypot(box.centerX - $0.face.centerX, box.centerY - $0.face.centerY) } ?? 0
            let mapped = LiveDetectedFace(left: box.left, top: box.top, right: box.right, bottom: box.bottom, trackingID: id, movement: movement)
            let tracking = match?.request ?? VNTrackObjectRequest(detectedObjectObservation: observations[index])
            tracking.inputObservation = observations[index]; tracking.trackingLevel = .accurate
            tracking.usesCPUOnly = true
            next.append(Track(id: id, request: tracking, face: mapped)); output.append(mapped)
        }
        tracks = next; heldFaces = output; lastNonemptyAt = now
        policy.update(output, observedAt: now, now: now)
    }
    private func face(_ box: CGRect, id: Int?) throws -> LiveDetectedFace {
        guard [box.minX, box.minY, box.maxX, box.maxY].allSatisfy(\.isFinite) else { throw GlassesStreamFailure.malformedMessage }
        // Vision's origin is bottom-left; Android policy uses top-left.
        let mapped = LiveDetectedFace(left: Double(max(0, box.minX)), top: Double(max(0, 1 - box.maxY)),
            right: Double(min(1, box.maxX)), bottom: Double(min(1, 1 - box.minY)), trackingID: id)
        guard mapped.valid else { throw GlassesStreamFailure.malformedMessage }; return mapped
    }
}
