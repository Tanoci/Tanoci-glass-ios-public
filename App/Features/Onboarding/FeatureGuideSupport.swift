import EventKit
import SwiftUI
import UIKit
import FirebaseAuth
import FirebaseCore
import GoogleSignIn
import AuthenticationServices
import TanosiCore

enum TutorialTargetShape {
    case rounded(CGFloat)
    case circle
}

struct TutorialScrim: Shape {
    let target: CGRect?
    let targetShape: TutorialTargetShape

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        guard let target else { return path }
        switch targetShape {
        case .circle:
            path.addEllipse(in: target)
        case .rounded(let radius):
            path.addRoundedRect(in: target, cornerSize: CGSize(width: radius, height: radius))
        }
        return path
    }
}

struct FeatureGuideTargetKey: PreferenceKey {
    static var defaultValue: [String: FeatureGuideAnchor] = [:]
    static func reduce(value: inout [String: FeatureGuideAnchor], nextValue: () -> [String: FeatureGuideAnchor]) {
        value.merge(nextValue()) { current, _ in current }
    }
}

struct FeatureGuideAnchor {
    let anchor: Anchor<CGRect>
    let shape: TutorialTargetShape
}

struct FeatureGuideTarget: ViewModifier {
    let route: AppFeature
    var shape: TutorialTargetShape = .rounded(16)
    var step: String = "primary"
    var active = true

    func body(content: Content) -> some View {
        content
            .anchorPreference(key: FeatureGuideTargetKey.self, value: .bounds) {
                active ? ["\(route.rawValue).\(step)": FeatureGuideAnchor(anchor: $0, shape: shape)] : [:]
            }
            .simultaneousGesture(TapGesture().onEnded {
                if active {
                    NotificationCenter.default.post(name: .featureGuideTargetTapped,
                                                    object: FeatureGuideTap(route: route, step: step))
                }
            })
    }
}

struct FeatureGuideTap {
    let route: AppFeature
    let step: String
}

@MainActor enum FeatureGuideSession {
    static var current: FeatureGuideTap?
    static var connectionGuideRequested = false
    static let changed = Notification.Name("featureGuideSessionChanged")

    static func show(_ route: AppFeature, step: String) {
        current = FeatureGuideTap(route: route, step: step)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func clear() {
        current = nil
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

@MainActor struct FeatureGuideSheetSpotlight: ViewModifier {
    let route: AppFeature
    let step: String
    var targetStep: String? = nil
    @State private var active = false

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(FeatureGuideTargetKey.self) { anchors in
                if active, let anchor = anchors["\(route.rawValue).\(targetStep ?? step)"] {
                    GeometryReader { geometry in
                        let focus = geometry[anchor.anchor]
                        TutorialScrim(target: focus, targetShape: anchor.shape)
                            .fill(.black.opacity(0.78), style: FillStyle(eoFill: true))
                            .contentShape(TutorialScrim(target: focus, targetShape: anchor.shape), eoFill: true)
                            .overlay {
                                switch anchor.shape {
                                case .circle:
                                    Circle()
                                        .strokeBorder(.white, lineWidth: 2)
                                        .frame(width: focus.width, height: focus.height)
                                        .position(x: focus.midX, y: focus.midY)
                                        .allowsHitTesting(false)
                                case .rounded(let radius):
                                    RoundedRectangle(cornerRadius: radius)
                                        .strokeBorder(.white, lineWidth: 2)
                                        .frame(width: focus.width, height: focus.height)
                                        .position(x: focus.midX, y: focus.midY)
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .onAppear(perform: refresh)
            .onReceive(NotificationCenter.default.publisher(for: FeatureGuideSession.changed)) { _ in refresh() }
    }

    private func refresh() {
        active = FeatureGuideSession.current?.route == route && FeatureGuideSession.current?.step == step
    }
}

/// Which AI 대화 screen is on display, so its first-use guide matches what the user sees.
enum ConversationGuideScreen: String, Equatable {
    /// "어떤 AI와 대화할까요?" — choose TANOCI AI, ChatGPT, Claude or Gemini.
    case choice
    /// The TANOCI AI conversation.
    case tanoci
    /// The Claude connection screen.
    case claude
    /// The ChatGPT connection screen (#334). Same layout as Claude's, so it gets the same steps in ChatGPT's words.
    case chatgpt
    /// The Gemini connection screen (#438). Same layout as Claude's, so it gets the same steps in Gemini's words.
    case gemini

    /// The connector this screen sets up, for the Claude, ChatGPT and Gemini screens.
    var connector: AIConnectorService? {
        switch self {
        case .claude: return .claude
        case .chatgpt: return .chatgpt
        case .gemini: return .gemini
        case .choice, .tanoci: return nil
        }
    }
}

/// Set by the AI 대화 tab; read by `FeatureFirstUseGuide` for the `.conversation` route.
@MainActor final class ConversationGuideState: ObservableObject {
    static let shared = ConversationGuideState()
    /// nil while the AI 대화 tab is not on screen, so no guide shows before the screen is known.
    @Published var screen: ConversationGuideScreen?
    /// The Claude, ChatGPT or Gemini screen on display is linked: its guide shows the linked steps.
    @Published var connectorLinked = false
    /// The screen asks to reconnect a connector the user already has (not to add a new one).
    @Published var connectorReconnecting = false
}

/// The guide for a Claude, ChatGPT or Gemini connection screen. Step ids carry the service ("claude-steps", "gemini-steps"),
/// matching the targets on `ClaudeConnectView`.
@MainActor func connectorGuideSteps(_ service: AIConnectorService, linked: Bool, reconnecting: Bool = false) -> [FeatureGuideStep] {
    let name = service.name
    let id = { (step: String) in "\(service.rawValue)-\(step)" }
    if linked {
        return [
            .init(id: id("examples"), text: "\(name)에게 이렇게 말해 보세요. 문장을 누르면 복사돼요.", emphasis: ["\(name)에게", "복사"]),
            .init(id: id("primary"), text: "\(name) 열기를 눌러 \(name)에서 대화를 시작하세요.", emphasis: ["\(name) 열기"])
        ]
    }
    if reconnecting {
        let where_: String
        switch service {
        case .claude: where_ = "Claude 커넥터"
        case .chatgpt: where_ = "ChatGPT 플러그인"
        case .gemini: where_ = "Gemini 맞춤설정 → 커넥터"
        }
        return [
            .init(id: id("steps"), text: "\(where_)에서 전에 추가한 TANOCI를 열고 연결을 누르세요.\n새로 만들지 않아도 돼요.",
                  emphasis: ["TANOCI", "연결", "새로 만들지 않아도"]),
            .init(id: id("code"), text: "연결 창이 열리면 이 6자리 코드를 입력하세요. 코드는 시간이 지나면 새로 바뀌어요.", emphasis: ["6자리 코드"]),
            .init(id: id("primary"), text: "\(name)에서 다시 연결하기를 눌러 시작하세요.", emphasis: ["\(name)에서 다시 연결하기"])
        ]
    }
    let add: FeatureGuideStep
    switch service {
    case .claude:
        add = .init(id: id("steps"), text: "주소를 복사해 Claude 설정 → 커넥터 → ＋에 붙여 넣으세요. 주소를 누르면 복사돼요.",
              emphasis: ["주소를 복사", "커넥터", "＋"])
    case .chatgpt:
        add = .init(id: id("steps"), text: "주소를 복사해 웹 ChatGPT 플러그인 → ＋에 붙여 넣으세요.\nChatGPT 앱에서는 추가할 수 없어요.",
              emphasis: ["주소를 복사", "플러그인", "＋"])
    case .gemini:
        add = .init(id: id("steps"), text: "주소를 복사해 Gemini 맞춤설정 → 커넥터 → ＋ 맞춤에 붙여 넣으세요.\n클라이언트 ID와 비밀번호는 비워 두세요.",
              emphasis: ["주소를 복사", "커넥터", "＋ 맞춤"])
    }
    return [
        add,
        .init(id: id("code"), text: "\(name)에서 연결 창이 열리면 이 6자리 코드를 입력하세요. 코드는 시간이 지나면 새로 바뀌어요.",
              emphasis: ["6자리 코드"]),
        .init(id: id("primary"), text: "준비가 되면 \(name)에서 연결하기를 눌러 연결을 시작하세요.", emphasis: ["\(name)에서 연결하기"])
    ]
}

struct FeatureGuideStep {
    let id: String
    let text: String
    let emphasis: [String]
}

extension Notification.Name {
    static let featureGuideTargetTapped = Notification.Name("featureGuideTargetTapped")
    static let featureGuideMenuClosed = Notification.Name("featureGuideMenuClosed")
    static let featureGuideMenuDismissed = Notification.Name("featureGuideMenuDismissed")
    static let featureGuideAction = Notification.Name("featureGuideAction")
}

@MainActor func emphasizedGuideText(_ value: String, terms: [String]) -> Text {
    var styled = AttributedString(value)
    for term in terms {
        if let range = styled.range(of: term) {
            styled[range].foregroundColor = .white
            styled[range].inlinePresentationIntent = .stronglyEmphasized
        }
    }
    return Text(styled)
}

@MainActor struct FeatureFirstUseGuide: ViewModifier {
    static func resetForCurrentUser() {
        let userID = Auth.auth().currentUser?.uid ?? "device"
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where
            key.hasPrefix("tanoci.feature-guide.") && key.contains(".\(userID).") {
            defaults.removeObject(forKey: key)
        }
    }
    let route: AppFeature
    let active: Bool
    @State private var visible = false
    @State private var readyForTarget = false
    @State private var stepIndex = 0
    @State private var menuOpen = false
    @State private var powerPulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @ObservedObject private var conversationGuide = ConversationGuideState.shared

    private var key: String {
        if route == .conversation { return conversationKey(conversationGuide.screen) }
        let version = route == .home ? "v8" :
            ([.translation, .music, .conversation, .navigation, .overseasNavigation] as [AppFeature]).contains(route) ? "v5" : "v4"
        return "tanoci.feature-guide.\(version).\(Auth.auth().currentUser?.uid ?? "device").\(route.rawValue)"
    }
    /// One guide per AI 대화 screen: AI 선택, TANOCI AI, Claude 연결, ChatGPT 연결, Gemini 연결.
    private func conversationKey(_ screen: ConversationGuideScreen?) -> String {
        "tanoci.feature-guide.v6.\(Auth.auth().currentUser?.uid ?? "device").\(AppFeature.conversation.rawValue).\(screen?.rawValue ?? "unknown")"
    }
    private var currentStep: FeatureGuideStep { steps[min(stepIndex, steps.count - 1)] }
    private var steps: [FeatureGuideStep] {
        switch route {
        case .home:
            return [.init(id: "primary", text: "안경 카드를 눌러 연결 화면을 열고, 나의 기기나 다른 기기에서 안경을 선택하세요.", emphasis: ["안경 카드", "나의 기기", "다른 기기"])]
        case .translation:
            return [
                .init(id: "primary", text: "상대방이 말할 언어를 선택해 주세요.", emphasis: ["상대방이 말할 언어"]),
                .init(id: "speak", text: "번역을 소리로 듣고 싶다면 이 스위치를 켜세요.", emphasis: ["소리로 듣고", "스위치"]),
                .init(id: "output", text: "안경으로 통역을 들으려면 Bluetooth로 안경을 연결하고 출력 기기에서 안경을 선택하세요.", emphasis: ["Bluetooth", "출력 기기", "안경"]),
                .init(id: "open", text: "준비가 되면 통역 화면을 열어 보세요.", emphasis: ["통역 화면"]),
                .init(id: "history", text: "지난 통역은 통역 기록에서 다시 볼 수 있어요. 기록 화면을 열어 보세요.", emphasis: ["통역 기록"]),
                .init(id: "facing", text: "마주보기 버튼으로 상대방 화면의 방향을 바꿀 수 있어요.", emphasis: ["마주보기 버튼", "방향"]),
                .init(id: "pane", text: "통역 내용이 작게 보이면 화면을 눌러 크게 볼 수 있어요.", emphasis: ["화면을 눌러 크게"]),
                .init(id: "audible", text: "이 버튼으로 번역 음성 읽기를 켜거나 끌 수 있어요.", emphasis: ["번역 음성 읽기"]),
                .init(id: "start", text: "안경을 Bluetooth로 연결하고 출력 기기를 확인한 다음 통역을 시작하세요. 종료하면 대화 기록을 저장할 수 있어요.", emphasis: ["Bluetooth", "출력 기기", "통역을 시작", "대화 기록"])
            ]
        case .live:
            return [
                .init(id: "preview", text: "안경 연결을 확인한 뒤 미리보기로 화면과 주변 상태를 점검하세요.", emphasis: ["안경 연결", "미리보기"]),
                .init(id: "privacy", text: "방송에 보일 사람과 보호 방식을 선택하세요. 얼굴 보호 안내도 확인해 주세요.", emphasis: ["보호 방식", "얼굴 보호 안내"]),
                .init(id: "key", text: "YouTube Studio에서 스트림 키를 복사해 여기에 붙여 넣으세요. 키는 다른 사람에게 보여주지 마세요.", emphasis: ["스트림 키", "보여주지 마세요"]),
                .init(id: "primary", text: "화면과 소리, 공개 범위를 확인한 뒤 라이브 시작을 누르세요.", emphasis: ["공개 범위", "라이브 시작"])
            ]
        case .conversation where conversationGuide.screen == .choice:
            return [
                .init(id: "choices", text: "TANOCI AI를 바로 쓰거나, 내 ChatGPT·Claude·Gemini를 연결할 수 있어요. 원하는 AI를 눌러 보세요.",
                      emphasis: ["TANOCI AI", "ChatGPT", "Claude", "Gemini", "원하는 AI"])
            ]
        case .conversation where conversationGuide.screen?.connector != nil:
            return connectorGuideSteps(conversationGuide.screen?.connector ?? .claude, linked: conversationGuide.connectorLinked,
                                       reconnecting: conversationGuide.connectorReconnecting)
        case .conversation:
            return [
                .init(id: "history", text: "대화는 기록에 저장돼요. 목록 버튼을 눌러 확인하세요. 평소에는 화면을 오른쪽으로 쓸어 열 수도 있어요.", emphasis: ["기록에 저장", "목록 버튼", "오른쪽으로 쓸어"]),
                .init(id: "mode", text: "새 대화에서 텍스트와 음성 중 원하는 방식을 선택하세요.", emphasis: ["텍스트", "음성"]),
                .init(id: "settings", text: "이 메뉴에서 연결과 AI 목소리, 답변 음성 읽기를 설정할 수 있어요.", emphasis: ["연결", "AI 목소리", "답변 음성 읽기"]),
                .init(id: "text", text: "텍스트 모드에서는 입력창에 질문을 적어 보내세요.", emphasis: ["텍스트 모드", "질문"]),
                .init(id: "primary", text: "음성 모드에서는 마이크를 눌러 말로 질문해 보세요.", emphasis: ["음성 모드", "마이크"])
            ]
        case .navigation:
            return [
                .init(id: "primary", text: "위에서 목적지를 검색할 수 있어요. 검색한 장소를 선택해 보세요.", emphasis: ["목적지를 검색", "장소를 선택"]),
                .init(id: "map", text: "지도에서 원하는 위치를 눌러 출발지나 도착지를 지정해 보세요.", emphasis: ["지도를 눌러", "출발지", "도착지"]),
                .init(id: "routes", text: "추천·최단·넓은 길 세 경로의 시간과 거리를 비교하고 하나를 선택하세요.", emphasis: ["추천", "최단", "넓은 길"]),
                .init(id: "start", text: "선택한 경로를 확인하고 안내 시작을 눌러 보세요.", emphasis: ["안내 시작"]),
                .init(id: "end", text: "경로 안내 중에는 다음 방향과 남은 거리를 볼 수 있어요. 종료를 눌러 안내를 마쳐 보세요.", emphasis: ["다음 방향", "남은 거리", "종료"])
            ]
        case .overseasNavigation:
            return [
                .init(id: "primary", text: "해외 목적지를 검색하고 장소를 선택하세요.", emphasis: ["해외 목적지", "검색"]),
                .init(id: "route", text: "장소 정보의 경로 버튼을 눌러 이동 방법을 고르세요.", emphasis: ["경로 버튼", "이동 방법"]),
                .init(id: "mode", text: "도보는 국내 길 안내와 같은 방식으로 진행돼요. 대중교통을 선택해 노선과 환승 정보를 살펴보세요.", emphasis: ["도보", "대중교통", "노선", "환승"]),
                .init(id: "transit", text: "대중교통 후보의 노선·승차 정류장·하차 정류장과 환승 순서를 확인하고 경로를 눌러 보세요.", emphasis: ["노선", "승차 정류장", "하차 정류장", "환승"]),
                .init(id: "start", text: "경로와 이동 시간을 확인하고 안내 시작을 눌러 보세요.", emphasis: ["안내 시작"]),
                .init(id: "end", text: "이동 중에는 경로를 확인할 수 있어요. 종료를 눌러 안내를 마치세요.", emphasis: ["경로", "종료"])
            ]
        case .camera:
            return [
                .init(id: "source", text: "안경 사진, 안경 동영상, 휴대폰 카메라 중 촬영 방식을 선택하세요.", emphasis: ["안경 사진", "안경 동영상", "휴대폰 카메라"]),
                .init(id: "primary", text: "촬영 버튼을 눌러 사진을 찍어 보세요.", emphasis: ["촬영 버튼", "사진"]),
                .init(id: "gallery", text: "찍은 사진과 영상은 갤러리에서 확인할 수 있어요.", emphasis: ["갤러리"])
            ]
        case .timeMachine:
            return [
                .init(id: "primary", text: "타임머신을 시작하면 지난 30초와 지금부터의 영상을 이어 저장해요.", emphasis: ["지난 30초", "영상을 이어 저장"]),
                .init(id: "stop", text: "원하는 장면을 담았다면 저장을 마치세요.", emphasis: ["저장을 마치세요"])
            ]
        case .gallery:
            return [
                .init(id: "primary", text: "안경의 사진과 영상을 가져오세요.", emphasis: ["사진과 영상", "가져오세요"]),
                .init(id: "select", text: "항목을 선택해 열고 공유하거나 정리할 수 있어요.", emphasis: ["선택", "공유"])
            ]
        case .records:
            return [
                .init(id: "kind", text: "회의 기록과 음성 메모 중 필요한 방식을 고르세요.", emphasis: ["회의 기록", "음성 메모"]),
                .init(id: "primary", text: "준비가 되면 녹음을 시작하세요. 마치면 저장할 수 있어요.", emphasis: ["녹음을 시작", "저장"])
            ]
        case .music:
            return [
                .init(id: "primary", text: "먼저 음악 파일을 추가하세요.", emphasis: ["음악 파일", "추가"]),
                .init(id: "play", text: "목록에서 노래를 눌러 재생해 보세요.", emphasis: ["노래", "재생"])
            ]
        case .settings:
            return [.init(id: "primary", text: "설정을 확인하세요.", emphasis: ["설정"])]
        }
    }

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(FeatureGuideTargetKey.self) { anchors in
                if visible && menuOpen && route == .navigation && currentStep.id == "map" {
                    Color.black.opacity(0.78)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                } else if visible && !menuOpen {
                    GeometryReader { geometry in
                        let anchor = anchors["\(route.rawValue).\(currentStep.id)"]
                        guide(in: geometry, target: anchor.map { geometry[$0.anchor] }, shape: anchor?.shape ?? .rounded(16))
                    }
                    .ignoresSafeArea()
                    .zIndex(100)
                }
            }
            .onAppear { showIfNeeded() }
            .onChange(of: route) { _, _ in showIfNeeded() }
            .onChange(of: active) { _, _ in showIfNeeded() }
            .onChange(of: conversationGuide.screen) { old, new in
                guard route == .conversation else { return }
                // Choosing an AI on the highlighted buttons leaves the choice screen at once;
                // that choice completes its guide even if the tap notice arrives after the switch.
                if visible, old == .choice, new != nil { UserDefaults.standard.set(true, forKey: conversationKey(old)) }
                showIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: .featureGuideTargetTapped)) { notification in
                guard visible, readyForTarget,
                      let tap = notification.object as? FeatureGuideTap,
                      tap.route == route, tap.step == currentStep.id else { return }
                EntryHaptics.typing()
                if (route == .translation || route == .navigation || route == .overseasNavigation) && tap.step == "primary" {
                    menuOpen = true
                } else if route == .navigation && tap.step == "map" {
                    menuOpen = true
                } else if route == .overseasNavigation && (tap.step == "route" || tap.step == "mode") {
                    menuOpen = true
                } else if route == .overseasNavigation && tap.step == "start" {
                    // The route can fail to start if location or a path is unavailable.
                } else if tap.step == "end" {
                    // Finish only after the user confirms the system's end-guidance alert.
                } else {
                    if route == .home { FeatureGuideSession.connectionGuideRequested = true }
                    advance()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .featureGuideMenuClosed)) { notification in
                guard visible, menuOpen, notification.object as? AppFeature == route else { return }
                menuOpen = false
                advance()
            }
            .onReceive(NotificationCenter.default.publisher(for: .featureGuideMenuDismissed)) { notification in
                guard visible, menuOpen, notification.object as? AppFeature == route else { return }
                menuOpen = false
            }
            .onReceive(NotificationCenter.default.publisher(for: .featureGuideAction)) { notification in
                guard visible, let tap = notification.object as? FeatureGuideTap,
                      tap.route == route, tap.step == currentStep.id else { return }
                if tap.step == "map" || (route == .overseasNavigation && tap.step == "route") {
                    menuOpen = true
                } else {
                    menuOpen = false
                    advance()
                }
            }
    }

    private func showIfNeeded() {
        readyForTarget = false
        stepIndex = 0
        menuOpen = false
        visible = active && route != .settings && !(route == .conversation && conversationGuide.screen == nil)
            && !UserDefaults.standard.bool(forKey: key)
        FeatureGuideSession.clear()
        if visible { FeatureGuideSession.show(route, step: currentStep.id) }
    }
    private func advance() {
        // ">=": the steps can shrink while the guide is open (a connection screen becomes linked).
        if stepIndex + 1 >= steps.count { finish() }
        else {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { stepIndex += 1 }
            FeatureGuideSession.show(route, step: currentStep.id)
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: key)
        FeatureGuideSession.clear()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { visible = false }
    }

    private func guide(in geometry: GeometryProxy, target: CGRect?, shape: TutorialTargetShape) -> some View {
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let focus = readyForTarget && !voiceOverEnabled
            ? ((route == .navigation && currentStep.id == "map") ||
                (route == .overseasNavigation && (currentStep.id == "route" || currentStep.id == "mode") && target == nil)
                ? CGRect(x: 16, y: bounds.height * 0.20, width: bounds.width - 32, height: bounds.height * 0.42)
                : target.flatMap { bounds.intersects($0) ? $0 : nil })
            : nil
        return ZStack {
            TutorialScrim(target: focus, targetShape: shape)
                .fill(.black.opacity(0.9), style: FillStyle(eoFill: true))
                .contentShape(TutorialScrim(target: focus, targetShape: shape), eoFill: true)
                .onTapGesture { EntryHaptics.typing() }
            if let focus {
                switch shape {
                case .circle:
                    Circle().strokeBorder(.white, lineWidth: 2)
                        .frame(width: focus.width, height: focus.height)
                        .position(x: focus.midX, y: focus.midY)
                        .allowsHitTesting(false)
                case .rounded(let radius):
                    RoundedRectangle(cornerRadius: radius).strokeBorder(.white, lineWidth: 2)
                        .frame(width: focus.width, height: focus.height)
                        .position(x: focus.midX, y: focus.midY)
                        .allowsHitTesting(false)
                }
            }
            if !readyForTarget {
                if route == .home {
                    homeConnectionIntro
                } else {
                    VStack(spacing: 0) {
                        Spacer()
                        VStack(spacing: 14) {
                            emphasizedGuideText(introduction, terms: introductionTerms)
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.76))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("계속하기") {
                            EntryHaptics.typing()
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { readyForTarget = true }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .foregroundStyle(.black)
                        .accessibilityIdentifier("feature-guide-continue")
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 36)
                }
            } else {
                VStack(spacing: 14) {
                    emphasizedGuideText(currentStep.text, terms: currentStep.emphasis)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.76))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if focus != nil {
                        emphasizedGuideText("밝게 표시된 버튼을 직접 눌러 보세요.", terms: ["밝게 표시된 버튼"])
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    Button(stepIndex + 1 == steps.count ? "가이드 마치기" : "다음") {
                        EntryHaptics.typing()
                        advance()
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, minHeight: 44)
                }
                .frame(width: max(0, bounds.width - 48))
                .position(x: bounds.midX, y: focus.map {
                    $0.midY < bounds.midY ? min(bounds.maxY - 210, $0.maxY + 150) : max(220, $0.minY - 160)
                } ?? (route == .overseasNavigation && ["mode", "transit", "start"].contains(currentStep.id)
                    ? bounds.height * 0.37 : bounds.midY))
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .overlay(alignment: .topTrailing) {
            Button("건너뛰기") { EntryHaptics.typing(); finish() }
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .frame(minWidth: 44, minHeight: 44)
                .padding(.top, 54)
                .padding(.trailing, 24)
        }
        .foregroundStyle(.white)
    }

    private var homeConnectionIntro: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            GeometryReader { geometry in
                let imageWidth = geometry.size.width * 1.12
                let imageHeight = imageWidth * 825 / 1905
                let powerX = geometry.size.width - imageWidth * 0.31
                let powerY = geometry.size.height * 0.55 - imageHeight * 0.45
                Circle()
                    .fill(RadialGradient(colors: [.red.opacity(0.95), .red.opacity(0.45), .clear],
                                         center: .center, startRadius: 2, endRadius: 38))
                    .frame(width: 76, height: 76)
                    .blur(radius: 5)
                    .scaleEffect(reduceMotion ? 1 : (powerPulse ? 1.12 : 0.9))
                    .position(x: powerX, y: powerY)
                Circle()
                    .stroke(.red, lineWidth: 2)
                    .frame(width: 20, height: 20)
                    .shadow(color: .red, radius: 9)
                    .scaleEffect(reduceMotion ? 1 : (powerPulse ? 1.08 : 0.96))
                    .position(x: powerX, y: powerY)
                Image("tanoci_glasses_side")
                    .resizable().scaledToFit()
                    .frame(width: imageWidth, height: imageHeight)
                    .position(x: geometry.size.width - imageWidth / 2, y: geometry.size.height * 0.55)
                    .accessibilityLabel("안경 옆면 위쪽의 빨간 전원 버튼")
            }
            .frame(height: 200)
            .clipped()
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: true)) { powerPulse = true }
            }
            Text("안경을 켜고 연결할게요")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 34)
            emphasizedGuideText("안경 위쪽의 빨간 버튼을 길게 눌러 전원을 켜고, iPhone의 Bluetooth를 켜 주세요. 페어링 요청이 나타나면 ‘페어링’을 눌러 주세요.",
                                terms: ["빨간 버튼", "길게 눌러", "Bluetooth", "‘페어링’"])
                .font(.title3)
                .foregroundStyle(.white.opacity(0.82))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
                .padding(.horizontal, 28)
            Spacer(minLength: 32)
            Button("계속하기") {
                EntryHaptics.typing()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { readyForTarget = true }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .foregroundStyle(.black)
            .accessibilityIdentifier("feature-guide-continue")
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 36)
    }

    private var introduction: String {
        if route == .home { return "안경 위쪽의 빨간 버튼을 길게 눌러 전원을 켜고, iPhone의 Bluetooth를 켜 주세요. 요청이 뜨면 ‘페어링’을 눌러 주세요." }
        if route == .conversation {
            switch conversationGuide.screen {
            case .choice: return "AI 대화에서는 원하는 AI를 골라 대화할 수 있어요. 화면에서 직접 눌러 보며 익혀 보세요."
            case .claude: return "내 Claude에 TANOCI를 연결하는 방법을 살펴볼게요. 연결하면 Claude에게 말해 안경과 앱 기능을 쓸 수 있어요."
            case .chatgpt: return "내 ChatGPT에 TANOCI를 연결하는 방법을 살펴볼게요. 연결하면 ChatGPT에게 말해 안경과 앱 기능을 쓸 수 있어요."
            case .gemini: return "내 Gemini에 TANOCI를 연결하는 방법을 살펴볼게요. 연결하면 Gemini에게 말해 안경과 앱 기능을 쓸 수 있어요."
            case .tanoci: return "TANOCI AI 대화 기능을 함께 살펴볼게요. 화면에서 직접 눌러 보며 익혀 보세요."
            case nil: break
            }
        }
        return "\(route.title) 기능을 함께 살펴볼게요. 화면에서 직접 눌러 보며 익혀 보세요."
    }

    private var introductionTerms: [String] {
        guard route == .conversation else { return [route.title, "직접 눌러"] }
        switch conversationGuide.screen {
        case .choice: return ["AI 대화", "원하는 AI", "직접 눌러"]
        case .claude: return ["Claude", "연결하는 방법"]
        case .chatgpt: return ["ChatGPT", "연결하는 방법"]
        case .gemini: return ["Gemini", "연결하는 방법"]
        default: return ["TANOCI AI", "직접 눌러"]
        }
    }

}
