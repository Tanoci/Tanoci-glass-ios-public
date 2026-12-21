import Foundation
import TanosiCore

actor GlassesMediaHTTP {
    private(set) var closed = false
    init(endpoint: GlassesMediaEndpoint) {}
    func close() { closed = true }
}
@MainActor final class GlassesHotspot {
    enum Event { case joined, failed(GlassesHotspotFailure), retired }
    static let shared = GlassesHotspot()
    var receiver: (@MainActor (Event) -> Void)?
    var owner: UUID?
    var ssid = ""
    var password = ""
    var joins = 0
    var closes = 0
    func reset() { receiver = nil; owner = nil; joins = 0; closes = 0; ssid = ""; password = "" }
    func join(owner: UUID, ssid: String, password: String, receive: @escaping @MainActor (Event) -> Void) throws {
        self.owner = owner; self.ssid = ssid; self.password = password; receiver = receive; joins += 1
    }
    func close(owner: UUID) {
        guard self.owner == owner else { return }
        closes += 1; let callback = receiver; receiver = nil; self.owner = nil; callback?(.retired)
    }
}
