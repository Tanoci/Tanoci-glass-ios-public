import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

struct HomeFeature: Identifiable {
    let feature: AppFeature
    var title: String { feature.title }
    var icon: AndroidIcon { feature.icon }
    var id: AppFeature { feature }
    // DiscoveryScreen.homeFeatureCards after CustomerExperiencePolicy filtering.
    static let customerCards = AppFeature.homeCards.map { HomeFeature(feature: $0) }
}

@MainActor struct HomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var workspace: FeatureWorkspace
    let openSettings: () -> Void
    let openFeature: (AppFeature) -> Void
    @State private var showingGlassesConnection = false
    @State private var showingGuidedGlassesConnection = false
    /// #393: "연결 확인 중"이 오래 이어질 때만 할 일을 안내한다. 짧은 흔들림에는 아무것도 보이지 않는다.
    @State private var slowConnectionCheck = false
    /// #414: 데이터만 붙고 소리·마이크가 아직이어도 "연결 확인 중"이다.
    private var checkingConnection: Bool {
        !model.demoEnabled && model.live.display == .checking
    }
    @ScaledMetric(relativeTo: .subheadline) private var cardFont = 15.0
    /// #414: 데이터·소리·마이크가 모두 붙어야 "연결됨"이다.
    private var connected: Bool { !model.demoEnabled && model.live.display == .connected }
    private var connectionLabel: String {
        if connected { return "연결됨" }
        if model.live.display == .checking { return "연결 확인 중" }
        return "연결 안 됨"
    }
    private var battery: String {
        // 배터리는 데이터 연결만으로 읽으므로 소리·마이크 확인 중에도 보여 준다.
        guard !model.demoEnabled && model.live.phase == .connected else { return "배터리 정보 없음" }
        guard let information = model.live.information else { return "배터리 확인 중" }
        return "\(information.batteryPercent)%" + (information.charging ? " · 충전 중" : "")
    }
    var body: some View {
        ViewThatFits(in: .vertical) {
            homeContent(compact: false)
            homeContent(compact: true)
            // Large text can make even the compact layout taller than the screen; scroll so every card stays reachable.
            ScrollView { homeContent(compact: true) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { model.restoreGlassesConnection() }
        .task(id: checkingConnection) {
            slowConnectionCheck = false
            guard checkingConnection else { return }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, checkingConnection else { return }
            slowConnectionCheck = true
        }
        .sheet(isPresented: $showingGlassesConnection) {
            GlassesConnectionSheet(model: model)
        }
        .fullScreenCover(isPresented: $showingGuidedGlassesConnection) {
            GlassesConnectionSheet(model: model, startsGuide: true)
        }
    }
    private func homeContent(compact: Bool) -> some View {
        VStack(spacing: 10) {
                HStack {
                    Color.clear.frame(width: 48, height: 48)
                    Spacer()
                    Text("TANOCI").font(.system(size: 24, weight: .bold))
                    Spacer()
                    Button(action: openSettings) {
                        MaterialIcon(icon: .settings).frame(width: 24, height: 24)
                            .foregroundStyle(TanosiTheme.muted).frame(width: 48, height: 48)
                    }.accessibilityLabel("앱 설정")
                }
                Button {
                    if FeatureGuideSession.connectionGuideRequested || FeatureGuideSession.current?.route == .home {
                        showingGuidedGlassesConnection = true
                    } else {
                        showingGlassesConnection = true
                    }
                    model.restoreGlassesConnection()
                } label: {
                    VStack(spacing: 0) {
                        HStack {
                            Text(connectionLabel)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(connected ? .white : TanosiTheme.muted)
                                .padding(.horizontal, 11).padding(.vertical, 7)
                                .background(connected ? TanosiTheme.highlight : TanosiTheme.surfaceVariant, in: Capsule())
                            Spacer(minLength: 8)
                            HStack(spacing: 6) {
                                Text(battery).font(.system(size: 12, weight: .medium))
                                MaterialIcon(icon: .battery).frame(width: 18, height: 18)
                            }
                            .foregroundStyle(connected && model.live.information != nil ? TanosiTheme.highlight : TanosiTheme.muted)
                        }
                        if slowConnectionCheck && checkingConnection {
                            Text("안경을 휴대폰 가까이 두세요. 계속되면 안경 전원을 껐다가 켜 주세요.")
                                .font(.system(size: 12))
                                .foregroundStyle(TanosiTheme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }
                        GeometryReader { geometry in
                            ZStack {
                                Ellipse().fill(RadialGradient(colors: [TanosiTheme.outline.opacity(0.35), .clear],
                                                            center: .center, startRadius: 0, endRadius: geometry.size.width / 2))
                                    .frame(width: geometry.size.width, height: geometry.size.width)
                                    .scaleEffect(x: 1, y: (compact ? 118 : 146) / max(geometry.size.width, 1))
                                Image("walkon_glasses_front").resizable().scaledToFit().padding(.horizontal, 2)
                            }.frame(width: geometry.size.width, height: compact ? 118 : 146)
                        }.frame(height: compact ? 118 : 146).accessibilityLabel("TANOCI 스마트 안경 실제 제품")
                    }.padding(12)
                        .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("home-glasses")
                    .modifier(FeatureGuideTarget(route: .home))
                VStack(spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(HomeFeature.customerCards) { feature in homeCard(feature) }
                    }
                }
            }.padding(.horizontal, 18).padding(.vertical, 18)
    }
    private func homeCard(_ feature: HomeFeature) -> some View {
                        Button { openFeature(feature.feature) } label: {
                            Group {
                                if cardFont >= 19.5 {
                                    VStack(alignment: .leading, spacing: 9) { featureIcon(feature); featureTitle(feature) }
                                        .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                                } else {
                                    HStack(spacing: 10) { featureIcon(feature); featureTitle(feature); Spacer(minLength: 0) }
                                        .frame(maxWidth: .infinity, minHeight: 53, alignment: .leading)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 15)
                            .background(TanosiTheme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 22))
                            .overlay(RoundedRectangle(cornerRadius: 22).fill(LinearGradient(colors: [.white.opacity(0.025), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)))
                            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(TanosiTheme.outline.opacity(0.75), lineWidth: 1))
                        }.buttonStyle(.plain)
    }
    @ViewBuilder private func featureIcon(_ feature: HomeFeature) -> some View {
        if feature.feature == .music {
            Image(systemName: "music.note")
                .resizable().scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(TanosiTheme.text)
                .accessibilityHidden(true)
        } else if feature.feature == .timeMachine {
            Image(systemName: "clock")
                .resizable().scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(TanosiTheme.text)
                .accessibilityHidden(true)
        } else {
            (feature.feature == .overseasNavigation
                ? Image(systemName: "globe")
                : Image("ui_\(feature.feature.rawValue)"))
                .resizable().renderingMode(.template).scaledToFit()
                .frame(width: feature.feature == .overseasNavigation ? 22 : 26, height: feature.feature == .overseasNavigation ? 22 : 26)
                .foregroundStyle(TanosiTheme.text).frame(width: 26, height: 26)
        }
    }
    private func featureTitle(_ feature: HomeFeature) -> some View {
        Text(feature.title).font(.system(size: cardFont, weight: .semibold))
            .foregroundStyle(TanosiTheme.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}
