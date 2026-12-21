import XCTest
@testable import TanosiCore

@MainActor final class ConversationReadAccessTests:XCTestCase {
    func testForegroundPublicReadsAndConsentDoNotRequireVoiceOwner() async {
        let access=ConversationReadAccess(foreground:{true},background:{false})
        XCTAssertTrue(access.mayRead);XCTAssertTrue(access.mayPresentConsent);XCTAssertTrue(access.permits(nil))
    }
    func testBackgroundWithoutEstablishedVoiceCannotReadOrPrompt() async {
        let access=ConversationReadAccess(foreground:{false},background:{true})
        XCTAssertFalse(access.mayRead);XCTAssertFalse(access.mayPresentConsent);XCTAssertFalse(access.permits(nil))
    }
    func testOwnedBackgroundVoiceCanReadButNeverPresentConsent() async {
        let access=ConversationReadAccess(foreground:{false},background:{true}),owner=UUID();access.bind(owner)
        XCTAssertTrue(access.mayRead);XCTAssertTrue(access.permits(owner));XCTAssertFalse(access.mayPresentConsent)
    }
    func testStoppedOwnerCannotUseItsPermitEvenAfterForegroundReturn() async {
        var foreground=false;let access=ConversationReadAccess(foreground:{foreground},background:{!foreground}),owner=UUID();access.bind(owner)
        access.bind(nil);XCTAssertFalse(access.permits(owner));foreground=true;XCTAssertFalse(access.permits(owner));XCTAssertTrue(access.mayRead)
    }
    func testReplacementOwnerCannotReviveOldRead() async {
        let access=ConversationReadAccess(foreground:{false},background:{true}),old=UUID(),next=UUID();access.bind(old);access.bind(next)
        XCTAssertFalse(access.permits(old));XCTAssertTrue(access.permits(next))
    }
    func testInactiveSystemSheetDoesNotGrantBackgroundReadOrPrompt() async {
        let access=ConversationReadAccess(foreground:{false},background:{false});access.bind(UUID())
        XCTAssertFalse(access.mayRead);XCTAssertFalse(access.mayPresentConsent)
    }
    func testNoOwnerReadCannotAcquireNewBackgroundVoiceAuthority() async {
        let access=ConversationReadAccess(foreground:{false},background:{true});access.bind(UUID())
        XCTAssertFalse(access.permits(nil));XCTAssertTrue(access.mayRead)
    }
    func testForegroundStartPermitSurvivesLockOnlyWhileSameOwnerIsActive() async {
        var foreground=true;let access=ConversationReadAccess(foreground:{foreground},background:{!foreground}),owner=UUID();access.bind(owner)
        XCTAssertTrue(access.permits(owner));foreground=false;XCTAssertTrue(access.permits(owner));access.bind(nil);XCTAssertFalse(access.permits(owner))
    }
}
