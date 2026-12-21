import Foundation
import TanosiCore

/// One transfer owner's read-only HTTP client. The caller must establish and
/// retain the actual glasses Wi-Fi connection; a private URL alone proves none.
actor GlassesMediaHTTP {
    struct Download: Sendable {
        let temporaryURL: URL
        let byteCount: Int64
    }
    private let endpoint: GlassesMediaEndpoint
    private let session: URLSession
    private let indexSession: URLSession
    private var closed = false
    init(endpoint: GlassesMediaEndpoint) {
        self.endpoint = endpoint
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.waitsForConnectivity = true
        // #416: A 10-minute glasses video can take well over 3 minutes on the glasses Wi-Fi.
        // The old 180-second whole-file limit failed every video longer than about 2 minutes.
        // A stalled transfer still fails after 30 seconds without data.
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        config.urlCache = nil; config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        let indexConfig = URLSessionConfiguration.ephemeral
        indexConfig.allowsCellularAccess = false
        indexConfig.waitsForConnectivity = true
        // #422: 목록 파일은 작아서 평소 1초 안에 온다(기기 로그 index=580ms). 연결 직후 경로가 막힌 경우
        // 12초씩 3번 기다려 39초를 버렸다. 빨리 포기하고 안경 파일 모드를 다시 여는 쪽이 훨씬 빠르다.
        indexConfig.timeoutIntervalForRequest = 4
        indexConfig.timeoutIntervalForResource = 5
        indexConfig.httpShouldSetCookies = false; indexConfig.httpCookieStorage = nil
        indexConfig.urlCache = nil; indexConfig.urlCredentialStorage = nil
        indexSession = URLSession(configuration: indexConfig, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
    }
    func close() { closed = true; session.invalidateAndCancel(); indexSession.invalidateAndCancel() }
    func index(onRetry: @escaping @Sendable (Int) async -> Void = { _ in }) async throws -> GlassesMediaIndex {
        for attempt in 0..<3 {
            do { return try await readIndex() }
            catch {
                let failure = sanitized(error)
                guard failure as? GlassesTransferFailure == .network, attempt < 2 else { throw failure }
                await onRetry(attempt + 1)
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw GlassesTransferFailure.network
    }
    private func readIndex() async throws -> GlassesMediaIndex {
        try requireOpen()
        let url = endpoint.indexURL
        do {
            let (temporary, response) = try await indexSession.download(for: request(url))
            defer { try? FileManager.default.removeItem(at: temporary) }
            try requireOpen(); try validate(response, url: url)
            var budget = try GlassesMediaByteBudget(expected: response.expectedContentLength,
                maximum: Int64(GlassesMediaIndex.maximumBytes))
            let size = try FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber
            guard let size else { throw GlassesTransferFailure.incomplete }
            guard size.int64Value <= Int64(GlassesMediaIndex.maximumBytes) else { throw GlassesTransferFailure.tooLarge }
            try budget.append(count: size.intValue)
            try requireOpen(); try budget.finish(allowEmpty: true)
            let data = try Data(contentsOf: temporary)
            try requireOpen()
            guard Int64(data.count) == size.int64Value else { throw GlassesTransferFailure.incomplete }
            return try GlassesMediaIndex(data: data)
        } catch { throw sanitized(error) }
    }
    /// Physical shutter photos use URLSession's buffered transfer instead of per-byte iteration.
    func photo(name: String, onProgress: @escaping @Sendable (GlassesTransferProgress) async -> Void = { _ in }) async throws -> Data {
        try requireOpen()
        let url = try endpoint.fileURL(name)
        guard CaptureFormat(name: name)?.isPhoto == true else { throw GlassesTransferFailure.invalidIndex }
        do {
            let progressDelegate = GlassesDownloadProgressDelegate { progress in
                Task { await onProgress(progress) }
            }
            let (temporary, response) = try await session.download(for: request(url), delegate: progressDelegate)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try requireOpen(); try validate(response, url: url)
            let size = try FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber
            guard let size, size.int64Value > 0, size.int64Value <= CaptureFormat.jpeg.maximumBytes else {
                throw GlassesTransferFailure.incomplete
            }
            let data = try Data(contentsOf: temporary)
            try requireOpen()
            guard Int64(data.count) == size.int64Value else { throw GlassesTransferFailure.incomplete }
            return data
        } catch { throw sanitized(error) }
    }
    /// Successful return is a byte-transfer receipt only. Decoder/Photos/local
    /// repository acceptance must occur before displaying an imported item.
    /// The owner removes this temporary file after acceptance or cancellation.
    func download(name: String, onProgress: @escaping @Sendable (GlassesTransferProgress) async -> Void = { _ in }) async throws -> Download {
        try requireOpen()
        let url = try endpoint.fileURL(name)
        guard let format = CaptureFormat(name: name) else { throw GlassesTransferFailure.invalidIndex }
        let maximum = format.maximumBytes
        let temporary = try await CaptureLibrary.scratch.downloadURL()
        var retained = false
        defer {
            if !retained { try? FileManager.default.removeItem(at: temporary) }
        }
        do {
            try requireOpen()
            // URLSession writes directly to disk, avoiding a Swift per-byte loop
            // for large glasses videos.
            let progressDelegate = GlassesDownloadProgressDelegate { progress in
                Task { await onProgress(progress) }
            }
            let (downloadedURL, response) = try await session.download(for: request(url), delegate: progressDelegate)
            defer { try? FileManager.default.removeItem(at: downloadedURL) }
            try requireOpen(); try validate(response, url: url)
            var budget = try GlassesMediaByteBudget(expected: response.expectedContentLength, maximum: maximum)
            let attributes = try FileManager.default.attributesOfItem(atPath: downloadedURL.path)
            guard let size = (attributes[.size] as? NSNumber)?.int64Value else { throw GlassesTransferFailure.incomplete }
            guard size <= maximum else { throw GlassesTransferFailure.tooLarge }
            try budget.append(count: Int(size))
            try budget.finish()
            try requireOpen()
            do {
                try FileManager.default.moveItem(at: downloadedURL, to: temporary)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporary.path)
            } catch { throw GlassesTransferFailure.storage }
            try requireOpen()
            var meter = GlassesTransferMeter()
            if let sample = meter.sample(received: budget.received, expected: response.expectedContentLength,
                                         now: ProcessInfo.processInfo.systemUptime, force: true) {
                await onProgress(sample)
            }
            try requireOpen(); retained = true
            return Download(temporaryURL: temporary, byteCount: budget.received)
        } catch { throw sanitized(error) }
    }
    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"; request.allowsCellularAccess = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }
    private func validate(_ response: URLResponse, url: URL) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              http.value(forHTTPHeaderField: "Content-Range") == nil,
              http.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
            #if DEBUG
            NSLog("[TanosiBLE] FILE HTTP unexpected response status=%ld", (response as? HTTPURLResponse)?.statusCode ?? -1)
            #endif
            throw GlassesTransferFailure.network
        }
    }
    private func requireOpen() throws {
        try Task.checkCancellation()
        guard !closed else { throw GlassesTransferFailure.closed }
    }
    private func sanitized(_ error: Error) -> Error {
        if error is CancellationError { return CancellationError() }
        if let error = error as? GlassesTransferFailure { return error }
        if let error = error as? URLError, error.code == .cancelled { return CancellationError() }
        #if DEBUG
        let detail = error as NSError
        NSLog("[TanosiBLE] FILE HTTP request failed domain=%@ code=%ld", detail.domain, detail.code)
        #endif
        return GlassesTransferFailure.network
    }
}

private final class GlassesDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var meter = GlassesTransferMeter()
    private let report: @Sendable (GlassesTransferProgress) -> Void

    init(report: @escaping @Sendable (GlassesTransferProgress) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) { }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let sample = meter.sample(received: totalBytesWritten, expected: totalBytesExpectedToWrite,
                                  now: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        if let sample { report(sample) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
