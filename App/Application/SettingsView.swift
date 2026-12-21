import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

@MainActor struct SettingsView: View {
    @State private var showingGuide = false
    @State private var showingClock = false
@State private var showingProfile = false
@State private var showingLogout = false
@State private var showingWithdrawal = false
@State private var showingWithdrawalConfirmation = false
@State private var proceedToWithdrawal = false
    @State private var appInfoExpanded = false
    @State private var appInfoHeight: CGFloat = 0
@State private var accountError: String?
@ObservedObject private var userProfile = PhoneUserProfileStore.shared
    @ObservedObject var model: AppModel
@ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var voice: LiveVoiceConversation
    let gemmaModels: GemmaModelController
    let personalization: PhoneHermesPersonalization
    let writeConsent: PhoneToolWriteConsent
    let firebaseSync: FirebaseLibrarySync?
    let onBugReport: () -> Void
    @Environment(\.openURL) private var openURL
    private var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("설정").font(.largeTitle.bold()).padding(.bottom, 24)
Button { showingProfile = true } label: {
    HStack(spacing: 14) {
                    Image("tanoci_symbol")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .frame(width: 42, height: 42)
                        .background(.black, in: Circle())
            .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
            Text(userProfile.profile.map { "\($0.name)님" } ?? "내 프로필")
                .font(.title3.bold())
                .foregroundStyle(TanosiTheme.text)
            Text(userProfile.profile?.interests.joined(separator: " · ") ?? "이름과 관심 활동을 설정해 주세요")
                .font(.subheadline)
                .foregroundStyle(TanosiTheme.muted)
                .lineLimit(2)
        }
        Spacer(minLength: 0)
        Image(systemName: "pencil")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(TanosiTheme.muted)
    }
    .padding(18)
    .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
    .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 20))
}
.buttonStyle(.plain)
.accessibilityLabel("내 프로필, \(userProfile.profile?.name ?? "미설정"), 수정")
.padding(.bottom, 16)
                // #417: Android처럼 안경 연결을 맨 위에 두고, 칸 안은 상태 한 줄 + 연결 화면 열기만.
                CustomerSettingsSection(title: "안경 연결", summary: "기기 찾기 · 오디오 연결") {
                    SettingsGlassesPanel(model: model)
                }
                CustomerSettingsSection(title: "회의 기록", summary: "녹음 동의") {
                    Toggle("매번 동의 확인", isOn: Binding(
                        get: { workspace.preferences.promptMeetingConsentEachTime == true },
                        set: { workspace.preferences.promptMeetingConsentEachTime = $0 }
                    ))
                }
                CustomerSettingsSection(title: "영상 설정", summary: "녹화 시간") {
                    MediaSettingsCard(model: model)
                }
                CustomerSettingsSection(title: "음성과 호출어", summary: "AI 음성 · 음성 강화") {
                    VoiceStyleSettingsCard(voice: voice, activities: workspace.activities)
                    GlassesSpeechOutputCard()
                }
                CustomerSettingsSection(title: "개인정보와 개인화", summary: "정보 이용 · 일정·메모 · 기록 관리") {
                    // #417: Android처럼 한 줄 항목 목록 + 맨 아래 처리방침 버튼.
                    // 서버 개인화는 Android와 같이 고객 화면에서 뺐다(코드·데이터는 그대로).
                    VStack(alignment: .leading, spacing: 0) {
                        CustomerSettingsDetails(title: "정보 이용 안내") { CustomerPrivacyNotice() }
                        settingsDivider
                        CustomerSettingsDetails(title: "일정 및 메모 등록") { ToolWriteConsentCard(model:writeConsent) }
                        settingsDivider
                        CustomerSettingsDetails(title: "Gmail 연결") { GmailConnectionCard(model: GmailChatIntegration.shared) }
                        if let firebaseSync {
                            settingsDivider
                            CustomerSettingsDetails(title: "클라우드 기록") { FirebaseLibrarySyncCard(sync: firebaseSync) }
                        }
                    }
                    Button("개인정보 처리방침 보기") {
                        if let url = URL(string: "https://tanoci.co.kr/privacy") { openURL(url) }
                    }.buttonStyle(AndroidSettingsButtonStyle())
                }
                CustomerSettingsSection(title: "권한과 연결 유지", summary: "위치 · 연락처 · 앱 권한") {
                    NearbyLocationAccuracyCard()
                    PhoneActionPermissionCard()
                    Button("앱 권한 관리") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }.buttonStyle(AndroidSettingsButtonStyle())
                }
                CustomerSettingsSection(title: "앱 정보", summary: "버전 · 사용 안내 · 알람 · 버그 신고",
                                        expanded: $appInfoExpanded) {
                    BugReportCard(report: onBugReport)
                    Link(destination: URL(string: "https://pf.kakao.com/_xmVxgyn")!) {
                        Text("문의하기")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(TanosiTheme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(Capsule().stroke(TanosiTheme.outline, lineWidth: 1).allowsHitTesting(false))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Button("사용 안내") { showingGuide = true }.buttonStyle(AndroidSettingsButtonStyle())
                    // #417: Android "알람". 타노시가 예약한 알람·타이머 목록(개발자 빌드에서만 보이던 화면).
                    Button("알람") { showingClock = true }.buttonStyle(AndroidSettingsButtonStyle())
                    // #417: Android 앱 업데이트처럼 App Store 최신 버전을 확인한다(칸을 펼칠 때 조회).
                    AppStoreUpdateRow()
                    // #417: 날씨 자료 출처는 개인정보 칸 "정보 이용 안내"로 옮겼다.
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TANOCI").font(.system(size: 17, weight: .semibold))
                        Text("버전 \(appVersion)").font(.system(size: 12))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        #if DEBUG && TANOSI_DEVELOPER_TOOLS
                        KakaoMapConfiguration()
                        GemmaModelSettingsCard(model: gemmaModels)
                        DisclosureGroup("개발용 연결 체험") {
                            Toggle("체험 모드", isOn: Binding(get: { model.demoEnabled }, set: model.setDemo))
                                .accessibilityIdentifier("demo-mode").padding(.vertical, 10)
                            preparation("실제 안경·마이크를 사용하지 않는 시뮬레이션입니다.")
                            if model.demoEnabled {
                                Button(model.connection.control == .connected ? "체험 연결 중지" : "연결 체험") {
                                    if model.connection.control == .connected { model.disconnect() } else { model.connect() }
                                }.buttonStyle(AndroidSettingsButtonStyle()).disabled(model.connection.control == .connecting)
                            }
                        }
                        #endif
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    let growth = height - appInfoHeight
                    appInfoHeight = height
                    guard appInfoExpanded, growth > 0 else { return }
                    scroll.scrollTo("appInfoBottom", anchor: .bottom)
                }
                Color.clear.frame(height: 1).id("appInfoBottom")
                VStack(alignment: .leading, spacing: 0) {
                    Button { showingLogout = true } label: {
                        Text("로그아웃")
                            .padding(.leading, 8)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TanosiTheme.danger)
                    .systemAlert("로그아웃", isPresented: $showingLogout) {
                        Button("취소", role: .cancel) {}
                        Button("로그아웃", role: .destructive) {
                            do { try AccountLifecycle.signOut(sync: firebaseSync) }
                            catch { accountError = error.localizedDescription }
                        }
                    } message: {
                        Text("로그아웃 하시겠습니까?")
                    }
                    Button { showingWithdrawalConfirmation = true } label: {
                        Text("회원 탈퇴")
                            .padding(.leading, 8)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TanosiTheme.muted)
                    .systemAlert("회원 탈퇴", isPresented: $showingWithdrawalConfirmation) {
                        Button("취소", role: .cancel) {}
                        Button("계속", role: .destructive) { proceedToWithdrawal = true }
                    } message: {
                        Text("계정과 기록이 삭제되며 복구할 수 없어요. 계속하시겠습니까?")
                    }
                }
                .font(.system(size: 16))
                .padding(.top, 20)
                Spacer().frame(height: 20)
            }.padding(.horizontal, 20).padding(.vertical, 24)
            .fullScreenCover(isPresented: $showingWithdrawal) {
                AccountWithdrawalView(firebaseSync: firebaseSync, personalization: personalization) {
                    showingWithdrawal = false
                }
            }
        }
            }
        .background(TanosiTheme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        }
        .fullScreenCover(isPresented: $showingGuide) {
            FirstUseGuideView {
                FeatureFirstUseGuide.resetForCurrentUser()
                showingGuide = false
                workspace.open(.home)
            }
        }
        .sheet(isPresented: $showingClock) { ClockSettingsView() }
        .sheet(isPresented: $showingProfile) {
            UserProfileView(profile: userProfile.profile) { userProfile.save($0) }
        }
        .onChange(of: showingWithdrawalConfirmation) { _, isShowing in
            if !isShowing && proceedToWithdrawal {
                proceedToWithdrawal = false
                showingWithdrawal = true
            }
        }
        .systemAlert("계정 작업 실패", isPresented: Binding(
            get: { accountError != nil }, set: { if !$0 { accountError = nil } })) {
            Button("확인", role: .cancel) { accountError = nil }
        } message: {
            Text(accountError ?? "다시 시도해 주세요.")
        }
    }
    private var settingsDivider: some View {
        Rectangle().fill(TanosiTheme.outline).frame(height: 1).padding(.leading, 16)
    }
    private func preparation(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted).fixedSize(horizontal: false, vertical: true)
    }
}
