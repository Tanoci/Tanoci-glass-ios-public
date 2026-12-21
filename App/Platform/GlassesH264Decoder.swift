@preconcurrency import VideoToolbox
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
import Foundation
import TanosiCore

/// Immutable decoded input for the privacy processor. Never bind this raw
/// pixel buffer directly to a public preview or publishing encoder.
struct GlassesDecodedFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let presentationTime: CMTime
    let receivedAt: TimeInterval
}

@MainActor final class GlassesH264Decoder {
    enum Event { case frame(GlassesDecodedFrame), discontinuity, failed(GlassesStreamFailure) }
    private let worker = H264DecodeWorker()
    private var active = true
    private var pendingCount = 0
    private var pendingBytes = 0
    private var recoveringOverload = false
    private var stopping: Task<Void, Never>?
    private var receive: (@MainActor (Event) -> Void)?
    init(receive: @escaping @MainActor (Event) -> Void) { self.receive = receive }

    func submit(_ event: H264RTPEvent) {
        guard active, !recoveringOverload else { return }
        let bytes: Int
        switch event {
        case .discontinuity: bytes = 0
        case .parameterSets(let values): bytes = values.reduce(0) { $0 + $1.count }
        case .accessUnit(let unit): bytes = unit.nalUnits.reduce(0) { $0 + $1.count + 4 }
        }
        guard bytes <= 4 * 1_024 * 1_024, pendingBytes <= 16 * 1_024 * 1_024 - bytes else {
            LiveDiagnostics.record("decoder input limit pending=\(pendingCount) queuedBytes=\(pendingBytes) eventBytes=\(bytes)")
            fail(.tooLarge); return
        }
        guard pendingCount < 8 else {
            // Audio route activation can pause the main actor briefly. Drop the
            // queued GOP and resume only after the decoder reaches a new IDR.
            recoveringOverload = true
            LiveDiagnostics.record("decoder queue recovery pending=\(pendingCount)")
            receive?(.discontinuity)
            return
        }
        pendingCount += 1; pendingBytes += bytes
        let receivedAt = ProcessInfo.processInfo.systemUptime
        worker.submit(event, receivedAt: receivedAt) { [weak self] result in
            guard let self else { return }
            self.pendingCount -= 1; self.pendingBytes -= bytes
            guard self.active else { return }
            switch result {
            case .success(let output):
                if self.recoveringOverload {
                    if self.pendingCount == 0 { self.resetAfterOverload() }
                    return
                }
                switch output {
                case .none: break
                case .discontinuity: self.receive?(.discontinuity)
                case .frame(let frame): self.receive?(.frame(frame))
                }
            case .failure(let failure): self.fail(failure)
            }
        }
    }
    private func resetAfterOverload() {
        worker.submit(.discontinuity, receivedAt: ProcessInfo.processInfo.systemUptime) { [weak self] result in
            guard let self, self.active else { return }
            switch result {
            case .success:
                self.recoveringOverload = false
                LiveDiagnostics.record("decoder queue recovered")
            case .failure(let failure): self.fail(failure)
            }
        }
    }
    /// Return only after queued decode work and the VT session have retired.
    func close() async {
        beginClose()
        await stopping?.value
    }
    private func fail(_ failure: GlassesStreamFailure) {
        guard active else { return }
#if DEBUG
        NSLog("[TanosiLive] H264 decoder failed error=%@", String(describing: failure))
        LiveDiagnostics.record("h264 decoder failed failure=\(failure)")
#endif
        let callback = receive
        beginClose()
        callback?(.failed(failure))
    }
    private func beginClose() {
        guard stopping == nil else { return }
        active = false; receive = nil
        let worker = worker
        stopping = Task { await worker.close() }
    }
}

/// All codec state belongs to one serial queue. Decode uses no asynchronous or
/// temporal-processing flags, so Apple guarantees its output callback completes
/// before the decode call returns. The main actor never waits synchronously.
private enum H264DecodeOutput: @unchecked Sendable { case none, discontinuity, frame(GlassesDecodedFrame) }
private final class H264DecodeWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.tanoci.glasses.h264", qos: .userInitiated)
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private var awaitingKeyFrame = true
    private var lastTimestamp: UInt32?
    private var ticks: Int64 = 0
    private var failed = false
    private var consecutiveDecodeFailures = 0
    private var closed = false
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    func submit(_ event: H264RTPEvent, receivedAt: TimeInterval,
                complete: @escaping @MainActor (Result<H264DecodeOutput, GlassesStreamFailure>) -> Void) {
        queue.async { [self] in
            let result: Result<H264DecodeOutput, GlassesStreamFailure>
            do {
                guard !closed, !failed else { throw GlassesStreamFailure.lostStream }
                let output = try consume(event, receivedAt: receivedAt)
                if case .frame = output { consecutiveDecodeFailures = 0 }
                result = .success(output)
            } catch {
                let failure = error as? GlassesStreamFailure ?? .unsupportedVideo
                retireCodec()
                if failure == .unsupportedVideo && consecutiveDecodeFailures < 6 {
                    consecutiveDecodeFailures += 1
                    LiveDiagnostics.record("decoder resumed after unsupported frame count=\(consecutiveDecodeFailures)")
                    result = .success(.discontinuity)
                } else {
                    failed = true
                    result = .failure(failure)
                }
            }
            Task { @MainActor in complete(result) }
        }
    }
    func close() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                closed = true; retireCodec(); sps = nil; pps = nil
                continuation.resume()
            }
        }
    }
    private func consume(_ event: H264RTPEvent, receivedAt: TimeInterval) throws -> H264DecodeOutput {
        switch event {
        case .discontinuity:
            retireCodec(); lastTimestamp = nil; ticks = 0; return .discontinuity
        case .parameterSets(let sets):
            guard !sets.isEmpty, sets.count <= 16 else { throw GlassesStreamFailure.malformedMessage }
            var changed = false
            for data in sets {
                guard (2...4_096).contains(data.count), let header = data.first, header & 128 == 0 else { throw GlassesStreamFailure.malformedMessage }
                switch header & 31 {
                case 7:
                    if sps != data { sps = data; retireCodec(); changed = true }
                case 8:
                    if pps != data { pps = data; retireCodec(); changed = true }
                default: throw GlassesStreamFailure.malformedMessage
                }
            }
            return changed ? .discontinuity : .none
        case .accessUnit(let unit):
            guard !awaitingKeyFrame || unit.isKeyFrame else { return .none }
            guard sps != nil, pps != nil else { return .none }
            if session == nil { try createCodec() }
            guard let session, let format else { throw GlassesStreamFailure.unsupportedVideo }
            guard !unit.nalUnits.isEmpty, unit.nalUnits.count <= 256 else { throw GlassesStreamFailure.malformedMessage }
            let bytes = unit.avcc
            guard !bytes.isEmpty, bytes.count <= 4 * 1_024 * 1_024 else {
                LiveDiagnostics.record("decoder access unit limit bytes=\(bytes.count)")
                throw GlassesStreamFailure.tooLarge
            }
            let time = try presentationTime(unit.timestamp)
            let sample = try makeSample(bytes, format: format, time: time)
            // Captured result is lock-protected because VideoToolbox may invoke
            // the synchronous callback on an internal thread before returning.
            let output = H264SynchronousOutput()
            var flags = VTDecodeInfoFlags()
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: &flags) { status, _, image, pts, _ in
                output.store(status: status, image: image, time: pts)
            }
            guard status == noErr else { throw GlassesStreamFailure.unsupportedVideo }
            let result = output.take()
            if flags.contains(.frameDropped) { retireCodec(); return .discontinuity }
            guard let result, result.status == noErr, let pixels = result.image,
                  CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferGetWidth(pixels) > 0, CVPixelBufferGetHeight(pixels) > 0,
                  result.time.isValid, !result.time.isIndefinite else { throw GlassesStreamFailure.unsupportedVideo }
            awaitingKeyFrame = false
            return .frame(GlassesDecodedFrame(pixels: pixels, presentationTime: result.time, receivedAt: receivedAt))
        }
    }
    private func createCodec() throws {
        guard let sps, let pps else { throw GlassesStreamFailure.unsupportedVideo }
        var description: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                let pointers = [spsBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), ppsBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)]
                let sizes = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { pointers in
                    sizes.withUnsafeBufferPointer { sizes in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                            parameterSetCount: 2, parameterSetPointers: pointers.baseAddress!, parameterSetSizes: sizes.baseAddress!,
                            nalUnitHeaderLength: 4, formatDescriptionOut: &description)
                    }
                }
            }
        }
        guard status == noErr, let description else { throw GlassesStreamFailure.unsupportedVideo }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard size.width > 0, size.height > 0, size.width <= 4_096, size.height <= 4_096,
              Int64(size.width) * Int64(size.height) <= 8_847_360 else { throw GlassesStreamFailure.tooLarge }
        let attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey as String: true]
        var candidate: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: description,
            decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &candidate)
        guard created == noErr, let candidate else { throw GlassesStreamFailure.unsupportedVideo }
        session = candidate; format = description; awaitingKeyFrame = true
    }
    private func presentationTime(_ value: UInt32) throws -> CMTime {
        if let previous = lastTimestamp {
            let delta = Int64(Int32(bitPattern: value &- previous))
            guard (-90_000...900_000).contains(delta), ticks <= Int64.max - 900_000 else { throw GlassesStreamFailure.lostStream }
            ticks += delta
        }
        lastTimestamp = value
        return CMTime(value: ticks, timescale: 90_000)
    }
    private func makeSample(_ bytes: Data, format: CMVideoFormatDescription, time: CMTime) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
            flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { throw GlassesStreamFailure.tooLarge }
        let copied = bytes.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        guard copied == kCMBlockBufferNoErr else { throw GlassesStreamFailure.tooLarge }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { throw GlassesStreamFailure.unsupportedVideo }
        return sample
    }
    private func retireCodec() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil; format = nil; awaitingKeyFrame = true
    }
}

private final class H264SynchronousOutput: @unchecked Sendable {
    struct Value { let status: OSStatus; let image: CVImageBuffer?; let time: CMTime }
    private let lock = NSLock()
    private var value: Value?
    func store(status: OSStatus, image: CVImageBuffer?, time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        value = Value(status: status, image: image, time: time)
    }
    func take() -> Value? { lock.lock(); defer { lock.unlock() }; return value }
}
