import Foundation

public enum KakaoEvidenceFailure: String, Error, Sendable {
    case missingConnection = "MISSING_KEY", invalidQuery = "INVALID_QUERY", authorization = "AUTHORIZATION", rateLimit = "RATE_LIMIT"
    case responseTooLarge = "RESPONSE_TOO_LARGE", invalidResponse = "INVALID_RESPONSE", network = "NETWORK"
    public static func status(_ code: Int, broker: Bool) -> Self? {
        if (200...299).contains(code) { return nil }
        switch code { case 401,403: return .authorization; case 429: return .rateLimit; case 503: return broker ? .missingConnection : .network; default: return .network }
    }
}
/// An already-authorized origin. Constructing this value does not grant location
/// access or relay consent. Coordinates never appear in descriptions or evidence.
public struct KakaoSearchOrigin: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let latitude: Double, longitude: Double, radiusMetres: Int
    public init(latitude: Double, longitude: Double, radiusMetres: Int = 5_000) throws {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude), (1...20_000).contains(radiusMetres) else { throw KakaoEvidenceFailure.invalidQuery }
        self.latitude = latitude; self.longitude = longitude; self.radiusMetres = radiusMetres
    }
    public var description: String { "KakaoSearchOrigin(coordinates=[withheld])" }
    public var debugDescription: String { description }
}
/// App-generated provider requests. The conversation boundary separately admits
/// public user input; 400 characters also accommodate public business-name queries.
public struct KakaoSearchRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let path: String, encodedQuery: String, containsCoordinates: Bool
    public static let maximumResponseCharacters = 262_144
    // UTF-8 uses at most three bytes per UTF-16 unit. The parser also checks the
    // exact Android UTF-16 bound after decoding, rather than truncating Korean.
    public static let maximumResponseBytes = maximumResponseCharacters * 3
    private init(path: String, parameters: [(String,String)], containsCoordinates: Bool) {
        self.path = path; self.containsCoordinates = containsCoordinates
        encodedQuery = parameters.map { Self.form($0.0) + "=" + Self.form($0.1) }.joined(separator: "&")
    }
    public static func webEvidence(query: String, maximumResults: Int = 5, blog: Bool = false, recency: Bool = false) throws -> Self {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf16.count <= 400, !clean.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }) else { throw KakaoEvidenceFailure.invalidQuery }
        var parameters = [("query", clean), ("size", String(max(1,min(5,maximumResults))))]
        if recency { parameters.append(("sort","recency")) }
        return .init(path: blog ? "/v2/search/blog" : "/v2/search/web", parameters: parameters, containsCoordinates: false)
    }
    public static func local(query: String, origin: KakaoSearchOrigin? = nil, resultSize: Int = 5) throws -> Self {
        guard (1...15).contains(resultSize), !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf16.count <= 400,
              !query.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }) else { throw KakaoEvidenceFailure.invalidQuery }
        var parameters = [("query",query),("size",String(resultSize))]
        if let origin { parameters += [("x",String(origin.longitude)),("y",String(origin.latitude)),("radius",String(origin.radiusMetres)),("sort","distance")] }
        return .init(path: "/v2/local/search/keyword.json", parameters: parameters, containsCoordinates: origin != nil)
    }
    public var providerURL: URL { URL(string: "https://dapi.kakao.com" + path + "?" + encodedQuery)! }
    public var brokerBody: Data { try! JSONSerialization.data(withJSONObject: ["path":path,"query":encodedQuery], options:.sortedKeys) }
    public var description: String { "KakaoSearchRequest(endpoint=[fixed], query=[withheld], coordinates=[withheld])" }
    public var debugDescription: String { description }
    private static func form(_ value: String) -> String {
        value.utf8.map { byte in
            switch byte {
            case 65...90,97...122,48...57,45,46,95,42: return String(UnicodeScalar(byte))
            case 32: return "+"
            default: return String(format:"%%%02X",byte)
            }
        }.joined()
    }
}
public struct KakaoSearchResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let status: Int, body: Data
    public init(status: Int, body: Data = Data()) { self.status = status; self.body = body }
    public var description: String { "KakaoSearchResponse(status=\(status), body=[withheld])" }
    public var debugDescription: String { description }
}
public protocol KakaoEvidenceTransport: Sendable {
    /// Selected endpoints only. Bound physical IO/bytes and cancel on task cancellation.
    func send(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse
}
