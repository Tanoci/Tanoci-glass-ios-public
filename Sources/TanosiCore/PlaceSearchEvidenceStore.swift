import Foundation

/// A request identity cannot be fabricated from an integer or reused by another
/// store. It replaces Android's synchronized counter with actor-owned identity.
public struct PlaceSearchTicket: Equatable, Sendable {
    fileprivate let id: UUID
    fileprivate init() { id = UUID() }
}
public struct PlaceSearchEvidenceSnapshot: Sendable {
    public let sessionID: String, request: PlaceSearchTicket, query: String, turnToken: String?
    public let evidence: KakaoLocalEvidence
    public init(sessionID: String, request: PlaceSearchTicket, query: String, turnToken: String? = nil, evidence: KakaoLocalEvidence) {
        self.sessionID = sessionID; self.request = request; self.query = query; self.turnToken = turnToken; self.evidence = evidence
    }
}
public struct RestaurantSearchEvidenceSnapshot: Sendable {
    public let sessionID: String, request: PlaceSearchTicket, query: String, turnToken: String?
    public let evidence: KakaoRestaurantFoodEvidence, scope: ConversationPlaceScope?, storedAtMS: Int64
    public init(sessionID: String, request: PlaceSearchTicket, query: String, turnToken: String? = nil,
                evidence: KakaoRestaurantFoodEvidence, scope: ConversationPlaceScope?, storedAtMS: Int64) {
        self.sessionID = sessionID; self.request = request; self.query = query; self.turnToken = turnToken
        self.evidence = evidence; self.scope = scope; self.storedAtMS = storedAtMS
    }
    public var recent: RecentPlaceSearchEvidence { .init(sessionID:sessionID,text:evidence.placeRows,storedAtMS:storedAtMS,scope:scope) }
}
/// Begin/invalidate before asynchronous retrieval. A late result or failed old
/// request cannot replace/clear a newer turn's registered navigation candidates.
public actor PlaceSearchEvidenceStore {
    private var request: PlaceSearchTicket?
    public private(set) var snapshot: PlaceSearchEvidenceSnapshot?
    public private(set) var restaurantSnapshot: RestaurantSearchEvidenceSnapshot?
    public init() {}
    @discardableResult public func begin() -> PlaceSearchTicket {
        let next = PlaceSearchTicket(); request = next; snapshot = nil; restaurantSnapshot = nil; return next
    }
    public func current(_ ticket: PlaceSearchTicket) -> Bool { request == ticket }
    @discardableResult public func publish(_ snapshot: PlaceSearchEvidenceSnapshot) -> Bool {
        guard !Task.isCancelled, current(snapshot.request) else { return false }
        self.snapshot = snapshot; restaurantSnapshot = nil; return true
    }
    @discardableResult public func publish(_ snapshot: RestaurantSearchEvidenceSnapshot) -> Bool {
        guard !Task.isCancelled, current(snapshot.request) else { return false }
        restaurantSnapshot = snapshot; self.snapshot = nil; return true
    }
    public func clear(_ ticket: PlaceSearchTicket) { if current(ticket) { snapshot = nil; restaurantSnapshot = nil } }
    public func invalidate() { request = nil; snapshot = nil; restaurantSnapshot = nil }
    public func evidence(sessionID: String, turnToken: String?) -> KakaoLocalEvidence? {
        guard let snapshot, snapshot.sessionID == sessionID, snapshot.turnToken == turnToken else { return nil }
        return snapshot.evidence
    }
    public func restaurantEvidence(sessionID: String, turnToken: String?) -> RestaurantSearchEvidenceSnapshot? {
        guard let restaurantSnapshot, restaurantSnapshot.sessionID == sessionID, restaurantSnapshot.turnToken == turnToken else { return nil }
        return restaurantSnapshot
    }
}
