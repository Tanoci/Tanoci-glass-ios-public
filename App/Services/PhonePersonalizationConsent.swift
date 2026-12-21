import Foundation
import Combine
import TanosiCore

@MainActor final class PhonePersonalizationConsent: ObservableObject {
    let personalization: PhoneHermesPersonalization
    private let flow: PersonalizationConsentFlow
    @Published private(set) var screen: PersonalizationConsentScreen = .loading
    @Published private(set) var busy = false
    @Published private(set) var failure: String?
    private var work: Task<Void,Never>?
    init(personalization supplied: PhoneHermesPersonalization? = nil, store: (any PersonalizationDecisionStoring)? = nil) {
        let personalization = supplied ?? PhoneHermesPersonalization(); self.personalization = personalization
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = PhoneUserProfileStore.shared.accountDataDirectory(
            root: support.appendingPathComponent("TANOCI/DeviceLocal", isDirectory: true))
        flow = PersonalizationConsentFlow(service: personalization.service,
            store: store ?? PersonalizationDecisionStore(directory: directory))
        flow.onChange = { [weak self] in self?.refresh() }
    }
    func load() async { await flow.load(); refresh() }
    func accept() { run { await $0.accept() } }
    func skip() { run { await $0.skip() } }
    private func run(_ operation: @escaping @MainActor (PersonalizationConsentFlow) async -> Void) {
        guard work == nil else { return }
        work = Task { [self] in await operation(flow); work = nil; refresh() }
    }
    private func refresh() { screen = flow.screen; busy = flow.busy; failure = flow.failure }
}
