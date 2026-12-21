import XCTest
import UserNotifications
import TanosiCore
@testable import BackgroundNotificationBridge

@MainActor final class BackgroundNotificationBridgeTests:XCTestCase {
    private func wait(_ condition:()->Bool) async {
        for _ in 0..<500 {if condition(){return};try? await Task.sleep(nanoseconds:1_000_000)}
        XCTFail("Notification bridge checkpoint missing")
    }
    func testActualCategoryFactoryAndDelegateKeepWalkingAndVoiceOwnersSeparate() async throws {
        let center=UNUserNotificationCenter.current(),controls=ConversationBackgroundNotifications.shared
        center.categories=[UNNotificationCategory(identifier:"existing.other",actions:[],intentIdentifiers:[],options:[])]
        let stale=UNNotificationRequest(identifier:ConversationBackgroundNotifications.prefix+"retired",content:UNMutableNotificationContent(),trigger:nil)
        center.pending=[stale];center.delivered=[stale]
        let owner=UUID();var stopped:[UUID]=[],opened:[UUID]=[]
        controls.onStop={stopped.append($0)};controls.onOpen={opened.append($0)}
        controls.bind(owner);controls.setBackground(true)
        await wait{center.added.count==1}
        XCTAssertFalse(center.authorizedBeforeCategories)
        XCTAssertEqual(Set(center.categories.map(\.identifier)),["existing.other","tanoci.walking.controls",ConversationBackgroundNotifications.category])
        XCTAssertFalse(center.pending.contains{$0.identifier==stale.identifier})
        XCTAssertFalse(center.delivered.contains{$0.identifier==stale.identifier})
        let request=try XCTUnwrap(center.added.first),delegate=try XCTUnwrap(center.delegate)
        XCTAssertEqual(request.content.title,"타노시 AI 대화");XCTAssertEqual(request.content.body,ConversationBackgroundNotifications.body)
        XCTAssertEqual(request.content.categoryIdentifier,ConversationBackgroundNotifications.category)
        XCTAssertEqual(request.content.threadIdentifier,ConversationBackgroundNotifications.category)
        let category=try XCTUnwrap(center.categories.first{$0.identifier==ConversationBackgroundNotifications.category})
        XCTAssertEqual(category.actions.map(\.identifier),[ConversationBackgroundNotifications.stopAction])
        await delegate.userNotificationCenter(center,didReceive:UNNotificationResponse(request:request,action:UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(opened,[owner]);XCTAssertTrue(stopped.isEmpty)

        let walking=WalkingGuidanceSession();WalkingNotifications.shared.bind(walking);WalkingNotifications.shared.setBackground(true)
        await wait{center.added.contains{$0.content.categoryIdentifier=="tanoci.walking.controls"}}
        let walkingRequest=try XCTUnwrap(center.added.first{$0.content.categoryIdentifier=="tanoci.walking.controls"})
        await delegate.userNotificationCenter(center,didReceive:UNNotificationResponse(request:request,action:ConversationBackgroundNotifications.stopAction))
        XCTAssertEqual(stopped,[owner]);XCTAssertTrue(walking.controls.isEmpty);XCTAssertEqual(walking.phase,.running)
        XCTAssertTrue(center.delivered.contains{$0.identifier==walkingRequest.identifier})
        let replacement=UUID();controls.bind(replacement);await wait{center.added.filter{$0.content.categoryIdentifier==ConversationBackgroundNotifications.category}.count==2}
        await delegate.userNotificationCenter(center,didReceive:UNNotificationResponse(request:request,action:ConversationBackgroundNotifications.stopAction))
        XCTAssertEqual(stopped,[owner]);XCTAssertEqual(controls.owner,replacement)
        await delegate.userNotificationCenter(center,didReceive:UNNotificationResponse(request:walkingRequest,action:WalkingControlAction.stop.rawValue))
        XCTAssertEqual(walking.controls,["stop"]);XCTAssertEqual(controls.owner,replacement)
        let presentation=await delegate.userNotificationCenter(center,willPresent:UNNotification(request:request))
        XCTAssertTrue(presentation.isEmpty)
        controls.bind(nil);WalkingNotifications.shared.setBackground(false)
    }
}
