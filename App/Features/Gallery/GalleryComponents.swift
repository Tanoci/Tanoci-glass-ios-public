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

@MainActor struct CaptureThumbnail: View {
    let capture: ImportedCapture
    let store: ImportedCaptureStore
    @State private var image: UIImage?
    init(capture: ImportedCapture, store: ImportedCaptureStore) {
        self.capture = capture
        self.store = store
        _image = State(initialValue: GalleryThumbnailCache.image(for: "glasses-\(capture.id)"))
    }
    private var durationLabel: String {
        let seconds = max(0, (capture.durationMillis ?? 0) / 1_000)
        let minutes = seconds / 60
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds % 60)
        }
        return String(format: "%d:%02d", minutes, seconds % 60)
    }
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Photos share the phone-library placeholder; only videos and voice memos keep their own.
                if capture.format.isPhoto { Color.clear } else { TanosiTheme.surfaceVariant }
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        .contentShape(Rectangle()) // clipped() trims drawing only, not touches
                } else if capture.format.isPhoto {
                    GalleryShimmerPlaceholder()
                } else {
                    MaterialIcon(icon: capture.format.isVideo ? .video : .voiceMemo)
                        .frame(width: 34, height: 34).foregroundStyle(TanosiTheme.muted)
                }
                if capture.format.isVideo {
                    RadialGradient(
                        stops: [
                            .init(color: .black.opacity(0.72), location: 0),
                            .init(color: .black.opacity(0.35), location: 0.4),
                            .init(color: .clear, location: 1)
                        ],
                        center: .bottomTrailing,
                        startRadius: 0,
                        endRadius: geometry.size.width * 0.9
                    )
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .overlay(alignment: .bottomTrailing) {
                        Text(durationLabel)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                            .padding(.trailing, 6)
                            .padding(.bottom, 4)
                    }
                    .accessibilityLabel("영상 길이 \(durationLabel)")
                }
            }
        }.task(id: capture.id) {
            if let cached = GalleryThumbnailCache.image(for: "glasses-\(capture.id)") { image = cached; return }
            // Never leave another capture's picture on this tile while loading or after a failure.
            image = nil
            do {
                let file = try await store.file(id: capture.id)
                let data = try await CapturePreview.shared.image(capture, file: file, pixels: 256)
                guard !Task.isCancelled else { return }
                image = data.flatMap(UIImage.init(data:))
                // Only the small-image cache: the memory cache holds full-size images for covers and slideshows.
                if let image { GalleryThumbnailCache.store(image, for: "glasses-\(capture.id)") }
            } catch { if !Task.isCancelled { image = nil } }
        }
    }
}

@MainActor struct LibraryThumbnail: View {
    let photo: LibraryPhoto
    let repository: any LibraryRepository
    @State private var image: UIImage?
    init(photo: LibraryPhoto, repository: any LibraryRepository) {
        self.photo = photo
        self.repository = repository
        _image = State(initialValue: GalleryThumbnailCache.image(for: "phone-\(photo.id)"))
    }
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        .contentShape(Rectangle()) // clipped() trims drawing only, not touches
                } else { GalleryShimmerPlaceholder() }
            }
        }.task(id: photo.id) {
            if let cached = GalleryThumbnailCache.image(for: "phone-\(photo.id)") { image = cached; return }
            image = nil
            if let data = try? await repository.photoData(id: photo.id), !Task.isCancelled,
               let full = UIImage(data: data) {
                GalleryMemoryImageCache.store(full, for: "phone-\(photo.id)")
                // Keep a small decoded copy so tiles repaint instantly when the list is rebuilt.
                let longest = max(full.size.width, full.size.height)
                let scale = min(1, 800 / max(1, longest))
                let small = scale < 1
                    ? await full.byPreparingThumbnail(ofSize: CGSize(width: full.size.width * scale, height: full.size.height * scale))
                    : full
                guard !Task.isCancelled else { return }
                let shown = small ?? full
                GalleryThumbnailCache.store(shown, for: "phone-\(photo.id)")
                image = shown
            }
        }
    }
}

/// Small decoded images, bounded by memory cost, so rebuilt tiles never flash a placeholder.
/// The 48MB limit is enforced here: `NSCache.totalCostLimit` is only an eviction hint.
@MainActor enum GalleryThumbnailCache {
    private static let limit = 48 * 1_024 * 1_024
    private static var entries: [String: (image: UIImage, cost: Int)] = [:]
    private static var order: [String] = []   // least recently used first
    private static var totalCost = 0
    private static let memoryWarning = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { removeAll() } }

    static func image(for key: String) -> UIImage? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry.image
    }

    static func store(_ image: UIImage, for key: String) {
        _ = memoryWarning
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        remove(key)
        guard cost <= limit else { return }
        while totalCost + cost > limit, let oldest = order.first { remove(oldest) }
        entries[key] = (image, cost)
        order.append(key)
        totalCost += cost
    }

    static func removeAll() {
        entries.removeAll()
        order.removeAll()
        totalCost = 0
    }

    private static func touch(_ key: String) {
        guard let index = order.firstIndex(of: key) else { return }
        order.remove(at: index)
        order.append(key)
    }

    private static func remove(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        totalCost -= entry.cost
        order.removeAll { $0 == key }
    }
}

@MainActor enum GalleryMemoryImageCache {
    static var images: [String: UIImage] = [:]
    static var order: [String] = []
    private static var accountID: String?

    static func switchAccount(_ userID: String?) {
        guard accountID != userID else { return }
        accountID = userID
        clear()
    }

    static func clear() {
        images.removeAll()
        order.removeAll()
        GalleryThumbnailCache.removeAll()
    }

    static func store(_ image: UIImage, for id: String) {
        order.removeAll { $0 == id }
        images[id] = image
        order.append(id)
        if order.count > 5 { images.removeValue(forKey: order.removeFirst()) }
    }
}

@MainActor struct GalleryAlbumCover: View {
    let photos: [GalleryPhoto]
    let repository: any LibraryRepository
    let store: ImportedCaptureStore
    let animated: Bool
    let paused: Bool
var onPhotoTap: ((GalleryPhoto) -> Void)? = nil
    @State private var image: UIImage?
@State private var displayedPhoto: GalleryPhoto?
    @State private var incomingImage: UIImage?
    @State private var incomingOpacity = 0.0
    @State private var animationPaused = false

    init(photos: [GalleryPhoto], repository: any LibraryRepository, store: ImportedCaptureStore,
         animated: Bool, paused: Bool, onPhotoTap: ((GalleryPhoto) -> Void)? = nil) {
        self.photos = photos
        self.repository = repository
        self.store = store
        self.animated = animated
        self.paused = paused
        self.onPhotoTap = onPhotoTap
        _image = State(initialValue: photos.first.flatMap {
            GalleryMemoryImageCache.images[$0.id] ?? GalleryThumbnailCache.image(for: $0.id)
        })
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .contentShape(Rectangle())
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
                if let incomingImage {
                    Image(uiImage: incomingImage).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .contentShape(Rectangle())
                        .opacity(incomingOpacity)
                }
            }
        }
.onTapGesture {
    if let onPhotoTap, let displayedPhoto { onPhotoTap(displayedPhoto) }
}
        .onChange(of: paused, initial: true) { _, isPaused in
            animationPaused = isPaused
            if isPaused { incomingImage = nil; incomingOpacity = 0 }
        }
        .task(id: photos.map(\.id)) {
            incomingImage = nil
            guard let first = photos.first else { image = nil; displayedPhoto = nil; return }
            // Keep any cached picture on screen while the full one loads, so a rebuilt cover never flashes empty.
            image = GalleryMemoryImageCache.images[first.id] ?? GalleryThumbnailCache.image(for: first.id)
            let loaded = await load(first)
            // A replaced task (e.g. the album just emptied) must not write its old photo back.
            guard !Task.isCancelled else { return }
            if let loaded { image = loaded }
            displayedPhoto = first
            guard animated, photos.count > 1 else { return }
            var index = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                guard !animationPaused else { continue }
                // Skip photos that cannot be read so one bad file never stalls the cover.
                var nextIndex = index
                var loaded: UIImage?
                for _ in 1..<photos.count {
                    nextIndex = (nextIndex + 1) % photos.count
                    loaded = await load(photos[nextIndex])
                    if loaded != nil || Task.isCancelled { break }
                }
                guard let next = loaded, !Task.isCancelled else { continue }
                guard !animationPaused else { continue }
                incomingImage = next
                incomingOpacity = 0
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, !animationPaused else { continue }
                withAnimation(.easeInOut(duration: 1)) { incomingOpacity = 1 }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, !animationPaused else { continue }
                image = next
                displayedPhoto = photos[nextIndex]
                incomingImage = nil
                incomingOpacity = 0
                index = nextIndex
            }
        }
    }

    private func load(_ photo: GalleryPhoto) async -> UIImage? {
        if let cached = GalleryMemoryImageCache.images[photo.id] { return cached }
        if let local = photo.local, let data = try? await repository.photoData(id: local.id) {
            if let image = UIImage(data: data), !Task.isCancelled {
                GalleryMemoryImageCache.store(image, for: photo.id)
                return image
            }
        }
        if let imported = photo.imported,
           let file = try? await store.file(id: imported.id),
           let data = try? await CapturePreview.shared.image(imported, file: file, pixels: 2_048) {
            if let image = UIImage(data: data), !Task.isCancelled {
                GalleryMemoryImageCache.store(image, for: photo.id)
                return image
            }
        }
        return nil
    }
}

@MainActor struct GalleryPhoto: Identifiable {
    let id: String
    let date: Date
    let local: LibraryPhoto?
    let imported: ImportedCapture?
}

struct GalleryTileFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct GalleryRefreshModifier: ViewModifier {
    let enabled: Bool
    let action: () async -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.refreshable { await action() } }
        else { content }
    }
}

struct GalleryAlbumFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Plain reference so frame updates while scrolling never invalidate the gallery view.
final class GalleryAlbumFrameStore {
    var frames: [String: CGRect] = [:]
}

/// Pull-down shrink for an open album, and its landing on the album's tile when closed.
struct GalleryAlbumDismissEffect: ViewModifier {
    let pull: CGFloat
    let target: CGRect?
    let progress: CGFloat

    func body(content: Content) -> some View {
        let size = UIScreen.main.bounds.size
        let startScale = 1 - min(pull / 1_500, 0.24)
        let startX = size.width * (1 - startScale) / 2
        let startY = pull * 0.7
        let startRadius = min(pull * 0.5, 44)
        let startHeight = size.height * startScale
        let scale = startScale + ((target.map { $0.width / size.width } ?? startScale) - startScale) * progress
        let x = startX + ((target?.minX ?? startX) - startX) * progress
        let y = startY + ((target?.minY ?? startY) - startY) * progress
        let height = startHeight + ((target?.height ?? startHeight) - startHeight) * progress
        let radius = startRadius + ((target == nil ? startRadius : 20) - startRadius) * progress
        content
            .mask(alignment: .top) {
                RoundedRectangle(cornerRadius: radius / scale, style: .continuous)
                    .frame(width: size.width, height: height / scale)
            }
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: x, y: y)
    }
}

/// Save, share and delete for selected gallery items, shared by the library grid and the map's place sheet.
@MainActor enum GallerySelectionActions {
    /// Saves to the Photos app and returns the message to show.
    static func save(_ selection: [GalleryPhoto], workspace: FeatureWorkspace, gallery: GlassesGalleryModel) async -> String {
        var failed = 0
        for photo in selection {
            guard let local = photo.local, local.exportState != .saved else { continue }
            do { _ = try await workspace.exportPhotoToPhotos(id: local.id) }
            catch { failed += 1 }
        }
        let imported: Set<UUID> = Set(selection.compactMap { item -> UUID? in
            guard let capture = item.imported, capture.format.isPhoto else { return nil }
            return capture.id
        })
        let hasVideo = selection.contains { $0.imported?.format.isVideo == true }
        if !imported.isEmpty { gallery.saveSelectedPhotos(imported) }
        await workspace.reload()
        return failed > 0 ? "\(failed)장 저장에 실패했습니다. 다시 시도해 주세요."
            : hasVideo && imported.isEmpty ? "영상은 계정별 앱 갤러리에만 보관합니다."
            : "사진 앱 저장을 요청했습니다. 영상은 앱 갤러리에 보관합니다."
    }

    static func shareItems(_ selection: [GalleryPhoto], workspace: FeatureWorkspace,
                           gallery: GlassesGalleryModel) async throws -> [Any] {
        var items: [Any] = []
        for photo in selection {
            if let local = photo.local {
                let data = try await workspace.repository.photoData(id: local.id)
                guard let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
                items.append(image)
            } else if let imported = photo.imported {
                items.append(try await gallery.store.file(id: imported.id))
            }
        }
        return items
    }

    /// Deletes the items and returns the IDs that could not be deleted.
    static func delete(_ selection: [GalleryPhoto], workspace: FeatureWorkspace,
                       gallery: GlassesGalleryModel) async -> Set<String> {
        var failed: Set<String> = []
        for photo in selection {
            do {
                if let local = photo.local { try await workspace.repository.deletePhoto(id: local.id) }
                else if let imported = photo.imported { try await gallery.store.delete(id: imported.id) }
                GalleryPhotoLocations.shared.remove(photo.id, userID: Auth.auth().currentUser?.uid)
            } catch { failed.insert(photo.id) }
        }
        await workspace.reload()
        await gallery.reload()
        return failed
    }
}

/// "사진 앱에 저장 / 선택 항목 (N개) / 삭제". In a tab bar slot it replaces the tabs, like the Photos app.
struct GallerySelectionBar: View {
    let count: Int
    let disabled: Bool
    var onDark = false
    var inTabBar = false
    let onSave: () -> Void
    let onShowSelected: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            button("사진 앱에 저장", symbol: "square.and.arrow.down", action: onSave)
            Button(action: onShowSelected) {
                Text("선택 항목 (\(count)개)")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("선택된 항목 표시, \(count)개")
            .disabled(count == 0 || disabled)
            button("삭제", symbol: "trash", action: onDelete)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, inTabBar ? 4 : 0)
        .padding(.bottom, inTabBar ? 0 : 20)
        .foregroundStyle(onDark ? .white : TanosiTheme.text)
        .shadow(color: onDark ? .black.opacity(0.85) : .clear, radius: 4, y: 2)
        .background(inTabBar ? Color.white : Color.clear)
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 23, weight: .semibold))
                .frame(width: 52, height: 52)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .disabled(count == 0 || disabled)
    }
}

/// The selected items with a share button, opened from "선택 항목 (N개)".
@MainActor struct GallerySelectedSheet: View {
    let photos: [GalleryPhoto]
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var gallery: GlassesGalleryModel
    let onClearAll: () -> Void
    let onShareFailed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false
    @State private var shareItems: [Any] = []
    @State private var showingShare = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(photos) { photo in
                        ZStack(alignment: .bottomTrailing) {
                            Group {
                                if let local = photo.local { LibraryThumbnail(photo: local, repository: workspace.repository) }
                                else if let imported = photo.imported { CaptureThumbnail(capture: imported, store: gallery.store) }
                            }
                            .aspectRatio(1, contentMode: .fit)
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.blue)
                                .frame(width: 24, height: 24)
                                .background(.white, in: Circle())
                                .padding(8)
                        }
                    }
                }
            }
            .navigationTitle("\(photos.count)개 항목 선택됨")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { share() } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("선택한 항목 공유")
                        .disabled(sharing || photos.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("완료") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button("전체 선택 해제") {
                    onClearAll()
                    dismiss()
                }
                .padding(20)
            }
        }
        .sheet(isPresented: $showingShare) { GalleryShareSheet(items: shareItems) }
    }

    private func share() {
        let selection = photos
        sharing = true
        Task {
            defer { sharing = false }
            do {
                let items = try await GallerySelectionActions.shareItems(selection, workspace: workspace, gallery: gallery)
                guard !items.isEmpty else { return }
                shareItems = items
                showingShare = true
            } catch { onShareFailed() }
        }
    }
}

struct GalleryDragSelectFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Plain reference so tile-frame updates during scrolling never invalidate the grid.
final class GalleryDragSelectTrack {
    var frames: [String: CGRect] = [:]
}

/// Long-press to select, then keep holding and drag to select a range, like the Photos app.
/// Shared by the library grid and the map's place sheet so both behave (and vibrate) the same.
/// The press is a UIKit long-press recognizer on the enclosing scroll view, which coexists with scrolling;
/// SwiftUI gestures on scroll content kept photos from scrolling inside a sheet.
struct GalleryDragSelect: ViewModifier {
    static let space = "gallery-drag-select"
    let ids: [String]
    @Binding var selectedIDs: Set<String>
    @Binding var selecting: Bool
    /// True while a drag selection runs; the grid's scroll view locks on it.
    @Binding var active: Bool
    /// Taps on tiles are ignored until this date, so the release is not also taken as a tap.
    @Binding var suppressTapUntil: Date
    var enabled = true
    @State private var track = GalleryDragSelectTrack()
    @State private var anchor: Int?
    @State private var base: Set<String> = []
    @State private var selects = true

    func body(content: Content) -> some View {
        content
            .background {
                GalleryLongPressDragBridge(enabled: enabled, onBegan: begin(at:), onChanged: extend(to:), onEnded: end)
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(GalleryDragSelectFramesKey.self) { frames in track.frames.merge(frames) { $1 } }
            .onChange(of: ids) { _, ids in
                // The anchor is an index into the old list; a range built on the new one could run past its end.
                end()
                let current = Set(ids)
                track.frames = track.frames.filter { current.contains($0.key) }
            }
    }

    private func index(at point: CGPoint) -> Int? {
        guard let id = track.frames.first(where: { $0.value.contains(point) })?.key else { return nil }
        return ids.firstIndex(of: id)
    }

    /// Starts on the pressed photo; it selects, or deselects when that photo was already selected.
    private func begin(at point: CGPoint) {
        guard enabled, anchor == nil, let index = index(at: point) else { return }
        suppressTapUntil = .distantFuture
        selecting = true
        base = selectedIDs
        selects = !selectedIDs.contains(ids[index])
        anchor = index
        active = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        apply(through: index)
    }

    private func extend(to point: CGPoint) {
        guard anchor != nil, let current = index(at: point) else { return }
        apply(through: current)
    }

    /// Applies the choice to every photo between the pressed one and `current`.
    private func apply(through current: Int) {
        guard let anchor, ids.indices.contains(anchor), ids.indices.contains(current) else { return }
        let range = Set(ids[min(anchor, current)...max(anchor, current)])
        let next = selects ? base.union(range) : base.subtracting(range)
        if next != selectedIDs {
            selectedIDs = next
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    /// Also called when the grid goes away mid-drag, so it checks the parent's `active`, not this view's own state.
    private func end() {
        anchor = nil
        guard active else { return }
        active = false
        suppressTapUntil = Date().addingTimeInterval(0.3)
    }
}

/// An invisible view behind the grid that installs a long-press recognizer on the enclosing `UIScrollView`.
/// Locations are reported in this view's space, which is the grid's `GalleryDragSelect.space`.
private struct GalleryLongPressDragBridge: UIViewRepresentable {
    let enabled: Bool
    let onBegan: (CGPoint) -> Void
    let onChanged: (CGPoint) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        context.coordinator.marker = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.recognizer.isEnabled = enabled
        // The view joins the scroll view's hierarchy only after this pass.
        DispatchQueue.main.async { context.coordinator.attach() }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: GalleryLongPressDragBridge?
        weak var marker: UIView?
        weak var scrollView: UIScrollView?
        private var dragging = false
        lazy var recognizer: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.minimumPressDuration = 0.35
            recognizer.allowableMovement = 10
            recognizer.delegate = self
            return recognizer
        }()

        func attach() {
            guard let marker else { return }
            var view = marker.superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            guard let scroll = view as? UIScrollView, scroll !== scrollView else { return }
            detach()
            scroll.addGestureRecognizer(recognizer)
            scrollView = scroll
        }

        func detach() {
            // Removed mid-drag (e.g. the sheet closed): the recognizer never ends, so restore everything here.
            if dragging {
                dragging = false
                scrollView?.isScrollEnabled = true
                parent?.onEnded()
            }
            recognizer.view?.removeGestureRecognizer(recognizer)
            scrollView?.panGestureRecognizer.isEnabled = true
            scrollView = nil
        }

        @objc private func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard let marker else { return }
            let point = recognizer.location(in: marker)
            switch recognizer.state {
            case .began:
                // Stop the scroll so the drag selects instead of moving the list.
                scrollView?.panGestureRecognizer.isEnabled = false
                scrollView?.panGestureRecognizer.isEnabled = true
                scrollView?.isScrollEnabled = false
                dragging = true
                parent?.onBegan(point)
            case .changed:
                parent?.onChanged(point)
            default:
                dragging = false
                scrollView?.isScrollEnabled = true
                parent?.onEnded()
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Reports a tile's frame so a drag selection knows which photo is under the finger.
private struct GalleryDragSelectTile: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { geometry in
                Color.clear.preference(key: GalleryDragSelectFramesKey.self,
                                       value: [id: geometry.frame(in: .named(GalleryDragSelect.space))])
            }
        }
    }
}

extension View {
    func galleryDragSelect(ids: [String], selectedIDs: Binding<Set<String>>, selecting: Binding<Bool>,
                           active: Binding<Bool>, suppressTapUntil: Binding<Date>, enabled: Bool = true) -> some View {
        modifier(GalleryDragSelect(ids: ids, selectedIDs: selectedIDs, selecting: selecting, active: active,
                                   suppressTapUntil: suppressTapUntil, enabled: enabled))
    }

    /// Marks a tile as selectable by long-press and drag.
    func galleryDragSelectTile(_ id: String) -> some View {
        modifier(GalleryDragSelectTile(id: id))
    }
}


/// Light-gray skeleton with a soft highlight sweeping across, like Instagram's loading tiles.
struct GalleryShimmerPlaceholder: View {
    @State private var sweep = false
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                Color(white: 0.92)
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.7), .white.opacity(0)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: width * 0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(x: sweep ? width : -width * 0.8)
                MaterialIcon(icon: .gallery).frame(width: 24, height: 24).foregroundStyle(TanosiTheme.muted)
            }
            .frame(width: width, height: geometry.size.height)
            .clipped()
        }
        .onAppear {
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
        }
        .accessibilityHidden(true)
    }
}
