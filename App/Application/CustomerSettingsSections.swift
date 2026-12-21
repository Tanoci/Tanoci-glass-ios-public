import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

/// Matches CustomerSettingsDetails: closed content has no view lifecycle and
/// therefore cannot issue refresh requests until the user opens it.
@MainActor struct CustomerSettingsDetails<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { expanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Text(title).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(TanosiTheme.muted)
                }
                .font(.subheadline)
                .foregroundStyle(TanosiTheme.text)
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "펼쳐짐" : "접힘")
            .accessibilityHint("두 번 탭하여 설정을 \(expanded ? "접습니다" : "펼칩니다")")
            if expanded {
                // #417: 펼친 내용도 항목 제목과 같은 왼쪽·오른쪽 여백(16)에 맞추고, 아래 구분선과 띄운다.
                VStack(alignment: .leading, spacing: 8) { content() }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }
}

@MainActor struct CustomerSettingsSection<Content: View>: View {
    let title: String
    let summary: String
    let expanded: Binding<Bool>?
    @ViewBuilder let content: () -> Content
    @State private var localExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, summary: String, expanded: Binding<Bool>? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.summary = summary
        self.expanded = expanded
        self.content = content
    }

    private var isExpanded: Bool { expanded?.wrappedValue ?? localExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    if let expanded { expanded.wrappedValue.toggle() }
                    else { localExpanded.toggle() }
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline)
                            .foregroundStyle(TanosiTheme.text)
                        Text(summary).font(.subheadline)
                            .foregroundStyle(TanosiTheme.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(TanosiTheme.muted)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(minHeight: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(summary)")
            .accessibilityValue(isExpanded ? "펼쳐짐" : "접힘")
            .accessibilityHint("두 번 탭하여 설정을 \(isExpanded ? "접습니다" : "펼칩니다")")
            if isExpanded {
                Rectangle().fill(TanosiTheme.outline).frame(height: 1).padding(.leading, 18)
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding(12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.bottom, 12)
    }
}

/// #417: Android 설정 "안경 연결" 칸처럼 상태 한 줄과 앱 안 안경 연결 화면 열기만 둔다.
/// 찾기·검색 결과·배터리 새로고침·사용 중지는 `GlassesConnectionSheet`에 모두 있다.
@MainActor struct SettingsGlassesPanel: View {
    @ObservedObject var model: AppModel
    @State private var showingConnection = false

    /// #414와 같은 기준: 데이터·소리·마이크가 모두 붙어야 "연결됨"이다.
    private var status: String {
        guard !model.demoEnabled else { return "연결 안 됨" }
        let battery = model.live.phase == .connected
            ? model.live.information.map { " · 배터리 \($0.batteryPercent)%" + ($0.charging ? " · 충전 중" : "") } ?? ""
            : ""
        switch model.live.display {
        case .connected: return "연결됨" + battery
        case .checking: return "연결 확인 중" + battery
        case .disconnected: return "연결 안 됨"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("안경").font(.system(size: 17, weight: .semibold))
            Text(status).font(.system(size: 14)).foregroundStyle(TanosiTheme.muted)
                .accessibilityIdentifier("settings-glasses-status")
            Button { showingConnection = true } label: {
                Text("안경 연결 화면 열기").frame(maxWidth: .infinity)
            }
            .buttonStyle(AndroidSettingsButtonStyle(filled: true))
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showingConnection) { GlassesConnectionSheet(model: model) }
    }
}

/// #417: Android `CustomerPrivacyNotice`. 꼭 알려야 할 것만 짧게, 자세한 내용은 개인정보 처리방침에 있다.
struct CustomerPrivacyNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            note("음성·질문·사진은 AI 서버로 전송돼요.")
            note("‘이게 뭐야’라고 물으면 안경 사진을 찍어 분석해요.")
            note("지도·길 안내·날씨에는 위치가 전송돼요.")
            // MET Norway 자료 이용 조건(CC BY 4.0)의 출처 표기. 앱 정보 칸에서 이리로 옮겼다.
            Link("날씨 자료: MET Norway", destination: URL(string: "https://www.met.no/en")!)
                .font(.system(size: 12)).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(TanosiTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// #417: Android 앱 업데이트 줄. App Store에 올라간 버전과 이 앱 버전을 비교해 색으로 보여 준다.
/// iOS는 앱이 직접 설치할 수 없으므로 새 버전이면 App Store 페이지를 연다.
@MainActor struct AppStoreUpdateRow: View {
    private enum Phase: Equatable { case checking, upToDate, available(String), failed }
    /// App Store의 TANOCI 앱 번호. 개발 빌드는 번들 ID가 다를 수 있어 번호로 조회한다.
    private static let appStoreID = "6821277244"
    private static let fallbackURL = URL(string: "https://apps.apple.com/kr/app/id6821277244")!
    @State private var phase: Phase = .checking
    @State private var storeURL = AppStoreUpdateRow.fallbackURL
    @Environment(\.openURL) private var openURL
    private var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("앱 업데이트").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 0)
                Text(badge.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(badge.color.opacity(0.12), in: Capsule())
            }
            if let detail {
                Text(detail).font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 앱 정보 칸을 펼칠 때마다 다시 조회하므로 "다시 확인" 버튼은 두지 않는다.
            if case .available = phase {
                Button { openURL(storeURL) } label: { Text("App Store에서 업데이트").frame(maxWidth: .infinity) }
                    .buttonStyle(AndroidSettingsButtonStyle(filled: true))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .task { await check() }
    }

    private static let green = Color(.sRGB, red: 27/255, green: 138/255, blue: 75/255)  // #1B8A4B
    private static let orange = Color(.sRGB, red: 226/255, green: 88/255, blue: 11/255)  // #E2580B
    private static let red = Color(.sRGB, red: 211/255, green: 47/255, blue: 47/255)  // #D32F2F
    private static let blue = Color(.sRGB, red: 31/255, green: 111/255, blue: 209/255)  // #1F6FD1

    private var badge: (title: String, color: Color) {
        switch phase {
        case .checking: return ("확인 중", Self.blue)
        case .upToDate: return ("최신 버전", Self.green)
        case .available: return ("새 버전 있음", Self.orange)
        case .failed: return ("확인 실패", Self.red)
        }
    }

    /// 상태는 오른쪽 색 표시로 보이므로, 글은 새 버전이 있을 때만 한 줄 둔다(현재 버전은 아래 TANOCI 줄에 있다).
    private var detail: String? {
        if case .available(let version) = phase { return "새 버전 \(version)이 나왔어요." }
        return nil
    }

    private func check() async {
        phase = .checking
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(Self.appStoreID)&country=kr") else { phase = .failed; return }
        struct Lookup: Decodable {
            struct Item: Decodable { let version: String; let trackViewUrl: String? }
            let results: [Item]
        }
        do {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.httpMethod = "GET"
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let item = try JSONDecoder().decode(Lookup.self, from: data).results.first else { phase = .failed; return }
            if let link = item.trackViewUrl.flatMap(URL.init(string:)) { storeURL = link }
            // 출시 직후에는 스토어 반영이 늦어 스토어가 더 낮을 수 있다. 앱 버전이 같거나 높으면 최신으로 본다.
            phase = Self.isNewer(item.version, than: current) ? .available(item.version) : .upToDate
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }

    static func isNewer(_ store: String, than app: String) -> Bool {
        let lhs = store.split(separator: ".").map { Int($0) ?? 0 }
        let rhs = app.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }
}
