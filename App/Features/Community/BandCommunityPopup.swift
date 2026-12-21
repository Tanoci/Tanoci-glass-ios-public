import FirebaseAuth
import SwiftUI
import UIKit

/// 앱 시작 안내 팝업(밴드 개설, 문의 방법)의 노출 규칙.
/// 앱을 새로 켤 때마다 보이고, `오늘 하루 안 보기`를 누른 날에는 보이지 않는다.
/// `오늘 하루 안 보기`는 계정마다 따로 저장해, 다른 계정으로 로그인하면 다시 보인다.
enum BandCommunityPopupPolicy {
    static let bandURL = URL(string: "https://www.band.us/band/105059004/intro")!
    static let kakaoChannelURL = URL(string: "https://pf.kakao.com/_xmVxgyn")!
    static let baseHiddenDayKey = "tanosi.band-popup.hidden-day.v2"

    static func hiddenDayKey(userID: String?) -> String {
        guard let userID, !userID.isEmpty else { return baseHiddenDayKey }
        return "\(baseHiddenDayKey).\(userID)"
    }

    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func shouldShow(userID: String?, defaults: UserDefaults = .standard, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        defaults.string(forKey: hiddenDayKey(userID: userID)) != dayString(now, calendar: calendar)
    }

    static func hideForToday(userID: String?, defaults: UserDefaults = .standard, now: Date = Date(), calendar: Calendar = .current) {
        defaults.set(dayString(now, calendar: calendar), forKey: hiddenDayKey(userID: userID))
    }
}

/// 같은 앱 실행 중에는 계정마다 한 번만 띄우기 위한 상태.
/// 백그라운드 복귀나 화면 재생성으로는 다시 띄우지 않지만, 다른 계정으로 로그인하면 그 계정에 한 번 띄운다.
@MainActor private enum BandCommunityPopupLaunchState {
    static var presentedAccounts: Set<String> = []
}

extension View {
    func bandCommunityPopup() -> some View { modifier(BandCommunityPopupModifier()) }
}

@MainActor private struct BandCommunityPopupModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    /// 팝업을 띄운 계정. `오늘 하루 안 보기`는 이 계정에 저장한다.
    @State private var accountID: String?

    func body(content: Content) -> some View {
        content
            .overlay {
                if visible {
                    BandCommunityPopupView(onClose: close, onHideToday: hideToday, onOpen: open)
                        .transition(.opacity)
                }
            }
            .task {
                let userID = Auth.auth().currentUser?.uid
                let account = userID ?? ""
                guard !BandCommunityPopupLaunchState.presentedAccounts.contains(account),
                      BandCommunityPopupPolicy.shouldShow(userID: userID) else { return }
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled, Auth.auth().currentUser?.uid == userID,
                      !BandCommunityPopupLaunchState.presentedAccounts.contains(account) else { return }
                BandCommunityPopupLaunchState.presentedAccounts.insert(account)
                accountID = userID
                setVisible(true)
            }
    }

    private func setVisible(_ value: Bool) {
        if reduceMotion { visible = value } else { withAnimation(.easeInOut(duration: 0.22)) { visible = value } }
    }

    private func close() { setVisible(false) }

    private func hideToday() {
        BandCommunityPopupPolicy.hideForToday(userID: accountID)
        setVisible(false)
    }

    private func open(_ url: URL) {
        setVisible(false)
        UIApplication.shared.open(url)
    }
}

/// 팝업에서 옆으로 넘기는 페이지. 순서대로 보인다(문의 방법이 첫 페이지).
private enum CommunityPopupPage: CaseIterable {
    case inquiry, band
}

@MainActor private struct BandCommunityPopupView: View {
    let onClose: () -> Void
    let onHideToday: () -> Void
    let onOpen: (URL) -> Void

    private static let pages = CommunityPopupPage.allCases
    /// 앞뒤에 복사본을 둔 순서: [마지막, 1, 2, …, 마지막, 첫째]. 끝에서 같은 방향으로 이어 넘기기 위한 것이다.
    private static let slots = [pages[pages.count - 1]] + pages + [pages[0]]
    private static let bannerAspectRatio: CGFloat = 1500.0 / 1125.0
    private static let buttonHeight: CGFloat = 54

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var slot = 1
    @State private var dragOffset: CGFloat = 0
    @State private var dragging = false
    @State private var pageWidth: CGFloat = 0
    /// 바뀔 때마다 3초 자동 넘김을 처음부터 다시 센다.
    @State private var autoAdvanceRun = 0

    private var currentPage: Int { (slot - 1 + Self.pages.count) % Self.pages.count }
    /// 읽는 도중 바뀌거나 움직임이 부담되지 않도록, VoiceOver·동작 줄이기에서는 자동으로 넘기지 않는다.
    private var autoAdvances: Bool { !voiceOverEnabled && !reduceMotion && Self.pages.count > 1 }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: 12) {
                closeButton
                card
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        // VoiceOver·동작 줄이기 설정이 바뀌어도 자동 넘김을 다시 판단한다.
        .task(id: "\(autoAdvanceRun)-\(autoAdvances)") {
            guard autoAdvances else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, !dragging else { continue }
                move(to: slot + 1)
            }
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(TanosiTheme.text)
                .frame(width: 40, height: 40)
                .background(Color.white, in: Circle())
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("닫기")
    }

    private var card: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                strip { banner(for: $0) }
                    .aspectRatio(Self.bannerAspectRatio, contentMode: .fit)
                pageDots
                    .padding(.top, 14)
                strip { actions(for: $0).padding(.horizontal, 16) }
                    .frame(height: Self.buttonHeight)
                    .padding(.top, 14)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { pageWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in pageWidth = width }
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(swipe)
            .accessibilityScrollAction { edge in
                switch edge {
                case .leading: move(to: slot - 1)
                case .trailing: move(to: slot + 1)
                default: break
                }
            }
            Button(action: onHideToday) {
                Text("오늘 하루 안 보기")
                    .font(.subheadline)
                    .foregroundStyle(TanosiTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .background(TanosiTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
    }

    /// 모든 페이지를 가로로 이어 붙이고, 현재 위치만큼 옮겨 보여 준다. 배너와 버튼이 같은 위치로 함께 움직인다.
    private func strip<Page: View>(@ViewBuilder _ page: @escaping (CommunityPopupPage) -> Page) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(Array(Self.slots.enumerated()), id: \.offset) { index, kind in
                    page(kind)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .accessibilityHidden(index != slot)
                }
            }
            .offset(x: -CGFloat(slot) * proxy.size.width + dragOffset)
        }
        .clipped()
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) || dragging else { return }
                dragging = true
                dragOffset = value.translation.width
            }
            .onEnded { value in
                guard dragging else { return }
                dragging = false
                let width = max(pageWidth, 1)
                let distance = value.translation.width
                let predicted = value.predictedEndTranslation.width
                if distance < -width * 0.25 || predicted < -width * 0.5 { move(to: slot + 1) }
                else if distance > width * 0.25 || predicted > width * 0.5 { move(to: slot - 1) }
                else { move(to: slot) }
                autoAdvanceRun += 1
            }
    }

    /// 다음(또는 이전) 위치로 미끄러지듯 옮긴다. 복사본에 닿으면 애니메이션 없이 실제 페이지로 바꾼다.
    private func move(to target: Int) {
        let target = min(max(target, 0), Self.slots.count - 1)
        guard !reduceMotion else {
            slot = target; dragOffset = 0; settleOnRealPage()
            return
        }
        withAnimation(.easeInOut(duration: 0.4)) {
            slot = target; dragOffset = 0
        } completion: {
            settleOnRealPage()
        }
    }

    private func settleOnRealPage() {
        guard !dragging else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            if slot >= Self.slots.count - 1 { slot = 1 }
            else if slot <= 0 { slot = Self.pages.count }
        }
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(Self.pages.indices, id: \.self) { index in
                Circle()
                    .fill(index == currentPage ? TanosiTheme.primary : TanosiTheme.muted.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(currentPage + 1)/\(Self.pages.count) 페이지")
    }

    @ViewBuilder private func banner(for page: CommunityPopupPage) -> some View {
        switch page {
        case .band:
            Button { onOpen(BandCommunityPopupPolicy.bandURL) } label: {
                Image("band_community_banner")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("타노시 밴드 개설. 궁금한 건 여기서 해결. 사용 문의, 기능 제안, 커뮤니티")
            .accessibilityHint("밴드로 이동합니다")
            .accessibilityAddTraits(.isLink)
        case .inquiry:
            Image("inquiry_channels_banner")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .accessibilityLabel("문의 방법. 문의 내용을 남겨주시면 확인 즉시 순차적으로 답변 및 해결해 드리겠습니다.")
                .overlay {
                    // 원본 이미지(1500×1125)에서 각 아이콘과 이름이 차지하는 영역만 누를 수 있다.
                    GeometryReader { proxy in
                        inquiryLink("카카오톡 채널", hint: "카카오톡 채널로 이동합니다",
                                    url: BandCommunityPopupPolicy.kakaoChannelURL,
                                    area: CGRect(x: 270, y: 560, width: 340, height: 380), in: proxy.size)
                        inquiryLink("타노시 밴드", hint: "밴드로 이동합니다",
                                    url: BandCommunityPopupPolicy.bandURL,
                                    area: CGRect(x: 890, y: 560, width: 340, height: 380), in: proxy.size)
                    }
                }
        }
    }

    /// 원본 이미지 좌표의 영역을 화면 크기에 맞춰 누를 수 있는 링크로 둔다.
    private func inquiryLink(_ label: String, hint: String, url: URL, area: CGRect, in size: CGSize) -> some View {
        let scale = size.width / 1500
        return Button { onOpen(url) } label: {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: area.width * scale, height: area.height * scale)
        .position(x: area.midX * scale, y: area.midY * scale)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isLink)
    }

    @ViewBuilder private func actions(for page: CommunityPopupPage) -> some View {
        switch page {
        case .band:
            linkButton("밴드 바로가기", chevron: true, url: BandCommunityPopupPolicy.bandURL, style: .primary)
        case .inquiry:
            HStack(spacing: 10) {
                linkButton("카카오톡 채널", chevron: false, url: BandCommunityPopupPolicy.kakaoChannelURL, style: .kakao)
                linkButton("밴드 바로가기", chevron: false, url: BandCommunityPopupPolicy.bandURL, style: .band)
            }
        }
    }

    /// 문의 방법 페이지의 버튼은 각 서비스 색을 따른다: 카카오톡은 노란 바탕에 검정 글자, 밴드는 초록 바탕에 흰 글자.
    /// 밴드 개설 페이지의 버튼은 앱 기본 검정 버튼이다.
    private enum LinkStyle {
        case kakao, band, primary
        var background: Color {
            switch self {
            case .kakao: Color(.sRGB, red: 254 / 255, green: 229 / 255, blue: 0, opacity: 1)   // #FEE500
            case .band: Color(.sRGB, red: 0, green: 199 / 255, blue: 60 / 255, opacity: 1)    // #00C73C
            case .primary: TanosiTheme.primary
            }
        }
        var foreground: Color {
            switch self {
            case .kakao: .black
            case .band: .white
            case .primary: TanosiTheme.onPrimary
            }
        }
    }

    private func linkButton(_ title: String, chevron: Bool, url: URL, style: LinkStyle) -> some View {
        Button { onOpen(url) } label: {
            HStack(spacing: 6) {
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                if chevron { Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)) }
            }
            .foregroundStyle(style.foreground)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(style.background, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
