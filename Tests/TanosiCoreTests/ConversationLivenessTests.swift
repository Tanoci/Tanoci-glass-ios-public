import Foundation
import XCTest
@testable import TanosiCore

final class ConversationLivenessTests: XCTestCase {
func testCongestionRecoveryKeepsConversationOpen() {
var value = ConversationLiveness()
value.observe(.speechStarted, now: 0)
XCTAssertTrue(value.beginCongestionRecovery())
XCTAssertFalse(value.closed)
XCTAssertFalse(value.beginCongestionRecovery())
value.recovered()
XCTAssertTrue(value.expectsMicrophoneFrames)
XCTAssertNil(value.poll(now: 200_000))
}
func testStandbyRequestByVoice() {
for phrase in ["대기 모드", "대기 모드 전환", "대기 모드로 전환해.", "대기 모드를 전환해.", "대기 모드로 사용하죠.",
               "대기모드 켜 줘", "타노시 대기 모드로 바꿔 줘", "대기로 전환해", "대기 상태로 들어가"] {
XCTAssertTrue(ConversationStandbyIntent.matches(phrase), phrase)
}
for phrase in ["대기 모드가 뭐야?", "대기 모드 말고 계속 대화", "대기 모드 해제", "대기 모드는 언제 켜져",
               "대기 모드라고 말했어", "식당 대기 순서 알려 줘", "대기"] {
XCTAssertFalse(ConversationStandbyIntent.matches(phrase), phrase)
}
}
func testVoiceStopRequiresStandaloneCommand() {
XCTAssertTrue(ConversationVoiceStopIntent.matches("대화 종료해줘."))
XCTAssertTrue(ConversationVoiceStopIntent.matches("멈춰 줘"))
XCTAssertFalse(ConversationVoiceStopIntent.matches("음악을 멈춰줘"))
XCTAssertFalse(ConversationVoiceStopIntent.matches("종료해줘 라고 말했어"))
}
    private func recover(_ value: inout ConversationLiveness, at now: Int64 = 1_000) -> Bool {
        value.beginIdleRecovery(now: now, quiet: true, playing: false, cueBusy: false, ownsResources: true)
    }
    func testConversationSilenceDoesNotCreateLocalResponseTimeout() {
        var value = ConversationLiveness()
        XCTAssertNil(value.poll(now: 1_000_000)); XCTAssertFalse(value.closed)
    }
    func testConversationSpeechStopBoundsMissingResponseCreation() {
        var value = ConversationLiveness()
        value.observe(.speechStarted, now: 0); value.observe(.speechStopped, now: 1_000)
        XCTAssertNil(value.poll(now: 35_999))
        XCTAssertEqual(value.poll(now: 36_000), .responseIdle)
        XCTAssertNil(value.poll(now: 40_000)); XCTAssertTrue(value.closed)
    }
    func testConversationContinuousSpeechHasHardLimitWithoutShortIdleDeadline() {
        var value = ConversationLiveness()
        value.observe(.speechStarted, now: 0)
        XCTAssertNil(value.poll(now: 35_000))
        XCTAssertEqual(value.poll(now: 180_000), .turnTooLong)
    }
    func testConversationProgressExtendsIdleButNeverHardDeadline() {
        var value = ConversationLiveness()
        value.observe(.responseStarted("r"), now: 10)
        for now: Int64 in stride(from: 30_000, through: 180_000, by: 30_000) {
            XCTAssertNil(value.poll(now: now))
            value.observe(.audio(responseID: "r", pcm: Data([0, 0])), now: now)
        }
        XCTAssertEqual(value.poll(now: 180_010), .turnTooLong)
    }
    func testConversationTextProgressExtendsOnlyMatchingResponse() {
        var value = ConversationLiveness()
        value.observe(.responseStarted("r"), now: 0)
        value.observe(.outputText(id: "r", text: "응답"), now: 30_000)
        value.observe(.outputText(id: "old", text: "늦음"), now: 60_000)
        value.observe(.inputText(id: "u", text: "질문"), now: 60_000)
        XCTAssertNil(value.poll(now: 64_999)); XCTAssertEqual(value.poll(now: 65_000), .responseIdle)
    }
    func testConversationBargeInRetiresOldResponseDeadlineAndCompletion() {
        var value = ConversationLiveness()
        value.observe(.responseStarted("old"), now: 0)
        value.observe(.speechStarted, now: 20_000)
        value.observe(.responseEnded("old"), now: 21_000)
        XCTAssertNil(value.poll(now: 40_000)); XCTAssertFalse(recover(&value, at: 40_000))
        value.observe(.speechStopped, now: 50_000)
        XCTAssertEqual(value.poll(now: 85_000), .responseIdle)
    }
    func testConversationMatchingCompletionClearsDeadlinesButStaleCompletionCannot() {
        var value = ConversationLiveness()
        value.observe(.responseStarted("new"), now: 0)
        value.observe(.responseEnded("old"), now: 10)
        XCTAssertFalse(recover(&value))
        value.observe(.responseEnded("new"), now: 100)
        XCTAssertNil(value.poll(now: 200_000)); XCTAssertTrue(recover(&value, at: 200_000))
    }
    func testConversationIdleRecoveryRequiresQuietUnusedOwnedAudio() {
        for forbidden in 0..<4 {
            var value = ConversationLiveness()
            XCTAssertFalse(value.beginIdleRecovery(now: 1_000, quiet: forbidden != 0,
                playing: forbidden == 1, cueBusy: forbidden == 2, ownsResources: forbidden != 3))
            XCTAssertFalse(value.recovering)
            XCTAssertTrue(recover(&value)) // Rejection consumes no cooldown.
        }
    }
    func testConversationRecoveryRejectsEveryInFlightTurnState() {
        for action: OmniAction in [.speechStarted, .speechStopped, .responseStarted("r")] {
            var value = ConversationLiveness(); value.observe(action, now: 0)
            XCTAssertFalse(recover(&value)); XCTAssertFalse(value.recovering)
        }
    }
    func testConversationIdleRecoveryHasSixtySecondCooldownAndNoNestedAttempt() {
        var value = ConversationLiveness()
        XCTAssertTrue(recover(&value)); XCTAssertFalse(recover(&value, at: 100_000))
        value.recovered()
        XCTAssertFalse(recover(&value, at: 60_999)); XCTAssertTrue(recover(&value, at: 61_000))
    }
    func testConversationRecoveryAndCloseCannotCreateOrResurrectTurn() {
        var value = ConversationLiveness(); XCTAssertTrue(recover(&value))
        value.observe(.responseStarted("late"), now: 1_000)
        XCTAssertNil(value.poll(now: 1_000_000)) // Outer transport has its own 28s deadline.
        value.close(); value.recovered()
        value.observe(.speechStarted, now: 2_000_000)
        XCTAssertTrue(value.closed); XCTAssertFalse(value.recovering); XCTAssertFalse(recover(&value, at: 3_000_000))
    }
    func testConversationClockBoundsDoNotOverflowOrPermitBackwardsReconnect() {
        var value = ConversationLiveness()
        XCTAssertFalse(recover(&value, at: -1)); XCTAssertTrue(recover(&value, at: 1_000))
        value.recovered(); XCTAssertFalse(recover(&value, at: 999))
        value.observe(.responseStarted("r"), now: Int64.max - 1)
        XCTAssertNil(value.poll(now: Int64.max - 1)); XCTAssertEqual(value.poll(now: Int64.max), .turnTooLong)
    }
}
