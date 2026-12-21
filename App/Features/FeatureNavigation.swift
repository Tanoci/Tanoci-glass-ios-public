import SwiftUI
import PhotosUI
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers
import FirebaseAuth
import TanosiCore

extension PartnerLanguage {
    /// Languages offered in the pickers. Debug builds also offer the ones hidden until verified on a device (#406).
    static var pickerCases: [PartnerLanguage] {
        #if DEBUG
        allCases + unverifiedCases
        #else
        allCases
        #endif
    }
}

extension AppFeature {
    var icon: AndroidIcon {
        switch self {
        case .home: return .home
        case .conversation: return .assistant
        case .settings: return .settings
case .music: return .headphones
        case .translation: return .translate
        case .navigation: return .walk
case .overseasNavigation: return .walk
        case .camera: return .camera
        case .timeMachine: return .video
        case .live: return .live
        case .gallery: return .gallery
        case .records: return .records
        }
    }
}

@MainActor struct FeatureDetailView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var translation: LiveTranslationModel
    @ObservedObject var voice: LiveVoiceConversation
@ObservedObject var mapVoice: LiveVoiceConversation
    @ObservedObject var model: AppModel
    var showsRecordList = false
    var showsCameraCapture = false
    @State private var confirmRecordDelete = false
@State private var shareURL: URL?
@State private var shareError: String?
    @State private var changingTranslationLanguage = false
    @State private var languagePickerOpen = false
    var body: some View {
        VStack(spacing: 0) {
            if workspace.navigation.current != .navigation && workspace.navigation.current != .overseasNavigation && workspace.navigation.current != .gallery {
            HStack {
                if workspace.navigation.current == .camera {
                    Color.clear.frame(width: 52, height: 52).accessibilityHidden(true)
                } else {
                Button {
if workspace.navigation.current == .music {
workspace.open(.home)
} else if workspace.navigation.current == .camera, workspace.selectedPhoto != nil {
                        workspace.leaveSelectedPhoto()
                    } else {
                        workspace.back()
                    }
                } label: {
                    MaterialIcon(icon: .back).frame(width: 26, height: 26)
                        .frame(width: 52, height: 52, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("뒤로")
                .accessibilityIdentifier("feature-back")
                }
                if workspace.navigation.current == .translation {
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        Text(translation.currentOutputName ?? "출력 기기")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(TanosiTheme.muted)
                            .lineLimit(1).truncationMode(.middle)
                    TranslationRoutePicker().frame(width: 44, height: 44)
                        .modifier(FeatureGuideTarget(route: .translation, shape: .circle, step: "output"))
                        translationMenu
                    }.offset(y: 3)
                }
                if workspace.navigation.current == .camera {
                    Text("카메라")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                        .frame(maxWidth: .infinity)
                }
                if workspace.navigation.current == .gallery {
                    Text("갤러리")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                        .frame(maxWidth: .infinity)
                }
                if workspace.navigation.current == .timeMachine {
                    Spacer()
                    Text("타임머신 컷")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(TanosiTheme.text)
                    Spacer()
                } else if workspace.navigation.current != .translation && workspace.navigation.current != .gallery && workspace.navigation.current != .camera {
                    Spacer()
                }
                if workspace.navigation.current == .camera, !showsCameraCapture, let photo = workspace.selectedPhoto {
                    VStack(spacing: 2) {
                        Text(photoDateTitle(photo.createdAt)).font(.system(size: 16, weight: .semibold))
                        Text(photo.createdAt.formatted(.dateTime.hour().minute().locale(Locale(identifier: "ko_KR"))))
                            .font(.system(size: 13))
                    }
                    .foregroundStyle(TanosiTheme.text)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    if workspace.navigation.current != .translation { Spacer() }
                }
                if workspace.navigation.current == .gallery {
                    Button { workspace.gallery.importFromGlasses() } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 22, weight: .medium))
                            .frame(width: 52, height: 52)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("안경 파일 가져오기")
                } else if workspace.navigation.current == .records, let record = workspace.selectedRecord, !showsRecordList {
                    HStack(spacing: 0) {
                        if record.kind == .meeting {
                            Button { shareMeetingPDF(record) } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 20, weight: .regular))
                                    .frame(width: 48, height: 52)
                            }
                            .accessibilityLabel("회의 PDF 공유")
                        }
                        Button { confirmRecordDelete = true } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 20, weight: .regular))
                                .frame(width: 48, height: 52)
                        }
                        .accessibilityLabel("기록 삭제")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.black)
                    .disabled(workspace.isBusy || workspace.meetings.isBusy || workspace.voiceMemos.isBusy)
                } else if workspace.navigation.current != .translation {
                    Color.clear.frame(width: 52, height: 52).accessibilityHidden(true)
                }
            }.padding(.leading, workspace.navigation.current == .gallery ? 16 : 20)
                .padding(.trailing, workspace.navigation.current == .gallery ? 16 : workspace.navigation.current == .translation || workspace.navigation.current == .timeMachine ? 20 : 8)
                .padding(.vertical, workspace.navigation.current == .camera ? 8 : 0)
            }
            Group {
                switch workspace.navigation.current {
                case .translation: TranslationFeatureView(workspace: workspace, translation: translation)
        case .navigation: NavigationFeatureView(workspace: workspace, voice: mapVoice, model: model)
        case .overseasNavigation: OverseasNavigationView(workspace: workspace, voice: mapVoice, model: model)
                case .camera: CameraFeatureView(workspace: workspace, showsCaptureOnly: showsCameraCapture)
                case .timeMachine: TimeMachineFeatureView(workspace: workspace, model: model)
                case .live: LiveFeatureView(workspace: workspace, model: model)
                case .gallery: GalleryFeatureView(workspace: workspace)
                case .records: RecordsFeatureView(workspace: workspace, showRecordList: showsRecordList)
case .music: LocalMusicFeatureView(playback: workspace.musicPlayer)
                default: EmptyView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if workspace.isBusy {
                HStack { ProgressView(); Text(workspace.busyMessage).font(.system(size: 12)); Spacer() }.padding(12)
            }
        }
        .systemAlert("기록을 삭제할까요?", isPresented: $confirmRecordDelete) {
            Button("삭제", role: .destructive) { workspace.deleteSelectedRecord() }.tint(.red)
            Button("취소", role: .cancel) { confirmRecordDelete = false }
        } message: { Text("녹음 또는 사진 파일도 이 기기에서 함께 삭제됩니다.") }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { isPresented in
            guard !isPresented else { return }
            if let shareURL { try? FileManager.default.removeItem(at: shareURL) }
            shareURL = nil
        })) {
            if let shareURL { MeetingPDFShareSheet(url: shareURL) }
        }
        .systemAlert("PDF를 만들지 못했어요", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("확인", role: .cancel) { shareError = nil }
        } message: { Text(shareError ?? "") }
    }

    private func shareMeetingPDF(_ record: LibraryRecord) {
        do { shareURL = try MeetingPDFRenderer.make(record) }
        catch { shareError = "회의 내용을 A4 PDF로 변환하지 못했습니다." }
    }

    private var translationMenu: some View {
        Menu {
            Button("언어 변경") { languagePickerOpen = true }
            Button(translation.wearerEnabled ? "내 말 번역 끄기" : "내 말 번역 켜기") {
                translation.setWearer(!translation.wearerEnabled)
            }
            .disabled(translation.phase == .preparing || translation.phase == .stopping)
            Button(workspace.preferences.speakTranslation ? "번역 읽어주기 끄기" : "번역 읽어주기 켜기") {
                workspace.preferences.speakTranslation.toggle()
            }
        } label: {
            MaterialIcon(icon: .more).frame(width: 24, height: 24)
                .foregroundStyle(TanosiTheme.text)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("통역 메뉴")
        .accessibilityIdentifier("translation-menu")
        .disabled(changingTranslationLanguage || translation.phase == .preparing || translation.phase == .stopping)
        .sheet(isPresented: $languagePickerOpen) {
            NavigationStack {
                List(PartnerLanguage.pickerCases, id: \.self) { language in
                    Button {
                        languagePickerOpen = false
                        changeTranslationLanguage(to: language)
                    } label: {
                        HStack {
                            Text(language.label)
                            Spacer()
                            if workspace.preferences.partnerLanguage == language {
                                Image(systemName: "checkmark")
                            }
                        }
                        .foregroundStyle(TanosiTheme.text)
                    }
                }
                .navigationTitle("언어 변경")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("완료") { languagePickerOpen = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func changeTranslationLanguage(to language: PartnerLanguage) {
        guard language != workspace.preferences.partnerLanguage, !changingTranslationLanguage else { return }
        guard translation.isRunning else {
            workspace.preferences.partnerLanguage = language
            return
        }
        changingTranslationLanguage = true
        Task {
            await translation.stop(drain: true)
            assert(!translation.isRunning, "언어 변경 전에 기존 통역이 종료되어야 합니다")
            await translation.saveEndedConversation()
            workspace.preferences.partnerLanguage = language
            if workspace.navigation.current == .translation && workspace.translationSessionOpen {
                translation.begin(language: language, audible: workspace.preferences.speakTranslation)
            }
            changingTranslationLanguage = false
        }
    }

    private func photoDateTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        let now = Date()
        if calendar.isDateInToday(date) { return "오늘" }
        if calendar.dateInterval(of: .weekOfYear, for: now)?.contains(date) == true {
            return date.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "ko_KR")))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.wide).day().locale(Locale(identifier: "ko_KR")))
        }
        return date.formatted(.dateTime.year().month(.wide).day().locale(Locale(identifier: "ko_KR")))
    }
}
