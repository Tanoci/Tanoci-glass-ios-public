import Foundation
#if canImport(FirebaseFunctions)
import FirebaseAuth
import FirebaseFunctions
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TanosiCore

/// Fixed HTTPS endpoint, request-local sessions and bounded physical
/// IO. No redirects, shared cookies, credentials, disk cache or payload logging.
struct PhoneKakaoEvidenceTransport: KakaoEvidenceTransport {
    let searchConsent: NavigationConsentGate, coordinateConsent: NavigationConsentGate
    let configuration: @Sendable () -> URLSessionConfiguration
    init(searchConsent: NavigationConsentGate, coordinateConsent: NavigationConsentGate, configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        self.searchConsent = searchConsent; self.coordinateConsent = coordinateConsent; self.configuration = configuration
    }
    func send(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse {
        try Task.checkCancellation()
        let ticket = try await searchConsent.ticket()
        let coordinateTicket = request.containsCoordinates ? try await coordinateConsent.ticket() : nil
        try Task.checkCancellation()
        #if canImport(FirebaseFunctions)
        try await searchConsent.require(ticket)
        if let coordinateTicket { try await coordinateConsent.require(coordinateTicket) }
        guard Auth.auth().currentUser?.isAnonymous == false else { throw KakaoEvidenceFailure.authorization }
        let callable = Functions.functions(region: "asia-northeast3").httpsCallable("kakaoProxy")
        callable.timeoutInterval = Double(totalTimeoutMS) / 1_000
        let result = try await callable.call(["operation": "searchEvidence", "params":
                                              ["path": request.path, "encodedQuery": request.encodedQuery]])
        try await searchConsent.require(ticket)
        if let coordinateTicket { try await coordinateConsent.require(coordinateTicket) }
        try Task.checkCancellation()
        guard JSONSerialization.isValidJSONObject(result.data) else { throw KakaoEvidenceFailure.invalidResponse }
        let body = try JSONSerialization.data(withJSONObject: result.data)
        guard body.count <= KakaoSearchRequest.maximumResponseBytes else { throw KakaoEvidenceFailure.responseTooLarge }
        return .init(status: 200, body: body)
        #else
        let operation = KakaoHTTPQuery(configuration: configuration)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await searchConsent.require(ticket)
            if let coordinateTicket { try await coordinateConsent.require(coordinateTicket) }
            try Task.checkCancellation()
            let response = try await operation.run(request, timeoutMS: timeoutMS, totalTimeoutMS: totalTimeoutMS)
            try await searchConsent.require(ticket)
            if let coordinateTicket { try await coordinateConsent.require(coordinateTicket) }
            try Task.checkCancellation(); return response
        } onCancel: { operation.finish(.failure(CancellationError())) }
        #endif
    }
}

private enum KakaoHTTPFailure: Error { case transport, invalidResponse, timeout }
final class KakaoHTTPQuery: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock(), configuration: @Sendable () -> URLSessionConfiguration
    private var finished = false, receivedResponse = false, status = 0
    private var buffer = Data(), expectedURL: URL?, maximumBytes = 0
    private var session: URLSession?, task: URLSessionDataTask?, continuation: CheckedContinuation<KakaoSearchResponse, Error>?
    init(configuration: @escaping @Sendable () -> URLSessionConfiguration) { self.configuration = configuration; super.init() }
    func run(_ request: KakaoSearchRequest, timeoutMS: Int, totalTimeoutMS: Int) async throws -> KakaoSearchResponse {
        let total = Double(max(250,min(8_000,totalTimeoutMS))) / 1_000
        let interval = min(total, Double(max(250,min(4_000,timeoutMS))) / 1_000)
        return try await withCheckedThrowingContinuation { callback in
            lock.lock()
            guard !finished, continuation == nil else { lock.unlock(); callback.resume(throwing: CancellationError()); return }
            continuation = callback; expectedURL = ServiceContract.kakaoURL; maximumBytes = KakaoSearchRequest.maximumResponseBytes
            let settings = configuration(); settings.httpCookieStorage = nil; settings.httpShouldSetCookies = false
            settings.urlCredentialStorage = nil; settings.urlCache = nil; settings.httpAdditionalHeaders = nil
            settings.requestCachePolicy = .reloadIgnoringLocalCacheData
            settings.timeoutIntervalForRequest = interval; settings.timeoutIntervalForResource = total
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: settings, delegate: self, delegateQueue: queue); self.session = session
            var urlRequest = URLRequest(url: ServiceContract.kakaoURL); urlRequest.httpMethod = "POST"; urlRequest.httpBody = request.brokerBody
            urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            let task = session.dataTask(with: urlRequest); self.task = task; task.resume(); lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + total) { [weak self] in self?.finish(.failure(KakaoHTTPFailure.timeout)) }
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); let active = !finished, expected = expectedURL, limit = maximumBytes; lock.unlock()
        guard active, let http = response as? HTTPURLResponse, http.url == expected else {
            completionHandler(.cancel); finish(.failure(KakaoHTTPFailure.invalidResponse)); return
        }
        if !(200...299).contains(http.statusCode) {
            // Do not read or expose unsuccessful server bodies.
            finish(.success(.init(status: http.statusCode))); completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= limit, response.mimeType?.lowercased() == "application/json" else {
            completionHandler(.cancel); finish(.failure(KakaoHTTPFailure.invalidResponse)); return
        }
        lock.lock(); receivedResponse = !finished; status = http.statusCode; let accept = !finished; lock.unlock()
        completionHandler(accept ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); guard !finished else { lock.unlock(); return }
        guard receivedResponse, data.count <= maximumBytes - buffer.count else { lock.unlock(); finish(.failure(KakaoHTTPFailure.invalidResponse)); return }
        buffer.append(data); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil); finish(.success(.init(status: response.statusCode)))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : KakaoHTTPFailure.transport))
        } else {
            lock.lock(); let valid = receivedResponse, bytes = buffer, code = status; lock.unlock()
            finish(valid ? .success(.init(status: code, body: bytes)) : .failure(KakaoHTTPFailure.invalidResponse))
        }
    }
    func finish(_ result: Result<KakaoSearchResponse, Error>) {
        lock.lock(); guard !finished else { lock.unlock(); return }; finished = true
        let callback = continuation, session = session, task = task
        continuation = nil; self.session = nil; self.task = nil; buffer = Data(); expectedURL = nil
        lock.unlock(); task?.cancel(); session?.invalidateAndCancel(); callback?.resume(with: result)
    }
}
