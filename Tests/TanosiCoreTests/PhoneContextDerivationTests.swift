import XCTest
@testable import TanosiCore

final class PhoneContextDerivationTests: XCTestCase {
    private let zone = TimeZone(identifier: "Asia/Seoul")!
    private let now: Int64 = 1_785_121_200_000
    private func event(_ title: String = "모임", hour: Int = 19, place: String? = nil, allDay: Bool = false) -> PhoneContextCalendarSample {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let date = calendar.date(from: DateComponents(year: 2026, month: 7, day: 27, hour: hour))!
        return .init(title: title, startMS: Int64(date.timeIntervalSince1970 * 1000), allDay: allDay, location: place)
    }
    private func derive(_ events: [PhoneContextCalendarSample] = [], contacts: [PhoneContextContactSample] = []) -> PhoneContextDerivationResult {
        PhoneContextDerivation.derive(events: events, contacts: contacts, nowMS: now, timeZone: zone)
    }
    func testAndroidRepeatedActivityCreatesPlan() {
        let result = derive(Array(repeating: event("필라테스"), count: 4))
        XCTAssertEqual(result.plans.count, 1)
        let plan = result.plans[0]
        XCTAssertEqual(plan.predicate, .participatedIn); XCTAssertEqual(plan.entity?.name, "필라테스")
        XCTAssertEqual(plan.entity?.type, .activity); XCTAssertEqual(plan.confidence, 0.7, accuracy: 0.0001)
        XCTAssertEqual(plan.expiresMS, now + 7_776_000_000)
    }
    func testAndroidTwoRepeatsRemainSilent() {
        XCTAssertTrue(derive(Array(repeating: event("치과"), count: 2)).plans.isEmpty)
    }
    func testAndroidAllDayExcludedFromActivity() {
        XCTAssertTrue(derive(Array(repeating: event("광복절", allDay: true), count: 5)).plans.isEmpty)
    }
    func testAndroidRepeatedPlaceCreatesPlan() {
        let result = derive((1...3).map { event("회의 \($0)", place: "판교 테크원") })
        XCTAssertEqual(result.plans.count, 1); XCTAssertEqual(result.plans[0].predicate, .oftenVisits)
        XCTAssertEqual(result.plans[0].entity?.name, "판교 테크원"); XCTAssertEqual(result.plans[0].entity?.type, .place)
    }
    func testAndroidEveningConcentrationCreatesTimePreference() {
        let plan = derive((1...6).map { event("모임 \($0)") }).plans.first { $0.predicate == .prefersTime }
        XCTAssertEqual(plan?.value, "저녁"); XCTAssertNil(plan?.expiresMS)
    }
    func testAndroidDispersedTimeDoesNotInferPreference() {
        let result = derive([8,12,15,19,22,7].enumerated().map { event("모임 \($0.offset)", hour: $0.element) })
        XCTAssertFalse(result.plans.contains { $0.predicate == .prefersTime })
    }
    func testAndroidFamilyContactCreatesRelation() {
        let plan = derive(contacts: [.init(displayName: "엄마")]).plans.first
        XCTAssertEqual(plan?.predicate, .family); XCTAssertEqual(plan?.value, "엄마"); XCTAssertEqual(plan?.entity?.type, .person)
    }
    func testAndroidStarredContactExcludesOrdinaryContact() {
        let plans = derive(contacts: [.init(displayName: "김민수", starred: true), .init(displayName: "스팸업체")]).plans
        XCTAssertEqual(plans.map { $0.entity?.name }, ["김민수"]); XCTAssertEqual(plans.first?.predicate, .associated)
    }
    func testAndroidFamilyPrefixAndBusinessExclusion() {
        XCTAssertEqual(PhoneContextDerivation.familyRole("우리엄마"), "엄마")
        XCTAssertEqual(PhoneContextDerivation.familyRole("큰이모"), "이모")
        XCTAssertNil(PhoneContextDerivation.familyRole("김철수")); XCTAssertNil(PhoneContextDerivation.familyRole("엄마손칼국수판교점"))
    }
    func testAndroidFourSlotNames() {
        for (hour, expected) in [(7,"아침"),(12,"점심"),(19,"저녁"),(23,"밤")] {
            XCTAssertEqual(PhoneContextDerivation.slotOf(startMS: event(hour: hour).startMS, timeZone: zone), expected)
        }
    }
    func testAndroidBoyfriendVariantsMatchSameRole() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("남친"), PhoneContextRoleLexicon.detectInName("남자친구"))
    }
    func testAndroidRoleCategoryPredicates() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("엄마")?.predicate, .family)
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("여친")?.predicate, .friend)
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("선생님")?.predicate, .associated)
    }
    func testAndroidShortPrefixOnlyForName() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("큰이모")?.canonical, "이모")
        XCTAssertNil(PhoneContextRoleLexicon.detectInName("엄마손칼국수판교점")); XCTAssertNil(PhoneContextRoleLexicon.detectInName("김철수"))
    }
    func testAndroidFindsRoleWithinSentence() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInText("지난번에 남친이랑 갔던곳이 어디였지?").map(\.canonical), ["남친"])
        XCTAssertTrue(PhoneContextRoleLexicon.detectInText("저녁 뭐 먹지").isEmpty)
    }
    func testAndroidMultipleSentenceRolesFollowDictionaryOrder() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInText("이모랑 엄마랑 같이 갔어").map(\.canonical), ["엄마","이모"])
    }
    func testAndroidAllAliasesAttachedToDerivedPerson() {
        XCTAssertEqual(derive(contacts: [.init(displayName: "어머니")]).plans.first?.entity?.aliases, ["엄마","어머니","어머님","모친"])
    }
    func testCategoryCapsAndCombinedOrder() {
        var events: [PhoneContextCalendarSample] = []
        for n in 0..<16 { events += Array(repeating: event("활동\(n)", place: "장소\(n)"), count: 3) }
        let contacts = Array(repeating: PhoneContextContactSample(displayName: "엄마", starred: true), count: 13) +
            (0..<20).map { PhoneContextContactSample(displayName: "지인\($0)", starred: true) }
        let plans = derive(events, contacts: contacts).plans
        XCTAssertEqual(plans.count, 46)
        XCTAssertEqual(plans.prefix(12).map(\.predicate), Array(repeating: .participatedIn, count: 12))
        XCTAssertEqual(plans[12..<20].map(\.predicate), Array(repeating: .oftenVisits, count: 8))
        XCTAssertEqual(plans[20].predicate, .prefersTime)
        XCTAssertEqual(plans[21..<31].map(\.predicate), Array(repeating: .family, count: 10))
        XCTAssertEqual(plans.suffix(15).map(\.predicate), Array(repeating: .associated, count: 15))
    }
    func testJunkNumericPunctuationAndLengthTitlesExcluded() {
        let invalid = ["제목 없는 일정", "새 일정", "일정", "미정", "TBD", "12345", "!@#$", "a", String(repeating: "가", count: 31), "𐐀𐐁"]
        for title in invalid {
            XCTAssertTrue(derive(Array(repeating: event(title), count: 3)).plans.isEmpty, title)
        }
        XCTAssertEqual(derive(Array(repeating: event(String(repeating: "가", count: 30)), count: 3)).plans.count, 1)
    }
    func testTitlesUseUTF16LengthRatherThanGraphemeCount() {
        XCTAssertEqual(derive(Array(repeating: event("가" + String(repeating: "😀", count: 14)), count: 3)).plans.count, 1)
        XCTAssertTrue(derive(Array(repeating: event("가" + String(repeating: "😀", count: 15)), count: 3)).plans.isEmpty)
    }
    func testCanonicalNameFrequencyAndFirstTieAreDeterministic() {
        let result = derive([event(" Yoga "), event("yoga"), event("yoga")])
        XCTAssertEqual(result.plans.first?.entity?.name, "yoga")
        let tie = derive([event("Yoga"), event("yoga"), event("YOGA")])
        XCTAssertEqual(tie.plans.first?.entity?.name, "Yoga")
    }
    func testEqualFrequencyGroupsPreserveEncounterOrder() {
        let plans = derive([event("요가"),event("수영"),event("수영"),event("요가"),event("수영"),event("요가")]).plans
        XCTAssertEqual(plans.filter { $0.predicate == .participatedIn }.map { $0.entity?.name }, ["요가","수영"])
    }
    func testMoreFrequentGroupPrecedesEarlierGroup() {
        let events = Array(repeating: event("요가"), count: 3) + Array(repeating: event("수영"), count: 4)
        XCTAssertEqual(derive(events).plans.filter { $0.predicate == .participatedIn }.map { $0.entity?.name }, ["수영","요가"])
    }
    func testHalfTimeThresholdIncludesTieAndUsesFirstEncounteredSlot() {
        let events = [19,19,19,8,8,8].enumerated().map { event("모임\($0.offset)", hour: $0.element) }
        let preference = derive(events).plans.first { $0.predicate == .prefersTime }
        XCTAssertEqual(preference?.value, "저녁"); XCTAssertEqual(preference!.confidence, 0.7, accuracy: 0.0001)
    }
    func testTimePreferenceNeedsSixTimedSamples() {
        XCTAssertFalse(derive(Array(repeating: event(), count: 5) + [event(allDay: true)]).plans.contains { $0.predicate == .prefersTime })
    }
    func testAllDayPlaceStillContributesAndPlaceMayContainDigits() {
        let plan = derive(Array(repeating: event(place: "123", allDay: true), count: 3)).plans.first
        XCTAssertEqual(plan?.predicate, .oftenVisits); XCTAssertEqual(plan?.entity?.name, "123")
    }
    func testRoleFirstMatchPreservesAndroidOverlapRatherThanLongestSuffix() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("큰아빠")?.canonical, "아빠")
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("외삼촌")?.canonical, "삼촌")
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("우리친한엄마"), nil)
        XCTAssertNotNil(PhoneContextRoleLexicon.detectInName("😀엄마")); XCTAssertNil(PhoneContextRoleLexicon.detectInName("😀😀엄마"))
    }
    func testTrimAndASCIIWhitespaceMatchKotlinBoundaries() {
        XCTAssertEqual(PhoneContextRoleLexicon.detectInName("\u{00a0} 우리 엄마 \t")?.canonical, "엄마")
        XCTAssertNil(PhoneContextRoleLexicon.detectInName("우리\u{00a0}\u{00a0}엄마"))
        XCTAssertEqual(PhoneContextText.trim("\u{0085}x\u{0085}"), "\u{0085}x\u{0085}")
    }
    func testDecomposedUnicodeIsNotSilentlyMergedWithAndroidDistinctName() {
        let composed = "가족", decomposed = composed.decomposedStringWithCanonicalMapping
        let plans = derive([event(composed),event(composed),event(decomposed)]).plans
        XCTAssertTrue(plans.isEmpty)
        XCTAssertNil(PhoneContextRoleLexicon.detectInName("엄마".decomposedStringWithCanonicalMapping))
    }
    func testConfidenceCapsAndSourceScopeMetadata() {
        let plans = derive(Array(repeating: event("수영", place: "체육관"), count: 12), contacts: [.init(displayName: "여친")]).plans
        XCTAssertEqual(plans[0].confidence, 0.85); XCTAssertEqual(plans[0].source, .calendar)
        XCTAssertEqual(plans[2].confidence, 0.8); XCTAssertEqual(plans[3].scope, .longTerm)
        XCTAssertEqual(plans[3].source, .contact); XCTAssertNil(plans[3].expiresMS)
    }
    func testTimeZoneAndSlotBoundaries() {
        for (hour, name) in [(4,"밤"),(5,"아침"),(10,"아침"),(11,"점심"),(16,"점심"),(17,"저녁"),(20,"저녁"),(21,"밤")] {
            XCTAssertEqual(PhoneContextDerivation.slotOf(startMS: event(hour: hour).startMS, timeZone: zone), name)
        }
        XCTAssertEqual(PhoneContextDerivation.slotOf(startMS: event(hour: 5).startMS, timeZone: TimeZone(secondsFromGMT: 0)!), "저녁")
    }
    func testScanCountsEmptyResultAndSaturatingExpiry() {
        let result = derive([event("x")], contacts: [.init(displayName: "모르는 사람")])
        XCTAssertTrue(result.plans.isEmpty); XCTAssertEqual(result.calendarEventsScanned, 1); XCTAssertEqual(result.contactsScanned, 1)
        let overflow = PhoneContextDerivation.derive(events: Array(repeating: event(), count: 3), contacts: [], nowMS: .max, timeZone: zone)
        XCTAssertEqual(overflow.plans.first?.expiresMS, .max)
    }
    func testPlanEncodingContainsOnlyDerivedFieldsAndNoRawPhoneSample() throws {
        let plan = derive(contacts: [.init(displayName: "우리 엄마")]).plans[0]
        let bytes = try JSONEncoder().encode(plan)
        XCTAssertEqual(try JSONDecoder().decode(PhoneContextRelationPlan.self, from: bytes), plan)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(object["phoneNumber"]); XCTAssertNil(object["startMS"]); XCTAssertNil(object["calendarBody"])
    }
}
