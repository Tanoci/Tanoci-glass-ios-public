import SwiftUI
import TanosiCore

struct FeatureScroll<Content: View>: View {
    let title: String
    var minimumHeight: CGFloat = 0
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !title.isEmpty {
                    Text(title).font(.system(size: 26, weight: .bold)).padding(.bottom, 8)
                }
                content()
            }.frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 24)
        }
    }
}
struct FeaturePanel<Content: View>: View {
    var background: Color = TanosiTheme.surface
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background { TanosiRaisedSurface(fill: background) }
    }
}
/// Android SoftSurface.keiRaised geometry. Platform blur/rendering still needs
/// screenshot comparison; shadows apply to the surface, never to its text.
struct TanosiRaisedSurface: View {
    var fill: Color = TanosiTheme.surface
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24).fill(fill)
                .shadow(color: TanosiTheme.shadowDark, radius: 20, x: 8, y: 8)
            RoundedRectangle(cornerRadius: 24).fill(fill)
                .shadow(color: TanosiTheme.shadowLight, radius: 20, x: -8, y: -8)
            RoundedRectangle(cornerRadius: 24).fill(fill)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
struct FeatureCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 14)).foregroundStyle(TanosiTheme.muted).fixedSize(horizontal: false, vertical: true) }
}
struct FeatureChoice: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 24).padding(12)
                .foregroundStyle(selected ? TanosiTheme.primary : TanosiTheme.text)
                .background(selected ? TanosiTheme.primarySoft : TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? TanosiTheme.primary : .clear, lineWidth: 2))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

