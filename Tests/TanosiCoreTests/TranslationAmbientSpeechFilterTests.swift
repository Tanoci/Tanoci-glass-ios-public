import XCTest
@testable import TanosiCore

@MainActor final class TranslationAmbientSpeechFilterTests: XCTestCase {
    private var now: Int64 = 0
    private func filter() -> TranslationAmbientSpeechFilter { TranslationAmbientSpeechFilter(clock: { [unowned self] in self.now }) }

    func testNearbyKoreanHeardFirstIsRemovedFromPartnerTranslation() {
        let f = filter()
        now = 1_000; f.rememberHeardKorean(id: "a", text: "소상공인 협회는 쇼핑센터에서 저를 만나고 싶어 하시나요")
        now = 2_500
        let translation = "소상공인 협회는 쇼핑센터에서 개인적으로 저를 만나고 싶어 하시나요? 제가 좋아하는 맛도 아니고요."
        XCTAssertEqual(f.removingAmbientSentences(from: translation, responseID: "r"), "제가 좋아하는 맛도 아니고요.")
    }

    func testTranslationOfPartnerSpeechIsKept() {
        let f = filter()
        // On-device Korean recognition of English speech is unrelated Korean text.
        now = 1_000; f.rememberHeardKorean(id: "a", text: "저스트 포 미 퍼스널리 맨 유어 크레이지")
        now = 2_000
        let translation = "저한테는 개인적으로요, 정말 미쳤어요. 제가 좋아하는 맛은 아니에요."
        XCTAssertEqual(f.removingAmbientSentences(from: translation, responseID: "r"), translation)
    }

    func testKoreanHeardAfterTheSentenceAppearedCannotRemoveIt() {
        let f = filter()
        now = 1_000
        let translation = "제 아빠도 정말 좋아하시거든요."
        XCTAssertEqual(f.removingAmbientSentences(from: translation, responseID: "r"), translation)
        // The glasses later play this translation and the phone microphone hears it.
        now = 4_000; f.rememberHeardKorean(id: "echo", text: "제 아빠도 정말 좋아하시거든요")
        now = 4_500
        XCTAssertEqual(f.removingAmbientSentences(from: translation + " 그렇죠.", responseID: "r"), translation + " 그렇죠.")
        XCTAssertFalse(f.isAmbientSentence("다른 문장이 여기에 있습니다"))
    }

    func testShortSentencesAndExpiredReferencesAreKept() {
        let f = filter()
        now = 0; f.rememberHeardKorean(id: "a", text: "네 거기")
        now = 500
        XCTAssertEqual(f.removingAmbientSentences(from: "네. 거기", responseID: "r"), "네. 거기")
        now = 1_000; f.rememberHeardKorean(id: "b", text: "오늘 회의는 세 시에 시작합니다")
        now = 1_000 + TranslationAmbientSpeechFilter.referenceLifetimeMilliseconds
        XCTAssertFalse(f.isAmbientSentence("오늘 회의는 세 시에 시작합니다."))
    }

    func testUnfinishedNearbyKoreanFragmentIsHiddenWhileItGrows() {
        let f = filter()
        now = 1_000; f.rememberHeardKorean(id: "a", text: "소상공인 협회는 쇼핑센터에서")
        now = 1_500
        XCTAssertEqual(f.removingAmbientSentences(from: "소상공인", responseID: "r", final: false), "")
        // A finished short sentence keeps the old rule: it is too short to tell apart.
        XCTAssertEqual(f.removingAmbientSentences(from: "네.", responseID: "q", final: false), "네.")
    }
    func testPlaybackHeardLaterInTheSameUtteranceCannotRemoveTheTranslation() {
        let f = filter()
        now = 1_000; f.rememberHeardKorean(id: "a", text: "오늘 회의는 세 시에")
        now = 2_000
        let translation = "제 아빠도 정말 좋아하시거든요."
        XCTAssertEqual(f.removingAmbientSentences(from: translation, responseID: "r"), translation)
        // Recognition keeps the same utterance open and adds the glasses playing that translation.
        now = 4_000; f.rememberHeardKorean(id: "a", text: "오늘 회의는 세 시에 제 아빠도 정말 좋아하시거든요")
        now = 4_500
        XCTAssertEqual(f.removingAmbientSentences(from: translation, responseID: "r"), translation)
        // What was heard first still counts as heard first.
        XCTAssertTrue(f.isAmbientSentence("오늘 회의는 세 시에", firstSeen: 1_500))
    }
    func testSpokenSentenceCheckUsesTheTimeTheSentenceArrived() {
        let f = filter()
        now = 5_000; f.rememberHeardKorean(id: "a", text: "오늘 회의는 세 시에 시작합니다")
        now = 6_000
        XCTAssertFalse(f.isAmbientSentence("오늘 회의는 세 시에 시작합니다.", firstSeen: 1_000))
        XCTAssertTrue(f.isAmbientSentence("오늘 회의는 세 시에 시작합니다.", firstSeen: 5_500))
    }
    func testSpokenSentenceCheckMatchesHeardKorean() {
        let f = filter()
        now = 1_000; f.rememberHeardKorean(id: "a", text: "오늘 회의는 세 시에 시작합니다")
        now = 3_000
        XCTAssertTrue(f.isAmbientSentence("오늘 회의는 세 시에 시작합니다."))
        XCTAssertFalse(f.isAmbientSentence("내일 저녁에 같이 식사하실래요?"))
    }
}
