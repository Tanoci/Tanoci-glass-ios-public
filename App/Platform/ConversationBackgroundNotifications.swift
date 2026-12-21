import AVFoundation
import Foundation
import TanosiCore
import UIKit
#if canImport(UserNotifications)
@preconcurrency import UserNotifications
#endif

#if canImport(UserNotifications)
/// Local warnings follow the connected glasses, including a live session in background.
@MainActor final class GlassesBatteryNotifications {
    static let shared = GlassesBatteryNotifications()
    nonisolated static let prefix = "tanoci.glasses.battery."

    private var device: UUID?
    private var policy = GlassesBatteryAlertPolicy()
    private var routePolicy = GlassesChargingRouteAlertPolicy()
    private var authorized = false
    private var authorization: Task<Void, Never>?

    func bind(device: UUID?) {
        guard self.device != device else { return }
        self.device = device
        policy = GlassesBatteryAlertPolicy()
        routePolicy = GlassesChargingRouteAlertPolicy()
        authorized = false
        authorization?.cancel()
        authorization = nil
        guard device != nil else { return }
        authorization = Task { [weak self] in
            await WalkingNotifications.shared.prepareCategories()
            let center = UNUserNotificationCenter.current()
            let current = await center.notificationSettings()
            if current.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let settings = await center.notificationSettings()
            guard !Task.isCancelled else { return }
            self?.authorized = settings.authorizationStatus == .authorized ||
                settings.authorizationStatus == .provisional
            self?.authorization = nil
        }
    }

    // MARK: 충전 중 출력 알림 (#434)
    /// 안경은 충전기에 꽂으면 저절로 켜져 아이폰 블루투스 출력으로 남고, 전화도 안경으로 간다. iOS는 앱이 그 출력을
    /// 바꾸지 못하게 해서, 충전 중 출력이 안경이면 알리고 누르면 출력 선택 창(#432)을 띄워 사용자가 고르게 한다.
    nonisolated static let routePrefix = prefix + "route."
    static let routeAlertKey = "tanoci.glasses.chargingRouteAlert"
    static var routeAlertEnabled: Bool { UserDefaults.standard.object(forKey: routeAlertKey) as? Bool ?? true }
    /// 지금 시스템 출력이 안경(M08)인지. 이어폰 모드(#432)와 같은 이름 기준.
    static var outputIsGlasses: Bool {
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            bluetooth.contains($0.portType) && !EarphoneOutputPreference.isEarphoneName($0.portName)
        }
    }

    func observeRoute(device: UUID, charging: Bool) {
        guard self.device == device, authorized,
              let alert = routePolicy.observe(charging: charging, onGlasses: Self.outputIsGlasses,
                                              enabled: Self.routeAlertEnabled) else { return }
        let content = UNMutableNotificationContent()
        switch alert {
        case .chargingOnGlasses:
            content.title = "안경으로 소리가 연결되어 있어요"
            content.body = "충전 중에도 전화가 안경으로 갈 수 있어요. 눌러서 휴대폰 스피커로 바꾸세요."
        case .unplugged:
            content.title = "안경 충전이 끝났어요"
            content.body = "눌러서 안경으로 소리를 다시 들을 수 있어요."
        }
        content.sound = .default
        content.threadIdentifier = Self.prefix + device.uuidString
        let ids = [Self.routePrefix + "charging", Self.routePrefix + "unplugged"]
        let id = alert == .chargingOnGlasses ? ids[0] : ids[1]
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        Task {
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// 출력 알림을 누르면 앱이 화면에 올라온 뒤 출력 선택 창을 띄운다. iOS는 앱이 떠 있을 때만 이 창을 연다.
    @discardableResult func handle(requestID: String) -> Bool {
        guard requestID.hasPrefix(Self.routePrefix) else { return false }
        Task { @MainActor in
            for _ in 0..<20 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(150))
            }
            try? await Task.sleep(for: .milliseconds(300))
            TranslationRoutePickerPresenter.present()
        }
        return true
    }

    func observe(device: UUID, percent: Int, charging: Bool, live: Bool) {
        guard self.device == device, authorized,
              let alert = policy.observe(percent: percent, charging: charging, live: live) else { return }
        let content = UNMutableNotificationContent()
        switch alert {
        case .lowBattery:
            content.title = "안경 배터리 20% 이하"
            content.body = "안경을 충전해 주세요."
        case .liveMayStop:
            content.title = "안경 배터리가 부족합니다"
            content.body = "안경 배터리가 30% 이하입니다. 라이브가 끊길 수 있으니 안경을 충전해 주세요."
        }
        content.sound = .default
        content.threadIdentifier = Self.prefix + device.uuidString
        let id = Self.prefix + UUID().uuidString
        Task {
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}
#endif

/// A notification controls only its original live in-memory conversation.
/// Unique publication IDs keep late OS add completions from deleting a new alert.
@MainActor final class ConversationBackgroundNotifications {
    static let category = "tanoci.conversation.controls"
    static let postsOngoingNotice = false
    static let prefix = "tanoci.conversation.session."
    static let stopAction = "tanoci.conversation.stop"
    static let title = "타노시 AI 대화"
    static let body = "음성 대화가 진행 중이에요. 알림을 길게 눌러 대화를 종료할 수 있어요."
    private let authorize: @MainActor () async -> Bool
    private let post: @MainActor (String) async throws -> Void
    private let remove: @MainActor ([String]) -> Void
    var onStop: (@MainActor (UUID) -> Void)?
    var onOpen: (@MainActor (UUID) -> Void)?
    var onUnavailable: (@MainActor (UUID) -> Void)?
    private(set) var owner: UUID?
    private var background = false, allowed = false
    private var authorization: Task<Void, Never>?
    private var posting: Task<Void, Never>?
    private var requestID: String?
    private var posted = false

    init(authorize: @escaping @MainActor () async -> Bool,
         post: @escaping @MainActor (String) async throws -> Void,
         remove: @escaping @MainActor ([String]) -> Void) {
        self.authorize = authorize; self.post = post; self.remove = remove
    }
    func bind(_ value: UUID?) {
        guard owner != value else { return }
        clear(); owner = value
        guard let value else { return }
        authorization = Task { [weak self] in
            guard let self else { return }
            let accepted = await authorize()
            guard owner == value, !Task.isCancelled else { return }
            authorization = nil; allowed = accepted
            if accepted { publish() } else { onUnavailable?(value) }
        }
    }
    func setBackground(_ value: Bool) {
        background = value
        if value { publish() } else { removeCurrent() }
    }
    /// Returns true for our namespace, including a stale action after app restart.
    @discardableResult func handle(requestID: String, action: String, defaultAction: String) -> Bool {
        guard requestID.hasPrefix(Self.prefix) else { return false }
        guard let owner, self.requestID == requestID else { remove([requestID]); return true }
        if action == Self.stopAction {
            clear() // Repeated delivery cannot stop a replacement conversation.
            onStop?(owner)
        } else if action == defaultAction { onOpen?(owner) }
        return true
    }
    func removeStale(_ identifiers: [String]) {
        remove(identifiers.filter { $0.hasPrefix(Self.prefix) && $0 != requestID })
    }
    private func clear() {
        owner = nil; allowed = false
        authorization?.cancel(); authorization = nil
        removeCurrent()
    }
    private func removeCurrent() {
        posting?.cancel(); posting = nil
        if let requestID { remove([requestID]) }
        requestID = nil; posted = false
    }
    private func publish() {
        // #377: the "음성 대화가 진행 중이에요" notice is no longer posted (it also lingered after a conversation
        // had ended). The background conversation itself is unchanged; it is stopped in the app or by voice.
        guard Self.postsOngoingNotice else { return }
        guard background, allowed, let owner, requestID == nil, !posted else { return }
        let id = Self.prefix + owner.uuidString + "." + UUID().uuidString
        requestID = id
        posting = Task { [weak self] in
            guard let self else { return }
            do {
                try await post(id)
                guard self.owner == owner, requestID == id, background, !Task.isCancelled else {
                    remove([id]); return
                }
                posted = true; posting = nil
            } catch {
                remove([id])
                if self.owner == owner, requestID == id {
                    requestID = nil; posted = false; posting = nil
                    if !Task.isCancelled { onUnavailable?(owner) }
                }
            }
        }
    }
}

#if canImport(UserNotifications)
extension ConversationBackgroundNotifications {
    static let shared = ConversationBackgroundNotifications(authorize: {
        await WalkingNotifications.shared.prepareCategories()
        // Bind only after a foreground voice start. Existing permission denial
        // leaves the explicit app stop button available and does not loop prompts.
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }, post: { id in
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body
        content.categoryIdentifier = category; content.threadIdentifier = category
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }, remove: { identifiers in
        guard !identifiers.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    })
    static var notificationCategory: UNNotificationCategory {
        UNNotificationCategory(identifier: category, actions: [
            UNNotificationAction(identifier: stopAction, title: "대화 종료", options: [])
        ], intentIdentifiers: [], options: [])
    }
}
#endif

#if canImport(UserNotifications)
/// Tells the user that an interpretation left running in the background has ended on its own.
/// Tapping it only opens TANOCI; the unsaved interpretation record is still on the interpretation screen.
@MainActor enum TranslationBackgroundNotice {
    static let identifier = "tanoci.translation.ended"
    static func postEnded(_ reason: String?) {
        let content = UNMutableNotificationContent()
        content.title = "통역이 끝났어요"
        let detail = reason.map { $0 + " " } ?? ""
        content.body = detail + "다시 시작하려면 TANOCI를 열어 주세요."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { _ in }
    }
}
#endif

#if canImport(UserNotifications)
/// 안경 물리 버튼이 백그라운드에서 눌렸을 때 화면이 필요한 동작을 알림 탭으로 이어 준다 (#365).
/// iOS는 앱이 스스로 화면을 열 수 없어서, 알림을 탭하면 앱이 열리며 해당 기능이 시작된다.
@MainActor final class GlassesButtonLaunch {
    enum Kind: String { case conversation, photo, video, photoReady, photoPending, videoPending, timeMachineSaved
        var title: String {
            switch self {
            case .videoPending: return "안경 영상 가져오기"
            case .conversation: return "타노시 AI 시작"
            case .photo: return "안경 사진 촬영"
            case .video: return "안경 동영상 촬영"
            case .photoReady: return "사진 확인"
            case .photoPending: return "안경 사진 가져오기"
            case .timeMachineSaved: return "타임머신 영상 저장"
            }
        }
        var body: String {
            switch self {
            case .conversation: return "알림을 탭하면 타노시 AI 음성 대화를 시작해요."
            case .photo: return "알림을 탭하면 카메라가 열려요."
            case .video: return "알림을 탭하면 동영상 화면이 열려요."
            case .photoReady: return "안경으로 찍은 사진을 가져왔어요. 탭해서 확인하세요."
            case .photoPending: return "탭하면 안경에서 찍은 사진을 가져와요."
            case .videoPending: return "탭하면 안경에서 찍은 영상을 가져와요."
            case .timeMachineSaved: return "타임머신 영상을 갤러리에 저장했어요. 탭해서 확인하세요."
            }
        }
    }
    static let shared = GlassesButtonLaunch()
    nonisolated static let prefix = "tanoci.glasses.button."
    var onTap: (@MainActor (Kind) -> Void)?

    func post(_ kind: Kind) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = kind.title; content.body = kind.body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        // 영상 알림은 사진 알림과 다른 묶음으로 보여 준다 (#365).
        if kind == .videoPending || kind == .video || kind == .timeMachineSaved { content.threadIdentifier = Self.videoThread }
        try? await center.add(UNNotificationRequest(identifier: Self.prefix + kind.rawValue, content: content, trigger: nil))
    }

    /// 안경 사진 알림은 종류마다 1개만 남기고 장수만 바꾼다 (#365). 같은 ID로 다시 올리면 iOS가 기존 알림을 바꿔 준다.
    /// 백그라운드에서 찍은 사진과 AI 대화 중에 찍은 사진은 서로 다른 알림·묶음으로 나눈다.
    func postPhotoPending(shots: Int, duringConversation: Bool = false, duringWakeStandby: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = duringConversation ? "AI 대화 중 찍은 사진" : Kind.photoPending.title
        let place = duringConversation ? "AI 대화 중에 찍은 사진" : "안경으로 찍은 사진"
        if duringWakeStandby {
            // 대기모드에서는 사진을 가져오는 동안 안경 마이크를 쓰지 못한다 (#365). 미리 알려 둔다.
            content.body = "\(place) \(shots)장이 있어요. 가져오는 동안에는 잠시 '타노시' 호출이 안 돼요. 다 가져온 뒤 다시 불러 주세요."
        } else {
            content.body = shots > 1
                ? "\(place) \(shots)장이 있어요. 탭하면 안경에 연결해 모두 가져와요."
                : "\(place) 1장이 있어요. 탭하면 안경에 연결해 가져와요."
        }
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = duringConversation ? Self.conversationPhotoThread : Self.photoThread
        let id = Self.prefix + Kind.photoPending.rawValue + (duringConversation ? ".conversation" : ".background")
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
    /// 대화 중 사진 알림만 지운다 (#365). 남은 사진은 백그라운드 사진 알림 하나로 다시 센다.
    func removeConversationPhotoPending() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: [Self.prefix + Kind.photoPending.rawValue + ".conversation"])
    }
    /// 사진 가져오기를 시작하면 쌓인 사진 알림을 모두 지운다.
    func clearPhotoPending() {
        let center = UNUserNotificationCenter.current()
        let photoPrefix = Self.prefix + Kind.photoPending.rawValue
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(photoPrefix) }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }
    /// 보관함 가져오기로 안경 파일을 모두 받았을 때 (#394): 사용자에게 간 사진·영상 알림을 모두 지운다.
    func clearMediaPending() {
        let center = UNUserNotificationCenter.current()
        let prefixes = [Self.prefix + Kind.photoPending.rawValue, Self.prefix + Kind.videoPending.rawValue]
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { id in prefixes.contains { id.hasPrefix($0) } }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
        center.getPendingNotificationRequests { pending in
            let ids = pending.map(\.identifier).filter { id in prefixes.contains { id.hasPrefix($0) } }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
    nonisolated static let photoThread = "tanoci.glasses.photos"
    nonisolated static let conversationPhotoThread = "tanoci.glasses.photos.conversation"
    nonisolated static let videoThread = "tanoci.glasses.videos"

    /// 우리 알림이면 true. 탭(기본 동작)일 때만 기능을 시작한다.
    @discardableResult func handle(requestID: String, action: String, defaultAction: String) -> Bool {
        guard requestID.hasPrefix(Self.prefix) else { return false }
        // 사진 알림은 "photoPending.<UUID>" 형식이라 점 앞부분만 종류로 쓴다.
        let rest = requestID.dropFirst(Self.prefix.count)
        guard let kind = Kind(rawValue: String(rest.split(separator: ".", maxSplits: 1).first ?? rest)) else { return false }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [requestID])
        if action == defaultAction { onTap?(kind) }
        return true
    }
}
#endif

#if canImport(UserNotifications)
/// #377: what the AI conversation could not do while TANOCI was in the background (walking guidance,
/// interpretation, a screen) is sent as a notification, and tapping it does it. Results of what it did
/// in the background (alarm, calendar, memo) are sent the same way, without an action.
@MainActor final class ConversationActionNotifications {
    enum Action: Equatable { case feature(AppFeature), translation(PartnerLanguage?), navigate(name: String, address: String?) }
    static let shared = ConversationActionNotifications()
    nonisolated static let prefix = "tanoci.conversation.action."
    /// Set by the app: performs a tapped action once TANOCI is in front.
    var onAction: (@MainActor (Action) -> Void)?
    private var actions: [String: Action] = [:]

    func post(title: String, body: String, action: Action? = nil) {
        let id = Self.prefix + UUID().uuidString
        if let action { actions[id] = action; if actions.count > 20 { actions.removeValue(forKey: actions.keys.first!) } }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        content.threadIdentifier = Self.prefix
        Task {
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// Returns true for this namespace.
    @discardableResult func handle(requestID: String, action: String, defaultAction: String) -> Bool {
        guard requestID.hasPrefix(Self.prefix) else { return false }
        if action == defaultAction, let value = actions.removeValue(forKey: requestID) { onAction?(value) }
        return true
    }
}
#endif

#if canImport(UserNotifications)
/// AI 답변 음성이 나오기 시작할 때 볼륨이 낮으면(16칸 중 4칸, 25% 이하) 볼륨을 올리라고 알린다 (#366).
/// 앱이 열려 있으면 배너로, 백그라운드·잠금이면 일반 알림으로 보인다. 대화마다 한 번만 알린다.
@MainActor enum ConversationVolumeNotice {
    static let prefix = "tanoci.conversation.lowVolume"
    static let threshold: Float = 0.26
    static func postIfLow(_ volume: Float) {
        guard volume <= threshold else { return }
        let content = UNMutableNotificationContent()
        content.title = "소리가 작아요"
        content.body = "볼륨이 낮아 AI 답변 음성이 잘 안 들릴 수 있어요. 볼륨을 올려 주세요."
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [prefix])
        center.add(UNNotificationRequest(identifier: prefix, content: content, trigger: nil)) { _ in }
    }
    /// 볼륨을 다시 올리면 띄워 둔 알림을 지운다 (#397).
    static func clear() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [prefix])
    }
}
#endif
