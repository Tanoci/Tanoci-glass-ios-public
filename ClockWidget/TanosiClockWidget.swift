import ActivityKit
#if canImport(AlarmKit)
import AlarmKit
#endif
import Foundation
import SwiftUI
import WidgetKit

@main
struct TanosiClockWidgetBundle: WidgetBundle {
    var body: some Widget {
        MeetingRecordingActivity()
        VoiceConversationActivity()
        TimeMachineActivity()
        TranslationActivity()
        GlassesImportActivity()
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { TanosiClockActivity() }
        #endif
    }
}

struct MeetingRecordingActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeetingActivityAttributes.self) { context in
            VStack(spacing: 12) {
                HStack(spacing: 10) {
TanosiActivityMark(fontSize: 14, tint: context.state.isSaved ? .white : TanosiActivityStyle.orange)
RecordingWaveform(phase: context.state.waveformPhase, isActive: context.state.stoppedAt == nil, size: 38, width: 116, tint: context.state.isSaved ? .white : .red)
Spacer(minLength: 0)
Text(timerInterval: context.attributes.startedAt...(context.state.stoppedAt ?? Date.distantFuture), countsDown: false)
.font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.identity)
.foregroundStyle(context.state.isSaved ? .white : .red).frame(minWidth: 58, alignment: .trailing)
.transaction { $0.animation = nil }
MeetingStopControl(isSaving: context.state.stoppedAt != nil && !context.state.isSaved, isSaved: context.state.isSaved, progress: context.state.saveProgress)
}
                Text(context.state.message).font(.system(size: 23, weight: .bold)).foregroundStyle(.white)
            }
            .padding(18).activityBackgroundTint(.black).activitySystemActionForegroundColor(.white).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        TanosiActivityMark(fontSize: 15, tint: context.state.isSaved ? .white : TanosiActivityStyle.orange)
                        RecordingWaveform(phase: context.state.waveformPhase, isActive: context.state.stoppedAt == nil, size: 38, width: 190, tint: context.state.isSaved ? .white : TanosiActivityStyle.orange)
                        Text(timerInterval: context.attributes.startedAt...(context.state.stoppedAt ?? Date.distantFuture), countsDown: false)
                            .monospacedDigit().contentTransition(.identity).foregroundStyle(.white)
                            .frame(minWidth: 52, alignment: .trailing).transaction { $0.animation = nil }
                    }
                }
            } compactLeading: {
                HStack(spacing: 2) {
                    TanosiActivityMark(fontSize: 6, tracking: 0.35, tint: context.state.isSaved ? .white : TanosiActivityStyle.orange)
                    RecordingWaveform(phase: context.state.waveformPhase, isActive: context.state.stoppedAt == nil, size: 8, width: 10, barCount: 5, tint: context.state.isSaved ? .white : TanosiActivityStyle.orange)
                }
            }
                compactTrailing: {
                    Text(timerInterval: context.attributes.startedAt...(context.state.stoppedAt ?? Date.distantFuture), countsDown: false)
                        .monospacedDigit().contentTransition(.identity).foregroundStyle(context.state.isSaved ? .white : .red)
                        .frame(width: 52, alignment: .trailing).transaction { $0.animation = nil }
                }
                minimal: { RecordingWaveform(phase: context.state.waveformPhase, isActive: context.state.stoppedAt == nil, size: 10, width: 28, barCount: 7, tint: context.state.isSaved ? .white : TanosiActivityStyle.orange) }
        }
    }
}

/// AI voice conversation status (#383): the TANOCI logo, what the AI is doing now, and the elapsed time.
struct VoiceConversationActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceConversationActivityAttributes.self) { context in
            VoiceActivityRow(status: context.state.status, title: context.state.title, startedAt: context.state.startedAt,
                             endingProgress: context.state.endingProgress, logo: 52, statusFont: 21, titleFont: 15, timeFont: 19, icon: 22, stop: 44)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .activityBackgroundTint(.black).activitySystemActionForegroundColor(.white).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // One row under the camera, so the logo, the two text lines, the time and the icon share one vertical center.
                DynamicIslandExpandedRegion(.bottom) {
                    VoiceActivityRow(status: context.state.status, title: context.state.title, startedAt: context.state.startedAt,
                                     endingProgress: context.state.endingProgress, logo: 44, statusFont: 19, titleFont: 13, timeFont: 17, icon: 18, stop: 38)
                        .padding(.horizontal, 6).padding(.bottom, 4)
                }
            } compactLeading: {
                TanosiLogoTile(size: 22)
            } compactTrailing: {
                VoiceStatusIcon(status: context.state.status, size: 14)
            } minimal: {
                TanosiLogoTile(size: 22)
            }
        }
    }
}

/// The time machine (#392): the logo, its status ("준비 중 40%", "보관 중", "촬영 중" ...), the recording time,
/// and the "촬영" / "촬영 종료" and "끄기" buttons, like the meeting recording's stop control.
struct TimeMachineActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TimeMachineActivityAttributes.self) { context in
            TimeMachineActivityRow(state: context.state, logo: 52, statusFont: 21, detailFont: 14, timeFont: 19, control: 44)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .activityBackgroundTint(.black).activitySystemActionForegroundColor(.white).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    TimeMachineActivityRow(state: context.state, logo: 44, statusFont: 19, detailFont: 13, timeFont: 17, control: 38)
                        .padding(.horizontal, 6).padding(.bottom, 4)
                }
            } compactLeading: {
                TanosiLogoTile(size: 22)
            } compactTrailing: {
                TimeMachineCompactStatus(state: context.state)
            } minimal: {
                TimeMachineStatusIcon(status: context.state.status, size: 14)
            }
        }
    }
}

/// 안경 사진·영상 가져오기 (#422): AI 대화 알림창처럼 로고 | 상태·개수 | 오른쪽 원형 진행 바.
struct GlassesImportActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GlassesImportActivityAttributes.self) { context in
            GlassesImportActivityRow(state: context.state, logo: 52, titleFont: 20, detailFont: 15, ring: 46)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .activityBackgroundTint(.black).activitySystemActionForegroundColor(.white).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    GlassesImportActivityRow(state: context.state, logo: 44, titleFont: 18, detailFont: 13, ring: 40)
                        .padding(.horizontal, 6).padding(.bottom, 4)
                }
            } compactLeading: {
                TanosiLogoTile(size: 22)
            } compactTrailing: {
                GlassesImportRing(state: context.state, size: 22, lineWidth: 2.5)
            } minimal: {
                GlassesImportRing(state: context.state, size: 22, lineWidth: 2.5)
            }
        }
    }
}

private struct GlassesImportActivityRow: View {
    let state: GlassesImportActivityAttributes.ContentState
    let logo: CGFloat, titleFont: CGFloat, detailFont: CGFloat, ring: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            TanosiLogoTile(size: logo)
            // "..."로 잘리지 않게 한 줄에 두고 글자 크기만 줄인다 (#422).
            VStack(alignment: .leading, spacing: 3) {
                Text(state.title).font(.system(size: titleFont, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.6).allowsTightening(true)
                Text(state.detail).font(.system(size: detailFont)).foregroundStyle(.white.opacity(0.65))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).allowsTightening(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            GlassesImportRing(state: state, size: ring, lineWidth: 4)
        }
    }
}

/// 오른쪽 원형 진행 바 (#422). 가운데에는 상태 아이콘(받는 중·연결 대기·멈춤·완료)만 둔다.
private struct GlassesImportRing: View {
    let state: GlassesImportActivityAttributes.ContentState
    let size: CGFloat
    let lineWidth: CGFloat

    var body: some View {
        let finished = state.status == .finished
        let filled = finished ? 1 : Double(min(max(state.percent, 0), 100)) / 100
        let tint = state.status == .paused || state.status == .waitingForWiFi ? Color.white.opacity(0.6) : TanosiActivityStyle.orange
        ZStack {
            Circle().stroke(.white.opacity(0.22), lineWidth: lineWidth)
            Circle().trim(from: 0, to: filled)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.6), value: filled)
            // 가운데에는 % 숫자 없이 상태 아이콘만 둔다. 진행은 원이 차오르는 것으로 보인다.
            Image(systemName: state.status.symbol).font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(finished ? TanosiActivityStyle.orange : .white)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.title)
    }
}

/// Live interpretation (#408): the app's "한국어" panel, updated as the partner speaks, with ▲▼ to look back
/// and a red "종료" to end interpretation.
struct TranslationActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TranslationActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                TranslationActivityHeader(state: context.state, language: context.attributes.partnerLanguage,
                                          startedAt: context.attributes.startedAt, dark: false)
                TranslationActivityLines(lines: context.state.lines, partnerColor: .black, fontSize: 15, maxHeight: 92)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .activityBackgroundTint(.white).activitySystemActionForegroundColor(.black).foregroundStyle(.black)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        TranslationActivityHeader(state: context.state, language: context.attributes.partnerLanguage,
                                                  startedAt: context.attributes.startedAt, dark: true)
                        // The island has less room: the newest lines stay at the bottom, older ones scroll off the top.
                        TranslationActivityLines(lines: context.state.lines, partnerColor: .white, fontSize: 14, maxHeight: 64)
                    }
                    .padding(.horizontal, 6).padding(.bottom, 4)
                }
            } compactLeading: {
                TanosiLogoTile(size: 22)
            } compactTrailing: {
                Text(context.state.reconnecting ? "연결 중" : "통역 중").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TanosiActivityStyle.orange).lineLimit(1)
            } minimal: {
                TanosiLogoTile(size: 22)
            }
        }
    }
}

private struct TranslationActivityHeader: View {
    let state: TranslationActivityAttributes.ContentState
    let language: String
    let startedAt: Date
    let dark: Bool

    var body: some View {
        HStack(spacing: 8) {
            TanosiLogoTile(size: 24)
            Text(state.status).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(state.reconnecting ? TanosiActivityStyle.orange : (dark ? .white : .black)).lineLimit(1)
            Text("\(language) → 한국어").font(.system(size: 13)).foregroundStyle((dark ? Color.white : .black).opacity(0.55)).lineLimit(1)
            Spacer(minLength: 4)
            // ▲▼ sit left of the time, so the sentences keep the full width.
            TranslationScrollButton(up: true, enabled: state.canScrollUp, dark: dark)
            TranslationScrollButton(up: false, enabled: state.canScrollDown, dark: dark)
            Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
                .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
                .contentTransition(.identity).transaction { $0.animation = nil }
                .foregroundStyle((dark ? Color.white : .black).opacity(0.55)).multilineTextAlignment(.trailing)
                .frame(width: 48, alignment: .trailing)
            // Ends interpretation like the app's 통역 종료 button.
            Button(intent: StopTranslationIntent()) {
                Text("종료").font(.system(size: 14, weight: .semibold)).foregroundStyle(.red)
                    .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("통역 종료")
        }
    }
}

private struct TranslationScrollButton: View {
    let up: Bool
    let enabled: Bool
    let dark: Bool

    var body: some View {
        Button(intent: ScrollTranslationActivityIntent(up: up)) {
            Image(systemName: up ? "chevron.up" : "chevron.down")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle((dark ? Color.white : .black).opacity(enabled ? 0.8 : 0.2))
                .frame(width: 28, height: 28)
                .background(Circle().fill((dark ? Color.white : .black).opacity(enabled ? 0.12 : 0.05)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(up ? "이전 문장" : "다음 문장")
    }
}

private struct TranslationActivityLines: View {
    let lines: [TranslationActivityAttributes.Line]
    let partnerColor: Color
    /// Both sides use the same size and weight, like the app's interpretation screen.
    let fontSize: CGFloat
    /// The Live Activity has a fixed height. Sentences are never cut with "…": the newest stay at the bottom
    /// and what does not fit leaves through the top, like the app's panel scrolling up.
    let maxHeight: CGFloat

    var body: some View {
        if lines.isEmpty {
            Text("상대방이 말하면 한국어로 보여 드려요.").font(.system(size: fontSize))
                .foregroundStyle(partnerColor.opacity(0.5)).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text)
                        .font(.system(size: fontSize))
                        .lineSpacing(6)
                        .foregroundStyle(line.wearer ? TanosiActivityStyle.orange : partnerColor)
                        .multilineTextAlignment(line.wearer ? .trailing : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: line.wearer ? .trailing : .leading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .bottom)
            .clipped()
        }
    }
}

private struct TimeMachineActivityRow: View {
    let state: TimeMachineActivityAttributes.ContentState
    let logo: CGFloat, statusFont: CGFloat, detailFont: CGFloat, timeFont: CGFloat, control: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            TanosiLogoTile(size: logo)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title).font(.system(size: statusFont, weight: .semibold))
                    .foregroundStyle(state.status == .recording ? .red : .white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(state.status.detail).font(.system(size: detailFont)).foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            if state.status == .recording, let started = state.recordingStartedAt {
                Text(timerInterval: started...Date.distantFuture, countsDown: false)
                    .font(.system(size: timeFont, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.identity).transaction { $0.animation = nil }
                    .foregroundStyle(.red).lineLimit(1).frame(width: timeFont * 3.2, alignment: .trailing)
            }
            TimeMachineControls(state: state, size: control)
        }
    }
}

/// "촬영" while the past video is kept, "촬영 종료" while recording, a progress ring while saving,
/// a check when saved, and "끄기" while the time machine is on.
private struct TimeMachineControls: View {
    let state: TimeMachineActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            switch state.status {
            case .ready:
                Button(intent: StartTimeMachineClipIntent()) {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 3).frame(width: size, height: size)
                        Circle().fill(.red).frame(width: size * 0.56, height: size * 0.56)
                    }
                }
                .buttonStyle(.plain).accessibilityLabel("타임머신 촬영")
            case .recording:
                Button(intent: FinishTimeMachineClipIntent()) {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 3).frame(width: size, height: size)
                        RoundedRectangle(cornerRadius: size * 0.125).fill(.red).frame(width: size * 0.42, height: size * 0.42)
                    }
                }
                .buttonStyle(.plain).accessibilityLabel("타임머신 촬영 종료")
            case .saving:
                ProgressView().tint(.white).frame(width: size, height: size)
            case .saved:
                ZStack {
                    Circle().stroke(.white, lineWidth: 3).frame(width: size, height: size)
                    Image(systemName: "checkmark").font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(.white)
                }
                .accessibilityLabel("저장 완료")
            default:
                TimeMachineStatusIcon(status: state.status, size: size * 0.45)
            }
            if state.status != .saving && state.status != .saved && state.status != .waitingForUnlock && state.status != .recording {
                Button(intent: StopTimeMachineIntent()) {
                    Image(systemName: "power").font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(.white)
                        .frame(width: size, height: size)
                        .background(Circle().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain).accessibilityLabel("타임머신 끄기")
            }
        }
    }
}

private struct TimeMachineCompactStatus: View {
    let state: TimeMachineActivityAttributes.ContentState

    var body: some View {
        if state.status == .preparing {
            Text("\(state.percent)%").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(TanosiActivityStyle.orange)
        } else if state.status == .recording, let started = state.recordingStartedAt {
            Text(timerInterval: started...Date.distantFuture, countsDown: false)
                .monospacedDigit().contentTransition(.identity).foregroundStyle(.red)
                .frame(width: 46, alignment: .trailing).transaction { $0.animation = nil }
        } else {
            TimeMachineStatusIcon(status: state.status, size: 14)
        }
    }
}

private struct TimeMachineStatusIcon: View {
    let status: TimeMachineActivityAttributes.Status
    let size: CGFloat

    var body: some View {
        Image(systemName: status.symbol).font(.system(size: size, weight: .semibold))
            .foregroundStyle(status == .recording ? Color.red : status == .waitingForWiFi ? Color.white.opacity(0.7) : TanosiActivityStyle.orange)
            .frame(width: size * 1.4, height: size * 1.4)
            .accessibilityLabel(status.label)
    }
}

/// Logo, status over title (always exactly two lines), time and status icon, all centered vertically.
private struct VoiceActivityRow: View {
    let status: VoiceConversationActivityAttributes.Status
    let title: String
    let startedAt: Date?
    let endingProgress: Double
    let logo: CGFloat, statusFont: CGFloat, titleFont: CGFloat, timeFont: CGFloat, icon: CGFloat, stop: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            TanosiLogoTile(size: logo)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.label).font(.system(size: statusFont, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(title).font(.system(size: titleFont)).foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            // A timer text takes all the width it is offered; a fixed width keeps it from squeezing the status into more lines.
            if let startedAt {
                VoiceElapsed(startedAt: startedAt).font(.system(size: timeFont, weight: .regular, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    .frame(width: timeFont * 4, alignment: .trailing)
            }
            VoiceStatusIcon(status: status, size: icon)
            VoiceStopControl(status: status, progress: endingProgress, size: stop)
        }
    }
}

/// "대화 종료" at the right edge, the same control as the meeting recording's stop (#383).
/// 끝내는 중에는 빨간 네모가 사라지고 원이 흰색으로 부드럽게 차오르며, 끝나면 체크로 바뀐다. 회의 기록 저장과 같은 모양이다 (#397).
private struct VoiceStopControl: View {
    let status: VoiceConversationActivityAttributes.Status
    let progress: Double
    let size: CGFloat

    var body: some View {
        switch status {
        case .ending, .ended:
            // 종료 중과 종료됨을 같은 원 하나로 그린다. 예전에는 종료됨이 다른 화면이라 원이 애니메이션 없이 한 번에 찼다 (#397).
            // 0.5초마다 오는 진행률 사이를 같은 길이의 일정한 속도로 이어 채워서 끊기지 않게 보인다.
            let ended = status == .ended
            let filled = ended ? 1 : progress
            ZStack {
                Circle().stroke(.white.opacity(0.32), lineWidth: 3)
                Circle().trim(from: 0, to: filled)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: ended ? 0.6 : 0.5), value: filled)
                Image(systemName: "checkmark").font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(.white)
                    .opacity(ended ? 1 : 0).scaleEffect(ended ? 1 : 0.6)
                    .animation(.easeOut(duration: 0.3).delay(ended ? 0.5 : 0), value: ended)
            }
            .frame(width: size, height: size)
            .accessibilityLabel(ended ? "AI 대화 종료됨" : "AI 대화 종료 중")
        default:
            Button(intent: StopVoiceConversationIntent()) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 3).frame(width: size, height: size)
                    RoundedRectangle(cornerRadius: size * 0.125).fill(.red).frame(width: size * 0.42, height: size * 0.42)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI 대화 종료")
        }
    }
}

private struct TanosiLogoTile: View {
    let size: CGFloat

    var body: some View {
        // The app icon itself, so the activity shows the same logo as the Home Screen.
        Image("tanoci_activity_logo").resizable().scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityLabel("타노시")
    }
}

private struct VoiceElapsed: View {
    let startedAt: Date

    var body: some View {
        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
            .monospacedDigit().contentTransition(.identity).transaction { $0.animation = nil }
    }
}

private struct VoiceStatusIcon: View {
    let status: VoiceConversationActivityAttributes.Status
    let size: CGFloat

    var body: some View {
        Image(systemName: status.symbol).font(.system(size: size, weight: .semibold))
            .foregroundStyle(status == .standby ? Color.white.opacity(0.7) : TanosiActivityStyle.orange)
            .frame(width: size * 1.4, height: size * 1.4)
            .accessibilityLabel(status.label)
    }
}

private enum TanosiActivityStyle {
    static let orange = Color(red: 1, green: 145.0 / 255, blue: 77.0 / 255)
}

private struct TanosiActivityMark: View {
    var fontSize: CGFloat = 15
    var tracking: CGFloat = 1.1
    var tint = TanosiActivityStyle.orange

    var body: some View {
        Text("TANOCI").font(.system(size: fontSize, weight: .heavy, design: .rounded)).tracking(tracking)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint).accessibilityLabel("타노시")
    }
}

private struct RecordingWaveform: View {
    let phase: Double
    let isActive: Bool
    let size: CGFloat
    let width: CGFloat
    var barCount = 31
    var tint = Color.red

    var body: some View {
        let spacing = width / CGFloat(barCount) * 0.38
        let barWidth = (width - spacing * CGFloat(barCount - 1)) / CGFloat(barCount)
        HStack(spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { index in
                let position = Double(index) / Double(max(1, barCount - 1))
                let envelope = 0.14 + 0.86 * pow(sin(Double.pi * position), 0.75)
                let carrier = 0.08 + 0.92 * (0.5 + 0.5 * sin(position * 4 * Double.pi + phase))
                let shape = isActive ? 0.08 + envelope * carrier * 0.8 : 0.12
                Capsule().fill(LinearGradient(colors: [tint.opacity(0.72), tint, tint.opacity(0.88)], startPoint: .bottom, endPoint: .top))
                    .frame(width: barWidth, height: max(2, size * shape))
            }
        }
        .frame(width: width, height: size)
        // Same length as the app's update interval (1 s), so each update flows into the next without a pause.
        .animation(.linear(duration: 1), value: phase)
        .accessibilityHidden(true)
    }
}


private struct MeetingStopControl: View {
    let isSaving: Bool
    let isSaved: Bool
    let progress: Double

    var body: some View {
        Group {
            if isSaved {
                stopIcon
            } else if isSaving {
                ZStack {
                    Circle().stroke(.white.opacity(0.32), lineWidth: 3)
                    Circle().trim(from: 0, to: progress)
                        .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.55), value: progress)
                }
                .frame(width: 48, height: 48)
                .accessibilityLabel("회의 저장 진행률")
            } else {
                Button(intent: StopMeetingRecordingIntent()) { stopIcon }
                    .buttonStyle(.plain)
                    .accessibilityLabel("회의 기록 종료")
            }
        }
    }

    private var stopIcon: some View {
        ZStack {
            Circle().stroke(.white, lineWidth: 3).frame(width: 48, height: 48)
            if isSaved {
                Image(systemName: "checkmark").font(.system(size: 21, weight: .bold)).foregroundStyle(.white)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 20, height: 20)
            }
        }
    }
}

@available(iOS 26.0, *)
struct TanosiClockActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<TanosiAlarmMetadata>.self) { context in
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(context.attributes.metadata?.title ?? "타노시 타이머", systemImage: "timer").font(.headline)
                    ClockRemaining(mode: context.state.mode).font(.system(size: 32, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                ClockControls(state: context.state)
            }
            .padding(18).activityBackgroundTint(TanosiAlarmMetadata.background)
            .activitySystemActionForegroundColor(.white).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // Name and time stay in one left column, so the time keeps its place when paused;
                // the buttons sit at that column's vertical center.
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("타노시", systemImage: "timer").font(.subheadline.weight(.semibold))
                            .foregroundStyle(TanosiAlarmMetadata.tint)
                        ClockRemaining(mode: context.state.mode).font(.system(size: 34, weight: .semibold, design: .rounded))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 8).padding(.leading, 6).padding(.bottom, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ClockControls(state: context.state)
                        .frame(maxHeight: .infinity, alignment: .center)
                        .padding(.top, 8).padding(.trailing, 4).padding(.bottom, 6)
                }
            } compactLeading: { Image(systemName: "timer").foregroundStyle(TanosiAlarmMetadata.tint) } compactTrailing: {
                ClockRemaining(mode: context.state.mode).frame(maxWidth: 60)
            } minimal: { Image(systemName: "timer").foregroundStyle(TanosiAlarmMetadata.tint) }
        }
    }
}

@available(iOS 26.0, *)
private struct ClockRemaining: View {
    let mode: AlarmPresentationState.Mode

    var body: some View {
        switch mode {
        case .countdown(let value):
            Text(timerInterval: value.startDate...max(value.startDate, value.fireDate), countsDown: true).monospacedDigit()
        case .paused(let value):
            let remaining = value.totalCountdownDuration - value.previouslyElapsedDuration
            let seconds = remaining.isFinite ? Int(min(86_400, max(0, remaining)).rounded(.up)) : 0
            // Same format as the running countdown (m:ss, h:mm:ss), so the digits do not jump when paused.
            Text(seconds >= 3_600 ? String(format: "%d:%02d:%02d", seconds / 3_600, seconds % 3_600 / 60, seconds % 60)
                                  : String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
        case .alert: Text("시간이 됐어요")
        @unknown default: Text("타이머 상태 확인")
        }
    }
}

@available(iOS 26.0, *)
private struct ClockControls: View {
    let state: AlarmPresentationState

    var body: some View {
        HStack(spacing: 10) {
            switch state.mode {
            case .countdown:
                Button(intent: TanosiPauseClock(state.alarmID)) { Image(systemName: "pause.fill") }.accessibilityLabel("일시정지")
            case .paused:
                Button(intent: TanosiResumeClock(state.alarmID)) { Image(systemName: "play.fill") }.accessibilityLabel("계속")
            default: EmptyView()
            }
            Button(intent: TanosiCancelClock(state.alarmID)) { Image(systemName: "stop.fill") }.accessibilityLabel("타이머 종료")
        }.buttonStyle(.bordered).tint(TanosiAlarmMetadata.tint)
    }
}
