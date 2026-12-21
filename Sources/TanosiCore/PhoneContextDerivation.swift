import Foundation

public enum PhoneContextEntityType: String, Codable, Sendable { case person = "PERSON", place = "PLACE", activity = "ACTIVITY" }
public enum PhoneContextPredicate: String, Codable, Sendable {
    case participatedIn = "PARTICIPATED_IN", oftenVisits = "OFTEN_VISITS", prefersTime = "PREFERS_TIME"
    case family = "IS_FAMILY_OF", friend = "IS_FRIEND_OF", associated = "ASSOCIATED_WITH"
}
public enum PhoneContextSource: String, Codable, Sendable { case calendar = "CALENDAR", contact = "CONTACT" }
public enum PhoneContextScope: String, Codable, Sendable { case recent = "RECENT", longTerm = "LONG_TERM" }

public struct PhoneContextCalendarSample: Equatable, Sendable {
    public let title: String, startMS: Int64, allDay: Bool, location: String?
    public init(title: String, startMS: Int64, allDay: Bool = false, location: String? = nil) {
        self.title = title; self.startMS = startMS; self.allDay = allDay; self.location = location
    }
}
public struct PhoneContextContactSample: Equatable, Sendable {
    public let displayName: String, starred: Bool
    public init(displayName: String, starred: Bool = false) { self.displayName = displayName; self.starred = starred }
}
public struct PhoneContextEntityPlan: Equatable, Codable, Sendable {
    public let type: PhoneContextEntityType, name: String, importance: Double, aliases: [String]
    public init(type: PhoneContextEntityType, name: String, importance: Double, aliases: [String] = []) {
        self.type = type; self.name = name; self.importance = importance; self.aliases = aliases
    }
}
public struct PhoneContextRelationPlan: Equatable, Codable, Sendable {
    public let predicate: PhoneContextPredicate, entity: PhoneContextEntityPlan?, value: String?
    public let confidence: Double, observedText: String, source: PhoneContextSource, scope: PhoneContextScope, expiresMS: Int64?
    public init(predicate: PhoneContextPredicate, entity: PhoneContextEntityPlan? = nil, value: String? = nil,
                confidence: Double, observedText: String, source: PhoneContextSource, scope: PhoneContextScope = .recent, expiresMS: Int64? = nil) {
        self.predicate = predicate; self.entity = entity; self.value = value; self.confidence = confidence
        self.observedText = observedText; self.source = source; self.scope = scope; self.expiresMS = expiresMS
    }
}
public struct PhoneContextDerivationResult: Equatable, Sendable {
    public let plans: [PhoneContextRelationPlan], calendarEventsScanned: Int, contactsScanned: Int
}

/// Kotlin trim/ASCII-regex whitespace and UTF16 boundaries; do not merge decomposed names implicitly.
enum PhoneContextText {
    static func trim(_ value: String) -> String {
        let scalars = Array(value.unicodeScalars)
        func space(_ value: Unicode.Scalar) -> Bool {
            (9...13).contains(value.value) || (28...31).contains(value.value) ||
                [.spaceSeparator, .lineSeparator, .paragraphSeparator].contains(value.properties.generalCategory)
        }
        let kept = scalars.drop(while: space).reversed().drop(while: space).reversed()
        return String(String.UnicodeScalarView(kept))
    }
    static func normalize(_ value: String, replacement: String = " ") -> String {
        trim(value).lowercased().replacingOccurrences(of: #"[ \t\n\x0B\f\r]+"#, with: replacement, options: .regularExpression)
    }
    static func hasBMPLetter(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value <= 0xffff && [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter].contains(scalar.properties.generalCategory)
        }
    }
}

public enum PhoneContextRoleLexicon {
    public enum Category: String, Sendable { case family, close, social }
    public struct Term: Equatable, Sendable {
        public let canonical: String, variants: [String], category: Category
        public var predicate: PhoneContextPredicate {
            switch category { case .family: return .family; case .close: return .friend; case .social: return .associated }
        }
        fileprivate init(_ category: Category, _ variants: String...) {
            self.category = category; self.variants = variants; canonical = variants[0]
        }
    }
    /// Order is intentional: Android first-match makes 큰아빠 match 아빠 and 외삼촌 match 삼촌.
    public static let terms: [Term] = [
        .init(.family, "엄마", "어머니", "어머님", "모친"), .init(.family, "아빠", "아버지", "아버님", "부친"),
        .init(.family, "할머니", "할머님", "조모"), .init(.family, "할아버지", "할아버님", "조부"),
        .init(.family, "언니"), .init(.family, "오빠"), .init(.family, "누나"), .init(.family, "형"), .init(.family, "동생"),
        .init(.family, "이모"), .init(.family, "고모"), .init(.family, "삼촌"), .init(.family, "외삼촌"),
        .init(.family, "큰아빠", "큰아버지"), .init(.family, "작은아빠", "작은아버지"),
        .init(.family, "아내", "와이프", "집사람"), .init(.family, "남편", "신랑"), .init(.family, "아들"), .init(.family, "딸"),
        .init(.family, "장모님", "장모"), .init(.family, "장인어른", "장인"),
        .init(.close, "남친", "남자친구"), .init(.close, "여친", "여자친구"), .init(.social, "선생님", "쌤"),
        .init(.social, "교수님"), .init(.social, "사장님"), .init(.social, "팀장님"), .init(.social, "과장님"), .init(.social, "부장님")
    ]
    public static func detectInName(_ displayName: String) -> Term? {
        let name = Array(PhoneContextText.normalize(displayName, replacement: "").utf16)
        guard !name.isEmpty else { return nil }
        return terms.first { term in
            term.variants.contains { variant in
                let units = Array(variant.utf16)
                return name.count <= units.count + 3 && name.suffix(units.count).elementsEqual(units)
            }
        }
    }
    public static func detectInText(_ text: String) -> [Term] {
        let normalized = PhoneContextText.normalize(text, replacement: "")
        return terms.filter { term in term.variants.contains { normalized.range(of: $0, options: .literal) != nil } }
    }
}

/// Exact bounded pattern rules from Android PhoneContextDerivation. No I/O, permissions or upload.
/// The platform reader must bound sample collection to1000 events/500 contacts before calling.
public enum PhoneContextDerivation {
    public static let patternTTL: Int64 = 90 * 24 * 60 * 60 * 1000
    public static func derive(events: [PhoneContextCalendarSample], contacts: [PhoneContextContactSample], nowMS: Int64,
                              timeZone: TimeZone = .current) -> PhoneContextDerivationResult {
        let sum = nowMS.addingReportingOverflow(patternTTL)
        let expiry = sum.overflow ? Int64.max : sum.partialValue
        var plans: [PhoneContextRelationPlan] = []
        let titles = events.filter { !$0.allDay }.compactMap { event -> String? in
            let clean = PhoneContextText.trim(event.title)
            guard (2...30).contains(clean.utf16.count), PhoneContextText.hasBMPLetter(clean),
                  !["제목 없는 일정", "새 일정", "일정", "미정", "tbd"].contains(PhoneContextText.normalize(clean)) else { return nil }
            return clean
        }
        for group in repeated(titles, limit: 12) {
            let title = canonical(group)
            plans.append(.init(predicate: .participatedIn, entity: .init(type: .activity, name: title, importance: 0.6),
                confidence: confidence(group.count), observedText: "최근 캘린더에 '\(title)' 일정이 \(group.count)회 반복됨",
                source: .calendar, expiresMS: expiry))
        }
        let places = events.compactMap { $0.location }.map(PhoneContextText.trim).filter { (2...40).contains($0.utf16.count) }
        for group in repeated(places, limit: 8) {
            let place = canonical(group)
            plans.append(.init(predicate: .oftenVisits, entity: .init(type: .place, name: place, importance: 0.7),
                confidence: confidence(group.count), observedText: "최근 일정 장소로 '\(place)'이(가) \(group.count)회 등장",
                source: .calendar, expiresMS: expiry))
        }
        let timed = events.filter { !$0.allDay }
        if timed.count >= 6 {
            let slots = orderedGroups(timed.map { slotOf(startMS: $0.startMS, timeZone: timeZone) }, normalized: false)
            if let largest = slots.enumerated().max(by: { a, b in
                a.element.count == b.element.count ? a.offset > b.offset : a.element.count < b.element.count
            })?.element {
                let share = Double(largest.count) / Double(timed.count), slot = largest[0]
                if share >= 0.5 {
                    plans.append(.init(predicate: .prefersTime, value: slot, confidence: min(0.8, 0.55 + share * 0.3),
                        observedText: "일정 \(timed.count)건 중 \(largest.count)건이 \(slot) 시간대에 집중됨", source: .calendar))
                }
            }
        }
        let detected = contacts.compactMap { contact -> (PhoneContextContactSample, PhoneContextRoleLexicon.Term)? in
            PhoneContextRoleLexicon.detectInName(contact.displayName).map { (contact, $0) }
        }
        for (contact, role) in detected.prefix(10) {
            plans.append(.init(predicate: role.predicate,
                entity: .init(type: .person, name: PhoneContextText.trim(contact.displayName), importance: 0.9, aliases: role.variants),
                value: role.canonical, confidence: 0.85, observedText: "연락처 이름 '\(contact.displayName)'에서 호칭(\(role.canonical)) 확인",
                source: .contact, scope: .longTerm))
        }
        for contact in contacts.filter({ $0.starred && PhoneContextRoleLexicon.detectInName($0.displayName) == nil }).prefix(15) {
            plans.append(.init(predicate: .associated,
                entity: .init(type: .person, name: PhoneContextText.trim(contact.displayName), importance: 0.75), confidence: 0.7,
                observedText: "즐겨찾기 연락처 '\(contact.displayName)'", source: .contact, scope: .longTerm))
        }
        return .init(plans: Array(plans.prefix(50)), calendarEventsScanned: events.count, contactsScanned: contacts.count)
    }
    public static func slotOf(startMS: Int64, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: Double(startMS) / 1000))
        switch hour { case 5...10: return "아침"; case 11...16: return "점심"; case 17...20: return "저녁"; default: return "밤" }
    }
    public static func familyRole(_ displayName: String) -> String? {
        guard let role = PhoneContextRoleLexicon.detectInName(displayName), role.category == .family else { return nil }
        return role.canonical
    }
    private static func confidence(_ count: Int) -> Double { min(0.85, 0.5 + Double(count) * 0.05) }
    private static func orderedGroups(_ values: [String], normalized: Bool = true) -> [[String]] {
        var indices: [[UInt16]: Int] = [:], result: [[String]] = []
        for value in values {
            let key = Array((normalized ? PhoneContextText.normalize(value) : value).utf16)
            if let index = indices[key] { result[index].append(value) }
            else { indices[key] = result.count; result.append([value]) }
        }
        return result
    }
    private static func repeated(_ values: [String], limit: Int) -> [[String]] {
        orderedGroups(values).enumerated().filter { $0.element.count >= 3 }.sorted {
            $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count
        }.prefix(limit).map(\.element)
    }
    private static func canonical(_ values: [String]) -> String {
        // Kotlin LinkedHashMap/maxBy resolves ties by first occurrence, not dictionary iteration.
        orderedGroups(values, normalized: false).enumerated().max {
            $0.element.count == $1.element.count ? $0.offset > $1.offset : $0.element.count < $1.element.count
        }!.element[0]
    }
}
