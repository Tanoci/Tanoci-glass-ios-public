import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

@MainActor struct PrimaryTabBar: View {
    @ObservedObject var workspace: FeatureWorkspace
    private let tabs: [(String, AndroidIcon)] = [("홈", .home), ("AI 대화", .assistant), ("카메라", .camera), ("설정", .settings)]

    var body: some View {
        // Hidden on the live interpretation screen: its stop button sits right above the bar, and a tap on
        // 홈 while the phone is held out to the partner would leave the screen and end the interpretation.
        // Shown with the time machine on: it keeps running on other screens (#392).
        if !(workspace.navigation.current == .translation && workspace.translationSessionOpen) {
        HStack(spacing: 0) {
            ForEach(tabs.indices, id: \.self) { index in
                let isSelected = workspace.navigation.current.primaryTab == AppFeature.primaryTabs[index]
                Button {
                    workspace.open(AppFeature.primaryTabs[index])
                } label: {
                    VStack(spacing: 6) {
                        MaterialIcon(icon: tabs[index].1).fill(isSelected ? TanosiTheme.primary : TanosiTheme.muted).frame(width: 24, height: 24)
                        Text(tabs[index].0).font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .foregroundStyle(isSelected ? TanosiTheme.primary : TanosiTheme.muted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab-\(index)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        }
    }
}
