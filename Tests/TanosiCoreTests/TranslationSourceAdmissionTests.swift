import XCTest
@testable import TanosiCore

final class TranslationSourceAdmissionTests: XCTestCase {
    func testAcceptedEnglishSourceReleasesLateTranslationAndSpeechAfterPendingExpiry() {
        var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
        _ = admission.route(.sourceLinked(sourceID: "source", outputID: "output"), nowMilliseconds: 0)
        _ = admission.route(.responseLinked(responseID: "response", outputID: "output"), nowMilliseconds: 0)
        _ = admission.route(.translated(responseID: "response", itemID: "output", text: "좋은 아침", final: false, audioTranscript: false, speakerID: nil), nowMilliseconds: 0)
        _ = admission.advance(nowMilliseconds: 30_001)
        _ = admission.route(.source(itemID: "source", text: "Did you have breakfast?", final: true, language: "en", speakerID: nil), nowMilliseconds: 30_002)
        let text = TranslationEvent.translated(responseID: "response", itemID: "output", text: "아침 드셨어요?", final: true, audioTranscript: false, speakerID: nil)
        XCTAssertTrue(admission.route(text, nowMilliseconds: 30_003).contains(.deliver(text)))
        let audio = TranslationEvent.audio(responseID: "response", itemID: "output", pcm24k: Data([1, 0]))
        XCTAssertTrue(admission.route(audio, nowMilliseconds: 30_004).contains(.deliver(audio)))
        XCTAssertTrue(admission.route(.responseDone(responseID: "response", status: .completed), nowMilliseconds: 30_005)
            .contains(.deliver(.responseDone(responseID: "response", status: .completed))))
    }
    func testProviderTaggedShortEnglishTurnsReleaseKoreanTextAndAudio() {
        var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
        for (index, phrase) in ["Good morning.", "y luego."].enumerated() {
            let source = "source-\(index)", output = "output-\(index)", response = "response-\(index)"
            let now = Int64(index * 10_000)
            _ = admission.route(.sourceLinked(sourceID: source, outputID: output), nowMilliseconds: now)
            _ = admission.route(.responseLinked(responseID: response, outputID: output), nowMilliseconds: now)
            _ = admission.route(.translated(responseID: response, itemID: output, text: "좋은 아침입니다.", final: false, audioTranscript: false, speakerID: nil), nowMilliseconds: now)
            let released = admission.route(.source(itemID: source, text: phrase, final: false, language: "en", speakerID: nil), nowMilliseconds: now + 1)
            XCTAssertTrue(released.contains(.deliver(.translated(responseID: response, itemID: output, text: "좋은 아침입니다.", final: false, audioTranscript: false, speakerID: nil))))
            let audio = admission.route(.audio(responseID: response, itemID: output, pcm24k: Data([1, 0])), nowMilliseconds: now + 2)
            XCTAssertTrue(audio.contains(.deliver(.audio(responseID: response, itemID: output, pcm24k: Data([1, 0])))))
            _ = admission.route(.responseDone(responseID: response, status: .completed), nowMilliseconds: now + 3)
        }
    }
    func testFirstEnglishSentenceSurvivesMissingProviderSourceLink() {
        var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
        _ = admission.route(.responseLinked(responseID: "bootstrap", outputID: "unused"), nowMilliseconds: 0)
        _ = admission.route(.responseDone(responseID: "bootstrap", status: .completed), nowMilliseconds: 0)
        _ = admission.route(.sourceLinked(sourceID: "spoken", outputID: "unmatched"), nowMilliseconds: 1)
        _ = admission.route(.responseLinked(responseID: "first", outputID: "translation"), nowMilliseconds: 1)
        _ = admission.route(.translated(responseID: "first", itemID: "translation", text: "좋은 아침입니다.", final: true, audioTranscript: false, speakerID: nil), nowMilliseconds: 2)
        let released = admission.route(.source(itemID: "spoken", text: "Good morning.", final: true, language: "en", speakerID: nil), nowMilliseconds: 3)
        XCTAssertTrue(released.contains { action in
            if case .deliver(.translated(_, _, let text, _, _, _)) = action { return text == "좋은 아침입니다." }
            return false
        })
    }
    func testEachUnlinkedEnglishTurnRecoversCaptionAndAudio() {
        var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
        for (index, sourceText) in ["Good morning.", "Did you sleep well?"].enumerated() {
            let sourceID = "source-\(index)"
            let responseID = "response-\(index)"
            let outputID = "output-\(index)"
            let time = Int64(index * 10)
            _ = admission.route(.source(itemID: sourceID, text: sourceText, final: true, language: "en", speakerID: nil), nowMilliseconds: time)
            _ = admission.route(.responseLinked(responseID: responseID, outputID: outputID), nowMilliseconds: time + 1)
            let text = admission.route(.translated(responseID: responseID, itemID: outputID, text: "좋은 아침입니다.", final: true, audioTranscript: false, speakerID: nil), nowMilliseconds: time + 2)
            XCTAssertTrue(text.contains { action in
                if case .deliver(.translated(let id, _, _, _, _, _)) = action { return id == responseID }
                return false
            })
            let audio = admission.route(.audio(responseID: responseID, itemID: outputID, pcm24k: Data([1, 0])), nowMilliseconds: time + 3)
            XCTAssertTrue(audio.contains(.deliver(.audio(responseID: responseID, itemID: outputID, pcm24k: Data([1, 0])))))
            _ = admission.route(.responseDone(responseID: responseID, status: .completed), nowMilliseconds: time + 4)
        }
    }
    func testFirstShortEnglishPhraseReleasesKoreanTranslationImmediately() {
        var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
        _ = admission.route(.sourceLinked(sourceID: "s", outputID: "o"), nowMilliseconds: 0)
        _ = admission.route(.responseLinked(responseID: "r", outputID: "o"), nowMilliseconds: 1)
        _ = admission.route(.translated(responseID: "r", itemID: "o", text: "좋은 아침입니다.", final: false, audioTranscript: false, speakerID: nil), nowMilliseconds: 2)
        let released = admission.route(.source(itemID: "s", text: "Good morning", final: false, language: "en", speakerID: nil), nowMilliseconds: 3)
        XCTAssertTrue(released.contains { action in
            if case .deliver(.translated(_, _, let text, _, _, _)) = action { return text == "좋은 아침입니다." }
            return false
        })
    }
    func testEnglishTranslationStreamsBeforeSourceLanguageTagArrives() {
        var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
        _ = admission.route(.sourceLinked(sourceID: "s", outputID: "o"), nowMilliseconds: 0)
        _ = admission.route(.responseLinked(responseID: "r", outputID: "o"), nowMilliseconds: 1)
        _ = admission.route(.translated(responseID: "r", itemID: "o", text: "잠시만 기다려 주세요.", final: false, audioTranscript: false, speakerID: nil), nowMilliseconds: 2)
        let released = admission.route(.source(itemID: "s", text: "Please", final: false, language: nil, speakerID: nil), nowMilliseconds: 3)
        XCTAssertTrue(released.contains { action in
            if case .deliver(.translated(_, _, let text, _, _, _)) = action { return text == "잠시만 기다려 주세요." }
            return false
        })
    }
func testEnglishTextKeepsSourceWhenResponseUsesAnotherOutputItem() {
    var admission = TranslationSourceAdmission(wearer: false, selectedLanguage: "en")
    _ = admission.route(.responseLinked(responseID: "r", outputID: "source-linked"), nowMilliseconds: 0)
    _ = admission.route(.sourceLinked(sourceID: "s", outputID: "source-linked"), nowMilliseconds: 1)
    _ = admission.route(.translated(responseID: "r", itemID: "text-item", text: "좋은 아침입니다.", final: true, audioTranscript: false, speakerID: nil), nowMilliseconds: 2)
    let released = admission.route(.source(itemID: "s", text: "Good morning.", final: true, language: "en", speakerID: nil), nowMilliseconds: 3)
    XCTAssertTrue(released.contains { action in
        if case .deliver(.translated(_, _, let text, _, _, _)) = action { return text == "좋은 아침입니다." }
        return false
    })
}
    private struct Harness {
        var machine: TranslationSourceAdmission
        var now: Int64 = 0
        var actions: [TranslationAdmissionAction] = []
        init(wearer: Bool = false, final: Bool = false, selected: String? = nil) {
            machine = .init(wearer: wearer, selectedLanguage: selected, requireFinalSource: final)
        }
        mutating func send(_ event: TranslationEvent, echo: Bool = false) { actions += machine.route(event, nowMilliseconds: now, playbackEcho: echo) }
        mutating func time(_ value: Int64) { now = value; actions += machine.advance(nowMilliseconds: now) }
        mutating func source(_ text: String, final: Bool = false, language: String? = nil, id: String = "s", echo: Bool = false) {
            send(.source(itemID: id, text: text, final: final, language: language, speakerID: nil), echo: echo)
        }
        mutating func link(_ response: String = "r", source: String = "s") { send(.sourceLinked(sourceID: source, outputID: "o-" + response)); send(.responseLinked(responseID: response, outputID: "o-" + response)) }
        mutating func audio(_ response: String = "r", data: Data = Data(repeating: 1, count: 48)) { send(.audio(responseID: response, itemID: "o-" + response, pcm24k: data)) }
        mutating func done(_ response: String = "r", status: TranslationResponseStatus = .completed) { send(.responseDone(responseID: response, status: status)) }
        mutating func text(_ value: String, response: String = "r") { send(.translated(responseID: response, itemID: "o-" + response, text: value, final: true, audioTranscript: true, speakerID: nil)) }
        var audioIDs: [String] { actions.compactMap { if case .deliver(.audio(let id, _, _)) = $0 { return id }; return nil } }
        var warnings: Int { actions.filter { if case .unresolvedAudio = $0 { return true }; return false }.count }
        var waits: Int { actions.filter { if case .waiting = $0 { return true }; return false }.count }
        var completions: [TranslationEvent] { actions.compactMap { if case .deliver(let event) = $0, case .responseDone = event { return event }; return nil } }
        var captions: [String] { actions.compactMap { if case .deliver(.translated(_, _, let text, _, _, _)) = $0 { return text }; return nil } }
    }

    func testKoreanCapturedByBothInputsPlaysOnlyWearerLane() {
        for wearer in [true, false] {
            var h = Harness(wearer: wearer); h.link(); h.audio(); h.source("안녕하세요")
            XCTAssertEqual(h.audioIDs.count, wearer ? 1 : 0)
            h.source("안녕하세요", final: true, language: "ko"); h.done()
            XCTAssertEqual(h.completions.count, wearer ? 1 : 0); XCTAssertEqual(h.warnings, 0)
        }
    }
    func testAddedPartnerLanguagesAreAdmittedByScriptOrLatinWords() {
        let verdict = TranslationSourceClassifier.selectedLanguageVerdict
        XCTAssertEqual(verdict("مرحبا كيف حالك", true, "ar", nil), .accepted)
        XCTAssertEqual(verdict("آپ کیسے ہیں", true, "ur", nil), .accepted)
        XCTAssertEqual(verdict("שלום מה שלומך", true, "he", nil), .accepted)
        XCTAssertEqual(verdict("आप कैसे हैं", true, "hi", nil), .accepted)
        XCTAssertEqual(verdict("שלום", true, "ar", nil), .rejected)
        XCTAssertEqual(verdict("مرحبا", true, "hi", nil), .rejected)
        XCTAssertEqual(verdict("आप कैसे हैं", true, "es", nil), .rejected)
        XCTAssertEqual(verdict("안녕하세요", true, "he", nil), .rejected)
        for language in ["ms", "fil", "nb", "da", "sv"] {
            XCTAssertEqual(verdict("Salamat po", true, language, nil), .accepted, language)
            XCTAssertEqual(verdict("안녕하세요", true, language, nil), .rejected, language)
        }
        XCTAssertEqual(TranslationSourceClassifier.normalizedLanguage("no"), "nb")
        XCTAssertEqual(TranslationSourceClassifier.normalizedLanguage("tl"), "fil")
        XCTAssertEqual(TranslationSourceClassifier.normalizedLanguage("iw"), "he")
        XCTAssertEqual(TranslationSourceClassifier.normalizedLanguage("fil-PH"), "fil")
    }
    func testFirstRecognizedWordsAppearWithoutWaitingForSentenceEnd() {
        XCTAssertEqual(TranslationSourceClassifier.classify(text: "네", final: false, language: "ko", wearer: true), .pending)
        XCTAssertEqual(TranslationSourceClassifier.classify(text: "Hello", final: false, language: "en", wearer: false), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.classify(text: "안녕하세요", final: false, language: "en", wearer: false), .pending)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "مرحبا", final: false, expected: "en"), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "Hello مرحبا", final: false, expected: "en"), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "Hello", final: true, expected: "en"), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "café", final: true, expected: "en"), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "y luego.", final: true, expected: "en"), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "y luego", final: false, expected: "en"), .pending)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "and then.", final: true, expected: "en"), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "y luego", final: false, expected: "en", providerLanguage: "en"), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "y luego.", final: true, expected: "en", providerLanguage: "en"), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "مرحبا", final: true, expected: "en", providerLanguage: "en"), .rejected)
        var english = Harness(selected: "en")
        english.link(); english.source("Hello", final: true, language: "en")
        english.text("안녕하세요"); english.audio(); english.done()
        XCTAssertEqual(english.captions, ["안녕하세요"])
        var mislabeled = Harness(selected: "en")
        mislabeled.link(); mislabeled.source("Nice to meet you", final: true, language: "ko")
        mislabeled.text("만나서 반갑습니다"); mislabeled.audio(); mislabeled.done()
        XCTAssertTrue(mislabeled.captions.isEmpty)
        XCTAssertTrue(mislabeled.audioIDs.isEmpty)
    }
    func testAcceptedPartnerAudioFinishesAfterProviderCancellation() {
        var partner = Harness(selected: "en")
        partner.link(); partner.source("Hello there", final: true, language: "en")
        partner.audio(); partner.done(status: .cancelled)
        XCTAssertEqual(partner.audioIDs, ["r"])
        XCTAssertEqual(partner.completions, [.responseDone(responseID: "r", status: .completed)])

        var rejected = Harness(selected: "en")
        rejected.link(); rejected.audio(); rejected.source("안녕하세요", final: true, language: "ko")
        rejected.done(status: .cancelled)
        XCTAssertTrue(rejected.audioIDs.isEmpty)
        XCTAssertTrue(rejected.completions.isEmpty)
    }
    func testForeignLanguagesCapturedByBothInputsPlayOnlyPartnerLane() {
        for (text, code) in [("你好", "zh"), ("こんにちは", "ja"), ("Hello there", "en")] {
            for wearer in [true, false] {
                var h = Harness(wearer: wearer); h.link(); h.audio(); h.source(text, final: true, language: code); h.done()
                XCTAssertEqual(h.audioIDs.count, wearer ? 0 : 1); XCTAssertEqual(h.warnings, 0)
            }
        }
    }
    func testUnknownLanguageJapaneseTranscriptFromWearerDoesNotEnterKoreanChat() {
        var h = Harness(wearer: true)
        h.link(); h.audio(); h.source("こんにちは", final: true); h.text("Hello"); h.done()
        XCTAssertTrue(h.audioIDs.isEmpty)
        XCTAssertTrue(h.captions.isEmpty)
        XCTAssertTrue(h.completions.isEmpty)
    }
    func testPartnerAcceptsOnlySelectedSourceLanguageEvenWhenProviderEchoesPinnedCode() {
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "今日は 한국어", final: false, expected: "ja"), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "And then", final: false, expected: "ja"), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "こんにちは", final: false, expected: "ja"), .accepted)
        let samples = [("ja", "音声認識", "运动信息"), ("zh", "运动信息", "音声認識"),
                       ("en", "Voice recognition", "こんにちは"), ("es", "Buenos días", "Voice recognition"),
                       ("de", "Guten Morgen", "Voice recognition"), ("fr", "Bonjour tout le monde", "Voice recognition"),
                       ("it", "Buongiorno", "Voice recognition"), ("pt", "Bom dia", "Voice recognition"),
                       ("ru", "Доброе утро", "こんにちは"), ("pl", "Dzień dobry", "Voice recognition"),
                       ("vi", "Xin chào mọi người", "Voice recognition")]
        for (selected, allowed, denied) in samples {
            var accepted = Harness(selected: selected)
            accepted.link(); accepted.audio(); accepted.source(allowed, final: true, language: selected); accepted.done()
            XCTAssertEqual(accepted.audioIDs, ["r"], selected)
            var rejected = Harness(selected: selected)
            rejected.link(); rejected.audio(); rejected.source(denied, final: true, language: selected); rejected.done()
            XCTAssertTrue(rejected.audioIDs.isEmpty, selected)
        }
        for (selected, phrase) in [("en", "Hello"), ("ru", "Привет")] {
            var short = Harness(selected: selected)
            short.link(); short.audio(); short.source(phrase, final: true, language: selected); short.done()
            XCTAssertEqual(short.audioIDs, ["r"], selected)
        }
        var wrongEnglish = Harness(selected: "en")
    wrongEnglish.link(); wrongEnglish.audio(); wrongEnglish.source("안녕하세요", final: true, language: "ko"); wrongEnglish.done()
        XCTAssertTrue(wrongEnglish.audioIDs.isEmpty)
    }
    func testPartnerStopsAlreadyReleasedResponseWhenKoreanAppearsInPartialSource() {
        var partner = Harness(selected: "ja")
        partner.link(); partner.audio(); partner.source("こんにちは", language: "ja")
        XCTAssertEqual(partner.audioIDs, ["r"])
        partner.source("こんにちは 한국어", language: "ja")
        XCTAssertEqual(partner.completions, [.responseDone(responseID: "r", status: .cancelled)])
    }
    func testPinnedKoreanDoesNotAdmitShortEnglishDuringOverlap() {
        for text in ["It's.", "And.", "It."] {
            var wearer = Harness(wearer: true)
            wearer.link(); wearer.audio(); wearer.source(text, final: true, language: "ko"); wearer.done()
            XCTAssertTrue(wearer.audioIDs.isEmpty, text)
            XCTAssertTrue(wearer.captions.isEmpty, text)
        }
        var wearer = Harness(wearer: true)
        wearer.link(); wearer.audio(); wearer.source("안녕하세요", final: true, language: "ko"); wearer.done()
        XCTAssertEqual(wearer.audioIDs, ["r"])
    }
    func testEverySupportedForeignLanguageKeepsItsSourceInPartnerLane() {
        for language in TranslationConfiguration.audioLanguages where language != "ko" {
            var wearer = Harness(wearer: true)
            wearer.link(); wearer.audio(); wearer.source("Hello there", final: true, language: language); wearer.done()
            XCTAssertTrue(wearer.audioIDs.isEmpty, language)
            var partner = Harness()
            partner.link(); partner.audio(); partner.source("Hello there", final: true, language: language); partner.done()
            XCTAssertEqual(partner.audioIDs, ["r"], language)
        }
    }
    func testCrossMicrophoneEchoRejectsPartnerResponseBeforeAudio() {
        var h = Harness()
        h.link(); h.source("本当にいい経験ですね", echo: true); h.audio()
        XCTAssertTrue(h.audioIDs.isEmpty)
        h.source("本当にいい経験ですね", final: true, language: "ja", echo: true); h.done()
        XCTAssertTrue(h.audioIDs.isEmpty)
        XCTAssertTrue(h.completions.isEmpty)
    }
    func testClearPartialStreamsWithoutWaitingForFinalOrExpiringReleasedAudio() {
        var h = Harness(wearer: true); h.link(); h.source("안녕하세요")
        for _ in 0..<121 { h.audio() }
        h.time(20_000); XCTAssertEqual(h.audioIDs.count, 121); XCTAssertEqual(h.warnings, 0)
        XCTAssertEqual(h.machine.bufferedBytes, 0); h.done(); XCTAssertEqual(h.machine.pendingCount, 0)
    }
    func testShortLatinNameWaitsUntilClearForeignPhrase() {
        var h = Harness(); h.link(); h.audio(); h.source("John Smith"); XCTAssertTrue(h.audioIDs.isEmpty)
        h.source("John Smith is here"); XCTAssertEqual(h.audioIDs, ["r"])
    }
    func testShortEnglishPartialDoesNotDiscardLaterConfirmedTranslation() {
        var h = Harness(selected: "en"); h.link()
        h.source("Hotel", language: "en"); h.text("호텔"); h.audio()
    XCTAssertEqual(h.audioIDs, ["r"])
        h.source("Hotel prices are very high", final: true, language: "en")
        XCTAssertEqual(h.audioIDs, ["r"])
        XCTAssertEqual(h.captions, ["호텔"])
        XCTAssertEqual(h.warnings, 0)
    }
    func testOnlyOneRecentConfirmedSourceRecoversMissingProviderLink() {
        var h = Harness(selected: "es")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.source("¿Qué cosas le sorprendieron?", language: "es")
        h.text("무엇이 가장 놀라웠나요?"); h.audio(); h.done(); h.time(12_000)
        XCTAssertEqual(h.audioIDs, ["r"])
        XCTAssertEqual(h.captions, ["무엇이 가장 놀라웠나요?"])
        XCTAssertEqual(h.warnings, 0)
    }
    func testEnglishCompletionKeepsBufferedKoreanTextUntilSourceArrives() {
        var h = Harness(selected: "en")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.text("무엇이 가장 놀라웠나요?"); h.done()
        XCTAssertTrue(h.captions.isEmpty)
        h.send(.sourceLinked(sourceID: "s", outputID: "o-r"))
        h.source("What are some things that shocked you", final: true, language: "en")
        XCTAssertEqual(h.captions, ["무엇이 가장 놀라웠나요?"])
        XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .completed)])
    }
    func testCancelledEnglishResponseKeepsKoreanTextUntilExactSourceArrives() {
        var h = Harness(selected: "en")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.text("어떤 일을 하세요?")
        h.done(status: .cancelled)
        XCTAssertTrue(h.captions.isEmpty)
        h.send(.sourceLinked(sourceID: "s", outputID: "o-r"))
        h.source("What do you do?", final: true, language: "en")
        XCTAssertEqual(h.captions, ["어떤 일을 하세요?"])
        XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .completed)])
    }
func testIncompletePartnerResponseKeepsTranslationAndAudioUntilSourceArrives() {
var h = Harness(selected: "es")
h.send(.responseLinked(responseID: "r", outputID: "o-r"))
h.text("좋은 아침입니다."); h.audio(); h.done(status: .incomplete)
XCTAssertTrue(h.captions.isEmpty); XCTAssertTrue(h.audioIDs.isEmpty)
h.send(.sourceLinked(sourceID: "s", outputID: "o-r"))
h.source("Buenos días.", final: true, language: "es")
XCTAssertEqual(h.captions, ["좋은 아침입니다."])
XCTAssertEqual(h.audioIDs, ["r"])
XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .completed)])
}
func testIncompleteResponseCompletesAlreadyAdmittedPartnerLane() {
var h = Harness(selected: "es")
h.source("Buenos días.", final: true, language: "es")
h.link(); h.text("좋은 아침입니다."); h.audio(); h.done(status: .incomplete)
XCTAssertEqual(h.captions, ["좋은 아침입니다."])
XCTAssertEqual(h.audioIDs, ["r"])
XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .completed)])
}
    func testEnglishTranslationWaitsForItsExactSourceLink() {
        var h = Harness(selected: "en")
        h.source("Did you have breakfast?", final: true, language: "en", id: "first")
        h.source("What time do you finish work?", final: true, language: "en", id: "second")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.text("몇 시에 일을 마치세요?")
        XCTAssertTrue(h.captions.isEmpty)
        XCTAssertEqual(h.machine.pendingCount, 1)
        h.send(.sourceLinked(sourceID: "second", outputID: "o-r"))
        h.done()
        XCTAssertEqual(h.captions.last, "몇 시에 일을 마치세요?")
    }
    func testUnlinkedEnglishCaptionDoesNotAdmitKoreanEcho() {
        var h = Harness(selected: "en")
        h.source("안녕하세요", final: true, language: "ko")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.text("안녕하세요")
        XCTAssertTrue(h.captions.isEmpty)
    }
    func testMissingProviderLinkRecoversEverySelectedPartnerLanguage() {
        let samples = [("ja", "音声認識"),
                       ("zh", "运动信息"), ("es", "Buenos días"), ("de", "Guten Morgen"),
                       ("fr", "Bonjour tout le monde"), ("it", "Buongiorno"),
                       ("pt", "Bom dia"), ("ru", "Доброе утро"), ("pl", "Dzień dobry"),
                       ("vi", "Xin chào mọi người")]
        for (language, source) in samples {
            var h = Harness(selected: language)
            h.send(.responseLinked(responseID: "r", outputID: "o-r"))
            h.source(source, final: true, language: language)
            h.text("안녕하세요"); h.audio(); h.done(); h.time(12_000)
            XCTAssertEqual(h.audioIDs, ["r"], language)
            XCTAssertEqual(h.captions, ["안녕하세요"], language)
            XCTAssertEqual(h.warnings, 0, language)
        }
    }
    func testMissingProviderLinkDoesNotGuessAcrossMultipleSources() {
        var h = Harness(selected: "en")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.source("What are some things that shocked you", language: "en", id: "s1")
        h.source("How did you respond to that news", language: "en", id: "s2")
        h.text("무엇이 놀라웠나요?"); h.audio(); h.done(); h.time(12_000)
        XCTAssertTrue(h.audioIDs.isEmpty)
        XCTAssertTrue(h.captions.isEmpty)
        XCTAssertEqual(h.warnings, 1)
    }
    func testMissingProviderLinkDoesNotUseKoreanEchoAsPartnerSource() {
        var h = Harness(selected: "en")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.source("안녕하세요", final: true, language: "ko")
        h.audio(); h.time(12_000)
        XCTAssertTrue(h.audioIDs.isEmpty)
        XCTAssertEqual(h.warnings, 1)
    }
    func testLateConflictingProviderLinkRevokesInferredResponse() {
        var h = Harness(selected: "es")
        h.send(.responseLinked(responseID: "r", outputID: "o-r"))
        h.source("¿Qué cosas le sorprendieron?", language: "es")
        h.audio()
        XCTAssertEqual(h.audioIDs, ["r"])
        h.send(.sourceLinked(sourceID: "different", outputID: "o-r"))
        XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .cancelled)])
    }
    func testMixedNameCanBeCorrectedByFinalKoreanLanguage() {
        var h = Harness(wearer: true); h.link(); h.audio(); h.source("John Smith")
        h.source("John Smith가 지금 도착했습니다", final: true, language: "ko"); XCTAssertEqual(h.audioIDs, ["r"])
    }
    func testAdmittedKoreanIsNotFrozenByAmbiguousPartial() {
        var h = Harness(wearer: true); h.link(); h.source("안녕하세요"); h.audio(); h.source("John Smith"); h.audio()
        XCTAssertEqual(h.audioIDs, ["r", "r"])
    }
    func testExactLateEdgesNeverBorrowAnotherSourcesVerdict() {
        var h = Harness(wearer: true); h.audio("r1"); h.done("r1"); h.audio("r2"); h.done("r2")
        h.source("안녕하세요", final: true, language: "ko", id: "good"); h.source("Hello there", final: true, language: "en", id: "bad")
        h.link("r2", source: "good"); XCTAssertTrue(h.audioIDs.isEmpty)
        h.link("r1", source: "bad"); XCTAssertEqual(h.audioIDs, ["r2"])
    }
    func testMissingIdentityExpiresExactlyOnceAndLateEdgesCannotRevive() {
        var h = Harness(); h.audio(); h.done(); h.time(11_999); XCTAssertEqual(h.warnings, 0); XCTAssertEqual(h.waits, 1)
        h.time(12_000); XCTAssertEqual(h.warnings, 1); h.link(); h.source("你好", final: true, language: "zh"); h.time(30_000)
        XCTAssertTrue(h.audioIDs.isEmpty); XCTAssertEqual(h.warnings, 1)
        h.link("next", source: "s"); h.audio("next"); XCTAssertEqual(h.audioIDs, ["next"])
    }
    func testFinalUncertainWarnsOnlyWearerAndContradictoryScriptIsNotForeign() {
        for wearer in [true, false] {
            var h = Harness(wearer: wearer); h.link(); h.audio(); h.source("1234", final: true)
            XCTAssertEqual(h.warnings, wearer ? 1 : 0); XCTAssertTrue(h.audioIDs.isEmpty)
        }
        var h = Harness(); h.link(); h.audio(); h.source("안녕하세요", final: true, language: "zh")
        XCTAssertTrue(h.audioIDs.isEmpty); XCTAssertEqual(h.warnings, 0)
    }
    func testLateUncertainFinalCancelsOnlyItsPreviouslyReleasedResponse() {
        for (text, language) in [("안녕하세요", "zh" as String?), ("1234", nil)] {
            var h = Harness(); h.link(); h.source("你好"); h.audio(); h.source(text, final: true, language: language)
            XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .cancelled)])
            h.link("next", source: "s2"); h.source("你好", final: true, language: "zh", id: "s2"); h.audio("next")
            XCTAssertEqual(h.audioIDs, ["r", "next"])
        }
    }
    func testCompletedResponseMayBeRevokedByLateFinalAndThenDropsCaption() {
        var h = Harness(); h.link(); h.source("你好"); h.audio(); h.done(); h.source("1234", final: true); h.text("must drop")
        XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .completed), .responseDone(responseID: "r", status: .cancelled)])
        XCTAssertTrue(h.captions.isEmpty)
    }
    func testPartnerOnlyModeRequiresFinalSourceBeforeAudio() {
        var h = Harness(final: true); h.link(); h.source("你好"); h.audio(); XCTAssertTrue(h.audioIDs.isEmpty)
        h.source("你好", final: true, language: "zh"); XCTAssertEqual(h.audioIDs, ["r"]); XCTAssertTrue(h.completions.isEmpty)
    }
    func testPartnerOnlyModeDoesNotLockFollowingTurnsToWrongLanguage() {
        var h = Harness(final: true)
        for n in 0..<8 {
            let id = "r\(n)"; h.link(id, source: id); h.audio(id); h.source(n % 2 == 0 ? "안녕하세요" : "你好", final: true, language: n % 2 == 0 ? "ko" : "zh", id: id); h.done(id)
        }
        XCTAssertEqual(h.audioIDs, ["r1", "r3", "r5", "r7"])
    }
    func testPolicyTighteningCancelsUnconfirmedStreamWithoutResettingNextTurn() {
        var h = Harness(); h.link(); h.source("你好"); h.audio()
        h.actions += h.machine.updatePolicy(requireFinalSource: true)
        XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .cancelled)])
        h.link("next", source: "s2"); h.source("你好", final: true, language: "zh", id: "s2"); h.audio("next")
        XCTAssertEqual(h.audioIDs, ["r", "next"])
    }
    func testFinalVerdictCannotBeOverwrittenByOutOfOrderPartial() {
        var h = Harness(); h.link(); h.source("你好", final: true, language: "zh"); h.source("안녕하세요"); h.audio()
        XCTAssertEqual(h.audioIDs, ["r"])
    }
    func testCompletedStreamDropsReplayedPCMAndDoneButAllowsLateCaption() {
        var h = Harness(); h.link(); h.source("你好", final: true, language: "zh"); h.audio(); h.done(); h.audio(); h.done(); h.text("안녕하세요")
        XCTAssertEqual(h.audioIDs, ["r"]); XCTAssertEqual(h.completions.count, 1); XCTAssertEqual(h.captions, ["안녕하세요"])
    }
    func testIdenticalWordsInSeparateUtterancesAreAllPlayed() {
        var h = Harness()
        for n in 0..<3 { let id = "r\(n)"; h.link(id, source: id); h.source("你好", final: true, language: "zh", id: id); h.audio(id); h.done(id) }
        XCTAssertEqual(h.audioIDs, ["r0", "r1", "r2"])
    }
    func testOneSourceCanOwnMultipleOutputResponses() {
        var h = Harness(); h.source("你好", final: true, language: "zh")
        for id in ["a", "b"] { h.link(id); h.audio(id); h.done(id) }
        XCTAssertEqual(h.audioIDs, ["a", "b"])
    }
    func testProviderCancellationBeforeReleasePermanentlyDropsBufferedAudio() {
        var h = Harness(); h.audio(); h.done(status: .cancelled); h.link(); h.source("你好", final: true, language: "zh"); h.audio()
        XCTAssertTrue(h.audioIDs.isEmpty); XCTAssertEqual(h.machine.bufferedBytes, 0); XCTAssertEqual(h.warnings, 0)
    }
    func testProviderFailureAfterReleaseCancelsOnlyThatOutput() {
        var h = Harness(); h.link(); h.source("你好"); h.audio(); h.done(status: .failed)
        XCTAssertEqual(h.completions, [.responseDone(responseID: "r", status: .cancelled)])
    }
    func testPCMAndPendingLimitsAreBoundedAndReportOnlyLostAudio() {
        var oversized = Harness(); oversized.audio(data: Data(repeating: 0, count: 1_440_002))
        XCTAssertEqual(oversized.warnings, 1); XCTAssertEqual(oversized.machine.bufferedBytes, 0)
        var many = Harness(); for n in 0..<9 { many.audio("r\(n)") }
        XCTAssertEqual(many.machine.pendingCount, 8); XCTAssertEqual(many.warnings, 1)
        many.time(12_000); XCTAssertEqual(many.warnings, 9); XCTAssertEqual(many.machine.pendingCount, 0)
    }
    func testMetadataCharacterAndEventLimitsDoNotReportAudioLoss() {
        var large = Harness(); large.text(String(repeating: "a", count: 64_001))
        XCTAssertEqual(large.machine.pendingCount, 0); XCTAssertEqual(large.warnings, 0)
        var many = Harness(); for _ in 0..<1_025 { many.text("") }
        XCTAssertEqual(many.machine.pendingCount, 0); XCTAssertEqual(many.warnings, 0)
    }
    func testFinishAndCloseDiscardUnresolvedAudioWithoutLateResurrection() {
        var h = Harness(); h.audio(); h.actions += h.machine.finishPending()
        XCTAssertEqual(h.machine.pendingCount, 0); XCTAssertEqual(h.warnings, 0)
        h.machine.close(); h.link(); h.source("你好", final: true, language: "zh"); h.audio(); h.time(30_000)
        XCTAssertTrue(h.audioIDs.isEmpty); XCTAssertEqual(h.machine.bufferedBytes, 0)
    }
    func testBufferedPCMValueIsUnaffectedByCallerMutation() {
        var h = Harness(); var pcm = Data([1, 2]); h.audio(data: pcm); pcm[0] = 9
        h.link(); h.source("你好", final: true, language: "zh")
        XCTAssertTrue(h.actions.contains(.deliver(.audio(responseID: "r", itemID: "o-r", pcm24k: Data([1, 2])))))
    }
    func testEightLateIdentitiesRecoverInOriginalAudioOrder() {
        var h = Harness()
        for n in 0..<8 { h.audio("r\(n)"); h.done("r\(n)") }; h.time(2_500)
        XCTAssertEqual(h.waits, 8); XCTAssertEqual(h.warnings, 0)
        for n in (0..<8).reversed() { let id = "r\(n)"; h.source("你好", final: true, language: "zh", id: id); h.link(id, source: id) }
        XCTAssertEqual(h.audioIDs, (0..<8).map { "r\($0)" }); XCTAssertEqual(h.machine.bufferedBytes, 0)
    }
    func testKoreanAcknowledgementAndLanguageAliases() {
        for language: String? in [nil, "Korean", " ko_KR ", "kor", "unknown"] {
            XCTAssertEqual(TranslationSourceClassifier.classify(text: "네", final: true, language: language, wearer: true), .accepted)
        }
        for (raw, code) in [("English", "en"), ("eng", "en"), ("mandarin", "zh"), ("cmn", "zh"), ("zho", "zh"), ("Chinese", "zh"), ("jpn", "ja"), ("Japanese", "ja")] {
            XCTAssertEqual(TranslationSourceClassifier.normalizedLanguage(raw), code)
        }
        XCTAssertNil(TranslationSourceClassifier.normalizedLanguage("ar"))
    }
    func testEmptyResponsesAndMetadataExpiryDoNotStarveAudioSlots() {
        var h = Harness(); for n in 0..<20 { h.done("empty\(n)") }
        XCTAssertEqual(h.machine.pendingCount, 0)
        for n in 0..<8 { h.text("waiting", response: "r\(n)") }; h.time(30_000)
        XCTAssertEqual(h.machine.pendingCount, 0); XCTAssertEqual(h.warnings, 0)
        h.link("next"); h.source("你好", final: true, language: "zh"); h.audio("next"); XCTAssertEqual(h.audioIDs, ["next"])
    }
    func testEarlierIdentityExpiryReleasesFollowingKnownAudio() {
        var h = Harness(); h.audio("first"); h.time(500); h.audio("next"); h.link("next"); h.source("你好", final: true, language: "zh")
        XCTAssertTrue(h.audioIDs.isEmpty); h.time(12_000)
        XCTAssertEqual(h.audioIDs, ["next"]); XCTAssertEqual(h.warnings, 1)
    }
    func testAudioDeadlineStartsAtFirstPCMNotEarlierMetadata() {
        var h = Harness(); h.text("waiting"); h.time(28_000); h.audio(); h.time(31_000)
        XCTAssertEqual(h.machine.pendingCount, 1); XCTAssertEqual(h.warnings, 0); XCTAssertEqual(h.waits, 1)
        h.time(39_999); XCTAssertEqual(h.warnings, 0); h.time(40_000); XCTAssertEqual(h.warnings, 1)
    }
    func testEchoPartialWaitsAndFinalRevokesOnlyMatchingSource() {
        var h = Harness(); h.link(); h.audio(); h.source("你好", echo: true); XCTAssertTrue(h.audioIDs.isEmpty)
        h.source("你好", final: true, language: "zh", echo: true); XCTAssertTrue(h.audioIDs.isEmpty)
        h.link("next", source: "new"); h.source("你好", final: true, language: "zh", id: "new"); h.audio("next")
        XCTAssertEqual(h.audioIDs, ["next"])
    }
    func testIndonesianShortConversationalSpeechIsAdmittedImmediately() {
        for phrase in ["Iya", "Enggak", "Mau makan?", "Nanti dulu ya"] {
            XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: phrase, final: false, expected: "id"), .accepted)
        }
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "안녕하세요", final: false, expected: "id"), .rejected)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "สวัสดีครับ", final: false, expected: "id"), .rejected)
    }
    func testThaiScriptPartialTranscriptAdmitsPartnerAudioImmediately() {
        XCTAssertEqual(TranslationSourceClassifier.classify(text: "สวัสดี", final: false, language: "th", wearer: false), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "สวัสดี", final: false, expected: "th"), .accepted)
        XCTAssertEqual(TranslationSourceClassifier.selectedLanguageVerdict(text: "สวัสดี", final: false, expected: "ko"), .rejected)

        var partner = Harness(selected: "th")
        partner.link(); partner.audio(); partner.source("สวัสดี", language: "th")
        XCTAssertEqual(partner.audioIDs, ["r"])
    }
}
