import SwiftUI
import UIKit

/// Which assistant the AI 대화 tab opens: TANOCI AI (built-in), or the user's own Claude, ChatGPT or Gemini through the TANOCI connector.
enum AIAssistantChoice: String {
    case tanoci, claude, chatgpt, gemini

    /// The connector this choice opens, for Claude, ChatGPT and Gemini.
    var connector: AIConnectorService? {
        switch self {
        case .tanoci: return nil
        case .claude: return .claude
        case .chatgpt: return .chatgpt
        case .gemini: return .gemini
        }
    }

    /// The choice that opens a connector's screen.
    init(connector: AIConnectorService) {
        switch connector {
        case .claude: self = .claude
        case .chatgpt: self = .chatgpt
        case .gemini: self = .gemini
        }
    }

    private static let key = "tanoci.ai-assistant-choice.v1"
    @MainActor static var saved: AIAssistantChoice? {
        UserDefaults.standard.string(forKey: PhoneUserProfileStore.shared.accountScopedKey(key)).flatMap(Self.init(rawValue:))
    }
    @MainActor static func save(_ choice: AIAssistantChoice?) {
        let key = PhoneUserProfileStore.shared.accountScopedKey(key)
        if let choice { UserDefaults.standard.set(choice.rawValue, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
}

/// What the connection screen shows for each service: names, colors, logos and links. Everything else is shared.
extension AIConnectorService {
    /// Step numbers, links, the switch and the linked dot: Claude's brand orange (#D97757), a bright ChatGPT mint (#14BF96),
    /// Gemini blue (#3279F9).
    var accent: Color {
        switch self {
        case .claude: return Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
        case .chatgpt: return Color(red: 20 / 255, green: 191 / 255, blue: 150 / 255)
        case .gemini: return Color(red: 50 / 255, green: 121 / 255, blue: 249 / 255)
        }
    }
    /// The big button and the 요청 받기 switch: orange for Claude, black for ChatGPT (as on the AI 선택 button), blue for Gemini.
    /// Gemini's big button is white with blue text and a gradient outline (`buttonBackground`); its switch stays blue.
    var buttonColor: Color { self == .chatgpt ? .black : accent }
    /// The BETA badge text and outline: the same as the button, blue text in a gradient outline for Gemini.
    var badgeColor: Color { buttonColor }

    /// Gemini's colors around its mark: red at the top, blue on the right, green at the bottom, yellow on the left.
    static let geminiGradient = AngularGradient(
        gradient: Gradient(colors: [Color(red: 234 / 255, green: 67 / 255, blue: 53 / 255), Color(red: 66 / 255, green: 133 / 255, blue: 244 / 255),
                                    Color(red: 52 / 255, green: 168 / 255, blue: 83 / 255), Color(red: 251 / 255, green: 188 / 255, blue: 4 / 255),
                                    Color(red: 234 / 255, green: 67 / 255, blue: 53 / 255)]),
        center: .center, startAngle: .degrees(-90), endAngle: .degrees(270))
    /// Text and marks on the big button: white on a filled button, blue on Gemini's white one.
    var buttonForeground: Color { self == .gemini ? accent : .white }
    /// The big button's background: filled with the button color, or white with a gradient outline for Gemini.
    @ViewBuilder func buttonBackground<S: InsettableShape>(_ shape: S, lineWidth: CGFloat = 2) -> some View {
        if self == .gemini {
            shape.fill(.white).overlay(shape.strokeBorder(Self.geminiGradient, lineWidth: lineWidth))
        } else {
            shape.fill(buttonColor)
        }
    }
    /// The BETA badge outline: the badge color, or the gradient for Gemini.
    @ViewBuilder var badgeOutline: some View {
        if self == .gemini {
            Capsule().strokeBorder(Self.geminiGradient, lineWidth: 1.2)
        } else {
            Capsule().stroke(badgeColor, lineWidth: 1.2)
        }
    }
    /// The "연결됨" dot: system green for Claude (unchanged), the service's own color for the others.
    var linkedColor: Color { self == .claude ? .green : accent }
    /// Where the user adds the TANOCI connector. ChatGPT adds custom MCP servers on the web, under Plugins (checked 2026-11-25);
    /// Gemini in 맞춤설정 → 커넥터, where ＋ 맞춤 adds it (gemini.google.com/customize/connectors, checked 2026-12-21, #438).
    var connectorSettingsURL: String {
        switch self {
        case .claude: return "https://claude.ai/settings/connectors"
        case .chatgpt: return "https://chatgpt.com/plugins"
        case .gemini: return "https://gemini.google.com/customize/connectors"
        }
    }
    /// Opens a new conversation once linked.
    var newChatURL: String {
        switch self {
        case .claude: return "https://claude.ai/new"
        case .chatgpt: return "https://chatgpt.com/"
        case .gemini: return "https://gemini.google.com/app"
        }
    }
    var addStepTitle: String {
        switch self {
        case .claude: return "Claude 설정 → 커넥터 → ＋에 붙여 넣기"
        case .chatgpt: return "웹 ChatGPT 플러그인 → ＋에 붙여 넣기"
        case .gemini: return "Gemini 맞춤설정 → 커넥터 → ＋ 맞춤에 붙여 넣기"
        }
    }
    var openSettingsLabel: String {
        switch self {
        case .claude: return "Claude 커넥터 열기"
        case .chatgpt: return "웹에서 플러그인 열기"
        case .gemini: return "Gemini 커넥터 열기"
        }
    }
    /// ChatGPT adds custom MCP servers on the web only. Its links opened normally go to its iPhone app (universal
    /// link), so its setup links open in the Safari app instead.
    var setupOpensInBrowser: Bool { self == .chatgpt }
    /// A condition the user must meet before connecting, shown under the steps.
    /// Short lines under the step, one fact each: which menu to pick, and who can add it.
    var requirement: String {
        switch self {
        case .claude:
            return "이름은 TANOCI로 정하세요."
        case .chatgpt:
            return "＋에서 Add custom MCP server를 고르고, 이름은 타노시 TANOCI로 정하세요. 음성 대화에서 \"타노시\"라고 부르면 알아들어요.\nChatGPT 앱에서는 추가할 수 없어요. 컴퓨터 브라우저를 권장해요.\nBusiness 이상 요금제가 필요해요."
        case .gemini:
            return "MCP 서버에 연결 창의 MCP 서버 URL에 붙여 넣고 다음을 누르세요.\n클라이언트 ID와 비밀번호는 비워 두세요."
        }
    }

    // MARK: Reconnecting
    // The connector stays in the AI app after an unlink (a ChatGPT plugin cannot even be made twice), so a user who
    // connected before only opens it and enters a new code.

    var reconnectStepTitle: String {
        switch self {
        case .claude: return "Claude 커넥터에서 TANOCI 열기"
        case .chatgpt: return "ChatGPT 플러그인에서 TANOCI 열기"
        case .gemini: return "Gemini 커넥터에서 TANOCI 열기"
        }
    }
    var reconnectHint: String {
        switch self {
        case .claude: return "새로 추가하지 말고, 전에 추가한 TANOCI에서 연결을 누르세요."
        case .chatgpt: return "새로 만들지 말고, 전에 만든 TANOCI(타노시)를 열어 연결을 누르세요."
        case .gemini: return "새로 추가하지 말고, Gemini 맞춤설정 → 커넥터의 TANOCI에서 연결을 누르세요."
        }
    }
    var reconnectLabel: String {
        switch self {
        case .claude: return "Claude 커넥터 열기"
        case .chatgpt: return "ChatGPT 플러그인 열기"
        case .gemini: return "Gemini 커넥터 열기"
        }
    }
    /// Reconnecting works where the connector is listed, the AI app included, so this link opens the usual way.
    var reconnectURL: String { connectorSettingsURL }
    var unlinkNote: String {
        switch self {
        case .claude: return "Claude의 TANOCI 커넥터는 남아 있어요. 다시 쓸 때는 새로 추가하지 말고 연결만 다시 하세요."
        case .chatgpt: return "ChatGPT의 TANOCI 플러그인은 남아 있어요. 다시 쓸 때는 새로 만들지 말고 연결만 다시 하세요."
        case .gemini: return "Gemini의 TANOCI 커넥터는 남아 있어요. 다시 쓸 때는 새로 추가하지 말고 연결만 다시 하세요."
        }
    }

    /// ChatGPT keeps the TANOCI tool list it read when the plugin was made, so new TANOCI tools (such as getting a
    /// result after tapping a notification) reach it only after the user refreshes the plugin (#442).
    var refreshNote: String? {
        self == .chatgpt ? "음성 대화에서는 \"타노시로 ○○ 해 줘\"처럼 타노시를 불러 주세요. 기능을 실행하기 전 화면에 승인 버튼이 뜨면 눌러 주세요.\nTANOCI가 업데이트되면 웹 ChatGPT 플러그인 → TANOCI에서 새로고침을 눌러 주세요. 새 기능을 ChatGPT가 알게 돼요." : nil
    }

    /// Gemini's mark in its own colors (`gemini_mark`).
    static var geminiMark: Image { Image("gemini_mark").renderingMode(.original) }

    /// The mark in the AI menus: Claude's and Gemini's in their own colours, ChatGPT's tinted like the menu text.
    var menuMark: UIImage {
        switch self {
        case .claude: return (UIImage(named: "claude_mark") ?? UIImage()).withRenderingMode(.alwaysOriginal)
        case .chatgpt: return (UIImage(named: "chatgpt_mark") ?? UIImage()).withRenderingMode(.alwaysTemplate)
        case .gemini:
            // The asset is a 447px picture: drawn at menu-icon size so the menu does not show it at full size.
            guard let mark = UIImage(named: "gemini_mark") else { return UIImage() }
            let size = CGSize(width: 22, height: 22)
            return UIGraphicsImageRenderer(size: size).image { _ in mark.draw(in: CGRect(origin: .zero, size: size)) }
                .withRenderingMode(.alwaysOriginal)
        }
    }

    /// The mark on the big button: white on a filled button, Gemini's own colors on its white one.
    @ViewBuilder func buttonMark(size: CGFloat) -> some View {
        switch self {
        case .claude:
            Image("claude_mark_white").resizable().scaledToFit().frame(width: size, height: size)
        case .chatgpt:
            Image("chatgpt_mark").resizable().renderingMode(.template).scaledToFit().frame(width: size, height: size)
                .foregroundStyle(.white)
        case .gemini:
            Self.geminiMark.resizable().scaledToFit().frame(width: size, height: size)
        }
    }

    /// The logo at the top of the connection screen (mark and name), 34pt tall like Claude's.
    /// ChatGPT's and Gemini's are the mark with the name beside it, so they stay sharp at any size.
    @ViewBuilder var heroLogo: some View {
        switch self {
        case .claude:
            Image("claude_logo").resizable().scaledToFit().frame(height: 34)
        case .chatgpt:
            // The name is set larger than the mark, as in the ChatGPT wordmark.
            HStack(spacing: 8) {
                Image("chatgpt_mark").resizable().renderingMode(.template).scaledToFit().frame(width: 30, height: 30)
                Text("ChatGPT").font(.system(size: 36, weight: .bold)).tracking(-0.4)
            }
            .foregroundStyle(.black)
            .frame(height: 40)
        case .gemini:
            HStack(spacing: 8) {
                Self.geminiMark.resizable().scaledToFit().frame(width: 30, height: 30)
                Text("Gemini").font(.system(size: 36, weight: .bold)).tracking(-0.4).foregroundStyle(.black)
            }
            .frame(height: 40)
        }
    }
}

/// First screen of the AI 대화 tab: TANOCI AI, or the user's own ChatGPT, Claude or Gemini.
/// Colors and sizes follow the `AIChoice` design ("첫 진입 · AI 선택").
struct AIAssistantChoiceView: View {
    let useTanoci: () -> Void
    let connectChatGPT: () -> Void
    let connectClaude: () -> Void
    let connectGemini: () -> Void

    /// TANOCI AI accent orange (#FF5A1F).
    private let tanociOrange = Color(red: 1, green: 90 / 255, blue: 31 / 255)
    /// Claude's brand orange (#D97757).
    private let claudeOrange = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
    /// Outline of the TANOCI AI button (#E5E5EA), lighter than the design's #CDCDD2 at the user's request.
    private let tanociOutline = Color(red: 229 / 255, green: 229 / 255, blue: 234 / 255)

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 14) {
                Text("TANOCI")
                    .font(.system(size: 34, weight: .black))
                    .tracking(-1)
                Text("어떤 AI와 대화할까요?")
                    .font(.system(size: 22, weight: .bold))
                Text("TANOCI AI를 쓰거나,\n내 ChatGPT·Claude·Gemini에 연결할 수 있어요.")
                    .font(.system(size: 15))
                    .foregroundStyle(TanosiTheme.muted)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(TanosiTheme.text)
            .padding(.horizontal, 24)
            Spacer()
            VStack(spacing: 10) {
                Button(action: useTanoci) {
                    choiceLabel("TANOCI AI 사용하기", weight: .bold) {
                        Image(systemName: "sparkles").font(.system(size: 20, weight: .semibold))
                    }
                    .foregroundStyle(tanociOrange)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tanociOutline, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ai-choice-tanoci")
                Button(action: connectChatGPT) {
                    choiceLabel("ChatGPT 연결하기", weight: .medium) {
                        Image("chatgpt_mark").resizable().renderingMode(.template).scaledToFit()
                            .frame(width: 22, height: 22)
                    }
                    .foregroundStyle(.white)
                    .background(.black, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ai-choice-chatgpt")
                Button(action: connectClaude) {
                    choiceLabel("Claude 연결하기", weight: .medium) {
                        Image("claude_mark_white").resizable().scaledToFit()
                            .frame(width: 22, height: 22)
                    }
                    .foregroundStyle(.white)
                    .background(claudeOrange, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ai-choice-claude")
                Button(action: connectGemini) {
                    // White with blue text and Gemini's gradient as the outline.
                    choiceLabel("Gemini 연결하기", weight: .medium) {
                        AIConnectorService.geminiMark.resizable().scaledToFit()
                            .frame(width: 22, height: 22)
                    }
                    .foregroundStyle(AIConnectorService.gemini.buttonForeground)
                    .background { AIConnectorService.gemini.buttonBackground(RoundedRectangle(cornerRadius: 16)) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ai-choice-gemini")
            }
            .frame(maxWidth: 440)
            .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(20), step: "choices"))
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TanosiTheme.background)
    }

    /// Icon + title, 56pt tall and full width, as in the design.
    private func choiceLabel<Icon: View>(_ title: String, weight: Font.Weight, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 12) {
            icon().accessibilityHidden(true)
            Text(title).font(.system(size: 18, weight: weight)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 56)
    }
}

/// Claude·ChatGPT·Gemini 연결 화면: connect, show the 6-digit code, and control whether that service's requests are accepted.
/// Every service uses this screen; only names, colors, logos and links differ (`AIConnectorService`).
struct ClaudeConnectView: View {
    let service: AIConnectorService
    @ObservedObject var bridge: ClaudeBridgeClient
    let useTanoci: () -> Void
    /// Opens another service's connection screen (Claude, ChatGPT, Gemini).
    let useOther: (AIConnectorService) -> Void
    @Environment(\.openURL) private var openURL
    @State private var copied: String?
    @State private var confirmUnlink = false
    @Environment(\.scenePhase) private var scenePhase

    private var accent: Color { service.accent }
    private var name: String { service.name }
    private var linked: Bool { bridge.linked(service) }
    /// The user chose to set the connector up from the start (they removed it from the AI app).
    @State private var fullSetup = false
    /// Connected before and not linked now: only reconnect the existing connector.
    private var reconnecting: Bool { !linked && bridge.wasLinkedBefore(service) && !fullSetup }
    /// The guide step id for this service ("claude-steps", "chatgpt-steps", "gemini-steps").
    private func guideStep(_ step: String) -> String { "\(service.rawValue)-\(step)" }
    private var acceptingBinding: Binding<Bool> {
        Binding(get: { bridge.accepts(service) }, set: { bridge.setAccepts(service, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    hero
                    if !bridge.isConfigured {
                        Text("연결 서버가 아직 준비되지 않았어요.").font(.system(size: 15)).foregroundStyle(TanosiTheme.muted)
                    } else if linked {
                        examples
                            .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: guideStep("examples")))
                    } else {
                        if reconnecting { reconnectSteps } else { steps }
                    }
                    requestsToggle
                }
                .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            // No scrolling or bounce while everything fits; scrolls only when it truly does not (large text sizes).
            .scrollBounceBehavior(.basedOnSize)
            primaryButton
        }
        .foregroundStyle(TanosiTheme.text)
        .background(TanosiTheme.background)
        .overlay(alignment: .bottom) { copiedToast }
        .task { bridge.resume() }
        // Ask here, on screen, for what requests from the AI app need while TANOCI is in the background.
        .task(id: linked) { if linked { await bridge.preparePermissions() } }
        .onAppear {
            ConversationGuideState.shared.connectorLinked = linked
            ConversationGuideState.shared.connectorReconnecting = reconnecting
        }
        .onChange(of: linked) { _, linked in
            ConversationGuideState.shared.connectorLinked = linked
            // A connector set up from the start is the existing one from now on: after an unlink, reconnect it.
            if linked { fullSetup = false }
        }
        .onChange(of: reconnecting) { _, value in ConversationGuideState.shared.connectorReconnecting = value }
        // The code is dropped when the other service links; a nil code restarts this, so the screen gets a new one.
        .task(id: "\(service.rawValue)-\(linked)-\(bridge.pairingCode == nil)-\(bridge.pairingExpiresAt?.timeIntervalSince1970 ?? 0)") { await keepPairingCode() }
        .animation(.easeInOut(duration: 0.25), value: linked)
        .animation(.easeInOut(duration: 0.2), value: copied)
        .confirmationDialog("\(name) 연결을 해제할까요?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("연결 해제", role: .destructive) { Task { await bridge.unlink(service) } }
        } message: {
            Text(service.unlinkNote)
        }
    }

    // MARK: Top

    private var topBar: some View {
        HStack {
            Spacer()
            Menu {
                Button { useTanoci() } label: { Label("TANOCI AI 연결하기", systemImage: "sparkles") }
                ForEach(AIConnectorService.allCases.filter { $0 != service }, id: \.self) { other in
                    Button { useOther(other) } label: {
                        Label { Text("\(other.name) 연결하기") } icon: {
                            // Original colours for Claude's mark; menus tint custom images unless the UIImage opts out.
                            Image(uiImage: other.menuMark)
                        }
                    }
                }
                if linked {
                    Button(role: .destructive) { confirmUnlink = true } label: { Label("연결 해제", systemImage: "link.badge.minus") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("메뉴")
        }
        .padding(.horizontal, 12).padding(.top, 4)
    }

    private var status: (text: String, color: Color) {
        if !linked { return ("연결 전", Color(.systemGray3)) }
        if !bridge.accepts(service) { return ("일시 중지", .orange) }
        return bridge.serverOnline ? ("연결됨", service.linkedColor) : ("다시 연결 중", .orange)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("BETA")
                .font(.system(size: 12, weight: .bold)).tracking(1.2).foregroundStyle(service.badgeColor)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .overlay(service.badgeOutline)
                .accessibilityLabel("베타")
            service.heroLogo
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
            HStack(spacing: 8) {
                Circle().fill(status.color).frame(width: 9, height: 9)
                Text(status.text).font(.system(size: 15, weight: .semibold))
            }
            Text(linked ? "\(name)에게 말하면\nTANOCI가 바로 실행해요" : "내 \(name)에서\nTANOCI를 써 보세요")
                .font(.system(size: 30, weight: .bold)).tracking(-0.6).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    // MARK: Linked

    private let prompts = ["안경으로 앞에 뭐 있는지 봐줘", "서울역까지 걸어가는 길 알려줘", "내일 3시에 회의 넣어줘", "10분 타이머 맞춰줘"]

    private var examples: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("이렇게 말해 보세요").font(.system(size: 13, weight: .semibold)).foregroundStyle(TanosiTheme.muted)
            ForEach(prompts, id: \.self) { prompt in
                Button { copy(prompt) } label: {
                    Text(prompt).font(.system(size: 18, weight: .medium)).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("눌러서 복사")
            }
            if let note = service.refreshNote {
                Text(note).font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Setup

    private var steps: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 26) {
                step(1, "주소 복사") {
                    if let url = bridge.connectorURL {
                        Button { copy(url) } label: {
                            HStack(spacing: 6) {
                                Text(url).font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(TanosiTheme.muted)
                                Image(systemName: copied == url ? "checkmark" : "doc.on.doc").font(.system(size: 13, weight: .semibold))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                step(2, service.addStepTitle) {
                    VStack(alignment: .leading, spacing: 6) {
                        Button(service.openSettingsLabel) {
                            openSetup(service.connectorSettingsURL)
                        }
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
                        Text(service.requirement).font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: guideStep("steps")))
            step(3, "연결 창에 코드 입력") { code }
                .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: guideStep("code")))
        }
    }

    /// Steps for a user who connected before: open the connector they already have, then enter a new code.
    private var reconnectSteps: some View {
        VStack(alignment: .leading, spacing: 26) {
            step(1, service.reconnectStepTitle) {
                VStack(alignment: .leading, spacing: 6) {
                    Button(service.reconnectLabel) { if let url = URL(string: service.reconnectURL) { openURL(url) } }
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
                    Text(service.reconnectHint).font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("TANOCI를 지웠다면 처음부터 연결하기") { withAnimation(.easeInOut(duration: 0.2)) { fullSetup = true } }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(TanosiTheme.muted).underline()
                }
            }
            .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: guideStep("steps")))
            step(2, "연결 창에 코드 입력") { code }
                .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(12), step: guideStep("code")))
        }
    }

    @ViewBuilder private var code: some View {
        switch bridge.phase {
        case .registering:
            ProgressView()
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.system(size: 14)).foregroundStyle(.red)
                Button("다시 시도") { Task { await bridge.connect() } }.font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
            }
        default:
            if let value = bridge.pairingCode, let expires = bridge.pairingExpiresAt, expires > Date() {
                HStack(alignment: .center, spacing: 12) {
                    // Tap the code to copy it.
                    Button { copy(value) } label: {
                        Text(value).font(.system(size: 40, weight: .bold, design: .rounded)).tracking(8).monospacedDigit()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("연결 코드 \(value.map(String.init).joined(separator: " "))")
                    .accessibilityHint("눌러서 복사")
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(expires.timeIntervalSince(context.date)))
                        HStack(spacing: 12) {
                            Text(left > 0 ? String(format: "%d:%02d", left / 60, left % 60) : "만료됨").monospacedDigit()
                            Button("새 코드") { Task { await bridge.refreshPairingCode() } }.foregroundStyle(accent)
                        }
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(TanosiTheme.muted)
                    }
                    .offset(y: 4)
                }
            } else if bridge.pairingFailed && !bridge.refreshingCode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("코드를 받지 못했어요. 인터넷 연결을 확인해 주세요.").font(.system(size: 14)).foregroundStyle(.red)
                    Button("다시 시도") { Task { await bridge.refreshPairingCode() } }
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
                }
            } else {
                // The code loads on its own when the screen opens.
                ProgressView()
            }
        }
    }

    /// Shows a pairing code as soon as the screen opens, and replaces it when it expires.
    private func keepPairingCode() async {
        guard bridge.isConfigured, !linked else { return }
        if case .failed = bridge.phase { return }
        if case .registering = bridge.phase { return }
        if bridge.pairingFailed { return }
        if let expires = bridge.pairingExpiresAt, bridge.pairingCode != nil, expires > Date() {
            try? await Task.sleep(for: .seconds(expires.timeIntervalSinceNow + 1))
            guard !Task.isCancelled, !linked else { return }
        }
        await bridge.refreshPairingCode()
    }

    private func step<Content: View>(_ number: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(accent).frame(width: 14)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 17, weight: .semibold))
                content()
            }
        }
    }

    // MARK: Toggle and button

    private var requestsToggle: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Toggle("\(name) 요청 받기", isOn: acceptingBinding)
                .font(.system(size: 16, weight: .semibold)).tint(service.buttonColor).padding(.top, 10)
            Text("녹음·타임머신·라이브·안경 사진 가져오기는 TANOCI 화면에서 요청하세요")
                .font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
            if bridge.backgroundBlocked {
                Text("위치 권한이 꺼져 있어 TANOCI가 백그라운드에서 요청을 받지 못해요. 설정 → TANOCI → 위치에서 켜 주세요.")
                    .font(.system(size: 13)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Re-read when TANOCI comes back from Settings (scenePhase changes the body).
            let denied = scenePhase == .active ? bridge.deniedPermissions.filter { $0 != "위치" } : []
            if !denied.isEmpty {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("\(denied.joined(separator: "·")) 권한이 꺼져 있어 \(name) 요청 중 일부가 실패해요. 눌러서 설정에서 허용해 주세요.")
                        .font(.system(size: 13)).foregroundStyle(.red).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var primaryButton: some View {
        Button {
            // Once linked, "ChatGPT 열기" opens the ChatGPT app (Gemini: the Gemini app). Reconnecting opens the existing connector (the app is
            // fine); adding a new one goes to the web for ChatGPT, and to the connectors page as for Claude for Gemini.
            if linked { openChat(service.newChatURL) }
            else if reconnecting { if let url = URL(string: service.reconnectURL) { openURL(url) } }
            else { openSetup(service.connectorSettingsURL) }
        } label: {
            HStack(spacing: 10) {
                service.buttonMark(size: 20)
                    .accessibilityHidden(true)
                Text(linked ? "\(name) 열기" : reconnecting ? "\(name)에서 다시 연결하기" : "\(name)에서 연결하기")
                    .font(.system(size: 17, weight: .bold))
            }
            .foregroundStyle(service.buttonForeground).frame(maxWidth: .infinity).frame(height: 58)
            .background { service.buttonBackground(Capsule()) }
        }
        .buttonStyle(.plain)
        .modifier(FeatureGuideTarget(route: .conversation, shape: .rounded(29), step: guideStep("primary")))
        .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 12)
    }

    @ViewBuilder private var copiedToast: some View {
        if copied != nil {
            Text("복사했어요").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10).background(.black.opacity(0.85), in: Capsule())
                .padding(.bottom, 90).transition(.opacity)
        }
    }

    /// Opens the AI app to talk to it. For ChatGPT and Gemini the app first: a plain link may stay in Safari (for
    /// example after the user chose Safari for that site), so it tries the link only when the app takes it, then
    /// ChatGPT's own `chatgpt://` address, then the web.
    private func openChat(_ link: String) {
        guard let url = URL(string: link) else { return }
        guard service != .claude else { openURL(url); return }
        Task {
            if await UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { return }
            if service == .chatgpt, let app = URL(string: "chatgpt://"), await UIApplication.shared.open(app) { return }
            openURL(url)
        }
    }

    /// Opens the page where the user adds the connector: in the Safari app for ChatGPT, the usual way for Claude and
    /// Gemini (their connectors page, in their app when it takes the link). `x-safari-https://` (iOS 17+) opens Safari
    /// directly, so the ChatGPT app cannot take the link; where it does not open, the link opens the usual way.
    private func openSetup(_ link: String) {
        guard let url = URL(string: link) else { return }
        guard service.setupOpensInBrowser, let safari = URL(string: "x-safari-" + link) else { openURL(url); return }
        Task { if !(await UIApplication.shared.open(safari)) { openURL(url) } }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copied = text
        Task { try? await Task.sleep(for: .seconds(1.6)); if copied == text { copied = nil } }
    }
}
