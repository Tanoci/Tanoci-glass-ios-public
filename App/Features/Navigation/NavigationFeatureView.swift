import SwiftUI
import UIKit
import WebKit
import CoreLocation
import AVFoundation
import TanosiCore

/// Screen structure translated from WalkOn navigation_page.dart.
@MainActor struct NavigationFeatureView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var voice: LiveVoiceConversation
    @ObservedObject var model: AppModel
    @State private var searchRole: WalkOnSearchRole?
    @State private var pendingSearchRole: WalkOnSearchRole = .place
    @State private var chosenOrigin: PlaceCandidate?
    @State private var chosenDestination: PlaceCandidate?
    @State private var geocodedOrigin: (point: NavigationPoint, address: String)?
    @State private var searchFocus: PlaceCandidate?
@State private var selectedMapPlace: PlaceCandidate?
@State private var pendingMapChoice: (place: PlaceCandidate, role: WalkOnSearchRole)?
@State private var pendingSearchChoice: (place: PlaceCandidate?, role: WalkOnSearchRole)?
    @State private var showSearchConsent = false
    @State private var showRouteConsent = false
@State private var didRequestRouteConsent = false
 @State private var showAIQuestion = false
 @State private var mapAISheetDetent: PresentationDetent = .medium
 @State private var mapAIHasOpened = false
 @State private var mapAISessionID: UUID?
 @State private var mapAIVoiceSessionID: UUID?
 @State private var mapAITextInput = true
 @State private var mapAIQuestion = ""
    @State private var mapAIRouteConfirmationPlace: PlaceCandidate?
    @State private var showEndWalkingConfirmation = false
@State private var showGlassesConnection = false
    @State private var panelFraction: CGFloat = 0.61
    @State private var panelDragTranslation: CGFloat = 0
    @State private var recenterRequest = 0
    @State private var followsMapLocation = true
    @State private var mapLocation: NavigationPoint?
    @State private var mapNearbyPlaces: (point: NavigationPoint, places: [PlaceCandidate])?
    @State private var location = NavigationLocation(maximumAccuracyMeters: 10_000)
    @StateObject private var ambientLocation = WalkOnAmbientLocation()
    private let walkOnSurface = TanosiTheme.surface
    private let walkOnFieldText = TanosiTheme.muted
    private let walkOnSelectionText = TanosiTheme.text

    private var route: NavigationRoute? { navigating ? workspace.walking?.route : workspace.previewRoutes.first }
    private var navigating: Bool {
        workspace.walking?.phase == .running || workspace.walking?.phase == .arriving
    }

    var body: some View {
        NavigationStack {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Group {
                    if let key = Bundle.main.object(forInfoDictionaryKey: "WalkOnKakaoJavaScriptKey") as? String,
                       !key.isEmpty, !key.hasPrefix("$(") {
                        WalkOnKakaoBaseMap(
                            key: key,
                            route: workspace.navigationRouteConsented ? route : nil,
                            origin: workspace.navigationRouteConsented ? chosenOrigin.flatMap { try? NavigationPoint(latitude: $0.latitude, longitude: $0.longitude) } ?? workspace.routeOrigin : nil,
                            destination: workspace.navigationRouteConsented ? chosenDestination ?? workspace.routeDestination : nil,
                            selected: selectedMapPlace ?? workspace.mapAIPlace,
                            searchFocus: navigating ? nil : (searchFocus ?? workspace.mapAIPlace),
                            current: workspace.navigationRouteConsented
                                ? (navigating
                                    ? workspace.walking?.displayPoint
                                    : ambientLocation.point ?? workspace.routeOrigin ?? mapLocation)
                                : nil,
                            headingDegrees: workspace.navigationRouteConsented ? ambientLocation.headingDegrees : nil,
                            recenterRequest: recenterRequest,
                            isNavigating: navigating,
                            completedMeters: navigating ? workspace.walking?.guidance.progressMeters ?? 0 : 0,
                            nearbyEnabled: navigating || showAIQuestion,
                            following: followsMapLocation && searchFocus == nil && selectedMapPlace == nil
                                && (navigating || workspace.mapAIPlace == nil)
                                && (navigating || route == nil),
                            reverseGeocodeAllowed: workspace.navigationRouteConsented,
                            onMapDrag: { followsMapLocation = false },
                            onMapAddress: { point, address in
                                guard workspace.navigationRouteConsented, let selectedMapPlace,
                                      abs(selectedMapPlace.latitude - point.latitude) < 0.000001,
                                      abs(selectedMapPlace.longitude - point.longitude) < 0.000001 else { return }
                                self.selectedMapPlace = PlaceCandidate(
                                    id: selectedMapPlace.id, name: address, address: address,
                                    latitude: point.latitude, longitude: point.longitude
                                )
                            },
                            onOriginAddress: { point, address in
                                self.geocodedOrigin = (point, address)
                            },
onNearbyPlaces: { point, places, shoppingPlaces, address in
                if !places.isEmpty { mapNearbyPlaces = (point, places) }
workspace.receiveMapAINearbyPlaces(places, shoppingPlaces: shoppingPlaces, at: point, address: address)
                                workspace.walking?.receiveMapNearbyPlaces(places, searchedAt: point)
                            },
                            onMapTap: { point in
                                guard !navigating else { return }
                                selectMapCoordinate(point)
                                NotificationCenter.default.post(name: .featureGuideAction,
                                    object: FeatureGuideTap(route: .navigation, step: "map"))
                            }
                        )
                    } else {
                        ContentUnavailableView("카카오 지도 키가 필요해요", systemImage: "map")
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    if !navigating { HStack(spacing: 8) {
                        Button { workspace.back() } label: {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(TanosiTheme.text)
                                .frame(width: 46, height: 46)
                                .background(walkOnSurface, in: Circle())
                                .frame(height: 56)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("뒤로")
                        .accessibilityIdentifier("walkon-map-back")
                            Button { openSearch(.place) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "magnifyingglass")
                                    Text("어디로 걸어갈까요?").foregroundStyle(walkOnFieldText)
                                    Spacer(minLength: 0)
                                }
                                .font(.system(size: 17))
                                .padding(.horizontal, 18)
                                .frame(height: 56)
                                .foregroundStyle(TanosiTheme.text)
                                .background(walkOnSurface, in: RoundedRectangle(cornerRadius: 18))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("walkon-map-search")
.modifier(FeatureGuideTarget(route: .navigation, shape: .rounded(18)))
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, max(geometry.safeAreaInsets.top, 48) + 12) }
                    if navigating, let walking = workspace.walking {
                        navigationHeader(walking)
                            .padding(.top, max(geometry.safeAreaInsets.top, 48) + 12)
                    }
                    Spacer(minLength: 0)
                    HStack(alignment: .bottom) {
                        Spacer()
                        if !showAIQuestion {
                            Button {
                                mapAIHasOpened = true
                                mapAISheetDetent = .medium
                                showAIQuestion = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image("walkon_ai_sparkle").resizable().scaledToFit().frame(width: 26, height: 26)
                                    Text("AI 질문").font(.system(size: 15, weight: .bold))
                                }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16)
                                    .frame(height: 44)
                                    .background(.black, in: Capsule())
                            }
                            .accessibilityIdentifier("map-ai-question-button")
                            .offset(x: 22)
                        }
                        Spacer()
                        VStack(spacing: 8) {
Button { showGlassesConnection = true } label: {
                                ZStack(alignment: .top) {
                                    Circle()
                                        .fill(LinearGradient(
                                            colors: model.live.phase == .connected
                                                ? [TanosiTheme.surface, TanosiTheme.surfaceVariant]
                                                : [.white, Color(red: 0.90, green: 0.91, blue: 0.92)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing
                                        ))
                                        .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1.5))
                                        .frame(width: 54, height: 54)
                                        .overlay {
                                            Image("walkon_glasses_front")
                                                .resizable().scaledToFit().padding(7)
                                        }
                                        .padding(.top, 8)
                                    Circle()
                            .fill(model.live.display == .connected ? TanosiTheme.highlight : Color(red: 0.61, green: 0.64, blue: 0.69))
                                        .frame(width: 15, height: 15)
                                        .overlay(Circle().stroke(.white, lineWidth: 3))
                                }
                                .frame(width: 54, height: 66)
                            }
                            .accessibilityLabel(model.live.display == .connected ? "AI 글래스 연결됨"
                                : model.live.display == .checking ? "AI 글래스 연결 확인 중" : "AI 글래스 연결 안 됨")
                            Button { recenterMap() } label: {
                                WalkOnLocationTargetIcon()
                                    .frame(width: 40, height: 40)
                                    .background(followsMapLocation && (navigating || route == nil)
                                        && (navigating ? workspace.walking?.displayPoint != nil : ambientLocation.point != nil || mapLocation != nil)
                                        ? TanosiTheme.primary
                                        : Color(red: 0.61, green: 0.64, blue: 0.69),
                                        in: RoundedRectangle(cornerRadius: 13))
                                    .shadow(color: .black.opacity(0.18), radius: 8, y: 5)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(followsMapLocation && (navigating || route == nil) ? "내 위치 추적 중" : "내 위치로 이동, 추적 꺼짐")
                            .accessibilityIdentifier("map-current-location-button")
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)

                    if navigating, let walking = workspace.walking {
                        navigationFooter(walking)
                    } else {
bottomPanel(height: route == nil ? (workspace.routePhase == .locating || workspace.routePhase == .loading ? 210 : 182) : geometry.size.height * panelFraction,
                                    availableHeight: geometry.size.height)
                    }
                }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .overlay {
            if mapAIRouteConfirmationPlace != nil {
                Color.black.opacity(0.68).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.light)
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: navigating) { _, active in
            if active {
                followsMapLocation = true
                if let mapNearbyPlaces {
                    workspace.walking?.receiveMapNearbyPlaces(mapNearbyPlaces.places, searchedAt: mapNearbyPlaces.point)
                }
            }
        }
        .onChange(of: workspace.walking?.phase) { _, phase in
            if phase == .finished {
                let message = workspace.walking?.message
                endWalkingAndReturnToMap()
                if let message { workspace.notice = message }
            }
        }
        .onChange(of: workspace.walking?.lastFix?.point) { _, _ in
            if let mapNearbyPlaces {
                workspace.walking?.receiveMapNearbyPlaces(mapNearbyPlaces.places, searchedAt: mapNearbyPlaces.point)
            }
        }
.onChange(of: workspace.walking?.id) { _, id in
if id != nil && showAIQuestion { showAIQuestion = false }
}
        .onAppear {
            if workspace.routePhase == .idle, !navigating {
                chosenOrigin = nil
                chosenDestination = nil
                searchFocus = nil
                selectedMapPlace = nil
                mapNearbyPlaces = nil
            }
            followsMapLocation = true
            recenterRequest += 1
if workspace.navigationRouteConsented {
    loadAuthorizedMapLocation()
} else if workspace.conversationNavigationQuery == nil && !didRequestRouteConsent {
    didRequestRouteConsent = true
    showRouteConsent = true
}
            workspace.prepareWalkingGreeting()
            if let query = workspace.conversationNavigationQuery {
                workspace.destinationQuery = query
                workspace.clearConversationNavigationQuery()
                openSearch(.place)
            }
        }
.onChange(of: workspace.navigationRouteConsented) { _, allowed in
            if allowed {
                loadAuthorizedMapLocation()
                workspace.prepareWalkingGreeting()
            } else { mapLocation = nil; ambientLocation.stop() }
}

.onChange(of: workspace.routePhase) { _, phase in
if phase == .ready { loadAuthorizedMapLocation() }
}
.onChange(of: workspace.navigation.current) { _, feature in
 if feature != .navigation { resetMapAIConversation() }
}
.onChange(of: workspace.mapAIRouteConfirmation?.id) { _, _ in
    guard let place = workspace.mapAIRouteConfirmation else { return }
    mapAIRouteConfirmationPlace = place
    workspace.clearMapAIRouteConfirmation()
}
.onDisappear {
 location.cancel(); ambientLocation.stop()
 if workspace.navigation.current != .navigation { resetMapAIConversation() }
}
        .onChange(of: searchRole == nil) { _, closed in
            if closed { NotificationCenter.default.post(name: .featureGuideMenuClosed, object: AppFeature.navigation) }
        }
        .navigationDestination(item: $searchRole) { role in
            WalkOnPlaceSearchSheet(workspace: workspace, role: role) { place in
pendingSearchChoice = (place, role)
searchRole = nil
            }
            .navigationBarBackButtonHidden()
            .toolbar(.hidden, for: .navigationBar)
            .onDisappear(perform: finishSearchChoice)
        }
.sheet(item: $selectedMapPlace, onDismiss: finishMapChoice) { place in
WalkOnMapPlaceSheet(place: place) { role in
pendingMapChoice = (place, role)
selectedMapPlace = nil
}
.presentationDetents([.height(225)])
.presentationDragIndicator(.visible)
.presentationBackground(FeatureGuideSession.current?.route == .navigation && FeatureGuideSession.current?.step == "map"
    ? Color.black.opacity(0.78) : TanosiTheme.surface)
}
        .sheet(isPresented: $showAIQuestion) {
            NavigationAIQuestionSheet(voice: voice, walking: workspace.walking, destination: workspace.mapAIPlace,
 question: $mapAIQuestion, sessionID: $mapAISessionID, voiceSessionID: $mapAIVoiceSessionID,
                textInput: $mapAITextInput, persistSession: $mapAIHasOpened, sheetDetent: $mapAISheetDetent,
                routeConfirmationPlace: $mapAIRouteConfirmationPlace,
                startGuidance: { place in try await workspace.startWalkingFromConversation(place) },
                onGuidanceStarted: { showAIQuestion = false },
                preparePromisedDestination: { name in
                    let results = try await workspace.resolveConversationDestinations(named: name)
                    let match = ConversationNavigationRequest.guidanceSearchCandidates(name, in: results)
                    guard match.matched, match.places.count == 1, let place = match.places.first,
                          (try? NavigationPoint(latitude: place.latitude, longitude: place.longitude)) != nil else { return }
                    _ = try await workspace.previewMapPlaceFromConversation(place)
            mapAIRouteConfirmationPlace = place
                })
                .modifier(PerplexityConsentPresenter(consent: voice.deviceConfirmation.publicSearchConsent))
                .presentationDetents([.medium, .large], selection: $mapAISheetDetent)
                .presentationContentInteraction(.resizes)
                .presentationDragIndicator(.hidden)
        }
.sheet(isPresented: $showGlassesConnection) {
GlassesConnectionSheet(model: model)
}
        .systemAlert("목적지 검색 연결", isPresented: $showSearchConsent) {
            Button("동의하고 사용") { workspace.allowNavigationSearch(); searchRole = pendingSearchRole }.tint(TanosiTheme.alertAction)
            Button("동의하지 않음", role: .cancel) {
                workspace.clearConversationNearbySearch()
                NotificationCenter.default.post(name: .featureGuideMenuClosed, object: AppFeature.navigation)
            }
        } message: {
            Text("장소 검색어를 타노시 서버와 카카오 장소 검색에 전달합니다. 주변 장소 검색을 요청하면 현재 위치 좌표도 전달합니다.")
        }
        .systemAlert("경로·위치 전송", isPresented: $showRouteConsent) {
            Button("동의하고 사용") {
                workspace.allowNavigationRoutes()
                if let chosenDestination { workspace.previewRoute(chosenDestination, origin: chosenOrigin) }
            }.tint(TanosiTheme.alertAction)
            Button("동의하지 않음", role: .cancel) { }
        } message: {
Text("출발·목적지 좌표를 타노시 서버와 카카오 경로 API에 전달합니다. 위치 권한을 허용한 경우 현재 위치와 경로 좌표를 카카오 지도에도 표시합니다.")
        }
        .systemAlert("안내를 종료하시겠습니까?", isPresented: $showEndWalkingConfirmation) {
            Button("계속 안내", role: .cancel) { }.tint(TanosiTheme.alertAction)
            Button("안내 종료", role: .destructive) { endWalkingAndReturnToMap() }.tint(.red)
        } message: {
            Text("현재 길 안내가 종료됩니다.")
        }
        }
    }

private func resetMapAIConversation() {
 guard mapAIHasOpened else { return }
 mapAIHasOpened = false
 mapAISessionID = nil
 mapAIVoiceSessionID = nil
 mapAITextInput = true
 mapAIQuestion = ""
 workspace.clearMapAIContext()
 voice.stop()
 voice.clearVisibleHistory()
 workspace.mapConversationMemory.clearTransientHistory()
}
private func endWalkingAndReturnToMap() {
        workspace.endWalkingNavigation()
        workspace.clearMapAIContext()
        chosenOrigin = nil
        chosenDestination = nil
        selectedMapPlace = nil
        mapAIRouteConfirmationPlace = nil
        searchFocus = nil
        panelFraction = 0.61
        followsMapLocation = true
        recenterRequest += 1
        loadAuthorizedMapLocation()
        NotificationCenter.default.post(name: .featureGuideAction,
            object: FeatureGuideTap(route: .navigation, step: "end"))
    }

    private func loadAuthorizedMapLocation() {
        guard workspace.navigationRouteConsented else { return }
        Task {
            do {
                let point = try await location.currentPoint()
                guard workspace.navigationRouteConsented else { return }
                mapLocation = point
                followsMapLocation = !navigating && route == nil
                recenterRequest += 1
                ambientLocation.start()
            } catch is CancellationError { }
            catch { workspace.notice = (error as? NavigationFailure)?.message ?? "현재 위치를 확인하지 못했어요." }
        }
}
private func selectMapCoordinate(_ point: NavigationPoint) {
    guard workspace.navigationRouteConsented else {
        showRouteConsent = true
        return
    }
    selectedMapPlace = PlaceCandidate(
        id: "map-\(UUID())", name: "주소 확인 중…", address: "",
        latitude: point.latitude, longitude: point.longitude
    )
}
private func recenterMap() {
guard workspace.navigationRouteConsented else { showRouteConsent = true; return }
if let current = navigating ? workspace.walking?.displayPoint : ambientLocation.point {
    mapLocation = current
    followsMapLocation = true
    recenterRequest += 1
    return
}
Task {
do {
mapLocation = try await location.currentPoint()
                ambientLocation.start()
                followsMapLocation = navigating || route == nil
recenterRequest += 1
} catch is CancellationError { }
catch { workspace.notice = (error as? NavigationFailure)?.message ?? "현재 위치를 확인하지 못했어요." }
}
}

enum WalkOnSearchRole: String, Identifiable, Hashable {
    case place, origin, destination
    var id: String { rawValue }
    var title: String {
        switch self {
        case .place: "장소 검색"
        case .origin: "출발지 검색"
        case .destination: "도착지 검색"
        }
    }
}

@MainActor private struct WalkOnPlaceSearchSheet: View {
    @ObservedObject var workspace: FeatureWorkspace
    let role: WalkOnSearchRole
    let choose: (PlaceCandidate?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
@FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 23, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("검색 닫기")
                Spacer()
                Text(role.title).font(.system(size: 22, weight: .medium))
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            HStack(spacing: 16) {
                Image(systemName: "magnifyingglass")
                TextField("장소·주소 검색", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit(search)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("검색어 지우기")
                }
            }
            .font(.system(size: 18))
            .padding(.horizontal, 16)
            .frame(height: 52)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.gray, lineWidth: 1))
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 18)
            if role != .place {
                Button { choose(nil); dismiss() } label: {
                    Label("현재 위치", systemImage: "location.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                }
            }
            if workspace.isBusy { ProgressView().frame(maxWidth: .infinity) }
            if let notice = workspace.notice, !notice.isEmpty, !workspace.isBusy, !query.isEmpty {
                Text(notice).font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            }
            if workspace.emptyPlaceSearchQuery == query.trimmingCharacters(in: .whitespacesAndNewlines),
               !workspace.isBusy, workspace.notice == nil {
                VStack(spacing: 14) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 38, weight: .light))
                        .accessibilityHidden(true)
                    Text("검색하신 장소가 없어요")
                        .font(.system(size: 18, weight: .medium))
                    Text("다른 이름이나 주소로 검색해 보세요")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            } else {
                List(query.isEmpty ? [] : workspace.places) { place in
                    Button { choose(place); dismiss() } label: {
                        HStack(spacing: 20) {
                            WalkOnDestinationPin()
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(place.name).font(.system(size: 17))
                                Text(place.address).font(.system(size: 14)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .listRowBackground(TanosiTheme.surface)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .foregroundStyle(TanosiTheme.muted)
        .background(TanosiTheme.surface)
        .preferredColorScheme(.light)
        .onAppear {
            query = workspace.destinationQuery
            searchFocused = true
        }
            .task(id: query) {
                guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                search()
            }
    }

    private func search() {
        workspace.destinationQuery = query
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if workspace.navigationSearchConsented { workspace.searchPlaces() }
    }
}

@MainActor struct WalkOnMapPlaceSheet: View {
let place: PlaceCandidate
let choose: (WalkOnSearchRole) -> Void
@Environment(\.dismiss) private var dismiss

var body: some View {
VStack(alignment: .leading, spacing: 16) {
HStack(spacing: 12) {
Image(systemName: "storefront.fill")
.font(.title3)
.foregroundStyle(TanosiTheme.primary)
.frame(width: 44, height: 44)
.background(TanosiTheme.primarySoft, in: Circle())
VStack(alignment: .leading, spacing: 4) {
Text(place.name).font(.system(size: 20, weight: .bold))
if !place.address.isEmpty && place.address != place.name {
Text(place.address).font(.subheadline).foregroundStyle(.secondary)
}
}
Spacer()
Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 20)) }
.accessibilityLabel("선택 취소")
}
Text("출발 또는 도착을 눌러 경로의 위치를 정하세요")
    .font(.caption.weight(.semibold))
    .foregroundStyle(TanosiTheme.muted)
HStack(spacing: 10) {
Button("출발") { choose(.origin) }
.frame(maxWidth: .infinity).frame(height: 56)
.foregroundStyle(TanosiTheme.primary)
.overlay(RoundedRectangle(cornerRadius: 24).stroke(TanosiTheme.primary, lineWidth: 1))
Button("도착") { choose(.destination) }
.frame(maxWidth: .infinity).frame(height: 56)
.foregroundStyle(TanosiTheme.onPrimary)
.background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 24))
.modifier(FeatureGuideTarget(route: .navigation, shape: .rounded(24), step: "mapChoice"))
}
.font(.system(size: 17))
}
.padding(.horizontal, 20)
.padding(.top, 24)
.padding(.bottom, 24)
.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
.background(TanosiTheme.surface)
.preferredColorScheme(.light)
.modifier(FeatureGuideSheetSpotlight(route: .navigation, step: "map", targetStep: "mapChoice"))
}
}

/// WalkOn's Kakao JavaScript WebView map, receiving only consented coordinates.
@MainActor private struct WalkOnKakaoBaseMap: UIViewRepresentable {
    let key: String
    let route: NavigationRoute?
    let origin: NavigationPoint?
    let destination: PlaceCandidate?
let selected: PlaceCandidate?
    let searchFocus: PlaceCandidate?
    let current: NavigationPoint?
    let headingDegrees: Double?
    let recenterRequest: Int
    let isNavigating: Bool
let completedMeters: Double
let nearbyEnabled: Bool
    let following: Bool
    let reverseGeocodeAllowed: Bool
    let onMapDrag: () -> Void
    let onMapAddress: (NavigationPoint, String) -> Void
    let onOriginAddress: (NavigationPoint, String) -> Void
    let onNearbyPlaces: (NavigationPoint, [PlaceCandidate], [PlaceCandidate], String?) -> Void
let onMapTap: (NavigationPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "walkonMapDrag")
configuration.userContentController.add(context.coordinator, name: "walkonMapTap")
configuration.userContentController.add(context.coordinator, name: "walkonMapAddress")
configuration.userContentController.add(context.coordinator, name: "walkonOriginAddress")
configuration.userContentController.add(context.coordinator, name: "walkonMapReady")
configuration.userContentController.add(context.coordinator, name: "walkonNearbyPlaces")
        let webView = WKWebView(frame: .zero, configuration: configuration)
context.coordinator.webView = webView
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.94, green: 0.94, blue: 0.90, alpha: 1)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <style>html,body,#map{margin:0;width:100%;height:100%;overflow:hidden}</style>
        <script src="https://dapi.kakao.com/v2/maps/sdk.js?autoload=false&libraries=services&appkey=\(encodedKey)"></script></head>
        <body><div id="map"></div><script>
        let map, geocoder, nearbyPlaces, routeLine, routeOutline, completedLine, staticMarkers=[], currentMarkers=[], pending=null;
        let initialCenter = {done:false}, viewport = {path:'', staticKey:'', following:false,selection:''};
        let originGeocode = {key:''};
        let nearbySearch = {lat:null,lng:null,at:0,revision:0};
        function searchNearby(data) {
          if (!data.nearbyEnabled || !data.current || !nearbyPlaces) return;
          const lat=data.current[0], lng=data.current[1], now=Date.now();
          if (nearbySearch.lat!==null && Math.abs(lat-nearbySearch.lat)<0.0003 &&
              Math.abs(lng-nearbySearch.lng)<0.0003 && now-nearbySearch.at<30000) return;
          nearbySearch.lat=lat; nearbySearch.lng=lng; nearbySearch.at=now;
          const revision=++nearbySearch.revision, results=[], shoppingResults=[];
          let remaining=11, address=null;
          const unique=(items)=>Array.from(new Map(items.map(item=>[item.id,item])).values());
          const finish=()=>{
            if (--remaining===0 && revision===nearbySearch.revision)
              window.webkit.messageHandlers.walkonNearbyPlaces.postMessage({lat:lat,lng:lng,address:address,documents:unique(results).slice(0,15),shoppingDocuments:unique(shoppingResults).slice(0,15)});
          };
          const collect=(places,status)=>{
            if (revision!==nearbySearch.revision) return;
            if (status===kakao.maps.services.Status.OK) places.forEach(place=>results.push({id:place.id,place_name:place.place_name,
              address_name:place.address_name,road_address_name:place.road_address_name,x:place.x,y:place.y}));
            finish();
          };
          ['CE7','CS2','FD6','BK9','SC4','HP8'].forEach(category=>{
            nearbyPlaces.categorySearch(category,function(places,status){
              collect(places,status);
            },{location:point(data.current),radius:500,size:3,sort:kakao.maps.services.SortBy.DISTANCE});
          });
          nearbyPlaces.keywordSearch('아파트',collect,{location:point(data.current),radius:500,size:5,sort:kakao.maps.services.SortBy.DISTANCE});
          ['백화점','아울렛','쇼핑몰'].forEach(query=>nearbyPlaces.keywordSearch(query,function(places,status){
            if (revision!==nearbySearch.revision) return;
            if (status===kakao.maps.services.Status.OK) places.forEach(place=>shoppingResults.push({id:place.id,place_name:place.place_name,
              address_name:place.address_name,road_address_name:place.road_address_name,x:place.x,y:place.y}));
            finish();
          },{location:point(data.current),radius:20000,size:15,sort:kakao.maps.services.SortBy.DISTANCE}));
          geocoder.coord2Address(lng,lat,function(result,status){
            if (status===kakao.maps.services.Status.OK && result.length) {
              const item=result[0];
              address=(item.road_address&&item.road_address.address_name)||(item.address&&item.address.address_name)||null;
            }
            finish();
          });
        }
        function point(p) { return new kakao.maps.LatLng(p[0],p[1]); }
        function overlay(p, content, zIndex, yAnchor=0.5, markers=staticMarkers) {
          const marker=new kakao.maps.CustomOverlay({
            position:point(p),content:content,yAnchor:yAnchor,zIndex:zIndex
          });
          marker.setMap(map); markers.push(marker);
        }
        function pin(p,label,color) {
          overlay(p,'<svg width="44" height="47" viewBox="0 0 64 68" xmlns="http://www.w3.org/2000/svg">'+
            '<path d="M11 2h42a9 9 0 0 1 9 9v28a9 9 0 0 1-9 9H39L32 65l-7-17H11a9 9 0 0 1-9-9V11a9 9 0 0 1 9-9z" fill="'+color+'"/>'+
            '<text x="32" y="32" text-anchor="middle" font-family="sans-serif" font-size="18" font-weight="700" fill="white">'+label+'</text></svg>',10);
        }
        window.walkonUpdate=function(data) {
          pending=data;
          if (!map) return;
          searchNearby(data);
          const path=(data.path||[]).map(point);
          const pathKey=JSON.stringify(data.path||[]);
          const staticKey=JSON.stringify([data.path,data.arrows,data.crosswalks,data.origin,data.destination,data.selected]);
          if (staticKey!==viewport.staticKey) {
            if (routeLine) { routeLine.setMap(null); routeLine=null; }
            if (routeOutline) { routeOutline.setMap(null); routeOutline=null; }
            staticMarkers.forEach(marker=>marker.setMap(null)); staticMarkers=[];
          if (path.length>1) {
            routeOutline=new kakao.maps.Polyline({map:map,path:path,strokeWeight:11,strokeColor:'#FFFFFF',strokeOpacity:1,zIndex:1});
            routeLine=new kakao.maps.Polyline({map:map,path:path,strokeWeight:8,strokeColor:'#1267ED',strokeOpacity:1,zIndex:2});
          }
          (data.arrows||[]).forEach(a=>{
            overlay(a,'<div style="width:14px;height:14px;transform:rotate('+a[2]+'deg)">'+
              '<svg width="14" height="14" viewBox="0 0 14 14"><path d="M3 2l5 5-5 5" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg></div>',7);
          });
          (data.crosswalks||[]).forEach(p=>{
            overlay(p,'<svg width="27" height="21" viewBox="0 0 34 26"><rect x="1" y="1" width="32" height="24" rx="6" fill="white" stroke="#4B5563" stroke-width="2"/><path d="M7 5h4v16H7zM15 5h4v16h-4zM23 5h4v16h-4z" fill="#4B5563"/></svg>',7);
          });
          if (data.origin) pin(data.origin,'출발','#27B877');
          if (data.reverseGeocodeAllowed && data.origin) {
            const originKey=JSON.stringify(data.origin);
            if (originGeocode.key!==originKey) {
              originGeocode.key=originKey;
              geocoder.coord2Address(data.origin[1],data.origin[0],function(result,status){
                if (status!==kakao.maps.services.Status.OK || !result.length) return;
                const item=result[0];
                const address=(item.road_address&&item.road_address.address_name)||
                              (item.address&&item.address.address_name);
                if (address) window.webkit.messageHandlers.walkonOriginAddress.postMessage([data.origin[0],data.origin[1],address]);
              });
            }
          }
          if (data.destination) pin(data.destination,'도착','#EF665B');
          if (data.selected) overlay(data.selected,'<svg width="28" height="40" viewBox="0 0 28 40" xmlns="http://www.w3.org/2000/svg"><path d="M14 0C6 0 0 6 0 14c0 10 14 26 14 26s14-16 14-26C28 6 22 0 14 0z" fill="#1750B5"/><circle cx="14" cy="14" r="5.5" fill="white"/></svg>',12,1);
          viewport.staticKey=staticKey;
          }
          const completed=(data.completedPath||[]).map(point);
          if (completed.length>1) {
            if (completedLine) completedLine.setPath(completed);
            else completedLine=new kakao.maps.Polyline({map:map,path:completed,strokeWeight:8,strokeColor:'#8A9099',strokeOpacity:1,zIndex:3});
          } else if (completedLine) { completedLine.setMap(null); completedLine=null; }
          currentMarkers.forEach(marker=>marker.setMap(null)); currentMarkers=[];
          if (data.current) {
            overlay(data.current,'<div style="width:32px;height:32px;border-radius:50%;background:rgba(22,116,250,0.16)"></div>',9,0.5,currentMarkers);
            if (data.navigating) {
              const angle=typeof data.heading==='number' ? data.heading : 0;
              overlay(data.current,'<div style="width:32px;height:32px;transform:rotate('+angle+'deg)"><svg width="32" height="32" viewBox="0 0 32 32"><circle cx="16" cy="16" r="15" fill="#1674FA" stroke="white" stroke-width="2"/><path d="M16 5L8.5 23l7.5-4 7.5 4z" fill="white"/></svg></div>',11,0.5,currentMarkers);
            } else {
              if (typeof data.heading==='number') {
                overlay(data.current,'<div style="width:32px;height:32px;transform:rotate('+data.heading+'deg)"><svg width="32" height="32" viewBox="0 0 32 32"><path d="M16 2.2C16.55 2.2 17.05 2.55 17.3 3.05L20.1 8.6C20.8 9.9 20 11.2 18.7 11.2H13.3C12 11.2 11.2 9.9 11.9 8.6L14.7 3.05C14.95 2.55 15.45 2.2 16 2.2Z" fill="#1674FA" stroke="white" stroke-width="1.5"/></svg></div>',10,0.5,currentMarkers);
              }
              overlay(data.current,'<div style="width:14px;height:14px;border-radius:50%;background:#1674FA;border:2px solid white;box-sizing:border-box"></div>',11,0.5,currentMarkers);
            }
          }
          const selectionKey=JSON.stringify(data.searchFocus||null);
          if (data.following && data.current) {
            map.setCenter(point(data.current));
            if (!viewport.following) map.setLevel(data.navigating ? 2 : 3);
            initialCenter.done=true;
          } else if (data.recenter && data.current) {
            map.setCenter(point(data.current)); map.setLevel(3); initialCenter.done=true;
          } else if (data.searchFocus && viewport.selection!==selectionKey) {
            map.setCenter(point(data.searchFocus)); map.setLevel(3); initialCenter.done=true;
          } else if (path.length>1 && viewport.path!==pathKey) {
            const bounds=new kakao.maps.LatLngBounds();
            path.forEach(p=>bounds.extend(p));
            map.setBounds(bounds);
            initialCenter.done=true;
          } else if (data.current && !initialCenter.done) {
            map.setCenter(point(data.current)); map.setLevel(3); initialCenter.done=true;
          }
          viewport.path=pathKey; viewport.following=data.following; viewport.selection=selectionKey;
        };
        kakao.maps.load(function(){
          map=new kakao.maps.Map(document.getElementById('map'),{
            center:new kakao.maps.LatLng(37.5665,126.9780),level:4
          });
          geocoder=new kakao.maps.services.Geocoder();
        nearbyPlaces=new kakao.maps.services.Places(map);
          kakao.maps.event.addListener(map,'dragstart',function(){
            window.webkit.messageHandlers.walkonMapDrag.postMessage('drag');
          });
        kakao.maps.event.addListener(map,'click',function(mouseEvent){
          const location=mouseEvent.latLng;
          window.webkit.messageHandlers.walkonMapTap.postMessage([location.getLat(),location.getLng()]);
          if (!pending || pending.reverseGeocodeAllowed !== true) return;
          geocoder.coord2Address(location.getLng(),location.getLat(),function(result,status){
            if (status!==kakao.maps.services.Status.OK || !result.length) return;
            const item=result[0];
            const address=(item.road_address&&item.road_address.address_name)||
                          (item.address&&item.address.address_name);
            if (address) window.webkit.messageHandlers.walkonMapAddress.postMessage([location.getLat(),location.getLng(),address]);
          });
        });
          if (pending) window.walkonUpdate(pending);
          setInterval(function(){ if (pending) searchNearby(pending); },30000);
        window.webkit.messageHandlers.walkonMapReady.postMessage('ready');
        });
        </script></body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://localhost"))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onMapDrag = onMapDrag
context.coordinator.onMapTap = onMapTap
context.coordinator.onMapAddress = onMapAddress
context.coordinator.onOriginAddress = onOriginAddress
context.coordinator.onNearbyPlaces = onNearbyPlaces
        let coordinate: (NavigationPoint) -> [Double] = { [$0.latitude, $0.longitude] }
        let points = route?.steps.flatMap(\.points) ?? []
        let path = points.map(coordinate)
        let completedPath = WalkOnRouteGeometry.completedPath(points, progressMeters: completedMeters).map(coordinate)
        var payload: [String: Any] = [
            "path": path,
            "completedPath": completedPath,
            "arrows": route.map {
                WalkOnRouteGeometry.directionArrows($0.steps.flatMap(\.points)).map {
                    [$0.point.latitude, $0.point.longitude, Double($0.angleDegrees)]
                }
            } ?? [],
            "crosswalks": route?.steps.filter { WalkOnManeuver(guidance: $0.guidance) == .crosswalk }
                .compactMap { $0.points.first }.map(coordinate) ?? [],
            "following": following,
            "navigating": isNavigating,
"nearbyEnabled": nearbyEnabled,
            "reverseGeocodeAllowed": reverseGeocodeAllowed,
            "recenter": recenterRequest != context.coordinator.lastRecenter
        ]
        if let origin { payload["origin"] = coordinate(origin) }
        if let destination { payload["destination"] = [destination.latitude, destination.longitude] }
if let selected { payload["selected"] = [selected.latitude, selected.longitude] }
        if let searchFocus { payload["searchFocus"] = [searchFocus.latitude, searchFocus.longitude] }
        if let current { payload["current"] = coordinate(current) }
        if let headingDegrees { payload["heading"] = headingDegrees }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        guard json != context.coordinator.lastPayload else { return }
        context.coordinator.lastPayload = json
        context.coordinator.lastRecenter = recenterRequest
        context.coordinator.script = "window.walkonUpdate(\(json))"
        if context.coordinator.ready { uiView.evaluateJavaScript(context.coordinator.script) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var ready = false
        var lastPayload = ""
        var lastRecenter = 0
        var script = ""
        var onMapDrag: (() -> Void)?
        var onMapAddress: ((NavigationPoint, String) -> Void)?
        var onOriginAddress: ((NavigationPoint, String) -> Void)?
        var onNearbyPlaces: ((NavigationPoint, [PlaceCandidate], [PlaceCandidate], String?) -> Void)?
var onMapTap: ((NavigationPoint) -> Void)?
weak var webView: WKWebView?
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
switch message.name {
case "walkonMapDrag":
onMapDrag?()
case "walkonMapTap":
guard let values = message.body as? [Double], values.count == 2,
      let point = try? NavigationPoint(latitude: values[0], longitude: values[1]) else { return }
onMapTap?(point)
case "walkonMapAddress", "walkonOriginAddress":
guard let values = message.body as? [Any], values.count == 3,
      let latitude = values[0] as? Double, let longitude = values[1] as? Double,
      let address = values[2] as? String,
      let point = try? NavigationPoint(latitude: latitude, longitude: longitude) else { return }
if message.name == "walkonMapAddress" { onMapAddress?(point, address) }
else { onOriginAddress?(point, address) }
case "walkonNearbyPlaces":
guard message.frameInfo.isMainFrame,
      let payload = message.body as? [String: Any],
      let lat = payload["lat"] as? Double, let lng = payload["lng"] as? Double,
      let point = try? NavigationPoint(latitude: lat, longitude: lng),
      let documents = payload["documents"] as? [[String: Any]], documents.count <= 15,
      let shoppingDocuments = payload["shoppingDocuments"] as? [[String: Any]], shoppingDocuments.count <= 15,
      let data = try? JSONSerialization.data(withJSONObject: ["documents": documents]),
      let shoppingData = try? JSONSerialization.data(withJSONObject: ["documents": shoppingDocuments]),
      let places = try? KakaoPlaceContract.decode(data),
      let shoppingPlaces = try? KakaoPlaceContract.decode(shoppingData) else { return }
            onNearbyPlaces?(point, places, shoppingPlaces, payload["address"] as? String)
case "walkonMapReady":
ready = true
if !script.isEmpty { webView?.evaluateJavaScript(script) }
default:
break
}
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
self.webView = webView
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            webView.reload()
        }
    }
}

private func finishSearchChoice() {
guard let choice = pendingSearchChoice else { return }
pendingSearchChoice = nil
if let place = choice.place { searchFocus = place; followsMapLocation = false }
if choice.role == .place, let place = choice.place { selectedMapPlace = place }
else { choose(choice.place, for: choice.role) }
}

private func finishMapChoice() {
if let choice = pendingMapChoice {
    pendingMapChoice = nil
    choose(choice.place, for: choice.role)
    NotificationCenter.default.post(name: .featureGuideMenuClosed, object: AppFeature.navigation)
} else {
    NotificationCenter.default.post(name: .featureGuideMenuDismissed, object: AppFeature.navigation)
}
}

private func openSearch(_ role: WalkOnSearchRole) {
        if workspace.navigationSearchConsented { searchRole = role }
        else { pendingSearchRole = role; showSearchConsent = true }
    }

    private func choose(_ place: PlaceCandidate?, for role: WalkOnSearchRole) {
        switch role {
        case .place, .destination:
            guard let place else {
                selectCurrentDestination()
                return
            }
            chosenDestination = place
            if workspace.navigationRouteConsented { workspace.previewRoute(place, origin: chosenOrigin) }
            else { showRouteConsent = true }
        case .origin:
            chosenOrigin = place
            if let chosenDestination, workspace.navigationRouteConsented { workspace.previewRoute(chosenDestination, origin: chosenOrigin) }
        }
    }

    private func selectCurrentDestination() {
        let location = NavigationLocation()
        Task {
            do {
                let point = try await location.currentPoint()
                let place = PlaceCandidate(id: "current-\(UUID())", name: "현재 위치", address: "",
                    latitude: point.latitude, longitude: point.longitude)
                chosenDestination = place
                if workspace.navigationRouteConsented { workspace.previewRoute(place, origin: chosenOrigin) }
                else { showRouteConsent = true }
            } catch is CancellationError {
            } catch {
                workspace.notice = (error as? NavigationFailure)?.message ?? "현재 위치를 확인하지 못했어요."
            }
            location.cancel()
        }
    }

    private func swapSelections() {
        swap(&chosenOrigin, &chosenDestination)
        workspace.cancelRoute()
        if let chosenDestination, workspace.navigationRouteConsented {
            workspace.previewRoute(chosenDestination, origin: chosenOrigin)
        }
    }

    private func bottomPanel(height: CGFloat, availableHeight: CGFloat) -> some View {
        let displayHeight = route == nil ? height : min(max(height - panelDragTranslation, availableHeight * 0.22), availableHeight * 0.66)
        return VStack(alignment: .leading, spacing: 12) {
                if route != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            panelFraction = panelFraction <= 0.22 ? 0.61 : (panelFraction > 0.61 ? 0.61 : 0.66)
                        }
                    } label: {
                        Capsule().fill(.secondary.opacity(0.65)).frame(width: 36, height: 5)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(panelFraction > 0.61 ? "경로 패널 접기" : "경로 패널 펼치기")
                }
                ZStack(alignment: .trailing) {
                    Button { openSearch(.origin) } label: {
                        HStack(spacing: 0) {
                            Circle()
                                .stroke(Color(red: 39 / 255, green: 184 / 255, blue: 119 / 255), lineWidth: 2.5)
                                .frame(width: 16, height: 16)
                            Text(chosenOrigin?.name ?? "출발지 선택")
                                .padding(.leading, 6)
                                .foregroundStyle(walkOnSelectionText)
                            Spacer(minLength: 48)
                        }
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button { swapSelections() } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .frame(width: 44, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(walkOnSurface)
                    .accessibilityLabel("출발·도착 바꾸기")
                    .zIndex(1)
                }
                Divider()
                Button { openSearch(.destination) } label: {
                    HStack(spacing: 0) {
                        WalkOnDestinationPin()
                        Text(chosenDestination?.name ?? workspace.routeDestination?.name ?? "도착지 선택")
                            .padding(.leading, 6)
                            .foregroundStyle(walkOnSelectionText)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if workspace.routePhase == .locating || workspace.routePhase == .loading || workspace.loadingWalkingMode != nil {
                Text("길찾기 안내 중입니다.")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(walkOnSelectionText)
                    WalkOnRouteLoadingBar()
                        .frame(height: 5)
                        .padding(.top, 2)
                }
if let message = workspace.routeMessage {
    HStack {
        Text(message).foregroundStyle(.red)
        Spacer()
        if let chosenDestination, workspace.navigationRouteConsented {
            Button("다시 시도") {
                workspace.previewRoute(chosenDestination, origin: chosenOrigin)
            }
            .disabled(workspace.routePhase == .loading)
        }
    }
}
                if let route, displayHeight >= availableHeight * 0.35 {
                    Divider()
                    HStack(spacing: 4) {
                        ForEach(WalkingRouteMode.allCases, id: \.self) { mode in
                            Button {
                                workspace.selectWalkingRouteMode(mode)
                            } label: {
                                VStack(spacing: 3) {
                                    Text(mode.label)
                                        .fontWeight(workspace.walkingRouteMode == mode ? .bold : .regular)
                                    if let option = workspace.walkingRoutesByMode[mode] {
                                        Text("\((option.totalTimeSeconds + 59) / 60)분")
                                            .fontWeight(.bold)
                                        Text("\(option.totalDistanceMeters)m").font(.caption)
                                    } else if workspace.loadingWalkingMode == mode {
                                        Text("불러오는 중").fontWeight(.bold)
                                    } else if workspace.walkingModeFailures[mode] == .noRoute {
                                        Text("경로 없음").fontWeight(.bold)
                        } else if workspace.walkingModeFailures[mode] == nil {
                            Text("탐색 중").fontWeight(.bold)
                                    } else {
                                        Text("다시 시도").fontWeight(.bold)
                                    }
                                }
                        .foregroundStyle(workspace.walkingRouteMode == mode ? TanosiTheme.highlight : TanosiTheme.text)
                                .frame(maxWidth: .infinity)
                            }
                            .disabled(workspace.routePhase == .loading || workspace.loadingWalkingMode != nil)
                            .accessibilityValue(workspace.walkingRouteMode == mode ? "선택됨" : "")
                        }
                    }
                    .modifier(FeatureGuideTarget(route: .navigation, shape: .rounded(12), step: "routes"))
                    .font(.system(size: 14))
                    .padding(.top, 12)
                    ForEach(WalkingRouteMode.allCases.filter { workspace.walkingModeFailures[$0] != nil }, id: \.self) { mode in
                        if let failure = workspace.walkingModeFailures[mode] {
                            Text("\(mode.label): \(failure.message)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("\((route.totalTimeSeconds + 59) / 60)분 · \(Double(route.totalDistanceMeters) / 1000, specifier: "%.1f")km")
                        .font(.system(size: 24, weight: .bold))
                    Text("정확한 거리 \(route.totalDistanceMeters)m").foregroundStyle(.secondary)
                    let notices = route.steps.compactMap { WalkOnManeuver.noticeLabel($0.guidance) }
                    Text("카카오 도보 경로 · 주의 지점 \(notices.count)곳")
                    if !notices.isEmpty { Text(Array(Set(notices)).sorted().joined(separator: " · ")).foregroundStyle(.secondary) }
                    if let destination = chosenDestination ?? workspace.routeDestination, route.mode == .walk {
                        Button { workspace.startWalking(destination) } label: {
                            Label("안내 시작", systemImage: "figure.walk")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 56)
                                .foregroundStyle(TanosiTheme.onPrimary)
                                .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .modifier(FeatureGuideTarget(route: .navigation, shape: .rounded(16), step: "start"))
                        .padding(.top, 10)
                    }
                }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 24)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: displayHeight, alignment: .top)
        .clipped()
        .font(.system(size: 16))
        .foregroundStyle(TanosiTheme.text)
        .tint(TanosiTheme.primary)
        .background(walkOnSurface, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .contentShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .simultaneousGesture(route == nil ? nil : panelDragGesture())
        .accessibilityIdentifier("map-origin-destination-panel")
    }

    private func panelDragGesture() -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if abs(value.translation.height) > abs(value.translation.width) {
                    panelDragTranslation = value.translation.height
                }
            }
            .onEnded { value in
                guard abs(value.translation.height) > abs(value.translation.width) else {
                    panelDragTranslation = 0
                    return
                }
                let stops: [CGFloat] = [0.22, 0.61, 0.66]
                let current = stops.enumerated().min {
                    abs($0.element - panelFraction) < abs($1.element - panelFraction)
                }?.offset ?? 1
                let moved = value.translation.height
                let projected = value.predictedEndTranslation.height
                let wantsNextStop = abs(moved) >= 10 || abs(projected) >= 24
                let target = wantsNextStop
                    ? min(max(current + (moved < 0 ? 1 : -1), 0), stops.count - 1)
                    : current
                withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                    panelFraction = stops[target]
                    panelDragTranslation = 0
                }
            }
    }

    private func navigationHeader(_ walking: WalkingGuidanceSession) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { showEndWalkingConfirmation = true } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("안내 나가기")
                Text(navigationOriginLabel(walking))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right")
                Text(walking.destination.address.isEmpty ? walking.destination.name : walking.destination.address)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 13, weight: .medium))
            Divider().overlay(TanosiTheme.onPrimary.opacity(0.3))
            HStack(spacing: 10) {
                Image(systemName: maneuverSymbol(walking))
                    .font(.system(size: 30, weight: .bold))
                    .frame(width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(navigationManeuverTitle(walking))
                        .font(.system(size: 18, weight: .bold))
                        .lineLimit(2)
                    if let distance = walking.guidance.nextInstructionDistanceMeters {
                        Text(walking.guidance.uncertain ? "다음 안내까지 약 \(distance)m" : "다음 안내까지 \(distance)m")
                            .font(.system(size: 13))
                    } else {
                        Text("다음 안내 거리 확인 중")
                            .font(.system(size: 13))
                    }
                    Text(navigationLandmarkLabel(walking))
                        .font(.system(size: 13))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { walking.repeatInstruction() } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 18))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("안내 다시 듣기")
            }
        }
        .foregroundStyle(TanosiTheme.onPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func navigationOriginLabel(_ walking: WalkingGuidanceSession) -> String {
        if let chosenOrigin { return chosenOrigin.address.isEmpty ? chosenOrigin.name : chosenOrigin.address }
        if let origin = walking.origin, let geocodedOrigin,
           abs(origin.latitude - geocodedOrigin.point.latitude) < 0.000001,
           abs(origin.longitude - geocodedOrigin.point.longitude) < 0.000001 {
            return geocodedOrigin.address
        }
        return "현재 위치"
    }

    private func navigationLandmarkLabel(_ walking: WalkingGuidanceSession) -> String {
        guard let index = walking.guidance.stepIndex else {
            if let landmark = walking.landmarks.keys.min().flatMap({ walking.landmarks[$0] }) {
                return "\(landmark.name) 부근"
            }
            return walking.landmarkStatus ?? "주변 건물·상호 확인 중"
        }
        let next = index + 1
        if let landmark = walking.landmarks[index] { return "\(landmark.name) 부근" }
        if let landmark = walking.landmarks[next] { return "\(landmark.name) 부근" }
        if let landmark = walking.landmarks.keys.filter({ $0 > next }).min().flatMap({ walking.landmarks[$0] }) {
            return "\(landmark.name) 부근"
        }
        if walking.route.steps.indices.contains(index),
           let hint = NavigationLandmarks.providerNamedHint(walking.route.steps[index]) {
            return hint.replacingOccurrences(of: "지도 기준 · ", with: "")
        }
        if walking.route.steps.indices.contains(next),
           let hint = NavigationLandmarks.providerNamedHint(walking.route.steps[next]) {
            return hint.replacingOccurrences(of: "지도 기준 · ", with: "")
        }
        if walking.landmarks.isEmpty { return walking.landmarkStatus ?? "주변 건물·상호 확인 중" }
        return "다음 건물·상호 위치 확인 중"
    }

    private func navigationManeuverTitle(_ walking: WalkingGuidanceSession) -> String {
        guard let index = walking.guidance.stepIndex,
              walking.route.steps.indices.contains(index) else { return "경로를 따라 이동하세요" }
        switch WalkOnManeuver(guidance: walking.route.steps[index].guidance) {
        case .straight: return "앞으로 직진하세요"
        case .left: return "왼쪽으로 이동하세요"
        case .right: return "오른쪽으로 이동하세요"
        case .crosswalk: return "횡단보도를 건너세요"
        case .stairs: return "계단 구간으로 이동하세요"
        case .arrival: return "목적지에 도착했습니다"
        }
    }

    private func maneuverSymbol(_ walking: WalkingGuidanceSession) -> String {
        guard let index = walking.guidance.stepIndex,
              walking.route.steps.indices.contains(index) else { return "arrow.up" }
        switch WalkOnManeuver(guidance: walking.route.steps[index].guidance) {
        case .left: return "arrow.turn.up.left"
        case .right: return "arrow.turn.up.right"
        case .crosswalk: return "figure.walk"
        case .stairs: return "stairs"
        case .arrival: return "flag.fill"
        default: return "arrow.up"
        }
    }

    private func navigationFooter(_ walking: WalkingGuidanceSession) -> some View {
        let remaining = walking.guidance.remainingDistanceMeters ?? walking.route.totalDistanceMeters
        let minutes = max(1, Int(ceil(Double(remaining) / max(1, Double(walking.route.totalDistanceMeters)) * Double(walking.route.totalTimeSeconds) / 60)))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(minutes)분 | \(remaining)m")
                    .font(.system(size: 18, weight: .bold))
                Text("| \(Date().addingTimeInterval(TimeInterval(minutes * 60)), format: .dateTime.hour().minute()) 도착")
                    .font(.system(size: 15))
            }
            .foregroundStyle(TanosiTheme.primary)
            GeometryReader { geometry in
                let progress = max(0, min(1, 1 - Double(remaining) / Double(max(1, walking.route.totalDistanceMeters))))
                let accent = TanosiTheme.primary
                Capsule().fill(accent).frame(height: 5).frame(maxHeight: .infinity)
                Image(systemName: "play.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(accent)
                    .frame(width: 20, height: 20)
                    .background(.white, in: Circle())
                    .overlay(Circle().stroke(accent, lineWidth: 2))
                    .offset(x: max(0, (geometry.size.width - 20) * progress))
            }
            .frame(height: 20)
            HStack {
                Button { walking.setMuted(!walking.muted) } label: {
                    Image(systemName: walking.muted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 23))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(walking.muted ? "음성 켜기" : "음성 끄기")
                Spacer()
                Button("종료") { showEndWalkingConfirmation = true }
                    .font(.system(size: 14))
                    .frame(width: 62, height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.gray, lineWidth: 1))
                    .modifier(FeatureGuideTarget(route: .navigation, shape: .rounded(12), step: "end"))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .foregroundStyle(TanosiTheme.text)
        .background(TanosiTheme.surface)
    }
}

struct WalkOnLocationTargetIcon: View {
    var body: some View {
        ZStack {
            Circle()
                .stroke(.white, lineWidth: 2)
                .frame(width: 16, height: 16)
            Circle()
                .fill(.white)
                .frame(width: 6, height: 6)
            Rectangle().frame(width: 2, height: 4).offset(y: -10.5)
            Rectangle().frame(width: 2, height: 4).offset(y: 10.5)
            Rectangle().frame(width: 4, height: 2).offset(x: -10.5)
            Rectangle().frame(width: 4, height: 2).offset(x: 10.5)
        }
        .foregroundStyle(.white)
        .accessibilityHidden(true)
    }
}

struct WalkOnDestinationPin: View {
    var body: some View {
        ZStack(alignment: .top) {
            Path { path in
                path.move(to: CGPoint(x: 9, y: 23))
                path.addCurve(to: CGPoint(x: 1, y: 9), control1: CGPoint(x: 5, y: 17), control2: CGPoint(x: 1, y: 13))
                path.addArc(center: CGPoint(x: 9, y: 9), radius: 8,
                            startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                path.addCurve(to: CGPoint(x: 9, y: 23), control1: CGPoint(x: 17, y: 13), control2: CGPoint(x: 13, y: 17))
            }
            .fill(Color(red: 239 / 255, green: 102 / 255, blue: 91 / 255))
            Circle().fill(TanosiTheme.surface)
                .frame(width: 5, height: 5).offset(y: 6.5)
        }
        .frame(width: 18, height: 23)
        .accessibilityHidden(true)
    }
}

private struct WalkOnRouteLoadingBar: View {
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(red: 0.24, green: 0.25, blue: 0.29))
                ForEach(0..<2) { index in
                    Capsule()
                        .fill(TanosiTheme.primary)
                        .frame(width: geometry.size.width * 0.42)
                        .offset(x: geometry.size.width * (phase - CGFloat(index)))
                }
            }
            .clipped()
        }
        .onAppear {
            phase = 0
            withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}
