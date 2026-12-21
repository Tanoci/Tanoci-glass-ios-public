import SwiftUI
import UIKit
import TanosiCore

/// The entry permission screen: every permission TANOCI uses, on one page, asked with one "다음".
/// All of them are optional and the screen can be closed, as App Store review requires for a pre-prompt screen.
@MainActor struct PermissionOverviewView: View {
    @ObservedObject var center: AppPermissionCenter
    /// Moves on to the next entry step.
    let onFinish: () -> Void
    /// Closed with X.
    let onClose: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Plain white page with a light grey list card, like the familiar Korean permission sheets.
    private static let page = Color.white
    private static let card = Color(red: 0.969, green: 0.969, blue: 0.973)

    private var pending: [AppPermissionKind] { PermissionPromptPolicy.pendingRequests(states: center.states) }
    private var hasDenied: Bool { center.states.values.contains(.denied) }
    private var listed: [AppPermissionKind] { PermissionPromptPolicy.listed(states: center.states) }
    private var deniedOnly: Bool { pending.isEmpty && hasDenied }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(center.requesting)
                .accessibilityLabel("닫기")
                .accessibilityIdentifier("permission-overview-close")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(deniedOnly ? "꺼져 있는 권한이 있어요" : "편리한 TANOCI 사용을 위해\n아래 권한을 허용해 주세요.")
                    .font(.system(size: 22, weight: .bold))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if deniedOnly {
                    Text("‘설정에서 변경’ 표시가 있는 권한은 iPhone 설정 앱에서 켤 수 있어요.")
                        .font(.system(size: 14))
                        .foregroundStyle(TanosiTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 20)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(listed, id: \.self) { kind in row(kind) }
                }
                .padding(.vertical, 10)
                .background(Self.card, in: RoundedRectangle(cornerRadius: 16))
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .overlay(alignment: .bottom) {
                // The list fades under the button, so a longer list reads as scrollable.
                LinearGradient(colors: [Self.page.opacity(0), Self.page], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36)
                    .allowsHitTesting(false)
            }
            VStack(spacing: 6) {
                if center.requesting, center.askTotal > 0 {
                    Text("권한 확인 중 \(center.askedCount)/\(center.askTotal)")
                        .font(.footnote)
                        .foregroundStyle(TanosiTheme.muted)
                        .accessibilityIdentifier("permission-overview-progress")
                }
                Button(action: primaryAction) {
                    Text(primaryTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(TanosiTheme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(TanosiTheme.primary.opacity(center.requesting ? 0.5 : 1), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(center.requesting)
                .accessibilityIdentifier("permission-overview-primary")
                if !center.requesting, deniedOnly {
                    Button("다음에 할게요", action: onFinish)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(TanosiTheme.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("permission-overview-later")
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.page.ignoresSafeArea())
        .foregroundStyle(TanosiTheme.text)
        .tint(TanosiTheme.text)
        .preferredColorScheme(.light)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: center.asking)
        .onChange(of: scenePhase) { _, phase in
            // Back from the Settings app: show what was turned on there.
            guard phase == .active, !center.requesting else { return }
            Task { await center.refresh() }
        }
    }

    private var primaryTitle: String {
        if center.requesting || !pending.isEmpty { return "다음" }
        return hasDenied ? "설정에서 허용하기" : "시작하기"
    }

    private func primaryAction() {
        EntryHaptics.tap()
        if !pending.isEmpty {
            Task { if await center.requestPending() { onFinish() } }
        } else if hasDenied {
            openSettings()
        } else {
            onFinish()
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    @ViewBuilder private func row(_ kind: AppPermissionKind) -> some View {
        let state = center.states[kind] ?? .unavailable
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: Self.symbol(kind))
                .font(.system(size: 20, weight: .regular))
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.name(kind)).font(.system(size: 16, weight: .semibold))
                Text(Self.detail(kind))
                    .font(.system(size: 13))
                    .foregroundStyle(TanosiTheme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 8)
            switch state {
            case .granted:
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TanosiTheme.muted)
                    .accessibilityLabel("허용됨")
            case .denied:
                Button("설정에서 변경", action: openSettings)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                    .disabled(center.requesting)
            case .notDetermined, .unavailable:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(center.asking == kind ? TanosiTheme.primarySoft : .clear, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("permission-row-\(kind.rawValue)")
    }

    static func name(_ kind: AppPermissionKind) -> String {
        switch kind {
        case .notifications: return "알림"
        case .liveActivities: return "실시간 현황"
        case .backgroundRefresh: return "백그라운드"
        case .location: return "위치"
        case .bluetooth: return "블루투스"
        case .microphone: return "마이크"
        case .camera: return "카메라"
        case .photos: return "사진"
        case .calendar: return "캘린더"
        case .contacts: return "연락처"
        case .speechRecognition: return "음성 인식"
        case .alarms: return "알람"
        }
    }

    static func detail(_ kind: AppPermissionKind) -> String {
        switch kind {
        case .notifications: return "대화·보행 안내·배터리 알림 수신"
        case .liveActivities: return "잠금 화면에서 대화·회의 진행 보기"
        case .location: return "길 안내, 주변 장소·날씨 확인"
        case .backgroundRefresh: return "앱을 닫아도 사진 저장·날씨 준비"
        case .bluetooth: return "타노시 안경 찾기와 연결"
        case .microphone: return "음성 대화·통역·회의 기록"
        case .camera: return "사진 촬영과 장면 확인"
        case .photos: return "사진·영상을 사진 앱에 저장"
        case .calendar: return "오늘 일정 확인과 일정 등록"
        case .contacts: return "전화·문자·공유 받는 사람 찾기"
        case .speechRecognition: return "음성 메모를 글자로 변환"
        case .alarms: return "말로 맞춘 알람·타이머 예약"
        }
    }

    static func symbol(_ kind: AppPermissionKind) -> String {
        switch kind {
        case .notifications: return "bell"
        case .liveActivities: return "platter.filled.bottom.iphone"
        case .backgroundRefresh: return "arrow.triangle.2.circlepath"
        case .location: return "location"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .microphone: return "mic"
        case .camera: return "camera"
        case .photos: return "photo.on.rectangle"
        case .calendar: return "calendar"
        case .contacts: return "person.crop.circle"
        case .speechRecognition: return "waveform"
        case .alarms: return "alarm"
        }
    }
}
