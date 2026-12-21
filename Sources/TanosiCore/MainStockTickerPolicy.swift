import Foundation

/// Static public issuer selection. No history, portfolio inference or quote feed.
public enum MainStockTickerPolicy {
    public struct Target:Hashable,Sendable {public let ticker:String,name:String}
    private static let listings:[(Target,[String])]=[
        (.init(ticker:"005930",name:"삼성전자"),["삼성전자","Samsung Electronics"]),(.init(ticker:"000660",name:"SK하이닉스"),["SK하이닉스","SK Hynix"]),
        (.init(ticker:"005380",name:"현대차"),["현대차","현대자동차","Hyundai Motor"]),(.init(ticker:"000270",name:"기아"),["기아","기아자동차","Kia"]),
        (.init(ticker:"105560",name:"KB금융"),["KB금융","KB금융지주"]),(.init(ticker:"055550",name:"신한지주"),["신한지주","신한금융지주"]),
        (.init(ticker:"086790",name:"하나금융지주"),["하나금융지주"]),(.init(ticker:"005490",name:"POSCO홀딩스"),["POSCO홀딩스","포스코홀딩스","POSCO Holdings"]),
        (.init(ticker:"373220",name:"LG에너지솔루션"),["LG에너지솔루션"]),(.init(ticker:"006400",name:"삼성SDI"),["삼성SDI","Samsung SDI"]),
        (.init(ticker:"051910",name:"LG화학"),["LG화학"]),(.init(ticker:"035420",name:"NAVER"),["NAVER","네이버"]),(.init(ticker:"035720",name:"카카오"),["카카오","Kakao"]),
        (.init(ticker:"068270",name:"셀트리온"),["셀트리온","Celltrion"]),(.init(ticker:"207940",name:"삼성바이오로직스"),["삼성바이오로직스"]),
        (.init(ticker:"012450",name:"한화에어로스페이스"),["한화에어로스페이스"]),(.init(ticker:"267250",name:"HD현대"),["HD현대"]),
        (.init(ticker:"034020",name:"두산에너빌리티"),["두산에너빌리티"]),(.init(ticker:"017670",name:"SK텔레콤"),["SK텔레콤","SK Telecom"]),(.init(ticker:"030200",name:"KT"),["KT","케이티"])]
    private static let preferred=Target(ticker:"005935",name:"삼성전자우")
    public static func resolve(_ q:String)->Target? {
        guard PublicSearchQueryPolicy.allowed(q),PerplexityQueryPolicy.publicQuery(q) != nil,
              SearchPattern.has(q,#"현재가|주가|종가|시세|가격|얼마|\b(?:price|quote|close)\b"#),
              SearchPattern.has(q,#"주식|주가|종가|현재가|시세|\b(?:stocks?|shares?|quotes?)\b"#) || SearchPattern.full(q.trimmingCharacters(in:.whitespacesAndNewlines),#"삼\s*성\s*전\s*자\s*(?:우선주|우)?\s*얼마(?:야|예요|에요|인가요|인지|죠|요)?\s*[?？.!。]*"#),
              !SearchPattern.has(q,#"개념|원리|정의|의미|뜻|이란|뭔지|무엇인지|어떻게\s*결정|\b(?:definition|meaning|concept)\b"#),!MainMarketSearchPolicy.educational(q),
              !SearchPattern.has(q,#"미국|해외|뉴욕|일본|중국|홍콩|영국|독일|프랑스|유럽|나스닥|다우|코스피|코스닥|지수|선물|옵션|\bKT\s*&\s*G\b|\b(?:US|USA|Japan|China|NYSE|NASDAQ|DOW|S&P|KOSPI|KOSDAQ|index|futures?|options?|ETF|ETN|ADR)\b"#),
              !SearchPattern.has(q,#"비교|차이|각각|둘\s*다|두\s*종목|여러\s*종목|\b(?:vs|versus|compare|both)\b"#),
              !SearchPattern.has(q,#"(?<![0-9])(?:19|20)[0-9]{2}(?![0-9])|[0-9]{1,2}\s*월|[0-9]{1,2}[-/.][0-9]{1,2}|[0-9]+\s*(?:일|주|개월|년)\s*(?:전|후|동안|간)|얼마\s*전|어제|엊그제|지난|작년|전년|내일|모레|다음\s*(?:주|달|월|해)|이번\s*(?:주|달|월|해)|최근\s*[0-9]+|\b(?:yesterday|tomorrow|last|next|historical|history)\b"#) else{return nil}
        var found=Set<Target>()
        for (target,aliases) in listings {for alias in aliases {
            let letters=alias.filter {!$0.isWhitespace}.map {NSRegularExpression.escapedPattern(for:String($0))}.joined(separator:#"\s*"#)
            let extra=target.ticker=="005930" ? #"|우(?:선주)?(?=$|[^\p{L}\p{N}]|(?:은|는|이|가|의|를|을|와|과)(?=$|[^\p{L}\p{N}])|현재가|주가|종가|가격|시세)"# : ""
            let pattern = #"(?<![\p{L}\p{N}])"#+letters+#"(?=$|[^\p{L}\p{N}]|(?:은|는|이|가|의|를|을|와|과)(?=$|[^\p{L}\p{N}])|현재가|주가|종가|가격|시세"#+extra+")"
            let regex=try! NSRegularExpression(pattern:pattern,options:.caseInsensitive)
            for match in regex.matches(in:q,range:NSRange(q.startIndex...,in:q)) {
                guard let range=Range(match.range,in:q) else{continue}
                let tail=String(q[range.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
                let isPreferred=target.ticker=="005930" && SearchPattern.has(tail,#"^(?:우선주|우(?=$|[^\p{L}\p{N}]|(?:은|는|이|가|의|를|을|와|과)(?=$|[^\p{L}\p{N}])|주가|현재가|종가|가격|시세)|preferred\b)"#)
                found.insert(isPreferred ? preferred : target)
            }
        }}
        guard found.count==1,let selected=found.first else{return nil}
        let codes=Set(SearchPattern.matches(q,#"(?<![0-9])[0-9]{6}(?![0-9])"#));if codes.isEmpty{return selected}
        guard codes.count==1,["005930","005935"].contains(selected.ticker),let code=codes.first,["005930","005935"].contains(code),selected.ticker != "005935" || code=="005935",code != "005935" || !q.contains("보통주") else{return nil}
        return code=="005935" ? preferred : selected
    }
}
