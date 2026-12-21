import SwiftUI
import TanosiCore

@MainActor struct CameraFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject private var gallery: GlassesGalleryModel
    @ObservedObject private var camera: PhoneCameraModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmDelete = false
    @State private var showVideoImportFailure = false
    @State private var showCalendar = false
    @State private var showShareSheet = false
    @State private var showPhotoTranslation = false
    /// 사진 번역을 닫은 뒤 카메라가 완전히 닫히면 휴대폰 미리보기를 다시 연다 (#373).
    @State private var resumeAfterTranslation = false
    @State private var captureSource: CaptureSource = .glasses
    let showsCaptureOnly: Bool
    private var showingPhoto: Bool { workspace.selectedPhoto != nil && !showsCaptureOnly }
    private var importPercent: Int { workspace.physicalPhotoImportActive ? workspace.physicalPhotoImportPercent : workspace.gallery.latestVideoImportPercent }
    private var importingPhoto: Bool { workspace.physicalPhotoImportActive }
private var busy: Bool { workspace.isBusy || workspace.photoAnalysis.isBusy || workspace.waitingForGlassesPhoto }
    private var analysis: SavedPhotoAnalysis? {
        if workspace.photoAnalysis.photoID == workspace.selectedPhoto?.id { return workspace.photoAnalysis.result }
        return workspace.selectedPhoto?.analysis
    }
    private var recognizedText: String {
        workspace.photoAnalysis.photoID == workspace.selectedPhoto?.id ? workspace.photoAnalysis.recognizedText : workspace.selectedPhoto?.recognizedText ?? ""
    }
    init(workspace: FeatureWorkspace, showsCaptureOnly: Bool = false) {
        self.workspace = workspace; self.camera = workspace.camera; self.gallery = workspace.gallery
        self.showsCaptureOnly = showsCaptureOnly
    }
    var body: some View {
        VStack(spacing: 0) {
        GeometryReader { available in
        FeatureScroll(title: "", minimumHeight: max(0, available.size.height - 48)) {
            if !showingPhoto {
                captureSourcePicker
                    .padding(.top, -20)
                    .padding(.bottom, -10)
                    .transition(.opacity)
            }
            if !showingPhoto { Spacer(minLength: 0) }
            if showingPhoto, let preview = workspace.preview {
                if captureSource == .glasses {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(height: max(120, available.size.height - 180))
                        .background(Color.black)
                        .padding(.horizontal, -20)
                        .accessibilityLabel("안경으로 촬영한 사진")
                } else {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(height: max(120, available.size.height - 180))
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 28))
                        .accessibilityLabel("선택한 사진")
                }
            } else {
                GeometryReader { geometry in
                ZStack {
                    if captureSource == .glasses || captureSource == .video {
                        VStack(spacing: 12) {
                            MaterialIcon(icon: captureSource == .video ? .video : .camera)
                                .frame(width: 48, height: 48)
                                .foregroundStyle(captureSource == .video ? TanosiTheme.text : TanosiTheme.primary)
                            FeatureCaption(captureSource == .video
                                ? (workspace.gallery.busy ? "안경 Wi-Fi로 파일을 가져오고 있어요."
                                    : workspace.glassesVideoRecording ? "안경에서 동영상을 촬영 중이에요."
                                    : "안경 동영상을 촬영하거나 가져올 수 있어요.")
                                : workspace.waitingForGlassesPhoto
                                    ? "안경 촬영을 감지했어요. 사진을 불러오는 중이에요."
                                    : workspace.canCaptureWithGlasses
                                        ? "안경 카메라로 촬영할 준비가 됐어요."
                                : "안경을 연결하고 다시 시도해 주세요.")
                        }.padding(20)
                    } else if !showPhotoTranslation, camera.phase == .preview || camera.phase == .capturing {
                        PhoneCameraPreview(camera: camera)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .accessibilityLabel("휴대폰 후면 카메라 미리보기")
                    } else {
                        VStack(spacing: 12) {
                            MaterialIcon(icon: .camera).frame(width: 48, height: 48).foregroundStyle(TanosiTheme.primary)
                            FeatureCaption(camera.phase == .idle ? "iPhone 카메라를 준비해 주세요." : camera.message)
                            if camera.phase == .preparing || camera.phase == .stopping { ProgressView() }
                        }.padding(20)
                    }
                    if camera.phase == .capturing { ProgressView().tint(Color(white: 0.78)) }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                }
                    .frame(width: capturePreviewSize(in: available.size).width,
                           height: capturePreviewSize(in: available.size).height)
                    .background(TanosiTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .frame(maxWidth: .infinity)
            }
            if !showingPhoto { Spacer(minLength: 0) }
            if showingPhoto {
                resultControls.transition(.opacity)
                if workspace.photoAnalysis.isBusy { ProgressView(workspace.photoAnalysis.phase == .saving ? "분석 결과 저장 중" : workspace.photoAnalysis.phase == .stopping ? "분석 마무리 중" : "사진 분석 중") }
                if let message = workspace.photoAnalysis.message { FeatureCaption(message) }
                if let failure = workspace.photoSpeech.failure { FeatureCaption("분석은 완료했지만 " + failure.message) }
                if !recognizedText.isEmpty {
                    Text("읽은 글자").font(.system(size: 17, weight: .semibold)).foregroundStyle(TanosiTheme.primary)
                    Text(recognizedText).font(.system(size: 16)).textSelection(.enabled)
                }
                if let analysis {
                    FeaturePanel {
                        Text("TANOCI 답변").font(.system(size: 17, weight: .semibold)).foregroundStyle(TanosiTheme.accent)
                        Text(analysis.answer.text).textSelection(.enabled)
                        if analysis.answer.method == .recognizedText { FeatureCaption("사진에서 읽은 글자에 기반한 답변입니다.") }
                        FeatureCaption(analysis.durationMillis < 1_000 ? "사진 분석 시간  \(analysis.durationMillis)ms" : String(format: "사진 분석 시간  %.1f초", Double(analysis.durationMillis) / 1_000))
                        if analysis.answer.offersTodayCalendar {
                            Button("기기 캘린더에서 오늘 일정 보기") { showCalendar = true }.buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .scrollDisabled(!showingPhoto)
        .id(showingPhoto ? "result" : "capture")
        }
        .fullScreenCover(isPresented: $showPhotoTranslation, onDismiss: resumeAfterPhotoTranslation) {
            PhotoTranslationView(camera: camera, workspace: workspace)
        }
        if !showingPhoto {
            captureControls
                .padding(.horizontal, 20)
                .padding(.top, 0)
                .padding(.bottom, 0)
                .background(TanosiTheme.background)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        }
        .animation(reduceMotion ? nil : .interactiveSpring(response: 0.25, dampingFraction: 0.96), value: workspace.selectedPhoto?.id)
        .onAppear { applyPendingVideoTab() }
        .onChange(of: workspace.pendingCameraVideoTab) { _, _ in applyPendingVideoTab() }
        .onChange(of: workspace.selectedPhoto?.id) { _, photoID in
if photoID == nil { resumePhonePreviewIfNeeded() }
        }
        .onChange(of: camera.phase) { _, phase in
            // 정해진 시간만 기다리지 않고, 카메라가 실제로 닫힌 뒤(대기·실패)에 미리보기를 다시 연다.
            guard resumeAfterTranslation, phase == .idle || phase == .failed else { return }
            resumeAfterTranslation = false
            resumePhonePreviewIfNeeded()
        }
        .sheet(isPresented: $showCalendar) { TodayCalendarView() }
        .sheet(isPresented: $showShareSheet) {
            if let preview = workspace.preview { CameraPhotoShareSheet(image: preview) }
        }
        // 전체 화면 사진 번역이 덮을 때도 onDisappear가 불리므로, 그때는 번역 화면의 카메라를 끄지 않는다 (#373).
        .onDisappear { if !showsCaptureOnly, !showPhotoTranslation { camera.stop(); workspace.stopPhotoAnalysis() } }
        .onChange(of: scenePhase) { _, phase in
if phase == .background { camera.stop() }
        }
        .fullScreenCover(isPresented: Binding(
get: { workspace.gallery.latestVideoImportActive || workspace.physicalPhotoImportActive },
            set: { _ in }
        )) {
            ZStack {
                Color.black.opacity(0.48).ignoresSafeArea()
                VStack(spacing: 20) {
Text(importingPhoto
     ? (importPercent == 100 ? "사진을 가져왔어요"
        : importPercent < 20 ? "안경에 연결 중입니다"
        : "사진을 가져오는 중입니다") + (workspace.photoImportBatchLabel.map { " (\($0))" } ?? "")
     : (importPercent == 100 ? "영상을 가져왔어요" : "영상을 가져오는 중입니다"))
                        .font(.system(size: 23, weight: .bold))
Text(importingPhoto
     ? (importPercent < 20 ? "안경 Wi-Fi에 연결하고 있어요."
        : importPercent < 30 ? "촬영한 사진을 찾고 있어요."
        : importPercent < 100 ? "안경에서 촬영한 사진을 받고 있어요."
        : "촬영한 사진을 확인했어요.")
     : (workspace.gallery.message ?? "안경 Wi-Fi를 확인하고 있어요"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    VStack(spacing: 12) {
                        HStack {
                            Text("가져오기 진행")
                            Spacer()
Text("\(importPercent)%").monospacedDigit()
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TanosiTheme.highlight)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(TanosiTheme.highlight.opacity(0.14))
                                Capsule().fill(TanosiTheme.highlight)
.frame(width: geometry.size.width * CGFloat(importPercent) / 100)
                            }
                        }
                        .frame(height: 18)
.animation(.easeInOut(duration: 0.35), value: importPercent)
                    }
                    .padding(.top, 8)
                }
                .padding(28)
                .frame(maxWidth: 360)
                .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            }
            .presentationBackground(.clear)
            .interactiveDismissDisabled()
        }
        .onChange(of: workspace.gallery.latestVideoImportActive) { _, active in
            guard !active else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if workspace.gallery.videoToOpenID != nil { workspace.open(.gallery) }
                else if workspace.gallery.latestVideoImportError != nil { showVideoImportFailure = true }
            }
        }
        .systemAlert("영상을 가져오지 못했어요", isPresented: $showVideoImportFailure) {
            Button("확인") { workspace.gallery.clearLatestVideoImportError() }
        } message: { Text(workspace.gallery.latestVideoImportError ?? "안경 연결 상태를 확인해 주세요.") }
        .systemAlert("사진을 삭제할까요?", isPresented: $confirmDelete) {
            Button("삭제", role: .destructive) { workspace.deleteSelectedPhoto() }.tint(.red)
            Button("취소", role: .cancel) { }
        } message: { Text("타노시 앱에 저장한 사본과 읽은 글자만 삭제합니다. 사진 앱의 원본은 유지됩니다.") }
        .systemAlert("안경에서 가져온 영상을 확인할까요?", isPresented: Binding(
            get: { workspace.gallery.pendingVideoReview != nil },
            set: { if !$0 { workspace.gallery.clearPendingVideoReview() } }
        )) {
            Button("확인") {
                workspace.gallery.confirmPendingVideoReview()
                workspace.open(.gallery)
            }
            Button("나중에", role: .cancel) { workspace.gallery.clearPendingVideoReview() }
        } message: { Text("영상은 계정별 앱 갤러리에 보관했습니다.") }
    }

    private func capturePreviewSize(in size: CGSize) -> CGSize {
        let availableWidth = max(120, size.width - 40)
        // The source tabs and FeatureScroll spacing/padding occupy 90 points.
        let availableHeight = max(120, size.height - 90)
        let width = min(availableWidth, availableHeight * (captureSource == .iPhone ? 3.0 / 4.0 : 16.0 / 9.0))
        let height = width * (captureSource == .iPhone ? 4.0 / 3.0 : 9.0 / 16.0)
        return CGSize(width: width, height: height)
    }

    /// 사진 번역 화면이 카메라를 다 닫은 뒤 휴대폰 미리보기를 다시 연다 (#373).
    private func resumeAfterPhotoTranslation() {
        if camera.phase == .stopping || camera.phase == .capturing {
            resumeAfterTranslation = true
        } else {
            resumePhonePreviewIfNeeded()
        }
    }

    private func resumePhonePreviewIfNeeded() {
        guard workspace.selectedPhoto == nil, captureSource == .iPhone, !showPhotoTranslation,
              !workspace.isBusy, camera.phase != .preview, camera.phase != .preparing else { return }
        workspace.openCamera()
    }

    private var captureControls: some View {
        HStack(spacing: 22) {
            if captureSource == .video {
                Button {
                    workspace.selectGlassesVideoOrientation(workspace.glassesVideoOrientation == .portrait ? .landscapeRight : .portrait)
                } label: {
                    Text(workspace.glassesVideoOrientation == .portrait ? "9:16" : "16:9")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(TanosiTheme.text)
                        .frame(width: 56, height: 56)
                        .background(TanosiTheme.surfaceVariant, in: Circle())
                        .overlay(Circle().strokeBorder(TanosiTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(busy || !workspace.canCaptureWithGlasses || workspace.glassesVideoRecording || workspace.glassesVideoCommandBusy)
                .opacity(busy || !workspace.canCaptureWithGlasses || workspace.glassesVideoRecording || workspace.glassesVideoCommandBusy ? 0.5 : 1)
                .accessibilityLabel("안경 동영상 촬영 방향")
                .accessibilityValue(workspace.glassesVideoOrientation == .portrait ? "세로 9대 16" : "가로 16대 9")
                .accessibilityHint("두 번 탭하여 녹화 방향 변경")
                .offset(x: 24)
            } else if captureSource == .iPhone {
                Button {
                    camera.stop()
                    showPhotoTranslation = true
                } label: {
                    Image(systemName: "character.bubble")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(TanosiTheme.text)
                        .frame(width: 56, height: 56)
                        .background(TanosiTheme.surfaceVariant, in: Circle())
                        .overlay(Circle().strokeBorder(TanosiTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)
                .accessibilityLabel("사진 번역 열기")
                .accessibilityHint("전체 화면 카메라로 찍은 사진의 글자를 번역합니다")
                .offset(x: 24)
            } else {
                Color.clear.frame(width: 56, height: 56).accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            if captureSource == .video {
                Button { workspace.toggleGlassesVideoRecording(orientation: workspace.glassesVideoOrientation) } label: {
                    ZStack {
                        Circle().strokeBorder(TanosiTheme.danger, lineWidth: 3)
                            .frame(width: 74, height: 74)
                        RoundedRectangle(cornerRadius: workspace.glassesVideoRecording ? 7 : 31)
                            .fill(TanosiTheme.danger)
                            .frame(width: workspace.glassesVideoRecording ? 30 : 62,
                                   height: workspace.glassesVideoRecording ? 30 : 62)
                    }
                    .frame(width: 80, height: 80)
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.78),
                               value: workspace.glassesVideoRecording)
                }
                .buttonStyle(.plain)
                .disabled(!workspace.canCaptureWithGlasses || workspace.glassesVideoCommandBusy || busy)
                .opacity(!workspace.canCaptureWithGlasses || workspace.glassesVideoCommandBusy || busy ? 0.45 : 1)
                .accessibilityLabel(workspace.glassesVideoRecording ? "안경 동영상 촬영 중지" : "안경 동영상 촬영")
            } else {
                Button {
                    if captureSource == .glasses { workspace.captureWithGlasses() }
                    else { camera.capture() }
                } label: {
                    Circle().fill(TanosiTheme.text).frame(width: 62, height: 62)
                        .padding(6)
                        .overlay(Circle().strokeBorder(TanosiTheme.text, lineWidth: 3))
                        .frame(width: 80, height: 80)
                }
                .buttonStyle(.plain)
                .disabled(busy || !canCaptureSelectedSource)
                .opacity(busy || !canCaptureSelectedSource ? 0.45 : 1)
                .accessibilityLabel(captureSource == .glasses ? "안경으로 촬영" : "iPhone으로 촬영")
.modifier(FeatureGuideTarget(route: .camera, shape: .circle))
            }
            Spacer(minLength: 0)

            Button { workspace.open(.gallery) } label: {
                Image("ui_gallery")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .foregroundStyle(TanosiTheme.text)
                    .frame(width: 56, height: 56)
                    .background(TanosiTheme.surfaceVariant, in: Circle())
                    .overlay(Circle().strokeBorder(TanosiTheme.outline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(busy || workspace.glassesVideoRecording)
            .opacity(busy || workspace.glassesVideoRecording ? 0.5 : 1)
            .accessibilityLabel("갤러리 열기")
            .modifier(FeatureGuideTarget(route: .camera, shape: .circle, step: "gallery"))
            .offset(x: -24)
        }
        .foregroundStyle(TanosiTheme.text)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
    }

    private var resultControls: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                resultButton("사진 공유", symbol: "square.and.arrow.up") {
                    showShareSheet = true
                }
                resultButton("사진 앱에 저장", symbol: "square.and.arrow.down") {
                    workspace.saveSelectedPhotoToPhotos()
                }
                resultButton("글자 읽기", symbol: "text.viewfinder") {
                    workspace.readPhotoText()
                }
                resultButton("촬영 갤러리", symbol: "square.stack") {
                    workspace.open(.gallery)
                }
                resultButton("사진 삭제", symbol: "trash", destructive: true) {
                    confirmDelete = true
                }
            }
        }
    }

    private func resultButton(_ title: String, symbol: String, destructive: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .foregroundStyle(destructive ? TanosiTheme.danger : TanosiTheme.text)
        .disabled(busy)
        .accessibilityLabel(title)
    }

    private var captureSourcePicker: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                sourceTab(.glasses, title: "안경", symbol: "eyeglasses")
                sourceTab(.video, title: "동영상", symbol: "video")
                sourceTab(.iPhone, title: "휴대폰", symbol: "iphone")
            }
            .padding(4)
            .background(TanosiTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(TanosiTheme.outline.opacity(0.7)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("촬영 카메라 선택")
        .modifier(FeatureGuideTarget(route: .camera, shape: .rounded(30), step: "source"))
        }
    }

    /// 안경 버튼 알림으로 열렸다면 동영상 탭을 고른다 (#365).
    private func applyPendingVideoTab() {
        guard workspace.pendingCameraVideoTab else { return }
        workspace.pendingCameraVideoTab = false
        captureSource = .video
        camera.stop()
    }

    private func sourceTab(_ source: CaptureSource, title: String, symbol: String) -> some View {
        let selected = captureSource == source
        return Button {
            captureSource = source
            if source == .iPhone { workspace.openCamera() }
            else { camera.stop() }
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? TanosiTheme.onPrimary : TanosiTheme.muted)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background {
                    if selected { Capsule().fill(TanosiTheme.primary) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var canCaptureSelectedSource: Bool {
        switch captureSource {
        case .iPhone: camera.phase == .preview
        case .glasses, .video: workspace.canCaptureWithGlasses
        }
    }

    private enum CaptureSource { case iPhone, glasses, video }
}

private struct CameraPhotoShareSheet: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

