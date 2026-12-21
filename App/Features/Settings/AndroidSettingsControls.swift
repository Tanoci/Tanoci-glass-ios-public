import SwiftUI

/// Source tokens: core/ui/DesignSystem.kt and SoftSurface.kt. Rendering needs device comparison.
struct AndroidSettingsButtonStyle: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric private var labelSize = 15.0
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: labelSize, weight: .semibold))
            .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.vertical, 10)
            .frame(minHeight: 40)
            .foregroundStyle(isEnabled ? (filled ? TanosiTheme.onPrimary : TanosiTheme.primary) : TanosiTheme.text.opacity(0.38))
            .background(filled ? (isEnabled ? TanosiTheme.primary : TanosiTheme.text.opacity(0.12)) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? .clear : (isEnabled ? TanosiTheme.outline : TanosiTheme.text.opacity(0.12)), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .frame(minHeight: 48).contentShape(Capsule())
    }
}
