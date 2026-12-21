import Foundation

public enum PersonalizationConsentDecision: String, Sendable, CaseIterable {
    case undecided = "", acceptedPending = "accepted_pending", accepted, declined, priorInstallation = "prior_installation"
    public static func decode(_ raw: String) -> Self { Self(rawValue:raw).flatMap { $0 == .undecided ? nil : $0 } ?? .declined }
}
public enum PersonalizationConsentScreen: Sendable { case loading, ask, retry, ready }
public enum PersonalizationConsentPolicy {
    public static func screen(_ decision: PersonalizationConsentDecision?, paired: Bool, footprint: Bool, storageUnavailable: Bool) -> PersonalizationConsentScreen {
        guard let decision else { return .loading }
        switch decision {
        case .acceptedPending: return .retry
        case .undecided: return paired || footprint || storageUnavailable ? .ready : .ask
        default: return .ready
        }
    }
}
public protocol PersonalizationDecisionStoring: Sendable {
    func read() async -> PersonalizationConsentDecision
    func write(_ decision: PersonalizationConsentDecision) async -> Bool
}
/// Per-install choice, excluded from cloud/device backup on iOS. Unknown or
/// unreadable existing markers never become a fresh enrollment prompt.
public actor PersonalizationDecisionStore: PersonalizationDecisionStoring {
    private let directory: URL
    private var marker: URL { directory.appendingPathComponent("hermes-personalization-decision-v1") }
    public init(directory: URL) { self.directory = directory }
    public func read() -> PersonalizationConsentDecision {
        do {
            let handle = try FileHandle(forReadingFrom:marker); defer { try? handle.close() }
            guard let data = try handle.read(upToCount:64), let raw = String(data:data,encoding:.utf8) else { return .declined }
            return .decode(raw)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError,NSFileReadNoSuchFileError].contains(error.code) {
            return .undecided
        } catch { return .declined }
    }
    public func write(_ decision: PersonalizationConsentDecision) -> Bool {
        guard decision != .undecided else { return false }
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            #if os(iOS)
            var local = directory, values = URLResourceValues(); values.isExcludedFromBackup = true
            try local.setResourceValues(values)
            try Data(decision.rawValue.utf8).write(to:marker,options:[.atomic,.completeFileProtection])
            #else
            try Data(decision.rawValue.utf8).write(to:marker,options:.atomic)
            #endif
            return read() == decision
        } catch { return false }
    }
}

@MainActor public final class PersonalizationConsentFlow {
    private let service: HermesPersonalization, store: any PersonalizationDecisionStoring
    private var loading = false
    public private(set) var decision: PersonalizationConsentDecision?
    public private(set) var busy = false, failure: String?
    public var onChange: (@MainActor () -> Void)?
    public init(service: HermesPersonalization, store: any PersonalizationDecisionStoring) { self.service = service; self.store = store }
    public var screen: PersonalizationConsentScreen {
        PersonalizationConsentPolicy.screen(decision,paired:service.state.paired,footprint:service.hasPriorEnrollmentFootprint,storageUnavailable:service.state.storageUnavailable)
    }
    public func load() async {
        guard decision == nil, !loading else { return }; loading = true; defer { loading = false }
        let loaded = await store.read(); guard !Task.isCancelled else { return }
        if loaded == .undecided, service.hasPriorEnrollmentFootprint {
            _ = await store.write(.priorInstallation); decision = .priorInstallation
        } else { decision = loaded }
        onChange?()
    }
    public func accept() async {
        guard !busy, screen == .ask || screen == .retry else { return }
        let retry = screen == .retry; busy = true; failure = nil; onChange?()
        defer { busy = false; onChange?() }
        guard await store.write(.acceptedPending) else {
            failure = "이 기기의 동의 선택을 저장하지 못했어요. 저장 공간을 확인하고 다시 시도해 주세요."; return
        }
        decision = .acceptedPending; onChange?()
        do {
            try Task.checkCancellation()
            let enabled = try await service.foregroundWork {
                if retry, self.service.state.paired {
                    guard try await self.service.setEnabled(false) else {
                        self.failure = "서버의 이전 시도를 아직 정리하지 못했어요. 이 기기에서는 꺼져 있지만 서버 상태는 확인되지 않았습니다. 연결을 확인하고 다시 시도해 주세요."
                        return false
                    }
                }
                return try await self.service.consentAndEnable()
            }
            guard enabled, service.snapshot() != nil else {
                if failure == nil { failure = "연결 또는 활성화를 완료하지 못했어요. 이 기기에서는 꺼져 있지만 서버 상태는 확인되지 않았습니다. 인터넷 연결을 확인한 뒤 다시 시도하거나 지금은 사용하지 않을 수 있어요." }; return
            }
            if await store.write(.accepted) { decision = .accepted }
            else {
                _ = try await service.setEnabled(false)
                failure = "동의 선택을 이 기기에 저장하지 못했어요. 이 기기에서 개인화를 사용하지 않고 다시 확인합니다."
            }
        } catch {
            failure = "개인화 연결이 중단됐어요. 이전 시도를 다시 확인하거나 지금은 사용하지 않을 수 있어요."
        }
    }
    public func skip() async {
        guard !busy, screen == .ask || screen == .retry else { return }
        busy = true; failure = nil; onChange?(); defer { busy = false; onChange?() }
        do {
            if service.state.paired { _ = try await service.setEnabled(false) }
            try Task.checkCancellation()
            // A declined gate marker cannot compensate for a stale enabled
            // credential record: prove local OFF survives a process restart.
            guard service.localStopIsPersisted() else {
                failure = "개인화 중지를 저장하지 못했어요. 다시 시도해 주세요."; return
            }
            guard await store.write(.declined) else {
                failure = "사용 안 함 선택을 이 기기에 저장하지 못했어요. 저장 공간을 확인하고 다시 시도해 주세요."; return
            }
            decision = .declined
        } catch { failure = "개인화 중지를 저장하지 못했어요. 다시 시도해 주세요." }
    }
}

public enum PersonalizationConsentCopy {
    public static let paragraphs = [
        "동의하면 이 휴대폰 설치에 별도 서버 공간을 만들고 자동으로 켭니다. 사람 계정이나 다른 휴대폰과는 연결되지 않습니다.",
        "접수된 기능 요청 횟수와 직접 확인한 관심 분야만 암호화해 저장합니다. 서버는 이를 복호화해 처리하고, 관련 정보는 타노시 AI 서버의 답변에 참고로 쓰입니다. 횟수는 실제 기능 성공이나 취향·보유의 증거가 아닙니다.",
        "검색 분야는 휴대폰에서 스포츠·낚시·음악·GitHub로 분류해 분야별 횟수만 함께 저장합니다. 이 신호는 관심 후보이며, 질문 한 번으로 확정된 취미나 주식 보유를 판단하지 않습니다.",
        "이 개인화 기능은 대화 원문·음성·질문·사진·GPS 위치값·메일·연락처를 보내지 않습니다. 기존 AI 대화 기능에서 음성·질문·사진이 별도로 서버에 전송될 수 있는 것과는 구분됩니다.",
        "기능 횟수·관심 분야는 설치 자격 만료까지 최대 90일, 준비한 공개 자료는 최대 1시간 또는 원자료의 더 빠른 만료 시각까지 보관됩니다. 설정에서 끄거나 서버 기억 삭제를 요청할 수 있습니다.",
        "허용된 분야별 일부 공개 자료가 부족하거나 최신 확인이 필요하면 기존 실시간 검색을 사용합니다. 이 안내만 보거나 앞 화면을 건너뛰어도 연결·마이크·촬영은 시작되지 않습니다."
    ]
}
