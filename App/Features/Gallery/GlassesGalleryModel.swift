import Foundation
import UIKit
import ActivityKit
import Combine
import FirebaseAuth
import TanosiCore

@MainActor final class GlassesGalleryModel: ObservableObject {
private enum GlassesImportScope {
    case all, latestVideo
    var isLatestVideo: Bool { if case .latestVideo = self { return true }; return false }
}
    /// 가져오기 알림창 (#422). 백그라운드에서도 진행 상황을 보여 준다.
    private let liveActivity = GlassesImportLiveActivity.shared
    /// 가져오는 동안 앱이 백그라운드에서 멈추지 않게 한다 (#422). 타임머신(#392)과 같은 위치 기반 유지 장치다.
    /// 위치 권한이 없으면 켜지지 않고, 그때는 iOS가 준 짧은 시간 안에서만 이어 간다.
    private let keepAlive = ClaudeKeepAlive()
    /// 사용자가 시작한 가져오기 한 번(재연결 포함)의 범위. 끝나면 nil (#422).
    private var sessionScope: GlassesImportScope?
    /// 이번 가져오기에서 받은 사진·영상 수와 받을 전체 수 (#422). 재연결해도 이어서 센다.
    private var sessionPhotosDone = 0
    private var sessionVideosDone = 0
    private var sessionPhotoTotal = 0
    private var sessionVideoTotal = 0
    private var currentFileFraction = 0.0
    /// 백그라운드에서 멈춘 가져오기 (#422). 앱으로 돌아오면 이어서 받는다.
    private var resumeOnForeground: GlassesImportScope?
    private var backgroundInterrupted = false
    private var resumeTask: Task<Void, Never>?
    /// 안경 Wi-Fi에 붙는 중 (#422). 백그라운드에서는 iOS가 앱이 열릴 때까지 연결을 미루므로 "Wi-Fi 연결 대기 중"으로 보인다.
    private var joiningWiFi = false
    /// 가져오기(재연결 대기 포함)가 진행 중이라 백그라운드에서도 멈추지 않는다 (#422).
    var keepsImportingInBackground: Bool { sessionScope != nil && !stopping }
    /// 백그라운드에서 멈춰 앱 복귀 때 이어 받을 가져오기 (#422). true면 최신 영상, false면 보관함 전체.
    var pausedImportIsLatestVideo: Bool? { resumeOnForeground.map(\.isLatestVideo) }
    @Published private(set) var captures: [ImportedCapture] = []
    @Published private(set) var pendingVideoReview: ImportedCapture?
    @Published private(set) var videoToOpenID: UUID?
    @Published private(set) var accountGeneration = UUID()
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var downloadProgress: GlassesTransferProgress?
    @Published private(set) var allImportActive = false
    @Published private(set) var allImportPercent = 0
    @Published private(set) var allImportError: String?
    @Published private(set) var needsGlassesConnectionAlert = false
    /// 가져올 사진·영상이 없다는 안내 (#394). 알림 창으로 보여 준다.
    @Published private(set) var glassesMediaAlert: String?
    /// Wi-Fi 전에 블루투스로 안경 파일 개수를 확인하는 중 (#394). 이때는 진행 창을 띄우지 않는다.
    @Published private(set) var checkingGlassesMedia = false
    /// 안경의 사진·영상이 모두 앱에 있던 때의 장수를 읽고 저장한다 (#394, TanosiApp이 연결).
    var syncedCount: (@MainActor (UUID) -> (photos: UInt32, videos: UInt32)?)?
    var saveSyncedCount: (@MainActor (UUID, (photos: UInt32, videos: UInt32)) -> Void)?
    /// 새로 가져올 것이 없음을 Wi-Fi 없이 확인했을 때 (#394). 남은 사진 알림을 지운다.
    var onAlreadyImported: (@MainActor () -> Void)?
    /// 안경 버튼 촬영·알림으로 이미 받은 사진 이름 (#394). 보관함 가져오기에서 건너뛴다.
    var receivedPhotoNames: (@MainActor (UUID) -> Set<String>)?
    /// 보관함 가져오기가 안경의 파일을 모두 받았을 때 (#394). 사진 알림과 대기 상태를 지운다.
    var onAllImportFinished: (@MainActor (UUID, GlassesMediaIndex) -> Void)?
    @Published private(set) var latestVideoImportActive = false
    @Published private(set) var latestVideoImportPercent = 0
    @Published private(set) var latestVideoImportError: String?
    @Published private(set) var exportMessage: String?
    private let injectedStore: ImportedCaptureStore?
    private let injectedExporter: CaptureExportCoordinator?
    private var accountID: String?
    private var authListener: AuthStateDidChangeListenerHandle?
    var store: ImportedCaptureStore { injectedStore ?? CaptureLibrary.store(userID: accountID) }
    private var exporter: CaptureExportCoordinator { injectedExporter ?? CaptureLibrary.exporter(userID: accountID) }
    private let inspector = CaptureMediaInspector()
    private var currentDevice: @MainActor () -> UUID? = { nil }
    private var makeConnection: (@MainActor () -> GlassesMediaConnection)?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var connection: GlassesMediaConnection? {
        // #416: Transfer is foreground-only, so auto-lock used to stop long video downloads
        // part-way. Keep the screen on only while a glasses file connection exists.
        didSet { UIApplication.shared.isIdleTimerDisabled = connection != nil }
    }
    private var stopping = false
    private var connectionFailure: Error?
    private var foreground = true
    private var backgroundWindow: CaptureBackgroundWindow?
    private var transferFile: UUID?
    private var reloadAfterFinish = false
    private var busyRetryCount = 0
    private var busyRetryTask: Task<Void, Never>?
private var pendingLatestVideoImport = false
    init(store: ImportedCaptureStore? = nil) {
        injectedStore = store
        injectedExporter = store.map { CaptureExportCoordinator(store: $0, writer: PhonePhotoLibrary()) }
        accountID = Auth.auth().currentUser?.uid
        if store == nil {
            authListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
                let userID = user?.uid
                Task { @MainActor [weak self] in self?.selectAccount(userID) }
            }
        }
    }
    func configure(currentDevice: @escaping @MainActor () -> UUID?, makeConnection: @escaping @MainActor () -> GlassesMediaConnection) {
        self.currentDevice = currentDevice; self.makeConnection = makeConnection
    }
    func reload() async {
        guard !busy else { return }
        let owner = accountID
        do {
            let loaded = try await store.load()
            guard owner == accountID else { return }
            captures = loaded
        }
        catch { if owner == accountID { message = describe(error) } }
    }
    private func selectAccount(_ userID: String?) {
        guard userID != accountID else { return }
        accountID = userID
        accountGeneration = UUID()
        captures = []; pendingVideoReview = nil; message = nil; exportMessage = nil
        videoToOpenID = nil; busyRetryTask?.cancel(); busyRetryTask = nil; busyRetryCount = 0
        pendingLatestVideoImport = false
        allImportActive = false
        allImportError = nil
        needsGlassesConnectionAlert = false
        latestVideoImportActive = false
        latestVideoImportError = nil
        if busy { reloadAfterFinish = true; requestStop() }
        else { Task { await reload() } }
    }
    func importFromGlasses() {
        busyRetryTask?.cancel(); busyRetryTask = nil; busyRetryCount = 0
        allImportError = nil
        latestVideoImportActive = false
        startImportFromGlasses(scope: .all)
    }
    func clearGlassesConnectionAlert() { needsGlassesConnectionAlert = false; glassesMediaAlert = nil }
    func dismissAllImportError() {
        if message == allImportError { message = nil }
        allImportError = nil
        allImportActive = false
    }
    func importLatestVideoFromGlasses() {
        if busy { pendingLatestVideoImport = true; return }
        busyRetryTask?.cancel(); busyRetryTask = nil; busyRetryCount = 0
        startImportFromGlasses(scope: .latestVideo)
    }
    func clearLatestVideoImportError() { latestVideoImportError = nil }
    private func startImportFromGlasses(scope: GlassesImportScope, retry: Bool = false) {
        // 재연결은 백그라운드에서도 이어 간다 (#422). 새 가져오기는 앱 화면에서만 시작한다.
        guard foreground || (retry && sessionScope != nil), !busy else { return }
        guard accountID != nil else { message = "사용자별로 영상을 안전하게 보관하려면 먼저 로그인해 주세요."; return }
        guard let device = currentDevice(), let makeConnection else {
            if case .all = scope {
                message = nil
                needsGlassesConnectionAlert = true
            } else {
                message = GlassesFileLinkFailure.disconnected.message
            }
            return
        }
        let owner = accountID
        let activeStore = store
        let activeExporter = exporter
        if !retry { startSession(scope) }
        busy = true; stopping = false; completed = 0; total = 0; exportMessage = nil; connectionFailure = nil
        if case .all = scope {
            // 개수 확인(1~3초) 동안은 진행 창 없이 기다리고, 받을 것이 있어 Wi-Fi로 갈 때만 진행 창을 띄운다 (#394).
            // 새로 받을 것이 없으면 진행 창 없이 바로 안내 창만 보인다.
            checkingGlassesMedia = true
            allImportPercent = 0
            message = nil
        }
        if case .latestVideo = scope {
            latestVideoImportActive = true
            latestVideoImportPercent = 0
            latestVideoImportError = nil
        }
        if case .latestVideo = scope { videoToOpenID = nil }
        downloadProgress = nil; transferFile = nil
        let ticket = UUID(); generation = ticket
        beginBackgroundWindow(ticket)
        let link = makeConnection(); connection = link
        link.onFailure = { [weak self] error in
            guard let self, self.generation == ticket else { return }
            self.connectionFailure = error; self.task?.cancel()
        }
        task = Task { [self] in
            defer { finish(ticket) }
            // 앱에서 지운 안경 파일 이름도 함께 읽어 둔다 (#428). 목록을 받는 즉시 메모리에서 바로 걸러 대기 없이 건너뛴다.
            let saved = (try? await activeStore.loadForImport()) ?? (captures: [], dismissed: [])
            let existingCaptures = saved.captures
            let dismissedNames = saved.dismissed
            let existingCaptureIDs = Set(existingCaptures.map(\.id))
            var failure: Error?
            var unsupported = 0
            var indexReceived = false
            var finishedIndex: GlassesMediaIndex?
            let physicalNames = receivedPhotoNames?(device) ?? []
            // 안경에 사진·영상이 하나도 없으면 Wi-Fi를 켜지 않고 바로 알린다 (#394). 빈 안경은 파일 목록에
            // 응답하지 않아 시간 초과로 끝나고, 그 뒤 파일 모드 종료까지 확인되지 않는다. 개수를 못 읽으면 그대로 진행한다.
            // 다 가져온 뒤 장수가 그대로면(새로 찍은 것이 없으면) 역시 Wi-Fi 없이 바로 알린다.
            var startCount: (photos: UInt32, videos: UInt32)?
            if case .all = scope { startCount = await link.mediaFileCount(device: device) }
            if case .all = scope, let count = startCount, !Task.isCancelled, owner == accountID {
                let empty = count.photos == 0 && count.videos == 0
                let synced = syncedCount?(device).map { $0.photos == count.photos && $0.videos == count.videos } ?? false
                if empty || synced {
                    link.onFailure = nil; connection = nil
                    allImportPercent = 100
                    message = nil
                    checkingGlassesMedia = false
                    glassesMediaAlert = empty ? "안경에 사진·영상이 없어요." : "새로 가져올 사진·영상이 없어요."
                    // 재연결 중이었다면 떠 있는 알림창을 정리한다 (#422).
                    if sessionPhotosDone + sessionVideosDone > 0 { liveActivity.finish(activityState(.finished)) }
                    else { liveActivity.end() }
                    // 남은 사진 알림도 지운다 (#394).
                    if empty, let none = try? GlassesMediaIndex(data: Data()) { onAllImportFinished?(device, none) }
                    else { onAlreadyImported?() }
                    return
                }
            }
            if case .all = scope, owner == accountID {
                checkingGlassesMedia = false
                allImportActive = true
            }
            message = "안경 Wi-Fi를 준비하고 있어요."
            // 알림창은 앱 화면에서 시작해야 iOS가 막지 않는다 (#422). 재연결은 같은 알림창을 "Wi-Fi 연결 대기 중"으로 둔다.
            liveActivity.show(activityState(retry ? .waitingForWiFi : .connecting), immediately: true)
            do {
                joiningWiFi = true
                defer { joiningWiFi = false }
                let http = try await link.open(device: device)
                joiningWiFi = false
                try Task.checkCancellation()
                liveActivity.show(activityState(.listing), immediately: true)
                if case .all = scope { allImportPercent = 10 }
                if case .latestVideo = scope { latestVideoImportPercent = 12 }
                message = "안경 파일 목록을 확인하고 있어요."
                // 지운 영상도 "이미 아는 영상"으로 본다 (#428). 그래야 최신 영상 가져오기가 지운 옛 영상을
                // 새 영상으로 착각해 바로 받지 않고, 방금 찍은 영상이 목록에 나타날 때까지 기다린다.
                let knownVideoNames = Set(existingCaptures.filter(\.format.isVideo).map(\.sourceName)).union(dismissedNames)
                let isDismissed: (String) -> Bool = { name in
                    dismissedNames.contains(name) || dismissedNames.contains(String(name.prefix(508)) + ".mp4")
                }
                let isNewVideo: (String) -> Bool = { name in
                    CaptureFormat(name: name)?.isVideo == true &&
                    !knownVideoNames.contains(name) &&
                    !knownVideoNames.contains(String(name.prefix(508)) + ".mp4")
                }
                var index = try await http.index { [weak self] attempt in
                    await self?.receiveIndexRetry(attempt, ticket: ticket)
                }
                indexReceived = true
                if case .latestVideo = scope { latestVideoImportPercent = 20 }
                if case .latestVideo = scope {
                    // A recording can appear in media.config just after the stop event.
                    for _ in 0..<40 where !index.names.contains(where: isNewVideo) {
                        message = "안경에서 촬영한 영상이 저장되기를 기다리고 있어요."
                        try await Task.sleep(for: .milliseconds(500))
                        index = try await http.index()
                    }
                }
                let supportedNames = index.names.filter { CaptureFormat(name: $0) != nil }
                if case .all = scope, !dismissedNames.isEmpty {
                    // 안경에서 사라진 이름은 지운 기록에서 뺀다 (#428). 안경을 비운 뒤 같은 이름이 새로 생겨도 받을 수 있다.
                    let listed = Set(index.names)
                    Task { try? await activeStore.pruneDismissed(keeping: listed) }
                }
                let names: [String]
                switch scope {
                case .all:
                    let knownNames = Set(existingCaptures.map(\.sourceName))
                    // 안경 버튼 촬영·알림으로 이미 받은 사진은 다시 받지 않는다 (#394).
                    // 앱에서 지운 사진·영상도 다시 받지 않는다 (#428).
                    names = supportedNames.filter { !knownNames.contains($0) && !physicalNames.contains($0) &&
                        !knownNames.contains(String($0.prefix(508)) + ".mp4") && !isDismissed($0) }
                    finishedIndex = index
                case .latestVideo:
                    // media.config has filenames but no timestamps; newly recorded files are appended.
                    let candidate = supportedNames.last(where: isNewVideo) ??
                        supportedNames.last(where: { CaptureFormat(name: $0)?.isVideo == true && !isDismissed($0) })
                    guard let candidate else { throw GlassesTransferFailure.missingVideo }
                    names = [candidate]
                }
                unsupported = index.names.count - supportedNames.count; total = names.count
                // 이번에 받을 사진·영상 수 (#422). 재연결이면 이미 받은 수에 남은 수를 더한다.
                let roundPhotos = names.filter { CaptureFormat(name: $0)?.isPhoto == true }.count
                sessionPhotoTotal = sessionPhotosDone + roundPhotos
                sessionVideoTotal = sessionVideosDone + names.count - roundPhotos
                currentFileFraction = 0
                if !names.isEmpty { liveActivity.show(activityState(.downloading), immediately: true) }
                if case .all = scope { allImportPercent = names.isEmpty ? 100 : 20 }
                if case .latestVideo = scope { latestVideoImportPercent = 30 }
                for name in names {
                    try Task.checkCancellation()
                    guard currentDevice() == device else { throw GlassesFileLinkFailure.disconnected }
                    message = "안경에서 파일을 가져오고 있어요."
                    let fileTicket = UUID(); transferFile = fileTicket; downloadProgress = nil; currentFileFraction = 0
                    let download = try await http.download(name: name) { [weak self] progress in
                        await self?.receiveProgress(progress, ticket: ticket, file: fileTicket)
                    }
                    if case .latestVideo = scope { latestVideoImportPercent = max(latestVideoImportPercent, 82) }
                    do {
                        // Only this generated URL is removed; the glasses original
                        // and any durable accepted copy are never deleted here.
                        defer { try? FileManager.default.removeItem(at: download.temporaryURL) }
                        message = "받은 파일을 확인하고 있어요."
                        var inspectedFile = download.temporaryURL
                        var acceptedName = name
                        var byteCount = download.byteCount
                        var decodedFile: URL?
                        defer { if let decodedFile { try? FileManager.default.removeItem(at: decodedFile) } }
                        if CaptureFormat(name: name) == .allwinnerVideo {
                            if case .latestVideo = scope { message = "받은 영상을 변환하고 있어요." }
                            let decoded = try await inspector.decodeAllwinnerVideo(download.temporaryURL, sourceName: name)
                            decodedFile = decoded
                            inspectedFile = decoded
                            acceptedName = String(name.prefix(508)) + ".mp4"
                            let values = try decoded.resourceValues(forKeys: [.fileSizeKey])
                            guard let size = values.fileSize, size > 0 else { throw CaptureStoreFailure.invalidMedia }
                            byteCount = Int64(size)
                        }
                        if case .latestVideo = scope { latestVideoImportPercent = 88; message = "받은 영상을 확인하고 있어요." }
                        let metadata = try await inspector.inspect(inspectedFile, name: acceptedName)
                        if case .latestVideo = scope { latestVideoImportPercent = 90 }
                        try Task.checkCancellation()
                        if case .latestVideo = scope { message = "영상을 앱 갤러리에 저장하고 있어요." }
                        let accepted = try await activeStore.accept(temporary: inspectedFile, sourceName: acceptedName, format: metadata.format,
                            byteCount: byteCount, durationMillis: metadata.durationMillis, playbackReady: metadata.playbackReady)
                        if case .latestVideo = scope, owner == accountID {
                            guard !existingCaptureIDs.contains(accepted.id) else { throw GlassesTransferFailure.missingVideo }
                            latestVideoImportPercent = 96
                            captures = try await activeStore.load()
                            videoToOpenID = accepted.id
                            latestVideoImportPercent = 100
                            try await Task.sleep(for: .milliseconds(450))
                            latestVideoImportActive = false
                        }
                    }
                    completed += 1
                    if CaptureFormat(name: name)?.isPhoto == true { sessionPhotosDone += 1 } else { sessionVideosDone += 1 }
                    currentFileFraction = 0
                    liveActivity.show(activityState(.downloading), immediately: false)
                    if case .all = scope { allImportPercent = 20 + 80 * completed / max(total, 1) }
                }
            } catch { failure = connectionFailure ?? error }
            transferFile = nil; downloadProgress = nil
            let closed: Bool
            if failure == nil, !stopping {
                // 다 받았으면 바로 끝낸다 (#394). 안경 파일 모드 종료와 Wi-Fi 정리는 뒤에서 한다(안경 버튼 사진 받기와 같은 방식).
                // 정리가 확인되지 않아도 다음 연결이 시작 전에 다시 정리한다.
                closed = true
                Task { _ = await link.close() }
            } else {
                if owner == accountID { message = stopping ? "가져오기를 중지하고 있어요." : "안경 파일 연결을 종료하고 있어요." }
                closed = await link.close()
            }
            link.onFailure = nil; connection = nil
            var emptyAfterTimeout = false
            guard owner == accountID else { liveActivity.end(); return }
            if let failure {
                if let fileFailure = failure as? GlassesFileLinkFailure,
                   closed, !stopping, !Task.isCancelled,
                   (fileFailure == .busy || fileFailure == .timeout || fileFailure == .rejected) {
                    scheduleConnectionRetry(device: device, owner: owner, scope: scope, failure: fileFailure)
                } else if let hotspotFailure = failure as? GlassesHotspotFailure,
                          closed, !stopping, !Task.isCancelled,
                          (hotspotFailure == .lost || hotspotFailure == .timeout || hotspotFailure == .busy ||
                           // 백그라운드에서 iOS가 Wi-Fi 연결 요청에 답하지 않았다 (#422). 앱이 살아 있으면 다시 기다린다.
                           (hotspotFailure == .background && keepAlive.isRunning)) {
                    // 백그라운드에서는 사용자가 다시 누를 수 없으니 재연결을 더 오래 시도한다 (#422).
                    scheduleRetry(device: device, owner: owner, scope: scope,
                                  limit: foreground ? 2 : 5,
                                  waitingMessage: "안경 Wi-Fi를 다시 연결하고 있어요.",
                                  exhaustedMessage: "안경 Wi-Fi 연결이 계속 끊겨요. 안경을 가까이 두고 다시 시도해 주세요.")
                } else if failure as? GlassesTransferFailure == .network,
                          indexReceived || scope.isLatestVideo,
                          closed, !stopping, !Task.isCancelled {
                    // #416: A long video download that drops mid-way reconnects for every scope.
                    // Files already accepted are skipped on the next pass.
                    scheduleRetry(device: device, owner: owner, scope: scope,
                                  limit: foreground ? 2 : 5,
                                  waitingMessage: "안경 파일 서버의 응답이 늦어 다시 연결하고 있어요.",
                                  exhaustedMessage: "안경 파일 서버가 응답하지 않아요. 안경 Wi-Fi를 확인한 뒤 다시 시도해 주세요.")
                } else {
                    message = failure is CancellationError ? "가져오기를 중지했어요. 완료된 파일은 앱에 보관합니다." : describe(failure)
                    // 목록 요청이 재시도까지 모두 응답 없이 끝났다 (#394). 연결 상태가 아니라 안경 쪽 문제라 할 일을 안내한다.
                    if !indexReceived, failure as? GlassesTransferFailure == .network {
                        // 빈 안경은 목록에 응답하지 않는다 (#394). 오류로 끝내기 전에 블루투스로 개수를 다시 확인해,
                        // 정말 비어 있으면 오류 대신 가져올 파일이 없다고 알린다.
                        if case .all = scope, let count = await link.mediaFileCount(device: device),
                           count.photos == 0, count.videos == 0, owner == accountID {
                            emptyAfterTimeout = true
                            message = nil
                            glassesMediaAlert = "안경에 사진·영상이 없어요."
                            if let empty = try? GlassesMediaIndex(data: Data()) { onAllImportFinished?(device, empty) }
                        } else {
                            message = "안경이 파일 목록에 응답하지 않아요. 안경을 껐다 켠 뒤 다시 시도해 주세요."
                        }
                    }
                    if !emptyAfterTimeout {
                        if case .all = scope, !(failure is CancellationError) { allImportError = message }
                        if case .latestVideo = scope { latestVideoImportError = message }
                    }
                    // 알림창 (#422): 사용자가 멈췄으면 닫는다. 백그라운드에서 멈췄으면 "멈췄어요"로 두고 앱으로 돌아오면 이어 받는다.
                    if emptyAfterTimeout || (failure is CancellationError && !backgroundInterrupted) { liveActivity.end() }
                    else if backgroundInterrupted || !foreground { pauseUntilForeground(scope) }
                    else { liveActivity.end() }
                }
            } else {
                busyRetryCount = 0
                if sessionPhotosDone + sessionVideosDone > 0 {
                    liveActivity.finish(activityState(.finished))
                    // 백그라운드에서 다 받았으면 알림을 보낸다 (#422). 누르면 갤러리가 열리고, 최신 영상이면 그 영상이 바로 열린다.
                    if !foreground { Task { await GlassesButtonLaunch.shared.post(.photoReady) } }
                }
                else { liveActivity.end() }
                if case .all = scope, !stopping, let finishedIndex {
                    onAllImportFinished?(device, finishedIndex)
                    // 안경의 파일이 모두 앱에 있으니 지금 장수를 기록해, 다음에는 Wi-Fi 없이 바로 확인한다 (#394).
                    if let startCount { saveSyncedCount?(device, startCount) }
                }
                message = total == 0 ? "새로 가져올 파일이 없습니다." : "파일 \(completed)개를 앱에 보관했습니다."
                if case .all = scope, total == 0 {
                    // 문구만 보이던 것을 안내 창으로 보여 준다 (#394).
                    message = nil
                    glassesMediaAlert = "새로 가져올 사진·영상이 없어요."
                }
                if unsupported > 0 { message = (message ?? "") + " 지원하지 않는 파일 \(unsupported)개는 안경에 남아 있습니다." }
            }
            if !closed, !emptyAfterTimeout { message = (message ?? "") + " 안경 연결의 종료를 확인하지 못했어요. 다음 가져오기 전에 다시 연결해 주세요." }
            do {
                let loaded = try await activeStore.load()
                if owner == accountID {
                    captures = loaded
                    if !Task.isCancelled, case .all = scope {
                        pendingVideoReview = loaded.first { $0.format.isVideo && !existingCaptureIDs.contains($0.id) }
                    }
                    if !Task.isCancelled && !stopping, case .all = scope {
                        let photoIDs = Set(loaded.filter(\.format.isPhoto).map(\.id))
                        await exportAcceptedCaptures(mode: foreground ? .userInitiated : .automatic,
                                                     selectedIDs: photoIDs, using: activeExporter)
                    }
                }
            } catch { if owner == accountID { message = describe(error) } }
            // Photos never holds up Wi-Fi retirement. Retry earlier photos as
            // well, but keep videos in the account-private app gallery.
            if case .all = scope {
                do {
                    let loaded = try await activeStore.load()
                    if owner == accountID { captures = loaded }
                }
                catch { if owner == accountID { message = describe(error) } }
            }
        }
    }
    func clearPendingVideoReview() { pendingVideoReview = nil }
    func confirmPendingVideoReview() { videoToOpenID = pendingVideoReview?.id; pendingVideoReview = nil }
    func openSavedVideo(id: UUID) { videoToOpenID = id }
    func clearVideoToOpen(id: UUID) { if videoToOpenID == id { videoToOpenID = nil } }
    private func scheduleConnectionRetry(device: UUID, owner: String?, scope: GlassesImportScope,
                                         failure: GlassesFileLinkFailure) {
        let retryLimit = failure == .busy ? 4 : 2
        scheduleRetry(device: device, owner: owner, scope: scope,
                      limit: retryLimit,
                      waitingMessage: failure == .busy
                        ? "안경 촬영이 끝나기를 기다리고 있어요. 잠시 뒤 다시 연결합니다."
                        : "안경 파일 연결을 다시 요청하고 있어요.",
                      exhaustedMessage: failure == .busy
                        ? "안경이 다른 작업을 마치지 못했어요. 촬영·녹음이 끝난 뒤 갤러리에서 다시 가져와 주세요."
                        : "안경 파일 연결을 확인하지 못했어요. 안경을 다시 연결한 뒤 시도해 주세요.")
    }
    private func scheduleRetry(device: UUID, owner: String?, scope: GlassesImportScope,
                               limit: Int, waitingMessage: String, exhaustedMessage: String) {
        guard busyRetryCount < limit else {
            message = exhaustedMessage
            if case .all = scope { allImportError = message }
            if case .latestVideo = scope { latestVideoImportError = message }
            busyRetryCount = 0
            // 백그라운드에서 재연결을 다 써도 안 되면 멈춘 것으로 두고 앱으로 돌아오면 이어 받는다 (#422).
            if foreground { liveActivity.end() } else { pauseUntilForeground(scope) }
            return
        }
        busyRetryCount += 1
        message = "\(waitingMessage) (\(busyRetryCount)/\(limit))"
        liveActivity.show(activityState(.waitingForWiFi), immediately: true)
        busyRetryTask?.cancel()
        busyRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self else { return }
            self.busyRetryTask = nil
            guard owner == self.accountID else {
                self.allImportActive = false; self.latestVideoImportActive = false
                self.liveActivity.end(); self.endSession()
                return
            }
            // 백그라운드에서 앱을 살려 둘 수 없거나 안경 연결이 잠시 끊겼으면 앱으로 돌아올 때 이어 받는다 (#422).
            guard self.foreground || self.keepAlive.isRunning, self.currentDevice() == device else {
                self.pauseUntilForeground(scope)
                return
            }
            self.startImportFromGlasses(scope: scope, retry: true)
            // 다른 작업(폰 갤러리 저장 등) 때문에 시작하지 못했으면 앱 복귀 때 이어 받는다.
            if self.task == nil, self.busyRetryTask == nil { self.pauseUntilForeground(scope) }
        }
    }
    func enterBackground() {
        foreground = false
        if keepsImportingInBackground, joiningWiFi { liveActivity.show(activityState(.waitingForWiFi), immediately: true) }
        if keepsImportingInBackground {
            // 사진·영상 가져오기는 백그라운드에서도 계속한다 (#422). 앱을 살려 둘 유지 장치가 없고
            // iOS가 준 시간도 없으면 여기서 멈추고, 앱으로 돌아오면 이어 받는다.
            if !keepAlive.isRunning, backgroundWindow?.isValid != true { interruptForBackground() }
        } else if connection != nil || backgroundWindow?.isValid == false {
            // An already submitted Photos change keeps its assertion until its actual callback or OS expiration.
            requestStop()
        }
        CaptureExportBackground.shared.scheduleIfNeeded()
    }
    func stopHardware() async {
        // 백그라운드에서 이어 가는 가져오기는 멈추지 않는다 (#422).
        guard let connection, !keepsImportingInBackground else { return }
        requestStop()
        _ = await connection.close()
    }
    func resume() {
        foreground = true
        keepAlive.appBecameActive()
        if joiningWiFi, sessionScope != nil { liveActivity.show(activityState(.connecting), immediately: true) }
        if let scope = resumeOnForeground {
            resumeOnForeground = nil
            resumeInterruptedImport(scope)
            return
        }
        guard !busy else { return }
        startPhotosExport(mode: .automatic)
    }
    // MARK: 백그라운드 가져오기와 알림창 (#422)

    private func startSession(_ scope: GlassesImportScope) {
        resumeTask?.cancel(); resumeTask = nil; resumeOnForeground = nil
        backgroundInterrupted = false
        sessionScope = scope
        sessionPhotosDone = 0; sessionVideosDone = 0
        sessionPhotoTotal = 0; sessionVideoTotal = 0
        currentFileFraction = 0
        // 앱 화면에서 켜야 백그라운드에서도 유지된다. 위치 권한이 없으면 켜지지 않는다.
        keepAlive.start()
    }
    private func endSession() {
        sessionScope = nil
        backgroundInterrupted = false
        currentFileFraction = 0
        keepAlive.stop()
    }
    /// 백그라운드에서 더 이어 갈 수 없어 멈춘다. 알림창은 "멈췄어요"로 두고 앱으로 돌아오면 이어 받는다.
    private func pauseUntilForeground(_ scope: GlassesImportScope) {
        resumeOnForeground = scope
        liveActivity.show(activityState(.paused), immediately: true)
        endSession()
    }
    private func interruptForBackground() {
        guard let scope = sessionScope else { return }
        if task == nil {
            // 재연결을 기다리는 중이었다.
            busyRetryTask?.cancel(); busyRetryTask = nil
            pauseUntilForeground(scope)
            return
        }
        backgroundInterrupted = true
        requestStop()
    }
    private func resumeInterruptedImport(_ scope: GlassesImportScope) {
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            // 앱으로 돌아온 직후에는 안경 연결을 다시 확인하는 중일 수 있어 최대 10초 기다린다.
            for _ in 0..<20 {
                guard let self, self.foreground, !Task.isCancelled else { return }
                if !self.busy, self.currentDevice() != nil {
                    self.resumeTask = nil
                    if case .all = scope { self.importFromGlasses() } else { self.importLatestVideoFromGlasses() }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self, !Task.isCancelled else { return }
            self.resumeTask = nil
            self.liveActivity.end()
            self.allImportActive = false; self.latestVideoImportActive = false
            self.message = "안경이 연결되면 갤러리에서 다시 가져와 주세요."
        }
    }
    private func activityState(_ status: GlassesImportActivityAttributes.Status) -> GlassesImportActivityAttributes.ContentState {
        let done = sessionPhotosDone + sessionVideosDone
        if status == .finished {
            return .init(status: .finished, photos: sessionPhotosDone, videos: sessionVideosDone, received: done, percent: 100)
        }
        let total = sessionPhotoTotal + sessionVideoTotal
        let percent = total == 0 ? 0 : min(100, Int((Double(done) + currentFileFraction) / Double(total) * 100))
        return .init(status: status, photos: sessionPhotoTotal, videos: sessionVideoTotal, received: done, percent: percent)
    }
    func stop() async {
        guard let current = task else { return }
        stopping = true; current.cancel()
        // Signal network shutdown even if a local decoder is still unwinding.
        if let connection { _ = await connection.close() }
        await current.value
    }
    func requestStop() {
        if !backgroundInterrupted {
            // 사용자가 멈췄다: 앱 복귀 때 이어 받기와 알림창도 정리한다 (#422).
            resumeTask?.cancel(); resumeTask = nil
            if resumeOnForeground != nil {
                resumeOnForeground = nil
                allImportActive = false; latestVideoImportActive = false
                liveActivity.end()
            }
        }
        if task == nil, let busyRetryTask {
            busyRetryTask.cancel()
            self.busyRetryTask = nil
            allImportActive = false
            latestVideoImportActive = false
            message = "가져오기를 중지했어요. 완료된 파일은 앱에 보관합니다."
            liveActivity.end(); endSession()
            return
        }
        guard task != nil else { return }
        stopping = true; task?.cancel()
        if let connection { Task { _ = await connection.close() } }
    }
    func retryPhotosExport() {
        guard foreground else { return }
        startPhotosExport(mode: .userInitiated, selectedIDs: Set(captures.filter(\.format.isPhoto).map(\.id)))
    }
    func saveSelectedPhotos(_ ids: Set<UUID>) {
        guard foreground, !ids.isEmpty else { return }
        let photoIDs = Set(captures.filter { $0.format.isPhoto && ids.contains($0.id) }.map(\.id))
        guard !photoIDs.isEmpty else { return }
        startPhotosExport(mode: .userInitiated, selectedIDs: photoIDs)
    }
    func saveSelectedVideos(_ ids: Set<UUID>) {
        guard foreground, !ids.isEmpty else { return }
        let videoIDs = Set(captures.filter { $0.format.isVideo && ids.contains($0.id) }.map(\.id))
        guard !videoIDs.isEmpty else { return }
        startPhotosExport(mode: .userInitiated, selectedIDs: videoIDs)
    }
    func recognizePhoto(_ data: Data, localID: UUID?, repository: any LibraryRepository) async throws -> String {
        let text = try await LocalPhotoProcessor().recognize(jpeg: data)
        if let localID { try await repository.saveRecognizedText(text, photoID: localID) }
        return text
    }
    private func startPhotosExport(mode: CaptureExportCoordinator.Mode, selectedIDs: Set<UUID>? = nil) {
        guard !busy else { return }
        busy = true; stopping = false
    let owner = accountID
    let activeStore = store
    let activeExporter = exporter
        let ticket = UUID(); generation = ticket
        beginBackgroundWindow(ticket)
        task = Task { [self] in
            defer { finish(ticket) }
    await exportAcceptedCaptures(mode: mode, selectedIDs: selectedIDs, using: activeExporter)
    do {
        let loaded = try await activeStore.load()
        if owner == accountID { captures = loaded }
    } catch { exportMessage = describe(error) }
        }
    }
    private func beginBackgroundWindow(_ ticket: UUID) {
        backgroundWindow = CaptureBackgroundWindow { [weak self] in
            guard let self, generation == ticket else { return }
            // 가져오기는 유지 장치가 앱을 살려 두면 계속하고, 아니면 멈춘 뒤 앱 복귀 때 이어 받는다 (#422).
            if keepsImportingInBackground {
                if !keepAlive.isRunning { interruptForBackground() }
            } else {
                requestStop()
            }
        }
    }
    private func finish(_ ticket: UUID) {
        guard generation == ticket else { return }
        backgroundWindow?.end(); backgroundWindow = nil
        task = nil; stopping = false
        transferFile = nil; downloadProgress = nil
        CaptureExportBackground.shared.scheduleIfNeeded()
        busy = false
        checkingGlassesMedia = false
        if busyRetryTask == nil { endSession() }
        if busyRetryTask == nil, allImportError == nil, resumeOnForeground == nil { allImportActive = false }
        if busyRetryTask == nil { latestVideoImportActive = false }
        if pendingLatestVideoImport, foreground, accountID != nil {
            pendingLatestVideoImport = false
            importLatestVideoFromGlasses()
            return
        }
        if reloadAfterFinish {
            reloadAfterFinish = false
            Task { await reload() }
        }
    }
    private func receiveProgress(_ progress: GlassesTransferProgress, ticket: UUID, file: UUID) {
        guard generation == ticket, transferFile == file, connection != nil, !stopping, !Task.isCancelled else { return }
        downloadProgress = progress
        if let percent = progress.percent {
            currentFileFraction = Double(min(max(percent, 0), 100)) / 100
            liveActivity.show(activityState(.downloading), immediately: false)
        }
        if allImportActive, let percent = progress.percent {
            allImportPercent = max(allImportPercent, 20 + (80 * (completed * 100 + percent)) / max(total * 100, 1))
        }
        if latestVideoImportActive, let percent = progress.percent {
            latestVideoImportPercent = max(latestVideoImportPercent, min(80, 30 + percent / 2))
        }
    }
    private func receiveIndexRetry(_ attempt: Int, ticket: UUID) {
        guard generation == ticket, connection != nil, !stopping else { return }
        message = "안경 파일 목록 응답을 다시 확인하고 있어요. (\(attempt)/2)"
        if latestVideoImportActive { latestVideoImportPercent = max(latestVideoImportPercent, 12 + attempt * 2) }
    }
    private func exportAcceptedCaptures(mode: CaptureExportCoordinator.Mode, selectedIDs: Set<UUID>? = nil,
                                        using exporter: CaptureExportCoordinator) async {
        do {
            exportMessage = "폰 갤러리에 저장하고 있어요."
            let report = try await exporter.run(mode: mode, selectedIDs: selectedIDs)
            let hasResult = report.saved > 0 || report.waiting > 0 || report.uncertain > 0 || report.failed > 0 || report.authorizationRequired || report.cancelled
            exportMessage = hasResult ? report.message : nil
        } catch { exportMessage = error is CancellationError ? "폰 갤러리 저장을 중지했어요. 앱 원본은 유지합니다." : describe(error) }
    }
    private func describe(_ error: Error) -> String {
        if let value = error as? GlassesFileLinkFailure { return value.message }
        if let value = error as? GlassesHotspotFailure { return value.message }
        if let value = error as? GlassesTransferFailure { return value.message }
        if let value = error as? CaptureStoreFailure { return value.message }
        if let value = error as? PhotoExportFailure { return value.message }
        if let activity = error as? ActivityFailure, case .busy(let owner) = activity {
            return "\(owner.title)에서 안경을 사용 중이에요. 해당 작업을 마친 뒤 다시 시도해 주세요."
        }
        return "파일 가져오기를 마치지 못했어요. 연결 상태와 저장 공간을 확인해 주세요."
    }
}

/// 안경 사진·영상 가져오기 알림창 (#422). AI 대화 알림창(`VoiceLiveActivity`)과 같은 방식이다.
/// 가져오기를 시작할 때(앱 화면) 띄워야 iOS가 막지 않는다. 진행률은 자주 바뀌므로 1초에 한 번만 보낸다.
@MainActor final class GlassesImportLiveActivity {
    /// 보관함 가져오기와 안경 버튼·알림 사진 가져오기(#422)가 함께 쓴다.
    static let shared = GlassesImportLiveActivity()
    typealias State = GlassesImportActivityAttributes.ContentState
    private var activity: Activity<GlassesImportActivityAttributes>?
    private var shown: State?
    private var pending: State?
    private var lastSent = Date.distantPast
    private var flushTask: Task<Void, Never>?
    /// 갱신과 닫기를 보낸 순서대로 처리한다.
    private var chain: Task<Void, Never>?

    private init() {
        // 지난 실행에서 남은 알림창(가져오는 중에 앱이 종료됨)은 더 이상 따라갈 것이 없다.
        Task { @MainActor [weak self] in
            for leftover in Activity<GlassesImportActivityAttributes>.activities where leftover.id != self?.activity?.id {
                await leftover.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private var alive: Bool {
        guard let activity else { return false }
        return activity.activityState != .ended && activity.activityState != .dismissed
    }

    /// 상태가 바뀌면 바로, 진행률만 바뀌면 1초에 한 번 보낸다.
    func show(_ state: State, immediately: Bool) {
        pending = state
        if immediately || Date().timeIntervalSince(lastSent) >= 1 { flush(); return }
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flush()
        }
    }

    /// 완료 문구를 4초 보여 준 뒤 닫는다.
    func finish(_ state: State) {
        flushTask?.cancel(); flushTask = nil; pending = nil
        guard let finished = activity, alive else { activity = nil; shown = nil; return }
        activity = nil; shown = nil
        let content = ActivityContent(state: state, staleDate: nil)
        enqueue {
            await finished.update(content)
            await finished.end(content, dismissalPolicy: .after(.now.addingTimeInterval(4)))
        }
    }

    func end() {
        flushTask?.cancel(); flushTask = nil; pending = nil
        guard let finished = activity else { return }
        activity = nil; shown = nil
        enqueue { await finished.end(nil, dismissalPolicy: .immediate) }
    }

    private func flush() {
        flushTask?.cancel(); flushTask = nil
        guard let state = pending else { return }
        pending = nil
        if let current = activity, alive {
            guard state != shown else { return }
            shown = state; lastSent = .now
            let content = ActivityContent(state: state, staleDate: nil)
            enqueue { await current.update(content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // 사용자가 지운 알림창은 상태가 바뀔 때만 다시 띄운다. 백그라운드에서는 iOS가 막으므로 실패해도 그대로 둔다.
        if activity != nil, shown?.status == state.status { return }
        do {
            activity = try Activity.request(attributes: GlassesImportActivityAttributes(),
                                            content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            shown = state; lastSent = .now
        } catch {
            activity = nil
            NSLog("[TanosiGallery] #422 import live activity request failed: %@", String(describing: error))
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = chain
        chain = Task { @MainActor in
            await previous?.value
            await work()
        }
    }
}
