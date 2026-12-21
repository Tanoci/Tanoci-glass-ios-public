@preconcurrency import UserNotifications
import ActivityKit
import UIKit
import TanosiCore
import FirebaseCore
import FirebaseAppCheck

/// Generic local controls; destination, coordinates and route never enter an alert.
/// The token is useful only while its original in-memory session remains active.
@MainActor final class WalkingNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WalkingNotifications()
    private static let category = "tanoci.walking.controls"
    private static let prefix = "tanoci.walking.session."
    private let center = UNUserNotificationCenter.current()
    private weak var session: WalkingGuidanceSession?
    private var background = false
    private var allowed = false
    private var revision = UUID()
    private var preparation: Task<Void, Never>?
    private var authorization: Task<Void, Never>?
    private var posting: Task<Void, Never>?
    private var postedID: String?
    var onNotice: (@MainActor (String?) -> Void)?
    var onOpen: (@MainActor () -> Void)?
    private override init() { super.init() }

    func install() {
        guard preparation == nil else { return }
        center.delegate = self
        preparation = Task { [self] in
            var categories = await center.notificationCategories()
            categories = categories.filter { $0.identifier != Self.category && $0.identifier != ConversationBackgroundNotifications.category }
            categories.insert(ConversationBackgroundNotifications.notificationCategory)
            categories.insert(UNNotificationCategory(identifier: Self.category, actions: [
                UNNotificationAction(identifier: WalkingControlAction.stop.rawValue, title: "안내 중지", options: []),
                UNNotificationAction(identifier: WalkingControlAction.toggleMute.rawValue, title: "음소거 전환", options: []),
                UNNotificationAction(identifier: WalkingControlAction.repeatInstruction.rawValue, title: "다시 듣기", options: [])
            ], intentIdentifiers: [], options: []))
            center.setNotificationCategories(categories)
            let delivered = await center.deliveredNotifications()
            let pending = await center.pendingNotificationRequests()
            let activeID = session.map { identifier($0.id) }
            let stale = Set(delivered.map { $0.request.identifier } + pending.map(\.identifier))
                .filter { $0.hasPrefix(Self.prefix) && $0 != activeID }
            remove(Array(stale))
            ConversationBackgroundNotifications.shared.removeStale(delivered.map { $0.request.identifier } + pending.map(\.identifier))
        }
    }
    func prepareCategories() async { install(); await preparation?.value }
    func bind(_ next: WalkingGuidanceSession) {
        install(); clear(); session = next; onNotice?(nil)
        let ticket = revision
        authorization = Task { [weak self] in
            guard let self else { return }
            await preparation?.value
            guard revision == ticket, isActive else { return }
            let authorized: Bool
            do { authorized = try await center.requestAuthorization(options: [.alert]) }
            catch { authorized = false }
            guard revision == ticket, isActive else { return }
            allowed = authorized
            if !allowed { onNotice?("알림을 허용하지 않아 잠금 화면의 안내 버튼을 표시할 수 없어요. 앱의 안내 화면에서 중지할 수 있어요.") }
            postIfNeeded()
        }
    }
    func setBackground(_ value: Bool) {
        background = value
        if value { postIfNeeded() }
        else {
            // Keep the in-flight task until its add/remove receipt returns. A
            // rapid background/foreground/background cycle must not let the old
            // completion remove a newly posted notification with the same ID.
            posting?.cancel()
            if let session { remove([identifier(session.id)]) }
            postedID = nil
        }
    }
    func refresh() { if !isActive { clear() } }
    private var isActive: Bool { session?.phase == .running || session?.phase == .arriving }
    private func identifier(_ id: UUID) -> String { Self.prefix + id.uuidString }
    private func postIfNeeded() {
        guard background, allowed, isActive, let session else { return }
        let id = identifier(session.id), ticket = revision
        guard postedID != id, posting == nil else { return }
        posting = Task { [weak self] in
            guard let self else { return }
            defer {
                if revision == ticket {
                    posting = nil
                    if Task.isCancelled, background, isActive { postIfNeeded() }
                }
            }
            let content = UNMutableNotificationContent()
            content.title = "타노시 보행 안내"
            content.body = "안내가 진행 중이에요. 알림을 길게 눌러 중지·음소거·다시 듣기를 사용할 수 있어요."
            content.categoryIdentifier = Self.category
            content.threadIdentifier = Self.category
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
                guard revision == ticket, background, isActive, self.session?.id == session.id, !Task.isCancelled else {
                    remove([id]); return
                }
                postedID = id
            } catch {
                if revision == ticket, isActive { onNotice?("안내 알림을 표시하지 못했어요. 앱의 안내 화면에서 중지할 수 있어요.") }
            }
        }
    }
    private func clear() {
        revision = UUID(); authorization?.cancel(); authorization = nil; posting?.cancel(); posting = nil
        if let session { remove([identifier(session.id)]) }
        session = nil; postedID = nil; allowed = false
    }
    private func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
    // Completion-handler forms on purpose: with the async forms iOS runs the completion on a background thread,
    // and tapping a notification crashed the app ("Call must be made on main thread").
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let options: UNNotificationPresentationOptions =
            notification.request.identifier.hasPrefix(GlassesBatteryNotifications.prefix) ? [.banner, .sound]
            : notification.request.identifier.hasPrefix(ConversationActionNotifications.prefix) ? [.banner, .list, .sound]
            // 볼륨이 낮다는 알림은 앱을 보고 있어도 배너로 띄운다 (#366).
            : notification.request.identifier.hasPrefix(ConversationVolumeNotice.prefix) ? [.banner, .list]
            // 앱이 열려 있어도 카메라 탭이 아니면 안경 사진·영상 알림을 보여 준다 (#365).
            : notification.request.identifier.hasPrefix(GlassesButtonLaunch.prefix) ? [.banner, .list, .sound] : []
        Task { @MainActor in completionHandler(options) }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let requestID = response.notification.request.identifier, action = response.actionIdentifier
        Task { @MainActor [weak self] in
            self?.handleResponse(requestID: requestID, action: action)
            completionHandler()
        }
    }
    private func handleResponse(requestID: String, action: String) {
        // A Claude request that arrived while TANOCI was in the background starts when its notification is tapped.
        if requestID == ClaudeForegroundLauncher.notificationID {
            ClaudeForegroundLauncher.shared.appBecameActive(fromNotification: true); return
        }
        if ConversationActionNotifications.shared.handle(requestID: requestID, action: action,
            defaultAction: UNNotificationDefaultActionIdentifier) { return }
        if GlassesButtonLaunch.shared.handle(requestID: requestID, action: action,
            defaultAction: UNNotificationDefaultActionIdentifier) { return }
        if GlassesBatteryNotifications.shared.handle(requestID: requestID) { return } // #434
        if ConversationBackgroundNotifications.shared.handle(requestID: requestID, action: action,
            defaultAction: UNNotificationDefaultActionIdentifier) { return }
        guard let session, requestID == identifier(session.id), isActive else {
            if requestID.hasPrefix(Self.prefix) { remove([requestID]) }; return
        }
        if action == UNNotificationDefaultActionIdentifier { onOpen?() }
        else {
            session.handleControl(action, sessionID: session.id)
            if isActive { postedID = nil; postIfNeeded() }
        }
        refresh()
    }
}

@MainActor final class TanosiApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if targetEnvironment(simulator)
        AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory())
        #else
        AppCheck.setAppCheckProviderFactory(TanosiAppCheckProviderFactory())
        #endif
        FirebaseApp.configure()
        WalkingNotifications.shared.install(); CaptureExportBackground.shared.register(); WeatherPrefetchBackground.shared.register()
        Task { _ = try? await CaptureLibrary.scratch.prepare() }
        // #430: 막 켜진 앱에서는 어떤 기능도 돌고 있지 않으니, 이전 실행이 남긴 알림창은 모두 닫는다.
        // 남은 알림창의 "종료"를 누르면 iOS가 앱을 띄우는데, 이때도 여기서 닫힌다.
        TanosiLiveActivities.endLeftovers()
        // #436: 앱이 꺼져 있을 때 Claude·ChatGPT 요청을 푸시로 받아 이어서 실행한다. 토큰 발급에는 알림 권한이 필요 없다.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        ClaudeBridgeClient.shared.setPushToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("[ClaudeBridge] push registration failed: %@", (error as NSError).domain)
    }

    /// #436: 서버가 보낸 무음 푸시. 꺼져 있던 앱이 백그라운드에서 깨어나 기다리던 요청을 받아 실행한다.
    /// async 형태는 완료 처리가 메인 밖에서 불려 문제가 됐던 적이 있어 완료 핸들러 형태를 쓴다.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard userInfo["tanoci"] as? String == "bridge" else { completionHandler(.noData); return }
        Task { @MainActor in
            await ClaudeBridgeClient.shared.wakeForPush()
            completionHandler(.newData)
        }
    }

    /// #430: 앱 전환기에서 앱을 지우면 녹음·AI 대화·통역 등도 함께 끝나므로, 그 알림창도 남기지 않는다.
    func applicationWillTerminate(_ application: UIApplication) {
        // 이 함수가 끝나면 프로세스가 바로 끝나므로, 닫기를 잠깐(최대 2초) 기다린다.
        // 메인 스레드를 기다리게 하므로 닫기는 메인 밖(detached)에서 돌린다.
        let done = DispatchSemaphore(value: 0)
        Task.detached { await TanosiLiveActivities.endAll(); done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }
}

/// #430: 앱의 실시간 알림창(음성 녹음, AI 대화, 타임머신, 통역, 안경 사진·영상 가져오기).
/// 알림창은 iOS가 따로 들고 있어 앱이 꺼져도 남는다. 알람·타이머는 앱이 꺼져도 울려야 해서 넣지 않는다.
enum TanosiLiveActivities {
    /// 지금 떠 있는 알림창을 모두 바로 닫는다.
    static func endAll() async {
        await end(Activity<MeetingActivityAttributes>.activities)
        await end(Activity<VoiceConversationActivityAttributes>.activities)
        await end(Activity<TimeMachineActivityAttributes>.activities)
        await end(Activity<TranslationActivityAttributes>.activities)
        await end(Activity<GlassesImportActivityAttributes>.activities)
    }

    /// 이전 실행이 남긴 알림창을 닫는다. 목록은 부른 순간 읽으므로, 그 뒤에 새로 뜬 알림창은 닫지 않는다.
    @MainActor static func endLeftovers() {
        let meeting = Activity<MeetingActivityAttributes>.activities
        let voice = Activity<VoiceConversationActivityAttributes>.activities
        let timeMachine = Activity<TimeMachineActivityAttributes>.activities
        let translation = Activity<TranslationActivityAttributes>.activities
        let glassesImport = Activity<GlassesImportActivityAttributes>.activities
        Task {
            await end(meeting); await end(voice); await end(timeMachine)
            await end(translation); await end(glassesImport)
        }
    }

    private static func end<A: ActivityAttributes>(_ activities: [Activity<A>]) async {
        for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}

private final class TanosiAppCheckProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        AppAttestProvider(app: app)
    }
}
