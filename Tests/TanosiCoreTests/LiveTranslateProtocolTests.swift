import XCTest
@testable import TanosiCore

final class LiveTranslateProtocolTests: XCTestCase {
    func testSpeechSentenceChunkerEmitsCompletedSentencesWithoutBreakingDecimals() {
        var chunker = SpeechSentenceChunker()

        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "평점은 1.7이었습니다. ", final: false), ["평점은 1.7이었습니다."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "평점은 1.7이었습니다. 다음 문장", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "평점은 1.7이었습니다. 다음 문장입니다.", final: true), ["다음 문장입니다."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "중복", final: true), [])
    }

    func testSpeechSentenceChunkerStartsTTSAtSentenceEndBeforeFinalEvent() {
        var chunker = SpeechSentenceChunker()
        XCTAssertEqual(chunker.append(responseID: "short", cumulativeText: "안녕하세요.", final: false), ["안녕하세요."])
        XCTAssertEqual(chunker.append(responseID: "short", cumulativeText: "안녕하세요.", final: true), [])
    }

    func testSpeechSentenceChunkerStartsLongClauseAtCommaWithoutSplittingNumbers() {
        var chunker = SpeechSentenceChunker()
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "가격은 1,000원이고, ", final: false), ["가격은 1,000원이고,"])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "가격은 1,000원이고, 품질도 좋습니다.", final: true), ["품질도 좋습니다."])
    }

    func testSpeechSentenceChunkerStartsShortClauseAtComma() {
        var chunker = SpeechSentenceChunker()
        XCTAssertEqual(chunker.append(responseID: "short-clause", cumulativeText: "Please turn, ", final: false), ["Please turn,"])
    }
    func testSpeechPhraseChunkerSpeaksKoreanBeforeTheSentenceEnds() {
        var chunker = SpeechSentenceChunker(firstPhraseCharacters: 8, nextPhraseCharacters: 16)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 저는", final: false), ["제 이름은 김은찬이고"])
        // Later phrases wait for more text so speech requests stay few.
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 저는 서울에서 왔습니다", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 저는 서울에서 왔습니다.", final: true),
                       ["저는 서울에서 왔습니다."])
    }
    func testSpeechPhraseChunkerKeepsTheLastWordThatMayStillGrow() {
        var chunker = SpeechSentenceChunker(firstPhraseCharacters: 8)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello my good friend", final: false), ["Hello my good"])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello my good friends", final: true), ["friends"])
    }
    func testSpeechPhraseChunkerLeavesShortSpeechWhole() {
        var chunker = SpeechSentenceChunker(firstPhraseCharacters: 8)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "안녕하세요", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "안녕하세요", final: true), ["안녕하세요"])
    }
    func testSpeechPhraseChunkerCutsJapaneseAfterParticles() {
        var chunker = SpeechSentenceChunker(firstPhraseCharacters: 8)
        XCTAssertEqual(chunker.append(responseID: "ja", cumulativeText: "明日の午前中に東京駅で友達と会います", final: false), ["明日の午前中に東京駅で友達と"])
        XCTAssertEqual(chunker.append(responseID: "ja", cumulativeText: "明日の午前中に東京駅で友達と会います。", final: true), ["会います。"])
        // A particle-like kana inside a hiragana word is not a boundary.
        var words = SpeechSentenceChunker(firstPhraseCharacters: 1)
        XCTAssertEqual(words.append(responseID: "w", cumulativeText: "ともだちがきました", final: false), [])
    }
    func testSpeechPhraseChunkerNeverRepeatsWordsAfterAProviderRewrite() {
        var chunker = SpeechSentenceChunker(firstPhraseCharacters: 8)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 쇼핑", final: false), ["제 이름은 김은찬이고"])
        // The provider adds punctuation before text that was already spoken.
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고, 쇼핑을 하러 왔어요", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고, 쇼핑을 하러 왔어요.", final: true),
                       ["쇼핑을 하러 왔어요."])
    }
    func testSpeechPhraseChunkerResumesAtTheNextWordWhenASpokenWordIsRewritten() {
        var chunker = SpeechSentenceChunker(firstPhraseCharacters: 8)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "오늘은 백화점에서 쇼핑을", final: false), ["오늘은 백화점에서"])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "오늘은 백화점에 가서 쇼핑을 할 거예요.", final: true),
                       ["쇼핑을 할 거예요."])
    }
    func testRevisionSafeChunkerSpeaksEachCompletedSentenceWhileTheSpeakerGoesOn() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 저는 서울에서", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 저는 서울에서 왔습니다. 오늘은", final: false),
                       ["제 이름은 김은찬이고 저는 서울에서 왔습니다."])
        // The provider rewrites the spoken sentence; it is not read again.
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이며 저는 서울에서 왔어요. 오늘은 쇼핑을 하러 왔어요.", final: false),
                       ["오늘은 쇼핑을 하러 왔어요."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이며 저는 서울에서 왔어요. 오늘은 쇼핑을 하러 왔어요.", final: true), [])
    }
    func testRevisionSafeChunkerSpeaksANewSentenceAfterASpokenOneIsSplit() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello world. ", final: false), ["Hello world."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hi. Goodbye.", final: true), ["Goodbye."])
    }
    func testRevisionSafeChunkerDoesNotRepeatASpokenSentenceThatGrew() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "I like apples. ", final: false), ["I like apples."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "I really like apples. Next sentence.", final: true), ["Next sentence."])
    }
    func testRevisionSafeChunkerDoesNotRepeatARepeatedSentenceWhenTextOnlyGrows() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello. Hello.", final: false), ["Hello.", "Hello."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello. Hello.", final: true), [])
    }
    func testRevisionSafeChunkerKeepsAResumePointFoundWithoutNewSpeech() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello world. ", final: false), ["Hello world."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hi. ", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hi. Goodbye.", final: true), ["Goodbye."])
    }
    func testRevisionSafeChunkerWaitsForARewrittenSentenceToEndBeforeSettling() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello world. ", final: false), ["Hello world."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "A completely different", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "A completely different. Next.", final: false), ["Next."])
    }
    func testRevisionSafeChunkerUpdatesTheLastHeardSentenceWithTheResumePoint() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello.", final: false), ["Hello."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hello there.", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Hi there. Hello.", final: true), ["Hello."])
    }
    func testRevisionSafeChunkerDoesNotTreatADecimalPointAsTheLastSentenceStart() {
        var chunker = SpeechSentenceChunker(revisionSafe: true)
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Price is 1.7 dollars.", final: false), ["Price is 1.7 dollars."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Price is 1.7 dollars!", final: false), [])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "Price is 1.8 dollars! 7 dollars.", final: true), ["7 dollars."])
    }
    func testSpeechChunkerWithoutPhrasesStillWaitsForTheSentenceEnd() {
        var chunker = SpeechSentenceChunker()
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "제 이름은 김은찬이고 저는 서울에서", final: false), [])
    }
    func testInterruptedResponseFlushesLastVisibleSentenceOnce() {
        var chunker = SpeechSentenceChunker()
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "First sentence. Remaining words", final: false), ["First sentence."])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "First sentence. Remaining words", final: true), ["Remaining words"])
        XCTAssertEqual(chunker.append(responseID: "r", cumulativeText: "First sentence. Remaining words", final: true), [])
    }

    private func data(_ event: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: event) }

    func testQwen35AudioTranscriptStreamsBeforeFinalWithoutRepeatingText() throws {
        var machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: "ko", sourceLanguage: "en", turnDetection: .serverVAD))
        _ = try machine.receive(data(["type": "session.created"]))
        _ = try machine.receive(data(["type": "session.updated", "session": ["translation": ["language": "ko"]]]))
        let first = try machine.receive(data(["type": "response.audio_transcript.text", "response_id": "r", "item_id": "o", "text": "안녕하세요"]))
        XCTAssertEqual(first, [.event(.translated(responseID: "r", itemID: "o", text: "안녕하세요", final: false, audioTranscript: true, speakerID: nil))])
        let second = try machine.receive(data(["type": "response.audio_transcript.text", "response_id": "r", "item_id": "o", "text": "안녕하세요. 반갑습니다"]))
        XCTAssertEqual(second, [.event(.translated(responseID: "r", itemID: "o", text: "안녕하세요. 반갑습니다", final: false, audioTranscript: true, speakerID: nil))])
        let final = try machine.receive(data(["type": "response.audio_transcript.done", "response_id": "r", "item_id": "o", "transcript": "안녕하세요. 반갑습니다."]))
        XCTAssertEqual(final, [.event(.translated(responseID: "r", itemID: "o", text: "안녕하세요. 반갑습니다.", final: true, audioTranscript: true, speakerID: nil))])
    }
    func testWearerSessionPinsKoreanSourceAndParsesQwen35TextEvents() throws {
        let configuration = try TranslationConfiguration(targetLanguage: "ja", sourceLanguage: "ko", turnDetection: .serverVAD)
        var machine = LiveTranslateProtocol(configuration: configuration)
        let update = try machine.sessionUpdate()
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(update.utf8)) as? [String: Any])
        let session = try XCTUnwrap(root["session"] as? [String: Any])
        XCTAssertEqual(session["modalities"] as? [String], ["text"])
        XCTAssertEqual((session["turn_detection"] as? [String: Any])?["silence_duration_ms"] as? Int, 800)
        XCTAssertEqual((session["input_audio_transcription"] as? [String: String])?["language"], "ko")
        XCTAssertEqual((session["translation"] as? [String: String])?["language"], "ja")
        _ = try machine.receive(data(["type": "session.created"]))
        XCTAssertEqual(try machine.receive(data(["type": "session.updated", "session": session])), [.event(.ready)])
        XCTAssertEqual(try machine.receive(data(["type": "conversation.item.input_audio_transcription.text", "item_id": "s", "text": "안녕", "stash": "하세요", "language": "ko"])),
[.event(.source(itemID: "s", text: "안녕하세요", final: false, language: "ko", speakerID: nil))])
        XCTAssertEqual(try machine.receive(data(["type": "conversation.item.input_audio_transcription.completed", "item_id": "s", "transcript": "안녕하세요", "language": "ko"])),
                       [.event(.source(itemID: "s", text: "안녕하세요", final: true, language: "ko", speakerID: nil))])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.text", "response_id": "r", "item_id": "o", "text": "こんに", "stash": "ちは"])),
                       [.event(.translated(responseID: "r", itemID: "o", text: "こんにちは", final: false, audioTranscript: false, speakerID: nil)),
                        .speechText(responseID: "r", itemID: "o", text: "こんに", speakerID: nil)])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.text", "response_id": "r", "item_id": "o", "text": "こんに", "stash": "ちわ"])),
                       [.event(.translated(responseID: "r", itemID: "o", text: "こんにちわ", final: false, audioTranscript: false, speakerID: nil)),
                        .speechText(responseID: "r", itemID: "o", text: "こんに", speakerID: nil)])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.text", "response_id": "r", "item_id": "o", "text": "こんにちは"])),
                       [.event(.translated(responseID: "r", itemID: "o", text: "こんにちは", final: false, audioTranscript: false, speakerID: nil)),
                        .speechText(responseID: "r", itemID: "o", text: "こんにちは", speakerID: nil)])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.done", "response_id": "r", "item_id": "o", "text": "こんにちは"])),
                       [.event(.translated(responseID: "r", itemID: "o", text: "こんにちは", final: true, audioTranscript: false, speakerID: nil))])
    }
    func testWearerSessionRejectsWrongSourceLanguageEcho() throws {
        var machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: "ja", sourceLanguage: "ko", turnDetection: .serverVAD))
        _ = try machine.receive(data(["type": "session.created"]))
        XCTAssertThrowsError(try machine.receive(data(["type": "session.updated", "session": ["input_audio_transcription": ["language": "ja"]]])))
        XCTAssertTrue(machine.closed)
    }
    func testEveryPartnerLanguageUsesItsOwnFixedSource() throws {
        for language in TranslationConfiguration.audioLanguages where language != "ko" {
            let machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: "ko", sourceLanguage: language, turnDetection: .serverVAD))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(machine.sessionUpdate().utf8)) as? [String: Any])
            let session = try XCTUnwrap(root["session"] as? [String: Any])
            XCTAssertEqual((session["input_audio_transcription"] as? [String: String])?["language"], language == "nb" ? "no" : language)
            XCTAssertEqual((session["turn_detection"] as? [String: Any])?["silence_duration_ms"] as? Int, language == "en" ? 1_200 : 800)
        }
    }
    private func ready(audio: Bool = true) throws -> LiveTranslateProtocol {
        var machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: "en", includeAudio: audio))
        _ = try machine.receive(data(["type": "session.created"]))
        XCTAssertEqual(try machine.receive(data(["type": "session.updated"])), [.event(.ready)])
        return machine
    }
    func testFailedSourceTranscriptionDoesNotCloseTranslationSession() throws {
        var machine = try ready()
        for index in 0..<129 {
            let item = "failed\(index)"
            _ = try machine.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": item, "delta": "일부 문장"]))
            XCTAssertTrue(try machine.receive(data(["type": "conversation.item.input_audio_transcription.failed", "item_id": item])).isEmpty)
        }
        XCTAssertEqual(try machine.receive(data(["type": "conversation.item.input_audio_transcription.completed", "item_id": "next", "transcript": "안녕하세요", "language": "ko"])),
                       [.event(.source(itemID: "next", text: "안녕하세요", final: true, language: "ko", speakerID: nil))])
    }
    func testLiveTranslateMenuLanguagesUseDedicatedNested38Session() throws {
        for language in TranslationConfiguration.audioLanguages {
            var machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: language))
            let actions = try machine.receive(data(["type": "session.created"]))
            guard case .send(let text) = actions.first else { return XCTFail("Missing update") }
            let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
            let session = root["session"] as! [String: Any]
XCTAssertEqual(session["output_modalities"] as? [String], ["text"])
            XCTAssertEqual((session["translation"] as? [String: Any])?["language"] as? String, language)
            let audio = session["audio"] as! [String: Any]
            let input = audio["input"] as! [String: Any]
            let inputFormat = input["format"] as! [String: Any]
            XCTAssertEqual(inputFormat["type"] as? String, "pcm")
            XCTAssertEqual(inputFormat["sample_rate"] as? Int, 16_000)
            XCTAssertEqual((input["turn_detection"] as? [String: Any])?["type"] as? String, "speaker_detection")
            XCTAssertNil(audio["output"])
            XCTAssertNil(session["instructions"]); XCTAssertNil(session["input_audio_transcription"]); XCTAssertNil(session["tools"])
            XCTAssertEqual(try machine.receive(data(["type": "session.updated", "session": ["translation": ["language": language]]])), [.event(.ready)])
        }
    }
    func testLiveTranslateAcceptsThaiAndIndonesianInBothDirections() {
        XCTAssertNoThrow(try TranslationConfiguration(targetLanguage: "ko", sourceLanguage: "th", turnDetection: .serverVAD))
        XCTAssertNoThrow(try TranslationConfiguration(targetLanguage: "th", sourceLanguage: "ko", turnDetection: .serverVAD))
        XCTAssertNoThrow(try TranslationConfiguration(targetLanguage: "ko", sourceLanguage: "id", turnDetection: .serverVAD))
        XCTAssertNoThrow(try TranslationConfiguration(targetLanguage: "id", sourceLanguage: "ko", turnDetection: .serverVAD))
    }

    func testLiveTranslateRejectsUnsupportedConfigurationAndBoundsHotwords() throws {
        XCTAssertThrowsError(try TranslationConfiguration(targetLanguage: "ar"))
        XCTAssertThrowsError(try TranslationConfiguration(targetLanguage: "en", hotwords: ["": "empty"]))
        XCTAssertThrowsError(try TranslationConfiguration(targetLanguage: "en", hotwords: Dictionary(uniqueKeysWithValues: (0...1_000).map { ("\($0)", "term") })))
        let machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: "ko", includeAudio: false, turnDetection: .serverVAD, hotwords: ["TANOCI": "타노시"]))
        let text = try machine.sessionUpdate()
        XCTAssertTrue(text.contains("server_vad")); XCTAssertTrue(text.contains("타노시"))
    }
    func testLiveTranslateReadinessOrderDuplicateAndEchoMismatch() throws {
        var early = LiveTranslateProtocol(configuration: try .init(targetLanguage: "en"))
        XCTAssertThrowsError(try early.appendAudio(Data([0, 0])))
        XCTAssertThrowsError(try early.receive(data(["type": "session.updated"])))
        XCTAssertTrue(early.closed)
        var machine = try ready()
        XCTAssertTrue(try machine.receive(data(["type": "session.created"])).isEmpty)
        XCTAssertTrue(try machine.receive(data(["type": "session.updated"])).isEmpty)
        XCTAssertThrowsError(try machine.receive(data(["type": "session.updated", "session": ["translation": ["language": "ko"]]])))
        XCTAssertTrue(machine.closed)
    }
    func testLiveTranslateMalformedNegotiationParentsAndTypesAreRejected() throws {
        let sessions: [Any] = [NSNull(), ["audio": "private"], ["audio": ["input": ["format": ["sample_rate": "16000"]]]],
            ["audio": ["output": ["format": ["sample_rate": true]]]], ["output_modalities": ["text", "text"]],
            ["audio": ["input": ["turn_detection": ["type": "server_vad"]]]], ["translation": ["language": NSNull()]]]
        for session in sessions {
            var machine = try ready()
            XCTAssertThrowsError(try machine.receive(data(["type": "session.updated", "session": session]))) { XCTAssertEqual($0 as? TranslationFailure, .negotiationMismatch) }
        }
        var valid = try ready()
        XCTAssertNoThrow(try valid.receive(data(["type": "session.updated", "session": ["output_modalities": ["text"],
            "audio": ["input": ["format": ["type": "pcm", "sample_rate": 16_000]]]]])))
    }
    func testLiveTranslatePCMAndFinishSealInputWithoutResponseCreate() throws {
        var machine = try ready()
        for bytes in [Data(), Data([1]), Data(repeating: 0, count: 64_002)] { XCTAssertThrowsError(try machine.appendAudio(bytes)) }
        let text = try machine.appendAudio(Data([0, 1]))
        XCTAssertTrue(text.contains("input_audio_buffer.append")); XCTAssertFalse(text.contains("response.create"))
        let finish = try machine.requestFinish(); XCTAssertEqual(finish.count, 1)
        guard case .send(let message) = finish[0] else { return XCTFail("Finish missing") }
        XCTAssertTrue(message.contains("session.finish")); XCTAssertTrue(try machine.requestFinish().isEmpty)
        XCTAssertThrowsError(try machine.appendAudio(Data([0, 0])))
        let tail = try machine.receive(data(["type": "response.text.done", "item_id": "out", "response_id": "r", "text": "마지막 문장"]))
        XCTAssertEqual(tail, [.event(.translated(responseID: "r", itemID: "out", text: "마지막 문장", final: true, audioTranscript: false, speakerID: nil))])
        XCTAssertEqual(try machine.receive(data(["type": "session.finished"])), [.event(.finished)])
        XCTAssertTrue(try machine.receive(data(["type": "session.created"])).isEmpty)
    }
    /// #408: the partner lane stored every finished sentence and failed with an overload after 128 of them
    /// (about 15 minutes of conversation), which stopped interpretation.
    func testLongConversationDoesNotOverloadFixedSourceLane() throws {
        var machine = LiveTranslateProtocol(configuration: try .init(targetLanguage: "ko", sourceLanguage: "en", turnDetection: .serverVAD))
        _ = try machine.receive(data(["type": "session.created"]))
        _ = try machine.receive(data(["type": "session.updated", "session": ["translation": ["language": "ko"]]]))
        for n in 0..<300 {
            XCTAssertNoThrow(try machine.receive(data(["type": "conversation.item.input_audio_transcription.text", "item_id": "s\(n)", "text": "Hello \(n)"])))
            XCTAssertNoThrow(try machine.receive(data(["type": "response.text.text", "response_id": "r\(n)", "item_id": "o\(n)", "text": "안녕 \(n)"])))
            XCTAssertNoThrow(try machine.receive(data(["type": "response.done", "response": ["id": "r\(n)", "status": "completed",
                "output": [["id": "o\(n)", "type": "message", "content": [["type": "text", "text": "안녕 \(n)"]]]]]])))
        }
    }
    /// #408: a provider ending the session unasked closes only that connection, so the lane reconnects
    /// instead of failing interpretation with a protocol error.
    func testUnexpectedSessionFinishedClosesConnectionInsteadOfProtocolError() throws {
        var machine = try ready()
        XCTAssertThrowsError(try machine.receive(data(["type": "session.finished"]))) {
            XCTAssertEqual($0 as? TranslationFailure, .closed)
        }
    }
    func testLiveTranslateSourcesAccumulateReplaceFinalAndIgnoreLateDeltas() throws {
        var machine = try ready()
        _ = try machine.receive(data(["type": "input_audio_buffer.speech_started", "item_id": "source", "speaker_id": 3]))
        _ = try machine.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "source", "delta": "안녕"]))
        XCTAssertEqual(try machine.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "source", "delta": "하세요"])),
                       [.event(.source(itemID: "source", text: "안녕하세요", final: false, language: nil, speakerID: 3))])
        XCTAssertEqual(try machine.receive(data(["type": "conversation.item.input_audio_transcription.completed", "item_id": "source", "transcript": "안녕하세요.", "language": "ko_KR"])),
                       [.event(.source(itemID: "source", text: "안녕하세요.", final: true, language: "ko", speakerID: 3))])
        XCTAssertTrue(try machine.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "source", "delta": "late"])).isEmpty)
    }
    func testLiveTranslateSpokenTranscriptNeverInheritsTextOnlyDelta() throws {
        var machine = try ready()
        _ = try machine.receive(data(["type": "response.text.delta", "item_id": "out", "response_id": "r", "delta": "text only"]))
        _ = try machine.receive(data(["type": "response.audio_transcript.delta", "item_id": "out", "response_id": "r", "delta": "spoken"]))
        XCTAssertEqual(try machine.receive(data(["type": "response.audio_transcript.done", "item_id": "out", "response_id": "r", "transcript": ""])),
                       [.event(.translated(responseID: "r", itemID: "out", text: "spoken", final: true, audioTranscript: true, speakerID: nil))])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.done", "item_id": "out", "response_id": "r", "text": "corrected"])),
                       [.event(.translated(responseID: "r", itemID: "out", text: "corrected", final: true, audioTranscript: false, speakerID: nil))])
    }
    func testLiveTranslateExplicitIdentityEdgesCarrySpeakerWithoutArrivalGuess() throws {
        var machine = try ready()
        _ = try machine.receive(data(["type": "input_audio_buffer.speech_started", "item_id": "source", "speaker_id": 7]))
        XCTAssertEqual(try machine.receive(data(["type": "conversation.item.created", "previous_item_id": "source", "item": ["id": "out", "role": "assistant"]])), [.event(.sourceLinked(sourceID: "source", outputID: "out"))])
        XCTAssertEqual(try machine.receive(data(["type": "response.output_item.added", "response_id": "r", "item": ["id": "out", "type": "message"]])), [.event(.responseLinked(responseID: "r", outputID: "out"))])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.done", "item_id": "other", "response_id": "r2", "text": "unlinked"])), [.event(.translated(responseID: "r2", itemID: "other", text: "unlinked", final: true, audioTranscript: false, speakerID: nil))])
        XCTAssertEqual(try machine.receive(data(["type": "response.text.done", "item_id": "out", "response_id": "r", "text": "linked"])), [.event(.translated(responseID: "r", itemID: "out", text: "linked", final: true, audioTranscript: false, speakerID: 7))])
    }
    func testLiveTranslateBoundaryRejectsCoercionAndKeepsExactClock() throws {
        for invalid in [-1 as Any, 1.5, "123", true, 86_400_001] {
            var machine = try ready()
            XCTAssertEqual(try machine.receive(data(["type": "input_audio_buffer.speech_stopped", "item_id": "s", "audio_end_ms": invalid])), [.event(.speechStopped)])
        }
        var machine = try ready()
        XCTAssertEqual(try machine.receive(data(["type": "input_audio_buffer.speech_started", "item_id": "s", "audio_start_ms": 123])), [.event(.speechStarted(itemID: "s", speakerID: nil)), .event(.boundary(.start, itemID: "s", offsetMilliseconds: 123))])
    }
    func testLiveTranslateAudioPCMValidationAndLateDoneBarrier() throws {
        var machine = try ready()
        let pcm = Data([0, 0, 2, 0])
        let event: [String: Any] = ["type": "response.audio.delta", "response_id": "r", "item_id": "out", "delta": pcm.base64EncodedString()]
        XCTAssertEqual(try machine.receive(data(event)), [])
        XCTAssertEqual(try machine.receive(data(["type": "response.audio.done", "response_id": "r", "item_id": "out"])), [])
        XCTAssertTrue(try machine.receive(data(event)).isEmpty)
        var textOnly = try ready(audio: false); XCTAssertTrue(try textOnly.receive(data(event)).isEmpty)
        for invalid in ["!", "", Data([0]).base64EncodedString()] {
            var bad = try ready(); var changed = event; changed["delta"] = invalid
            XCTAssertTrue(try bad.receive(data(changed)).isEmpty)
        }
    }
    func testLiveTranslateResponseReceiptAndCancelFenceCallbacks() throws {
        var machine = try ready()
        let response: [String: Any] = ["type": "response.done", "response": ["id": "r", "status": "completed", "output": [["id": "out", "type": "message", "content": [["type": "text", "text": "복구된 번역"]]]]]]
        XCTAssertEqual(try machine.receive(data(response)), [
            .event(.responseLinked(responseID: "r", outputID: "out")),
            .event(.translated(responseID: "r", itemID: "out", text: "복구된 번역", final: true, audioTranscript: false, speakerID: nil)),
            .event(.responseDone(responseID: "r", status: .completed))
        ])
        XCTAssertTrue(try machine.receive(data(response)).isEmpty)
        XCTAssertTrue(try machine.receive(data(["type": "response.text.delta", "item_id": "out", "response_id": "r", "delta": "late"])).isEmpty)
        machine.cancel(); XCTAssertTrue(try machine.receive(Data("bad late payload".utf8)).isEmpty)
        XCTAssertThrowsError(try machine.requestFinish())
    }
    func testLiveTranslateRejectsMalformedAndOversizedEventsWithoutProviderText() throws {
        for bytes in [Data("not json".utf8), Data(repeating: 32, count: 1_500_001), try data(["type": "error", "error": ["message": "private-token-text"]]),
                      try data(["type": "response.function_call_arguments.done", "arguments": "execute me"])] {
            var machine = try ready()
            XCTAssertThrowsError(try machine.receive(bytes)) { XCTAssertFalse(String(describing: $0).contains("private")) }
            XCTAssertTrue(machine.closed)
        }
    }
    func testLiveTranslatePendingTextAndIdentityAreBounded() throws {
        var machine = try ready()
        _ = try machine.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "s", "delta": String(repeating: "가", count: 24_000)]))
        XCTAssertThrowsError(try machine.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "s", "delta": "초과"])))
        var many = try ready()
        for index in 0..<128 { _ = try many.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "\(index)", "delta": "a"])) }
        XCTAssertThrowsError(try many.receive(data(["type": "conversation.item.input_audio_transcription.delta", "item_id": "overflow", "delta": "a"])))
        var missing = try ready(); XCTAssertThrowsError(try missing.receive(data(["type": "response.text.delta", "delta": "orphan"])))
    }
    func testLiveTranslateInputGatePreservesContinuousClockWithoutReplayingSpeech() {
        let pcm = Data([1, 2, 3, 4])
        XCTAssertTrue(TranslationInputPolicy.shouldGate(suppressDuringOutput: true, buffered: false, ownOutput: false, otherOutput: true))
        XCTAssertFalse(TranslationInputPolicy.shouldGate(suppressDuringOutput: true, buffered: true, ownOutput: true, otherOutput: true))
        XCTAssertFalse(TranslationInputPolicy.shouldGate(suppressDuringOutput: false, buffered: false, ownOutput: true, otherOutput: true))
        XCTAssertEqual(TranslationInputPolicy.frame(pcm, gated: false, continuousClock: true), pcm)
        XCTAssertEqual(TranslationInputPolicy.frame(pcm, gated: true, continuousClock: true), Data(repeating: 0, count: 4))
        XCTAssertNil(TranslationInputPolicy.frame(pcm, gated: true, continuousClock: false))
    }
 func testLiveTranslateCredentialStaysOnThreeExactWorkspaceModelEndpoints() throws {
        let access = try AITemporaryAccess.parse(data(["token": "st-abcdefgh12345678", "workspaceId": "ws-test1234", "expiresAt": 160]), now: .init(100))
        XCTAssertNoThrow(try access.authorization(for: access.translationWebSocketURL, now: .init(100)))
XCTAssertNoThrow(try access.authorization(for: access.fixedSourceTranslationWebSocketURL, now: .init(100)))
        XCTAssertNoThrow(try access.authorization(for: access.webSocketURL, now: .init(100)))
        XCTAssertTrue(access.translationWebSocketURL.absoluteString.contains(ServiceContract.translationModel))
XCTAssertTrue(access.fixedSourceTranslationWebSocketURL.absoluteString.contains(ServiceContract.fixedSourceTranslationModel))
        for url in [access.translationWebSocketURL.absoluteString + "&x=1", access.translationWebSocketURL.absoluteString.replacingOccurrences(of: "ws-test1234", with: "ws-other"),
                    access.translationWebSocketURL.absoluteString.replacingOccurrences(of: "wss:", with: "https:"), access.translationWebSocketURL.absoluteString.replacingOccurrences(of: ServiceContract.translationModel, with: "other-model")] {
            XCTAssertThrowsError(try access.authorization(for: URL(string: url)!, now: .init(100)))
        }
        XCTAssertThrowsError(try access.authorization(for: access.translationWebSocketURL, now: .init(145)))
    }

    func testEnglishSourceKeepsSingleSentenceAcrossShortPauses() throws {
        for source in TranslationConfiguration.audioLanguages {
            let configuration = try TranslationConfiguration(targetLanguage: "ko", sourceLanguage: source, turnDetection: .serverVAD)
            let machine = LiveTranslateProtocol(configuration: configuration)
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try machine.sessionUpdate().utf8)) as? [String: Any])
            let session = try XCTUnwrap(root["session"] as? [String: Any])
            let turnDetection = try XCTUnwrap(session["turn_detection"] as? [String: Any])
            XCTAssertEqual(turnDetection["type"] as? String, "server_vad")
            XCTAssertEqual(turnDetection["silence_duration_ms"] as? Int, source == "en" ? 1_200 : 800, "Unexpected value for source language: \(source)")
            let transcription = try XCTUnwrap(session["input_audio_transcription"] as? [String: String])
            XCTAssertEqual(transcription["language"], source)
            if source == "th" {
                XCTAssertEqual(turnDetection["threshold"] as? Double, 0.1)
            } else {
                XCTAssertNil(turnDetection["threshold"])
            }
        }
    }
}
