import Foundation
import NetworkExtension
import TanosiCore
import UIKit

/// Process-wide ownership of NEHotspotConfigurationManager.apply.
@MainActor final class GlassesHotspot {
    static let shared = GlassesHotspot()
    enum Event { case joined, failed(GlassesHotspotFailure), retired }
    private struct Operation {
        let id: UUID
        let ssid: String
        let start: ContinuousClock.Instant
        let receive: @MainActor (Event) -> Void
        var policy: GlassesHotspotPolicy
        var associationQuery: UUID?
        var configurationQuery: UUID?
        var applyStarted = false
        var retirementStarted: ContinuousClock.Instant?
        /// 타임머신처럼 빨리 연결하는 요청 (#392).
        var quick = false
        /// 백그라운드에서 응답이 없어 앱이 열리면 다시 요청할 연결 (#422). 비밀번호는 그때까지 메모리에만 둔다.
        var awaitingForeground = false
        var password = ""
        /// 앞선 요청의 늦은 응답을 무시하기 위한 요청 번호 (#422).
        var applyGeneration = 0
        /// 백그라운드에서 보낸 요청. iOS가 앱이 열릴 때까지 붙잡아 두는 경우가 있어 열리면 다시 보낸다 (#422).
        var appliedInBackground = false
        func seconds() -> TimeInterval {
            let parts = start.duration(to: ContinuousClock.now).components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
    }
    private var current: Operation?
    private var timer: Task<Void, Never>?
    private let manager = NEHotspotConfigurationManager.shared
    private init() {
        // 백그라운드에서 멈춘 안경 Wi-Fi 연결 요청은 앱이 열리는 즉시 다시 보낸다 (#422).
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in GlassesHotspot.shared.applicationBecameActive() }
        }
    }
    private func applicationBecameActive() {
        guard let operation = current, !operation.quick, operation.policy.phase == .applying,
              operation.awaitingForeground || operation.appliedInBackground else { return }
        NSLog("[TanosiBLE] #422 app active; applying glasses Wi-Fi again")
        current?.awaitingForeground = false
        current?.appliedInBackground = false
        current?.applyStarted = false
        applyConfiguration(owner: operation.id, ssid: operation.ssid, password: operation.password, persistent: true)
    }

    func join(owner: UUID, ssid: String, password: String, receive: @escaping @MainActor (Event) -> Void) throws {
        try join(owner: owner, ssid: ssid, password: password, quick: false, receive: receive)
    }
    /// `quick` (타임머신, #392): 저장된 Wi-Fi 자동 연결을 기다리지 않고 1초 뒤 바로 연결을 요청하고,
    /// 백그라운드 요청은 20초까지 기다린다. 기기 로그에서 자동 연결은 한 번도 일어나지 않았고,
    /// 백그라운드 요청은 6~9초 만에 수락되거나 12초 제한에 걸려 실패했다.
    func join(owner: UUID, ssid: String, password: String, quick: Bool,
              receive: @escaping @MainActor (Event) -> Void) throws {
        guard current == nil else {
            // A stalled retirement is rechecked on a subsequent explicit try.
            if let id = current?.id { armTimer(id); update { $0.tick(now: self.current?.seconds() ?? 0) } }
            throw GlassesHotspotFailure.busy
        }
let fileAlphabet = CharacterSet(charactersIn: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
let fileCredentials = ssid.hasPrefix("TNC") && ssid.utf8.count == 8 &&
    ssid.dropFirst(3).unicodeScalars.allSatisfy(fileAlphabet.contains) &&
    password.utf8.count == 8 && password.unicodeScalars.allSatisfy(fileAlphabet.contains)
        let liveCredentials = ssid == "Glass-01" && password == "12345678"
guard fileCredentials || liveCredentials else { throw GlassesHotspotFailure.configuration }
        current = Operation(id: owner, ssid: ssid,
            start: ContinuousClock.now, receive: receive,
            policy: GlassesHotspotPolicy(preserveConfiguration: fileCredentials))
        current?.quick = quick
        if fileCredentials { current?.password = password }
        armTimer(owner)
        if fileCredentials {
            if let operation = current { queryAssociation(operation) }
            manager.getConfiguredSSIDs { [weak self] configured in
                Task { @MainActor in
                    guard let self, self.current?.id == owner else { return }
#if DEBUG
                    NSLog("[TanosiBLE] hotspot saved configuration=%d", configured.contains(ssid) ? 1 : 0)
#endif
                    // FILE mode is announced two seconds after it starts (#365). A first-time
                    // configuration is applied by the timer below, five seconds after FILE mode
                    // starts as in the vendor example, so the glasses hotspot is broadcasting.
                }
            }
            // Give the saved network time to reappear after FILE mode starts.
            Task { [weak self] in
                // iPhone이 저장된 안경 Wi-Fi에 스스로 붙는 일은 기기 로그에서 한 번도 없었다(#392, #422).
                // 기다리면 매번 3~9초만 늦어져서, 화면과 백그라운드 모두 1초 뒤 바로 연결을 요청한다 (#422).
                try? await Task.sleep(for: .seconds(1))
#if DEBUG
                if self?.current?.id == owner, self?.current?.policy.phase == .applying,
                   self?.current?.applyStarted == false {
                    NSLog("[TanosiBLE] hotspot auto-join grace expired")
                }
#endif
                // 백그라운드 (#365): iOS가 응답하지 않고 붙잡아 두는 경우가 있어, 12초 안에 응답이 없으면
                // 앱이 열릴 때 다시 요청하도록 넘긴다 (#422, abandonStalledBackgroundApply).
                guard let self, self.current?.id == owner, self.current?.policy.phase == .applying,
                      self.current?.applyStarted == false else { return }
                if UIApplication.shared.applicationState != .active {
#if DEBUG
                    NSLog("[TanosiBLE] hotspot applying in background")
#endif
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(quick ? 20 : 12))
                        self?.abandonStalledBackgroundApply(owner: owner)
                    }
                }
                self.applyConfiguration(owner: owner, ssid: ssid, password: password, persistent: true)
            }
        } else {
            applyConfiguration(owner: owner, ssid: ssid, password: password, persistent: false)
        }
    }
    private func applyConfiguration(owner: UUID, ssid: String, password: String, persistent: Bool) {
        guard current?.id == owner, current?.policy.phase == .applying,
              current?.applyStarted == false else { return }
        current?.applyStarted = true
        current?.applyGeneration += 1
        current?.appliedInBackground = UIApplication.shared.applicationState != .active
        let generation = current?.applyGeneration ?? 0
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        configuration.joinOnce = !persistent
#if DEBUG
        NSLog("[TanosiBLE] hotspot apply requested")
        LiveDiagnostics.record("wifi apply requested")
#endif
        manager.apply(configuration) { [weak self] error in
            let failure: GlassesHotspotFailure?
            if let error = error as NSError? {
#if DEBUG
                NSLog("[TanosiBLE] hotspot apply failed domain=%@ code=%ld", error.domain, error.code)
                LiveDiagnostics.record("wifi apply failed code=\(error.code)")
#endif
                if error.domain == NEHotspotConfigurationErrorDomain,
                   error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue { failure = nil }
                else if error.domain == NEHotspotConfigurationErrorDomain,
                        error.code == NEHotspotConfigurationError.userDenied.rawValue { failure = .denied }
                else if error.domain == NEHotspotConfigurationErrorDomain,
                        error.code == NEHotspotConfigurationError.applicationIsNotInForeground.rawValue { failure = .background }
                else { failure = .configuration }
            } else { failure = nil }
            Task { @MainActor in
                guard let self, let operation = self.current, operation.id == owner,
                      operation.applyGeneration == generation, !operation.awaitingForeground else { return }
#if DEBUG
                if failure == nil {
                    NSLog("[TanosiBLE] hotspot apply accepted")
                    LiveDiagnostics.record("wifi apply accepted")
                }
#endif
                self.update { $0.applied(failure: failure, now: operation.seconds()) }
            }
        }
    }
    /// 백그라운드 apply가 응답 없이 멈췄을 때만 쓴다. 늦게 오는 콜백은 owner가 달라 무시된다.
    private func abandonStalledBackgroundApply(owner: UUID) {
        guard let operation = current, operation.id == owner, operation.applyStarted,
              operation.policy.phase == .applying, UIApplication.shared.applicationState != .active else { return }
        if !operation.quick {
            // 사진·영상 가져오기 (#422): 실패로 끝내고 파일 모드를 닫으면 앱을 열었을 때 처음부터 다시 연결해 오래 걸렸다.
            // 안경 파일 모드는 그대로 두고 앱이 열리면 바로 다시 요청한다(최대 90초).
            NSLog("[TanosiBLE] #422 hotspot background apply stalled; waiting for app")
            current?.awaitingForeground = true
            // 응답 없는 요청은 끝난 것으로 본다. 그 사이 iOS가 스스로 붙으면 타이머의 연결 확인이 이어 받는다.
            current?.applyStarted = false
            update { $0.waitForForeground(now: operation.seconds()) }
            return
        }
#if DEBUG
        NSLog("[TanosiBLE] hotspot background apply stalled; releasing slot")
#endif
        current = nil; timer?.cancel(); timer = nil
        operation.receive(.failed(.background))
        operation.receive(.retired)
    }
    func close(owner: UUID) {
        guard current?.id == owner else { return }
        let noApply = current?.applyStarted == false
        update { $0.close() }
        if noApply, let operation = current, operation.id == owner {
            update { $0.applied(failure: nil, now: operation.seconds()) }
        }
    }
    private func armTimer(_ owner: UUID) {
        timer?.cancel()
        // Polling retirement is bounded. The owner slot stays occupied if no
        // receipt arrives; a late apply callback or explicit try resumes it.
        current?.retirementStarted = nil
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                guard let self, let operation = self.current, operation.id == owner else { return }
                if !operation.applyStarted, operation.policy.phase == .applying {
                    self.queryAssociation(operation)
                }
                self.update { $0.tick(now: operation.seconds()) }
                if self.current?.policy.phase == .retiring {
                    if self.current?.retirementStarted == nil { self.current?.retirementStarted = ContinuousClock.now }
                    if let start = self.current?.retirementStarted, start.duration(to: ContinuousClock.now) >= .seconds(60) { return }
                }
            }
        }
    }
    private func update(_ mutate: (inout GlassesHotspotPolicy) -> [GlassesHotspotPolicy.Action]) {
        guard var operation = current else { return }
        let actions = mutate(&operation.policy); current = operation
        for action in actions {
            guard current?.id == operation.id else { return }
            switch action {
            case .removeConfiguration: manager.removeConfiguration(forSSID: operation.ssid)
            case .checkAssociation: queryAssociation(operation)
            case .checkConfigurations: queryConfigurations(operation)
            case .joined: operation.receive(.joined)
            case .failed(let failure): operation.receive(.failed(failure))
            case .retired:
                current = nil; timer?.cancel(); timer = nil
                operation.receive(.retired)
            }
        }
    }
    private func queryAssociation(_ operation: Operation) {
        guard current?.associationQuery == nil else { return }
        let query = UUID(); current?.associationQuery = query
        NEHotspotNetwork.fetchCurrent { [weak self] network in
            // Copy only a Boolean; do not retain other networks' SSID/BSSID.
            let matches = network?.ssid == operation.ssid
            Task { @MainActor in
                guard let self, let latest = self.current, latest.id == operation.id, latest.associationQuery == query else { return }
                self.current?.associationQuery = nil
#if DEBUG
                if matches {
                    NSLog("[TanosiBLE] hotspot association confirmed")
                    LiveDiagnostics.record("wifi association confirmed")
                }
#endif
                if matches, !latest.applyStarted, latest.policy.phase == .applying {
                    self.update { $0.applied(failure: nil, now: latest.seconds()) }
                }
                self.update { $0.association(matches: matches, now: latest.seconds()) }
            }
        }
    }
    private func queryConfigurations(_ operation: Operation) {
        guard current?.configurationQuery == nil else { return }
        let query = UUID(); current?.configurationQuery = query
        manager.getConfiguredSSIDs { [weak self] ssids in
            let present = ssids.contains(operation.ssid)
            Task { @MainActor in
                guard let self, let latest = self.current, latest.id == operation.id, latest.configurationQuery == query else { return }
                self.current?.configurationQuery = nil
                self.update { $0.configurationPresent(present) }
            }
        }
    }
}
