import Foundation
import XCTest
@testable import TanosiCore

private final class ResearchConnectionFixture: PublicResearchConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var packets: [Data], written: [String] = [], pending: CheckedContinuation<Data, Error>?
    private var stopped = false, closes = 0, reads = 0
    let failSend: Bool, cooperative: Bool
    init(_ packets: [Data], failSend: Bool = false, cooperative: Bool = true) { self.packets = packets; self.failSend = failSend; self.cooperative = cooperative }
    var sent: [String] { lock.lock(); defer { lock.unlock() }; return written }
    var closeCount: Int { lock.lock(); defer { lock.unlock() }; return closes }
    var receiveCount: Int { lock.lock(); defer { lock.unlock() }; return reads }
    var waiting: Bool { lock.lock(); defer { lock.unlock() }; return pending != nil }
    private func write(_ text: String) throws { lock.lock(); defer { lock.unlock() }; if failSend { throw PublicSearchFailure.connection }; written.append(text) }
    func send(_ text: String) async throws { try write(text) }
    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock(); reads += 1
            if stopped && cooperative { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            if !packets.isEmpty { let value=packets.removeFirst();lock.unlock();continuation.resume(returning:value);return }
            pending=continuation;lock.unlock()
        }
    }
    func cancel() {
        lock.lock();stopped=true;closes += 1
        let continuation=cooperative ? pending:nil;if cooperative {pending=nil};lock.unlock()
        continuation?.resume(throwing:CancellationError())
    }
    func completeLate(_ data: Data) {lock.lock();let continuation=pending;pending=nil;lock.unlock();continuation?.resume(returning:data)}
}

@MainActor final class PublicResearchTests: XCTestCase {
    private let query = "Node.js v22.20.0 이벤트 문서 확인"
    private let now = Date(timeIntervalSince1970:1_791_331_200)
    private let source: [String:Any] = ["title":"공식 자료","url":"https://example.com/report","published_at":"2026-10-07"]
    private func event(_ type: String, _ fields: [String:Any] = [:]) throws -> Data {var value=fields;value["type"]=type;return try JSONSerialization.data(withJSONObject:value)}
    private func object(_ text: String) throws -> [String:Any] {try JSONSerialization.jsonObject(with:Data(text.utf8)) as! [String:Any]}
    private func messages(_ actions: [PublicResearchAction]) -> [String] {actions.compactMap{if case .send(let value)=$0{return value};return nil}}
    private func ready() throws -> PublicResearchProtocol {
        var machine=try PublicResearchProtocol(query:query,now:now)
        _=try machine.receive(event("session.created"));_=try machine.receive(event("session.updated",["session":["enable_search":true]]));return machine
    }
    private func started() throws -> PublicResearchProtocol {var machine=try ready();_=try machine.receive(event("response.created",["response":["id":"r"]]));return machine}
    private func text(_ value: String = "공식 문서에서 확인한 내용입니다.", id: String = "r", item: String = "i") throws -> Data {try event("response.text.done",["response_id":id,"item_id":item,"text":value])}
    private func response(count: Any = 1, sources: [[String:Any]]? = nil, status: String = "completed", id: String = "r") -> [String:Any] {
        ["id":id,"status":status,"output":[],"usage":["plugins":["search":["count":count]]],"search_info":["search_results":sources ?? [source]]]
    }
    private func done(_ value: [String:Any]? = nil) throws -> Data {try event("response.done",["response":value ?? response()])}
    private func packets() throws -> [Data] {try [event("session.created"),event("session.updated",["session":["enable_search":true]]),event("response.created",["response":["id":"r"]]),text(),done()]}
    func testPublicQueryAllowsPublicTargetsDatesAndVersions() async {
        for text in [query,"오늘 프리미어리그 순위","인천공항 1터미널 흡연실","Swift 6 API 문서","공개 GitHub 음악 생성 AI 프로젝트"] {XCTAssertTrue(PublicSearchQueryPolicy.allowed(text),text)}
    }
    func testPublicQueryRejectsPersonalRecordsInKoreanAndEnglish() async {
        for text in ["내 메일 내용을 검색해줘","우리 회의 기록 요약","나의 연락처 번호 알려줘","search my emails","read our meeting notes","my calendar history"] {XCTAssertFalse(PublicSearchQueryPolicy.allowed(text),text)}
    }
    func testPublicQueryRejectsContactsCredentialsAndPrivateRepositories() async {
        for text in ["a@example.com","010-1234-5678","여권번호 ABC","API 키 공개","github_pat_123","내 비공개 저장소 찾아줘","private 코드","우리 집 주소","https://example.com","access_token xyz"] {XCTAssertFalse(PublicSearchQueryPolicy.allowed(text),text)}
    }
    func testPublicQueryBoundsUnicodeAndRejectsFullwidthPrivacyBypass() async {
        for text in ["",String(repeating:"가",count:301),String(repeating:"😀",count:151),"검색\n해줘","검색\u{85}해줘","ａｃｃｅｓｓ＿ｔｏｋｅｎ 비밀","Ａ＠Ｂ.com"] {XCTAssertFalse(PublicSearchQueryPolicy.allowed(text),text)}
        XCTAssertTrue(PublicSearchQueryPolicy.allowed(String(repeating:"가",count:300)))
    }
    func testPublicSourceURLsRejectPrivateNetworksAndActiveSchemes() async {
        for url in ["http://example.com","javascript:alert(1)","file:///tmp/a","https://localhost","https://a.local","https://a.internal","https://127.0.0.1","https://10.0.0.1","https://172.16.0.1","https://192.168.0.1","https://169.254.1.1","https://100.64.0.1","https://198.18.0.1","https://224.0.0.1","https://[::1]","https://0177.0.0.1","https://127.1","https://0x7f.0.0.1"] {XCTAssertNil(PublicSearchText.publicURL(url),url)}
    }
    func testPublicSourceURLsRejectCredentialsPortsAndEncodedCredentialNames() async {
        for url in ["https://u:p@example.com","https://example.com:8080","https://example.com/?token=x","https://example.com/?%74oken=x","https://example.com/?API_KEY=x","https://example.com/?access_token=x","https://example.com/\n","https://example.com/a%XX","https://example..com","https://.example.com"] {XCTAssertNil(PublicSearchText.publicURL(url),url)}
    }
    func testPublicSourceURLsPreservePublicQueryAndRemoveFragments() async {
        XCTAssertEqual(PublicSearchText.publicURL("https://example.com/report?date=2026-10-07#section"),"https://example.com/report?date=2026-10-07")
        XCTAssertNotNil(PublicSearchText.publicURL("https://8.8.8.8/report"));XCTAssertNotNil(PublicSearchText.publicURL("https://example.com:443/report"))
    }
    func testPublicSourceTextRemovesMarkupBidiAndDoesNotSplitSurrogatePairs() async {
        XCTAssertEqual(PublicSearchText.clean("<b>Title</b> &amp;\u{202E}\n source\u{0}",limit:180),"Title & source")
        XCTAssertEqual(PublicSearchText.clean("가😀나",limit:2),"가");XCTAssertEqual(PublicSearchText.clean("가😀나",limit:3),"가😀")
        XCTAssertEqual(PublicSearchText.clean("abc",limit:0),"")
    }
    func testPublicSourcesDeduplicateAndFilterUnsafeMetadata() async {
        let rows:[[String:Any]]=[source,source,["title":"Bad","url":"https://127.0.0.1"],["url":"https://example.org/report","retrieved_at_ms":true],["url":"https://example.net/report","retrieved_at_ms":123]]
        let sources=PublicResearchEvidence.sources(["sources":rows])
        XCTAssertEqual(sources.count,3);XCTAssertEqual(sources[1].title,"example.org");XCTAssertNil(sources[1].retrievedAtMS);XCTAssertEqual(sources[2].retrievedAtMS,123)
    }
    func testPublicSourcesCapProviderListsAndCombinedResultCount() async {
        let rows=(0..<50).map{["url":"https://example.com/\($0)","title":"\($0)"]}
        XCTAssertEqual(PublicResearchEvidence.sources(["sources":rows]).count,12)
        let invalid=(0..<40).map{_ in ["url":"file:///private"]}
        XCTAssertTrue(PublicResearchEvidence.sources(["sources":invalid+[source]]).isEmpty)
    }
    func testResearchReceiptRequiresCountSourcesAndNonemptyEvidenceTogether() async {
        for reply in [response(count:0),response(count:true),response(count:"1"),response(sources:[]),response(status:"cancelled")] {
            XCTAssertThrowsError(try PublicResearchEvidence.result(response:reply,evidence:"검색했어요",now:now))
        }
        XCTAssertThrowsError(try PublicResearchEvidence.result(response:response(),evidence:"  ",now:now))
    }
    func testResearchReceiptClampsCountAndSeparatesRetrievalFromPublishedDate() async throws {
        let result=try PublicResearchEvidence.result(response:response(count:999),evidence:"자료",now:now)
        let value=try object(result.json());XCTAssertEqual(result.searchCount,100);XCTAssertEqual(result.sources[0].publishedAt,"2026-10-07")
        XCTAssertEqual(value["search_executed"] as? Bool,true);XCTAssertEqual(value["provider"] as? String,"qwen_native_search")
        XCTAssertTrue((value["evidence_scope"] as! String).contains("does not verify truth"));XCTAssertNil(value["page_verified"])
    }
    func testResearchSessionAdvertisesTextAndSearchOnly() async throws {
        var machine=try PublicResearchProtocol(query:query,now:now)
        let update=try object(messages(machine.receive(event("session.created")))[0]),session=update["session"] as! [String:Any]
        XCTAssertEqual(session["modalities"] as? [String],["text"]);XCTAssertEqual(session["enable_search"] as? Bool,true)
        XCTAssertNil(session["tools"]);XCTAssertNil(session["audio"]);XCTAssertTrue(session["turn_detection"] is NSNull);XCTAssertTrue(session["input_audio_transcription"] is NSNull)
        XCTAssertEqual((session["search_options"] as! [String:Any])["enable_source"] as? Bool,true)
    }
    func testResearchWaitsForExplicitServerSearchEnablementBeforeSendingQuery() async throws {
        for enabled in [false,1,"true",NSNull()] as [Any] {
            var machine=try PublicResearchProtocol(query:query);_=try machine.receive(event("session.created"))
            XCTAssertThrowsError(try machine.receive(event("session.updated",["session":["enable_search":enabled]]))) {XCTAssertEqual($0 as? PublicSearchFailure,.notEnabled)}
        }
    }
    func testResearchHandshakeSendsExactlyOnePublicQueryWithoutHistoryOrGPS() async throws {
        var machine=try PublicResearchProtocol(query:query);_=try machine.receive(event("session.created"))
        let sent=messages(try machine.receive(event("session.updated",["session":["enable_search":true]])))
        XCTAssertEqual(sent.count,2);let item=try object(sent[0])["item"] as! [String:Any]
        XCTAssertEqual((item["content"] as! [[String:Any]])[0]["text"] as? String,query)
        XCTAssertEqual(try machine.receive(event("session.created")),[]);XCTAssertEqual(try machine.receive(event("session.updated",["session":["enable_search":true]])),[])
        XCTAssertFalse(sent.joined().contains("latitude"));XCTAssertFalse(sent.joined().contains("input_audio"))
    }
    func testResearchRejectsOutOfOrderHandshakeAndPrematureResponse() async throws {
        var machine=try PublicResearchProtocol(query:query)
        XCTAssertThrowsError(try machine.receive(event("session.updated",["session":["enable_search":true]])))
        XCTAssertThrowsError(try machine.receive(event("response.created",["response":["id":"r"]])))
    }
    func testResearchRejectsAudioAndFunctionCallsIncludingTerminalOutput() async throws {
        for type in ["response.audio.delta","response.audio.done","response.function_call_arguments.delta","response.function_call_arguments.done"] {
            var machine=try started();XCTAssertThrowsError(try machine.receive(event(type)))
        }
        var machine=try started();_=try machine.receive(text());var reply=response();reply["output"]=[["type":"function_call","name":"send_message"]]
        XCTAssertThrowsError(try machine.receive(done(reply)))
        machine=try started();XCTAssertThrowsError(try machine.receive(event("response.output_item.added",["item":["type":"message","content":[["type":"audio"]]]])))
    }
    func testResearchIgnoresWrongResponseIDAndRejectsOverlappingResponse() async throws {
        var machine=try started();XCTAssertEqual(try machine.receive(text("wrong",id:"old")),[]);XCTAssertEqual(try machine.receive(done(response(id:"old"))),[])
        XCTAssertThrowsError(try machine.receive(event("response.created",["response":["id":"other"]])))
    }
    func testResearchJoinsTextItemsInOrderAndFinalReplacesDeltas() async throws {
        var machine=try started()
        _=try machine.receive(event("response.text.delta",["response_id":"r","item_id":"i","delta":"초안"]))
        _=try machine.receive(text("최종 첫 문장",item:"i"));_=try machine.receive(text("두 번째 문장",item:"j"))
        let actions=try machine.receive(done(),now:now);guard case .completed(let result)=actions[0] else {return XCTFail()}
        XCTAssertEqual(result.evidence,"최종 첫 문장\n두 번째 문장");XCTAssertEqual(result.sources.count,1)
    }
    func testResearchDuplicateFinalIsIdempotentButConflictingFinalFails() async throws {
        var machine=try started();_=try machine.receive(text());XCTAssertEqual(try machine.receive(text()),[])
        XCTAssertThrowsError(try machine.receive(text("다른 최종 문장")))
    }
    func testResearchRejectsTextAndPacketSizeOverBudget() async throws {
        var machine=try started();XCTAssertThrowsError(try machine.receive(text(String(repeating:"가",count:8001))))
        XCTAssertThrowsError(try machine.receive(Data(repeating:32,count:262145)))
        machine=try started();_=try machine.receive(text(String(repeating:"가",count:8000)))
        XCTAssertThrowsError(try machine.receive(text("",item:"second")))
    }
    func testResearchCapsItemCountAndRejectsMissingItemIdentity() async throws {
        var machine=try started()
        for i in 0..<64 {_=try machine.receive(text("a",item:"i\(i)"))}
        XCTAssertThrowsError(try machine.receive(text("a",item:"overflow")))
        machine=try started();XCTAssertThrowsError(try machine.receive(event("response.text.done",["response_id":"r","text":"anonymous"])))
    }
    func testResearchCannotTurnProviderKnowledgeIntoVerifiedSearch() async throws {
        var machine=try started();_=try machine.receive(text("검색해서 확인했습니다."))
        XCTAssertThrowsError(try machine.receive(done(response(count:0)))) {XCTAssertEqual($0 as? PublicSearchFailure,.unverified)}
    }
    func testResearchTerminalResultCannotBeReplacedByLateTextOrDuplicateDone() async throws {
        var machine=try started();_=try machine.receive(text());_=try machine.receive(done())
        XCTAssertEqual(try machine.receive(text("늦은 내용")),[]);XCTAssertEqual(try machine.receive(done()),[])
    }
    func testResearchServerErrorDoesNotExposeProviderErrorBody() async throws {
        var machine=try started()
        XCTAssertThrowsError(try machine.receive(event("error",["message":"private token should not be exposed"]))) {XCTAssertEqual($0 as? PublicSearchFailure,.connection)}
    }
    func testResearchExchangeCompletesAndClosesExactlyOnce() async throws {
        let connection=ResearchConnectionFixture(try packets());let time=now
        let result=try await PublicResearchExchange.run(query:query,connection:connection,now:{time})
        XCTAssertEqual(result.sources.count,1);XCTAssertEqual(connection.sent.count,3);XCTAssertEqual(connection.closeCount,1)
    }
    func testResearchExchangeInvalidQueryNeverReadsOrSendsAndCloses() async throws {
        let connection=ResearchConnectionFixture([])
        do {_=try await PublicResearchExchange.run(query:"내 연락처 번호",connection:connection);XCTFail()} catch {XCTAssertEqual(error as? PublicSearchFailure,.invalidQuery)}
        XCTAssertEqual(connection.receiveCount,0);XCTAssertTrue(connection.sent.isEmpty);XCTAssertEqual(connection.closeCount,1)
    }
    func testResearchExchangeSendFailureClosesWithoutRetry() async throws {
        let connection=ResearchConnectionFixture(try packets(),failSend:true)
        do {_=try await PublicResearchExchange.run(query:query,connection:connection);XCTFail()} catch {XCTAssertEqual(error as? PublicSearchFailure,.connection)}
        XCTAssertEqual(connection.receiveCount,1);XCTAssertEqual(connection.closeCount,1)
    }
    func testResearchExchangeEventFloodCannotRemainOpenIndefinitely() async throws {
        let connection=ResearchConnectionFixture(Array(repeating:try event("ignored"),count:513))
        do {_=try await PublicResearchExchange.run(query:query,connection:connection);XCTFail()} catch {XCTAssertEqual(error as? PublicSearchFailure,.limit)}
        XCTAssertEqual(connection.receiveCount,512);XCTAssertEqual(connection.closeCount,1)
    }
    private func waitForReceive(_ connection: ResearchConnectionFixture) async throws {
        for _ in 0..<1000 {if connection.waiting{return};try await Task.sleep(nanoseconds:1_000_000)}
        throw PublicSearchFailure.timeout
    }
    func testResearchExchangeCancellationClosesBlockedReceive() async throws {
        let connection=ResearchConnectionFixture([]);let query=query
        let task=Task{try await PublicResearchExchange.run(query:query,connection:connection)}
        try await waitForReceive(connection);task.cancel()
        do {_=try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("wrong error")}
        XCTAssertGreaterThanOrEqual(connection.closeCount,1)
    }
    func testResearchExchangeLateNoncooperativeCompletionCannotBecomeSuccess() async throws {
        let values=try packets(),connection=ResearchConnectionFixture(Array(values.dropLast()),cooperative:false),query=query
        let task=Task{try await PublicResearchExchange.run(query:query,connection:connection)}
        try await waitForReceive(connection);task.cancel();connection.completeLate(values.last!)
        do {_=try await task.value;XCTFail()} catch is CancellationError {} catch {XCTFail("wrong error")}
        XCTAssertGreaterThanOrEqual(connection.closeCount,1)
    }
}
