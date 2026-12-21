import Foundation

public struct KakaoWebDocument: Equatable, Sendable {
    public let id: String, title: String, snippet: String, url: String, documentDatetime: String?, retrievedAtMS: Int64
    public var mainSource: MainSearchSource { .init(title:title,url:url,publishedAt:documentDatetime,retrievedAtMS:retrievedAtMS) }
}
public struct KakaoWebBatch: Sendable {
    public let query: String, documents: [KakaoWebDocument], retrievedAtMS: Int64
}
public enum KakaoWebEvidence {
    public static func parse(_ data: Data, query: String, retrievedAtMS: Int64, maximumResults: Int = 5) throws -> KakaoWebBatch {
        guard data.count <= KakaoSearchRequest.maximumResponseBytes else { throw KakaoEvidenceFailure.responseTooLarge }
        guard let raw = String(data:data,encoding:.utf8) else { throw KakaoEvidenceFailure.invalidResponse }
        guard raw.utf16.count <= KakaoSearchRequest.maximumResponseCharacters else { throw KakaoEvidenceFailure.responseTooLarge }
        guard retrievedAtMS >= 0, let root = SearchJSON.parse(raw), let items = root["documents"] as? [Any] else { throw KakaoEvidenceFailure.invalidResponse }
        var documents: [KakaoWebDocument] = [], seen = Set<String>()
        for item in items.prefix(50) {
            guard let row = item as? [String:Any], let url = PublicSearchText.publicURL(row["url"] as? String ?? "") else { continue }
            let title = PublicSearchText.clean(row["title"] as? String ?? "",limit:240), snippet = PublicSearchText.clean(row["contents"] as? String ?? "",limit:700)
            guard !title.isEmpty, !snippet.isEmpty else { continue }
            let id = PublicSourceIdentifier.web(url); guard seen.insert(id).inserted else { continue }
            let candidate = SearchJSON.prefix(row["datetime"] as? String ?? "",80)
            let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
            let valid = formatter.date(from:candidate) != nil || ISO8601DateFormatter().date(from:candidate) != nil
            documents.append(.init(id:id,title:title,snippet:snippet,url:url,documentDatetime:valid ? candidate : nil,retrievedAtMS:retrievedAtMS))
            if documents.count >= max(1,min(5,maximumResults)) { break }
        }
        return .init(query:query,documents:documents,retrievedAtMS:retrievedAtMS)
    }
}
/// Lower-level public-business evidence request. The conversation caller must
/// apply its public-input boundary before reaching this provider adapter.
public struct KakaoWebEvidenceClient: Sendable {
    private let transport: any KakaoEvidenceTransport, now: @Sendable () -> Int64, broker: Bool
    public init(transport: any KakaoEvidenceTransport, broker: Bool = true, now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970*1_000) }) {
        self.transport=transport;self.broker=broker;self.now=now
    }
    public func search(query: String, maximumResults: Int = 5, timeoutMS: Int = 4_000, totalTimeoutMS: Int = 8_000, blog: Bool = false, recency: Bool = false) async throws -> KakaoWebBatch {
        try Task.checkCancellation()
        let request = try KakaoSearchRequest.webEvidence(query:query,maximumResults:maximumResults,blog:blog,recency:recency)
        let total = max(250,min(8_000,totalTimeoutMS)), physical = min(total,max(250,min(4_000,timeoutMS)))
        do {
            return try await withThrowingTaskGroup(of:KakaoWebBatch.self) { group in
                group.addTask {
                    let response = try await transport.send(request,timeoutMS:physical,totalTimeoutMS:total); try Task.checkCancellation()
                    if let failure = KakaoEvidenceFailure.status(response.status,broker:broker) { throw failure }
                    return try KakaoWebEvidence.parse(response.body,query:query.trimmingCharacters(in:.whitespacesAndNewlines),retrievedAtMS:now(),maximumResults:maximumResults)
                }
                group.addTask { try await Task.sleep(nanoseconds:UInt64(total)*1_000_000); throw KakaoEvidenceFailure.network }
                defer { group.cancelAll() }; let result = try await group.next()!; try Task.checkCancellation(); return result
            }
        } catch is CancellationError { throw CancellationError() }
        catch let failure as KakaoEvidenceFailure { try Task.checkCancellation(); throw failure }
        catch { try Task.checkCancellation(); throw KakaoEvidenceFailure.network }
    }
}
