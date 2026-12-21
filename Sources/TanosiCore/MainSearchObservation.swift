import Foundation

/// Provenance is an observation of a provider response, never verification of its claims.
public struct MainSearchObservation:Equatable,Sendable {
    public let id:String,provider:String?,publishedAt:String?,retrievedAtMS:Int64?,asOf:String?
    public var json:[String:Any] {
        ["observation_id":id,"provider":provider as Any? ?? NSNull(),"published_at":publishedAt as Any? ?? NSNull(),
         "retrieved_at_ms":retrievedAtMS as Any? ?? NSNull(),"as_of":asOf as Any? ?? NSNull(),"claim_ids":[String](),"truth_verification":false]
    }
    static func provider(_ raw:Any?)->String? {guard let value=raw as? String,SearchPattern.full(value,#"[A-Za-z0-9_-]{1,80}"#) else{return nil};return value}
    static func factDate(_ raw:Any?)->String? {
        guard let value=raw as? String,value.utf16.count<=40 else{return nil}
        if SearchPattern.full(value,#"\d{4}-\d{2}-\d{2}"#),MainNewsDigestPolicy.publicationDay(value)==value {return value}
        guard SearchPattern.full(value,#"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})"#),MainNewsDigestPolicy.publicationDay(String(value.prefix(10)))==String(value.prefix(10)) else{return nil}
        return SearchJSON.instant(value)
    }
    static func make(url:String,provider:String?,publishedAt:String?,retrievedAtMS:Int64?,asOf:String?)->Self {
        let identity:[Any]=[url,provider as Any? ?? NSNull(),publishedAt as Any? ?? NSNull(),retrievedAtMS as Any? ?? NSNull(),asOf as Any? ?? NSNull()]
        let data=try! JSONSerialization.data(withJSONObject:identity,options:.withoutEscapingSlashes)
        let id="obs-"+PublicSourceIdentifier.web(String(decoding:data,as:UTF8.self)).dropFirst(4)
        return .init(id:id,provider:provider,publishedAt:publishedAt,retrievedAtMS:retrievedAtMS,asOf:asOf)
    }
    static func collect(url:String,item:[String:Any],defaultProvider:String?)->(items:[Self],omitted:Int) {
        let fallback=provider(item["provider"]) ?? provider(defaultProvider)
        let supplied=item["observations"] as? [Any]
        let rows=supplied ?? [item]
        let parsed=rows.prefix(40).compactMap {row->Self? in
            guard let row=row as? [String:Any] else{return nil}
            return make(url:url,provider:provider(row["provider"]) ?? fallback,publishedAt:factDate(row["published_at"]),
                        retrievedAtMS:SearchJSON.integer(row["retrieved_at_ms"]).flatMap {$0>0 ? $0 : nil},asOf:factDate(row["as_of"]))
        }
        let unique=merge(parsed),old=Int(clamping:max(0,SearchJSON.integer(item["omitted_observation_count"]) ?? 0))
        return(Array(unique.prefix(12)),saturating(old,max(0,rows.count-40)+max(0,unique.count-12)))
    }
    static func merge(_ values:[Self])->[Self] {var seen=Set<String>();return values.filter {seen.insert($0.id).inserted}}
    static func saturating(_ a:Int,_ b:Int)->Int {let value=a.addingReportingOverflow(b);return value.overflow ? Int.max : value.partialValue}
}
