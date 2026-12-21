import Foundation

/// Field coverage only; prices and publisher authority are not verified here.
public enum MainSearchPricingGoal {
    public static let model="API 요금의 모델 확인",input="API 입력 토큰 가격 확인",output="API 출력 토큰 가격 확인",currency="API 요금 통화 확인",unit="API 요금의 토큰 수·청구 단위 확인",time="API 요금 조회 시점·적용 날짜 확인",page="API 요금 원문 조회 필요"
    public static func contract(_ q:String)->MainSearchGoalPlan.Pricing? {MainSearchGoalPlan.pricingContract(q)}
    public static func isGap(_ value:String)->Bool {MainSearchGoalPlan.pricingGaps.contains(value)}
    private static let currencyPattern = #"[$₩¥€]|\b(?:USD|KRW|JPY|CNY|EUR)\b|달러|원|엔|위안|유로"#
    private static let rate = #"(?:(?:[$₩¥€]|USD|KRW|JPY|CNY|EUR)\s*[0-9]+(?:[.,][0-9]+)*|[0-9]+(?:[.,][0-9]+)*\s*(?:USD|KRW|JPY|CNY|EUR|달러|원|엔|위안|유로))"#
    private static let unitPattern = #"(?:100\s*만|1\s*,?\s*000\s*,?\s*000|1\s*M|million|백만)\s*(?:개?\s*)?(?:tokens?|토큰)|(?:tokens?|토큰).{0,20}(?:100\s*만|1\s*M|million|백만)|(?:per|당|/)\s*(?:[0-9]+(?:[.,][0-9]+)*\s*)?(?:tokens?|토큰)"#
    private struct Row {
        let model:String,text:String,header:String
        var table:Bool {SearchPattern.matches(text.components(separatedBy:"\n")[0],rate).count>=2 && SearchPattern.has(header,#"\binput\b|입력"#) && SearchPattern.has(header,#"\boutput\b|출력"#)}
        var input:Bool {SearchPattern.has(text,#"(?s)(?:\binput\b|입력)(?:(?!\boutput\b|출력|\n).){0,100}"#+rate) || table}
        var output:Bool {SearchPattern.has(text,#"(?s)(?:\boutput\b|출력)(?:(?!\binput\b|입력|\n).){0,100}"#+rate) || table}
        var currency:Bool {SearchPattern.has(text,currencyPattern) || SearchPattern.has(header,currencyPattern)}
        var unit:Bool {SearchPattern.has(text,unitPattern) || SearchPattern.has(header,unitPattern)}
    }
    private static func rows(_ evidence:String)->[Row] {
        let split=try! NSRegularExpression(pattern:#"(?m)(?=^\[(?:[0-9]+\]|원문 일부:))"#)
        let data=evidence as NSString,length=data.length
        let starts=Array(Set([0]+split.matches(in:evidence,range:NSRange(location:0,length:length)).map {$0.range.location})).sorted()
        let pattern=try! NSRegularExpression(pattern:MainSearchGoalPlan.pricingModelPattern,options:.caseInsensitive)
        var result:[Row]=[]
        for (i,start) in starts.enumerated() {
            let end=i+1<starts.count ? starts[i+1] : length,block=data.substring(with:NSRange(location:start,length:end-start)),ns=block as NSString
            let matches=pattern.matches(in:block,range:NSRange(location:0,length:ns.length))
            let header=String(ns.substring(to:matches.first?.range.location ?? 0).suffix(800))
            for (j,m) in matches.enumerated() {
                let stop=min(ns.length,m.range.location+1600,j+1<matches.count ? matches[j+1].range.location : ns.length)
                result.append(.init(model:ns.substring(with:m.range).lowercased().replacingOccurrences(of:" ",with:"-"),text:ns.substring(with:NSRange(location:m.range.location,length:stop-m.range.location)),header:header))
            }
        };return result
    }
    private static func selected(_ rows:[Row],models:[String],provider:String?)->[Row] {
        rows.filter {row in
            if !models.isEmpty {return models.contains(row.model)}
            switch provider {
            case "openai":return row.model.hasPrefix("gpt") || SearchPattern.full(row.model,"o[1-9].*")
            case "anthropic":return row.model.hasPrefix("claude")
            case "google":return row.model.hasPrefix("gemini")
            case "alibaba":return row.model.hasPrefix("qwen")
            default:return true
            }
        }
    }
    private static func score(_ rows:[Row])->Int {[rows.contains(where:{$0.input}),rows.contains(where:{$0.output}),rows.contains(where:{$0.currency}),rows.contains(where:{$0.unit})].filter {$0}.count}
    public static func missing(query:String,result:[String:Any])->[String] {
        guard let goal=contract(query) else{return []}
        let evidence=(result["evidence"] as? String ?? "").components(separatedBy:"[검색 메타데이터:")[0]
        let chosen=selected(rows(evidence),models:goal.models,provider:goal.provider)
        let names=MainSearchGoalPlan.unique(chosen.map(\.model)),groups=names.map {name in chosen.filter {$0.model==name}}
        let representative=groups.max {score($0)<score($1)} ?? []
        let targets=goal.models.isEmpty ? [representative] : goal.models.map {name in chosen.filter {$0.model==name}}
        var gaps:[String]=[]
        if targets.contains(where:{$0.isEmpty}) {gaps.append(model)}
        if targets.contains(where:{$0.allSatisfy {!$0.input}}) {gaps.append(input)}
        if targets.contains(where:{$0.allSatisfy {!$0.output}}) {gaps.append(output)}
        if targets.contains(where:{$0.allSatisfy {!$0.currency}}) {gaps.append(currency)}
        if targets.contains(where:{$0.allSatisfy {!$0.unit}}) {gaps.append(unit)}
        let observed=SearchJSON.boolean(result["search_executed"])==true && SearchJSON.boolean(result["cache_hit"]) != true
        let dated=SearchPattern.has(evidence,#"20[0-9]{2}[-./년]\s*[0-9]{1,2}"#)
        if goal.fresh && !observed || !goal.fresh && !dated {gaps.append(time)}
        if (SearchJSON.integer(result["page_read_count"]) ?? 0)==0 {gaps.append(page)}
        return MainSearchGoalPlan.unique(gaps)
    }
    public static func answerMissing(result:[String:Any],answer:String)->[String] {
        guard SearchJSON.boolean(result["source_metadata_only"]) != true,SearchJSON.boolean(result["evidence_omitted"]) != true,
              let coverage=result["answer_coverage"] as? [String:Any],coverage["goal"] as? String=="api_pricing",
              let contract=coverage["contract"] as? [String:Any],contract["kind"] as? String=="api_pricing",
              let models=contract["requested_models"] as? [String],models.count<=4,
              models.allSatisfy({$0.utf16.count<=80 && SearchPattern.full($0,MainSearchGoalPlan.pricingModelPattern)}) else{return []}
        let canonical=models.map {$0.lowercased().replacingOccurrences(of:" ",with:"-")};guard Set(canonical).count==models.count else{return []}
        let provider=(contract["provider_hint"] as? String).flatMap {["openai","anthropic","google","alibaba"].contains($0) ? $0 : nil}
        let evidence=(result["evidence"] as? String ?? "").components(separatedBy:"[검색 메타데이터:")[0]
        let source=selected(rows(evidence),models:canonical,provider:provider),answerRows=rows(answer)
        let names=MainSearchGoalPlan.unique(source.map(\.model)),supported=names.map {name in source.filter {$0.model==name}}.filter {$0.contains {$0.input || $0.output}}
        guard !supported.isEmpty else{return []}
        let targets:[[Row]]
        if !models.isEmpty {targets=supported}
        else {
            let inAnswer=supported.filter {group in answerRows.contains {$0.model==group[0].model}}
            targets=[(inAnswer.isEmpty ? supported : inAnswer).max {score($0)<score($1)}!]
        }
        var gaps:[String]=[]
        for group in targets {
            let delivered=answerRows.filter {$0.model==group[0].model}
            if delivered.isEmpty {gaps.append(model)}
            if group.contains(where:{$0.input}) && delivered.allSatisfy({!$0.input}) {gaps.append(input)}
            if group.contains(where:{$0.output}) && delivered.allSatisfy({!$0.output}) {gaps.append(output)}
            if group.contains(where:{$0.currency}) && delivered.allSatisfy({!$0.currency}) {gaps.append(currency)}
            if group.contains(where:{$0.unit}) && delivered.allSatisfy({!$0.unit}) {gaps.append(unit)}
        }
        let dated=SearchPattern.has(evidence,#"20[0-9]{2}[-./년]\s*[0-9]{1,2}"#),observed=SearchJSON.boolean(result["search_executed"])==true && SearchJSON.boolean(result["cache_hit"]) != true
        if (dated || observed) && !SearchPattern.has(answer,#"20[0-9]{2}[-./년]\s*[0-9]{1,2}|조회|검색|기준|오늘|현재|as\s+of|this\s+(?:lookup|search)|current(?:ly)?"#) {gaps.append(time)}
        return MainSearchGoalPlan.unique(gaps)
    }
    public static func annotate(query:String,result:[String:Any])->[String:Any] {
        guard let goal=contract(query) else{return result};var r=result
        let gaps=missing(query:query,result:r)
        r["answer_coverage"]=["goal":"api_pricing","status":gaps.isEmpty ? "requested_field_shapes_present" : "partial","missing_fields":gaps,"contract":goal.json,"semantic_verified":false,"authority_verified":false]
        let old=r["guidance"] as? String ?? "";if !old.contains(guidance){r["guidance"]=old+" "+guidance};return r
    }
    public static func preferredDomains(_ q:String)->[String] {switch contract(q)?.provider {case "openai":["openai.com","platform.openai.com"];case "anthropic":["anthropic.com","docs.anthropic.com"];case "google":["ai.google.dev","cloud.google.com"];case "alibaba":["alibabacloud.com","aliyun.com"];default:[]}}
    public static let guidance="API 요금은 질문에 나온 모델별 입력·출력 가격, 통화와 청구 토큰 수를 각각 답하세요. 특정 모델이 없으면 출처에 실제 있는 대표 모델의 요금을 설명하고 모델 이름을 명시하세요. 가능하면 100만 토큰 기준으로 비교하되 출처의 단위가 명시된 경우에만 계산하고 원래 단위도 구분하세요. ChatGPT 구독료를 API 사용료로 답하거나 다른 모델의 입력·출력 가격을 섞지 마세요. 조회 시각과 요금 적용 날짜를 구분하고 적용일이 없으면 현재 검색에서 확인한 공개 표의 값이라고 한정하세요. 누락된 항목 때문에 확인된 가격 전체를 숨기지 말고 확인된 값부터 답한 뒤 남은 항목을 짧게 설명하세요. 공식 사이트 제목·도메인이나 필드 검사 통과만으로 가격·운영 주체를 독립 검증했다고 말하지 마세요."
}
