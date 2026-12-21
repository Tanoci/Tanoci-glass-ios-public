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

@MainActor struct GalleryMapGroup: Identifiable {
    let id: String
    let coordinate: GalleryCoordinate
    let photos: [GalleryPhoto]
}

@MainActor struct GalleryPhotoMapView: View {
    let photos: [GalleryPhoto]
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var gallery: GlassesGalleryModel
    @ObservedObject var albumStore: GalleryAlbumStore
    @ObservedObject var locations: GalleryPhotoLocations
    let onBack: () -> Void
    @State private var position: MapCameraPosition = .automatic
    @State private var selectedGroup: GalleryMapGroup?

    private var groups: [GalleryMapGroup] {
        let located = photos.filter { $0.imported?.format.isVideo != true && locations.points[$0.id] != nil }
        let grouped = Dictionary(grouping: located) { photo in
            let point = locations.points[photo.id]!
            return "\(Int((point.latitude * 100).rounded())):\(Int((point.longitude * 100).rounded()))"
        }
        return grouped.compactMap { key, items in
            guard let first = items.first, let point = locations.points[first.id] else { return nil }
            return GalleryMapGroup(id: key, coordinate: point, photos: items)
        }
    }

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            ForEach(groups) { group in
                Annotation("\(group.photos.count)개 사진", coordinate: group.coordinate.mapPoint, anchor: .bottom) {
                    Button { selectedGroup = group } label: {
                        ZStack(alignment: .bottomLeading) {
                            if let photo = group.photos.last {
                                if let local = photo.local { LibraryThumbnail(photo: local, repository: workspace.repository) }
                                else if let imported = photo.imported { CaptureThumbnail(capture: imported, store: gallery.store) }
                            }
                            if group.photos.count > 1 {
                                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                                    .frame(height: 42)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                                Text("\(group.photos.count)")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.5), radius: 2)
                                    .padding(6)
                            }
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white, lineWidth: 3))
                        .shadow(radius: 4)
                    }
                    .accessibilityLabel("이 위치의 사진 \(group.photos.count)개 보기")
                }
            }
        }
        .mapControls { MapUserLocationButton(); MapCompass() }
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel("앨범으로 돌아가기")
            .padding(16)
        }
        .task {
            if let point = await GalleryLocationFix.shared.read(requestPermission: true) {
                position = .region(MKCoordinateRegion(center: point.mapPoint,
                                                      span: MKCoordinateSpan(latitudeDelta: 0.15, longitudeDelta: 0.15)))
            }
        }
        .task(id: photos.map(\.id)) {
            let userID = Auth.auth().currentUser?.uid
            // Each save rewrites the account's whole location file, so save in batches instead of per photo.
            var recovered: [String: GalleryCoordinate] = [:]
            defer { if !recovered.isEmpty { locations.record(recovered, userID: userID) } }
            for photo in photos where photo.imported?.format.isVideo != true && locations.points[photo.id] == nil {
                guard !Task.isCancelled else { return }
                let point: GalleryCoordinate?
                if let local = photo.local, let data = try? await workspace.repository.photoData(id: local.id) {
                    point = GalleryCoordinate.embedded(in: data)
                } else if let imported = photo.imported, let file = try? await gallery.store.file(id: imported.id) {
                    point = GalleryCoordinate.embedded(at: file)
                } else { point = nil }
                if let point {
                    recovered[photo.id] = point
                    if recovered.count >= 25 {
                        locations.record(recovered, userID: userID)
                        recovered = [:]
                    }
                }
            }
        }
        .sheet(item: $selectedGroup) { group in
            // Read the group again from the current photos so deleted photos leave the sheet.
            GalleryMapGroupSheet(group: groups.first { $0.id == group.id }
                                    ?? GalleryMapGroup(id: group.id, coordinate: group.coordinate, photos: []),
                                 workspace: workspace, gallery: gallery, albumStore: albumStore)
        }
        .onChange(of: groups.map(\.id)) { _, ids in
            if let selectedGroup, !ids.contains(selectedGroup.id) { self.selectedGroup = nil }
        }
    }
}

@MainActor struct GalleryMapGroupSheet: View {
    let group: GalleryMapGroup
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var gallery: GlassesGalleryModel
    @ObservedObject var albumStore: GalleryAlbumStore
    @State private var selectedPhoto: GalleryPhoto?
    @State private var placeName: String?
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var actionBusy = false
    @State private var message: String?
    @State private var showingSelected = false
    @State private var confirmingDelete = false
    // Long-press-then-drag selection, shared with the library grid.
    @State private var dragSelecting = false
    @State private var suppressTapUntil = Date.distantPast

    private var selectedPhotos: [GalleryPhoto] { group.photos.filter { selectedIDs.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                // Like the Photos app's place view: where the photos were taken, then how many.
                VStack(alignment: .leading, spacing: 6) {
                    Text(placeName ?? "이 위치")
                        .font(.largeTitle.bold())
                        .lineLimit(2)
                    Label("\(group.photos.count)개의 항목", systemImage: "square.stack")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                photoGrid
            }
            .scrollDisabled(dragSelecting)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        Button("전체 선택") { selectedIDs.formUnion(group.photos.map(\.id)) }
                        Button { cancelSelection() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("선택 취소")
                    } else {
                        Button("선택") { selecting = true }
                            .disabled(group.photos.isEmpty)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    GallerySelectionBar(count: selectedIDs.count, disabled: actionBusy || gallery.busy, inTabBar: true,
                                        onSave: saveSelected, onShowSelected: { showingSelected = true },
                                        onDelete: { confirmingDelete = true })
                }
            }
        }
        // Dragging a selection downward must not pull the sheet closed.
        .interactiveDismissDisabled(dragSelecting)
        .task(id: group.id) { await loadPlaceName() }
        .onChange(of: group.photos.map(\.id)) { _, ids in
            selectedIDs.formIntersection(ids)
        }
        .fullScreenCover(item: $selectedPhoto) { photo in
            GalleryPhotoViewer(photos: group.photos, selectedID: photo.id, workspace: workspace,
                               gallery: gallery, albumStore: albumStore)
        }
        .sheet(isPresented: $showingSelected) {
            GallerySelectedSheet(photos: selectedPhotos, workspace: workspace, gallery: gallery,
                                 onClearAll: cancelSelection) {
                message = "선택한 항목을 공유할 수 없습니다. 다시 시도해 주세요."
            }
        }
        .systemAlert("선택한 사진 \(selectedIDs.count)장을 삭제할까요?", isPresented: $confirmingDelete) {
            Button("삭제", role: .destructive) { deleteSelected() }
            Button("취소", role: .cancel) { }
        } message: { Text("앱에 보관된 사진만 삭제합니다. iPhone 사진 앱에 저장된 사진은 유지됩니다.") }
    }

    private var photoGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
            ForEach(group.photos) { photo in tile(photo) }
        }
        .galleryDragSelect(ids: group.photos.map(\.id), selectedIDs: $selectedIDs, selecting: $selecting,
                           active: $dragSelecting, suppressTapUntil: $suppressTapUntil)
    }

    private func tile(_ photo: GalleryPhoto) -> some View {
        Button {
            guard Date() >= suppressTapUntil else { return }
            if selecting {
                if !selectedIDs.insert(photo.id).inserted { selectedIDs.remove(photo.id) }
            } else {
                selectedPhoto = photo
            }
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
        .galleryDragSelectTile(photo.id)
        .accessibilityAddTraits(selecting && selectedIDs.contains(photo.id) ? [.isSelected] : [])
    }

    private func cancelSelection() {
        selecting = false
        selectedIDs.removeAll()
        message = nil
    }

    private func saveSelected() {
        let selection = selectedPhotos
        actionBusy = true
        Task {
            defer { actionBusy = false }
            message = await GallerySelectionActions.save(selection, workspace: workspace, gallery: gallery)
        }
    }

    private func deleteSelected() {
        let selection = selectedPhotos
        actionBusy = true
        Task {
            defer { actionBusy = false }
            let failed = await GallerySelectionActions.delete(selection, workspace: workspace, gallery: gallery)
            selectedIDs = failed
            message = failed.isEmpty ? nil : "\(failed.count)장을 삭제하지 못했습니다. 다시 시도해 주세요."
            if failed.isEmpty { cancelSelection() }
        }
    }

    /// "남양주시 다산동": the city or district, then the neighborhood, from the group's coordinate.
    private func loadPlaceName() async {
        let location = CLLocation(latitude: group.coordinate.latitude, longitude: group.coordinate.longitude)
        guard let placemark = try? await CLGeocoder()
            .reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "ko_KR")).first,
              !Task.isCancelled else { return }
        let city = placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea
        let parts = [city, placemark.subLocality ?? placemark.thoroughfare].compactMap { $0 }.filter { !$0.isEmpty }
        let name = parts.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " ")
        if !name.isEmpty { placeName = name }
    }
}
