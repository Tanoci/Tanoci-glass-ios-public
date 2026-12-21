import Foundation
import UIKit
import MessageUI
import TanosiCore

/// Final OS boundary. The owner must retire AI audio and freshly revalidate the
/// selected contact before calling open. The last allowed check and OS call run
/// together on the main actor, without a suspension between them.
@MainActor final class PhoneCommunicationUI: NSObject, MFMessageComposeViewControllerDelegate {
    private weak var host: UIViewController?
    private var composer: MFMessageComposeViewController?
    private var finishingComposer = false
    private var opening: UUID?
    private var completion: ((DeviceActionResult) -> Void)?
    private var deadline: Task<Void, Never>?
    private var used: [UUID: TimeInterval] = [:]
    private let now: @MainActor () -> TimeInterval
    private let wait: @Sendable () async throws -> Void
    var onMessageResult: ((DeviceActionResult) -> Void)?
    var busy: Bool { opening != nil || composer != nil }
    init(now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds: 10_000_000_000) }) {
        self.now = now; self.wait = wait; super.init()
    }
    func attach(_ controller: UIViewController) { host = controller }
    func detach(_ controller: UIViewController) { if host === controller { host = nil } }
    func canPerform(_ kind: String) -> Bool {
        guard !busy, UIApplication.shared.applicationState == .active else { return false }
        switch kind {
        case "call": return UIApplication.shared.canOpenURL(URL(string: "tel:123")!)
        case "sms": return MFMessageComposeViewController.canSendText() && presenterReady
        default: return false
        }
    }
    private var presenterReady: Bool {
        guard let host else { return false }
        return host.viewIfLoaded?.window != nil && host.presentedViewController == nil && !host.isBeingDismissed && !host.isBeingPresented
    }
    func open(_ request: ConfirmedCommunication, allowed: @MainActor () -> Bool,
              completion receive: @escaping (DeviceActionResult) -> Void) {
        let instant = now()
        // Expired confirmations can never open again, so retain only IDs still
        // within their replay window instead of imposing a lifetime call quota.
        used = used.filter { let age = instant - $0.value; return !age.isFinite || age < 10 }
        guard used[request.id] == nil else { receive(.init("duplicate", "같은 전화·문자 요청은 한 번만 처리해요.")); return }
        guard !busy else { receive(.init("busy", "이전 전화·문자 화면의 처리가 끝나지 않았어요.")); return }
        guard request.isFresh(at: instant), !Task.isCancelled, allowed(), UIApplication.shared.applicationState == .active else {
            receive(.init("cancelled", "상태가 바뀌거나 확인 시간이 지나 전화·문자를 실행하지 않았어요.")); return
        }
        guard used.count < 256, MainCommunicationTools.safeNumber(request.contact.number),
              request.kind == "call" ? request.body.isEmpty : (request.kind == "sms" && !request.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && request.body.utf16.count <= 1_000 && !request.body.contains("\0")),
              canPerform(request.kind) else { receive(.init("unavailable", "전화·문자 작성 화면을 열 수 없어요. 휴대폰에서 확인해 주세요.")); return }
        used[request.id] = request.confirmedAt; opening = request.id; completion = receive
        let id = request.id, wait = self.wait
        deadline = Task { [weak self] in
            do { try await wait() } catch { return }
            guard !Task.isCancelled else { return }
            self?.finish(id, result: .init("outcome_unknown", "전화·문자 화면의 응답을 확인하지 못했어요. 다시 요청하기 전에 휴대폰에서 확인해 주세요."), retired: false)
        }
        if request.kind == "call" {
            // Only a validated phone number becomes a tel URL. No model URL,
            // USSD, pause/wait modifier, callback or body can reach UIApplication.
            let digits = request.contact.number.filter { $0.isASCII && $0.isNumber }
            let number = (request.contact.number.hasPrefix("+") ? "+" : "") + digits
            let url = URL(string: "tel:" + number)!
            UIApplication.shared.open(url, options: [:]) { [weak self] accepted in
                Task { @MainActor in
                    self?.finish(id, result: accepted ? .init("requested", "전화 앱에 요청을 전달했어요. 실제 발신과 연결 상태는 전화 앱에서 확인해 주세요.") : .init("failed", "전화 앱에서 요청이 완료되지 않았어요. 휴대폰에서 확인해 주세요."), retired: true)
                }
            }
        } else {
            guard let host else { finish(id, result: .init("failed", "문자 작성 화면을 열지 못했어요."), retired: true); return }
            let controller = MFMessageComposeViewController()
            controller.recipients = [request.contact.number]; controller.body = request.body
            controller.messageComposeDelegate = self; controller.isModalInPresentation = true
            composer = controller; finishingComposer = false
            host.present(controller, animated: true) { [weak self, weak controller] in
                guard let self, let controller, self.composer === controller else { return }
                let opened = controller.presentingViewController != nil && controller.viewIfLoaded?.window != nil
                if !opened { controller.messageComposeDelegate = nil; self.composer = nil }
                self.finish(id, result: opened ? .init("opened", "문자 작성 화면을 열었어요. 아직 전송하지 않았어요. 내용을 확인하고 전송을 눌러 주세요.") : .init("failed", "문자 작성 화면을 열지 못했어요. 휴대폰에서 다시 시도해 주세요."), retired: true)
            }
        }
    }
    private func finish(_ id: UUID, result: DeviceActionResult, retired: Bool) {
        guard opening == id else { return }
        if retired { opening = nil }
        deadline?.cancel(); deadline = nil
        let receive = completion; completion = nil; receive?(result)
        // Timeout publishes uncertainty, but cannot release a native operation
        // whose actual callback has not arrived. Late callbacks only retire it.
    }
    func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        guard composer === controller, !finishingComposer else { return }
        finishingComposer = true; controller.messageComposeDelegate = nil
        let receipt: DeviceActionResult
        switch result {
        case .cancelled: receipt = .init("cancelled", "문자 작성을 취소했어요. 전송하지 않았어요.")
        case .sent: receipt = .init("requested", "메시지 앱에 전송을 요청했어요. 상대방에게 도착했는지는 메시지 앱에서 확인해 주세요.")
        case .failed: receipt = .init("failed", "메시지 전송 요청이 실패했어요. 메시지 앱에서 확인해 주세요.")
        @unknown default: receipt = .init("outcome_unknown", "메시지 처리 결과를 확인하지 못했어요. 메시지 앱에서 확인해 주세요.")
        }
        if let opening { finish(opening, result: receipt, retired: true) }
        controller.dismiss(animated: true) { [weak self, weak controller] in
            guard let self, let controller, self.composer === controller else { return }
            self.composer = nil; self.finishingComposer = false; self.onMessageResult?(receipt)
        }
    }
}
