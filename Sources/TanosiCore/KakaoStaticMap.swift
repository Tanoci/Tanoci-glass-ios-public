import Foundation

public struct KakaoMapViewport: Equatable, Sendable {
    public let center: NavigationPoint
    public let level: Int
    public let markers: [NavigationPoint]
    public init(center: NavigationPoint, level: Int, markers: [NavigationPoint]) throws {
        guard (1...15).contains(level), markers.count <= 5 else { throw NavigationFailure.invalidInput }
        self.center = center; self.level = level; self.markers = markers
    }
}
public enum KakaoMapFailure: Error, Equatable, Sendable {
    case missingKey, authorization, rateLimit, timeout, unavailable, invalidImage
    public var message: String {
        switch self {
        case .missingKey, .authorization: return "지도 표시용 카카오 API 사용 설정을 확인해 주세요."
        case .rateLimit: return "지도 요청 한도에 도달했어요. 잠시 뒤 다시 눌러 주세요."
        case .timeout: return "지도 이미지 응답이 늦어요. 다시 불러올 수 있어요."
        case .unavailable, .invalidImage: return "배경 지도를 불러오지 못했어요. 인터넷 연결을 확인해 주세요."
        }
    }
}
/// WGS84 request bounds, not a projection onto the provider's image pixels.
public enum KakaoStaticMapPolicy {
    public static let maximumBytes = 4 * 1_024 * 1_024
    public static func initial(route: NavigationRoute?, destination: NavigationPoint, origin: NavigationPoint?) -> KakaoMapViewport {
        let routePoints = route?.steps.flatMap(\.points) ?? []
        let markers = distinct([origin ?? routePoints.first, destination].compactMap { $0 })
        var minLat = destination.latitude, maxLat = minLat, minLon = 0.0, maxLon = 0.0
        for point in routePoints + markers {
            minLat = min(minLat, point.latitude); maxLat = max(maxLat, point.latitude)
            let offset = WalkingMath.longitude(point.longitude - destination.longitude)
            minLon = min(minLon, offset); maxLon = max(maxLon, offset)
        }
        let latitude = (minLat + maxLat) / 2
        let longitude = WalkingMath.longitude(destination.longitude + (minLon + maxLon) / 2)
        let height = (maxLat - minLat) * 111_320
        let width = (maxLon - minLon) * 111_320 * abs(cos(latitude * .pi / 180))
        let span = max(height, width)
        let level = span <= 450 ? 3 : max(1, min(15, 3 + Int(ceil(log2(span / 450)))))
        return try! KakaoMapViewport(center: NavigationPoint(latitude: latitude, longitude: longitude), level: level, markers: markers)
    }
    public static func zoom(_ viewport: KakaoMapViewport, delta: Int) -> KakaoMapViewport {
        // Clamp delta before addition, including Int.min/max from malformed input.
        try! KakaoMapViewport(center: viewport.center, level: max(1, min(15, viewport.level + max(-15, min(15, delta)))), markers: viewport.markers)
    }
    public static func centered(_ viewport: KakaoMapViewport, on point: NavigationPoint) -> KakaoMapViewport {
        try! KakaoMapViewport(center: point, level: viewport.level, markers: viewport.markers)
    }
    public static func url(_ viewport: KakaoMapViewport) -> URL {
        var parts = URLComponents(string: "https://dapi.kakao.com/v2/maps/staticmap")!
        var fields = [("center", coordinate(viewport.center)), ("size", "800x560"), ("format", "png"),
                      ("logo_pos", "BOTTOM_RIGHT"), ("scale", "1"), ("lv", String(viewport.level)), ("coord", "WGS84")]
        fields += distinct(viewport.markers).map { ("markers", "location:\(coordinate($0))|option:true") }
        parts.percentEncodedQuery = fields.map { NavigationInput.encode($0.0) + "=" + NavigationInput.encode($0.1) }.joined(separator: "&")
        return parts.url!
    }
    public static func key(_ raw: String?) throws -> String {
        let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (1...512).contains(key.utf8.count), key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw KakaoMapFailure.missingKey }
        return key
    }
    /// Header bounds precede full native image decode; this is not a PNG decoder.
    public static func validateImageHeader(_ data: Data) throws {
        guard data.count >= 33, data.count <= maximumBytes else { throw KakaoMapFailure.invalidImage }
        let bytes = [UInt8](data.prefix(33))
        guard Array(bytes.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10],
              Array(bytes[12..<16]) == Array("IHDR".utf8) else { throw KakaoMapFailure.invalidImage }
        func number(_ offset: Int) -> UInt32 { bytes[offset..<offset + 4].reduce(0) { $0 * 256 + UInt32($1) } }
        guard number(8) == 13, number(16) == 800, number(20) == 560 else { throw KakaoMapFailure.invalidImage }
    }
    private static func coordinate(_ point: NavigationPoint) -> String { "\(point.longitude),\(point.latitude)" }
    private static func distinct(_ points: [NavigationPoint]) -> [NavigationPoint] {
        points.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

public protocol KakaoMapProviding: Sendable { func image(_ viewport: KakaoMapViewport) async throws -> Data }

/// Only explicit viewport operations change a request. A live GPS fix is merely
/// available to the manual recenter button, never an automatic map upload.
@MainActor public final class KakaoMapController {
    public let initial: KakaoMapViewport
    public private(set) var viewport: KakaoMapViewport
    public private(set) var image: Data?
    public private(set) var loading = false
    public private(set) var failure: KakaoMapFailure?
    public var onChange: (@MainActor () -> Void)?
    private let provider: any KakaoMapProviding
    private let debounceNanoseconds: UInt64
    private var visible = false
    private var revision = UUID()
    private var task: Task<Void, Never>?
    public init(initial: KakaoMapViewport, provider: any KakaoMapProviding, debounceNanoseconds: UInt64 = 250_000_000) {
        self.initial = initial; viewport = initial; self.provider = provider; self.debounceNanoseconds = debounceNanoseconds
    }
    public func setVisible(_ value: Bool) {
        guard visible != value else { return }; visible = value
        if value { reload() } else { cancel(); image = nil; failure = nil; onChange?() }
    }
    public func zoom(_ delta: Int) { select(KakaoStaticMapPolicy.zoom(viewport, delta: delta)) }
    public func center(on point: NavigationPoint) { select(KakaoStaticMapPolicy.centered(viewport, on: point)) }
    public func reset() { viewport = initial; reload() }
    public func reload() {
        cancel(); image = nil; failure = nil
        guard visible else { onChange?(); return }
        loading = true; let ticket = revision, selected = viewport; onChange?()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: debounceNanoseconds)
                try require(ticket)
                let data = try await provider.image(selected)
                try require(ticket); try KakaoStaticMapPolicy.validateImageHeader(data)
                image = data
            } catch is CancellationError {
                guard revision == ticket, visible else { return }; failure = .unavailable
            }
            catch {
                guard revision == ticket, visible else { return }
                failure = error as? KakaoMapFailure ?? .unavailable
            }
            guard revision == ticket, visible else { return }; loading = false; task = nil; onChange?()
        }
    }
    private func select(_ next: KakaoMapViewport) { guard next != viewport else { return }; viewport = next; reload() }
    private func cancel() { revision = UUID(); task?.cancel(); task = nil; loading = false }
    private func require(_ ticket: UUID) throws { try Task.checkCancellation(); guard visible, revision == ticket else { throw CancellationError() } }
}
