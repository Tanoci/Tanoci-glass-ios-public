import XCTest
@testable import TanosiCore

final class TranslationRoutingGuardTests: XCTestCase {
    private func spoken(_ text: String = "안녕하세요 반갑습니다", id: String = "r", audio: Bool = true) -> TranslationEvent {
        .translated(responseID: id, itemID: "o", text: text, final: true, audioTranscript: audio, speakerID: nil)
    }
    private func source(_ text: String = "안녕하세요 반갑습니다", id: String = "s", final: Bool = true, language: String? = "ko") -> TranslationEvent {
        .source(itemID: id, text: text, final: final, language: language, speakerID: nil)
    }
    private func audio(_ id: String = "r", item: String = "o") -> TranslationEvent { .audio(responseID: id, itemID: item, pcm24k: Data([0, 0])) }

    func testPhoneSpeakerEchoIsMatchedAtBothMicrophones() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken())
        XCTAssertFalse(guardrail.matches(phone: true, source: source(id: "queued"), nowMilliseconds: 100))
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 200)
        XCTAssertTrue(guardrail.matches(phone: true, source: source(id: "phone"), nowMilliseconds: 300))
        XCTAssertTrue(guardrail.matches(phone: false, source: source(id: "glasses"), nowMilliseconds: 300))
        XCTAssertFalse(guardrail.matches(phone: false, source: source("지금 제가 하는 다른 말", id: "wearer"), nowMilliseconds: 300))
    }
    func testRecentWearerKoreanSpeechMatchesReturnedTranslationAcrossAllPartnerLanguages() {
        for language in TranslationConfiguration.audioLanguages where language != "ko" {
            var guardrail = TranslationPlaybackEchoGuard()
            guardrail.rememberWearerSpeech("제 이름은 김찬입니다", nowMilliseconds: 100)
            XCTAssertTrue(guardrail.matchesWearerSpeech("제 이름은 김찬입니다.", nowMilliseconds: 200), language)
            XCTAssertFalse(guardrail.matchesWearerSpeech("오늘 날씨가 좋습니다", nowMilliseconds: 200), language)
            XCTAssertFalse(guardrail.matchesWearerSpeech("제 이름은 김찬입니다. 어디로 가세요?", nowMilliseconds: 200), language)
            XCTAssertFalse(guardrail.matchesWearerSpeech("제 이름은 김찬입니다", nowMilliseconds: 10_100), language)
        }
    }
    func testShortKoreanGreetingFromWearerIsNotPlayedAsPartnerTranslation() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.rememberWearerSpeech("안녕하세요", nowMilliseconds: 100)
        XCTAssertTrue(guardrail.matchesWearerSpeech("안녕하세요.", nowMilliseconds: 200))
        XCTAssertFalse(guardrail.matchesWearerSpeech("안녕하세요, 어디로 가세요?", nowMilliseconds: 200))
    }
    func testCrossMicrophoneJapaneseParaphraseAndLateFinalRemainEcho() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.rememberWearerTranslation("本当に良い経験でした", nowMilliseconds: 100)
        XCTAssertFalse(guardrail.matchesWearerTranslation(source: source("本当にいい経験ですね", id: "late-only", language: "ja"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matchesWearerTranslation(source: source("本当にいい経験ですね", id: "same", final: false, language: "ja"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matchesWearerTranslation(source: source("違う話に変わりました", id: "same", language: "ja"), nowMilliseconds: 13_000))
        XCTAssertFalse(guardrail.matchesWearerTranslation(source: source("明日は東京に行きます", id: "other", final: false, language: "ja"), nowMilliseconds: 200))
        guardrail.rememberWearerTranslation("私も日産乗ります", nowMilliseconds: 300)
        XCTAssertTrue(guardrail.matchesWearerTranslation(source: source("私も日産を乗ります", id: "second", final: false, language: "ja"), nowMilliseconds: 400))
    }
    func testCrossMicrophoneMatchingWorksForChineseAndLatinWithoutBlockingDifferentSpeech() {
        for (played, heard, other, code) in [
            ("我们今天去公园吧", "我们今天到公园吧", "明天我要去上班", "zh"),
            ("What are you doing today", "What are ya doing today", "Where is the train station", "en")
        ] {
            var guardrail = TranslationPlaybackEchoGuard()
            guardrail.rememberWearerTranslation(played, nowMilliseconds: 100)
            XCTAssertTrue(guardrail.matchesWearerTranslation(source: source(heard, id: "same", final: false, language: code), nowMilliseconds: 200), code)
            XCTAssertFalse(guardrail.matchesWearerTranslation(source: source(other, id: "other", final: false, language: code), nowMilliseconds: 200), code)
            XCTAssertFalse(guardrail.matchesWearerTranslation(source: source(heard, id: "late", final: false, language: code), nowMilliseconds: 12_100), code)
        }
    }
    func testTextOnlyOutputAndCancelledBeforePlaybackAreNeverEchoReferences() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken(audio: false))
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        XCTAssertFalse(guardrail.matches(phone: true, source: source(), nowMilliseconds: 200))
        guardrail.clear(); guardrail.output(phone: true, event: spoken())
        guardrail.playback(phone: true, responseID: "r", audible: false, nowMilliseconds: 100)
        XCTAssertFalse(guardrail.matches(phone: true, source: source(), nowMilliseconds: 200))
    }
    func testSpeechStartSnapshotMatchesLateASRAfterPlaybackEnded() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken())
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        guardrail.input(phone: true, event: .speechStarted(itemID: "s", speakerID: nil), nowMilliseconds: 200)
        guardrail.playback(phone: true, responseID: "r", audible: false, nowMilliseconds: 300)
        XCTAssertTrue(guardrail.matches(phone: true, source: source(), nowMilliseconds: 4_000))
        XCTAssertTrue(guardrail.matches(phone: true, source: source(), nowMilliseconds: 30_200))
        XCTAssertFalse(guardrail.matches(phone: true, source: source(), nowMilliseconds: 30_201))
    }
    func testShortTailEndsAt1500MillisecondsAndIntentionalLaterRepeatIsAllowed() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken())
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        guardrail.playback(phone: true, responseID: "r", audible: false, nowMilliseconds: 300)
        XCTAssertTrue(guardrail.matches(phone: true, source: source(id: "tail"), nowMilliseconds: 1_799))
        XCTAssertFalse(guardrail.matches(phone: true, source: source(id: "repeat"), nowMilliseconds: 1_800))
    }
    func testSpeechStartedBeforePlaybackStillRejectsOnlyMatchingSpeakerEcho() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken())
        guardrail.input(phone: true, event: .speechStarted(itemID: "s", speakerID: nil), nowMilliseconds: 100)
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 200)
        XCTAssertTrue(guardrail.matches(phone: true, source: source(), nowMilliseconds: 300))
        XCTAssertTrue(guardrail.matches(phone: true, source: source("안녕하세요 반갑습니다. 이어지는 음성", final: true), nowMilliseconds: 400))
        XCTAssertFalse(guardrail.matches(phone: true, source: source("다른 사람이 말한 문장", id: "other"), nowMilliseconds: 400))
    }
    func testShortJapaneseSpeakerEchoIsRejectedDuringPlayback() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.output(phone: true, event: spoken("こんにちは、元気ですか"))
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        XCTAssertTrue(guardrail.matches(phone: true, source: source("こんにちは", id: "japanese", language: "ja"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matches(phone: true, source: source("こんにちは、元気ですか", id: "japanese", language: "ja"), nowMilliseconds: 300))
    }
    func testJapaneseChineseAndEnglishASRVariationsStillMatchSpeakerEcho() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.output(phone: true, event: spoken("今日はいい天気ですね", id: "japanese"))
        guardrail.output(phone: true, event: spoken("我们今天去公园吧", id: "chinese"))
        guardrail.output(phone: true, event: spoken("What are you doing today", id: "english"))
        for id in ["japanese", "chinese", "english"] {
            guardrail.playback(phone: true, responseID: id, audible: true, nowMilliseconds: 100)
        }
        XCTAssertTrue(guardrail.matches(phone: true, source: source("今日は良い天気ですね", id: "ja", language: "ja"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matches(phone: true, source: source("我们今天到公园吧", id: "zh", language: "zh"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matches(phone: true, source: source("What are ya doing today", id: "en", language: "en"), nowMilliseconds: 200))
        XCTAssertFalse(guardrail.matches(phone: true, source: source("明日は家で仕事をします", id: "other", language: "ja"), nowMilliseconds: 200))
    }
    func testLatinLanguageEchoStillMatchesWhenASROmitsAccents() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.output(phone: true, event: spoken("Hôm nay trời rất đẹp", id: "vietnamese"))
        guardrail.playback(phone: true, responseID: "vietnamese", audible: true, nowMilliseconds: 100)
        XCTAssertTrue(guardrail.matches(phone: true, source: source("Hom nay troi rat dep", id: "vi", language: "vi"), nowMilliseconds: 200))
    }
    func testEarlierSpokenSentenceRemainsEchoReferenceAfterNextSentenceArrives() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.output(phone: true, event: spoken("こんにちは、元気ですか"))
        guardrail.output(phone: true, event: spoken("今日はいい天気ですね"))
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        XCTAssertTrue(guardrail.matches(phone: true, source: source("こんにちは、元気ですか", id: "first", language: "ja"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matches(phone: true, source: source("今日はいい天気ですね", id: "second", language: "ja"), nowMilliseconds: 200))
    }
    func testOldSpeechIsNotTurnedIntoEchoWhenPlaybackStartsLater() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.output(phone: true, event: spoken())
        guardrail.input(phone: true, event: .speechStarted(itemID: "old", speakerID: nil), nowMilliseconds: 100)
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 2_000)
        XCTAssertFalse(guardrail.matches(phone: true, source: source(id: "old"), nowMilliseconds: 2_100))
    }
    func testSpokenCaptionMayArriveAfterPhysicalPlaybackAndSpeechStart() {
        var guardrail = TranslationPlaybackEchoGuard()
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        guardrail.input(phone: true, event: .speechStarted(itemID: "s", speakerID: nil), nowMilliseconds: 200)
        guardrail.output(phone: true, event: spoken())
        XCTAssertTrue(guardrail.matches(phone: true, source: source(), nowMilliseconds: 300))
    }
    func testEchoNormalizationAndSubstringThresholdDoNotRejectNewWords() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken("Hello, world! Welcome home."))
        guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        XCTAssertTrue(guardrail.matches(phone: true, source: source("HELLO WORLD welcome home", id: "equal"), nowMilliseconds: 200))
        XCTAssertTrue(guardrail.matches(phone: true, source: source("Welcome", id: "substring"), nowMilliseconds: 200))
        XCTAssertFalse(guardrail.matches(phone: true, source: source("Hello", id: "short"), nowMilliseconds: 200))
        XCTAssertFalse(guardrail.matches(phone: true, source: source("Hello everyone today", id: "new"), nowMilliseconds: 200))
        XCTAssertFalse(guardrail.matches(phone: true, source: source("a", id: "single"), nowMilliseconds: 200))
    }
    func testEchoHistoryIsBoundedAndClearRemovesSnapshots() {
        var guardrail = TranslationPlaybackEchoGuard(); guardrail.output(phone: true, event: spoken("unique old phrase", id: "old"))
        guardrail.playback(phone: true, responseID: "old", audible: true, nowMilliseconds: 100)
        guardrail.input(phone: true, event: .speechStarted(itemID: "s", speakerID: nil), nowMilliseconds: 200)
        for n in 0..<200 { guardrail.output(phone: true, event: spoken("different", id: "r\(n)")) }
        XCTAssertFalse(guardrail.matches(phone: true, source: source("unique old phrase"), nowMilliseconds: 300))
        guardrail.output(phone: true, event: spoken()); guardrail.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 400)
        guardrail.clear(); XCTAssertFalse(guardrail.matches(phone: true, source: source(id: "new"), nowMilliseconds: 500))
    }
    func testLanguageGateWaitsForFinalAndKeepsExactSourceIdentity() {
        var gate = TranslationLanguageGate(wearer: false)
        XCTAssertTrue(gate.admit(source(final: false)))
        XCTAssertFalse(gate.admit(source()))
        XCTAssertTrue(gate.admit(audio())) // Source relationship is still unknown.
        XCTAssertTrue(gate.admit(.sourceLinked(sourceID: "s", outputID: "o")))
        XCTAssertFalse(gate.admit(audio()))
        XCTAssertTrue(gate.admit(audio("other", item: "other-output")))
        XCTAssertTrue(gate.admit(.responseDone(responseID: "r", status: .cancelled)))
    }
    func testEnglishSourceSurvivesIncorrectProviderLanguageTag() {
        var gate = TranslationLanguageGate(wearer: false)
        XCTAssertTrue(gate.admit(source("Nice to meet you", language: "ko")))
        XCTAssertTrue(gate.admit(.sourceLinked(sourceID: "s", outputID: "o")))
        XCTAssertTrue(gate.admit(spoken("만나서 반갑습니다")))
    }
    func testShortKoreanSourceSurvivesIncorrectProviderLanguageTag() {
        var gate = TranslationLanguageGate(wearer: true)
        XCTAssertTrue(gate.admit(source("네", language: "en")))
    }
    func testLanguageGateWearerRejectsForeignFinalButKeepsMixedKorean() {
        var gate = TranslationLanguageGate(wearer: true)
        XCTAssertFalse(gate.admit(source("Hello there", id: "foreign", language: "en-US")))
        XCTAssertTrue(gate.admit(source("안녕하세요 반갑습니다", id: "mixed", language: "zh")))
        XCTAssertTrue(gate.admit(source("John Smith", id: "unknown", language: nil)))
    }
    func testWearerTargetRejectsLongOrMixedOutputAndItsLateAudio() {
        var gate = TranslationLanguageGate(wearer: true, targetLanguage: "en")
        XCTAssertTrue(gate.admit(source("지금부터 통역 테스트를 시작하겠습니다")))
        XCTAssertTrue(gate.admit(.sourceLinked(sourceID: "s", outputID: "o")))
        XCTAssertTrue(gate.admit(spoken("I will begin testing the translation now.")))
        XCTAssertFalse(gate.admit(spoken(String(repeating: "Unrelated English speech. ", count: 10))))
        XCTAssertFalse(gate.admit(audio()))

        var mixed = TranslationLanguageGate(wearer: true, targetLanguage: "en")
        XCTAssertFalse(mixed.admit(spoken("I agree with that. 저도 그 부분에 동의합니다.")))
        XCTAssertFalse(mixed.admit(audio()))
        var arabic = TranslationLanguageGate(wearer: true, targetLanguage: "en")
        XCTAssertFalse(arabic.admit(spoken("Hello مرحبا")))
        XCTAssertFalse(arabic.admit(audio()))
    }
    func testWearerTargetKeepsNormalJapaneseAndChineseTranslation() {
        for (language, text) in [("ja", "今から通訳を始めます。"), ("zh", "现在开始翻译。"), ("en", "I will start translating now.")] {
            var gate = TranslationLanguageGate(wearer: true, targetLanguage: language)
            XCTAssertTrue(gate.admit(source("지금 통역을 시작하겠습니다")))
            XCTAssertTrue(gate.admit(.sourceLinked(sourceID: "s", outputID: "o")))
            XCTAssertTrue(gate.admit(spoken(text)), language)
            XCTAssertTrue(gate.admit(audio()), language)
        }
    }
    func testKoreanSourceTagDoesNotAdmitMostlyEnglishWearerSpeech() {
        XCTAssertEqual(TranslationSourceClassifier.classify(text: "안녕 I can watch videos and shop here", final: true, language: "ko", wearer: true), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.classify(text: "안녕하세요 지금부터 통역을 시작합니다", final: true, language: "ko", wearer: true), .accepted)
    }
    /// #408: while the glasses recognize the wearer's Korean, the phone microphone is kept from the partner lane.
    @MainActor func testWearerSpeechHoldsPartnerMicrophoneBriefly() async {
        var now: Int64 = 0
        let router = TranslationRouter(partnerLanguage: "en", speaker: { _ in throw TranslationOutputFailure.routeOrPlayback },
                                       clock: { now })
        XCTAssertFalse(router.wearerIsSpeaking)
        router.receive(wearer: true, token: router.wearerEpoch.token, event: source("만나서 즐거웠습니다", final: false))
        XCTAssertTrue(router.wearerIsSpeaking)
        now = TranslationRouter.wearerSpeechHoldMilliseconds - 1
        XCTAssertTrue(router.wearerIsSpeaking)
        now = TranslationRouter.wearerSpeechHoldMilliseconds + 1
        XCTAssertFalse(router.wearerIsSpeaking)
        await router.close()
    }
    @MainActor func testRejectedWearerOutputLeavesNeitherCaptionNorPlayback() async {
        let router = TranslationRouter(partnerLanguage: "en", speaker: { _ in throw TranslationOutputFailure.routeOrPlayback })
        let token = router.wearerEpoch.token
        router.receive(wearer: true, token: token, event: source("지금부터 통역을 시작하겠습니다"))
        router.receive(wearer: true, token: token, event: .sourceLinked(sourceID: "s", outputID: "o"))
        router.receive(wearer: true, token: token, event: spoken("I will start translating now."))
        XCTAssertEqual(router.turns.first?.translatedText, "I will start translating now.")
        router.receive(wearer: true, token: token, event: spoken(String(repeating: "Unrelated English speech. ", count: 10)))
        router.receive(wearer: true, token: token, event: audio())
        XCTAssertTrue(router.turns.isEmpty)
        XCTAssertNil(router.failure)
        await router.close()
    }
    func testLanguageGatePartnerRejectsKoreanCodeOrStrongKoreanScript() {
        var gate = TranslationLanguageGate(wearer: false)
        XCTAssertFalse(gate.admit(source("John Smith", id: "coded", language: "ko-KR")))
        XCTAssertFalse(gate.admit(source("안녕하세요", id: "script", language: nil)))
        XCTAssertTrue(gate.admit(source("你好", id: "foreign", language: "zh")))
    }
    func testRejectedSourceDoesNotRegainAdmissionFromOutOfOrderPartial() {
        var gate = TranslationLanguageGate(wearer: false)
        XCTAssertFalse(gate.admit(source()))
        XCTAssertFalse(gate.admit(source("你好", final: false, language: "zh")))
    }
    func testLanguageGateRejectionHistoryIsBounded() {
        var gate = TranslationLanguageGate(wearer: false)
        for n in 0...200 { XCTAssertFalse(gate.admit(source(id: "s\(n)"))) }
        XCTAssertTrue(gate.admit(.sourceLinked(sourceID: "s0", outputID: "old")))
        XCTAssertTrue(gate.admit(audio("old", item: "old")))
        XCTAssertTrue(gate.admit(.sourceLinked(sourceID: "s200", outputID: "recent")))
        XCTAssertFalse(gate.admit(audio("recent", item: "recent")))
    }
    func testAdmissionEchoAndLanguageGateCompositionDoesNotPlayCapturedOutput() {
        var echo = TranslationPlaybackEchoGuard(); echo.output(phone: true, event: spoken("你好"))
        echo.playback(phone: true, responseID: "r", audible: true, nowMilliseconds: 100)
        let captured = source("你好", language: "zh")
        var admission = TranslationSourceAdmission(wearer: false)
        var delivered: [TranslationAdmissionAction] = []
        delivered += admission.route(.sourceLinked(sourceID: "s", outputID: "o"), nowMilliseconds: 200)
        delivered += admission.route(audio(), nowMilliseconds: 200)
        delivered += admission.route(captured, nowMilliseconds: 200, playbackEcho: echo.matches(phone: true, source: captured, nowMilliseconds: 200))
        var language = TranslationLanguageGate(wearer: false)
        let audioEvents = delivered.compactMap { action -> TranslationEvent? in
            guard case .deliver(let event) = action, language.admit(event), case .audio = event else { return nil }; return event
        }
        XCTAssertTrue(audioEvents.isEmpty); XCTAssertEqual(admission.bufferedBytes, 0)
    }
}
