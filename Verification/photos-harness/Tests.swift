import Foundation
import XCTest
import Photos
import UIKit
@testable import TanosiCore
import CryptoKit
@testable import PhonePhotosHarness

final class PhonePhotosTests:XCTestCase {
    func pending(data:Data=Data([1,2,3,4]))->ImportedCapture {
        var digest=SHA256();digest.update(data:data)
        var item=ImportedCapture(sourceName:"sample.jpg",format:.jpeg,sha256:digest.finalize().map {String(format:"%02x",$0)}.joined(),byteCount:Int64(data.count),durationMillis:nil,playbackReady:true)
        item.exportState = .pending;item.exportAttempt=UUID();return item
    }
    func album(_ capture:ImportedCapture,chunks:[Data]=[Data([1,2]),Data([3,4])],name:String?=nil,kind:PHAssetResourceType = .photo,failure:Bool=false) {
        let resource=PHAssetResource(type:kind,name:name ?? "TANOCI-"+capture.filename,chunks:chunks,failure:failure)
        let album=PHAssetCollection(title:"TANOCI");album.assets=[PHAsset(id:"existing-id",resources:[resource])]
        PhotosMock.access {$0.albums=[album]}
    }
    func testPendingLookupVerifiesStreamedOriginalAndReturnsExistingReceipt() async throws {
        await reset();let item=pending();album(item)
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item)
        XCTAssertEqual(receipt,PhotoExportReceipt(localIdentifier:"existing-id",alreadySaved:true))
        PhotosMock.access {s in XCTAssertEqual(s.resourceRequests,1);XCTAssertEqual(s.networkAllowed,[false]);XCTAssertEqual(s.requests,0);XCTAssertTrue(s.cancelledResources.isEmpty)}
    }
    func testPendingLookupNeverReadsUnrelatedFilename() async throws {
        await reset();let item=pending();album(item,name:"other.jpg")
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        XCTAssertEqual(PhotosMock.access {$0.resourceRequests},0)
    }
    func testPendingLookupRejectsWrongOriginalKindBeforeReading() async throws {
        await reset();let item=pending();album(item,kind:.video)
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        XCTAssertEqual(PhotosMock.access {$0.resourceRequests},0)
    }
    func testPendingLookupSameNameAndSizeWithDifferentDigestStaysUnknown() async throws {
        await reset();let item=pending();album(item,chunks:[Data([4,3,2,1])])
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        XCTAssertEqual(PhotosMock.access {$0.requests},0)
    }
    func testPendingLookupRejectsTruncatedResource() async throws {
        await reset();let item=pending();album(item,chunks:[Data([1,2,3])])
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
    }
    func testPendingLookupOverBudgetCancelsAndDiscardsFollowingBytes() async throws {
        await reset();let item=pending();album(item,chunks:[Data([1,2,3,4,5]),Data([1,2,3,4])])
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        XCTAssertEqual(PhotosMock.access {$0.cancelledResources},[1])
    }
    func testPendingLookupDataErrorCannotBecomeSavedEvenWithMatchingBytes() async throws {
        await reset();let item=pending();album(item,failure:true)
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        XCTAssertEqual(PhotosMock.access {$0.networkAllowed},[false])
    }
    func testPendingLookupLimitedAccessDoesNotScanOrRequestUpgrade() async throws {
        await reset();let item=pending();album(item);PhotosMock.access {$0.readWrite = .limited}
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        PhotosMock.access {s in XCTAssertEqual(s.fetches,0);XCTAssertEqual(s.assetFetches,0);XCTAssertTrue(s.prompts.isEmpty)}
    }
    func testPendingLookupCancellationRetiresRequestAndIgnoresLateMatch() async throws {
        await reset();let item=pending();album(item);PhotosMock.access {$0.holdResources=true}
        let task=Task {try await PhonePhotoLibrary().recoverReceipt(for:item)}
        await until {PhotosMock.access {$0.heldResourceIDs==[1]}};task.cancel()
        do{_ = try await task.value;XCTFail("Expected cancellation")}catch{XCTAssertTrue(error is CancellationError)}
        PhotosMock.deliverResource(1)
        PhotosMock.access {s in XCTAssertEqual(s.cancelledResources,[1]);XCTAssertEqual(s.requests,0)}
    }
    func testPendingLookupTimeoutLeavesUnknownAndDiscardsLateResult() async throws {
        await reset();let item=pending();album(item);PhotosMock.access {$0.holdResources=true}
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:item);XCTAssertNil(receipt)
        XCTAssertEqual(PhotosMock.access {$0.cancelledResources},[1]);PhotosMock.deliverResource(1)
    }
    func testPendingLookupProgressCanContinueBeyondFifteenSeconds() async throws {
        await reset();let item=pending();album(item,chunks:[]);PhotosMock.access {$0.holdResources=true}
        let task=Task {try await PhonePhotoLibrary().recoverReceipt(for:item)}
        await until {PhotosMock.access {$0.heldResourceIDs==[1]}}
        try await Task.sleep(nanoseconds:8_000_000_000);PhotosMock.resourceChunk(Data([1,2]),id:1)
        try await Task.sleep(nanoseconds:8_000_000_000);PhotosMock.resourceChunk(Data([3,4]),id:1)
        PhotosMock.deliverResource(1);let receipt=try await task.value
        XCTAssertEqual(receipt?.localIdentifier,"existing-id");XCTAssertTrue(PhotosMock.access {$0.cancelledResources.isEmpty})
    }
    func testNonPendingCaptureCannotTriggerPermissionOrResourceLookup() async throws {
        await reset();PhotosMock.access {$0.readWrite = .notDetermined}
        let receipt=try await PhonePhotoLibrary().recoverReceipt(for:capture());XCTAssertNil(receipt)
        PhotosMock.access {s in XCTAssertTrue(s.prompts.isEmpty);XCTAssertEqual(s.fetches,0)}
    }
    func testPendingMissingAlbumDoesNotCreateAnAlbumOrRetryAsset() async throws {
        await reset();let receipt=try await PhonePhotoLibrary().recoverReceipt(for:pending());XCTAssertNil(receipt)
        PhotosMock.access {s in XCTAssertEqual(s.requests,0);XCTAssertEqual(s.albumCreates,0);XCTAssertEqual(s.assetFetches,0)}
    }
    let file=URL(fileURLWithPath:"C:/synthetic/capture.jpg")
    func capture(_ format:CaptureFormat = .jpeg)->ImportedCapture{
        ImportedCapture(sourceName:"sample."+format.rawValue,format:format,sha256:String(repeating:"a",count:64),byteCount:100,durationMillis:format.isVideo ? 1000 : nil,playbackReady:true)
    }
    func reset() async {PhotosMock.reset();await MainActor.run {UIApplication.shared.applicationState = .active}}
    func until(_ predicate:()->Bool) async {
        for _ in 0..<200{if predicate(){return};try? await Task.sleep(nanoseconds:5_000_000)};XCTFail("Expected mock Photos state")
    }
    func failure(_ expected:PhotoExportFailure,operation:()async throws ->PhotoExportReceipt) async {
        do{_ = try await operation();XCTFail("Expected Photos failure")}catch{XCTAssertEqual(error as? PhotoExportFailure,expected)}
    }
    func testPhotoCreatesTANOCIAndMembershipInSingleCommit() async throws {
        await reset();let item=capture();let receipt=try await PhonePhotoLibrary().saveCapture(item,file:file)
        XCTAssertFalse(receipt.localIdentifier.isEmpty)
        PhotosMock.access {s in
            XCTAssertEqual(s.requests,1);XCTAssertEqual(s.albums.map(\.localizedTitle),["TANOCI"]);XCTAssertEqual(s.members,1)
            XCTAssertEqual(s.resources.first?.type,.photo);XCTAssertEqual(s.resources.first?.file,file)
            XCTAssertEqual(s.resources.first?.move,false);XCTAssertEqual(s.resources.first?.name,"TANOCI-"+item.filename)
        }
    }
    func testVideoReusesExistingAlbumWithoutReadingPhotos() async throws {
        await reset();PhotosMock.access {$0.albums=[PHAssetCollection(title:"Vacation"),PHAssetCollection(title:"TANOCI")]}
        _ = try await PhonePhotoLibrary().saveCapture(capture(.mp4),file:file)
        PhotosMock.access {s in XCTAssertEqual(s.albumCreates,0);XCTAssertEqual(s.members,1);XCTAssertEqual(s.resources.first?.type,.video)}
    }
    func testLimitedPermissionWritesAssetWithoutAnyAlbumQuery() async throws {
        await reset();PhotosMock.access {$0.readWrite = .limited;$0.addOnly = .denied}
        _ = try await PhonePhotoLibrary().saveCapture(capture(),file:file)
        PhotosMock.access {s in XCTAssertEqual(s.fetches,0);XCTAssertEqual(s.albumCreates,0);XCTAssertEqual(s.members,0);XCTAssertEqual(s.resources.count,1)}
    }
    func testAutomaticAddOnlyGrantDoesNotUpgradePermission() async throws {
        await reset();PhotosMock.access {$0.readWrite = .notDetermined}
        let writer=PhonePhotoLibrary();let permitted=await writer.canSaveWithoutPrompt();XCTAssertTrue(permitted)
        _ = try await writer.saveCapture(capture(),file:file,allowAuthorizationPrompt:false)
        PhotosMock.access {s in XCTAssertTrue(s.prompts.isEmpty);XCTAssertEqual(s.fetches,0);XCTAssertEqual(s.resources.count,1)}
    }
    func testManualForegroundRequestsAlbumPermission() async throws {
        await reset();PhotosMock.access {$0.readWrite = .notDetermined;$0.addOnly = .notDetermined}
        _ = try await PhonePhotoLibrary().saveCapture(capture(),file:file)
        PhotosMock.access {s in XCTAssertEqual(s.prompts,[.readWrite]);XCTAssertEqual(s.members,1)}
    }
    func testBackgroundNeverShowsPermissionPrompt() async {
        await reset();await MainActor.run {UIApplication.shared.applicationState = .background}
        PhotosMock.access {$0.readWrite = .notDetermined;$0.addOnly = .notDetermined}
        await failure(.denied){try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        PhotosMock.access {s in XCTAssertTrue(s.prompts.isEmpty);XCTAssertEqual(s.requests,0)}
    }
    func testDeniedAccessDoesNotQueryOrSubmit() async {
        await reset();PhotosMock.access {$0.readWrite = .denied;$0.addOnly = .denied}
        let writer=PhonePhotoLibrary();let allowed=await writer.canSaveWithoutPrompt();XCTAssertFalse(allowed)
        await failure(.denied){try await writer.saveCapture(self.capture(),file:self.file)}
        PhotosMock.access {s in XCTAssertEqual(s.fetches,0);XCTAssertEqual(s.requests,0)}
    }
    func testDifferentWriterInstancesSerializeAlbumCreationUntilCommit() async throws {
        await reset();PhotosMock.access {$0.hold=true}
        let first=Task {try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        await until {PhotosMock.access {$0.pendingCount==1}}
        let second=Task {try await PhonePhotoLibrary().saveCapture(self.capture(.mp4),file:self.file)}
        try await Task.sleep(nanoseconds:20_000_000);XCTAssertEqual(PhotosMock.access {$0.requests},1)
        PhotosMock.finish();_ = try await first.value
        await until {PhotosMock.access {$0.pendingCount==1}};PhotosMock.finish();_ = try await second.value
        PhotosMock.access {s in XCTAssertEqual(s.albumCreates,1);XCTAssertEqual(s.albums.count,1);XCTAssertEqual(s.members,2)}
    }
    func testCancellationWhileQueuedDoesNotSubmitSecondAsset() async throws {
        await reset();PhotosMock.access {$0.hold=true}
        let first=Task {try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        await until {PhotosMock.access {$0.pendingCount==1}}
        let second=Task {try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)};second.cancel()
        PhotosMock.finish();_ = try await first.value
        do{_ = try await second.value;XCTFail("Expected cancellation")}catch{XCTAssertTrue(error is CancellationError)}
        XCTAssertEqual(PhotosMock.access {$0.requests},1)
    }
    func testCancellationAfterSubmissionKeepsRealReceipt() async throws {
        await reset();PhotosMock.access {$0.hold=true}
        let task=Task {try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        await until {PhotosMock.access {$0.pendingCount==1}};task.cancel();PhotosMock.finish()
        let receipt=try await task.value;XCTAssertFalse(receipt.localIdentifier.isEmpty)
        XCTAssertEqual(PhotosMock.access {$0.resources.count},1)
    }
    func testUnmodifiableAlbumFailsBeforeCreatingAsset() async {
        await reset();PhotosMock.access {$0.albums=[PHAssetCollection(title:"TANOCI")];$0.rejectAlbumChange=true}
        await failure(.failed){try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        XCTAssertEqual(PhotosMock.access {$0.assetRequests},0)
    }
    func testFailedTransactionDoesNotPublishAlbumOrAsset() async {
        await reset();PhotosMock.access {$0.success=false}
        await failure(.failed){try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        PhotosMock.access {s in XCTAssertTrue(s.albums.isEmpty);XCTAssertTrue(s.resources.isEmpty)}
    }
    func testSuccessfulCommitWithoutIdentifierIsUncertain() async {
        await reset();PhotosMock.access {$0.missingPlaceholder=true}
        await failure(.unknownOutcome){try await PhonePhotoLibrary().saveCapture(self.capture(),file:self.file)}
        XCTAssertEqual(PhotosMock.access {$0.resources.count},1)
    }
    func testAudioCaptureCannotPromptOrSubmitToPhotos() async {
        await reset();PhotosMock.access {$0.readWrite = .notDetermined}
        await failure(.invalidPhoto){try await PhonePhotoLibrary().saveCapture(self.capture(.opus),file:self.file)}
        PhotosMock.access {s in XCTAssertTrue(s.prompts.isEmpty);XCTAssertEqual(s.requests,0)}
    }
    func testPhoneJPEGKeepsAddOnlyPathAndDoesNotCreateAlbum() async throws {
        await reset();let data=Data([1,2,3]);_ = try await PhonePhotoLibrary().saveJPEG(data)
        PhotosMock.access {s in XCTAssertEqual(s.prompts,[.addOnly]);XCTAssertEqual(s.fetches,0);XCTAssertEqual(s.resources.first?.data,data)}
    }
    func testManualLimitedAnswerStillSavesWithoutAlbum() async throws {
        await reset();PhotosMock.access {$0.readWrite = .notDetermined;$0.addOnly = .notDetermined;$0.answer = .limited}
        _ = try await PhonePhotoLibrary().saveCapture(capture(),file:file)
        PhotosMock.access {s in XCTAssertEqual(s.prompts,[.readWrite]);XCTAssertEqual(s.fetches,0);XCTAssertEqual(s.resources.count,1)}
    }
}
