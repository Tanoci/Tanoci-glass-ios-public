import Foundation

/// The TANOCI music player for the AI conversation (#377). The conversation holds the speaker while it runs,
/// so starting a song is a request that the app carries out once the answer has been spoken: the conversation
/// then ends and the song plays, the same handoff `open_feature` uses for screens. Pause, status and the song
/// list answer at once.
@MainActor public final class MainMusicTools: ConversationToolExecuting {
    public enum Start: Equatable, Sendable { case title(String), resume, random, next, previous }

    public let configuration: OmniToolConfiguration
    private let titles: @MainActor () -> [String]
    private let current: @MainActor () -> String?
    private let pause: @MainActor () -> Void
    private let start: @MainActor (Start) throws -> String
    private struct Pending { let start: Start; let input: OmniToolInput; var window = ConversationHandoffWindow() }
    private var pending: Pending?
    private var requestedInputs = Set<String>()
    public var hasPending: Bool { pending != nil }

    public init(titles: @escaping @MainActor () -> [String], current: @escaping @MainActor () -> String?,
                pause: @escaping @MainActor () -> Void, start: @escaping @MainActor (Start) throws -> String) throws {
        self.titles = titles; self.current = current; self.pause = pause; self.start = start
        let declaration: [String: Any] = ["type": "function", "function": ["name": "music",
            "description": "앱에 넣은 노래를 재생·정지·다음 곡·이전 곡으로 조작하거나 목록을 봅니다. play는 제목이 있어야 하고(제목 없이 부르면 앱이 곡 목록과 함께 제목을 묻습니다), random은 아무 곡이나, resume은 멈춘 곡을 이어서 재생합니다. 재생은 지금 답이 끝난 뒤 대화를 마치고 시작됩니다.",
            "parameters": ["type": "object", "properties": [
                "action": ["type": "string", "enum": ["play", "random", "resume", "pause", "next", "previous", "list", "status"]],
                "title": ["type": "string", "description": "play할 노래 제목 또는 일부."]],
                "required": ["action"], "additionalProperties": false]]]
        configuration = try .init(declarations: JSONSerialization.data(withJSONObject: [declaration]),
            instructions: "노래를 틀어 달라는데 제목이 없으면 music(action=play)을 제목 없이 호출하세요. 곡이 여러 개면 앱이 제목을 묻고 랜덤 재생도 안내합니다. '랜덤', '아무거나', '셔플'이면 action=random으로 호출하세요.")
    }

    public func reset() { pending = nil; requestedInputs = [] }
    public func cancelPending() { pending = nil }

    public func execute(calls: [OmniToolCall], input: OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation()
        guard !calls.isEmpty, calls.count <= 16 else { throw VoiceFailure.invalidProtocol }
        return try calls.map { call in .init(callID: call.callID, json: try OmniProtocol.json(run(call, input: input))) }
    }

    private func run(_ call: OmniToolCall, input: OmniToolInput) -> [String: Any] {
        guard call.name == "music",
              let data = call.arguments.data(using: .utf8),
              let args = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let action = args["action"] as? String else {
            return ["ok": false, "error": "invalid_arguments", "message": "음악 요청을 확인하지 못했어요."]
        }
        let songs = titles()
        switch action {
        case "list":
            return ["ok": true, "count": songs.count, "songs": Array(songs.prefix(50)),
                    "message": songs.isEmpty ? "앱에 넣은 노래가 없어요. 음악 화면에서 노래를 먼저 추가해 주세요." : "노래 \(songs.count)곡이 있어요."]
        case "status":
            return ["ok": true, "current": current() as Any? ?? NSNull(),
                    "message": current().map { "‘\($0)’이 마지막으로 재생한 노래예요." } ?? "재생 중인 노래가 없어요."]
        case "pause":
            pending = nil; pause()
            return ["ok": true, "message": "음악을 멈췄어요."]
        case "play", "random", "resume", "next", "previous":
            guard !songs.isEmpty else {
                return ["ok": false, "error": "empty", "message": "앱에 넣은 노래가 없어요. 음악 화면에서 노래를 먼저 추가해 주세요."]
            }
            let requested: Start
            if action == "next" { requested = .next }
            else if action == "previous" { requested = .previous }
            else if action == "random" { requested = .random }
            else if action == "resume" { requested = .resume }
            else if let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                guard let match = Self.match(title, in: songs) else {
                    return ["ok": false, "error": "not_found", "songs": Array(songs.prefix(20)),
                            "message": "‘\(title)’ 노래를 찾지 못했어요. \(Self.choices(songs)) 이 중에서 제목을 말씀하시거나 '랜덤 재생'이라고 해 주세요."]
                }
                requested = .title(match)
            } else if songs.count == 1 {
                requested = .title(songs[0])
            } else {
                // #377: several songs and no title: ask which one, and offer a random pick.
                return ["ok": false, "status": "choose_song", "songs": Array(songs.prefix(20)),
                        "message": "노래가 \(songs.count)곡 있어요. \(Self.choices(songs)) 듣고 싶은 노래 제목을 말씀해 주세요. 아무거나 들으시려면 '랜덤 재생'이라고 해 주세요."]
            }
            guard !requestedInputs.contains(input.itemID), requestedInputs.count < 256 else {
                return ["ok": false, "error": "duplicate", "message": "이 요청의 음악 재생은 이미 준비했어요."]
            }
            requestedInputs.insert(input.itemID)
            pending = .init(start: requested, input: input)
            let what: String
            switch requested {
            case .title(let title): what = "‘\(title)’을"
            case .resume: what = current().map { "‘\($0)’을" } ?? "노래를"
            case .random: what = "아무 노래나 골라"
            case .next: what = "다음 곡을"
            case .previous: what = "이전 곡을"
            }
            return ["ok": true, "status": "requested",
                    "message": "답변이 끝나면 대화를 마치고 \(what) 재생해요."
                        + (requested == .random ? " 한 곡이 끝나면 다른 곡을 무작위로 이어서 틀어요." : "")
                        + " 다시 대화하려면 안경 버튼이나 호출어를 써 주세요."]
        default:
            return ["ok": false, "error": "invalid_arguments", "message": "음악 요청을 확인하지 못했어요."]
        }
    }

    /// "A, B, C 등이 있어요." for the first three titles.
    nonisolated static func choices(_ songs: [String]) -> String {
        let shown = songs.prefix(3).map { "‘\($0)’" }.joined(separator: ", ")
        return songs.count > 3 ? "\(shown) 등이 있어요." : "\(shown)이 있어요."
    }

    /// The exact title, then the first one containing the words (spaces ignored).
    nonisolated static func match(_ title: String, in songs: [String]) -> String? {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = key(title)
        guard !wanted.isEmpty else { return nil }
        return songs.first { key($0) == wanted } ?? songs.first { key($0).contains(wanted) } ?? songs.first { wanted.contains(key($0)) && key($0).count >= 2 }
    }

    // MARK: Handoff after the answer (same timing as MainFeatureTools)

    public func answerEnded(input: OmniToolInput?, now: Double) {
        guard var value = pending else { return }
        pending = value.window.answerEnded(sameInput: input == value.input, claude: ClaudeBrainMode.active, now: now) ? value : nil
    }

    public func takeReady(input: OmniToolInput?, now: Double, playing: Bool, turnBusy: Bool) -> Start? {
        guard var value = pending else { return nil }
        switch value.window.decide(sameInput: input == value.input, claude: ClaudeBrainMode.active, now: now,
                                   playing: playing, turnBusy: turnBusy) {
        case .wait: pending = value; return nil
        case .drop: pending = nil; return nil
        case .take: pending = nil; return value.start
        }
    }

    /// Called by the app only after the conversation released the speaker.
    @discardableResult public func playPrepared(_ value: Start) -> String? { try? start(value) }
}
