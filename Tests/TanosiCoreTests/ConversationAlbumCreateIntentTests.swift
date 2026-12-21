import XCTest
@testable import TanosiCore

final class ConversationAlbumCreateIntentTests: XCTestCase {
    func testCreationCommandsDoNotMatchSharingOrFinding() {
        for command in ["공유 앨범 만들어줘", "새 앨범 추가해", "용인시 앨범 생성해 주세요", "앨범 하나 만들자"] {
            XCTAssertTrue(ConversationAlbumCreation.detectRequest(command), command)
        }
        for command in ["용인시 앨범 공유해", "용인시 앨범 보내줘", "용인시 앨범 찾아줘", "앨범 만드는 방법 알려줘", "앨범 만들지 마"] {
            XCTAssertFalse(ConversationAlbumCreation.detectRequest(command), command)
        }
    }

    func testDateRangeAndInvalidDates() {
        let valid = ConversationAlbumCreation.parse("앨범 이름: 용인시\n여행 날짜: 2026. 11. 18. ~ 2026. 11. 19.")
        XCTAssertEqual(valid?.name, "용인시")
        XCTAssertNotNil(valid)
        XCTAssertNotNil(ConversationAlbumCreation.parse("앨범 이름: 여행 앨범\n여행 날짜: 2026년 11월 18일 ~ 2026년 11월 19일"))
        let completeInput = "앨범 이름: 내 여행 일지\n여행 날짜: 2026년 11월 18일 ~ 2026년 11월 19일"
        XCTAssertFalse(ConversationAlbumCreation.detectRequest(completeInput))
        XCTAssertNotNil(ConversationAlbumCreation.parse(completeInput))
        let conversational = ConversationAlbumCreation.parse("이름 : 내 여행 일지\n날짜 2026년 11월 18일 ~ 2026 11 18")
        XCTAssertEqual(conversational?.name, "내 여행 일지")
        XCTAssertEqual(conversational?.startDate, conversational?.endDate)
        XCTAssertNil(ConversationAlbumCreation.parse("앨범 이름: 여행 앨범\n여행 날짜: 0000년 0월 0일 ~ 0000년 0월 0일"))
        XCTAssertNotNil(ConversationAlbumCreation.parse("앨범 이름: 당일\n여행 날짜: 2026. 11. 18. ~ 2026. 11. 18."))
        XCTAssertNil(ConversationAlbumCreation.parse("앨범 이름: 용인시\n여행 날짜: 2026. 11. 19. ~ 2026. 11. 18."))
        XCTAssertNil(ConversationAlbumCreation.parse("앨범 이름: 용인시\n여행 날짜: 2026. 2. 30. ~ 2026. 3. 1."))
    }
}
