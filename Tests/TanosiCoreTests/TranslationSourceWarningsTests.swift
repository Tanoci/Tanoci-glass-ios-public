import XCTest
@testable import TanosiCore

final class TranslationSourceWarningsTests: XCTestCase {
    func testOtherLaneSuccessCannotClearWarning() {
        var state = TranslationSourceWarnings()
        XCTAssertEqual(state.unresolved(wearer: true, code: .identityUnresolved), .identityUnresolved)
        XCTAssertNil(state.resolved(wearer: false))
        XCTAssertEqual(state.resolved(wearer: true), .identityRecovered)
        XCTAssertNil(state.resolved(wearer: true))
    }
    func testBothLanesRecoverWithRemainingExactReason() {
        var state = TranslationSourceWarnings()
        _ = state.unresolved(wearer: false, code: .audioCapacity)
        _ = state.unresolved(wearer: true, code: .languageUncertain)
        XCTAssertEqual(state.resolved(wearer: false), .languageUncertain)
        XCTAssertEqual(state.resolved(wearer: true), .identityRecovered)
    }
    func testRetirementIsDistinctAndCannotClearOtherLane() {
        var state = TranslationSourceWarnings()
        _ = state.unresolved(wearer: false, code: .identityUnresolved)
        _ = state.unresolved(wearer: true, code: .audioCapacity)
        XCTAssertEqual(state.retired(wearer: true), .identityUnresolved)
        XCTAssertNil(state.retired(wearer: true))
        XCTAssertEqual(state.retired(wearer: false), .identityRetired)
    }
    func testReplacementReasonAndFreshWarningAfterRecovery() {
        var state = TranslationSourceWarnings()
        _ = state.unresolved(wearer: true, code: .identityUnresolved)
        _ = state.unresolved(wearer: false, code: .languageUncertain)
        _ = state.unresolved(wearer: true, code: .audioCapacity)
        XCTAssertEqual(state.resolved(wearer: false), .audioCapacity)
        XCTAssertEqual(state.retired(wearer: true), .identityRetired)
        XCTAssertEqual(state.unresolved(wearer: true, code: .languageUncertain), .languageUncertain)
        XCTAssertEqual(state.resolved(wearer: true), .identityRecovered)
    }
    func testTerminalCodesCannotCreateUnresolvedWarnings() {
        var state = TranslationSourceWarnings()
        XCTAssertNil(state.unresolved(wearer: true, code: .identityRecovered))
        XCTAssertNil(state.unresolved(wearer: false, code: .identityRetired))
        XCTAssertNil(state.resolved(wearer: true)); XCTAssertNil(state.retired(wearer: false))
    }
    func testPresentationClearsOnlyAdmissionMessages() {
        for cause in [TranslationSourceWarningCode.identityUnresolved, .languageUncertain, .audioCapacity] {
            let text = TranslationWarningPresentation.applying(.source(cause), to: "old")
            XCTAssertEqual(text, cause.message)
            for terminal in [TranslationSourceWarningCode.identityRecovered, .identityRetired] {
                XCTAssertNil(TranslationWarningPresentation.applying(.source(terminal), to: text))
            }
        }
    }
    func testPresentationRecoveryPreservesLaterRestartPlaybackAndFailure() {
        for warning in [TranslationRoutingWarning.wearerRestartFailed, .suppressedNonKorean] {
            let text = TranslationWarningPresentation.applying(warning, to: nil)
            XCTAssertNotNil(text)
            XCTAssertEqual(TranslationWarningPresentation.applying(.source(.identityRecovered), to: text), text)
            XCTAssertEqual(TranslationWarningPresentation.applying(.source(.identityRetired), to: text), text)
        }
        XCTAssertEqual(TranslationWarningPresentation.applying(.source(.identityRecovered), to: "연결 실패"), "연결 실패")
        XCTAssertNil(TranslationWarningPresentation.applying(.source(.identityRecovered), to: nil))
    }
    func testAdmissionTimeoutAndCapacityCarryDifferentReasons() {
        var admission = TranslationSourceAdmission(wearer: true)
        _ = admission.route(.audio(responseID: "late", itemID: "o", pcm24k: Data([0, 0])), nowMilliseconds: 0)
        XCTAssertTrue(admission.advance(nowMilliseconds: 12_000).contains(.unresolvedAudio(.identityUnresolved)))
        XCTAssertTrue(admission.route(.audio(responseID: "large", itemID: "o2", pcm24k: Data(repeating: 0, count: 1_440_002)), nowMilliseconds: 12_001).contains(.unresolvedAudio(.audioCapacity)))
    }
    func testAdmissionUncertainFinalCarriesLanguageReason() {
        var admission = TranslationSourceAdmission(wearer: true)
        _ = admission.route(.sourceLinked(sourceID: "s", outputID: "o"), nowMilliseconds: 0)
        _ = admission.route(.audio(responseID: "r", itemID: "o", pcm24k: Data([0, 0])), nowMilliseconds: 0)
        let actions = admission.route(.source(itemID: "s", text: "1234", final: true, language: nil, speakerID: nil), nowMilliseconds: 1)
        XCTAssertTrue(actions.contains(.unresolvedAudio(.languageUncertain)))
        XCTAssertFalse(actions.contains(.resolvedAudio))
    }
    func testEmptyPCMAndTranscriptCannotSignalRecoveryAndDoNotDisableTimeout() {
        var admission = TranslationSourceAdmission(wearer: true)
        _ = admission.route(.sourceLinked(sourceID: "s", outputID: "o"), nowMilliseconds: 0)
        let source = admission.route(.source(itemID: "s", text: "안녕하세요", final: true, language: "ko", speakerID: nil), nowMilliseconds: 0)
        XCTAssertFalse(source.contains(.resolvedAudio))
        let empty = admission.route(.audio(responseID: "r", itemID: "o", pcm24k: Data()), nowMilliseconds: 1)
        XCTAssertFalse(empty.contains(.resolvedAudio))
        XCTAssertEqual(admission.pendingCount, 1)
        _ = admission.advance(nowMilliseconds: 30_001)
        XCTAssertEqual(admission.pendingCount, 0)
    }
    func testRecoveryOnlyAtFirstNonemptyPCMForAnAdmittedResponse() {
        var admission = TranslationSourceAdmission(wearer: true)
        _ = admission.route(.sourceLinked(sourceID: "s", outputID: "o"), nowMilliseconds: 0)
        _ = admission.route(.source(itemID: "s", text: "안녕하세요", final: true, language: "ko", speakerID: nil), nowMilliseconds: 0)
        _ = admission.route(.audio(responseID: "r", itemID: "o", pcm24k: Data()), nowMilliseconds: 1)
        let audio = TranslationEvent.audio(responseID: "r", itemID: "o", pcm24k: Data([1, 0]))
        let first = admission.route(audio, nowMilliseconds: 2)
        XCTAssertEqual(first, [.deliver(audio), .resolvedAudio])
        XCTAssertEqual(admission.route(audio, nowMilliseconds: 3), [.deliver(audio)])
    }
    func testPendingLimitAndMetadataExpiryOnlyWarnForActualAudio() {
        var admission = TranslationSourceAdmission(wearer: false)
        for n in 0..<8 {
            _ = admission.route(.translated(responseID: "r\(n)", itemID: "o\(n)", text: "caption", final: true, audioTranscript: true, speakerID: nil), nowMilliseconds: 0)
        }
        let limit = admission.route(.audio(responseID: "ninth", itemID: "o9", pcm24k: Data([0, 0])), nowMilliseconds: 1)
        XCTAssertEqual(limit, [.unresolvedAudio(.audioCapacity)])
        let expiry = admission.advance(nowMilliseconds: 30_000)
        XCTAssertFalse(expiry.contains { if case .unresolvedAudio = $0 { return true }; return false })
        XCTAssertFalse(expiry.contains(.resolvedAudio))
    }
}
