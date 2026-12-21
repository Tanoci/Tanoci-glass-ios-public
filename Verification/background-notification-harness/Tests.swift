import XCTest
@testable import BackgroundNotificationHarness

@MainActor final class BackgroundNotificationTests: XCTestCase {
    enum Failure: Error { case rejected }
    @MainActor final class Rig {
        var authorizations = 0, allowed = true, holdAuthorization = false, holdPosts = false, failPost = false
        var authorization: CheckedContinuation<Bool, Never>?
        var pending: [String: CheckedContinuation<Void, Never>] = [:]
        var posts: [String] = [], removed: [String] = [], stopped: [UUID] = [], opened: [UUID] = [], unavailable: [UUID] = []
        lazy var controller: ConversationBackgroundNotifications = {
            let result = ConversationBackgroundNotifications(authorize: { [unowned self] in
                authorizations += 1
                if holdAuthorization { return await withCheckedContinuation { authorization = $0 } }
                return allowed
            }, post: { [unowned self] id in
                posts.append(id)
                if holdPosts { await withCheckedContinuation { pending[id] = $0 } }
                if failPost { throw Failure.rejected }
            }, remove: { [unowned self] in removed += $0 })
            result.onStop = { [unowned self] in stopped.append($0) }
            result.onOpen = { [unowned self] in opened.append($0) }
            result.onUnavailable = { [unowned self] in unavailable.append($0) }
            return result
        }()
        func release(_ id: String) { pending.removeValue(forKey: id)?.resume() }
    }
    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 { if condition() { return }; try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTFail("Missing notification checkpoint", file: file, line: line)
    }
    private func ticks() async { for _ in 0..<20 { await Task.yield() } }
    func testNoOwnerCannotRequestPermissionOrPost() async {
        let r=Rig();r.controller.setBackground(true);r.controller.bind(nil);await ticks()
        XCTAssertEqual(r.authorizations,0);XCTAssertTrue(r.posts.isEmpty)
    }
    func testForegroundBindAuthorizesButOnlyBackgroundPostsOnce() async throws {
        let r=Rig(),owner=UUID();r.controller.bind(owner);await wait{r.authorizations==1};await ticks()
        XCTAssertTrue(r.posts.isEmpty);r.controller.setBackground(true);await wait{r.posts.count==1}
        r.controller.setBackground(true);r.controller.bind(owner);await ticks()
        XCTAssertEqual(r.posts.count,1);XCTAssertEqual(r.authorizations,1)
        XCTAssertTrue(try XCTUnwrap(r.posts.first).hasPrefix(ConversationBackgroundNotifications.prefix+owner.uuidString+"."))
        r.controller.bind(nil)
    }
    func testDeniedPermissionKeepsStopOwnerWithoutPosting() async {
        let r=Rig(),owner=UUID();r.allowed=false;r.controller.bind(owner);r.controller.setBackground(true)
        await wait{r.unavailable==[owner]};XCTAssertTrue(r.posts.isEmpty);XCTAssertEqual(r.controller.owner,owner)
        r.controller.setBackground(true);await ticks();XCTAssertEqual(r.authorizations,1);r.controller.bind(nil)
    }
    func testRetiredAuthorizationCannotPostOrWarnForReplacement() async {
        let r=Rig();r.holdAuthorization=true;r.controller.bind(UUID());await wait{r.authorization != nil}
        let old=r.authorization;r.authorization=nil;r.controller.bind(nil);r.controller.setBackground(true)
        old?.resume(returning:true);await ticks();XCTAssertTrue(r.posts.isEmpty);XCTAssertTrue(r.unavailable.isEmpty)
    }
    func testCurrentStopClearsOwnerBeforeCallbackAndDuplicateIsHarmless() async throws {
        let r=Rig(),owner=UUID();r.controller.bind(owner);r.controller.setBackground(true);await wait{r.posts.count==1}
        let id=try XCTUnwrap(r.posts.first)
        r.controller.onStop={id in XCTAssertNil(r.controller.owner);r.stopped.append(id)}
        XCTAssertTrue(r.controller.handle(requestID:id,action:ConversationBackgroundNotifications.stopAction,defaultAction:"open"))
        _ = r.controller.handle(requestID:id,action:ConversationBackgroundNotifications.stopAction,defaultAction:"open")
        XCTAssertEqual(r.stopped,[owner]);XCTAssertTrue(r.removed.contains(id))
    }
    func testOldNotificationCannotStopNewOwner() async throws {
        let r=Rig();r.controller.bind(UUID());r.controller.setBackground(true);await wait{r.posts.count==1}
        let old=try XCTUnwrap(r.posts.first),owner=UUID();r.controller.bind(owner);await wait{r.posts.count==2}
        _ = r.controller.handle(requestID:old,action:ConversationBackgroundNotifications.stopAction,defaultAction:"open")
        XCTAssertTrue(r.stopped.isEmpty);XCTAssertEqual(r.controller.owner,owner);r.controller.bind(nil)
    }
    func testDefaultActionOpensOnlyCurrentOwnerAndUnknownActionDoesNothing() async throws {
        let r=Rig(),owner=UUID();r.controller.bind(owner);r.controller.setBackground(true);await wait{r.posts.count==1}
        let id=try XCTUnwrap(r.posts.first)
        _ = r.controller.handle(requestID:id,action:"open",defaultAction:"open")
        _ = r.controller.handle(requestID:id,action:"unknown",defaultAction:"open")
        XCTAssertEqual(r.opened,[owner]);XCTAssertTrue(r.stopped.isEmpty);XCTAssertEqual(r.controller.owner,owner);r.controller.bind(nil)
    }
    func testUnrelatedNotificationIsNotConsumed() async {
        let r=Rig();XCTAssertFalse(r.controller.handle(requestID:"tanoci.walking.session.other",action:"stop",defaultAction:"open"))
        XCTAssertTrue(r.removed.isEmpty)
    }
    func testLatePostAfterForegroundIsRemoved() async throws {
        let r=Rig();r.holdPosts=true;r.controller.bind(UUID());r.controller.setBackground(true);await wait{r.pending.count==1}
        let id=try XCTUnwrap(r.posts.first);r.controller.setBackground(false);r.release(id);await ticks()
        XCTAssertGreaterThanOrEqual(r.removed.filter{$0==id}.count,2);XCTAssertTrue(r.unavailable.isEmpty);r.controller.bind(nil)
    }
    func testRapidForegroundBackgroundUsesNewIDAndOldCompletionCannotRemoveIt() async throws {
        let r=Rig();r.holdPosts=true;r.controller.bind(UUID());r.controller.setBackground(true);await wait{r.pending.count==1}
        let old=try XCTUnwrap(r.posts.first);r.controller.setBackground(false);r.controller.setBackground(true);await wait{r.posts.count==2}
        let fresh=try XCTUnwrap(r.posts.last);XCTAssertNotEqual(old,fresh)
        r.release(fresh);await ticks();r.release(old);await ticks();XCTAssertFalse(r.removed.contains(fresh))
        _ = r.controller.handle(requestID:fresh,action:ConversationBackgroundNotifications.stopAction,defaultAction:"open")
        XCTAssertEqual(r.stopped.count,1)
    }
    func testStopWhilePostingRemovesLateDeliveredAlert() async throws {
        let r=Rig(),owner=UUID();r.holdPosts=true;r.controller.bind(owner);r.controller.setBackground(true);await wait{r.pending.count==1}
        let id=try XCTUnwrap(r.posts.first)
        _ = r.controller.handle(requestID:id,action:ConversationBackgroundNotifications.stopAction,defaultAction:"open")
        r.release(id);await ticks();XCTAssertNil(r.controller.owner);XCTAssertEqual(r.stopped,[owner]);XCTAssertTrue(r.removed.contains(id))
    }
    func testPostFailureReportsOnlyCurrentOwnerAndDoesNotLoop() async {
        let r=Rig(),owner=UUID();r.failPost=true;r.controller.bind(owner);r.controller.setBackground(true)
        await wait{r.unavailable==[owner]};await ticks();XCTAssertEqual(r.posts.count,1);XCTAssertEqual(r.controller.owner,owner);r.controller.bind(nil)
    }
    func testLateFailedPostDoesNotWarnOrClearNewOwnersNotification() async throws {
        let r=Rig();r.holdPosts=true;r.controller.bind(UUID());r.controller.setBackground(true);await wait{r.pending.count==1}
        let old=try XCTUnwrap(r.posts.first),owner=UUID();r.controller.bind(owner);await wait{r.pending.count==2}
        let current=try XCTUnwrap(r.posts.last);r.failPost=true;r.release(old);await ticks();XCTAssertTrue(r.unavailable.isEmpty)
        r.failPost=false;r.release(current);await ticks();XCTAssertFalse(r.removed.contains(current));XCTAssertEqual(r.controller.owner,owner);r.controller.bind(nil)
    }
    func testStartupCleanupPreservesCurrentIDAndOtherNotificationNamespaces() async throws {
        let r=Rig();r.controller.bind(UUID());r.controller.setBackground(true);await wait{r.posts.count==1}
        let current=try XCTUnwrap(r.posts.first),stale=ConversationBackgroundNotifications.prefix+UUID().uuidString
        r.controller.removeStale([current,stale,"other.app.notice"])
        XCTAssertTrue(r.removed.contains(stale));XCTAssertFalse(r.removed.contains(current));XCTAssertFalse(r.removed.contains("other.app.notice"));r.controller.bind(nil)
    }
}
