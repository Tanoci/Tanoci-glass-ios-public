import Foundation

public struct CalendarEventRequest:Sendable,Equatable {
    public let title:String,dateText:String,timeText:String,durationMinutes:Int
    public let start:Date,end:Date,timeZone:TimeZone
    public init?(arguments:String,timeZone:TimeZone) {
        guard let raw=StrictToolStringObject.parse(arguments,maximumUTF16:6_000),Set(raw.keys)==["title","date","time","duration_minutes"] else {return nil}
        let args=raw.mapValues{$0.trimmingCharacters(in:.whitespacesAndNewlines)}
        guard args.values.allSatisfy({!$0.isEmpty && $0.utf16.count<=2_000 && !$0.contains("\0")}),
              let title=args["title"],title.utf16.count<=160,let date=args["date"],let time=args["time"],
              date.range(of:#"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#,options:.regularExpression) != nil,
              time.range(of:#"\A(?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9](?:\.[0-9]{1,9})?)?\z"#,options:.regularExpression) != nil,
              let duration=Int(args["duration_minutes"] ?? ""),(1...1440).contains(duration) else {return nil}
        let days=date.split(separator:"-").compactMap{Int($0)},clock=time.split(separator:":")
        guard days.count==3,days[0]>=1,let hour=Int(clock[0]),let minute=Int(clock[1]) else {return nil}
        let secondParts=clock.count==3 ? clock[2].split(separator:".") : []
        let second=secondParts.first.flatMap{Int($0)} ?? 0
        let fraction=secondParts.count==2 ? Double("0."+secondParts[1]) ?? 0 : 0
        var utc=Calendar(identifier:.gregorian);utc.timeZone=TimeZone(secondsFromGMT:0)!
        let components=DateComponents(year:days[0],month:days[1],day:days[2],hour:hour,minute:minute,second:second)
        guard let wall=utc.date(from:components) else {return nil}
        let actual=utc.dateComponents([.year,.month,.day,.hour,.minute,.second],from:wall)
        guard actual.year==days[0],actual.month==days[1],actual.day==days[2],actual.hour==hour,actual.minute==minute,actual.second==second else {return nil}
        // Java LocalDateTime.atZone chooses the first overlap occurrence and
        // shifts a nonexistent local time forwards by the transition gap.
        let offsets=Set(stride(from:-48,through:48,by:6).map{timeZone.secondsFromGMT(for:wall.addingTimeInterval(Double($0)*3600))})
        let candidates=offsets.map{wall.addingTimeInterval(-Double($0))}
        let valid=candidates.filter{abs($0.timeIntervalSince(wall)+Double(timeZone.secondsFromGMT(for:$0)))<0.001}.sorted()
        let resolved:Date
        if let first=valid.first {resolved=first}
        else {
            let forward=candidates.filter{$0.addingTimeInterval(Double(timeZone.secondsFromGMT(for:$0)))>wall}.sorted()
            guard candidates.contains(where:{$0.addingTimeInterval(Double(timeZone.secondsFromGMT(for:$0)))<wall}),let shifted=forward.first else {return nil}
            resolved=shifted
        }
        self.title=title;dateText=date;timeText=time;durationMinutes=duration;self.timeZone=timeZone
        // Android stores epoch milliseconds, discarding sub-millisecond input.
        start=resolved.addingTimeInterval((fraction*1000).rounded(.down)/1000)
        end=start.addingTimeInterval(Double(duration)*60)
    }
    var fingerprint:String {"\(title)|\(start.timeIntervalSince1970)|\(durationMinutes)"}
    var details:[DeviceActionDetail] {[
        .init("제목",title,sensitive:true),.init("날짜",dateText,sensitive:true),
        .init("시간",timeText,sensitive:true),.init("길이(분)",String(durationMinutes),sensitive:true)]}
}

public enum CalendarEventSaveOutcome:Sendable {case saved,unknown}
@MainActor public final class MainCalendarCreateTools:ConversationToolExecuting {
    public let configuration:OmniToolConfiguration
    private let confirmation:DeviceActionConfirmation
    private let available:@MainActor () -> Bool
    private let prepareAccess:@MainActor () async throws -> Void
    private let save:@MainActor (CalendarEventRequest) async throws -> CalendarEventSaveOutcome
    private let timeZone:@MainActor () -> TimeZone
    private let writeConsent:MainToolWriteConsent?
    private let now:@MainActor () -> Date
    private var epoch=UUID(),busy=false,calls=Set<String>(),fingerprints=Set<String>()
    public init(confirmation:DeviceActionConfirmation,available:@escaping @MainActor () -> Bool,
                prepareAccess:@escaping @MainActor () async throws -> Void,
                save:@escaping @MainActor (CalendarEventRequest) async throws -> CalendarEventSaveOutcome,
                timeZone:@escaping @MainActor () -> TimeZone={.current},now:@escaping @MainActor () -> Date={Date()},writeConsent:MainToolWriteConsent?=nil) throws {
        self.confirmation=confirmation;self.available=available;self.prepareAccess=prepareAccess;self.save=save;self.timeZone=timeZone
        self.now=now;self.writeConsent=writeConsent
        let descriptions=["title":"일정 제목","date":"YYYY-MM-DD, 기기 현지 날짜","time":"HH:mm, 기기 현지 시각","duration_minutes":"1~1440분, 숫자 문자열"]
        let declaration:[String:Any]=["type":"function","function":["name":"create_calendar_event","description":"휴대폰에서 제목·날짜·시간 확인 후 실제 캘린더에 저장합니다. 없는 항목은 먼저 물어보세요.",
            "parameters":["type":"object","properties":descriptions.mapValues{["type":"string","description":$0]},"required":["title","date","time","duration_minutes"],"additionalProperties":false]]]
        configuration=try .init(declarations:JSONSerialization.data(withJSONObject:[declaration]),instructions:"일정 내용은 휴대폰에서 확인해야 합니다. 결과 message만 읽고 확인되지 않은 저장을 완료로 말하지 마세요.",receiptToolNames:["create_calendar_event"])
    }
    public func reset() {epoch=UUID();calls=[];fingerprints=[];confirmation.cancelSession()}
    public func execute(calls batch:[OmniToolCall],input:OmniToolInput) async throws -> [OmniToolOutput] {
        try Task.checkCancellation();guard batch.count==1,let call=batch.first else {throw VoiceFailure.invalidProtocol}
        func output(_ value:DeviceActionResult) throws -> [OmniToolOutput] {[.init(callID:call.callID,json:try value.json())]}
        guard call.name=="create_calendar_event",let request=CalendarEventRequest(arguments:call.arguments,timeZone:timeZone()) else {
            return try output(.init("invalid_request","항목이나 값을 확인한 뒤 다시 요청해 주세요."))
        }
        guard !input.itemID.isEmpty,!input.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,input.transcript.utf16.count<=4_000 else {
            return try output(.init("unconfirmed_input","사용자의 요청을 확인하지 못해 실행하지 않았어요."))
        }
        guard !busy else {return try output(.init("busy","다른 기기 요청을 처리하고 있어요."))}
        let fingerprint=try OmniProtocol.json(["turn":input.itemID,"event":request.fingerprint])
        guard !calls.contains(call.callID),!fingerprints.contains(fingerprint) else {return try output(.init("duplicate","같은 발화의 같은 요청은 한 번만 처리해요."))}
        guard calls.count<256 else {return try output(.init("session_limit","기기 작업 한도에 도달했어요. 앱을 다시 열어 주세요."))}
        calls.insert(call.callID);fingerprints.insert(fingerprint);busy=true;let ticket=epoch;defer{busy=false}
        func current() throws {try Task.checkCancellation();guard epoch==ticket else {throw CancellationError()}}
        let grant=writeConsent?.capture(tool:call.name,arguments:StrictToolStringObject.parse(call.arguments,maximumUTF16:6_000) ?? [:],spoken:input.transcript,today:now(),timeZone:timeZone())
        let authorization:(@MainActor ()->Bool)?
        if let grant,let writeConsent {authorization={writeConsent.isCurrent(grant)}} else {authorization=nil}
        do {
            guard available() else {throw TodayScheduleFailure.foregroundRequired}
            try await prepareAccess();try current()
            guard available() else {throw TodayScheduleFailure.foregroundRequired}
            if let authorization,!authorization() {return try output(.init("consent_changed","등록 허용 설정이 바뀌어 실행하지 않았어요. 다시 확인해 주세요."))}
            let operation: @MainActor () async throws -> DeviceActionResult = { [self] in
            try await confirmation.run(title:"일정 등록",spoken:input.transcript,sharesPrivateData:false,details:request.details,authorization:authorization) { [save,available] in
                try current();guard available() else {return Self.failure(.foregroundRequired)}
                do {
                    let outcome=try await save(request);try current()
                    return outcome == .saved ? .init("completed","확인한 일정을 캘린더에 저장했어요.") : Self.unknown
                } catch is CancellationError {throw CancellationError()}
                catch let error as TodayScheduleFailure {return Self.failure(error)}
                catch {return Self.unknown}
            }
            }
            let result:DeviceActionResult
            if let grant,let writeConsent {result=try await writeConsent.perform(grant,operation:operation)}
            else {result=try await operation()}
            try current();return try output(result)
        } catch is CancellationError {throw CancellationError()}
        catch let error as TodayScheduleFailure {try current();return try output(Self.failure(error))}
        catch {try current();return try output(Self.failure(.unavailable))}
    }
    private static var unknown:DeviceActionResult {.init("outcome_unknown","일정 저장 결과를 확인하지 못했어요. 같은 일정을 다시 요청하기 전에 기기 캘린더를 확인해 주세요.")}
    private static func failure(_ value:TodayScheduleFailure) -> DeviceActionResult {
        switch value {
        case .permissionDenied:return .init("permission_denied","필요한 앱 권한이 없어 실행하지 않았어요. 설정에서 권한을 확인해 주세요.")
        case .foregroundRequired:return .init("foreground_required","앱의 AI 대화 화면을 열고 다시 요청해 주세요.")
        case .unavailable:return .init("failed","일정을 저장할 캘린더를 준비하지 못했어요. 기기 캘린더 상태를 확인해 주세요.")
        }
    }
}
