import SwiftUI
import CoreText
import UIKit
import TanosiCore

@MainActor struct RecordsFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject private var meeting: MeetingRecorderModel
    @ObservedObject private var memo: VoiceMemoRecorderModel
    var showRecordList = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var recordingBusy: Bool { meeting.isBusy || memo.isBusy }
    @State private var meetingConsent = false
    @State private var recoveryConsent = false
    @State private var isSavingMeetingTask = false
    @FocusState private var memoTitleFocused: Bool
    init(workspace: FeatureWorkspace, showRecordList: Bool = false) {
        self.workspace = workspace; self.meeting = workspace.meetings; self.memo = workspace.voiceMemos
        self.showRecordList = showRecordList
    }
    var body: some View {
        Group {
            if let record = showRecordList ? nil : workspace.selectedRecord {
            FeatureScroll(title: record.title) {
                if record.kind == .meeting {
                    let rawTasks = record.taskCandidates.isEmpty ? MeetingRecordPolicy.taskCandidates(from: record.summary) : record.taskCandidates
                    let tasks = rawTasks.enumerated().compactMap { index, task -> (Int, String)? in
                        let cleaned = MeetingRecordPolicy.displaySummary(task).trimmingCharacters(in: .whitespacesAndNewlines)
                        return cleaned.isEmpty ? nil : (index, cleaned)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "calendar")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(TanosiTheme.primary)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(MeetingRecordPolicy.savedDate(record.createdAt))
                                .font(.system(size: 15, weight: .semibold))
                            if let duration = record.durationMillis {
                                Text("녹음 \(MeetingRecordPolicy.duration(duration))")
                                    .font(.system(size: 13)).foregroundStyle(TanosiTheme.muted)
                            }
}
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    VStack(alignment: .leading, spacing: 14) {
                        Label("회의 요약", systemImage: "text.alignleft")
                            .font(.system(size: 18, weight: .bold)).foregroundStyle(TanosiTheme.primary)
                        meetingSummary(record.summary, tasks: tasks.map { $0.1 })
                    }
                    if !tasks.isEmpty { meetingTaskList(record: record, tasks: tasks) }
                    MeetingTranscriptView(id: record.id, fallback: record.transcript, journal: meeting.journal)
                } else {
                    FeatureCaption(record.kind.label)
                    RecordPanel {
                        HStack { FeatureCaption("저장 시간"); Spacer(); Text(MeetingRecordPolicy.savedDate(record.createdAt)).fontWeight(.semibold) }
                        if let duration = record.durationMillis {
                            Divider()
                            HStack { FeatureCaption("녹음 시간"); Spacer(); Text(MeetingRecordPolicy.duration(duration)).fontWeight(.semibold).monospacedDigit() }
                        }
                        Divider()
                        HStack { FeatureCaption("저장 위치"); Spacer(); Text("이 기기") }
                    }
                    RecordPanel {
                        Text("음성인식·추출 텍스트").font(.system(size: 16, weight: .semibold)).foregroundStyle(TanosiTheme.primary)
                        Text(record.transcript.isEmpty ? "저장된 텍스트가 없습니다." : record.transcript).textSelection(.enabled)
                    }
                    RecordPanel {
                        Text("AI 요약").font(.system(size: 16, weight: .semibold)).foregroundStyle(TanosiTheme.primary)
                        Text(record.summary.isEmpty ? "저장된 요약이 없습니다." : record.summary).textSelection(.enabled)
                    }
                    taskCard(record.taskCandidates, title: "할 일 후보")
                }
            }
            .transition(.identity)
        } else {
            FeatureScroll(title: "") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(memo.phase == .recording ? "음성 메모 녹음 중" : memo.isBusy ? "음성 메모를 저장하는 중" : meeting.phase == .recording ? "회의 기록 중" : meeting.isBusy ? "회의를 정리하는 중" : workspace.preferences.meetingKind.label)
                        .font(.system(size: 30, weight: .bold))
                    if workspace.preferences.meetingKind == .meeting, !recordingBusy {
                        Text("요약 · 결정 사항 · 할 일").font(.system(size: 15)).foregroundStyle(TanosiTheme.muted)
                    }
                    HStack(spacing: 8) {
                        ForEach(MeetingKind.allCases, id: \.self) { kind in
                            let isSelected = workspace.preferences.meetingKind == kind
                            let foreground: Color = isSelected ? TanosiTheme.onPrimary : TanosiTheme.muted
                            let border: Color = isSelected ? .clear : TanosiTheme.outline
                            Button { workspace.preferences.meetingKind = kind; memoTitleFocused = false } label: {
                                Text(kind.label).font(.system(size: 16, weight: .semibold))
                                    .frame(maxWidth: .infinity, minHeight: 52)
                                    .foregroundStyle(foreground)
                                    .background(isSelected ? TanosiTheme.primary : .clear, in: Capsule())
                                    .overlay(Capsule().strokeBorder(border))
                                    .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
                        .modifier(FeatureGuideTarget(route: .records, shape: .rounded(26), step: "kind"))
                        }
                    }.disabled(recordingBusy).padding(.top, 8)
                    Group {
                        if workspace.preferences.meetingKind == .voiceMemo {
                            memoTitleInput
                        } else {
                            EmptyView()
                        }
                    }
                    if let warning = memo.recognitionWarning, workspace.preferences.meetingKind == .voiceMemo { FeatureCaption(warning) }
                    if memo.phase == .recording {
                        Text(MeetingRecordPolicy.duration(Int64(memo.elapsedSeconds * 1_000)))
                            .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        Button("음성 메모 종료 및 저장") { memo.stopAndSave(title: workspace.memoTitle) }.buttonStyle(TanosiPrimaryButtonStyle(destructive: true, minHeight: 58))
                    } else if memo.isBusy {
                        ProgressView(memo.phase == .preparing ? "녹음 준비 중" : "음성 메모 저장 중")
                    } else if meeting.phase == .recording {
                        Text(MeetingRecordPolicy.duration(Int64(meeting.elapsedSeconds * 1_000)))
                            .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        Button("회의 종료하고 요약") { meeting.stopAndSave() }.buttonStyle(TanosiPrimaryButtonStyle(destructive: true, minHeight: 58))
                    } else {
                        Button(workspace.preferences.meetingKind == .meeting ? "회의 기록 시작" : "음성 메모 시작") {
                        if workspace.preferences.meetingKind == .meeting {
                            if workspace.preferences.meetingConsentAccepted != true || workspace.preferences.promptMeetingConsentEachTime == true {
                                meetingConsent = true
                            } else {
                                meeting.start(keepAudio: workspace.preferences.keepMeetingAudio)
                            }
                        }
                            else {
                                memo.start(title: workspace.memoTitle)
                                if memo.phase == .preparing { workspace.memoTitle = "" }
                                memoTitleFocused = false
                            }
                        }.buttonStyle(TanosiPrimaryButtonStyle(minHeight: 58)).disabled(recordingBusy)
.modifier(FeatureGuideTarget(route: .records))
                    }
                    FeatureCaption(workspace.preferences.meetingKind == .voiceMemo ? memo.message : meeting.message)
                        .frame(minHeight: 20, alignment: .leading)
                    if workspace.preferences.meetingKind == .voiceMemo, !memo.transcript.isEmpty {
                        Text("인식 중인 내용").font(.system(size: 14, weight: .semibold)).foregroundStyle(TanosiTheme.primary)
                        Text(memo.transcript).font(.system(size: 14)).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                if let error = workspace.storageError { FeatureCaption(error) }
                recordList
            }
            .scrollDismissesKeyboard(.interactively)
            .task { await meeting.refreshPending(); await memo.refreshPending() }
            .fullScreenCover(isPresented: Binding(
                get: { meetingConsent || recoveryConsent },
                set: { if !$0 { meetingConsent = false; recoveryConsent = false } })) {
                MeetingConsentDialog(recovering: recoveryConsent, keepAudio: $workspace.preferences.keepMeetingAudio,
                    cancel: { meetingConsent = false; recoveryConsent = false }, confirm: {
                        let recovering = recoveryConsent
                        meetingConsent = false; recoveryConsent = false
                        if recovering { meeting.recover() }
                        else {
                            workspace.preferences.meetingConsentAccepted = true
                            meeting.start(keepAudio: workspace.preferences.keepMeetingAudio)
                        }
                    })
                    .presentationBackground(.clear)
                }
            .transition(.identity)
        }
        }
    }

    private var memoTitleInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("제목을 입력하세요", text: $workspace.memoTitle)
                .textFieldStyle(.plain)
                .foregroundStyle(TanosiTheme.text)
                .tint(TanosiTheme.primary)
                .focused($memoTitleFocused)
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(TanosiTheme.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(TanosiTheme.outline.opacity(0.65)))
                .accessibilityLabel("메모 제목")
                .disabled(memo.phase == .saving || memo.phase == .recovering)
            FeatureCaption("비워두면 \(defaultMemoTitleDate) 음성메모로 저장됩니다")
                .onTapGesture { memoTitleFocused = false }
        }
    }

    private var defaultMemoTitleDate: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일"
        return formatter.string(from: .now)
    }

    private var recordList: some View {
        let kind: LibraryRecordKind = workspace.preferences.meetingKind == .meeting ? .meeting : .voiceMemo
        let records = workspace.library.records.filter { $0.kind == kind }
        let sections = MeetingRecordPolicy.group(records.map { .init(id: $0.id.uuidString, createdAt: $0.createdAt, kind: $0.kind) })
        let lookup = Dictionary(uniqueKeysWithValues: records.map { ($0.id.uuidString, $0) })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(kind == .meeting ? "회의 기록" : "음성 메모").font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
            }.padding(.top, 24)
            if records.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: kind == .meeting ? "person.3" : "waveform")
                        .font(.system(size: 32, weight: .regular))
                        .foregroundStyle(TanosiTheme.primary)
                        .accessibilityHidden(true)
                    Text(kind == .meeting ? "회의 기록이 없습니다" : "음성 메모가 없습니다")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                    Text("아래 기록 시작 버튼을 눌러 진행해 보세요.")
                        .font(.system(size: 14))
                        .foregroundStyle(TanosiTheme.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, minHeight: 168)
                .padding(20)
            }
            if kind == .meeting {
                ForEach(sections) { section in
                    Text(section.label).font(.system(size: 16, weight: .semibold)).foregroundStyle(TanosiTheme.muted).accessibilityAddTraits(.isHeader).padding(.top, 10)
                    ForEach(section.recordIDs, id: \.self) { id in
                        if let record = lookup[id] { recordCard(record) }
                    }
                }
            } else {
                ForEach(records) { record in recordCard(record) }
            }
        }
    }
    private func recordCard(_ record: LibraryRecord) -> some View {
        RecordPanel {
            Button { workspace.selectedRecord = record } label: {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(record.title).font(.system(size: 18, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                        Text((record.kind == .meeting ? "" : record.kind.label + " · ") + MeetingRecordPolicy.time(record.createdAt))
                            .font(.system(size: 14)).foregroundStyle(TanosiTheme.muted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 16, weight: .semibold)).foregroundStyle(TanosiTheme.muted).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityElement(children: .combine)
        }
    }
    private func meetingSummary(_ summary: String, tasks: [String] = []) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if MeetingRecordPolicy.displaySummary(summary).isEmpty {
                Text("저장된 회의 요약이 없습니다.").foregroundStyle(TanosiTheme.muted)
            } else {
                let allLines = MeetingRecordPolicy.displaySummary(summary).components(separatedBy: .newlines)
                    .filter {
                        let line = $0.trimmingCharacters(in: .whitespaces)
                        return !isMeetingStatusNotice(line) && !line.hasPrefix("회의 제목:") && !line.hasPrefix("제목:")
                    }
                let lines = allLines.enumerated().filter { index, rawLine in
                    let line = rawLine.trimmingCharacters(in: .whitespaces)
                    let section = line.hasPrefix("#") ? line : allLines.prefix(index).last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) ?? ""
                    let content = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") ? String(line.dropFirst(2)) : line
                    return (tasks.isEmpty || !section.contains("할 일")) && !tasks.contains(content)
                }.map(\.element)
                ForEach(Array(lines.enumerated()), id: \.offset) { index, rawLine in
                    let heading = lines.prefix(index).last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) ?? ""
                    summaryLine(rawLine, section: heading)
                }
            }
        }.textSelection(.enabled)
    }
    @ViewBuilder private func summaryLine(_ rawLine: String, section: String) -> some View {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("#") {
            let title = String(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
            let icon = title.contains("결정") ? "checkmark.seal.fill" : title.contains("할 일") ? "checklist" : title.contains("미결") ? "questionmark.circle.fill" : "text.alignleft"
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TanosiTheme.primary)
                Text(title).font(.system(size: 19, weight: .bold)).foregroundStyle(TanosiTheme.text)
            }
            .padding(.top, 12)
                .accessibilityAddTraits(.isHeader)
        } else if !line.isEmpty {
            let hasBullet = line.hasPrefix("* ") || line.hasPrefix("- ") || line.hasPrefix("• ")
            let content = hasBullet ? String(line.dropFirst(2)) : line
            if section.contains("할 일") {
                let task = content.hasPrefix("[ ] ") ? String(content.dropFirst(4)) : content
                HStack(alignment: .top, spacing: 12) {
                    Circle().fill(TanosiTheme.highlight).frame(width: 4, height: 4).padding(.top, 8)
                    Text(.init(task)).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true).lineSpacing(4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            } else if let close = content.firstIndex(of: "]"), content.first == "[",
               content[content.index(after: content.startIndex)..<close].contains("분") || content[content.index(after: content.startIndex)..<close].contains("초") {
                HStack(alignment: .top, spacing: 10) {
                    Text(String(content[content.startIndex...close]))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(TanosiTheme.highlight)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(TanosiTheme.highlight.opacity(0.12), in: Capsule())
                    Text(.init(String(content[content.index(after: close)...]).trimmingCharacters(in: .whitespaces)))
                        .font(.system(size: 15)).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 7)).foregroundStyle(TanosiTheme.highlight).padding(.top, 6)
                    Text(.init(content)).font(.system(size: 15)).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
        }
    }
    private func meetingTaskList(record: LibraryRecord, tasks: [(Int, String)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("할 일", systemImage: "checklist")
                .font(.system(size: 19, weight: .bold)).foregroundStyle(TanosiTheme.text)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(tasks.enumerated()), id: \.offset) { _, entry in
                let (index, task) = entry
                let isComplete = record.completedTaskIndexes.contains(index)
                Button {
                    guard !isSavingMeetingTask else { return }
                    isSavingMeetingTask = true
                    Task {
                        await workspace.setMeetingTaskCompletion(recordID: record.id, index: index, completed: !isComplete)
                        isSavingMeetingTask = false
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isComplete ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18)).foregroundStyle(TanosiTheme.primary).accessibilityHidden(true)
                        Text(task).font(.system(size: 15)).lineSpacing(4)
                            .foregroundStyle(isComplete ? TanosiTheme.muted : TanosiTheme.text)
                            .strikethrough(isComplete)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isSavingMeetingTask)
                .accessibilityLabel("\(isComplete ? "완료" : "미완료"), \(task)")
            }
        }
        .padding(.top, 8)
    }
    private func taskCard(_ tasks: [String], title: String) -> some View {
        RecordPanel {
            HStack(spacing: 10) {
                Image(systemName: "checklist").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(TanosiTheme.primary)
                Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(TanosiTheme.text)
                Spacer()
                if !tasks.isEmpty {
                    Text("\(tasks.count)").font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(TanosiTheme.muted)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(TanosiTheme.background, in: Capsule())
                }
            }.accessibilityAddTraits(.isHeader)
            if tasks.isEmpty {
                Text("추출된 할 일이 없습니다.").font(.system(size: 14)).foregroundStyle(TanosiTheme.muted)
            }
            ForEach(Array(tasks.enumerated()), id: \.offset) { index, text in
                if index > 0 { Divider() }
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "square")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(TanosiTheme.primary.opacity(0.75))
                        .accessibilityHidden(true)
                    Text(text).font(.system(size: 15))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct RecordPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(TanosiTheme.outline.opacity(0.28)))
    }
}

private func isMeetingStatusNotice(_ line: String) -> Bool {
    ["[녹음 중단:", "[미완료 구간 있음", "[최종 통합 요약 대기"].contains { line.hasPrefix($0) }
}

@MainActor private struct MeetingTranscriptView: View {
    let id: UUID
    let fallback: String
    let journal: MeetingJournalStore
    @State private var segments: [MeetingSegment] = []
    private var visibleSegments: [MeetingSegment] {
        segments.filter {
            let transcript = $0.result?.transcript ?? ""
            return !transcript.contains("발언 없음") && !isMeetingStatusNotice(transcript)
        }
    }
    private var visibleMinutes: [(Int, String)] {
        let groups = Dictionary(grouping: visibleSegments, by: { $0.index / 2 })
        return groups.keys.sorted().map { minute in
            (minute, groups[minute]!.sorted { $0.index < $1.index }
                .map { $0.result?.transcript ?? "이 구간은 아직 분석하지 못했습니다." }.joined(separator: "\n"))
        }
    }
    private var visibleFallback: String {
        fallback.components(separatedBy: .newlines)
            .filter { !$0.contains("발언 없음") && !isMeetingStatusNotice($0) }
            .joined(separator: "\n")
    }
    var body: some View {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        if visibleSegments.isEmpty {
                            Text(visibleFallback.isEmpty ? "저장된 음성인식 내용이 없습니다." : visibleFallback)
                                .textSelection(.enabled)
                        } else {
                            ForEach(Array(visibleMinutes.enumerated()), id: \.offset) { _, entry in
                                let (minute, transcript) = entry
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("\(minute)분부터", systemImage: "waveform")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(TanosiTheme.muted)
                                    Text(transcript)
                                        .font(.system(size: 15))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(TanosiTheme.background, in: RoundedRectangle(cornerRadius: 16))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                } label: {
                    Label("전체 대화 보기", systemImage: "text.quote")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(TanosiTheme.muted)
                }
            .task(id: id) {
            let value = try? await journal.snapshot(id: id)
            guard !Task.isCancelled else { return }
            segments = value?.segments ?? []
        }
    }
}

struct MeetingPDFShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

enum MeetingPDFRenderer {
    private static let pageSize = CGSize(width: 595.28, height: 841.89)
    private static let accent = UIColor(red: 1, green: 0.35294, blue: 0.12157, alpha: 1)

    static func make(_ record: LibraryRecord) throws -> URL {
        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineSpacing = 4
        bodyParagraph.paragraphSpacing = 9
        let body = [.font: UIFont.systemFont(ofSize: 13.5), .foregroundColor: UIColor.label, .paragraphStyle: bodyParagraph] as [NSAttributedString.Key: Any]
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.paragraphSpacing = 14
        let title = [.font: UIFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: UIColor.label, .paragraphStyle: titleParagraph] as [NSAttributedString.Key: Any]
        let metadataParagraph = NSMutableParagraphStyle()
        metadataParagraph.paragraphSpacing = 4
        let metadata = [.font: UIFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: metadataParagraph] as [NSAttributedString.Key: Any]
        let sectionParagraph = NSMutableParagraphStyle()
        sectionParagraph.paragraphSpacingBefore = 15
        sectionParagraph.paragraphSpacing = 8
        let section = [.font: UIFont.systemFont(ofSize: 17, weight: .bold), .foregroundColor: accent, .paragraphStyle: sectionParagraph] as [NSAttributedString.Key: Any]
        let text = NSMutableAttributedString(string: record.title + "\n", attributes: title)
        let date = DateFormatter()
        date.locale = Locale(identifier: "ko_KR")
        date.dateStyle = .long
        date.timeStyle = .short
        text.append(NSAttributedString(string: "저장 시간  ·  \(date.string(from: record.createdAt))\n", attributes: metadata))
        text.append(NSAttributedString(string: "\n회의 요약\n", attributes: section))
        appendMarkdown(record.summary.isEmpty ? "저장된 회의 요약이 없습니다." : MeetingRecordPolicy.displaySummary(record.summary), to: text, body: body)
        text.append(NSAttributedString(string: "\n회의 내용\n", attributes: section))
        appendMarkdown(record.transcript.isEmpty ? "저장된 회의 내용이 없습니다." : record.transcript, to: text, body: body)

        date.dateFormat = "yyyy년 M월 d일"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(date.string(from: record.createdAt)) 회의요약.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        do {
            try renderer.writePDF(to: url) { context in
                var location = 0
                while location < text.length {
                    context.beginPage()
                    let path = CGMutablePath()
                    path.addRect(CGRect(x: 48, y: 48, width: pageSize.width - 96, height: pageSize.height - 96))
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

    private static func appendMarkdown(_ markdown: String, to output: NSMutableAttributedString, body: [NSAttributedString.Key: Any]) {
        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                output.append(NSAttributedString(string: "\n", attributes: body))
                continue
            }

            let level = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), line.dropFirst(level).first?.isWhitespace == true {
                let content = String(line.dropFirst(level)).trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                let fontSize: CGFloat = level == 1 ? 20 : level == 2 ? 17 : level == 3 ? 15 : 14
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = level == 1 ? 12 : 8
                paragraph.paragraphSpacing = 7
                paragraph.lineSpacing = 2
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: UIColor.label,
                    .paragraphStyle: paragraph
                ]
                output.append(NSAttributedString(string: content + "\n", attributes: attributes))
                continue
            }

            let indent = min(3, rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count / 2) * 14
            guard let item = listItem(in: line) else {
                output.append(NSAttributedString(string: line + "\n", attributes: body))
                continue
            }
            let (marker, content) = item
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.paragraphSpacing = 7
            paragraph.firstLineHeadIndent = CGFloat(indent)
            paragraph.headIndent = CGFloat(indent + 16)
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: CGFloat(indent + 16))]
            let itemAttributes = body.merging([.paragraphStyle: paragraph]) { _, new in new }
            let markerAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13.5, weight: .bold),
                .foregroundColor: accent,
                .paragraphStyle: paragraph
            ]
            output.append(NSAttributedString(string: marker + "\t", attributes: markerAttributes))
            if content.hasPrefix("["), let close = content.firstIndex(of: "]"), content[..<close].contains("분") {
                let badge = String(content[...close])
                output.append(NSAttributedString(string: badge, attributes: itemAttributes.merging([
                    .foregroundColor: accent, .backgroundColor: accent.withAlphaComponent(0.12)
                ]) { _, new in new }))
                output.append(NSAttributedString(string: String(content[content.index(after: close)...]) + "\n", attributes: itemAttributes))
            } else {
                output.append(NSAttributedString(string: content + "\n", attributes: itemAttributes))
            }
        }
    }

    private static func listItem(in line: String) -> (String, String)? {
        if let first = line.first, "-*+".contains(first), line.dropFirst().first?.isWhitespace == true {
            return ("•", String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
        }
        guard let split = line.firstIndex(where: { $0.isWhitespace }) else { return nil }
        let marker = String(line[..<split])
        guard let suffix = marker.last, suffix == "." || suffix == ")",
              Int(String(marker.dropLast())) != nil else { return nil }
        return (marker, String(line[split...]).trimmingCharacters(in: .whitespaces))
    }
}
