import SwiftUI
import UIKit
import AVKit
import TanosiCore
import FirebaseAuth
import CoreLocation
import ImageIO
import CoreText
import MapKit
import Intents

@MainActor struct GalleryPhotoViewer: View {
    // Keep the opened filmstrip stable until dismissal when a favorite is removed.
    @State private var photos: [GalleryPhoto]
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var gallery: GlassesGalleryModel
@ObservedObject var albumStore: GalleryAlbumStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String
    @State private var message: String?
    @State private var actionBusy = false
    @State private var shareImage: UIImage?
    @State private var shareFile: URL?
    @State private var showingShare = false
    @State private var analysis: GalleryAnalysisState = .loading
    @State private var showingAnalysis = false
    @State private var analysisTask: Task<Void, Never>?
    @State private var photoToDelete: GalleryPhoto?
    @State private var confirmingDelete = false
    @State private var dismissDrag: CGFloat = 0
    @State private var isZoomed = false
    @State private var isDismissing = false
    // Set when a pull-down is released: the photo shrinks and fades instead of sliding off screen.
    @State private var closing = false
    // A reference the parent never observes, so dragging a page does not rebuild the whole viewer (filmstrip included).
    @State private var pageDrag = GalleryPageDragState()
    @State private var isPageTurning = false
    // Cleared by any newer selection so a finishing page turn cannot override it.
    @State private var pageTurnToken: UUID?
    @State private var isScrubbingFilmstrip = false
    @State private var filmstripDidDrag = false
    @State private var filmstripFeedback = UISelectionFeedbackGenerator()
@StateObject private var videoPlayback: CapturePlayback
@State private var videoLoadTask: Task<Void, Never>?

    init(photos: [GalleryPhoto], selectedID: String, workspace: FeatureWorkspace, gallery: GlassesGalleryModel, albumStore: GalleryAlbumStore) {
        _photos = State(initialValue: photos)
        self.workspace = workspace
        self.gallery = gallery
        self.albumStore = albumStore
        _selectedID = State(initialValue: selectedID)
        _videoPlayback = StateObject(wrappedValue: CapturePlayback(activities: workspace.activities))
    }

    private var selectedPhoto: GalleryPhoto? { photos.first { $0.id == selectedID } }
    private var currentImport: ImportedCapture? {
        guard let id = selectedPhoto?.imported?.id else { return nil }
        return gallery.captures.first { $0.id == id }
    }
    private var currentLocal: LibraryPhoto? {
        guard let id = selectedPhoto?.local?.id else { return nil }
        return workspace.library.photos.first { $0.id == id }
    }
    private var saved: Bool { currentLocal?.exportState == .saved || currentImport?.exportState == .saved }
    private var pending: Bool { currentLocal?.exportState == .pending || currentImport?.exportState == .pending }
    private var dragProgress: CGFloat { min(dismissDrag / 220, 1) }
    private var dismissProgress: CGFloat { closing ? 1 : dragProgress }
    /// Rounded like the album's pull-down, growing as the photo is pulled.
    private var dismissCornerRadius: CGFloat { closing ? 28 : min(dismissDrag * 0.25, 28) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("갤러리로 돌아가기")
                Spacer()
                if let photo = selectedPhoto {
                    VStack(spacing: 2) {
                        Text(photo.date.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "ko_KR"))))
                            .font(.headline)
                        Text(photo.date.formatted(.dateTime.hour().minute().locale(Locale(identifier: "ko_KR"))))
                            .font(.subheadline)
                    }
                }
                Spacer()
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .opacity(1 - dismissProgress)

            GeometryReader { geometry in
                let currentIndex = photos.firstIndex(where: { $0.id == selectedID }) ?? 0
                let first = max(0, currentIndex - 1)
                let slots = photos.isEmpty ? [] : (first...min(photos.count - 1, currentIndex + 1)).map {
                    GalleryViewerSlot(index: $0, id: photos[$0].id)
                }
                HStack(spacing: 0) {
                    // Keyed by photo id so a page keeps its decoded image when the window shifts by one photo.
                    ForEach(slots) { slot in
                        photoTrackPage(at: slot.index, currentIndex: currentIndex,
                                       width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .frame(width: geometry.size.width * CGFloat(slots.count), height: geometry.size.height, alignment: .leading)
                .modifier(GalleryPageOffset(drag: pageDrag, base: -CGFloat(currentIndex - first) * geometry.size.width))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .scaleEffect(closing ? 0.6 : 1 - dragProgress * 0.22)
            .offset(y: dismissDrag)
            .opacity(closing ? 0 : 1)

            Text(message ?? gallery.exportMessage.flatMap { $0.hasPrefix("폰 갤러리 저장 ") ? nil : $0 } ?? " ")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 20)
                .padding(.horizontal, 20)
                .opacity(1 - dismissProgress)

            if photos.count > 1 { photoFilmstrip }

            HStack(spacing: 12) {
                actionButton(albumStore.favorites.contains(selectedID) ? "즐겨찾기 해제" : "즐겨찾기 추가",
                             symbol: albumStore.favorites.contains(selectedID) ? "heart.fill" : "heart") {
                    albumStore.toggleFavorite(selectedID)
                }
                actionButton(saved ? "사진 앱에 저장됨" : "사진 앱에 저장", symbol: "square.and.arrow.down") { save() }
                    .disabled(saved || pending || gallery.busy)
                actionButton("사진 공유", symbol: "square.and.arrow.up") { share() }
                actionButton(selectedPhoto?.imported?.format.isVideo == true ? "영상에는 AI 사진 분석을 사용할 수 없습니다" : "AI 사진 분석",
                             symbol: "sparkles") { analyzePhoto() }
                    .disabled(selectedPhoto?.imported?.format.isVideo == true)
                actionButton("사진 삭제", symbol: "trash", destructive: true) {
                    photoToDelete = selectedPhoto
                    confirmingDelete = true
                }
                .disabled(pending)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .opacity(1 - dismissProgress)
        }
        .foregroundStyle(Color.white)
        .background(Color.black.opacity(1 - dismissProgress).ignoresSafeArea())
        .presentationBackground(.clear)
        .onAppear { loadSelectedVideo() }
        .onChange(of: selectedID) { _, _ in
            message = nil
            isZoomed = false
            dismissDrag = 0
            if !isScrubbingFilmstrip { loadSelectedVideo() }
        }
        .onChange(of: isScrubbingFilmstrip) { _, scrubbing in
            if scrubbing {
                videoLoadTask?.cancel()
                videoPlayback.stop()
            } else {
                loadSelectedVideo()
            }
        }
        .onDisappear { videoLoadTask?.cancel(); videoPlayback.stop() }
        .onChange(of: gallery.busy) { _, busy in
            if !busy, message == "사진 앱에 저장하고 있어요." { message = nil }
        }
        .sheet(isPresented: $showingShare) {
            if let shareFile { GalleryShareSheet(items: [shareFile]) }
            else if let shareImage { GalleryShareSheet(items: [shareImage]) }
        }
        .sheet(isPresented: $showingAnalysis, onDismiss: {
            analysisTask?.cancel()
            analysisTask = nil
        }) {
            GalleryPhotoAnalysisSheet(state: analysis, retry: { analyzePhoto() }) { showingAnalysis = false }
        }
        .systemAlert("선택한 항목을 삭제할까요?", isPresented: $confirmingDelete) {
            Button("삭제", role: .destructive) { deletePhoto() }
            Button("취소", role: .cancel) { photoToDelete = nil }
        } message: {
            Text("앱에 보관된 항목만 삭제합니다. iPhone 사진 앱의 원본은 유지됩니다.")
        }
    }

    private func mediaAccessibilityLabel(for photo: GalleryPhoto) -> String {
        let source = photo.local == nil ? "안경" : "iPhone"
        let kind = photo.imported?.format.isVideo == true ? "영상" : "사진"
        let date = photo.date.formatted(date: .abbreviated, time: .shortened)
        return "\(source) \(kind), \(date)"
    }

    private var photoFilmstrip: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(0..<photos.count, id: \.self) { index in
                            let photo = photos[index]
                            Button {
                                if filmstripDidDrag {
                                    filmstripDidDrag = false
                                    return
                                }
                                guard !isZoomed, !isDismissing else { return }
                                showPhoto(at: index)
                            } label: {
                                Group {
                                    if let local = photo.local { LibraryThumbnail(photo: local, repository: workspace.repository) }
                                    else if let imported = photo.imported { CaptureThumbnail(capture: imported, store: gallery.store) }
                                }
                                .frame(width: 36, height: 48)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(selectedID == photo.id ? Color.white.opacity(0.9) : Color.clear, lineWidth: 1.5)
                                }
                                .scaleEffect(x: selectedID == photo.id ? 1.16 : 1, anchor: .center)
                                .animation(.easeOut(duration: 0.14), value: selectedID)
                            }
                            .buttonStyle(.plain)
                            .id(photo.id)
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: GalleryTileFramesKey.self,
                                                           value: [photo.id: geometry.frame(in: .named("galleryFilmstrip"))])
                                }
                            }
                            .accessibilityLabel(mediaAccessibilityLabel(for: photo))
                        }
                    }
                    .padding(.horizontal, max(16, viewport.size.width / 2 - 18))
                }
                .scrollIndicators(.hidden)
                .coordinateSpace(name: "galleryFilmstrip")
                .frame(height: 64)
                .onPreferenceChange(GalleryTileFramesKey.self) { frames in
                    guard isScrubbingFilmstrip,
                          let photoID = frames.min(by: {
                              abs($0.value.midX - viewport.size.width / 2) < abs($1.value.midX - viewport.size.width / 2)
                          })?.key,
                          let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
                    scrubFilmstrip(to: index)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard !isZoomed, !isDismissing, !isPageTurning else { return }
                            guard abs(value.translation.width) > 6 || abs(value.translation.height) > 6 else { return }
                            if !isScrubbingFilmstrip {
                                isScrubbingFilmstrip = true
                                filmstripDidDrag = true
                                filmstripFeedback.prepare()
                            }
                        }
                        .onEnded { _ in
                            guard isScrubbingFilmstrip else { return }
                            isScrubbingFilmstrip = false
                            withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.9)) {
                                proxy.scrollTo(selectedID, anchor: .center)
                            }
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(150))
                                filmstripDidDrag = false
                            }
                        }
                )
                .onAppear { proxy.scrollTo(selectedID, anchor: .center) }
                .onChange(of: selectedID) { _, id in
                    guard !isScrubbingFilmstrip else { return }
                    withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.9)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 64)
    }

    @ViewBuilder
    private func photoTrackPage(at index: Int, currentIndex: Int, width: CGFloat, height: CGFloat) -> some View {
        if index >= 0 && index < photos.count {
            let photo = photos[index]
            GalleryPhotoPage(photo: photo, repository: workspace.repository, store: gallery.store,
                             videoPlayer: index == currentIndex ? videoPlayback.player : nil,
                             onZoomChange: { zoomed in
                                 guard index == currentIndex else { return }
                                 isZoomed = zoomed
                             },
                             onDismissDrag: { value in
                                 guard index == currentIndex, !isZoomed, !isDismissing, !isPageTurning else { return }
                                 let next = max(0, value)
                                 if dismissDrag != next { dismissDrag = next }
                             },
                             onDismissEnd: { predicted in
                                 guard index == currentIndex, !isZoomed, !isDismissing else { return }
                                 if dismissDrag > 80 || predicted > 150 {
                                     isDismissing = true
                                     withAnimation(.easeOut(duration: 0.28)) {
                                         closing = true
                                         dismissDrag += 80
                                     }
                                     Task {
                                         try? await Task.sleep(for: .milliseconds(280))
                                         // Already faded out, so skip the cover's own slide-down.
                                         var transaction = Transaction()
                                         transaction.disablesAnimations = true
                                         withTransaction(transaction) { dismiss() }
                                     }
                                 } else {
                                     withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dismissDrag = 0 }
                                 }
                             },
                             onPageDragChanged: { translation in
                                 guard index == currentIndex, !isZoomed, !isDismissing, !isPageTurning else { return }
                                 let hasNeighbor = translation < 0 ? currentIndex + 1 < photos.count : currentIndex > 0
                                 pageDrag.offset = hasNeighbor
                                     ? min(width, max(-width, translation))
                                     : translation * 0.2
                             },
                             onPageDragEnded: { translation, predicted in
                                 guard index == currentIndex else { return }
                                 finishPageDrag(translation, predicted: predicted, width: width, index: index)
                             },
                             dismissCornerRadius: index == currentIndex ? dismissCornerRadius : 0)
                .frame(width: width, height: height)
                .allowsHitTesting(index == currentIndex)
        } else {
            Color.black.frame(width: width, height: height)
        }
    }

    private func finishPageDrag(_ translation: CGFloat, predicted: CGFloat, width: CGFloat, index: Int) {
        guard !isPageTurning else { return }
        let direction = abs(translation) > 20 ? translation : predicted
        let nextIndex = direction < 0 ? index + 1 : index - 1
        let shouldTurn = abs(translation) > width * 0.2 || abs(predicted) > width * 0.32
        guard width > 0, shouldTurn, nextIndex >= 0, nextIndex < photos.count else {
            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.86)) { pageDrag.offset = 0 }
            return
        }

        isPageTurning = true
        let token = UUID()
        pageTurnToken = token
        let destination = direction < 0 ? -width : width
        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.86),
                      completionCriteria: .logicallyComplete) {
            pageDrag.offset = destination
        } completion: {
            guard pageTurnToken == token, selectedID == photos[index].id else {
                isPageTurning = false
                pageDrag.offset = 0
                return
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selectedID = photos[nextIndex].id
                pageDrag.offset = 0
                dismissDrag = 0
                isZoomed = false
            }
            isPageTurning = false
        }
    }

    private func scrubFilmstrip(to index: Int) {
        guard index >= 0, index < photos.count, photos[index].id != selectedID else { return }
        pageTurnToken = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedID = photos[index].id
            pageDrag.offset = 0
            dismissDrag = 0
        }
        filmstripFeedback.selectionChanged()
        filmstripFeedback.prepare()
    }

    private func loadSelectedVideo() {
        videoLoadTask?.cancel()
        guard let capture = selectedPhoto?.imported, capture.format.isVideo else {
            videoLoadTask = Task { await videoPlayback.stopAndWait() }
            return
        }
        videoLoadTask = Task {
            await videoPlayback.stopAndWait()
            guard !Task.isCancelled else { return }
            do {
                let file = try await gallery.store.file(id: capture.id)
                try Task.checkCancellation()
                videoPlayback.start(file)
            } catch is CancellationError {
            } catch {
                if selectedID == "glasses-\(capture.id)" { message = "영상을 열 수 없어요. 다시 시도해 주세요." }
            }
        }
    }

    private func showPhoto(at index: Int) {
        guard index >= 0, index < photos.count, photos[index].id != selectedID else { return }
        pageTurnToken = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedID = photos[index].id
            pageDrag.offset = 0
        }
    }

    private func actionButton(_ title: String, symbol: String, asset: String? = nil, destructive: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let asset {
                    Image(asset).resizable().scaledToFit().frame(width: 26, height: 26)
                } else {
                    Image(systemName: symbol).font(.system(size: 21, weight: .medium))
                }
            }
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .foregroundStyle(destructive ? .red : .white)
        .disabled(actionBusy || selectedPhoto == nil)
        .accessibilityLabel(title)
    }

    private func share() {
        guard let photo = selectedPhoto else { return }
        actionBusy = true
        Task {
            defer { actionBusy = false }
            do {
                if let local = photo.local {
                    let data = try await workspace.repository.photoData(id: local.id)
                    guard let image = UIImage(data: data) else { throw PhotoProcessingError.unsupportedImage }
                    shareImage = image
                    shareFile = nil
                } else if let imported = photo.imported {
                    shareFile = try await gallery.store.file(id: imported.id)
                    shareImage = nil
                }
                guard selectedID == photo.id else { return }
                showingShare = true
            } catch { if selectedID == photo.id { message = "사진을 공유할 수 없어요." } }
        }
    }

    private func save() {
        guard let photo = selectedPhoto else { return }
        if let local = photo.local {
            actionBusy = true
            Task {
                defer { actionBusy = false }
                do {
                    _ = try await workspace.exportPhotoToPhotos(id: local.id)
                    await workspace.reload()
                    if selectedID == photo.id { message = "iPhone 사진 앱에 저장했습니다." }
                } catch {
                    if selectedID == photo.id { message = (error as? PhotoExportFailure)?.message ?? "사진을 저장하지 못했어요." }
                }
            }
        } else if let imported = photo.imported {
            if imported.format.isVideo {
                gallery.saveSelectedVideos([imported.id])
                message = "영상 저장을 요청했어요."
            } else {
                gallery.saveSelectedPhotos([imported.id])
                message = "사진 앱에 저장하고 있어요."
            }
        }
    }

    private func analyzePhoto() {
        guard let photo = selectedPhoto, photo.imported?.format.isVideo != true else { return }
        analysisTask?.cancel()
        analysis = .loading
        showingAnalysis = true
        analysisTask = Task {
            do {
                let data: Data
                if let local = photo.local {
                    data = try await workspace.repository.photoData(id: local.id)
                } else if let imported = photo.imported {
                    let file = try await gallery.store.file(id: imported.id)
                    guard let preview = try await CapturePreview.shared.image(imported, file: file, pixels: 2_048) else {
                        throw PhotoProcessingError.unsupportedImage
                    }
                    data = preview
                } else { return }
                let jpeg = try await PhoneVisualImage().jpeg(data)
                let result = try await PhoneVisualAnalysis(configuration: .read()).analyze(
                    jpeg: jpeg,
                    question: "이 사진에 무엇이 있는지 설명해 주세요. 글자가 보이면 읽어 주세요.",
                    installationID: LiveVoiceConversation.installationID(),
                    maySend: { !Task.isCancelled })
                try Task.checkCancellation()
                analysis = .result(result.text)
            } catch is CancellationError {
            } catch let failure as VisualAnalysisFailure {
                guard !Task.isCancelled else { return }
                switch failure {
                case .limit: analysis = .failed("사진을 분석하기에 용량이 커요. 다른 사진으로 시도해 주세요.")
                case .timeout: analysis = .failed("분석 시간이 오래 걸리고 있어요. 잠시 후 다시 시도해 주세요.")
                default: analysis = .failed("AI가 사진을 분석하지 못했어요. 다시 시도해 주세요.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                analysis = .failed("AI가 사진을 분석하지 못했어요. 네트워크를 확인하고 다시 시도해 주세요.")
            }
        }
    }

    private func deletePhoto() {
        guard let photo = photoToDelete else { return }
        photoToDelete = nil
        actionBusy = true
        Task {
            defer { actionBusy = false }
            do {
                if let local = photo.local {
                    try await workspace.repository.deletePhoto(id: local.id)
                    await workspace.reload()
                } else if let imported = photo.imported {
                    try await gallery.store.delete(id: imported.id)
                    await gallery.reload()
                }
                GalleryPhotoLocations.shared.remove(photo.id, userID: Auth.auth().currentUser?.uid)
                dismiss()
            } catch { message = "사진을 삭제하지 못했어요. 다시 시도해 주세요." }
        }
    }
}

@MainActor final class GalleryPageDragState: ObservableObject {
    @Published var offset: CGFloat = 0
}

/// Applies the live page drag; only this modifier re-evaluates while the finger moves.
private struct GalleryPageOffset: ViewModifier {
    @ObservedObject var drag: GalleryPageDragState
    let base: CGFloat
    func body(content: Content) -> some View { content.offset(x: base + drag.offset) }
}

private struct GalleryViewerSlot: Identifiable {
    let index: Int
    let id: String
}

@MainActor struct GalleryPhotoPage: View {
    let photo: GalleryPhoto
    let repository: any LibraryRepository
    let store: ImportedCaptureStore
    let videoPlayer: AVPlayer?
    let onZoomChange: (Bool) -> Void
    let onDismissDrag: (CGFloat) -> Void
    let onDismissEnd: (CGFloat) -> Void
    let onPageDragChanged: (CGFloat) -> Void
    let onPageDragEnded: (CGFloat, CGFloat) -> Void
    var dismissCornerRadius: CGFloat = 0
    @State private var image: UIImage?
    @State private var failure = false
    @State private var zoomed = false
    @State private var dragAxis: Axis?

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let videoPlayer {
                    VideoPlayer(player: videoPlayer)
                        .clipShape(RoundedRectangle(cornerRadius: dismissCornerRadius, style: .continuous))
                        .accessibilityLabel("영상 재생")
                } else if let image {
                    // Rounds the photo itself, not the letterboxed page around it.
                    GalleryZoomableImage(image: image, cornerRadius: dismissCornerRadius) { isZoomed in
                        zoomed = isZoomed
                        onZoomChange(isZoomed)
                    }
                    .accessibilityLabel("선택한 사진")
                } else if failure {
                    ContentUnavailableView("미디어를 열 수 없습니다", systemImage: "photo")
                    } else {
                        Color.black
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 5)
                    .onChanged { value in
                        guard !zoomed else { return }
                        if dragAxis == nil {
                            if abs(value.translation.width) > abs(value.translation.height) * 1.15 { dragAxis = .horizontal }
                            else if abs(value.translation.height) > abs(value.translation.width) * 1.15 { dragAxis = .vertical }
                        }
                        if dragAxis == .horizontal {
                            onDismissDrag(0)
                            onPageDragChanged(value.translation.width)
                        } else if dragAxis == .vertical {
                            onPageDragChanged(0)
                            onDismissDrag(value.translation.height)
                        }
                    }
                    .onEnded { value in
                        let direction = dragAxis
                        dragAxis = nil
                        if direction == .horizontal {
                            onDismissDrag(0)
                            onPageDragEnded(value.translation.width, value.predictedEndTranslation.width)
                        } else if direction == .vertical {
                            onPageDragChanged(0)
                            onDismissEnd(value.predictedEndTranslation.height)
                        }
                    }
            )
        }
        .task(id: photo.id) {
failure = false
zoomed = false
dragAxis = nil
onZoomChange(false)
            do {
                let data: Data
                if let local = photo.local {
                    data = try await repository.photoData(id: local.id)
                } else if let imported = photo.imported {
                    let file = try await store.file(id: imported.id)
                    let previewSize = imported.format.isVideo ? 256 : 2_048
                    guard let preview = try await CapturePreview.shared.image(imported, file: file, pixels: previewSize) else {
image = nil
                        failure = true
                        return
                    }
                    data = preview
                } else { return }
                try Task.checkCancellation()
                let decoded = UIImage(data: data)
                // Decode off the main thread so the page is ready before it slides in.
                let ready = await decoded?.byPreparingForDisplay() ?? decoded
                try Task.checkCancellation()
                image = ready
                failure = image == nil
} catch is CancellationError { } catch { image = nil; failure = true }
        }
        .onDisappear { failure = false; zoomed = false }
    }
}

struct GalleryShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var recipient: ContactPhone? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        if #available(iOS 18.0, *), let recipient, let file = items.first as? URL,
           let provider = NSItemProvider(contentsOf: file) {
            let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
            let person = INPerson(personHandle: INPersonHandle(value: recipient.number, type: .phoneNumber),
                                  nameComponents: nil, displayName: recipient.name, image: nil,
                                  contactIdentifier: recipient.identifier, customIdentifier: nil)
            configuration.perItemMetadataProvider = { _, key in
                switch key {
                case .shareRecipients: return [person]
                default: return nil
                }
            }
            return UIActivityViewController(activityItemsConfiguration: configuration)
        }
        return UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

enum GalleryAnalysisState: Equatable {
    case loading
    case result(String)
    case failed(String)
}

/// White sheet (not glass) that shows the AI photo analysis: loading, result, or a retryable error.
private struct GalleryPhotoAnalysisSheet: View {
    let state: GalleryAnalysisState
    let retry: () -> Void
    let close: () -> Void
    @State private var pulse = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("완료", action: close)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(Color.black.opacity(0.07), in: Capsule())
            }
            .padding(.horizontal, 16).padding(.top, 18)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.white)
        .presentationCornerRadius(28)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            VStack(spacing: 18) {
                Spacer()
                Image("walkon_ai_sparkle").resizable().scaledToFit().frame(width: 56, height: 56)
                    .scaleEffect(pulse ? 1.12 : 0.9)
                    .opacity(pulse ? 1 : 0.6)
                    .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                Text("AI가 사진을 분석하고 있습니다")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.black)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        case .result(let text):
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        Image("walkon_ai_sparkle").resizable().scaledToFit().frame(width: 28, height: 28)
                        Text("AI 사진 분석").font(.system(size: 22, weight: .bold))
                    }
                    Text(text)
                        .font(.system(size: 17)).lineSpacing(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    HStack {
                    Spacer()
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        Label(copied ? "복사됨" : "복사", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 16).frame(height: 44)
                    .overlay(Capsule().strokeBorder(Color.black, lineWidth: 1.5))
                    }
                    .padding(.top, 12)
                }
                .foregroundStyle(Color.black)
                .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 20)
            }
        case .failed(let message):
            VStack(spacing: 14) {
                Spacer().frame(maxHeight: 60)
                Image("walkon_ai_sparkle").resizable().scaledToFit().frame(width: 44, height: 44).opacity(0.6)
                Text(message).font(.system(size: 16)).foregroundStyle(Color.black)
                    .multilineTextAlignment(.center).padding(.horizontal, 28)
                Button("다시 시도", action: retry).buttonStyle(.borderedProminent).tint(.black)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// UIScrollView-backed image like the Photos app: pinch around the fingers, double-tap to the tapped point, inertia and bounce.
struct GalleryZoomableImage: UIViewRepresentable {
    let image: UIImage
    var cornerRadius: CGFloat = 0
    let onZoomChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> GalleryZoomScrollView {
        let view = GalleryZoomScrollView()
        view.delegate = context.coordinator
        context.coordinator.scrollView = view
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        return view
    }

    func updateUIView(_ view: GalleryZoomScrollView, context: Context) {
        context.coordinator.onZoomChange = onZoomChange
        view.setImage(image)
        view.imageView.layer.cornerRadius = cornerRadius
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: GalleryZoomScrollView?
        var onZoomChange: (Bool) -> Void = { _ in }
        private var lastZoomed = false

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? GalleryZoomScrollView)?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? GalleryZoomScrollView)?.centerImage()
            let zoomed = scrollView.zoomScale > 1.01
            scrollView.isScrollEnabled = zoomed
            guard zoomed != lastZoomed else { return }
            lastZoomed = zoomed
            onZoomChange(zoomed)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            if scale <= 1.01 { scrollView.setZoomScale(1, animated: true) }
        }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            let imageView = scrollView.imageView
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let target: CGFloat = 2.5
                let point = gesture.location(in: imageView)
                let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
                scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                           width: size.width, height: size.height), animated: true)
            }
        }
    }
}

final class GalleryZoomScrollView: UIScrollView {
    let imageView = UIImageView()
    private var laidOutSize = CGSize.zero
    private var currentImage: UIImage?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        bouncesZoom = true
        minimumZoomScale = 1
        maximumZoomScale = 4
        isScrollEnabled = false
        imageView.contentMode = .scaleToFill
        imageView.clipsToBounds = true
        imageView.layer.cornerCurve = .continuous
        addSubview(imageView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: UIImage) {
        guard currentImage !== image else { return }
        currentImage = image
        imageView.image = image
        zoomScale = 1
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = currentImage, bounds.width > 0, bounds.height > 0, bounds.size != laidOutSize else {
            centerImage()
            return
        }
        laidOutSize = bounds.size
        zoomScale = 1
        let ratio = min(bounds.width / max(image.size.width, 1), bounds.height / max(image.size.height, 1))
        imageView.frame = CGRect(x: 0, y: 0, width: image.size.width * ratio, height: image.size.height * ratio)
        contentSize = imageView.frame.size
        centerImage()
    }

    func centerImage() {
        let horizontal = max(0, (bounds.width - imageView.frame.width) / 2)
        let vertical = max(0, (bounds.height - imageView.frame.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if zoomScale <= 1.001 { contentOffset = CGPoint(x: -horizontal, y: -vertical) }
    }
}
