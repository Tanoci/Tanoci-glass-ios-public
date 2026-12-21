import Foundation

public enum PhoneContextStoreError: Error { case invalid, corrupt, limit, unsafePath, unavailable }
public struct PhoneContextStoredRelation: Codable, Equatable, Sendable {
    public let id: UUID, firstObservedMS: Int64
    public private(set) var plan: PhoneContextRelationPlan, lastObservedMS: Int64, planObservedMS: Int64, confidence: Double, updates: Int
    fileprivate init(plan: PhoneContextRelationPlan, nowMS: Int64) {
        id = UUID(); self.plan = plan; firstObservedMS = nowMS; lastObservedMS = nowMS; planObservedMS = nowMS; confidence = plan.confidence; updates = 1
    }
    fileprivate mutating func reinforce(_ incoming: PhoneContextRelationPlan, nowMS: Int64) {
        var entity = incoming.entity
        if let prior = plan.entity, let next = incoming.entity {
            var aliases = prior.aliases, keys = Set(aliases.map(PhoneContextStore.normalize))
            for alias in next.aliases where keys.insert(PhoneContextStore.normalize(alias)).inserted { aliases.append(alias) }
            entity = .init(type: prior.type, name: prior.name, importance: max(prior.importance, next.importance), aliases: aliases)
        }
        plan = .init(predicate: incoming.predicate, entity: entity, value: incoming.value, confidence: incoming.confidence,
            observedText: incoming.observedText, source: incoming.source, scope: incoming.scope, expiresMS: incoming.expiresMS ?? plan.expiresMS)
        confidence = min(0.99, min(0.99, confidence) + (1 - min(0.99, confidence)) * incoming.confidence * 0.35)
        lastObservedMS = max(lastObservedMS, nowMS); planObservedMS = nowMS; updates += 1
    }
}
private struct PhoneContextStoredEvidence: Codable {
    let id: UUID, relation: UUID, observedText: String, observedMS: Int64, confidence: Double
}
private struct PhoneContextGraph: Codable {
    var version = 1, user = "사용자"
    var relations: [PhoneContextStoredRelation] = []
    var evidence: [PhoneContextStoredEvidence] = []
}

/// The phone-bootstrap subset of the local graph, separate from user-authored memo storage.
/// Host supplies authenticated encryption. No plaintext fallback, network or automatic ingestion.
public actor PhoneContextStore {
    public static let maximumBytes = 8 * 1024 * 1024
    private let root: URL, seal: @Sendable (Data, Bool) throws -> Data, open: @Sendable (Data) throws -> Data
    private let files = FileManager.default
    private var file: URL { root.appendingPathComponent("phone-context-v1.enc") }
    public init(root: URL, seal: @escaping @Sendable (Data, Bool) throws -> Data, open: @escaping @Sendable (Data) throws -> Data) {
        self.root = root.standardizedFileURL; self.seal = seal; self.open = open
    }

    /// One all-or-nothing commit. A readback failure is reported as uncertain, never retried automatically.
    public func apply(_ plans: [PhoneContextRelationPlan], nowMS: Int64) throws -> Int {
        try Task.checkCancellation()
        guard plans.count <= 50, plans.allSatisfy({ Self.valid($0, observedMS: nowMS) }) else { throw PhoneContextStoreError.invalid }
        guard !plans.isEmpty else { return 0 }
        var graph = try load()
        guard graph.evidence.count + plans.count <= 50_000 else { throw PhoneContextStoreError.limit }
        for plan in plans {
            let id: UUID
            if let index = graph.relations.firstIndex(where: { Self.key($0.plan) == Self.key(plan) }) {
                guard graph.relations[index].updates < 50_000 else { throw PhoneContextStoreError.limit }
                graph.relations[index].reinforce(plan, nowMS: nowMS)
                guard (graph.relations[index].plan.entity?.aliases.count ?? 0) <= 64 else { throw PhoneContextStoreError.limit }
                id = graph.relations[index].id
            } else {
                guard graph.relations.count < 5_000 else { throw PhoneContextStoreError.limit }
                let relation = PhoneContextStoredRelation(plan: plan, nowMS: nowMS)
                graph.relations.append(relation); id = relation.id
            }
            graph.evidence.append(.init(id: UUID(), relation: id, observedText: plan.observedText, observedMS: nowMS, confidence: plan.confidence))
        }
        let data = try JSONEncoder().encode(graph)
        guard data.count <= Self.maximumBytes else { throw PhoneContextStoreError.limit }
        try Task.checkCancellation()
        let bytes = try seal(data, !exists(file))
        guard !bytes.isEmpty, bytes.count <= Self.maximumBytes + 128 else { throw PhoneContextStoreError.limit }
        try requireRoot(); if exists(file) { try requireFile() }
        try Task.checkCancellation()
        #if os(iOS)
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: file, options: .atomic)
        #endif
        // Do not turn a committed write into cancellation. Callers fence stale UI independently.
        try requireFile()
        guard try Data(contentsOf: file) == bytes else { throw PhoneContextStoreError.unavailable }
        return plans.count
    }

    public func activeCount() throws -> Int { try load().relations.count }
    public func usableRelations(nowMS: Int64) throws -> [PhoneContextStoredRelation] {
        try load().relations.filter { $0.lastObservedMS <= nowMS && ($0.plan.expiresMS == nil || $0.plan.expiresMS! > nowMS) }
    }
    public func relations(matching name: String, nowMS: Int64) throws -> [PhoneContextStoredRelation] {
        let target = Self.normalize(name)
        guard !target.isEmpty else { return [] }
        return try usableRelations(nowMS: nowMS).filter { relation in
            guard let entity = relation.plan.entity else { return target == Self.normalize("사용자") }
            return target == Self.normalize("사용자") || Self.normalize(entity.name) == target || entity.aliases.contains { Self.normalize($0) == target }
        }
    }
    public func clear() throws {
        try Task.checkCancellation(); try requireRoot()
        guard exists(file) else { return }
        try requireFile(); try Task.checkCancellation()
        try files.removeItem(at: file)
        guard !exists(file) else { throw PhoneContextStoreError.unavailable }
    }
    private func load() throws -> PhoneContextGraph {
        try Task.checkCancellation(); try requireRoot()
        guard exists(file) else { return .init() }
        try requireFile()
        guard let size = try files.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
              size.intValue > 0, size.intValue <= Self.maximumBytes + 128 else { throw PhoneContextStoreError.limit }
        let encrypted = try Data(contentsOf: file)
        guard encrypted.count <= Self.maximumBytes + 128 else { throw PhoneContextStoreError.limit }
        let plain = try open(encrypted)
        guard plain.count <= Self.maximumBytes else { throw PhoneContextStoreError.limit }
        let graph: PhoneContextGraph
        do { graph = try JSONDecoder().decode(PhoneContextGraph.self, from: plain) } catch { throw PhoneContextStoreError.corrupt }
        guard graph.version == 1, graph.user == "사용자", graph.relations.count <= 5_000, graph.evidence.count <= 50_000 else { throw PhoneContextStoreError.corrupt }
        let ids = Set(graph.relations.map(\.id)), keys = Set(graph.relations.map { Self.key($0.plan) })
        guard ids.count == graph.relations.count, keys.count == graph.relations.count,
              graph.relations.allSatisfy({ r in
                  r.firstObservedMS <= r.lastObservedMS && r.planObservedMS <= r.lastObservedMS && (1...50_000).contains(r.updates) && r.confidence.isFinite && (0...0.99).contains(r.confidence) &&
                  Self.valid(r.plan, observedMS: r.planObservedMS)
              }), Set(graph.evidence.map(\.id)).count == graph.evidence.count,
              graph.evidence.allSatisfy({ e in ids.contains(e.relation) && Self.text(e.observedText, max: 2_000) && e.confidence.isFinite && (0...1).contains(e.confidence) }) else { throw PhoneContextStoreError.corrupt }
        try Task.checkCancellation()
        return graph
    }
    static func normalize(_ value: String) -> String {
        PhoneContextText.normalize(value.precomposedStringWithCompatibilityMapping)
    }
    private static func key(_ plan: PhoneContextRelationPlan) -> [String] {
        [plan.predicate.rawValue, plan.entity?.type.rawValue ?? "", normalize(plan.entity?.name ?? ""), normalize(plan.value ?? "")]
    }
    private static func text(_ value: String, max: Int) -> Bool {
        !PhoneContextText.trim(value).isEmpty && value.utf16.count <= max && !value.contains("\0")
    }
    private static func valid(_ plan: PhoneContextRelationPlan, observedMS: Int64) -> Bool {
        guard plan.confidence.isFinite, (0...0.99).contains(plan.confidence), text(plan.observedText, max: 2_000),
              plan.expiresMS == nil || plan.expiresMS! > observedMS else { return false }
        if let entity = plan.entity {
            guard text(entity.name, max: 500), entity.importance.isFinite, (0...1).contains(entity.importance), entity.aliases.count <= 64,
                  entity.aliases.allSatisfy({ text($0, max: 500) }) else { return false }
        }
        if let value = plan.value, !text(value, max: 500) { return false }
        switch plan.predicate {
        case .participatedIn: return plan.source == .calendar && plan.entity?.type == .activity && plan.value == nil && plan.scope == .recent
        case .oftenVisits: return plan.source == .calendar && plan.entity?.type == .place && plan.value == nil && plan.scope == .recent
        case .prefersTime: return plan.source == .calendar && plan.entity == nil && ["아침","점심","저녁","밤"].contains(plan.value ?? "") && plan.scope == .recent
        case .family, .friend: return plan.source == .contact && plan.entity?.type == .person && plan.value != nil && plan.scope == .longTerm
        case .associated: return plan.source == .contact && plan.entity?.type == .person && plan.scope == .longTerm
        }
    }
    private func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) || (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil }
    private func requireRoot() throws {
        guard root.isFileURL, root.resolvingSymlinksInPath().standardizedFileURL == root else { throw PhoneContextStoreError.unsafePath }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        guard root.resolvingSymlinksInPath().standardizedFileURL == root,
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw PhoneContextStoreError.unsafePath }
        #if os(iOS)
        var directory = root, values = URLResourceValues(); values.isExcludedFromBackup = true; try directory.setResourceValues(values)
        #endif
    }
    private func requireFile() throws {
        guard (try? files.destinationOfSymbolicLink(atPath: file.path)) == nil,
              file.resolvingSymlinksInPath().standardizedFileURL == file,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw PhoneContextStoreError.unsafePath }
    }
}
