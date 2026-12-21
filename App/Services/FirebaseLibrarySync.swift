import CryptoKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseFunctions
import FirebaseStorage
import Foundation
import GoogleSignIn
import Security
import SwiftUI
import TanosiCore
import UIKit

private enum FirebaseLibrarySyncFailure: Error { case unauthenticated, encryptionKeyUnavailable }

/// All app writes finish locally before cloud work is scheduled.
actor CloudLibraryRepository: LibraryRepository, VoiceMemoRecordStoring {
    private let local: LocalLibrary
    private let cloud: FirebaseLibrarySync

    init(local: LocalLibrary, cloud: FirebaseLibrarySync) {
        self.local = local
        self.cloud = cloud
    }

    func load() async throws -> LibrarySnapshot { try await local.load() }
    func photoData(id: UUID) async throws -> Data { try await local.photoData(id: id) }
    func markPhotoAlreadySaved(id: UUID, identifier: String) async throws {
        try await local.markPhotoAlreadySaved(id: id, identifier: identifier)
    }
    func beginPhotoExport(id: UUID) async throws -> UUID? { try await local.beginPhotoExport(id: id) }
    func finishPhotoExport(id: UUID, attempt: UUID, outcome: CaptureExportOutcome) async throws {
        try await local.finishPhotoExport(id: id, attempt: attempt, outcome: outcome)
    }
    func recordAudioURL(id: UUID) async throws -> URL { try await local.recordAudioURL(id: id) }

    func importJPEG(_ data: Data) async throws -> LibraryPhoto {
        let photo = try await local.importJPEG(data)
        await cloud.requestSync()
        return photo
    }
    func saveRecognizedText(_ text: String, photoID: UUID) async throws {
        try await local.saveRecognizedText(text, photoID: photoID)
        await cloud.requestSync()
    }
    func savePhotoAnalysis(_ analysis: SavedPhotoAnalysis, recognizedText: String, photoID: UUID) async throws {
        try await local.savePhotoAnalysis(analysis, recognizedText: recognizedText, photoID: photoID)
        await cloud.requestSync()
    }
    func deletePhoto(id: UUID) async throws {
        try await local.deletePhoto(id: id)
        await cloud.requestSync()
    }
    func saveRecord(_ record: LibraryRecord) async throws {
        try await local.saveRecord(record)
        await cloud.requestSync()
    }
    func deleteRecord(id: UUID) async throws {
        try await local.deleteRecord(id: id)
        await cloud.requestSync()
    }
    func saveVoiceMemo(_ record: LibraryRecord, source: URL) async throws {
        try await local.saveVoiceMemo(record, source: source)
        await cloud.requestSync()
    }
}

actor CloudPersonalMemoStore: PersonalMemoStoring {
    private let local: PersonalMemoStore
    private let cloud: FirebaseLibrarySync

    init(local: PersonalMemoStore, cloud: FirebaseLibrarySync) {
        self.local = local
        self.cloud = cloud
    }

    func save(_ text: String, at date: Date) async throws {
        try await local.save(text, at: date)
        await cloud.requestSync()
    }

    func recent() async throws -> [String] { try await local.recent() }
}

/// Mirrors user-created library content without keeping a billed Firestore listener open.
@MainActor final class FirebaseLibrarySync: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var isBusy = false
    @Published private(set) var pendingCount = 0
    @Published private(set) var status: String

    static let consentKey = "tanosi.firebase.library-consent.v3"
    static let decisionKey = "tanosi.firebase.library-consent-decided.v3"

    static func hasConsentDecision(userID: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let userID else { return defaults.bool(forKey: decisionKey) }
        // Read only: this runs before the first sign-in state is handled and must not register
        // a device data owner (that would hide a reinstall from the next launch).
        return defaults.bool(forKey: PhoneUserProfileStore.shared.peekAccountScopedKey(decisionKey, userID: userID))
    }

    static func recordConsent(_ enabled: Bool, defaults: UserDefaults = .standard, userID: String? = Auth.auth().currentUser?.uid) {
        let consentKey = userID.map { PhoneUserProfileStore.shared.accountScopedKey(Self.consentKey, userID: $0) } ?? Self.consentKey
        let decisionKey = userID.map { PhoneUserProfileStore.shared.accountScopedKey(Self.decisionKey, userID: $0) } ?? Self.decisionKey
        defaults.set(enabled, forKey: consentKey)
        defaults.set(true, forKey: decisionKey)
    }
    private let local: LocalLibrary
    private let defaults: UserDefaults
    private let userID: String?
    private var personalMemos: PersonalMemoStore?
    private var task: Task<Void, Never>?
    private var retrySleep: Task<Void, Error>?
    private var rerunRequested = false
    private let maximumDocumentBytes = 900 * 1_024
    private let maximumItemsPerPass = 20
    /// Called on the main actor after cloud items were written back to this device.
    var onRestored: (() -> Void)?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /// Where each collection's restore listing stopped in this session.
    private var restoreCursors: [String: QueryDocumentSnapshot] = [:]

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    init(local: LocalLibrary, defaults: UserDefaults = .standard) {
        self.local = local
        self.defaults = defaults
        userID = Auth.auth().currentUser?.uid
        let key = userID.map { PhoneUserProfileStore.shared.accountScopedKey(Self.consentKey, userID: $0) } ?? Self.consentKey
        let consent = defaults.bool(forKey: key)
        enabled = consent
        status = consent ? "클라우드 연결 대기 중" : "기록은 현재 기기에만 저장돼요."
        NSLog("[FirebaseLibrarySync] initialized: consent=%@, signedIn=%@", consent ? "yes" : "no", userID == nil ? "no" : "yes")
        if consent {
            requestSync()
            AccountStateBackup.schedule()
        }
    }

    func start() {
        enabled = true
        Self.recordConsent(true, defaults: defaults, userID: userID)
        status = "기존 기록을 확인하고 있어요."
        requestSync()
        AccountStateBackup.schedule()
    }

    /// Stops work for a sign-out without changing the account's cloud consent.
    func pause() {
        enabled = false
        task?.cancel()
        retrySleep?.cancel()
    }

    func stop() {
        enabled = false
        Self.recordConsent(false, defaults: defaults, userID: userID)
        task?.cancel()
        retrySleep?.cancel()
        status = "클라우드 저장을 중지했어요. 기기 기록은 유지됩니다."
    }

    func requestSync() {
        guard enabled else {
            NSLog("[FirebaseLibrarySync] sync skipped: consent disabled")
            return
        }
        NSLog("[FirebaseLibrarySync] sync requested")
        rerunRequested = true
        retrySleep?.cancel()
        guard task == nil else { return }
        task = Task { [weak self] in await self?.runLoop() }
    }

    func attachPersonalMemos(_ store: PersonalMemoStore) {
        personalMemos = store
        requestSync()
    }

    private func runLoop() async {
        // Ask iOS for time to finish an upload that is under way when the app leaves the screen,
        // so a photo taken just before closing the app still reaches the cloud.
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "TanociCloudSync") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTask() }
            }
        }
        defer { endBackgroundTask() }
        var failures = 0
        while enabled && !Task.isCancelled {
            rerunRequested = false
            isBusy = true
            let result = await synchronizePass()
            isBusy = false
            pendingCount = result.pending
            failures = result.failed ? failures + 1 : 0
            guard enabled && (result.pending > 0 || rerunRequested) else { break }
            if rerunRequested { continue }
            let seconds = result.failed ? min(900, 30 * (1 << min(failures - 1, 5))) : 1
            let sleep = Task { try await Task.sleep(for: .seconds(seconds)) }
            retrySleep = sleep
            _ = try? await sleep.value
            retrySleep = nil
        }
        task = nil
        if enabled && rerunRequested { requestSync() }
    }

    private func synchronizePass() async -> (pending: Int, failed: Bool) {
        do {
            NSLog("[FirebaseLibrarySync] sync pass started")
            guard let user = Auth.auth().currentUser, !user.isAnonymous else {
                throw FirebaseLibrarySyncFailure.unauthenticated
            }
            let uid = user.uid
            // This instance reads one account's local library; never send it to another
            // account's cloud after a sign-in change.
            guard let ownerID = userID, ownerID == uid else {
                NSLog("[FirebaseLibrarySync] signed-in account differs from this library; sync stopped")
                pause()
                return (0, false)
            }
            let snapshot = try await local.load()
            NSLog("[FirebaseLibrarySync] local snapshot loaded: %ld records, %ld photos", snapshot.records.count, snapshot.photos.count)
            var manifest = readManifest(uid: uid)
            let storage = Storage.storage().reference()
            let firestore = Firestore.firestore().collection("users").document(uid)
            let encryptionKey = try await Self.encryptionKey(uid: uid, userDocument: firestore)
            NSLog("[FirebaseLibrarySync] encryption key registered")
            var remaining = 0
            var failures = 0
            var processed = 0

            for record in snapshot.records.sorted(by: { $0.createdAt > $1.createdAt }) {
                let id = record.id.uuidString.lowercased()
                let key = "record:\(id)"
                let payload = try encoded(record)
                guard payload.count <= maximumDocumentBytes else { failures += 1; remaining += 1; continue }
                let hash = digest(payload)
                var entry = manifest.entries[key] ?? StoredEntry()
                let needsPhoto = record.photo.map { entry.photoHash != $0.sha256 } ?? false
                let needsAudio = record.audio.map { entry.audioHash != $0.sha256 } ?? false
                guard entry.payloadHash != hash || needsPhoto || needsAudio else { continue }
                remaining += 1
                guard processed < maximumItemsPerPass else { continue }
                processed += 1
                do {
                    try Task.checkCancellation()
                    if entry.payloadHash != hash {
                        let encrypted = try FirebasePayloadCipher.seal(payload, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "records", id: id))
                        try await firestore.collection("records").document(id).setData([
                            "payload": encrypted,
                            "kind": record.kind.rawValue,
                            "createdAt": Timestamp(date: record.createdAt),
                            "updatedAt": FieldValue.serverTimestamp(),
                            "schemaVersion": 3
                        ])
                        entry.payloadHash = hash
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                    if let photo = record.photo, entry.photoHash != photo.sha256 {
                        let bytes = try await local.recordPhotoData(id: record.id)
                        let encrypted = try FirebasePayloadCipher.seal(bytes, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "recordPhotos", id: id))
                        _ = try await storage.child("users/\(uid)/recordPhotos/\(id).jpg").putDataAsync(encrypted, metadata: encryptedStorageMetadata())
                        entry.photoHash = photo.sha256
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                if let audio = record.audio, entry.audioHash != audio.sha256 {
                        let file = try await local.recordAudioURL(id: record.id)
                        let encryptedFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        defer { try? FileManager.default.removeItem(at: encryptedFile) }
                        try FirebasePayloadCipher.sealFile(at: file, to: encryptedFile, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "voiceMemos", id: id))
                        _ = try await storage.child("users/\(uid)/voiceMemos/\(id).m4a").putFileAsync(from: encryptedFile, metadata: encryptedStorageMetadata())
                        entry.audioHash = audio.sha256
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                    remaining -= 1
                } catch {
                    Self.logFailure(error, operation: "record upload")
                    failures += 1
                }
            }

            for photo in snapshot.photos.sorted(by: { $0.createdAt > $1.createdAt }) {
                let id = photo.id.uuidString.lowercased()
                let key = "photo:\(id)"
                let payload = try encoded(photo)
                guard payload.count <= maximumDocumentBytes else { failures += 1; remaining += 1; continue }
                let hash = digest(payload)
                var entry = manifest.entries[key] ?? StoredEntry()
                guard entry.payloadHash != hash || entry.photoHash != photo.sha256 else { continue }
                remaining += 1
                guard processed < maximumItemsPerPass else { continue }
                processed += 1
                do {
                    try Task.checkCancellation()
                    if entry.payloadHash != hash {
                        let encrypted = try FirebasePayloadCipher.seal(payload, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "photos", id: id))
                        try await firestore.collection("photos").document(id).setData([
                            "payload": encrypted,
                            "createdAt": Timestamp(date: photo.createdAt),
                            "updatedAt": FieldValue.serverTimestamp(),
                            "schemaVersion": 3
                        ])
                        entry.payloadHash = hash
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                    if entry.photoHash != photo.sha256 {
                        let bytes = try await local.photoData(id: photo.id)
                        let encrypted = try FirebasePayloadCipher.seal(bytes, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "photos", id: id))
                        _ = try await storage.child("users/\(uid)/photos/\(id).jpg").putDataAsync(encrypted, metadata: encryptedStorageMetadata())
                        entry.photoHash = photo.sha256
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                    remaining -= 1
                } catch {
                    Self.logFailure(error, operation: "photo upload")
                    failures += 1
                }
            }

            if let personalMemos {
                for note in (try await personalMemos.cloudSnapshot()).sorted(by: { $0.updatedAt > $1.updatedAt }) {
                    let id = note.id.uuidString.lowercased()
                    let key = "personalMemo:\(id)"
                    let hash = digest(try encoded(note))
                    guard manifest.entries[key]?.payloadHash != hash else { continue }
                    remaining += 1
                    guard processed < maximumItemsPerPass else { continue }
                    processed += 1
                    do {
                        try Task.checkCancellation()
                        let encrypted = try FirebasePayloadCipher.seal(try encoded(note), key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "personalMemos", id: id))
                        try await firestore.collection("personalMemos").document(id).setData([
                            "payload": encrypted,
                            "createdAt": Timestamp(date: note.createdAt),
                            "updatedAt": Timestamp(date: note.updatedAt),
                            "syncedAt": FieldValue.serverTimestamp(),
                            "schemaVersion": 2
                        ])
                        var entry = StoredEntry()
                        entry.payloadHash = hash
                        manifest.entries[key] = entry
                        saveManifest(manifest, uid: uid)
                        remaining -= 1
                    } catch {
                        Self.logFailure(error, operation: "memo upload")
                        failures += 1
                    }
                }
            }
            // Glasses gallery originals (photos and videos) go last so a large backlog never
            // delays a photo or record that was just made. They get their own budget, and
            // at most one video file is uploaded per pass; the loop runs again for the rest.
            let captureStore = CaptureLibrary.store(userID: uid)
            var uploadedVideo = false
            var captureProcessed = 0
            let captures: [ImportedCapture]
            do { captures = try await captureStore.load() }
            catch {
                // An unreadable gallery index must not stop the restore of everything else.
                Self.logFailure(error, operation: "capture index")
                captures = []
                failures += 1
                remaining += 1
            }
            for capture in captures.sorted(by: { $0.importedAt > $1.importedAt }) {
                let id = capture.id.uuidString.lowercased()
                let key = "capture:\(id)"
                let payload = try encoded(capture)
                let hash = digest(payload)
                var entry = manifest.entries[key] ?? StoredEntry()
                let needsFile = entry.photoHash != capture.sha256
                guard entry.payloadHash != hash || needsFile else { continue }
                remaining += 1
                guard captureProcessed < maximumItemsPerPass, !(needsFile && capture.format.isVideo && uploadedVideo) else { continue }
                captureProcessed += 1
                do {
                    try Task.checkCancellation()
                    if needsFile {
                        let file = try await captureStore.file(id: capture.id)
                        let encryptedFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        defer { try? FileManager.default.removeItem(at: encryptedFile) }
                        try FirebasePayloadCipher.sealFile(at: file, to: encryptedFile, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "captures", id: id))
                        _ = try await storage.child("users/\(uid)/captures/\(id).\(capture.format.rawValue)")
                            .putFileAsync(from: encryptedFile, metadata: encryptedStorageMetadata())
                        if capture.format.isVideo { uploadedVideo = true }
                        entry.photoHash = capture.sha256
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                    if entry.payloadHash != hash {
                        let encrypted = try FirebasePayloadCipher.seal(payload, key: encryptionKey,
                            authenticating: encryptionContext(uid: uid, collection: "captures", id: id))
                        try await firestore.collection("captures").document(id).setData([
                            "payload": encrypted,
                            "createdAt": Timestamp(date: capture.importedAt),
                            "updatedAt": FieldValue.serverTimestamp(),
                            "schemaVersion": 3
                        ])
                        entry.payloadHash = hash
                        manifest.entries[key] = entry; saveManifest(manifest, uid: uid)
                    }
                    remaining -= 1
                } catch {
                    Self.logFailure(error, operation: "capture upload")
                    failures += 1
                }
            }

            // Bring back what an earlier install (or another device) already stored. This runs
            // after the uploads so a long restore (large videos) never holds up new items.
            let restore = await restoreMissingContent(uid: uid, key: encryptionKey, userDocument: firestore,
                                                      storage: storage, snapshot: snapshot, manifest: &manifest)
            if restore.failed { failures += 1; remaining += 1 }
            // More to restore: run another pass soon, after any new uploads.
            else if restore.more { remaining += 1 }

            // Local removal never deletes cloud content. A separately reviewed policy is required.
            status = remaining == 0
                ? "모든 현재 기록이 클라우드에 저장됐어요."
                : "클라우드 저장 대기 \(remaining)건\(failures > 0 ? " · 연결 또는 결제 설정을 확인해 주세요." : "")"
            return (remaining, failures > 0)
        } catch FirebaseLibrarySyncFailure.encryptionKeyUnavailable {
            NSLog("[FirebaseLibrarySync] Encryption key unavailable; sync paused")
            status = "iCloud 키체인에서 암호화 키를 사용할 수 없어 클라우드 동기화를 보류했어요."
            return (max(pendingCount, 1), true)
        } catch {
            Self.logFailure(error, operation: "sync setup")
            status = "클라우드 연결에 실패했어요. 연결 상태를 확인해 주세요."
            return (max(pendingCount, 1), true)
        }
    }

    private enum RestorePhase { case finished, paused, failed }
    private enum RestoreItem { case restored(UUID?), present, unsupported }
    private static let restorePageSize = 50
    /// Restore work per pass. A video uses the whole budget, so new uploads get a turn
    /// between large downloads.
    private static let restoreItemsPerPass = 20

    /// Downloads cloud items this install does not have. An item this install uploaded
    /// itself (it is in the manifest) and no longer has was deleted here on purpose, so it
    /// is not brought back. Lists come from the server only, page by page, and continue
    /// from where the previous pass stopped. A collection is marked done only after its
    /// whole server listing was handled without an error.
    private func restoreMissingContent(uid: String, key: Data, userDocument: DocumentReference, storage: StorageReference,
                                       snapshot: LibrarySnapshot, manifest: inout SyncManifest) async -> (restored: Int, failed: Bool, more: Bool) {
        let doneKey = "tanosi.firebase.restored.v1.\(uid)"
        var done = Set(defaults.stringArray(forKey: doneKey) ?? [])
        var budget = Self.restoreItemsPerPass
        var restored = 0
        var notified = 0
        var failed = false
        var more = false
        var unsupported = 0
        var restoredRecordIDs: [UUID] = []
        var restoredPhotoIDs: [UUID] = []

        func settle(_ name: String, _ phase: RestorePhase) {
            switch phase {
            case .finished: done.insert(name); restoreCursors[name] = nil
            case .paused: more = true
            case .failed: failed = true; restoreCursors[name] = nil
            }
            if restored > notified { notified = restored; onRestored?() }
        }

        let localRecordIDs = Set(snapshot.records.map { $0.id.uuidString.lowercased() })
        if !done.contains("records") {
            var phase = RestorePhase.finished
            listing: while true {
                let page: [QueryDocumentSnapshot]
                do { page = try await serverPage(userDocument.collection("records"), name: "records") }
                catch { Self.logFailure(error, operation: "record list"); phase = .failed; break }
                for document in page {
                    let id = document.documentID
                    if localRecordIDs.contains(id) || manifest.entries["record:\(id)"] != nil {
                        restoreCursors["records"] = document; continue
                    }
                    guard budget > 0 else { if phase != .failed { phase = .paused }; break listing }
                    budget -= 1
                    do {
                        switch try await restoreRecordDocument(document, uid: uid, key: key, storage: storage) {
                        case .restored(let recordID): restored += 1; if let recordID { restoredRecordIDs.append(recordID) }
                        case .present: break
                        case .unsupported: unsupported += 1
                        }
                    } catch {
                        Self.logFailure(error, operation: "record restore")
                        phase = .failed
                    }
                    restoreCursors["records"] = document
                }
                if page.count < Self.restorePageSize { break }
            }
            settle("records", phase)
        }

        // Photos wait for the records: a photo's analysis link survives only when its
        // record is already here, so restoring it earlier would drop that link for good.
        if done.contains("records") && !done.contains("photos") {
            var phase = RestorePhase.finished
            let localIDs = Set(snapshot.photos.map { $0.id.uuidString.lowercased() })
            listing: while true {
                let page: [QueryDocumentSnapshot]
                do { page = try await serverPage(userDocument.collection("photos"), name: "photos") }
                catch { Self.logFailure(error, operation: "photo list"); phase = .failed; break }
                for document in page {
                    let id = document.documentID
                    if localIDs.contains(id) || manifest.entries["photo:\(id)"] != nil {
                        restoreCursors["photos"] = document; continue
                    }
                    guard budget > 0 else { if phase != .failed { phase = .paused }; break listing }
                    budget -= 1
                    do {
                        switch try await restorePhotoDocument(document, uid: uid, key: key, storage: storage) {
                        case .restored(let photoID): restored += 1; if let photoID { restoredPhotoIDs.append(photoID) }
                        case .present: break
                        case .unsupported: unsupported += 1
                        }
                    } catch {
                        Self.logFailure(error, operation: "photo restore")
                        phase = .failed
                    }
                    restoreCursors["photos"] = document
                }
                if page.count < Self.restorePageSize { break }
            }
            settle("photos", phase)
        }

        if !done.contains("personalMemos"), let personalMemos {
            var phase = RestorePhase.finished
            var restoredTexts = Set<String>()
            do {
                var knownTexts = Set(try await personalMemos.cloudSnapshot().map(\.text))
                listing: while true {
                    let page = try await serverPage(userDocument.collection("personalMemos"), name: "personalMemos")
                    for document in page {
                        let id = document.documentID
                        guard manifest.entries["personalMemo:\(id)"] == nil else {
                            restoreCursors["personalMemos"] = document; continue
                        }
                        do {
                            if let note = try memoDocument(document, uid: uid, key: key), !knownTexts.contains(note.text) {
                                guard budget > 0 else { if phase != .failed { phase = .paused }; break listing }
                                budget -= 1
                                try await personalMemos.save(note.text, at: note.createdAt)
                                knownTexts.insert(note.text)
                                restoredTexts.insert(note.text)
                                restored += 1
                            }
                        } catch {
                            Self.logFailure(error, operation: "memo restore")
                            phase = .failed
                        }
                        restoreCursors["personalMemos"] = document
                    }
                    if page.count < Self.restorePageSize { break }
                }
                // Restored memos get new local IDs; mark them as already stored so they
                // are not uploaded a second time under those IDs.
                for note in try await personalMemos.cloudSnapshot() where restoredTexts.contains(note.text) {
                    var entry = StoredEntry()
                    entry.payloadHash = digest(try encoded(note))
                    manifest.entries["personalMemo:\(note.id.uuidString.lowercased())"] = entry
                }
            } catch {
                Self.logFailure(error, operation: "memo list")
                phase = .failed
            }
            settle("personalMemos", phase)
        }

        if !done.contains("captures") {
            var phase = RestorePhase.finished
            let captureStore = CaptureLibrary.store(userID: uid)
            do {
                let localIDs = Set(try await captureStore.load().map { $0.id.uuidString.lowercased() })
                listing: while true {
                    let page = try await serverPage(userDocument.collection("captures"), name: "captures")
                    for document in page {
                        let id = document.documentID
                        if localIDs.contains(id) || manifest.entries["capture:\(id)"] != nil {
                            restoreCursors["captures"] = document; continue
                        }
                        guard budget > 0 else { if phase != .failed { phase = .paused }; break listing }
                        do {
                            guard let capture = try captureFromDocument(document, uid: uid, key: key) else {
                                restoreCursors["captures"] = document; continue
                            }
                            // A video takes the whole pass budget as soon as its download starts,
                            // whatever the outcome, so it never delays new uploads further.
                            budget = capture.format.isVideo ? 0 : budget - 1
                            if try await restoreCapture(capture, uid: uid, key: key, storage: storage, store: captureStore) {
                                restored += 1
                                var entry = StoredEntry()
                                entry.payloadHash = digest(try encoded(capture))
                                entry.photoHash = capture.sha256
                                manifest.entries["capture:\(id)"] = entry
                            }
                        } catch {
                            Self.logFailure(error, operation: "capture restore")
                            phase = .failed
                            budget = max(0, budget - 1)
                        }
                        restoreCursors["captures"] = document
                    }
                    if page.count < Self.restorePageSize { break }
                }
            } catch {
                Self.logFailure(error, operation: "capture list")
                phase = .failed
            }
            settle("captures", phase)
        }

        // Record what is now stored locally so the upload loop does not send it back.
        if !restoredRecordIDs.isEmpty || !restoredPhotoIDs.isEmpty, let current = try? await local.load() {
            for record in current.records where restoredRecordIDs.contains(record.id) {
                guard let payload = try? encoded(record) else { continue }
                var entry = StoredEntry()
                entry.payloadHash = digest(payload)
                entry.photoHash = record.photo?.sha256
                entry.audioHash = record.audio?.sha256
                manifest.entries["record:\(record.id.uuidString.lowercased())"] = entry
            }
            for photo in current.photos where restoredPhotoIDs.contains(photo.id) {
                guard let payload = try? encoded(photo) else { continue }
                var entry = StoredEntry()
                entry.payloadHash = digest(payload)
                entry.photoHash = photo.sha256
                manifest.entries["photo:\(photo.id.uuidString.lowercased())"] = entry
            }
        }
        saveManifest(manifest, uid: uid)
        defaults.set(Array(done), forKey: doneKey)
        if restored > 0 { NSLog("[FirebaseLibrarySync] restored %ld items from the cloud", restored) }
        if unsupported > 0 { NSLog("[FirebaseLibrarySync] %ld old backups lack the files needed to restore them", unsupported) }
        return (restored, failed, more)
    }

    /// One page of a collection from the server (never the local cache, whose short page
    /// would look like the end of the list), after where this session stopped last.
    private func serverPage(_ collection: CollectionReference, name: String) async throws -> [QueryDocumentSnapshot] {
        try Task.checkCancellation()
        var query = collection.order(by: "createdAt", descending: true).limit(to: Self.restorePageSize)
        if let cursor = restoreCursors[name] { query = query.start(afterDocument: cursor) }
        return try await query.getDocuments(source: .server).documents
    }

    private func restoreRecordDocument(_ document: QueryDocumentSnapshot, uid: String, key: Data,
                                       storage: StorageReference) async throws -> RestoreItem {
        let id = document.documentID
        let data = document.data()
        let record: LibraryRecord
        if let payload = data["payload"] as? Data {
            let plain = try FirebasePayloadCipher.open(payload, key: key,
                authenticating: encryptionContext(uid: uid, collection: "records", id: id))
            record = try JSONDecoder().decode(LibraryRecord.self, from: plain)
        } else if let legacy = Self.legacyRecord(id: id, data: data) {
            record = legacy
        } else {
            return .unsupported
        }
        guard record.id.uuidString.lowercased() == id else { return .unsupported }
        var audioFile: URL?
        defer { if let audioFile { try? FileManager.default.removeItem(at: audioFile) } }
        var photoJPEG: Data?
        if record.photo != nil {
            let encrypted = try await storage.child("users/\(uid)/recordPhotos/\(id).jpg").data(maxSize: 22 * 1_024 * 1_024)
            photoJPEG = try FirebasePayloadCipher.open(encrypted, key: key,
                authenticating: encryptionContext(uid: uid, collection: "recordPhotos", id: id))
        }
        if record.audio != nil {
            audioFile = try await downloadSealedFile(storage.child("users/\(uid)/voiceMemos/\(id).m4a"), key: key,
                context: encryptionContext(uid: uid, collection: "voiceMemos", id: id))
        }
        return try await local.restoreRecord(record, photoJPEG: photoJPEG, audioFile: audioFile) ? .restored(record.id) : .present
    }

    /// Schema 2 records were stored as plain fields. Meetings and AI conversations need
    /// nothing else; older voice memos and photo records lack the file details to restore.
    private static func legacyRecord(id: String, data: [String: Any]) -> LibraryRecord? {
        guard let uuid = UUID(uuidString: id),
              let kindName = data["kind"] as? String, let kind = LibraryRecordKind(rawValue: kindName),
              kind == .meeting || kind == .aiConversation,
              let title = data["title"] as? String, let transcript = data["transcript"] as? String,
              let summary = data["summary"] as? String, let createdAt = data["createdAt"] as? Timestamp else { return nil }
        return LibraryRecord(id: uuid, createdAt: createdAt.dateValue(), kind: kind,
                             title: title, transcript: transcript, summary: summary)
    }

    private func restorePhotoDocument(_ document: QueryDocumentSnapshot, uid: String, key: Data,
                                      storage: StorageReference) async throws -> RestoreItem {
        let id = document.documentID
        let data = document.data()
        let context = encryptionContext(uid: uid, collection: "photos", id: id)
        let photo: LibraryPhoto
        if let payload = data["payload"] as? Data {
            photo = try JSONDecoder().decode(LibraryPhoto.self, from: FirebasePayloadCipher.open(payload, key: key, authenticating: context))
        } else if let uuid = UUID(uuidString: id), let sha256 = data["sha256"] as? String,
                  let byteCount = data["byteCount"] as? Int, let createdAt = data["createdAt"] as? Timestamp {
            // Schema 2: plain fields; the analysis cache is rebuilt by analysing again.
            photo = LibraryPhoto(id: uuid, createdAt: createdAt.dateValue(), sha256: sha256, byteCount: byteCount,
                                 recognizedText: data["recognizedText"] as? String ?? "")
        } else {
            return .unsupported
        }
        guard photo.id.uuidString.lowercased() == id else { return .unsupported }
        let stored = try await storage.child("users/\(uid)/photos/\(id).jpg").data(maxSize: 22 * 1_024 * 1_024)
        // Old app versions uploaded the JPEG itself; newer ones upload it encrypted.
        let jpeg = stored.starts(with: [0xFF, 0xD8, 0xFF]) ? stored
            : try FirebasePayloadCipher.open(stored, key: key, authenticating: context)
        return try await local.restorePhoto(photo, jpeg: jpeg) ? .restored(photo.id) : .present
    }

    /// nil when the memo document has no usable text.
    private func memoDocument(_ document: QueryDocumentSnapshot, uid: String, key: Data) throws -> (text: String, createdAt: Date)? {
        let data = document.data()
        if let payload = data["payload"] as? Data {
            let plain = try FirebasePayloadCipher.open(payload, key: key,
                authenticating: encryptionContext(uid: uid, collection: "personalMemos", id: document.documentID))
            let note = try JSONDecoder().decode(PersonalMemoCloudSnapshot.self, from: plain)
            return (note.text, note.createdAt)
        }
        // Schema 1 stored the memo text itself.
        guard let text = data["text"] as? String, let createdAt = data["createdAt"] as? Timestamp else { return nil }
        return (text, createdAt.dateValue())
    }

    /// nil when the capture was already here.
    private func captureFromDocument(_ document: QueryDocumentSnapshot, uid: String, key: Data) throws -> ImportedCapture? {
        let id = document.documentID
        guard let payload = document.data()["payload"] as? Data else { return nil }
        let context = encryptionContext(uid: uid, collection: "captures", id: id)
        let capture = try JSONDecoder().decode(ImportedCapture.self, from: FirebasePayloadCipher.open(payload, key: key, authenticating: context))
        return capture.id.uuidString.lowercased() == id ? capture : nil
    }

    /// false when the capture was already here.
    private func restoreCapture(_ capture: ImportedCapture, uid: String, key: Data,
                                storage: StorageReference, store: ImportedCaptureStore) async throws -> Bool {
        let id = capture.id.uuidString.lowercased()
        let mediaFile = try await downloadSealedFile(storage.child("users/\(uid)/captures/\(id).\(capture.format.rawValue)"),
                                                     key: key, context: encryptionContext(uid: uid, collection: "captures", id: id))
        defer { try? FileManager.default.removeItem(at: mediaFile) }
        return try await store.restore(capture, from: mediaFile)
    }

    /// Downloads a file sealed with `sealFile` and returns the decrypted temporary copy.
    private func downloadSealedFile(_ reference: StorageReference, key: Data, context: Data) async throws -> URL {
        let temporary = FileManager.default.temporaryDirectory
        let encrypted = temporary.appendingPathComponent("tanoci-restore-\(UUID().uuidString).enc")
        let decrypted = temporary.appendingPathComponent("tanoci-restore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: encrypted) }
        _ = try await reference.writeAsync(toFile: encrypted)
        do {
            try FirebasePayloadCipher.openFile(at: encrypted, to: decrypted, key: key, authenticating: context)
        } catch {
            try? FileManager.default.removeItem(at: decrypted)
            throw error
        }
        return decrypted
    }

    private static func logFailure(_ error: Error, operation: String) {
        let failure = error as NSError
        NSLog("[FirebaseLibrarySync] %@ failed: %@ (%ld)", operation, failure.domain, failure.code)
    }

    private func encoded<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func encryptionContext(uid: String, collection: String, id: String) -> Data {
        Data("TANOSI-FIREBASE-LIBRARY-V1|\(uid)|\(collection)|\(id)".utf8)
    }

    private func encryptedStorageMetadata() -> StorageMetadata {
        let metadata = StorageMetadata()
        metadata.contentType = "application/octet-stream"
        metadata.customMetadata = ["encryption": "AES-256-GCM", "version": "1"]
        return metadata
    }

    static func encryptionKey(uid: String, userDocument: DocumentReference) async throws -> Data {
        let keyReference = userDocument.collection("encryptionKeys").document("v1")
        let current = try await keyReference.getDocument()
        let key = try FirebaseLibraryEncryptionKey.value(for: uid, create: !current.exists)
        let fingerprint = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Firestore.firestore().runTransaction({ transaction, errorPointer -> Any? in
                do {
                    let document = try transaction.getDocument(keyReference)
                    if let registered = document.data()?["fingerprint"] as? String {
                        guard registered == fingerprint else {
                            errorPointer?.pointee = NSError(domain: "FirebaseLibraryEncryptionKey", code: 1)
                            return nil
                        }
                    } else {
                        transaction.setData(["fingerprint": fingerprint, "schemaVersion": 1,
                                             "createdAt": FieldValue.serverTimestamp()], forDocument: keyReference)
                    }
                    return nil
                } catch {
                    errorPointer?.pointee = error as NSError
                    return nil
                }
        }, completion: { _, error in
            if let error = error as NSError?, error.domain == "FirebaseLibraryEncryptionKey" {
                    continuation.resume(throwing: FirebaseLibrarySyncFailure.encryptionKeyUnavailable)
                } else if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
        return key
    }

    private func readManifest(uid: String) -> SyncManifest {
        guard let data = defaults.data(forKey: "tanosi.firebase.manifest.v3.\(uid)") else { return SyncManifest() }
        return (try? JSONDecoder().decode(SyncManifest.self, from: data)) ?? SyncManifest()
    }
    private func saveManifest(_ value: SyncManifest, uid: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: "tanosi.firebase.manifest.v3.\(uid)")
    }
}

private enum FirebaseLibraryEncryptionKey {
    private static func query(uid: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.tanoci.firebase-library",
         kSecAttrAccount as String: uid,
         kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
    }

    static func value(for uid: String) throws -> Data {
        try value(for: uid, create: true)
    }

    static func value(for uid: String, create: Bool) throws -> Data {
        var search = query(uid: uid)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        search[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecSuccess {
            guard let key = result as? Data, key.count == 32 else { throw FirebaseLibrarySyncFailure.encryptionKeyUnavailable }
            return key
        }
        guard status == errSecItemNotFound, create else {
            NSLog("[FirebaseLibrarySync] Keychain read failed: %ld", Int(status))
            throw FirebaseLibrarySyncFailure.encryptionKeyUnavailable
        }
    return try FirebaseLibraryEncryptionKey.create(for: uid)
    }

    private static func create(for uid: String) throws -> Data {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var attributes = query(uid: uid)
        attributes[kSecValueData as String] = key
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let added = SecItemAdd(attributes as CFDictionary, nil)
        if added == errSecDuplicateItem { return try value(for: uid) }
        guard added == errSecSuccess else {
            NSLog("[FirebaseLibrarySync] Keychain write failed: %ld", Int(added))
            throw FirebaseLibrarySyncFailure.encryptionKeyUnavailable
        }
        return key
    }

    static func delete(uid: String) {
        SecItemDelete(query(uid: uid) as CFDictionary)
    }
}

private struct SyncManifest: Codable {
    var entries: [String: StoredEntry] = [:]
}
private struct StoredEntry: Codable {
    var payloadHash: String?
    var photoHash: String?
    var audioHash: String?
}

@MainActor enum AccountLifecycle {
    enum Failure: LocalizedError {
        case noUser, personalizationDeleteFailed
        case accountDeletionFailed

        var errorDescription: String? {
            switch self {
            case .noUser: "로그인 정보를 찾지 못했어요. 다시 로그인해 주세요."
            case .personalizationDeleteFailed: "서버 개인화 기록을 삭제하지 못했어요. 다시 시도해 주세요."
            case .accountDeletionFailed: "계정과 Firebase 데이터를 모두 삭제하지 못했어요. 잠시 후 다시 탈퇴를 시도해 주세요. 탈퇴가 끝날 때까지 클라우드 저장은 멈출 수 있어요."
            }
        }
    }

    /// Sends the one-time code of a fresh Sign in with Apple to the server, which keeps the
    /// Apple grant so `deleteAccountData` can revoke it later without asking Apple again.
    /// The sign-in itself already succeeded, so a failure here is only logged.
    static func storeAppleSignIn(authorizationCode code: String) async {
        do {
            _ = try await Functions.functions(region: "asia-northeast3")
                .httpsCallable("storeAppleSignIn").call(["code": code])
        } catch {
            NSLog("[AccountLifecycle] Apple sign-in store failed: %@", (error as NSError).domain)
        }
    }

    /// The sign-in method shown as "마지막 로그인"; cleared when the account is withdrawn.
    nonisolated static let lastSignInProviderKey = "tanosi.last-sign-in-provider.v1"

    static func signOut(sync: FirebaseLibrarySync?) throws {
        AccountStateBackup.cancelPending()
        // #436: 로그아웃한 계정의 Claude·ChatGPT 요청 알림이 이 휴대폰에 오지 않게 한다.
        ClaudeBridgeClient.shared.forgetPushToken()
        try Auth.auth().signOut()
        // Keep the cloud consent: signing out is not a choice to stop cloud storage, and the
        // same account must find its library again after signing back in.
        sync?.pause()
        GmailChatIntegration.shared.signOut()
        GIDSignIn.sharedInstance.signOut()
        PhoneUserProfileStore.shared.load(userID: nil)
    }

    static func withdraw(sync: FirebaseLibrarySync?, personalization: PhoneHermesPersonalization) async throws {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { throw Failure.noUser }
        // No account-state write may land after the server deleted everything.
        AccountStateBackup.suspended = true
        AccountStateBackup.cancelPending()
        defer { AccountStateBackup.suspended = false }
        let providers = Set(user.providerData.map(\.providerID))
        // The Apple grant is revoked by `deleteAccountData` with the token kept at sign-in,
        // so Apple accounts withdraw at once like Google ones, without another Apple sheet.
        if personalization.state.paired {
            guard try await personalization.service.delete() else {
                throw Failure.personalizationDeleteFailed
            }
        }

        let wasSyncing = sync?.enabled == true
        sync?.stop()
        ClaudeBridgeClient.shared.forgetPushToken() // #436
        let uid = user.uid
        do {
            do {
                _ = try await Functions.functions(region: "asia-northeast3")
                    .httpsCallable("deleteAccountData").call()
            } catch {
                throw Failure.accountDeletionFailed
            }
            if providers.contains("google.com") {
                // Revoke the app's Google grant first: the Gmail sign-out below clears the
                // stored Google session, after which there is nothing left to revoke. The
                // account itself is already deleted, so a failure here is only logged.
                if GIDSignIn.sharedInstance.currentUser == nil {
                    _ = try? await GIDSignIn.sharedInstance.restorePreviousSignIn()
                }
                if GIDSignIn.sharedInstance.currentUser != nil {
                    do { try await GIDSignIn.sharedInstance.disconnect() }
                    catch { NSLog("[AccountLifecycle] Google disconnect failed: %@", (error as NSError).domain) }
                }
            }
            clearLocalData(uid: uid)
            if Auth.auth().currentUser != nil { try? Auth.auth().signOut() }
            if GmailChatIntegration.shared.isConnected {
                try? await GmailChatIntegration.shared.disconnect()
            } else {
                GmailChatIntegration.shared.signOut()
            }
            GIDSignIn.sharedInstance.signOut()
        } catch {
            // The account still exists when the server refused; keep its cloud storage on.
            if wasSyncing { sync?.start() }
            throw error
        }
    }
}

extension AccountLifecycle {
    /// Removes everything this device kept for a withdrawn account. The first account on a
    /// device keeps its files at the top of each folder while later accounts live under
    /// `Accounts/`, so for that first account only its own files are removed, never the
    /// `Accounts/` folder of other accounts.
    static func clearLocalData(uid: String) {
        let files = FileManager.default
        let store = PhoneUserProfileStore.shared
        let owner = store.registeredDeviceDataOwnerID
        let support = URL.applicationSupportDirectory
        func wipe(_ directory: URL, sharedRoot: Bool) {
            guard files.fileExists(atPath: directory.path) else { return }
            if sharedRoot {
                for child in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                where child.lastPathComponent != "Accounts" { try? files.removeItem(at: child) }
            } else {
                try? files.removeItem(at: directory)
            }
        }
        func accountFolder(_ root: URL) -> (url: URL, sharedRoot: Bool) {
            let url = AccountDataDirectory.url(for: uid, legacyOwnerID: owner, root: root)
            return (url, url.standardizedFileURL == root.standardizedFileURL)
        }

        let tanosi = support.appendingPathComponent("Tanosi", isDirectory: true)
        let accountRoot = accountFolder(tanosi).url
        for name in ["Library", "PersonalContext", "Meetings", "VoiceMemos", "PhoneContext"] {
            try? files.removeItem(at: accountRoot.appendingPathComponent(name, isDirectory: true))
        }
        let captures = tanosi.appendingPathComponent("ImportedCaptures", isDirectory: true)
        let captureFolder = accountFolder(captures)
        wipe(captureFolder.url, sharedRoot: captureFolder.sharedRoot)
        // Captures made before an owner was registered used the isolated folder.
        wipe(AccountDataDirectory.isolatedURL(for: uid, root: captures), sharedRoot: false)
        let personalization = accountFolder(support.appendingPathComponent("TANOCI/DeviceLocal", isDirectory: true))
        wipe(personalization.url, sharedRoot: personalization.sharedRoot)
        try? files.removeItem(at: AccountDataDirectory.isolatedURL(for: uid, root: support)
            .appendingPathComponent("translation-session-history.plist"))
        GalleryPhotoLocations.shared.removeAll(userID: uid)
        FirebaseLibraryEncryptionKey.delete(uid: uid)

        // Settings: keys named with the account ID, and for the first account the plain keys.
        let defaults = UserDefaults.standard
        // A withdrawn account has no "last sign-in" to point at.
        defaults.removeObject(forKey: lastSignInProviderKey)
        defaults.removeObject(forKey: "tanosi.google-revoke-pending.v1")
        store.remove(userID: uid)
        for key in defaults.dictionaryRepresentation().keys where key.contains(uid) {
            defaults.removeObject(forKey: key)
        }
        if owner == uid {
            for key in [AccountStateBackup.guideDecisionKey, FirebaseLibrarySync.consentKey, FirebaseLibrarySync.decisionKey,
                        "tanoci.conversation-state.v1"] {
                defaults.removeObject(forKey: key)
            }
        }
        // The withdrawn ID stays registered as the device owner on purpose: a new account
        // then gets fresh, separate folders instead of the emptied top-level ones.
    }
}

enum AccountStateBackupFailure: Error { case unreadable }

/// Account settings that used to live only in UserDefaults and vanished with a reinstall.
struct AccountStateSnapshot: Codable, Equatable {
    var profile: UserProfile?
    var guideCompleted = false
    var cloudConsent: Bool?
    var calendarDecided = false
    var albums: Data?
    var favorites: [String]?
    var galleryLocations: Data?
}

/// Keeps the account state encrypted in `users/{uid}/accountState/main` so a reinstalled
/// app can continue as the same account after signing in. Only stored while cloud storage is on.
@MainActor enum AccountStateBackup {
    nonisolated static let guideDecisionKey = "tanosi.first-use-guide.v3"
    nonisolated static let calendarDecisionKey = "tanosi.calendar-entry-decision.v1"
    private static var pending: Task<Void, Never>?
    /// Bumped by every new request and by cancellation; a write from an older request is dropped.
    private static var generation = 0
    /// Set while an account is being withdrawn.
    static var suspended = false

    static func cancelPending() {
        generation += 1
        pending?.cancel()
        pending = nil
    }

    private static func context(uid: String) -> Data {
        Data("TANOSI-FIREBASE-LIBRARY-V1|\(uid)|accountState|main".utf8)
    }

    private static func document(uid: String) -> DocumentReference {
        Firestore.firestore().collection("users").document(uid).collection("accountState").document("main")
    }

    /// The calendar "later" choice per account; the shared key only drives this device's screen.
    static func calendarDecisionKey(uid: String) -> String {
        PhoneUserProfileStore.shared.accountScopedKey(calendarDecisionKey + ".account", userID: uid)
    }

    private static func pendingLocationsKey(uid: String) -> String { "tanosi.account-state.pending-locations.v1.\(uid)" }

    private static func consentGiven(uid: String, defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: PhoneUserProfileStore.shared.accountScopedKey(FirebaseLibrarySync.consentKey, userID: uid))
    }

    /// True when this install already holds any account state for the user.
    static func hasLocalState(uid: String, defaults: UserDefaults = .standard) -> Bool {
        PhoneUserProfileStore.shared.storedProfile(userID: uid) != nil
            || defaults.bool(forKey: PhoneUserProfileStore.shared.peekAccountScopedKey(guideDecisionKey, userID: uid))
            || FirebaseLibrarySync.hasConsentDecision(userID: uid, defaults: defaults)
    }

    /// `locationsReadable` is false when a location file exists but could not be read or is
    /// too large to send; the caller must then keep the locations already in the cloud.
    static func current(uid: String, defaults: UserDefaults = .standard) -> (snapshot: AccountStateSnapshot, locationsReadable: Bool) {
        let store = PhoneUserProfileStore.shared
        var snapshot = AccountStateSnapshot()
        snapshot.profile = store.storedProfile(userID: uid)
        snapshot.guideCompleted = defaults.bool(forKey: store.accountScopedKey(guideDecisionKey, userID: uid))
        if FirebaseLibrarySync.hasConsentDecision(userID: uid, defaults: defaults) {
            snapshot.cloudConsent = consentGiven(uid: uid, defaults: defaults)
        }
        snapshot.calendarDecided = defaults.bool(forKey: calendarDecisionKey(uid: uid))
        snapshot.albums = defaults.data(forKey: "gallery-albums-\(uid)-list")
        snapshot.favorites = defaults.stringArray(forKey: "gallery-albums-\(uid)-favorites")
        var readable = true
        if let pending = defaults.data(forKey: pendingLocationsKey(uid: uid)) {
            // Locations restored from the cloud but not yet saved here: try again, and send
            // the restored copy meanwhile instead of an empty list.
            if GalleryPhotoLocations.shared.restore(pending, userID: uid) {
                defaults.removeObject(forKey: pendingLocationsKey(uid: uid))
            } else {
                snapshot.galleryLocations = pending
                return (snapshot, true)
            }
        }
        switch GalleryPhotoLocations.shared.backupData(userID: uid) {
        case .none: break
        case .some(.some(let data)) where data.count <= 700_000: snapshot.galleryLocations = data
        case .some: readable = false
        }
        return (snapshot, readable)
    }

    static func apply(_ snapshot: AccountStateSnapshot, uid: String, defaults: UserDefaults = .standard) {
        let store = PhoneUserProfileStore.shared
        if let profile = snapshot.profile { store.restore(profile, userID: uid) }
        if snapshot.guideCompleted { defaults.set(true, forKey: store.accountScopedKey(guideDecisionKey, userID: uid)) }
        if let consent = snapshot.cloudConsent { FirebaseLibrarySync.recordConsent(consent, defaults: defaults, userID: uid) }
        if snapshot.calendarDecided { defaults.set(true, forKey: calendarDecisionKey(uid: uid)) }
        if let albums = snapshot.albums, defaults.data(forKey: "gallery-albums-\(uid)-list") == nil {
            defaults.set(albums, forKey: "gallery-albums-\(uid)-list")
        }
        if let favorites = snapshot.favorites, defaults.stringArray(forKey: "gallery-albums-\(uid)-favorites") == nil {
            defaults.set(favorites, forKey: "gallery-albums-\(uid)-favorites")
        }
        if let locations = snapshot.galleryLocations, !GalleryPhotoLocations.shared.restore(locations, userID: uid) {
            // Keep them until they are saved here, so the next backup cannot drop them.
            defaults.set(locations, forKey: pendingLocationsKey(uid: uid))
        }
        NSLog("[AccountStateBackup] restored account state")
    }

    /// nil means the server confirmed the account has no stored state. Throws when it could
    /// not be read (network, or the encryption key is not on this device).
    static func fetch(uid: String) async throws -> AccountStateSnapshot? {
        let stored = try await document(uid: uid).getDocument(source: .server)
        guard stored.exists else { return nil }
        // A document that exists but cannot be read is not "no backup".
        guard let payload = stored.data()?["payload"] as? Data else { throw AccountStateBackupFailure.unreadable }
        let key = try FirebaseLibraryEncryptionKey.value(for: uid, create: false)
        let plain = try FirebasePayloadCipher.open(payload, key: key, authenticating: context(uid: uid))
        return try JSONDecoder().decode(AccountStateSnapshot.self, from: plain)
    }

    /// Coalesces several quick changes into one write. A failed write is retried with a
    /// growing delay until it succeeds, a newer change replaces it, or the user signs out.
    static func schedule() { schedule(after: .seconds(2), attempt: 0) }

    private static func schedule(after delay: Duration, attempt: Int) {
        generation += 1
        let ticket = generation
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, ticket == generation else { return }
            let stored = await push(ticket: ticket)
            guard !stored, !Task.isCancelled, ticket == generation, attempt < 6 else { return }
            schedule(after: .seconds(min(600, 30 << attempt)), attempt: attempt + 1)
        }
    }

    /// Returns false only for a failure worth retrying.
    private static func push(ticket: Int, defaults: UserDefaults = .standard) async -> Bool {
        guard !suspended, let user = Auth.auth().currentUser, !user.isAnonymous else { return true }
        let uid = user.uid
        guard consentGiven(uid: uid, defaults: defaults) else { return true }
        var (snapshot, locationsReadable) = current(uid: uid, defaults: defaults)
        do {
            if !locationsReadable {
                // Keep the locations already backed up instead of erasing them.
                snapshot.galleryLocations = try await fetch(uid: uid)?.galleryLocations
            }
            let userDocument = Firestore.firestore().collection("users").document(uid)
            let key = try await FirebaseLibrarySync.encryptionKey(uid: uid, userDocument: userDocument)
            let payload = try FirebasePayloadCipher.seal(JSONEncoder().encode(snapshot), key: key, authenticating: context(uid: uid))
            // Re-check right before writing: a newer change, a sign-out, a withdrawal or a
            // withdrawn cloud consent may all have happened while waiting for the key.
            guard ticket == generation, !Task.isCancelled, !suspended, Auth.auth().currentUser?.uid == uid,
                  consentGiven(uid: uid, defaults: defaults) else { return true }
            try await document(uid: uid).setData([
                "payload": payload,
                "updatedAt": FieldValue.serverTimestamp(),
                "schemaVersion": 1
            ])
            NSLog("[AccountStateBackup] account state stored")
            return true
        } catch {
            let failure = error as NSError
            NSLog("[AccountStateBackup] store failed: %@ (%ld)", failure.domain, failure.code)
            return false
        }
    }
}
