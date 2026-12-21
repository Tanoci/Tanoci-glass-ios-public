@preconcurrency import CoreLocation
import Foundation
import Combine
import UIKit

/// Settings reads permission facts only. Even an explicit permission request never starts GPS.
@MainActor final class PhoneLocationSettings: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum State: Equatable {
        case checking, precise, approximate, unavailable
        var text: String {
            switch self {
            case .checking: return "위치 권한 확인 중"
            case .precise: return "정확한 위치 허용됨"
            case .approximate: return "대략적인 위치 사용 중"
            case .unavailable: return "위치 권한 꺼짐 · 도시·지역 이름으로 검색할 수 있어요."
            }
        }
    }
    static let purposeKey = "NearbySearchPrecision"
    @Published private(set) var state: State = .checking
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private enum Phase { case reading, permission, precision }
    private var phase: Phase = .reading
    private var owner: UUID?
    private var manager: CLLocationManager?
    private var probe: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var servicesEnabled = false
    private let timeoutNanoseconds: UInt64

    init(timeoutNanoseconds: UInt64 = 30_000_000_000) {
        self.timeoutNanoseconds = timeoutNanoseconds
        super.init()
    }

    func refresh() { begin(request: false) }
    func improvePrecision() { begin(request: true) }

    func cancel() {
        owner = nil
        probe?.cancel(); probe = nil
        deadline?.cancel(); deadline = nil
        manager?.delegate = nil; manager = nil
        busy = false
    }

    private func begin(request: Bool) {
        guard !busy, UIApplication.shared.applicationState == .active else { return }
        let token = UUID(), source = CLLocationManager()
        owner = token; manager = source; phase = .reading; busy = true; message = nil
        deadline = Task { [weak self, timeoutNanoseconds] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            guard let self, self.owner == token else { return }
            self.finish(message: "권한 확인 시간이 지났어요. 아래 앱 설정에서 위치 권한을 확인해 주세요.")
        }
        probe = Task { [weak self] in
            let enabled = await Task.detached(priority: .utility) { CLLocationManager.locationServicesEnabled() }.value
            guard !Task.isCancelled, let self, self.owner == token, self.manager === source else { return }
            self.servicesEnabled = enabled
            self.update(source)
            guard request else { self.finish(); return }
            guard UIApplication.shared.applicationState == .active else { self.cancel(); return }
            guard enabled else {
                self.finish(message: "iPhone 설정 → 개인정보 보호 및 보안 → 위치 서비스에서 위치 서비스를 켜 주세요."); return
            }
            switch source.authorizationStatus {
            case .notDetermined:
                self.phase = .permission
                source.delegate = self
                guard self.owner == token else { return }
                source.requestWhenInUseAuthorization()
            case .authorizedAlways, .authorizedWhenInUse:
                guard source.accuracyAuthorization == .reducedAccuracy else { self.finish(); return }
                self.phase = .precision
                source.delegate = self
                guard self.owner == token else { return }
                source.requestTemporaryFullAccuracyAuthorization(withPurposeKey: Self.purposeKey) { [weak self] error in
                    let failed = error != nil
                    Task { @MainActor [weak self] in
                        guard let self, self.owner == token, self.phase == .precision else { return }
                        guard UIApplication.shared.applicationState != .background else { self.cancel(); return }
                        // A nil error means the prompt was displayed, not that precision was granted.
                        self.finish(message: failed ? "정확한 위치 요청을 완료하지 못했어요. 아래 앱 설정에서 확인해 주세요." : nil)
                    }
                }
            case .denied, .restricted:
                self.finish(message: "아래 앱 설정에서 위치 권한을 확인해 주세요. 기기 제한이 있으면 변경할 수 없어요.")
            @unknown default:
                self.finish(message: "아래 앱 설정에서 위치 권한을 확인해 주세요.")
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
        guard owner != nil, source === manager else { return }
        guard UIApplication.shared.applicationState != .background else { cancel(); return }
        update(source)
        switch phase {
        case .reading: break
        case .permission:
            if source.authorizationStatus != .notDetermined { finish() }
        case .precision:
            if state == .precise || source.authorizationStatus == .denied || source.authorizationStatus == .restricted { finish() }
        }
    }

    private func update(_ source: CLLocationManager) {
        guard servicesEnabled else { state = .unavailable; return }
        switch source.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            switch source.accuracyAuthorization {
            case .fullAccuracy: state = .precise
            case .reducedAccuracy: state = .approximate
            @unknown default: state = .unavailable
            }
        default: state = .unavailable
        }
    }

    private func finish(message: String? = nil) {
        if let manager { update(manager) }
        self.message = message
        cancel()
    }
}
