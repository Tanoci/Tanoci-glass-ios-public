import Foundation

/// Optional, scoped local authorization for literal current-turn writes only.
/// It grants neither operating-system permissions nor background execution.
public enum MainToolWriteConsentPolicy {
    public enum Capability: String, CaseIterable, Sendable { case calendarWrite = "calendar_write", memoWrite = "memo_write" }
    public struct Lease: Equatable, Sendable {
        public let capability: Capability
        public let revision: UInt64
    }
    public static func capability(tool: String) -> Capability? {
        switch tool { case "save_note": return .memoWrite; case "create_calendar_event": return .calendarWrite; default: return nil }
    }
    public static func matches(tool: String, arguments: [String:String], spoken: String,
                               today: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        let spoken = spoken.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !spoken.isEmpty, spoken.utf16.count <= 4_000,
              !has(#"하지\s*마|말고|취소|등록하지|저장하지|기록하지|하지\s*않|(?:^|\s)안\s*(?:등록|저장|기록)|방법|어떻게|예문|번역|만약|라고\s*(?:했|하면|말)|또는|혹은|아니면|매일|매주|매월|매년|반복"#,spoken),
              has(#"(?:해\s*(?:줘|주세요)|해주세요|해|줘|주세요|넣어\s*(?:줘|주세요)|적어\s*(?:줘|주세요))[.!?\s]*$"#,spoken) else { return false }
        switch capability(tool:tool) {
        case .memoWrite: return memo(arguments,spoken)
        case .calendarWrite: return calendar(arguments,spoken,today,timeZone)
        case nil: return false
        }
    }
    private static func memo(_ args: [String:String],_ spoken: String) -> Bool {
        guard Set(args.keys) == ["text"], let text = args["text"], !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              text.utf16.count <= 2_000, text.unicodeScalars.contains(where:{CharacterSet.alphanumerics.contains($0)}) else { return false }
        let ending = #"(?:해\s*(?:줘|주세요)|해주세요|해|줘|주세요)[.!?\s]*$"#
        let patterns = [#"^(.+?)\s+(?:메모|노트|기록)(?:에|로|으로)?\s*(?:저장)?\s*"#+ending,
                        #"^(?:메모|노트)(?:에|로)?\s+(.+?)\s+(?:저장|기록)\s*"#+ending]
        let payloads = Set(patterns.compactMap { match($0,spoken).map { literal(group($0,1,spoken)) } })
        return payloads.count == 1 && payloads.first == literal(text)
    }
    private static let dateExpression = #"(?:오늘|내일|모레|20[0-9]{2}[-./년]\s*[0-9]{1,2}[-./월]\s*[0-9]{1,2}(?:일)?)"#
    private static let timeExpression = #"(?:(?:[01]?[0-9]|2[0-3]):[0-5][0-9]|(?:오전|오후)\s*(?:1[0-2]|[1-9])\s*시(?:\s*[0-5]?[0-9]\s*분|\s*반)?)"#
    private static let durationExpression = #"(?:[0-9]{1,2}\s*시간(?:\s*[0-5]?[0-9]\s*분)?|[0-9]{1,4}\s*분)"#
    private static func calendar(_ args: [String:String],_ spoken: String,_ today: Date,_ zone: TimeZone) -> Bool {
        guard Set(args.keys) == ["title","date","time","duration_minutes"],
              !spoken.unicodeScalars.contains(where:{CharacterSet.decimalDigits.contains($0) && !(48...57).contains($0.value)}),
              let title=args["title"], !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, title.utf16.count <= 160,
              title.unicodeScalars.contains(where:{CharacterSet.alphanumerics.contains($0)}),
              let duration=Int(args["duration_minutes"] ?? ""), (1...1440).contains(duration),
              let expectedDate=args["date"], let expectedTime=args["time"],
              let argDate=match(#"^(20[0-9]{2})-([0-9]{2})-([0-9]{2})$"#,expectedDate),
              let argTime=match(#"^([01][0-9]|2[0-3]):([0-5][0-9])(?::00(?:\.0{1,9})?)?$"#,expectedTime) else { return false }
        let pattern = "^("+dateExpression+#")\s+("#+timeExpression+#")\s+(.+?)\s+(?:일정|캘린더|스케줄)\s*("#+durationExpression+#")\s*(?:동안|짜리|길이)\s*(?:등록|추가|저장)\s*(?:해\s*(?:줘|주세요)|해주세요|해|줘|주세요)[.!?\s]*$"#
        guard let m=match(pattern,spoken), literal(group(m,3,spoken)) == literal(title),
              !has(#"(?:이번|다음|지난|저번)\s*(?:주|달|월|해|년|날)|오늘|내일|모레|어제|그제|요일|오전|오후|저녁|밤|아침|새벽|정오|자정|언제|몇\s*(?:시|분|초|시간)"#,group(m,3,spoken)) else { return false }
        var cal=Calendar(identifier:.gregorian);cal.timeZone=zone
        let requestedParts=(1...3).map { Int(group(argDate,$0,expectedDate))! }
        guard let requested=cal.date(from:DateComponents(year:requestedParts[0],month:requestedParts[1],day:requestedParts[2])),
              cal.component(.year,from:requested)==requestedParts[0], cal.component(.month,from:requested)==requestedParts[1],cal.component(.day,from:requested)==requestedParts[2] else { return false }
        let saidDate=group(m,1,spoken), saidTime=group(m,2,spoken), saidDuration=group(m,4,spoken)
        if let offset=["오늘":0,"내일":1,"모레":2][saidDate] {
            guard let day=cal.date(byAdding:.day,value:offset,to:today), cal.isDate(day,inSameDayAs:requested) else { return false }
        } else {
            guard let parsed=match(#"^(20[0-9]{2})[-./년]\s*([0-9]{1,2})[-./월]\s*([0-9]{1,2})(?:일)?$"#,saidDate),
                  (1...3).map({Int(group(parsed,$0,saidDate))!}) == requestedParts else { return false }
        }
        let hour:Int, minute:Int
        if let clock=match(#"^([01]?[0-9]|2[0-3]):([0-5][0-9])$"#,saidTime) {
            hour=Int(group(clock,1,saidTime))!;minute=Int(group(clock,2,saidTime))!
        } else {
            guard let clock=match(#"^(오전|오후)\s*(1[0-2]|[1-9])\s*시(?:\s*([0-5]?[0-9])\s*분|\s*(반))?$"#,saidTime) else { return false }
            hour=Int(group(clock,2,saidTime))! % 12 + (group(clock,1,saidTime)=="오후" ? 12 : 0)
            minute=Int(group(clock,3,saidTime)) ?? (group(clock,4,saidTime).isEmpty ? 0 : 30)
        }
        guard hour==Int(group(argTime,1,expectedTime)),minute==Int(group(argTime,2,expectedTime)),
              matches(dateExpression,spoken).map(\.range) == [m.range(at:1)],
              matches(timeExpression,spoken).map(\.range) == [m.range(at:2)] else { return false }
        let minutes:Int
        if let value=match(#"^([0-9]{1,2})\s*시간(?:\s*([0-5]?[0-9])\s*분)?$"#,saidDuration) {
            minutes=Int(group(value,1,saidDuration))!*60+(Int(group(value,2,saidDuration)) ?? 0)
        } else {
            guard let value=match(#"^([0-9]{1,4})\s*분$"#,saidDuration) else { return false };minutes=Int(group(value,1,saidDuration))!
        }
        guard minutes==duration else { return false }
        return matches(#"[+\-]?[0-9]+(?:[.,][0-9]+)?\s*(개월|시간|시|분|초|년|월|일|주)"#,spoken).allSatisfy { unit in
            let groups:[Int]
            switch group(unit,1,spoken) {
            case "년","월","일","주","개월":groups=[1]
            case "시","초":groups=[2]
            case "시간":groups=[4]
            case "분":groups=[2,4]
            default:groups=[]
            }
            return groups.contains { index in let range=m.range(at:index);return range.location <= unit.range.location && NSMaxRange(unit.range) <= NSMaxRange(range) }
        }
    }
    private static func literal(_ s:String)->String { s.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression) }
    private static func has(_ p:String,_ s:String)->Bool { !matches(p,s).isEmpty }
    private static func matches(_ p:String,_ s:String)->[NSTextCheckingResult] { (try? NSRegularExpression(pattern:p).matches(in:s,range:NSRange(s.startIndex...,in:s))) ?? [] }
    private static func match(_ p:String,_ s:String)->NSTextCheckingResult? { matches(p,s).first.flatMap { $0.range == NSRange(s.startIndex...,in:s) ? $0 : nil } }
    private static func group(_ m:NSTextCheckingResult,_ i:Int,_ s:String)->String { Range(m.range(at:i),in:s).map { String(s[$0]) } ?? "" }
}

@MainActor public final class MainToolWriteConsent {
    public typealias Capability = MainToolWriteConsentPolicy.Capability
    public typealias Lease = MainToolWriteConsentPolicy.Lease
    private let readAllowed: (Capability)->Bool, readRevision: (Capability)->UInt64
    private let writeChoice: (Capability,Bool,UInt64)->Bool
    private var failed = Set<Capability>()
    private var pending: [UUID:(Capability,()->Void)] = [:]
    public init(readAllowed:@escaping (Capability)->Bool,readRevision:@escaping (Capability)->UInt64,
                writeChoice:@escaping (Capability,Bool,UInt64)->Bool) {
        self.readAllowed=readAllowed;self.readRevision=readRevision;self.writeChoice=writeChoice
    }
    public func allowed(_ capability:Capability)->Bool { !failed.contains(capability) && readAllowed(capability) }
    @discardableResult public func choose(_ capability:Capability,allow:Bool)->Bool {
        // Cancel owned work even for ON -> ON or failed persistence. Never let
        // a suspended storage actor inherit an obsolete grant after revocation.
        for entry in pending.values where entry.0 == capability { entry.1() }
        let revision=readRevision(capability)
        guard revision < UInt64.max,writeChoice(capability,allow,revision+1) else { failed.insert(capability);return false }
        failed.remove(capability);return true
    }
    public func capture(tool:String,arguments:[String:String],spoken:String,today:Date=Date(),timeZone:TimeZone = .current)->Lease? {
        guard let capability=MainToolWriteConsentPolicy.capability(tool:tool),allowed(capability),
              MainToolWriteConsentPolicy.matches(tool:tool,arguments:arguments,spoken:spoken,today:today,timeZone:timeZone) else { return nil }
        return .init(capability:capability,revision:readRevision(capability))
    }
    public func isCurrent(_ lease:Lease)->Bool { allowed(lease.capability) && readRevision(lease.capability)==lease.revision }
    public func perform<T:Sendable>(_ lease:Lease,operation:@escaping @MainActor () async throws -> T) async throws -> T {
        try Task.checkCancellation();guard isCurrent(lease) else { throw CancellationError() }
        let id=UUID()
        let task=Task { @MainActor [self] in
            try Task.checkCancellation();guard isCurrent(lease) else { throw CancellationError() }
            return try await operation()
        }
        pending[id]=(lease.capability,{task.cancel()})
        defer { pending.removeValue(forKey:id) }
        return try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
    }
}
