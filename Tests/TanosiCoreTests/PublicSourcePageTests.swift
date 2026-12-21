import Foundation
import XCTest
@testable import TanosiCore

final class PublicSourcePageTests:XCTestCase {
    private func response(_ body:String="text",headers:String="Content-Type: text/plain\r\n",status:String="200 OK")->Data {Data(("HTTP/1.1 "+status+"\r\n"+headers+"\r\n"+body).utf8)}
    private func raw(_ urls:[String]=["https://example.org/a"],evidence:String="짧은 검색 발췌")->String {SearchJSON.encode(["ok":true,"provider":"kakao","evidence":evidence,"sources":urls.map {["title":"공개 자료","url":$0]},"search_executed":true,"search_count":1])!}
    private actor Probe {
        var calls:[String]=[],stopped=0
        func fetch(_ r:PublicSourcePageRequest)->String {calls.append(r.url.absoluteString);return "<main>대한민국 수도 서울 "+String(repeating:"공개 자료 내용입니다. ",count:30)+"</main>"}
        func slow(_ r:PublicSourcePageRequest) async throws->String? {calls.append(r.url.absoluteString);do{try await Task.sleep(nanoseconds:10_000_000_000)}catch{stopped+=1;throw error};return "late"}
    }
    func testRequestPreservesEncodedTargetAndOriginalHost() throws {
        let request=try PublicSourcePageRequest("https://example.org/a%20b?q=public#fragment"),text=String(decoding:request.httpRequest,as:UTF8.self)
        XCTAssertTrue(text.hasPrefix("GET /a%20b?q=public HTTP/1.1\r\n"));XCTAssertTrue(text.contains("Host: example.org\r\n"));XCTAssertFalse(text.contains("fragment"))
    }
    func testRequestRejectsLocalCredentialsPortsAndExcerptOnlyPublishers() {
        for url in ["http://example.org/a","https://localhost/a","https://127.0.0.1/a","https://example.org:80/a","https://example.org/a?token=x","https://user:pass@example.org/a","https://mk.co.kr/news/stock/1","https://news.yna.co.kr/a","https://example.org/a\r\nInjected: x"] {XCTAssertThrowsError(try PublicSourcePageRequest(url),url)}
    }
    func testRequestCarriesNoCookiesAuthenticationOrCompressionRequest() throws {
        let text=String(decoding:try PublicSourcePageRequest("https://example.org").httpRequest,as:UTF8.self)
        XCTAssertTrue(text.contains("Accept-Encoding: identity\r\n"));XCTAssertTrue(text.contains("Connection: close\r\n"))
        XCTAssertFalse(text.contains("Authorization"));XCTAssertFalse(text.contains("Cookie"));XCTAssertFalse(text.contains("gzip"))
    }
    func testPublicIPv4IsPinnedAsNumericEndpoint() throws {
        XCTAssertEqual(try PublicSourceAddress([8,8,8,8]).literal,"8.8.8.8")
        XCTAssertEqual(try PublicSourceAddress([1,1,1,1]).bytes,[1,1,1,1])
    }
    func testPrivateSpecialAndMalformedIPv4AreRejected() {
        for bytes:[UInt8] in [[0,1,1,1],[10,0,0,1],[127,0,0,1],[100,64,1,1],[169,254,1,1],[172,16,0,1],[192,168,1,1],[192,0,0,1],[198,18,0,1],[224,0,0,1],[255,255,255,255],[1,2,3]] {XCTAssertThrowsError(try PublicSourceAddress(bytes))}
    }
    func testPublicIPv6PinnedAndPrivateTransitionRangesRejected() throws {
        let publicBytes:[UInt8]=[0x26,0x06,0x47,0x00,0x47,0x00,0,0,0,0,0,0,0,0,0x11,0x11]
        XCTAssertEqual(try PublicSourceAddress(publicBytes).literal,"2606:4700:4700:0:0:0:0:1111")
        for prefix:[UInt8] in [[0,0],[0xfc,0],[0xfe,0x80],[0xff,0],[0x20,2],[0x20,1,0,0],[0x20,1,0x0d,0xb8]] {XCTAssertThrowsError(try PublicSourceAddress(prefix+Array(repeating:0,count:16-prefix.count)))}
    }
    func testFixedLengthResponseWaitsForAllBytes() throws {
        let full=response("hello",headers:"Content-Type: text/plain\r\nContent-Length: 5\r\n")
        for size in 0..<full.count {XCTAssertNil(try PublicSourceHTTPResponse.text(Data(full.prefix(size)),ended:false))}
        XCTAssertEqual(try PublicSourceHTTPResponse.text(full,ended:false),"hello")
    }
    func testConnectionDelimitedResponseRequiresEOF() throws {
        let data=response("안녕하세요")
        XCTAssertNil(try PublicSourceHTTPResponse.text(data,ended:false));XCTAssertEqual(try PublicSourceHTTPResponse.text(data,ended:true),"안녕하세요")
    }
    func testChunkedResponseSupportsIncrementalFramesExtensionsAndSafeTrailer() throws {
        let data=response("2;test=x\r\nhe\r\n3\r\nllo\r\n0\r\nX-Trace: public\r\n\r\n",headers:"Content-Type: text/html; charset=utf-8\r\nTransfer-Encoding: chunked\r\n")
        for size in 0..<data.count {XCTAssertNil(try PublicSourceHTTPResponse.text(Data(data.prefix(size)),ended:false))}
        XCTAssertEqual(try PublicSourceHTTPResponse.text(data,ended:false),"hello")
    }
    func testRedirectAndUnsuccessfulStatusesCannotProducePageText() {
        for status in ["301 Redirect","302 Redirect","401 Denied","500 Error","101 Switching Protocols"] {XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(status:status),ended:true))}
    }
    func testUnexpectedMimeEncodingAndCharsetAreRejected() {
        for header in ["Content-Type: image/png\r\n","Content-Type: application/json\r\n","Content-Type: text/html\r\nContent-Encoding: gzip\r\n","Content-Type: text/plain; charset=unknown-charset\r\n",""] {XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(headers:header),ended:true))}
    }
    func testKoreanLegacyCharsetRequiresAvailableSystemDecoder() throws {
        var data=response("",headers:"Content-Type: text/plain; charset=EUC-KR\r\nContent-Length: 4\r\n")
        data.append(contentsOf:[0xc7,0xd1,0xb1,0xdb])
        #if canImport(CoreFoundation)
        XCTAssertEqual(try PublicSourceHTTPResponse.text(data,ended:true),"한글")
        #else
        // Windows has no CoreFoundation IANA decoder. Never treat undecodable
        // Korean bytes as UTF8 evidence; the Apple success branch needs Xcode.
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(data,ended:true))
        #endif
    }
    func testWesternDeclaredCharsetAndInvalidASCIIAreNotMisdecoded() throws {
        var data=response("",headers:"Content-Type: text/plain; charset=iso-8859-1\r\nContent-Length: 4\r\n")
        data.append(contentsOf:[0x63,0x61,0x66,0xe9]);XCTAssertEqual(try PublicSourceHTTPResponse.text(data,ended:true),"café")
        var ascii=response("",headers:"Content-Type: text/plain; charset=us-ascii\r\n");ascii.append(0xff)
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(ascii,ended:true))
    }
    func testAmbiguousLengthAndTransferFramingAreRejected() {
        for header in ["Content-Length: 4\r\nContent-Length: 4\r\n","Content-Length: 4\r\nTransfer-Encoding: chunked\r\n","Content-Length: -1\r\n","Content-Length: 4, 4\r\n","Transfer-Encoding: gzip, chunked\r\n"] {XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(headers:"Content-Type: text/plain\r\n"+header),ended:true))}
    }
    func testTruncatedOrExtraBodyAndMalformedChunksFail() {
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response("hi",headers:"Content-Type: text/plain\r\nContent-Length: 3\r\n"),ended:true))
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response("hello",headers:"Content-Type: text/plain\r\nContent-Length: 3\r\n"),ended:true))
        for body in ["\r\n","Z\r\nhi\r\n0\r\n\r\n","2\r\nhiXX0\r\n\r\n","2\r\nhi\r\n0\r\nContent-Length: 2\r\n\r\n","0\r\n\r\nextra"] {XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(body,headers:"Content-Type: text/plain\r\nTransfer-Encoding: chunked\r\n"),ended:true))}
    }
    func testResponseLimitsCoverDeclaredStreamingHeaderAndWireBytes() {
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(headers:"Content-Type: text/plain\r\nContent-Length: 131073\r\n"),ended:false))
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(String(repeating:"x",count:131073)),ended:false))
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(Data(repeating:65,count:16385),ended:false))
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(Data(repeating:65,count:163841),ended:false))
    }
    func testInvalidUTF8AndFoldedCriticalHeadersFail() {
        var invalid=response("");invalid.append(0xff);XCTAssertThrowsError(try PublicSourceHTTPResponse.text(invalid,ended:true))
        XCTAssertThrowsError(try PublicSourceHTTPResponse.text(response(headers:"Content-Type: text/plain\r\n Content-Length: 4\r\n"),ended:true))
    }
    func testExcerptRemovesScriptsNavigationCommentsAndPreservesRelevantText() {
        let html="<script>BAD_SCRIPT</script><nav>BAD_NAV</nav><!--BAD_COMMENT--><main>대한민국 수도 서울 "+String(repeating:"유용한 공개 내용 ",count:30)+"</main>"
        let text=MainSearchPageReader.excerpt(html,query:"대한민국 수도")
        XCTAssertTrue(text.contains("대한민국 수도 서울"));XCTAssertFalse(text.contains("BAD_"));XCTAssertLessThanOrEqual(text.utf16.count,2600)
    }
    func testUnrelatedPageCannotBecomeQueryEvidence() {
        XCTAssertEqual(MainSearchPageReader.excerpt(String(repeating:"다른 나라 자료 ",count:100),query:"대한민국 수도"),"")
    }
    func testDecodedKoreanTextIsBoundedInCharactersNotReencodedUTF8Bytes() async throws {
        // A bounded EUC-KR wire body expands when represented as UTF8 in Swift.
        let body="대한민국 수도 서울 "+String(repeating:"한",count:50_000)
        XCTAssertGreaterThan(body.utf8.count,PublicSourcePageRequest.maximumBodyBytes)
        let reader=MainSearchPageReader(fetch:{_ in body})
        let result=SearchJSON.parse(try await reader.enrich(query:"대한민국 수도",raw:raw(),forceRead:true))!
        XCTAssertEqual(result["page_read_count"] as? Int,1)
    }
    func testReaderFetchesAtMostTwoReturnedAllowedSourcesInOriginalOrder() async throws {
        let probe=Probe(),reader=MainSearchPageReader(fetch:{await probe.fetch($0)})
        let r=SearchJSON.parse(try await reader.enrich(query:"대한민국 수도",raw:raw(["https://mk.co.kr/news/1","https://example.org/a","https://example.org/b","https://example.org/c"]),forceRead:true))!,calls=await probe.calls
        XCTAssertEqual(Set(calls),["https://example.org/a","https://example.org/b"]);XCTAssertEqual(r["page_read_count"] as? Int,2);XCTAssertEqual(r["page_attempt_count"] as? Int,2)
        let text=r["evidence"] as! String;XCTAssertLessThan(text.range(of:"https://example.org/a")!.lowerBound,text.range(of:"https://example.org/b")!.lowerBound)
        XCTAssertEqual(r["search_count"] as? Int,1)
    }
    func testFetchFailureIsAnAttemptNotASuccessfulRead() async throws {
        let reader=MainSearchPageReader(fetch:{_ in throw PublicSearchFailure.connection}),r=SearchJSON.parse(try await reader.enrich(query:"대한민국 수도",raw:raw(),forceRead:true))!
        XCTAssertEqual(r["page_attempt_count"] as? Int,1);XCTAssertEqual(r["page_read_count"] as? Int,0);XCTAssertEqual(r["evidence"] as? String,"짧은 검색 발췌")
    }
    func testHealthyReceiptDoesNotReadWithoutExplicitFollowup() async throws {
        let reader=MainSearchPageReader(fetch:{_ in XCTFail("unneeded page read");return nil}),original=raw(evidence:"대한민국 수도 서울")
        let result=try await reader.enrich(query:"대한민국 수도",raw:original)
        XCTAssertEqual(result,original)
    }
    func testPrivateInputNeverReadsReturnedPages() async throws {
        let reader=MainSearchPageReader(fetch:{_ in XCTFail("private page read");return nil}),original=raw()
        let result=try await reader.enrich(query:"내 메일 내용 검색",raw:original,forceRead:true)
        XCTAssertEqual(result,original)
    }
    func testCancellationRetiresBothPhysicalFetchFixtures() async throws {
        let probe=Probe(),reader=MainSearchPageReader(fetch:{try await probe.slow($0)}),original=raw(["https://example.org/a","https://example.org/b"])
        let task=Task{try await reader.enrich(query:"대한민국 수도",raw:original,forceRead:true)}
        for _ in 0..<1000 {let count=await probe.calls.count;if count==2 {break};try await Task.sleep(nanoseconds:1_000_000)}
        task.cancel();do{_=try await task.value;XCTFail("late read")}catch is CancellationError{}catch{XCTFail("wrong cancellation")}
        let stopped=await probe.stopped;XCTAssertEqual(stopped,2)
    }
}
