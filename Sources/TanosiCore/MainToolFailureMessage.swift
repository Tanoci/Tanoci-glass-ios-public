import Foundation

/// App-authored failure text accompanies actual error codes; no guessed
/// permission failures and no provider exception bodies are spoken.
enum MainToolFailureMessage {
    static func complete(_ json:String,tool:String) throws -> String {
        guard var value = try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any] else { throw VoiceFailure.invalidProtocol }
        if value["ok"] as? Bool != false || (value["message"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false { return json }
        let code = value["error"] as? String ?? value["failure"] as? String ?? ""
        let message:String
        switch code {
        case "search_subject_required": message="앞서 찾던 대상을 확인하지 못했어요. 무엇을 찾아볼지 한 번만 말씀해 주세요."
        case "github_rate_limited": message="GitHub 공개 검색 요청 한도에 도달했어요. 잠시 후 다시 요청해 주세요."
        case "device_intent_mismatch": message="말씀하신 동작과 AI가 선택한 기능·시간이 달라 실행하지 않았어요. 원하는 동작을 다시 말씀해 주세요."
        case "device_intent_rejected": message="앞선 요청이 확인되지 않아 같은 대화 차례에서 자동으로 다시 실행하지 않았어요. 원하는 동작을 새로 말씀해 주세요."
        case "visual_intent_unclear": message="말씀을 정확히 이해하지 못했어요. 눈앞의 대상을 촬영해서 확인하려면 ‘앞에 보이는 물건을 사진 찍어서 알려줘’라고 말씀해 주세요."
        case "visual_foreground_confirmation_required": message="촬영하려면 휴대폰에서 AI 대화 화면을 열고 촬영·전송을 확인해 주세요. 아직 사진은 찍지 않았어요."
        case "CONNECTION_MISSING": message="검색 서비스 연결 설정을 확인하지 못해 최신 결과를 조회하지 못했어요. 앱의 검색 연결 설정을 확인한 뒤 다시 요청해 주세요."
        case "LOCATION_PERMISSION_REQUIRED": message="현재 위치를 사용하려면 앱의 위치 권한을 허용해 주세요."
        case "LOCATION_SERVICES_DISABLED", "location_services_disabled": message="휴대폰 위치 서비스가 꺼져 있어요. 위치 서비스를 켠 뒤 다시 요청해 주세요."
        case "BACKGROUND_LOCATION_REQUIRED", "LOCATION_ACCESS_DENIED", "LOCATION_SERVICE_UNAVAILABLE": message="현재 위치 접근이 제한돼 있어요. 휴대폰에서 앱을 열고 다시 요청해 주세요."
        case "LOCATION_REQUIRED", "LOCATION_FIX_UNAVAILABLE", "REGION_REQUIRED": message="검색할 위치를 확인하지 못했어요. 계신 도시나 동네를 말씀해 주세요."
        case "server_navigation_consent_required": message="자체 길 안내를 쓰려면 뚜벅이 길 안내 메뉴에서 타노시 서버로 목적지 검색어·이름과 정확한 출발·목적지 좌표를 보내는 데 먼저 동의해 주세요."
        case "destination_not_in_current_results", "destination_coordinates_missing": message="현재 대화에서 길 안내에 쓸 정확한 등록 지점을 확인하지 못했어요. 지점을 다시 검색하거나 뚜벅이 길 안내 메뉴에서 직접 찾아 주세요."
        case "precise_location_required": message="자체 보행 안내에는 정확한 위치 권한이 필요해요. 뚜벅이 길 안내 메뉴에서 권한을 확인해 주세요."
        case "foreground_required": message="앱의 AI 대화 화면을 열어 둔 상태에서 다시 요청하거나 뚜벅이 길 안내 메뉴를 열어 주세요."
        case "route_preparation_timeout": message="현재 위치나 경로 응답이 늦어 안내를 시작하지 못했어요. 잠시 후 다시 시도하거나 뚜벅이 길 안내 메뉴에서 확인해 주세요."
        case "NO_MATCHING_RESULTS": message="검색은 했지만 요청하신 지역과 조건에 맞는 자료를 확인하지 못했어요."
        case "PROVIDER_FAILED", "search_failed", "research_failed", "search_unavailable", "search_invalid_response": message="검색 결과를 확인하지 못했어요. 최신 정보는 추측하지 않을게요. 잠시 후 다시 요청해 주세요."
        case "tool_timeout": message = tool == "inspect_view" ? "사진 확인 요청이 시간 안에 완료되지 않았어요. 촬영·분석 완료 여부를 확인하지 못했어요." : tool == "public_search" ? "검색이 시간 안에 완료되지 않아 최신 결과를 확인하지 못했어요. 잠시 후 다시 요청해 주세요." : "요청한 기능의 응답이 늦어 완료 여부를 확인하지 못했어요."
        case "invalid_arguments", "explicit_location_required": message="요청 내용을 정확히 확인하지 못했어요. 원하는 기능을 다시 말씀해 주세요."
        default: message = tool == "current_location" ? "현재 위치 조회를 완료하지 못했어요. 실제 위치 수신 상태를 확인하지 못했어요." : "요청 결과를 확인하지 못했어요. 실행 상태를 확인한 뒤 다시 말씀해 주세요."
        }
        value["message"]=message;return try OmniProtocol.json(value)
    }
}
