@_exported import Foundation
@MainActor public class UIWindow { public init() {} }
@MainActor public class UIView { public var window: UIWindow? = UIWindow(); public init() {} }
@MainActor open class UIViewController: NSObject {
    public var viewIfLoaded: UIView? = UIView()
    public var presentedViewController: UIViewController?
    public weak var presentingViewController: UIViewController?
    public var isBeingDismissed = false, isBeingPresented = false, isModalInPresentation = false
    public var onPresent: ((UIViewController, @escaping () -> Void) -> Void)?
    public var onDismiss: ((@escaping () -> Void) -> Void)?
    public var presentations = 0, dismissals = 0
    public func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?) {
        presentations += 1
        let finish = { [self, controller] in self.presentedViewController = controller; controller.presentingViewController = self; completion?() }
        if let onPresent { onPresent(controller, finish) } else { finish() }
    }
    public func dismiss(animated: Bool, completion: (() -> Void)?) {
        dismissals += 1
        let finish = { [self] in self.presentingViewController?.presentedViewController = nil; self.presentingViewController = nil; completion?() }
        if let onDismiss { onDismiss(finish) } else { finish() }
    }
}
@MainActor public final class UIApplication {
    public enum State { case active, inactive, background }
    public struct OpenExternalURLOptionsKey: Hashable {}
    public static let shared = UIApplication()
    public var applicationState = State.active
    public var canOpen = true
    public var opened: [URL] = []
    public var onOpen: ((URL, @escaping (Bool) -> Void) -> Void)?
    public func canOpenURL(_ url: URL) -> Bool { canOpen }
    public func open(_ url: URL, options: [OpenExternalURLOptionsKey: Any], completionHandler: ((Bool) -> Void)?) {
        opened.append(url)
        if let onOpen { onOpen(url, completionHandler!) } else { completionHandler?(true) }
    }
    public func reset() { applicationState = .active; canOpen = true; opened = []; onOpen = nil }
}
