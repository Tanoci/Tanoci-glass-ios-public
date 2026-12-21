import XCTest
@testable import TanosiCore

final class ConversationVoiceCommandTests: XCTestCase {
    func testEveryManualPhraseIsRecognized() {
        var count = 0
        for (command, phrases) in ConversationVoiceCommand.manualPhrases {
            for phrase in phrases {
                XCTAssertEqual(ConversationVoiceCommand.detect(phrase), command, phrase)
                count += 1
            }
        }
        XCTAssertEqual(count, 38) // 3 + 3 + 8 + 16 + 8 phrases in the manual
    }

    func testSpacingPunctuationAndPoliteEndings() {
        let cases: [(String, ConversationVoiceCommand)] = [
            ("타임머신 켜줘", .timeMachineOn), ("타임머신 켜 주세요.", .timeMachineOn), ("타임머신을 시작해줘", .timeMachineOn),
            ("타임 머신 컷 켜기", .timeMachineOn), ("지금 타임머신 활성화", .timeMachineOn), ("타임머신 커트 켜", .timeMachineOn),
            ("타임머신 꺼줘", .timeMachineOff), ("타임머신 종료해 줘", .timeMachineOff), ("타임머신 멈춰줘!", .timeMachineOff),
            ("타임머신 컷 비활성화해줘", .timeMachineOff), ("타임머신 그만해", .timeMachineOff), ("타임머신 중지해요", .timeMachineOff),
            ("타임머신 샷", .timeMachineSave), ("타임머신 컷!", .timeMachineSave), ("타임머신 찍어줘", .timeMachineSave),
            ("타임머신 저장해줘", .timeMachineSave), ("타임머신 담아 줘", .timeMachineSave), ("방금 그거 찍어줘", .timeMachineSave),
            ("아까 그 장면 저장해 줘", .timeMachineSave), ("타임머신 컷 저장", .timeMachineSave), ("타임머신 영상 저장", .timeMachineSave),
            ("계속 대화해", .followUpOn), ("이어서 대화해줘", .followUpOn), ("연속 대화 켜줘", .followUpOn), ("연속대화 켜기", .followUpOn),
            ("한번씩만", .followUpOff), ("한 번씩만 해줘", .followUpOff), ("연속 대화 꺼줘", .followUpOff), ("연속 대화 끄기", .followUpOff),
            ("그만 이어.", .followUpOff),
        ]
        for (text, command) in cases { XCTAssertEqual(ConversationVoiceCommand.detect(text), command, text) }
    }

    func testOtherSpeechIsNotACommand() {
        for text in ["그만해", "그만", "종료해줘", "타임머신", "타임머신 켜지 마", "타임머신 꺼줘?", "타임머신 켜는 방법 알려줘",
                     "타임머신이 뭐야", "'타임머신 켜'라고 말하면 돼?", "타임머신 영상 찍어서 친구한테 보내줘", "어제 타임머신 영상 보여줘",
                     "계속 대화하지 마", "대화", "연속", "영상 찍어줘", "사진 찍어줘", "방금 그거 뭐야", "아까 그 장면 기억나?",
                     "한 번씩만 말해 주면 어떻게 돼?", "타임머신 켜고 사진도 찍어줘", ""] {
            XCTAssertNil(ConversationVoiceCommand.detect(text), text)
        }
    }

    @MainActor func testRecentRunMatchesOnlyTheSameRequest() {
        let now = Date()
        ConversationVoiceCommand.noteRun(.timeMachineSave, itemID: "item-a", at: now)
        XCTAssertTrue(ConversationVoiceCommand.ranRecently(.timeMachineSave, itemID: "item-a", now: now.addingTimeInterval(2)))
        XCTAssertFalse(ConversationVoiceCommand.ranRecently(.timeMachineSave, itemID: "item-b", now: now.addingTimeInterval(2)))
        XCTAssertFalse(ConversationVoiceCommand.ranRecently(.timeMachineOff, itemID: "item-a", now: now.addingTimeInterval(2)))
        XCTAssertFalse(ConversationVoiceCommand.ranRecently(.timeMachineSave, itemID: "item-a", now: now.addingTimeInterval(60)))
    }

    func testStopIntentStillOwnsPlainStop() {
        XCTAssertTrue(ConversationVoiceStopIntent.matches("그만해"))
        XCTAssertNil(ConversationVoiceCommand.detect("그만해"))
        XCTAssertEqual(ConversationVoiceCommand.detect("그만 이어"), .followUpOff)
    }
}
