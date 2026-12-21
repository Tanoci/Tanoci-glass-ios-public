import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public model downloads only. No app tokens, cookies, shared URL cache or
/// private user content enter this session. Each operation owns its session.
struct GemmaModelHTTPTransport: GemmaModelFetching {
    func fetch(_ artifact: GemmaModelArtifact, offset: Int64,
               response: @escaping @Sendable (GemmaDownloadResponse) throws -> Void,
               chunk: @escaping @Sendable (Data) throws -> Void) async throws {
        guard artifact.downloadURL.scheme == "https", offset >= 0, offset < artifact.expectedBytes else {
            throw GemmaInstallFailure.invalidResponse
        }
        let operation = GemmaHTTPDownload(response: response, chunk: chunk)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await operation.run(url: artifact.downloadURL, offset: offset)
            try Task.checkCancellation()
        } onCancel: { operation.cancel() }
    }
}

private final class GemmaHTTPDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var redirects = 0
    private let onResponse: @Sendable (GemmaDownloadResponse) throws -> Void
    private let onChunk: @Sendable (Data) throws -> Void

    init(response: @escaping @Sendable (GemmaDownloadResponse) throws -> Void,
         chunk: @escaping @Sendable (Data) throws -> Void) {
        onResponse = response; onChunk = chunk
    }

    func run(url: URL, offset: Int64) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            guard !cancelled else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil; configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 6 * 60 * 60
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            self.session = session
            var request = URLRequest(url: url)
            request.setValue("TANOCI-iOS/1.0", forHTTPHeaderField: "User-Agent")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
            let task = session.dataTask(with: request); self.task = task
            task.resume(); lock.unlock()
        }
    }

    func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock()
        task?.cancel()
        // didCompleteWithError is the retirement receipt. Do not release the
        // store's file while queued delegate callbacks could still write it.
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); let stopped = cancelled || failure != nil; lock.unlock()
        guard !stopped, let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
            fail(GemmaInstallFailure.invalidResponse); completionHandler(.cancel); return
        }
        do {
            let lengthString = http.value(forHTTPHeaderField: "Content-Length")
            let length = lengthString.flatMap(Int64.init)
            guard lengthString == nil || (length != nil && length! >= 0) else { throw GemmaInstallFailure.invalidResponse }
            try onResponse(GemmaDownloadResponse(status: http.statusCode, contentLength: length,
                contentRange: http.value(forHTTPHeaderField: "Content-Range"),
                contentEncoding: http.value(forHTTPHeaderField: "Content-Encoding")))
            completionHandler(.allow)
        } catch { fail(error); completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); let stopped = cancelled || failure != nil; lock.unlock()
        guard !stopped else { return }
        do { try onChunk(data) } catch { fail(error); dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock(); redirects += 1; let allowed = !cancelled && failure == nil && redirects <= 8 && request.url?.scheme == "https"; lock.unlock()
        if !allowed { fail(GemmaInstallFailure.invalidResponse) }
        completionHandler(allowed ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let resultError: Error? = cancelled ? CancellationError() : (failure ?? error)
        let continuation = continuation; self.continuation = nil; self.task = nil; self.session = nil
        lock.unlock()
        session.finishTasksAndInvalidate()
        if let resultError { continuation?.resume(throwing: resultError) }
        else { continuation?.resume() }
    }

    private func fail(_ error: Error) {
        lock.lock(); if failure == nil { failure = error }; lock.unlock()
    }
}
