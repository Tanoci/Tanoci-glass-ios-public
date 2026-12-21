import XCTest
@testable import TanosiCore

/// Deliberately non-cryptographic test codec. Production authenticated encryption is host supplied.
private enum PhoneContextTestCodec {
    static let marker = Data("TEST-CODEC-NOT-ENCRYPTION:".utf8)
    static func seal(_ data: Data, _ creating: Bool) throws -> Data { marker + Data(data.map { $0 ^ 0x5a }) }
    static func open(_ bytes: Data) throws -> Data {
        guard bytes.starts(with: marker) else { throw PhoneContextStoreError.corrupt }
        return Data(bytes.dropFirst(marker.count).map { $0 ^ 0x5a })
    }
}
final class PhoneContextStoreTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("context-store-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func store(_ root: URL) -> PhoneContextStore {
        .init(root: root, seal: { try PhoneContextTestCodec.seal($0, $1) }, open: { try PhoneContextTestCodec.open($0) })
    }
    private func plan(_ name: String = "엄마") -> PhoneContextRelationPlan {
        .init(predicate: .family, entity: .init(type: .person, name: name, importance: 0.9, aliases: ["엄마","어머니"]),
              value: "엄마", confidence: 0.85, observedText: "연락처 호칭 확인", source: .contact, scope: .longTerm)
    }
    private func file(_ root: URL) -> URL { root.appendingPathComponent("phone-context-v1.enc") }
    private func rejected(_ operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("Invalid operation was accepted") } catch {}
    }
    private func mutate(_ root: URL, _ change: (inout [String: Any]) -> Void) throws {
        var graph = try XCTUnwrap(JSONSerialization.jsonObject(with: PhoneContextTestCodec.open(Data(contentsOf: file(root)))) as? [String: Any])
        change(&graph)
        try PhoneContextTestCodec.seal(JSONSerialization.data(withJSONObject: graph), false).write(to: file(root))
    }
    func testEmptyStoreAndEmptyApplyDoNotCreateDataFile() async throws {
        let root = try directory(), subject = store(root)
        let count = try await subject.activeCount(), applied = try await subject.apply([], nowMS: 100)
        XCTAssertEqual(count, 0); XCTAssertEqual(applied, 0); XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path))
    }
    func testPersistAndReopenRetainsDerivedRelation() async throws {
        let root = try directory(); let written = try await store(root).apply([plan()], nowMS: 100)
        let rows = try await store(root).usableRelations(nowMS: 100)
        XCTAssertEqual(written, 1); XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].plan, plan())
        XCTAssertEqual(rows[0].updates, 1); XCTAssertEqual(rows[0].firstObservedMS, 100)
    }
    func testFileUsesSuppliedCodecAndNeverPlaintextFallback() async throws {
        let root = try directory(); _ = try await store(root).apply([plan("우리엄마")], nowMS: 100)
        let bytes = try Data(contentsOf: file(root))
        XCTAssertTrue(bytes.starts(with: PhoneContextTestCodec.marker)); XCTAssertNil(bytes.range(of: Data("우리엄마".utf8)))
        let failing = PhoneContextStore(root: root, seal: { _,_ in throw PhoneContextStoreError.unavailable }, open: { _ in throw PhoneContextStoreError.unavailable })
        await rejected { _ = try await failing.activeCount() }; XCTAssertEqual(try Data(contentsOf: file(root)), bytes)
    }
    func testRepeatedPlanReinforcesSameRelationWithAndroidFormula() async throws {
        let root = try directory(), subject = store(root)
        _ = try await subject.apply([plan()], nowMS: 100)
        let id = try await subject.usableRelations(nowMS: 100)[0].id
        _ = try await subject.apply([plan()], nowMS: 200)
        let rows = try await subject.usableRelations(nowMS: 200)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].id, id); XCTAssertEqual(rows[0].updates, 2)
        XCTAssertEqual(rows[0].confidence, 0.894625, accuracy: 0.00000001)
        XCTAssertEqual(rows[0].firstObservedMS, 100); XCTAssertEqual(rows[0].lastObservedMS, 200)
    }
    func testRepeatedPlanWithinBatchCountsEachEvidenceAndReinforcement() async throws {
        let root = try directory(), subject = store(root)
        let written = try await subject.apply([plan(),plan()], nowMS: 100)
        let rows = try await subject.usableRelations(nowMS: 100)
        XCTAssertEqual(written, 2); XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].updates, 2)
    }
    func testNormalizationMergesCompatibilityCaseWhitespaceAndAliases() async throws {
        let root = try directory(), subject = store(root)
        _ = try await subject.apply([plan("ＭＯＭ  HOME")], nowMS: 100)
        _ = try await subject.apply([plan("mom\thome")], nowMS: 200)
        let rows = try await subject.relations(matching: "mom home", nowMS: 200)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows[0].updates, 2); XCTAssertEqual(rows[0].plan.entity?.name, "ＭＯＭ  HOME")
        let aliases = try await subject.relations(matching: "어머니", nowMS: 200)
        XCTAssertEqual(aliases.map(\.id), rows.map(\.id))
    }
    func testDifferentPeopleStaySeparateEvenWithSameRole() async throws {
        let root = try directory(), subject = store(root)
        _ = try await subject.apply([plan("엄마"),plan("우리엄마")], nowMS: 100)
        let count = try await subject.activeCount(); XCTAssertEqual(count, 2)
    }
    func testExpiryExcludesFromQueryWithoutChangingStoredCount() async throws {
        let root = try directory(), subject = store(root)
        let activity = PhoneContextRelationPlan(predicate: .participatedIn, entity: .init(type: .activity, name: "요가", importance: 0.6), confidence: 0.65,
            observedText: "요가 3회", source: .calendar, expiresMS: 200)
        _ = try await subject.apply([activity], nowMS: 100)
        let before = try await subject.usableRelations(nowMS: 199), expired = try await subject.usableRelations(nowMS: 200), count = try await subject.activeCount()
        XCTAssertEqual(before.count, 1); XCTAssertTrue(expired.isEmpty); XCTAssertEqual(count, 1)
    }
    func testClockRollbackDoesNotReplaceLastObservationOrCorruptReload() async throws {
        let root = try directory(), subject = store(root)
        _ = try await subject.apply([plan()], nowMS: 200); _ = try await subject.apply([plan()], nowMS: 100)
        let rows = try await store(root).usableRelations(nowMS: 200), future = try await subject.usableRelations(nowMS: 199)
        XCTAssertEqual(rows[0].lastObservedMS, 200); XCTAssertEqual(rows[0].planObservedMS, 100); XCTAssertTrue(future.isEmpty)
    }
    func testBatchValidationIsAtomicAndPreservesExistingData() async throws {
        let root = try directory(), subject = store(root); _ = try await subject.apply([plan()], nowMS: 100)
        let before = try Data(contentsOf: file(root))
        await rejected { _ = try await subject.apply([self.plan("새엄마"),self.plan("")], nowMS: 200) }
        XCTAssertEqual(try Data(contentsOf: file(root)), before)
    }
    func testMoreThan50PlansRejectedBeforeWrite() async throws {
        let root = try directory(), subject = store(root)
        await rejected { _ = try await subject.apply(Array(repeating: self.plan(), count: 51), nowMS: 100) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path))
    }
    func testInvalidMetadataCannotEnterStore() async throws {
        let root = try directory(), subject = store(root)
        let invalid = PhoneContextRelationPlan(predicate: .family, entity: .init(type: .place, name: "엄마", importance: 0.9), value: "엄마",
            confidence: .nan, observedText: "관계", source: .calendar)
        await rejected { _ = try await subject.apply([invalid], nowMS: 100) }
        await rejected { _ = try await subject.apply([self.plan("bad\0name")], nowMS: 100) }
    }
    func testFailedSealLeavesPreviousFileUnchanged() async throws {
        let root = try directory(); _ = try await store(root).apply([plan()], nowMS: 100)
        let before = try Data(contentsOf: file(root))
        let broken = PhoneContextStore(root: root, seal: { _,_ in throw PhoneContextStoreError.unavailable }, open: { try PhoneContextTestCodec.open($0) })
        await rejected { _ = try await broken.apply([self.plan("우리엄마")], nowMS: 200) }
        XCTAssertEqual(try Data(contentsOf: file(root)), before)
    }
    func testOversizedCipherOutputDoesNotCreateFile() async throws {
        let root = try directory()
        let subject = PhoneContextStore(root: root, seal: { _,_ in Data(repeating: 1, count: PhoneContextStore.maximumBytes + 129) }, open: { $0 })
        await rejected { _ = try await subject.apply([self.plan()], nowMS: 100) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path))
    }
    func testCorruptFileIsNotReplacedByEmptyGraph() async throws {
        let root = try directory(), bytes = Data("bad-data".utf8)
        try bytes.write(to: file(root)); let subject = store(root)
        await rejected { _ = try await subject.activeCount() }
        await rejected { _ = try await subject.apply([self.plan()], nowMS: 100) }
        XCTAssertEqual(try Data(contentsOf: file(root)), bytes)
    }
    func testSchemaVersionTamperingRejected() async throws {
        let root = try directory(), subject = store(root); _ = try await subject.apply([plan()], nowMS: 100)
        try mutate(root) { $0["version"] = 2 }
        await rejected { _ = try await subject.activeCount() }
    }
    func testDuplicateRelationshipIDsRejected() async throws {
        let root = try directory(), subject = store(root); _ = try await subject.apply([plan()], nowMS: 100)
        try mutate(root) { value in let rows = value["relations"] as! [[String: Any]]; value["relations"] = rows + rows }
        await rejected { _ = try await subject.activeCount() }
    }
    func testOrphanEvidenceRejected() async throws {
        let root = try directory(), subject = store(root); _ = try await subject.apply([plan()], nowMS: 100)
        try mutate(root) { value in var rows = value["evidence"] as! [[String: Any]]; rows[0]["relation"] = UUID().uuidString; value["evidence"] = rows }
        await rejected { _ = try await subject.activeCount() }
    }
    func testClearCanRemoveCorruptOwnFileAndPreservesUnrelatedFiles() async throws {
        let root = try directory(), other = root.appendingPathComponent("memo.enc")
        try Data([1]).write(to: file(root)); try Data([2]).write(to: other)
        let subject = store(root); try await subject.clear()
        let count = try await subject.activeCount(); XCTAssertEqual(count, 0); XCTAssertEqual(try Data(contentsOf: other), Data([2]))
        try await subject.clear()
    }
    func testRootSymlinkRejectedWithoutTouchingTarget() async throws {
        let parent = try directory(), target = try directory(), link = parent.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let subject = store(link)
        await rejected { _ = try await subject.apply([self.plan()], nowMS: 100) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(target).path))
    }
    func testFileSymlinkRejectedForReadWriteAndDelete() async throws {
        let root = try directory(), other = root.appendingPathComponent("outside.enc")
        try Data([1,2,3]).write(to: other); try FileManager.default.createSymbolicLink(at: file(root), withDestinationURL: other)
        let subject = store(root)
        await rejected { _ = try await subject.activeCount() }; await rejected { _ = try await subject.apply([self.plan()], nowMS: 100) }
        await rejected { try await subject.clear() }; XCTAssertEqual(try Data(contentsOf: other), Data([1,2,3]))
    }
    func testDirectoryAtDataPathIsNeverRecursivelyRemoved() async throws {
        let root = try directory(); try FileManager.default.createDirectory(at: file(root), withIntermediateDirectories: false)
        let child = file(root).appendingPathComponent("keep"); try Data([7]).write(to: child)
        await rejected { try await self.store(root).clear() }; XCTAssertEqual(try Data(contentsOf: child), Data([7]))
    }
    func testConcurrentBatchesSerializeWithoutLostUpdates() async throws {
        let root = try directory(), subject = store(root), first = plan(), second = plan("우리엄마")
        async let a = subject.apply([first], nowMS: 100)
        async let b = subject.apply([second], nowMS: 100)
        let counts = try await [a,b]; XCTAssertEqual(counts, [1,1])
        let count = try await subject.activeCount(); XCTAssertEqual(count, 2)
    }
    func testAlreadyCancelledTaskCannotWrite() async throws {
        let root = try directory(), subject = store(root), item = plan()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await subject.apply([item], nowMS: 100)
        }
        await rejected { _ = try await task.value }; XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path))
    }
}
