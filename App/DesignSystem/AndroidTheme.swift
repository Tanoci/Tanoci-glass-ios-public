import SwiftUI

// Light neutral palette for the iOS app.
enum TanosiTheme {
    static let primary = Color(hex: 0x111111)
    static let primaryPressed = Color(hex: 0x333333)
    static let onPrimary = Color(hex: 0xFFFFFF)
    static let primarySoft = Color(hex: 0xE8E8EA)
    static let accent = Color(hex: 0x111111)
    static let highlight = Color(hex: 0xFF5A1F)
    static let accentSoft = Color(hex: 0xF0F0F1)
    static let background = Color(hex: 0xF5F5F5)
    static let surface = Color(hex: 0xFFFFFF)
    static let surfaceVariant = Color(hex: 0xE9E9EB)
    static let text = Color(hex: 0x111111)
    static let muted = Color(hex: 0x65656A)
    static let outline = Color(hex: 0xDEDEE0)
    static let shadowDark = Color(hex: 0xD4D4D6)
    static let shadowLight = Color(hex: 0xFFFFFF)
    static let danger = Color(hex: 0xB42318)
    static let alertAction = Color(hex: 0x111111)
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
}

struct TanosiPrimaryButtonStyle: ButtonStyle {
    var destructive = false
    var minHeight: CGFloat = 54
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold))
            .foregroundStyle(TanosiTheme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(destructive ? TanosiTheme.danger.opacity(configuration.isPressed ? 0.85 : 1) : configuration.isPressed ? TanosiTheme.primaryPressed : TanosiTheme.primary,
                        in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct TanosiAlertActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(configuration.role == .cancel ? Color.red : TanosiTheme.alertAction)
    }
}

extension View {
    func systemAlert<Actions: View, Message: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder message: @escaping () -> Message
    ) -> some View {
        overlay {
            Color.clear
                .alert(title, isPresented: isPresented, actions: { actions().buttonStyle(TanosiAlertActionStyle()) }, message: message)
                .tint(TanosiTheme.alertAction)
                .allowsHitTesting(false)
        }
    }

    func systemAlert<Actions: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        overlay {
            Color.clear
                .alert(title, isPresented: isPresented, actions: { actions().buttonStyle(TanosiAlertActionStyle()) })
                .tint(TanosiTheme.alertAction)
                .allowsHitTesting(false)
        }
    }

    func systemAlert<Data, Actions: View, Message: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting data: Data?,
        @ViewBuilder actions: @escaping (Data) -> Actions,
        @ViewBuilder message: @escaping (Data) -> Message
    ) -> some View {
        overlay {
            Color.clear
                .alert(title, isPresented: isPresented, presenting: data,
                       actions: { value in actions(value).buttonStyle(TanosiAlertActionStyle()) }, message: message)
                .tint(TanosiTheme.alertAction)
                .allowsHitTesting(false)
        }
    }
}
