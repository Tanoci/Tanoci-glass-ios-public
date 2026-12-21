import Foundation
import XCTest
import TanosiCore
@testable import SourcePageHTTPHarness

private final class Fixture:@unchecked Sendable {
    struct State {var dns=0,connections=0,sends=0,reads=0,dnsStops=0,socketStops=0;var ip="",host="",request=Data()}
    let lock=NSLock()
    private var state=State()
    var addresses:[[UInt8]]=[[8,8,8,8]],dnsFails=false,connectFails=false,sendFails=false,holdDNS=false,holdTLS=false,holdRead=false,repeatDNS=false
    var frames:[Data]=[Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello".utf8)]
    private var dnsCallback:(@Sendable(Result<[[UInt8]],Error>)->Void)?,readCallback:(@Sendable(Data?,Bool,Error?)->Void)?
    func inspect()->State {lock.withLock{state}}
    func change(_ operation:(inout State)->Void){lock.withLock{operation(&state)}}
    func lateDNS(){let callback=lock.withLock{dnsCallback};callback?(.success([[8,8,8,8]]))}
    func lateRead(){let callback=lock.withLock{readCallback};callback?(Data("late".utf8),true,nil)}
    var transport:PhonePublicSourcePageTransport {.init(resolve:{[self] host,_,callback in
        lock.withLock{state.dns+=1;state.host=host;dnsCallback=callback}
        if !holdDNS {callback(dnsFails ? .failure(PublicSearchFailure.connection):.success(addresses));if repeatDNS{callback(.success(addresses))}}
        return Token{[self] in change{$0.dnsStops+=1}}
    },connect:{[self] ip,host,_ in
        change{$0.connections+=1;$0.ip=ip.literal;$0.host=host}
        return Socket(self)
    })}
    final class Token:SourcePageCancellation,@unchecked Sendable {
        let stop:@Sendable()->Void
        init(_ stop:@escaping @Sendable()->Void){self.stop=stop}
        func cancel(){stop()}
    }
    final class Socket:SourcePageConnection,@unchecked Sendable {
        let owner:Fixture
        init(_ owner:Fixture){self.owner=owner}
        func start(_ completion:@escaping @Sendable(Result<Void,Error>)->Void){if !owner.holdTLS{completion(owner.connectFails ? .failure(PublicSearchFailure.connection):.success(()))}}
        func send(_ bytes:Data,completion:@escaping @Sendable(Result<Void,Error>)->Void){owner.change{$0.sends+=1;$0.request=bytes};completion(owner.sendFails ? .failure(PublicSearchFailure.connection):.success(()))}
        func receive(maximum:Int,completion:@escaping @Sendable(Data?,Bool,Error?)->Void){
            let index=owner.lock.withLock{owner.state.reads+=1;owner.readCallback=completion;return owner.state.reads-1}
            if !owner.holdRead {if index<owner.frames.count {completion(owner.frames[index],index==owner.frames.count-1,nil)}else{completion(nil,true,nil)}}
        }
        func cancel(){owner.change{$0.socketStops+=1}}
    }
}
final class SourcePageHTTPTests:XCTestCase {
    private let request=try! PublicSourcePageRequest("https://example.org/a%20b?q=public")
    private func wait(_ condition:()->Bool) async throws {for _ in 0..<2000 {if condition(){return};try await Task.sleep(nanoseconds:1_000_000)};XCTFail("operation not started")}
    private func fails(_ fixture:Fixture) async {do{_=try await fixture.transport.read(request);XCTFail("unexpected page")}catch{}}
    func testPinsAdmittedNumericAddressAndPreservesTLSHostnameAndRequest() async throws {
        let f=Fixture(),text=try await f.transport.read(request),s=f.inspect()
        XCTAssertEqual(text,"hello");XCTAssertEqual(s.ip,"8.8.8.8");XCTAssertEqual(s.host,"example.org");XCTAssertEqual(s.request,request.httpRequest);XCTAssertEqual(s.dnsStops,1);XCTAssertEqual(s.socketStops,1)
    }
    func testIPv6UsesAdmittedNumericEndpoint() async throws {
        let f=Fixture();f.addresses=[[0x26,6,0x47,0,0x47,0,0,0,0,0,0,0,0,0,0x11,0x11]]
        _=try await f.transport.read(request);XCTAssertEqual(f.inspect().ip,"2606:4700:4700:0:0:0:0:1111")
    }
    func testAnyPrivateAddressInDNSBatchPreventsConnection() async {
        let f=Fixture();f.addresses=[[8,8,8,8],[127,0,0,1]];await fails(f);XCTAssertEqual(f.inspect().connections,0);XCTAssertEqual(f.inspect().dnsStops,1)
    }
    func testEmptyAndExcessiveDNSResultsCannotConnect() async {
        for addresses:[[UInt8]] in [[],Array(repeating:[8,8,8,8],count:65)] {let f=Fixture();f.addresses=addresses;await fails(f);XCTAssertEqual(f.inspect().connections,0)}
    }
    func testDNSFailureDoesNotRetryOrConnect() async {let f=Fixture();f.dnsFails=true;await fails(f);XCTAssertEqual(f.inspect().dns,1);XCTAssertEqual(f.inspect().connections,0)}
    func testIncrementalBodyWaitsAndPreservesUTF8AcrossReads() async throws {
        let f=Fixture(),data=Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 6\r\n\r\n한국".utf8)
        f.frames=[Data(data.dropLast(2)),Data(data.suffix(2))];let text=try await f.transport.read(request)
        XCTAssertEqual(text,"한국");XCTAssertEqual(f.inspect().reads,2)
    }
    func testRedirectHasNoSecondDNSOrConnection() async {
        let f=Fixture();f.frames=[Data("HTTP/1.1 302 Redirect\r\nLocation: https://127.0.0.1\r\n\r\n".utf8)];await fails(f)
        XCTAssertEqual(f.inspect().dns,1);XCTAssertEqual(f.inspect().connections,1);XCTAssertEqual(f.inspect().socketStops,1)
    }
    func testCompressedPayloadCannotBecomeText() async {let f=Fixture();f.frames=[Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\n\r\nx".utf8)];await fails(f)}
    func testUnboundedWirePayloadClosesConnection() async {let f=Fixture();f.frames=[Data(repeating:65,count:163841)];await fails(f);XCTAssertEqual(f.inspect().socketStops,1)}
    func testTLSFailureNeverSendsHTTPRequest() async {let f=Fixture();f.connectFails=true;await fails(f);XCTAssertEqual(f.inspect().sends,0);XCTAssertEqual(f.inspect().socketStops,1)}
    func testSendFailureNeverReadsBody() async {let f=Fixture();f.sendFails=true;await fails(f);XCTAssertEqual(f.inspect().reads,0);XCTAssertEqual(f.inspect().socketStops,1)}
    func testCancellationDuringDNSRetiresResolverAndRejectsLateResult() async throws {
        let f=Fixture();f.holdDNS=true;let task=Task{try await f.transport.read(request)};try await wait{f.inspect().dns==1};task.cancel()
        do{_=try await task.value;XCTFail("cancelled page")}catch is CancellationError{}catch{XCTFail("wrong error")}
        f.lateDNS();try await Task.sleep(nanoseconds:20_000_000);XCTAssertEqual(f.inspect().dnsStops,1);XCTAssertEqual(f.inspect().connections,0)
    }
    func testCancellationDuringTLSRetiresConnectionWithoutSending() async throws {
        let f=Fixture();f.holdTLS=true;let task=Task{try await f.transport.read(request)};try await wait{f.inspect().connections==1};task.cancel()
        do{_=try await task.value;XCTFail("cancelled page")}catch is CancellationError{}catch{XCTFail("wrong error")}
        XCTAssertEqual(f.inspect().socketStops,1);XCTAssertEqual(f.inspect().sends,0)
    }
    func testCancellationDuringReadDiscardsLateBytes() async throws {
        let f=Fixture();f.holdRead=true;let task=Task{try await f.transport.read(request)};try await wait{f.inspect().reads==1};task.cancel()
        do{_=try await task.value;XCTFail("cancelled page")}catch is CancellationError{}catch{XCTFail("wrong error")}
        f.lateRead();try await Task.sleep(nanoseconds:20_000_000);XCTAssertEqual(f.inspect().socketStops,1);XCTAssertEqual(f.inspect().reads,1)
    }
    func testTotalDeadlineIncludesDNSAndPhysicallyCancelsIt() async {
        let f=Fixture();f.holdDNS=true;let start=Date();await fails(f)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start),2.4);XCTAssertLessThan(Date().timeIntervalSince(start),4);XCTAssertEqual(f.inspect().dnsStops,1)
    }
    func testTotalDeadlineIncludesStalledBodyAndClosesSocket() async {
        let f=Fixture();f.holdRead=true;let start=Date();await fails(f)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start),2.4);XCTAssertLessThan(Date().timeIntervalSince(start),4);XCTAssertEqual(f.inspect().socketStops,1)
    }
    func testDuplicateDNSCompletionCannotConnectTwice() async throws {let f=Fixture();f.repeatDNS=true;_=try await f.transport.read(request);XCTAssertEqual(f.inspect().connections,1);XCTAssertEqual(f.inspect().sends,1)}
    func testCancelledOperationCannotAlterNextRequest() async throws {
        let old=Fixture();old.holdDNS=true;let task=Task{try await old.transport.read(request)};try await wait{old.inspect().dns==1};task.cancel();_=try? await task.value
        let fresh=Fixture(),text=try await fresh.transport.read(request);old.lateDNS();try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(text,"hello");XCTAssertEqual(fresh.inspect().socketStops,1);XCTAssertEqual(old.inspect().connections,0)
    }
    func testAlreadyCancelledTaskDoesNotResolve() async throws {
        let f=Fixture(),gate=Gate();let task=Task{await gate.wait();return try await f.transport.read(request)};task.cancel();await gate.open()
        do{_=try await task.value;XCTFail("cancelled page")}catch is CancellationError{}catch{XCTFail("wrong error")};XCTAssertEqual(f.inspect().dns,0)
    }
    private actor Gate {var opened=false,callback:CheckedContinuation<Void,Never>?;func wait() async {if opened{return};await withCheckedContinuation{callback=$0}};func open(){opened=true;callback?.resume();callback=nil}}
}
