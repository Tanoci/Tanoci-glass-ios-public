import Foundation

/// Explicit, source-bound provider assertions. No extraction from prose and no truth claim.
public enum MainSearchClaimEvidence {
    private static let aggregates:Set<String>=["kakao_and_perplexity","multiple_public_sources","app_native_and_corpus","app_and_github","kakao_and_native"]
    private struct Claim {
        let id:String,providerID:String?,provider:String?,url:String,entity:String?,property:String?,type:String,value:Any
        let unit:String?,market:String?,asOf:String?
        var observations:[String]
        var json:[String:Any] {
            var r:[String:Any]=["claim_id":id,"provider":provider as Any? ?? NSNull(),"source_url":url,"entity":entity as Any? ?? NSNull(),"property":property as Any? ?? NSNull(),"value_type":type,"value":value,"unit":unit as Any? ?? NSNull(),"market":market as Any? ?? NSNull(),"as_of":asOf as Any? ?? NSNull(),"observation_ids":observations,"truth_verification":false]
            if let providerID {r["provider_claim_id"]=providerID};return r
        }
    }
    public static func attach(_ original:[String:Any],inputs:[[String:Any]]=[])->[String:Any] {
        var result=original
        let sources=MainSearchEvidence.sources(result),urls=Set(sources.map(\.url))
        let candidates=Array(inputs.prefix(8)).filter {SearchJSON.boolean($0["ok"])==true && SearchJSON.boolean($0["evidence_omitted"]) != true && SearchJSON.boolean($0["source_metadata_only"]) != true}+[result]
        var claims:[Claim]=[],indices:[String:Int]=[:],rejected=0
        for input in candidates {
            guard let rows=input["structured_claims"] as? [Any] else{continue}
            let inputSources=MainSearchEvidence.sources(input),allowed=Set(inputSources.map(\.url)).intersection(urls)
            for row in rows.prefix(64) {
                guard let row=row as? [String:Any],let claim=parse(row,provider:MainSearchObservation.provider(input["provider"]),allowed:allowed,sources:inputSources) else{rejected+=1;continue}
                if let i=indices[claim.id] {claims[i].observations=Array(MainSearchGoalPlan.unique(claims[i].observations+claim.observations).prefix(12))}
                else if claims.count<24 {indices[claim.id]=claims.count;claims.append(claim)}else{rejected+=1}
            }
            rejected+=max(0,rows.count-64)
        }
        if SearchJSON.boolean(result["evidence_omitted"])==true || SearchJSON.boolean(result["source_metadata_only"])==true {claims=[]}
        let allObserved=candidates.flatMap {MainSearchEvidence.sources($0)}.filter {urls.contains($0.url)}
        var emitted=Set<String>()
        let enriched=sources.map {source->[String:Any] in
            let observations=MainSearchObservation.merge(source.observations+allObserved.filter {$0.url==source.url}.flatMap(\.observations))
            let retained=Array(observations.prefix(12));emitted.formUnion(retained.map(\.id))
            var json=source.json
            json["observations"]=retained.map {observation->[String:Any] in
                var row=observation.json
                row["claim_ids"]=claims.filter {$0.url==source.url && $0.observations.contains(observation.id)}.map(\.id)
                return row
            }
            let omitted=MainSearchObservation.saturating(source.omittedObservationCount,max(0,observations.count-12))
            if omitted>0 {json["omitted_observation_count"]=omitted};return json
        }
        claims=claims.map {claim in var copy=claim;copy.observations=claim.observations.filter {emitted.contains($0)};return copy}.filter {!$0.observations.isEmpty}
        result["sources"]=enriched;result["source_count"]=enriched.count
        result["structured_claims"]=claims.map(\.json);result["claim_comparison_hints"]=compare(claims)
        result["claim_evidence_scope"]="Explicit unverified provider assertions; source count and agreement do not verify truth."
        result["semantic_verification"]=false
        if rejected>0 {result["omitted_or_rejected_claim_count"]=rejected}
        return result
    }
    private static func parse(_ row:[String:Any],provider inputProvider:String?,allowed:Set<String>,sources:[MainSearchSource])->Claim? {
        guard let url=(row["source_url"] as? String).flatMap(PublicSearchText.publicURL),allowed.contains(url),let type=row["value_type"] as? String else{return nil}
        let provider=inputProvider.flatMap {aggregates.contains($0) ? nil : $0} ?? MainSearchObservation.provider(row["provider"])
        let value:Any
        switch type {
        case "number":guard let v=number(row["value"]) else{return nil};value=v
        case "string":guard let v=field(row["value"],limit:240) else{return nil};value=v
        case "boolean":guard let v=SearchJSON.boolean(row["value"]) else{return nil};value=v
        default:return nil
        }
        let entity=field(row["entity"],limit:100),property=field(row["property"],limit:80),unit=field(row["unit"],limit:40),market=field(row["market"],limit:80),asOf=MainSearchObservation.factDate(row["as_of"])
        let identity:[Any]=[provider as Any? ?? NSNull(),url,entity as Any? ?? NSNull(),property as Any? ?? NSNull(),type,value,unit as Any? ?? NSNull(),market as Any? ?? NSNull(),asOf as Any? ?? NSNull()]
        guard let data=try? JSONSerialization.data(withJSONObject:identity,options:.withoutEscapingSlashes) else{return nil}
        let id="claim-"+PublicSourceIdentifier.web(String(decoding:data,as:UTF8.self)).dropFirst(4)
        let eligible=MainSearchGoalPlan.unique(sources.filter {$0.url==url}.flatMap(\.observations).filter {$0.provider==provider && ($0.asOf==nil || timeKey($0.asOf)==timeKey(asOf))}.map(\.id))
        let ids:[String]
        if let supplied=row["observation_ids"] as? [Any] {ids=MainSearchGoalPlan.unique(supplied.prefix(12).compactMap {$0 as? String}.filter {eligible.contains($0)})}
        else if row["observation_ids"] != nil {return nil}
        else {ids=eligible}
        guard !ids.isEmpty else{return nil}
        let providerID=(row["provider_claim_id"] as? String).flatMap {SearchPattern.full($0,#"[A-Za-z0-9_.:-]{1,80}"#) ? $0 : nil}
        return .init(id:id,providerID:providerID,provider:provider,url:url,entity:entity,property:property,type:type,value:value,unit:unit,market:market,asOf:asOf,observations:ids)
    }
    private static func field(_ raw:Any?,limit:Int)->String? {guard let value=raw as? String,value.utf16.count<=limit else{return nil};let clean=PublicSearchText.clean(value,limit:limit);return clean.isEmpty ? nil : clean}
    /// Preserve up to64 decimal digits without a binary Double conversion. The
    /// wire value is a canonical decimal string with value_type=number.
    static func number(_ raw:Any?)->String? {
        guard SearchJSON.boolean(raw)==nil else{return nil}
        let text:String
        if let value=raw as? String {text=value}else if let value=raw as? NSNumber {text=value.stringValue}else{return nil}
        guard text.count<=64,SearchPattern.full(text,#"-?\d+(?:\.\d+)?(?:[eE][+-]?\d{1,3})?"#) else{return nil}
        let pieces=text.lowercased().split(separator:"e",omittingEmptySubsequences:false),exponent=pieces.count==2 ? Int(pieces[1])! : 0
        let negative=pieces[0].hasPrefix("-"),mantissa=negative ? String(pieces[0].dropFirst()) : String(pieces[0]),parts=mantissa.split(separator:".",omittingEmptySubsequences:false)
        var coefficient=parts.joined();while coefficient.count>1 && coefficient.first=="0" {coefficient.removeFirst()}
        let scale=(parts.count==2 ? parts[1].count : 0)-exponent
        guard coefficient.count<=64,abs(scale)<=64 else{return nil}
        if coefficient.allSatisfy({$0=="0"}) {return "0"}
        var power = -scale
        while coefficient.last=="0" {coefficient.removeLast();power+=1}
        guard abs(power)<=64 else{return nil}
        let sign=negative ? "-" : "",scientific=sign+coefficient+(power==0 ? "" : "e\(power)")
        if scientific.count<=64 {return scientific}
        let plain:String
        if power>=0 {plain=coefficient+String(repeating:"0",count:power)}
        else {
            let point=coefficient.count+power
            if point>0 {let index=coefficient.index(coefficient.startIndex,offsetBy:point);plain=String(coefficient[..<index])+"."+String(coefficient[index...])}
            else {plain="0."+String(repeating:"0",count: -point)+coefficient}
        }
        return sign.count+plain.count<=64 ? sign+plain : nil
    }
    private static func timeKey(_ raw:String?)->String? {
        guard let raw else{return nil}
        if SearchPattern.full(raw,#"\d{4}-\d{2}-\d{2}"#) {return "date:"+raw}
        // Normalize the whole second and preserve nanoseconds as text. Date's
        // floating-point representation must not collapse distinct observations.
        let pattern=#"\.\d{1,9}(?=[Zz]|[+-]\d{2}:\d{2}$)"#
        let fraction=SearchPattern.matches(raw,pattern).first.map {String($0.dropFirst())} ?? ""
        let whole=SearchPattern.replace(raw,pattern,""),formatter=ISO8601DateFormatter()
        guard let date=formatter.date(from:whole) else{return nil}
        return "instant:"+formatter.string(from:date)+":"+fraction+String(repeating:"0",count:9-fraction.count)
    }
    private static func compare(_ claims:[Claim])->[[String:Any]] {
        var hints:[[String:Any]]=[]
        for i in claims.indices {for j in claims.indices where j>i {
            if hints.count==24 {return hints}
            let a=claims[i],b=claims[j]
            guard a.entity != nil,a.property != nil,a.entity==b.entity,a.property==b.property else{continue}
            let status:String
            if a.unit==nil || b.unit==nil || a.market==nil || b.market==nil || a.asOf==nil || b.asOf==nil || a.unit != b.unit || a.market != b.market || a.type != b.type || timeKey(a.asOf)?.split(separator:":").first != timeKey(b.asOf)?.split(separator:":").first {status="not_comparable"}
            else if timeKey(a.asOf) != timeKey(b.asOf) {status="different_as_of"}
            else {let equal=a.type=="boolean" ? SearchJSON.boolean(a.value)==SearchJSON.boolean(b.value) : a.value as? String==b.value as? String;status=equal ? "same_scope_value_match_hint" : "value_mismatch_hint"}
            hints.append(["claim_ids":[a.id,b.id],"status":status,"truth_verification":false,"independent_corroboration":false])
        }}
        return hints
    }
}
