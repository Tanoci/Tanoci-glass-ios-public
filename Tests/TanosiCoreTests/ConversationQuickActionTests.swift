import XCTest
@testable import TanosiCore

final class ConversationQuickActionTests: XCTestCase {
    func testExplicitCommandsAndMisrecognitionVariants() {
        for text in ["통역모드 활성화", "통역 모드 켜줘", "통역 시작", "통역 시작해 주세요", "통역해줘", "지금 통역 모드 좀 켜줘", "번역모드 해줘", "번역 모드 시작해줘", "번역 시작.", "번역 시작", "번역을 시작해줘", "지금 번역 켜줘"] {
            XCTAssertEqual(ConversationQuickAction.detect(text), .translation, text)
        }
        for text in ["사진 찍어줘", "사진을 찍어줘", "사진을.", "사진 촬영해줘", "찍어줘", "한 장 찍어 줘", "셔터 눌러줘", "지금 사진 한 장 찍어줘", "사진 좀 찍어줘"] {
            XCTAssertEqual(ConversationQuickAction.detect(text), .photo, text)
        }
    }

    func testQuestionsNegationAndQuotedCommandsDoNotExecute() {
        for text in ["사진 찍지 마", "사진 촬영하지 말고 설명해줘", "사진 찍어줘?", "'찍어줘'라고 말하면?", "통역 모드가 뭐야", "통역 시작하지 마", "통역해줘를 영어로 번역", "번역해줘", "번역 시작하지 마", "번역 시작?", "번역 모드가 뭐야", "동영상 찍어줘", "사진 찍고 통역 시작해줘"] {
            XCTAssertNil(ConversationQuickAction.detect(text), text)
        }
    }

    func testVisualQuestionsUseChatAnalysisAndCaptureCommandsOpenCamera() {
        for text in ["이거 뭐야", "이게 뭐예요?", "저거 뭐지?"] {
            XCTAssertNil(ConversationQuickAction.detect(text), text)
            XCTAssertTrue(MainDeviceIntentPolicy.visualRequest(text), text)
        }
        for text in ["촬영 시작", "촬영 시작해줘", "촬영을 시작합니다", "사진 촬영 시작해 주세요", "안경으로 촬영 시작", "카메라로 촬영 시작해요", "카메라 시작"] {
            XCTAssertEqual(ConversationQuickAction.detect(text), .photo, text)
        }
        XCTAssertNil(ConversationQuickAction.detect("분량 시작"))
    }
}
