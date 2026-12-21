import Foundation
import Security
import TanosiCore

/// Retain for the entire import and always await close(), including failed open.
/// Each instance is single-use. A caller cannot reuse old receipts.
@MainActor final class GlassesMediaConnection {
    // Reuse the same approved AP identity for later imports.
    private static var cachedFileCredentials: (ssid: String, password: String)?
    static func fileCredentials() throws -> (ssid: String, password: String) {
        if let cachedFileCredentials { return cachedFileCredentials }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.tanoci.glasses-file-wifi",
            kSecAttrAccount as String: "file-mode", kSecAttrSynchronizable as String: false]
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == 16,
                  let value = String(data: data, encoding: .utf8), value.hasPrefix("TNC") else {
                throw GlassesHotspotFailure.configuration
            }
            let credentials = (ssid: String(value.prefix(8)), password: String(value.suffix(8)))
            cachedFileCredentials = credentials
            return credentials
        }
        guard status == errSecItemNotFound else { throw GlassesHotspotFailure.configuration }
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        let credentials = (ssid: "TNC" + String((0..<5).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] }),
            password: String((0..<8).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] }))
        let attributes: [String: Any] = [kSecValueData as String: Data((credentials.ssid + credentials.password).utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
            throw GlassesHotspotFailure.configuration
        }
        cachedFileCredentials = credentials
        return credentials
    }
    private enum Phase { case idle, opening, ready, closing, closed }
    private let port: any GlassesFileLinkPort
    private let activities: ActivityCoordinator
    private let hotspot = GlassesHotspot.shared
    private let owner = UUID()
    private var phase: Phase = .idle
    private var device: UUID?
    private var lease: ActivityLease?
    private var continuation: CheckedContinuation<GlassesMediaHTTP, Error>?
    private var client: GlassesMediaHTTP?
    private var endpoint: GlassesMediaEndpoint?
    private var wifiJoined = false
    private var sdkStarted = false
    private var sdkClosed = true
    private var sdkStopConfirmed = true
    private var hotspotStarted = false
    private var hotspotRetired = true
    private var ssid = ""
    private var password = ""
    private var deadline: ContinuousClock.Instant?
    private var deadlineTask: Task<Void, Never>?
    private var cleanupTask: Task<Bool, Never>?
    var onFailure: (@MainActor (Error) -> Void)?

    init(port: any GlassesFileLinkPort, activities: ActivityCoordinator) {
        self.port = port; self.activities = activities
    }
    /// Wi-Fi를 켜기 전에 블루투스로 안경의 사진·영상 개수를 읽는다 (#394). 답이 없으면 nil.
    func mediaFileCount(device: UUID) async -> (photos: UInt32, videos: UInt32)? {
        await port.glassesMediaFileCount(device: device)
    }
    func open(device: UUID) async throws -> GlassesMediaHTTP {
        try Task.checkCancellation()
        guard phase == .idle, port.isFileDeviceCurrent(device) else { throw GlassesFileLinkFailure.disconnected }
        // 이전 연결의 종료가 확인되지 않았으면 여기서 다시 정리한다 (#394). 정리되지 않을 때만 다시 연결을 안내한다.
        guard await port.retirePreviousFileLink() else { throw GlassesFileLinkFailure.reconnectRequired }
        try Task.checkCancellation()
        guard phase == .idle, port.isFileDeviceCurrent(device) else { throw GlassesFileLinkFailure.disconnected }
        let credentials = try Self.fileCredentials()
let waitUntil = ContinuousClock.now.advanced(by: .seconds(10))
while true {
    try Task.checkCancellation()
    do { lease = try activities.acquire(.gallery, resources: [.glassesMedia]); break }
    catch ActivityFailure.busy where ContinuousClock.now < waitUntil {
        try await Task.sleep(for: .milliseconds(200))
    }
}
        self.device = device; phase = .opening
        ssid = credentials.ssid
        password = credentials.password
        // #422: 백그라운드에서 Wi-Fi 연결이 앱이 열릴 때까지 미뤄질 수 있어 여유를 둔다.
        armDeadline(seconds: 150)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                guard !Task.isCancelled, phase == .opening else {
                    waiter.resume(throwing: CancellationError()); beginShutdown(error: CancellationError()); return
                }
                continuation = waiter; sdkStarted = true; sdkClosed = false
                do {
                    // Strong callback keeps a physical owner alive until the
                    // driver retires it; the absolute deadline bounds the work.
                    try port.openFileLink(device: device, owner: owner, ssid: ssid, password: password) { event in
                        self.fileEvent(event)
                    }
                } catch {
                    sdkStarted = false; sdkClosed = true
                    beginShutdown(error: error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.beginShutdown(error: CancellationError()) }
        }
    }
    /// True means SDK FILE mode-off and this connection's hotspot operation retired.
    func close() async -> Bool {
        if phase == .idle { phase = .closed; return true }
        beginShutdown(error: CancellationError(), announce: false)
        return await cleanupTask?.value ?? (sdkClosed && sdkStopConfirmed && hotspotRetired)
    }
    private func fileEvent(_ event: GlassesFileLinkEvent) {
        switch event {
        case .modeReady:
            guard phase == .opening, !hotspotStarted, beforeDeadline(),
                  let device, port.isFileDeviceCurrent(device) else { return }
#if DEBUG
            NSLog("[TanosiBLE] FILE mode ready; joining hotspot")
#endif
            hotspotStarted = true; hotspotRetired = false
            do { try hotspot.join(owner: owner, ssid: ssid, password: password) { self.hotspotEvent($0) } }
            catch { hotspotStarted = false; hotspotRetired = true; beginShutdown(error: error) }
            password = ""
        case .opened(let value):
            guard phase == .opening, endpoint == nil, beforeDeadline(),
                  let device, port.isFileDeviceCurrent(device) else {
                if phase == .opening { beginShutdown(error: GlassesFileLinkFailure.timeout) }; return
            }
            endpoint = value
#if DEBUG
            NSLog("[TanosiBLE] FILE base URL received")
#endif
            finishOpeningIfReady()
        case .failed(let failure): beginShutdown(error: failure)
        case .closed(let confirmed):
            sdkClosed = true; sdkStopConfirmed = confirmed
            if phase == .opening || phase == .ready { beginShutdown(error: GlassesFileLinkFailure.interrupted) }
        }
    }
    private func hotspotEvent(_ event: GlassesHotspot.Event) {
        switch event {
        case .joined:
#if DEBUG
            NSLog("[TanosiBLE] FILE hotspot joined")
#endif
            wifiJoined = true
            finishOpeningIfReady()
        case .failed(let failure): beginShutdown(error: failure)
        case .retired:
            hotspotRetired = true
            if phase == .opening || phase == .ready { beginShutdown(error: GlassesHotspotFailure.lost) }
        }
    }
    private func finishOpeningIfReady() {
        guard phase == .opening, beforeDeadline(), wifiJoined, let endpoint,
              let device, port.isFileDeviceCurrent(device) else { return }
        let http = GlassesMediaHTTP(endpoint: endpoint)
        // #416: Several 10-minute videos can be fetched in one session.
        client = http; phase = .ready; armDeadline(seconds: 90 * 60)
        let waiter = continuation; continuation = nil; waiter?.resume(returning: http)
    }
    private func beforeDeadline() -> Bool { deadline.map { ContinuousClock.now < $0 } ?? false }
    private func armDeadline(seconds: Int) {
        deadlineTask?.cancel()
        let limit = ContinuousClock.now.advanced(by: .seconds(seconds)); deadline = limit
        deadlineTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: limit) } catch { return }
#if DEBUG
            if let self, self.phase == .opening {
                NSLog("[TanosiBLE] FILE open timeout associated=%d address=%d", self.wifiJoined ? 1 : 0, self.endpoint == nil ? 0 : 1)
            }
#endif
            self?.beginShutdown(error: GlassesFileLinkFailure.timeout)
        }
    }
    private func beginShutdown(error: Error, announce: Bool = true) {
        guard phase == .opening || phase == .ready else { return }
        let wasReady = phase == .ready
        phase = .closing; deadlineTask?.cancel(); deadlineTask = nil
        password = ""
        let waiter = continuation; continuation = nil
        cleanupTask = Task { [self] in
            // Stop network work before exiting its owned FILE mode.
            await client?.close(); client = nil
            if sdkStarted, !sdkClosed { port.closeFileLink(owner: owner) }
            if hotspotStarted, !hotspotRetired { hotspot.close(owner: owner) }
            let limit = ContinuousClock.now.advanced(by: .seconds(10))
            while (!sdkClosed || !hotspotRetired) && ContinuousClock.now < limit {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let confirmed = sdkClosed && sdkStopConfirmed && hotspotRetired
            // Unconfirmed physical retirement remains latched by the SDK link
            // epoch or process-wide hotspot owner; another import cannot bypass it.
            if let lease { activities.release(lease); self.lease = nil }
            phase = .closed; ssid = ""; endpoint = nil
            return confirmed
        }
        waiter?.resume(throwing: error)
        if wasReady, announce { onFailure?(error) }
    }
}
