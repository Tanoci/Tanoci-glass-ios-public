import Foundation

/// This value is produced only after native confirmation. Consuming it requests
/// an OS handoff; it is never evidence that a call connected or a message arrived.
public struct ConfirmedCommunication: Sendable, Equatable {
    public let id: UUID, kind: String, contact: ContactPhone, body: String
    public let confirmedAt: TimeInterval
    public func isFresh(at now: TimeInterval) -> Bool {
        let age = now - confirmedAt
        return age.isFinite && age >= 0 && age < 10
    }
}

/// Shared confirmation boundary for MainCommunicationTools. Native lookup,
/// selection revalidation and capability checks are injected by the App.
/// The App must consume the staged handoff once, retire conversation audio,
/// recheck the selected contact and foreground state, then open the OS UI.
@MainActor public final class MainCommunicationActions {
    private let confirmation: DeviceActionConfirmation
    private let available: @MainActor () -> Bool
    private let prepareAccess: @MainActor () async throws -> Void
    private let search: @MainActor (String) async throws -> [ContactPhone]
    private let revalidate: @MainActor (ContactPhone) async throws -> Bool
    private let canPerform: @MainActor (String) -> Bool
    private let now: @MainActor () -> TimeInterval
    private var pending: ConfirmedCommunication?, epoch = UUID(), busy = false
    public init(confirmation: DeviceActionConfirmation, available: @escaping @MainActor () -> Bool,
                prepareAccess: @escaping @MainActor () async throws -> Void,
                search: @escaping @MainActor (String) async throws -> [ContactPhone],
                revalidate: @escaping @MainActor (ContactPhone) async throws -> Bool,
                canPerform: @escaping @MainActor (String) -> Bool,
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.confirmation = confirmation; self.available = available; self.prepareAccess = prepareAccess
        self.search = search; self.revalidate = revalidate; self.canPerform = canPerform; self.now = now
    }
    public func reset() { epoch = UUID(); pending = nil; confirmation.cancelSession() }
    public func takeConfirmed() -> ConfirmedCommunication? {
        guard !busy else { return nil }
        let value = pending; pending = nil
        guard let value, value.isFresh(at: now()), available(), canPerform(value.kind) else { return nil }
        return value
    }
    public func lookup(name: String, spoken: String) async throws -> [ContactPhone]? {
        try Task.checkCancellation()
        guard !busy, pending == nil else { return nil }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 100,
              !name.contains("\0"), !spoken.isEmpty, spoken.utf16.count <= 4_000 else { throw VoiceFailure.invalidProtocol }
        busy = true; let ticket = epoch; defer { busy = false }
        func current() throws { try Task.checkCancellation(); guard epoch == ticket else { throw CancellationError() } }
        guard available() else { throw ContactAccessFailure.foregroundRequired }
        try await prepareAccess(); try current()
        guard available() else { throw ContactAccessFailure.foregroundRequired }
        var found: [ContactPhone]?
        let result = try await confirmation.run(title: "연락처 검색", spoken: spoken, sharesPrivateData: true,
            details: [.init("찾을 이름", name, sensitive: true)]) { [search, available] in
            try current(); guard available() else { throw ContactAccessFailure.foregroundRequired }
            let rows = try await search(name); try current()
            guard available() else { throw ContactAccessFailure.foregroundRequired }
            guard rows.count <= 50, rows.allSatisfy(\.valid) else { throw ContactAccessFailure.unavailable }
            found = rows; return .init("completed", "연락처를 확인했어요.")
        }
        try current()
        return result.status == "completed" ? found : nil
    }
    public func perform(kind: String, contact: ContactPhone, body: String, spoken: String) async throws -> DeviceActionResult {
        try Task.checkCancellation()
        guard !busy, pending == nil else { return .init("busy", "다른 전화·문자 요청을 처리하고 있어요.") }
        guard ["call", "sms"].contains(kind), contact.valid, MainCommunicationTools.safeNumber(contact.number),
              body.utf16.count <= 1_000, !body.contains("\0"), kind == "sms" ? !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : body.isEmpty,
              !spoken.isEmpty, spoken.utf16.count <= 4_000 else { return .init("invalid_request", "대상과 내용을 다시 말씀해 주세요.") }
        busy = true; let ticket = epoch; defer { busy = false }
        func current() throws { try Task.checkCancellation(); guard epoch == ticket else { throw CancellationError() } }
        guard available() else { return Self.foregroundFailure }
        guard canPerform(kind) else { return Self.unsupportedFailure }
        do {
            if contact.identifier != MainCommunicationTools.directNumberIdentifier {
                try await prepareAccess(); try current()
                guard available() else { return Self.foregroundFailure }
                let valid = try await revalidate(contact); try current()
                guard valid else { return Self.changedFailure }
            }
            guard available() else { return Self.foregroundFailure }
            var details: [DeviceActionDetail] = [.init("대상", contact.name, sensitive: true), .init("번호", contact.number, sensitive: true),
                .init("실행 범위", kind == "call" ? "확인 후 AI 대화를 종료하고 전화 앱에 요청합니다. iOS에서 한 번 더 확인하며 통화 요금이 발생할 수 있습니다." : "확인 후 AI 대화를 종료하고 문자 작성 화면을 엽니다. 마지막 전송은 직접 눌러 주세요.")]
            if kind == "sms" { details.append(.init("문자 내용", body, sensitive: true)) }
            let result = try await confirmation.run(title: kind == "call" ? "전화 발신" : "문자 작성", spoken: spoken,
                sharesPrivateData: false, details: details) { [self] in
                try current(); guard available() else { return Self.foregroundFailure }
                guard canPerform(kind) else { return Self.unsupportedFailure }
                let confirmedAt = now()
                let request = ConfirmedCommunication(id: UUID(), kind: kind, contact: contact, body: body, confirmedAt: confirmedAt)
                // Recheck the exact name, number and type shown by the UI. A
                // changed contact requires a fresh request, never silent substitution.
                if contact.identifier != MainCommunicationTools.directNumberIdentifier {
                    let valid = try await revalidate(contact); try current()
                    guard valid else { return Self.changedFailure }
                }
                guard available() else { return Self.foregroundFailure }
                guard canPerform(kind), request.isFresh(at: now()) else { return .init("cancelled", "확인 후 상태가 바뀌거나 시간이 지나 실행하지 않았어요.") }
                pending = request
                return .init("requested", kind == "call" ? "확인한 번호로 전화 앱을 열 준비가 됐어요. 아직 발신을 요청하지 않았어요." : "확인한 내용으로 문자 작성 화면을 열 준비가 됐어요. 아직 전송하지 않았어요.")
            }
            try current(); return result
        } catch is CancellationError { if epoch == ticket { pending = nil }; throw CancellationError() }
        catch { try current(); return .init("failed", "연락처나 권한을 다시 확인하지 못해 실행하지 않았어요.") }
    }
    private static var foregroundFailure: DeviceActionResult { .init("foreground_required", "휴대폰의 AI 대화 화면에서 대상과 내용을 확인해 주세요. 아직 실행하지 않았어요.") }
    private static var unsupportedFailure: DeviceActionResult { .init("unavailable", "이 기기에서 전화·문자 작성 화면을 열 수 없어요.") }
    private static var changedFailure: DeviceActionResult { .init("contact_changed", "연락처가 바뀌었거나 접근할 수 없어 실행하지 않았어요. 대상을 다시 말씀해 주세요.") }
}
