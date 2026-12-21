import Foundation
import TanosiCore

@MainActor final class GlassesHotspot {
    static let shared = GlassesHotspot()
    enum Event { case joined, failed(GlassesHotspotFailure), retired }
    var callback: (@MainActor (Event) -> Void)?
    var joins = 0; var closes = 0
    var owner: UUID?; var ssid = ""; var password = ""
    var reject = false; var autoRetire = true
    func join(owner: UUID, ssid: String, password: String, receive: @escaping @MainActor (Event) -> Void) throws {
        if reject { throw GlassesHotspotFailure.denied }
        joins += 1; self.owner = owner; self.ssid = ssid; self.password = password; callback = receive
    }
    func close(owner: UUID) {
        precondition(self.owner == owner); closes += 1
        if autoRetire { callback?(.retired) }
    }
}
@MainActor final class GlassesRTSPReceiver {
    enum Event { case negotiated(GlassesVideoTrack), video(H264RTPEvent), failed(GlassesStreamFailure), retired }
    var callback: (@MainActor (Event) -> Void)?
    var starts = 0; var stops = 0; var autoRetire = true; var reject = false
    func start(endpoint: GlassesRTSPEndpoint, receive: @escaping @MainActor (Event) -> Void) throws {
        if reject { throw GlassesStreamFailure.lostStream }
        starts += 1; callback = receive
    }
    func stop() { stops += 1; if autoRetire { callback?(.retired) } }
}
