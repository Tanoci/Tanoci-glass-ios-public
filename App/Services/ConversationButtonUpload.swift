import Foundation

enum ConversationButtonUploadFailure: Error, Equatable {
    case busy, invalidAudio, connectionTimeout, retired
}

/// Sends one already completed, explicitly owned hardware-button utterance.
/// Receiving SDK stop or a quiet interval alone does not establish that input.
/// The caller owns transport/capture arbitration and must cancel that transport
/// if a native send cannot finish. No packet is retried on another connection.
@MainActor final class ConversationButtonUpload {
    private let ready: @MainActor () -> Bool
    private let current: @MainActor () -> Bool
    private let preparingNotice: @MainActor () async throws -> Void
    private let send: @MainActor (Data) async throws -> Void
    private let now: @MainActor () -> Double
    private let sleep: @MainActor (UInt64) async throws -> Void
    private var work: (id: UUID, task: Task<Void,Error>)?
    private var consumed = false
    private var retained = Data()
    var retired: Bool { work == nil }
    var retainedBytes: Int { retained.count }

    init(ready: @escaping @MainActor () -> Bool,
         current: @escaping @MainActor () -> Bool,
         preparingNotice: @escaping @MainActor () async throws -> Void,
         send: @escaping @MainActor (Data) async throws -> Void,
         now: @escaping @MainActor () -> Double = { ProcessInfo.processInfo.systemUptime },
         sleep: @escaping @MainActor (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds:$0) }) {
        self.ready = ready; self.current = current; self.preparingNotice = preparingNotice
        self.send = send; self.now = now; self.sleep = sleep
    }
    /// Android's authoritative float path uses32767 and truncation, not32768.
    static func pcm16(samples: [Float]) throws -> Data {
        guard !samples.isEmpty, samples.count <= 16_000*45,
              samples.allSatisfy({$0.isFinite}) else { throw ConversationButtonUploadFailure.invalidAudio }
        var data = Data(count:samples.count*2)
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for (index,sample) in samples.enumerated() {
                let value = UInt16(bitPattern:Int16(min(1,max(-1,sample))*32767))
                bytes[index*2] = UInt8(truncatingIfNeeded:value)
                bytes[index*2+1] = UInt8(truncatingIfNeeded:value>>8)
            }
        }
        return data
    }
    /// PCM must be the complete16kHz mono PCM16LE utterance, not live chunks.
    func submit(pcm16: Data) async throws {
        guard work == nil, !consumed else { throw ConversationButtonUploadFailure.busy }
        try Task.checkCancellation()
        guard !pcm16.isEmpty, pcm16.count.isMultiple(of:2), pcm16.count <= 16_000*45*2 else {
            throw ConversationButtonUploadFailure.invalidAudio
        }
        guard current() else { throw ConversationButtonUploadFailure.retired }
        let id = UUID(); consumed = true
        // Own storage independently of caller's SDK buffer and its lifetime.
        retained = pcm16.withUnsafeBytes { Data($0) }
        let task = Task { @MainActor [self] in
            defer {
                retained.resetBytes(in:0..<retained.count); retained.removeAll(keepingCapacity:false)
                if work?.id == id { work = nil }
            }
            try requireCurrent()
            // The utterance is already complete. This cannot mask its recording.
            try await preparingNotice(); try requireCurrent()
            let deadline = now()+28
            while true {
                try requireCurrent()
                guard now()<deadline else { throw ConversationButtonUploadFailure.connectionTimeout }
                if ready() { break }
                try await sleep(20_000_000)
            }
            try requireCurrent()
            for offset in stride(from:0,to:retained.count,by:3_200) {
                try requireCurrent()
                try await send(retained.subdata(in:offset..<min(offset+3_200,retained.count)))
                try requireCurrent(); try await sleep(100_000_000)
            }
            for _ in 0..<10 {
                try requireCurrent(); try await send(Data(repeating:0,count:3_200))
                try requireCurrent(); try await sleep(100_000_000)
            }
            try requireCurrent()
        }
        work = (id,task)
        try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{
            Task { @MainActor [weak self] in
                guard let self, self.work?.id == id else { return }; self.cancel()
            }
        })
    }
    func cancel() { work?.task.cancel() }
    /// Start a different owned turn only after old native sends have unwound.
    func reset() throws {
        guard retired else { throw ConversationButtonUploadFailure.busy }
        consumed = false
    }
    private func requireCurrent() throws {
        try Task.checkCancellation()
        guard current() else { throw ConversationButtonUploadFailure.retired }
    }
}
