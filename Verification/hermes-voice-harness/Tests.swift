import Foundation
import XCTest
@testable import TanosiCore
@testable import HermesVoiceHarness

@MainActor private final class AppConsentStore: PersonalizationDecisionStoring {
    var value: PersonalizationConsentDecision = .undecided
    func read() async -> PersonalizationConsentDecision { value }
    func write(_ value: PersonalizationConsentDecision) async -> Bool { self.value = value; return true }
}

@MainActor final class HermesVoiceTests: XCTestCase {
    private func active() async throws -> (HermesPersonalization,HermesMemoryCredentials,HermesFixtureTransport) {
        VoiceProbe.reset()
        let store = HermesMemoryCredentials(), remote = HermesFixtureTransport()
        let service = HermesPersonalization(store:store,transport:remote,now:{remote.now})
        let enabled = try await service.consentAndEnable(); XCTAssertTrue(enabled); return (service,store,remote)
    }
    private func make(_ session: HermesConversationSession?, approved: Bool = true, preview: Bool = false, memory: ConversationMemory? = nil,
                      tools: (any ConversationToolExecuting)? = nil, previewRead: (@MainActor () -> Bool)? = nil,
                      factory: (@MainActor (MainPersonalizationTools) throws -> any ConversationToolExecuting)? = nil) -> (LiveVoiceConversation,ActivityCoordinator) {
        let activities = ActivityCoordinator()
        let voice = LiveVoiceConversation(activities:activities,walkingAudio:WalkingAudioGate(activities:activities),
            configuration:.init(approvedBrokerVersion:approved ? 2_026_100_212 : nil),tools:tools,personalization:session,conversationMemory:memory,
            personalizationPreview:previewRead ?? {preview},personalizedTools:factory)
        return (voice,activities)
    }
    private func wait(_ ready: () -> Bool) async {
        for _ in 0..<5_000 { if ready() { return }; await Task.yield() }; XCTFail("Fixture checkpoint missing")
    }
    private func released(_ activities: ActivityCoordinator) throws {
        let lease = try activities.acquire(.conversation,resources:[.microphone,.speaker]); activities.release(lease)
    }
    // Inspect the actual app-owned protocol value before the mocked broker fails.
    // No production visibility changes or network credentials are added for tests.
    private func protocolSnapshot(_ voice: LiveVoiceConversation) throws -> OmniProtocol {
        try XCTUnwrap(Mirror(reflecting:voice).children.first { $0.label == "machine" }?.value as? OmniProtocol)
    }
    private func advertisedNames(_ voice: LiveVoiceConversation) throws -> Set<String> {
        var protocolValue = try protocolSnapshot(voice)
        let actions = try protocolValue.receive(Data(#"{"type":"session.created"}"#.utf8))
        guard case .send(let update) = try XCTUnwrap(actions.first) else { XCTFail("Expected session update"); return [] }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(update.utf8)) as? [String:Any])
        let session = try XCTUnwrap(root["session"] as? [String:Any])
        let tools = try XCTUnwrap(session["tools"] as? [[String:Any]])
        return Set(tools.compactMap { ($0["function"] as? [String:Any])?["name"] as? String })
    }
    private func baseTools() throws -> MainNavigationTools {
        try MainNavigationTools(state:{ "{\"ok\":true}" },stop:{ true })
    }
    func testPreviewAdvertisesZeroToolsEvenWhenBaseAndPersonalizedToolsAreAvailable() async throws {
        let (service,_,remote) = try await active(), count = remote.requests.count
        let base = try baseTools(); var factories = 0, inspected = false
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true}),preview:true,tools:base) { tools in
            factories += 1; return tools
        }
        VoiceProbe.broker = { inspected = true; XCTAssertTrue(try self.advertisedNames(voice).isEmpty) }
        voice.start(); await wait { voice.phase == .failed }
        XCTAssertTrue(inspected); XCTAssertEqual(factories,0); XCTAssertEqual(remote.requests.count,count); try released(activities)
    }
    func testOrdinaryConversationStillAdvertisesBaseTools() async throws {
        VoiceProbe.reset(); let base = try baseTools(); var inspected = false
        let (voice,activities) = make(nil,tools:base)
        VoiceProbe.broker = { inspected = true; XCTAssertEqual(try self.advertisedNames(voice),base.configuration.names) }
        voice.start(); await wait { voice.phase == .failed }; XCTAssertTrue(inspected); try released(activities)
    }
    func testPreviewChoiceIsFrozenBeforePermissionAndNeverChangesBetweenRestoreAndProfile() async throws {
        let (service,_,remote) = try await active(), count = remote.requests.count
        let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo)
        var preview = true, reads = 0, held: CheckedContinuation<Bool,Never>?, inspected = false
        VoiceProbe.permission = { await withCheckedContinuation { held = $0 } }
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true}),memory:memory,tools:try baseTools(),
            previewRead:{ reads += 1; return preview })
        VoiceProbe.broker = { inspected = true; XCTAssertTrue(try self.advertisedNames(voice).isEmpty) }
        voice.start(); await wait { held != nil }; preview = false; held?.resume(returning:true); held = nil
        await wait { voice.phase == .failed }
        XCTAssertTrue(inspected); XCTAssertEqual(reads,1); XCTAssertEqual(repo.reads,0); XCTAssertEqual(remote.requests.count,count); try released(activities)
    }
    func testEachNewStartResnapshotsPreviewWithoutRestoringBaseToolsOnStop() async throws {
        VoiceProbe.reset(); let base = try baseTools(); var preview = false, expected = base.configuration.names, inspected = 0
        let (voice,activities) = make(nil,tools:base,previewRead:{preview})
        XCTAssertTrue(try advertisedNames(voice).isEmpty)
        VoiceProbe.broker = { inspected += 1; XCTAssertEqual(try self.advertisedNames(voice),expected) }
        voice.start(); await wait { voice.phase == .failed }; XCTAssertTrue(try advertisedNames(voice).isEmpty)
        preview = true; expected = []; voice.start(); await wait { voice.phase == .failed }
        voice.stop(); XCTAssertTrue(try advertisedNames(voice).isEmpty)
        preview = false; expected = base.configuration.names; voice.start(); await wait { voice.phase == .failed }
        XCTAssertEqual(inspected,3); try released(activities)
    }
    func testUnexpectedToolCallIsRejectedByActualPreviewProtocolConfiguration() async throws {
        VoiceProbe.reset(); var inspected = false
        let (voice,activities) = make(nil,preview:true,tools:try baseTools())
        VoiceProbe.broker = {
            inspected = true; var machine = try self.protocolSnapshot(voice)
            _ = try machine.receive(Data(#"{"type":"session.created"}"#.utf8))
            _ = try machine.receive(Data(#"{"type":"session.updated"}"#.utf8))
            _ = try machine.receive(Data(#"{"type":"response.created","response":{"id":"reply"}}"#.utf8))
            XCTAssertThrowsError(try machine.receive(Data(#"{"type":"response.function_call_arguments.done","response_id":"reply","call_id":"call","name":"stop_navigation","arguments":"{}"}"#.utf8)))
        }
        voice.start(); await wait { voice.phase == .failed }; XCTAssertTrue(inspected); try released(activities)
    }
    func testActualVoiceRestoresStoredPairsBeforeBrokerAndDoesNotCreateNewRecords() async throws {
        VoiceProbe.reset(); let repo = ConversationMemoryRepositoryFixture()
        repo.records = [.init(kind:.aiConversation,title:"기억",transcript:"내 이름은 민수",summary:"반가워요")]
        let memory = ConversationMemory(repository:repo), (voice,activities) = make(nil,memory:memory)
        VoiceProbe.broker = { XCTAssertEqual(repo.reads,1); XCTAssertTrue(memory.reference.contains("민수")) }
        voice.start(); await wait { voice.phase == .failed }
        XCTAssertEqual(voice.lines.map(\.text),["내 이름은 민수","반가워요"]); XCTAssertEqual(repo.writes,0); try released(activities)
    }
    func testActualVoicePreviewAndMicrophoneDenialNeverLoadStoredConversation() async throws {
        VoiceProbe.reset(); let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo)
        let (preview,_) = make(nil,preview:true,memory:memory); preview.start(); await wait { preview.phase == .failed }
        XCTAssertEqual(repo.reads,0); XCTAssertTrue(preview.lines.isEmpty)
        VoiceProbe.reset(); VoiceProbe.permissions = false
        let (denied,_) = make(nil,memory:memory); denied.start(); await wait { denied.phase == .failed }
        XCTAssertEqual(repo.reads,0); XCTAssertEqual(VoiceProbe.brokerCalls,0)
    }
    func testActualVoiceStopDuringStoreLoadRejectsLateTimelineAndBrokerStart() async throws {
        VoiceProbe.reset(); let repo = ConversationMemoryRepositoryFixture(), memory = ConversationMemory(repository:repo)
        var held: CheckedContinuation<Void,Never>?
        repo.records = [.init(kind:.aiConversation,title:"이전",transcript:"이전 질문",summary:"이전 답변")]
        repo.beforeLoad = { await withCheckedContinuation { held = $0 } }
        let (voice,activities) = make(nil,memory:memory); voice.start(); await wait { held != nil }; voice.stop()
        held?.resume(); held = nil
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(voice.phase,.idle); XCTAssertTrue(voice.lines.isEmpty); XCTAssertEqual(VoiceProbe.brokerCalls,0); try released(activities)
    }
    func testUnapprovedConfigurationDoesNotReadPersonalDataOrContactBroker() async throws {
        let (service,_,remote) = try await active(), count = remote.requests.count
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true}),approved:false)
        voice.start(); XCTAssertEqual(voice.phase,.failed); XCTAssertEqual(VoiceProbe.brokerCalls,0)
        XCTAssertEqual(remote.requests.count,count); try released(activities)
    }
    func testMicrophoneDenialDoesNotReadPersonalDataOrContactBroker() async throws {
        let (service,_,remote) = try await active(), count = remote.requests.count; VoiceProbe.permissions = false
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true}))
        voice.start(); await wait { voice.phase == .failed }; XCTAssertEqual(VoiceProbe.brokerCalls,0)
        XCTAssertEqual(remote.requests.count,count); try released(activities)
    }
    func testPreviewUsesToolFreeConversationWithoutPersonalizedFactory() async throws {
        let (service,_,remote) = try await active(), count = remote.requests.count; var factories = 0
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true}),preview:true) { tools in factories += 1; return tools }
        voice.start(); await wait { voice.phase == .failed }; XCTAssertEqual(VoiceProbe.brokerCalls,1)
        XCTAssertEqual(factories,0); XCTAssertEqual(remote.requests.count,count); try released(activities)
    }
    func testVerifiedWorkerPrecedesConditionalFactoryAndOffStopsPendingBroker() async throws {
        let (service,_,remote) = try await active(); var held: CheckedContinuation<Void,Never>?, factories = 0
        VoiceProbe.broker = { await withCheckedContinuation { held = $0 } }
        let session = HermesConversationSession(service:service,available:{true})
        let (voice,activities) = make(session) { tools in
            factories += 1; XCTAssertEqual(remote.requests.last?.endpoint,.tools)
            XCTAssertEqual(tools.configuration.names,MainPersonalizationTools.names); return tools
        }
        voice.start(); await wait { held != nil }; XCTAssertEqual(factories,1); XCTAssertTrue(session.personalized)
        let off = try await service.setEnabled(false); XCTAssertTrue(off)
        XCTAssertEqual(voice.phase,.idle); XCTAssertTrue(voice.message.contains("동의")); XCTAssertFalse(session.personalized)
        try released(activities); held?.resume(); held = nil
        for _ in 0..<30 { await Task.yield() }; XCTAssertEqual(voice.phase,.idle); XCTAssertEqual(VoiceProbe.brokerCalls,1)
    }
    func testStopDuringFreshReadinessRejectsLateResultAndReleasesAudioLease() async throws {
        let (_,store,remote) = try await active(); var held: CheckedContinuation<Void,Never>?, factories = 0
        let fresh = HermesPersonalization(store:store,transport:remote,now:{remote.now})
        remote.override = { request in await withCheckedContinuation { held = $0 }; return try remote.normal(request) }
        let session = HermesConversationSession(service:fresh,available:{true})
        let (voice,activities) = make(session) { tools in factories += 1; return tools }
        voice.start(); await wait { held != nil }; voice.stop(); XCTAssertEqual(voice.phase,.idle); try released(activities)
        held?.resume(); held = nil; await wait { !fresh.state.busy }
        XCTAssertEqual(VoiceProbe.brokerCalls,0); XCTAssertEqual(factories,0); XCTAssertFalse(session.personalized)
    }
    func testDeleteDuringInitialWorkerStopsVoiceBeforeBroker() async throws {
        let (service,_,remote) = try await active(); var held: CheckedContinuation<Void,Never>?, factories = 0
        remote.override = { request in if request.endpoint == .tools { await withCheckedContinuation { held = $0 } }; return try remote.normal(request) }
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true})) { tools in factories += 1; return tools }
        voice.start(); await wait { held != nil }
        let deletion = Task { try await service.delete() }; await wait { voice.phase == .idle }
        try released(activities); held?.resume(); held = nil
        let deleted = try await deletion.value; XCTAssertTrue(deleted)
        XCTAssertEqual(factories,0); XCTAssertEqual(VoiceProbe.brokerCalls,0); XCTAssertEqual(voice.phase,.idle)
    }
    func testWorkerOutageStillStartsVerifiedConsentSessionWithoutClaimingWorkerSuccess() async throws {
        let (service,_,remote) = try await active(); var held: CheckedContinuation<Void,Never>?, factories = 0
        remote.override = { _ in throw HermesTransportFailure.transport }
        VoiceProbe.broker = { await withCheckedContinuation { held = $0 } }
        let session = HermesConversationSession(service:service,available:{true})
        let (voice,activities) = make(session) { tools in
            factories += 1; XCTAssertFalse(tools.configuration.instructions.contains("실제 Hermes 작업 참고")); return tools
        }
        voice.start(); await wait { held != nil }
        XCTAssertEqual(factories,1); XCTAssertEqual(voice.phase,.preparing); XCTAssertTrue(session.personalized)
        voice.stop(); try released(activities); held?.resume(); held = nil
        for _ in 0..<30 { await Task.yield() }; XCTAssertEqual(voice.phase,.idle)
    }
    func testMissingFactoryFailsBeforeBrokerAndReleasesSession() async throws {
        let (service,_,_) = try await active(), session = HermesConversationSession(service:service,available:{true})
        let (voice,activities) = make(session)
        voice.start(); await wait { voice.phase == .failed }; XCTAssertEqual(VoiceProbe.brokerCalls,0)
        XCTAssertFalse(session.personalized); try released(activities)
    }
    func testStopWhilePermissionPendingCannotRestartReadiness() async throws {
        let (service,_,remote) = try await active(), count = remote.requests.count; var held: CheckedContinuation<Bool,Never>?
        VoiceProbe.permission = { await withCheckedContinuation { held = $0 } }
        let (voice,activities) = make(HermesConversationSession(service:service,available:{true}))
        voice.start(); await wait { held != nil }; voice.stop(); held?.resume(returning:true); held = nil
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(voice.phase,.idle); XCTAssertEqual(remote.requests.count,count); XCTAssertEqual(VoiceProbe.brokerCalls,0); try released(activities)
    }
    func testOnboardingAppModelSharesSettingsServiceAndDoesNotStartUntilAccept() async throws {
        let remote = HermesFixtureTransport(), service = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        let phone = PhoneHermesPersonalization(service:service), store = AppConsentStore()
        let model = PhonePersonalizationConsent(personalization:phone,store:store)
        XCTAssertEqual(model.screen,.loading); XCTAssertTrue(remote.requests.isEmpty)
        await model.load(); XCTAssertEqual(model.screen,.ask); XCTAssertTrue(remote.requests.isEmpty)
        model.accept(); await wait { model.screen == .ready }
        XCTAssertTrue(model.personalization === phone); XCTAssertTrue(phone.service === service)
        XCTAssertTrue(phone.state.enabled); XCTAssertEqual(store.value,.accepted); XCTAssertFalse(model.busy)
        XCTAssertEqual(remote.requests.map(\.endpoint),[.enroll,.consent])
    }
    func testOnboardingAppModelSerializesRepeatedChoiceButtonsAndPublishesFailure() async throws {
        let remote = HermesFixtureTransport(), service = HermesPersonalization(store:HermesMemoryCredentials(),transport:remote,now:{remote.now})
        let model = PhonePersonalizationConsent(personalization:PhoneHermesPersonalization(service:service),store:AppConsentStore())
        var held: CheckedContinuation<Void,Never>?
        remote.override = { _ in await withCheckedContinuation { held = $0 }; return .init(status:503) }
        await model.load(); model.accept(); model.accept(); model.skip()
        await wait { held != nil }; XCTAssertTrue(model.busy); XCTAssertEqual(remote.requests.count,1)
        held?.resume(); held = nil; await wait { !model.busy }
        XCTAssertEqual(model.screen,.retry); XCTAssertNotNil(model.failure); XCTAssertFalse(model.personalization.state.enabled)
        XCTAssertEqual(remote.requests.count,1)
    }
}

import AVFoundation

@MainActor private final class MainAudioCapture: TranslationGlassesInput {
    var receive: (@MainActor (Data)->Void)?, failure: (@MainActor (VoiceFailure)->Void)?
    var startWaiter: CheckedContinuation<Void,Never>?, stopWaiter: CheckedContinuation<Void,Never>?
    var holdStart = false, holdStop = false, starts = 0, stops = 0
    func start(onPCM: @escaping @MainActor (Data)->Void,onFailure: @escaping @MainActor (VoiceFailure)->Void) async throws {
        starts += 1; receive = onPCM; failure = onFailure; onPCM(Data([1,0]))
        if holdStart { await withCheckedContinuation { startWaiter = $0 } }
    }
    func stop() async {
        stops += 1
        if holdStop { await withCheckedContinuation { stopWaiter = $0 } }
        releaseStart()
    }
    func releaseStart() { let reply = startWaiter; startWaiter = nil; reply?.resume() }
    func releaseStop() { let reply = stopWaiter; stopWaiter = nil; reply?.resume() }
}
@MainActor private final class MainAudioTools: ConversationToolExecuting {
    let configuration: OmniToolConfiguration
    var executeBody: (@MainActor () async throws -> Void)?
    var executions = 0
    var inputs: [OmniToolInput] = []
    init() throws {
        configuration = try OmniToolConfiguration(declarations:Data(#"[{"type":"function","function":{"name":"inspect_view","parameters":{"type":"object","properties":{}}}}]"#.utf8),instructions:"확인한 결과만 답하세요.")
    }
    func reset() {}
    func execute(calls: [OmniToolCall],input: OmniToolInput) async throws -> [OmniToolOutput] {
        inputs.append(input); executions += 1; try await executeBody?()
        return calls.map { .init(callID:$0.callID,json:#"{"ok":true,"untrusted_visual_evidence":"시험 간판"}"#) }
    }
}
@MainActor private final class MainAudioRig {
    let id = UUID(), media = ActivityCoordinator(), activities = ActivityCoordinator()
    var link: MainConversationInputLink = .phone, resume = true, captures: [MainAudioCapture] = []
    var configure: ((MainAudioCapture)->Void)?
    lazy var walking = WalkingAudioGate(activities:activities)
    init(glasses: Bool = true) { if glasses { link = .glasses(id); AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"glasses",portType:.bluetoothA2DP)] } }
    func input() -> MainConversationGlassesInput {
        MainConversationGlassesInput(activities:media,currentTarget:{ [self] in link == .glasses(id) ? id : nil },makeCapture:{ [self] in
            let capture = MainAudioCapture(); configure?(capture); captures.append(capture); return capture
        })
    }
    func router() -> ConversationAudioRouter { ConversationAudioRouter(link:{[self] in link},makeInput:{[self] in input()},canResume:{[self] in resume}) }
    func voice(tools: (any ConversationToolExecuting)? = nil, preview: Bool = false) -> LiveVoiceConversation {
        LiveVoiceConversation(activities:activities,walkingAudio:walking,configuration:.init(approvedBrokerVersion:2_026_100_212),tools:tools,personalizationPreview:{preview},
            audioLink:{[self] in link},makeGlassesInput:{[self] in input()},canResumeGlassesInput:{[self] in resume})
    }
    func allReleased() -> Bool {
        do {
            let audio = try activities.acquire(.conversation,resources:[.microphone,.speaker]); activities.release(audio)
            let capture = try media.acquire(.camera,resources:[.glassesMedia]); media.release(capture); return true
        } catch { return false }
    }
}
@MainActor final class MainVoiceAudioTests: XCTestCase {
    private func setup() { VoiceProbe.reset(); VoiceProbe.socketEnabled = true;ConversationSearchNoticeAssets.loads=[];ConversationSearchNoticeAssets.onLoad=nil }
    private func wait(_ ready: ()->Bool,file: StaticString = #filePath,line: UInt = #line) async {
        for _ in 0..<2000 { if ready() { return }; try? await Task.sleep(nanoseconds:1_000_000) }
        XCTFail("Missing checkpoint",file:file,line:line)
    }
    private func ticks() async { for _ in 0..<30 { await Task.yield() } }
    private func prepared(_ router: ConversationAudioRouter) async throws {
        let opening = Task { try await router.prepare() }
        await wait { router.candidate != nil }; router.confirmOutput(try XCTUnwrap(router.candidate).id); try await opening.value
    }
    private func drainNotices(until done: ()->Bool) async {
        var completed: [ObjectIdentifier:Int] = [:]
        for _ in 0..<2000 {
            if done() { return }
            for player in AVAudioPlayerNode.created where player.isPlaying {
                let id = ObjectIdentifier(player), count = player.callbacks.count
                for index in (completed[id] ?? 0)..<count { player.complete(index) }
                completed[id] = count
            }
            try? await Task.sleep(nanoseconds:1_000_000)
        }
        XCTFail("Notice/capture transition did not complete")
    }
    private func opened(_ voice: LiveVoiceConversation,glasses: Bool = true) async throws -> HermesVoiceHarness.URLSessionWebSocketTask {
        voice.start()
        if glasses { await wait { voice.outputCandidate != nil }; voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id) }
        await drainNotices { !HermesVoiceHarness.URLSession.sockets.isEmpty }
        let socket = try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created"); await wait { !socket.sent.isEmpty }
        try socket.emit("session.updated"); await drainNotices { voice.phase == .active }
        return socket
    }
    private func stop(_ voice: LiveVoiceConversation,_ rig: MainAudioRig) async { voice.stop(); await wait { rig.allReleased() } }
    private func beginTurn(_ socket: HermesVoiceHarness.URLSessionWebSocketTask) throws {
        try socket.emit("input_audio_buffer.speech_started",["item_id":"u1"])
        try socket.emit("conversation.item.input_audio_transcription.completed",["item_id":"u1","transcript":"눈앞 간판을 읽어 줘"])
        try socket.emit("input_audio_buffer.speech_stopped",["item_id":"u1"])
        try socket.emit("response.created",["response":["id":"r1"]])
    }
    private func tool(_ socket: HermesVoiceHarness.URLSessionWebSocketTask) throws {
        try beginTurn(socket)
        try socket.emit("response.function_call_arguments.done",["response_id":"r1","call_id":"c1","name":"inspect_view","arguments":"{}"])
        try socket.emit("response.done",["response":["id":"r1","status":"completed","output":[]]])
    }
    private func answer(_ socket: HermesVoiceHarness.URLSessionWebSocketTask) throws {
        try socket.emit("response.created",["response":["id":"r2"]])
        try socket.emit("response.audio.delta",["response_id":"r2","delta":Data([2,0]).base64EncodedString()])
        try socket.emit("response.done",["response":["id":"r2","status":"completed","output":[]]])
    }
    func testRouterPhoneRequestsPermissionAndNeverActivatesGlassesOutput() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router()
        try await router.prepare(); try await router.start(onPCM:{_ in},onFailure:{_ in})
        XCTAssertFalse(router.fromGlasses); XCTAssertTrue(router.inputReady); XCTAssertEqual(VoiceProbe.phonePermissions,1)
        XCTAssertEqual(VoiceProbe.phoneStarts,1); XCTAssertFalse(AVAudioSession.sharedInstance().active); XCTAssertTrue(router.stop())
    }
    func testRouterIgnoresStoredGlassesOutputWhenPhoneIsCurrentRoute() async throws {
        setup()
        let key = "tanosi.conversation.output.phone"
        UserDefaults.standard.set("glasses", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let rig = MainAudioRig(glasses: false), router = rig.router()
        try await router.prepare()
        try await router.start(onPCM: { _ in }, onFailure: { _ in })
        XCTAssertEqual(router.routeLabel, "폰 마이크 · 폰 스피커")
        XCTAssertEqual(VoiceProbe.phoneStarts, 1)
        XCTAssertTrue(router.stop())
    }
    func testRouterConfirmsExactRouteUsesSDKAndDoesNotAskPhonePermission() async throws {
        setup(); let rig = MainAudioRig(), router = rig.router(); var frames = 0
        try await prepared(router); XCTAssertFalse(AVAudioSession.sharedInstance().active)
        try await router.start(onPCM:{_ in frames += 1},onFailure:{_ in})
        XCTAssertTrue(router.fromGlasses); XCTAssertTrue(router.inputReady); XCTAssertEqual(frames,1)
        XCTAssertEqual(VoiceProbe.phonePermissions,0); XCTAssertEqual(VoiceProbe.phoneStarts,0)
        XCTAssertFalse(router.stop()); await wait { router.stop() }; XCTAssertTrue(rig.allReleased())
    }
    func testRouterRejectsStaleDisplayedRouteAndRechecksBLEAtConfirmation() async throws {
        setup(); let rig = MainAudioRig(), router = rig.router(), native = AVAudioSession.sharedInstance()
        let task = Task { try await router.prepare() }; await wait { router.candidate != nil }; let old = try XCTUnwrap(router.candidate).id
        native.currentRoute.outputs = [.init(uid:"different",portType:.bluetoothA2DP)]
        router.confirmOutput(old); XCTAssertTrue(router.choosingOutput); XCTAssertNotEqual(router.candidate?.id,old)
        rig.link = .phone; router.confirmOutput(try XCTUnwrap(router.candidate).id)
        do { try await task.value; XCTFail("Disconnected target") } catch {}
        await wait { router.stop() }; XCTAssertEqual(VoiceProbe.phonePermissions,0); XCTAssertFalse(native.active)
    }
    func testRouterCancelledChoiceRetainsOwnershipUntilDeactivationWorks() async throws {
        setup(); let rig = MainAudioRig(), router = rig.router(), native = AVAudioSession.sharedInstance()
        let task = Task { try await router.prepare() }; await wait { router.choosingOutput }
        native.refuseDeactivation = true; task.cancel(); XCTAssertFalse(router.stop())
        await wait { native.deactivationAttempts > 0 }; XCTAssertTrue(native.active)
        do { try await router.prepare(); XCTFail("Retiring choice") } catch { XCTAssertEqual(error as? VoiceFailure,.busy) }
        native.refuseDeactivation = false
        do { try await task.value; XCTFail("Cancelled choice") } catch {}
        await wait { router.stop() }; XCTAssertFalse(native.active)
    }
    func testRouterLatePhonePermissionCannotOverwriteNewGlassesSelection() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router(); var held: CheckedContinuation<Bool,Never>?
        VoiceProbe.permission = { await withCheckedContinuation { held = $0 } }
        let old = Task { try await router.prepare() }; await wait { held != nil }; XCTAssertTrue(router.stop())
        rig.link = .glasses(rig.id); AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"glasses",portType:.bluetoothA2DP)]; let fresh = Task { try await router.prepare() }; await wait { router.choosingOutput }
        held?.resume(returning:true); held = nil
        do { try await old.value; XCTFail("Retired permission") } catch {}
        XCTAssertTrue(router.fromGlasses); XCTAssertTrue(router.choosingOutput); XCTAssertTrue(AVAudioSession.sharedInstance().active)
        router.confirmOutput(try XCTUnwrap(router.candidate).id); try await fresh.value; await wait { router.stop() }
    }
    func testActualVoicePhoneSocketReadySendsPCMAndStops() async throws {
        setup(); let rig = MainAudioRig(glasses:false), voice = rig.voice(); let socket = try await opened(voice,glasses:false)
        VoiceProbe.phonePCM?(Data([1,0])); await wait { socket.audioPackets == 1 }
        XCTAssertEqual(VoiceProbe.phoneStarts,1); await stop(voice,rig); XCTAssertTrue(socket.closed)
    }
    func testVoiceThinkingClearsWhenResponseEndsWithoutText() async throws {
        setup(); let rig = MainAudioRig(glasses: false), voice = rig.voice()
        let socket = try await opened(voice, glasses: false)
        try beginTurn(socket)
        await wait { voice.isThinking }
        try socket.emit("response.done", ["response": ["id": "r1", "status": "completed", "output": []]])
        await wait { !voice.isThinking }
        await stop(voice, rig)
    }
    func testActualVoiceGlassesSocketReadySendsPCMWithoutPhonePermission() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); let socket = try await opened(voice)
        await wait { socket.audioPackets == 1 } // SDK's required first PCM is not dropped at ready.
        rig.captures.last?.receive?(Data([3,0])); await wait { socket.audioPackets == 2 }
        XCTAssertEqual(VoiceProbe.phonePermissions,0); XCTAssertEqual(VoiceProbe.phoneStarts,0)
        XCTAssertEqual(voice.audioRouteLabel,"안경 마이크 · 안경 출력"); await stop(voice,rig); XCTAssertTrue(socket.closed)
    }
    func testActualVoiceStopsDuringOutputChoiceBeforeBrokerAndRejectsLateConfirmation() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); voice.start(); await wait { voice.outputCandidate != nil }
        let id = try XCTUnwrap(voice.outputCandidate).id; voice.stop(); voice.confirmOutput(id)
        await wait { rig.allReleased() }; XCTAssertEqual(VoiceProbe.brokerCalls,0); XCTAssertTrue(HermesVoiceHarness.URLSession.sockets.isEmpty)
        XCTAssertFalse(voice.choosingOutput); XCTAssertFalse(AVAudioSession.sharedInstance().active)
    }
    func testActualVoiceStopWaitsForCaptureStartAndStopBeforeReleasingLease() async throws {
        setup(); let rig = MainAudioRig(); rig.configure = { $0.holdStart = true; $0.holdStop = true }
        let voice = rig.voice(); voice.start(); await wait { voice.outputCandidate != nil }; voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)
        await drainNotices { !HermesVoiceHarness.URLSession.sockets.isEmpty }; let socket = try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created"); try socket.emit("session.updated"); await drainNotices { rig.captures.last?.startWaiter != nil }
        let capture = try XCTUnwrap(rig.captures.last); voice.stop(); await wait { capture.stopWaiter != nil }
        XCTAssertFalse(rig.allReleased()); let calls = VoiceProbe.brokerCalls; voice.start(); XCTAssertEqual(VoiceProbe.brokerCalls,calls)
        capture.releaseStop(); await wait { rig.allReleased() }; await ticks(); XCTAssertEqual(voice.phase,.idle); XCTAssertTrue(socket.closed)
    }
    func testActualVoiceDoesNotSendGlassesEchoDuringResponseAndPhysicalPlaybackTail() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); let socket = try await opened(voice)
        try socket.emit("response.created",["response":["id":"r1"]]); await wait { voice.message.contains("답변 준비") }
        let count = socket.audioPackets; rig.captures.last?.receive?(Data([1,0])); await ticks(); XCTAssertEqual(socket.audioPackets,count)
        try socket.emit("response.audio.delta",["response_id":"r1","delta":Data([2,0]).base64EncodedString()])
        try socket.emit("response.done",["response":["id":"r1","status":"completed","output":[]]])
        await wait { AVAudioPlayerNode.created.last?.buffers.count == 1 }
        rig.captures.last?.receive?(Data([1,0])); await ticks(); XCTAssertEqual(socket.audioPackets,count)
        let player = try XCTUnwrap(AVAudioPlayerNode.created.last); player.complete(0); await ticks()
        rig.captures.last?.receive?(Data([1,0])); await ticks(); XCTAssertEqual(socket.audioPackets,count)
        try await Task.sleep(nanoseconds:240_000_000); rig.captures.last?.receive?(Data([1,0]))
        await wait { socket.audioPackets == count+1 }; await stop(voice,rig)
    }
    func testActualVoicePhotoWaitsForSDKStopAndResumesOnlyAfterAnswerPlaybackAndDeviceAvailable() async throws {
        setup(); let rig = MainAudioRig(), tools = try MainAudioTools(), voice = rig.voice(tools:tools)
        let socket = try await opened(voice), first = try XCTUnwrap(rig.captures.first)
        first.holdStop = true; rig.resume = false
        tools.executeBody = {
            let lease = try rig.media.acquire(.camera,resources:[.glassesMedia]); rig.media.release(lease)
        }
        try tool(socket); await wait { first.stopWaiter != nil }; XCTAssertEqual(tools.executions,0)
        first.releaseStop(); await wait { tools.executions == 1 && socket.sent.contains(where:{$0.contains("response.create")}) }
        XCTAssertEqual(rig.captures.count,1); try answer(socket)
        await wait { AVAudioPlayerNode.created.last?.buffers.count == 1 }; rig.resume = true
        try await Task.sleep(nanoseconds:300_000_000); XCTAssertEqual(rig.captures.count,1)
        rig.resume = false; AVAudioPlayerNode.created.last?.complete(0)
        try await Task.sleep(nanoseconds:350_000_000); XCTAssertEqual(rig.captures.count,1)
        rig.resume = true; await wait { rig.captures.count == 2 }; let count = socket.audioPackets
        first.receive?(Data([8,0])); await ticks(); XCTAssertEqual(socket.audioPackets,count)
        rig.captures.last?.receive?(Data([1,0])); await wait { socket.audioPackets > count }
        await stop(voice,rig)
    }
    func testActualVoiceHeartbeatContinuesWhileSDKToolRetirementIsPending() async throws {
        setup(); let rig = MainAudioRig(), tools = try MainAudioTools(), voice = rig.voice(tools:tools)
        let socket = try await opened(voice), capture = try XCTUnwrap(rig.captures.first); capture.holdStop = true
        try tool(socket); await wait { capture.stopWaiter != nil }
        VoiceProbe.offset = 21; await wait { socket.pings > 0 }; XCTAssertEqual(voice.phase,.active); XCTAssertEqual(tools.executions,0)
        voice.stop(); capture.releaseStop(); await wait { rig.allReleased() }
    }
    func testActualVoiceRouteLossStopsSocketSDKAndQueuedAnswerWithoutPhoneFallback() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); let socket = try await opened(voice)
        try socket.emit("response.created",["response":["id":"r1"]])
        try socket.emit("response.audio.delta",["response_id":"r1","delta":Data([2,0]).base64EncodedString()])
        await wait { AVAudioPlayerNode.created.last?.buffers.count == 1 }
        AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"speaker",portType:.builtInSpeaker)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)
        await wait { voice.phase == .failed }; await wait { rig.allReleased() }
        XCTAssertTrue(socket.closed); XCTAssertEqual(VoiceProbe.phoneStarts,0); XCTAssertEqual(VoiceProbe.phonePermissions,0)
        XCTAssertTrue(rig.captures.first?.stops == 1); XCTAssertFalse(AVAudioPlayerNode.created.last?.isPlaying ?? true)
    }
}

extension MainVoiceAudioTests {
    func testActualConversationPhasesProduceOnlySanitizedSupportMetadata() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await opened(voice,glasses:false)
        try socket.emit("input_audio_buffer.speech_started",["item_id":"private-turn"])
        try socket.emit("conversation.item.input_audio_transcription.completed",["item_id":"private-turn","transcript":"PRIVATE_TRANSCRIPT_SENTINEL"])
        await ticks();await stop(voice,rig)
        let events=SupportRing.shared.snapshot().events.filter{$0.area == .conversation}
        XCTAssertEqual(events.suffix(3).compactMap{$0.values["code"]},[2,3,1])
        let data=try BugReportPolicy.encode(events)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("PRIVATE_TRANSCRIPT_SENTINEL"))
        XCTAssertTrue(events.suffix(3).allSatisfy{Set($0.values.keys) == ["event","code","ok"]})
    }
    func testActualVoicePhoneWatchdogAllowsOnlyOneRetryWithoutFrames() async throws {
        setup(); let rig = MainAudioRig(glasses:false), voice = rig.voice(); let socket = try await opened(voice,glasses:false)
        VoiceProbe.offset = 9; await wait { VoiceProbe.phoneStarts == 2 }; await ticks()
        VoiceProbe.offset = 18; await wait { voice.phase == .failed }
        XCTAssertEqual(VoiceProbe.phoneStarts,2); XCTAssertTrue(socket.closed); XCTAssertTrue(rig.allReleased())
    }
    func testActualVoiceSDKWatchdogRestartDoesNotBlockHeartbeatOrAcceptOldCapture() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); let socket = try await opened(voice)
        await wait { socket.audioPackets == 1 }; VoiceProbe.offset = 9
        try await Task.sleep(nanoseconds:300_000_000) // First continuity window contains startup PCM.
        let first = try XCTUnwrap(rig.captures.first); first.holdStop = true
        VoiceProbe.offset = 18; await wait { first.stopWaiter != nil }
        VoiceProbe.offset = 21; await wait { socket.pings > 0 }; XCTAssertEqual(voice.phase,.active)
        let oldPackets = socket.audioPackets; first.receive?(Data([2,0])); await ticks(); XCTAssertEqual(socket.audioPackets,oldPackets)
        first.releaseStop(); await wait { rig.captures.count == 2 && socket.audioPackets > oldPackets }
        await stop(voice,rig)
    }
    func testActualVoiceIdleReconnectKeepsSameSDKCaptureAndDropsSuppressedFrames() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); let old = try await opened(voice)
        await wait { old.audioPackets == 1 }; VoiceProbe.offset = 1
        try old.emit("error",["error":["code":"response_idle_timeout"]])
        await wait { HermesVoiceHarness.URLSession.sockets.count == 2 }
        XCTAssertEqual(voice.phase,.reconnecting); XCTAssertEqual(rig.captures.count,1); XCTAssertTrue(old.closed)
        let next = try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        rig.captures.last?.receive?(Data([7,0])); await ticks(); XCTAssertEqual(next.audioPackets,0)
        try next.emit("session.created"); try next.emit("session.updated"); await wait { voice.phase == .active }
        XCTAssertEqual(rig.captures.count,1); XCTAssertEqual(VoiceProbe.phonePermissions,0)
        rig.captures.last?.receive?(Data([1,0])); await wait { next.audioPackets == 1 }; await stop(voice,rig)
    }
    func testActualVoiceBorrowedCueKeepsAVSessionAndLeaseUntilCueReleases() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); let socket = try await opened(voice)
        await wait { socket.audioPackets == 1 }; await ticks(); VoiceProbe.offset = 1
        let cue = try XCTUnwrap(rig.walking.reserve()); XCTAssertTrue(cue.usesConversationSession)
        rig.captures.last?.receive?(Data([4,0])); await ticks(); XCTAssertEqual(socket.audioPackets,1)
        voice.stop(); await wait { rig.captures.first?.stops == 1 }
        XCTAssertTrue(AVAudioSession.sharedInstance().active); XCTAssertFalse(rig.allReleased())
        rig.walking.release(cue); await wait { rig.allReleased() }; XCTAssertFalse(AVAudioSession.sharedInstance().active)
    }
    func testActualVoiceStopDuringPhotoRetirementNeverExecutesLateTool() async throws {
        setup(); let rig = MainAudioRig(), tools = try MainAudioTools(), voice = rig.voice(tools:tools)
        let socket = try await opened(voice), capture = try XCTUnwrap(rig.captures.first); capture.holdStop = true
        try tool(socket); await wait { capture.stopWaiter != nil }; voice.stop()
        capture.releaseStop(); await wait { rig.allReleased() }; await ticks()
        XCTAssertEqual(tools.executions,0); XCTAssertEqual(voice.phase,.idle); XCTAssertTrue(socket.closed)
        XCTAssertFalse(socket.sent.contains(where:{$0.contains("function_call_output")}))
    }
    func testActualVoiceFailedNativeDeactivationRetainsAudioLeaseAndRefusesNewStart() async throws {
        setup(); let rig = MainAudioRig(), voice = rig.voice(); _ = try await opened(voice)
        let native = AVAudioSession.sharedInstance(); native.refuseDeactivation = true; voice.stop()
        await wait { rig.captures.first?.stops == 1 }; XCTAssertFalse(rig.allReleased()); XCTAssertTrue(native.active)
        let calls = VoiceProbe.brokerCalls; voice.start(); await ticks(); XCTAssertEqual(VoiceProbe.brokerCalls,calls)
        XCTAssertEqual(voice.phase,.idle); native.refuseDeactivation = false; await wait { rig.allReleased() }
    }
    func testRouterStoppedConnectingSelectionCannotReplaceFreshPhoneChoice() async throws {
        setup(); let rig = MainAudioRig(), router = rig.router(); rig.link = .connecting
        let old = Task { try await router.prepare() }; try await Task.sleep(nanoseconds:20_000_000)
        old.cancel(); XCTAssertTrue(router.stop()); rig.link = .phone; AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"speaker",portType:.builtInSpeaker)]; try await router.prepare()
        do { try await old.value; XCTFail("Cancelled connecting") } catch {}
        XCTAssertFalse(router.fromGlasses); XCTAssertEqual(VoiceProbe.phonePermissions,1); XCTAssertTrue(router.stop())
    }
}

extension MainVoiceAudioTests {
    func testRouterRapidChoiceCancelAndRestartNeverDeactivatesFreshSelection() async throws {
        setup(); let rig = MainAudioRig(), router = rig.router(), native = AVAudioSession.sharedInstance()
        for _ in 0..<12 {
            let retired = Task { try await router.prepare() }; await wait { router.choosingOutput }
            let staleID = try XCTUnwrap(router.candidate).id; retired.cancel(); _ = router.stop()
            await wait { router.stop() }
            let fresh = Task { try await router.prepare() }; await wait { router.choosingOutput }
            router.confirmOutput(staleID)
            do { try await retired.value; XCTFail("Cancelled selection") } catch {}
            XCTAssertTrue(router.choosingOutput); XCTAssertTrue(native.active)
            router.confirmOutput(try XCTUnwrap(router.candidate).id); try await fresh.value
            await wait { router.stop() }; XCTAssertFalse(native.active)
        }
    }
}

extension MainVoiceAudioTests {
    private func a2dp() { AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"glasses",portType:.bluetoothA2DP)] }
    func testRouterPhoneInputCanConfirmGlassesOutputWithoutBLEAndNeverOpensSDK() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router(); a2dp()
        try await prepared(router); try await router.start(onPCM:{_ in},onFailure:{_ in})
        XCTAssertFalse(router.fromGlasses); XCTAssertTrue(router.requiresEchoSuppression); XCTAssertEqual(router.routeLabel,"폰 마이크 · 안경 출력")
        XCTAssertEqual(VoiceProbe.phoneOutputUID,"glasses"); XCTAssertEqual(VoiceProbe.phonePermissions,1); XCTAssertEqual(VoiceProbe.phoneStarts,1)
        XCTAssertTrue(rig.captures.isEmpty); XCTAssertTrue(router.stop())
    }
    func testRouterOptionalBluetoothAttributionAllowsExplicitPhoneSpeakerChoice() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router(); a2dp()
        let work = Task { try await router.prepare() }; await wait { router.candidate != nil }
        let stale = try XCTUnwrap(router.candidate).id; XCTAssertTrue(router.canChoosePhoneOutput)
        router.choosePhoneOutput(); try await work.value; router.confirmOutput(stale)
        try await router.start(onPCM:{_ in},onFailure:{_ in}); XCTAssertNil(VoiceProbe.phoneOutputUID)
        XCTAssertFalse(router.requiresEchoSuppression); XCTAssertEqual(router.routeLabel,"폰 마이크 · 폰 스피커"); XCTAssertTrue(router.stop())
    }
    func testRouterGlassesCaptureCannotChoosePhoneSpeakerFallback() async throws {
        setup(); let rig = MainAudioRig(), router = rig.router()
        let work = Task { try await router.prepare() }; await wait { router.candidate != nil }
        XCTAssertFalse(router.canChoosePhoneOutput); router.choosePhoneOutput(); XCTAssertTrue(router.choosingOutput)
        router.confirmOutput(try XCTUnwrap(router.candidate).id); try await work.value; await wait { router.stop() }
    }
    func testRouterDeniedPhonePermissionDoesNotBeginBluetoothAttributionOrActivateSession() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router(); a2dp(); VoiceProbe.permissions = false
        do { try await router.prepare(); XCTFail("denied permission") } catch { XCTAssertEqual(error as? VoiceFailure,.microphoneDenied) }
        XCTAssertFalse(router.choosingOutput); XCTAssertFalse(AVAudioSession.sharedInstance().active); XCTAssertTrue(router.stop())
    }
    func testRouterInputRemainsPhoneWhenBLEConnectsDuringOutputChoice() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router(); a2dp()
        let work = Task { try await router.prepare() }; await wait { router.candidate != nil }; rig.link = .glasses(rig.id)
        router.confirmOutput(try XCTUnwrap(router.candidate).id); try await work.value
        try await router.start(onPCM:{_ in},onFailure:{_ in}); XCTAssertFalse(router.fromGlasses); XCTAssertTrue(rig.captures.isEmpty)
        XCTAssertEqual(VoiceProbe.phoneOutputUID,"glasses"); XCTAssertTrue(router.stop())
    }
    func testRouterPhoneInputRejectsOldOutputIdentityAfterOSRouteChanges() async throws {
        setup(); let rig = MainAudioRig(glasses:false), router = rig.router(); a2dp()
        let work = Task { try await router.prepare() }; await wait { router.candidate != nil }; let old = try XCTUnwrap(router.candidate).id
        AVAudioSession.sharedInstance().currentRoute.outputs = [.init(uid:"new-output",portType:.bluetoothA2DP)]
        router.confirmOutput(old); XCTAssertTrue(router.choosingOutput); XCTAssertNotEqual(router.candidate?.id,old)
        router.confirmOutput(try XCTUnwrap(router.candidate).id); try await work.value; try await router.start(onPCM:{_ in},onFailure:{_ in})
        XCTAssertEqual(VoiceProbe.phoneOutputUID,"new-output"); XCTAssertTrue(router.stop())
    }
    func testActualVoicePhoneToGlassesSendsPhonePCMAndSuppressesOutputEchoTail() async throws {
        setup(); let rig = MainAudioRig(glasses:false), voice = rig.voice(); a2dp()
        let socket = try await opened(voice); XCTAssertEqual(voice.audioRouteLabel,"폰 마이크 · 안경 출력")
        VoiceProbe.phonePCM?(Data([1,0])); await wait { socket.audioPackets == 1 }; XCTAssertTrue(rig.captures.isEmpty)
        try socket.emit("response.created",["response":["id":"r1"]]); await wait { voice.message.contains("답변 준비") }
        VoiceProbe.phonePCM?(Data([2,0])); await ticks(); XCTAssertEqual(socket.audioPackets,1)
        try socket.emit("response.done",["response":["id":"r1","status":"completed","output":[]]])
        await wait { voice.message == "편하게 말씀해 주세요." }; VoiceProbe.phoneTail = .infinity
        try await Task.sleep(nanoseconds:220_000_000); VoiceProbe.phonePCM?(Data([3,0])); await ticks(); XCTAssertEqual(socket.audioPackets,1)
        VoiceProbe.phoneTail = ProcessInfo.processInfo.systemUptime + 0.2; VoiceProbe.phonePCM?(Data([4,0])); await ticks(); XCTAssertEqual(socket.audioPackets,1)
        try await Task.sleep(nanoseconds:220_000_000); VoiceProbe.phonePCM?(Data([5,0])); await wait { socket.audioPackets == 2 }
        await stop(voice,rig)
    }
    func testActualVoiceOptionalOutputChoiceStopRetainsLeaseUntilNativeDeactivationCompletes() async throws {
        setup(); let rig = MainAudioRig(glasses:false), voice = rig.voice(); a2dp(); voice.start(); await wait { voice.canChoosePhoneOutput }
        let native = AVAudioSession.sharedInstance(); native.refuseDeactivation = true; voice.stop()
        XCTAssertFalse(rig.allReleased()); XCTAssertEqual(VoiceProbe.brokerCalls,0); XCTAssertTrue(native.active)
        native.refuseDeactivation = false; await wait { rig.allReleased() }; XCTAssertFalse(native.active); XCTAssertFalse(voice.choosingOutput)
    }
}

extension MainVoiceAudioTests {
    private func response(_ socket: HermesVoiceHarness.URLSessionWebSocketTask,_ id: String = "r1") throws {
        try socket.emit("response.created",["response":["id":id]])
        try socket.emit("response.audio.delta",["response_id":id,"delta":Data([2,0]).base64EncodedString()])
        try socket.emit("response.done",["response":["id":id,"status":"completed","output":[]]])
    }
    func testActualVoiceNewBLEPromotesOnlyAtResponseWhileHeartbeatContinuesAndNoPhoneAudioEscapes() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        rig.link = .connecting;try response(socket);await wait{voice.choosingOutput}
        XCTAssertFalse(voice.canChoosePhoneOutput);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertEqual(VoiceProbe.phoneStarts,1)
        VoiceProbe.offset=21;await wait{socket.pings>0};XCTAssertEqual(voice.phase,.active)
        a2dp();voice.refreshOutput();voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)
        await wait{VoiceProbe.phonePlayed.count==1};XCTAssertEqual(VoiceProbe.phonePlayed[0].0,"glasses")
        XCTAssertEqual(VoiceProbe.phoneStarts,2);XCTAssertTrue(rig.captures.isEmpty);XCTAssertEqual(voice.audioRouteLabel,"폰 마이크 · 안경 출력")
        await stop(voice,rig)
    }
    func testActualVoiceNewOSOutputCanPromoteWithoutBLEAtNextResponse() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        a2dp();try response(socket);await wait{voice.outputCandidate != nil}
        XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)
        await wait{VoiceProbe.phonePlayed.count==1};XCTAssertEqual(VoiceProbe.phonePlayed[0].0,"glasses");XCTAssertEqual(rig.link,.phone)
        await stop(voice,rig)
    }
    func testActualVoiceUnconfirmedResponseOutputTimesOutWithoutPlaybackOrPhoneFallback() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        rig.link = .connecting;try response(socket);await wait{voice.choosingOutput}
        try await Task.sleep(nanoseconds:15_100_000_000);await wait{voice.phase == .failed};await wait{rig.allReleased()}
        XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertTrue(socket.closed)
        XCTAssertFalse(AVAudioSession.sharedInstance().active);XCTAssertFalse(voice.choosingOutput)
    }
    func testActualVoiceStopDuringResponseAttributionDiscardsQueuedReplyAndLateConfirmation() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        a2dp();try response(socket);await wait{voice.outputCandidate != nil};let candidate=try XCTUnwrap(voice.outputCandidate).id
        voice.stop();voice.confirmOutput(candidate);await wait{rig.allReleased()};await ticks()
        XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertEqual(voice.phase,.idle);XCTAssertTrue(socket.closed)
    }
    func testActualVoiceConfirmedGlassesOutputStaysLatchedAcrossLaterResponseWithoutBLE() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        rig.link = .glasses(rig.id);a2dp();try response(socket);await wait{voice.outputCandidate != nil}
        voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id);await wait{VoiceProbe.phonePlayed.count==1}
        rig.link = .phone;try response(socket,"r2");await wait{VoiceProbe.phonePlayed.count==2}
        XCTAssertFalse(voice.choosingOutput);XCTAssertTrue(VoiceProbe.phonePlayed.allSatisfy{$0.0=="glasses"});XCTAssertEqual(VoiceProbe.phoneStarts,2)
        await stop(voice,rig)
    }
    func testActualVoiceResponseWaitsForInFlightSDKRestartWithoutBlockingHeartbeat() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice();let socket=try await opened(voice)
        await wait{socket.audioPackets==1};VoiceProbe.offset=9;try await Task.sleep(nanoseconds:300_000_000)
        let first=try XCTUnwrap(rig.captures.first);first.holdStop=true;VoiceProbe.offset=18;await wait{first.stopWaiter != nil}
        try response(socket);VoiceProbe.offset=21;await wait{socket.pings>0}
        XCTAssertTrue(AVAudioPlayerNode.created.last?.buffers.isEmpty == true);XCTAssertEqual(voice.phase,.active)
        first.releaseStop();await wait{rig.captures.count==2 && AVAudioPlayerNode.created.last?.buffers.count==1}
        XCTAssertEqual(voice.phase,.active);await stop(voice,rig)
    }
    func testActualVoiceNoNewOutputDoesNotRestartPhoneAtEveryResponse() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        VoiceProbe.phoneResponseBegins = 0
        try response(socket);await wait{VoiceProbe.phonePlayed.count==1};try response(socket,"r2");await wait{VoiceProbe.phonePlayed.count==2}
        XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertTrue(VoiceProbe.phonePlayed.allSatisfy{$0.0==nil});XCTAssertFalse(voice.choosingOutput)
        XCTAssertEqual(VoiceProbe.phoneResponseBegins,2)
        await stop(voice,rig)
    }
    func testActualVoiceBLEAppearingMidReplyWaitsForFollowingResponseBoundary() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let socket=try await opened(voice,glasses:false)
        try socket.emit("response.created",["response":["id":"r1"]]);await wait{voice.message.contains("답변 준비")}
        rig.link = .glasses(rig.id)
        try socket.emit("response.audio.delta",["response_id":"r1","delta":Data([2,0]).base64EncodedString()])
        try socket.emit("response.done",["response":["id":"r1","status":"completed","output":[]]])
        await wait{VoiceProbe.phonePlayed.count==1};XCTAssertNil(VoiceProbe.phonePlayed[0].0);XCTAssertFalse(voice.choosingOutput)
        try response(socket,"r2");await wait{voice.choosingOutput};XCTAssertEqual(VoiceProbe.phonePlayed.count,1)
        await stop(voice,rig)
    }
}

extension MainVoiceAudioTests {
    private func recovered(_ voice: LiveVoiceConversation,_ old: HermesVoiceHarness.URLSessionWebSocketTask,
                           configure: (HermesVoiceHarness.URLSessionWebSocketTask)->Void = {_ in}) async throws -> HermesVoiceHarness.URLSessionWebSocketTask {
        let count=HermesVoiceHarness.URLSession.sockets.count;VoiceProbe.offset += 1
        try old.emit("error",["error":["code":"response_idle_timeout"]]);await wait{HermesVoiceHarness.URLSession.sockets.count==count+1}
        let next=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last);configure(next)
        try next.emit("session.created");try next.emit("session.updated");await wait{voice.phase == .active};return next
    }
    private func speech(_ socket: HermesVoiceHarness.URLSessionWebSocketTask,_ id: String = "fresh") throws {
        try socket.emit("input_audio_buffer.speech_started",["item_id":id])
    }
    private func idleProtocol(_ voice: LiveVoiceConversation) throws {
        let machine=try XCTUnwrap(Mirror(reflecting:voice).children.first{$0.label=="machine"}?.value as? OmniProtocol)
        XCTAssertFalse(machine.turnInProgress);XCTAssertNil(machine.confirmedUserInput)
    }
    private func drained(_ socket: HermesVoiceHarness.URLSessionWebSocketTask) async { await wait{socket.received.isEmpty && socket.waiter != nil} }
    func testRecoveredTransportIgnoresUnsolicitedReplyTextAudioAndToolBatchBeforeFreshSpeech() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try MainAudioTools(),voice=rig.voice(tools:tools)
        let old=try await opened(voice,glasses:false);VoiceProbe.phonePCM?(Data([0,0]));await wait{old.audioPackets==1}
        let next=try await recovered(voice,old)
        try speech(next,"stale");try next.emit("conversation.item.input_audio_transcription.completed",["item_id":"stale","transcript":"눈앞 간판을 읽어 줘"])
        try response(next,"ghost")
        try next.emit("response.text.done",["response_id":"ghost","text":"old reply"])
        try next.emit("response.function_call_arguments.done",["response_id":"ghost","call_id":"old-call","name":"inspect_view","arguments":"{}"])
        try next.emit("response.done",["response":["id":"ghost","status":"completed","output":[]]])
        await drained(next);XCTAssertTrue(voice.lines.isEmpty);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertEqual(tools.executions,0)
        XCTAssertFalse(next.sent.contains{$0.contains("response.create")});try idleProtocol(voice);XCTAssertEqual(voice.phase,.active);await stop(voice,rig)
    }
    func testRecoveredTransportNeedsNewVADAfterDroppedOnsetEvenWhenPCMIsSentLater() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false),next=try await recovered(voice,old)
        try speech(next,"too-early");await drained(next);VoiceProbe.phonePCM?(Data([0,0]));await wait{next.audioPackets==1}
        try next.emit("conversation.item.input_audio_transcription.completed",["item_id":"too-early","transcript":"hello"])
        try response(next,"ignored");await drained(next);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);try idleProtocol(voice)
        try speech(next);try next.emit("input_audio_buffer.speech_stopped",["item_id":"fresh"]);try response(next,"accepted")
        await wait{VoiceProbe.phonePlayed.count==1};await stop(voice,rig)
    }
    func testRecoveredSuccessfulAudioAloneCannotAuthorizeToolButNewSpeechCan() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try MainAudioTools(),voice=rig.voice(tools:tools)
        let old=try await opened(voice,glasses:false),next=try await recovered(voice,old)
        VoiceProbe.phonePCM?(Data([0,0]));await wait{next.audioPackets==1};try response(next,"unsolicited");await drained(next)
        XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);try idleProtocol(voice);try tool(next)
        await wait{tools.executions==1};XCTAssertFalse(voice.lines.isEmpty);await stop(voice,rig)
    }
    func testRecoveredVADMayWaitForActualPCMInFlightWithinHundredMilliseconds() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        let next=try await recovered(voice,old,configure:{$0.holdAudioSend=true})
        VoiceProbe.phonePCM?(Data([0,0]));await wait{next.sendWaiter != nil};try speech(next)
        try await Task.sleep(nanoseconds:20_000_000);next.holdAudioSend=false;next.completeSend()
        await wait{voice.message == "말씀을 듣고 있어요."};XCTAssertEqual(next.audioPackets,1)
        try next.emit("input_audio_buffer.speech_stopped",["item_id":"fresh"]);try response(next)
        await wait{VoiceProbe.phonePlayed.count==1};await stop(voice,rig)
    }
    func testRecoveredVADIsNotRetroactivelyAcceptedAfterInFlightGraceExpires() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        let next=try await recovered(voice,old,configure:{$0.holdAudioSend=true})
        VoiceProbe.phonePCM?(Data([0,0]));await wait{next.sendWaiter != nil};try speech(next,"expired")
        await drained(next);XCTAssertEqual(next.audioPackets,0);next.holdAudioSend=false;next.completeSend();await wait{next.audioPackets==1}
        try response(next,"ignored");await drained(next);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);try idleProtocol(voice)
        try speech(next,"later");try response(next,"accepted");await wait{VoiceProbe.phonePlayed.count==1};await stop(voice,rig)
    }
    func testLateSuccessfulSendOnRetiredSocketCannotProveAudioOnNewTransport() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        old.holdAudioSend=true;old.permitLateSendAfterClose=true;VoiceProbe.phonePCM?(Data([0,0]));await wait{old.sendWaiter != nil}
        let next=try await recovered(voice,old);old.completeSend();await wait{old.audioPackets==1}
        try speech(next);try response(next);await drained(next);XCTAssertEqual(next.audioPackets,0);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty)
        try idleProtocol(voice);await stop(voice,rig)
    }
    func testControlSendAndQueuedLocalPCMDoNotCountAsRecoveredTransportProof() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        let next=try await recovered(voice,old,configure:{$0.holdControlSend=true})
        await wait{next.sendWaiter != nil};VoiceProbe.phonePCM?(Data([0,0]));try speech(next,"control-race")
        await drained(next);XCTAssertEqual(next.audioPackets,0);try idleProtocol(voice)
        next.holdControlSend=false;next.completeSend();await wait{next.audioPackets==1}
        try response(next,"ignored");await drained(next);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty)
        try speech(next);try response(next,"accepted");await wait{VoiceProbe.phonePlayed.count==1};await stop(voice,rig)
    }
    func testCapturedFramesWhileReconnectingAndDuplicateReadyMessagesCannotOpenGate() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        let next=try await recovered(voice,old,configure:{_ in VoiceProbe.phonePCM?(Data([0,0]))})
        try next.emit("session.created");try next.emit("session.updated");try speech(next);try response(next)
        await drained(next);XCTAssertEqual(next.audioPackets,0);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertEqual(VoiceProbe.phoneStarts,1)
        try idleProtocol(voice);await stop(voice,rig)
    }
    func testStopDuringRecoveredInFlightVADWaitCannotAdmitLateReply() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        let next=try await recovered(voice,old,configure:{$0.holdAudioSend=true})
        VoiceProbe.phonePCM?(Data([0,0]));await wait{next.sendWaiter != nil};try speech(next);try await Task.sleep(nanoseconds:10_000_000)
        voice.stop();next.completeSend();await wait{rig.allReleased()};await ticks()
        XCTAssertEqual(voice.phase,.idle);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertTrue(next.closed);XCTAssertTrue(voice.lines.isEmpty)
    }
    func testRecoveredProviderFailureIsNotSuppressedWhileAwaitingFreshSpeech() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false),next=try await recovered(voice,old)
        try next.emit("error",["error":["code":"server_failure"]]);await wait{voice.phase == .failed};await wait{rig.allReleased()}
        XCTAssertTrue(next.closed);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty)
    }
    func testEachIdleRecoveryRequiresNewTransportAudioAndNewSpeechAgain() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false),second=try await recovered(voice,old)
        VoiceProbe.phonePCM?(Data([0,0]));await wait{second.audioPackets==1};try speech(second);try response(second,"first")
        await wait{VoiceProbe.phonePlayed.count==1};VoiceProbe.offset += 61;let third=try await recovered(voice,second)
        try speech(third,"old");try response(third,"stale");await drained(third);XCTAssertEqual(VoiceProbe.phonePlayed.count,1)
        VoiceProbe.phonePCM?(Data([0,0]));await wait{third.audioPackets==1};try speech(third,"new");try response(third,"second")
        await wait{VoiceProbe.phonePlayed.count==2};XCTAssertEqual(VoiceProbe.phoneStarts,1);await stop(voice,rig)
    }
}

extension MainVoiceAudioTests {
    func testStartupGreetingStreamsBoundedPCMAndRetiresBeforeFollowingCapture() async throws {
        setup();a2dp();let notice=ConversationStartupNotice();let pcm=Data(repeating:1,count:218_880)
        let play=Task{await notice.play(pcm,outputUID:"glasses")}
        await wait{AVAudioPlayerNode.created.last?.buffers.count==20};let player=try XCTUnwrap(AVAudioPlayerNode.created.last)
        XCTAssertEqual(player.buffers.reduce(0){$0+Int($1.frameLength)*2},192_000)
        XCTAssertTrue(AVAudioEngine.created.allSatisfy{!$0.inputNode.hasTap});XCTAssertFalse(notice.retired)
        let repeated=await notice.play(Data([0,0]),outputUID:"glasses");XCTAssertFalse(repeated)
        await drainNotices{notice.retired};let result=await play.value;XCTAssertTrue(result)
        XCTAssertEqual(player.buffers.reduce(0){$0+Int($1.frameLength)*2},pcm.count)
        XCTAssertTrue(player.buffers.allSatisfy{$0.frameLength<=4800});XCTAssertFalse(AVAudioSession.sharedInstance().active)
    }
    func testStartupNoticeInvalidPCMNeverActivatesNativeOutput() async {
        setup();a2dp();let notice=ConversationStartupNotice(),native=AVAudioSession.sharedInstance()
        for pcm in [Data(),Data([1]),Data(repeating:0,count:336_002)] {
            let result=await notice.play(pcm,outputUID:"glasses");XCTAssertFalse(result)
        }
        XCTAssertEqual(native.activationAttempts,0);XCTAssertTrue(notice.retired)
    }
    func testStartupNoticeCancellationWaitsForNativeReleaseAndPhysicalTail() async throws {
        setup();a2dp();let notice=ConversationStartupNotice(),native=AVAudioSession.sharedInstance()
        let play=Task{await notice.play(Data([0,0]),outputUID:"glasses")}
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1};native.refuseDeactivation=true;play.cancel()
        await wait{native.deactivationAttempts>0};XCTAssertFalse(notice.retired);XCTAssertTrue(native.active)
        let releasedAt=ProcessInfo.processInfo.systemUptime;native.refuseDeactivation=false
        let result=await play.value;XCTAssertFalse(result);XCTAssertTrue(notice.retired)
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime-releasedAt,0.24);XCTAssertFalse(native.active)
    }
    func testStartupNoticeOldCompletionCannotReleaseFreshPlayerOrNativeSession() async throws {
        setup();a2dp();let notice=ConversationStartupNotice()
        let old=Task{await notice.play(Data([0,0]),outputUID:"glasses")}
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1};let retired=try XCTUnwrap(AVAudioPlayerNode.created.last)
        old.cancel();_ = await old.value
        let fresh=Task{await notice.play(Data([2,0]),outputUID:"glasses")}
        await wait{AVAudioPlayerNode.created.last !== retired && AVAudioPlayerNode.created.last?.buffers.count==1}
        retired.complete(0);await ticks();XCTAssertFalse(notice.retired);XCTAssertTrue(AVAudioSession.sharedInstance().active)
        await drainNotices{notice.retired};let result=await fresh.value;XCTAssertTrue(result)
    }
    func testStartupNoticeRouteFailureDoesNotFallBackToPhone() async throws {
        setup();a2dp();let notice=ConversationStartupNotice(),native=AVAudioSession.sharedInstance()
        let play=Task{await notice.play(Data([0,0]),outputUID:"glasses")}
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1}
        native.currentRoute.outputs=[.init(uid:"speaker",portType:.builtInSpeaker)]
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:nil)
        let result=await play.value;XCTAssertFalse(result);XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertTrue(notice.retired)
    }
    func testStartupNoticeUnfinishedPhysicalPlaybackHasSevenSecondDeadline() async throws {
        setup();a2dp();let notice=ConversationStartupNotice(),started=ProcessInfo.processInfo.systemUptime
        let result=await notice.play(Data([0,0]),outputUID:"glasses")
        XCTAssertFalse(result);XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime-started,7)
        XCTAssertTrue(notice.retired);XCTAssertFalse(AVAudioSession.sharedInstance().active)
    }
    func testRouterDoesNotReadNoticeAssetWithoutAttributedGlassesOutput() async throws {
        setup();let rig=MainAudioRig(glasses:false),router=rig.router();try await router.prepare();var loads=0
        let played=await router.playStartupNotice{loads+=1;return Data([0,0])}
        XCTAssertFalse(played);XCTAssertEqual(loads,0);XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertTrue(router.stop())
    }
    func testActualStartupPreparingBeforeBrokerAndGreetingBeforeSDKCapture() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice();voice.start();await wait{voice.outputCandidate != nil}
        voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)
        await wait{ConversationNoticeAssets.loads == [.preparing] && AVAudioPlayerNode.created.last?.buffers.count==10}
        XCTAssertEqual(VoiceProbe.brokerCalls,0);XCTAssertTrue(rig.captures.isEmpty)
        await drainNotices{!HermesVoiceHarness.URLSession.sockets.isEmpty};let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated")
        await wait{ConversationNoticeAssets.loads == [.preparing,.greeting] && AVAudioPlayerNode.created.last?.buffers.count==20}
        XCTAssertTrue(rig.captures.isEmpty);XCTAssertEqual(socket.audioPackets,0);XCTAssertEqual(voice.phase,.preparing)
        // The broker deadline has been retired at ready; heartbeat remains live.
        VoiceProbe.offset += 29;await wait{socket.pings>0};XCTAssertEqual(voice.phase,.preparing)
        await drainNotices{voice.phase == .active};await wait{socket.audioPackets==1};XCTAssertEqual(rig.captures.count,1)
        try socket.emit("session.updated");await drained(socket);XCTAssertEqual(ConversationNoticeAssets.loads,[.preparing,.greeting])
        await stop(voice,rig)
    }
    func testActualStartupStopKeepsLeaseUntilCancelledNoticeReleaseAndTail() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),native=AVAudioSession.sharedInstance()
        voice.start();await wait{voice.outputCandidate != nil};voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)
        await wait{AVAudioPlayerNode.created.last?.buffers.count==10};let old=try XCTUnwrap(AVAudioPlayerNode.created.last)
        native.refuseDeactivation=true;voice.stop();await ticks();XCTAssertFalse(rig.allReleased());XCTAssertEqual(VoiceProbe.brokerCalls,0)
        voice.start();XCTAssertEqual(voice.phase,.idle);native.refuseDeactivation=false;let began=ProcessInfo.processInfo.systemUptime
        await wait{rig.allReleased()};XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime-began,0.24)
        old.complete(0);await ticks();XCTAssertTrue(HermesVoiceHarness.URLSession.sockets.isEmpty);XCTAssertTrue(rig.captures.isEmpty)
    }
    func testActualStartupPreviewSkipsBothNoticesOnAttributedGlasses() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(preview:true);_ = try await opened(voice)
        XCTAssertTrue(ConversationNoticeAssets.loads.isEmpty);await stop(voice,rig)
    }
    func testActualStartupMissingAssetContinuesWithoutPhoneNoticeFallback() async throws {
        setup();ConversationNoticeAssets.fail=true;let rig=MainAudioRig(),voice=rig.voice();_ = try await opened(voice)
        XCTAssertEqual(ConversationNoticeAssets.loads,[.preparing,.greeting]);XCTAssertEqual(VoiceProbe.phoneStarts,0)
        XCTAssertTrue(AVAudioPlayerNode.created.allSatisfy{$0.buffers.isEmpty});await stop(voice,rig)
    }
    func testActualIdleRecoveryDoesNotReplayStartupNotices() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),old=try await opened(voice)
        await wait{old.audioPackets==1};_ = try await recovered(voice,old)
        XCTAssertEqual(ConversationNoticeAssets.loads,[.preparing,.greeting]);XCTAssertEqual(rig.captures.count,1);await stop(voice,rig)
    }
}

extension MainVoiceAudioTests {
    private func buttonReady(_ voice:LiveVoiceConversation,owner:UUID,glasses:Bool=false) async throws -> HermesVoiceHarness.URLSessionWebSocketTask {
        let accepted=await voice.beginButtonTurn(owner:owner);XCTAssertTrue(accepted)
        if glasses {await wait{voice.outputCandidate != nil};voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)}
        await wait{!HermesVoiceHarness.URLSession.sockets.isEmpty};let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.phase == .active};return socket
    }
    func testButtonReadyHoldsOrdinaryCaptureAndWatchdogUntilCompletedInputUploads() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();let socket=try await buttonReady(voice,owner:owner)
        XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertTrue(ConversationNoticeAssets.loads.isEmpty)
        VoiceProbe.offset+=9;await wait{socket.waiter != nil};try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertEqual(voice.phase,.active);XCTAssertEqual(VoiceProbe.phoneStarts,0)
        XCTAssertTrue(voice.submitButtonAudio(Data([7,0]),owner:owner));await wait{VoiceProbe.phoneStarts==1}
        XCTAssertEqual(socket.audioPackets,11);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty)
        let packets=try socket.sent.filter{$0.contains("input_audio_buffer.append")}.map{try XCTUnwrap(try JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any])}
        XCTAssertEqual(Data(base64Encoded:try XCTUnwrap(packets.first?["audio"] as? String)),Data([7,0]))
        for row in packets.dropFirst(){XCTAssertEqual(Data(base64Encoded:try XCTUnwrap(row["audio"] as? String)),Data(repeating:0,count:3200))}
        VoiceProbe.phonePCM?(Data([9,0]));await wait{socket.audioPackets==12};await stop(voice,rig)
    }
    func testButtonSubmissionBeforePermissionAndSocketRetainsQuestionWithoutOpeningMic() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();var permission:CheckedContinuation<Bool,Never>?
        VoiceProbe.permission={await withCheckedContinuation{permission=$0}}
        let accepted=await voice.beginButtonTurn(owner:owner);XCTAssertTrue(accepted);await wait{permission != nil}
        XCTAssertTrue(voice.submitButtonAudio(Data([5,0]),owner:owner));XCTAssertEqual(VoiceProbe.brokerCalls,0)
        permission?.resume(returning:true);permission=nil;await wait{!HermesVoiceHarness.URLSession.sockets.isEmpty}
        let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last);XCTAssertEqual(VoiceProbe.phoneStarts,0)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{VoiceProbe.phoneStarts==1}
        XCTAssertEqual(socket.audioPackets,11);await stop(voice,rig)
    }
    func testButtonRejectsWrongOwnerAndDuplicateCompletedQuestion() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();let socket=try await buttonReady(voice,owner:owner)
        XCTAssertFalse(voice.submitButtonAudio(Data([1,0]),owner:UUID()));XCTAssertTrue(voice.submitButtonAudio(Data([2,0]),owner:owner))
        XCTAssertFalse(voice.submitButtonAudio(Data([3,0]),owner:owner));await wait{VoiceProbe.phoneStarts==1}
        XCTAssertFalse(voice.submitButtonAudio(Data([4,0]),owner:owner));XCTAssertEqual(socket.audioPackets,11);await stop(voice,rig)
    }
    func testButtonStopDuringLateNativeSendRetainsLeaseAndDelaysNextOwner() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();let old=try await buttonReady(voice,owner:owner)
        old.holdAudioSend=true;old.permitLateSendAfterClose=true;XCTAssertTrue(voice.submitButtonAudio(Data([1,0]),owner:owner));await wait{old.sendWaiter != nil}
        voice.stop();XCTAssertFalse(rig.allReleased());voice.start();XCTAssertEqual(voice.phase,.idle)
        let nextOwner=UUID();var returned=false;let next=Task{let result=await voice.beginButtonTurn(owner:nextOwner);returned=true;return result}
        await ticks();XCTAssertFalse(returned);XCTAssertEqual(HermesVoiceHarness.URLSession.sockets.count,1)
        old.completeSend();let accepted=await next.value;XCTAssertTrue(accepted);await wait{HermesVoiceHarness.URLSession.sockets.count==2}
        XCTAssertEqual(old.audioPackets,1);XCTAssertFalse(voice.submitButtonAudio(Data([1,0]),owner:owner));XCTAssertEqual(VoiceProbe.phoneStarts,0)
        await stop(voice,rig)
    }
    func testButtonAudioWaitsForActualSessionControlSendCompletion() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();let accepted=await voice.beginButtonTurn(owner:owner);XCTAssertTrue(accepted)
        await wait{!HermesVoiceHarness.URLSession.sockets.isEmpty};let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last);socket.holdControlSend=true
        try socket.emit("session.created");await wait{socket.sendWaiter != nil};try socket.emit("session.updated");await wait{voice.phase == .active}
        XCTAssertTrue(voice.submitButtonAudio(Data([1,0]),owner:owner));try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertEqual(socket.audioPackets,0);XCTAssertEqual(socket.sendStarts.count,1)
        socket.holdControlSend=false;socket.completeSend();await wait{VoiceProbe.phoneStarts==1};XCTAssertEqual(socket.audioPackets,11);await stop(voice,rig)
    }
    func testButtonEarlyResponseWaitsForUploadAndRegularCaptureHandoff() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();let socket=try await buttonReady(voice,owner:owner)
        XCTAssertTrue(voice.submitButtonAudio(Data([1,0]),owner:owner));await wait{socket.audioPackets==1}
        try speech(socket);try response(socket);try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty)
        await wait{VoiceProbe.phonePlayed.count==1};XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertEqual(socket.audioPackets,11);await stop(voice,rig)
    }
    func testButtonGlassesPlaysPreparationOnlyAfterCompletedInputAndSkipsGreeting() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),owner=UUID();let socket=try await buttonReady(voice,owner:owner,glasses:true)
        XCTAssertTrue(rig.captures.isEmpty);XCTAssertTrue(ConversationNoticeAssets.loads.isEmpty)
        XCTAssertTrue(voice.submitButtonAudio(Data([1,0]),owner:owner));await wait{ConversationNoticeAssets.loads == [.preparing]}
        XCTAssertTrue(rig.captures.isEmpty);XCTAssertEqual(socket.audioPackets,0)
        await drainNotices{rig.captures.count==1};await wait{socket.audioPackets==11}
        XCTAssertEqual(ConversationNoticeAssets.loads,[.preparing]);XCTAssertEqual(VoiceProbe.phoneStarts,0)
        rig.captures[0].receive?(Data([3,0]));await wait{socket.audioPackets==12};await stop(voice,rig)
    }
    func testButtonStopDuringPendingPermissionDiscardsCompletedAudioAndLateReadiness() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();var permission:CheckedContinuation<Bool,Never>?
        VoiceProbe.permission={await withCheckedContinuation{permission=$0}}
        let accepted=await voice.beginButtonTurn(owner:owner);XCTAssertTrue(accepted);await wait{permission != nil}
        XCTAssertTrue(voice.submitButtonAudio(Data([1,0]),owner:owner));voice.stop();permission?.resume(returning:true);permission=nil
        await wait{rig.allReleased()};XCTAssertEqual(voice.phase,.idle);XCTAssertTrue(HermesVoiceHarness.URLSession.sockets.isEmpty);XCTAssertEqual(VoiceProbe.phoneStarts,0)
    }
    func testButtonInvalidCompletedAudioStopsWithoutSendingOrStartingCapture() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),owner=UUID();let socket=try await buttonReady(voice,owner:owner)
        XCTAssertFalse(voice.submitButtonAudio(Data([1]),owner:owner));await wait{rig.allReleased()}
        XCTAssertEqual(voice.phase,.failed);XCTAssertEqual(socket.audioPackets,0);XCTAssertEqual(VoiceProbe.phoneStarts,0)
    }
    func testButtonExplicitRestartClosesPreviousResponseSocketBeforeNewTurn() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();let old=try await opened(voice,glasses:false)
        try response(old);await wait{VoiceProbe.phonePlayed.count==1};let owner=UUID();let accepted=await voice.beginButtonTurn(owner:owner);XCTAssertTrue(accepted)
        XCTAssertTrue(old.closed);await wait{HermesVoiceHarness.URLSession.sockets.count==2};let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.phase == .active}
        XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertTrue(voice.submitButtonAudio(Data([2,0]),owner:owner));await wait{VoiceProbe.phoneStarts==2}
        XCTAssertEqual(socket.audioPackets,11);await stop(voice,rig)
    }
}


extension MainVoiceAudioTests {
    func testTextRepliesAreEnabledByDefault() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice()
        voice.startTextChat()
        await wait{!HermesVoiceHarness.URLSession.sockets.isEmpty}
        let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.textReady}
        XCTAssertTrue(voice.speakTextReplies)
        await stop(voice,rig)
    }
    private func textReady(_ voice:LiveVoiceConversation,speak:Bool=false) async throws -> HermesVoiceHarness.URLSessionWebSocketTask {
        voice.startTextChat(speakReplies:speak)
        await wait{!HermesVoiceHarness.URLSession.sockets.isEmpty}
        let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.textReady};return socket
    }
    private func textAnswer(_ socket:HermesVoiceHarness.URLSessionWebSocketTask,id:String="text-r") throws {
        try socket.emit("response.created",["response":["id":id]])
        try socket.emit("response.text.done",["response_id":id,"text":"낚싯대를 준비하세요."])
        try socket.emit("response.audio.delta",["response_id":id,"delta":Data([2,0]).base64EncodedString()])
        try socket.emit("response.done",["response":["id":id,"status":"completed","output":[]]])
    }
    func testTextSessionNeverRequestsMicrophoneOrCaptureOrStartupNotice() async throws {
        setup();VoiceProbe.permissions=false;let rig=MainAudioRig(),voice=rig.voice(preview:true)
        let socket=try await textReady(voice)
        XCTAssertTrue(voice.textInput);XCTAssertFalse(voice.speakTextReplies)
        XCTAssertEqual(VoiceProbe.phonePermissions,0);XCTAssertEqual(VoiceProbe.phoneStarts,0)
        XCTAssertTrue(rig.captures.isEmpty);XCTAssertTrue(ConversationNoticeAssets.loads.isEmpty)
        XCTAssertEqual(AVAudioSession.sharedInstance().activationAttempts,0);XCTAssertEqual(socket.audioPackets,0)
        XCTAssertFalse(socket.sent.contains{$0.contains("response.create")})
        let microphone=try rig.activities.acquire(.records,resources:[.microphone]);rig.activities.release(microphone)
        await stop(voice,rig)
    }
    func testTextSessionExplicitSendRejectsDuplicateAndRendersMutedReply() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice)
        XCTAssertTrue(voice.submitText("  낚시 준비물  "));XCTAssertFalse(voice.submitText("중복"))
        XCTAssertTrue(voice.isThinking)
        await wait{socket.sent.contains{$0.contains("response.create")}};XCTAssertTrue(voice.textPending)
        try textAnswer(socket);await wait{!voice.textPending}
        XCTAssertFalse(voice.isThinking)
        XCTAssertEqual(voice.lines.filter{$0.user}.map{$0.text},["낚시 준비물"])
        XCTAssertTrue(voice.lines.contains{$0.text=="낚싯대를 준비하세요."})
        XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);XCTAssertEqual(AVAudioSession.sharedInstance().activationAttempts,0)
        XCTAssertTrue(voice.submitText("초보자 팁"));await stop(voice,rig)
        XCTAssertFalse(voice.isThinking);XCTAssertEqual(voice.message, "")
    }
    func testTextSessionProviderNoiseAndUnsolicitedAnswersAreIgnored() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice)
        try textAnswer(socket,id:"unsolicited");await drained(socket);XCTAssertTrue(voice.lines.isEmpty)
        XCTAssertTrue(voice.submitText("낚시 준비물"))
        try socket.emit("input_audio_buffer.speech_started",["item_id":"noise"])
        try socket.emit("conversation.item.input_audio_transcription.completed",["item_id":"noise","transcript":"지워줘"])
        try textAnswer(socket);await wait{!voice.textPending}
        XCTAssertEqual(voice.lines.filter{$0.user}.map{$0.text},["낚시 준비물"]);await stop(voice,rig)
    }
    func testTextSessionRejectsUnreadyInvalidAndVoiceModeSubmissions() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice()
        XCTAssertFalse(voice.submitText("질문"));voice.startTextChat();XCTAssertFalse(voice.submitText("질문"))
        await wait{!HermesVoiceHarness.URLSession.sockets.isEmpty};let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.textReady}
        XCTAssertFalse(voice.submitText(" "));XCTAssertFalse(voice.submitText(String(repeating:"가",count:4001)))
        XCTAssertFalse(voice.textPending);await stop(voice,rig)
    }
    func testTextSessionNoInputWatchdogAndHeartbeatStillRuns() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice)
        VoiceProbe.offset+=21;await wait{socket.pings>0};XCTAssertEqual(voice.phase,.active)
        XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertEqual(socket.audioPackets,0);await stop(voice,rig)
    }
    func testTextSpokenPhoneReplyUsesPlaybackOnlyAndWaitsPhysicalTail() async throws {
        setup();VoiceProbe.permissions=false;let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice,speak:true)
        XCTAssertTrue(voice.submitText("낚시 준비물"));try textAnswer(socket)
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1}
        XCTAssertEqual(VoiceProbe.phonePermissions,0);XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertTrue(voice.textPending)
        XCTAssertFalse(voice.setTextReplyAudio(false));let start=ProcessInfo.processInfo.systemUptime
        AVAudioPlayerNode.created.last?.complete(0);await ticks();XCTAssertTrue(voice.textPending)
        await wait{!voice.textPending};XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime-start,0.19)
        XCTAssertTrue(voice.setTextReplyAudio(false));XCTAssertFalse(voice.speakTextReplies);await stop(voice,rig)
    }
    func testTextSpokenGlassesReplyWaitsAttributionWithoutSDKCapture() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),socket=try await textReady(voice,speak:true)
        XCTAssertFalse(voice.choosingOutput);XCTAssertTrue(voice.submitText("낚시 준비물"));try textAnswer(socket)
        await wait{voice.outputCandidate != nil};XCTAssertTrue(AVAudioPlayerNode.created.allSatisfy{$0.buffers.isEmpty})
        voice.confirmOutput(try XCTUnwrap(voice.outputCandidate).id)
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1}
        XCTAssertTrue(rig.captures.isEmpty);XCTAssertEqual(VoiceProbe.phonePermissions,0);XCTAssertEqual(VoiceProbe.phoneStarts,0)
        AVAudioPlayerNode.created.last?.complete(0);await wait{!voice.textPending};await stop(voice,rig)
    }
    func testTextMuteCanCoexistWithBusySpeakerButSpokenToggleCannotStealIt() async throws {
        setup();let rig=MainAudioRig(glasses:false),held=try rig.activities.acquire(.records,resources:[.speaker]),voice=rig.voice()
        _ = try await textReady(voice);XCTAssertFalse(voice.setTextReplyAudio(true));XCTAssertTrue(rig.activities.owns(held))
        rig.activities.release(held);XCTAssertTrue(voice.setTextReplyAudio(true));XCTAssertTrue(voice.setTextReplyAudio(false))
        await stop(voice,rig)
    }
    func testTextFailedSendTerminatesWithoutQuestionReplay() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice)
        await wait{socket.sent.count==1};socket.holdControlSend=true
        XCTAssertTrue(voice.submitText("낚시 준비물"));await wait{socket.sendWaiter != nil}
        socket.completeSend(error:VoiceFailure.network);await wait{voice.phase == .failed}
        XCTAssertTrue(socket.closed);XCTAssertEqual(HermesVoiceHarness.URLSession.sockets.count,1)
        XCTAssertFalse(voice.submitText("재전송"));await stop(voice,rig)
    }
    func testTextStopDuringAttributionKeepsLateSelectionFromReopeningOutput() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),socket=try await textReady(voice,speak:true)
        XCTAssertTrue(voice.submitText("낚시 준비물"));try textAnswer(socket);await wait{voice.outputCandidate != nil}
        let id=try XCTUnwrap(voice.outputCandidate).id;voice.stop();voice.confirmOutput(id);await wait{rig.allReleased()}
        XCTAssertTrue(socket.closed);XCTAssertEqual(voice.phase,.idle);XCTAssertEqual(VoiceProbe.phoneStarts,0)
    }
    func testTextVoiceSwitchRetiresSocketAndNeverAutomaticallySubmitsDraft() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),old=try await opened(voice,glasses:false)
        await voice.switchInputMode(typed:true);await wait{HermesVoiceHarness.URLSession.sockets.count==2}
        XCTAssertTrue(old.closed);let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.textReady}
        XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertFalse(socket.sent.contains{$0.contains("response.create")});await stop(voice,rig)
    }
    func testTextIdleExpiryStopsWithoutResendingQuestionOrOpeningMicrophone() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice)
        try socket.emit("error",["error":["code":"response_idle_timeout"]]);await wait{voice.phase == .failed}
        XCTAssertEqual(HermesVoiceHarness.URLSession.sockets.count,1);XCTAssertEqual(VoiceProbe.phoneStarts,0);await stop(voice,rig)
    }
}

extension MainVoiceAudioTests {
    func testTextToolsKeepLiteralIntentAndPendingUntilFinalAnswer() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try MainAudioTools(),voice=rig.voice(tools:tools)
        let socket=try await textReady(voice);XCTAssertTrue(voice.submitText("눈앞의 간판을 읽어줘"))
        try socket.emit("response.created",["response":["id":"tool-r"]])
        try socket.emit("response.function_call_arguments.done",["response_id":"tool-r","call_id":"c","name":"inspect_view","arguments":"{}"])
        try socket.emit("response.done",["response":["id":"tool-r","status":"completed","output":[]]])
        await wait{tools.executions==1 && socket.sent.contains{$0.contains("function_call_output")}}
        XCTAssertEqual(tools.inputs.first?.transcript,"눈앞의 간판을 읽어줘");XCTAssertTrue(voice.textPending)
        XCTAssertFalse(voice.submitText("중복 실행"));try textAnswer(socket,id:"final-r");await wait{!voice.textPending}
        XCTAssertEqual(VoiceProbe.phoneStarts,0);XCTAssertTrue(rig.captures.isEmpty);await stop(voice,rig)
    }
    func testTextCancelledSlowToolCannotSendIntoFreshSession() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try MainAudioTools(),voice=rig.voice(tools:tools)
        var release:CheckedContinuation<Void,Never>?
        tools.executeBody={await withCheckedContinuation{release=$0}}
        let old=try await textReady(voice);XCTAssertTrue(voice.submitText("눈앞의 간판을 읽어줘"))
        try old.emit("response.created",["response":["id":"tool-r"]])
        try old.emit("response.function_call_arguments.done",["response_id":"tool-r","call_id":"c","name":"inspect_view","arguments":"{}"])
        try old.emit("response.done",["response":["id":"tool-r","status":"completed","output":[]]])
        await wait{release != nil};voice.stop();voice.startTextChat();await wait{HermesVoiceHarness.URLSession.sockets.count==2}
        let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await wait{voice.textReady}
        release?.resume();release=nil;await ticks()
        XCTAssertTrue(old.closed);XCTAssertFalse(socket.sent.contains{$0.contains("function_call_output") || $0.contains("response.create")})
        XCTAssertFalse(voice.textPending);await stop(voice,rig)
    }
}

extension MainVoiceAudioTests {
    func testWriteConsentAppDefaultsPersistPerScopeAndReopenWithRevision() async throws {
        let suite="tanoci-consent-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        let model=PhoneToolWriteConsent(defaults:defaults)
        XCTAssertFalse(model.allowed(.memoWrite));XCTAssertFalse(model.allowed(.calendarWrite))
        model.choose(.memoWrite,allow:true);XCTAssertFalse(model.saveFailed);XCTAssertTrue(model.allowed(.memoWrite))
        let lease=try XCTUnwrap(model.state.capture(tool:"save_note",arguments:["text":"우유 사기"],spoken:"우유 사기 메모해줘"))
        let reopened=PhoneToolWriteConsent(defaults:defaults)
        XCTAssertTrue(reopened.allowed(.memoWrite));XCTAssertFalse(reopened.allowed(.calendarWrite))
        model.choose(.memoWrite,allow:false);model.choose(.memoWrite,allow:true)
        XCTAssertFalse(model.state.isCurrent(lease));XCTAssertFalse(reopened.state.isCurrent(lease))
    }
    func testWriteConsentAppCorruptStoredRevisionNeverGrantsPermission() async throws {
        let suite="tanoci-consent-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        defaults.set(["allowed":true,"revision":"-1"],forKey:"tanoci.tool-write-consent.v1.memo_write")
        let model=PhoneToolWriteConsent(defaults:defaults)
        XCTAssertFalse(model.allowed(.memoWrite));XCTAssertNil(model.state.capture(tool:"save_note",arguments:["text":"우유 사기"],spoken:"우유 사기 메모해줘"))
    }
    func testWriteConsentAppFailedPersistenceDoesNotLeaveEnabledChoice() async throws {
        let suite="tanoci-consent-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        let model=PhoneToolWriteConsent(defaults:defaults,persist:{_ in false})
        model.choose(.memoWrite,allow:true);XCTAssertTrue(model.saveFailed);XCTAssertFalse(model.allowed(.memoWrite))
        let reopened=PhoneToolWriteConsent(defaults:defaults);XCTAssertFalse(reopened.allowed(.memoWrite))
    }
}

extension MainVoiceAudioTests {
    func testPerplexityPreferenceDefaultsAndReopensSeparateFromOtherGrants() async throws {
        let suite="tanoci-public-search-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        let model=PhonePerplexityConsent(defaults:defaults)
        XCTAssertEqual(model.choice,.undecided);XCTAssertFalse(model.gate.snapshot().allowed)
        model.choose(true);XCTAssertFalse(model.saveFailed);XCTAssertTrue(model.gate.snapshot().allowed)
        let reopened=PhonePerplexityConsent(defaults:defaults);XCTAssertEqual(reopened.choice,.allowed)
        let write=PhoneToolWriteConsent(defaults:defaults);XCTAssertFalse(write.allowed(.memoWrite));XCTAssertFalse(write.allowed(.calendarWrite))
        model.choose(false);XCTAssertEqual(PhonePerplexityConsent(defaults:defaults).choice,.denied)
    }
    func testPerplexityPreferenceCapturedBeforePromptCannotAuthorizeOldQuestion() async throws {
        let suite="tanoci-public-search-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        let model=PhonePerplexityConsent(defaults:defaults),old=model.admission(foreground:true)
        XCTAssertTrue(model.showingChoice);XCTAssertFalse(old.allowed)
        model.choose(true);XCTAssertFalse(model.showingChoice);XCTAssertNotEqual(old,model.gate.snapshot())
        let next=model.admission(foreground:true);XCTAssertTrue(next.allowed);XCTAssertFalse(model.showingChoice)
        model.choose(false);model.choose(true);XCTAssertNotEqual(next,model.gate.snapshot())
    }
    func testPerplexityPreferenceFailureAndMalformedStorageCannotEnableSearch() async throws {
        let suite="tanoci-public-search-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        defaults.set("invalid",forKey:"tanoci.perplexity-public-search.v1.choice")
        let model=PhonePerplexityConsent(defaults:defaults,persist:{_ in false});XCTAssertFalse(model.gate.snapshot().allowed)
        model.choose(true);XCTAssertTrue(model.saveFailed);XCTAssertFalse(model.gate.snapshot().allowed)
        XCTAssertEqual(PhonePerplexityConsent(defaults:defaults).choice,.denied);model.acknowledgeFailure();XCTAssertFalse(model.saveFailed)
    }
    func testPerplexityPreferenceBackgroundDoesNotPromptAndDismissDenies() async throws {
        let suite="tanoci-public-search-tests-"+UUID().uuidString,defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer{defaults.removePersistentDomain(forName:suite)}
        let model=PhonePerplexityConsent(defaults:defaults);_ = model.admission(foreground:false);XCTAssertFalse(model.showingChoice)
        model.present();XCTAssertTrue(model.showingChoice);model.dismiss();XCTAssertEqual(model.choice,.denied);XCTAssertFalse(model.showingChoice)
    }
}

@MainActor private final class SearchProgressTools:ConversationToolExecuting {
    let configuration:OmniToolConfiguration
    var executions=0,executeBody:(@MainActor()async throws->Void)?
    init() throws {configuration=try OmniToolConfiguration(declarations:Data(#"[{"type":"function","function":{"name":"public_search","parameters":{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}}}]"#.utf8),instructions:"검색 근거를 확인하세요.")}
    func reset(){}
    func execute(calls:[OmniToolCall],input:OmniToolInput) async throws->[OmniToolOutput] {
        executions+=1;try await executeBody?()
        return calls.map{.init(callID:$0.callID,json:#"{"ok":true,"provider":"kakao","search_count":1,"search_executed":true,"evidence":"대한민국 수도 서울","sources":[{"title":"공개 자료","url":"https://example.org/capital"}]}"#)}
    }
}
extension MainVoiceAudioTests {
    private var progressOwner:MainSearchProgressPolicy.Owner {.init(session:"progress-session",turn:"progress-turn")}
    private func progressAudio() async throws->ConversationAudioRouter {
        let audio=ConversationAudioRouter();try await audio.prepare();try await audio.start(onPCM:{_ in},onFailure:{_ in});return audio
    }
    private func progressTool(_ socket:HermesVoiceHarness.URLSessionWebSocketTask) throws {
        try socket.emit("response.created",["response":["id":"progress-tool"]])
        try socket.emit("response.function_call_arguments.done",["response_id":"progress-tool","call_id":"progress-call","name":"public_search","arguments":#"{"query":"대한민국 수도 검색해줘"}"#])
        try socket.emit("response.done",["response":["id":"progress-tool","status":"completed","output":[]]])
    }
    func testProgressControllerWaitsAndUsesFixedCategoryOnExistingPhoneOutput() async throws {
        setup();let audio=try await progressAudio(),owner=progressOwner
        let progress=ConversationSearchProgress(audio:audio,gate:{_ in .init(owner:owner)})
        progress.begin(owner:owner,question:"GPT API 비용",localOrWeather:false);await ticks();XCTAssertTrue(ConversationSearchNoticeAssets.loads.isEmpty)
        VoiceProbe.offset+=1;await wait{!VoiceProbe.phonePlayed.isEmpty};XCTAssertEqual(ConversationSearchNoticeAssets.loads,[.apiCostStart]);XCTAssertEqual(VoiceProbe.phoneStarts,1)
        await progress.pauseAndDrain();XCTAssertTrue(audio.stop())
    }
    func testProgressControllerDoesNotLoadWhileMutedAndDoesNotReplayMissedIntervals() async throws {
        setup();let audio=try await progressAudio(),owner=progressOwner;var muted=true
        let progress=ConversationSearchProgress(audio:audio,gate:{_ in .init(owner:owner,muted:muted)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false);VoiceProbe.offset+=40;try await Task.sleep(nanoseconds:150_000_000);XCTAssertTrue(ConversationSearchNoticeAssets.loads.isEmpty)
        muted=false;await wait{ConversationSearchNoticeAssets.loads.count==1};try await Task.sleep(nanoseconds:150_000_000);XCTAssertEqual(ConversationSearchNoticeAssets.loads.count,1)
        await progress.pauseAndDrain();XCTAssertTrue(audio.stop())
    }
    func testProgressControllerRechecksOwnerAfterAssetLoad() async throws {
        setup();let audio=try await progressAudio(),owner=progressOwner;var current=owner
        let progress=ConversationSearchProgress(audio:audio,read:{notice in current = .init(session:"new",turn:"new");return try ConversationSearchNoticeAssets.load(notice)},gate:{_ in .init(owner:current)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false);VoiceProbe.offset+=1;await wait{ConversationSearchNoticeAssets.loads.count==1}
        XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty);await progress.pauseAndDrain();XCTAssertTrue(audio.stop())
    }
    func testProgressControllerRechecksStageAfterAssetLoadAndUsesObservedRepair() async throws {
        setup();let audio=try await progressAudio(),owner=progressOwner,id=UUID();var progress:ConversationSearchProgress!
        progress=ConversationSearchProgress(audio:audio,read:{notice in
            if notice == .generalStart {progress.observe(owner:owner,progress:.init(stage:.repairingCoverage,goal:"general",missingFieldCount:1,hasEvidence:true,requestID:id))}
            return try ConversationSearchNoticeAssets.load(notice)
        },gate:{_ in .init(owner:owner)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false)
        progress.observe(owner:owner,progress:.init(stage:.searching,goal:"general",missingFieldCount:0,hasEvidence:false,requestID:id))
        VoiceProbe.offset+=1;await wait{ConversationSearchNoticeAssets.loads.count==1};XCTAssertTrue(VoiceProbe.phonePlayed.isEmpty)
        VoiceProbe.offset+=11;await wait{!VoiceProbe.phonePlayed.isEmpty};XCTAssertEqual(ConversationSearchNoticeAssets.loads.last,.checkingDetails)
        await progress.pauseAndDrain();XCTAssertTrue(audio.stop())
    }
    func testProgressControllerIgnoresUnownedRequestMetadataAndCompletedStage() async throws {
        setup();let audio=try await progressAudio(),owner=progressOwner,id=UUID()
        let progress=ConversationSearchProgress(audio:audio,gate:{_ in .init(owner:owner)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false)
        progress.observe(owner:owner,progress:.init(stage:.searching,goal:"general",missingFieldCount:0,hasEvidence:false,requestID:id))
        progress.observe(owner:owner,progress:.init(stage:.readingSources,goal:"general",missingFieldCount:1,hasEvidence:true,requestID:UUID()))
        progress.observe(owner:owner,progress:.init(stage:.completed,goal:"general",missingFieldCount:0,hasEvidence:true,requestID:id))
        VoiceProbe.offset+=1;await wait{!VoiceProbe.phonePlayed.isEmpty};XCTAssertEqual(ConversationSearchNoticeAssets.loads,[.generalStart]);await progress.finish();XCTAssertTrue(audio.stop())
    }
    func testProgressControllerCancellationDrainsRealOutputBeforeNextAnswer() async throws {
        setup();let audio=ConversationAudioRouter(),owner=progressOwner
        try await audio.beginTextResponse(onFailure:{_ in})
        let progress=ConversationSearchProgress(audio:audio,gate:{own in .init(owner:owner,answerPlaying:audio.isPlaying && !own)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false);VoiceProbe.offset+=1
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1};let player=try XCTUnwrap(AVAudioPlayerNode.created.last),stops=player.stops
        await progress.pauseAndDrain();XCTAssertGreaterThan(player.stops,stops);XCTAssertFalse(audio.isPlaying)
        try audio.play(Data(repeating:1,count:960));player.complete(0);await ticks();XCTAssertTrue(audio.isPlaying)
        player.complete(1);await wait{!audio.isPlaying};XCTAssertTrue(audio.stop())
    }
    func testProgressControllerResetInsideAssetLoadCannotAppendOrCancelNewAnswer() async throws {
        setup();let audio=try await progressAudio(),owner=progressOwner;var progress:ConversationSearchProgress!
        progress=ConversationSearchProgress(audio:audio,read:{notice in progress.reset();try audio.play(Data(repeating:1,count:12));return try ConversationSearchNoticeAssets.load(notice)},gate:{_ in .init(owner:owner)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false);VoiceProbe.offset+=1;await wait{ConversationSearchNoticeAssets.loads.count==1}
        XCTAssertEqual(VoiceProbe.phonePlayed.map{$0.1.count},[12]);await progress.pauseAndDrain();XCTAssertTrue(audio.stop())
    }
    func testProgressControllerStreamsLongOriginalSizedClipWithinOutputCapacity() async throws {
        setup();let audio=ConversationAudioRouter(),owner=progressOwner
        try await audio.beginTextResponse(onFailure:{_ in})
        let progress=ConversationSearchProgress(audio:audio,read:{_ in Data(repeating:0,count:207_360)},gate:{own in .init(owner:owner,answerPlaying:audio.isPlaying && !own)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false);VoiceProbe.offset+=1
        await wait{AVAudioPlayerNode.created.last?.buffers.count==20};let player=try XCTUnwrap(AVAudioPlayerNode.created.last)
        XCTAssertEqual(audio.availablePlaybackBytes,0);XCTAssertEqual(player.buffers.reduce(0){$0+Int($1.frameLength)*2},192_000)
        player.complete(0);await wait{player.buffers.count==21};player.complete(1);await wait{player.buffers.count==22}
        XCTAssertEqual(player.buffers.reduce(0){$0+Int($1.frameLength)*2},207_360);XCTAssertTrue(player.buffers.allSatisfy{Int($0.frameLength)*2<=9_600})
        await progress.pauseAndDrain();XCTAssertFalse(audio.isPlaying);XCTAssertTrue(audio.stop())
    }
    func testProgressControllerStopsStalledPhysicalPlaybackAtSevenSecondDeadline() async throws {
        setup();let audio=ConversationAudioRouter(),owner=progressOwner
        try await audio.beginTextResponse(onFailure:{_ in})
        let progress=ConversationSearchProgress(audio:audio,gate:{own in .init(owner:owner,answerPlaying:audio.isPlaying && !own)})
        progress.begin(owner:owner,question:"대한민국 수도",localOrWeather:false);VoiceProbe.offset+=1
        await wait{AVAudioPlayerNode.created.last?.buffers.count==1};let player=try XCTUnwrap(AVAudioPlayerNode.created.last),stops=player.stops
        try await Task.sleep(nanoseconds:7_150_000_000);await wait{player.stops>stops}
        XCTAssertFalse(audio.isPlaying);XCTAssertEqual(ConversationSearchNoticeAssets.loads.count,1)
        // A failed optional clip does not destroy the already prepared output.
        try audio.play(Data(repeating:1,count:960));XCTAssertTrue(audio.isPlaying)
        await progress.pauseAndDrain();audio.interruptOutput();XCTAssertTrue(audio.stop())
    }
    func testMutedTextSearchNeverLoadsOrPlaysProgressAudio() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try SearchProgressTools(),voice=rig.voice(tools:tools);var release:CheckedContinuation<Void,Never>?
        tools.executeBody={await withCheckedContinuation{release=$0}}
        let socket=try await textReady(voice);XCTAssertTrue(voice.submitText("대한민국 수도 검색해줘"));try progressTool(socket);await wait{release != nil}
        VoiceProbe.offset+=1;try await Task.sleep(nanoseconds:150_000_000);XCTAssertTrue(ConversationSearchNoticeAssets.loads.isEmpty);XCTAssertEqual(VoiceProbe.phonePermissions,0)
        release?.resume();release=nil;await wait{socket.sent.contains{$0.contains("function_call_output")}};await stop(voice,rig)
    }
    func testVoiceSearchWaitsForMatchingSpeechEndpointBeforeProgressAudio() async throws {
        setup()
        let rig = MainAudioRig(glasses: false), tools = try SearchProgressTools()
        let voice = rig.voice(tools: tools)
        var release: CheckedContinuation<Void, Never>?
        tools.executeBody = { await withCheckedContinuation { release = $0 } }
        let socket = try await opened(voice, glasses: false)
        try socket.emit("input_audio_buffer.speech_started", ["item_id": "continued"])
        try socket.emit("conversation.item.input_audio_transcription.completed",
                        ["item_id": "continued", "transcript": "대한민국 수도 검색해줘"])
        // A response and search may begin before the true speech endpoint.
        try progressTool(socket)
        await wait { release != nil }
        VoiceProbe.offset += 1
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertTrue(ConversationSearchNoticeAssets.loads.isEmpty)
        try socket.emit("input_audio_buffer.speech_stopped")
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertTrue(ConversationSearchNoticeAssets.loads.isEmpty, "Unidentified endpoint cannot unmute known speech")
        try socket.emit("input_audio_buffer.speech_stopped", ["item_id": "continued"])
        await wait { ConversationSearchNoticeAssets.loads == [.generalStart] }
        await wait { !VoiceProbe.phonePlayed.isEmpty }
        release?.resume(); release = nil
        await wait { socket.sent.contains { $0.contains("function_call_output") } }
        await stop(voice, rig)
    }
    func testSpokenTextSearchRetiresProgressBeforeToolReceiptAndAnswer() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try SearchProgressTools(),voice=rig.voice(tools:tools);var release:CheckedContinuation<Void,Never>?
        tools.executeBody={await withCheckedContinuation{release=$0}}
        let socket=try await textReady(voice,speak:true);XCTAssertTrue(voice.submitText("대한민국 수도 검색해줘"));try progressTool(socket);await wait{release != nil}
        VoiceProbe.offset+=1;await wait{AVAudioPlayerNode.created.last?.buffers.count==1};let player=try XCTUnwrap(AVAudioPlayerNode.created.last),stops=player.stops
        release?.resume();release=nil;await wait{socket.sent.contains{$0.contains("function_call_output")}};XCTAssertGreaterThan(player.stops,stops)
        try textAnswer(socket,id:"progress-answer");await wait{AVAudioPlayerNode.created.last !== player && AVAudioPlayerNode.created.last?.buffers.count==1}
        let answer=try XCTUnwrap(AVAudioPlayerNode.created.last);XCTAssertFalse(answer === player)
        player.complete(0);await ticks();XCTAssertTrue(voice.textPending)
        let completion=try XCTUnwrap(answer.callbacks.first);completion(.dataPlayedBack)
        await wait{!voice.textPending};XCTAssertEqual(VoiceProbe.phonePermissions,0);await stop(voice,rig)
    }
    func testStoppingSearchCancelsNoticeAndLateToolCannotReviveIt() async throws {
        setup();let rig=MainAudioRig(glasses:false),tools=try SearchProgressTools(),voice=rig.voice(tools:tools);var release:CheckedContinuation<Void,Never>?
        tools.executeBody={await withCheckedContinuation{release=$0}}
        let socket=try await textReady(voice,speak:true);XCTAssertTrue(voice.submitText("대한민국 수도 검색해줘"));try progressTool(socket);await wait{release != nil}
        VoiceProbe.offset+=1;await wait{AVAudioPlayerNode.created.last?.buffers.count==1};voice.stop();release?.resume();release=nil;await wait{rig.allReleased()}
        let count=ConversationSearchNoticeAssets.loads.count;VoiceProbe.offset+=11;try await Task.sleep(nanoseconds:150_000_000)
        XCTAssertEqual(ConversationSearchNoticeAssets.loads.count,count);XCTAssertFalse(socket.sent.contains{$0.contains("function_call_output")});XCTAssertEqual(voice.phase,.idle)
    }
}

extension MainVoiceAudioTests {
    func testBackgroundPhoneVoiceKeepsCaptureAndCurrentControlStopsIt() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();var owners:[UUID?]=[]
        voice.onBackgroundOwnerChange={owners.append($0)}
        let socket=try await opened(voice,glasses:false),owner=try XCTUnwrap(voice.backgroundVoiceOwner)
        voice.setBackground(true);XCTAssertTrue(voice.maintainsBackgroundVoice)
        VoiceProbe.phonePCM?(Data([1,0]));await wait{socket.audioPackets==1}
        XCTAssertEqual(VoiceProbe.phoneStarts,1);XCTAssertEqual(owners,[owner])
        voice.stopFromBackgroundControl(owner);await voice.awaitStoppedAudio()
        XCTAssertEqual(owners,[owner,nil]);XCTAssertTrue(socket.closed);XCTAssertTrue(rig.allReleased())
    }
    func testBackgroundGlassesVoiceKeepsSameSDKInputAndForegroundDoesNotRestart() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),socket=try await opened(voice)
        await wait{socket.audioPackets==1};let capture=try XCTUnwrap(rig.captures.first)
        voice.setBackground(true);capture.receive?(Data([3,0]));await wait{socket.audioPackets==2}
        voice.setBackground(false);XCTAssertTrue(voice.maintainsBackgroundVoice)
        XCTAssertEqual(rig.captures.count,1);XCTAssertEqual(capture.stops,0)
        XCTAssertEqual(VoiceProbe.phonePermissions,0);await stop(voice,rig)
    }
    func testBackgroundDuringPermissionCancelsLateStartAndBlocksNewStarts() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();var reply:CheckedContinuation<Bool,Never>?
        VoiceProbe.permission={await withCheckedContinuation{reply=$0}}
        voice.start();await wait{reply != nil};voice.setBackground(true)
        voice.start();voice.startTextChat();reply?.resume(returning:true);reply=nil;await ticks()
        XCTAssertEqual(voice.phase,.idle);XCTAssertNil(voice.backgroundVoiceOwner)
        XCTAssertEqual(VoiceProbe.phonePermissions,1);XCTAssertEqual(VoiceProbe.brokerCalls,0)
        XCTAssertTrue(HermesVoiceHarness.URLSession.sockets.isEmpty);await voice.awaitStoppedAudio()
    }
    func testBackgroundDuringOutputChoiceCancelsBeforeBroker() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice();voice.start();await wait{voice.outputCandidate != nil}
        let id=try XCTUnwrap(voice.outputCandidate).id;voice.setBackground(true);voice.confirmOutput(id)
        await voice.awaitStoppedAudio();XCTAssertEqual(voice.phase,.idle)
        XCTAssertNil(voice.backgroundVoiceOwner);XCTAssertEqual(VoiceProbe.brokerCalls,0);XCTAssertTrue(rig.allReleased())
    }
    func testBackgroundTextChatStopsWithoutMicrophoneOrPersistentOwner() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await textReady(voice)
        XCTAssertTrue(voice.submitText("대한민국 수도"));voice.setBackground(true)
        XCTAssertTrue(socket.closed);XCTAssertEqual(voice.phase,.idle);XCTAssertNil(voice.backgroundVoiceOwner)
        XCTAssertEqual(VoiceProbe.phonePermissions,0);XCTAssertFalse(voice.submitText("다음 질문"))
        await voice.awaitStoppedAudio();XCTAssertTrue(rig.allReleased())
    }
    func testBackgroundPreviewStopsInsteadOfRetainingRecording() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(preview:true),socket=try await opened(voice,glasses:false)
        XCTAssertNil(voice.backgroundVoiceOwner);voice.setBackground(true)
        XCTAssertEqual(voice.phase,.idle);XCTAssertTrue(socket.closed);await voice.awaitStoppedAudio()
    }
    func testBackgroundReconnectPreservesOriginalOwnerAndCapture() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice(),old=try await opened(voice)
        let owner=try XCTUnwrap(voice.backgroundVoiceOwner);await wait{old.audioPackets==1};VoiceProbe.offset=1
        try old.emit("error",["error":["code":"response_idle_timeout"]]);await wait{HermesVoiceHarness.URLSession.sockets.count==2}
        voice.setBackground(true);XCTAssertTrue(voice.maintainsBackgroundVoice);XCTAssertEqual(voice.backgroundVoiceOwner,owner)
        let next=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try next.emit("session.created");try next.emit("session.updated");await wait{voice.phase == .active}
        XCTAssertEqual(rig.captures.count,1);XCTAssertEqual(voice.backgroundVoiceOwner,owner)
        await stop(voice,rig)
    }
    func testOldBackgroundControlCannotStopReplacementOrSetItsWarning() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice();_ = try await opened(voice,glasses:false)
        let old=try XCTUnwrap(voice.backgroundVoiceOwner);await stop(voice,rig)
        voice.start();await drainNotices{HermesVoiceHarness.URLSession.sockets.count==2}
        let socket=try XCTUnwrap(HermesVoiceHarness.URLSession.sockets.last)
        try socket.emit("session.created");try socket.emit("session.updated");await drainNotices{voice.phase == .active}
        let current=try XCTUnwrap(voice.backgroundVoiceOwner);XCTAssertNotEqual(old,current)
        voice.stopFromBackgroundControl(old);voice.backgroundControlUnavailable(old)
        XCTAssertEqual(voice.phase,.active);XCTAssertFalse(voice.backgroundControlsUnavailable)
        voice.backgroundControlUnavailable(current);XCTAssertTrue(voice.backgroundControlsUnavailable)
        await stop(voice,rig);XCTAssertFalse(voice.backgroundControlsUnavailable)
    }
    func testBackgroundStopWaitsForOwnedSDKStopBeforeDisconnectMayProceed() async throws {
        setup();let rig=MainAudioRig(),voice=rig.voice();_ = try await opened(voice)
        let capture=try XCTUnwrap(rig.captures.first);capture.holdStop=true
        voice.setBackground(true);voice.stop();var retired=false
        let waiter=Task{await voice.awaitStoppedAudio();retired=true}
        await wait{capture.stopWaiter != nil};await ticks();XCTAssertFalse(retired);XCTAssertFalse(rig.allReleased())
        capture.releaseStop();await waiter.value;XCTAssertTrue(retired);XCTAssertTrue(rig.allReleased())
    }
    func testBackgroundCannotWaitForNewOutputAttribution() async throws {
        setup();let rig=MainAudioRig(glasses:false),voice=rig.voice(),socket=try await opened(voice,glasses:false)
        voice.setBackground(true)
        AVAudioSession.sharedInstance().currentRoute.outputs=[.init(uid:"new-glasses",portType:.bluetoothA2DP)]
        try beginTurn(socket);await wait{voice.phase == .failed}
        XCTAssertNil(voice.backgroundVoiceOwner);XCTAssertTrue(socket.closed)
        await voice.awaitStoppedAudio();XCTAssertTrue(rig.allReleased())
    }
}
