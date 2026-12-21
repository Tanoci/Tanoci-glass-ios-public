import Foundation
import XCTest
@testable import TanosiCore

final class MainSearchFollowupRunTests:XCTestCase {
    private static let good="{\"ok\":true,\"evidence\":\"대한민국 수도 서울\",\"sources\":[{\"title\":\"수도\",\"url\":\"https://example.org/current\"}],\"search_count\":1,\"search_executed\":true}"
    private static let old="{\"ok\":true,\"evidence\":\"대한민국 수도에 대한 예전 출처의 설명\",\"sources\":[{\"title\":\"이전 출처\",\"url\":\"https://example.org/old\"}],\"page_read_count\":1,\"search_count\":0,\"search_executed\":false}"
    private actor Probe {var started=false,stopped=false;func read() async throws->String {started=true;do{try await Task.sleep(nanoseconds:10_000_000_000)}catch{stopped=true;throw error};return MainSearchFollowupRunTests.old}}
    func testCompletedHistoricalReadKeepsCurrentSearchReceipt() async throws {
        let raw=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:123,current:{_ in Self.good},previous:{_ in Self.old}),r=SearchJSON.parse(raw)!
        XCTAssertEqual(r["search_count"] as? Int,1);XCTAssertEqual(r["evidence"] as? String,"대한민국 수도 서울");XCTAssertEqual(r["source_context_used"] as? Bool,true);XCTAssertEqual(r["historical_context_only"] as? Bool,false)
    }
    func testHealthyCurrentWaitsOnlyGraceThenDrainsPrevious() async throws {
        let p=Probe(),start=Date(),raw=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:1,current:{_ in Self.good},previous:{_ in try await p.read()})
        let r=SearchJSON.parse(raw)!,stopped=await p.stopped;XCTAssertTrue(stopped);XCTAssertEqual(r["historical_reference_wait_limited"] as? Bool,true);XCTAssertNil(r["historical_evidence"])
        XCTAssertLessThan(Date().timeIntervalSince(start),2);XCTAssertEqual(r["search_count"] as? Int,1)
    }
    func testFailedCurrentKeepsFailureAlongsideHistoricalContext() async throws {
        let raw=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:2,current:{_ in "{\"ok\":false,\"error\":\"search_failed\",\"search_count\":null}"},previous:{_ in Self.old}),r=SearchJSON.parse(raw)!
        XCTAssertEqual(r["ok"] as? Bool,false);XCTAssertEqual(r["error"] as? String,"search_failed");XCTAssertTrue(r["search_count"] is NSNull);XCTAssertEqual(r["historical_context_only"] as? Bool,true)
    }
    func testCurrentThrownFailureDrainsPreviousBeforeThrowing() async throws {
        let p=Probe()
        do{_=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:1,current:{_ in
            while !(await p.started){try await Task.sleep(nanoseconds:1_000_000)};throw PublicSearchFailure.connection
        },previous:{_ in try await p.read()});XCTFail("throw missing")}catch{XCTAssertEqual(error as? PublicSearchFailure,.connection)}
        let stopped=await p.stopped;XCTAssertTrue(stopped)
    }
    func testExternalCancellationDrainsReread() async throws {
        let p=Probe(),task=Task{try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:1,current:{_ in try await Task.sleep(nanoseconds:10_000_000_000);return Self.good},previous:{_ in try await p.read()})}
        for _ in 0..<1000 {let started=await p.started;if started{break};try await Task.sleep(nanoseconds:1_000_000)};task.cancel()
        do{_=try await task.value;XCTFail("cancelled result")}catch is CancellationError{}catch{XCTFail("wrong error")};let stopped=await p.stopped;XCTAssertTrue(stopped)
    }
    func testExpiredContextDoesNotReadOldPages() async throws {
        let raw=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:600_001,current:{_ in Self.good},previous:{_ in XCTFail("expired read");return Self.old});XCTAssertEqual(raw,Self.good)
    }
    func testHistoricalFailureDoesNotInvalidateHealthyCurrent() async throws {
        let raw=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:1,current:{_ in Self.good},previous:{_ in throw PublicSearchFailure.connection}),r=SearchJSON.parse(raw)!
        XCTAssertEqual(r["ok"] as? Bool,true);XCTAssertNil(r["source_context_used"]);XCTAssertEqual(r["search_count"] as? Int,1)
    }
    func testFailedCurrentStillBoundsSlowHistoricalRead() async throws {
        let p=Probe(),start=Date(),raw=try await MainSearchFollowupMerge.search(query:"대한민국 수도",contextAgeMS:1,current:{_ in "{\"ok\":false,\"error\":\"search_failed\"}"},previous:{_ in try await p.read()}),stopped=await p.stopped
        XCTAssertTrue(stopped);XCTAssertLessThan(Date().timeIntervalSince(start),4.5);XCTAssertEqual(SearchJSON.parse(raw)?["ok"] as? Bool,false)
    }
}
