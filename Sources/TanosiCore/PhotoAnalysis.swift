import Foundation

public struct PhotoAnswer: Codable, Equatable, Sendable {
    public enum Method: String, Codable, Sendable { case recognizedText, onDeviceImage }
    public let text: String
    public let offersTodayCalendar: Bool
    public let method: Method
    public init(text: String, offersTodayCalendar: Bool = false, method: Method) {
        self.text = text; self.offersTodayCalendar = offersTodayCalendar; self.method = method
    }
}
public struct SavedPhotoAnalysis: Codable, Equatable, Sendable {
    public let question: String
    public let answer: PhotoAnswer
    public let analyzedAt: Date
    public let durationMillis: Int64
    public init(question: String, answer: PhotoAnswer, analyzedAt: Date, durationMillis: Int64) {
        self.question = question; self.answer = answer; self.analyzedAt = analyzedAt; self.durationMillis = durationMillis
    }
    public var isValid: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && question.utf16.count <= 2_000
            && !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && answer.text.utf16.count <= 32_768
            && analyzedAt.timeIntervalSince1970.isFinite && durationMillis >= 0
    }
}

/// The same deterministic branch as Android OnDevicePhotoQuestionPolicy.
/// It quotes recognized text; it never claims to have understood the image.
public enum OnDevicePhotoQuestionPolicy {
    public static func answer(question: String, recognizedText: String) -> PhotoAnswer {
        let lines = recognizedText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.prefix(24)
        let text = prefixUTF16(lines.joined(separator: "\n"), limit: 600)
        let normalized = question.filter { !$0.isWhitespace }
        if (normalized.contains("오늘") && normalized.contains("일정")) || normalized.contains("오늘스케줄") {
            let pattern = try! NSRegularExpression(pattern: "(?:[01]?[0-9]|2[0-3])\\s*(?::|시)\\s*[0-5]?[0-9]?(?:분)?")
            var seen = Set<String>()
            let times = text.components(separatedBy: .newlines).filter {
                pattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil && seen.insert($0).inserted
            }.prefix(4)
            let answer = times.isEmpty
                ? "사진에서 오늘 일정의 제목이나 시간을 확실히 읽지 못했습니다. 일정 제목과 시간이 크게 보이도록 다시 찍어 주세요. 기기 캘린더의 오늘 일정은 아래 버튼에서 확인할 수 있습니다."
                : "사진에서 읽힌 시간 관련 문구입니다.\n" + times.map { "- " + $0 }.joined(separator: "\n") + "\n\n정확한 오늘 일정은 아래 버튼에서 기기 캘린더를 확인해 주세요."
            return PhotoAnswer(text: answer, offersTodayCalendar: true, method: .recognizedText)
        }
        return PhotoAnswer(text: text.isEmpty ? "사진에서 읽을 수 있는 글자를 찾지 못했습니다. 글자가 크게 보이도록 다시 찍어 주세요." : "사진에서 읽은 텍스트입니다.\n" + text, method: .recognizedText)
    }
    private static func prefixUTF16(_ value: String, limit: Int) -> String {
        var result = "", count = 0
        for scalar in value.unicodeScalars {
            let width = scalar.value > 0xffff ? 2 : 1
            guard count + width <= limit else { break }
            result.unicodeScalars.append(scalar); count += width
        }
        return result
    }
}

/// A loaded local image model can supply this port. No network fallback is implied.
public protocol OnDevicePhotoAnalyzing: Sendable {
    func analyze(jpeg: Data, question: String, recognizedText: String) async throws -> PhotoAnswer
}

@MainActor public final class PhotoAnalysisSession {
    public enum Phase: Equatable, Sendable { case idle, analyzing, saving, stopping, finished, failed }
    public private(set) var phase: Phase = .idle
    public private(set) var photoID: UUID?
    public private(set) var result: SavedPhotoAnalysis?
    public private(set) var recognizedText = ""
    public private(set) var message: String?
    public var isBusy: Bool { [.analyzing, .saving, .stopping].contains(phase) }
    public var onChange: (@MainActor () -> Void)?
    public var onSaved: (@MainActor () -> Void)?
    public var onAnswer: (@MainActor (SavedPhotoAnalysis) -> Void)?
    private let repository: any LibraryRepository
    private let recognizer: any TextRecognizing
    private let model: (any OnDevicePhotoAnalyzing)?
    private let activities: ActivityCoordinator
    private var work: Task<Void, Never>?
    private var revision = UUID()
    public init(repository: any LibraryRepository, recognizer: any TextRecognizing, activities: ActivityCoordinator,
                model: (any OnDevicePhotoAnalyzing)? = nil) {
        self.repository = repository; self.recognizer = recognizer; self.activities = activities; self.model = model
    }
    public func start(photoID: UUID, question: String) {
        guard !isBusy, work == nil else { return }
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.utf16.count <= 2_000 else { phase = .failed; message = "질문은 2,000자 이하로 입력해 주세요."; onChange?(); return }
        let lease: ActivityLease
        do { lease = try activities.acquire(.camera, resources: [.textRecognition]) }
        catch { phase = .failed; message = "이전 글자 읽기를 마무리하고 있어요. 잠시 후 다시 시도해 주세요."; onChange?(); return }
        let ticket = UUID(); revision = ticket
        self.photoID = photoID; result = nil; recognizedText = ""; message = nil; phase = .analyzing; onChange?()
        let prompt = question.isEmpty ? "이 사진의 내용을 요약해줘" : question
        let started = ProcessInfo.processInfo.systemUptime
        work = Task { [self] in
            defer {
                activities.release(lease)
                work = nil
                if phase == .stopping { phase = .idle; onChange?() }
            }
            do {
                let jpeg = try await repository.photoData(id: photoID)
                try current(ticket)
                let recognized = try await recognizer.recognize(jpeg: jpeg)
                try current(ticket)
                guard recognized.count <= 50_000 else { throw LibraryError.limitExceeded }
                recognizedText = recognized; onChange?()
                let answer: PhotoAnswer
                if let model { answer = try await model.analyze(jpeg: jpeg, question: prompt, recognizedText: recognized) }
                else { answer = OnDevicePhotoQuestionPolicy.answer(question: prompt, recognizedText: recognized) }
                try current(ticket)
                let value = SavedPhotoAnalysis(question: prompt, answer: answer, analyzedAt: Date(),
                    durationMillis: Int64(max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000))
                guard value.isValid else { throw LibraryError.invalidRecord }
                result = value; phase = .saving; onChange?()
                do { try await repository.savePhotoAnalysis(value, recognizedText: recognized, photoID: photoID) }
                catch {
                    try current(ticket)
                    let committed = (error as? LibraryError) == .cleanupPending
                    phase = .finished
                    message = committed ? "사진 기록은 저장했지만 파일 정리를 마치지 못했습니다. 다시 열면 정리를 재시도합니다." : "분석은 완료했지만 사진 기록을 저장하지 못했습니다."
                    onChange?()
                    if committed { onSaved?() }
                    try current(ticket); onAnswer?(value); return
                }
                try current(ticket)
                phase = .finished; onChange?(); onSaved?()
                try current(ticket); onAnswer?(value)
            } catch {
                guard ticket == revision, !Task.isCancelled else { return }
                phase = .failed; message = "사진 분석에 실패했습니다. 사진이 선명한지 확인하고 다시 시도해 주세요."; onChange?()
            }
        }
    }
    public func stop() {
        revision = UUID(); result = nil; recognizedText = ""; photoID = nil; message = nil
        if let work { phase = .stopping; work.cancel() } else { phase = .idle }
        onChange?()
    }
    private func current(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == revision else { throw CancellationError() }
    }
}
