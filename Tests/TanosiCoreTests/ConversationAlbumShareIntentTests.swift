import XCTest
@testable import TanosiCore

final class ConversationAlbumShareIntentTests: XCTestCase {
    func testCommandVariants() {
        let commands = [
            "제주도 앨범 김은찬한테 공유해줘",
            "\"제주도\" 앨범을 김은찬에게 카카오톡으로 보내줘",
            "김은찬한테 제주도 앨범 영상 보내 주세요",
            "제주도 김은찬께 전달해줘",
            "내 제주도 앨범을 김은찬한테 카톡으로 전송해 줄래",
            "김은찬에게 나의 제주도 앨범 공유 좀 해줘",
            "제주도 앨범 영상 김은찬한테 공유하자",
            "김은찬한테 제주도 앨범 카카오톡으로 보내줄래?",
            "제주도앨범 김은찬에게 공유 해"
        ]
        for command in commands {
            let intent = ConversationAlbumShareIntent.detect(command)
            XCTAssertEqual(intent?.albumName, "제주도", command)
            XCTAssertEqual(intent?.recipientName, "김은찬", command)
        }
    }

    func testQuestionsAndNegationDoNotTrigger() {
        for command in ["제주도 김은찬한테 보내줘?", "제주도 김은찬한테 보내지 마", "제주도 김은찬한테 공유하는 방법", "제주도 김은찬한테 안 보내줘"] {
            XCTAssertNil(ConversationAlbumShareIntent.detect(command), command)
        }
    }

    func testShareWithoutRecipientAndSpeechRecognitionCorrection() {
        for command in ["용인시 앨범 영상 공유하자", "용인시 앨범영상 공유해줘", "용인시 앨범의 비디오를 보내 주세요",
                        "용인시 앨범 공유", "용인시 앨범 공유 해", "용인시 앨범 보내", "용인시앨범 보내줘",
                        "내 용인시 앨범 좀 공유해 줘", "용인시 앨범 카톡으로 보내줄래?", "용인시 앨범 영상 공유하고 싶어"] {
            let intent = ConversationAlbumShareIntent.detect(command)
            XCTAssertEqual(intent?.albumName, "용인시", command)
            XCTAssertNil(intent?.recipientName, command)
        }
        XCTAssertTrue(ConversationAlbumShareIntent.isOneCharacterDifferent("용잉시", "용인시"))
        XCTAssertFalse(ConversationAlbumShareIntent.isOneCharacterDifferent("용잉시", "용인동"))
        XCTAssertFalse(ConversationAlbumShareIntent.isOneCharacterDifferent("용인시", "용인시"))
        for command in ["용인시 앨범 공유?", "용인시 앨범 공유하는 방법", "용인시 앨범은 공유하지 마", "만약 용인시 앨범 공유해줘라고 하면"] {
            XCTAssertNil(ConversationAlbumShareIntent.detect(command), command)
        }
    }

    func testFindAlbumDoesNotRequestSharing() {
        for command in ["용인시 앨범 찾아줘", "용인시 앨범 찾아달라", "용인시 앨범 열어 주세요"] {
            XCTAssertEqual(ConversationAlbumFindIntent.detect(command), "용인시", command)
            XCTAssertNil(ConversationAlbumShareIntent.detect(command), command)
        }
        XCTAssertNil(ConversationAlbumFindIntent.detect("용인시 앨범 영상 공유하자"))
        XCTAssertNil(ConversationAlbumFindIntent.detect("용인시 앨범 찾아주는 방법"))
    }
}
