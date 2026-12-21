import AVFoundation
import FirebaseAuth
import Foundation
import TanosiCore

@MainActor final class PersonalWakeStandby {
    enum State: Equatable {
        case idle, preparing, registering(Int, String), listening, completed, failed(String)
    }

    private(set) var state: State = .idle { didSet { onChange?(state) } }
    var onChange: (@MainActor (State) -> Void)?
    var onWakeDetected: (@MainActor () -> Void)?
    /// 세 번째 값: "타노시" 뒤에 바로 이어 말한 명령 소리(16 kHz PCM). 있으면 "네, 말씀하세요" 없이 그 명령을 처리한다 (#365).
    var onWake: (@MainActor (UUID, Task<Data, Error>, Data?) -> Void)?
    private let link: @MainActor () -> MainConversationInputLink
    private let makeInput: @MainActor () -> MainConversationGlassesInput
    private let activities: ActivityCoordinator
    private let speech = ConversationStartupNotice()
    private var speechWork: Task<Bool, Never>?
    private var wakePromptPCM: Task<Data, Error>?
    private var input: MainConversationGlassesInput?
    private var retirement: Task<Void, Never>?
    private var generation = UUID()
    private var segmenter = PersonalWakeSegmenter()
    private var enrollment: PersonalWakeEnrollment?
    private var profile: PersonalWakeProfile?
    private var sessionID: UUID?
    private var accountID: String?
    private var selectedAccountID: String?
    private var authListener: AuthStateDidChangeListenerHandle?
    private var processing = false
    private var waitingForPrompt = false
    /// 호출어 대기 중 안경 마이크가 잠깐 끊긴 뒤 다시 여는 작업 (#365).
    private var recoveryWork: Task<Void, Never>?
    private var inputRecoveries = 0
    private static let maxInputRecoveries = 6

    init(activities: ActivityCoordinator,
         link: @escaping @MainActor () -> MainConversationInputLink,
         makeInput: @escaping @MainActor () -> MainConversationGlassesInput) {
        self.activities = activities; self.link = link; self.makeInput = makeInput
        selectedAccountID = Auth.auth().currentUser?.uid
        authListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            let userID = user?.uid
            Task { @MainActor [weak self] in self?.selectAccount(userID) }
        }
    }
    deinit {
        if let authListener { Auth.auth().removeStateDidChangeListener(authListener) }
    }
    private func selectAccount(_ userID: String?) {
        guard userID == Auth.auth().currentUser?.uid else { return }
        guard selectedAccountID != userID else { return }
        selectedAccountID = userID
        cancel()
    }

    var registered: Bool {
        guard let accountID = Auth.auth().currentUser?.uid else { return false }
        return (try? PersonalWakeStore())?.load(accountID: accountID) != nil
    }

    func deleteRegistration() throws {
        guard let accountID = Auth.auth().currentUser?.uid else { return }
        cancel()
        try PersonalWakeStore().delete(accountID: accountID)
    }

    func beginRegistration() async {
        await prepare(registering: true, sessionID: nil)
    }

    func beginListening(sessionID: UUID) async {
        await prepare(registering: false, sessionID: sessionID)
    }

    func cancel() {
        generation = UUID()
        speechWork?.cancel()
        wakePromptPCM?.cancel(); wakePromptPCM = nil
        speech.cancel()
        state = .idle
        segmenter.reset(); enrollment = nil; profile = nil; sessionID = nil; accountID = nil
        processing = false; waitingForPrompt = false
        inputRecoveries = 0
        let pendingRecovery = recoveryWork; recoveryWork = nil; pendingRecovery?.cancel()
        let oldInput = input; input = nil
        let previous = retirement
        retirement = Task { await previous?.value; await pendingRecovery?.value; await oldInput?.stop() }
    }

    func awaitStopped() async { await speechWork?.value; await retirement?.value }

    func connectionChanged() {
        guard state != .idle, state != .completed else { return }
        fail("안경 연결이 바뀌어 호출어 입력을 종료했어요.", ticket: generation)
    }

    private func speak(_ text: String, ticket: UUID, preparedPCM: Task<Data, Error>? = nil) async -> Bool {
        let work = Task { @MainActor [self] () -> Bool in
            guard ticket == generation, !Task.isCancelled else { return false }
            do {
                let lease = try activities.acquire(.conversation, resources: [.speaker])
                defer { activities.release(lease) }
                guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first,
                      output.portType == .bluetoothA2DP else { return false }
                let pcm: Data
                if let preparedPCM { pcm = try await preparedPCM.value }
                else { pcm = try await ChirpSpeech.synthesize(text) }
                guard ticket == generation, !Task.isCancelled else { return false }
                return await speech.play(pcm, outputUID: output.uid)
            } catch { return false }
        }
        speechWork = work
        return await work.value
    }

    private func prepare(registering: Bool, sessionID: UUID?) async {
        cancel()
        await awaitStopped()
        let ticket = generation
        guard let uid = Auth.auth().currentUser?.uid, !uid.isEmpty else {
            state = .failed("계정에 로그인한 뒤 호출어를 사용해 주세요."); return
        }
        guard case .glasses(let target) = link() else {
            state = .failed("안경을 연결한 뒤 호출어를 사용해 주세요."); return
        }
        let permission = AVAudioSession.sharedInstance().recordPermission
        if permission == .denied {
            state = .failed("설정에서 마이크 권한을 허용해 주세요."); return
        }
        if permission == .undetermined {
            let allowed = await withCheckedContinuation { reply in
                AVAudioSession.sharedInstance().requestRecordPermission { reply.resume(returning: $0) }
            }
            guard allowed, ticket == generation else {
                if ticket == generation { state = .failed("마이크 권한이 필요해요.") }
                return
            }
        }
        do {
            let store = try PersonalWakeStore()
            if !registering {
                guard let saved = store.load(accountID: uid) else {
                    state = .failed("먼저 안경으로 ‘타노시’를 4회 등록해 주세요."); return
                }
                profile = saved
            } else { enrollment = PersonalWakeEnrollment(); waitingForPrompt = true }
            accountID = uid; self.sessionID = sessionID
            segmenter.reset(); segmenter.allowsLongPhrases = !registering; state = .preparing
            if !registering {
                wakePromptPCM = Task { try await ChirpSpeech.synthesize("네, 타노시입니다. 말씀하세요.") }
            }
            if registering {
                guard await speak("내 호출어 등록을 시작합니다.", ticket: ticket) else {
                    fail("등록 안내를 재생하지 못했어요. 오디오 연결을 확인해 주세요.", ticket: ticket)
                    return
                }
                guard ticket == generation else { return }
            }
            try await startInput(target: target, ticket: ticket)
            guard ticket == generation else { return }
        } catch {
            guard ticket == generation else { return }
            if enrollment == nil, profile != nil { inputInterrupted(ticket: ticket); return }
            fail("안경 마이크를 시작하지 못했어요. 연결과 다른 오디오 기능을 확인해 주세요.", ticket: ticket)
        }
    }

    private func startInput(target: UUID, ticket: UUID) async throws {
        let source = makeInput(); input = source
        try await source.start(target: target, onPCM: { [weak self] pcm in
            self?.receive(pcm, ticket: ticket)
        }, onFailure: { [weak self] _ in
            self?.inputInterrupted(ticket: ticket)
        })
    }

    /// 대기 중 안경으로 사진을 찍으면 펌웨어가 마이크를 잠깐 거부한다(ACK 9). 그 한 번으로 대기를 끝내면
    /// 이후 "타노시"를 불러도 반응이 없으므로, 호출어 대기에서는 잠시 뒤 마이크를 다시 연다 (#365).
    private func inputInterrupted(ticket: UUID) {
        guard ticket == generation, recoveryWork == nil else { return }
        guard enrollment == nil, profile != nil, inputRecoveries < Self.maxInputRecoveries else {
            fail("안경 마이크 연결이 끊어졌어요.", ticket: ticket); return
        }
        inputRecoveries += 1
        let attempt = inputRecoveries
        #if DEBUG
        NSLog("[TanosiVoice] wake standby mic interrupted; reopening attempt=%ld", attempt)
        #endif
        let oldInput = input; input = nil
        segmenter.reset(); processing = false
        recoveryWork = Task { [weak self] in
            await oldInput?.stop()
            try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
            guard let self, ticket == self.generation, !Task.isCancelled else { return }
            self.recoveryWork = nil
            guard case .glasses(let target) = self.link() else {
                self.fail("안경 연결이 바뀌어 호출어 입력을 종료했어요.", ticket: ticket); return
            }
            do {
                try await self.startInput(target: target, ticket: ticket)
            } catch {
                self.inputInterrupted(ticket: ticket)
            }
        }
    }

    private func receive(_ pcm: Data, ticket: UUID) {
        guard ticket == generation, !processing, Auth.auth().currentUser?.uid == accountID,
              case .glasses = link(), input != nil else {
            if ticket == generation, Auth.auth().currentUser?.uid != accountID { fail("계정이 바뀌어 호출어 대기를 종료했어요.", ticket: ticket) }
            return
        }
        let phrases = segmenter.append(pcm)
        if segmenter.calibrated {
            if enrollment == nil, inputRecoveries > 0 {
                #if DEBUG
                NSLog("[TanosiVoice] wake standby mic reopened after %ld attempt(s)", inputRecoveries)
                #endif
                inputRecoveries = 0
            }
            if enrollment == nil, case .preparing = state {
                state = .listening
            } else if let enrollment, waitingForPrompt {
                assert(enrollment.count < 4)
                waitingForPrompt = false; processing = true
                let prompt = enrollment.count == 0 ? "타노시라고 말씀해주세요." : "다시 한번 말씀해주세요."
                Task { [weak self] in
                    guard let self else { return }
                    guard await self.speak(prompt, ticket: ticket) else {
                        self.fail("등록 안내를 재생하지 못했어요. 오디오 연결을 확인해 주세요.", ticket: ticket)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard ticket == self.generation else { return }
                    self.processing = false
                    self.state = .registering(enrollment.count, enrollment.count == 0
                        ? "‘타노시’라고 말씀해 주세요." : "다시 한번 ‘타노시’라고 말씀해 주세요.")
                }
                return
            }
        }
        for phrase in phrases {
            processing = true
            Task { [weak self] in
                // 2.2초가 넘는 말("타노시 + 명령")은 통째 특징을 뽑을 수 없어 nil이 된다. 그때는 앞부분 비교로 넘어간다.
                let sample = try? await Task.detached(priority: .userInitiated) {
                    try PersonalWakeFeatures.extract(phrase)
                }.value
                guard let self, ticket == self.generation else { return }
                self.segmenter.reset()
                guard sample != nil || self.enrollment == nil else { self.processing = false; return }
                await self.accept(sample, phrase: phrase, ticket: ticket)
                if ticket == self.generation { self.processing = false }
            }
            break
        }
    }

    private func accept(_ sample: [[Float]]?, phrase: Data, ticket: UUID) async {
        guard ticket == generation, let accountID,
              Auth.auth().currentUser?.uid == accountID else { return }
        if let enrollment {
            guard let sample else { return }
            do {
                if let completed = try enrollment.accept(sample) {
                    try PersonalWakeStore().save(completed, accountID: accountID)
                    state = .registering(4, "4회 등록을 마쳤어요.")
                    _ = await speak("등록이 완료되었습니다.", ticket: ticket)
                    guard ticket == generation else { return }
                    cancel(); state = .completed
                } else {
                    assert((1...3).contains(enrollment.count))
                    waitingForPrompt = true
                    state = .registering(enrollment.count, "발음을 저장했어요. 잠시 조용히 기다려 주세요.")
                }
            } catch PersonalWakeError.differentPronunciation {
                waitingForPrompt = true
                state = .registering(enrollment.count, "발음이 달라요. 잠시 조용히 기다려 주세요.")
            } catch {
                fail("호출어를 저장하지 못했어요. 다시 시도해 주세요.", ticket: ticket)
            }
        } else if let profile, let sessionID {
            var command: Data?
            if let sample, profile.matches(sample) {
                command = nil
            } else if let split = await Task.detached(priority: .userInitiated, operation: { profile.commandSplit(phrase) }).value {
                command = Data(phrase[(phrase.startIndex + split)...])
                #if DEBUG
                NSLog("[TanosiVoice] wake word with command bytes=%ld", command?.count ?? 0)
                #endif
            } else { return }
            guard ticket == generation else { return }
            onWakeDetected?()
            let readyPrompt = wakePromptPCM ?? Task { try await ChirpSpeech.synthesize("네, 타노시입니다. 말씀하세요.") }
            wakePromptPCM = nil
            guard ticket == generation, Auth.auth().currentUser?.uid == accountID else {
                readyPrompt.cancel(); return
            }
            let wakeCommand = command
            cancel()
            let wakeTicket = generation
            Task { [weak self] in
                // 대기용 마이크가 꺼지기(펌웨어 응답이 없으면 최대 5초)를 기다리지 않고 바로 대화를 시작한다 (#365).
                // "네, 타노시입니다"가 늦게 나오던 원인이었다. 대화 쪽은 마이크를 열기 직전에 꺼짐을 기다린다.
                guard self?.generation == wakeTicket else {
                    readyPrompt.cancel(); return
                }
                self?.onWake?(sessionID, readyPrompt, wakeCommand)
            }
        }
    }

    private func fail(_ message: String, ticket: UUID) {
        guard ticket == generation else { return }
        cancel(); state = .failed(message)
    }
}
