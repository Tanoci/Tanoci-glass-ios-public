import XCTest
@testable import TanosiCore

private actor GithubTransportFixture: GithubPublicTransport {
    var requests: [GithubPublicRequest] = [], stopped = false
    let replies: [GithubPublicResponse], delay: UInt64
    init(_ replies: [GithubPublicResponse] = [], delay: UInt64 = 0) { self.replies = replies; self.delay = delay }
    func get(_ request: GithubPublicRequest) async throws -> GithubPublicResponse {
        let index = requests.count; requests.append(request)
        do { if delay > 0 { try await Task.sleep(nanoseconds: delay) } } catch { stopped = true; throw error }
        guard index < replies.count else { throw NSError(domain: "PRIVATE_NETWORK_FAILURE", code: 1) }; return replies[index]
    }
}
private enum GithubFixture {
    static let now: Int64 = 1_791_244_800_000
    static func repo(_ name: String = "example/music-ai", _ description: String = "A neural model for music generation", changes: [String: Any] = [:]) -> [String: Any] {
        let parts = name.split(separator: "/")
        return ["full_name": name, "name": String(parts[1]), "owner": ["login": String(parts[0])], "html_url": "https://github.com/" + name,
                "private": false, "archived": false, "description": description, "topics": ["music-generation", "deep-learning"], "updated_at": "2026-10-06T00:00:00Z"].merging(changes, uniquingKeysWith: { _, new in new })
    }
    static func response(_ object: [String: Any], status: Int = 200) -> GithubPublicResponse { .init(status: status, body: try! JSONSerialization.data(withJSONObject: object)) }
    static func results(_ items: [[String: Any]], incomplete: Any = false) -> GithubPublicResponse { response(["items": items, "incomplete_results": incomplete]) }
    static func readme(_ name: String = "example/music-ai", text: String = "# Music AI\nA neural model for music generation.", changes: [String: Any] = [:]) -> GithubPublicResponse {
        let data = Data(text.utf8)
        return response(["type": "file", "encoding": "base64", "size": data.count, "name": "README.md", "path": "README.md", "sha": String(repeating: "a", count: 40),
            "url": "https://api.github.com/repos/\(name)/contents/README.md", "html_url": "https://github.com/\(name)/blob/main/README.md",
            "download_url": "https://untrusted.invalid/never-fetch", "content": data.base64EncodedString()].merging(changes, uniquingKeysWith: { _, new in new }))
    }
}
final class MainPublicGithubSearchTests: XCTestCase {
    private func run(_ transport: GithubTransportFixture, query: String = "GitHub music generation AI", timeoutMS: Int = 6_000) async throws -> [String: Any] {
        let client = try MainPublicGithubSearch(transport: transport, now: { GithubFixture.now }, timeoutMS: timeoutMS)
        let raw = try await client.search(query); return try XCTUnwrap(SearchJSON.parse(raw))
    }
    func testGithubKoreanMusicUsesControlledQueryAndDirectReadme() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo()]), GithubFixture.readme()])
        let result = try await run(fixture, query: "깃허브에서 음악 만드는 AI 찾아줘"), requests = await fixture.requests
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].searchTerms, "music generation in:name,description is:public archived:false"); XCTAssertEqual(requests[1].path, "/repos/example/music-ai/readme")
        XCTAssertEqual(result["request_count"] as? Int, 2); XCTAssertEqual(result["search_count"] as? Int, 1); XCTAssertEqual(result["page_read_count"] as? Int, 1)
        XCTAssertEqual(result["semantic_verification"] as? Bool, false); XCTAssertNil((result["sources"] as? [[String: Any]])?.first?["license"])
        XCTAssertTrue((result["evidence"] as? String ?? "").contains("직접 확인한 README")); XCTAssertFalse(String(describing: requests).contains("music generation"))
    }
    func testGithubSensitiveOrOperatorQueriesNeverCallTransport() async throws {
        for query in ["깃허브 비공개 저장소 코드", "내 github private repo", "GitHub https://github.com/user/repo", "GitHub ghp_secret", "깃허브 @someone", "깃허브 토큰 찾아줘", "깃허브 music is:private", "깃허브 clone 해줘", "GitHub 접근 가능해?", "깃허브에서 찾아줘", "오늘 날씨 알려줘"] {
            let fixture = GithubTransportFixture(), result = try await run(fixture, query: query)
            XCTAssertEqual(result["ok"] as? Bool, false, query); XCTAssertEqual(result["search_executed"] as? Bool, false)
            let requests = await fixture.requests; XCTAssertTrue(requests.isEmpty, query)
        }
    }
    func testGithubExactRepositoryCannotBeSubstituted() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo("evil/hermes-agent"), GithubFixture.repo("NousResearch/hermes-agent", "Personal agent")]), GithubFixture.readme("NousResearch/hermes-agent", text: "# Hermes Agent documentation")])
        let result = try await run(fixture, query: "GitHub NousResearch/hermes-agent README 알려줘"), requests = await fixture.requests
        XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(requests[0].searchTerms, "repo:nousresearch/hermes-agent is:public archived:false")
        XCTAssertEqual(requests[1].path, "/repos/NousResearch/hermes-agent/readme"); XCTAssertFalse((result["evidence"] as? String ?? "").contains("evil/"))
    }
    func testGithubPrivateArchivedOrIdentityMismatchCandidatesAreNeverRead() async throws {
        let items = [["private": true], ["archived": true], ["html_url": "https://github.com/other/music-ai"], ["owner": ["login": "other"]], ["private": "false"]].map { GithubFixture.repo(changes: $0) }
        let fixture = GithubTransportFixture([GithubFixture.results(items)]), result = try await run(fixture)
        XCTAssertEqual(result["error"] as? String, "github_no_relevant_public_results"); let requests = await fixture.requests; XCTAssertEqual(requests.count, 1)
    }
    func testGithubReadmeEstablishesSubjectButIncidentalTermsDoNot() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo("example/one", "Utilities", changes: ["topics": []]), GithubFixture.repo("example/two", "Utilities", changes: ["topics": []])]),
            GithubFixture.readme("example/one", text: "# MusicGen A neural audio generation model"), GithubFixture.readme("example/two", text: "Node HTTPS agent. Incidental music AI words; no generation capability.")])
        let result = try await run(fixture); XCTAssertEqual(result["source_count"] as? Int, 1)
        let unrelated = GithubTransportFixture([GithubFixture.results([GithubFixture.repo("example/http-agent", "HTTPS agent with hermes words")]), GithubFixture.readme("example/http-agent", text: "Hermes mentioned in examples")])
        let rejected = try await run(unrelated, query: "깃허브 헤르메스 에이전트 README"); XCTAssertEqual(rejected["ok"] as? Bool, false)
    }
    func testGithubLimitsCandidatesToTwoReadmesAndThreeRequests() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results((1...5).map { GithubFixture.repo("example/music-ai-\($0)") }), GithubFixture.readme("example/music-ai-1"), GithubFixture.readme("example/music-ai-2")])
        let result = try await run(fixture); XCTAssertEqual(result["request_count"] as? Int, 3); XCTAssertEqual(result["readme_checked_count"] as? Int, 2); XCTAssertEqual(result["source_count"] as? Int, 2)
    }
    func testGithubDuplicatesAreCaseInsensitivelyDeduplicatedBeforeReadme() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo(), GithubFixture.repo("Example/Music-AI")]), GithubFixture.readme()])
        let result = try await run(fixture); XCTAssertEqual(result["source_count"] as? Int, 1); XCTAssertEqual(result["request_count"] as? Int, 2)
    }
    func testGithubInvalidReadmeIdentitySizeAndPathsStayMetadataOnly() async throws {
        let invalid = [GithubPublicResponse(status: 404), .init(status: 302), GithubFixture.readme("other/repository"), GithubFixture.readme(changes: ["size": 1]),
            GithubFixture.readme(changes: ["html_url": "https://github.com/example/music-ai/blob/main/../README.md"]), GithubFixture.readme(changes: ["path": "../README.md"]),
            GithubFixture.readme(changes: ["url": "https://api.github.com/repos/example/music-ai/contents/README.md?ref=secret"]), GithubFixture.readme(changes: ["sha": "wrong"]),
            GithubFixture.readme(changes: ["html_url": "https://github.com:443/example/music-ai/blob/main/README.md"]), GithubFixture.readme(changes: ["path": "README%2emd"])]
        for response in invalid {
            let result = try await run(GithubTransportFixture([GithubFixture.results([GithubFixture.repo()]), response]))
            XCTAssertEqual(result["ok"] as? Bool, true); XCTAssertEqual(result["readme_checked_count"] as? Int, 0)
            XCTAssertTrue((result["evidence"] as? String ?? "").contains("메타데이터만 확인")); XCTAssertFalse((result["evidence"] as? String ?? "").contains("직접 확인한 README"))
        }
    }
    func testGithubInvalidReadmeEncodingAndContentAreNeverBodyEvidence() async throws {
        let malformed: [[String: Any]] = [["content": "$$$$"], ["content": " /w==", "size": 1], ["content": "/w==", "size": 1], ["content": "AA==", "size": 1], ["size": true], ["size": "42"], ["encoding": "utf-8"], ["type": "symlink"], ["size": 48_001], ["content": String(repeating: "A", count: 64_001)], ["name": "other.md"]]
        for changes in malformed {
            let result = try await run(GithubTransportFixture([GithubFixture.results([GithubFixture.repo()]), GithubFixture.readme(changes: changes)]))
            XCTAssertEqual(result["readme_checked_count"] as? Int, 0, String(describing: changes.keys))
        }
    }
    func testGithubRateLimitsAtEitherEndpointNeverRetry() async throws {
        for status in [403,429] {
            for replies in [[GithubPublicResponse(status: status)], [GithubFixture.results([GithubFixture.repo(), GithubFixture.repo("example/music-two")]), GithubPublicResponse(status: status)]] {
                let fixture = GithubTransportFixture(replies), result = try await run(fixture), requests = await fixture.requests
                XCTAssertEqual(result["error"] as? String, "github_rate_limited"); XCTAssertEqual(requests.count, replies.count); XCTAssertEqual(result["source_count"] as? Int, 0)
            }
        }
    }
    func testGithubMalformedSearchPayloadCannotProduceSuccess() async throws {
        for reply in [GithubPublicResponse(status: 200, body: Data(repeating: 120, count: 131_073)), .init(status: 200, body: Data("{}".utf8)), GithubFixture.results([GithubFixture.repo()], incomplete: "false"), GithubFixture.results(Array(repeating: GithubFixture.repo(), count: 6)), .init(status: 500, body: Data("PRIVATE_ERROR".utf8))] {
            let fixture = GithubTransportFixture([reply]), result = try await run(fixture)
            XCTAssertEqual(result["ok"] as? Bool, false); XCTAssertEqual(result["request_count"] as? Int, 1); XCTAssertFalse(SearchJSON.encode(result)!.contains("PRIVATE_ERROR"))
        }
    }
    func testGithubIncompleteAndLicenseRequestsKeepUnverifiedChecks() async throws {
        let result = try await run(GithubTransportFixture([GithubFixture.results([GithubFixture.repo()], incomplete: true), GithubFixture.readme()]), query: "GitHub music generation 라이선스 검색")
        XCTAssertEqual(result["incomplete_results"] as? Bool, true); XCTAssertEqual(result["semantic_verification"] as? Bool, false)
        XCTAssertEqual((result["additional_check_needed"] as? [String])?.count, 2)
    }
    func testGithubWholeDeadlineCancelsPhysicalProviderAndRecordsAttempt() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo()])], delay: 5_000_000_000)
        let result = try await run(fixture, timeoutMS: 30); XCTAssertEqual(result["error"] as? String, "github_timeout")
        XCTAssertEqual(result["request_count"] as? Int, 1); let stopped = await fixture.stopped; XCTAssertTrue(stopped)
    }
    func testGithubCallerCancellationPropagatesWithoutSuccess() async throws {
        let fixture = GithubTransportFixture([], delay: 5_000_000_000), client = try MainPublicGithubSearch(transport: fixture)
        let task = Task { try await client.search("GitHub music generation AI") }
        for _ in 0..<1000 { if !(await fixture.requests).isEmpty { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel(); do { _ = try await task.value; XCTFail("cancel ignored") } catch is CancellationError {}
        let stopped = await fixture.stopped; XCTAssertTrue(stopped)
    }
    func testGithubRequestConstructionRejectsAlternativeEndpointsAndOperators() throws {
        for name in ["../repo", "user/..", "a--b/repo", "-user/repo", "user-/repo", "user/repo/path", "user/repo?token=x", "user/%2e", "user/repo#fragment"] { XCTAssertThrowsError(try GithubPublicRequest.readme(name), name) }
        for terms in ["music is:private", "music user:private in:name,description is:public archived:false", "repo:user/repo is:public archived:true"] { XCTAssertThrowsError(try GithubPublicRequest.search(terms)) }
        let request = try GithubPublicRequest.search("music generation in:name,description is:public archived:false"), components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(components.host, "api.github.com"); XCTAssertEqual(components.path, "/search/repositories"); XCTAssertEqual(components.queryItems?.count, 2)
        XCTAssertFalse(request.description.contains("music")); XCTAssertFalse(GithubPublicResponse(status: 200, body: Data("secret".utf8)).description.contains("secret"))
    }
    func testGithubGeneralSubjectNeedsEveryTargetAndWordBoundary() {
        let plan = GithubPublicQuery.plan("GitHub rust editor 검색")!
        XCTAssertTrue(plan.matches(name: "sample/rust-editor", description: "", topics: "", readme: ""))
        XCTAssertFalse(plan.matches(name: "sample/trusted", description: "editor", topics: "", readme: ""))
        XCTAssertFalse(plan.matches(name: "sample/rust", description: "", topics: "", readme: ""))
        XCTAssertFalse(plan.description.contains("rust"))
    }
    func testGithubCoordinatorUsesActualClientEvidenceForSpecialistFastPath() async throws {
        let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo()]), GithubFixture.readme()]), client = try MainPublicGithubSearch(transport: fixture, now: { GithubFixture.now })
        let coordinator = try MainSearchCoordinator(localSearch: { _ in XCTFail("unneeded app search"); return "{}" }, research: { _ in XCTFail("unneeded native search"); return "{}" }, specialistSearch: { query in try await client.search(query) })
        let raw = try await coordinator.search("GitHub music generation AI"), result = try XCTUnwrap(SearchJSON.parse(raw))
        XCTAssertEqual(result["provider"] as? String, "github_public"); XCTAssertEqual(result["native_search_requested"] as? Bool, false); XCTAssertEqual(result["search_count"] as? Int, 1)
    }
    func testGithubInvalidClockAndDeadlineCannotProduceRetrievalDate() async throws {
        for value in [-1, Int64.max] {
            let fixture = GithubTransportFixture([GithubFixture.results([GithubFixture.repo()]), GithubFixture.readme()])
            let client = try MainPublicGithubSearch(transport: fixture, now: { value }), raw = try await client.search("GitHub music generation AI"), result = try XCTUnwrap(SearchJSON.parse(raw))
            XCTAssertEqual(result["ok"] as? Bool, false)
        }
        for timeout in [0, -1, 6_001] { XCTAssertThrowsError(try MainPublicGithubSearch(transport: GithubTransportFixture(), timeoutMS: timeout)) }
    }
}
