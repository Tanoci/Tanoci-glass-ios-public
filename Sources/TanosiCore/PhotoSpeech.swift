import Foundation

public enum PhotoSpeechFailure: Error, Equatable, Sendable {
    case invalidText, busy, unavailable, interrupted, timedOut
    public var message: String {
        switch self {
        case .invalidText: return "답변을 음성으로 읽을 수 없습니다."
        case .busy: return "다른 기능에서 오디오를 사용 중이라 답변을 읽지 못했습니다."
        case .unavailable: return "한국어 음성 출력을 시작하지 못했습니다."
        case .interrupted: return "오디오 연결이 변경되어 답변 읽기를 중지했습니다."
        case .timedOut: return "음성 출력이 지연되어 답변 읽기를 중지했습니다."
        }
    }
}

/// Bounded utterances preserve every scalar, including whitespace and emoji.
/// A model answer is never silently truncated to the platform's utterance limit.
public struct PhotoSpeechPlan: Equatable, Sendable {
    public let chunks: [String]
    /// 읽을 음성 언어. 사진 번역(#373)에서 영어로 번역하면 "en-US"를 쓴다.
    public let language: String
    public init(_ text: String, language: String = "ko-KR") throws {
        self.language = language
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf16.count <= 32_768 else { throw PhotoSpeechFailure.invalidText }
        let scalars = Array(text.unicodeScalars)
        var start = 0, chunks: [String] = []
        while start < scalars.count {
            var end = start, width = 0, boundary: Int?
            while end < scalars.count {
                let scalar = scalars[end], units = scalar.value > 0xffff ? 2 : 1
                guard width + units <= 500 else { break }
                width += units; end += 1
                if CharacterSet.whitespacesAndNewlines.contains(scalar) || ".!?。！？".unicodeScalars.contains(scalar) { boundary = end }
            }
            // Avoid pathological tiny chunks if the only delimiter is near start.
            if end < scalars.count, let boundary, boundary - start >= (end - start) / 2 { end = boundary }
            chunks.append(String(String.UnicodeScalarView(scalars[start..<end])))
            start = end
        }
        self.chunks = chunks
    }
}

/// play must return/throw only after physical speech and its audio session retire.
/// stop requests cancellation; it is not a retirement receipt.
@MainActor public protocol PhotoSpeechPort: AnyObject {
    func play(_ plan: PhotoSpeechPlan, started: @escaping @MainActor () -> Void) async throws
    func stop()
}

/// One active worker plus one replaceable pending request implements QUEUE_FLUSH.
/// Other audio owners cannot be released or borrowed by a photo answer.
@MainActor public final class PhotoSpeechSession {
    public enum Phase: Equatable, Sendable { case idle, waiting, speaking, stopping, finished, failed }
    public private(set) var phase: Phase = .idle
    public private(set) var failure: PhotoSpeechFailure?
    public var onChange: (@MainActor () -> Void)?
    private struct Request { let id: UUID; let plan: PhotoSpeechPlan }
    private let port: any PhotoSpeechPort
    private let activities: ActivityCoordinator
    public var allowsPlayback: @MainActor () -> Bool
    /// 사진 번역 읽기처럼 사용자가 화면에서 직접 누른 읽기는, 다른 기능이 스피커를 쓰고 있어도 그 오디오 위에 같이 읽는다.
    /// 이때 스피커 자원은 빼앗지 않고(`sharingSpeaker`), 재생기는 다른 기능의 오디오 설정을 바꾸지 않아야 한다.
    public var allowsSharedSpeaker = false
    public private(set) var sharingSpeaker = false
    private let waitSeconds: Double
    private var pending: Request?
    private var worker: Task<Void, Never>?
    private var active: Task<Void, Never>?
    private var revision = UUID()

    public init(port: any PhotoSpeechPort, activities: ActivityCoordinator, waitSeconds: Double = 5,
                allowsPlayback: @escaping @MainActor () -> Bool = { true }) {
        self.port = port; self.activities = activities; self.allowsPlayback = allowsPlayback
        self.waitSeconds = waitSeconds.isFinite ? max(0, min(5, waitSeconds)) : 5
    }
    public func speak(_ text: String, language: String = "ko-KR") {
        revision = UUID(); active?.cancel(); port.stop(); pending = nil; failure = nil
        do { pending = Request(id: revision, plan: try PhotoSpeechPlan(text, language: language)); phase = .waiting }
        catch { failure = .invalidText; phase = .failed }
        if pending != nil, worker == nil {
            worker = Task { [self] in
                while let request = pending {
                    pending = nil
                    let operation = Task { await run(request) }
                    active = operation
                    await operation.value
                    active = nil
                }
                worker = nil
                if phase == .stopping { phase = .idle; onChange?() }
            }
        }
        onChange?()
    }
    public func stop() {
        revision = UUID(); pending = nil; active?.cancel(); port.stop(); failure = nil
        phase = worker == nil ? .idle : .stopping; onChange?()
    }
    public func close() async { stop(); await worker?.value }
    private func current(_ id: UUID) throws {
        try Task.checkCancellation()
        guard id == revision else { throw CancellationError() }
    }
    private func run(_ request: Request) async {
        var lease: ActivityLease?
        defer { if let lease { activities.release(lease) } }
        sharingSpeaker = false
        do {
            let deadline = ProcessInfo.processInfo.systemUptime + waitSeconds
            while lease == nil {
                try current(request.id)
                guard allowsPlayback() else { throw PhotoSpeechFailure.busy }
                lease = try? activities.acquire(.camera, resources: [.speaker])
                if lease == nil, allowsSharedSpeaker { sharingSpeaker = true; break }
                if lease == nil {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw PhotoSpeechFailure.busy }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            try current(request.id)
            try await port.play(request.plan) { [weak self] in
                guard let self, revision == request.id, phase == .waiting else { return }
                phase = .speaking; onChange?()
            }
            try current(request.id)
            phase = .finished; onChange?()
        } catch {
            guard revision == request.id, !Task.isCancelled else { return }
            failure = (error as? PhotoSpeechFailure) ?? .unavailable
            phase = .failed; onChange?()
        }
    }
}
