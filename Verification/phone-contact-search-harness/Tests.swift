import XCTest
import Contacts
import UIKit
import TanosiCore
@testable import PhoneContactSearchHarness

@MainActor final class PhoneContactSearchTests:XCTestCase {
    private func reset(){CNContactStore.reset();UIApplication.shared.applicationState = .active}
    private func row(_ id:String="id",name:String="김테스트",number:String="010-1234-5678") -> CNContact {
        .init(id:id,name:name,phones:[.init(CNPhoneNumber(number),label:"휴대전화")])
    }
    func testContactsExistingAuthorizationDoesNotPromptOrReadDuringPreparation() async throws {
        reset();try await PhoneContactSearch.prepareAccess();XCTAssertEqual(CNContactStore.requests,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testContactsUndeterminedRequestsOnceAndRechecksActualAuthorization() async throws {
        reset();CNContactStore.status = .notDetermined;CNContactStore.onRequest={CNContactStore.status = .authorized;return true}
        try await PhoneContactSearch.prepareAccess();XCTAssertEqual(CNContactStore.requests,1);XCTAssertEqual(CNContactStore.reads,0)
        reset();CNContactStore.status = .notDetermined;CNContactStore.onRequest={true}
        do{try await PhoneContactSearch.prepareAccess();XCTFail()}catch ContactAccessFailure.permissionDenied{}
    }
    func testContactsLimitedAccessUsesOnlyReturnedContactsWithoutExpandingPermission() async throws {
        reset();CNContactStore.status = .limited;CNContactStore.rows=[row()]
        XCTAssertTrue(PhoneContactSearch.limitedAccess)
        try await PhoneContactSearch.prepareAccess();let result=try await PhoneContactSearch.search("김")
        XCTAssertEqual(result.count,1);XCTAssertEqual(CNContactStore.requests,0)
    }
    func testContactsDeniedAndRestrictedNeverPromptOrRead() async throws {
        for status in [CNAuthorizationStatus.denied,.restricted] {
            reset();CNContactStore.status=status
            do{try await PhoneContactSearch.prepareAccess();XCTFail()}catch ContactAccessFailure.permissionDenied{}
            do{_=try await PhoneContactSearch.search("김");XCTFail()}catch ContactAccessFailure.permissionDenied{}
            XCTAssertEqual(CNContactStore.requests,0);XCTAssertEqual(CNContactStore.reads,0)
        }
    }
    func testContactsSubstringSearchRetainsPhoneLabelsAndRequestsNoUnrelatedFields() async throws {
        reset();CNContactStore.rows=[row("1",name:"회사 김테스트"),row("2",name:"이테스트")]
        let result=try await PhoneContactSearch.search("김테")
        XCTAssertEqual(result.map(\.name),["회사 김테스트"]);XCTAssertEqual(result[0].number,"010-1234-5678");XCTAssertEqual(result[0].label,"휴대전화")
        XCTAssertEqual(CNContactStore.lastRequest?.keysToFetch.compactMap{$0 as? String},["fullName","identifier","phoneNumbers"])
        XCTAssertEqual(CNContactStore.lastRequest?.unifyResults,true)
    }
    func testContactsKeepsFiftySortedPhoneRowsAcrossEntireEnumeration() async throws {
        reset();CNContactStore.rows=(0..<60).reversed().map{row(String($0),name:String(format:"Test %02d",$0))}
        let result=try await PhoneContactSearch.search("test")
        XCTAssertEqual(result.count,50);XCTAssertEqual(result.first?.name,"Test 00");XCTAssertEqual(result.last?.name,"Test 49")
    }
    func testContactsIgnoresBlankNumbersAndUsesFallbackNameAndType() async throws {
        reset();CNContactStore.rows=[.init(id:"a",name:" ",phones:[.init(CNPhoneNumber("  ")),.init(CNPhoneNumber("123"))])]
        let result=try await PhoneContactSearch.search("이름 없음")
        XCTAssertEqual(result.count,1);XCTAssertEqual(result[0].label,"기타");XCTAssertEqual(result[0].number,"123")
    }
    func testContactsRevocationDuringEnumerationDropsResults() async throws {
        reset();CNContactStore.rows=[row()];CNContactStore.onRead={CNContactStore.status = .denied}
        do{_=try await PhoneContactSearch.search("김");XCTFail()}catch ContactAccessFailure.permissionDenied{}
    }
    func testContactsWorkerCancellationStopsEnumerationAndDiscardsResults() async throws {
        reset();CNContactStore.rows=[row()];CNContactStore.onRead={withUnsafeCurrentTask{$0?.cancel()}}
        do{_=try await PhoneContactSearch.search("김");XCTFail()}catch is CancellationError{}
    }
    func testContactsNativeEnumerationErrorCannotBecomeEmptySuccess() async throws {
        reset();CNContactStore.onRead={throw ContactAccessFailure.unavailable}
        do{_=try await PhoneContactSearch.search("김");XCTFail()}catch ContactAccessFailure.unavailable{}
    }
    func testContactsBackgroundCannotPromptOrEnumerate() async throws {
        reset();UIApplication.shared.applicationState = .background
        do{try await PhoneContactSearch.prepareAccess();XCTFail()}catch ContactAccessFailure.foregroundRequired{}
        do{_=try await PhoneContactSearch.search("김");XCTFail()}catch ContactAccessFailure.foregroundRequired{}
        XCTAssertEqual(CNContactStore.requests,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testContactsFullToLimitedDuringReadDiscardsPreviouslyAccessibleRows() async throws {
        reset();CNContactStore.rows=[row()];CNContactStore.onRead={CNContactStore.status = .limited}
        do{_=try await PhoneContactSearch.search("김");XCTFail()}catch ContactAccessFailure.unavailable{}
    }
    func testContactsStoreChangeDuringReadDiscardsStaleSelection() async throws {
        reset();CNContactStore.status = .limited;CNContactStore.rows=[row()]
        CNContactStore.onRead={NotificationCenter.default.post(name:.CNContactStoreDidChange,object:nil)}
        do{_=try await PhoneContactSearch.search("김");XCTFail()}catch ContactAccessFailure.unavailable{}
    }
    func testContactSelectionRequiresFreshIdentityNameNumberAndLabel() async throws {
        reset();CNContactStore.rows=[row()]
        let selected=try await PhoneContactSearch.search("김")[0]
        let same=try await PhoneContactSearch.revalidate(selected);XCTAssertTrue(same)
        for replacement in [row("different"),row(name:"김이름변경"),row(number:"01099998888"),CNContact(id:"id",name:"김테스트",phones:[.init(CNPhoneNumber("010-1234-5678"),label:"직장")])] {
            CNContactStore.rows=[replacement];let valid=try await PhoneContactSearch.revalidate(selected);XCTAssertFalse(valid)
        }
    }
    func testContactSelectionRemovedFromLimitedSubsetCannotBeUsed() async throws {
        reset();CNContactStore.rows=[row()];let selected=try await PhoneContactSearch.search("김")[0]
        CNContactStore.status = .limited;CNContactStore.rows=[]
        let valid=try await PhoneContactSearch.revalidate(selected);XCTAssertFalse(valid)
    }
    func testContactSelectionRechecksPermissionInsteadOfUsingCachedNumber() async throws {
        reset();CNContactStore.rows=[row()];let selected=try await PhoneContactSearch.search("김")[0]
        CNContactStore.status = .denied
        do{_=try await PhoneContactSearch.revalidate(selected);XCTFail()}catch ContactAccessFailure.permissionDenied{}
        XCTAssertEqual(CNContactStore.reads,1)
    }
    func testContactDirectSpokenNumberDoesNotReadOrRequestContactsButRejectsDialControls() async throws {
        reset();CNContactStore.status = .denied
        let direct=ContactPhone(identifier:MainCommunicationTools.directNumberIdentifier,name:"말씀하신 번호",number:"01012345678",label:"직접 입력")
        let valid=try await PhoneContactSearch.revalidate(direct);XCTAssertTrue(valid)
        let unsafe=ContactPhone(identifier:direct.identifier,name:direct.name,number:"*123#",label:direct.label)
        let rejected=try await PhoneContactSearch.revalidate(unsafe);XCTAssertFalse(rejected)
        XCTAssertEqual(CNContactStore.requests,0);XCTAssertEqual(CNContactStore.reads,0)
    }
    func testContactRevalidationCannotRunInBackgroundEvenForSpokenNumber() async throws {
        reset();UIApplication.shared.applicationState = .background
        let direct=ContactPhone(identifier:MainCommunicationTools.directNumberIdentifier,name:"말씀하신 번호",number:"01012345678",label:"직접 입력")
        do{_=try await PhoneContactSearch.revalidate(direct);XCTFail()}catch ContactAccessFailure.foregroundRequired{}
        XCTAssertEqual(CNContactStore.reads,0)
    }
}
