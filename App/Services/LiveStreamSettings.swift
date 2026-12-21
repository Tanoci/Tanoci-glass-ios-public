import Foundation
import Combine
import FirebaseAuth
import FirebaseFirestore
import TanosiCore

@MainActor final class LiveStreamSettings: ObservableObject {
    static let shared = LiveStreamSettings()
    @Published private(set) var snapshot: LiveStreamTargetSnapshot
    @Published private(set) var message: String?
    private let values = LiveStreamMemory()
    private var userID: String?
    private var loaded = false
    private var generation = 0
    /// The one read in progress for an account and generation; callers wait for it instead of starting another.
    private var loading: (uid: String, generation: Int, task: Task<Void, Never>)?
    /// Bumped by every local save, so a read that started earlier never overwrites newer settings.
    private var revision = 0
    /// False until the saved settings were read; `snapshot.hasKey` means nothing before that.
    var isLoaded: Bool { loaded }
    private var authListener: AuthStateDidChangeListenerHandle?
    private lazy var store = LiveStreamTargetStore(endpoints: values, keys: values)

    private init() {
        snapshot = LiveStreamTargetSnapshot(ingest: "",
            hasKey: false, endpointInvalid: false, storageUnavailable: true)
        authListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor in self?.switchAccount(to: user?.uid) }
        }
    }

    func refresh() {
        let uid = Auth.auth().currentUser?.uid
        if uid != userID { switchAccount(to: uid) }
        else if !loaded, let uid { startLoad(uid) }
    }

    /// Loads the saved settings when they are not in memory yet (first use in this app session, an account change or a
    /// failed load) and waits for it. Callers that check `snapshot.hasKey` right away (Claude requests) use this first.
    func loadIfNeeded() async {
        let uid = Auth.auth().currentUser?.uid
        if uid != userID { switchAccount(to: uid) }
        guard let uid, !loaded else { return }
        await startLoad(uid).value
    }

    /// Starts the read for this account and generation, or returns the one already in progress.
    @discardableResult private func startLoad(_ uid: String) -> Task<Void, Never> {
        if let loading, loading.uid == uid, loading.generation == generation { return loading.task }
        let expected = generation
        let task = Task { [weak self] in
            guard let self else { return }
            await load(uid: uid, generation: expected)
            // Done (or failed): the next call may read again.
            if let current = loading, current.uid == uid, current.generation == expected { loading = nil }
        }
        loading = (uid, expected, task)
        return task
    }

    private func switchAccount(to uid: String?) {
        guard uid != userID || (uid == nil && loaded) else { return }
        generation += 1
        userID = uid
        loaded = false
        values.reset()
        snapshot = LiveStreamTargetSnapshot(ingest: "",
            hasKey: false, endpointInvalid: false, storageUnavailable: true)
        message = nil
        if let uid { startLoad(uid) }
    }

    private func reference(_ uid: String) -> DocumentReference {
        Firestore.firestore().collection("users").document(uid).collection("liveSettings").document("youtube")
    }

    private func context(_ uid: String) -> Data {
        Data("TANOSI-FIREBASE-LIBRARY-V1|\(uid)|liveSettings|youtube".utf8)
    }

    private func load(uid: String, generation expected: Int) async {
        let startedAt = revision
        do {
            let ref = reference(uid)
            let document = try await ref.getDocument(source: .server)
            let record: LiveStreamRecord?
            if let payload = document.data()?["payload"] as? Data {
                let key = try await FirebaseLibrarySync.encryptionKey(uid: uid, userDocument: ref.parent.parent!)
                record = try JSONDecoder().decode(LiveStreamRecord.self,
                    from: FirebasePayloadCipher.open(payload, key: key, authenticating: context(uid)))
            } else if document.exists { throw LiveStreamTargetFailure.storageUnavailable }
            else { record = nil }
            // A save that happened while this read was in flight wins over what the read returned.
            guard userID == uid, generation == expected, revision == startedAt else { return }
            values.reset()
            if let record {
                try values.saveEndpoint(record.endpoint)
                if let streamKey = record.streamKey { try values.writeKey(streamKey) }
            }
            loaded = true
            snapshot = store.snapshot()
            message = nil
        } catch {
            guard userID == uid, generation == expected, revision == startedAt else { return }
            values.reset()
            loaded = false
            snapshot = LiveStreamTargetSnapshot(ingest: "",
                hasKey: false, endpointInvalid: false, storageUnavailable: true)
            message = "송출 설정을 Firebase에서 불러오지 못했어요. 다시 시도해 주세요."
        }
    }

    func save(ingest: String, enteredKey: String) async -> Bool {
        guard loaded, let uid = userID else { message = "송출 설정을 불러온 뒤 다시 시도해 주세요."; return false }
        revision += 1
        do {
            let next = LiveStreamMemory(endpoint: try values.loadEndpoint(), key: try values.readKey())
            try LiveStreamTargetStore(endpoints: next, keys: next).save(ingest: ingest, enteredKey: enteredKey)
            try await persist(next, uid: uid)
            guard userID == uid else { return false }
            values.copy(from: next)
            snapshot = store.snapshot()
            message = "송출 설정을 저장했어요."
            return true
        } catch {
            message = (error as? LiveStreamTargetFailure)?.message ?? "Firebase에 송출 설정을 저장하지 못했어요."
            return false
        }
    }

    func clearKey() async {
        guard loaded, let uid = userID else { message = "송출 설정을 불러온 뒤 다시 시도해 주세요."; return }
        revision += 1
        do {
            let next = LiveStreamMemory(endpoint: try values.loadEndpoint(), key: nil)
            try await persist(next, uid: uid)
            guard userID == uid else { return }
            values.copy(from: next)
            snapshot = store.snapshot()
            message = "스트림 키를 삭제했어요."
        } catch { message = "Firebase에서 스트림 키를 삭제하지 못했어요." }
    }

    private func persist(_ next: LiveStreamMemory, uid: String) async throws {
        let ref = reference(uid)
        let key = try await FirebaseLibrarySync.encryptionKey(uid: uid, userDocument: ref.parent.parent!)
        let record = LiveStreamRecord(endpoint: try next.loadEndpoint(), streamKey: try next.readKey())
        let payload = try FirebasePayloadCipher.seal(JSONEncoder().encode(record), key: key, authenticating: context(uid))
        guard userID == uid else { throw LiveStreamTargetFailure.storageUnavailable }
        try await ref.setData(["payload": payload, "schemaVersion": 1])
    }

    func resolve() throws -> LivePublishTarget {
        guard loaded, userID == Auth.auth().currentUser?.uid else { throw LiveStreamTargetFailure.storageUnavailable }
        return try store.resolve()
    }
}

private struct LiveStreamRecord: Codable {
    let endpoint: LiveStreamEndpointSelection
    let streamKey: String?
}

private final class LiveStreamMemory: LiveStreamEndpointPersisting, LiveStreamKeyPersisting {
    private var endpoint: LiveStreamEndpointSelection
    private var key: String?
    init(endpoint: LiveStreamEndpointSelection = .invalid, key: String? = nil) {
        self.endpoint = endpoint; self.key = key
    }
    func loadEndpoint() throws -> LiveStreamEndpointSelection { endpoint }
    func saveEndpoint(_ value: LiveStreamEndpointSelection) throws { endpoint = value }
    func readKey() throws -> String? { key }
    func writeKey(_ value: String) throws { key = value }
    func deleteKey() throws { key = nil }
    func reset() { endpoint = .invalid; key = nil }
    func copy(from other: LiveStreamMemory) { endpoint = other.endpoint; key = other.key }
}
