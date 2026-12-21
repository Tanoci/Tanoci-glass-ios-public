import Combine
import TanosiCore

@MainActor final class DeviceConfirmationModel: ObservableObject {
    @Published private(set) var state: DeviceConfirmationState?
    let controller: DeviceActionConfirmation
    let writeConsent = PhoneToolWriteConsent()
    let publicSearchConsent = PhonePerplexityConsent()
    init(available: @escaping @MainActor () -> Bool = { false }) {
        controller = DeviceActionConfirmation(available:available)
        controller.onChange = { [weak self] in self?.state = $0 }
    }
}
