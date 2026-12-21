import XCTest
@testable import TanosiCore

final class TranslationTranscriptTests: XCTestCase {
    private func source(_ id: String, _ text: String) -> TranslationEvent {
        .source(itemID: id, text: text, final: true, language: "ja", speakerID: nil)
    }
    private func text(_ id: String, _ output: String, _ words: String) -> TranslationEvent {
        .translated(responseID: id, itemID: output, text: words, final: true, audioTranscript: true, speakerID: nil)
    }
    func testTranscriptUsesExactEdgesDespiteReorderedSources() {
        var p = TranslationTranscript()
        p.accept(source("s2", "second")); p.accept(source("s1", "first"))
        p.accept(.sourceLinked(sourceID: "s2", outputID: "o2"))
        p.accept(text("r2", "o2", "두 번째")); p.accept(.responseDone(responseID: "r2", status: .completed))
        XCTAssertEqual(p.turns.first?.sourceText, "second")
    }
    func testDiscardedResponseHidesShownTranslationAndItsSource() {
        var p = TranslationTranscript()
        p.accept(source("s", "the small business association"))
        p.accept(.sourceLinked(sourceID: "s", outputID: "o"))
        p.accept(.translated(responseID: "r", itemID: "o", text: "소상공인 협회는", final: false, audioTranscript: true, speakerID: nil))
        XCTAssertFalse(p.recordableTurns.isEmpty)
        p.discard(responseID: "r")
        p.accept(text("r", "o", "소상공인 협회는 저를 만나고 싶어 하시나요?"))
        p.accept(source("s", "the small business association"))
        XCTAssertTrue(p.recordableTurns.isEmpty)
        XCTAssertTrue(p.pendingSourceTurns.isEmpty)
        XCTAssertEqual(p.draft, "")
    }
    func testTranscriptUnknownIdentityDoesNotAttachPreviousSpeech() {
        var p = TranslationTranscript(); p.accept(source("s", "unrelated"))
        p.accept(text("r", "o", "번역")); p.accept(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(p.turns.first?.sourceText, "")
    }
    func testRecordableSentenceAppearsBeforeTerminalResponseAndUsesExactSource() {
        var p = TranslationTranscript()
        p.accept(source("s", "hello"))
        p.accept(.sourceLinked(sourceID: "s", outputID: "o"))
        p.accept(text("r", "o", "안녕"))
        XCTAssertTrue(p.turns.isEmpty)
        XCTAssertEqual(p.recordableTurns.first?.sourceText, "hello")
        XCTAssertEqual(p.recordableTurns.first?.translatedText, "안녕")
        p.accept(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(p.recordableTurns.count, 1)
    }
func testEmptyOrShorterInterimUpdateDoesNotEraseVisibleTranslation() {
var p = TranslationTranscript()
p.accept(.translated(responseID: "r", itemID: "o", text: "오늘 기분이 어떠세요?", final: false, audioTranscript: false, speakerID: nil))
p.accept(.translated(responseID: "r", itemID: "o", text: "", final: false, audioTranscript: false, speakerID: nil))
p.accept(.translated(responseID: "r", itemID: "o", text: "오늘 기분이", final: false, audioTranscript: false, speakerID: nil))
XCTAssertEqual(p.recordableTurns.first?.translatedText, "오늘 기분이 어떠세요?")
XCTAssertEqual(p.draft, "오늘 기분이 어떠세요?")
}
    func testNextSourceAndResponseCompletionDoNotErasePriorDraft() {
        var p = TranslationTranscript()
        p.accept(source("s1", "first"))
        p.accept(.sourceLinked(sourceID: "s1", outputID: "o1"))
        p.accept(text("r1", "o1", "첫 번역"))
        p.accept(source("s2", "second"))
        XCTAssertEqual(p.heard, "second")
        XCTAssertEqual(p.draft, "첫 번역")
        p.accept(.responseDone(responseID: "r1", status: .completed))
        XCTAssertEqual(p.heard, "second")
        XCTAssertEqual(p.draft, "첫 번역")
    }
    func testTranscriptLateEdgesAndSourceRepairWithoutDuplicate() {
        var p = TranslationTranscript(); p.accept(text("r", "", "번역"))
        p.accept(.responseDone(responseID: "r", status: .completed))
        p.accept(.responseLinked(responseID: "r", outputID: "o"))
        p.accept(.sourceLinked(sourceID: "s", outputID: "o")); p.accept(source("s", "source"))
        XCTAssertEqual(p.turns.count, 1); XCTAssertEqual(p.turns.first?.sourceText, "source")
    }
    func testTranscriptKeepsPartialTranslationForNoncompletedStatuses() {
        for status in [TranslationResponseStatus.failed, .incomplete] {
            var p = TranslationTranscript(); p.accept(text("r", "o", "불완전"))
            p.accept(.responseDone(responseID: "r", status: status))
            XCTAssertTrue(p.turns.isEmpty)
            XCTAssertEqual(p.recordableTurns.first?.translatedText, "불완전")
            XCTAssertEqual(p.draft, "불완전")
        }
    }
    func testInterruptedCaptionRemainsVisibleWithoutAcceptingLateReplacement() {
        var p = TranslationTranscript(); p.accept(text("r", "o", "안녕하세요"))
        p.accept(.responseDone(responseID: "r", status: .completed)); XCTAssertEqual(p.turns.count, 1)
        p.accept(.responseDone(responseID: "r", status: .cancelled)); XCTAssertTrue(p.turns.isEmpty)
        p.accept(text("r", "o", "늦은 자막"))
        XCTAssertEqual(p.recordableTurns.first?.translatedText, "안녕하세요")
        XCTAssertEqual(p.draft, "안녕하세요")
    }

    func testFinalSourceRemainsVisibleWhenTranslationIsEmpty() {
        var p = TranslationTranscript()
        p.accept(source("s1", "What do you do?"))
        p.accept(.responseDone(responseID: "r1", status: .completed))

        XCTAssertEqual(p.recordableTurns, [TranslationTranscriptTurn(
            id: TranslationTranscript.sourceTurnID("s1"),
            sourceText: "What do you do?",
            translatedText: ""
        )])
    }
    func testCancelledResponseKeepsAlreadyDisplayedTranslation() {
        var p = TranslationTranscript(); p.accept(text("r", "o", "먼저 들은 내용"))
        p.accept(.responseDone(responseID: "r", status: .cancelled))
        XCTAssertTrue(p.turns.isEmpty)
        XCTAssertEqual(p.recordableTurns.first?.translatedText, "먼저 들은 내용")
    }
    func testTranscriptDuplicateFinalRetainsSingleInsertionPosition() {
        var p = TranslationTranscript()
        for id in ["r1", "r2", "r1"] {
            p.accept(text(id, "o", "번역")); p.accept(.responseDone(responseID: id, status: .completed))
        }
        XCTAssertEqual(p.turns.map(\.id), ["r1", "r2"])
    }
    func testTranscriptIdenticalProviderIDsDoNotCrossMicrophones() {
        var a = TranslationTranscript(); var b = TranslationTranscript()
        a.accept(source("s", "A")); a.accept(.sourceLinked(sourceID: "s", outputID: "o"))
        b.accept(text("r", "o", "B")); b.accept(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(b.turns.first?.sourceText, ""); XCTAssertTrue(a.turns.isEmpty)
    }
    func testTranscriptBoundsHistoryAndUTF16ThenClearsAllIdentities() {
        var p = TranslationTranscript()
        for index in 0..<150 {
            p.accept(text("r\(index)", "o\(index)", String(repeating: "가", count: 9_000)))
            p.accept(.responseDone(responseID: "r\(index)", status: .completed))
        }
        XCTAssertEqual(p.turns.count, 100); XCTAssertEqual(p.turns.first?.id, "r50")
        XCTAssertEqual(p.turns.last?.translatedText.utf16.count, 8_000)
        p.accept(source("s", "source")); p.accept(.sourceLinked(sourceID: "s", outputID: "o"))
        p.clear(); XCTAssertTrue(p.turns.isEmpty); XCTAssertEqual(p.heard, ""); XCTAssertEqual(p.draft, "")
        p.accept(text("r", "o", "새 번역")); p.accept(.responseDone(responseID: "r", status: .completed))
        XCTAssertEqual(p.turns.first?.sourceText, "")
    }
    func testTranscriptLateFinalAfterDoneDoesNotReopenDraft() {
        var p = TranslationTranscript(); p.accept(.responseDone(responseID: "r", status: .completed))
        p.accept(text("r", "o", "늦은 완료"))
        XCTAssertEqual(p.draft, ""); XCTAssertEqual(p.turns.first?.translatedText, "늦은 완료")
    }
    func testTranscriptWhitespaceAndBlankResponseNeverPublish() {
        var p = TranslationTranscript(); p.accept(text("", "o", "번역"))
        p.accept(.responseDone(responseID: "", status: .completed))
        p.accept(text("r", "o", " \n\t")); p.accept(.responseDone(responseID: "r", status: .completed))
        XCTAssertTrue(p.turns.isEmpty)
    }
    func testTranscriptSourceAndEdgeCapacityDoesNotInventReplacement() {
        var p = TranslationTranscript(); p.accept(source("s0", "old"))
        p.accept(.sourceLinked(sourceID: "s0", outputID: "o0"))
        p.accept(text("r", "o0", "번역")); p.accept(.responseDone(responseID: "r", status: .completed))
        for i in 1...100 { p.accept(source("s\(i)", "new")); p.accept(.sourceLinked(sourceID: "s\(i)", outputID: "o\(i)")) }
        XCTAssertEqual(p.turns.first?.sourceText, "")
    }
    func testWearerEpochStartsBidirectional() {
        let gate = TranslationWearerEpoch(); XCTAssertTrue(gate.enabled); XCTAssertTrue(gate.current(gate.token))
    }
    func testWearerEpochOffOnNeverRevivesRetiredSocket() {
        var gate = TranslationWearerEpoch(); let old = gate.token
        XCTAssertTrue(gate.change(false)); XCTAssertFalse(gate.current(old))
        XCTAssertTrue(gate.change(true)); XCTAssertFalse(gate.current(old)); XCTAssertTrue(gate.current(gate.token))
    }
    func testWearerEpochSameValueDoesNotReconnect() {
        var gate = TranslationWearerEpoch(initiallyEnabled: false); let old = gate.token
        XCTAssertFalse(gate.change(false)); XCTAssertEqual(old, gate.token); XCTAssertFalse(gate.current(old))
    }
    func testWearerEpochRapidOffOnOffRetiresEveryPriorGeneration() {
        var gate = TranslationWearerEpoch(); let a = gate.token
        gate.change(false); gate.change(true); let b = gate.token; gate.change(false)
        XCTAssertFalse(gate.current(a)); XCTAssertFalse(gate.current(b)); XCTAssertFalse(gate.current(gate.token))
    }
    func testEarlierSourceStaysVisibleUntilItsTranslationArrives() {
        var p = TranslationTranscript()
        p.accept(source("s1", "Hello. How are you?"))
        p.accept(source("s2", "Nice to meet you."))
        XCTAssertEqual(p.heard, "Nice to meet you.")
        XCTAssertEqual(p.pendingSourceTurns.map(\.sourceText), ["Hello. How are you?"])
        p.accept(.sourceLinked(sourceID: "s1", outputID: "o1"))
        p.accept(text("r1", "o1", "안녕하세요. 어떻게 지내세요?"))
        XCTAssertTrue(p.pendingSourceTurns.isEmpty)
        XCTAssertEqual(p.recordableTurns.first?.sourceText, "Hello. How are you?")
    }
}
