import Foundation
import Combine
import TanosiCore

@MainActor final class PhoneHermesPersonalization: ObservableObject {
    let service: HermesPersonalization
    let events: HermesFeatureEvents
    @Published private(set) var state: HermesPersonalizationState
    init(service supplied: HermesPersonalization? = nil) {
        let service = supplied ?? HermesPersonalization(store:PhoneHermesCredentials(),transport:PhoneHermesTransport())
        self.service = service; events = HermesFeatureEvents(service:service); state = service.state
        service.onChange = { [weak self] in guard let self else { return }; self.state = self.service.state }
    }
    func consentAndEnable() async { _ = try? await service.consentAndEnable() }
    func setEnabled(_ value: Bool, learnSearchDomains: Bool = false) async { _ = try? await service.setEnabled(value,learnSearchDomains:learnSearchDomains) }
    func refresh() async { _ = try? await service.refresh() }
    func delete() async { _ = try? await service.delete() }
    func interests(_ values: Set<String>) async { _ = try? await service.setConfirmedInterests(values) }
}
