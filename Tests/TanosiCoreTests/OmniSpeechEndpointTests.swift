import Foundation
import XCTest
@testable import TanosiCore

final class OmniSpeechEndpointTests: XCTestCase {
    private func packet(_ type: String, _ fields: [String: Any] = [:]) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields.merging(["type": type]) { _, new in new })
    }
    private func ready(text: Bool = false) throws -> OmniProtocol {
        var value = OmniProtocol(textInput: text)
        _ = try value.receive(packet("session.created"))
        _ = try value.receive(packet("session.updated"))
        return value
    }
    private func onset(_ id: String, _ value: inout OmniProtocol) throws {
        _ = try value.receive(packet("input_audio_buffer.speech_started", ["item_id": id]))
    }
    private func endpoint(_ id: String?, _ value: inout OmniProtocol) throws {
        _ = try value.receive(packet("input_audio_buffer.speech_stopped", id.map { ["item_id": $0] } ?? [:]))
    }
    func testOnlyMatchingEndpointReleasesSpeakingGate() throws {
        var value = try ready()
        XCTAssertFalse(value.userSpeaking)
        try onset("current", &value)
        XCTAssertTrue(value.userSpeaking)
        try endpoint("current", &value)
        XCTAssertFalse(value.userSpeaking)
        XCTAssertTrue(value.turnInProgress, "Awaiting an answer still holds the conversation turn")
    }
    func testResponseCreatedDuringContinuedSpeechDoesNotReleaseGate() throws {
        var value = try ready()
        try onset("current", &value)
        _ = try value.receive(packet("response.created", ["response": ["id": "r"]]))
        XCTAssertTrue(value.userSpeaking)
        try endpoint("current", &value)
        XCTAssertFalse(value.userSpeaking)
    }
    func testLateEndpointCannotUnmuteNewUtteranceEvenAfterContextWasInvalidated() throws {
        var value = try ready()
        try onset("old", &value)
        try onset("new", &value)
        try endpoint("old", &value)
        XCTAssertTrue(value.userSpeaking)
        XCTAssertNil(value.confirmedUserInput, "Retain the existing stricter context invalidation")
        try endpoint("unrelated", &value)
        XCTAssertTrue(value.userSpeaking)
        try endpoint("new", &value)
        XCTAssertFalse(value.userSpeaking)
    }
    func testMissingEndpointIdentityCannotUnmuteKnownUtterance() throws {
        var value = try ready()
        try onset("current", &value)
        try endpoint(nil, &value)
        XCTAssertTrue(value.userSpeaking)
        try endpoint("current", &value)
        XCTAssertFalse(value.userSpeaking)
    }
    func testAnonymousOnsetUsesEndpointAndDoesNotInventContext() throws {
        var value = try ready()
        _ = try value.receive(packet("input_audio_buffer.speech_started"))
        XCTAssertTrue(value.userSpeaking)
        try endpoint(nil, &value)
        XCTAssertFalse(value.userSpeaking)
        XCTAssertNil(value.confirmedUserInput)
    }
    func testTextInputNeverAcquiresSpeakingGate() throws {
        var value = try ready(text: true)
        try onset("provider", &value)
        XCTAssertFalse(value.userSpeaking)
        _ = try value.submitText("대한민국 수도 검색해줘", itemID: "typed")
        XCTAssertFalse(value.userSpeaking)
        try endpoint("provider", &value)
        XCTAssertFalse(value.userSpeaking)
    }
    func testPreHandshakeSpeechAndFreshSessionCannotRetainOldGate() throws {
        var value = OmniProtocol()
        try onset("before-ready", &value)
        XCTAssertFalse(value.userSpeaking)
        value = try ready()
        try onset("old-session", &value)
        XCTAssertTrue(value.userSpeaking)
        value = try ready()
        XCTAssertFalse(value.userSpeaking)
    }
}
