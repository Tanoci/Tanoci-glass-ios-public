import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class PersonalMemoTests:XCTestCase {
    private func root() -> URL {
        URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/tanoci-memo-test-"+UUID().uuidString,isDirectory:true)
    }
    // Deliberately NOT encryption. Tests exercise exact persistence/graph logic;
    // the production CryptoKit/Keychain implementation requires Apple validation.
    private static let seal:@Sendable (Data,Bool) throws -> Data={data,_ in Data([0xAA])+Data(data.map{$0^0x55})}
    private static let open:@Sendable (Data) throws -> Data={data in guard data.first==0xAA else {throw PersonalMemoError.corrupt};return Data(data.dropFirst().map{$0^0x55})}
    private func store(_ path:URL) -> PersonalMemoStore {.init(root:path,seal:Self.seal,open:Self.open)}
    private func graph(_ path:URL) throws -> MemoGraph {try JSONDecoder().decode(MemoGraph.self,from:Self.open(Data(contentsOf:path.appendingPathComponent("memo-context-v1.enc"))))}
    private func ready(_ c:DeviceActionConfirmation) async throws -> UUID {
        for _ in 0..<10_000 {if let id=c.state?.id {return id};await Task.yield()};throw VoiceFailure.timeout
    }
    private func call(_ name:String="save_note",id:String="c",text:String="우유 사기") throws -> OmniToolCall {
        .init(responseID:"r",callID:id,name:name,arguments:try OmniProtocol.json(name=="save_note" ? ["text":text] : [:]))
    }
    private func input(_ id:String="u") -> OmniToolInput {.init(itemID:id,transcript:"우유 사기 메모해줘")}
    private func body(_ values:[OmniToolOutput]) throws -> [String:Any] {try JSONSerialization.jsonObject(with:Data(values[0].json.utf8)) as! [String:Any]}
    func testMemoPersistsAcrossActorReopenAndKeepsGraphEvidence() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)}
        try await store(path).save("  우유 사기  ",at:Date(timeIntervalSince1970:100))
        let notes=try await store(path).recent();XCTAssertEqual(notes,["우유 사기"])
        let g=try graph(path);XCTAssertEqual(g.relations[0].subject,g.user.id);XCTAssertEqual(g.user.name,"사용자")
        XCTAssertEqual(g.relations[0].predicate,"ASSOCIATED_WITH");XCTAssertEqual(g.relations[0].sensitivity,"PERSONAL")
        XCTAssertEqual(g.evidence[0].relation,g.relations[0].id);XCTAssertEqual(g.evidence[0].text,"우유 사기")
        XCTAssertEqual(g.relations[0].source,"USER_STATEMENT");XCTAssertEqual(g.relations[0].confidence,0.9)
    }
    func testMemoNormalizedRepeatReinforcesOriginalAndMovesToFront() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
        try await value.save("Milk  Store",at:Date(timeIntervalSince1970:10));try await value.save("두 번째",at:Date(timeIntervalSince1970:20))
        try await value.save("ＭＩＬＫ store",at:Date(timeIntervalSince1970:30))
        let notes=try await value.recent();XCTAssertEqual(notes,["Milk  Store","두 번째"])
        let g=try graph(path);XCTAssertEqual(g.relations.count,2);XCTAssertEqual(g.evidence.count,3)
        XCTAssertEqual(g.relations[0].updates,2);XCTAssertEqual(g.relations[0].confidence,0.9315,accuracy:0.000001)
    }
    func testCloudSnapshotIncludesAllNotesAndStableIDs() async throws {
        let path = root(); defer { try? FileManager.default.removeItem(at: path) }
        let value = store(path)
        for index in 0..<6 {
            try await value.save("메모 \(index)", at: Date(timeIntervalSince1970: Double(index + 1)))
        }
        let before = try await value.cloudSnapshot()
        XCTAssertEqual(before.count, 6)
        try await value.save("메모 0", at: Date(timeIntervalSince1970: 10))
        let after = try await value.cloudSnapshot()
        XCTAssertEqual(after.count, 6)
        XCTAssertEqual(after.first(where: { $0.text == "메모 0" })?.id,
                       before.first(where: { $0.text == "메모 0" })?.id)
        XCTAssertEqual(after.first(where: { $0.text == "메모 0" })?.updatedAt,
                       Date(timeIntervalSince1970: 10))
    }

    func testMemoRecentReturnsNewestFiveOnly() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
        for i in 0..<8 {try await value.save("메모 \(i)",at:Date(timeIntervalSince1970:Double(i)))}
        let notes=try await value.recent();XCTAssertEqual(notes,["메모 7","메모 6","메모 5","메모 4","메모 3"])
    }
    func testMemoSameTimestampPrefersReinforcedConfidenceLikeAndroidQuery() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path),at=Date(timeIntervalSince1970:100)
        try await value.save("처음",at:at);try await value.save("재확인",at:at);try await value.save("재확인",at:at)
        let notes=try await value.recent();XCTAssertEqual(notes,["재확인","처음"])
    }
    func testMemoClockRollbackCannotMakeReinforcedNoteOlder() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
        try await value.save("같은 메모",at:Date(timeIntervalSince1970:100));try await value.save("같은 메모",at:Date(timeIntervalSince1970:50))
        let g=try graph(path);XCTAssertEqual(g.relations[0].lastObservedAt,Date(timeIntervalSince1970:100))
        XCTAssertEqual(g.evidence.last?.observedAt,Date(timeIntervalSince1970:50))
    }
    func testMemoEmptyReadDoesNotWriteOrRequestCryptoKey() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)}
        let value=PersonalMemoStore(root:path,seal:{_,_ in XCTFail();return Data()},open:{_ in XCTFail();return Data()})
        let notes=try await value.recent();XCTAssertEqual(notes,[]);XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:path.path),[])
    }
    func testMemoInvalidInputsNeverCreateStoredPayload() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
        for text in ["  ","a\0b",String(repeating:"😀",count:1001)] {
            do{try await value.save(text,at:Date());XCTFail()}catch PersonalMemoError.invalid{}
        }
        do{try await value.save("x",at:Date(timeIntervalSince1970:.nan));XCTFail()}catch PersonalMemoError.invalid{}
        XCTAssertFalse(FileManager.default.fileExists(atPath:path.appendingPathComponent("memo-context-v1.enc").path))
    }
    func testMemoCorruptCiphertextCannotBeOverwrittenByNextSave() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
        try await value.save("기존",at:Date());let file=path.appendingPathComponent("memo-context-v1.enc"),bad=Data([1,2,3]);try bad.write(to:file)
        do{try await value.save("새 메모",at:Date());XCTFail()}catch{}
        XCTAssertEqual(try Data(contentsOf:file),bad)
    }
    func testMemoUnknownSchemaAndBrokenSubjectArePreserved() async throws {
        for invalidVersion in [true,false] {
            let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
            try await value.save("기존",at:Date());var g=try graph(path)
            if invalidVersion {g.version=2} else {g.user.id=UUID()}
            let file=path.appendingPathComponent("memo-context-v1.enc"),bad=try Self.seal(JSONEncoder().encode(g),false);try bad.write(to:file)
            do{_=try await value.recent();XCTFail()}catch PersonalMemoError.corrupt{}
            do{try await value.save("새 메모",at:Date());XCTFail()}catch{}
            XCTAssertEqual(try Data(contentsOf:file),bad)
        }
    }
    func testMemoEncryptionFailureKeepsPreviouslyCommittedData() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};try await store(path).save("기존",at:Date())
        let file=path.appendingPathComponent("memo-context-v1.enc"),before=try Data(contentsOf:file)
        let failing=PersonalMemoStore(root:path,seal:{_,creating in XCTAssertFalse(creating);throw PersonalMemoError.unavailable},open:Self.open)
        do{try await failing.save("실패",at:Date());XCTFail()}catch PersonalMemoError.unavailable{}
        XCTAssertEqual(try Data(contentsOf:file),before)
    }
    func testMemoConcurrentActorSavesDoNotLoseNotes() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)};let value=store(path)
        try await withThrowingTaskGroup(of:Void.self) {group in for i in 0..<20 {group.addTask{try await value.save("메모 \(i)",at:Date(timeIntervalSince1970:Double(i)))}};try await group.waitForAll()}
        XCTAssertEqual(try graph(path).relations.count,20);XCTAssertEqual(try graph(path).evidence.count,20)
    }
    func testMemoFileReplacedByDirectoryCannotBecomeEmptySuccess() async throws {
        let path=root();defer{try? FileManager.default.removeItem(at:path)}
        try FileManager.default.createDirectory(at:path.appendingPathComponent("memo-context-v1.enc"),withIntermediateDirectories:true)
        do{_=try await store(path).recent();XCTFail()}catch PersonalMemoError.unsafePath{}
    }
    func testMemoSaveToolRequiresExactConfirmationAndDisplaysCompleteText() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true})
        let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c)
        let before=await fake.saved;XCTAssertEqual(before,[]);XCTAssertEqual(c.state?.details.last?.value,"우유 사기")
        XCTAssertFalse(c.state?.description.contains("조회한 내용을 Qwen") == true)
        c.confirm(id:id);let result=try body(await task.value),saved=await fake.saved
        XCTAssertEqual(result["message"] as? String,"확인한 메모를 저장했어요.");XCTAssertEqual(saved,["우유 사기"])
    }
    func testMemoReadToolDisclosesTransferCapsFiveAndSpeaksTwoPrefixes() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});await fake.configure(notes:(0..<5).map{String(repeating:"메모\($0)",count:600)})
        let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await tools.execute(calls:[call("read_recent_notes")],input:input())};let id=try await ready(c)
        XCTAssertTrue(c.state?.description.contains("Qwen") == true);let before=await fake.reads;XCTAssertEqual(before,0)
        c.confirm(id:id);let result=try body(await task.value),notes=(result["result"] as! [String:Any])["notes"] as! [String]
        XCTAssertEqual(notes.count,5);XCTAssertTrue(notes.allSatisfy{$0.utf16.count==1000})
        XCTAssertTrue((result["message"] as! String).contains("2건"));XCTAssertFalse((result["message"] as! String).contains("메모2"))
    }
    func testMemoCancelDoesNotPersistOrReplaySameUtterance() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true})
        let value=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await value.execute(calls:[call()],input:input())};c.cancel(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"cancelled")
        let duplicate=try body(await value.execute(calls:[call(id:"new")],input:input()));XCTAssertEqual(duplicate["status"] as? String,"duplicate")
        let saved=await fake.saved;XCTAssertEqual(saved,[])
    }
    func testMemoFailedReadIsNotReportedAsNoNotes() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});await fake.configure(fail:true)
        let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await tools.execute(calls:[call("read_recent_notes")],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"failed");XCTAssertNil(result["result"]);XCTAssertFalse((result["message"] as! String).contains("없어요"))
    }
    func testMemoSaveFailureNeverSaysSaved() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});await fake.configure(fail:true)
        let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c));let result=try body(await task.value)
        XCTAssertEqual(result["status"] as? String,"failed");XCTAssertEqual(result["message"] as? String,"메모를 저장하지 못했어요.")
    }
    func testMemoStrictArgumentsAndUnconfirmedInputNeverTouchStore() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        for args in [#"{"text":"a","text":"b"}"#,#"{"text":4}"#,#"{"text":"a","extra":"b"}"#,"{}"] {
            let call=OmniToolCall(responseID:"r",callID:"c",name:"save_note",arguments:args)
            let result=try body(await tools.execute(calls:[call],input:input()));XCTAssertEqual(result["status"] as? String,"invalid_request")
        }
        let result=try body(await tools.execute(calls:[call()],input:.init(itemID:"u",transcript:"")));XCTAssertEqual(result["status"] as? String,"unconfirmed_input");XCTAssertNil(c.state)
    }
    func testMemoResetWaitingConfirmationNeverSaves() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c);tools.reset();c.confirm(id:id)
        do{_=try await task.value;XCTFail()}catch is CancellationError{}
        let saved=await fake.saved;XCTAssertEqual(saved,[])
    }
    func testMemoRouterMixedBatchCannotPresentConfirmation() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let router=try ConversationToolRouter(executors:[tools],instructions:"test",singleCallToolNames:["save_note","read_recent_notes"])
        let results=try await router.execute(calls:[call(),call("read_recent_notes",id:"other")],input:input());XCTAssertEqual(results.count,2);XCTAssertNil(c.state)
        XCTAssertEqual(router.configuration.receiptToolNames,["save_note","read_recent_notes"])
    }
    func testMemoForegroundLossBeforeConfirmationExecutionDoesNotSave() async throws {
        var active=true;let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});let tools=try MainMemoTools(confirmation:c,store:fake,available:{active})
        let task=Task{try await tools.execute(calls:[call()],input:input())};let id=try await ready(c);active=false;c.confirm(id:id)
        let result=try body(await task.value);XCTAssertEqual(result["status"] as? String,"foreground_required");let saved=await fake.saved;XCTAssertEqual(saved,[])
    }
    func testMemoResetDuringCommittedSaveDropsReceiptButRetainsExecutionOwner() async throws {
        let fake=MemoPort(),c=DeviceActionConfirmation(available:{true});await fake.configure(hold:true)
        let tools=try MainMemoTools(confirmation:c,store:fake,available:{true})
        let task=Task{try await tools.execute(calls:[call()],input:input())};c.confirm(id:try await ready(c))
        for _ in 0..<10_000 {
            let isWaiting=await fake.waiting
            if isWaiting {break}
            await Task.yield()
        }
        let waiting=await fake.waiting;XCTAssertTrue(waiting)
        tools.reset()
        let busy=try body(await tools.execute(calls:[call(id:"new")],input:input("new")));XCTAssertEqual(busy["status"] as? String,"busy")
        await fake.releaseSave()
        do{_=try await task.value;XCTFail()}catch is CancellationError{}
        let saved=await fake.saved;XCTAssertEqual(saved,["우유 사기"])
        XCTAssertNil(c.state)
    }
}
private actor MemoPort:PersonalMemoStoring {
    var saved:[String]=[],reads=0,notes:[String]=[],fail=false
    var hold=false
    private var continuation:CheckedContinuation<Void,Never>?
    var waiting:Bool {continuation != nil}
    func configure(notes:[String]=[],fail:Bool=false,hold:Bool=false) {self.notes=notes;self.fail=fail;self.hold=hold}
    func save(_ text:String,at:Date) async throws {if fail {throw PersonalMemoError.unavailable};saved.append(text);if hold {await withCheckedContinuation{continuation=$0}}}
    func releaseSave() {continuation?.resume();continuation=nil}
    func recent() throws -> [String] {reads+=1;if fail {throw PersonalMemoError.unavailable};return notes}
}
