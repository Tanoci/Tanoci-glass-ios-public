import Foundation
import Combine

enum GemmaModelPhase: Sendable, Equatable {
    case uninstalled, installed, downloading, verifying, loading, ready, measuring, stopping, failed
    var title: String {
        switch self {
        case .uninstalled: return "설치되지 않음"
        case .installed: return "설치됨 · 실행 대기"
        case .downloading: return "다운로드 중"
        case .verifying: return "파일 무결성 검증 중"
        case .loading: return "메모리에 불러오는 중"
        case .ready: return "사용 가능 · 기기 내부에서 실행"
        case .measuring: return "응답 생성 중"
        case .stopping: return "작업을 마무리하는 중"
        case .failed: return "오류가 발생했습니다"
        }
    }
}

/// Shared with the camera runtime. An operation remains owned after cancel
/// until its real file/network/native work has retired; no overlapping delete.
@MainActor final class GemmaModelController: ObservableObject {
    @Published private(set) var selected: GemmaModelKind
    @Published private(set) var phase: GemmaModelPhase = .uninstalled
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var message: String?
    @Published private(set) var warmOnStart: Bool
    @Published private(set) var isBusy = false
    @Published private(set) var runtimeBusy = false
    private let store: any GemmaModelStoring
    private let runtime: any GemmaModelRunning
    private let transport: any GemmaModelFetching
    private let defaults: UserDefaults
    private var task: Task<Void, Never>?
    private var startup: Task<Void, Never>?
    private var operationID: UUID?
    private var revision = UUID()
    private var deletePartialAfterStop = false
    private var canPause = false
    var artifact: GemmaModelArtifact { .model(selected) }
    var canStopDownload: Bool { isBusy && canPause && phase != .stopping }

    init(store: any GemmaModelStoring = GemmaModelStore(), runtime: any GemmaModelRunning,
         transport: any GemmaModelFetching = GemmaModelHTTPTransport(), defaults: UserDefaults = .standard,
         startAutomatically: Bool = true) {
        self.store = store; self.runtime = runtime; self.transport = transport; self.defaults = defaults
        selected = GemmaModelKind(rawValue: defaults.string(forKey: "tanoci.gemma.selected") ?? "") ?? .e2b
        warmOnStart = defaults.bool(forKey: "tanoci.gemma.warm-on-start")
        if startAutomatically && warmOnStart {
            let ticket = revision
            startup = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, let self, revision == ticket else { return }
                await loadIfInstalled(ticket: ticket)
            }
        }
    }

    func select(_ kind: GemmaModelKind) {
        guard !isBusy else { return }
        startup?.cancel(); revision = UUID(); selected = kind; message = nil
        defaults.set(kind.rawValue, forKey: "tanoci.gemma.selected")
        Task { await refresh() }
    }

    func refresh() async {
        guard !isBusy else { return }
        await updateSnapshot(ticket: revision)
    }

    private func updateSnapshot(ticket: UUID) async {
        let kind = selected
        do {
            let installed = try await store.installedFile(kind)
            let partial = try await store.partialBytes(kind)
            let ready = await runtime.readyModels(), busy = await runtime.isBusy()
            guard revision == ticket else { return }
            runtimeBusy = busy
            downloadedBytes = installed == nil ? partial : artifact.expectedBytes
            phase = ready.contains(kind) ? .ready : (installed == nil ? .uninstalled : .installed)
        } catch {
            guard revision == ticket else { return }
            phase = .failed; message = Self.message(for: error)
        }
    }

    func download() {
        start(.downloading, pausable: true) { [store, transport] kind, progress in
            _ = try await store.download(kind, using: transport, progress: progress)
            return "모델 설치와 무결성 검증을 완료했습니다."
        }
    }

    func importFile(_ source: URL) {
        start(.downloading, pausable: true) { [store] kind, progress in
            #if os(iOS)
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            #endif
            _ = try await store.importFile(kind, source: source, progress: progress)
            return "다운로드한 모델 파일을 검증하고 설치했습니다."
        }
    }

    func load() {
        start(.loading) { [store, runtime, weak self] kind, _ in
            guard let file = try await store.installedFile(kind) else { throw GemmaModelFailure.invalidFile }
            let ready = await runtime.readyModels()
            if !ready.contains(kind) { _ = try await runtime.load(kind, file: file) }
            let milliseconds = try await runtime.warmUp(kind)
            try Task.checkCancellation()
            self?.warmOnStart = true
            self?.defaults.set(true, forKey: "tanoci.gemma.warm-on-start")
            return "준비 완료 · 첫 요청 전 워밍업 \(Self.duration(milliseconds))"
        }
    }

    func unload() {
        start(.stopping) { [runtime] kind, _ in
            try await runtime.unload(kind)
            return "모델을 메모리에서 내렸습니다. 설치 파일은 유지됩니다."
        }
    }

    func delete() {
        start(.stopping) { [store, runtime] kind, _ in
            try await runtime.unload(kind)
            try await store.delete(kind)
            return "모델 파일을 기기에서 삭제했습니다."
        }
    }

    func benchmark() {
        start(.measuring) { [runtime] kind, _ in
            let times = try await runtime.benchmark(kind)
            guard times.count == 2 else { throw GemmaModelFailure.invalidOutput }
            return "모델 단독 응답 · 첫 \(Self.duration(times[0])) / 연속 \(Self.duration(times[1])) (STT·TTS 제외)"
        }
    }

    func pause(discardPartial: Bool = false) {
        guard canStopDownload else { return }
        deletePartialAfterStop = discardPartial; phase = .stopping
        message = "작업을 중지하고 파일을 닫는 중입니다."
        task?.cancel()
    }

    func discardPartial() {
        start(.stopping) { [store] kind, _ in
            try await store.discardPartial(kind)
            return "부분 다운로드를 삭제했습니다."
        }
    }

    func setWarmOnStart(_ enabled: Bool) {
        guard !isBusy else { return }
        startup?.cancel(); revision = UUID(); warmOnStart = enabled
        defaults.set(enabled, forKey: "tanoci.gemma.warm-on-start")
        if enabled {
            let ticket = revision
            startup = Task { await loadIfInstalled(ticket: ticket) }
        }
    }

    private func loadIfInstalled(ticket: UUID) async {
        guard warmOnStart, !isBusy, revision == ticket else { return }
        let file = try? await store.installedFile(selected)
        guard !Task.isCancelled, warmOnStart, !isBusy, revision == ticket, file != nil else { return }
        load()
    }

    private func start(_ phase: GemmaModelPhase, pausable: Bool = false,
                       operation: @escaping @MainActor (GemmaModelKind, @escaping @Sendable (GemmaInstallProgress) -> Void) async throws -> String) {
        guard !isBusy else { return }
        startup?.cancel(); revision = UUID()
        let ticket = UUID(), kind = selected
        operationID = ticket; isBusy = true; self.phase = phase; message = nil
        canPause = pausable; deletePartialAfterStop = false
        task = Task { [self] in
            do {
                let result = try await operation(kind, { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.operationID == ticket, self.phase != .stopping else { return }
                        switch progress {
                        case .copying(let bytes): self.downloadedBytes = bytes; self.phase = .downloading
                        case .verifying: self.phase = .verifying
                        }
                    }
                })
                message = result
            } catch is CancellationError {
                message = "다운로드를 일시 중지했습니다. 다시 누르면 이어받습니다."
            } catch { message = Self.message(for: error) }
            // The operation has retired. Seal progress/pause before awaiting
            // metadata so a late event cannot overwrite the terminal snapshot.
            operationID = nil; canPause = false
            if deletePartialAfterStop {
                do { try await store.discardPartial(kind); message = "부분 다운로드를 삭제했습니다." }
                catch { message = Self.message(for: error) }
            }
            await updateSnapshot(ticket: revision)
            operationID = nil; task = nil; isBusy = false; canPause = false
        }
    }

    private static func duration(_ milliseconds: Double) -> String {
        milliseconds < 1_000 ? "\(Int(milliseconds))ms" : String(format: "%.1f초", milliseconds / 1_000)
    }
    private static func message(for error: Error) -> String {
        if let error = error as? GemmaModelFailure { return error.message }
        switch error as? GemmaInstallFailure {
        case .busy: return "이전 모델 작업을 마무리하고 있어요."
        case .invalidFile: return "선택한 모델 파일을 확인해 주세요."
        case .invalidResponse: return "모델 다운로드 응답을 확인하지 못했습니다. 다시 시도해 주세요."
        case .incomplete: return "다운로드가 완료되지 않았습니다. 다시 누르면 이어받습니다."
        case .oversized: return "모델 파일 크기가 예상한 크기보다 큽니다."
        case .corrupt: return "모델 무결성 검증에 실패했습니다. 다시 다운로드해 주세요."
        case .existingInvalidModel: return "설치된 모델 파일이 손상됐습니다. 기기에서 모델 삭제 후 다시 설치해 주세요."
        case nil: return "모델 작업을 완료하지 못했습니다. 저장공간과 네트워크를 확인해 주세요."
        }
    }
}
