import SwiftUI
import Combine
import PhotosUI
import FirebaseFunctions
import FirebaseAuth
import Photos
import TanosiCore

enum GlassesCameraEvent: Sendable {
    case shutterPressed
    case shutterFinished(UInt32)
    case videoRecordingChanged(Bool)
    case photo(Data)
    case invalidImage
    case connectionLost
}

enum FeatureNavigationTransition: Equatable {
    case forward
    case backward
    case tab

    var animation: Animation {
        switch self {
        case .forward, .backward: return .easeOut(duration: 0.16)
        case .tab: return .easeOut(duration: 0.12)
        }
    }

    var anyTransition: AnyTransition {
        switch self {
        case .forward:
            return .asymmetric(
                insertion: .identity,
                removal: .opacity
            )
        case .backward:
            return .asymmetric(
                insertion: .identity,
                removal: .opacity
            )
        case .tab:
            return .opacity
        }
    }
}

@MainActor enum GoogleMapPlaces {
    static func search(_ query: String, near origin: NavigationPoint? = nil,
                       restrictionRadiusMeters: Int? = nil) async throws -> [PlaceCandidate] {
        var data: [String: Any] = ["operation": "search", "query": query]
        if let origin {
            data["originLatitude"] = origin.latitude
            data["originLongitude"] = origin.longitude
        }
        if let restrictionRadiusMeters { data["restrictionRadiusMeters"] = restrictionRadiusMeters }
        let result = try await Functions.functions(region: "asia-northeast3")
            .httpsCallable("googleWalking").call(data)
        let response = result.data as? [String: Any] ?? [:]
        return (response["places"] as? [[String: Any]] ?? []).compactMap { value in
            guard let id = value["id"] as? String,
                  let name = (value["displayName"] as? [String: Any])?["text"] as? String,
                  let location = value["location"] as? [String: Any],
                  let latitude = location["latitude"] as? Double,
                  let longitude = location["longitude"] as? Double,
                  (try? NavigationPoint(latitude: latitude, longitude: longitude)) != nil else { return nil }
            return PlaceCandidate(id: id, name: name, address: value["formattedAddress"] as? String ?? "",
                                  latitude: latitude, longitude: longitude,
                                  category: (value["primaryTypeDisplayName"] as? [String: Any])?["text"] as? String ?? "")
        }
    }

    static func details(_ placeID: String) async throws -> String {
        let result = try await Functions.functions(region: "asia-northeast3")
            .httpsCallable("googleWalking").call(["operation": "details", "placeID": placeID])
        let value = result.data as? [String: Any] ?? [:]
        let reviews = (value["reviews"] as? [[String: Any]] ?? []).prefix(5).map { review in
            let author = review["authorAttribution"] as? [String: Any] ?? [:]
            let text = review["text"] as? [String: Any] ?? [:]
            return ["author": author["displayName"] as? String ?? "",
                    "rating": review["rating"] as? Double ?? 0,
                    "text": text["text"] as? String ?? "",
                    "publishTime": review["publishTime"] as? String ?? ""] as [String: Any]
        }
        let safe: [String: Any] = [
            "name": (value["displayName"] as? [String: Any])?["text"] as? String ?? "",
            "address": value["formattedAddress"] as? String ?? "",
            "rating": value["rating"] as Any? ?? NSNull(),
            "reviewCount": value["userRatingCount"] as Any? ?? NSNull(),
            "reviews": reviews,
            "website": value["websiteUri"] as? String ?? "",
            "phone": value["nationalPhoneNumber"] as? String ?? "",
            "priceLevel": value["priceLevel"] as? String ?? ""]
        let json = try JSONSerialization.data(withJSONObject: safe, options: [.sortedKeys])
        return String(decoding: json, as: UTF8.self)
    }
}

/// Application-level state survives tab changes. Hardware remains owned by
/// AppModel; persisted content is owned by LibraryRepository, not a screen.
@MainActor final class FeatureWorkspace: ObservableObject {
    var onAudioFeatureOpening: (@MainActor (AppFeature) -> Void)?
    let personalization: PhoneHermesPersonalization
    let conversationMemory: ConversationMemory
    let mapConversationMemory: ConversationMemory
    let conversationStateStore: RollingConversationStateStore
    let conversationStateUpdater: RollingConversationStateUpdater
    @Published private(set) var navigation = AppNavigation()
    @Published private(set) var navigationTransition: FeatureNavigationTransition = .forward
    @Published var galleryAlbumDetailVisible = false
    @Published var pendingAlbumShare: ConversationAlbumShareIntent?
    @Published var pendingAlbumFindName: String?
    @Published var pendingAlbumCreation: ConversationAlbumCreation?
    @Published var galleryBackRequest = UUID()
    var gallerySuppressTapUntil: Date = .distantPast
    /// True while the gallery drags a selection across photos; the edge-back swipe must not take that drag.
    var galleryDragSelecting = false
    @Published var preferences: FeaturePreferences {
        didSet {
            if oldValue.travelMode != preferences.travelMode { invalidateNavigationChoice() }
            persistPreferences()
        }
    }
    @Published private(set) var library = LibrarySnapshot()
    @Published private(set) var selectedPhoto: LibraryPhoto?
    /// 안경 버튼으로 열린 카메라 화면이 동영상 탭으로 시작해야 하는지 (#365).
    @Published var pendingCameraVideoTab = false
    /// 앱이 백그라운드일 때 안경 오른쪽 버튼으로 찍은 사진을 조용히 가져오는 중인지 (#365).
    private var backgroundPhotoImport = false
    /// 백그라운드 가져오기에 실패한 사진의 개수 기준. 알림을 탭하면 이 사진을 가져온다 (#365).
    private var pendingBackgroundPhotoCount: UInt32? {
        // 새 사진이 촬영되면 "이미 가져온" 안내를 끈다 (#394).
        didSet { if pendingBackgroundPhotoCount != nil { glassesMediaImportedByGallery = false } }
    }
    /// 백그라운드에서 미뤄 둔 촬영 횟수. 알림을 탭하면 이만큼 차례로 가져온다 (#365).
    private var pendingBackgroundPhotoShots = 0
    /// 묶음 가져오기 진행 표시 (예: "2/3장").
    @Published private(set) var photoImportBatchLabel: String?
    /// 알림 탭으로 한 번에 가져올 사진 수. 안경 Wi-Fi는 한 번만 연결해 모두 받는다 (#365).
    private var photoImportBatchTotal = 0
    /// 가져오기 요청이 안경으로 나갔는지. 나간 뒤에는 장수를 늘려도 이번 연결에 반영되지 않는다.
    private var physicalPhotoImportStarted = false
    /// 백그라운드에서 끝난 안경 동영상. 앱이 화면에 오면 가져온다 (#365).
    private var pendingBackgroundVideoImport = false {
        didSet { if pendingBackgroundVideoImport { glassesMediaImportedByGallery = false } }
    }
    @Published private(set) var galleryPhotoToOpenID: UUID?
    @Published private(set) var waitingForGlassesPhoto = false
    @Published private(set) var physicalPhotoImportActive = false
    @Published private(set) var physicalPhotoImportPercent = 0
    @Published private(set) var glassesVideoRecording = false
    @Published private(set) var glassesVideoCommandBusy = false
    private var cameraPhotoWaitTask: Task<Void, Never>?
    private var physicalPhotoFailureNotice: String?
private var physicalPhotoTransferTask: Task<Void, Never>?
    private var physicalPhotoTransferCount: UInt32?
    private(set) var photoReturnFeature: AppFeature = .camera
    @Published private(set) var preview: UIImage?
    @Published private(set) var isBusy = false
    @Published private(set) var busyMessage = ""
    @Published private(set) var storageError: String?
    @Published var notice: String?
    /// 대화 기억 저장 실패 안내를 이번 실행에서 이미 띄웠는지 (#366).
    private var memoryFailureNoticeShown = false
    private var protectedDataObserver: NSObjectProtocol?
    @Published var photoQuestion = ""
    @Published var destinationQuery = "" { didSet { if oldValue != destinationQuery { invalidateNavigationChoice(); if conversationNavigationQuery == nil { conversationNearbySearch = false } } } }
    var conversationNavigationPlaces: (@MainActor () -> ConversationNavigationPlaces?)?
    @Published private(set) var conversationNavigationQuery: String?
    private var conversationNearbySearch = false
    @Published private(set) var places: [PlaceCandidate] = []
    @Published private(set) var emptyPlaceSearchQuery: String?
    @Published private(set) var navigationSearchConsented: Bool
    @Published private(set) var navigationRouteConsented: Bool
    @Published private(set) var routePhase: NavigationRoutePhase = .idle
    @Published private(set) var previewRoutes: [NavigationRoute] = []
    @Published private(set) var walkingRoutesByMode: [WalkingRouteMode: NavigationRoute] = [:]
    @Published private(set) var walkingModeFailures: [WalkingRouteMode: NavigationFailure] = [:]
    @Published private(set) var loadingWalkingMode: WalkingRouteMode?
    @Published private(set) var walkingRouteMode: WalkingRouteMode = .broadFirst
    @Published private(set) var routeDestination: PlaceCandidate?
    @Published private(set) var mapAIPlace: PlaceCandidate?
    @Published private(set) var mapAIRouteConfirmation: PlaceCandidate?
    /// A place abroad that Claude asked to go to while walking guidance could not start (no walking route from here).
    /// The overseas navigation screen shows its route options as soon as it is open.
    @Published private(set) var claudeOverseasDestination: PlaceCandidate?
    @Published private(set) var mapAIOriginOverride: NavigationPoint?
    private(set) var mapAINearbyPlaces: MapNearbySnapshot?
    @Published private(set) var selectedRouteOrigin: PlaceCandidate?
    @Published private(set) var routeOrigin: NavigationPoint?
    @Published private(set) var routeMapID = UUID()
    @Published private(set) var routeMessage: String?
    @Published private(set) var walking: WalkingGuidanceSession?
    @Published private(set) var walkingNotificationMessage: String?
    private let walkingNotifications = WalkingNotifications.shared
    private var walkingRequest = UUID()
    private var walkingStartTask: Task<Void, Never>?
    private var walkingWaitNoticeTask: Task<Void, Never>?
    private var walkingStartupSpeaker: WalkingSpeech?
    private var walkingStartupStatusSpeaker: WalkingSpeech?
 private var walkingStartupWarmup: WalkingSpeech?
    private var walkingGreetingWarmup: WalkingSpeech?
    private var walkingStartupBriefingFinished = false
    private weak var walkingStartupSession: WalkingGuidanceSession?
    private var conversationWalkingID: UUID?
    private var conversationDestinationRequestID = UUID()
    private lazy var conversationWalking = PhoneConversationWalking(
        location: NavigationLocation(requestsPermission: false), provider: KakaoRouteService(consent: routeConsent),
        state: { try await PhoneLocationState.read { false } },
        consented: { [weak self] in self?.routeConsent.granted == true },
        current: { [weak self] in self?.canStartConversationWalking == true },
        retirePrevious: { [weak self] in
            guard let self else { throw CancellationError() }
            walkingRequest = UUID(); walkingStartTask?.cancel(); walkingStartTask = nil; routePlanner.cancel()
            let previous = walking; previous?.stop()
            // Closing native speech may outlive cancellation. Keep its ownership,
            // but let the bounded new preparation stop waiting for it.
            while let previous, previous.phase != .finished {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }, progress: { [weak self] phase in self?.routePhase = phase },
        prepared: { [weak self] value in
            guard let self else { return }
            routeDestination = value.destination; routeOrigin = value.origin
            previewRoutes = [value.route]; routeMapID = value.id; routeMessage = nil
        }, start: { [weak self] value in
            guard let self, canStartConversationWalking, routeConsent.granted else { return false }
            conversationWalkingID = value.id
            installWalking(route: value.route, destination: value.destination, origin: value.origin)
            return true
        }, ready: { [weak self] value in
            guard let self, conversationWalkingID == value.id, let walking else { return false }
            return walking.phase == .running || walking.phase == .arriving
        })
    private var canStartConversationWalking: Bool {
        UIApplication.shared.applicationState == .active &&
            (navigation.current == .conversation || navigation.current == .navigation) && !isBusy
    }
    @Published var memoTitle = ""
    @Published var translationSessionOpen = false
    @Published var selectedRecord: LibraryRecord?

    let repository: any LibraryRepository
    let firebaseSync: FirebaseLibrarySync?
    private let photoProcessor: LocalPhotoProcessor
    private let textRecognizer: any TextRecognizing
    private let placeSearch: any PlaceSearching
    private let photoExporter = PhotoExportCoordinator(writer: PhonePhotoLibrary())
    private let navigationConsent: NavigationConsentGate
    private let routeConsent: NavigationConsentGate
    private let routePlanner: NavigationRoutePlanner
    let activities: ActivityCoordinator
    let musicPlayer: LocalMusicPlayerModel
    let walkingAudio: WalkingAudioGate
    let camera: PhoneCameraModel
    let timeMachineCapture = TimeMachineCaptureModel()
    let meetings: MeetingRecorderModel
    let voiceMemos: VoiceMemoRecorderModel
    let gallery = GlassesGalleryModel()
    let broadcast: LiveBroadcastModel
    let photoSpeech: PhotoSpeechSession
    let photoAnalysis: PhotoAnalysisSession
    let localImageModels: GemmaPhotoRuntime
    let gemmaModels: GemmaModelController
    private let defaults: UserDefaults
    private static let preferenceKey = "tanoci.feature-preferences.v1"
    private static let routeConsentKey = "tanoci.navigation-route-consent.v1"
    private static let searchConsentKey = "tanoci.navigation-place-consent.v1"
    private var taskFeature: AppFeature?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var reloadGeneration = UUID()
    /// Cloud items were restored and the visible library has not shown them yet.
    private var restoredContentPending = false
    /// Bumped on each restore notice; only a read started after the latest one clears the flag.
    private var restoreSequence = 0
    private var navigationGeneration = UUID()
    private var glassesPhotoAvailable: @MainActor () -> Bool = { false }
    private var captureGlassesPhoto: (@MainActor () async throws -> Data)?
    private var controlGlassesVideo: (@MainActor (_ start: Bool, _ orientation: CameraOrientation) async throws -> GlassesControlDispatch)?
    private var setGlassesVideoOrientation: (@MainActor (CameraOrientation) -> Void)?
    @Published private(set) var glassesVideoOrientation: CameraOrientation = .landscapeRight
    private var receivePhysicalPhotoData: (@MainActor (UInt32, Int, @escaping @Sendable (Int) -> Void) async throws -> [Data])?
    private var physicalPhotoCommit: (@MainActor () -> @MainActor () -> Void)?
    private var observeGlassesCameraPhotos: (@MainActor (@escaping @MainActor @Sendable (GlassesCameraEvent) -> Void) -> UUID?)?
    private var stopObservingGlassesCameraPhotos: (@MainActor (UUID) -> Void)?
    private var glassesCameraPhotoObserver: UUID?

    init(repository: (any LibraryRepository)? = nil, textRecognizer: (any TextRecognizing)? = nil,
         placeSearch: (any PlaceSearching)? = nil, defaults: UserDefaults = .standard,
         activities: ActivityCoordinator? = nil, personalization: PhoneHermesPersonalization? = nil) {
        self.defaults = defaults
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let accountRoot = PhoneUserProfileStore.shared.accountDataDirectory(
            root: support.appendingPathComponent("Tanosi", isDirectory: true))
        let preferenceKey = PhoneUserProfileStore.shared.accountScopedKey(Self.preferenceKey)
        let routeConsentKey = PhoneUserProfileStore.shared.accountScopedKey(Self.routeConsentKey)
        let searchConsentKey = PhoneUserProfileStore.shared.accountScopedKey(Self.searchConsentKey)
        self.personalization = personalization ?? PhoneHermesPersonalization()
        let imageModels = GemmaPhotoRuntime()
        self.localImageModels = imageModels
        self.gemmaModels = GemmaModelController(runtime: imageModels, defaults: defaults)
        let owner = activities ?? ActivityCoordinator()
        self.activities = owner; self.musicPlayer = LocalMusicPlayerModel(activities: owner)
        self.camera = PhoneCameraModel(activities: owner)
        self.broadcast = LiveBroadcastModel(activities: owner)
        self.walkingAudio = WalkingAudioGate(activities: owner)
        let consent = NavigationConsentGate(granted: defaults.bool(forKey: searchConsentKey))
        self.navigationConsent = consent; self.navigationSearchConsented = consent.granted
        let routeConsent = NavigationConsentGate(granted: defaults.bool(forKey: routeConsentKey))
        self.routeConsent = routeConsent; self.navigationRouteConsented = routeConsent.granted
        self.routePlanner = NavigationRoutePlanner(location: NavigationLocation(), provider: KakaoRouteService(consent: routeConsent), consent: routeConsent)
        let processor = LocalPhotoProcessor()
        self.photoProcessor = processor
        self.textRecognizer = textRecognizer ?? processor
        self.placeSearch = placeSearch ?? KakaoPlaceSearch(consent: consent)
        // Directory is inside this app's sandbox. Never fall back to a shared path.
        let libraryRepository: any LibraryRepository
        if let repository {
            self.firebaseSync = nil
            libraryRepository = repository
        } else {
            let local = LocalLibrary(directory: accountRoot.appendingPathComponent("Library", isDirectory: true), digest: CaptureFileDigest.photoSHA256, fileDigest: { try CaptureFileDigest.sha256($0) })
            let sync = FirebaseLibrarySync(local: local, defaults: defaults)
            self.firebaseSync = sync
            libraryRepository = CloudLibraryRepository(local: local, cloud: sync)
        }
        self.repository = libraryRepository
        let stateKey = PhoneUserProfileStore.shared.accountScopedKey("tanoci.conversation-state.v1")
        let stateStore = RollingConversationStateStore(read: { defaults.data(forKey: stateKey) }, write: {
            if let data = $0 { defaults.set(data, forKey: stateKey) } else { defaults.removeObject(forKey: stateKey) }
        })
        self.conversationStateStore = stateStore
        let stateUpdater = RollingConversationStateUpdater(store: stateStore, generate: { try await imageModels.summarizeConversationState(prompt: $0) })
        self.conversationStateUpdater = stateUpdater
        self.conversationMemory = ConversationMemory(repository:libraryRepository, stateUpdater:stateUpdater)
        self.mapConversationMemory = ConversationMemory(repository:libraryRepository, persistent:false)
        self.photoAnalysis = PhotoAnalysisSession(repository: libraryRepository, recognizer: textRecognizer ?? processor, activities: owner, model: imageModels)
        self.photoSpeech = PhotoSpeechSession(port: PhotoResultSpeech(), activities: owner)
        self.meetings = MeetingRecorderModel(activities: owner, repository: libraryRepository, root: accountRoot.appendingPathComponent("Meetings", isDirectory: true))
        self.voiceMemos = VoiceMemoRecorderModel(activities: owner,
            drafts: VoiceMemoDraftStore(root: accountRoot.appendingPathComponent("VoiceMemos", isDirectory: true), digest: { try CaptureFileDigest.sha256($0) }),
            repository: libraryRepository as? any VoiceMemoRecordStoring, summarizer: imageModels)
        if let data = defaults.data(forKey: preferenceKey), var saved = try? JSONDecoder().decode(FeaturePreferences.self, from: data) {
            if saved.partnerLanguage == .taiwaneseMandarin { saved.partnerLanguage = .chinese }
if saved.partnerLanguage == .thai { saved.partnerLanguage = .english }
            #if !DEBUG
            // Debug builds may have picked a language still hidden until verified (#406).
            if PartnerLanguage.unverifiedCases.contains(saved.partnerLanguage) { saved.partnerLanguage = .english }
            #endif
            self.preferences = saved
        } else { self.preferences = FeaturePreferences() }
        self.routePlanner.onChange = { [weak self] in
            guard let self else { return }
            routePhase = routePlanner.phase; previewRoutes = routePlanner.routes
            walkingRoutesByMode = routePlanner.walkingRoutesByMode
            if let selected = routePlanner.selectedWalkingMode { walkingRouteMode = selected }
            walkingModeFailures = routePlanner.walkingModeFailures
            loadingWalkingMode = routePlanner.loadingWalkingMode
            routeDestination = routePlanner.destination; routeMessage = routePlanner.failure?.message
            routeOrigin = routePlanner.origin
            if routePlanner.phase == .locating { routeMapID = UUID() }
            if routePlanner.phase == .failed, let status = walkingStartupStatusSpeaker {
                walkingWaitNoticeTask?.cancel(); walkingWaitNoticeTask = nil
                status.stop(); walkingStartupStatusSpeaker = nil
            }
            if routePlanner.phase == .ready,
               let warmup = walkingStartupWarmup,
               let route = routePlanner.routes.first,
               let destination = routePlanner.destination {
                warmup.prepareLatest(WalkOnRouteBriefing.text(for: route, destinationName: destination.name))
            }
        }
        self.meetings.onSaved = { [weak self] record in
            guard let self else { return }
            var snapshot = self.library
            snapshot.records.removeAll { $0.id == record.id }
            snapshot.records.insert(record, at: 0)
            self.library = snapshot
            guard self.navigation.current == .records else { return }
            self.selectedRecord = record
        }
        self.conversationMemory.onSaved = { [weak self] in Task { await self?.reload() } }
        // #366: iPhone이 잠겨 있으면 대화 기록 파일(완전 보호)을 쓸 수 없어, 잠금 상태 대화마다 이 안내가 떴다.
        // 잠긴 동안에는 저장을 미루고 잠금이 풀리면 저장한다. 그 밖의 실패 안내도 앱 실행 중 한 번만 띄운다.
        self.conversationMemory.savingBlocked = { !UIApplication.shared.isProtectedDataAvailable }
        self.conversationMemory.onFailure = { [weak self] in
            guard let self, !self.memoryFailureNoticeShown else { return }
            self.memoryFailureNoticeShown = true
            self.notice = "대화 기억을 이 기기에 저장하지 못했어요."
        }
        protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.conversationMemory.resumeDeferredWrites()
                self?.timeMachineCapture.storeLockedClips()
            }
        }
        self.voiceMemos.onSaved = { [weak self] in Task { await self?.reload() } }
        self.firebaseSync?.onRestored = { [weak self] in
            // Kept until a reload actually shows the library; a task that is running now
            // triggers the reload again when it ends.
            self?.restoredContentPending = true
            self?.restoreSequence += 1
            Task { @MainActor [weak self] in await self?.reload(); await self?.gallery.reload() }
        }
        self.photoAnalysis.onChange = { [weak self] in self?.objectWillChange.send() }
        self.photoAnalysis.onSaved = { [weak self] in Task { await self?.reload() } }
        self.photoSpeech.onChange = { [weak self] in self?.objectWillChange.send() }
        self.photoSpeech.allowsPlayback = { [weak self] in
            guard let self, navigation.current == .camera else { return false }
            // Long photo answers must not occupy the gaps between walking cues.
            return walking == nil || walking?.phase == .idle || walking?.phase == .finished
        }
        self.photoAnalysis.onAnswer = { [weak self] answer in
            guard let self, navigation.current == .camera,
                  let photoID = photoAnalysis.photoID, selectedPhoto?.id == photoID else { return }
            photoSpeech.speak(answer.answer.text)
        }
        walkingNotifications.onNotice = { [weak self] in self?.walkingNotificationMessage = $0 }
        walkingNotifications.onOpen = { [weak self] in self?.open(.navigation) }
        connectTimeMachine()
    }

    func open(_ feature: AppFeature) {
        // 타임머신은 켜 둔 채 다른 화면으로 가도 계속 보관한다 (#392). 안경 영상을 함께 쓰는 기능은
        // glassesMedia 점유가 막고 "타임머신에서 안경을 사용 중"으로 안내한다.
        // The time machine uses only the glasses video, so a TANOCI AI conversation keeps running with it (#337):
        // "타임머신 저장" and "타임머신 꺼" are said during it.
        if [AppFeature.music, .translation, .navigation, .overseasNavigation,
            .live, .records].contains(feature) { onAudioFeatureOpening?(feature) }
        if feature != .music { musicPlayer.pause() }
        conversationStateUpdater.cancelPending()
        if feature != .navigation { endWalkingNavigation() }
        if feature != .navigation, taskFeature == .navigation { cancelPendingWork() }
        if feature != .camera { camera.stop(); stopPhotoAnalysis() }
        navigationGeneration = UUID()
        if navigation.current != navigation.current.primaryTab, feature == navigation.current.primaryTab {
            navigationTransition = .backward
        } else if feature.primaryTab != navigation.current.primaryTab {
            navigationTransition = .tab
        } else {
            navigationTransition = .forward
        }
        navigation.open(feature)
        if feature != .records { selectedRecord = nil }
    }

    func openNavigationFromConversation(query: String, nearby: Bool = false) {
        conversationNearbySearch = nearby
        conversationNavigationQuery = query
        open(.navigation)
    }
    func openRouteFromConversation(_ place: PlaceCandidate) -> Bool {
        open(.navigation)
        guard navigation.current == .navigation, !isBusy else { return false }
        previewRoute(place)
        return true
    }

    func clearConversationNavigationQuery() { conversationNavigationQuery = nil }
    func clearConversationNearbySearch() { conversationNearbySearch = false }
    func back() {
        conversationStateUpdater.cancelPending()
        if navigation.current == .navigation { endWalkingNavigation() }
        if taskFeature == .navigation { cancelPendingWork() }
        if navigation.current == .camera { camera.stop(); stopPhotoAnalysis() }
        navigationGeneration = UUID()
        navigationTransition = .backward
        if navigation.current == .translation && translationSessionOpen { translationSessionOpen = false }
        else if navigation.current == .records && selectedRecord != nil { selectedRecord = nil }
        else { navigation.back() }
    }

    var canUseEdgeBackGesture: Bool {
        if navigation.current == .gallery { return !galleryDragSelecting }
        if navigation.current == .camera && selectedPhoto != nil { return !isBusy }
        return navigation.current != navigation.current.primaryTab ||
            (navigation.current == .records && selectedRecord != nil) ||
            (navigation.current == .translation && translationSessionOpen)
    }
    func pending(_ integration: FeatureIntegration) { notice = integration.pendingMessage }

    var canCaptureWithGlasses: Bool { glassesPhotoAvailable() }
    func configureGlassesCamera(isAvailable: @escaping @MainActor () -> Bool,
                                capturePhoto: @escaping @MainActor () async throws -> Data,
                                controlVideo: @escaping @MainActor (_ start: Bool, _ orientation: CameraOrientation) async throws -> GlassesControlDispatch,
                                setVideoOrientation: @escaping @MainActor (CameraOrientation) -> Void,
                                 receivePhysicalPhoto: @escaping @MainActor (UInt32, Int, @escaping @Sendable (Int) -> Void) async throws -> [Data],
                                 physicalPhotoCommit: @escaping @MainActor () -> @MainActor () -> Void = { {} },
                                 observe: @escaping @MainActor (@escaping @MainActor @Sendable (GlassesCameraEvent) -> Void) -> UUID?,
                                 stopObserving: @escaping @MainActor (UUID) -> Void) {
        glassesPhotoAvailable = isAvailable
        captureGlassesPhoto = capturePhoto
        controlGlassesVideo = controlVideo
        setGlassesVideoOrientation = setVideoOrientation
        receivePhysicalPhotoData = receivePhysicalPhoto
        self.physicalPhotoCommit = physicalPhotoCommit
        observeGlassesCameraPhotos = observe
        stopObservingGlassesCameraPhotos = stopObserving
    }
    func toggleGlassesVideoRecording(orientation: CameraOrientation) {
        guard !glassesVideoCommandBusy, glassesPhotoAvailable(), let controlGlassesVideo else { return }
        let start = !glassesVideoRecording
        glassesVideoCommandBusy = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.glassesVideoCommandBusy = false }
            // #409: recording needs the glasses microphone. Coming from interpretation, it may still be handing it
            // back, and the wake-word standby it brought back holds it: both made the start fail as "busy".
            var pausedWake = false
            if start {
                await self.prepareGlassesVideo?()
                pausedWake = await self.pauseWakeForVideo?() ?? false
            }
            do {
                let result = try await controlGlassesVideo(start, orientation)
                if result == .requested, start {
                    glassesVideoRecording = true
                    if pausedWake { wakePausedForVideo = true; pausedWake = false }
                } else if result == .requested, wakePausedForVideo {
                    // Stopped from the app: the stop event may not reach a screen that stopped observing.
                    wakePausedForVideo = false; pausedWake = true
                }
                else if result != .requested { notice = result.result(for: start ? .startRecording : .stopRecording).message }
            } catch {
                notice = "안경 동영상 촬영 명령을 보내지 못했어요. 연결 상태를 확인해 주세요."
            }
            // The recording did not start: give the standby back now.
            if pausedWake { await self.resumeWakeAfterMedia?() }
        }
    }
    func selectGlassesVideoOrientation(_ orientation: CameraOrientation) {
        guard !glassesVideoRecording, !glassesVideoCommandBusy else { return }
        glassesVideoOrientation = orientation
        setGlassesVideoOrientation?(orientation)
    }
    func startCameraPhotoObservation() {
        armCameraPhotoObservation()
    }
    private func armCameraPhotoObservation() {
        // #422: 사진을 받는 동안에는 셔터 감시를 켜지 않는다. 켜면 받는 중인 전송이 취소되거나
        // 15초 대기 타이머가 "사진 데이터를 받지 못했어요"를 띄웠다. 전송이 끝나면 다시 켠다.
        guard physicalPhotoTransferTask == nil else { return }
        guard glassesCameraPhotoObserver == nil,
!isBusy, glassesPhotoAvailable(), let observe = observeGlassesCameraPhotos else { return }
        glassesCameraPhotoObserver = observe { [weak self] event in
            guard let self else { return }
            switch event {
            case .shutterPressed:
                self.waitingForGlassesPhoto = true
self.scheduleGlassesPhotoTimeout()
            case .shutterFinished(let photoCount):
self.beginPhysicalPhotoTransfer(photoCount: photoCount)
            case .videoRecordingChanged(let recording):
                self.glassesVideoRecording = recording
                if !recording, self.wakePausedForVideo {
                    self.wakePausedForVideo = false
                    Task { await self.resumeWakeAfterMedia?() }
                }
                if self.timeMachineCapture.isActive {
                    if !recording && !self.timeMachineCapture.isRecording && !self.timeMachineCapture.isSaving {
                        let closing = self.timeMachineCapture.stop()
                        if UIApplication.shared.applicationState == .background {
                            // 백그라운드에서는 안경 Wi-Fi에 연결할 수 없다. 앱이 열리면 알림으로 이어서 가져온다 (#365, #392).
                            self.pendingBackgroundVideoImport = true
                            Task { await GlassesButtonLaunch.shared.post(.videoPending) }
                        } else {
                            self.notice = "타임머신 영상이 준비되지 않아 안경에 저장된 영상을 가져옵니다."
                            Task { [weak self] in
                                _ = await closing?.value
                                self?.gallery.importLatestVideoFromGlasses()
                            }
                        }
                    } else {
                        self.timeMachineCapture.physicalRecordingChanged(recording)
                    }
                } else if !recording {
                    if self.deferGlassesMediaToNotification {
                        // iOS는 백그라운드에서 안경 Wi-Fi 연결을 막는다. 앱이 열리면 이어서 가져온다 (#365).
                        self.pendingBackgroundVideoImport = true
                        Task { await GlassesButtonLaunch.shared.post(.videoPending) }
                    } else {
                        self.importLatestVideoPausingWake()
                    }
                }
            case .photo(let data):
self.physicalPhotoTransferTask?.cancel(); self.physicalPhotoTransferTask = nil
                self.physicalPhotoImportActive = false
                self.glassesCameraPhotoObserver = nil
                self.cameraPhotoWaitTask?.cancel(); self.cameraPhotoWaitTask = nil
                self.waitingForGlassesPhoto = false
if UIImage(data: data) != nil {
if self.notice == self.physicalPhotoFailureNotice { self.notice = nil }
self.physicalPhotoFailureNotice = nil
                    self.openCapturedGlassesPhoto(data)
}
                else {
                    self.notice = "안경 사진이 깨져서 표시하지 못했어요. 다시 촬영해 주세요."
                    self.startCameraPhotoObservation()
                }
            case .invalidImage:
                self.physicalPhotoImportActive = false
                self.glassesCameraPhotoObserver = nil
if self.waitingForGlassesPhoto { self.waitingForGlassesPhoto = false }
self.cameraPhotoWaitTask?.cancel(); self.cameraPhotoWaitTask = nil
self.waitingForGlassesPhoto = false
                self.notice = "안경에서 사진을 받지 못했어요. 갤러리 오른쪽 위 가져오기 버튼으로 다시 받을 수 있어요."
                self.startCameraPhotoObservation()
            case .connectionLost:
                self.physicalPhotoImportActive = false
                self.glassesCameraPhotoObserver = nil
                self.cameraPhotoWaitTask?.cancel(); self.cameraPhotoWaitTask = nil
                self.waitingForGlassesPhoto = false
                self.glassesVideoRecording = false
            }
        }
    }
private func beginPhysicalPhotoTransfer(photoCount: UInt32) {
    guard waitingForGlassesPhoto, let receivePhysicalPhotoData else { return }
    if physicalPhotoTransferTask != nil {
        // 가져오기를 막 시작했는데 다른 촬영이 함께 알려졌다(대화 중 여러 장 등). 같은 Wi-Fi 연결로 함께 받는다 (#365).
        if !deferGlassesMediaToNotification, !physicalPhotoImportStarted {
            photoImportBatchTotal = max(photoImportBatchTotal, 1) + 1
            photoImportBatchLabel = "\(photoImportBatchTotal)장"
        }
        // 묶음에 합친 촬영이 15초 대기 타이머를 다시 만들지 않게 한다 (#365 리뷰). 남으면 정상 전송에도 실패 안내가 뜬다.
        cameraPhotoWaitTask?.cancel(); cameraPhotoWaitTask = nil
        return
    }
    cameraPhotoWaitTask?.cancel(); cameraPhotoWaitTask = nil
    // #422: 알림을 눌러 시작한 묶음은 유지 장치가 앱을 살려 두면 백그라운드에서도 시작한다.
    if deferGlassesMediaToNotification, !(keepsPhysicalPhotoImportInBackground && photoImportBatchTotal > 0) {
        // #365 로그로 확인: 백그라운드에서는 iOS가 안경 Wi-Fi 연결 요청에 응답하지 않는다. 그런데 시도하는 동안
        // 안경이 파일 모드(FILE)에 들어가 마이크를 쓸 수 없어서, 그 사이 "타노시" 호출·대화가 "다른 기능이 마이크나
        // 스피커를 사용하고 있어요"로 실패했다. 백그라운드에서는 파일 모드에 들어가지 않고 바로 대기 사진으로 남긴다.
        // 앱을 여는 순간 자동으로 가져온다.
        waitingForGlassesPhoto = false
        // 장수를 모르는 보조 알림(0)이 실제 사진 개수를 덮어쓰지 않게 한다 (#365).
        if photoCount > 0 || pendingBackgroundPhotoCount == nil { pendingBackgroundPhotoCount = photoCount }
        pendingBackgroundPhotoShots += 1
        let shots = pendingBackgroundPhotoShots
        #if DEBUG
        NSLog("[TanosiBLE] background photo deferred until notification tap count=%u shots=%ld", photoCount, shots)
        #endif
        if glassesConversationBusy?() == true {
            // 대화 중에 찍은 사진은 장마다 알리지 않고, 대화가 끝난 뒤 "사진 N장이 있어요" 알림 1개로 합친다 (#365).
            conversationPhotoShots += 1
            postPhotoNoticeAfterVoice()
        } else {
            // 알림은 1개만 두고 장수만 바꾼다 (#365). 탭하면 그때 안경 Wi-Fi에 연결한다.
            postPhotoNotices(includeConversation: false)
        }
        rearmBackgroundPhotoWatch()
        return
    }
    physicalPhotoTransferCount = photoCount
    physicalPhotoImportStarted = false
    // 백그라운드 사진 감시(#365)로 조용히 받는 사진은 알림창을 띄우지 않는다. 앱 화면에서 시작한 것만 보여 준다.
    if UIApplication.shared.applicationState != .background { trackPhysicalPhotoImport(shots: max(photoImportBatchTotal, 1)) }
    physicalPhotoTransferTask = Task { [weak self] in
        guard let self, self.waitingForGlassesPhoto else { return }
        // 카메라 탭에서 바로 가져올 때도 호출어 대기가 안경 미디어를 잡고 있으면 먼저 잠시 멈춘다 (#365).
        if await self.pauseWakeForMedia?() == true {
            Task { [weak self] in
                for _ in 0..<900 {
                    guard let self, self.waitingForGlassesPhoto || self.physicalPhotoTransferTask != nil else { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                await self?.resumeWakeAfterMedia?()
            }
        }
        guard !Task.isCancelled, self.waitingForGlassesPhoto else { return }
        self.physicalPhotoImportPercent = 0
        self.physicalPhotoImportActive = true
        if let id = self.glassesCameraPhotoObserver {
            self.glassesCameraPhotoObserver = nil
            self.stopObservingGlassesCameraPhotos?(id)
        }
        do {
            self.physicalPhotoImportStarted = true
            let photos = try await receivePhysicalPhotoData(photoCount, max(self.photoImportBatchTotal, 1)) { [weak self] percent in
                Task { @MainActor [weak self] in
                    guard let self, self.physicalPhotoImportActive else { return }
                    self.physicalPhotoImportPercent = max(self.physicalPhotoImportPercent, percent)
                }
            }
            // Bound to this receipt before anything else can receive the next photo.
            let commit = self.physicalPhotoCommit?()
            guard !Task.isCancelled else { return }
            self.waitingForGlassesPhoto = false
            let valid = photos.filter { UIImage(data: $0) != nil }
            if !valid.isEmpty {
                self.physicalPhotoImportPercent = 100
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                self.physicalPhotoImportActive = false
                self.physicalPhotoTransferTask = nil
                if self.notice == self.physicalPhotoFailureNotice { self.notice = nil }
                self.physicalPhotoFailureNotice = nil
                // The glasses listing is committed only after the photo is stored, so a
                // failed import can be received again on the next shot.
                let missed = self.physicalPhotoMissed?() ?? 0
                self.endPhotoImportBatch()
                self.openCapturedGlassesPhotos(valid, stored: commit)
                // 가져오기가 끝나면 장수를 처음부터 다시 센다 (#365). 안경에 남은 사진은 모두 받았으므로 대기 장수와 사진 알림을
                // 비우고, 받지 못한 사진이 있으면 그 장수로만 알림을 새로 남긴다(이전 장수에 더하지 않는다).
                self.pendingBackgroundPhotoShots = missed; self.conversationPhotoShots = 0
                self.pendingBackgroundPhotoCount = missed > 0 ? photoCount : nil
                if missed > 0 {
                    GlassesButtonLaunch.shared.removeConversationPhotoPending()
                    self.postPhotoNotices()
                } else { GlassesButtonLaunch.shared.clearPhotoPending() }
            } else {
                self.physicalPhotoImportActive = false
                self.physicalPhotoTransferTask = nil
                self.endPhotoImportBatch()
                self.notice = "안경 사진이 깨져서 표시하지 못했어요. 다시 촬영해 주세요."
                self.startCameraPhotoObservation()
            }
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? GlassesHotspotFailure) == .busy, self.photoHotspotRetries < 10,
               UIApplication.shared.applicationState == .active || self.physicalImportKeepAlive.isRunning {
                // 직전 안경 Wi-Fi 연결을 정리하는 중이다 (#365). % 화면을 유지한 채 2초 뒤 같은 사진을 다시 받는다.
                self.photoHotspotRetries += 1
                self.physicalPhotoTransferTask = nil
                self.waitingForGlassesPhoto = true
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, self.waitingForGlassesPhoto, self.physicalPhotoTransferTask == nil else { return }
                    self.beginPhysicalPhotoTransfer(photoCount: photoCount)
                }
                return
            }
            self.physicalPhotoImportActive = false
            self.physicalPhotoTransferTask = nil
            self.waitingForGlassesPhoto = false
            print("[TanosiBLE] physical photo import failed: \(error)")
            let message: String
            if let failure = error as? GlassesHotspotFailure { message = failure.message }
            else if let failure = error as? GlassesFileLinkFailure { message = failure.message }
            else if let failure = error as? GlassesTransferFailure { message = failure.message }
            else { message = "안경에서 촬영 사진을 가져오지 못했어요." }
            let blockedInBackground = (error as? GlassesHotspotFailure) == .background
            if self.inBackgroundPhotoWatch || blockedInBackground {
                // 백그라운드에서는 iOS가 안경 Wi-Fi 연결을 막는다. 사진을 잃지 않게 남겨 두고 앱이 열리면 이어서 가져온다.
                self.pendingBackgroundPhotoCount = photoCount
                self.pendingBackgroundPhotoShots += max(self.photoImportBatchTotal, 1)
                self.endPhotoImportBatch()
                if UIApplication.shared.applicationState == .active {
                    // 기다리는 사이 사용자가 앱을 열었다면 바로 다시 가져온다.
                    self.resumePendingGlassesImports(videos: false); return
                }
                self.postPhotoNotices()
            } else if self.photoImportBatchTotal > 0 {
                // 알림을 탭해 시작한 가져오기가 화면에서 실패했다(Wi-Fi 거부·시간 초과 등). 알림은 이미 지웠으므로
                // 대기 사진을 되살리고 알림을 다시 남긴다. 자동으로 다시 시도하지 않아 거부가 반복되는 고리를 막는다.
                self.pendingBackgroundPhotoCount = photoCount
                self.pendingBackgroundPhotoShots += self.photoImportBatchTotal
                self.endPhotoImportBatch()
                self.postPhotoNotices()
            }
            self.startCameraPhotoObservation()
            self.cameraPhotoWaitTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, self.notice == nil else { return }
                self.physicalPhotoFailureNotice = message
                self.notice = message
            }
        }
    }
}
    /// 한 번의 연결로 받은 사진들을 찍은 순서대로 저장한다 (#365).
    private func openCapturedGlassesPhotos(_ photos: [Data], stored: (@MainActor () -> Void)? = nil) {
        guard photos.count > 1 else { if let data = photos.first { openCapturedGlassesPhoto(data, stored: stored) }; return }
        if !inBackgroundPhotoWatch {
            photoReturnFeature = navigation.current
            open(.camera)
        }
        let locationUserID = Auth.auth().currentUser?.uid
        stopPhotoAnalysis()
        begin("촬영한 사진 \(photos.count)장을 저장하고 있어요") { [self] ticket in
            var last: LibraryPhoto?
            for data in photos {
                let jpeg = try await photoProcessor.prepare(data)
                try requireCurrent(ticket)
                let saved = try await repository.importJPEG(jpeg)
                last = saved
                Task { @MainActor in
                    await GalleryPhotoLocations.shared.recordCapture(data, id: saved.id, userID: locationUserID)
                }
            }
            stored?()
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot
            if let last { openCapturedPhotoInGallery(last) }
        }
    }
    private func openCapturedGlassesPhoto(_ data: Data, stored: (@MainActor () -> Void)? = nil) {
        if inBackgroundPhotoWatch {
            importCapturedPhoto(data, stored: stored); return
        }
        photoReturnFeature = navigation.current
        open(.camera)
        importCapturedPhoto(data, stored: stored)
    }
    /// 앱이 백그라운드로 갈 때 (RootView, #422). 받는 중인 사진은 백그라운드에서도 이어 받으므로 멈추지 않는다.
    func stopCameraPhotoObservationForBackground() {
        if keepsPhysicalPhotoImportInBackground {
            NSLog("[TanosiBLE] #422 keep photo import on background (root)")
            return
        }
        stopCameraPhotoObservation()
    }
    func stopCameraPhotoObservation() {
        if physicalPhotoTransferTask != nil, photoImportBatchTotal > 0, let count = physicalPhotoTransferCount {
            // 묶음 가져오기 도중 멈추면 남은 사진을 다음 알림 탭으로 남긴다.
            pendingBackgroundPhotoCount = count
            pendingBackgroundPhotoShots += max(photoImportBatchTotal, 1)
            endPhotoImportBatch()
        }
physicalPhotoTransferTask?.cancel(); physicalPhotoTransferTask = nil
        physicalPhotoImportActive = false
        cameraPhotoWaitTask?.cancel(); cameraPhotoWaitTask = nil
        waitingForGlassesPhoto = false
        guard let id = glassesCameraPhotoObserver else { return }
        glassesCameraPhotoObserver = nil
        stopObservingGlassesCameraPhotos?(id)
    }

    func reload() async {
        guard !isBusy else { return }
        let ticket = UUID(); reloadGeneration = ticket
        let sequence = restoreSequence
        do {
            let fresh = try await repository.load()
            guard ticket == reloadGeneration, !isBusy else { return }
            library = fresh; storageError = nil
            if sequence == restoreSequence { restoredContentPending = false }
            if let id = selectedPhoto?.id { selectedPhoto = fresh.photos.first { $0.id == id } }
            if selectedPhoto == nil { preview = nil }
            if let id = selectedRecord?.id { selectedRecord = fresh.records.first { $0.id == id } }
        } catch {
            guard ticket == reloadGeneration else { return }
            storageError = "저장 자료를 읽지 못했어요. 기존 파일은 그대로 보관되어 있습니다."
        }
}

    enum TaskCompletionResult { case saved, notFound, saveFailed }

    @discardableResult
    func setMeetingTaskCompletion(recordID: UUID, index: Int, completed isComplete: Bool) async -> TaskCompletionResult {
        guard var record = selectedRecord, record.id == recordID, record.kind == .meeting else { return .notFound }
        if record.taskCandidates.isEmpty { record.taskCandidates = MeetingRecordPolicy.taskCandidates(from: record.summary) }
        guard record.taskCandidates.indices.contains(index) else { return .notFound }
        var completed = Set(record.completedTaskIndexes)
        if isComplete { completed.insert(index) } else { completed.remove(index) }
        record.completedTaskIndexes = completed.sorted()
        do {
            try await repository.saveRecord(record)
            if let position = library.records.firstIndex(where: { $0.id == recordID }) { library.records[position] = record }
            else { library.records.insert(record, at: 0) }
            if selectedRecord?.id == recordID { selectedRecord = record }
            storageError = nil
            return .saved
        } catch {
            storageError = "할 일을 저장하지 못했어요. 다시 시도해 주세요."
            return .saveFailed
        }
    }

func loadConversationHistory() async throws -> [LibraryRecord] {
        try await repository.load().records
            .filter { $0.kind == .aiConversation }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func renameConversation(_ records: [LibraryRecord], to title: String) async throws {
        guard var first = records.first, first.kind == .aiConversation else { return }
        first.title = title
        try await repository.saveRecord(first)
    }

    func deleteConversation(_ records: [LibraryRecord]) async throws {
        for record in records where record.kind == .aiConversation {
            try await repository.deleteRecord(id: record.id)
        }
    }

    func importPhoto(_ item: PhotosPickerItem) {
        let locationUserID = Auth.auth().currentUser?.uid
        stopPhotoAnalysis()
        camera.stop()
        begin("사진을 가져오고 있어요") { [self] ticket in
            guard let picked = try await item.loadTransferable(type: PickedPhoto.self) else { throw PhotoProcessingError.unsupportedImage }
            try requireCurrent(ticket)
            let jpeg = try await photoProcessor.prepare(picked.data)
            try requireCurrent(ticket)
            let saved = try await repository.importJPEG(jpeg)
            let assetLocation = item.itemIdentifier.flatMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject?.location }
            if let point = GalleryCoordinate.embedded(in: picked.data) ?? assetLocation.map({ GalleryCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }) {
                GalleryPhotoLocations.shared.record(point, for: "phone-\(saved.id)", userID: locationUserID)
            }
            // PhotosPicker supplies an existing Photos asset, even when its identifier is unavailable.
            try await repository.markPhotoAlreadySaved(id: saved.id, identifier: item.itemIdentifier ?? "photos-picker-\(saved.id)")
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot; selectedPhoto = snapshot.photos.first { $0.id == saved.id }; preview = UIImage(data: jpeg); photoQuestion = ""
        }
    }
    /// 안경 버튼 알림을 탭했을 때: 카메라 화면을 열고 사진 또는 동영상 탭을 고른다 (#365).
    func openCameraFromGlassesButton(video: Bool) {
        pendingCameraVideoTab = video
        open(.camera)
    }
    /// 백그라운드 사진 감시 (#365). 안경은 버튼 이벤트를 보내지 않으므로, 카메라 화면과 같은 방식(사진 개수 증가)으로
    /// 촬영을 감지한다. 사진을 조용히 가져와 저장하고 "사진 확인" 알림만 보낸다.
    func startBackgroundPhotoWatch() {
        backgroundPhotoImport = true
        armCameraPhotoObservation()
        #if DEBUG
        NSLog("[TanosiBLE] background photo watch armed=%d", glassesCameraPhotoObserver != nil ? 1 : 0)
        #endif
    }
    /// 앱이 화면으로 돌아오면 감시를 끝낸다. 진행 중인 전송은 끝까지 두고, 끝나면 화면 흐름으로 사진을 연다.
    func stopBackgroundPhotoWatch() {
        guard backgroundPhotoImport else { return }
        backgroundPhotoImport = false
        // 감시는 끄지 않는다 (#365). 화면이 켜진 동안 카메라·동영상 화면에서 찍은 사진은 알림 없이 바로 가져온다.
        // (RootView가 활성화 때 감시를 켜는데, 여기서 끄면 순서에 따라 감시가 꺼진 채로 남아 알림으로만 들어왔다.)
    }
    /// 백그라운드에서 받지 못한 사진 알림을 탭했을 때: 카메라 화면에서 그 사진을 가져온다.
    func importPendingGlassesPhoto() {
        open(.camera)
        // #422: 이미 받고 있으면 알림을 다시 눌러도 처음부터 다시 연결하지 않는다. 카메라 화면의 진행 창만 보여 준다.
        if physicalPhotoTransferTask != nil || physicalImportWatch != nil {
            NSLog("[TanosiBLE] #422 photo import already running; notification tap only opens progress")
            GlassesButtonLaunch.shared.clearPhotoPending()
            return
        }
        guard let count = pendingBackgroundPhotoCount else {
            // 보관함에서 이미 모두 가져온 뒤 남아 있던 알림을 눌렀다 (#394). 같은 사진을 다시 받지 않고 알린다.
            if glassesMediaImportedByGallery { notice = "이미 가져온 사진이에요. 보관함에서 확인해 주세요." }
            return
        }
        guard physicalPhotoTransferTask == nil else { return }
        pendingBackgroundPhotoCount = nil
        // 미뤄 둔 사진을 모두 차례로 가져온다. 남은 알림은 한꺼번에 정리한다.
        let shots = max(pendingBackgroundPhotoShots, 1)
        pendingBackgroundPhotoShots = 0; conversationPhotoShots = 0
        photoNoticeDebounce?.cancel(); photoNoticeDebounce = nil
        photoImportBatchTotal = shots
        photoImportBatchLabel = shots > 1 ? "\(shots)장" : nil
        GlassesButtonLaunch.shared.clearPhotoPending()
        stopCameraPhotoObservation()
        waitingForGlassesPhoto = true
        photoHotspotRetries = 0
        // #422: 알림창에 진행을 보여 주고, 백그라운드로 가도 멈추지 않게 지금(앱 화면) 유지 장치를 켠다.
        trackPhysicalPhotoImport(shots: shots)
        // 영상 가져오기가 안경 Wi-Fi를 쓰는 중이면 끝난 뒤 시작한다 (#365). 바로 시작하면 "이전 안경 Wi-Fi 연결을
        // 정리하고 있어요" 오류로 % 화면 없이 실패했다. 기다리는 동안에도 % 화면(연결 중)을 보여 준다.
        physicalPhotoImportPercent = 0
        physicalPhotoImportActive = true
        Task { [weak self] in
            for _ in 0..<300 {
                guard let self, self.gallery.busy else { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self, self.waitingForGlassesPhoto, self.physicalPhotoTransferTask == nil else { return }
            // 호출어 대기가 안경 마이크(미디어 사용권)를 잡고 있으면 사진 가져오기가 10초 기다리다 실패하고 알림만
            // 다시 올라왔다 (#365). 가져오는 동안 대기를 잠시 멈추고, 끝나면 다시 켠다.
            // #377: a voice conversation on the glasses (after "타노시") keeps their microphone, and the photo import
            // then failed ("안경에서 촬영 사진을 가져오지 못했어요"). It ends for the import and standby comes back after.
            let conversationPaused = await self.pauseConversationForMedia?() ?? false
            let wakePaused = await self.pauseWakeForMedia?() ?? false
            guard self.waitingForGlassesPhoto, self.physicalPhotoTransferTask == nil else {
                if wakePaused { await self.resumeWakeAfterMedia?() }
                if conversationPaused { await self.resumeAfterConversationMedia?() }
                return
            }
            self.beginPhysicalPhotoTransfer(photoCount: count)
            guard wakePaused || conversationPaused else { return }
            for _ in 0..<900 where self.waitingForGlassesPhoto || self.physicalPhotoTransferTask != nil {
                try? await Task.sleep(for: .milliseconds(200))
            }
            if wakePaused { await self.resumeWakeAfterMedia?() } else { await self.resumeAfterConversationMedia?() }
        }
    }
    /// 사진·영상을 가져오는 동안 호출어 대기를 잠시 멈추고 다시 켠다 (TanosiApp이 연결, #365).
    var pauseWakeForMedia: (@MainActor () async -> Bool)?
    /// #409: before a glasses video starts, waits for interpretation that is still handing back the glasses microphone.
    var prepareGlassesVideo: (@MainActor () async -> Void)?
    /// #409: pauses the wake-word standby, which holds the glasses microphone, while the glasses record a video.
    var pauseWakeForVideo: (@MainActor () async -> Bool)?
    /// The standby was paused for the video in progress; it comes back when the recording ends.
    private var wakePausedForVideo = false
    /// #377: ends a glasses voice conversation for a photo import (true when it did) and brings standby back after.
    var pauseConversationForMedia: (@MainActor () async -> Bool)?
    var resumeAfterConversationMedia: (@MainActor () async -> Void)?
    var resumeWakeAfterMedia: (@MainActor () async -> Void)?
    /// 영상 가져오기도 호출어 대기를 잠시 멈춘 뒤 시작하고, 끝나면 다시 켠다 (#365).
    private func importLatestVideoPausingWake() {
        Task { [weak self] in
            guard let self else { return }
            let wakePaused = await self.pauseWakeForMedia?() ?? false
            self.gallery.importLatestVideoFromGlasses()
            guard wakePaused else { return }
            try? await Task.sleep(for: .milliseconds(500))
            for _ in 0..<1_800 where self.gallery.busy {
                try? await Task.sleep(for: .milliseconds(200))
            }
            await self.resumeWakeAfterMedia?()
        }
    }
    /// 안경 Wi-Fi가 직전 연결(영상 가져오기 등)을 정리하는 중이라 거절된 횟수 (#365). 잠시 뒤 다시 시도한다.
    private var photoHotspotRetries = 0
    private func endPhotoImportBatch() {
        photoImportBatchTotal = 0; photoImportBatchLabel = nil
    }
    /// 안경 버튼으로 찍은 사진·영상을 알림으로 미룰지 (#365). 카메라 탭이 열려 있을 때만 바로 % 화면으로 가져오고,
    /// 백그라운드이거나 AI 대화 등 다른 화면이면 알림을 보내 탭한 시점에 가져온다.
    private var deferGlassesMediaToNotification: Bool {
        UIApplication.shared.applicationState == .background || navigation.current != .camera
    }
    private var inBackgroundPhotoWatch: Bool {
        // 알림 센터를 내리거나 알림을 탭하는 동안(inactive)은 앱 화면으로 본다. 완전히 백그라운드일 때만 알림으로 미룬다.
        backgroundPhotoImport && UIApplication.shared.applicationState == .background
    }
    /// 저장 작업이 끝난 뒤 다음 촬영을 다시 감시한다.
    private func rearmBackgroundPhotoWatch() {
        Task { [weak self] in
            for _ in 0..<150 {
                guard let self, self.backgroundPhotoImport else { return }
                if !self.isBusy, self.physicalPhotoTransferTask == nil { self.armCameraPhotoObservation(); return }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    func openCamera() {
        guard navigation.current == .camera, !isBusy else { return }
        camera.open { [weak self] data in self?.importCapturedPhoto(data) }
    }
    func captureWithGlasses() {
        let locationUserID = Auth.auth().currentUser?.uid
        guard navigation.current == .camera, !isBusy else { return }
        guard canCaptureWithGlasses, captureGlassesPhoto != nil else {
            notice = "안경을 연결하고 다시 촬영해 주세요."
            return
        }
        stopCameraPhotoObservation()
        stopPhotoAnalysis(); camera.stop()
        begin("안경 카메라로 촬영하고 있어요", resource: .glassesMedia) { [self] ticket in
            guard let captureGlassesPhoto else { throw GlassesVisualPhotoFailure.unavailable }
            var data: Data?
            for _ in 0..<20 {
                do { data = try await captureGlassesPhoto(); break }
                catch GlassesVisualPhotoFailure.busy {
                    try await Task.sleep(for: .milliseconds(250))
                    try requireCurrent(ticket)
                }
            }
            guard let data else { throw GlassesVisualPhotoFailure.busy }
            try requireCurrent(ticket)
            let jpeg = try await photoProcessor.prepare(data)
            try requireCurrent(ticket)
            let saved = try await repository.importJPEG(jpeg)
            Task { @MainActor in
                await GalleryPhotoLocations.shared.recordCapture(data, id: saved.id, userID: locationUserID)
            }
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot
            openCapturedPhotoInGallery(saved)
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.startCameraPhotoObservation()
            }
        }
    }
    private func scheduleGlassesPhotoTimeout() {
        cameraPhotoWaitTask?.cancel()
        cameraPhotoWaitTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.waitingForGlassesPhoto else { return }
            self.waitingForGlassesPhoto = false
            self.notice = "안경에서 촬영 사진 데이터를 받지 못했어요. 안경 연결 상태를 확인한 뒤 다시 시도해 주세요."
        }
    }
    func leaveSelectedPhoto() {
        guard !isBusy else { return }
        stopPhotoAnalysis()
        let destination = photoReturnFeature
        photoReturnFeature = .camera
        selectedPhoto = nil; preview = nil; photoQuestion = ""
        if destination == .camera { openCamera() }
        else { open(destination) }
    }
    private func importCapturedPhoto(_ data: Data, stored: (@MainActor () -> Void)? = nil) {
        let locationUserID = Auth.auth().currentUser?.uid
        stopPhotoAnalysis()
        begin("촬영한 사진을 저장하고 있어요") { [self] ticket in
            let jpeg = try await photoProcessor.prepare(data)
            try requireCurrent(ticket)
            let saved = try await repository.importJPEG(jpeg)
            stored?()
            Task { @MainActor in
                await GalleryPhotoLocations.shared.recordCapture(data, id: saved.id, userID: locationUserID)
            }
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot
            openCapturedPhotoInGallery(saved)
        }
    }
    private func openCapturedPhotoInGallery(_ photo: LibraryPhoto) {
        if inBackgroundPhotoWatch {
            // 백그라운드: 화면을 바꾸지 않고 알림 탭으로 이 사진을 열게 한다 (#365).
            selectedPhoto = nil; preview = nil; photoQuestion = ""
            galleryPhotoToOpenID = photo.id
            Task { await GlassesButtonLaunch.shared.post(.photoReady) }
            rearmBackgroundPhotoWatch()
            return
        }
        selectedPhoto = nil
        preview = nil
        photoQuestion = ""
        galleryPhotoToOpenID = photo.id
        open(.gallery)
    }
    func clearGalleryPhotoToOpen(id: UUID) {
        if galleryPhotoToOpenID == id { galleryPhotoToOpenID = nil }
    }
    func selectPhoto(_ photo: LibraryPhoto) {
        stopPhotoAnalysis()
        let source = navigation.current
        let routeTicket = navigationGeneration
        begin("사진을 여는 중이에요") { [self] ticket in
            let data = try await repository.photoData(id: photo.id)
            try requireCurrent(ticket)
            guard routeTicket == navigationGeneration else { return }
            selectedPhoto = photo; preview = UIImage(data: data); photoQuestion = photo.analysis?.question ?? ""
            photoReturnFeature = source
            open(.camera)
        }
    }
    func readPhotoText() {
        guard let photo = selectedPhoto else { return }
        begin("사진 속 글자를 읽고 있어요", resource: .textRecognition) { [self] ticket in
            let data = try await repository.photoData(id: photo.id)
            try requireCurrent(ticket)
            let text = try await textRecognizer.recognize(jpeg: data)
            try requireCurrent(ticket)
            try await repository.saveRecognizedText(text, photoID: photo.id)
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot; selectedPhoto = snapshot.photos.first { $0.id == photo.id }
            if text.isEmpty { notice = "읽을 수 있는 글자가 없습니다." }
        }
    }
    func stopPhotoAnalysis() { photoAnalysis.stop(); photoSpeech.stop() }
    func analyzePhoto() {
        guard !isBusy, let photo = selectedPhoto else { return }
        photoSpeech.stop()
        photoAnalysis.start(photoID: photo.id, question: photoQuestion)
    }
    func deleteSelectedPhoto() {
        guard let photo = selectedPhoto else { return }
        stopPhotoAnalysis()
        begin("사진을 삭제하고 있어요") { [self] ticket in
            try await repository.deletePhoto(id: photo.id)
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot; selectedPhoto = nil; preview = nil; photoQuestion = ""
        }
    }
    func saveSelectedPhotoToPhotos() {
        guard let photo = selectedPhoto else { return }
        begin("사진 앱에 저장하고 있어요") { [self] ticket in
            let saved = try await exportPhotoToPhotos(id: photo.id)
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot
            selectedPhoto = snapshot.photos.first { $0.id == photo.id }
            notice = saved ? "iPhone 사진 앱에 저장되었습니다." : "이미 iPhone 사진 앱에 저장된 사진입니다."
        }
    }
    func exportPhotoToPhotos(id: UUID) async throws -> Bool {
        let data = try await repository.photoData(id: id)
        guard let attempt = try await repository.beginPhotoExport(id: id) else { return false }
        do {
            let receipt = try await photoExporter.export(photoID: id, jpeg: data)
            // Finish the durable receipt even when the screen disappears after Photos commits.
            let repository = self.repository
            try await Task.detached {
                try await repository.finishPhotoExport(id: id, attempt: attempt, outcome: .saved(receipt.localIdentifier))
            }.value
            return true
        } catch {
            let failure = error as? PhotoExportFailure
            let knownNotSaved = failure == .denied || failure == .invalidPhoto || failure == .failed || failure == .busy
            let repository = self.repository
            try? await Task.detached {
                try await repository.finishPhotoExport(id: id, attempt: attempt, outcome: knownNotSaved ? .notSaved : .unknown)
            }.value
            throw error
        }
    }
    func deleteSelectedRecord() {
        guard let record = selectedRecord else { return }
        deleteRecord(record)
    }
    func deleteRecord(_ record: LibraryRecord) {
        guard !meetings.isBusy, !voiceMemos.isBusy else { return }
        begin("기록을 삭제하고 있어요") { [self] ticket in
            if record.kind == .meeting { try await meetings.journal.delete(id: record.id) }
            try await repository.deleteRecord(id: record.id)
            let snapshot = try await repository.load()
            try requireCurrent(ticket)
            library = snapshot
            if selectedRecord?.id == record.id { selectedRecord = nil }
            if let id = selectedPhoto?.id { selectedPhoto = snapshot.photos.first { $0.id == id } }
        }
    }
    func searchPlaces() {
        cancelRoute(); places = []; emptyPlaceSearchQuery = nil; notice = nil
        guard navigationSearchConsented else { notice = NavigationFailure.consentRequired.message; return }
        let query: String
        do { query = try NavigationInput.query(destinationQuery) }
        catch { notice = NavigationFailure.invalidInput.message; return }
        let mode = preferences.travelMode
        let nearby = conversationNearbySearch
        conversationNearbySearch = false
        begin("목적지를 찾고 있어요", feature: .navigation) { [self] ticket in
            let results: [PlaceCandidate]
            if nearby {
                let origin = try await NavigationLocation().currentPoint()
                try requireCurrent(ticket)
                results = try await placeSearch.searchNearby(query: query, origin: origin)
            } else {
                results = try await placeSearch.search(query: query, mode: mode)
            }
            try requireCurrent(ticket)
            // An edited query must not display results belonging to the old query.
            guard destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query,
                  preferences.travelMode == mode else { return }
            places = results
            emptyPlaceSearchQuery = results.isEmpty ? query : nil
        }
    }
    func allowNavigationSearch() {
        navigationConsent.grant(); navigationSearchConsented = true
        defaults.set(true, forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.searchConsentKey))
    }
    func revokeNavigationSearch() {
        navigationConsent.revoke(); navigationSearchConsented = false
        cancelRoute()
        defaults.set(false, forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.searchConsentKey))
        if taskFeature == .navigation { cancelPendingWork() }
        places = []
    }

    func allowNavigationRoutes() {
        routeConsent.grant(); navigationRouteConsented = true
        defaults.set(true, forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.routeConsentKey))
    }
    func domesticRoute(origin: NavigationPoint, destination: PlaceCandidate, mode: TravelMode) async throws -> NavigationRoute? {
        guard navigationRouteConsented else { throw NavigationFailure.consentRequired }
        return try await KakaoRouteService(consent: routeConsent)
            .routes(origin: origin, destination: destination, mode: mode).first
    }
    func revokeNavigationRoutes() {
        routeConsent.revoke(); navigationRouteConsented = false
        defaults.set(false, forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.routeConsentKey)); cancelRoute(stopGuidance: true)
    }
    func prepareWalkingGreeting() {
        guard navigation.current == .navigation, preferences.travelMode == .walk,
              navigationRouteConsented else { return }
        if walkingGreetingWarmup == nil {
            let greeting = WalkingSpeech(gate: walkingAudio)
            walkingGreetingWarmup = greeting
            greeting.prepareLatest("안내를 시작합니다.")
        }
    }
    func selectWalkingRouteMode(_ mode: WalkingRouteMode) {
        guard walking?.phase != .running, walking?.phase != .arriving else { return }
        if routePlanner.selectWalkingMode(mode) {
            walkingRouteMode = mode
            if let route = routePlanner.routes.first, let destination = routePlanner.destination {
                walkingStartupWarmup?.prepareLatest(WalkOnRouteBriefing.text(for: route, destinationName: destination.name))
            }
            return
        }
        if routePhase == .ready, walkingModeFailures[mode] == nil { return }
        if routePlanner.loadWalkingMode(mode, onReady: { [weak self] in self?.walkingRouteMode = mode }) { return }
        guard routePhase != .ready else { return }
        let destination = routeDestination
        walkingRouteMode = mode
        cancelRoute()
        if let destination, navigationRouteConsented { previewRoute(destination, origin: selectedRouteOrigin) }
    }
    func previewMapPlaceFromConversation(_ place: PlaceCandidate) async throws -> MapPlacePreview {
        guard navigation.current == .navigation || navigation.current == .overseasNavigation,
              UIApplication.shared.applicationState == .active else { throw CancellationError() }
        mapAIPlace = place
        if navigation.current == .overseasNavigation {
            return .init(message: "Google 지도에 장소를 표시했어요.")
        }
        guard navigationRouteConsented else {
            return .init(message: "지도에 장소를 표시했어요. 예상 도보 시간은 경로 조회 동의 후 확인할 수 있어요.")
        }
        routePlanner.preview(place, mode: .walk, walkingMode: .broadFirst)
        // shortcut: wait up to 20 seconds for this foreground preview; a later answer can read the completed route.
        for _ in 0..<200 {
            try Task.checkCancellation()
            guard navigation.current == .navigation, routePlanner.destination == place else { throw CancellationError() }
            if routePlanner.phase == .ready, let route = routePlanner.routes.first {
                return .init(distanceMeters: route.totalDistanceMeters, timeSeconds: route.totalTimeSeconds,
                             message: "카카오 도보 경로를 지도에 표시했어요.")
            }
            if routePlanner.phase == .failed {
                return .init(message: routePlanner.failure?.message ?? "도보 경로를 확인하지 못했어요.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return .init(message: "지도에 장소를 표시했어요. 도보 경로는 아직 계산 중이에요.")
    }

    func receiveMapAINearbyPlaces(_ places: [PlaceCandidate], shoppingPlaces: [PlaceCandidate] = [], at point: NavigationPoint, address: String?) {
        guard navigation.current == .navigation, navigationRouteConsented else { return }
        mapAINearbyPlaces = .init(point: point, places: places, shoppingPlaces: shoppingPlaces, address: address,
                                  recordedAtMS: Int64(Date().timeIntervalSince1970 * 1_000))
    }

    func clearMapAIContext() {
        mapAINearbyPlaces = nil
        mapAIPlace = nil
        mapAIRouteConfirmation = nil
    }

    func requestMapAIRouteConfirmation(_ place: PlaceCandidate) {
        guard navigation.current == .navigation || navigation.current == .overseasNavigation,
              UIApplication.shared.applicationState == .active else { return }
        mapAIRouteConfirmation = place
    }

    func clearMapAIRouteConfirmation() {
        mapAIRouteConfirmation = nil
    }

    func showClaudeOverseasDestination(_ place: PlaceCandidate) { claudeOverseasDestination = place }
    func clearClaudeOverseasDestination() { claudeOverseasDestination = nil }

    func previewRoute(_ place: PlaceCandidate, origin: PlaceCandidate? = nil) {
        guard navigation.current == .navigation, !isBusy else { return }
        mapAIPlace = nil
        cancelRoute()
if preferences.travelMode == .walk {
            prepareWalkingGreeting()
let warmup = WalkingSpeech(gate: walkingAudio)
walkingStartupWarmup = warmup
}
        selectedRouteOrigin = origin
        let originPoint = origin.flatMap { try? NavigationPoint(latitude: $0.latitude, longitude: $0.longitude) }
routePlanner.preview(place, mode: preferences.travelMode, walkingMode: walkingRouteMode,
manualOrigin: originPoint, allWalkingModes: preferences.travelMode == .walk)
    }
    func startWalking(_ place: PlaceCandidate) {
        guard navigation.current == .navigation, preferences.travelMode == .walk, !isBusy, navigationRouteConsented else { return }
let previewRoute = routePlanner.phase == .ready && routePlanner.mode == .walk && routePlanner.destination == place
? routePlanner.routes.first : nil
let previewOrigin = routePlanner.origin
        if let previewRoute {
            let greeting = walkingGreetingWarmup ?? WalkingSpeech(gate: walkingAudio)
            let briefing = walkingStartupWarmup ?? WalkingSpeech(gate: walkingAudio)
            let status = WalkingSpeech(gate: walkingAudio)
            walkingGreetingWarmup = nil
            walkingStartupWarmup = nil
            cancelRoute(stopGuidance: true)
            walkingStartupStatusSpeaker = status
            walkingStartupBriefingFinished = false
            let text = WalkOnRouteBriefing.text(for: previewRoute, destinationName: place.name)
            greeting.prepareOpeningAndBriefing(text, briefingSpeaker: briefing)
            let request = walkingRequest
            let beginBriefing: @MainActor () -> Void = { [weak self, weak status] in
                guard let self, let status, self.walkingRequest == request,
                      self.walkingStartupStatusSpeaker === status else { return }
                status.onFailure = nil
                self.installWalking(route: previewRoute, destination: place, origin: previewOrigin,
                                    startupSpeaker: greeting, initialBriefingSpeaker: briefing,
                                    initialBriefingPlaying: true)
                greeting.speakOpeningAndBriefing(text, briefingSpeaker: briefing,
                    onAudioReady: { [weak self, weak status] in
                        guard let self, let status else { return }
                        self.stopWalkingWaitNotices(status: status, ticket: request)
                    }) { [weak self] in
                    guard let self else { return }
                    self.walkingStartupBriefingFinished = true
                    self.walkingStartupSession?.completeInitialBriefing()
                }
            }
            status.onFailure = beginBriefing
            status.speakStartupStatus(completion: beginBriefing)
            return
        }
        let greeting = walkingGreetingWarmup ?? WalkingSpeech(gate: walkingAudio)
        let briefing = walkingStartupWarmup ?? WalkingSpeech(gate: walkingAudio)
        let status = WalkingSpeech(gate: walkingAudio)
        walkingGreetingWarmup = nil
        walkingStartupWarmup = nil
        cancelRoute(stopGuidance: true)
        walkingStartupStatusSpeaker = status
        walkingStartupBriefingFinished = false
        let ticket = walkingRequest, previous = walking
        var statusFinished = false
        var pendingRoute: NavigationRoute?
        var pendingOrigin: NavigationPoint?
        let startIfReady: @MainActor () -> Void = { [weak self, weak status] in
            guard let self, let status, self.walkingRequest == ticket,
                  self.walkingStartupStatusSpeaker === status,
                  statusFinished, let route = pendingRoute else { return }
            self.installWalking(route: route, destination: place, origin: pendingOrigin,
                                startupSpeaker: greeting, initialBriefingSpeaker: briefing,
                                initialBriefingPlaying: true)
            let text = WalkOnRouteBriefing.text(for: route, destinationName: place.name)
            greeting.speakOpeningAndBriefing(text, briefingSpeaker: briefing,
                onAudioReady: { [weak self, weak status] in
                    guard let self, let status else { return }
                    self.stopWalkingWaitNotices(status: status, ticket: ticket)
                }) { [weak self] in
                guard let self else { return }
                self.walkingStartupBriefingFinished = true
                self.walkingStartupSession?.completeInitialBriefing()
            }
        }
        let finishStatus: @MainActor () -> Void = { [weak self] in
            guard let self, self.walkingRequest == ticket,
                  self.walkingStartupStatusSpeaker === status else { return }
            statusFinished = true
            status.onFailure = nil
            startIfReady()
            if pendingRoute == nil { self.startWalkingWaitNotices(status: status, ticket: ticket) }
        }
        status.onFailure = finishStatus
        status.speakStartupStatus(completion: finishStatus)
        walkingStartTask = Task { [weak self] in
            await previous?.waitUntilStopped()
            guard let self, !Task.isCancelled, walkingRequest == ticket else { return }
            let originPoint = selectedRouteOrigin.flatMap {
                try? NavigationPoint(latitude: $0.latitude, longitude: $0.longitude)
            }
            routePlanner.preview(place, mode: .walk, walkingMode: walkingRouteMode,
                                 manualOrigin: originPoint) { [weak self] routes in
                guard let self, walkingRequest == ticket, navigation.current == .navigation,
                      preferences.travelMode == .walk, navigationRouteConsented,
                      let route = routes.first else { return }
                pendingRoute = route
                pendingOrigin = routePlanner.origin
                greeting.prepareOpeningAndBriefing(
                    WalkOnRouteBriefing.text(for: route, destinationName: place.name),
                    briefingSpeaker: briefing)
                startIfReady()
            }
            walkingStartTask = nil
        }
    }
    private func startWalkingWaitNotices(status: WalkingSpeech, ticket: UUID) {
        guard walkingWaitNoticeTask == nil else { return }
        walkingWaitNoticeTask = Task { @MainActor [weak self, weak status] in
            let started = WalkingClock.seconds
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(7))
                guard !Task.isCancelled, let self, let status,
                      self.walkingRequest == ticket,
                      self.walkingStartupStatusSpeaker === status else { return }
                if WalkingClock.seconds - started >= 30 {
                    self.cancelRoute(stopGuidance: true)
                    self.routeMessage = "경로 안내를 준비하지 못했어요. 다시 시도해 주세요."
                    return
                }
                status.speakWaitingStatus()
            }
        }
    }
    private func stopWalkingWaitNotices(status: WalkingSpeech, ticket: UUID) {
        guard walkingRequest == ticket, walkingStartupStatusSpeaker === status else { return }
        walkingWaitNoticeTask?.cancel(); walkingWaitNoticeTask = nil
        status.stop(); walkingStartupStatusSpeaker = nil
    }
    // MARK: Claude requests (run while TANOCI is in the background; the user asked in the Claude app)

    /// Place search for Claude. `origin` comes from the Claude keep-alive location, so it works in the background.
    func claudeSearchPlaces(query: String, near origin: NavigationPoint?) async throws -> [PlaceCandidate] {
        guard navigationSearchConsented else { throw NavigationFailure.consentRequired }
        let text = try NavigationInput.query(query)
        if let origin { return try await placeSearch.searchNearby(query: text, origin: origin) }
        return try await placeSearch.search(query: text, mode: .walk)
    }

    /// Starts walking guidance from a route Claude already computed. Unlike the screen flows this does not require
    /// the navigation screen to be open; the running guidance continues in the background as it does after screen lock.
    func startClaudeWalking(route: NavigationRoute, destination: PlaceCandidate, origin: NavigationPoint?, domestic: Bool) -> Bool {
        guard navigationRouteConsented, route.mode == .walk, !isBusy,
              WalkingGeometryPolicy.inspect(route, destination: destination).reason == .ready else { return false }
        cancelRoute(stopGuidance: true)
        installWalking(route: route, destination: destination, origin: origin, useKakaoLandmarks: domestic)
        return walking?.phase == .running || walking?.phase == .arriving
    }

    func startOverseasWalking(route: NavigationRoute, destination: PlaceCandidate, origin: NavigationPoint?) -> Bool {
        guard navigation.current == .overseasNavigation, navigationRouteConsented,
              route.mode == .walk, !isBusy, UIApplication.shared.applicationState == .active,
              WalkingGeometryPolicy.inspect(route, destination: destination).reason == .ready else { return false }
        cancelRoute(stopGuidance: true)
        installWalking(route: route, destination: destination, origin: origin, useKakaoLandmarks: false)
        return walking?.phase == .running || walking?.phase == .arriving
    }

    private func installWalking(route: NavigationRoute, destination: PlaceCandidate, origin: NavigationPoint?,
                                useKakaoLandmarks: Bool = true,
                                startupSpeaker: WalkingSpeech? = nil, initialBriefingSpeaker: WalkingSpeech? = nil,
                                routeBriefingAlreadyPrepared: Bool = false, initialBriefingPlaying: Bool = false) {
        walkingStartupStatusSpeaker?.stop()
        walkingStartupStatusSpeaker = nil
        let speaker = startupSpeaker ?? WalkingSpeech(gate: walkingAudio)
        let session = WalkingGuidanceSession(route: route, destination: destination, origin: origin,
            location: WalkingLocation(), speaker: speaker,
            initialBriefingSpeaker: initialBriefingSpeaker,
            landmarkSearch: useKakaoLandmarks ? KakaoLandmarkClient(consent: routeConsent) : nil,
            now: { WalkingClock.milliseconds })
        walking = session
        session.onChange = { [weak self, weak session] in
            guard let self, let session, walking === session else { return }
            walkingNotifications.refresh(); objectWillChange.send()
        }
        session.start(initialGreetingAlreadySpoken: initialBriefingPlaying,
                      routeBriefingAlreadyPrepared: routeBriefingAlreadyPrepared,
              initialBriefingAlreadyPlaying: initialBriefingPlaying)
        if startupSpeaker != nil, initialBriefingPlaying {
            walkingStartupSpeaker = nil
            walkingStartupSession = session
if walkingStartupBriefingFinished {
                session.completeInitialBriefing()
                walkingStartupSession = nil
            }
        }
        if session.phase == .running || session.phase == .arriving { walkingNotifications.bind(session) }
    }
    func beginConversationGuidance(destination: PlaceCandidate) {
        routeDestination = destination
        routePhase = .locating
        routeMessage = nil
        walkingStartupStatusSpeaker?.stop()
        let status = WalkingSpeech(gate: walkingAudio)
        walkingStartupStatusSpeaker = status
        status.onFailure = { [weak status] in
            status?.onFailure = nil
            status?.speakStartupStatus(completion: {})
        }
        status.speakLatest("최적의 길을 찾는 중입니다. 잠시만 기다려 주세요.") { [weak self, weak status] in
            guard let self, let status, walkingStartupStatusSpeaker === status else { return }
            walkingStartupStatusSpeaker = nil
        }
    }
    func failConversationGuidance(_ message: String) {
        routePhase = .failed
        routeMessage = message
        walkingStartupStatusSpeaker?.stop()
        walkingStartupStatusSpeaker = nil
    }
    func resolveConversationDestinations(named destination: String, replies: [String] = []) async throws -> [PlaceCandidate] {
        guard navigationSearchConsented else { throw NavigationFailure.consentRequired }
        let query = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw NavigationFailure.invalidInput }
        if navigation.current == .overseasNavigation {
            let origin: NavigationPoint
            if let mapAIOriginOverride { origin = mapAIOriginOverride }
            else { origin = try await NavigationLocation().currentPoint() }
            return try await GoogleMapPlaces.search(query, near: origin)
        }
        if !ConversationNavigationRequest.hasExplicitLocation(query) {
            let origin = try await NavigationLocation().currentPoint()
            let nearby = try await placeSearch.searchNearby(query: query, origin: origin)
            guard let place = ConversationNavigationRequest.nearestMatchingDestination(query, in: nearby, from: origin) else {
                throw NavigationFailure.destinationUnavailable
            }
            return [place]
        }
        let roads = ConversationNavigationRequest.mentionedRoadAddresses(for: query, in: replies)
        let terms = ConversationNavigationRequest.destinationSearchQueries(query) + roads
        var searchResults: [PlaceCandidate] = []
        for term in terms {
            let places = try await placeSearch.search(query: term, mode: preferences.travelMode)
            let candidates = ConversationNavigationRequest.guidanceSearchCandidates(
                query, in: places, requiredRoad: roads.contains(term) ? term : nil)
            if candidates.matched { return candidates.places }
            if searchResults.isEmpty { searchResults = candidates.places }
        }
        guard !searchResults.isEmpty else { throw NavigationFailure.destinationUnavailable }
        return searchResults
    }
    func resolveConversationMapPlace(named name: String, address: String? = nil,
                                     reference: NavigationPoint? = nil) async throws -> PlaceCandidate? {
        guard navigationSearchConsented else { throw NavigationFailure.consentRequired }
        var origin = reference
        if origin == nil, address == nil, !ConversationNavigationRequest.hasExplicitLocation(name) {
            do { origin = try await NavigationLocation().currentPoint() }
            catch is CancellationError { throw CancellationError() }
            catch { origin = nil }
        }
        if let origin, address == nil {
            let nearby = try await placeSearch.searchNearby(query: name, origin: origin)
            let matches = ConversationNavigationRequest.guidanceSearchCandidates(name, in: nearby)
            let requested = name.lowercased().filter { $0.isLetter || $0.isNumber }
            let candidates = (matches.matched ? matches.places : nearby.filter {
                requested.count >= 2 && $0.name.lowercased().filter { $0.isLetter || $0.isNumber }.contains(requested)
            }).filter { !$0.address.isEmpty }
            if !candidates.isEmpty {
                let ranked = candidates.compactMap { place -> (PlaceCandidate, Double)? in
                    guard let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return nil }
                    return (place, WalkOnRouteGeometry.distance(origin, point))
                }.sorted { $0.1 < $1.1 }
                if let first = ranked.first, first.1 <= 5_000,
                   (ranked.count == 1 || ranked[1].1 - first.1 > 250) { return first.0 }
            }
        }
        let queries = [address.map { "\(name) \($0)" }, name, address].compactMap { $0 }
        for query in queries {
            let results = try await placeSearch.search(query: query, mode: preferences.travelMode)
                .filter { !$0.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let matches = ConversationNavigationRequest.guidanceSearchCandidates(name, in: results)
            let candidates: [PlaceCandidate]
            if matches.matched { candidates = matches.places }
            else if origin != nil, let brand = name.split(whereSeparator: \.isWhitespace).first {
                candidates = results.filter { $0.name.localizedCaseInsensitiveContains(String(brand)) }
            } else { continue }
            if matches.matched && candidates.count == 1 { return candidates[0] }
            if let address,
               let road = address.range(of: #"[가-힣0-9]+(?:대로|로|길)\s*\d+(?:-\d+)?"#, options: .regularExpression) {
                let street = String(address[road]).filter { !$0.isWhitespace }
                let sameStreet = candidates.filter { $0.address.filter { !$0.isWhitespace }.contains(street) }
                if sameStreet.count == 1 { return sameStreet[0] }
            }
            if let origin {
                let nearby = candidates.compactMap { place -> (PlaceCandidate, Double)? in
                    guard let point = try? NavigationPoint(latitude: place.latitude, longitude: place.longitude) else { return nil }
                    return (place, WalkOnRouteGeometry.distance(origin, point))
                }.sorted { $0.1 < $1.1 }
                if let first = nearby.first, first.1 <= 5_000,
                   (nearby.count == 1 || nearby[1].1 - first.1 > 250) { return first.0 }
            }
        }
        return nil
    }

    func setMapAIOriginOverride(_ point: NavigationPoint?) {
        mapAIOriginOverride = point
    }
    func startWalkingFromConversation(_ place: PlaceCandidate) async throws -> ConversationWalkingResult {
        guard canStartConversationWalking else { return .init(failure: .foregroundRequired) }
        guard !conversationWalking.isBusy else { return .init(failure: .busy) }
        let requestID = UUID()
        conversationDestinationRequestID = requestID
        routeDestination = place
        defer {
            if conversationDestinationRequestID == requestID { routeDestination = place }
        }
        let result = try await conversationWalking.run(place)
        routeMessage = result.detail ?? result.failure?.message
        return result
    }
    func cancelConversationWalking() {
        conversationDestinationRequestID = UUID()
        conversationWalking.cancel()
    }
    func navigationToolState() throws -> String {
        try NavigationConversationSnapshot.json(session: walking,
            preparing: conversationWalking.isBusy || walkingStartTask != nil || routePlanner.phase == .locating || routePlanner.phase == .loading,
            message: routeMessage, nowMilliseconds: WalkingClock.milliseconds)
    }
    func stopWalkingFromConversation() async -> Bool {
        let previous = walking
        cancelRoute(stopGuidance: true)
        let request = walkingRequest
        await previous?.waitUntilStopped()
        // A user may have started another route while native speech retired.
        guard walking === previous, walkingRequest == request else { return false }
        return previous == nil || previous?.phase == .finished
    }
    func stopWalking() { cancelRoute(stopGuidance: true) }
    func endWalkingNavigation() {
        cancelRoute(stopGuidance: true)
        walking = nil
        walkingNotifications.refresh()
    }
    func cancelRoute(stopGuidance: Bool = false) {
        walkingWaitNoticeTask?.cancel(); walkingWaitNoticeTask = nil
        walkingStartupSpeaker?.stop(); walkingStartupSpeaker = nil
        walkingStartupStatusSpeaker?.stop(); walkingStartupStatusSpeaker = nil
walkingStartupWarmup?.stop(); walkingStartupWarmup = nil
        if stopGuidance {
            walkingGreetingWarmup?.stop(); walkingGreetingWarmup = nil
        }
        if stopGuidance {
            walkingStartupSession = nil; walkingStartupBriefingFinished = false
        }
        cancelConversationWalking()
        walkingRequest = UUID(); walkingStartTask?.cancel(); walkingStartTask = nil
        routePlanner.cancel(); if stopGuidance { walking?.stop() }
    }
    private func invalidateNavigationChoice() {
        places = []; cancelRoute()
        if taskFeature == .navigation { cancelPendingWork() }
    }
    func suspend() {
        conversationStateUpdater.cancelPending()
        // #422: 알림을 눌러 시작한 사진 가져오기는 앱을 살려 둘 수 있으면 백그라운드에서도 끝까지 받는다.
        // 다 받으면 "사진 확인" 알림이 오고, 누르면 그 사진이 바로 열린다(openCapturedPhotoInGallery).
        let keepPhotoImport = keepsPhysicalPhotoImportInBackground
        if physicalImportWatch != nil {
            NSLog("[TanosiBLE] #422 background with photo import keep=%d keepAlive=%d", keepPhotoImport ? 1 : 0,
                  physicalImportKeepAlive.isRunning ? 1 : 0)
        }
        if !keepPhotoImport { stopCameraPhotoObservation() }
        stopPhotoAnalysis()
        // A completed preview is safe to keep in memory across backgrounding.
        // Only an in-flight location/network request needs cancellation.
        if routePhase == .locating || routePhase == .loading {
            cancelRoute(stopGuidance: false)
        }
        walkingNotifications.setBackground(true)
        camera.stop()
        voiceMemos.suspend(title: memoTitle)
        gallery.enterBackground()
        cancelPendingWork()
    }
    func resume() {
        // #422: 백그라운드에서 멈춘 가져오기는 앱을 열면 진행 화면과 함께 이어 받는다.
        let pausedGalleryImport = gallery.pausedImportIsLatestVideo
        stopBackgroundPhotoWatch(); walkingNotifications.setBackground(false); gallery.resume(); voiceMemos.resume(); timeMachineCapture.storeLockedClips(); timeMachineKeepAlive.appBecameActive()
        if let latestVideo = pausedGalleryImport {
            // 보관함 가져오기는 갤러리의 % 화면, 최신 영상은 동영상 화면의 % 화면에서 보인다.
            if latestVideo { openCameraFromGlassesButton(video: true) } else { open(.gallery) }
        }
        resumePausedPhysicalPhotoImport()
    }

    // MARK: 타임머신 화면 밖·백그라운드 유지 (#392)

    /// 다른 화면에 있을 때 저장이 끝난 타임머신 영상. 상단 안내의 "보기"로 연다.
    @Published var timeMachineSavedVideoID: UUID?
    /// 백그라운드에서 저장한 영상. 알림을 탭하면 연다.
    private var timeMachineNotifiedVideoID: UUID?
    /// 타임머신이 켜진 동안(연결·준비 중 포함) 앱이 백그라운드에서 멈추지 않게 한다 (#392 1차 피드백).
    /// Claude 연동과 같은 위치 기반 유지(100m 정확도)를 쓴다. 오디오 세션과 부딪히지 않는다.
    private let timeMachineKeepAlive = ClaudeKeepAlive()
    private var timeMachineKeepAliveWatch: AnyCancellable?
    private var timeMachineKeepAliveCheck = false

    // MARK: 안경 버튼·알림 사진 가져오기의 백그라운드 유지 (#422)

    /// 사진을 받는 동안 앱이 백그라운드에서 멈추지 않게 한다. 앱 화면에서 켜야 하며 위치 권한이 없으면 켜지지 않는다.
    private let physicalImportKeepAlive = ClaudeKeepAlive()
    private var physicalImportWatch: Task<Void, Never>?
    /// 백그라운드에서 받지 못해 알림창에 "멈췄어요"를 남긴 사진 가져오기. 앱을 열면 이어 받는다.
    private var physicalPhotoImportPaused = false
    private func resumePausedPhysicalPhotoImport() {
        guard physicalPhotoImportPaused else { return }
        physicalPhotoImportPaused = false
        // 알림을 눌러 이미 다시 받기 시작했으면 그 진행이 알림창을 이어 쓴다.
        guard physicalImportWatch == nil else { return }
        guard pendingBackgroundPhotoCount != nil else { GlassesImportLiveActivity.shared.end(); return }
        // 카메라 화면의 % 화면으로 남은 사진을 가져온다(앱이 완전히 켜진 뒤 시작).
        resumePendingGlassesImports(videos: false)
    }
    /// 위치 권한이 없어 유지 장치가 켜지지 않아도, iOS가 주는 백그라운드 시간(약 30초) 동안은 계속 받는다.
    /// 사진 한 장은 보통 20초 안에 받는다. 시간이 다 되면 그때 멈추고 사진 알림을 남긴다.
    private var physicalImportBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// 사진을 받는 중이고 앱을 살려 둘 수 있어 백그라운드로 가도 멈추지 않는다.
    private var keepsPhysicalPhotoImportInBackground: Bool {
        (physicalImportKeepAlive.isRunning || physicalImportBackgroundTask != .invalid)
            && (physicalPhotoTransferTask != nil || waitingForGlassesPhoto || physicalPhotoImportActive)
    }
    private func endPhysicalImportBackgroundTask() {
        guard physicalImportBackgroundTask != .invalid else { return }
        let finished = physicalImportBackgroundTask; physicalImportBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(finished)
    }
    /// iOS가 준 백그라운드 시간이 끝났다. 유지 장치가 없으면 여기서 멈추고 남은 사진을 알림으로 남긴다.
    private func physicalImportBackgroundTimeExpired() {
        let keepAlive = physicalImportKeepAlive.isRunning
        NSLog("[TanosiBLE] #422 photo import background time expired keepAlive=%d", keepAlive ? 1 : 0)
        endPhysicalImportBackgroundTask()
        guard !keepAlive, UIApplication.shared.applicationState == .background,
              physicalPhotoTransferTask != nil || waitingForGlassesPhoto else { return }
        stopCameraPhotoObservation()
        if pendingBackgroundPhotoCount != nil { postPhotoNotices(delay: 0) }
    }
    /// 사진 가져오기를 알림창(라이브 액티비티)에 보여 주고, 끝나면 유지 장치를 끈다.
    private func trackPhysicalPhotoImport(shots: Int) {
        guard physicalImportWatch == nil else { return }
        physicalPhotoImportPaused = false
        if UIApplication.shared.applicationState != .background { physicalImportKeepAlive.start() }
        if physicalImportBackgroundTask == .invalid {
            physicalImportBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "TANOCI glasses photo import") { [weak self] in
                Task { @MainActor [weak self] in self?.physicalImportBackgroundTimeExpired() }
            }
        }
        NSLog("[TanosiBLE] #422 photo import tracking keepAlive=%d backgroundTask=%d",
              physicalImportKeepAlive.isRunning ? 1 : 0, physicalImportBackgroundTask != .invalid ? 1 : 0)
        let activity = GlassesImportLiveActivity.shared
        typealias State = GlassesImportActivityAttributes.ContentState
        func state(_ percent: Int, total: Int) -> State {
            // 받는 과정의 %: 0~20 Wi-Fi 연결, 20~30 목록 확인, 30~100 받기 (AppModel.receivePhysicalPhoto).
            // 백그라운드에서는 iOS가 안경 Wi-Fi 연결을 앱이 열릴 때까지 미룬다. 그동안은 "Wi-Fi 연결 대기 중"으로 보여 준다.
            let waitingForApp = UIApplication.shared.applicationState == .background
            let status: GlassesImportActivityAttributes.Status = percent < 20 ? (waitingForApp ? .waitingForWiFi : .connecting) : percent < 30 ? .listing : .downloading
            let received = percent >= 100 ? total : min(total, total * max(percent - 30, 0) / 70)
            return State(status: status, photos: total, received: received, percent: max(0, min(percent, 100)))
        }
        let initialTotal = max(shots, 1)
        if !gallery.busy { activity.show(state(physicalPhotoImportPercent, total: initialTotal), immediately: true) }
        physicalImportWatch = Task { [weak self] in
            var total = initialTotal
            var lastPercent = 0
            var shown = false
            while !Task.isCancelled {
                guard let self else { return }
                guard self.physicalPhotoTransferTask != nil || self.waitingForGlassesPhoto || self.physicalPhotoImportActive else { break }
                total = max(total, self.photoImportBatchTotal)
                lastPercent = self.physicalPhotoImportPercent
                // 보관함 가져오기가 끝나기를 기다리는 동안은 그쪽 알림창을 그대로 둔다.
                if !self.gallery.busy {
                    activity.show(state(lastPercent, total: total), immediately: !shown)
                    shown = true
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self else { return }
            self.physicalImportWatch = nil
            self.physicalImportKeepAlive.stop()
            self.endPhysicalImportBackgroundTask()
            if lastPercent >= 100 {
                activity.finish(State(status: .finished, photos: total, received: total, percent: 100))
            } else if UIApplication.shared.applicationState == .background, self.pendingBackgroundPhotoCount != nil {
                // 백그라운드에서 받지 못했다. 사진은 남겨 두었고 알림을 누르거나 앱을 열면 이어서 받는다.
                activity.show(State(status: .paused, photos: total, received: 0, percent: lastPercent), immediately: true)
                self.physicalPhotoImportPaused = true
            } else {
                activity.end()
            }
        }
    }
    /// 잠금 화면·다이나믹 아일랜드의 타임머신 상태와 촬영·끄기 버튼.
    private var timeMachineActivity: TimeMachineLiveActivity?

    private func connectTimeMachine() {
        timeMachineActivity = TimeMachineLiveActivity(capture: timeMachineCapture)
        // 저장이 끝나면 지금처럼 타임머신을 끈다. 화면 밖에서 끝나도 동작하도록 화면이 아니라 여기서 연결한다.
        timeMachineCapture.onSaved = { [weak self] id in
            guard let self else { return }
            self.timeMachineActivity?.showFinished(.saved)
            if let closing = self.timeMachineCapture.stop() { _ = await closing.value }
            await self.timeMachineVideoSaved(id)
        }
        timeMachineCapture.onDeferredUntilUnlock = { [weak self] in
            guard let self else { return }
            self.timeMachineActivity?.showFinished(.waitingForUnlock)
            guard let closing = self.timeMachineCapture.stop() else { return }
            _ = await closing.value
        }
        timeMachineCapture.onStoredLater = { [weak self] id in await self?.timeMachineVideoSaved(id) }
        timeMachineKeepAlive.onAuthorized = { [weak self] in self?.updateTimeMachineKeepAlive() }
        timeMachineKeepAliveWatch = timeMachineCapture.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                // 영상 프레임마다 불린다. 다음 차례에 한 번만 본다.
                guard let self, !self.timeMachineKeepAliveCheck else { return }
                self.timeMachineKeepAliveCheck = true
                DispatchQueue.main.async { [weak self] in
                    self?.timeMachineKeepAliveCheck = false
                    self?.updateTimeMachineKeepAlive()
                }
            }
        }
    }
    /// 켜는 순간부터 끄고 정리가 끝날 때까지, 그리고 잠금 해제를 기다리는 영상이 있는 동안 유지한다.
    private func updateTimeMachineKeepAlive() {
        let capture = timeMachineCapture
        let needed = capture.isActive || capture.isSaving || capture.isStopping || capture.clipsWaitingForUnlock > 0
        if needed {
            guard !timeMachineKeepAlive.isRunning else { return }
            // 권한을 처음 묻는 것은 화면에 있을 때만 된다. 허용하면 onAuthorized로 다시 온다.
            timeMachineKeepAlive.requestPermissionIfNeeded()
            timeMachineKeepAlive.start()
        } else if timeMachineKeepAlive.isRunning {
            timeMachineKeepAlive.stop()
        }
    }
    private func timeMachineVideoSaved(_ id: UUID) async {
        await gallery.reload()
        if UIApplication.shared.applicationState == .background {
            timeMachineNotifiedVideoID = id
            await GlassesButtonLaunch.shared.post(.timeMachineSaved)
        } else if navigation.current == .timeMachine {
            openTimeMachineVideo(id)
        } else {
            // 보고 있는 화면은 바꾸지 않고 상단 안내만 띄운다.
            timeMachineSavedVideoID = id
        }
    }
    func openTimeMachineVideo(_ id: UUID) {
        if timeMachineSavedVideoID == id { timeMachineSavedVideoID = nil }
        gallery.openSavedVideo(id: id)
        open(.gallery)
    }
    func openTimeMachineVideoFromNotification() {
        guard let id = timeMachineNotifiedVideoID ?? timeMachineSavedVideoID else { open(.gallery); return }
        timeMachineNotifiedVideoID = nil
        openTimeMachineVideo(id)
    }
    /// 앱이 백그라운드로 갈 때. 이미 영상을 받고 있고 AI 대화가 앱을 살려 두면 계속 보관한다.
    /// 그렇지 않으면 iOS가 곧 앱을 멈추므로 정리한다.
    func timeMachineEnteredBackground(keepsRunning: Bool) async {
        guard timeMachineCapture.isActive || timeMachineCapture.isSaving else { return }
        // 위치 유지가 켜져 있으면 연결·준비 중이어도 계속한다 (#392 1차 피드백).
        if timeMachineKeepAlive.isRunning { return }
        if keepsRunning, timeMachineCapture.receivingVideo { return }
        await endTimeMachineInBackground()
    }
    /// 백그라운드에서 타임머신을 끝낸다. 촬영 중이던 영상은 거기까지 저장하고 연결을 닫는다.
    /// 앱을 살려 두던 AI 대화가 백그라운드에서 끝났을 때도 부른다.
    func endTimeMachineInBackground() async {
        let capture = timeMachineCapture
        guard capture.isActive || capture.isSaving || capture.isStopping else { return }
        let wasRunning = capture.isActive
        // 앱이 멈추기 전에 저장과 연결 정리를 끝낼 시간을 받는다. 시간이 다 되면 바로 끈다.
        let window = CaptureBackgroundWindow { [weak capture] in _ = capture?.stop() }
        if capture.isRecording { capture.stopClip() }
        for _ in 0..<250 where capture.isSaving { try? await Task.sleep(for: .milliseconds(100)) }
        if let closing = capture.stop() { _ = await closing.value }
        window.end()
        if wasRunning {
            notice = "앱이 백그라운드로 가서 타임머신을 껐어요. 위치 접근을 '앱을 사용하는 동안'으로 허용하면 앱 밖에서도 계속 보관해요."
        }
    }
    /// 백그라운드에서 받지 못한 안경 사진·동영상을 가져온다 (#365). 앱을 열 때 자동으로 부르지 않고,
    /// 알림을 탭했을 때와 음성 대화가 끝난 뒤(화면에 있을 때)만 부른다. 사진을 먼저 받고, 사진 전송이 끝난 뒤 동영상을 가져온다(둘 다 같은 안경 Wi-Fi를 쓴다).
    /// 사진 알림은 사진만, 영상 알림은 영상만 가져온다 (#365). 영상을 탭했는데 대기 사진까지 먼저 가져오던 문제를 막는다.
    func resumePendingGlassesImports(photos: Bool = true, videos: Bool = true) {
        guard (photos && pendingBackgroundPhotoCount != nil) || (videos && pendingBackgroundVideoImport) else { return }
        Task { [weak self] in
            // Wi-Fi 연결 요청은 앱이 완전히 활성화된 뒤에만 iOS가 처리한다.
            for _ in 0..<40 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            guard UIApplication.shared.applicationState == .active else {
                // 그 사이 백그라운드로 갔으면 대기 사진을 알림으로 남긴다 (#365 리뷰). 없으면 앱을 열기 전까지 알 수 없다.
                if photos, self.pendingBackgroundPhotoCount != nil { self.postPhotoNotices() }
                return
            }
            if photos, self.pendingBackgroundPhotoCount != nil, self.physicalPhotoTransferTask == nil {
                self.importPendingGlassesPhoto()
            }
            guard videos, self.pendingBackgroundVideoImport else { return }
            for _ in 0..<900 where self.physicalPhotoTransferTask != nil {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard UIApplication.shared.applicationState == .active, self.pendingBackgroundVideoImport else { return }
            self.pendingBackgroundVideoImport = false
            self.importLatestVideoPausingWake()
        }
    }
    /// 음성 대화·호출어가 안경 마이크를 쓰려 할 때 (#365): 사진 가져오기 중이면 안경이 파일 모드라 마이크가 막힌다.
    /// 음성을 우선해 가져오기를 멈추고(사진은 대기 사진으로 남겨 나중에 가져온다) 파일 모드가 끝날 때까지 기다린다.
    /// #377: a glasses photo/video import is starting or running (Wi-Fi join included). Standby waits for it
    /// instead of taking the glasses back, which cancelled the transfer at 0%.
    var glassesMediaTransferring: Bool {
        waitingForGlassesPhoto || physicalPhotoImportActive || physicalPhotoTransferTask != nil || gallery.busy
    }
    func yieldGlassesForVoice() async {
        guard let task = physicalPhotoTransferTask else { return }
        if let count = physicalPhotoTransferCount {
            pendingBackgroundPhotoCount = count
            pendingBackgroundPhotoShots += max(photoImportBatchTotal, 1)
        }
        endPhotoImportBatch()
        #if DEBUG
        NSLog("[TanosiBLE] photo import paused for voice; kept pending")
        #endif
        task.cancel()
        // 취소된 전송은 파일 모드 종료(FILE exit)까지 정리한 뒤 끝난다. 최대 12초 기다린다.
        let finished = VoiceYieldFlag()
        Task { @MainActor in await task.value; finished.done = true }
        for _ in 0..<120 where !finished.done {
            try? await Task.sleep(for: .milliseconds(100))
        }
        physicalPhotoTransferTask = nil
        physicalPhotoImportActive = false
        waitingForGlassesPhoto = false
        postPhotoNoticeAfterVoice()
    }
    private var photoNoticeAfterVoiceTask: Task<Void, Never>?
    /// 대기모드로 넘어가기 전 "찍은 사진을 가져올까요?" 확인 창에 보여 줄 장수 (#365). nil이면 창을 닫는다.
    @Published private(set) var standbyPhotoPromptShots: Int?
    private var standbyPhotoPromptReply: CheckedContinuation<Bool, Never>?
    /// 확인 창의 답 (#365). 가져오기를 누르면 true, 나중에·시간 초과·앱 이탈이면 false.
    func answerStandbyPhotoPrompt(_ accept: Bool) {
        let reply = standbyPhotoPromptReply
        standbyPhotoPromptReply = nil; standbyPhotoPromptShots = nil
        reply?.resume(returning: accept)
    }
    /// 대기 사진 중 AI 대화 중에 찍은 장수 (#365). 알림을 "대화 중 사진"과 "백그라운드 사진"으로 나눠 보여 준다.
    private var conversationPhotoShots = 0
    /// 사진 알림을 종류별로 1개씩만 올린다 (#365). 같은 종류는 장수만 바뀐다.
    /// 연속 촬영은 마지막 촬영 뒤 3초를 기다려 한 번만 알린다 (#365). 장수만 바뀌어도 알림 소리·배너가 장마다
    /// 다시 울려 "1장, 2장, 3장" 알림이 세 번 왔다.
    /// `delay`: shots taken close together share one notice (#365); 1 s (was 3 s), 0 when entering standby (#377).
    private func postPhotoNotices(includeConversation: Bool = true, delay: Double = 1) {
        photoNoticeDebounce?.cancel()
        photoNoticeDebounce = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            self.photoNoticeDebounce = nil
            guard self.pendingBackgroundPhotoCount != nil else { return }
            let conversation = min(self.conversationPhotoShots, self.pendingBackgroundPhotoShots)
            let background = self.pendingBackgroundPhotoShots - conversation
            let standby = self.wakeStandbyOn?() ?? false
            if background > 0 {
                await GlassesButtonLaunch.shared.postPhotoPending(shots: background, duringWakeStandby: standby)
            }
            if includeConversation, conversation > 0 {
                await GlassesButtonLaunch.shared.postPhotoPending(shots: conversation, duringConversation: true,
                                                                  duringWakeStandby: standby)
            }
        }
    }
    private var photoNoticeDebounce: Task<Void, Never>?
    /// 호출어 대기모드가 켜져 있는지 (TanosiApp이 연결, #365). 대기모드에서는 알림에 호출이 잠시 안 된다고 안내한다.
    var wakeStandbyOn: (@MainActor () -> Bool)?
    /// 대화가 끝나 대기모드로 들어가기 직전 (#365): 대화 중 찍은 사진을 가져온다.
    /// 앱이 화면에 있으면 % 화면으로 바로 가져오고 끝날 때까지 기다린다(최대 3분). 백그라운드면 iOS가 안경 Wi-Fi 연결을
    /// 처리하지 않으므로 "사진 N장이 있어요" 알림 1개로 합쳐 남긴다.
    func importGlassesPhotosBeforeStandby() async {
        photoNoticeAfterVoiceTask?.cancel(); photoNoticeAfterVoiceTask = nil
        guard pendingBackgroundPhotoCount != nil, pendingBackgroundPhotoShots > 0 || physicalPhotoTransferTask == nil else { return }
        // #377: no "지금 가져올까요?" sheet and no Wi-Fi import before standby: the photos taken in the conversation
        // wait in one notification (tapping it imports them), and the wake word works right away.
        if physicalPhotoTransferTask == nil {
            postPhotoNotices(delay: 0)
            return
        }
        guard UIApplication.shared.applicationState == .active else {
            postPhotoNotices()
            return
        }
        if physicalPhotoTransferTask == nil {
            // 바로 % 화면을 띄우지 않고 먼저 물어본다 (#365). 30초 안에 답이 없거나 앱을 벗어나면 알림으로 남긴다.
            let shots = max(pendingBackgroundPhotoShots, 1)
            let accepted = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
                standbyPhotoPromptReply?.resume(returning: false)
                standbyPhotoPromptReply = reply
                standbyPhotoPromptShots = shots
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(30))
                    self?.answerStandbyPhotoPrompt(false)
                }
            }
            guard accepted, UIApplication.shared.applicationState == .active,
                  pendingBackgroundPhotoCount != nil else { postPhotoNotices(); return }
            importPendingGlassesPhoto()
        }
        // #377: the transfer starts a moment later (after a running video import); waiting only for the task
        // let standby start first and cancel it.
        for _ in 0..<900 where physicalPhotoTransferTask != nil || waitingForGlassesPhoto || physicalPhotoImportActive {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
    /// 대화가 끝날 때까지 기다린 뒤, 그때의 앱 상태로 정한다 (#365). 앱이 카메라 탭에 있으면 바로 다시 가져오고,
    /// 백그라운드·다른 화면이거나 대화가 20분 넘게 이어지면 그동안 찍은 사진을 알림 1개로 합쳐 남긴다.
    private func postPhotoNoticeAfterVoice() {
        guard photoNoticeAfterVoiceTask == nil else { return }
        photoNoticeAfterVoiceTask = Task { [weak self] in
            var voiceEnded = false
            // #377: checked every 0.5 s (was 2 s) so the notice follows the end of the conversation at once.
            for _ in 0..<2_400 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.glassesConversationBusy?() != true { voiceEnded = true; break }
            }
            guard let self, !Task.isCancelled else { return }
            self.photoNoticeAfterVoiceTask = nil
            guard self.pendingBackgroundPhotoCount != nil, self.pendingBackgroundPhotoShots > 0 else { return }
            if voiceEnded, !self.deferGlassesMediaToNotification {
                self.resumePendingGlassesImports(videos: false)
            } else {
                self.postPhotoNotices()
            }
        }
    }
    /// 음성 대화나 호출어 대기가 안경 마이크를 쓰는 중인지 (TanosiApp이 연결).
    var glassesVoiceBusy: (@MainActor () -> Bool)?
    /// 음성 대화만(호출어 대기 제외) 안경 마이크를 쓰는 중인지 (#365 리뷰). 사진 알림을 대화 뒤로 미룰지 정할 때 쓴다.
    var glassesConversationBusy: (@MainActor () -> Bool)?
    /// 보관함 가져오기가 안경 파일을 모두 받은 뒤 새 촬영이 없었다 (#394). 남은 알림을 누르면 "이미 가져온" 안내를 한다.
    private var glassesMediaImportedByGallery = false
    /// 보관함 가져오기가 안경 파일을 모두 받았을 때 (#394): 알림으로 받을 사진·영상 대기를 비우고 사용자에게 간 알림을 지운다.
    /// 그대로 두면 알림을 누르거나 앱에 돌아올 때 같은 사진을 다시 받았다.
    func glassesMediaImportedFromGallery() {
        guard physicalPhotoTransferTask == nil else { return }
        pendingBackgroundPhotoCount = nil
        pendingBackgroundPhotoShots = 0; conversationPhotoShots = 0
        photoNoticeDebounce?.cancel(); photoNoticeDebounce = nil
        pendingBackgroundVideoImport = false
        glassesMediaImportedByGallery = true
        GlassesButtonLaunch.shared.clearMediaPending()
    }
    /// 마지막 묶음 가져오기에서 받지 못하고 안경에 남은 사진 수 (TanosiApp이 연결, #365).
    var physicalPhotoMissed: (@MainActor () -> Int)?
    /// 영상 알림을 탭했을 때: 갤러리를 열고 남은 영상을 가져온다.
    func importPendingGlassesVideo() {
        guard pendingBackgroundVideoImport || !glassesMediaImportedByGallery else {
            // 보관함에서 이미 모두 가져온 뒤 남아 있던 알림을 눌렀다 (#394).
            open(.gallery)
            notice = "이미 가져온 영상이에요. 보관함에서 확인해 주세요."
            return
        }
        // 동영상 화면에서 "영상을 가져오는 중입니다 %" 화면을 보여 주며 가져오고, 끝나면 갤러리로 이동한다 (#365).
        openCameraFromGlassesButton(video: true)
        resumePendingGlassesImports(photos: false)
    }
    private func cancelPendingWork() {
        generation = UUID(); reloadGeneration = UUID()
        task?.cancel(); task = nil; taskFeature = nil; isBusy = false; busyMessage = ""
        if restoredContentPending { Task { await reload() } }
        // Chosen imports already committing to disk may finish their atomic write.
        // They are refreshed next foreground; late callbacks never change this UI.
    }
    private func begin(_ message: String, resource: SharedResource? = nil, feature: AppFeature = .camera,
                       work: @escaping @MainActor (UUID) async throws -> Void) {
        guard !isBusy else { return }
        conversationStateUpdater.cancelPending()
        let lease: ActivityLease?
        do { lease = try resource.map { try activities.acquire(.camera, resources: [$0]) } }
        catch { notice = "이전 작업을 마무리하고 있어요. 잠시 후 다시 시도해 주세요."; return }
        let ticket = UUID(); generation = ticket; reloadGeneration = UUID()
        isBusy = true; busyMessage = message
        taskFeature = feature
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if let lease { self.activities.release(lease) }
                if ticket == self.generation {
                    self.isBusy = false; self.busyMessage = ""; self.task = nil; self.taskFeature = nil
                    if self.restoredContentPending { Task { await self.reload() } }
                }
            }
            do { try await work(ticket) }
            catch is CancellationError { }
            catch {
                guard ticket == self.generation else { return }
                if let failure = error as? FeatureServiceError, case .notIntegrated(let integration) = failure {
                    self.notice = integration.pendingMessage
                } else if let failure = error as? NavigationFailure {
                    self.notice = failure.message
                } else if let failure = error as? PhotoExportFailure {
                    self.notice = failure.message
                } else if error is PhotoProcessingError {
                    self.notice = "사진을 읽지 못했어요. 20MB 이하의 다른 사진을 선택해 주세요."
                } else if let failure = error as? GlassesVisualPhotoFailure {
                    switch failure {
                    case .unavailable, .disconnected: self.notice = "안경 카메라 연결을 확인하지 못했어요. 연결 상태를 확인한 뒤 다시 촬영해 주세요."
                    case .busy: self.notice = "안경이 다른 촬영·녹음·전송을 처리 중이에요. 작업이 끝난 뒤 다시 촬영해 주세요."
                    case .reconnectRequired: self.notice = "이전 안경 촬영 상태가 남아 있어요. 안경을 다시 연결한 뒤 촬영해 주세요."
                    case .privacyLocked: self.notice = "카메라 잠금이 켜져 있어 촬영하지 않았어요. 설정을 확인해 주세요."
                    case .timeout: self.notice = "안경에서 촬영 사진을 받지 못했어요. 연결을 확인한 뒤 다시 시도해 주세요."
                    case .invalidImage: self.notice = "안경에서 받은 사진을 읽지 못했어요. 다시 촬영해 주세요."
                    case .cancelled: break
                    }
                } else if (error as? LibraryError) == .cleanupPending {
                    self.notice = "목록 변경은 저장했지만 파일 정리를 마치지 못했어요. 다시 열면 정리를 재시도합니다."
                } else {
self.notice = "작업을 마치지 못했어요. 잠시 후 다시 시도해 주세요."
                }
            }
        }
    }
    private func requireCurrent(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
    }
    private func persistPreferences() {
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.preferenceKey)) }
    }
}

/// 사진 전송 정리 완료 표시 (#365, yieldGlassesForVoice 전용).
@MainActor private final class VoiceYieldFlag { var done = false }
