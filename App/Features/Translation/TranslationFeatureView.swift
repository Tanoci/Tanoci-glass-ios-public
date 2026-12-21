import SwiftUI
import AVFoundation
import CoreText
import UIKit
import TanosiCore

@MainActor struct TranslationFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var translation: LiveTranslationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var languageMenuOpen = false
    @State private var historyOpen = false
    @State private var enlargedPane: TranslationPane?
    var body: some View {
        Group {
            if workspace.translationSessionOpen {
                conversation.transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                setup.transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
            .animation(reduceMotion ? nil : .interactiveSpring(response: 0.25, dampingFraction: 0.96), value: workspace.translationSessionOpen)
            .onChange(of: workspace.preferences.speakTranslation) { _, value in translation.setAudible(value) }
            .onChange(of: workspace.preferences.partnerLanguage) { _, _ in languageMenuOpen = false }
            .onChange(of: workspace.translationSessionOpen) { _, _ in languageMenuOpen = false }
        .onChange(of: languageMenuOpen) { _, open in
            if !open { NotificationCenter.default.post(name: .featureGuideMenuClosed, object: AppFeature.translation) }
        }
            .onDisappear { languageMenuOpen = false }
            .sheet(isPresented: $historyOpen) { TranslationHistoryView(translation: translation) }
            .sheet(item: $enlargedPane) { pane in
                TranslationExpandedPane(translation: translation, pane: pane,
                    partnerLanguage: workspace.preferences.partnerLanguage.label)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
    }
    private var setup: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    MaterialIcon(icon: .headphones).frame(width: 36, height: 36).padding(18).padding(.top, 14)
                        .foregroundStyle(TanosiTheme.primary)
                    Text("통역 준비").font(.system(size: 26, weight: .bold)).padding(.top, 18).padding(.bottom, 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("상대방 언어").font(.system(size: 17, weight: .bold)).padding(.bottom, 14)
                        Button { languageMenuOpen.toggle() } label: {
                            HStack {
                                Text(workspace.preferences.partnerLanguage.label)
                                    .font(.system(size: 14, weight: .bold)).foregroundStyle(TanosiTheme.text)
                                Spacer()
                                Image(systemName: "chevron.down").foregroundStyle(TanosiTheme.primary)
                            }.padding(.horizontal, 24).frame(maxWidth: .infinity, minHeight: 56)
                                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(TanosiTheme.outline, lineWidth: 1))
                                .contentShape(RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(.plain)
                            .accessibilityLabel("상대방 언어 선택")
                            .accessibilityValue("현재 선택: \(workspace.preferences.partnerLanguage.label)")
.modifier(FeatureGuideTarget(route: .translation, shape: .rounded(14)))
                            .anchorPreference(key: TranslationLanguageMenuAnchor.self, value: .bounds) { $0 }
                            .padding(.bottom, 10)
                        Toggle(isOn: $workspace.preferences.speakTranslation) {
                            Text("번역을 소리로 읽기").font(.system(size: 16, weight: .semibold))
                            setupNotice("내 말 → 폰 · 상대방 말 → 안경")
                        }
                        .padding(.vertical, 12)
                        .modifier(FeatureGuideTarget(route: .translation, shape: .rounded(16), step: "speak"))
                    }.padding(20).padding(.top, 8).background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 24))
                }.padding(.bottom, 16)
            }
            Button { workspace.translationSessionOpen = true } label: {
                Text("통역 화면 열기").font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity, minHeight: 64)
                    .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 22)).foregroundStyle(TanosiTheme.onPrimary)
            }.buttonStyle(.plain)
                .modifier(FeatureGuideTarget(route: .translation, shape: .rounded(22), step: "open"))
                .padding(.top, 12)
        }.padding(.horizontal, 24).padding(.vertical, 22)
            .accessibilityHidden(languageMenuOpen)
            .overlayPreferenceValue(TranslationLanguageMenuAnchor.self) { anchor in
                if languageMenuOpen, let anchor {
                    GeometryReader { geometry in
                        let button = geometry[anchor]
                        let width = min(320, max(0, geometry.size.width - 16))
                        let height = min(320, max(0, geometry.size.height - 16))
                        let x = min(max(8, button.minX), max(8, geometry.size.width - width - 8))
                        let y = min(max(8, button.maxY), max(8, geometry.size.height - height - 8))
                        ZStack(alignment: .topLeading) {
                            Color.clear.contentShape(Rectangle()).onTapGesture { languageMenuOpen = false }
                                .accessibilityHidden(true)
                            languageMenu.frame(width: width, height: height)
                                .background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 8))
                                .shadow(color: TanosiTheme.shadowDark.opacity(0.7), radius: 8, y: 4)
                                .offset(x: x, y: y)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }.accessibilityAction(.escape) { languageMenuOpen = false }
                }
            }
    }
    private func setupNotice(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var languageMenu: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(PartnerLanguage.pickerCases, id: \.self) { language in
                        let selected = workspace.preferences.partnerLanguage == language
                        Button {
                            languageMenuOpen = false
                            workspace.preferences.partnerLanguage = language
                        } label: {
                            Text(language.label).font(.system(size: 14, weight: selected ? .bold : .regular))
                                .foregroundStyle(selected ? TanosiTheme.primary : TanosiTheme.text)
                                .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(language)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.vertical, 8)
            }.onAppear { reader.scrollTo(workspace.preferences.partnerLanguage, anchor: .center) }
        }
    }
    private var conversation: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("통역").font(.system(size: 24, weight: .bold))
                Spacer(minLength: 4)
                Button("통역 기록") { historyOpen = true }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TanosiTheme.highlight)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 48)
                    .accessibilityIdentifier("translation-history")
            .modifier(FeatureGuideTarget(route: .translation, step: "history"))
            Button {
                workspace.preferences.speakTranslation.toggle()
            } label: {
                Image(systemName: workspace.preferences.speakTranslation ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(workspace.preferences.speakTranslation ? TanosiTheme.highlight : TanosiTheme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
            .buttonStyle(.plain)
            .accessibilityLabel(workspace.preferences.speakTranslation ? "번역 음성 켜짐" : "번역 음성 꺼짐")
            .accessibilityIdentifier("translation-audible")
            .modifier(FeatureGuideTarget(route: .translation, shape: .circle, step: "audible"))
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 16).padding(.bottom, 14)
            if translation.phase == .choosingOutput { outputSelection.padding(.bottom, 10) }
            TranslationLanguagePane(title: workspace.preferences.partnerLanguage.label,
                lines: lines(foreign: true), alwaysFollow: true, resetID: translation.displaySessionID) { EmptyView() }
                .contentShape(RoundedRectangle(cornerRadius: 20))
                .onTapGesture { enlargedPane = .partner }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("두 번 탭하여 상대 화면 크게 보기")
                .modifier(FeatureGuideTarget(route: .translation, shape: .rounded(20), step: "pane"))
                .rotationEffect(.degrees(translation.facingEachOther ? 180 : 0))
            Button(translation.facingEachOther ? "마주보기 켜짐" : "마주보기 꺼짐") { translation.facingEachOther.toggle() }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(translation.facingEachOther ? TanosiTheme.primary : TanosiTheme.muted)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
                .modifier(FeatureGuideTarget(route: .translation, step: "facing"))
            TranslationLanguagePane(title: "한국어", lines: lines(foreign: false),
                alwaysFollow: true, resetID: translation.displaySessionID) {
                EmptyView()
            }
            .contentShape(RoundedRectangle(cornerRadius: 20))
            .onTapGesture { enlargedPane = .korean }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("두 번 탭하여 내 화면 크게 보기")
            HStack {
                Text(activeStatus).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
                Spacer()
            }.font(.system(size: 13)).padding(.vertical, 10)
            if let message = translation.message {
                Text(message).font(.system(size: 14)).foregroundStyle(TanosiTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
            }
            Button {
                if translation.phase == .choosingOutput, let candidate = translation.candidate {
                    translation.confirmOutput(candidate.id)
                } else if translation.isRunning {
                    let endedByUser = translation.phase == .active
                    let drain = endedByUser && !translation.audioRecovering
                    Task {
                        await translation.stop(drain: drain)
                        if translation.hasPendingConversation { await translation.saveEndedConversation() }
                    }
                } else if translation.hasPendingConversation {
                    Task { await translation.saveEndedConversation() }
                } else { translation.begin(language: workspace.preferences.partnerLanguage, audible: workspace.preferences.speakTranslation) }
            } label: {
                HStack(spacing: 10) {
                    if translation.phase == .preparing || translation.phase == .reconnecting || translation.phase == .stopping { ProgressView().tint(buttonForeground) }
                    Text(buttonTitle).font(.system(size: 18, weight: .bold))
                }.frame(maxWidth: .infinity, minHeight: 68)
                    .foregroundStyle(buttonForeground).background(buttonBackground, in: RoundedRectangle(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .disabled(translation.phase == .choosingOutput && translation.candidate == nil)
            .accessibilityIdentifier("translation-start-stop")
            .modifier(FeatureGuideTarget(route: .translation, shape: .rounded(22), step: "start"))
            .padding(.bottom, 16)
        }.padding(.horizontal, 20)
    }
    private var outputSelection: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: translation.candidate == nil ? "airplayaudio" : "checkmark.circle.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(translation.candidate == nil ? TanosiTheme.muted : TanosiTheme.highlight)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 4) {
                if let candidate = translation.candidate {
                    Text(candidate.name.isEmpty ? "Bluetooth 오디오" : candidate.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                    Text(EarphoneOutputPreference.isEnabled() ? "이어폰 소리 출력 · 아래에서 통역 시작" : "안경 소리 출력 · 아래에서 통역 시작")
                        .font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                } else {
                    Text(EarphoneOutputPreference.isEnabled() ? "이어폰 소리 출력을 선택해 주세요" : "안경 소리 출력을 선택해 주세요")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                    Text("오른쪽 위 출력 아이콘에서 선택하면 다음에도 기억합니다.")
                        .font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                    Button("출력 다시 확인", action: translation.refreshOutput)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TanosiTheme.highlight)
                        .frame(minHeight: 44, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 8)
    }
    private var buttonTitle: String {
        switch translation.phase {
        case .active: return "통역 중 · 눌러서 종료"
        case .reconnecting: return "연결 중 · 눌러서 취소"
        case .preparing: return "연결 중 · 눌러서 취소"
        case .stopping: return "종료 중 · 눌러서 취소"
        case .choosingOutput:
            // #432 이어폰 모드에서는 이어폰을 출력으로 고른다.
            if EarphoneOutputPreference.isEnabled() {
                return translation.candidate == nil ? "오른쪽 위에서 이어폰을 선택해 주세요" : "이 이어폰으로 듣기 · 통역 시작"
            }
            return translation.candidate == nil ? "오른쪽 위에서 안경 출력 기기를 선택해 주세요" : "이 기기가 안경이에요 · 통역 시작"
        case .idle, .failed: return translation.hasPendingConversation ? "통역 종료 · 기록 저장" : "눌러서 통역 시작"
        }
    }
    private var activeStatus: String {
        guard translation.phase == .active else { return "" }
        if translation.audioRecovering { return "안경 오디오 경로를 복구하고 있어요." }
        if translation.partnerConnecting { return "상대방 연결 복구 중 · 내 말 통역은 계속됩니다." }
        if translation.wearerConnecting { return "내 말 연결 복구 중 · 상대방 통역은 계속됩니다." }
        return "통역 중"
    }
    private var buttonBackground: Color {
        switch translation.phase {
        case .active: return TanosiTheme.danger
        case .preparing, .reconnecting, .stopping: return TanosiTheme.surfaceVariant
        case .choosingOutput: return translation.candidate == nil ? TanosiTheme.surfaceVariant : TanosiTheme.primary
        case .idle, .failed: return TanosiTheme.primary
        }
    }
    private var buttonForeground: Color {
        switch translation.phase {
        case .preparing, .reconnecting, .stopping: return TanosiTheme.muted
        case .choosingOutput: return translation.candidate == nil ? TanosiTheme.muted : TanosiTheme.onPrimary
        case .active: return TanosiTheme.onPrimary
        case .idle, .failed: return TanosiTheme.onPrimary
        }
    }
    private func lines(foreign: Bool) -> [TranslationDisplayLine] {
        TranslationDisplayLines.make(translation: translation, foreign: foreign)
    }

}

private enum TranslationPane: String, Identifiable {
    case partner, korean
    var id: String { rawValue }
}

@MainActor private enum TranslationDisplayLines {
    static func make(translation: LiveTranslationModel, foreign: Bool) -> [TranslationDisplayLine] {
        var lines = translation.turns.compactMap { turn -> TranslationDisplayLine? in
            let text = foreign ? (turn.fromWearer ? turn.translatedText : turn.sourceText)
                : (turn.fromWearer ? turn.sourceText : turn.translatedText)
            return text.isEmpty ? nil : .init(
                id: turn.id,
                text: text,
                owner: turn.fromWearer,
                highlighted: turn.fromWearer
            )
        }
        if foreign {
            var merged: [TranslationDisplayLine] = []
            for line in lines {
                if !line.owner, (line.id.contains(":source:") || line.id.contains(":source-only:")) {
                    let words = line.text.lowercased().split { !$0.isLetter && !$0.isNumber }
                    if words.count >= 3, let previous = merged.lastIndex(where: {
                        !$0.owner && ($0.id.contains(":source:") || $0.id.contains(":source-only:")) &&
                        $0.text.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(3).elementsEqual(words.prefix(3))
                    }) {
                        merged.remove(at: previous)
                    }
                }
                merged.append(line)
            }
            lines = merged
        }
        if !foreign {
            var seenWearerText = Set<String>()
            lines = Array(lines.reversed().filter { line in
                guard line.owner else { return true }
                let key = line.text.filter { $0.isLetter || $0.isNumber }.lowercased()
                return seenWearerText.insert(key).inserted
            }.reversed())
        }
        let wearerText = foreign ? translation.wearerDraft : translation.wearerHeard
        let partnerText = foreign ? translation.partnerHeard : translation.partnerDraft
        let wearerLine = TranslationDisplayLine(
            id: "current-wearer-\(foreign)", text: wearerText, owner: true, highlighted: true
        )
        let partnerLine = TranslationDisplayLine(
            id: "current-partner-\(foreign)", text: partnerText, owner: false, highlighted: false
        )
        let liveLines = translation.activeDirection == true ? [partnerLine, wearerLine] : [wearerLine, partnerLine]
        for line in liveLines where !line.text.isEmpty && !lines.contains(where: { $0.owner == line.owner && $0.text == line.text }) {
            if !foreign && line.owner && lines.contains(where: { $0.owner && ($0.text.hasPrefix(line.text) || line.text.hasPrefix($0.text)) }) {
                continue
            }
            lines.append(line)
        }
        let distinct = lines.enumerated().compactMap { index, line in
            index > 0 && lines[index - 1].owner == line.owner && lines[index - 1].text == line.text ? nil : line
        }
        var grouped: [TranslationDisplayLine] = []
        var sentencesInGroup = 0
        for line in distinct {
            if let previous = grouped.last, previous.owner == line.owner,
               sentencesInGroup < 2, previous.text.count + line.text.count < 100 {
                grouped[grouped.count - 1] = TranslationDisplayLine(
                    id: previous.id, text: previous.text + " " + line.text,
                    owner: line.owner, highlighted: line.highlighted)
                sentencesInGroup += 1
            } else {
                grouped.append(line)
                sentencesInGroup = 1
            }
        }
        return grouped
    }
}

private struct TranslationLanguageMenuAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

private struct TranslationDisplayLine: Identifiable, Equatable {
    let id: String
    let text: String
    let owner: Bool
    let highlighted: Bool
}
private struct TranslationTailPreference: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
@MainActor private struct TranslationExpandedPane: View {
    @ObservedObject var translation: LiveTranslationModel
    let pane: TranslationPane
    let partnerLanguage: String
    @Environment(\.dismiss) private var dismiss

    private var foreign: Bool { pane == .partner }
    private var title: String { foreign ? partnerLanguage : "한국어" }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 22, weight: .bold))
                    Text(translation.isRunning ? "실시간 통역 중" : "통역 대기 중")
                        .font(.system(size: 13))
                        .foregroundStyle(TanosiTheme.muted)
                }
                Spacer()
                Button("닫기") { dismiss() }
                    .font(.system(size: 16, weight: .semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            TranslationLanguagePane(title: title,
                lines: TranslationDisplayLines.make(translation: translation, foreign: foreign),
                alwaysFollow: true, resetID: translation.displaySessionID,
                textSize: 19, lineSpacing: 6) { EmptyView() }
        }
        .padding(20)
        .background(TanosiTheme.background)
    }
}
private struct TranslationLanguagePane<Trailing: View>: View {
    let title: String
    let lines: [TranslationDisplayLine]
    let alwaysFollow: Bool
    let resetID: UUID
    var textSize: CGFloat = 16
    var lineSpacing: CGFloat = 3
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var followTail = true
    @State private var coordinateID = UUID()
    @State private var visibleLines: [TranslationDisplayLine] = []
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
                Spacer(minLength: 0); trailing()
            }
            GeometryReader { geometry in
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(visibleLines) { line in
                                Text(line.text).font(.system(size: textSize, weight: .medium))
                                    .foregroundStyle(line.highlighted ? TanosiTheme.highlight : TanosiTheme.text)
                                    .lineSpacing(lineSpacing)
                                    .multilineTextAlignment(line.owner ? .trailing : .leading)
                                    .frame(maxWidth: .infinity, alignment: line.owner ? .trailing : .leading)
                                    .textSelection(.enabled)
                                    .transition(.opacity.combined(with: .offset(y: 4)))
                            }
                            Color.clear.frame(height: 24).id("tail")
                                .background(GeometryReader { marker in
                                    Color.clear.preference(key: TranslationTailPreference.self,
                                        value: marker.frame(in: .named(coordinateID)).maxY)
                                })
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.coordinateSpace(name: coordinateID)
                        .onAppear { visibleLines = lines }
                        .onChange(of: resetID) { _, _ in visibleLines = lines }
                        .onChange(of: lines) { _, updated in
                            withAnimation(.easeOut(duration: 0.16)) {
                                visibleLines = updated
                            }
                        }
                        .onPreferenceChange(TranslationTailPreference.self) { bottom in followTail = bottom <= geometry.size.height + 240 }
                        .onAppear { reader.scrollTo("tail", anchor: .bottom) }
                        .onChange(of: lines) { _, _ in
                            Task { @MainActor in
                                await Task.yield()
                                if alwaysFollow || followTail { reader.scrollTo("tail", anchor: .bottom) }
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: lines.map(\.id))
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 20))
    }
}


@MainActor private struct TranslationHistoryView: View {
    @ObservedObject var translation: LiveTranslationModel
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVAudioPlayer?
    @State private var playingID: UUID?
    @State private var playbackWatcher: Task<Void, Never>?
    @State private var searchOpen = false
    @State private var searchText = ""
    @State private var pendingDelete: TranslationHistoryRecord?
    @State private var speakerFilter: SpeakerFilter = .all
    @State private var shareURL: URL?
    @State private var shareError: String?

    private enum SpeakerFilter: String, CaseIterable {
        case all = "전체", wearer = "내 말", partner = "상대방"
    }

    private var folderLanguages: [String?] {
        Array(Set(translation.visibleHistory.map(\.partnerLanguage)))
            .sorted { languageName($0) < languageName($1) }
    }

    private func languageName(_ code: String?) -> String {
        guard let code else { return "언어 미지정" }
        if code == PartnerLanguage.thai.providerCode { return PartnerLanguage.thai.label }
        let normalized = code.lowercased()
        if let language = (PartnerLanguage.allCases + PartnerLanguage.unverifiedCases).first(where: { $0.providerCode.lowercased() == normalized }) {
            return language.label
        }
        // A code this build does not list (an older or newer record): the Korean name iOS knows, never the bare code.
        if let name = Locale(identifier: "ko_KR").localizedString(forLanguageCode: normalized), name.lowercased() != normalized {
            return name
        }
        return code
    }

    private func records(for code: String?) -> [TranslationHistoryRecord] {
        translation.visibleHistory.filter { $0.partnerLanguage == code }.reversed()
    }

    private var searchResults: [TranslationHistoryRecord] {
        translation.visibleHistory.filter { record in
            record.turns.contains { turn in
                turn.sourceText.localizedCaseInsensitiveContains(searchText) ||
                turn.translatedText.localizedCaseInsensitiveContains(searchText)
            }
        }.reversed()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if searchOpen {
                    TextField("대화 내용 검색", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .accessibilityIdentifier("translation-history-search-field")
                }
                if translation.historyLoading && translation.visibleHistory.isEmpty {
                    ProgressView("통역 기록 불러오는 중")
                } else if translation.visibleHistory.isEmpty {
                    ContentUnavailableView("아직 통역 기록이 없어요", systemImage: "text.bubble",
                                           description: Text("통역을 종료하면 대화가 기록됩니다."))
                } else if searchOpen && !searchText.isEmpty {
                    if searchResults.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    } else {
                        recordList(searchResults)
                    }
                } else {
                    List {
                        ForEach(folderLanguages, id: \.self) { code in
                            NavigationLink {
                                recordList(records(for: code))
                                    .navigationTitle(languageName(code))
                            } label: {
                                Label {
                                    HStack {
                                        Text(languageName(code))
                                        Spacer()
                                        Text("\(records(for: code).count)개")
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: { Image(systemName: "folder") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("통역 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        searchOpen.toggle()
                        if !searchOpen { searchText = "" }
                    } label: {
                        Image(systemName: searchOpen ? "xmark" : "magnifyingglass")
                    }
                    .accessibilityLabel(searchOpen ? "검색 닫기" : "대화 검색")
                }
            }
            .onDisappear { playbackWatcher?.cancel(); player?.stop(); player = nil; playingID = nil }
            .systemAlert("통역 기록 오류", isPresented: Binding(
                get: { translation.historyError != nil }, set: { if !$0 { translation.clearHistoryError() } }
            )) {
                Button("확인") { translation.clearHistoryError() }
            } message: { Text(translation.historyError ?? "") }
        }
    }

    private func recordList(_ records: [TranslationHistoryRecord]) -> some View {
        List(records) { record in
            NavigationLink {
                recordDetail(record)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(record.startedAt?.formatted(date: .abbreviated, time: .shortened) ?? "이전 통역")
                        .font(.headline)
                    Text("\(languageName(record.partnerLanguage)) · \(record.turns.count)문장")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(record.turns.first?.sourceText ?? "대화 내용 없음")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func recordDetail(_ record: TranslationHistoryRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(record.startedAt?.formatted(date: .complete, time: .shortened) ?? "이전 통역")
                    .font(.headline)
                Picker("대화 필터", selection: $speakerFilter) {
                    ForEach(SpeakerFilter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("translation-history-speaker-filter")
                ForEach(record.turns.filter { speakerFilter == .all || $0.fromWearer == (speakerFilter == .wearer) }) { turn in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(turn.fromWearer ? "내 말" : "상대방")
                            .font(.caption).foregroundStyle(TanosiTheme.muted)
                        Text(turn.sourceText.isEmpty ? "원문 없음" : turn.sourceText)
                            .foregroundStyle(turn.fromWearer ? TanosiTheme.highlight : TanosiTheme.text)
                        if !turn.translatedText.isEmpty {
                            Text(turn.translatedText).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    .textSelection(.enabled)
                }
                if record.turns.contains(where: { $0.audioPCM?.isEmpty == false }) {
                    Button {
                        if playingID == record.id { player?.stop(); player = nil; playingID = nil }
                        else { play(record.turns, id: record.id) }
                    } label: {
                        Label(playingID == record.id ? "재생 중지" : "전체 통역 듣기",
                              systemImage: playingID == record.id ? "stop.fill" : "speaker.wave.2.fill")
                    }
                    .frame(minHeight: 44)
            }
            }.padding(20)
        }
        .navigationTitle(languageName(record.partnerLanguage))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) { pendingDelete = record } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("대화 삭제")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { sharePDF(record) } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(record.turns.isEmpty)
                .accessibilityLabel("대화 PDF 공유")
                .accessibilityIdentifier("translation-history-share-pdf")
            }
        }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { isPresented in
            guard !isPresented else { return }
            if let shareURL { try? FileManager.default.removeItem(at: shareURL.deletingLastPathComponent()) }
            shareURL = nil
        })) {
            if let shareURL { MeetingPDFShareSheet(url: shareURL) }
        }
        .systemAlert("PDF를 만들지 못했어요", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("확인", role: .cancel) { shareError = nil }
        } message: { Text(shareError ?? "") }
        .systemAlert("이 대화를 삭제할까요?", isPresented: Binding(
            get: { pendingDelete?.id == record.id },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("취소", role: .cancel) { pendingDelete = nil }
            Button("삭제", role: .destructive) {
                pendingDelete = nil
                Task { if await translation.deleteHistory(record) { dismiss() } }
            }
        } message: {
            Text("삭제한 대화 기록은 복구할 수 없습니다.")
        }
    }

    private func sharePDF(_ record: TranslationHistoryRecord) {
        do {
            shareURL = try TranslationPDFRenderer.make(
                record,
                language: languageName(record.partnerLanguage),
                dateText: record.startedAt?.formatted(date: .complete, time: .shortened) ?? "이전 통역"
            )
        } catch {
            shareError = "통역 대화를 A4 PDF로 변환하지 못했습니다."
        }
    }

    private func play(_ turns: [TranslationHistoryTurn], id: UUID) {
        playbackWatcher?.cancel(); player?.stop()
        var pcm = Data()
        for turn in turns {
            guard let clip = turn.audioPCM, !clip.isEmpty else { continue }
            if !pcm.isEmpty { pcm.append(Data(repeating: 0, count: 9_600)) }
            pcm.append(clip)
        }
        guard !pcm.isEmpty, pcm.count <= Int(UInt32.max) - 36 else { playingID = nil; return }
        var wav = Data()
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        func half(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: "RIFF".utf8); word(UInt32(pcm.count + 36))
        wav.append(contentsOf: "WAVEfmt ".utf8); word(16); half(1); half(1)
        word(24_000); word(48_000); half(2); half(16)
        wav.append(contentsOf: "data".utf8); word(UInt32(pcm.count)); wav.append(pcm)
        do {
            let next = try AVAudioPlayer(data: wav)
            next.prepareToPlay()
            guard next.play() else { playingID = nil; return }
            player = next; playingID = id
            playbackWatcher = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(Double(pcm.count) / 48_000 * 1_000_000_000) + 200_000_000)
                if playingID == id, player?.isPlaying == false { playingID = nil; player = nil }
            }
        } catch { playingID = nil }
    }
}

/// The whole conversation of one translation record as an A4 PDF, laid out like the history detail screen:
/// a speaker label, the original sentence (orange for the wearer) and its translation in grey.
enum TranslationPDFRenderer {
    private static let pageSize = CGSize(width: 595.28, height: 841.89)
    private static let margin: CGFloat = 48
    // Fixed colours so a PDF made in dark mode still prints as dark text on white.
    private static let accent = UIColor(red: 1, green: 0.35294, blue: 0.12157, alpha: 1)
    private static let ink = UIColor(white: 0.08, alpha: 1)
    private static let muted = UIColor(white: 0.55, alpha: 1)
    private static let secondary = UIColor(white: 0.45, alpha: 1)

    static func make(_ record: TranslationHistoryRecord, language: String, dateText: String) throws -> URL {
        let text = NSMutableAttributedString()

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.paragraphSpacing = 6
        text.append(NSAttributedString(string: "\(language) 통역 기록\n", attributes: [
            .font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: ink, .paragraphStyle: titleParagraph
        ]))
        let dateParagraph = NSMutableParagraphStyle()
        dateParagraph.paragraphSpacing = 10
        text.append(NSAttributedString(string: "\(dateText)  ·  \(record.turns.count)문장\n", attributes: [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: ink, .paragraphStyle: dateParagraph
        ]))

        for turn in record.turns {
            let labelParagraph = NSMutableParagraphStyle()
            labelParagraph.paragraphSpacingBefore = 18
            labelParagraph.paragraphSpacing = 5
            text.append(NSAttributedString(string: (turn.fromWearer ? "내 말" : "상대방") + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: muted, .paragraphStyle: labelParagraph
            ]))
            let sourceParagraph = NSMutableParagraphStyle()
            sourceParagraph.lineSpacing = 3
            sourceParagraph.paragraphSpacing = 5
            let source = turn.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            text.append(NSAttributedString(string: (source.isEmpty ? "원문 없음" : source) + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: 15), .foregroundColor: turn.fromWearer ? accent : ink, .paragraphStyle: sourceParagraph
            ]))
            let translated = turn.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !translated.isEmpty {
                let translationParagraph = NSMutableParagraphStyle()
                translationParagraph.lineSpacing = 3
                text.append(NSAttributedString(string: translated + "\n", attributes: [
                    .font: UIFont.systemFont(ofSize: 14), .foregroundColor: secondary, .paragraphStyle: translationParagraph
                ]))
            }
        }

        let date = DateFormatter()
        date.locale = Locale(identifier: "ko_KR")
        date.dateFormat = "yyyy년 M월 d일"
        let safeLanguage = language.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(date.string(from: record.startedAt ?? Date())) \(safeLanguage) 통역기록.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        do {
            try renderer.writePDF(to: url) { context in
                var location = 0
                while location < text.length {
                    context.beginPage()
                    let path = CGMutablePath()
                    path.addRect(CGRect(x: margin, y: margin, width: pageSize.width - margin * 2, height: pageSize.height - margin * 2))
                    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
                    context.cgContext.saveGState()
                    context.cgContext.translateBy(x: 0, y: pageSize.height)
                    context.cgContext.scaleBy(x: 1, y: -1)
                    CTFrameDraw(frame, context.cgContext)
                    context.cgContext.restoreGState()
                    let visibleLength = CTFrameGetVisibleStringRange(frame).length
                    guard visibleLength > 0 else { break }
                    location += visibleLength
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return url
    }
}
