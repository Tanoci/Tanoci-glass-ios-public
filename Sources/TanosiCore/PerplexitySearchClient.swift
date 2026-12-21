import Foundation

/// One atomic consent snapshot fences OFF/ON, including a repeated ON choice.
public final class PerplexitySearchConsent: @unchecked Sendable {
    public enum Choice:Int,Sendable {case undecided=0,allowed=1,denied=2}
    public struct Snapshot:Equatable,Sendable {public let choice:Choice;public let epoch:UUID;public var allowed:Bool {choice == .allowed}}
    private let lock=NSLock();private var choice:Choice;private var epoch=UUID()
    public init(choice:Choice = .undecided) {self.choice=choice}
    public func snapshot()->Snapshot {lock.lock();defer{lock.unlock()};return .init(choice:choice,epoch:epoch)}
    public func choose(_ choice:Choice) {lock.lock();defer{lock.unlock()};self.choice=choice;epoch=UUID()}
}
public struct PerplexityHTTPRequest:Sendable,CustomStringConvertible,CustomDebugStringConvertible {
    public enum Endpoint:Sendable {case access,search}
    public let endpoint:Endpoint,body:Data,bearer:String?
    public static var baseURL:URL {ServiceContract.kakaoURL.deletingLastPathComponent().appendingPathComponent("perplexity")}
    public var url:URL {endpoint == .access ? Self.baseURL.appendingPathComponent("access") : Self.baseURL}
    public var maximumResponseBytes:Int {262_144}
    public init(endpoint:Endpoint,body:Data,bearer:String? = nil) throws {
        guard body.count<=8192 else{throw PublicSearchFailure.invalidResponse}
        if endpoint == .access {guard body==Data("{}".utf8),bearer==nil else{throw PublicSearchFailure.invalidResponse}}
        else {
            guard let bearer,PerplexitySearchClient.validToken(bearer),let r=try? JSONSerialization.jsonObject(with:body) as? [String:Any],Set(r.keys).isSubset(of:["query","source_domains","search_profile","target_date"]) else{throw PublicSearchFailure.invalidResponse}
            let queries=(r["query"] as? String).map {[$0]} ?? r["query"] as? [String] ?? []
            guard (1...3).contains(queries.count),queries.allSatisfy({PerplexityQueryPolicy.publicQuery($0) != nil && MainSearchGoalPlan.plan($0) != nil}) else{throw PublicSearchFailure.invalidQuery}
            if let value=r["source_domains"] {guard let domains=value as? [String],(1...5).contains(domains.count),domains.allSatisfy(PerplexityQueryPolicy.publicDomain) else{throw PublicSearchFailure.invalidResponse}}
            if let value=r["search_profile"] {guard let profile=value as? String,["standard","news_digest"].contains(profile) else{throw PublicSearchFailure.invalidResponse}}
            if let value=r["target_date"] {guard let date=value as? String,MainNewsDigestPolicy.publicationDay(date)==date else{throw PublicSearchFailure.invalidResponse}}
        }
        self.endpoint=endpoint;self.body=body;self.bearer=bearer
    }
    public var description:String {"PerplexityHTTPRequest(endpoint=\(endpoint), credential=[redacted], body=[withheld])"}
    public var debugDescription:String {description}
}
public struct PerplexityHTTPResponse:Sendable,CustomStringConvertible,CustomDebugStringConvertible {
    public let status:Int,body:Data
    public init(status:Int,body:Data = Data()){self.status=status;self.body=body}
    public var description:String {"PerplexityHTTPResponse(status=\(status), body=[withheld])"}
    public var debugDescription:String {description}
}
public protocol PerplexitySearchTransport:Sendable {
    /// Must cancel physical IO and bound redirects, streaming bytes and time.
    func post(_ request:PerplexityHTTPRequest) async throws -> PerplexityHTTPResponse
}

/// Short-lived broker lease only. A sent paid search is never automatically retried.
public actor PerplexitySearchClient {
    public enum Stage:String,Sendable {case access,search,validation,consent
        var code:Int {switch self {case .access:1;case .search:2;case .validation:3;case .consent:4}}
    }
    public struct Lease:Sendable {public let token:String;public let expiresAtMS:Int64}
    private struct StoredLease {let id=UUID();let consentEpoch:UUID;let value:Lease}
    private struct Waiter {let id:UUID;let continuation:CheckedContinuation<Void,Error>}
    private let consent:PerplexitySearchConsent,transport:any PerplexitySearchTransport,now:@Sendable()->Int64
    private var lease:StoredLease?,generation=UUID(),busy=false,waiters:[Waiter]=[]
    public init(consent:PerplexitySearchConsent,transport:any PerplexitySearchTransport,now:@escaping @Sendable()->Int64={Int64(Date().timeIntervalSince1970*1000)}) {
        self.consent=consent;self.transport=transport;self.now=now
    }
    public func clear(){generation=UUID();lease=nil}
    nonisolated public static func validToken(_ text:String)->Bool {SearchPattern.full(text,#"ps-[A-Za-z0-9_-]{24,128}"#)}
    nonisolated public static func parseLease(_ data:Data,nowMS:Int64) throws -> Lease {
        guard nowMS>=0,nowMS<=Int64.max-300_000,data.count<=262_144,let r=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let token=r["token"] as? String,validToken(token),let expires=SearchJSON.integer(r["expires_at_ms"]),expires>nowMS+15_000,expires<=nowMS+300_000 else{throw PublicSearchFailure.invalidResponse}
        return .init(token:token,expiresAtMS:expires)
    }
    private func current(_ snapshot:PerplexitySearchConsent.Snapshot,_ gen:UUID)->Bool {snapshot.allowed && consent.snapshot()==snapshot && gen==generation}
    public func search(_ query:String,sourceDomains:[String]=[],profileOverride:String?=nil,expandQueries:Bool=true,admission:PerplexitySearchConsent.Snapshot?=nil) async throws -> String {
        try Task.checkCancellation()
        guard let q=PerplexityQueryPolicy.publicQuery(query) else{return Self.failure("perplexity_public_query_required",executed:false,stage:.validation)}
        // The caller's original admission crosses actor hops unchanged. A later
        // OFF/ON cannot substitute a newer grant for an already queued question.
        let snapshot=admission ?? consent.snapshot(),gen=generation
        guard current(snapshot,gen) else{return Self.failure("perplexity_consent_required",executed:false,stage:.consent)}
        guard !PerplexityQueryPolicy.unscopedNearby(q) else{return Self.failure("public_region_required",executed:false,stage:.validation)}
        guard profileOverride==nil || ["standard","news_digest"].contains(profileOverride!) else{return Self.failure("perplexity_invalid_profile",executed:false,stage:.validation)}
        let clock=now();guard clock>=0,clock<=Int64.max-300_000 else{return Self.failure("perplexity_unavailable",executed:false,stage:.validation)}
        let date=Date(timeIntervalSince1970:Double(clock)/1000)
        guard MainNewsDigestPolicy.plan(q,now:date)?.invalidExplicitDate != true else{return Self.failure("public_date_required",executed:false,stage:.validation)}
        guard let plan=MainSearchGoalPlan.plan(q,now:date) else{return Self.failure("perplexity_public_query_required",executed:false,stage:.validation)}
        let queries=Array(MainSearchGoalPlan.unique((expandQueries ? plan.publicQueries : [q]).map {PerplexityQueryPolicy.marketLookupQuery($0,now:date)}).prefix(3))
        guard queries.allSatisfy({PerplexityQueryPolicy.publicQuery($0) != nil}) else{return Self.failure("perplexity_public_query_required",executed:false,stage:.validation)}
        let profile=profileOverride ?? (plan.profile=="fast" ? nil : plan.profile)
        var stage=Stage.access,status:Int?,sent=false,receipt:[String:Any]?
        do {
            try await acquire();do {
                defer {release()}
                guard current(snapshot,gen) else{return Self.failure("perplexity_consent_required",executed:false,stage:.consent)}
                let leaseNow=now();guard leaseNow>=0,leaseNow<=Int64.max-300_000 else{throw PublicSearchFailure.invalidResponse}
                if lease?.consentEpoch != snapshot.epoch || (lease?.value.expiresAtMS ?? 0)<=leaseNow+15_000 {
                    lease=nil
                    let response=try await transport.post(.init(endpoint:.access,body:Data("{}".utf8)));try Task.checkCancellation()
                    status=Self.httpStatus(response.status)
                    guard current(snapshot,gen) else{return Self.failure("perplexity_consent_required",executed:false,stage:.consent,status:status)}
                    guard (200...299).contains(response.status) else{return Self.failure(Self.statusCode(response.status),executed:false,stage:.access,status:status)}
                    stage = .validation
                    lease=StoredLease(consentEpoch:snapshot.epoch,value:try Self.parseLease(response.body,nowMS:now()))
                }
            }
            try Task.checkCancellation()
            guard current(snapshot,gen),let granted=lease else{return Self.failure("perplexity_consent_required",executed:false,stage:.consent,status:status)}
            stage = .validation
            var body:[String:Any]=["query":queries.count==1 ? queries[0] as Any : queries]
            if let profile {body["search_profile"]=profile};if let target=plan.dateScope {body["target_date"]=target}
            let domains=Array(MainSearchGoalPlan.unique(sourceDomains.filter(PerplexityQueryPolicy.publicDomain)).prefix(5));if !domains.isEmpty {body["source_domains"]=domains}
            let request=try PerplexityHTTPRequest(endpoint:.search,body:JSONSerialization.data(withJSONObject:body,options:.sortedKeys),bearer:granted.value.token)
            guard current(snapshot,gen) else{return Self.failure("perplexity_consent_required",executed:false,stage:.consent,status:status)}
            stage = .search;status=nil;sent=true
            let response=try await transport.post(request);try Task.checkCancellation();status=Self.httpStatus(response.status)
            let result=response.body.count<=request.maximumResponseBytes ? (try? JSONSerialization.jsonObject(with:response.body) as? [String:Any]) : nil
            receipt=result.flatMap {Self.trustedReceipt($0) ? $0 : nil}
            guard current(snapshot,gen) else {
                if lease?.id==granted.id {lease=nil}
                return receipt.map {Self.safeFailure($0,status:status,stage:.consent,code:"perplexity_consent_required")} ?? Self.failure("perplexity_consent_required",executed:nil,stage:.consent,status:status)
            }
            if [401,403].contains(response.status),lease?.id==granted.id {lease=nil}
            guard (200...299).contains(response.status) else {
                if let receipt,SearchJSON.boolean(receipt["ok"])==false {return Self.safeFailure(receipt,status:status,stage:.search,code:Self.statusCode(response.status))}
                return Self.failure(Self.statusCode(response.status),executed:nil,stage:.search,status:status)
            }
            stage = .validation
            guard let result,let receipt else{throw PublicSearchFailure.invalidResponse}
            guard SearchJSON.boolean(result["ok"])==true else{return Self.safeFailure(receipt,status:status,stage:stage,code:"perplexity_unavailable")}
            let raw=String(decoding:response.body,as:UTF8.self)
            var normalized=try MainSearchEvidence.normalize(raw,provider:result["provider"] as! String,now:date)
            normalized["search_count"]=Self.receiptCount(receipt);normalized["requested_search_profile"]=profile ?? "fast";normalized["requested_query_count"]=queries.count
            for key in ["attempted","upstream_response","retrieved"] {normalized[key]=SearchJSON.boolean(receipt[key]) as Any? ?? NSNull()}
            normalized["fact_verified"]=false
            guard SearchJSON.boolean(normalized["ok"])==true else{return Self.safeFailure(receipt,status:status,stage:.validation,code:"perplexity_unavailable")}
            return Self.encode(Self.metadata(normalized,stage:nil,status:status,providerStatus:Self.httpStatus(receipt["provider_http_status"])))
        } catch is CancellationError {throw CancellationError()}
        catch {
            try Task.checkCancellation()
            let code=current(snapshot,gen) ? "perplexity_unavailable" : "perplexity_consent_required"
            let failureStage=current(snapshot,gen) ? stage : .consent
            if sent,let receipt {return Self.safeFailure(receipt,status:status,stage:failureStage,code:code)}
            return Self.failure(code,executed:sent ? nil : false,stage:failureStage,status:status)
        }
    }
    private func acquire() async throws {
        try Task.checkCancellation();if !busy {busy=true;return}
        let id=UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {(c:CheckedContinuation<Void,Error>) in
                if Task.isCancelled {c.resume(throwing:CancellationError())} else{waiters.append(.init(id:id,continuation:c))}
            }
        } onCancel:{Task {await self.cancelWaiter(id)}}
        do{try Task.checkCancellation()}catch{release();throw error}
    }
    private func cancelWaiter(_ id:UUID){if let i=waiters.firstIndex(where:{$0.id==id}) {waiters.remove(at:i).continuation.resume(throwing:CancellationError())}}
    private func release(){if waiters.isEmpty {busy=false}else{waiters.removeFirst().continuation.resume()}}
    private static func receiptCount(_ r:[String:Any])->Int64? {SearchJSON.integer(r["search_call_count"]).flatMap {(0...1).contains($0) ? $0 : nil}}
    private static func trustedReceipt(_ r:[String:Any])->Bool {
        guard ["perplexity_fast","perplexity_web"].contains(r["provider"] as? String ?? ""),SearchJSON.boolean(r["ok"]) != nil,let executed=SearchJSON.boolean(r["search_executed"]),let count=receiptCount(r) else{return false}
        return count == (executed ? 1 : 0)
    }
    private static func httpStatus(_ raw:Any?)->Int? {SearchJSON.integer(raw).flatMap {(100...599).contains($0) ? Int($0) : nil}}
    private static func statusCode(_ status:Int)->String {switch status {case 401,403:"perplexity_authorization_required";case 429:"perplexity_rate_limit";case 503:"perplexity_unconfigured";default:"perplexity_unavailable"}}
    private static func safeFailure(_ receipt:[String:Any],status:Int?,stage:Stage,code:String)->String {
        var r:[String:Any]=["ok":false,"provider":receipt["provider"] as? String ?? "perplexity_fast","error":code,"search_executed":SearchJSON.boolean(receipt["search_executed"]) as Any? ?? NSNull(),"search_call_count":receiptCount(receipt) as Any? ?? NSNull(),"search_count":receiptCount(receipt) as Any? ?? NSNull(),"fact_verified":false,"sources":[]]
        for key in ["attempted","upstream_response","retrieved"] {r[key]=SearchJSON.boolean(receipt[key]) as Any? ?? NSNull()}
        return encode(metadata(r,stage:stage,status:status,providerStatus:httpStatus(receipt["provider_http_status"])))
    }
    public static func failure(_ code:String,executed:Bool?,stage:Stage = .search,status:Int?=nil)->String {
        let count=executed.map {$0 ? 1 : 0}
        return encode(metadata(["ok":false,"provider":"perplexity_fast","error":code,"search_executed":executed as Any? ?? NSNull(),"search_call_count":count as Any? ?? NSNull(),"search_count":count as Any? ?? NSNull(),"attempted":executed as Any? ?? NSNull(),"upstream_response":executed==false ? false : NSNull(),"retrieved":executed==false ? false : NSNull(),"fact_verified":false,"sources":[]],stage:stage,status:status,providerStatus:nil))
    }
    private static func metadata(_ original:[String:Any],stage:Stage?,status:Int?,providerStatus:Int?)->[String:Any] {
        var r=original;r["failure_stage"]=stage?.rawValue as Any? ?? NSNull();r["stage_code"]=stage?.code ?? 0;r["broker_http_status"]=status as Any? ?? NSNull();r["provider_http_status"]=providerStatus as Any? ?? NSNull()
        let codes=["perplexity_public_query_required":1,"perplexity_consent_required":2,"public_region_required":3,"perplexity_invalid_profile":4,"public_date_required":5,"perplexity_unconfigured":6,"perplexity_authorization_required":7,"perplexity_rate_limit":8,"perplexity_unavailable":9]
        r["diagnostic_code"]=SearchJSON.boolean(r["ok"])==true ? 0 : codes[r["error"] as? String ?? ""] ?? 10;return r
    }
    private static func encode(_ r:[String:Any])->String {SearchJSON.encode(r) ?? "{\"ok\":false,\"error\":\"perplexity_unavailable\"}"}
}
