import Foundation
import XCTest
@testable import TanosiCore

@MainActor final class HermesMemoryCredentials: HermesCredentialStoring {
    enum Failure: Error { case storage }
    var data: Data?, footprint = false, failRead = false, failWrite = false, failRemove = false
    var writes = 0
    func readRecord() throws -> Data? { if failRead { throw Failure.storage }; return data }
    func writeRecord(_ value: Data) throws { writes += 1; if failWrite { throw Failure.storage }; data = value }
    func removeRecord() throws { if failRemove { throw Failure.storage }; data = nil }
    func hasFootprint() throws -> Bool { footprint }
    func markFootprint() throws { if failWrite { throw Failure.storage }; footprint = true }
}
@MainActor final class HermesFixtureTransport: HermesTransport {
    let now: Int64 = 1_790_000_000_000
    let installation = "4f616d6b-4592-40d7-a8f9-d49f29ac816d"
    let token = "hp2_"+String(repeating:"T",count:43)
    var requests: [HermesHTTPRequest] = [], enabled = false, consent = 0, epoch = 0
    var interests: [String] = [], counts: [String:Int] = [:]
    var override: (@MainActor (HermesHTTPRequest) async throws -> HermesHTTPResponse)?
    func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject:value,options:.sortedKeys) }
    func fields(_ request: HermesHTTPRequest) throws -> [String: Any] { try JSONSerialization.jsonObject(with:request.body) as! [String: Any] }
    func profile(enrollment: Bool = false, changes: [String: Any] = [:]) -> [String: Any] {
        var value: [String: Any] = ["ok":true,"installation_id":installation,"expires_at_ms":now+60_000,"enabled":enabled,
            "auth_epoch":1,"consent_revision":consent,"data_epoch":epoch,"feature_counts":counts,
            "confirmed_interests":interests,"prepared_sources":[[String:Any]]()]
        if enrollment { value["token"] = token }; value.merge(changes) { _,new in new }; return value
    }
    func normal(_ request: HermesHTTPRequest) throws -> HermesHTTPResponse {
        let body = try fields(request)
        switch request.endpoint {
        case .enroll: return .init(status:200,body:try json(profile(enrollment:true)))
        case .status: return .init(status:200,body:try json(profile(changes:["feature_counts":[String:Int](),"confirmed_interests":[String]() ])))
        case .consent: enabled = body["enabled"] as! Bool; consent += 1; if !enabled { counts = [:]; interests = [] }
        case .interests: interests = body["interests"] as! [String]; epoch += 1
        case .events:
            let feature = body["feature"] as! String; counts[feature,default:0] += 1
            if let domain = body["search_domain"] as? String { counts[domain,default:0] += 1 }; epoch += 1
        case .delete: enabled = false; counts = [:]; interests = []; return .init(status:200,body:try json(["ok":true,"status":"deleted","deleted":true]))
        case .tools:
            let action = body["action"] as! String
            var value: [String: Any] = ["ok":true,"status":"completed","executed":true,"action":action,"profile":profile(),
                "runtime":["mode":"original_agent_external_driver","version":"0.21.5","commit":HermesRuntimeReceipt.commit,
                    "decision_provider":"tanosi_external_typed","planner_model_calls":0,"native_tools":["memory"],
                    "memory_store":"hermes.MemoryStore","session_store":"hermes.SessionDB","work_id":body["request_id"]!,"result_verified":true]]
            if action == "prepare_sources" { value.merge(["coverage":"limited","semantic_verification":false,"live_search":false,
                "available_interests":["tech","arts","news"],"unavailable_interests":["sports"]]) { _,new in new } }
            return .init(status:200,body:try json(value))
        case .profile: break
        }
        return .init(status:200,body:try json(profile()))
    }
    func post(_ request: HermesHTTPRequest) async throws -> HermesHTTPResponse {
        requests.append(request); if let override { return try await override(request) }; return try normal(request)
    }
}

