import Foundation
import Combine
import TanosiCore

/// Separate from location, personalization and memo/calendar write consent.
@MainActor final class PhonePerplexityConsent:ObservableObject {
    @Published private(set) var choice:PerplexitySearchConsent.Choice
    @Published private(set) var showingChoice=false
    @Published private(set) var saveFailed=false
    let gate:PerplexitySearchConsent
    private let defaults:UserDefaults,persist:(UserDefaults)->Bool
    private static let key="tanoci.perplexity-public-search.v1.choice"
    init(defaults:UserDefaults = .standard,persist:@escaping (UserDefaults)->Bool = {$0.synchronize()}) {
        self.defaults=defaults;self.persist=persist
        let stored=(defaults.string(forKey:Self.key)).flatMap(Int.init).flatMap(PerplexitySearchConsent.Choice.init(rawValue:)) ?? .undecided
        choice=stored;gate = .init(choice:stored)
    }
    func present(){saveFailed=false;showingChoice=true}
    func acknowledgeFailure(){saveFailed=false}
    /// Capture before asking. The Android disclosure promises permission only
    /// for the next request; this never replays the currently pending question.
    func admission(foreground:Bool)->PerplexitySearchConsent.Snapshot {
        let captured=gate.snapshot()
        if captured.choice == .undecided && foreground {showingChoice=true}
        return captured
    }
    func dismiss(){if showingChoice {choose(false)}}
    func choose(_ allow:Bool) {
        // Immediately retire any in-flight grant, before persistence can fail.
        gate.choose(.denied)
        let desired:PerplexitySearchConsent.Choice=allow ? .allowed : .denied
        defaults.set(String(desired.rawValue),forKey:Self.key)
        let saved=persist(defaults) && defaults.string(forKey:Self.key)==String(desired.rawValue)
        if saved {choice=desired;gate.choose(desired)}
        else {choice = .denied;defaults.set(String(choice.rawValue),forKey:Self.key);_ = persist(defaults)}
        saveFailed = !saved;showingChoice=false
    }
    static let disclosure="카카오 검색과 함께 공개 정보 검색어를 타노시 서버를 통해 Perplexity에 전송해 답변을 보완해요. Perplexity는 검색 입력·결과를 보관하거나 서비스 개선에 사용할 수 있어요. 개인 기억·대화 이력·연락처·보유 종목·GPS 좌표는 보내지 않아요. 동의하지 않아도 기존 검색은 사용할 수 있어요. 이 메뉴에서 언제든 끌 수 있어요. 허용은 다음 검색 요청부터 적용되며, 지금 진행 중인 질문을 자동으로 다시 보내지는 않아요."
}
