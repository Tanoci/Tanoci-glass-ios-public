import XCTest
@testable import TanosiCore

final class TranslationKoreanSpeechTests: XCTestCase {
    private final class Sink {
        var outputs: [TranslationSpeechOutput] = []
        var accepts = true
        func accept(_ event: TranslationSpeechOutput) -> Bool { guard accepts else { return false }; outputs.append(event); return true }
        var audioIDs: [String] { outputs.compactMap { if case .pcm(let id, _) = $0 { return id }; return nil } }
    }
    private struct Harness {
        var gate: TranslationKoreanSpeechGate
        let sink = Sink()
        var now: Int64 = 0
        var actions: [TranslationSpeechAction] = []
        init(strict: Bool = true, bytes: Int = 1_440_000, pending: Int = 8) { gate = .init(waitForFinalTranscript: strict, maxBufferedBytes: bytes, maxPendingResponses: pending) }
        @discardableResult mutating func audio(_ id: String = "r", pcm: Data = Data([1, 0])) -> Bool {
            let result = gate.append(responseID: id, pcm: pcm, nowMilliseconds: now, sink: sink.accept); actions += result.actions; return result.accepted
        }
        mutating func done(_ id: String = "r", status: TranslationResponseStatus = .completed) { actions += gate.responseDone(id, status: status, nowMilliseconds: now, sink: sink.accept) }
        mutating func text(_ value: String = "안녕하세요.", id: String = "r", final: Bool = true, spoken: Bool = true) {
            event(.translated(responseID: id, itemID: "o-" + id, text: value, final: final, audioTranscript: spoken, speakerID: nil))
        }
        mutating func event(_ event: TranslationEvent, admitted: Bool = true) { actions += gate.observe(event, sourceAdmitted: admitted, nowMilliseconds: now, sink: sink.accept) }
        mutating func time(_ value: Int64) { now = value; actions += gate.advance(nowMilliseconds: value, sink: sink.accept) }
        mutating func link(_ id: String = "r", source: String = "s") { event(.sourceLinked(sourceID: source, outputID: "o-" + id)); event(.responseLinked(responseID: id, outputID: "o-" + id)) }
        mutating func rejectSource(_ id: String = "s") { event(.source(itemID: id, text: "안녕하세요", final: true, language: "ko", speakerID: nil), admitted: false) }
        var approvals: [String] { actions.compactMap { if case .approved(.translated(let id, _, _, _, _, _)) = $0 { return id }; return nil } }
        var failures: Int { actions.filter { $0 == .outputFailure }.count }
    }
    func testSpokenTargetMatchesAndroidKoreanNamesAndForeignClauseExamples() {
        for text in ["John Smith와 NASA CEO를 15시에 만났어요.", "OpenAI API와 Wi-Fi를 확인해 주세요.", "Hello Kitty 상품입니다.", "Hello Kitty, 상품입니다.", "Hi-Fi 기기를 연결하세요.", "Good Morning 카페로 가세요."] {
            XCTAssertTrue(TranslationKoreanTarget.isClean(text), text)
        }
        for text in ["Where now?", "John Smith", "안녕하세요. I will meet you tomorrow.", "안녕하세요. Thank you for coming.", "Turn left here. 여기서 좌회전하세요.", "See you tomorrow. 내일 봐요.", "Hello there. 안녕하세요.", "Hello there, 안녕하세요.", "Good morning, 안녕하세요.", "Hello there 안녕하세요.", "Good morning 안녕하세요.", "GOOD MORNING 안녕하세요.", "Good afternoon. 좋은 오후예요.", "Please wait. 잠시만요.", "こんにちは 안녕하세요", "", "1234", String(repeating: "한", count: 8_001)] {
            XCTAssertFalse(TranslationKoreanTarget.isClean(text), String(text.prefix(100)))
        }
    }
    func testTextChannelFinalCannotAuthorizeSpokenPCM() {
        var h = Harness(); XCTAssertTrue(h.audio()); h.text(spoken: false)
        XCTAssertFalse(h.gate.isApproved("r")); XCTAssertTrue(h.sink.outputs.isEmpty)
        h.text(); XCTAssertEqual(h.sink.audioIDs, ["r"]); XCTAssertEqual(h.approvals, ["r"])
        h.done(); XCTAssertEqual(h.sink.outputs.last, .responseDone(responseID: "r", status: .completed))
    }
    func testForeignSpokenClauseIsIntentionallyDiscardedWithoutBacklogFailure() {
        for text in ["안녕하세요. Can you hear me?", "Hello there 안녕하세요.", "Good morning 안녕하세요."] {
            var h = Harness(); h.audio(); h.text(text); h.done()
            XCTAssertTrue(h.sink.outputs.isEmpty); XCTAssertNil(h.gate.approvedFinal("r"))
            XCTAssertEqual(h.actions, [.suppressedNonKoreanAudio]); XCTAssertTrue(h.audio()); XCTAssertEqual(h.failures, 0)
        }
    }
    func testSpokenFinalCanArriveAfterResponseDone() {
        var h = Harness(); h.audio(); h.done(); XCTAssertTrue(h.sink.outputs.isEmpty)
        XCTAssertEqual(h.gate.completedStatus("r"), .completed); h.text("잘 들었어요.")
        XCTAssertEqual(h.sink.audioIDs, ["r"]); XCTAssertEqual(h.sink.outputs.last, .responseDone(responseID: "r", status: .completed))
        XCTAssertNotNil(h.gate.approvedFinal("r")); XCTAssertEqual(h.gate.bufferedBytes, 0)
    }
    func testSourceRejectionWorksInEitherIdentityArrivalOrder() {
        for sourceFirst in [true, false] {
            var h = Harness(); h.audio()
            if sourceFirst { h.rejectSource(); h.link() } else { h.link(); h.rejectSource() }
            h.text(); h.done(); XCTAssertTrue(h.sink.outputs.isEmpty); XCTAssertFalse(h.gate.isApproved("r"))
        }
    }
    func testUnverifiedEarlierAudioCannotBeOvertakenByLaterCleanResponse() {
        var h = Harness(); h.audio("first"); h.audio("second", pcm: Data([2, 0])); h.text("두 번째 문장입니다.", id: "second")
        XCTAssertTrue(h.sink.outputs.isEmpty); XCTAssertTrue(h.approvals.isEmpty)
        h.text("첫 번째 문장입니다.", id: "first")
        XCTAssertEqual(h.sink.audioIDs, ["first", "second"]); XCTAssertEqual(h.approvals, ["first", "second"])
        XCTAssertEqual(h.sink.outputs.last, .pcm(responseID: "second", data: Data([2, 0])))
    }
    func testQuietSocketFinalWaitExpiresAtTwoSecondsAndReleasesNextAudio() {
        var h = Harness(); h.audio("first"); h.done("first"); h.audio("second"); h.text(id: "second")
        h.time(1_999); XCTAssertTrue(h.sink.outputs.isEmpty)
        h.time(2_000); XCTAssertEqual(h.sink.audioIDs, ["second"]); XCTAssertEqual(h.approvals, ["second"])
        XCTAssertEqual(h.failures, 0); XCTAssertFalse(h.gate.isApproved("first"))
    }
    func testFirstAudioDeadlineWorksWithoutResponseDoneAndRejectsLateFinal() {
        var h = Harness(); h.audio("first"); h.audio("second"); h.text(id: "second")
        h.time(9_999); XCTAssertTrue(h.sink.outputs.isEmpty)
        h.time(10_000); XCTAssertEqual(h.sink.audioIDs, ["second"])
        h.text(id: "first"); h.done("first"); XCTAssertEqual(h.sink.audioIDs, ["second"])
    }
    func testContradictorySecondSpokenFinalRevokesOnlyItsResponse() {
        var h = Harness(); h.audio(); h.text(); h.text("Hello. 안녕하세요.")
        XCTAssertEqual(h.sink.outputs.last, .responseDone(responseID: "r", status: .cancelled)); XCTAssertFalse(h.gate.isApproved("r"))
        XCTAssertTrue(h.actions.contains(.revoked(responseID: "r"))); h.done()
        XCTAssertFalse(h.sink.outputs.contains(.responseDone(responseID: "r", status: .completed)))
        h.audio("next"); h.text(id: "next"); XCTAssertEqual(h.sink.audioIDs, ["r", "next"]); XCTAssertEqual(h.failures, 0)
    }
    func testLateRejectedSourceRevokesEvenCompletedResponseWithoutStoppingNext() {
        var h = Harness(); h.link(); h.audio(); h.text(); h.done(); h.rejectSource()
        XCTAssertEqual(h.sink.outputs, [.pcm(responseID: "r", data: Data([1, 0])), .responseDone(responseID: "r", status: .completed), .responseDone(responseID: "r", status: .cancelled)])
        XCTAssertFalse(h.gate.isApproved("r")); h.audio("next"); h.text(id: "next")
        XCTAssertEqual(h.sink.audioIDs, ["r", "next"]); XCTAssertEqual(h.failures, 0)
    }
    func testOutputQueueRejectionCannotPublishApprovedTranscript() {
        var h = Harness(); h.sink.accepts = false; h.audio(); h.text()
        XCTAssertTrue(h.gate.failed); XCTAssertTrue(h.approvals.isEmpty); XCTAssertFalse(h.gate.isApproved("r")); XCTAssertEqual(h.failures, 1)
        XCTAssertFalse(h.audio()); h.done(); XCTAssertEqual(h.failures, 1); XCTAssertEqual(h.gate.bufferedBytes, 0)
    }
    func testPCMBacklogLimitFailsOnceAndCloseDropsLateEvents() {
        var h = Harness(bytes: 4); XCTAssertTrue(h.audio(pcm: Data([1, 0, 2, 0]))); XCTAssertFalse(h.audio())
        for _ in 0..<3 { XCTAssertFalse(h.audio()) }; h.done(); XCTAssertEqual(h.failures, 1)
        h.gate.close(); h.text(); XCTAssertFalse(h.audio()); h.done(); h.time(30_000)
        XCTAssertEqual(h.failures, 1); XCTAssertTrue(h.sink.outputs.isEmpty); XCTAssertEqual(h.gate.pendingCount, 0)
    }
    func testPendingResponseLimitAndInvalidPCMNeverReachPhysicalOutput() {
        var h = Harness(pending: 2); XCTAssertTrue(h.audio("a")); XCTAssertTrue(h.audio("b")); XCTAssertFalse(h.audio("c"))
        XCTAssertTrue(h.gate.failed); XCTAssertTrue(h.sink.outputs.isEmpty)
        var invalid = Harness(strict: false)
        XCTAssertFalse(invalid.audio(pcm: Data())); XCTAssertFalse(invalid.audio(pcm: Data([1])))
        XCTAssertFalse(invalid.audio(" ")); XCTAssertTrue(invalid.sink.outputs.isEmpty); XCTAssertEqual(invalid.failures, 1)
    }
    func testLiveModeStreamsBeforeSpokenFinalAndPublishesCaptionOnlyAfterAcceptance() {
        var h = Harness(strict: false); XCTAssertTrue(h.audio()); XCTAssertEqual(h.sink.audioIDs, ["r"])
        XCTAssertTrue(h.gate.isApproved("r")); XCTAssertNil(h.gate.approvedFinal("r")); XCTAssertTrue(h.approvals.isEmpty)
        h.text(); XCTAssertEqual(h.approvals, ["r"]); XCTAssertNotNil(h.gate.approvedFinal("r"))
    }
    func testLiveModeDoesNotRejectNamePrefixButCancelsForeignCompletedClause() {
        var h = Harness(strict: false); h.audio(); h.text("John Smith", final: false)
        XCTAssertTrue(h.gate.isApproved("r")); XCTAssertEqual(h.sink.audioIDs, ["r"])
        h.text("John Smith is here.", final: false)
        XCTAssertFalse(h.gate.isApproved("r")); XCTAssertEqual(h.sink.outputs.last, .responseDone(responseID: "r", status: .cancelled))
        h.audio("next"); h.text("John Smith와 만났어요.", id: "next"); XCTAssertTrue(h.gate.isApproved("next"))
    }
    func testTextChannelForeignDraftNeverCancelsLiveSpeech() {
        var h = Harness(strict: false); h.audio(); h.text("Hello there.", final: false, spoken: false)
        h.text("Hello there.", spoken: false); XCTAssertTrue(h.gate.isApproved("r"))
        XCTAssertFalse(h.actions.contains(.suppressedNonKoreanAudio)); h.text(); XCTAssertEqual(h.approvals, ["r"])
    }
    func testProviderCancellationIsLocalAndRepeatedPCMIsIntentionallyDropped() {
        var h = Harness(strict: false); h.audio(); h.done(status: .cancelled); XCTAssertTrue(h.audio())
        XCTAssertEqual(h.sink.audioIDs, ["r"]); XCTAssertEqual(h.sink.outputs.last, .responseDone(responseID: "r", status: .cancelled))
        h.audio("next"); XCTAssertEqual(h.sink.audioIDs, ["r", "next"]); XCTAssertEqual(h.failures, 0)
    }
    func testTranscriptBeforePCMAndAudioFreeDoneDoNotCreateFalseApproval() {
        var h = Harness(); h.text(); XCTAssertNil(h.gate.approvedFinal("r")); XCTAssertTrue(h.approvals.isEmpty)
        h.done(); XCTAssertEqual(h.gate.pendingCount, 0); XCTAssertTrue(h.audio()); XCTAssertTrue(h.sink.outputs.isEmpty)
    }
func testSelfEchoSuppressedBeforeFinalTextCannotPlayBufferedPCM() {
var h = Harness(strict: false)
h.text("제 이름은 김찬입니다", final: false)
XCTAssertTrue(h.sink.audioIDs.isEmpty)
h.actions += h.gate.suppress("r", sink: h.sink.accept)
h.audio()
h.text("제 이름은 김찬입니다")
h.done()
XCTAssertTrue(h.sink.audioIDs.isEmpty)
XCTAssertFalse(h.gate.isApproved("r"))
}
func testChirpSentencePlaysBeforeDelayedFinalTranscript() {
var h = Harness(strict: false)
h.text("안녕하세요", final: false)
XCTAssertTrue(h.audio())
XCTAssertEqual(h.sink.audioIDs, ["r"])
h.time(3_000)
h.text("안녕하세요", final: true)
h.done()
XCTAssertEqual(h.sink.audioIDs, ["r"])
XCTAssertTrue(h.gate.isApproved("r"))
}
}
