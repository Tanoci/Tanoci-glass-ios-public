import SwiftUI
import TanosiCore

/// All AI device actions share the same explicit, time limited user decision.
@MainActor struct DeviceActionConfirmationOverlay: View {
    @ObservedObject var model: DeviceConfirmationModel

    private var isAwaiting: Binding<Bool> {
        Binding(
            get: { model.state?.phase == .awaiting },
            set: { _ in }
        )
    }

    var body: some View {
        Group {
            if model.state?.phase == .executing {
                HStack(spacing: 10) {
                    ProgressView().tint(TanosiTheme.primary)
                    Text("작업을 실행하고 있어요.")
                }
                .font(.subheadline)
                .padding(16)
                .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .allowsHitTesting(false)
            } else {
                Color.clear.allowsHitTesting(false)
            }
        }
        .alert(isPresented: isAwaiting) {
            if let request = model.state {
                let detail = ([request.description] + request.details.map {
                    "\($0.label): \($0.value.isEmpty ? "(없음)" : $0.value)"
                }).joined(separator: "\n\n")
                return Alert(
                    title: Text(request.title),
                    message: Text(detail),
                    primaryButton: .destructive(Text("취소")) { model.controller.cancel(id: request.id) },
                    secondaryButton: .default(Text("허용")) { model.controller.confirm(id: request.id) }
                )
            } else {
                return Alert(title: Text("사용자 확인"), dismissButton: .cancel(Text("취소")))
            }
        }
    }
}
