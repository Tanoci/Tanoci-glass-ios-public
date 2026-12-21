import AVFoundation
import PhotosUI
import SwiftUI
import TanosiCore

// 휴대폰 카메라 사진 번역 (#373). 파파고 이미지 번역처럼 찍거나 고른 사진의
// 원문 자리에 번역문을 덮어 보여준다. 글자 인식은 기기에서 하고(Vision),
// 기기 인식이 비었을 때만 Qwen 시각 모델을 쓴다. 번역은 Qwen 번역 모델로 한다.
// Qwen 호출은 다른 AI 기능처럼 브로커 임시 토큰으로 같은 워크스페이스에 직접 한다.

enum PhotoTranslationFailure: Error, Equatable { case invalidResponse }

/// 브로커 임시 토큰을 받아 두고, 만료가 가까우면 새로 받는다. 토큰은 정해진 주소에만 붙는다.
actor PhotoTranslationAccess {
    private var access: AITemporaryAccess?
    /// 여러 문단을 동시에 번역해도 브로커에는 토큰을 한 번만 요청한다(동시 요청이 몰리면 "요청이 많음"이 난다).
    private var refreshing: Task<AITemporaryAccess, Error>?

    private func current() async throws -> AITemporaryAccess {
        if let access, access.isReusable(now: EpochSeconds(Int64(Date().timeIntervalSince1970))) { return access }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await AIAccessBroker(configuration: .read()).access(installationID: Self.installationID()) }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        access = fresh
        return fresh
    }

    func authorizedRequest(timeout: TimeInterval) async throws -> URLRequest {
        let access = try await current()
        let url = access.chatCompletionsURL
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(try access.authorization(for: url, now: EpochSeconds(Int64(Date().timeIntervalSince1970))),
                         forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func installationID() -> String {
        let key = "tanosi.ai-installation.v1"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved), id.uuidString.lowercased() == saved { return saved }
        let id = UUID().uuidString.lowercased(); UserDefaults.standard.set(id, forKey: key); return id
    }
}

/// Qwen 호출 (OpenAI 호환 chat/completions).
enum PhotoTranslationClient {
    static let translationModel = "qwen-mt-plus"
    /// 정확도 모델이 끝내 실패한 문단만 빠른 번역 모델로 한 번 더 시도한다.
    static let fallbackTranslationModel = "qwen-mt-turbo"
    /// 번역 전용 모델이 모두 실패했을 때 마지막으로 쓰는 일반 모델(번역하라는 지시로 요청).
    static let generalModel = "qwen-plus"
    static let recognitionModel = "qwen-vl-ocr"

    /// 문단마다 따로 번역해 같은 순서로 돌려준다(번역 모델이 번호를 지우거나 문단을 합치는 일을 피함).
    /// 동시에 `concurrency`개까지만 보내고, 문단마다 재시도와 대체 모델을 거친다.
    /// 끝내 실패한 문단은 nil로 돌려주어 나머지 결과는 보여 준다. 모두 실패하면 마지막 오류를 던진다.
    static func translate(_ texts: [String], languages: PhotoTranslationLanguages,
                          access: PhotoTranslationAccess? = nil, concurrency: Int = 3) async throws -> [String?] {
        let access = access ?? PhotoTranslationAccess()
        let source = languages.source.providerName, target = languages.target.asSource.providerName
        let limit = max(1, concurrency)
        let outcome: ([String?], Error?) = try await withThrowingTaskGroup(of: (Int, Result<String, Error>).self) { group in
            var results = [String?](repeating: nil, count: texts.count)
            var lastError: Error?
            func collect(_ item: (Int, Result<String, Error>)) throws {
                switch item.1 {
                case .success(let text): results[item.0] = text
                case .failure(let error):
                    // 설정·권한 문제는 다시 해도 같으므로 바로 멈춘다.
                    if let failure = error as? VoiceFailure, failure == .configuration || failure == .accessDenied { throw failure }
                    if error is CancellationError { throw error }
                    lastError = error
                }
            }
            for (index, text) in texts.enumerated() {
                if index >= limit, let item = try await group.next() { try collect(item) }
                group.addTask {
                    do { return (index, .success(try await translateOne(text, source: source, target: target, access: access))) }
                    catch { return (index, .failure(error)) }
                }
            }
            for try await item in group { try collect(item) }
            return (results, lastError)
        }
        if outcome.0.allSatisfy({ $0 == nil }), let error = outcome.1 { throw error }
        return outcome.0
    }

    /// 한 문단 번역: 번역 모델(qwen-mt-plus, 재시도 5번) → 빠른 번역 모델(qwen-mt-turbo, 3번) → 일반 모델(qwen-plus, 3번).
    /// 빈 답이나 원문 그대로인 답은 실패로 보고 다음 모델로 넘긴다. 셋 다 같은 결과면 빈 문자열을 돌려주어 원문을 남긴다.
    private static func translateOne(_ text: String, source: String, target: String, access: PhotoTranslationAccess) async throws -> String {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func translationBody(_ model: String) -> [String: Any] {
            ["model": model, "messages": [["role": "user", "content": text]],
             "translation_options": ["source_lang": source, "target_lang": target]]
        }
        let instruction = "You are a professional translator. Translate the user's text"
            + (source == "auto" ? "" : " from \(source)") + " into \(target). "
            + "Output only the translation, with no explanations, quotes or notes."
        let attempts: [(name: String, body: [String: Any], tries: Int, timeout: TimeInterval)] = [
            (translationModel, translationBody(translationModel), 5, 25),
            (fallbackTranslationModel, translationBody(fallbackTranslationModel), 3, 20),
            (generalModel, ["model": generalModel, "messages": [["role": "system", "content": instruction],
                                                                ["role": "user", "content": text]]], 3, 30),
        ]
        var lastError: Error?
        for attempt in attempts {
            do {
                let output = try await chatWithRetry(attempt.body, access: access, timeout: attempt.timeout, attempts: attempt.tries)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !output.isEmpty, output != original { return output }
                log("\(attempt.name): 빈 답 또는 원문 그대로 (\(original.prefix(40)))")
            } catch let failure as VoiceFailure where failure == .configuration || failure == .accessDenied {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log("\(attempt.name) 실패: \(error) (\(original.prefix(40)))")
                lastError = error
            }
        }
        // 오류 없이 모두 원문 그대로였다면(고유명사 등) 번역할 게 없는 것이라 빈 문자열(원문 유지), 오류였다면 실패로 알린다.
        if let lastError { throw lastError }
        return ""
    }

    /// 번역 실패 원인을 Xcode 콘솔에 남긴다(디버그 빌드만). 화면에는 띄우지 않는다.
    static func log(_ message: String) {
        #if DEBUG
        print("[사진 번역] \(message)")
        #endif
    }

    /// "요청 많음"·네트워크 오류는 0.8·1.6·3.2·6.4초(약간 흩뜨림) 쉬었다가 다시 보낸다.
    private static func chatWithRetry(_ body: [String: Any], access: PhotoTranslationAccess, timeout: TimeInterval,
                                      attempts: Int) async throws -> String {
        var delay: UInt64 = 800_000_000
        for attempt in 0..<attempts {
            do { return try await chat(body, access: access, timeout: timeout) }
            catch where attempt < attempts - 1 && isRetryable(error) {
                // 여러 문단이 같은 순간에 다시 몰리지 않게 대기 시간을 조금씩 흩뜨린다.
                // 다음 시도에서 authorizedRequest가 만료 직전 토큰을 새로 받는다.
                try await Task.sleep(nanoseconds: delay + UInt64.random(in: 0...400_000_000))
                delay = min(delay * 2, 6_400_000_000)
            }
        }
        throw VoiceFailure.rateLimited
    }

    /// 같은 요청을 다시 보낼 만한 오류: 요청 많음, 네트워크, 토큰 만료·검증 실패(다음 시도에서 새로 받음).
    private static func isRetryable(_ error: Error) -> Bool {
        if let failure = error as? VoiceFailure { return failure == .rateLimited || failure == .network }
        return error is ContractFailure
    }

    static func recognize(jpeg: Data) async throws -> [PhotoOCRLine] {
        let body: [String: Any] = [
            "model": recognitionModel,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]],
                    ["type": "text", "text": PhotoTranslationLayout.recognitionPrompt],
                ],
            ]],
        ]
        return PhotoTranslationLayout.ocrLines(from: try await chat(body, access: PhotoTranslationAccess(), timeout: 40))
    }

    private static func chat(_ body: [String: Any], access: PhotoTranslationAccess, timeout: TimeInterval) async throws -> String {
        var request = try await access.authorizedRequest(timeout: timeout)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false; settings.urlCredentialStorage = nil; settings.urlCache = nil
        settings.timeoutIntervalForRequest = timeout; settings.timeoutIntervalForResource = timeout + 5
        let session = URLSession(configuration: settings, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            // 취소는 취소로, 연결 끊김·시간 초과 같은 일시적 오류는 다시 시도할 네트워크 오류로 바꾼다.
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .secureConnectionFailed:
                throw VoiceFailure.network
            default: throw error
            }
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw VoiceFailure.network }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 || http.statusCode == 403 { throw VoiceFailure.accessDenied }
            if http.statusCode == 429 { throw VoiceFailure.rateLimited }
            // 400대는 그 글 자체를 모델이 받지 않은 것이라 같은 요청을 되풀이하지 않고 다른 모델로 넘긴다.
            if (400..<500).contains(http.statusCode) { throw PhotoTranslationFailure.invalidResponse }
            throw VoiceFailure.network
        }
        guard data.count <= 1_000_000,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else { throw PhotoTranslationFailure.invalidResponse }
        if let content = message["content"] as? String { return content.trimmingCharacters(in: .whitespacesAndNewlines) }
        // 시각 모델은 내용을 조각 배열로 줄 때가 있다.
        if let parts = message["content"] as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw PhotoTranslationFailure.invalidResponse
    }

    static func message(for error: Error) -> String {
        if error is PhotoProcessingError { return "사진을 읽지 못했어요. 다른 사진으로 다시 시도해 주세요." }
        switch error as? VoiceFailure {
        case .configuration: return "이 빌드에서는 AI 번역 연결 설정이 필요해요."
        case .accessDenied: return "AI 서비스 사용 권한을 확인하지 못했어요. 잠시 후 다시 시도해 주세요."
        case .rateLimited: return "번역 요청이 많아요. 잠시 후 다시 시도해 주세요."
        default: return "번역하지 못했어요. 네트워크를 확인하고 다시 시도해 주세요."
        }
    }
}

/// 번역문을 구글 TTS(Chirp, Firebase `chirpTts`)로 읽는다. 첫 문장만 먼저 짧게 만들어 빨리 시작하고 다음 조각을 미리 만들어 끊김을 줄이며,
/// 첫 조각부터 구글 TTS를 못 쓰면(로그인·네트워크) 기기 음성으로 대신 읽는다.
@MainActor final class ChirpPhotoSpeech: PhotoSpeechPort {
    private var player: AVAudioPlayer?
    private var stopRequested = false
    private var usingFallback = false
    private let fallback = PhotoResultSpeech()
    /// 다른 기능(AI 대화·통역·길 안내 등)이 스피커를 쓰는 중에 같이 읽는지. 이때는 그 기능의 오디오 설정을 바꾸지 않는다.
    var sharesSpeaker: @MainActor () -> Bool = { false }

    func play(_ plan: PhotoSpeechPlan, started: @escaping @MainActor () -> Void) async throws {
        stopRequested = false
        // 구글 TTS는 "ko", "en", "zh", "vi"처럼 앞 두 글자 언어 코드를 받는다.
        let language = String(plan.language.prefix(2))
        // 첫 조각은 첫 문장만 짧게 만들어 바로 재생하고, 재생하는 동안 다음 두 조각을 동시에 미리 만든다.
        let segments = PhotoTranslationLayout.speechSegments(plan.chunks.joined())
        guard !segments.isEmpty else { return }
        var pending: [Int: Task<Data, Error>] = [:]
        // 아직 요청하지 않은 첫 조각 번호. 이미 재생한 조각은 다시 합성하지 않는다.
        var nextToRequest = 0
        func prefetch(through last: Int) {
            while nextToRequest <= min(last, segments.count - 1) {
                let text = segments[nextToRequest]
                pending[nextToRequest] = Task { try await ChirpSpeech.synthesize(text, language: language) }
                nextToRequest += 1
            }
        }
        prefetch(through: 1)
        let audio = AVAudioSession.sharedInstance()
        let shared = sharesSpeaker()
        var activated = false, didStart = false
        defer {
            pending.values.forEach { $0.cancel() }
            player?.stop(); player = nil
            if activated { try? audio.setActive(false, options: .notifyOthersOnDeactivation) }
        }
        for index in segments.indices {
            prefetch(through: index + 2)
            let pcm: Data
            do {
                guard let task = pending[index] else { throw PhotoSpeechFailure.unavailable }
                pcm = try await task.value
                pending[index] = nil
            } catch {
                if stopRequested || error is CancellationError || Task.isCancelled { throw CancellationError() }
                guard !didStart, !shared else { throw PhotoSpeechFailure.unavailable }
                usingFallback = true
                defer { usingFallback = false }
                try await fallback.play(plan, started: started)
                return
            }
            try Task.checkCancellation()
            if stopRequested { throw CancellationError() }
            if !activated, !shared {
                try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
                try audio.setActive(true)
                activated = true
            }
            let output = try AVAudioPlayer(data: Self.wave(pcm))
            player = output
            output.prepareToPlay()
            guard output.play() else { throw PhotoSpeechFailure.unavailable }
            if !didStart { didStart = true; started() }
            let deadline = ProcessInfo.processInfo.systemUptime + 180
            while output.isPlaying {
                try Task.checkCancellation()
                if stopRequested { throw CancellationError() }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw PhotoSpeechFailure.timedOut }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    func stop() {
        stopRequested = true
        player?.stop()
        if usingFallback { fallback.stop() }
    }

    /// Chirp는 24kHz 16비트 모노 PCM을 준다. AVAudioPlayer가 읽도록 WAV 머리말을 붙인다.
    private static func wave(_ pcm: Data) -> Data {
        func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let rate: UInt32 = 24_000
        var data = Data("RIFF".utf8); data += le32(UInt32(36 + pcm.count)); data += Data("WAVEfmt ".utf8)
        data += le32(16); data += le16(1); data += le16(1); data += le32(rate); data += le32(rate * 2)
        data += le16(2); data += le16(16); data += Data("data".utf8); data += le32(UInt32(pcm.count))
        return data + pcm
    }
}

@MainActor final class PhotoTranslationModel: ObservableObject {
    enum Stage: Equatable { case camera, working, result }

    @Published private(set) var stage: Stage = .camera
    @Published private(set) var status = ""
    @Published private(set) var original: UIImage?
    @Published private(set) var translated: UIImage?
    @Published private(set) var paragraphs: [PhotoTextParagraph] = []
    @Published private(set) var translations: [Int: String] = [:]
    @Published private(set) var failure: String?
    @Published var languages: PhotoTranslationLanguages {
        didSet {
            guard languages != oldValue else { return }
            UserDefaults.standard.set(languages.source.rawValue, forKey: Self.sourceKey)
            UserDefaults.standard.set(languages.target.rawValue, forKey: Self.targetKey)
            guard stage != .camera else { return }
            if languages.source != oldValue.source, let input = lastInput {
                // 원문 언어가 바뀌면 글자 인식 설정도 바뀌므로 같은 사진으로 인식부터 다시 한다(진행 중인 인식은 취소).
                process(input.data, fromCamera: input.fromCamera)
            } else if !recognized.isEmpty {
                // 번역 언어만 바뀌면 인식 결과는 그대로 두고 번역만 다시 한다.
                retranslate()
            }
        }
    }

    private static let sourceKey = "tanosi.photoTranslation.source"
    private static let targetKey = "tanosi.photoTranslation.target"
    private let processor = LocalPhotoProcessor()
    private var work: Task<Void, Never>?
    /// 사진에서 읽은 모든 문단. 이 중 번역 언어가 아닌 문단만 `paragraphs`로 번역해 덮는다.
    private var recognized: [PhotoTextParagraph] = []
    /// `translations`를 만든 언어 조합. 같으면 다시 시도할 때 빠진 문단만 번역한다.
    private var translatedPair: PhotoTranslationLanguages?
    /// 마지막으로 처리한 사진. 인식 실패 후 다시 시도하거나 원문 언어를 바꿀 때 같은 사진으로 다시 처리한다.
    private var lastInput: (data: Data, fromCamera: Bool)?
    /// 번역문 읽기. 구글 TTS(Chirp)로 읽고, 스피커 사용 규칙은 사진 답변 읽기와 같다.
    let speech: PhotoSpeechSession

    init(activities: ActivityCoordinator) {
        let port = ChirpPhotoSpeech()
        let session = PhotoSpeechSession(port: port, activities: activities)
        // 사진 번역 읽기는 사용자가 직접 누른 동작이라, 다른 기능이 스피커를 쓰고 있어도 "사용 중" 안내 없이 같이 읽는다.
        session.allowsSharedSpeaker = true
        port.sharesSpeaker = { [weak session] in session?.sharingSpeaker ?? false }
        speech = session
        let source = UserDefaults.standard.string(forKey: Self.sourceKey).flatMap { PhotoTranslationSourceLanguage(rawValue: $0) } ?? .auto
        let target = UserDefaults.standard.string(forKey: Self.targetKey).flatMap { PhotoTranslationTargetLanguage(rawValue: $0) } ?? .korean
        languages = PhotoTranslationLanguages(source: source, target: target)
        speech.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    var canRetry: Bool { failure != nil && lastInput != nil }

    /// 다시 시도: 인식 결과가 없으면 같은 사진으로 인식부터, 있으면 빠진 문단 번역만.
    func retry() {
        if recognized.isEmpty, let input = lastInput { process(input.data, fromCamera: input.fromCamera) } else { retranslate() }
    }
    /// 번역이 끝날 때마다 하나씩 올라간다. 화면은 이 값이 바뀌면 번역문을 읽어 준다.
    @Published private(set) var completedTranslations = 0
    /// 왼쪽 위부터 읽는 순서로 이은 번역문.
    var speechText: String { PhotoTranslationLayout.speechText(paragraphs, translations: translations) }

    /// 카메라로 찍은 사진인지. 찍은 사진은 미리보기와 똑같이 화면을 꽉 채워 보여 준다.
    @Published private(set) var fromCamera = true
    /// 사진 화면(헤더 아래~화면 맨 아래)의 가로/세로 비율. 찍은 사진을 미리보기에서 보이던 범위로 자르는 데 쓴다.
    var visibleAspect: CGFloat?

    func process(_ data: Data, fromCamera: Bool = true) {
        self.fromCamera = fromCamera
        lastInput = (data, fromCamera)
        work?.cancel()
        stage = .working; status = "글자를 인식하고 있어요"; failure = nil
        // 찍은 사진을 바로 반투명 화면 아래에 보여 준다(바로 아래에서 바르게 세운 사본으로 바뀐다).
        original = UIImage(data: data); translated = nil
        paragraphs = []; recognized = []; translations = [:]; translatedPair = nil
        work = Task { [weak self] in await self?.run(data) }
    }

    func retranslate() {
        guard original != nil, !recognized.isEmpty else { return }
        work?.cancel()
        work = Task { [weak self] in await self?.translateParagraphs() }
    }

    func reset() {
        work?.cancel(); work = nil
        stage = .camera; status = ""; failure = nil
        original = nil; translated = nil; paragraphs = []; recognized = []; translations = [:]; translatedPair = nil
        lastInput = nil
    }

    func cancel() { work?.cancel(); work = nil }

    private func run(_ data: Data) async {
        do {
            var jpeg = try await processor.prepare(data)
            // 카메라 사진은 미리보기보다 양옆(또는 위아래)이 넓게 찍힌다. 미리보기에 보이던 가운데 범위로 잘라
            // 화면 밖 글자는 인식·번역하지 않고, 결과 화면도 미리보기와 똑같은 범위가 되게 한다.
            if fromCamera, let aspect = visibleAspect, let cropped = Self.crop(jpeg, toAspect: aspect) { jpeg = cropped }
            guard let image = UIImage(data: jpeg) else { throw PhotoProcessingError.unsupportedImage }
            try Task.checkCancellation()
            original = image
            let source = languages.source
            var lines = try await processor.recognizeLines(jpeg: jpeg, languages: source.recognitionLanguages,
                                                           automatic: source == .auto)
            try Task.checkCancellation()
            if lines.isEmpty {
                status = "글자를 자세히 읽고 있어요"
                do {
                    lines = try await recognizeOnServer(image)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // 서버 인식 오류를 "글자 없음"으로 바꾸지 않는다. 연결 문제로 알리고 같은 사진으로 다시 시도할 수 있게 한다.
                    finish(failure: "글자를 자세히 읽지 못했어요. 네트워크를 확인하고 다시 시도해 주세요.")
                    return
                }
                try Task.checkCancellation()
            }
            recognized = PhotoTranslationLayout.paragraphs(from: lines)
            guard !recognized.isEmpty else { finish(failure: "사진에서 글자를 찾지 못했어요."); return }
            await translateParagraphs()
        } catch is CancellationError {
        } catch {
            finish(failure: PhotoTranslationClient.message(for: error))
        }
    }

    /// 바르게 세운 JPEG을 주어진 가로/세로 비율로 가운데를 기준으로 자른다(미리보기 화면 채우기와 같은 방식).
    private static func crop(_ jpeg: Data, toAspect aspect: CGFloat) -> Data? {
        guard aspect.isFinite, aspect > 0.1, aspect < 10, let image = UIImage(data: jpeg)?.cgImage else { return nil }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        if width / height > aspect {
            let visibleWidth = height * aspect
            rect = CGRect(x: (width - visibleWidth) / 2, y: 0, width: visibleWidth, height: height)
        } else {
            let visibleHeight = width / aspect
            rect = CGRect(x: 0, y: (height - visibleHeight) / 2, width: width, height: visibleHeight)
        }
        guard rect.width >= 32, rect.height >= 32, let cropped = image.cropping(to: rect.integral) else { return nil }
        return UIImage(cgImage: cropped).jpegData(compressionQuality: 0.92)
    }

    private func translateParagraphs() async {
        stage = .working; status = "번역하고 있어요"; failure = nil
        let pair = languages
        // 같은 언어로 다시 시도하면 이미 번역된 문단은 두고 빠진 문단만 다시 보낸다.
        var result: [Int: String] = translatedPair == pair ? translations : [:]
        // 링크·숫자만 있는 곳과 이미 번역 언어로 된 곳은 원문 그대로 둔다.
        paragraphs = recognized.filter { PhotoTranslationLayout.needsTranslation($0.text, target: pair.target, source: pair.source) }
        guard !paragraphs.isEmpty else {
            translations = [:]
            finish(failure: "번역할 다른 언어 글자가 없어요. 이미 \(pair.target.title)로 된 글자만 있어요.")
            return
        }
        // 사용자가 보려는 본문(원고)을 먼저, 읽는 순서대로 번역한다. 탭·메뉴 같은 조각이 많아 요청이 몰려도 본문이 밀리지 않는다.
        let content = PhotoTranslationLayout.readingOrder(PhotoTranslationLayout.contentParagraphs(paragraphs))
        let contentIDs = Set(content.map(\.id))
        let ordered = content + PhotoTranslationLayout.readingOrder(paragraphs.filter { !contentIDs.contains($0.id) })
        let missing = ordered.filter { result[$0.id] == nil }
        let access = PhotoTranslationAccess()
        var lastError: Error?
        do {
            // 1차: 동시에 3개씩. 2차: 그래도 빠진 문단만 잠깐 쉬었다가 하나씩 천천히(요청이 몰려 거절된 경우를 살린다).
            for round in 0..<2 {
                let targets = round == 0 ? missing : ordered.filter { result[$0.id] == nil }
                guard !targets.isEmpty else { continue }
                if round == 1 { try await Task.sleep(nanoseconds: 3_000_000_000) }
                for batch in PhotoTranslationLayout.batches(targets) {
                    do {
                        let response = try await PhotoTranslationClient.translate(batch.map(\.text), languages: pair, access: access,
                                                                                  concurrency: round == 0 ? 3 : 1)
                        try Task.checkCancellation()
                        for (paragraph, text) in zip(batch, response) {
                            if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { result[paragraph.id] = text }
                        }
                    } catch let error where !(error is CancellationError) {
                        if let failure = error as? VoiceFailure, failure == .configuration || failure == .accessDenied { throw error }
                        lastError = error
                    }
                }
            }
            guard pair == languages else { return }
            translations = result
            translatedPair = pair
            let stillMissing = paragraphs.filter { result[$0.id] == nil }
            if !stillMissing.isEmpty {
                PhotoTranslationClient.log("번역되지 않은 문단 \(stillMissing.count)개: "
                    + stillMissing.prefix(5).map { String($0.text.prefix(30)) }.joined(separator: " / ")
                    + (lastError.map { " — 마지막 오류: \($0)" } ?? ""))
            }
            if result.isEmpty {
                // 하나도 번역하지 못한 경우(네트워크 끊김 등)만 알리고 다시 시도를 보여 준다.
                finish(failure: PhotoTranslationClient.message(for: lastError ?? PhotoTranslationFailure.invalidResponse))
            } else {
                // 일부만 빠졌으면 안내 없이 번역된 부분을 보여 주고 읽는다. 빠진 문단은 원문 그대로 남는다.
                finish(failure: nil)
            }
        } catch is CancellationError {
        } catch {
            guard pair == languages else { return }
            if result.isEmpty {
                translations = [:]; translatedPair = nil
                finish(failure: PhotoTranslationClient.message(for: error))
            } else {
                // 권한 오류로 남은 요청을 멈췄더라도, 앞서 번역된 문단은 보여 주고 읽는다.
                translations = result; translatedPair = pair
                finish(failure: PhotoTranslationClient.message(for: error), speak: true)
            }
        }
    }

    private func finish(failure: String?, speak: Bool = false) {
        self.failure = failure
        if let original {
            translated = PhotoTranslationRenderer.render(original, paragraphs: paragraphs, translations: translations)
        }
        stage = .result
        if failure == nil || speak, !translations.isEmpty { completedTranslations += 1 }
    }

    /// 서버 시각 모델로 다시 읽는다. 모델 좌표가 어긋나지 않게 긴 변 1,568px, 28의 배수 크기로 줄여 보낸다.
    private func recognizeOnServer(_ image: UIImage) async throws -> [RecognizedPhotoLine] {
        guard let cgImage = image.cgImage else { return [] }
        let width = Double(cgImage.width), height = Double(cgImage.height)
        let scale = min(1, 1_568 / max(width, height))
        let sendWidth = max(28, (width * scale / 28).rounded(.down) * 28)
        let sendHeight = max(28, (height * scale / 28).rounded(.down) * 28)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: sendWidth, height: sendHeight), format: format)
        var jpeg = renderer.jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: sendWidth, height: sendHeight))
        }
        if jpeg.count > 1_400_000 {
            jpeg = renderer.jpegData(withCompressionQuality: 0.55) { _ in
                image.draw(in: CGRect(x: 0, y: 0, width: sendWidth, height: sendHeight))
            }
        }
        return try await PhotoTranslationClient.recognize(jpeg: jpeg).compactMap { line in
            PhotoTextBox.fromCorners(line.corners, sourceWidth: sendWidth, sourceHeight: sendHeight,
                                     imageWidth: width, imageHeight: height)
                .map { RecognizedPhotoLine(text: line.text, box: $0) }
        }
    }
}

/// 원본 해상도로 번역문을 입힌 사진을 만든다. 화면 표시와 공유·저장에 같은 이미지를 쓴다.
/// 겹침을 막으려고 모든 원문 줄을 먼저 지우고, 그다음 글자를 각자 상자 안에서만 그린다.
@MainActor enum PhotoTranslationRenderer {
    /// 원문 한 줄의 좌표계. 원점은 줄 왼쪽 위, x는 줄 방향, y는 줄의 위→아래 방향(둘 다 픽셀).
    /// 비스듬히 찍은 줄도 이 좌표계에서는 반듯한 사각형(0...width, 0...height)이다.
    private struct LineFrame {
        let origin: CGPoint
        let axisX: CGVector
        let axisY: CGVector
        let width: CGFloat
        let height: CGFloat

        init(_ quad: PhotoTextQuad) {
            func vector(_ from: PhotoTextPoint, _ to: PhotoTextPoint) -> CGVector { CGVector(dx: to.x - from.x, dy: to.y - from.y) }
            func unit(_ a: CGVector, _ b: CGVector, fallback: CGVector) -> CGVector {
                let sum = CGVector(dx: a.dx + b.dx, dy: a.dy + b.dy)
                let length = (sum.dx * sum.dx + sum.dy * sum.dy).squareRoot()
                return length > 0.001 ? CGVector(dx: sum.dx / length, dy: sum.dy / length) : fallback
            }
            origin = CGPoint(x: quad.topLeft.x, y: quad.topLeft.y)
            axisX = unit(vector(quad.topLeft, quad.topRight), vector(quad.bottomLeft, quad.bottomRight), fallback: CGVector(dx: 1, dy: 0))
            axisY = unit(vector(quad.topLeft, quad.bottomLeft), vector(quad.topRight, quad.bottomRight), fallback: CGVector(dx: 0, dy: 1))
            width = max(1, CGFloat(quad.width)); height = max(1, CGFloat(quad.height))
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + axisX.dx * x + axisY.dx * y, y: origin.y + axisX.dy * x + axisY.dy * y)
        }
        var transform: CGAffineTransform {
            CGAffineTransform(a: axisX.dx, b: axisX.dy, c: axisY.dx, d: axisY.dy, tx: origin.x, ty: origin.y)
        }
    }

    private struct Slot {
        let text: String
        let background: UIColor
        let lineHeight: CGFloat
        /// 원문 줄마다의 좌표계. 번역 줄을 같은 자리·같은 기울기·같은 간격으로 놓는다.
        let frames: [LineFrame]
        /// 번역문을 줄로 나눌 너비(가장 긴 원문 줄).
        let wrapWidth: CGFloat
        /// 원문 글자색과 굵기. 빨간 제목은 빨간 글자로, 굵은 글자는 굵게 다시 쓴다.
        let textColor: UIColor
        let bold: Bool
    }

    static func render(_ image: UIImage, paragraphs: [PhotoTextParagraph], translations: [Int: String]) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let bounds = CGRect(origin: .zero, size: size)
        let slots: [Slot] = paragraphs.compactMap { paragraph in
            guard let text = translations[paragraph.id] else { return nil }
            let frames = paragraph.lineQuads.map(LineFrame.init)
            guard !frames.isEmpty else { return nil }
            let lineHeight = frames.map(\.height).reduce(0, +) / CGFloat(frames.count)
            let box = CGRect(x: paragraph.box.x, y: paragraph.box.y, width: paragraph.box.width, height: paragraph.box.height)
            let area = box.insetBy(dx: -max(2, lineHeight * 0.12), dy: -max(2, lineHeight * 0.18)).intersection(bounds)
            guard !area.isNull, area.width > 2, area.height > 2 else { return nil }
            let lines = paragraph.lineBoxes.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            let background = borderColor(of: cgImage, around: area, bounds: bounds)
            let ink = inkStyle(of: cgImage, lines: lines, background: background)
            var wrapWidth = frames.map(\.width).max() ?? 1
            if frames.count == 1 {
                // 한 줄 제목("요약" → "Summary")처럼 번역문이 원문보다 길면, 잘리지 않게 오른쪽으로 원문 너비의 2.5배까지(사진 안에서) 넓힌다.
                let needed = (text as NSString).size(withAttributes: [.font: font(max(6, lineHeight * 0.8), bold: false)]).width
                let available = max(wrapWidth, size.width - paragraph.box.x - lineHeight * 0.3)
                wrapWidth = max(wrapWidth, min(needed, wrapWidth * 2.5, available))
            }
            return Slot(text: text, background: background, lineHeight: lineHeight, frames: frames,
                        wrapWidth: wrapWidth, textColor: ink.color,
                        // 여러 줄 본문은 굵기를 섞지 않는다(굵게 판단이 줄마다 달라 들쭉날쭉해지는 것 방지). 한 줄 제목만 굵게.
                        bold: ink.bold && paragraph.lineCount == 1)
        }
        // 번역할 문단이 없으면 원본 그대로(번역 못 한 문단은 원문을 남긴다).
        guard !slots.isEmpty else { return image }
        // 1) 원문 글자 지우기(픽셀 단위). 실패하면 원본 위에 그대로 쓴다.
        let erased = eraseText(slots, in: cgImage) ?? cgImage
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIImage(cgImage: erased).draw(in: bounds)
            // 2) 글자 크기 맞추기: 원문 글자 높이가 비슷한 문단끼리는 같은 크기로 써서 본문 크기가 들쭉날쭉하지 않게 한다.
            var sizes = slots.map(fittedSize)
            var clusters: [[Int]] = []
            for index in slots.indices.sorted(by: { slots[$0].lineHeight < slots[$1].lineHeight }) {
                if let first = clusters.last?.first, slots[index].lineHeight <= slots[first].lineHeight * 1.2 {
                    clusters[clusters.count - 1].append(index)
                } else {
                    clusters.append([index])
                }
            }
            for cluster in clusters {
                let sorted = cluster.map { sizes[$0] }.sorted()
                let shared = sorted[sorted.count / 2]
                for index in cluster { sizes[index] = min(sizes[index], shared) }
            }
            // 3) 번역 글자 쓰기(원문 줄과 같은 기울기)
            for (index, slot) in slots.enumerated() { draw(slot, size: sizes[index], in: context.cgContext) }
        }
    }

    /// 원문 줄 높이에서 시작해 원문 줄 수 안에 다 들어가는 가장 큰 글자 크기(최소 45%까지).
    private static func fittedSize(_ slot: Slot) -> CGFloat {
        // 실제 줄 높이(꼭짓점 기준)는 글자 위아래 끝까지라, 그 0.8배가 원문과 비슷하면서 깔끔한 크기다.
        let start = max(6, slot.lineHeight * 0.8)
        // 영어처럼 번역문이 원문보다 길어지는 언어도 줄 안에 다 담기도록 45%까지 줄인다.
        let minimum = max(5, start * 0.45)
        var size = start
        while size > minimum {
            let font = Self.font(size, bold: slot.bold)
            let fits = PhotoTranslationLayout.wrap(slot.text, width: Double(slot.wrapWidth), maxLines: slot.frames.count) {
                Double(($0 as NSString).size(withAttributes: [.font: font]).width)
            } != nil
            if fits { return size }
            size = max(minimum, size * 0.94)
        }
        return minimum
    }

    /// 원문 줄마다 그 줄의 좌표계로 옮겨 번역 줄을 쓴다. 정해진 크기로도 넘치면 마지막 줄을 말줄임한다.
    private static func draw(_ slot: Slot, size: CGFloat, in context: CGContext) {
        let font = Self.font(size, bold: slot.bold)
        let measure: (String) -> CGFloat = { ($0 as NSString).size(withAttributes: [.font: font]).width }
        let placed = PhotoTranslationLayout.wrap(slot.text, width: Double(slot.wrapWidth), maxLines: slot.frames.count) {
            Double(measure($0))
        } ?? truncated(slot.text, width: slot.wrapWidth, count: slot.frames.count, measure: measure)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: slot.textColor]
        for (index, text) in placed.enumerated() where index < slot.frames.count {
            let frame = slot.frames[index]
            context.saveGState()
            context.concatenate(frame.transform)
            let pad = frame.height * 0.2
            context.clip(to: CGRect(x: -pad, y: -pad, width: max(frame.width, slot.wrapWidth) + pad * 2, height: frame.height + pad * 2))
            (text as NSString).draw(at: CGPoint(x: 0, y: frame.height / 2 - font.lineHeight / 2), withAttributes: attributes)
            context.restoreGState()
        }
    }

    /// 원문 글자를 픽셀 단위로 지운다. 줄 방향으로 한 칸씩, 줄 바로 위와 바로 아래의 실제 픽셀 색을 위→아래로 이어 칠한다.
    /// 그래서 화면 무늬·밝기 변화가 끊기지 않고, 비스듬한 줄도 기울기를 따라 지운다. 한쪽 띠에 옆 줄 글자가 섞이면 다른 쪽을 쓴다.
    private static func eraseText(_ slots: [Slot], in image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = base.bindMemory(to: UInt8.self, capacity: width * height * 4)

        func sample(_ point: CGPoint) -> SIMD3<Float>? {
            let cx = Int(point.x), cy = Int(point.y)
            var sum = SIMD3<Float>(repeating: 0), count: Float = 0
            for y in (cy - 1)...(cy + 1) where y >= 0 && y < height {
                for x in (cx - 1)...(cx + 1) where x >= 0 && x < width {
                    let offset = (y * width + x) * 4
                    sum += SIMD3(Float(pixels[offset]), Float(pixels[offset + 1]), Float(pixels[offset + 2]))
                    count += 1
                }
            }
            return count > 0 ? sum / count : nil
        }

        for slot in slots {
            var reference = SIMD3<Float>(255, 255, 255)
            var red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1, alpha: CGFloat = 1
            slot.background.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            reference = SIMD3(Float(red), Float(green), Float(blue)) * 255
            for (index, frame) in slot.frames.enumerated() {
                let lineHeight = frame.height
                // 위아래로 넓히는 양은 줄 간격의 절반을 넘지 않게 해 옆 줄을 건드리지 않는다.
                func gap(to other: LineFrame, above: Bool) -> CGFloat {
                    let edge = above ? other.point(0, other.height) : other.point(0, 0)
                    let mine = above ? frame.point(0, 0) : frame.point(0, frame.height)
                    let distance = (mine.x - edge.x) * frame.axisY.dx + (mine.y - edge.y) * frame.axisY.dy
                    return max(0, above ? distance : -distance)
                }
                let above = index > 0 ? gap(to: slot.frames[index - 1], above: true) : lineHeight
                let below = index + 1 < slot.frames.count ? gap(to: slot.frames[index + 1], above: false) : lineHeight
                let top = min(lineHeight * 0.22, above / 2 + 1), bottom = min(lineHeight * 0.22, below / 2 + 1)
                let padX = lineHeight * 0.15, offset = max(1.5, lineHeight * 0.08)
                let columns = Int((frame.width + padX * 2).rounded(.up)) + 1
                guard columns > 1, columns < 20_000 else { continue }

                // 줄 위·아래 띠의 색을 줄 방향으로 한 칸씩 뽑는다.
                var upper = [SIMD3<Float>](repeating: reference, count: columns)
                var lower = upper
                for column in 0..<columns {
                    let x = CGFloat(column) - padX
                    if let color = sample(frame.point(x, -top - offset)) { upper[column] = color }
                    if let color = sample(frame.point(x, frame.height + bottom + offset)) { lower[column] = color }
                }
                // 1) 띠에 옆 줄 글자 조각이 섞인 칸(문단 배경과 크게 다른 칸)은 버리고, 양옆의 깨끗한 칸 색으로 이어 메운다.
                //    이 칸들이 그대로 남으면 세로로 늘어나 바코드 같은 줄무늬가 된다.
                func clean(_ values: [SIMD3<Float>]) -> [SIMD3<Float>] {
                    let count = values.count
                    let valid = values.map { value -> Bool in
                        let difference = value - reference
                        return abs(difference.x) + abs(difference.y) + abs(difference.z) <= 120
                    }
                    guard valid.contains(true) else { return [SIMD3<Float>](repeating: reference, count: count) }
                    var left = [Int?](repeating: nil, count: count), right = [Int?](repeating: nil, count: count)
                    var last: Int?
                    for index in 0..<count { if valid[index] { last = index }; left[index] = last }
                    last = nil
                    for index in stride(from: count - 1, through: 0, by: -1) { if valid[index] { last = index }; right[index] = last }
                    var cleaned = values
                    for index in 0..<count where !valid[index] {
                        switch (left[index], right[index]) {
                        case let (low?, high?):
                            let t = Float(index - low) / Float(max(1, high - low))
                            cleaned[index] = values[low] * (1 - t) + values[high] * t
                        case let (low?, nil): cleaned[index] = values[low]
                        case let (nil, high?): cleaned[index] = values[high]
                        default: cleaned[index] = reference
                        }
                    }
                    return cleaned
                }
                // 2) 줄 방향으로 넓게(줄 높이 정도) 평균 내 남은 잔무늬를 없앤다. 화면의 큰 무늬·밝기 변화는 남는다.
                func smooth(_ values: [SIMD3<Float>]) -> [SIMD3<Float>] {
                    let radius = max(2, Int(lineHeight * 0.6))
                    var prefix = [SIMD3<Float>](repeating: .zero, count: values.count + 1)
                    for index in values.indices { prefix[index + 1] = prefix[index] + values[index] }
                    return values.indices.map { index in
                        let low = max(0, index - radius), high = min(values.count, index + radius + 1)
                        return (prefix[high] - prefix[low]) / Float(high - low)
                    }
                }
                upper = smooth(clean(upper)); lower = smooth(clean(lower))
                // 위·아래 색이 크게 다르면 한쪽에 글자가 섞인 것이다. 문단 배경에 가까운 쪽을 양쪽에 쓴다.
                for column in 0..<columns {
                    let difference = upper[column] - lower[column]
                    guard abs(difference.x) + abs(difference.y) + abs(difference.z) > 110 else { continue }
                    let upperDistance = upper[column] - reference, lowerDistance = lower[column] - reference
                    let upperFar = abs(upperDistance.x) + abs(upperDistance.y) + abs(upperDistance.z)
                    let lowerFar = abs(lowerDistance.x) + abs(lowerDistance.y) + abs(lowerDistance.z)
                    if upperFar < lowerFar { lower[column] = upper[column] } else { upper[column] = lower[column] }
                }

                // 지울 영역(기울어진 사각형)을 감싸는 화면 상자 안의 픽셀마다 줄 좌표로 바꿔 칠한다.
                let corners = [frame.point(-padX, -top), frame.point(frame.width + padX, -top),
                               frame.point(-padX, frame.height + bottom), frame.point(frame.width + padX, frame.height + bottom)]
                let minX = max(0, Int(corners.map(\.x).min()!.rounded(.down)))
                let maxX = min(width - 1, Int(corners.map(\.x).max()!.rounded(.up)))
                let minY = max(0, Int(corners.map(\.y).min()!.rounded(.down)))
                let maxY = min(height - 1, Int(corners.map(\.y).max()!.rounded(.up)))
                guard minX <= maxX, minY <= maxY else { continue }
                // 줄 좌표 = 역행렬 × (픽셀 - 원점)
                let a = frame.axisX.dx, b = frame.axisY.dx, c = frame.axisX.dy, d = frame.axisY.dy
                let determinant = a * d - b * c
                guard abs(determinant) > 0.0001 else { continue }
                let span = frame.height + top + bottom
                for py in minY...maxY {
                    for px in minX...maxX {
                        let dx = CGFloat(px) + 0.5 - frame.origin.x, dy = CGFloat(py) + 0.5 - frame.origin.y
                        let localX = (d * dx - b * dy) / determinant
                        let localY = (-c * dx + a * dy) / determinant
                        guard localX >= -padX, localX <= frame.width + padX, localY >= -top, localY <= frame.height + bottom else { continue }
                        let column = min(columns - 1, max(0, Int(localX + padX)))
                        let t = Float((localY + top) / span)
                        let color = upper[column] * (1 - t) + lower[column] * t
                        let offset = (py * width + px) * 4
                        pixels[offset] = UInt8(max(0, min(255, color.x)))
                        pixels[offset + 1] = UInt8(max(0, min(255, color.y)))
                        pixels[offset + 2] = UInt8(max(0, min(255, color.z)))
                        pixels[offset + 3] = 255
                    }
                }
            }
        }
        return context.makeImage()
    }

    private static func font(_ size: CGFloat, bold: Bool) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: bold ? .bold : .medium)
    }

    /// 원문 줄(최대 3줄)을 작게 줄여 배경과 확실히 다른 픽셀만 모아 글자색을 얻고,
    /// 그 픽셀이 차지하는 비율로 굵기를 짐작한다. 배경과 대비가 약하면 흑/백으로 정한다.
    private static func inkStyle(of image: CGImage, lines: [CGRect], background: UIColor) -> (color: UIColor, bold: Bool) {
        var bgRed: CGFloat = 1, bgGreen: CGFloat = 1, bgBlue: CGFloat = 1, bgAlpha: CGFloat = 1
        background.getRed(&bgRed, green: &bgGreen, blue: &bgBlue, alpha: &bgAlpha)
        var inks: [(red: CGFloat, green: CGFloat, blue: CGFloat, contrast: CGFloat)] = []
        var total = 0
        for line in lines.prefix(3) {
            guard let cropped = image.cropping(to: line.integral) else { continue }
            let height = 24, width = max(8, min(240, Int(CGFloat(height) * line.width / max(1, line.height))))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.interpolationQuality = .low
                context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { continue }
            for offset in stride(from: 0, to: pixels.count, by: 4) {
                let red = CGFloat(pixels[offset]) / 255, green = CGFloat(pixels[offset + 1]) / 255
                let blue = CGFloat(pixels[offset + 2]) / 255
                total += 1
                let contrast = abs(red - bgRed) + abs(green - bgGreen) + abs(blue - bgBlue)
                if contrast > 0.45 { inks.append((red, green, blue, contrast)) }
            }
        }
        let dark = UIColor(white: 0.08, alpha: 1)
        let lightBackground = luminance(background) > 0.5
        let fallback: UIColor = lightBackground ? dark : .white
        guard total > 0, inks.count >= max(8, total / 50) else { return (fallback, false) }
        // 글자 가장자리의 흐린 픽셀(화면 무늬 포함)을 빼고, 배경과 가장 다른 진한 픽셀 40%만 평균 낸다.
        let strongest = inks.sorted { $0.contrast > $1.contrast }.prefix(max(1, inks.count * 2 / 5))
        let count = CGFloat(strongest.count)
        let ink = UIColor(red: strongest.map { $0.red }.reduce(0, +) / count, green: strongest.map { $0.green }.reduce(0, +) / count,
                          blue: strongest.map { $0.blue }.reduce(0, +) / count, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, inkAlpha: CGFloat = 0
        ink.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &inkAlpha)
        let color: UIColor
        if lightBackground {
            // 밝은 바탕: 빨강·파랑 제목처럼 색이 뚜렷하고 충분히 진한 글자만 그 색을 쓰고, 나머지는 모두 검정으로 쓴다(흰 글자 방지).
            color = saturation > 0.45 && luminance(ink) < 0.6 && luminance(background) - luminance(ink) > 0.3 ? ink : dark
        } else {
            // 어두운 바탕: 흰 글자.
            color = .white
        }
        return (color, Double(inks.count) / Double(total) > 0.3)
    }

    private static func truncated(_ text: String, width: CGFloat, count: Int, measure: (String) -> CGFloat) -> [String] {
        var lines = PhotoTranslationLayout.wrap(text, width: Double(width), maxLines: .max) { Double(measure($0)) } ?? [text]
        guard lines.count > count else { return lines }
        lines = Array(lines.prefix(count))
        var last = lines[count - 1]
        while !last.isEmpty, measure(last + "…") > width { last.removeLast() }
        lines[count - 1] = last + "…"
        return lines
    }

    /// 상자 바로 바깥 위·아래·왼쪽·오른쪽 띠의 색을 뽑아, 서로 가장 비슷한 색들의 평균을 배경으로 쓴다.
    private static func borderColor(of image: CGImage, around area: CGRect, bounds: CGRect) -> UIColor {
        let band = max(2, min(area.height, area.width) * 0.12)
        let strips = [
            CGRect(x: area.minX, y: area.minY - band, width: area.width, height: band),
            CGRect(x: area.minX, y: area.maxY, width: area.width, height: band),
            CGRect(x: area.minX - band, y: area.minY, width: band, height: area.height),
            CGRect(x: area.maxX, y: area.minY, width: band, height: area.height),
        ]
        var colors = strips.compactMap { strip -> (CGFloat, CGFloat, CGFloat)? in
            let clipped = strip.intersection(bounds)
            guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
            return averageColor(of: image, in: clipped)
        }
        if colors.isEmpty, let inside = averageColor(of: image, in: area) { colors = [inside] }
        guard !colors.isEmpty else { return .white }
        // 다른 문단·그림에 걸친 띠가 섞이지 않게, 나머지와 가장 동떨어진 띠 하나는 뺀다.
        if colors.count >= 3 {
            func distance(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
                abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
            }
            let scores = colors.map { color in colors.reduce(0) { $0 + distance(color, $1) } }
            if let worst = scores.indices.max(by: { scores[$0] < scores[$1] }) { colors.remove(at: worst) }
        }
        let count = CGFloat(colors.count)
        return UIColor(red: colors.map { $0.0 }.reduce(0, +) / count, green: colors.map { $0.1 }.reduce(0, +) / count,
                       blue: colors.map { $0.2 }.reduce(0, +) / count, alpha: 1)
    }

    private static func averageColor(of image: CGImage, in rect: CGRect) -> (CGFloat, CGFloat, CGFloat)? {
        guard let cropped = image.cropping(to: rect.integral) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn: Bool = pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[1]) / 255, CGFloat(pixel[2]) / 255)
    }

    private static func luminance(_ color: UIColor) -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return 0.299 * red + 0.587 * green + 0.114 * blue
    }
}

/// 전체 화면 사진 번역. 휴대폰 카메라 모델을 카메라 탭과 같이 쓰며, 열려 있는 동안만 카메라를 잡는다.
@MainActor struct PhotoTranslationView: View {
    @ObservedObject var camera: PhoneCameraModel
    @StateObject private var model: PhotoTranslationModel

    /// 번역문 읽기는 앱 공용 활동 조정자로 스피커를 잡아, 통역·AI 대화와 충돌하지 않게 한다.
    init(camera: PhoneCameraModel, workspace: FeatureWorkspace) {
        self.camera = camera
        _model = StateObject(wrappedValue: PhotoTranslationModel(activities: workspace.activities))
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var pickerItem: PhotosPickerItem?
    @State private var showingOriginal = false
    @State private var showShare = false
    /// 앨범 사진 불러오기. 새로 고르거나 화면을 닫으면 이전 불러오기를 취소한다.
    @State private var pickTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            // 파파고처럼 카메라·사진이 헤더 아래부터 화면 맨 아래까지 보이고, 버튼은 그 위에 얹는다.
            ZStack(alignment: .bottom) {
                ZStack {
                    Color.black
                    content
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(GeometryReader { geometry in
                    // 미리보기가 보이는 화면 비율을 기억해 두었다가, 찍은 사진을 같은 범위로 자른다.
                    Color.clear
                        .onAppear { updateVisibleAspect(geometry.size) }
                        .onChange(of: geometry.size) { _, size in updateVisibleAspect(size) }
                })
                .clipped()
                .ignoresSafeArea(edges: .bottom)
                bottomBar
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear { openCameraIfNeeded() }
        .onChange(of: camera.phase) { _, _ in openCameraIfNeeded() }
        .onChange(of: model.stage) { _, stage in
            showingOriginal = false
            if stage != .result { model.speech.stop() }
            openCameraIfNeeded()
        }
        .onChange(of: model.completedTranslations) { _, _ in speakResult() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { camera.stop() } else if phase == .active { openCameraIfNeeded() }
        }
        .onChange(of: pickerItem) { _, item in loadPicked(item) }
        .onDisappear { pickTask?.cancel(); pickTask = nil; camera.stop(); model.cancel(); model.speech.stop() }
        .sheet(isPresented: $showShare) {
            if let image = model.translated ?? model.original { PhotoTranslationShareSheet(image: image) }
        }
    }

    // MARK: 위 막대

    /// 뒤로가기는 왼쪽에 고정하고, 원문 언어·바꾸기·번역 언어 묶음은 화면 정가운데에 둔다.
    private var topBar: some View {
        ZStack {
            HStack(spacing: 22) {
                Menu {
                    Picker("원문 언어", selection: Binding(
                        get: { model.languages.source },
                        set: { model.languages = model.languages.with(source: $0) }
                    )) {
                        ForEach(PhotoTranslationSourceLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    languageLabel(model.languages.source.title, alignment: .trailing)
                }
                .accessibilityLabel("원문 언어 \(model.languages.source.title)")
                Button {
                    model.languages = model.languages.swapped()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("언어 바꾸기")
                Menu {
                    Picker("번역 언어", selection: Binding(
                        get: { model.languages.target },
                        set: { model.languages = model.languages.with(target: $0) }
                    )) {
                        ForEach(PhotoTranslationTargetLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    languageLabel(model.languages.target.title, alignment: .leading)
                }
                .accessibilityLabel("번역 언어 \(model.languages.target.title)")
            }
            // 왼쪽은 뒤로가기 버튼 폭보다 넉넉히 비워, 가운데 묶음을 버튼과 떨어뜨려 조금 오른쪽에 둔다.
            .padding(.leading, 62)
            .padding(.trailing, 42)
            HStack {
                Button {
                    pickTask?.cancel(); pickTask = nil
                    camera.stop(); model.cancel(); model.speech.stop(); dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("사진 번역 닫기")
                Spacer(minLength: 0)
            }
            .padding(.leading, 8)
        }
        .frame(height: 56)
        .foregroundStyle(.white)
        .background(Color.black)
    }

    private func languageLabel(_ title: String, alignment: Alignment) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: alignment)
        .contentShape(Rectangle())
    }

    // MARK: 가운데

    private func progressOverlay(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white).controlSize(.large)
            Text(text).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: text)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .camera:
            if camera.phase == .preview || camera.phase == .capturing {
                PhoneCameraPreview(camera: camera, fills: true, frozen: camera.phase == .capturing)
                    .accessibilityLabel("휴대폰 후면 카메라 미리보기")
                if camera.phase == .capturing {
                    // 셔터를 누른 순간부터 번역이 끝날 때까지 같은 반투명 화면을 이어서 보여 준다.
                    Color.black.opacity(0.45)
                    progressOverlay("글자를 인식하고 있어요")
                }
            } else {
                VStack(spacing: 14) {
                    if camera.phase == .failed {
                        Text(camera.message).font(.system(size: 15)).multilineTextAlignment(.center)
                        Button("다시 시도") { camera.open { [weak model] data in model?.process(data) } }
                            .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .foregroundStyle(.white)
                .padding(24)
            }
        case .working:
            if let original = model.original {
                photo(original)
                    .overlay(Color.black.opacity(0.45))
                    .accessibilityHidden(true)
            }
            progressOverlay(model.status)
        case .result:
            if let image = showingOriginal ? model.original : (model.translated ?? model.original) {
                // 갤러리처럼 두 손가락으로 확대·축소, 두 번 탭으로 확대/원래대로. 원문 보기로 바꿔도 확대 위치는 유지된다.
                PhotoTranslationZoomView(image: image, fills: model.fromCamera)
                    .accessibilityLabel(showingOriginal ? "원문 사진" : "번역문을 입힌 사진")
            }
            if let failure = model.failure {
                VStack {
                    HStack(spacing: 10) {
                        Text(failure).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        if model.canRetry {
                            Button("다시 시도") { model.retry() }
                                .font(.system(size: 14, weight: .semibold))
                                .buttonStyle(.bordered).tint(.white)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                    .padding(.top, 14).padding(.horizontal, 16)
                    Spacer()
                }
            }
        }
    }

    /// 찍은 사진은 카메라 미리보기처럼 화면을 꽉 채우고(같은 부분이 보임), 앨범 사진은 전체가 보이게 둔다.
    @ViewBuilder private func photo(_ image: UIImage) -> some View {
        if model.fromCamera {
            Color.clear
                .overlay(Image(uiImage: image).resizable().scaledToFill())
                .clipped()
        } else {
            Image(uiImage: image).resizable().scaledToFit()
        }
    }

    // MARK: 아래 막대

    @ViewBuilder private var bottomBar: some View {
        Group {
            if model.stage == .result {
                HStack(spacing: 0) {
                    actionButton("공유/저장", symbol: "square.and.arrow.up") { showShare = true }
                    actionButton(showingOriginal ? "번역 보기" : "원문 보기",
                                 symbol: showingOriginal ? "character.bubble" : "eye") { showingOriginal.toggle() }
                    actionButton(isSpeaking ? "읽기 중지" : "읽어 주기",
                                 symbol: isSpeaking ? "speaker.slash" : "speaker.wave.2") {
                        if isSpeaking { model.speech.stop() } else { speakResult() }
                    }
                    .disabled(model.translations.isEmpty)
                    .opacity(model.translations.isEmpty ? 0.45 : 1)
                    actionButton("다시 찍기", symbol: "camera") { showingOriginal = false; model.reset() }
                }
            } else {
                HStack(spacing: 0) {
                    PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                        circleIcon("photo.on.rectangle")
                    }
                    .disabled(model.stage == .working)
                    .opacity(model.stage == .working ? 0.45 : 1)
                    .accessibilityLabel("앨범에서 사진 고르기")
                    .frame(maxWidth: .infinity)
                    Button {
                        if model.stage == .working { model.reset() } else { camera.capture() }
                    } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                Circle().fill(model.stage == .working ? Color.white.opacity(0.25) : Color.white)
                                    .frame(width: 70, height: 70)
                                Image(systemName: model.stage == .working ? "xmark" : "character.bubble")
                                    .font(.system(size: 26, weight: .semibold))
                                    .foregroundStyle(model.stage == .working ? Color.white : Color.black)
                            }
                            .padding(4)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 3))
                            Text(model.stage == .working ? "취소" : "전체번역")
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(model.stage == .camera && camera.phase != .preview)
                    .opacity(model.stage == .camera && camera.phase != .preview ? 0.45 : 1)
                    .accessibilityLabel(model.stage == .working ? "번역 취소" : "촬영하고 전체 번역")
                    .frame(maxWidth: .infinity)
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1).accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.top, 56)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        // 아래로 갈수록 진해지는 연한 검정 그라데이션. 버튼이 밝은 사진 위에서도 보이게 한다.
        .background(
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.35), .black.opacity(0.6)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        )
    }

    private func circleIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 21, weight: .medium))
            .frame(width: 56, height: 56)
            .background(Color.black.opacity(0.45), in: Circle())
    }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                circleIcon(symbol)
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: 흐름

    private var isSpeaking: Bool {
        model.speech.phase == .waiting || model.speech.phase == .speaking
    }

    /// 본문 번역문을 왼쪽 위부터 읽는다. 번역 언어의 음성으로 읽는다.
    private func speakResult() {
        let text = model.speechText
        guard model.stage == .result, !text.isEmpty else { return }
        model.speech.speak(text, language: model.languages.target.asSource.speechLocale)
    }

    private func updateVisibleAspect(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        model.visibleAspect = size.width / size.height
    }

    private func openCameraIfNeeded() {
        // 실패 상태에서 자동으로 다시 열면 권한 거부 때 반복되므로 idle일 때만 연다.
        guard model.stage == .camera, scenePhase == .active, camera.phase == .idle else { return }
        camera.open { [weak model] data in model?.process(data) }
    }

    private func loadPicked(_ item: PhotosPickerItem?) {
        guard let item else { return }
        pickerItem = nil
        camera.stop()
        pickTask?.cancel()
        pickTask = Task { @MainActor in
            let picked = try? await item.loadTransferable(type: PickedPhoto.self)
            // 그사이 다른 사진을 골랐거나 화면을 닫았으면(취소됨) 아무것도 바꾸지 않는다.
            guard !Task.isCancelled else { return }
            pickTask = nil
            // 불러오지 못했으면 빈 데이터로 처리해 "사진을 읽지 못했어요" 안내를 띄운다.
            model.process(picked?.data ?? Data(), fromCamera: false)
        }
    }
}

/// 결과 사진 확대·축소. 찍은 사진은 미리보기처럼 화면을 꽉 채운 상태에서 시작하고, 앨범 사진은 전체가 보이게 시작한다.
/// 같은 크기 사진으로 바뀌면(원문 보기 ↔ 번역 보기) 확대 배율과 위치를 그대로 둔다.
private struct PhotoTranslationZoomView: UIViewRepresentable {
    let image: UIImage
    let fills: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PhotoTranslationZoomScrollView {
        let view = PhotoTranslationZoomScrollView()
        view.delegate = context.coordinator
        context.coordinator.scrollView = view
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        return view
    }

    func updateUIView(_ view: PhotoTranslationZoomScrollView, context: Context) {
        view.fills = fills
        view.setImage(image)
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: PhotoTranslationZoomScrollView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? PhotoTranslationZoomScrollView)?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? PhotoTranslationZoomScrollView)?.centerImage()
            scrollView.isScrollEnabled = scrollView.zoomScale > 1.01
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            if scale <= 1.01 { scrollView.setZoomScale(1, animated: true) }
        }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let target: CGFloat = 2.5
                let point = gesture.location(in: scrollView.imageView)
                let size = CGSize(width: scrollView.bounds.width / target / scrollView.zoomScale,
                                  height: scrollView.bounds.height / target / scrollView.zoomScale)
                scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                           width: size.width, height: size.height), animated: true)
            }
        }
    }
}

private final class PhotoTranslationZoomScrollView: UIScrollView {
    let imageView = UIImageView()
    var fills = false {
        didSet { if fills != oldValue { laidOutSize = .zero; setNeedsLayout() } }
    }
    private var laidOutSize = CGSize.zero
    private var imageSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        bouncesZoom = true
        minimumZoomScale = 1
        maximumZoomScale = 5
        isScrollEnabled = false
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        guard image.size != imageSize else { return }
        imageSize = image.size
        zoomScale = 1
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard imageSize.width > 0, bounds.width > 0, bounds.height > 0, bounds.size != laidOutSize else {
            centerImage()
            return
        }
        laidOutSize = bounds.size
        zoomScale = 1
        let widthRatio = bounds.width / imageSize.width, heightRatio = bounds.height / imageSize.height
        let ratio = fills ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio)
        imageView.frame = CGRect(x: 0, y: 0, width: imageSize.width * ratio, height: imageSize.height * ratio)
        contentSize = imageView.frame.size
        centerImage()
    }

    /// 사진이 화면보다 작은 쪽은 가운데 두고, 확대 전에는 가운데 부분을 보여 준다(미리보기와 같은 부분).
    func centerImage() {
        let horizontal = max(0, (bounds.width - imageView.frame.width) / 2)
        let vertical = max(0, (bounds.height - imageView.frame.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if zoomScale <= 1.001 {
            contentOffset = CGPoint(x: max(0, (imageView.frame.width - bounds.width) / 2) - horizontal,
                                    y: max(0, (imageView.frame.height - bounds.height) / 2) - vertical)
        }
    }
}

private struct PhotoTranslationShareSheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
