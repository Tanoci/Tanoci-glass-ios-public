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

@MainActor struct GalleryFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    private let startsInAlbumList: Bool
    @ObservedObject private var gallery: GlassesGalleryModel
    @StateObject private var albumStore: GalleryAlbumStore
    @State private var showingAlbums = false
    @State private var selectedAlbumID: String?
    @State private var showingNewAlbum = false
    @State private var captureDates: [String: Date] = [:]
    @State private var didLoadCaptureDates = false
    @State private var didRefresh = false
    @State private var loadedPhotoIDs: [String] = []
    @State private var albumName = ""
    @State private var albumNameTaken = false
    // Long-press-then-drag selection in the library grid, shared with the map's place sheet.
    @State private var dragSelecting = false
    @State private var suppressTileTapUntil = Date.distantPast
    @State private var albumStartDate = Date()
    @State private var albumEndDate = Date()
    @State private var albumToEditDates: TravelAlbum?
    @ObservedObject private var photoLocations = GalleryPhotoLocations.shared
    @State private var showingMap = false
    @State private var selectedPhoto: GalleryPhoto?
    @State private var selectedVideo: ImportedCapture?
    @State private var confirmingVideoReview = false
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var showingSelected = false
    @State private var confirmingDelete = false
    @State private var albumToDelete: TravelAlbum?
    @State private var albumToRename: TravelAlbum?
    @State private var renamedAlbumName = ""
    @State private var suggestedShareAlbum: TravelAlbum?
    @State private var suggestedShareIntent: ConversationAlbumShareIntent?
    @State private var memoryVideoURL: URL?
    @State private var memoryVideoTitle = ""
    @State private var memoryVideoError: String?
    @State private var showingMemoryVideo = false
    @State private var memoryPlaybackID = UUID()
    @State private var memoryPhotos: [GalleryPhoto] = []
    @State private var memoryMusic: GalleryMemoryMusic = .serene
    @State private var showingMemoryShare = false
    @State private var showingSavedVideoAlert = false
    @State private var albumShareRecipient: ContactPhone?
    @State private var albumShareTargetName: String?
    @State private var pendingMemoryShare = false
    @State private var makingMemoryVideo = false
    @State private var savingMemoryVideo = false
    @State private var memoryVideoTask: Task<Void, Never>?
    @State private var memoryVideoProgress = 0.0
    @State private var albumPull: CGFloat = 0
    // Album -> list transition: the detail shrinks into its tile while the list shows underneath.
    @State private var closingAlbumID: String?
    @State private var closingTarget: CGRect?
    @State private var closeProgress: CGFloat = 0
    @State private var detailOpacity: Double = 1
    @State private var underlayDim: Double = 0.65
    @State private var albumFrames = GalleryAlbumFrameStore()
    @State private var listFrames = GalleryAlbumFrameStore()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var actionBusy = false
    @State private var selectionMessage: String?
    @State private var longPressSelectionID: String?

    init(workspace: FeatureWorkspace, startsInAlbumList: Bool = false) {
        self.workspace = workspace
        self.startsInAlbumList = startsInAlbumList
        self.gallery = workspace.gallery
        _showingAlbums = State(initialValue: startsInAlbumList)
        _albumStore = StateObject(wrappedValue: GalleryAlbumStore(userID: Auth.auth().currentUser?.uid))
        GalleryPhotoLocations.shared.switchAccount(Auth.auth().currentUser?.uid)
        GalleryMemoryImageCache.switchAccount(Auth.auth().currentUser?.uid)
    }

    private var photos: [GalleryPhoto] {
        let local = workspace.library.photos.map { GalleryPhoto(id: "phone-\($0.id)", date: $0.createdAt, local: $0, imported: nil) }
        let imported = gallery.captures.filter { $0.format.isPhoto || $0.format.isVideo }
            .map { GalleryPhoto(id: "glasses-\($0.id)", date: $0.importedAt, local: nil, imported: $0) }
        return (local + imported).sorted { $0.date < $1.date }
    }

    private var selectedPhotos: [GalleryPhoto] { photos.filter { selectedIDs.contains($0.id) } }
    private var displayedPhotos: [GalleryPhoto] {
        guard showingAlbums else { return photos }
        switch selectedAlbumID {
        case "glasses-photos": return photos.filter { $0.imported?.format.isPhoto == true }
        case "phone-photos": return photos.filter { $0.local != nil }
        case "favorites": return photos.filter { albumStore.favorites.contains($0.id) }
        case "videos": return photos.filter { $0.imported?.format.isVideo == true }
        case .some(let id):
            guard let album = albumStore.albums.first(where: { $0.id.uuidString == id }) else { return [] }
            return albumPhotos(in: album)
        case nil: return photos
        }
    }

    private var selectedTravelAlbum: TravelAlbum? {
        guard showingAlbums else { return nil }
        return albumStore.albums.first { $0.id.uuidString == selectedAlbumID }
    }

    private func albumPhotos(in album: TravelAlbum) -> [GalleryPhoto] {
        photos.filter { photo in
            guard let captured = captureDates[photo.id] ?? (photo.local == nil ? nil : photo.date) else { return false }
            return album.contains(captured)
        }
    }

    private func mediaAccessibilityLabel(for photo: GalleryPhoto) -> String {
        let source = photo.local == nil ? "안경" : "iPhone"
        let kind = photo.imported?.format.isVideo == true ? "영상" : "사진"
        let date = photo.date.formatted(date: .abbreviated, time: .shortened)
        return "\(source) \(kind), \(date)"
    }

    private var galleryStatusMessages: some View {
        VStack(alignment: .leading, spacing: 0) {
                    if let selectionMessage { FeatureCaption(selectionMessage).padding(16) }
                    if !gallery.allImportActive, let message = gallery.message,
                       !message.hasPrefix("파일 "), message != "안경에 가져올 파일이 없습니다." {
                        FeatureCaption(message).padding(16)
                    }
                    if let message = gallery.exportMessage,
                       !message.hasPrefix("폰 갤러리 저장 ") || message.contains("실패") || message.contains("확인 필요") || message.contains("대기") {
                        FeatureCaption(message).padding(16)
                    }
                    if let error = workspace.storageError { FeatureCaption(error).padding(16) }
                    if gallery.busy && !gallery.allImportActive && !gallery.checkingGlassesMedia {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text(gallery.downloadProgress?.label ?? "안경 파일을 처리하고 있어요")
                                Spacer()
                                Button("중지") { gallery.requestStop() }
                            }
                            if let percent = gallery.downloadProgress?.percent {
                                HStack {
                                    Text("가져오기 진행")
                                    Spacer()
                                    Text("\(percent)%").monospacedDigit()
                                }
                                .foregroundStyle(TanosiTheme.highlight)
                                GeometryReader { geometry in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(TanosiTheme.highlight.opacity(0.14))
                                        Capsule().fill(TanosiTheme.highlight)
                                            .frame(width: geometry.size.width * CGFloat(percent) / 100)
                                    }
                                }
                                .frame(height: 18)
                                .animation(.easeInOut(duration: 0.35), value: percent)
                            }
                        }
                        .font(.subheadline)
                        .padding(16)
                    }
        }
    }

    var body: some View {
        ZStack {
            (selectedTravelAlbum == nil ? Color.white : Color.black).ignoresSafeArea()
            if selectedTravelAlbum != nil, albumPull > 0 || closingAlbumID != nil {
                albumListUnderlay
                    .opacity(closingAlbumID != nil ? 1 : min(albumPull / 60, 1))
            }
        VStack(spacing: 0) {
            if selectedTravelAlbum == nil { header }
        ScrollViewReader { scrollProxy in
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                galleryStatusMessages
                if let album = selectedTravelAlbum {
                    memoryAlbumHero(album)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { drag in
                                    guard !selecting,
                                          drag.translation.height > abs(drag.translation.width) else { return }
                                    albumPull = max(0, drag.translation.height)
                                }
                                .onEnded { drag in
                                    guard albumPull > 0 else { return }
                                    if drag.translation.height > 120 ||
                                        (drag.translation.height > 40 && drag.predictedEndTranslation.height > 220) {
                                        closeAlbum()
                                    } else {
                                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                            albumPull = 0
                                        }
                                    }
                                }
                        )
                } else if showingAlbums { albumNavigation }
                if showingAlbums && selectedAlbumID == nil {
                    EmptyView()
                } else if displayedPhotos.isEmpty {
                    if selectedTravelAlbum != nil {
                        VStack(spacing: 12) {
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 40))
                            Text("미디어가 없습니다")
                                .font(.title3.bold())
                            Text("사진이나 동영상을 촬영하거나 안경 파일을 가져와 주세요.")
                                .font(.body)
                                .multilineTextAlignment(.center)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 300)
                        .padding(.horizontal, 24)
                    } else {
                        ContentUnavailableView(selectedAlbumID == "map" ? "위치가 기록된 항목이 없습니다" : "미디어가 없습니다",
                                               systemImage: selectedAlbumID == "map" ? "map" : "photo.on.rectangle",
                                               description: Text(selectedAlbumID == "map" ? "현재 앱 보관 항목에는 위치 정보가 저장되지 않습니다." : "사진이나 동영상을 촬영하거나 안경 파일을 가져와 주세요."))
                            .frame(maxWidth: .infinity, minHeight: 300)
                    }
                } else {
                    if selectedTravelAlbum != nil {
                        memoryPhotoMosaic
                    } else {
                    libraryGrid
                    }
                }
            }
            .padding(.top, showingAlbums ? 0 : 24)
            .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity)
        .scrollDisabled(selectedTravelAlbum != nil && albumPull > 0 || dragSelecting)
        .scrollBounceBehavior(.basedOnSize)
        .ignoresSafeArea(edges: selectedTravelAlbum == nil ? [] : .bottom)
        .modifier(GalleryRefreshModifier(enabled: selectedTravelAlbum == nil) { await refresh() })
        .task {
            await refresh()
            didRefresh = true
            handleAlbumFindRequest()
            handleAlbumShareRequest()
        }
        .task(id: photos.map(\.id)) { await loadCaptureDates() }
        .onAppear { scrollToLatestPhoto(using: scrollProxy) }
        .onChange(of: didRefresh) { _, refreshed in
            if refreshed { scrollToLatestPhoto(using: scrollProxy) }
        }
        .onChange(of: showingAlbums) { _, showing in
            if !showing { scrollToLatestPhoto(using: scrollProxy) }
        }
        .overlay(alignment: .bottom) { travelAlbumSelectionBar }
        // Stays on screen while the album scrolls.
        .overlay(alignment: .top) {
            if let album = selectedTravelAlbum {
                memoryAlbumControls(album, items: albumPhotos(in: album))
                    .padding(.horizontal, 16)
                    .padding(.top, 58)
                    .foregroundStyle(.white)
            }
        }
        }
        if selectedTravelAlbum == nil { bottomBar }
        }
        .background(selectedTravelAlbum == nil ? Color.white : Color.black)
        .modifier(GalleryAlbumDismissEffect(pull: albumPull, target: closingTarget, progress: closeProgress))
        .opacity(detailOpacity)
        .allowsHitTesting(closingAlbumID == nil)
        }
        .ignoresSafeArea(edges: selectedTravelAlbum == nil ? [] : .top)
        .preferredColorScheme(selectedTravelAlbum == nil ? .light : .dark)
        .onChange(of: selectedAlbumID, initial: true) { _, id in
            if !startsInAlbumList { workspace.galleryAlbumDetailVisible = showingAlbums && id != nil }
        }
        .onChange(of: showingAlbums) { _, isShowing in
            if !startsInAlbumList { workspace.galleryAlbumDetailVisible = isShowing && selectedAlbumID != nil }
        }
        .onChange(of: workspace.galleryBackRequest) { _, _ in
            guard !startsInAlbumList else { return }
            cancelSelection()
            selectedAlbumID = nil
            albumPull = 0
        }
        .fullScreenCover(item: $selectedPhoto) { photo in
            GalleryPhotoViewer(photos: displayedPhotos,
                               selectedID: photo.id, workspace: workspace, gallery: gallery, albumStore: albumStore)
        }
        .fullScreenCover(item: $selectedVideo) { video in
            GalleryPhotoViewer(photos: displayedPhotos.contains { $0.id == "glasses-\(video.id)" } ? displayedPhotos : photos,
                               selectedID: "glasses-\(video.id)", workspace: workspace, gallery: gallery, albumStore: albumStore)
        }
        .overlay {
            if gallery.allImportActive {
            ZStack {
                Color.black.opacity(0.48).ignoresSafeArea()
                VStack(spacing: 20) {
                    Text(gallery.allImportError == nil ? "안경 파일을 가져오는 중입니다" : "안경 파일을 가져오지 못했어요")
                        .font(.system(size: 23, weight: .bold))
                    Text(gallery.allImportError ?? gallery.message ?? "안경 Wi-Fi에 연결하고 있어요.")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    VStack(spacing: 12) {
                        HStack {
                            Text("가져오기 진행")
                            Spacer()
                            Text("\(gallery.allImportPercent)%").monospacedDigit()
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TanosiTheme.highlight)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(TanosiTheme.highlight.opacity(0.14))
                                Capsule().fill(TanosiTheme.highlight)
                                    .frame(width: geometry.size.width * CGFloat(gallery.allImportPercent) / 100)
                            }
                        }
                        .frame(height: 18)
                        .animation(.easeInOut(duration: 0.35), value: gallery.allImportPercent)
                    }
                    .padding(.top, 8)
                    Button(gallery.allImportError == nil ? "중지" : "닫기") {
                        if gallery.allImportError == nil { gallery.requestStop() }
                        else { gallery.dismissAllImportError() }
                    }
                        .frame(minHeight: 44)
                }
                .padding(28)
                .frame(maxWidth: 360)
                .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            }
            }
        }
        .alert("안내", isPresented: Binding(
            get: { gallery.needsGlassesConnectionAlert || gallery.glassesMediaAlert != nil },
            set: { if !$0 { gallery.clearGlassesConnectionAlert() } }
        )) {
            Button("확인", role: .cancel) { gallery.clearGlassesConnectionAlert() }
        } message: {
            Text(gallery.glassesMediaAlert ?? "안경을 연결한 뒤 다시 시도해 주세요.")
        }
        .fullScreenCover(isPresented: $showingMap) {
            GalleryPhotoMapView(photos: photos, workspace: workspace, gallery: gallery,
                                albumStore: albumStore, locations: photoLocations) { showingMap = false }
        }
        .onAppear { openRequestedPhoto(); openRequestedVideo() }
        .onAppear { handleAlbumCreationRequest() }
        .onChange(of: workspace.pendingAlbumCreation) { _, _ in handleAlbumCreationRequest() }
        .onChange(of: workspace.pendingAlbumFindName) { _, _ in handleAlbumFindRequest() }
        .onChange(of: workspace.pendingAlbumShare) { _, _ in handleAlbumShareRequest() }
        .onChange(of: gallery.videoToOpenID) { _, _ in openRequestedVideo() }
        .onChange(of: workspace.galleryPhotoToOpenID) { _, _ in openRequestedPhoto() }
        .onChange(of: gallery.captures.map(\.id)) { _, _ in openRequestedVideo() }
        .onChange(of: gallery.pendingVideoReview?.id) { _, id in
            confirmingVideoReview = id != nil
        }
        .onChange(of: gallery.accountGeneration) { _, _ in
            memoryVideoTask?.cancel()
            pendingMemoryShare = false
            showingMemoryShare = false
            showingMemoryVideo = false
            discardMemoryVideoFile()
            memoryVideoTitle = ""
            memoryVideoError = nil
            memoryVideoProgress = 0
            memoryPhotos = []
            albumShareRecipient = nil
            albumShareTargetName = nil
            showingSelected = false
            showingNewAlbum = false
            albumToDelete = nil
            albumToRename = nil
            albumToEditDates = nil
            suggestedShareAlbum = nil
            suggestedShareIntent = nil
            selectionMessage = nil
            captureDates = [:]
            loadedPhotoIDs = []
            didLoadCaptureDates = false
            didRefresh = false
            workspace.pendingAlbumShare = nil
            workspace.pendingAlbumFindName = nil
            workspace.pendingAlbumCreation = nil
            GalleryMemoryImageCache.switchAccount(Auth.auth().currentUser?.uid)
            albumStore.switchAccount(userID: Auth.auth().currentUser?.uid)
            photoLocations.switchAccount(Auth.auth().currentUser?.uid)
            selectedAlbumID = nil
            showingMap = false
            selectedPhoto = nil; selectedVideo = nil; confirmingVideoReview = false
            selecting = false; selectedIDs.removeAll()
        }
        .sheet(isPresented: $showingNewAlbum) { newAlbumSheet }
        .systemAlert("안경에서 가져온 영상을 확인할까요?", isPresented: $confirmingVideoReview) {
            Button("확인") {
                selectedVideo = gallery.pendingVideoReview
                gallery.clearPendingVideoReview()
            }
            Button("나중에", role: .cancel) { gallery.clearPendingVideoReview() }
        } message: { Text("영상은 앱 갤러리에 보관했습니다.") }
        .sheet(isPresented: $showingSelected) { selectedSheet }
.fullScreenCover(isPresented: $showingMemoryVideo, onDismiss: {
    if pendingMemoryShare {
        pendingMemoryShare = false
        showingMemoryShare = true
    }
}) {
            GalleryMemoryPlayer(photos: memoryPhotos, title: memoryVideoTitle,
                                repository: workspace.repository, store: gallery.store,
music: $memoryMusic, sharing: makingMemoryVideo, progress: memoryVideoProgress,
error: memoryVideoError,
                                close: { showingMemoryVideo = false }, cancelShare: cancelMemoryVideo) {
                makeMemoryVideo(photos: memoryPhotos, title: memoryVideoTitle, shareWhenReady: true)
            }
            .id(memoryPlaybackID)
        }
        .sheet(isPresented: $showingMemoryShare, onDismiss: discardMemoryVideoFile) {
            if let memoryVideoURL { GalleryShareSheet(items: [memoryVideoURL], recipient: albumShareRecipient) }
        }
        .systemAlert("영상이 저장되었습니다", isPresented: $showingSavedVideoAlert) {
            Button("보기") {
                // Opens the Photos app; iOS offers no public link to a single saved video.
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            }
            Button("닫기", role: .cancel) { }
        } message: { Text("저장한 영상을 사진 앱에서 볼까요?") }
        .systemAlert("선택한 사진 \(selectedIDs.count)장을 삭제할까요?", isPresented: $confirmingDelete) {
            Button("삭제", role: .destructive) { deleteSelected() }
            Button("취소", role: .cancel) { }
        } message: { Text("앱에 보관된 사진만 삭제합니다. iPhone 사진 앱에 저장된 사진은 유지됩니다.") }
        .systemAlert("앨범을 삭제할까요?", isPresented: Binding(
            get: { albumToDelete != nil },
            set: { if !$0 { albumToDelete = nil } }
        )) {
            Button("앨범 삭제", role: .destructive) {
                if let albumToDelete {
                    albumStore.remove(id: albumToDelete.id)
                    if selectedAlbumID == albumToDelete.id.uuidString { selectedAlbumID = nil }
                }
                albumToDelete = nil
            }
            Button("취소", role: .cancel) { albumToDelete = nil }
        } message: { Text("앨범만 삭제하며 사진과 영상은 보관함에 남습니다.") }
        .alert("앨범 이름 수정", isPresented: Binding(
            get: { albumToRename != nil },
            set: { if !$0 { albumToRename = nil } }
        )) {
            TextField("앨범 이름", text: $renamedAlbumName)
            Button("저장") {
                if let albumToRename {
                    albumStore.rename(id: albumToRename.id, to: renamedAlbumName.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                albumToRename = nil
            }
            .disabled(renamedAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                      albumStore.albums.contains {
                          $0.id != albumToRename?.id &&
                          $0.name.localizedStandardCompare(renamedAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                      })
            Button("취소", role: .cancel) { albumToRename = nil }
        } message: { Text("비어 있거나 같은 이름의 앨범은 사용할 수 없습니다.") }
        .alert("앨범 이름을 확인해 주세요", isPresented: Binding(
            get: { suggestedShareAlbum != nil },
            set: { if !$0 { suggestedShareAlbum = nil; suggestedShareIntent = nil } }
        )) {
            Button("이 앨범 공유") {
                if let suggestedShareAlbum, let suggestedShareIntent {
                    beginAlbumShare(suggestedShareAlbum, intent: suggestedShareIntent)
                }
                suggestedShareAlbum = nil
                suggestedShareIntent = nil
            }
            Button("취소", role: .cancel) {
                suggestedShareAlbum = nil
                suggestedShareIntent = nil
            }
        } message: {
            Text("\(suggestedShareIntent?.albumName ?? "") 대신 ‘\(suggestedShareAlbum?.name ?? "")’ 앨범을 공유할까요?")
        }
    }

    private func scrollToLatestPhoto(using proxy: ScrollViewProxy) {
        guard !showingAlbums, let id = displayedPhotos.last?.id else { return }
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(id, anchor: .bottom)
        }
    }

    private func openRequestedPhoto() {
        guard let id = workspace.galleryPhotoToOpenID,
              let photo = photos.first(where: { $0.local?.id == id }) else { return }
        selectedPhoto = photo
        workspace.clearGalleryPhotoToOpen(id: id)
    }

    private func openRequestedVideo() {
        guard let id = gallery.videoToOpenID,
              let video = gallery.captures.first(where: { $0.id == id }) else { return }
        selectedVideo = video
        gallery.clearVideoToOpen(id: id)
    }

    private func galleryTab(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 22))
                Text(title).font(.caption)
            }
            .foregroundStyle(selected ? TanosiTheme.primary : TanosiTheme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func beginNewAlbum() {
        albumStartDate = Date()
        albumEndDate = albumStartDate
        albumToEditDates = nil
        albumName = ""
        albumNameTaken = false
        showingNewAlbum = true
    }

    private func beginEditDates(_ album: TravelAlbum) {
        albumToEditDates = album
        albumStartDate = album.date
        albumEndDate = album.endDate ?? album.date
        showingNewAlbum = true
    }

    private var newAlbumSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(albumToEditDates == nil ? "새 추억 앨범" : "여행 날짜 수정").font(.title.bold())
                    Text("여행 기간에 찍은 사진이 모입니다.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 18) {
                    if albumToEditDates == nil {
                        TextField("여행지나 앨범 이름을 입력하세요", text: $albumName)
                            .font(.body)
                            .textInputAutocapitalization(.sentences)
                            .accessibilityLabel("앨범 이름")
                            .onChange(of: albumName) { _, _ in albumNameTaken = false }
                        Divider()
                        if albumNameTaken {
                            Text("같은 이름의 앨범이 이미 있어요. 다른 이름을 입력해 주세요.")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    DatePicker("여행 시작", selection: $albumStartDate, displayedComponents: .date)
                        .datePickerStyle(.compact)
                    DatePicker("여행 종료", selection: $albumEndDate,
                               in: Calendar.current.startOfDay(for: albumStartDate)...,
                               displayedComponents: .date)
                        .datePickerStyle(.compact)
                }
                .padding(20)
                .background(.white, in: RoundedRectangle(cornerRadius: 20))
                Spacer()
            }
            .padding(20)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .onChange(of: albumStartDate) { _, startDate in
                if Calendar.current.startOfDay(for: albumEndDate) < Calendar.current.startOfDay(for: startDate) {
                    albumEndDate = startDate
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("취소") { showingNewAlbum = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(albumToEditDates == nil ? "추가" : "저장") {
                        if let albumToEditDates {
                            albumStore.updateDates(id: albumToEditDates.id,
                                                   startDate: albumStartDate, endDate: albumEndDate)
                        } else {
                            let trimmed = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let name = trimmed.isEmpty ? "나의 추억" : trimmed
                            guard !albumStore.hasAlbum(named: name) else {
                                albumNameTaken = true
                                return
                            }
                            albumStore.add(name: name, startDate: albumStartDate, endDate: albumEndDate)
                            selectedAlbumID = nil
                        }
                        showingNewAlbum = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func memoryAlbumControls(_ album: TravelAlbum, items: [GalleryPhoto]) -> some View {
        HStack {
            Button {
                closeAlbum()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.bold))
                    .frame(width: 48, height: 48)
                    .shadow(color: .black.opacity(0.85), radius: 4, y: 2)
            }
            .accessibilityLabel("앨범 목록으로")
            Spacer()
            if makingMemoryVideo {
                Button(action: cancelMemoryVideo) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.35), lineWidth: 5)
                        Circle().trim(from: 0, to: memoryVideoProgress)
                            .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        if savingMemoryVideo {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                        }
                    }
                    .frame(width: 40, height: 40)
                    .frame(width: 48, height: 48)
                }
                .disabled(savingMemoryVideo)
                .accessibilityLabel(savingMemoryVideo ? "사진 보관함에 영상 저장 중" : "영상 생성 \(Int(memoryVideoProgress * 100))퍼센트, 취소")
            } else {
                Menu {
                    Button("영상 공유", systemImage: "square.and.arrow.up") {
                        makeMemoryVideo(photos: items, title: album.name, music: album.music, shareWhenReady: true)
                    }
                    .disabled(items.allSatisfy { $0.imported?.format.isVideo == true })
                    Button("영상 저장", systemImage: "square.and.arrow.down") {
                        makeMemoryVideo(photos: items, title: album.name, music: album.music, saveWhenReady: true)
                    }
                    .disabled(items.allSatisfy { $0.imported?.format.isVideo == true })
                    Button("여행 날짜 수정", systemImage: "calendar") {
 beginEditDates(album)
 }
 Button("앨범 이름 수정", systemImage: "pencil") {
                        renamedAlbumName = album.name
                        albumToRename = album
                    }
                    Button("앨범 삭제", systemImage: "trash", role: .destructive) {
                        albumToDelete = album
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .shadow(color: .black.opacity(0.85), radius: 4, y: 2)
                }
                .accessibilityLabel("앨범 옵션")
            }
            Button(selecting ? "완료" : "선택") {
                if selecting { cancelSelection() } else { selecting = true }
            }
            .font(.headline)
            .frame(height: 48)
            .padding(.horizontal, 18)
            .shadow(color: .black.opacity(0.85), radius: 4, y: 2)
        }
    }

    private func memoryAlbumHero(_ album: TravelAlbum) -> some View {
        let items = albumPhotos(in: album)
        let stills = items.filter { $0.imported?.format.isVideo != true }
        return ZStack(alignment: .bottomLeading) {
            GalleryAlbumCover(photos: Array((stills.isEmpty ? items : stills).reversed()),
                              repository: workspace.repository, store: gallery.store, animated: true,
                              paused: albumPull > 0,
                              onPhotoTap: { photo in
                                  guard Date() >= workspace.gallerySuppressTapUntil else { return }
                                  selectedPhoto = photo
                              })
            LinearGradient(colors: [.black.opacity(0.25), .clear],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(album.name).font(.system(size: 36, weight: .bold)).lineLimit(2)
                        HStack(spacing: 5) {
                            Image(systemName: "clock.arrow.circlepath")
                            Text(album.dateRangeLabel)
                            Text("·")
                            Image(systemName: "photo.on.rectangle")
                            Text("\(items.count)개")
                        }
                        // Dates and count always stay on one line; long ranges shrink instead of wrapping.
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    }
                    .font(.subheadline.weight(.semibold))
                    .shadow(color: .black.opacity(0.8), radius: 4, y: 2)
                    Spacer(minLength: 0)
                    Button { playMemory(photos: items, title: album.name, music: album.music) } label: {
                        Image(systemName: "play.fill")
                            .font(.title2).frame(width: 56, height: 56)
                            .shadow(color: .black.opacity(0.85), radius: 4, y: 2)
                    }
                    .accessibilityLabel("추억 재생")
                    .disabled(items.allSatisfy { $0.imported?.format.isVideo == true })
                }
                .padding(.bottom, 36)
            }
            .padding(.horizontal, 16)
            .foregroundStyle(.white)
        }
        .frame(height: max(400, UIScreen.main.bounds.height * 0.52))
        .clipped()
    }

    private var memoryPhotoMosaic: some View {
        let items = displayedPhotos
        let gap: CGFloat = 3
        let tileWidth = (UIScreen.main.bounds.width - gap * 2) / 3
        return Grid(horizontalSpacing: gap, verticalSpacing: gap) {
            GridRow {
                ForEach(0..<3, id: \.self) { index in
                    if index < items.count {
                        memoryPhotoTile(items[index], size: tileWidth)
                    } else {
                        Color.clear.frame(width: tileWidth, height: tileWidth)
                    }
                }
            }
            ForEach(Array(stride(from: 3, to: items.count, by: 3)), id: \.self) { start in
                GridRow {
                    memoryPhotoTile(items[start], size: tileWidth * 2 + gap)
                        .gridCellColumns(2)
                    VStack(spacing: gap) {
                        if start + 1 < items.count {
                            memoryPhotoTile(items[start + 1], size: tileWidth)
                        }
                        if start + 2 < items.count {
                            memoryPhotoTile(items[start + 2], size: tileWidth)
                        }
                    }
                }
            }
        }
        .background(Color(white: 0.16))
    }

    private func memoryPhotoTile(_ photo: GalleryPhoto, size: CGFloat) -> some View {
        Button {
            guard Date() >= workspace.gallerySuppressTapUntil else { return }
            if longPressSelectionID == photo.id {
                longPressSelectionID = nil
                return
            }
            if selecting {
                if !selectedIDs.insert(photo.id).inserted { selectedIDs.remove(photo.id) }
            } else if let video = photo.imported, video.format.isVideo {
                selectedVideo = video
            } else {
                selectedPhoto = photo
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let local = photo.local { LibraryThumbnail(photo: local, repository: workspace.repository) }
                else if let imported = photo.imported { CaptureThumbnail(capture: imported, store: gallery.store) }
                if selecting && selectedIDs.contains(photo.id) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.blue)
                        .frame(width: 19, height: 19)
                        .background(.white, in: Circle())
                        .padding(5)
                }
            }
            .frame(width: size, height: size)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .clipped()
        .onLongPressGesture(minimumDuration: 0.4, pressing: { pressing in
            if !pressing {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    if longPressSelectionID == photo.id { longPressSelectionID = nil }
                }
            }
        }, perform: {
            selecting = true
            longPressSelectionID = photo.id
            selectedIDs.insert(photo.id)
        })
        .accessibilityLabel(mediaAccessibilityLabel(for: photo))
        .accessibilityAddTraits(selecting && selectedIDs.contains(photo.id) ? [.isSelected] : [])
    }

    private var albumNavigation: some View { albumNavigationContent(asList: false) }

    private func albumNavigationContent(asList: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if selectedAlbumID != nil && !asList {
                Text(albumTitle).font(.largeTitle.bold())
                HStack {
                    Text("\(displayedPhotos.count)개 항목").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if let album = albumStore.albums.first(where: { $0.id.uuidString == selectedAlbumID }) {
                        Button { playMemory(photos: displayedPhotos, title: albumTitle, music: album.music) } label: {
                            Label(makingMemoryVideo ? "영상 만드는 중" : "추억 재생", systemImage: "play.circle.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .disabled(makingMemoryVideo || displayedPhotos.allSatisfy { $0.imported?.format.isVideo == true })
                    }
                }
            }
            if selectedAlbumID == nil || asList {
                if !albumStore.albums.isEmpty {
                    Text("추억 앨범").font(.title2.bold())
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(albumStore.albums) { album in
                                ZStack(alignment: .bottomTrailing) {
                                albumButton(album.name, symbol: "photo.on.rectangle", id: album.id.uuidString,
                                            items: albumPhotos(in: album),
                                            width: UIScreen.main.bounds.width * 0.62,
                                            height: UIScreen.main.bounds.width * 0.52,
                                            subtitle: album.dateRangeLabel)
                                        // Never disabled: a disabled button lets the tap fall through and open the album instead.
                                        Button { playAlbumFromList(album) } label: {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 17, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .frame(width: 44, height: 44)
                                                .background(.black.opacity(0.65), in: Circle())
                                                .contentShape(Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("\(album.name) 추억 재생")
                                        .padding(8)
                                }
                                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18))
                                    .contextMenu {
                                        Button("재생", systemImage: "play.fill") {
                                            playMemory(photos: albumPhotos(in: album), title: album.name, music: album.music)
                                        }
                                        .disabled(makingMemoryVideo || albumPhotos(in: album).allSatisfy { $0.imported?.format.isVideo == true })
                                        Button("영상 공유", systemImage: "square.and.arrow.up") {
                                            makeMemoryVideo(photos: albumPhotos(in: album), title: album.name,
                                                            music: album.music, shareWhenReady: true)
                                        }
                                        .disabled(albumPhotos(in: album).allSatisfy { $0.imported?.format.isVideo == true })
                                        Button("여행 날짜 수정", systemImage: "calendar") {
                                            beginEditDates(album)
                                        }
                                        Button("앨범 삭제", systemImage: "trash", role: .destructive) {
                                            albumToDelete = album
                                        }
                                    } preview: {
                                        albumButton(album.name, symbol: "photo.on.rectangle", id: album.id.uuidString,
                                                    items: albumPhotos(in: album),
                                                    width: UIScreen.main.bounds.width * 0.70,
                                                    height: UIScreen.main.bounds.width * 0.59,
                                                    subtitle: album.dateRangeLabel)
                                            .overlay(alignment: .bottomTrailing) {
                                                Image(systemName: "play.fill")
                                                    .font(.system(size: 17, weight: .semibold))
                                                    .foregroundStyle(.white)
                                                    .frame(width: 44, height: 44)
                                                    .background(.black.opacity(0.65), in: Circle())
                                                    .padding(8)
                                            }
                                            .allowsHitTesting(false)
                                    }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
                Text("모아보기").font(.title2.bold()).padding(.top, albumStore.albums.isEmpty ? 0 : 24)
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        albumButton("즐겨찾기", symbol: "heart.fill", id: "favorites",
                                    items: photos.filter { albumStore.favorites.contains($0.id) })
                        albumButton("지도", symbol: "map", id: "map",
                                    items: photos.filter { photoLocations.points[$0.id] != nil })
                        albumButton("비디오", symbol: "video", id: "videos",
                                    items: photos.filter { $0.imported?.format.isVideo == true })
                    }
                }
                .scrollIndicators(.hidden)
                Text("촬영 기기별")
                    .font(.title2.bold())
                    .padding(.top, 24)
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        albumButton("안경 사진", symbol: "eyeglasses", id: "glasses-photos",
                                    items: photos.filter { $0.imported?.format.isPhoto == true })
                        albumButton("휴대폰 사진", symbol: "iphone", id: "phone-photos",
                                    items: photos.filter { $0.local != nil })
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(16)
        // Only the underlay reports tile frames: it sits where the real list will appear.
        .onPreferenceChange(GalleryAlbumFrameKey.self) { frames in
            if asList { albumFrames.frames.merge(frames) { $1 } } else { listFrames.frames.merge(frames) { $1 } }
        }
    }

    private var albumTitle: String {
        switch selectedAlbumID {
        case "glasses-photos": "안경 사진"
        case "phone-photos": "휴대폰 사진"
        case "favorites": "즐겨찾기"
        case "map": "지도"
        case "videos": "비디오"
        case .some(let id): albumStore.albums.first { $0.id.uuidString == id }?.name ?? "앨범"
        case nil: "앨범"
        }
    }

    private func albumButton(_ title: String, symbol: String, id: String, items: [GalleryPhoto],
                             width: CGFloat = 132, height: CGFloat = 132, subtitle: String? = nil) -> some View {
        Button {
            guard Date() >= workspace.gallerySuppressTapUntil else { return }
            if id == "map" { showingMap = true } else { openAlbum(id) }
        } label: {
            ZStack(alignment: .bottomLeading) {
                TanosiTheme.surface
                if id == "map" {
                    Map(initialPosition: .automatic) { }
                        .allowsHitTesting(false)
                } else if let cover = items.last(where: { $0.imported?.format.isVideo != true }) ?? items.last {
                    if let local = cover.local { LibraryThumbnail(photo: local, repository: workspace.repository) }
                    else if let imported = cover.imported { CaptureThumbnail(capture: imported, store: gallery.store) }
                } else {
                    Image(systemName: symbol).font(.title).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(subtitle == nil ? .subheadline.weight(.semibold) : .headline.weight(.semibold))
                        .lineLimit(1)
                    Text(subtitle ?? "\(items.count)개 항목")
                        .font(subtitle == nil ? .caption2 : .caption)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(width: width, alignment: .leading)
            }
            .foregroundStyle(.white)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            // A wide cover photo is drawn past the card and would otherwise take taps meant for the next card.
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: GalleryAlbumFrameKey.self, value: [id: geometry.frame(in: .global)])
            }
        }
        .accessibilityLabel("\(title), \(items.count)개 항목")
    }

    private var galleryTabBar: some View {
        HStack(spacing: 0) {
            galleryTab("보관함", symbol: "photo.on.rectangle", selected: !showingAlbums) {
                cancelSelection()
                showingAlbums = false
            }
            galleryTab("앨범", symbol: "square.stack", selected: showingAlbums) {
                cancelSelection()
                showingAlbums = true
            }
        }
        .padding(.vertical, 8)
        .background(Color.white)
    }

    /// The album list, laid out exactly where the real list appears, shown behind the shrinking album.
    private var albumListUnderlay: some View {
        VStack(spacing: 0) {
            header
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    galleryStatusMessages
                    albumNavigationContent(asList: true)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            galleryTabBar
        }
        // The open album ignores the top safe area; the real list does not.
        .padding(.top, UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first?.keyWindow?.safeAreaInsets.top ?? 0)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .overlay(Color.black.opacity(underlayDim))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Grows the album out of its tile; the list stays visible underneath so nothing flashes.
    private func openAlbum(_ id: String) {
        guard !reduceMotion, closingAlbumID == nil, showingAlbums,
              albumStore.albums.contains(where: { $0.id.uuidString == id }),
              let frame = listFrames.frames[id] else {
            selectedAlbumID = id
            return
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            closingTarget = frame
            closeProgress = 1
            underlayDim = 0
            closingAlbumID = id
            selectedAlbumID = id
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(.easeInOut(duration: 0.4)) {
                closeProgress = 0
                underlayDim = 0.65
            }
            try? await Task.sleep(for: .milliseconds(430))
            var settle = Transaction()
            settle.disablesAnimations = true
            withTransaction(settle) {
                closingTarget = nil
                closingAlbumID = nil
            }
        }
    }

    private func closeAlbum() {
        guard let id = selectedAlbumID, closingAlbumID == nil else { return }
        cancelSelection()
        guard !reduceMotion else {
            selectedAlbumID = nil
            albumPull = 0
            return
        }
        closingAlbumID = id
        Task { @MainActor in
            // Wait for the list underneath to report where the album's tile is.
            var tries = 0
            while albumFrames.frames[id] == nil && tries < 25 {
                try? await Task.sleep(for: .milliseconds(16))
                tries += 1
            }
            let size = UIScreen.main.bounds.size
            var target = albumFrames.frames[id]
                ?? CGRect(x: 16, y: size.height * 0.4, width: size.width * 0.62, height: size.width * 0.52)
            // Land on the tile itself, even when it is partly off the right edge; only pull it back in
            // when most of it is off screen, so the album does not fly out of view.
            if size.width - target.minX < target.width * 0.5 {
                target.origin.x = max(16, size.width - target.width - 16)
            }
            closingTarget = target
            withAnimation(.easeInOut(duration: 0.4)) {
                closeProgress = 1
                underlayDim = 0
            }
            withAnimation(.easeOut(duration: 0.15).delay(0.27)) { detailOpacity = 0 }
            try? await Task.sleep(for: .milliseconds(430))
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                // A newer selection made while closing (e.g. an album created from chat) must stay open.
                if selectedAlbumID == id { selectedAlbumID = nil }
                albumPull = 0
                closeProgress = 0
                closingTarget = nil
                closingAlbumID = nil
                albumFrames.frames = [:]
                detailOpacity = 1
                underlayDim = 0.65
            }
        }
    }

    private var header: some View {
        ZStack {
Text(showingAlbums ? "추억 앨범" : "보관함").font(.system(size: 20, weight: .semibold))
            HStack {
                Button {
                    if showingAlbums && selectedAlbumID != nil {
                        cancelSelection()
                        selectedAlbumID = nil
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
            Spacer()
if selecting {
                Button("전체 선택") { selectedIDs.formUnion(displayedPhotos.map(\.id)) }
                    .font(.system(size: 15, weight: .medium))
                    .frame(minHeight: 52)
                Button { cancelSelection() } label: {
                    Image(systemName: "xmark").font(.system(size: 20)).frame(width: 52, height: 52)
                }
                .accessibilityLabel("선택 취소")
            } else if showingAlbums {
                if selectedAlbumID == nil {
                    Button("앨범 추가") { beginNewAlbum() }
                        .font(.system(size: 15, weight: .medium))
                        .frame(minHeight: 52)
                } else {
                    Button("선택") { selecting = true }
                        .font(.system(size: 15, weight: .medium))
                        .frame(minWidth: 52, minHeight: 52)
                }
            } else {
                Button { gallery.importFromGlasses() } label: {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 21)).frame(width: 52, height: 52)
                }
                .accessibilityLabel("안경 파일 가져오기")
                .disabled(gallery.busy)
.modifier(FeatureGuideTarget(route: .gallery, shape: .circle))
                Button("선택") { selecting = true }
                    .font(.system(size: 15, weight: .medium))
                    .frame(minWidth: 52, minHeight: 52)
                    .modifier(FeatureGuideTarget(route: .gallery, step: "select"))
            }
            }
        }
        .foregroundStyle(TanosiTheme.text)
        .padding(.leading, 20)
        .padding(.trailing, 16)
    }

    /// 보관함 and the 즐겨찾기·비디오·기기별 albums: tap to open, long-press (and drag) to select.
    private var libraryGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 5), spacing: 2) {
            ForEach(displayedPhotos) { photo in libraryTile(photo) }
        }
        .galleryDragSelect(ids: displayedPhotos.map(\.id), selectedIDs: $selectedIDs, selecting: $selecting,
                           active: $dragSelecting, suppressTapUntil: $suppressTileTapUntil)
        .onChange(of: dragSelecting) { _, active in workspace.galleryDragSelecting = active }
    }

    private func libraryTile(_ photo: GalleryPhoto) -> some View {
        Button {
            guard Date() >= workspace.gallerySuppressTapUntil, Date() >= suppressTileTapUntil else { return }
            if selecting {
                if !selectedIDs.insert(photo.id).inserted { selectedIDs.remove(photo.id) }
            } else if let video = photo.imported, video.format.isVideo { selectedVideo = video }
            else { selectedPhoto = photo }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let local = photo.local { LibraryThumbnail(photo: local, repository: workspace.repository) }
                    else if let imported = photo.imported { CaptureThumbnail(capture: imported, store: gallery.store) }
                }
                if selecting, selectedIDs.contains(photo.id) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.blue)
                        .frame(width: 19, height: 19)
                        .background(.white, in: Circle())
                        .padding(5)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipped()
        }
        .buttonStyle(.plain)
        .id(photo.id)
        .galleryDragSelectTile(photo.id)
        .accessibilityLabel(mediaAccessibilityLabel(for: photo))
        .accessibilityAddTraits(selecting && selectedIDs.contains(photo.id) ? [.isSelected] : [])
    }

    /// Like the Photos app, selecting swaps the tabs for the selection actions.
    @ViewBuilder private var bottomBar: some View {
        if selecting { selectionBar(inTabBar: true) } else { galleryTabBar }
    }

    /// Travel albums have no tab bar, so their selection bar floats over the photos.
    @ViewBuilder private var travelAlbumSelectionBar: some View {
        if selecting && selectedTravelAlbum != nil { selectionBar(inTabBar: false) }
    }

    private func selectionBar(inTabBar: Bool) -> some View {
        GallerySelectionBar(count: selectedIDs.count, disabled: actionBusy || gallery.busy,
                            onDark: !inTabBar && selectedTravelAlbum != nil, inTabBar: inTabBar,
                            onSave: saveSelected, onShowSelected: { showingSelected = true },
                            onDelete: { confirmingDelete = true })
    }

    private var selectedSheet: some View {
        GallerySelectedSheet(photos: selectedPhotos, workspace: workspace, gallery: gallery,
                             onClearAll: cancelSelection) {
            selectionMessage = "선택한 항목을 공유할 수 없습니다. 다시 시도해 주세요."
        }
    }

    private func cancelSelection() {
        selecting = false
        selectedIDs.removeAll()
        selectionMessage = nil
    }

    private func playAlbumFromList(_ album: TravelAlbum) {
        let items = albumPhotos(in: album)
        guard !makingMemoryVideo else {
            selectionMessage = "추억 영상을 만드는 중이에요. 끝난 뒤 다시 재생해 주세요."
            return
        }
        guard items.contains(where: { $0.imported?.format.isVideo != true }) else {
            selectionMessage = "\(album.name) 앨범에 재생할 사진이 없습니다."
            return
        }
        playMemory(photos: items, title: album.name, music: album.music)
    }

    private func playMemory(photos: [GalleryPhoto], title: String, music: GalleryMemoryMusic?) {
        memoryPhotos = photos.filter { $0.imported?.format.isVideo != true }
        guard !memoryPhotos.isEmpty else { return }
        if let ready = memoryPhotos.firstIndex(where: { GalleryMemoryImageCache.images[$0.id] != nil }) {
            memoryPhotos = Array(memoryPhotos[ready...]) + Array(memoryPhotos[..<ready])
        }
        memoryVideoTitle = title
        memoryVideoError = nil
        memoryMusic = music ?? .serene
        memoryPlaybackID = UUID()
        showingMemoryVideo = true
    }

    private func handleAlbumCreationRequest() {
        guard let creation = workspace.pendingAlbumCreation else { return }
        workspace.pendingAlbumCreation = nil
        guard let userID = Auth.auth().currentUser?.uid else {
            selectionMessage = "로그인 후 앨범을 만들 수 있어요."
            return
        }
        albumStore.switchAccount(userID: userID)
        guard !albumStore.albums.contains(where: { $0.name.localizedStandardCompare(creation.name) == .orderedSame }) else {
            selectionMessage = "같은 이름의 앨범이 이미 있어요. 다른 이름으로 다시 요청해 주세요."
            return
        }
        albumStore.add(name: creation.name, startDate: creation.startDate, endDate: creation.endDate)
        showingAlbums = true
        selectedAlbumID = albumStore.albums.last?.id.uuidString
    }

    private func handleAlbumShareRequest() {
        guard !startsInAlbumList, didRefresh, didLoadCaptureDates,
              loadedPhotoIDs == photos.map(\.id), let intent = workspace.pendingAlbumShare else { return }
        workspace.pendingAlbumShare = nil
        guard !makingMemoryVideo else {
            selectionMessage = "다른 앨범 영상을 만드는 중입니다. 완료 후 다시 요청해 주세요."
            return
        }
        let matches = albumStore.albums.filter {
            $0.name.localizedStandardCompare(intent.albumName) == .orderedSame ||
            $0.name.localizedStandardCompare(intent.albumName + " 앨범") == .orderedSame
        }
        if matches.count == 1, let album = matches.first {
            beginAlbumShare(album, intent: intent)
            return
        }
        guard matches.isEmpty else {
            selectionMessage = "같은 이름의 앨범이 여러 개입니다. 갤러리에서 직접 선택해 주세요."
            return
        }
        let similar = albumStore.albums.filter {
            ConversationAlbumShareIntent.isOneCharacterDifferent($0.name, intent.albumName) ||
            ConversationAlbumShareIntent.isOneCharacterDifferent($0.name, intent.albumName + " 앨범")
        }
        if similar.count == 1 {
            suggestedShareAlbum = similar[0]
            suggestedShareIntent = intent
        } else {
            selectionMessage = similar.isEmpty ? "\(intent.albumName) 앨범을 찾지 못했습니다." : "비슷한 이름의 앨범이 여러 개입니다. 갤러리에서 직접 선택해 주세요."
        }
    }

    private func handleAlbumFindRequest() {
        guard !startsInAlbumList, didRefresh, didLoadCaptureDates,
              loadedPhotoIDs == photos.map(\.id), let name = workspace.pendingAlbumFindName else { return }
        workspace.pendingAlbumFindName = nil
        showingAlbums = true
        let matches = albumStore.albums.filter {
            $0.name.localizedStandardCompare(name) == .orderedSame ||
            $0.name.localizedStandardCompare(name + " 앨범") == .orderedSame
        }
        if matches.count == 1 { selectedAlbumID = matches[0].id.uuidString }
        else {
            selectedAlbumID = nil
            selectionMessage = matches.isEmpty ? "\(name) 앨범을 찾지 못했습니다." : "같은 이름의 앨범이 여러 개입니다. 목록에서 선택해 주세요."
        }
    }

    private func beginAlbumShare(_ album: TravelAlbum, intent: ConversationAlbumShareIntent) {
        guard !makingMemoryVideo else {
            selectionMessage = "다른 앨범 영상을 만드는 중입니다. 완료 후 다시 요청해 주세요."
            return
        }
        let items = albumPhotos(in: album)
        guard items.contains(where: { $0.imported?.format.isVideo != true }) else {
            selectionMessage = "\(album.name) 앨범에 영상으로 만들 사진이 없습니다."
            return
        }
        showingAlbums = true
        selectedAlbumID = album.id.uuidString
        albumShareRecipient = nil
        albumShareTargetName = intent.recipientName
        makeMemoryVideo(photos: items, title: album.name, music: album.music,
                        shareWhenReady: true, saveWhenReady: true)
    }

    private func makeMemoryVideo(photos: [GalleryPhoto], title: String,
                                 music: GalleryMemoryMusic? = nil, shareWhenReady: Bool = false,
                                 saveWhenReady: Bool = false) {
        let selection = photos.filter { $0.imported?.format.isVideo != true }
        guard let accountID = Auth.auth().currentUser?.uid, !makingMemoryVideo, !selection.isEmpty else { return }
        let accountGeneration = gallery.accountGeneration
        let selectedMusic = music ?? memoryMusic
        makingMemoryVideo = true
        memoryVideoProgress = 0
        memoryVideoTitle = title
        discardMemoryVideoFile()
        memoryVideoError = nil
        selectionMessage = nil
        memoryVideoTask = Task {
            defer { makingMemoryVideo = false; memoryVideoTask = nil }
            do {
            var images: [Data] = []
            for (index, photo) in selection.enumerated() {
                try Task.checkCancellation()
                guard Auth.auth().currentUser?.uid == accountID,
                      gallery.accountGeneration == accountGeneration else { throw CancellationError() }
                let data: Data
                    if let local = photo.local {
                    data = try await workspace.repository.photoData(id: local.id)
                    } else if let imported = photo.imported {
                        let file = try await gallery.store.file(id: imported.id)
                        guard let preview = try await CapturePreview.shared.image(imported, file: file, pixels: 2_048) else {
                            throw PhotoProcessingError.unsupportedImage
                        }
                    data = preview
                } else {
                    throw PhotoProcessingError.unsupportedImage
                    }
                images.append(try await GalleryMemoryMovie.prepare(data))
                try Task.checkCancellation()
                memoryVideoProgress = 0.1 * Double(index + 1) / Double(selection.count)
                }
                let madeURL = try await GalleryMemoryMovie.make(images: images, title: title,
                                                          date: selection.first?.date ?? Date(), music: selectedMusic,
                                                          displaySize: UIScreen.main.bounds.size) {
                memoryVideoProgress = $0
            }
            memoryVideoURL = Self.namedMemoryVideo(madeURL, name: memoryVideoFileName(title: title, photos: selection))
            memoryVideoProgress = 1
                try Task.checkCancellation()
            guard Auth.auth().currentUser?.uid == accountID,
                  gallery.accountGeneration == accountGeneration else { throw CancellationError() }
            if (saveWhenReady || albumShareTargetName != nil), let videoURL = memoryVideoURL {
                savingMemoryVideo = true
                do {
                    try await PhonePhotoLibrary().saveMemoryVideo(videoURL)
                } catch {
                    savingMemoryVideo = false
                    albumShareTargetName = nil
                    selectionMessage = "영상을 사진 보관함에 저장하지 못했습니다. 사진 접근 권한과 저장 공간을 확인해 주세요."
                    memoryVideoError = selectionMessage
                    return
                }
                savingMemoryVideo = false
                try Task.checkCancellation()
                guard Auth.auth().currentUser?.uid == accountID,
                      gallery.accountGeneration == accountGeneration else { throw CancellationError() }
                if saveWhenReady {
                    // Save only: ask whether to open Photos. Save-and-share goes straight to the share sheet instead.
                    if shareWhenReady { selectionMessage = "영상을 사진 보관함에 저장했습니다." }
                    else { showingSavedVideoAlert = true }
                }
                // The photo library keeps its own copy; the temporary file is only still needed for sharing.
                if !shareWhenReady { discardMemoryVideoFile() }
            }
            if shareWhenReady {
                if let targetName = albumShareTargetName {
                    albumShareTargetName = nil
                    if #available(iOS 18.0, *) {
                        do {
                            try await PhoneContactSearch.prepareAccess()
                            let contacts = try await PhoneContactSearch.search(targetName)
                                .filter { $0.name.localizedStandardCompare(targetName) == .orderedSame }
                            if contacts.count == 1 { albumShareRecipient = contacts.first }
                            else { selectionMessage = "\(targetName)님을 연락처에서 한 명으로 확인하지 못했습니다. 공유 시트에서 수신자를 선택해 주세요." }
                        } catch {
                            selectionMessage = "연락처를 확인하지 못했습니다. 공유 시트에서 \(targetName)님을 선택해 주세요."
                        }
                    }
                } else {
                    albumShareRecipient = nil
                }
                try Task.checkCancellation()
                guard Auth.auth().currentUser?.uid == accountID,
                      gallery.accountGeneration == accountGeneration else { throw CancellationError() }
                if showingMemoryVideo {
                    pendingMemoryShare = true
                    showingMemoryVideo = false
                } else {
                    showingMemoryShare = true
                }
                }
            } catch is CancellationError {
                albumShareTargetName = nil
                discardMemoryVideoFile()
                memoryVideoProgress = 0
            } catch {
                albumShareTargetName = nil
                memoryVideoError = "추억 영상을 만들지 못했습니다. 다시 시도해 주세요."
                selectionMessage = memoryVideoError
            }
        }
    }

    /// Removes the exported MP4 (and its own folder, when it was renamed) once nothing uses it any more.
    private func discardMemoryVideoFile() {
        if let memoryVideoURL {
            let folder = memoryVideoURL.deletingLastPathComponent()
            let temporary = FileManager.default.temporaryDirectory
            let ownsFolder = folder.standardizedFileURL.path != temporary.standardizedFileURL.path
                && folder.lastPathComponent.hasPrefix("memory-")
            try? FileManager.default.removeItem(at: ownsFolder ? folder : memoryVideoURL)
        }
        memoryVideoURL = nil
    }

    /// "2026년 11월 11일 ~ 11월 12일 용인시 앨범": the album's trip dates when the title is an album, else the photos' dates.
    private func memoryVideoFileName(title: String, photos: [GalleryPhoto]) -> String {
        let album = albumStore.albums.first { $0.name == title }
        let dates = photos.map(\.date)
        let start = album?.date ?? dates.min() ?? Date()
        let end = album.map { $0.endDate ?? $0.date } ?? dates.max() ?? start
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "yyyy년 M월 d일"
        var range = formatter.string(from: start)
        if !calendar.isDate(start, inSameDayAs: end) {
            formatter.dateFormat = calendar.isDate(start, equalTo: end, toGranularity: .year) ? "M월 d일" : "yyyy년 M월 d일"
            range += " ~ " + formatter.string(from: end)
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.isEmpty ? "추억" : name.hasSuffix("앨범") ? name : name + " 앨범"
        return "\(range) \(label)"
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    /// Moves the export into its own folder under a readable name; share sheets and Photos show the file name.
    private static func namedMemoryVideo(_ url: URL, name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)", isDirectory: true)
        let destination = folder.appendingPathComponent(name).appendingPathExtension("mp4")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return url
        }
    }

    private func cancelMemoryVideo() {
        albumShareTargetName = nil
        memoryVideoTask?.cancel()
    }

    private func loadCaptureDates() async {
        didLoadCaptureDates = false
        var dates: [String: Date] = [:]
        for photo in photos {
            guard !Task.isCancelled else { return }
            let url: URL?
            if let imported = photo.imported { url = try? await gallery.store.file(id: imported.id) }
            else { url = nil }
            let data: Data?
            if let local = photo.local { data = try? await workspace.repository.photoData(id: local.id) }
            else { data = nil }
            let source = url.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
                ?? data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            guard let source,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
                  let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { continue }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            if let date = formatter.date(from: raw) { dates[photo.id] = date }
        }
        guard !Task.isCancelled else { return }
        captureDates = dates
        loadedPhotoIDs = photos.map(\.id)
        didLoadCaptureDates = true
        handleAlbumFindRequest()
        handleAlbumShareRequest()
    }

    private func saveSelected() {
        let selection = selectedPhotos
        actionBusy = true
        Task {
            defer { actionBusy = false }
            selectionMessage = await GallerySelectionActions.save(selection, workspace: workspace, gallery: gallery)
        }
    }

    private func deleteSelected() {
        let selection = selectedPhotos
        actionBusy = true
        Task {
            defer { actionBusy = false }
            let failed = await GallerySelectionActions.delete(selection, workspace: workspace, gallery: gallery)
            selectedIDs = failed
            selectionMessage = failed.isEmpty ? nil : "\(failed.count)장을 삭제하지 못했습니다. 다시 시도해 주세요."
            if failed.isEmpty { cancelSelection() }
        }
    }

    private func refresh() async {
        await workspace.reload()
        await gallery.reload()
    }
}
