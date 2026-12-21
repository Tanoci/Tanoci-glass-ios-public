import AVKit
import SwiftUI

/// The system owns route enumeration and selection; the app reads currentRoute.
struct TranslationRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = UIColor(TanosiTheme.primary)
        view.activeTintColor = UIColor(TanosiTheme.primary)
        view.accessibilityLabel = "안경 소리 출력 선택"
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Invisible route picker that opens the system output list when `request` changes.
/// `onDidEnd` reports the list closing (including when it is cancelled).
struct TranslationRoutePickerTrigger: UIViewRepresentable {
    let request: Int
    var onDidEnd: () -> Void = {}
    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var handled = 0
        var onDidEnd: () -> Void = {}
        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) { onDidEnd() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.isAccessibilityElement = false
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        context.coordinator.onDidEnd = onDidEnd
        guard request != context.coordinator.handled else { return }
        context.coordinator.handled = request
        guard request > 0 else { return }
        // AVRoutePickerView has no public API to present; press its inner button.
        DispatchQueue.main.async {
            (uiView.subviews.compactMap { $0 as? UIButton }.first)?.sendActions(for: .touchUpInside)
        }
    }
}

/// #432: Opens the system output list exactly once per call, without depending on a SwiftUI view's lifetime.
/// A picker is attached to the key window only while the list is open, and a second call while it is open is ignored.
@MainActor
enum TranslationRoutePickerPresenter {
    private final class Delegate: NSObject, AVRoutePickerViewDelegate {
        var onDidEnd: () -> Void = {}
        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            // UIKit calls this on the main thread.
            MainActor.assumeIsolated {
                routePickerView.removeFromSuperview()
                TranslationRoutePickerPresenter.picker = nil
                onDidEnd()
            }
        }
    }

    private static var picker: AVRoutePickerView?
    private static let delegate = Delegate()

    static func present(onDidEnd: @escaping () -> Void = {}) {
        guard picker == nil,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let view = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        view.prioritizesVideoDevices = false
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        delegate.onDidEnd = onDidEnd
        view.delegate = delegate
        window.addSubview(view)
        view.layoutIfNeeded()
        guard let button = firstButton(in: view) else {
            view.removeFromSuperview()
            return
        }
        picker = view
        button.sendActions(for: .touchUpInside)
        // If the list never reports closing, do not block later requests forever.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if picker === view {
                view.removeFromSuperview()
                picker = nil
            }
        }
    }

    private static func firstButton(in view: UIView) -> UIButton? {
        for sub in view.subviews {
            if let button = sub as? UIButton { return button }
            if let button = firstButton(in: sub) { return button }
        }
        return nil
    }
}
