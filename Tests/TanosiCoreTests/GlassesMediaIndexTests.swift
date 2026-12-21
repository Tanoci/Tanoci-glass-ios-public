import Foundation
import XCTest
@testable import TanosiCore

final class GlassesMediaIndexTests: XCTestCase {
    private func index(_ names: String) throws -> GlassesMediaIndex { try GlassesMediaIndex(data: Data(names.utf8)) }
    func testMediaEndpointAcceptsOnlyCanonicalPrivateIPv4HTTPBases() throws {
        for host in ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.49.1"] {
            let endpoint = try GlassesMediaEndpoint("http://\(host):8080/DCIM/")
            XCTAssertEqual(endpoint.indexURL.absoluteString, "http://\(host):8080/DCIM/media.config")
        }
        for raw in ["https://192.168.1.1/", "http://example.com/", "http://localhost/", "http://127.0.0.1/",
                    "http://169.254.1.1/", "http://172.15.1.1/", "http://172.32.1.1/", "http://192.169.1.1/",
                    "http://010.0.0.1/", "http://10.0.0.256/", "http://167772161/", "http://0x0a000001/",
                    "http://10.1/", "http://[::1]/", "http://10.0.0.1:0/", "http://10.0.0.1:65536/"] {
            XCTAssertThrowsError(try GlassesMediaEndpoint(raw), raw)
        }
    }
    func testMediaEndpointRejectsCredentialsEncodingControlsAndPathEscape() {
        for raw in ["http://user@10.0.0.1/", "http://10.0.0.1/?x=y", "http://10.0.0.1/#x",
                    "http://10.0.0.1/../", "http://10.0.0.1/a/../b/", "http://10.0.0.1/%2e%2e/",
                    "http://10.0.0.1/a%2fb/", "http://10.0.0.1/a b/", "http://10.0.0.1\\other/",
                    "http://10.0.0.1/\n", "http://10.0.0.1", "http://10.0.0.1//", " http://10.0.0.1/"] {
            XCTAssertThrowsError(try GlassesMediaEndpoint(raw), raw)
        }
    }
    func testMediaFileURLPreservesOriginAndEncodesSpacesExactlyOnce() throws {
        let endpoint = try GlassesMediaEndpoint("http://192.168.49.1:8080/DCIM/")
        let url = try endpoint.fileURL("photos/IMG (1).JPG")
        XCTAssertEqual(url.host, "192.168.49.1"); XCTAssertEqual(url.port, 8080)
        XCTAssertNil(url.query); XCTAssertNil(url.fragment)
        XCTAssertEqual(url.path, "/DCIM/photos/IMG (1).JPG")
        XCTAssertTrue(url.absoluteString.contains("%20")); XCTAssertFalse(url.absoluteString.contains("%2520"))
        for name in ["../x.jpg", "/x.jpg", "http://host/x", "a?x=y", "a#x", "a%2fb.jpg", "a\\b.jpg"] {
            XCTAssertThrowsError(try endpoint.fileURL(name))
        }
    }
    func testMediaSafeNameBoundsEachSegmentWithoutLosingRealNames() {
        for name in ["IMG_0001.JPG", "video-1.mp4", "voice (1).wav", "DCIM/100ABC/image.jpg"] {
            XCTAssertTrue(GlassesMediaIndex.isSafeName(name), name)
        }
        for name in ["", ".hidden", " a.jpg", "a.jpg ", "a.", "a//b", "a/", "a/../b", "한글.jpg",
                     "a\t.jpg", "a\0.jpg", String(repeating: "a", count: 129), Array(repeating: String(repeating: "a", count: 128), count: 4).joined(separator: "/")] {
            XCTAssertFalse(GlassesMediaIndex.isSafeName(name), name)
        }
    }
    func testMediaIndexSupportsVendorLineEndingsAndStableDeduplication() throws {
        XCTAssertEqual(try index("a.jpg\r\nb.mp4\ra.jpg\n\nvoice.wav\n").names, ["a.jpg", "b.mp4", "voice.wav"])
        XCTAssertEqual(try index("").names, [])
        XCTAssertThrowsError(try index("a.jpg\n \nb.jpg"))
    }
    func testMediaIndexRejectsMalformedUTF8ControlsAndTraversalAsWholeResponse() {
        for data in [Data([0xFF]), Data([0xC0, 0xAF]), Data("a.jpg\n../b.jpg".utf8),
                     Data("a.jpg\0".utf8), Data("a\u{FFFD}.jpg".utf8)] {
            XCTAssertThrowsError(try GlassesMediaIndex(data: data))
        }
    }
    func testMediaIndexCountsRawRowsBeforeDedupAndEnforcesByteLimit() throws {
        XCTAssertEqual(try index(String(repeating: "a.jpg\n", count: 4_096)).names, ["a.jpg"])
        XCTAssertThrowsError(try index(String(repeating: "a.jpg\n", count: 4_097)))
        XCTAssertThrowsError(try GlassesMediaIndex(data: Data(repeating: 10, count: GlassesMediaIndex.maximumBytes + 1)))
    }
    func testMediaCaptureSelectsOnlyOneUniqueNewJpegWithoutFilenameClockGuess() throws {
        let baseline = try index("20990101.jpg\nold.mp4")
        XCTAssertNil(try baseline.newJPEG(comparedTo: baseline))
        XCTAssertEqual(try index("00000001.JPEG\nold.mp4\n20990101.jpg").newJPEG(comparedTo: baseline), "00000001.JPEG")
    }
    func testLastJPEGUsesDeviceListingOrder() throws {
        let current = try index("old.jpg\nclip.mp4\nnew.JPEG\nvoice.wav")
        XCTAssertEqual(current.lastJPEG, "new.JPEG")
        XCTAssertEqual(current.jpegCount, 2)
        XCTAssertNil(try index("clip.mp4\nvoice.wav").lastJPEG)
    }
    func testPhysicalPhotoNeverReturnsAnOldPhoto() throws {
        let baseline = try index("a.jpg\nb.jpg")
        // The new photo is not listed yet: wait instead of returning the previous one.
        XCTAssertNil(try index("a.jpg\nb.jpg").physicalPhoto(baseline: baseline, expectedCount: 0, received: []))
        XCTAssertNil(try index("a.jpg\nb.jpg").physicalPhoto(baseline: nil, expectedCount: 3, received: []))
        XCTAssertNil(try index("a.jpg\nb.jpg").physicalPhoto(baseline: nil, expectedCount: 0, received: ["b.jpg"]))
        // No listing and no photo count: nothing proves which file is this shot.
        XCTAssertNil(try index("old.jpg").physicalPhoto(baseline: nil, expectedCount: 0, received: []))
        // Burst, a video in between and a removed file still pick the latest new photo.
        XCTAssertEqual(try index("b.jpg\nclip.mp4\nc.jpg\nd.JPG").physicalPhoto(baseline: baseline, expectedCount: 0, received: []), "d.JPG")
        XCTAssertEqual(try index("a.jpg\nb.jpg\nc.jpg").physicalPhoto(baseline: baseline, expectedCount: 3, received: []), "c.jpg")
        XCTAssertNil(try index("a.jpg\nb.jpg\nc.jpg").physicalPhoto(baseline: nil, expectedCount: 3, received: ["c.jpg"]))
        XCTAssertEqual(try index("a.jpg\nb.jpg\nc.jpg").physicalPhoto(baseline: nil, expectedCount: 3, received: ["b.jpg"]), "c.jpg")
    }
    func testMediaCaptureRejectsRemovedBaselineMultipleAdditionsAndNonJpeg() throws {
        let baseline = try index("old.jpg")
        for current in ["new.jpg", "old.jpg\na.jpg\nb.jpg", "old.jpg\nnew.mp4", "old.jpg\nnew.png"] {
            XCTAssertThrowsError(try index(current).newJPEG(comparedTo: baseline)) {
                XCTAssertEqual($0 as? GlassesTransferFailure, .ambiguousPhoto)
            }
        }
    }
    func testMediaByteBudgetRejectsOversizeBeforeWriteAndLeavesCountUnchanged() throws {
        XCTAssertThrowsError(try GlassesMediaByteBudget(expected: 101, maximum: 100))
        var value = try GlassesMediaByteBudget(expected: -1, maximum: 100)
        try value.append(count: 90)
        XCTAssertThrowsError(try value.append(count: 11)); XCTAssertEqual(value.received, 90)
        try value.append(count: 10); XCTAssertNoThrow(try value.finish())
    }
    func testMediaByteBudgetRequiresExactLengthAndDistinguishesEmptyIndexFromFile() throws {
        var value = try GlassesMediaByteBudget(expected: 10, maximum: 100)
        try value.append(count: 9); XCTAssertThrowsError(try value.finish())
        XCTAssertThrowsError(try value.append(count: 2)); XCTAssertEqual(value.received, 9)
        try value.append(count: 1); XCTAssertNoThrow(try value.finish())
        let empty = try GlassesMediaByteBudget(expected: 0, maximum: 100)
        XCTAssertNoThrow(try empty.finish(allowEmpty: true)); XCTAssertThrowsError(try empty.finish())
    }
    func testMediaByteBudgetRejectsInvalidCountsAndIntegerOverflow() throws {
        XCTAssertThrowsError(try GlassesMediaByteBudget(expected: -2, maximum: 100))
        XCTAssertThrowsError(try GlassesMediaByteBudget(expected: -1, maximum: 0))
        var value = try GlassesMediaByteBudget(expected: -1, maximum: Int64.max)
        XCTAssertThrowsError(try value.append(count: -1))
        try value.append(count: Int.max)
        XCTAssertThrowsError(try value.append(count: 1)); XCTAssertEqual(value.received, Int64.max)
    }
}
