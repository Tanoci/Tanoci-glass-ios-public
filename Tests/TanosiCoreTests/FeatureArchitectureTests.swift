import XCTest
@testable import TanosiCore

final class FeatureArchitectureTests: XCTestCase {
    func testFeatureNavigationReturnsEachDetailToHome() {
        var navigation = AppNavigation()
        for feature in AppFeature.homeCards {
            navigation.open(feature)
            XCTAssertEqual(navigation.current, feature)
            XCTAssertEqual(navigation.current.primaryTab, .home)
            navigation.back()
            XCTAssertEqual(navigation.current, .home)
        }
        navigation.open(.settings)
        navigation.back()
        XCTAssertEqual(navigation.current, .settings)
        XCTAssertEqual(AppFeature.primaryTabs, [.home, .conversation, .settings])
    }
    func testFeaturePreferencesRoundTripPreservesSelections() throws {
        var preferences = FeaturePreferences()
        preferences.partnerLanguage = .taiwaneseMandarin
        preferences.speakTranslation = false
        preferences.travelMode = .transit
        preferences.meetingKind = .voiceMemo
        preferences.keepMeetingAudio = false
        preferences.broadcastPrivacy = .allFaces
        XCTAssertEqual(try JSONDecoder().decode(FeaturePreferences.self, from: JSONEncoder().encode(preferences)), preferences)
        XCTAssertEqual(preferences.partnerLanguage.providerCode, "zh")
        XCTAssertNotEqual(preferences.partnerLanguage.label, PartnerLanguage.chinese.label)
    }
    func testTranslationLanguageMenuUsesOneChineseOptionAndKeepsVietnamese() {
        XCTAssertTrue(PartnerLanguage.allCases.contains(.chinese))
        XCTAssertFalse(PartnerLanguage.allCases.contains(.taiwaneseMandarin))
        XCTAssertTrue(PartnerLanguage.allCases.contains(.vietnamese))
        XCTAssertFalse(PartnerLanguage.allCases.contains(.thai))
        XCTAssertTrue(PartnerLanguage.allCases.contains(.indonesian))
        XCTAssertEqual(PartnerLanguage.thai.providerCode, "th")
        XCTAssertEqual(PartnerLanguage.indonesian.providerCode, "id")
    }
    func testAddedPartnerLanguagesFollowAndroidOrderAndHideUnverifiedOnes() {
        let added: [PartnerLanguage] = [.arabic, .turkish, .hindi, .malay, .norwegian, .swedish, .danish, .finnish, .icelandic, .czech, .filipino]
        XCTAssertEqual(Array(PartnerLanguage.allCases.suffix(added.count)), added)
        XCTAssertEqual(PartnerLanguage.allCases.count, 23)
        XCTAssertEqual(PartnerLanguage.unverifiedCases, [.dutch, .urdu, .hebrew])
        XCTAssertTrue(PartnerLanguage.unverifiedCases.allSatisfy { !PartnerLanguage.allCases.contains($0) })
        let codes = (added + PartnerLanguage.unverifiedCases).map(\.providerCode)
        XCTAssertEqual(codes, ["ar", "tr", "hi", "ms", "nb", "sv", "da", "fi", "is", "cs", "fil", "nl", "ur", "he"])
        XCTAssertTrue(codes.allSatisfy(TranslationConfiguration.audioLanguages.contains))
        XCTAssertEqual(PartnerLanguage.hebrew.label, "히브리어")
    }
    @MainActor func testFeatureConflictingAcquisitionDoesNotReserveOtherResources() async throws {
        let owner = ActivityCoordinator()
        let voice = try owner.acquire(.conversation, resources: [.microphone])
        XCTAssertThrowsError(try owner.acquire(.live, resources: [.microphone, .camera])) { error in
            XCTAssertEqual(error as? ActivityFailure, .busy(.conversation))
        }
        let camera = try owner.acquire(.camera, resources: [.camera])
        XCTAssertTrue(owner.owns(voice)); XCTAssertTrue(owner.owns(camera))
    }
    @MainActor func testFeatureStaleReleaseCannotEndReplacement() async throws {
        let owner = ActivityCoordinator()
        let first = try owner.acquire(.translation, resources: [.microphone, .speaker])
        owner.release(first)
        let next = try owner.acquire(.records, resources: [.microphone])
        owner.release(first)
        XCTAssertTrue(owner.owns(next)); XCTAssertFalse(owner.owns(first))
        XCTAssertThrowsError(try owner.acquire(.conversation, resources: [.microphone]))
    }
    @MainActor func testFeatureIndependentResourcesReleaseSeparately() async throws {
        let owner = ActivityCoordinator()
        let text = try owner.acquire(.camera, resources: [.textRecognition])
        let voice = try owner.acquire(.records, resources: [.microphone])
        owner.release(text)
        XCTAssertTrue(owner.owns(voice))
        XCTAssertThrowsError(try owner.acquire(.live, resources: []))
    }
    @MainActor func testGlassesMediaAvailabilityTracksLeaseRetirement() throws {
        let activities = ActivityCoordinator()
        XCTAssertTrue(activities.isAvailable(.glassesMedia))
        let lease = try activities.acquire(.translation, resources: [.glassesMedia])
        XCTAssertFalse(activities.isAvailable(.glassesMedia))
        activities.release(lease)
        XCTAssertTrue(activities.isAvailable(.glassesMedia))
    }
    func testFeatureKakaoQueryCannotInjectHostQueryOrFragment() throws {
        let url = try NavigationLinks.kakaoSearch("서울/../../x?next=https://example.org#fragment")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "map.kakao.com")
        XCTAssertNil(url.query); XCTAssertNil(url.fragment)
        XCTAssertTrue(url.absoluteString.contains("%2F"))
        XCTAssertTrue(url.absoluteString.contains("%3F"))
    }
    func testFeatureKakaoRejectsEmptyControlAndOversizedInput() {
        for input in ["  ", "서울\n역", String(repeating: "가", count: 241)] {
            XCTAssertThrowsError(try NavigationLinks.kakaoSearch(input))
        }
    }
    func testFeatureUnwiredSearchFailsExplicitlyInsteadOfReturningFakeResults() async {
        do {
            _ = try await UnavailablePlaceSearch().search(query: "서울역", mode: .walk)
            XCTFail("Unwired service must not report successful search")
        } catch { XCTAssertEqual(error as? FeatureServiceError, .notIntegrated(.navigation)) }
        do {
            _ = try await UnavailablePlaceSearch().search(query: "  ", mode: .walk)
            XCTFail("Empty input must fail validation")
        } catch { XCTAssertEqual(error as? FeatureServiceError, .invalidInput) }
    }
}
