@preconcurrency import Contacts
import Foundation
import Combine
import UIKit

/// Permission preparation only: never enumerates contacts or starts a call/message.
@MainActor final class PhoneContactPermissionSettings: ObservableObject {
    enum State: Equatable {
        case checking, undecided, allowed, limited, denied, restricted, unknown
        var text: String {
            switch self {
            case .checking: return "확인 중"
            case .allowed: return "허용됨"
            case .limited: return "선택한 연락처만 허용됨"
            case .undecided, .denied: return "허용 필요"
            case .restricted: return "기기에서 접근 제한됨"
            case .unknown: return "앱 설정에서 확인 필요"
            }
        }
        var permitted: Bool { self == .allowed || self == .limited }
    }
    @Published private(set) var state: State = .checking
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private var owner: UUID?
    private var store: CNContactStore?
    private var deadline: Task<Void, Never>?
    private let timeoutNanoseconds: UInt64

    init(timeoutNanoseconds: UInt64 = 30_000_000_000) { self.timeoutNanoseconds = timeoutNanoseconds }

    func refresh() {
        guard !busy, UIApplication.shared.applicationState == .active else { return }
        readState(); message = nil
    }

    func request() {
        guard !busy, UIApplication.shared.applicationState == .active else { return }
        readState(); message = nil
        guard state == .undecided else {
            if !state.permitted { message = "아래 ‘앱 권한 관리’에서 연락처 권한을 확인해 주세요. 기기 제한이 있으면 변경할 수 없어요." }
            return
        }
        let token = UUID(), source = CNContactStore()
        owner = token; store = source; busy = true
        deadline = Task { [weak self, timeoutNanoseconds] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
            guard let self, self.owner == token else { return }
            self.readState()
            self.message = "권한 확인 시간이 지났어요. 아래 ‘앱 권한 관리’에서 확인해 주세요."
            self.cancel()
        }
        source.requestAccess(for: .contacts) { [weak self] _, error in
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.owner == token else { return }
                guard UIApplication.shared.applicationState != .background else { self.cancel(); return }
                // The returned Bool cannot distinguish full and limited access. Re-read OS facts.
                self.readState()
                if failed { self.message = "연락처 권한 요청을 완료하지 못했어요. 아래 ‘앱 권한 관리’에서 확인해 주세요." }
                self.cancel()
            }
        }
    }

    func cancel() {
        owner = nil; busy = false; store = nil
        deadline?.cancel(); deadline = nil
    }

    private func readState() {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *), status == .limited { state = .limited; return }
        switch status {
        case .authorized: state = .allowed
        case .notDetermined: state = .undecided
        case .denied: state = .denied
        case .restricted: state = .restricted
        default: state = .unknown
        }
    }
}
