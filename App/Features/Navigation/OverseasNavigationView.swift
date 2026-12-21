import SwiftUI
import CoreLocation
import FirebaseFunctions
import FirebaseAuth
import FirebaseAppCheck
import GoogleMaps
import TanosiCore

/// Heights of the transit guidance sheet, from smallest to largest.
enum TransitSheetLevel: Int {
    case minimized, medium, expanded

    func height(_ available: CGFloat) -> CGFloat {
        switch self {
        case .minimized: min(available * 0.3, 200)
        case .medium: min(available * 0.47, 410)
        case .expanded: available * 0.94
        }
    }
}

@MainActor struct OverseasNavigationView: View {
    @ObservedObject var workspace: FeatureWorkspace
    @ObservedObject var voice: LiveVoiceConversation
    @ObservedObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var searchRole: SearchRole?
    @State private var query = ""
    @State private var places: [OverseasPlace] = []
    @State private var chosenOrigin: OverseasPlace?
    @State private var chosenDestination: OverseasPlace?
    @State private var currentPoint: NavigationPoint?
    @State private var route: OverseasRoute?
    @State private var transitAlternatives: [OverseasRoute] = []
    @State private var loading = false
    @State private var activeSearchRequest: UUID?
    @State private var message: String?
    @State private var showSearchConsent = false
    @State private var showMapPlaceConsent = false
    @State private var showRouteConsent = false
    @State private var showMapHelp = false
    @State private var showGlassesConnection = false
    @State private var showAIQuestion = false
    @State private var aiQuestion = ""
    @State private var aiSessionID: UUID?
    @State private var aiVoiceSessionID: UUID?
    @State private var aiTextInput = true
    @State private var aiHasOpened = false
    @State private var aiSheetDetent: PresentationDetent = .medium
    @State private var aiRouteConfirmationPlace: PlaceCandidate?
    @State private var pendingAIRouteOptions: PlaceCandidate?
    @State private var selectedMapPlace: OverseasPlace?
    @State private var showRouteSheet = false
    @State private var showTransitDetails = false
    @State private var transitAfterRouteDismiss = false
    @State private var openRouteAfterPlaceDismiss = false
    @State private var pendingMapPlace: OverseasPlace?
    @State private var travelMode: OverseasTravelMode = .walk
    @State private var recenterRequest = 0
    @State private var followsMapLocation = true
    @State private var location = NavigationLocation(maximumAccuracyMeters: 100)
    @StateObject private var ambientLocation = WalkOnAmbientLocation()
    @State private var guidanceActive = false
    @State private var showStopConfirmation = false
    @State private var visualTracker = OverseasVisualRouteTracker()
    @State private var visualRemaining: Int?
    @State private var visualHeadingDegrees: Double?
    @State private var visualInstruction = "경로를 따라 이동하세요"
    @State private var transitSheetLevel = TransitSheetLevel.medium
    @State private var transitSheetDragTranslation: CGFloat = 0
    @State private var activeTransitSectionID: UUID?
    @FocusState private var searchFocused: Bool

    private enum SearchRole: String, Identifiable {
        case origin, destination
        var id: String { rawValue }
    }
    private var mapKeyIsConfigured: Bool {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "OverseasGoogleMapsIOSKey") as? String else { return false }
        return !key.isEmpty && !key.hasPrefix("$(")
    }

    var body: some View {
        NavigationStack {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                if mapKeyIsConfigured {
                    OverseasGoogleMap(
                        origin: chosenOrigin, destination: chosenDestination,
                    currentPoint: guidanceActive
                        ? (travelMode == .walk ? workspace.walking?.displayPoint ?? currentPoint : currentPoint)
                        : currentPoint ?? ambientLocation.point,
                    route: route, selection: selectedMapPlace ?? workspace.mapAIPlace.map(OverseasPlace.init),
                    guidanceActive: guidanceActive,
                    headingDegrees: ambientLocation.headingDegrees ?? (guidanceActive
                        ? (travelMode == .walk ? workspace.walking?.guidance.movementBearingDegrees : visualHeadingDegrees)
                        : 0),
                    completedMeters: guidanceActive ? (travelMode == .walk
                        ? Int(workspace.walking?.guidance.progressMeters ?? 0)
                        : max(0, (route?.distanceMeters ?? 0) - (visualRemaining ?? route?.distanceMeters ?? 0))) : 0,
                    recenterRequest: recenterRequest,
                    routeColorSeed: route.map { routeColorSeed(for: $0) } ?? 0,
                    following: followsMapLocation,
                    onMapDrag: { followsMapLocation = false },
                    onPOI: selectMapPlace
                    )
                    .ignoresSafeArea()
                } else {
                    ContentUnavailableView("Google 지도 키가 필요해요", systemImage: "map")
                }

                VStack(spacing: 0) {
                    if guidanceActive, travelMode == .walk, let walking = workspace.walking,
                       walking.phase == .running || walking.phase == .arriving {
                        guidanceHeader(walking)
                            .padding(.top, max(geometry.safeAreaInsets.top, 48) + 12)
                    } else if guidanceActive, travelMode != .transit {
                        visualGuidanceHeader
                            .padding(.top, max(geometry.safeAreaInsets.top, 48) + 12)
                    } else if guidanceActive, travelMode == .transit {
                        HStack {
                            Button {
                                // Same confirmation as the 종료 button, so one tap does not end the guidance.
                                showStopConfirmation = true
                            } label: {
                                Image(systemName: "arrow.left")
                                    .font(.system(size: 19, weight: .semibold))
                                    .frame(width: 46, height: 46)
                                    .background(TanosiTheme.surface, in: Circle())
                            }
                            .accessibilityLabel("안내 종료")
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, max(geometry.safeAreaInsets.top, 48) + 12)
                    } else {
                    HStack(spacing: 8) {
                        Button { workspace.back() } label: {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 19, weight: .semibold))
                                .frame(width: 46, height: 46)
                                .background(TanosiTheme.surface, in: Circle())
                                .frame(height: 56)
                        }
                        .accessibilityLabel("뒤로")
                        Button {
                            searchRole = .destination
                            query = ""
                            places = []
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass")
                                Text("어디로 걸어갈까요?").lineLimit(1)
                                Spacer()
                            }
                            .font(.system(size: 17))
                            .foregroundStyle(TanosiTheme.muted)
                            .padding(.horizontal, 18)
                            .frame(height: 56)
                            .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                        }
                        .accessibilityLabel("해외 장소 검색")
.modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(18)))
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, max(geometry.safeAreaInsets.top, 48) + 12)
                    }

                    Spacer()
                    HStack(alignment: .bottom) {
                        Spacer()
                        Button {
                            aiHasOpened = true
                            aiSheetDetent = .medium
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
                        .accessibilityLabel("AI 질문")
                        .offset(x: 22)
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
                                        .fill(model.live.display == .connected
                                              ? TanosiTheme.highlight : Color(red: 0.61, green: 0.64, blue: 0.69))
                                        .frame(width: 15, height: 15)
                                        .overlay(Circle().stroke(.white, lineWidth: 3))
                                }
                                .frame(width: 54, height: 66)
                            }
                            .accessibilityLabel(model.live.display == .connected ? "AI 글래스 연결됨"
                                : model.live.display == .checking ? "AI 글래스 연결 확인 중" : "AI 글래스 연결 안 됨")
                            Button {
                                followsMapLocation = true
                                recenterRequest += 1
                                if currentPoint == nil { Task { await locate() } }
                            } label: {
                                WalkOnLocationTargetIcon()
                                    .frame(width: 40, height: 40)
                                    .background(followsMapLocation && currentPoint != nil
                                                ? TanosiTheme.primary : Color(red: 0.61, green: 0.64, blue: 0.69),
                                                in: RoundedRectangle(cornerRadius: 13))
                                    .shadow(color: .black.opacity(0.18), radius: 8, y: 5)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(followsMapLocation && currentPoint != nil
                                                ? "내 위치 추적 중" : "내 위치로 이동, 추적 꺼짐")
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)

                    if guidanceActive, travelMode == .walk, let walking = workspace.walking,
                       walking.phase == .running || walking.phase == .arriving {
                        guidanceFooter(walking)
                    } else if guidanceActive {
                        visualGuidanceFooter(availableHeight: geometry.size.height)
                    } else {
                        routePanel
                    }
                }
            }
            .foregroundStyle(TanosiTheme.text)
        }
        .ignoresSafeArea()
        .task {
            workspace.setMapAIOriginOverride(currentPoint)
            await locate()
            if workspace.navigationRouteConsented { ambientLocation.start() }
        }
        .onAppear(perform: prepareMapCredentials)
        .onChange(of: workspace.navigationRouteConsented) { _, allowed in
            if allowed { ambientLocation.start() }
            else { ambientLocation.stop() }
        }
        .onChange(of: workspace.mapAIRouteConfirmation?.id) { _, _ in
            guard let place = workspace.mapAIRouteConfirmation else { return }
            aiRouteConfirmationPlace = place
            workspace.clearMapAIRouteConfirmation()
        }
        .onChange(of: workspace.claudeOverseasDestination?.id, initial: true) { _, _ in
            // Claude chose a place abroad that cannot be walked to from here: show its route options.
            guard let place = workspace.claudeOverseasDestination else { return }
            workspace.clearClaudeOverseasDestination()
            // A new destination replaces guidance that is still running here.
            if guidanceActive { endGuidance() }
            chosenDestination = OverseasPlace(place)
            route = nil
            message = nil
            travelMode = .walk
            // The open sheet computes its route only when it appears, so compute it again for the new destination.
            if showRouteSheet { Task { await previewRoute() } } else { showRouteSheet = true }
        }
        .onChange(of: currentPoint, initial: true) { _, point in
            workspace.setMapAIOriginOverride(point)
        }
        .onChange(of: workspace.mapAIOriginOverride) { _, point in
            if !guidanceActive, let point { currentPoint = point }
        }
        .onChange(of: ambientLocation.point) { _, point in
            if !guidanceActive, let point { currentPoint = point }
        }
        .onDisappear {
            if searchRole != nil { return }
            location.cancel()
            ambientLocation.stop()
            visualTracker.stop()
            if travelMode != .walk { guidanceActive = false }
        }
        .onChange(of: workspace.walking?.lastFix?.point) { _, point in
            if guidanceActive, let point { currentPoint = point }
        }
        .onChange(of: workspace.walking?.phase) { _, phase in
            if phase == .finished { guidanceActive = false }
        }
        .systemAlert("안내를 종료하시겠습니까?", isPresented: $showStopConfirmation) {
            Button("계속 안내", role: .cancel) { }.tint(TanosiTheme.alertAction)
            Button("안내 종료", role: .destructive) {
                endGuidance()
            }.tint(.red)
        } message: {
            Text("현재 길 안내가 종료됩니다.")
        }
        .onChange(of: searchRole == nil) { _, closed in
            if closed { NotificationCenter.default.post(name: .featureGuideMenuClosed, object: AppFeature.overseasNavigation) }
        }
        .navigationDestination(item: $searchRole) { _ in
            searchPanel
                .navigationBarBackButtonHidden()
                .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showGlassesConnection) {
            GlassesConnectionSheet(model: model)
        }
        .sheet(item: $selectedMapPlace, onDismiss: {
            if openRouteAfterPlaceDismiss {
                openRouteAfterPlaceDismiss = false
                showRouteSheet = true
            }
        }) { place in
            OverseasPlaceSheet(place: place, openURL: openURL) { role, openRoute in
                if role == .origin { chosenOrigin = place }
                else { chosenDestination = place }
                openRouteAfterPlaceDismiss = openRoute
                selectedMapPlace = nil
                route = nil
                message = nil
                prefetchRoute()
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.hidden)
            .presentationBackground(.white)
        }
        .sheet(isPresented: $showRouteSheet, onDismiss: {
            if transitAfterRouteDismiss {
                transitAfterRouteDismiss = false
                showTransitDetails = true
            }
        }) {
            routeSheet
                .onAppear {
                    if FeatureGuideSession.current?.step == "route" {
                        NotificationCenter.default.post(name: .featureGuideMenuClosed,
                            object: AppFeature.overseasNavigation)
                    }
                }
                .modifier(FeatureGuideSheetSpotlight(route: .overseasNavigation, step: "mode"))
                .modifier(FeatureGuideSheetSpotlight(route: .overseasNavigation, step: "transit"))
                .modifier(FeatureGuideSheetSpotlight(route: .overseasNavigation, step: "start"))
                .presentationDetents([.height(470), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.white)
                .task { await previewRoute() }
        }
        .sheet(isPresented: $showTransitDetails) {
            if let route { transitDetailsSheet(route) }
        }
        .sheet(isPresented: $showAIQuestion, onDismiss: {
            guard let place = pendingAIRouteOptions else { return }
            pendingAIRouteOptions = nil
            chosenDestination = OverseasPlace(place)
            route = nil
            message = nil
            travelMode = .walk
            showRouteSheet = true
        }) {
            NavigationAIQuestionSheet(
                voice: voice, walking: nil, destination: chosenDestination?.candidate,
                question: $aiQuestion, sessionID: $aiSessionID, voiceSessionID: $aiVoiceSessionID,
                textInput: $aiTextInput, persistSession: $aiHasOpened, sheetDetent: $aiSheetDetent,
                routeConfirmationPlace: $aiRouteConfirmationPlace,
                startGuidance: { place in
                    pendingAIRouteOptions = place
                    showAIQuestion = false
                    return .init(failure: .confirmedInputRequired)
                },
                onGuidanceStarted: { showAIQuestion = false },
                preparePromisedDestination: { name in
                    guard workspace.navigationSearchConsented else { return }
                    let matches = try await workspace.resolveConversationDestinations(named: name)
                    guard matches.count == 1, let place = matches.first else { return }
                    aiRouteConfirmationPlace = place
                },
                openRouteOptions: { place in
                    pendingAIRouteOptions = place
                    aiRouteConfirmationPlace = nil
                    showAIQuestion = false
                }
            )
            .modifier(PerplexityConsentPresenter(consent: voice.deviceConfirmation.publicSearchConsent))
            .presentationDetents([.medium, .large], selection: $aiSheetDetent)
            .presentationDragIndicator(.hidden)
        }
        .systemAlert("해외 장소 정보", isPresented: $showMapPlaceConsent) {
            Button("동의하고 조회") {
                workspace.allowNavigationSearch()
                if let pendingMapPlace {
                    selectedMapPlace = pendingMapPlace
                    self.pendingMapPlace = nil
                }
            }
            Button("취소", role: .cancel) { pendingMapPlace = nil }
        } message: {
            Text("장소 이름 또는 Google 장소 ID를 타노시 서버와 Google Places에 전달합니다.")
        }
        .systemAlert("Google 지도 표시 확인", isPresented: $showMapHelp) {
            Button("확인", role: .cancel) {}
        } message: {
            Text("지도가 빈 화면이면 Google Cloud에서 Maps SDK for iOS 활성화, 결제 계정, iOS 키의 번들 ID 제한을 확인해 주세요.")
        }
        }
    }

    private var searchPanel: some View {
        ZStack(alignment: .topLeading) {
            Color.white.ignoresSafeArea().onTapGesture { searchFocused = false }
            VStack(spacing: 0) {
            HStack {
                Button { searchRole = nil; searchFocused = false } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 23, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("검색 닫기")
                Spacer()
                Text(searchRole == .origin ? "출발지 검색" : "장소 검색")
                    .font(.system(size: 22, weight: .medium))
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            HStack(spacing: 16) {
                Image(systemName: "magnifyingglass")
                TextField("건물·장소·주소 검색", text: $query)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }
                    .textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button { query = ""; places = []; message = nil } label: {
                        Image(systemName: "xmark")
                    }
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
            if loading { ProgressView("검색하고 있어요") }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if searchRole == .origin, currentPoint != nil {
                Button {
                    chosenOrigin = nil
                    searchRole = nil
                    places = []
                    route = nil
                } label: {
                    Label("현재 위치", systemImage: "location.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                }
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(places) { place in
                        Button { choose(place) } label: {
                            HStack(spacing: 20) {
                                OverseasDestinationPin().frame(width: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(place.name).font(.system(size: 17))
                                    Text(place.address).font(.system(size: 14)).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 16)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white)
        .onAppear { searchFocused = true }
        .task(id: query) {
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                activeSearchRequest = nil
                loading = false
                places = []
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await search()
        }
        .systemAlert("해외 장소 검색", isPresented: $showSearchConsent) {
            Button("동의하고 검색") {
                workspace.allowNavigationSearch()
                Task { await search() }
            }
            Button("취소", role: .cancel) {
                NotificationCenter.default.post(name: .featureGuideMenuClosed, object: AppFeature.overseasNavigation)
            }
        } message: {
            Text("검색어를 타노시 서버와 Google Places에 전달합니다.")
        }
    }

    private var routePanel: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    searchRole = .origin
                    query = ""
                    places = []
                } label: {
                    Label {
                        Text(chosenOrigin?.name ?? "출발지 선택")
                    } icon: {
                        Circle().stroke(Color(red: 0.15, green: 0.73, blue: 0.47), lineWidth: 2.5)
                            .frame(width: 16, height: 16)
                    }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("출발지 선택")
                Button {
                    let previousOrigin = chosenOrigin
                    chosenOrigin = chosenDestination
                    chosenDestination = previousOrigin
                    route = nil
                    prefetchRoute()
                } label: {
                    Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44)
                }
                .disabled(chosenDestination == nil)
                .accessibilityLabel("출발지와 도착지 바꾸기")
            }
            Divider()
            Button {
                searchRole = .destination
                query = ""
                places = []
            } label: {
                HStack(spacing: 8) {
                    OverseasDestinationPin()
                    Text(chosenDestination?.name ?? "도착지 선택")
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 52)
            }
            .accessibilityLabel("도착지 선택")
            if chosenDestination != nil {
                Button {
                    showRouteSheet = true
                    NotificationCenter.default.post(name: .featureGuideAction,
                        object: FeatureGuideTap(route: .overseasNavigation, step: "route"))
                } label: {
                    Label("경로", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .background(Color(red: 0.02, green: 0.49, blue: 0.56), in: Capsule())
                .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(23), step: "route"))
                .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(23), step: "mode"))
                .padding(.top, 12)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 16))
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
    }

    private var routeSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("경로").font(.title2.bold())
                Text("\(chosenOrigin?.name ?? "내 위치") → \(chosenDestination?.name ?? "도착지")")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text("도보는 국내 길 안내와 같은 방식입니다. 대중교통을 선택하면 노선과 환승 정보를 볼 수 있어요.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(OverseasTravelMode.allCases) { mode in
                        Button {
                            NotificationCenter.default.post(name: .featureGuideAction,
                                object: FeatureGuideTap(route: .overseasNavigation, step: "mode"))
                            guard travelMode != mode else { return }
                            travelMode = mode
                            route = nil
                            message = nil
                            Task { await previewRoute() }
                        } label: {
                            Label(mode.title, systemImage: mode.icon)
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 42)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(travelMode == mode ? .white : TanosiTheme.text)
                        .background(travelMode == mode ? TanosiTheme.primary : Color(.systemGray6), in: Capsule())
                        .disabled(loading)
                    }
                }
                .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(21), step: "mode"))
                if loading {
                    VStack(alignment: .leading, spacing: 12) {
                        RoundedRectangle(cornerRadius: 8).fill(Color(.systemGray5)).frame(width: 170, height: 27)
                        RoundedRectangle(cornerRadius: 8).fill(Color(.systemGray5)).frame(width: 220, height: 18)
                        RoundedRectangle(cornerRadius: 8).fill(Color(.systemGray5)).frame(width: 260, height: 18)
                        RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray5)).frame(height: 56)
                    }
                    .accessibilityLabel("경로를 찾는 중")
                } else if let route, let chosenDestination {
                    Text("\(route.minutes)분 · \(Double(route.distanceMeters) / 1000, specifier: "%.1f")km")
                        .font(.system(size: 24, weight: .bold))
                    Text("정확한 거리 \(formattedDistance(route.distanceMeters))")
                        .foregroundStyle(.secondary)
                    if travelMode == .walk {
                        let crossings = route.guidanceSteps.filter { $0.isCrosswalk }
                        Text("\(route.provider == "Google" ? "Google" : "Kakao") 도보 경로 · 주의 지점 \(crossings.count)곳")
                        if !crossings.isEmpty { Text("횡단보도").foregroundStyle(.secondary) }
                    }
                    if route.paths.isEmpty {
                        Text("제공된 경로선이 없어 지도에는 표시하지 않았어요.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(route.provider == "Kakao" ? "국내 \(travelMode.title) 경로 · Kakao" : "Powered by Google")
                        .font(.caption).foregroundStyle(.secondary)
                    if travelMode == .transit {
                        Text("경로를 눌러 노선과 승차·하차 정류장을 자세히 확인하세요.")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(TanosiTheme.text)
                        ForEach(Array((transitAlternatives.isEmpty ? [route] : transitAlternatives).enumerated()), id: \.element.id) { index, option in
                            let hasTransitLeg = option.transitSections.contains { $0.lineName != nil }
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    self.route = option
                                    transitAfterRouteDismiss = true
                                    showRouteSheet = false
                                    NotificationCenter.default.post(name: .featureGuideAction,
                                        object: FeatureGuideTap(route: .overseasNavigation, step: "transit"))
                                } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack(spacing: 8) {
                                            if hasTransitLeg {
                                                Image(systemName: "bus.fill").foregroundStyle(transitColor(index))
                                            }
                                            Text(option.transitSections.compactMap(\.lineName).joined(separator: " → ").isEmpty
                                                 ? "도보" : option.transitSections.compactMap(\.lineName).joined(separator: " → "))
                                                .font(.headline).lineLimit(1)
                                                .foregroundStyle(transitColor(index))
                                            Spacer(minLength: 4)
                                                Text("\(option.minutes)분 · \(formattedDistance(option.distanceMeters))")
                                                .font(.system(size: 16, weight: .bold))
                                                .foregroundStyle(.primary)
                                        }
                                        VStack(alignment: .leading, spacing: 0) {
                                            ForEach(Array(option.transitSections.enumerated()), id: \.element.id) { sectionIndex, section in
                                                let sectionColor = section.lineName == nil ? Color.gray : transitColor(index + sectionIndex)
                                                HStack(alignment: .top, spacing: 12) {
                                                    Image(systemName: section.lineName == nil ? "figure.walk" : "bus.fill")
                                                        .font(.system(size: 15, weight: .bold))
                                                        .foregroundStyle(.white)
                                                        .frame(width: 32, height: 32)
                                                        .background(sectionColor, in: Circle())
                                                    VStack(alignment: .leading, spacing: 5) {
                                                        if let lineName = section.lineName {
                                                            Text(lineName)
                                                                .font(.headline.bold())
                                                                .foregroundStyle(sectionColor)
                                                            (Text(section.departure ?? "승차 정류장") + Text(" 승차").bold())
                                                                .font(.system(size: 16)).foregroundStyle(.primary)
                                                            if let stops = section.stopCount {
                                                                Text("\(stops)개 정류장 · \(section.minutes)분 이동")
                                                                    .font(.subheadline).foregroundStyle(.secondary)
                                                            }
                                                            (Text(section.arrival ?? "하차 정류장") + Text(" 하차").bold())
                                                                .font(.system(size: 16)).foregroundStyle(.primary)
                                                        } else {
                                                            Text("도보 \(section.minutes)분")
                                                                .font(.system(size: 16, weight: .medium))
                                                                .foregroundStyle(.secondary)
                                                        }
                                                    }
                                                    .padding(.top, section.lineName == nil ? 6 : 0)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                }
                                                .padding(.bottom, sectionIndex < option.transitSections.count - 1 ? 16 : 0)
                                                .background(alignment: .topLeading) {
                                                    if sectionIndex < option.transitSections.count - 1 {
                                                        GeometryReader { geometry in
                                                            Rectangle()
                                                                .fill(sectionColor.opacity(0.3))
                                                                .frame(width: 3, height: geometry.size.height)
                                                                .offset(x: 14.5, y: 16)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 12)
                                    }
                                }
                                .buttonStyle(.plain)
                                .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(16), step: "transit"))
                                Button {
                                    self.route = option
                                    NotificationCenter.default.post(name: .featureGuideAction,
                                        object: FeatureGuideTap(route: .overseasNavigation, step: "transit"))
                                    startInAppGuidance(route: option, destination: chosenDestination)
                                } label: {
                                    Label("바로 안내 시작", systemImage: hasTransitLeg ? "bus.fill" : "figure.walk")
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .contentShape(RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.blue)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(.systemGray4), lineWidth: 1))
                                .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(14), step: "start"))
                                .disabled(option.paths.isEmpty)
                            }
                            .padding(.vertical, 16)
                            if index < (transitAlternatives.isEmpty ? 1 : transitAlternatives.count) - 1 {
                                Rectangle().fill(Color(.systemGray6)).frame(height: 12)
                            }
                        }
                    } else {
                        Button { startInAppGuidance(route: route, destination: chosenDestination) } label: {
                            Label("안내 시작", systemImage: travelMode.icon)
                                .font(.system(size: 17, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .contentShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(16), step: "start"))
                        .foregroundStyle(.white)
                        .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 16))
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                } else if let message {
                    Text(message).font(.subheadline).foregroundStyle(.secondary)
                    if travelMode == .transit, let url = googleTransitDirectionsURL {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Google 지도에서 대중교통 경로 보기", systemImage: "arrow.up.right.square")
                        }
                    }
                    Button("경로 다시 찾기") { Task { await previewRoute() } }
                }
            }
            .padding(22)
        }
        .background(.white)
        .systemAlert("해외 경로 찾기", isPresented: $showRouteConsent) {
            Button("동의하고 경로 찾기") {
                workspace.allowNavigationRoutes()
                Task { await previewRoute() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("출발지와 도착지 좌표를 타노시 서버와 Google Routes에 전달합니다.")
        }
    }

    private func routeColorSeed(for route: OverseasRoute) -> Int {
        let alternatives = transitAlternatives.isEmpty ? [route] : transitAlternatives
        return alternatives.firstIndex(where: { $0.id == route.id }) ?? 0
    }

    private func transitColor(_ index: Int) -> Color {
        [.orange, .green, .blue, .purple, .pink][index % 5]
    }

    private func formattedDistance(_ meters: Int) -> String {
        meters >= 1_000 ? String(format: "%.1fkm", Double(meters) / 1_000) : "\(meters)m"
    }

    private static func isJapanCoordinate(_ point: NavigationPoint) -> Bool {
        let latitude = point.latitude
        let longitude = point.longitude
        // shortcut: Approximate Japan land-region bounds; replace with offline country polygons if precise border detection is needed.
        return (24.0...27.0).contains(latitude) && (122.7...131.5).contains(longitude)
            || (30.8...34.3).contains(latitude) && (129.2...132.1).contains(longitude)
            || (33.8...41.6).contains(latitude) && (130.3...141.1).contains(longitude)
            || (41.3...45.7).contains(latitude) && (139.2...145.9).contains(longitude)
            || (24.2...27.7).contains(latitude) && (141.8...142.5).contains(longitude)
            || (34.1...34.7).contains(latitude) && (129.0...129.7).contains(longitude)
    }

    private enum RouteCountry { case domestic, outsideDomestic, unknown }

    private func routeCountry(origin: NavigationPoint, destination: NavigationPoint) async -> RouteCountry {
        async let originCode = countryCode(at: origin)
        async let destinationCode = countryCode(at: destination)
        guard let originCode = await originCode, let destinationCode = await destinationCode else { return .unknown }
        return originCode == "KR" && destinationCode == "KR" ? .domestic : .outsideDomestic
    }

    private func countryCode(at point: NavigationPoint) async -> String? {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        return placemarks?.first?.isoCountryCode?.uppercased()
    }

    private var googleTransitDirectionsURL: URL? {
        guard let origin = chosenOrigin?.point ?? currentPoint,
              let destination = chosenDestination else { return nil }
        var components = URLComponents(string: "https://www.google.com/maps/dir/")
        components?.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "origin", value: "\(origin.latitude),\(origin.longitude)"),
            URLQueryItem(name: "destination", value: "\(destination.latitude),\(destination.longitude)"),
            URLQueryItem(name: "travelmode", value: "transit"),
        ]
        return components?.url
    }

    private func transitDetailsSheet(_ route: OverseasRoute) -> some View {
        VStack(spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("\(route.minutes)분", systemImage: "tram.fill")
                        .font(.system(size: 22, weight: .bold))
                    Spacer()
                    Button { showTransitDetails = false } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("교통정보 닫기")
                }
                Text("\(chosenOrigin?.name ?? "내 위치") → \(chosenDestination?.name ?? "도착지")")
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(Array(route.transitSections.enumerated().filter { $0.element.lineName != nil }), id: \.element.id) { index, section in
                        Text(section.lineName ?? "")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(transitColor(routeColorSeed(for: route) + index), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                if let arrival = route.transitSections.compactMap(\.arrivalTime).last {
                    Text("\(arrival) 도착 예정")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Divider()
                if route.transitSections.isEmpty {
                    Text("이 경로에는 노선·정류장 상세 정보가 제공되지 않았어요.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(route.transitSections.enumerated()), id: \.element.id) { index, section in
                    Group {
                    if let lineName = section.lineName {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 4) {
                                Image(systemName: "bus.fill")
                                    .font(.headline).foregroundStyle(transitColor(routeColorSeed(for: route) + index))
                                Capsule().fill(transitColor(routeColorSeed(for: route) + index)).frame(width: 5, height: 96)
                                Circle().fill(transitColor(routeColorSeed(for: route) + index)).frame(width: 12, height: 12)
                            }
                            .frame(width: 28)
                            VStack(alignment: .leading, spacing: 10) {
                                Text(section.departure ?? "승차 정류장")
                                    .font(.headline)
                                Text("\(lineName)\(section.headsign.map { " · \($0) 방면" } ?? "")")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(transitColor(routeColorSeed(for: route) + index))
                                if let departureTime = section.departureTime {
                                    Text("\(departureTime) 출발").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Text("\(section.stopCount.map { "\($0)개 정류장 · " } ?? "")\(section.minutes)분 이동")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Text(section.arrival ?? "하차 정류장")
                                    .font(.headline)
                                if let arrivalTime = section.arrivalTime {
                                    Text("\(arrivalTime) 도착").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Label("도보 \(section.minutes)분", systemImage: "figure.walk")
                            .font(.headline)
                            .foregroundStyle(TanosiTheme.text)
                    }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }
                Text("출발·도착 시각은 Google 경로 응답의 예정 정보입니다. 실제 운행은 현장 안내를 확인해 주세요.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("노선과 승차·하차 정류장을 확인했다면 아래 안내 시작을 누르세요.")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TanosiTheme.text)
            }
            .padding(20)
        }
        if let chosenDestination {
            Button {
                showTransitDetails = false
                startInAppGuidance(route: route, destination: chosenDestination)
            } label: {
                Label("안내 시작", systemImage: "tram.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 16))
            .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(16), step: "start"))
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
        }
        }
        .presentationDetents([.large])
        .presentationBackground(.white)
        .modifier(FeatureGuideSheetSpotlight(route: .overseasNavigation, step: "start"))
    }

    private func locate() async {
        do {
            currentPoint = try await location.currentPoint()
        } catch is CancellationError {
        } catch {
            message = "현재 위치를 확인할 수 없어요. 위치 권한을 확인해 주세요."
        }
    }

    private func prepareMapCredentials() {
        Auth.auth().currentUser?.getIDToken { _, _ in }
        AppCheck.appCheck().token(forcingRefresh: false) { _, _ in }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf16.count <= 120 else { return }
        guard workspace.navigationSearchConsented else { showSearchConsent = true; return }
        let requestID = UUID()
        activeSearchRequest = requestID
        loading = true
        message = nil
        places = []
        defer { if activeSearchRequest == requestID { loading = false } }
        do {
            let result = try await Functions.functions(region: "asia-northeast3")
                .httpsCallable("googleWalking").call(["operation": "search", "query": term])
            guard activeSearchRequest == requestID, query.trimmingCharacters(in: .whitespacesAndNewlines) == term,
                  searchRole != nil, !Task.isCancelled else { return }
            let data = result.data as? [String: Any] ?? [:]
            places = (data["places"] as? [[String: Any]] ?? []).compactMap(OverseasPlace.init)
            if places.isEmpty { message = "검색 결과가 없어요. 다른 이름이나 주소로 검색해 주세요." }
        } catch {
            if activeSearchRequest == requestID, !Task.isCancelled {
                message = "장소 검색에 실패했어요. 네트워크와 Google Places 설정을 확인해 주세요."
            }
        }
    }

    private func choose(_ place: OverseasPlace) {
        if searchRole == .origin { chosenOrigin = place }
        else { chosenDestination = place }
        searchRole = nil
        places = []
        route = nil
        message = nil
        prefetchRoute()
    }

    private func prefetchRoute() {
        guard workspace.navigationRouteConsented, chosenDestination != nil,
              chosenOrigin != nil || currentPoint != nil else { return }
        Task { await previewRoute() }
    }

    private func selectMapPlace(_ placeID: String, _ name: String, _ coordinate: CLLocationCoordinate2D) {
        guard (try? NavigationPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)) != nil else { return }
        let place = OverseasPlace(
            id: placeID,
            name: name, address: "",
            latitude: coordinate.latitude, longitude: coordinate.longitude
        )
        if workspace.navigationSearchConsented { selectedMapPlace = place }
        else { pendingMapPlace = place; showMapPlaceConsent = true }
    }

    private func previewRoute() async {
        guard let destination = chosenDestination else { return }
        guard route == nil else { return }
        guard workspace.navigationRouteConsented else { showRouteConsent = true; return }
        guard let origin = chosenOrigin?.point ?? currentPoint else {
            message = "출발지를 선택하거나 현재 위치를 확인해 주세요."
            return
        }
        guard !loading else { return }
        loading = true
        message = nil
        defer { loading = false }
        let requestedMode = travelMode
        if requestedMode == .walk {
            guard let destinationPoint = destination.point else {
                message = "도착지 좌표를 확인하지 못했어요. 도착지를 다시 선택해 주세요."
                return
            }
            switch await routeCountry(origin: origin, destination: destinationPoint) {
            case .domestic:
                do {
                    guard chosenDestination?.id == destination.id,
                          (chosenOrigin?.point ?? currentPoint) == origin,
                          travelMode == requestedMode else { return }
                    guard let domestic = try await workspace.domesticRoute(
                        origin: origin, destination: destination.candidate, mode: .walk
                    ) else {
                        message = "카카오 국내 도보 경로를 찾지 못했어요. 출발지와 도착지를 확인해 주세요."
                        return
                    }
                    guard chosenDestination?.id == destination.id,
                          (chosenOrigin?.point ?? currentPoint) == origin,
                          travelMode == requestedMode else { return }
                    let kakaoRoute = OverseasRoute(domestic)
                    guard !kakaoRoute.paths.isEmpty else {
                        message = "카카오 국내 도보 경로에 안내할 경로선이 없어요. 경로를 다시 찾아 주세요."
                        return
                    }
                    route = kakaoRoute
                    transitAlternatives = []
                    return
                } catch {
                    message = "카카오 국내 도보 경로를 확인하지 못했어요. 네트워크와 경로 안내 동의를 확인해 주세요."
                    return
                }
            case .unknown:
                message = "출발지와 도착지의 국가를 확인하지 못했어요. 위치와 네트워크를 확인한 뒤 다시 시도해 주세요."
                return
            case .outsideDomestic:
                break
            }
        }
        if requestedMode == .transit,
           Self.isJapanCoordinate(origin) || destination.point.map(Self.isJapanCoordinate) == true {
            message = "일본 대중교통 길찾기는 Google Maps에서 안내해요."
            return
        }
        do {
            let callable = Functions.functions(region: "asia-northeast3").httpsCallable("googleWalking")
            callable.timeoutInterval = 20
            let result = try await callable.call([
                    "operation": "route",
                    "mode": requestedMode.rawValue,
                    "originLatitude": origin.latitude, "originLongitude": origin.longitude,
                    "destinationLatitude": destination.latitude, "destinationLongitude": destination.longitude,
                ])
            guard chosenDestination?.id == destination.id,
                  (chosenOrigin?.point ?? currentPoint) == origin,
                  travelMode == requestedMode else { return }
            let data = result.data as? [String: Any] ?? [:]
            let parsedCandidates = (data["routes"] as? [[String: Any]] ?? [])
                .compactMap { OverseasRoute($0, mode: requestedMode) }
            transitAlternatives = requestedMode == .transit ? parsedCandidates : []
            route = requestedMode == .transit
                ? parsedCandidates.first(where: { !$0.paths.isEmpty }) ?? parsedCandidates.first
                : parsedCandidates.first
            if requestedMode == .walk && route?.paths.isEmpty == true { route = nil }
            if route == nil, message == nil {
                message = requestedMode == .walk
                    ? "Google 도보 경로를 찾지 못했어요. 출발지와 도착지를 확인해 주세요."
                    : "이 목적지까지의 \(travelMode.title) 경로를 찾지 못했어요."
            }
        } catch {
            message = requestedMode == .walk
                ? "Google 도보 경로를 확인하지 못했어요. 네트워크 상태를 확인해 주세요."
                : "Google 경로를 확인하지 못했어요. 네트워크와 Google Routes 설정을 확인해 주세요."
        }
    }

    private func startInAppGuidance(route: OverseasRoute, destination: OverseasPlace) {
        guard !route.paths.isEmpty else {
            message = "경로선이 없어 안내를 시작할 수 없어요. 경로를 다시 찾아 주세요."
            return
        }
        if travelMode == .walk {
            guard let walkingRoute = route.walkingRoute(destination: destination.candidate),
                  workspace.startOverseasWalking(route: walkingRoute,
                    destination: destination.candidate, origin: chosenOrigin?.point ?? currentPoint) else {
                message = "도보 안내를 시작하지 못했어요. 위치 권한과 경로를 확인해 주세요."
                return
            }
        } else {
            do {
                try visualTracker.start(mode: travelMode) { point, heading in
                    currentPoint = point
                    visualHeadingDegrees = heading
                    let progress = route.progress(at: point)
                    visualRemaining = progress.remaining
                    visualInstruction = progress.instruction
                    activeTransitSectionID = route.transitSections.min {
                        $0.distance(to: point) < $1.distance(to: point)
                    }?.id
                } onFailure: {
                    guidanceActive = false
                    message = "위치 갱신이 중단됐어요. 위치 권한을 확인해 주세요."
                }
                visualRemaining = route.distanceMeters
                visualInstruction = route.guidanceSteps.first?.text ?? "경로를 따라 이동하세요"
                activeTransitSectionID = route.transitSections.first?.id
            } catch {
                message = "현재 위치를 확인할 수 없어 안내를 시작하지 못했어요."
                return
            }
        }
        showRouteSheet = false
        followsMapLocation = true
        recenterRequest += 1
        guidanceActive = true
        transitSheetLevel = .medium
        transitSheetDragTranslation = 0
        NotificationCenter.default.post(name: .featureGuideAction,
            object: FeatureGuideTap(route: .overseasNavigation, step: "start"))
    }

    private func endGuidance() {
        currentPoint = workspace.walking?.displayPoint ?? ambientLocation.point ?? currentPoint
        visualTracker.stop()
        if travelMode == .walk { workspace.endWalkingNavigation() }
        guidanceActive = false
        transitSheetLevel = .medium
        transitSheetDragTranslation = 0
        showTransitDetails = false
        route = nil
        transitAlternatives = []
        chosenOrigin = nil
        chosenDestination = nil
        visualRemaining = nil
        activeTransitSectionID = nil
        visualHeadingDegrees = nil
        message = nil
        followsMapLocation = true
        recenterRequest += 1
        Task { await locate() }
        NotificationCenter.default.post(name: .featureGuideAction,
            object: FeatureGuideTap(route: .overseasNavigation, step: "end"))
    }

    private func guidanceHeader(_ walking: WalkingGuidanceSession) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { showStopConfirmation = true } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("안내 나가기")
                Text(chosenOrigin?.name ?? "현재 위치").lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right")
                Text(chosenDestination?.name ?? "도착지").lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 13, weight: .medium))
            Divider().overlay(.white.opacity(0.3))
            HStack(spacing: 10) {
                Image(systemName: walking.guidance.stepIndex.flatMap { index in
                    walking.route.steps.indices.contains(index) ? walking.route.steps[index].guidance : nil
                }.map { WalkOnManeuver(guidance: $0) == .crosswalk ? "figure.walk" : "arrow.up" } ?? "arrow.up")
                    .font(.system(size: 30, weight: .bold)).frame(width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(walking.guidance.instruction ?? "경로를 따라 이동하세요")
                        .font(.system(size: 18, weight: .bold)).lineLimit(2)
                    if let distance = walking.guidance.nextInstructionDistanceMeters {
                        Text("다음 안내까지 \(distance)m").font(.system(size: 13))
                    } else {
                        Text("다음 안내 거리 확인 중").font(.system(size: 13))
                    }
                    Text(chosenDestination?.name ?? "도착지").font(.system(size: 13)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { walking.repeatInstruction() } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 18)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("안내 다시 듣기")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
    }

    private func guidanceFooter(_ walking: WalkingGuidanceSession) -> some View {
        let remaining = walking.guidance.remainingDistanceMeters ?? walking.route.totalDistanceMeters
        let minutes = max(1, Int(ceil(Double(remaining) / Double(max(1, walking.route.totalDistanceMeters)) * Double(walking.route.totalTimeSeconds) / 60)))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(minutes)분 | \(remaining)m").font(.system(size: 18, weight: .bold))
                Text("| \(Date().addingTimeInterval(TimeInterval(minutes * 60)), format: .dateTime.hour().minute()) 도착")
                    .font(.system(size: 15))
            }
            GeometryReader { geometry in
                let progress = max(0, min(1, 1 - Double(remaining) / Double(max(1, walking.route.totalDistanceMeters))))
                Capsule().fill(TanosiTheme.primary).frame(height: 5).frame(maxHeight: .infinity)
                Image(systemName: "play.fill")
                    .font(.system(size: 8)).foregroundStyle(TanosiTheme.primary)
                    .frame(width: 20, height: 20)
                    .background(.white, in: Circle())
                    .overlay(Circle().stroke(TanosiTheme.primary, lineWidth: 2))
                    .offset(x: max(0, (geometry.size.width - 20) * progress))
            }
            .frame(height: 20)
            HStack {
                Button { walking.setMuted(!walking.muted) } label: {
                    Image(systemName: walking.muted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 23)).frame(width: 44, height: 44)
                }
                .accessibilityLabel(walking.muted ? "음성 켜기" : "음성 끄기")
                Spacer()
                Button("종료") { showStopConfirmation = true }
                    .font(.system(size: 14)).frame(width: 62, height: 36)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.gray, lineWidth: 1))
                    .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(12), step: "end"))
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 20)
        .background(.white, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
    }

    private var visualGuidanceHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: travelMode.icon).font(.title2)
            Text(visualInstruction).font(.headline).lineLimit(2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(TanosiTheme.primary, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 16)
    }

    private func visualGuidanceFooter(availableHeight: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 12) {
        if travelMode == .transit, let route {
            let busSections = Array(route.transitSections.enumerated()
                .filter { $0.element.lineName != nil }
                .prefix(2))
            HStack(spacing: 0) {
                Color.clear.frame(width: 44, height: 44)
                Capsule()
                    .fill(Color(.systemGray3))
                    .frame(width: 38, height: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .gesture(transitSheetDragGesture)
                Button("종료") { showStopConfirmation = true }
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(12), step: "end"))
            }
            HStack(spacing: 8) {
                Text("안내 중")
                    .font(.subheadline.bold())
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .overlay(Capsule().stroke(.blue, lineWidth: 1))
                ForEach(busSections, id: \.element.id) { index, section in
                    Label(section.lineName ?? "", systemImage: "bus.fill")
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(transitColor(routeColorSeed(for: route) + index), in: Capsule())
                }
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text((route.transitSections.first { $0.id == activeTransitSectionID }?.lineName == nil && activeTransitSectionID != nil)
                         ? "도보 안내" : "대중교통 · \(route.minutes)분")
                        .font(.title2.bold())
                    Text("약 \(formattedDistance(visualRemaining ?? route.distanceMeters)) 남음")
                        .font(.headline)
                    Text(chosenDestination?.name ?? "도착지")
                        .font(.subheadline).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(route.transitSections.enumerated()), id: \.element.id) { index, section in
                        let sectionColor = section.lineName == nil ? Color.blue : transitColor(routeColorSeed(for: route) + index)
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: section.lineName == nil ? "figure.walk" : "bus.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(sectionColor, in: Circle())
                            VStack(alignment: .leading, spacing: 7) {
                                Text(section.lineName.map { "\($0) 탑승" } ?? "도보 \(section.minutes)분")
                                    .font(.headline.bold())
                                    .foregroundStyle(sectionColor)
                                if let departure = section.departure {
                                    (Text(departure) + Text(" 승차").bold() + Text(section.departureTime.map { " · \($0)" } ?? ""))
                                        .font(.subheadline).foregroundStyle(.primary)
                                }
                                if let stops = section.stopCount {
                                    Text("\(stops)개 정류장 · \(section.minutes)분 이동")
                                        .font(.subheadline).foregroundStyle(.primary)
                                }
                                if let arrival = section.arrival {
                                    (Text(arrival) + Text(" 하차").bold() + Text(section.arrivalTime.map { " · \($0)" } ?? ""))
                                        .font(.subheadline).foregroundStyle(.primary)
                                }
                            }
                            .padding(.top, section.lineName == nil ? 6 : 0)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .background(alignment: .topLeading) {
                            if index < route.transitSections.count - 1 {
                                GeometryReader { geometry in
                                    Rectangle()
                                        .fill(sectionColor.opacity(0.3))
                                        .frame(width: 3, height: geometry.size.height)
                                        .offset(x: 15.5, y: 25)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 48)
            }
            .frame(maxHeight: .infinity)
            .scrollIndicators(.visible)
        } else {
            HStack(alignment: .top) {
                VStack(alignment: .leading) {
                    Text("약 \(formattedDistance(visualRemaining ?? route?.distanceMeters ?? 0)) 남음").font(.headline)
                    Text(chosenDestination?.name ?? "도착지").font(.subheadline).lineLimit(1)
                }
                Spacer()
                Button("종료") { showStopConfirmation = true }
                    .frame(minWidth: 44, minHeight: 44)
                    .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(12), step: "end"))
            }
        }
    }
    .padding(.horizontal, 20)
    .padding(.top, 8)
    .padding(.bottom, 20)
    .frame(height: travelMode == .transit
        ? min(TransitSheetLevel.expanded.height(availableHeight),
              max(TransitSheetLevel.minimized.height(availableHeight),
                  transitSheetLevel.height(availableHeight) - transitSheetDragTranslation))
        : nil, alignment: .top)
    // The smallest level is shorter than the content, so cut off what does not fit.
    .clipped()
    .background(.white, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
}

private var transitSheetDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                transitSheetDragTranslation = value.translation.height
            }
            .onEnded { value in
                guard abs(value.translation.height) > abs(value.translation.width) else {
                    transitSheetDragTranslation = 0
                    return
                }
                let moved = value.translation.height
                let projected = value.predictedEndTranslation.height
                withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                    if abs(moved) >= 10 || abs(projected) >= 24 {
                        // Dragging up opens the sheet one level; dragging down closes it one level.
                        let next = transitSheetLevel.rawValue + (moved < 0 ? 1 : -1)
                        transitSheetLevel = TransitSheetLevel(rawValue: min(2, max(0, next))) ?? .medium
                    }
                    transitSheetDragTranslation = 0
                }
            }
    }
}
