import SwiftUI
import UIKit

/// Binds presentation to this SwiftUI window, never an arbitrary key window.
@MainActor struct PhoneCommunicationAnchor: UIViewControllerRepresentable {
    let communication: PhoneCommunicationUI
    func makeCoordinator() -> PhoneCommunicationUI { communication }
    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        communication.attach(controller)
        return controller
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) { communication.attach(controller) }
    static func dismantleUIViewController(_ controller: UIViewController, coordinator: PhoneCommunicationUI) { coordinator.detach(controller) }
}
