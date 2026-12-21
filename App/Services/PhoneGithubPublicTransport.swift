import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TanosiCore

/// Fixed HTTPS endpoint, request-local sessions and 2.5-second bounded physical
/// IO. No redirects, shared cookies, credentials, disk cache or payload logging.
struct PhoneGithubPublicTransport: GithubPublicTransport {
    let configuration: @Sendable () -> URLSessionConfiguration
    init(configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) { self.configuration = configuration }
    func get(_ request: GithubPublicRequest) async throws -> GithubPublicResponse {
        let operation = GithubHTTPQuery(configuration: configuration)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let response = try await operation.run(request)
            try Task.checkCancellation(); return response
        } onCancel: { operation.finish(.failure(CancellationError())) }
    }
}

private enum GithubHTTPFailure: Error { case transport, invalidResponse, timeout }
final class GithubHTTPQuery: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock(), configuration: @Sendable () -> URLSessionConfiguration
    private var finished = false, receivedResponse = false, status = 0
    private var buffer = Data(), expectedURL: URL?, maximumBytes = 0
    private var session: URLSession?, task: URLSessionDataTask?, continuation: CheckedContinuation<GithubPublicResponse, Error>?
    init(configuration: @escaping @Sendable () -> URLSessionConfiguration) { self.configuration = configuration; super.init() }
    func run(_ request: GithubPublicRequest) async throws -> GithubPublicResponse {
        try await withCheckedThrowingContinuation { callback in
            lock.lock()
            guard !finished, continuation == nil else { lock.unlock(); callback.resume(throwing: CancellationError()); return }
            continuation = callback; expectedURL = request.url; maximumBytes = MainPublicGithubSearch.maximumResponseBytes
            let settings = configuration(); settings.httpCookieStorage = nil; settings.httpShouldSetCookies = false
            settings.urlCredentialStorage = nil; settings.urlCache = nil; settings.httpAdditionalHeaders = nil
            settings.requestCachePolicy = .reloadIgnoringLocalCacheData
            settings.timeoutIntervalForRequest = 2; settings.timeoutIntervalForResource = 2.5
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: settings, delegate: self, delegateQueue: queue); self.session = session
            var urlRequest = URLRequest(url: request.url); urlRequest.httpMethod = "GET"
            urlRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            urlRequest.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
            urlRequest.setValue("Tanosi-Public-Repository-Search", forHTTPHeaderField: "User-Agent")
            urlRequest.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            let task = session.dataTask(with: urlRequest); self.task = task; task.resume(); lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.finish(.failure(GithubHTTPFailure.timeout)) }
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); let active = !finished, expected = expectedURL, limit = maximumBytes; lock.unlock()
        guard active, let http = response as? HTTPURLResponse, http.url == expected else {
            completionHandler(.cancel); finish(.failure(GithubHTTPFailure.invalidResponse)); return
        }
        if http.statusCode != 200 {
            // Do not read or expose unsuccessful server bodies.
            finish(.success(.init(status: http.statusCode))); completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= limit, response.mimeType?.lowercased() == "application/json" else {
            completionHandler(.cancel); finish(.failure(GithubHTTPFailure.invalidResponse)); return
        }
        lock.lock(); receivedResponse = !finished; status = http.statusCode; let accept = !finished; lock.unlock()
        completionHandler(accept ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); guard !finished else { lock.unlock(); return }
        guard receivedResponse, data.count <= maximumBytes - buffer.count else { lock.unlock(); finish(.failure(GithubHTTPFailure.invalidResponse)); return }
        buffer.append(data); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil); finish(.success(.init(status: response.statusCode)))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : GithubHTTPFailure.transport))
        } else {
            lock.lock(); let valid = receivedResponse, bytes = buffer, code = status; lock.unlock()
            finish(valid ? .success(.init(status: code, body: bytes)) : .failure(GithubHTTPFailure.invalidResponse))
        }
    }
    func finish(_ result: Result<GithubPublicResponse, Error>) {
        lock.lock(); guard !finished else { lock.unlock(); return }; finished = true
        let callback = continuation, session = session, task = task
        continuation = nil; self.session = nil; self.task = nil; buffer = Data(); expectedURL = nil
        lock.unlock(); task?.cancel(); session?.invalidateAndCancel(); callback?.resume(with: result)
    }
}
