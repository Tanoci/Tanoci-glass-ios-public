import Foundation

public struct MainLocationState: Equatable, Sendable {
    public enum Permission: String, Sendable { case notGranted = "not_granted", approximate, precise, unknown }
    public let permission: Permission
    public let servicesEnabled: Bool?
    public let foreground: Bool
    public let backgroundGranted: Bool
    public let sessionReady: Bool
    public let canRequestPermission: Bool
    public init(permission: Permission, servicesEnabled: Bool?, foreground: Bool,
                backgroundGranted: Bool, sessionReady: Bool, canRequestPermission: Bool) {
        self.permission = permission; self.servicesEnabled = servicesEnabled; self.foreground = foreground
        self.backgroundGranted = backgroundGranted; self.sessionReady = sessionReady; self.canRequestPermission = canRequestPermission
    }
    public var accessIssue: String? {
        if servicesEnabled == false { return "services_disabled" }
        if permission == .unknown { return "permission_unknown" }
        if permission == .notGranted { return "permission_missing" }
        if !foreground && !backgroundGranted && !sessionReady { return "background_access_required" }
        return nil
    }
    public func json() throws -> String {
        let guidance: String
        switch accessIssue {
        case "permission_missing":
            guidance = canRequestPermission ? "위치 권한이 없습니다. 사용자가 원하면 앱의 길 안내 화면에서 위치 권한을 요청하세요." : "위치 권한이 없습니다. iPhone 설정에서 타노시 위치 접근을 확인해 주세요. 이 도구는 권한 창을 열지 않습니다."
        case "services_disabled": guidance = "iPhone 위치 서비스가 꺼져 있습니다. 먼저 위치 서비스를 확인하세요. 이 상태만으로 앱 권한을 거절했다고 단정하거나 권한을 다시 요청하지 마세요."
        case "permission_unknown": guidance = "현재 앱의 위치 권한 상태를 확인하지 못했습니다. 권한이 없다고 단정하지 말고 iPhone 설정에서 확인해 주세요."
        case "background_access_required": guidance = "앱 사용 중 위치 권한은 있지만 현재 배경에서 새 위치를 조회할 수 있는지 확인되지 않았습니다. 앱을 열어 다시 시도하세요. 일반 대화는 계속 가능합니다."
        default:
            guidance = permission == .approximate ? "대략적 위치 권한은 이미 있습니다. 정밀 길 안내에는 정확한 위치가 필요합니다. 실제 위치 취득 성공 여부는 아직 확인하지 않았습니다." : "정확한 위치 권한이 이미 허용됐습니다. 다시 권한을 요구하지 마세요. 좌표 취득과 경로 준비 성공 여부는 별도 결과로 확인하세요."
        }
        return try OmniProtocol.json(["ok": true, "permission": permission.rawValue,
            "permission_request_needed": permission == .unknown ? NSNull() : (permission == .notGranted) as Any, "permission_prompt_available": canRequestPermission,
            "precise_permission_granted": permission == .unknown ? NSNull() : (permission == .precise) as Any,
            "location_services": servicesEnabled.map { $0 ? "enabled" : "disabled" } ?? "unknown",
            "background_permission_granted": backgroundGranted, "location_session_ready": sessionReady,
            "app_foreground": foreground, "effective_access": NSNull(), "access_issue": accessIssue.map { $0 as Any } ?? NSNull(),
            "coordinate_fix": "not_checked", "guidance": guidance])
    }
}
