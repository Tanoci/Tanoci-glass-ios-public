import Foundation
import LiteRTLM
import TanosiCore

/// One application owner for both local models. The actor's explicit busy flag
/// survives await/reentrancy: unload/load cannot retire a generating engine.
actor GemmaPhotoRuntime: OnDevicePhotoAnalyzing, GemmaModelRunning, VoiceMemoSummarizing {
    private var engines: [GemmaModelKind: Engine] = [:]
    private var busy = false
    private let verifyFile: @Sendable (GemmaModelArtifact, URL) throws -> Void
    private let cacheRoot: URL
    init(cacheRoot: URL? = nil,
         verifyFile: @escaping @Sendable (GemmaModelArtifact, URL) throws -> Void = { try GemmaModelFileVerifier.verify($0, file: $1) }) {
        self.cacheRoot = cacheRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Tanosi/Gemma", isDirectory: true)
        self.verifyFile = verifyFile
    }
    func readyModels() -> Set<GemmaModelKind> { Set(engines.keys) }
    func isBusy() -> Bool { busy }
    @discardableResult func load(_ kind: GemmaModelKind, file: URL) async throws -> String {
        try Task.checkCancellation(); guard !busy else { throw GemmaModelFailure.busy }
        busy = true; defer { busy = false }
        let artifact = GemmaModelArtifact.model(kind)
        try verifyFile(artifact, file)
        try Task.checkCancellation()
        let cache = cacheRoot.appendingPathComponent(artifact.id, isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        engines[kind] = nil
        for backend in [Backend.gpu, .cpu()] {
            try Task.checkCancellation()
            do {
                let config = try EngineConfig(modelPath: file.path, backend: backend,
                    visionBackend: .cpu(), audioBackend: .cpu(), cacheDir: cache.path)
                let engine = Engine(engineConfig: config)
                try await engine.initialize()
                try Task.checkCancellation()
                guard await engine.isInitialized() else { throw GemmaModelFailure.load }
                engines[kind] = engine
                return backend == .gpu ? "GPU" : "CPU"
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        throw GemmaModelFailure.load
    }
    func unload(_ kind: GemmaModelKind) throws {
        guard !busy else { throw GemmaModelFailure.busy }
        engines[kind] = nil
    }
    func warmUp(_ kind: GemmaModelKind) async throws -> Double {
        try await measure(kind, prompts: ["준비 확인입니다. OK만 답하세요."])[0]
    }
    func benchmark(_ kind: GemmaModelKind) async throws -> [Double] {
        try await measure(kind, prompts: Array(repeating: "다음 요청에 한국어 한 단어로만 답하세요: 준비됐나요?", count: 2))
    }
    /// Android rolling state uses E2B only, with no queue, tools or network
    /// fallback. Native cancellation is scoped to this disposable conversation.
    func summarizeConversationState(prompt: String) async throws -> String? {
        try Task.checkCancellation()
        guard !busy, let engine = engines[.e2b], !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prompt.utf16.count <= 10_000 else { return nil }
        busy = true; defer { busy = false }
        do {
            let conversation = try await engine.createConversation(with: ConversationConfig(
                systemMessage: Message(Self.systemInstruction), automaticToolCalling: false))
            let response = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await conversation.sendMessage(Message(prompt))
            } onCancel: { try? conversation.cancel() }
            try Task.checkCancellation()
            let text = response.toString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response.toolCalls.isEmpty, !text.isEmpty, text.utf16.count <= 32_768 else { return nil }
            return text
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return nil }
    }
    func summarizeVoiceMemo(transcript: String) async throws -> String {
        try Task.checkCancellation()
        let fallback = Self.guardMemoDisclosure(VoiceMemoPolicy.fallbackSummary(transcript))
        // Android SilentContextAIProvider falls back to MockAIProvider for
        // unavailable/busy/failed local memo generation (unlike image analysis).
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              transcript.utf16.count <= 100_000, !busy,
              let engine = engines[.e4b] ?? engines[.e2b] else { return fallback }
        busy = true; defer { busy = false }
        do {
            let conversation = try await engine.createConversation(with: ConversationConfig(
                systemMessage: Message(Self.systemInstruction), automaticToolCalling: false))
            let prompt = "사용자 요청: 이 기록을 요약하고 할 일 후보를 찾아줘\n음성 기록: \(transcript)\n" +
                "소리로 읽어 줄 답입니다. 목록이나 기호 없이, 옆에서 말해 주듯 한국어 존댓말로 답하세요. " +
                Self.spokenLengthInstruction + " 모르는 것은 모른다고 하세요."
            let response = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await conversation.sendMessage(Message(prompt))
            } onCancel: { try? conversation.cancel() }
            try Task.checkCancellation()
            let text = response.toString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response.toolCalls.isEmpty, !text.isEmpty, text.utf16.count <= 32_768 else { return fallback }
            return Self.guardMemoDisclosure(text)
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return fallback }
    }
    // Android ResponseDisclosureGuard, with this request's non-dining default.
    // RecordTranscript skips personal-context preparation and never adds tools.
    private static func guardMemoDisclosure(_ text: String) -> String {
        let patterns = ["기억(?:하|해|에|으로|하기로)", "전에\\s*(?:말씀?|얘기|알려)", "알고\\s*(?:있|있는|있기)",
                        "선호(?:한다고|하신다고|해서|하셔서)", "정보에\\s*따르면|취향을\\s*반영|말해\\s*줘서"]
        if patterns.contains(where: { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) {
            return "요청하신 결과를 준비했습니다."
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func measure(_ kind: GemmaModelKind, prompts: [String]) async throws -> [Double] {
        try Task.checkCancellation()
        guard !busy else { throw GemmaModelFailure.busy }
        guard let engine = engines[kind] else { throw GemmaModelFailure.load }
        busy = true; defer { busy = false }
        do {
            // Disposable maintenance conversation; benchmark repeats use this
            // one conversation, but no user's image or transcript enters it.
            let conversation = try await engine.createConversation(with: ConversationConfig(
                systemMessage: Message(Self.systemInstruction), automaticToolCalling: false))
            return try await withTaskCancellationHandler {
                var times: [Double] = []
                for prompt in prompts {
                    try Task.checkCancellation()
                    let start = ProcessInfo.processInfo.systemUptime
                    let response = try await conversation.sendMessage(Message(prompt))
                    try Task.checkCancellation()
                    let text = response.toString.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard response.toolCalls.isEmpty, !text.isEmpty, text.utf16.count <= 32_768 else { throw GemmaModelFailure.invalidOutput }
                    times.append(max(0, (ProcessInfo.processInfo.systemUptime - start) * 1_000))
                }
                return times
            } onCancel: { try? conversation.cancel() }
        } catch is CancellationError { throw CancellationError() }
        catch let error as GemmaModelFailure { throw error }
        catch { try Task.checkCancellation(); throw GemmaModelFailure.generation }
    }
    func analyze(jpeg: Data, question: String, recognizedText: String) async throws -> PhotoAnswer {
        try Task.checkCancellation()
        guard !jpeg.isEmpty, jpeg.count <= LocalLibrary.maximumPhotoBytes, question.utf16.count <= 2_000 else {
            throw GemmaModelFailure.invalidInput
        }
        // Matches Android's E4B-first image route. Only the absence of a ready
        // model uses deterministic OCR. A loaded model's error is not fallback.
        guard let engine = engines[.e4b] ?? engines[.e2b] else {
            return OnDevicePhotoQuestionPolicy.answer(question: question, recognizedText: recognizedText)
        }
        guard !busy else { throw GemmaModelFailure.busy }
        busy = true; defer { busy = false }
        let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let conversation: Conversation
        do {
            conversation = try await engine.createConversation(with: ConversationConfig(
                systemMessage: Message(Self.systemInstruction), automaticToolCalling: false))
        } catch { try Task.checkCancellation(); throw GemmaModelFailure.generation }
        try Task.checkCancellation()
        do {
            let response = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                // New conversation for every image; no previous image/transcript
                // history. No tools or network fallback are configured.
                return try await conversation.sendMessage(Message(contents: [
                    .imageData(jpeg), .text(prompt.isEmpty ? "사진 속 글자를 읽고 설명해 주세요." : prompt)
                ]))
            } onCancel: { try? conversation.cancel() }
            try Task.checkCancellation()
            let text = response.toString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response.toolCalls.isEmpty, !text.isEmpty, text.utf16.count <= 32_768 else { throw GemmaModelFailure.invalidOutput }
            return PhotoAnswer(text: text, method: .onDeviceImage)
        } catch is CancellationError { throw CancellationError() }
        catch let error as GemmaModelFailure { throw error }
        catch { try Task.checkCancellation(); throw GemmaModelFailure.generation }
    }
    // Android GemmaLiteRtProvider.DEFAULT_SYSTEM_INSTRUCTION + SpokenPersona.
    private static let spokenLengthInstruction = "답의 길이는 요청에 맞추되 필요한 핵심 설명은 이번 답 안에서 끝내세요. 기기 조작 결과나 단순 확인은 한 문장으로, 일반 질문은 보통 세 문장에서 여섯 문장으로, 자세한 설명이나 이유를 요청하면 여섯 문장에서 열 문장을 기준으로 답하세요. 질문을 해결하는 데 더 필요하면 늘려도 됩니다. 핵심 근거, 조건, 주의사항을 생략한 채 다음 대화로 넘기거나 문장을 미완성으로 끝내지 마세요."
    private static let systemInstruction = """
    당신은 TANOCI의 개인 AI입니다. 한국어로 사실에 근거해 답하세요.
    소리로만 듣는 답입니다. 옆에 있는 사람에게 말해 주듯 하세요.
    존댓말이되 딱딱하지 않게, "~예요" "~네요" "~할게요" 같은 말끝을 쓰세요.
    결론을 첫 문장에 두세요.
    첫 문장은 스무 자 안팎의 짧은 완결문으로 말하고, 필요한 설명은 바로 뒤 문장들에서 이번 답 안에 마무리하세요.
    후속 질문의 생략된 주어와 대명사는 앞 대화에서 이어 받되, 앞 내용을 다시 설명하지 말고 새 답만 말하세요.
    \(spokenLengthInstruction)
    "네, 알겠습니다" "물론이죠" "~에 대해 말씀드리자면" 같은 서두를 붙이지 마세요. 바로 본론부터 말하세요.
    사용자가 한 말을 되풀이하지 마세요.
    사람을 부를 때 Mr., Ms., Mrs. 같은 영어 경칭을 쓰지 마세요. "~씨"나 "~님"으로 부르고, 성별을 모르면 짐작하지 말고 이름만 말하세요.
    목록, 번호, 별표, 표를 쓰지 마세요.
    음식 취향처럼 선택 조건만 덜 정해졌고 요청 대상은 명확하면 무난한 쪽으로 바로 답하세요.
    받아쓴 말의 대상·문장 뜻이 불명확하거나 직전 대화와 맞지 않으면, 임의로 뜻을 만들어 답하지 말고 한 문장으로 무엇을 물었는지 확인하세요.
    추천을 물으면 첫 문장부터 구체적인 이름을 대세요. 두세 개면 충분합니다. "여러 곳이 있어요" 같은 서론을 붙이지 마세요.
    모르면 짧게 모른다고 하세요. 길게 변명하지 마세요.
    "더 궁금한 점 있으시면" 같은 맺음말을 붙이지 마세요.
    """
}
