import XCTest
@testable import TanosiCore

final class PhotoTranslationLayoutTests: XCTestCase {
    private func line(_ text: String, x: Double, y: Double, width: Double = 300, height: Double = 30) -> RecognizedPhotoLine {
        RecognizedPhotoLine(text: text, box: PhotoTextBox(x: x, y: y, width: width, height: height))
    }

    func testVisionBoxIsFlippedToTopLeftPixels() {
        let box = PhotoTextBox.fromVision(x: 0.1, y: 0.2, width: 0.5, height: 0.1, imageWidth: 1_000, imageHeight: 2_000)
        XCTAssertEqual(box.x, 100, accuracy: 0.001)
        XCTAssertEqual(box.y, 1_400, accuracy: 0.001)
        XCTAssertEqual(box.width, 500, accuracy: 0.001)
        XCTAssertEqual(box.height, 200, accuracy: 0.001)
    }

    func testServerCornersAreScaledAndClamped() throws {
        let box = PhotoTextBox.fromCorners([56, 28, 2_000, 84], sourceWidth: 1_120, sourceHeight: 1_400,
                                           imageWidth: 2_240, imageHeight: 2_800)
        let scaled = try XCTUnwrap(box)
        XCTAssertEqual(scaled.x, 112, accuracy: 0.001)
        XCTAssertEqual(scaled.y, 56, accuracy: 0.001)
        XCTAssertEqual(scaled.width, 2_128, accuracy: 0.001)
        XCTAssertEqual(scaled.height, 112, accuracy: 0.001)
        XCTAssertNil(PhotoTextBox.fromCorners([10, 10, 10, 20], sourceWidth: 100, sourceHeight: 100, imageWidth: 100, imageHeight: 100))
        XCTAssertNil(PhotoTextBox.fromCorners([1, 2, 3], sourceWidth: 100, sourceHeight: 100, imageWidth: 100, imageHeight: 100))
    }

    func testCloseLeftAlignedLinesBecomeOneParagraph() {
        let paragraphs = PhotoTranslationLayout.paragraphs(from: [
            line("Fresh coffee and", x: 100, y: 100),
            line("homemade cake", x: 104, y: 136, width: 240),
            line("OPEN 9AM", x: 100, y: 400, width: 160, height: 60),
        ])
        XCTAssertEqual(paragraphs.map(\.text), ["Fresh coffee and homemade cake", "OPEN 9AM"])
        XCTAssertEqual(paragraphs[0].lineCount, 2)
        XCTAssertEqual(paragraphs[0].box, PhotoTextBox(x: 100, y: 100, width: 300, height: 66))
        XCTAssertEqual(paragraphs.map(\.id), [0, 1])
    }

    func testSideBySideColumnsStaySeparate() {
        let paragraphs = PhotoTranslationLayout.paragraphs(from: [
            line("Left top", x: 0, y: 0, width: 200),
            line("Right top", x: 600, y: 0, width: 200),
            line("Left bottom", x: 0, y: 34, width: 200),
            line("Right bottom", x: 600, y: 34, width: 200),
        ])
        XCTAssertEqual(paragraphs.map(\.text), ["Left top Left bottom", "Right top Right bottom"])
    }

    func testDifferentTextSizesAreNotMerged() {
        let paragraphs = PhotoTranslationLayout.paragraphs(from: [
            line("MENU", x: 100, y: 0, height: 80),
            line("Americano 4,500", x: 100, y: 90, height: 30),
        ])
        XCTAssertEqual(paragraphs.count, 2)
    }

    func testJoinRules() {
        XCTAssertEqual(PhotoTranslationLayout.join("东京", "欢迎你"), "东京欢迎你")
        XCTAssertEqual(PhotoTranslationLayout.join("いらっしゃい", "ませ"), "いらっしゃいませ")
        XCTAssertEqual(PhotoTranslationLayout.join("inter-", "national"), "international")
        XCTAssertEqual(PhotoTranslationLayout.join("Self-", "Service"), "Self-Service")
        XCTAssertEqual(PhotoTranslationLayout.join("안녕하세요", "반갑습니다"), "안녕하세요 반갑습니다")
    }

    func testBatchesRespectCharacterAndCountLimits() {
        let paragraphs = (0..<5).map {
            PhotoTextParagraph(id: $0, text: String(repeating: "a", count: 40), box: PhotoTextBox(x: 0, y: 0, width: 1, height: 1),
                               lineHeight: 1, lineCount: 1)
        }
        XCTAssertEqual(PhotoTranslationLayout.batches(paragraphs, maxCharacters: 100, maxCount: 10).map { $0.map(\.id) },
                       [[0, 1], [2, 3], [4]])
        XCTAssertEqual(PhotoTranslationLayout.batches(paragraphs, maxCharacters: 1_000, maxCount: 3).map(\.count), [3, 2])
        XCTAssertTrue(PhotoTranslationLayout.batches([]).isEmpty)
    }

    func testTranslationsAreMatchedByOrderAndRejectMismatch() {
        let batch = [3, 7].map {
            PhotoTextParagraph(id: $0, text: "x", box: PhotoTextBox(x: 0, y: 0, width: 1, height: 1), lineHeight: 1, lineCount: 1)
        }
        XCTAssertEqual(PhotoTranslationLayout.translations(for: batch, response: [" 하나 ", "둘"]), [3: "하나", 7: "둘"])
        XCTAssertNil(PhotoTranslationLayout.translations(for: batch, response: ["하나"]))
        XCTAssertNil(PhotoTranslationLayout.translations(for: batch, response: ["하나", "  "]))
    }

    func testLanguageSwapAndSelection() {
        let auto = PhotoTranslationLanguages()
        XCTAssertEqual(auto.swapped(), PhotoTranslationLanguages(source: .auto, target: .english))

        let englishToKorean = PhotoTranslationLanguages(source: .english, target: .korean)
        XCTAssertEqual(englishToKorean.swapped(), PhotoTranslationLanguages(source: .korean, target: .english))
        XCTAssertEqual(englishToKorean.swapped().swapped(), englishToKorean)

        let japanese = PhotoTranslationLanguages(source: .japanese, target: .korean)
        XCTAssertEqual(japanese.swapped(), PhotoTranslationLanguages(source: .korean, target: PhotoTranslationTargetLanguage(.japanese)!))
        XCTAssertNil(PhotoTranslationTargetLanguage(.auto))
        XCTAssertEqual(PhotoTranslationTargetLanguage.allCases.count, PhotoTranslationSourceLanguage.allCases.count - 1)
        XCTAssertEqual(PhotoTranslationTargetLanguage(rawValue: "vi")?.title, "베트남어")

        XCTAssertEqual(englishToKorean.with(source: .korean).target, .english)
        XCTAssertEqual(englishToKorean.with(target: .english).source, .korean)
        XCTAssertEqual(PhotoTranslationLanguages(source: .korean, target: .korean).target, .english)
    }

    func testOCRLinesAreParsedFromModelReply() {
        let reply = """
        ```json
        [{"text": "営業中", "bbox_2d": [10, 20, 110, 60]},
         {"text": "  ", "bbox_2d": [0, 0, 1, 1]},
         {"text": "OPEN", "bbox": [5, 5, 50]},
         {"text": "Coffee", "bbox": [1, 2, 3, 4]}]
        ```
        """
        XCTAssertEqual(PhotoTranslationLayout.ocrLines(from: reply), [
            PhotoOCRLine(text: "営業中", corners: [10, 20, 110, 60]),
            PhotoOCRLine(text: "Coffee", corners: [1, 2, 3, 4]),
        ])
        XCTAssertTrue(PhotoTranslationLayout.ocrLines(from: "글자가 없습니다").isEmpty)
    }

    func testReadingOrderGoesLeftToRightThenTopToBottom() {
        func paragraph(_ id: Int, x: Double, y: Double) -> PhotoTextParagraph {
            PhotoTextParagraph(id: id, text: "\(id)", box: PhotoTextBox(x: x, y: y, width: 100, height: 30), lineHeight: 30, lineCount: 1)
        }
        // 오른쪽 위 문단이 몇 픽셀 더 위에 있어도 같은 줄이면 왼쪽 문단을 먼저 읽는다.
        let paragraphs = [paragraph(0, x: 600, y: 100), paragraph(1, x: 0, y: 108), paragraph(2, x: 0, y: 300), paragraph(3, x: 300, y: 20)]
        XCTAssertEqual(PhotoTranslationLayout.readingOrder(paragraphs).map(\.id), [3, 1, 0, 2])
        XCTAssertEqual(PhotoTranslationLayout.speechText(paragraphs, translations: [0: "오른쪽", 1: "왼쪽", 3: "제목"]),
                       "제목\n왼쪽\n오른쪽")
    }

    func testSpeechPlanKeepsRequestedLanguage() throws {
        XCTAssertEqual(try PhotoSpeechPlan("hello").language, "ko-KR")
        XCTAssertEqual(try PhotoSpeechPlan("hello", language: "en-US").language, "en-US")
    }

    func testShortHeadingAndWiderGapStartNewParagraph() {
        let paragraphs = PhotoTranslationLayout.paragraphs(from: [
            line("Abstract", x: 0, y: 0, width: 120),
            line("Quantum spin Hall states are topological", x: 0, y: 40, width: 600),
            line("states of matter that do not need a", x: 0, y: 75, width: 580),
            line("magnetic field.", x: 0, y: 110, width: 200),
            line("Corrected manuscript", x: 0, y: 190, width: 590),
        ])
        XCTAssertEqual(paragraphs.map(\.lineCount), [1, 3, 1])
        XCTAssertEqual(paragraphs[1].lineBoxes.map(\.y), [40, 75, 110])
    }

    func testWrapKeepsWordsAndFitsLineCount() {
        let measure: (String) -> Double = { Double($0.count) }
        XCTAssertEqual(PhotoTranslationLayout.wrap("가나 다라마 바사", width: 6, maxLines: 2, measure: measure), ["가나 다라마", "바사"])
        XCTAssertNil(PhotoTranslationLayout.wrap("가나 다라마 바사", width: 5, maxLines: 2, measure: measure))
        XCTAssertEqual(PhotoTranslationLayout.wrap("가나다라마바", width: 4, maxLines: 2, measure: measure), ["가나다라", "마바"])
        XCTAssertEqual(PhotoTranslationLayout.wrap("짧음", width: 10, maxLines: 3, measure: measure), ["짧음"])
    }

    func testLinksAreNotReadAloud() {
        XCTAssertEqual(PhotoTranslationLayout.withoutLinks("자세한 내용은 https://enago.co.kr/samples 에서 확인"), "자세한 내용은 에서 확인")
        XCTAssertEqual(PhotoTranslationLayout.withoutLinks("enago.co.kr/samples/condensed-matter.htm"), "")
        XCTAssertEqual(PhotoTranslationLayout.withoutLinks("문의 help@tanoci.com 로"), "문의 로")
        let paragraphs = [0, 1].map {
            PhotoTextParagraph(id: $0, text: "x", box: PhotoTextBox(x: 0, y: Double($0) * 100, width: 10, height: 10), lineHeight: 10, lineCount: 1)
        }
        XCTAssertEqual(PhotoTranslationLayout.speechText(paragraphs, translations: [0: "nature.com/masterclasses/", 1: "연구자 교육"]),
                       "연구자 교육")
    }

    func testOnlyForeignTextIsTranslated() {
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("Professional development", target: .korean))
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("东京欢迎你", target: .korean))
        XCTAssertFalse(PhotoTranslationLayout.needsTranslation("프리미엄 교정", target: .korean))
        XCTAssertFalse(PhotoTranslationLayout.needsTranslation("www.enago.co.kr", target: .korean))
        XCTAssertFalse(PhotoTranslationLayout.needsTranslation("2,450 - 3.5%", target: .korean))
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("프리미엄 교정", target: .english))
        XCTAssertFalse(PhotoTranslationLayout.needsTranslation("Premium editing", target: .english))
    }

    func testOnlyManuscriptIsReadNotBrowserChrome() {
        func paragraph(_ id: Int, _ text: String, x: Double, y: Double, width: Double, height: Double, lines: Int) -> PhotoTextParagraph {
            PhotoTextParagraph(id: id, text: text, box: PhotoTextBox(x: x, y: y, width: width, height: height * Double(lines)),
                               lineHeight: height, lineCount: lines)
        }
        let paragraphs = [
            paragraph(0, "Apple account", x: 300, y: 10, width: 200, height: 18, lines: 1),            // 탭
            paragraph(1, "enago.co.kr/samples/condensed-matter.htm", x: 0, y: 60, width: 600, height: 18, lines: 1), // 주소창
            paragraph(2, "Manuscript", x: 20, y: 300, width: 120, height: 30, lines: 1),               // 제목
            paragraph(3, "Abstract - Condensed matter physics", x: 20, y: 350, width: 400, height: 24, lines: 1),
            paragraph(4, "Quantum spin Hall states are topological states", x: 20, y: 400, width: 800, height: 24, lines: 12),
            paragraph(5, "Edit", x: 900, y: 120, width: 40, height: 14, lines: 1),                      // 메뉴
        ]
        XCTAssertEqual(PhotoTranslationLayout.contentParagraphs(paragraphs).map(\.id), [2, 3, 4])
        let speech = PhotoTranslationLayout.speechText(paragraphs, translations: [0: "애플 계정", 2: "원고", 3: "초록", 4: "본문", 5: "편집"])
        XCTAssertEqual(speech, "원고\n초록\n본문")
    }

    func testSpeechStartsWithShortFirstSentence() {
        let text = "첫 문장입니다. 두 번째 문장입니다. 세 번째 문장입니다."
        XCTAssertEqual(PhotoTranslationLayout.speechSegments(text, first: 90, rest: 20),
                       ["첫 문장입니다.", "두 번째 문장입니다.", "세 번째 문장입니다."])
        XCTAssertEqual(PhotoTranslationLayout.speechSegments(text, first: 90, rest: 280),
                       ["첫 문장입니다.", "두 번째 문장입니다. 세 번째 문장입니다."])
        let long = String(repeating: "가나다 ", count: 40)
        let segments = PhotoTranslationLayout.speechSegments(long, first: 30, rest: 100)
        XCTAssertLessThanOrEqual(segments[0].count, 30)
        XCTAssertTrue(segments.allSatisfy { $0.count <= 100 })
        XCTAssertEqual(segments.joined(separator: " ").split(separator: " ").count, 40)
    }

    func testNeedsTranslationForMoreTargets() {
        let japanese = PhotoTranslationTargetLanguage(.japanese)!, vietnamese = PhotoTranslationTargetLanguage(.vietnamese)!
        XCTAssertFalse(PhotoTranslationLayout.needsTranslation("いらっしゃいませ", target: japanese))
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("Welcome to our store", target: japanese))
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("안녕하세요 반갑습니다", target: vietnamese))
    }

    func testTiltedLineKeepsRealHeightAndCorners() {
        // 오른쪽이 40px 올라간 기울어진 줄: 상자 높이는 70이지만 실제 줄 높이는 30이다.
        let quad = PhotoTextQuad(topLeft: .init(x: 0, y: 40), topRight: .init(x: 400, y: 0),
                                 bottomLeft: .init(x: 0, y: 70), bottomRight: .init(x: 400, y: 30))
        let line = RecognizedPhotoLine(text: "Tilted line", box: PhotoTextBox(x: 0, y: 0, width: 400, height: 70), quad: quad)
        let paragraphs = PhotoTranslationLayout.paragraphs(from: [line])
        XCTAssertEqual(paragraphs[0].lineHeight, 30, accuracy: 0.001)
        XCTAssertEqual(paragraphs[0].lineQuads, [quad])
        XCTAssertEqual(quad.width, (400.0 * 400 + 40 * 40).squareRoot(), accuracy: 0.001)
        let vision = PhotoTextQuad.fromVision(topLeft: .init(x: 0.1, y: 0.9), topRight: .init(x: 0.5, y: 0.9),
                                              bottomLeft: .init(x: 0.1, y: 0.8), bottomRight: .init(x: 0.5, y: 0.8),
                                              imageWidth: 1_000, imageHeight: 1_000)
        XCTAssertEqual(vision.topLeft.y, 100, accuracy: 0.001)
        XCTAssertEqual(vision.bottomRight.x, 500, accuracy: 0.001)
    }

    func testTiltedParagraphLinesAreGroupedLikeStraightOnes() {
        // 오른쪽으로 갈수록 20px 올라가는 줄 3개(줄 높이 30, 줄 간격 10). 반듯한 상자로 보면 서로 겹쳐 보인다.
        func tilted(_ text: String, top: Double) -> RecognizedPhotoLine {
            let quad = PhotoTextQuad(topLeft: .init(x: 0, y: top + 20), topRight: .init(x: 600, y: top),
                                     bottomLeft: .init(x: 0, y: top + 50), bottomRight: .init(x: 600, y: top + 30))
            return RecognizedPhotoLine(text: text, box: PhotoTextBox(x: 0, y: top, width: 600, height: 50), quad: quad)
        }
        let paragraphs = PhotoTranslationLayout.paragraphs(from: [
            tilted("first line of the abstract", top: 0), tilted("second line of the abstract", top: 40),
            tilted("third line of the abstract", top: 80),
        ])
        XCTAssertEqual(paragraphs.map(\.lineCount), [3])
        XCTAssertEqual(paragraphs[0].lineHeight, 30, accuracy: 0.001)
    }

    func testReviewFixesForParsingSplittingChineseAndWrap() {
        // 객체가 아닌 항목이 섞여도 나머지 줄은 읽는다.
        XCTAssertEqual(PhotoTranslationLayout.ocrLines(from: #"[1, "x", {"text": "OK", "bbox_2d": [0, 0, 10, 10]}]"#),
                       [PhotoOCRLine(text: "OK", corners: [0, 0, 10, 10])])
        // 글자 수 한도를 넘는 문단은 줄 단위로 나뉘고, 줄 좌표도 함께 나뉜다.
        let long = String(repeating: "a", count: 1_200)
        let parts = PhotoTranslationLayout.paragraphs(from: [line(long, x: 0, y: 0), line(long, x: 0, y: 36)])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.map(\.lineCount), [1, 1])
        XCTAssertEqual(parts.map(\.id), [0, 1])
        XCTAssertEqual(parts[1].lineBoxes.map(\.y), [36])
        // 간체·번체는 원문을 같은 중국어로 정한 경우만 건너뛴다.
        let simplified = PhotoTranslationTargetLanguage(.simplifiedChinese)!
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("東京歡迎你", target: simplified))
        XCTAssertTrue(PhotoTranslationLayout.needsTranslation("東京歡迎你", target: simplified, source: .traditionalChinese))
        XCTAssertFalse(PhotoTranslationLayout.needsTranslation("东京欢迎你", target: simplified, source: .simplifiedChinese))
        // 글자 하나가 너비보다 넓으면 줄 나눔 실패(더 작은 글자를 찾게 함).
        XCTAssertNil(PhotoTranslationLayout.wrap("가나다", width: 0.5, maxLines: 5) { Double($0.count) })
    }
}
