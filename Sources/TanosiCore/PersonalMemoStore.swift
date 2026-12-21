import Foundation

public enum PersonalMemoError:Error { case invalid,corrupt,limit,unavailable,unsafePath }
public protocol PersonalMemoStoring:Sendable {
    func save(_ text:String,at:Date) async throws
    func recent() async throws -> [String]
}
public struct PersonalMemoCloudSnapshot: Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let createdAt: Date
    public let updatedAt: Date
}
struct MemoEntity:Codable { var id=UUID();var type="PERSON";var name="사용자" }
struct MemoRelation:Codable {
    var id=UUID();let subject:UUID
    var predicate="ASSOCIATED_WITH",source="USER_STATEMENT",sensitivity="PERSONAL"
    let text:String,firstObservedAt:Date
    var lastObservedAt:Date,confidence=0.9,updates=1,active=true
}
struct MemoEvidence:Codable { var id=UUID();let relation:UUID,text:String,observedAt:Date;var confidence=0.9 }
struct MemoGraph:Codable { var version=1;var user=MemoEntity();var relations:[MemoRelation]=[];var evidence:[MemoEvidence]=[] }

/// The memo subset of Android's personal graph: user -> ASSOCIATED_WITH text,
/// direct-statement evidence and reinforcement. Crypto is provided by the host.
public actor PersonalMemoStore:PersonalMemoStoring {
    private let root:URL
    private let seal:@Sendable (Data,Bool) throws -> Data
    private let open:@Sendable (Data) throws -> Data
    private let files=FileManager.default
    private var file:URL {root.appendingPathComponent("memo-context-v1.enc")}
    private static let byteLimit=16*1_024*1_024
    public init(root:URL,seal:@escaping @Sendable (Data,Bool) throws -> Data,open:@escaping @Sendable (Data) throws -> Data) {
        self.root=root.standardizedFileURL;self.seal=seal;self.open=open
    }
    public func save(_ body:String,at:Date=Date()) throws {
        try Task.checkCancellation()
        let text=body.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.utf16.count<=2_000,!text.contains("\0"),at.timeIntervalSince1970.isFinite else {throw PersonalMemoError.invalid}
        var graph=try load()
        guard graph.evidence.count<100_000 else {throw PersonalMemoError.limit}
        let id:UUID
        if let index=graph.relations.firstIndex(where:{Self.normalize($0.text)==Self.normalize(text)}) {
            var relation=graph.relations[index]
            relation.lastObservedAt=max(relation.lastObservedAt,at);relation.updates+=1;relation.active=true
            relation.confidence=min(0.99,relation.confidence+(1-relation.confidence)*0.9*0.35)
            graph.relations[index]=relation;id=relation.id
        } else {
            guard graph.relations.count<10_000 else {throw PersonalMemoError.limit}
            let relation=MemoRelation(subject:graph.user.id,text:text,firstObservedAt:at,lastObservedAt:at)
            graph.relations.append(relation);id=relation.id
        }
        graph.evidence.append(.init(relation:id,text:text,observedAt:at))
        let plain=try JSONEncoder().encode(graph)
        guard plain.count<=Self.byteLimit else {throw PersonalMemoError.limit}
        try Task.checkCancellation()
        let creating = !exists(file)
        let encrypted=try seal(plain,creating)
        guard !encrypted.isEmpty,encrypted.count<=Self.byteLimit+128 else {throw PersonalMemoError.limit}
        try requireRoot();if exists(file) {try requireFile()}
        try Task.checkCancellation()
        #if os(iOS)
        try encrypted.write(to:file,options:[.atomic,.completeFileProtection])
        #else
        try encrypted.write(to:file,options:.atomic)
        #endif
        // No cancellation check after commit: storage truth must not be replaced
        // with "not saved". The session can still discard a stale spoken result.
    }
    public func recent() throws -> [String] {
        let graph=try load()
        return graph.relations.filter(\.active).sorted {
            if $0.lastObservedAt != $1.lastObservedAt {return $0.lastObservedAt>$1.lastObservedAt}
            if $0.confidence != $1.confidence {return $0.confidence>$1.confidence}
            return $0.id.uuidString<$1.id.uuidString
        }.prefix(5).map(\.text)
    }
    public func cloudSnapshot() throws -> [PersonalMemoCloudSnapshot] {
        try load().relations.filter(\.active).map {
            PersonalMemoCloudSnapshot(id: $0.id, text: $0.text,
                                      createdAt: $0.firstObservedAt, updatedAt: $0.lastObservedAt)
        }
    }
    private func load() throws -> MemoGraph {
        try Task.checkCancellation();try requireRoot()
        guard exists(file) else {return MemoGraph()}
        try requireFile()
        guard let size=try files.attributesOfItem(atPath:file.path)[.size] as? NSNumber,size.intValue<=Self.byteLimit+128 else {throw PersonalMemoError.limit}
        let plain=try open(Data(contentsOf:file))
        guard plain.count<=Self.byteLimit else {throw PersonalMemoError.limit}
        let graph:MemoGraph
        do {graph=try JSONDecoder().decode(MemoGraph.self,from:plain)} catch {throw PersonalMemoError.corrupt}
        guard graph.version==1,graph.user.type=="PERSON",graph.user.name=="사용자",graph.relations.count<=10_000,graph.evidence.count<=100_000 else {throw PersonalMemoError.corrupt}
        let ids=Set(graph.relations.map(\.id))
        guard ids.count==graph.relations.count,Set(graph.evidence.map(\.id)).count==graph.evidence.count,
              Set(graph.relations.map{Self.normalize($0.text)}).count==graph.relations.count,
              graph.relations.allSatisfy({r in r.subject==graph.user.id && r.predicate=="ASSOCIATED_WITH" && r.source=="USER_STATEMENT" && r.sensitivity=="PERSONAL" &&
                  !r.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && r.text.utf16.count<=2_000 && !r.text.contains("\0") &&
                  r.firstObservedAt.timeIntervalSince1970.isFinite && r.lastObservedAt.timeIntervalSince1970.isFinite && r.lastObservedAt>=r.firstObservedAt && r.updates>0 && r.updates<=100_000 && (0.9...0.99).contains(r.confidence)}),
              graph.evidence.allSatisfy({ids.contains($0.relation) && !$0.text.isEmpty && $0.text.utf16.count<=2_000 && $0.observedAt.timeIntervalSince1970.isFinite && $0.confidence==0.9}) else {throw PersonalMemoError.corrupt}
        return graph
    }
    private static func normalize(_ text:String) -> String {
        text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespacesAndNewlines).lowercased(with:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
    }
    private func exists(_ url:URL) -> Bool {files.fileExists(atPath:url.path) || (try? files.destinationOfSymbolicLink(atPath:url.path)) != nil}
    private func requireRoot() throws {
        guard root.isFileURL,root.resolvingSymlinksInPath().standardizedFileURL==root else {throw PersonalMemoError.unsafePath}
        try files.createDirectory(at:root,withIntermediateDirectories:true)
        guard root.resolvingSymlinksInPath().standardizedFileURL==root else {throw PersonalMemoError.unsafePath}
        #if os(iOS)
        var directory=root;var values=URLResourceValues();values.isExcludedFromBackup=true;try directory.setResourceValues(values)
        #endif
    }
    private func requireFile() throws {
        guard (try? files.destinationOfSymbolicLink(atPath:file.path))==nil,
              file.resolvingSymlinksInPath().standardizedFileURL==file,
              try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else {throw PersonalMemoError.unsafePath}
    }
}
