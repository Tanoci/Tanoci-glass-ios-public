import Foundation

/// Fixed local progress clips only. No query, source or profile is stored here.
public struct MainSearchProgressPolicy:Sendable {
    public struct Owner:Equatable,Sendable {
        public let session:String,turn:String
        public init(session:String,turn:String){self.session=session;self.turn=turn}
    }
    public enum Notice:String,CaseIterable,Sendable {
        case apiCostStart="api_cost_start",newsStart="news_start",priceStart="price_start",generalStart="general_start",searchWait="search_wait"
        case searchContinues="search_continues",readingSources="reading_sources",checkingDetails="checking_details",preparingAnswer="preparing_answer"
        public var text:String {
            switch self {
            case .apiCostStart:return "GPT API 비용을 확인해 보겠습니다."
            case .newsStart:return "요청하신 뉴스를 찾아보겠습니다."
            case .priceStart:return "가격과 기준 시점을 확인해 보겠습니다."
            case .generalStart:return "질문에 맞는 자료를 찾아보겠습니다."
            case .searchWait:return "잠시만요. 지금 찾아보고 있어요."
            case .searchContinues:return "검색을 계속하고 있습니다. 조금만 기다려 주세요."
            case .readingSources:return "관련 자료의 내용을 확인하고 있습니다."
            case .checkingDetails:return "부족한 정보를 추가로 확인하고 있습니다."
            case .preparingAnswer:return "찾은 자료를 정리하고 있습니다."
            }
        }
    }
    public enum Stage:Sendable {case searching,readingSources,checkingDetails,preparingAnswer}
    public struct AudioGate:Sendable {
        public let owner:Owner,active:Bool,workPending:Bool,voiceEnabled:Bool,muted:Bool,audioBusy:Bool,answerPlaying:Bool
        public init(owner:Owner,active:Bool=true,workPending:Bool=true,voiceEnabled:Bool=true,muted:Bool=false,audioBusy:Bool=false,answerPlaying:Bool=false) {
            self.owner=owner;self.active=active;self.workPending=workPending;self.voiceEnabled=voiceEnabled;self.muted=muted;self.audioBusy=audioBusy;self.answerPlaying=answerPlaying
        }
        fileprivate var audible:Bool {voiceEnabled && !muted && !audioBusy && !answerPlaying}
    }
    public final class Cue:Sendable {
        public let owner:Owner,notice:Notice,stage:Stage,sequence:Int,issuedAtMS:Int64
        fileprivate init(owner:Owner,notice:Notice,stage:Stage,sequence:Int,issuedAtMS:Int64) {
            self.owner=owner;self.notice=notice;self.stage=stage;self.sequence=sequence;self.issuedAtMS=issuedAtMS
        }
    }
    private let owner:Owner,startNotice:Notice,startedAtMS:Int64,initialDelayMS:Int64,intervalMS:Int64,maxFollowups:Int
    private var stage=Stage.searching,ended=false,lastCueAtMS:Int64?,sequence=0,followups=0,latestCue:Cue?,announced=Set<Notice>()
    public init(owner:Owner,startNotice:Notice,startedAtMS:Int64,initialDelayMS:Int64=700,intervalMS:Int64=10_000,maxFollowups:Int=3) throws {
        guard initialDelayMS>=0,intervalMS>0,(0...3).contains(maxFollowups),Self.starts.contains(startNotice) else{throw PublicSearchFailure.invalidResponse}
        self.owner=owner;self.startNotice=startNotice;self.startedAtMS=startedAtMS;self.initialDelayMS=initialDelayMS;self.intervalMS=intervalMS;self.maxFollowups=maxFollowups
    }
    public mutating func observe(owner:Owner,stage:Stage) {
        guard !ended,owner==self.owner,self.stage != .preparingAnswer else{return};self.stage=stage
    }
    public mutating func finish(owner:Owner){if owner==self.owner {ended=true}}
    public mutating func resumeSearch(owner:Owner){if !ended,owner==self.owner {stage = .searching}}
    public mutating func next(nowMS:Int64,gate:AudioGate)->Cue? {
        guard gate.owner==owner,!ended else{return nil}
        guard gate.active,gate.workPending else{ended=true;return nil}
        guard gate.audible,nowMS>=startedAtMS else{return nil}
        let delta=nowMS.subtractingReportingOverflow(lastCueAtMS ?? startedAtMS)
        guard !delta.overflow,delta.partialValue >= (lastCueAtMS==nil ? initialDelayMS:intervalMS),lastCueAtMS==nil || followups<maxFollowups else{return nil}
        let selected:Notice
        switch stage {
        case .searching:selected=lastCueAtMS==nil ? startNotice:.searchContinues
        case .readingSources:selected = .readingSources
        case .checkingDetails:selected = .checkingDetails
        case .preparingAnswer:selected = .preparingAnswer
        }
        let notice=announced.contains(selected) && [.readingSources,.checkingDetails].contains(selected) ? Notice.searchContinues:selected
        announced.insert(notice);if lastCueAtMS != nil {followups+=1};lastCueAtMS=nowMS;sequence+=1
        let cue=Cue(owner:owner,notice:notice,stage:stage,sequence:sequence,issuedAtMS:nowMS);latestCue=cue;return cue
    }
    /// Recheck after loading the fixed asset and before every appended PCM chunk.
    public func canPlay(_ cue:Cue,gate:AudioGate)->Bool {
        !ended && cue===latestCue && gate.owner==owner && cue.owner==owner && cue.sequence==sequence && cue.stage==stage
            && gate.active && gate.workPending && gate.audible
    }
    private static let starts:Set<Notice>=[.apiCostStart,.newsStart,.priceStart,.generalStart,.searchWait]
    public static func selectStart(question:String,publicQueryAllowed:Bool,localOrWeather:Bool=false)->Notice {
        guard publicQueryAllowed else{return .generalStart}
        if localOrWeather{return .searchWait}
        let cost=SearchPattern.has(question,"비용|요금|가격|과금|얼마|pricing|price|cost|charges?")
        if cost,SearchPattern.has(question,#"GPT|OpenAI|오픈\s*AI|오픈에이아이"#),SearchPattern.has(question,"API|에이피아이|토큰|tokens?") {return .apiCostStart}
        if SearchPattern.has(question,"뉴스|소식|news|headlines"){return .newsStart}
        if cost,SearchPattern.has(question,#"\bAPI\b|에이피아이"#){return .generalStart}
        if SearchPattern.has(question,#"가격|시세|주가|환율|얼마|price|pricing|quote|exchange\s+rate"#){return .priceStart}
        return .generalStart
    }
}
