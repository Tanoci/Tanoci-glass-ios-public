import AVFoundation
import UIKit
import Foundation
import TanosiCore

struct ConversationOutputCandidate: Equatable, Sendable, Identifiable {
    let id: UUID
    let outputUID: String
    let name: String
}

/// One frozen capture/output choice per main voice session. LiveVoiceConversation
/// owns microphone/speaker resources; the SDK input owns its separate media lease.
@MainActor final class ConversationAudioRouter {
    var onChange: (@MainActor ()->Void)?
    var currentGlassesOutputUID: String? { knownGlassesOutputUID() }
    /// 현재 경로가 이미 고른 안경 스피커이거나 이름이 M08 계열 안경이면 그 출력을 바로 쓴다.
    /// 안경이 스피커로 연결돼 있는데도 BLE 연결 상태가 달라(저장 키가 다름) 선택 창이 매번 떴다.
    private func knownGlassesOutputUID() -> String? {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.count == 1, let output = outputs.first, output.portType == .bluetoothA2DP,
              !output.uid.isEmpty, output.uid.utf8.count <= 1024 else { return nil }
        // #366 리뷰: 휴대폰 모드에서 저장한 출력은 AirPods 같은 다른 기기일 수 있어 여기서는 보지 않는다.
        // 지금 연결 상태의 저장 출력이거나 이름이 M08 계열 안경인 출력만 안경 스피커로 본다.
        // #432 이어폰 모드: 안경(M08)이 아닌 블루투스 출력(에어팟 등)을 확인 창 없이 바로 쓴다.
        if EarphoneOutputPreference.isEnabled() {
            guard EarphoneOutputPreference.isEarphoneName(output.portName) else { return nil }
            return output.uid
        }
        guard output.uid == preferredOutputUID() || output.portName.uppercased().contains("M08") else { return nil }
        return output.uid
    }
    private(set) var choosingOutput = false
    private(set) var candidate: ConversationOutputCandidate?
    private var outputLabel: String { EarphoneOutputPreference.isEnabled() ? "이어폰 출력" : "안경 출력" }
    var routeLabel: String { fromGlasses ? "안경 마이크 · \(outputLabel)" : (uid != nil ? "폰 마이크 · \(outputLabel)" : (phone.outputNeedsResolution ? "폰 마이크 · 출력 확인 대기" : "폰 마이크 · 폰 스피커")) }
    var fromGlasses: Bool { if case .glasses = selected { return true }; return false }
    var requiresEchoSuppression: Bool { fromGlasses || glassesExpected || phone.outputNeedsResolution }
    var canChoosePhoneOutput: Bool { choosingOutput && !fromGlasses && !glassesExpected }
    var inputEchoTailUntil: Double { fromGlasses || textOutputOnly ? glasses.inputResumeAfter : phone.inputResumeAfter }
    var isPlaying: Bool { promoting || (fromGlasses || textOutputOnly ? glasses.isPlaying : phone.isPlaying) }
    var availablePlaybackBytes: Int { fromGlasses || textOutputOnly ? glasses.availablePlaybackBytes : phone.availablePlaybackBytes }
    var inputReady: Bool { !promoting && (fromGlasses ? input?.phase == .active && !toolPaused : started) }
    var allowsBorrowedOutput: Bool { inputReady && !phone.outputNeedsResolution }
    var inputSuspended: Bool { toolPaused }
    var needsResume: Bool { toolPaused && input?.phase == .suspended && canResume() }
    private(set) var lastGlassesPCMAt: Double = 0
    private let phone = PhoneConversationAudio(), glasses = ConversationGlassesOutput()
    private let startupNotice = ConversationStartupNotice()
    /// 종료 안내 전용 재생기 (#366). 대화 오디오 정리(`stopDevicesKeepingSession`)는 `startupNotice`를 취소한다.
    /// 종료 안내가 같은 재생기를 쓰면 대기모드 종료 직후의 정리·재시도에 바로 끊겨, 안내가 들리지 않았다.
    private let closingNoticePlayer = ConversationStartupNotice()
    private let link: @MainActor ()->MainConversationInputLink
    /// #393: same as `link`, but keeps the glasses for a short "연결 확인 중" gap.
    /// Used only to decide whether an already chosen glasses session is still current.
    private let linkHeld: @MainActor ()->MainConversationInputLink
    private let makeInput: (@MainActor ()->MainConversationGlassesInput)?
    private let canResume: @MainActor ()->Bool
    private var selected: MainConversationInputLink = .phone
    private var input: MainConversationGlassesInput?
    private var uid: String?
    private var started = false, toolPaused = false, suppressed = false
    /// 안경 스피커가 열려 있다 (마이크는 아직일 수 있다) (#366).
    private var outputStarted = false
    private var textOutputOnly = false
    private var glassesExpected = false, promoting = false
    private var generation = UUID()
    private var receive: (@MainActor (Data)->Void)?, failure: (@MainActor (VoiceFailure)->Void)?
    private var choiceWaiter: CheckedContinuation<String?,Error>?
    private var candidateCurrentlyRouted = false
    private var choicePoll: Task<Void,Never>?, choiceDeadline: Task<Void,Never>?
    private var choiceOwnsSession = false
    private var choiceGeneration: UUID?
    private var choiceRetirement: Task<Void,Never>?, inputRetirement: Task<Void,Never>?
    /// 마지막으로 쓴 안경 스피커. 대화가 끝난 뒤 종료 안내를 들려줄 때 쓴다 (#366).
    private var lastGlassesOutputUID: String?

    /// 대화·대기가 끝난 뒤 안경 스피커로 짧은 안내만 재생한다 (#366). 마이크는 켜지 않는다.
    /// 대기모드에서는 대화가 끝나 선택 상태가 휴대폰으로 돌아가 있어, 지금 연결된 안경의 저장 출력도 찾아본다.
    /// 예전에는 여기서 출력을 못 찾아 대기모드 종료 안내가 나오지 않았다.
    func playClosingNotice(_ pcm: Data) async -> Bool {
        // 호출어 대기의 "네, 말씀하세요"처럼, 지금 소리가 나가는 블루투스(A2DP) 출력을 먼저 쓴다.
        // 저장 키만 보면 안경 이름·저장 상태에 따라 출력을 못 찾아 대기모드 종료 안내가 나오지 않았다.
        let routed = AVAudioSession.sharedInstance().currentRoute.outputs
            .first(where: { $0.portType == .bluetoothA2DP && !$0.uid.isEmpty && $0.uid.utf8.count <= 1024 })?.uid
        let output = knownGlassesOutputUID() ?? routed ?? lastGlassesOutputUID ?? rememberedGlassesOutputUID()
            ?? UserDefaults.standard.string(forKey: "tanosi.conversation.output.phone")
        guard !started, !promoting, closingNoticePlayer.retired, !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= 336_000,
              let output else {
            #if DEBUG
            NSLog("[TanosiVoice] closing notice skipped started=%d promoting=%d noticeBusy=%d output=%d",
                  started ? 1 : 0, promoting ? 1 : 0, closingNoticePlayer.retired ? 0 : 1, output == nil ? 0 : 1)
            #endif
            return false
        }
        let played = await closingNoticePlayer.play(pcm, outputUID: output)
        #if DEBUG
        NSLog("[TanosiVoice] closing notice played=%d output=%@ route=%@", played ? 1 : 0, output,
              AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ","))
        #endif
        return played
    }
    /// 지금 연결된 안경에 저장해 둔 스피커 출력 (#366).
    private func rememberedGlassesOutputUID() -> String? {
        guard case .glasses(let target) = link(),
              let value = UserDefaults.standard.string(forKey: "tanosi.conversation.output.glasses.\(target.uuidString.lowercased())" + Self.earphoneKeySuffix),
              !value.isEmpty, value.utf8.count <= 1024 else { return nil }
        return value
    }

    /// #432: 이어폰 모드에서 고른 출력은 따로 저장해 안경 스피커 저장 값을 덮어쓰지 않는다.
    private static var earphoneKeySuffix: String { EarphoneOutputPreference.isEnabled() ? ".earphone" : "" }
    private var outputPreferenceKey: String {
        if case .glasses(let target) = selected {
            return "tanosi.conversation.output.glasses.\(target.uuidString.lowercased())" + Self.earphoneKeySuffix
        }
        return "tanosi.conversation.output.phone" + Self.earphoneKeySuffix
    }
    private var phoneOutputPreferenceKey: String { outputPreferenceKey + ".phone" }
    private func preferredOutputUID() -> String? {
        guard let value = UserDefaults.standard.string(forKey:outputPreferenceKey),
              !value.isEmpty, value.utf8.count <= 1024 else { return nil }
        return value
    }
    private func rememberOutputUID(_ value: String?) {
        guard let value else {
            UserDefaults.standard.removeObject(forKey:outputPreferenceKey)
            return
        }
        guard !value.isEmpty, value.utf8.count <= 1024 else { return }
        lastGlassesOutputUID = value
        UserDefaults.standard.set(value,forKey:outputPreferenceKey)
        UserDefaults.standard.removeObject(forKey: phoneOutputPreferenceKey)
    }

    init(link: @escaping @MainActor ()->MainConversationInputLink = { .phone },
         linkHeld: (@MainActor ()->MainConversationInputLink)? = nil,
         makeInput: (@MainActor ()->MainConversationGlassesInput)? = nil,
         canResume: @escaping @MainActor ()->Bool = { true }) {
        self.link = link; self.linkHeld = linkHeld ?? link; self.makeInput = makeInput; self.canResume = canResume
        phone.onOutputAvailable = { [weak self] in self?.onChange?() }
    }
    func prepare() async throws {
        guard !started, startupNotice.retired, input == nil, choiceRetirement == nil, inputRetirement == nil else { throw VoiceFailure.busy }
        let ticket = generation
        let selection: MainConversationInputLink
        do { selection = try await MainConversationInputSelection.select(read:link) }
        catch is MainConversationInputFailure { throw VoiceFailure.glassesMicrophoneUnavailable }
        try requireCurrent(ticket); selected = selection
        switch selected {
        case .phone:
            guard await phone.requestPermission() else { throw VoiceFailure.microphoneDenied }
            try requireCurrent(ticket)
            if let output = currentGlassesOutputUID {
                uid = output; glassesExpected = true; rememberOutputUID(output)
            } else {
                glassesExpected = true
                uid = try await chooseOutput(ticket:ticket)
                try requireCurrent(ticket)
                rememberOutputUID(uid)
            }
        case .glasses:
            glassesExpected = true
            guard let makeInput else { throw VoiceFailure.audioUnavailable }
            input = makeInput()
            let output: String?
            if let currentOutput = currentGlassesOutputUID { output = currentOutput }
            else { output = try await chooseOutput(ticket:ticket) }
            try requireCurrent(ticket); uid = output
            rememberOutputUID(output)
        case .connecting, .unavailable: throw VoiceFailure.glassesMicrophoneUnavailable
        }
        onChange?()
    }
    private var choiceLinkIsCurrent: Bool {
        if case .glasses(let target) = selected { return linkHeld() == .glasses(target) }
        return true // Phone input remains frozen even if BLE connects meanwhile.
    }
    func refreshOutput() {
        guard choosingOutput else { return }
        guard choiceLinkIsCurrent else { finishChoice(.failure(VoiceFailure.glassesDisconnected)); return }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.count == 1, let output = outputs.first, output.portType == .bluetoothA2DP,
              !output.uid.isEmpty, output.uid.utf8.count <= 1024 else {
            // Keep the displayed candidate through brief route-change gaps. The
            // user-facing confirmation stays stable, but cannot accept a stale route.
            candidateCurrentlyRouted = false
            onChange?()
            return
        }
        let name = String(String.UnicodeScalarView(output.portName.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })).prefix(80)
        if candidate?.outputUID != output.uid || candidate?.name != String(name) {
            candidate = .init(id:UUID(),outputUID:output.uid,name:String(name))
        }
        candidateCurrentlyRouted = true
        onChange?()
    }
    func confirmOutput(_ displayed: UUID) {
        guard choosingOutput else { return }; refreshOutput()
        guard choosingOutput, choiceLinkIsCurrent, candidateCurrentlyRouted,
              let candidate, candidate.id == displayed else { return }
        finishChoice(.success(candidate.outputUID))
    }
    func choosePhoneOutput() {
        guard canChoosePhoneOutput else { return }
        rememberPhoneOutput()
        finishChoice(.success(nil))
    }
    func rememberCurrentOutput() -> Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.count == 1, let output = outputs.first, output.portType == .bluetoothA2DP,
              !output.uid.isEmpty, output.uid.utf8.count <= 1024 else { return false }
        rememberOutputUID(output.uid); uid = output.uid; glassesExpected = true; onChange?()
        if choosingOutput { finishChoice(.success(output.uid)) }
        return true
    }
    func rememberPhoneOutput() {
        UserDefaults.standard.removeObject(forKey: outputPreferenceKey)
        UserDefaults.standard.set(true, forKey: phoneOutputPreferenceKey)
        uid = nil; glassesExpected = false; onChange?()
    }
    private func chooseOutput(ticket: UUID, responseBoundary: Bool = false) async throws -> String? {
        do {
            let session = AVAudioSession.sharedInstance()
            // iOS는 백그라운드(잠금 포함)에서 다른 앱 소리를 끊는(non-mixable) 세션을 켤 수 없다(AVAudioSession '!int').
            // 호출어·안경 버튼으로 백그라운드에서 시작할 때는 섞어 재생(mixWithOthers)으로 켠다 (#366).
            let background = UIApplication.shared.applicationState != .active
            try session.setCategory(.playback,mode:.default,options:background ? [.mixWithOthers] : [])
            try session.setActive(true); choiceOwnsSession = true; choiceGeneration = ticket
            // 스피커 경로로 바꾼 뒤 안경이 이미 연결돼 있으면 선택 창 없이 바로 쓴다.
            if let known = knownGlassesOutputUID() { await releaseChoice(ticket:ticket).value; return known }
            let result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { reply in
                    choiceWaiter = reply; choosingOutput = true; refreshOutput()
                    if responseBoundary {
                        choiceDeadline = Task { [weak self] in
                            do { try await Task.sleep(nanoseconds:15_000_000_000) } catch { return }
                            guard let self, self.generation == ticket, self.choosingOutput else { return }
                            self.finishChoice(.failure(VoiceFailure.timeout))
                        }
                    }
                    choicePoll = Task { [weak self] in
                        while !Task.isCancelled {
                            do { try await Task.sleep(nanoseconds:200_000_000) } catch { return }
                            guard let self, self.generation == ticket, self.choosingOutput else { return }
                            self.refreshOutput()
                        }
                    }
                }
            } onCancel: { Task { @MainActor [weak self] in
                guard let self, self.generation == ticket else { return }; self.finishChoice(.failure(CancellationError()))
            } }
            await releaseChoice(ticket:ticket).value
            // Cleanup has already retired this choice. A stale continuation must
            // never deactivate a newer session from a catch around this check.
            return result
        } catch { await releaseChoice(ticket:ticket).value; throw error }
    }
    private func finishChoice(_ result: Result<String?,Error>) {
        choicePoll?.cancel(); choicePoll = nil; choiceDeadline?.cancel(); choiceDeadline = nil; choosingOutput = false
        candidate = nil; candidateCurrentlyRouted = false
        let reply = choiceWaiter; choiceWaiter = nil; reply?.resume(with:result); onChange?()
    }
    private func releaseChoice(ticket: UUID) -> Task<Void,Never> {
        // A cancelled choice may unwind after a newer session starts. Only its
        // own AVAudioSession activation can be retired by this continuation.
        guard choiceGeneration == ticket else { return Task {} }
        if let choiceRetirement { return choiceRetirement }
        let work = Task { @MainActor [self] in
            while choiceOwnsSession, choiceGeneration == ticket {
                do { try AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation); choiceOwnsSession = false; choiceGeneration = nil }
                catch { await Task { try? await Task.sleep(nanoseconds:100_000_000) }.value }
            }
            choiceRetirement = nil
        }
        choiceRetirement = work; return work
    }
    /// Preparing/greeting notices never activate either capture lane. Without
    /// an attributed A2DP output the fixed notice is skipped, including loading.
    /// #366: 안경 마이크를 열기 전에 안경 스피커만 먼저 연다. 시작 인사를 마이크 블루투스 전송과 겹치지 않게 틀기 위해서다.
    /// 로그(12-04 15:18): 마이크를 연 채 인사를 틀자 인사가 끊기고 그동안 마이크 소리도 끊겼다(명령 응답 시간 초과).
    /// 이후 `start`는 이미 연 스피커를 그대로 쓰고 마이크만 연다.
    func startOutputBeforeInput() async throws {
        guard !promoting, startupNotice.retired, !started, !outputStarted else { return }
        guard case .glasses(let target) = selected else { return }
        guard linkHeld() == .glasses(target), let uid else { throw VoiceFailure.glassesDisconnected }
        let ticket = generation
        try await glasses.start(outputUID:uid,onFailure:{[weak self] error in
            guard let self, self.generation == ticket else { return }; self.failure?(error)
        })
        try requireCurrent(ticket); outputStarted = true
    }
    @discardableResult func playStartupNotice(load: () async throws -> Data) async -> Bool {
        guard choiceLinkIsCurrent, !Task.isCancelled,
              started || outputStarted || (startupNotice.retired && uid != nil) else { return false }
        let ticket = generation
        guard let pcm = try? await load(), !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= 336_000 else { return false }
        if started || outputStarted {
            do {
                #if DEBUG
                // #366 진단: 안내가 깨질 때 재생이 중간에 비었는지(gaps), 실제 재생이 소리 길이보다 길었는지 본다.
                let playStart = ProcessInfo.processInfo.systemUptime
                var gaps = 0
                #endif
                for offset in stride(from: 0, to: pcm.count, by: 48_000) {
                    #if DEBUG
                    if offset > 0 && !isPlaying { gaps += 1 }
                    #endif
                    try await playStreaming(pcm.subdata(in: offset..<min(offset + 48_000, pcm.count)))
                }
                while isPlaying {
                    guard generation == ticket, choiceLinkIsCurrent, !Task.isCancelled else { return false }
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                #if DEBUG
                NSLog("[TanosiVoice] #366 live notice expected=%.2fs actual=%.2fs gaps=%d route=%@",
                      Double(pcm.count) / 48_000, ProcessInfo.processInfo.systemUptime - playStart, gaps, routeLabel)
                #endif
                return generation == ticket && choiceLinkIsCurrent && !Task.isCancelled
            } catch { return false }
        }
        guard startupNotice.retired, let uid else { return false }
        let played = await startupNotice.play(pcm, outputUID: uid)
        return played && generation == ticket && !Task.isCancelled && choiceLinkIsCurrent
    }
    func start(restartGlassesInput: Bool = false,
               onPCM: @escaping @MainActor (Data)->Void,onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        guard !promoting, startupNotice.retired else { throw VoiceFailure.busy }
        guard !phone.outputNeedsResolution else { throw VoiceFailure.audioUnavailable }
        if !fromGlasses, glassesExpected, uid == nil { throw VoiceFailure.audioUnavailable }
        let ticket = generation; receive = onPCM; failure = onFailure
        if case .glasses(let target) = selected {
            guard linkHeld() == .glasses(target), let input, let uid else { throw VoiceFailure.glassesDisconnected }
            if !started {
                if !outputStarted {
                    try await glasses.start(outputUID:uid,onFailure:{[weak self] error in
                        guard let self, self.generation == ticket else { return }; self.failure?(error)
                    })
                    try requireCurrent(ticket); outputStarted = true
                }
                try await input.start(target:target,onPCM:{[weak self] data in
                    guard let self, self.generation == ticket else { return }
                    #if DEBUG
                    // #366 진단: 안경 마이크 소리가 0.5초 넘게 끊겼다가 다시 오면 그 길이를 남긴다.
                    let gap = ProcessInfo.processInfo.systemUptime - self.lastGlassesPCMAt
                    if self.lastGlassesPCMAt > 0, gap > 0.5 {
                        NSLog("[TanosiVoice] #366 glasses pcm resumed after gap=%.2fs suppressed=%d playing=%d", gap, self.suppressed ? 1 : 0, self.isPlaying ? 1 : 0)
                    }
                    #endif
                    self.lastGlassesPCMAt = ProcessInfo.processInfo.systemUptime
                    guard !self.suppressed else { return }
                    self.receive?(data)
                },onFailure:{[weak self] error in
                    guard let self, self.generation == ticket else { return }; self.failure?(error)
                })
            } else {
                if restartGlassesInput && input.phase == .active {
                    await input.suspend()
                    try requireCurrent(ticket)
                }
                if input.phase == .suspended {
                    try requireCurrent(ticket); try await input.resume()
                } else if input.phase != .active {
                    throw VoiceFailure.glassesMicrophoneUnavailable
                }
            }
        } else {
            try await phone.start(outputUID:uid,onPCM:onPCM,onFailure:onFailure)
        }
        try requireCurrent(ticket); started = true; toolPaused = false; suppressMicrophone(suppressed)
    }
    /// Called before accepting the first audio of each response. A later BLE
    /// connection (including connecting) or OS A2DP candidate latches glasses
    /// expectation. Capture remains the phone; no streaming reply moves midway.
    /// The reader awaits this barrier while its independent heartbeat/deadline
    /// supervisor stays live. No response PCM is appended during attribution.
    func beginResponse() async throws {
        try await resolveResponseOutput()
        if fromGlasses { glasses.beginResponse() } else { phone.beginResponse() }
    }
    private func resolveResponseOutput() async throws {
        guard started, !promoting else { throw VoiceFailure.busy }
        // Android beginPlayback retires the previous response even when its
        // physical player still has a tail queued on the same output.
        interruptOutput()
        guard !fromGlasses, uid == nil else { return }
        let hasCandidate = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .bluetoothA2DP }
        guard glassesExpected || link() != .phone || phone.outputNeedsResolution || hasCandidate else { return }
        guard let receive, let failure else { throw VoiceFailure.audioUnavailable }
        let ticket = generation
        glassesExpected = true; promoting = true; onChange?()
        // This app still owns its microphone/speaker lease throughout native
        // retirement, user attribution and rebuilding the same phone input.
        phone.stopDevicesKeepingSession()
        do {
            while !phone.stop() { try await Task.sleep(nanoseconds:100_000_000); try requireCurrent(ticket) }
            try requireCurrent(ticket)
            let selectedOutput = try await chooseOutput(ticket:ticket,responseBoundary:true)
            try requireCurrent(ticket)
            guard let selectedOutput else { throw VoiceFailure.audioUnavailable }
            uid = selectedOutput; rememberOutputUID(selectedOutput)
            try await phone.start(outputUID:selectedOutput,onPCM:receive,onFailure:failure)
            try requireCurrent(ticket)
            phone.suppressMicrophone(suppressed); promoting = false; onChange?()
        } catch {
            if generation == ticket { promoting = false; started = false; onChange?() }
            throw error
        }
    }
    /// Text replies use only playback; no microphone permission, SDK capture,
    /// input node or tap is requested. Attribution is frozen for each answer.
    func beginTextResponse(onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        guard !started, !promoting, input == nil, startupNotice.retired else { throw VoiceFailure.busy }
        let ticket = generation
        textOutputOnly = true; promoting = true
        defer { if generation == ticket { promoting = false; onChange?() } }
        if let outputUID = currentGlassesOutputUID {
            uid = outputUID; glassesExpected = true
            rememberOutputUID(outputUID)
            try requireCurrent(ticket)
            if glasses.isReady(outputUID:outputUID) {
                glasses.interruptOutput()
                return
            }
            try await retireTextOutput(ticket:ticket)
            try await glasses.start(outputUID:outputUID,onFailure:onFailure)
        } else {
            throw VoiceFailure.audioUnavailable
        }
        try requireCurrent(ticket)
    }
    private func retireTextOutput(ticket: UUID) async throws {
        // A transient session-deactivation error must not pin the socket reader
        // forever. Preserve the text conversation and retry on its next answer.
        for _ in 0..<20 {
            try requireCurrent(ticket)
            if glasses.stop() { return }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        throw VoiceFailure.audioUnavailable
    }
    func suspendForTools(_ calls: [OmniToolCall]) async throws {
        guard fromGlasses, let input, calls.contains(where:{call in
            if call.name == "inspect_view" { return true }
            guard call.name == "control_glasses" else { return false }
            let args = try? JSONSerialization.jsonObject(with:Data(call.arguments.utf8)) as? [String:Any]
            return args?["action"] as? String != "status"
        }) else { return }
        let ticket = generation; toolPaused = true
        await input.suspend(); try requireCurrent(ticket)
    }
    func suppressMicrophone(_ value: Bool) { suppressed = value; phone.suppressMicrophone(value); input?.suppress(value) }
    func play(_ data: Data) throws { if fromGlasses || textOutputOnly { try glasses.play(data) } else { try phone.play(data) } }
    func recoverStalledPlayback(at now: Double) -> Bool {
        fromGlasses && glasses.recoverStalledPlayback(at: now)
    }
    /// Server audio deltas can arrive in bursts faster than the hardware renders
    /// them. Backpressure the socket reader at the existing bounded FIFO instead
    /// of turning a temporary burst into an overloaded error that cuts off TTS.
    func playStreaming(_ data: Data) async throws {
        guard !data.isEmpty, data.count.isMultiple(of: 2), data.count <= 48_000 else {
            throw VoiceFailure.audioUnavailable
        }
        let ticket = generation
        while availablePlaybackBytes < data.count {
            try requireCurrent(ticket)
            guard isPlaying else { throw VoiceFailure.audioUnavailable }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try requireCurrent(ticket)
        try play(data)
    }
    func interruptOutput() { if fromGlasses || textOutputOnly { glasses.interruptOutput() } else { phone.interruptOutput() } }
    @discardableResult func stopTextOutput() -> Bool {
        guard !started, input == nil else { return false }
        let closed = glasses.stop()
        guard closed else { return false }
        outputStarted = false
        textOutputOnly = true
        onChange?()
        return true
    }
    func stopDevicesKeepingSession() {
        // 마이크 막기는 세션마다 새로 시작한다 (#365). stop()이 아직 끝나지 않아 남은 막기 값이 다음 대화에 이어지면
        // 안경 소리는 들어오는데 서버로 하나도 보내지 않아 "타노시"를 불러도 반응이 없었다.
        generation = UUID(); receive = nil; failure = nil; started = false; outputStarted = false; toolPaused = false; promoting = false; suppressed = false
        finishChoice(.failure(CancellationError()))
        startupNotice.cancel()
        phone.stopDevicesKeepingSession(); glasses.stopDevicesKeepingSession()
        if let input, inputRetirement == nil {
            inputRetirement = Task { @MainActor [self] in await input.stop(); self.input = nil; inputRetirement = nil }
        }
    }
    @discardableResult func stop() -> Bool {
        stopDevicesKeepingSession()
        if let ticket = choiceGeneration { _ = releaseChoice(ticket:ticket) }
        let phoneClosed = phone.stop(), glassesClosed = glasses.stop()
        guard phoneClosed, glassesClosed, startupNotice.retired, !choiceOwnsSession, choiceRetirement == nil, inputRetirement == nil else { return false }
        selected = .phone; uid = nil; suppressed = false; glassesExpected = false; textOutputOnly = false; onChange?(); return true
    }
    private func requireCurrent(_ ticket: UUID) throws {
        try Task.checkCancellation(); guard generation == ticket else { throw VoiceFailure.interrupted }
    }
}
