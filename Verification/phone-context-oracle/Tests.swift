import XCTest
@testable import TanosiCore

final class AndroidPhoneContextOracleTests: XCTestCase {
    struct Event: Decodable { let title: String, startMS: Int64, allDay: Bool, location: String? }
    struct Contact: Decodable { let displayName: String, starred: Bool }
    struct Case: Decodable {
        let name: String, nowMS: Int64, zone: String
        let events: [Event], contacts: [Contact], plans: [PhoneContextRelationPlan]
    }
    func testExactAndroidJVMOutputsFor175Cases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "cases", withExtension: "json"))
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        XCTAssertEqual(cases.count, 175)
        for fixture in cases {
            let zone = try XCTUnwrap(TimeZone(identifier: fixture.zone))
            let actual = PhoneContextDerivation.derive(events: fixture.events.map { .init(title: $0.title, startMS: $0.startMS, allDay: $0.allDay, location: $0.location) },
                contacts: fixture.contacts.map { .init(displayName: $0.displayName, starred: $0.starred) }, nowMS: fixture.nowMS, timeZone: zone)
            XCTAssertEqual(actual.plans, fixture.plans, fixture.name)
            XCTAssertEqual(actual.calendarEventsScanned, fixture.events.count, fixture.name)
            XCTAssertEqual(actual.contactsScanned, fixture.contacts.count, fixture.name)
        }
    }
}
