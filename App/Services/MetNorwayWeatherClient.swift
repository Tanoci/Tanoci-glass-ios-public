import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TanosiCore

/// Sends the current fix only to MET Norway; response caching follows its Expires header.
struct MetNorwayWeatherClient {
    let configuration: @Sendable () -> URLSessionConfiguration
    init(configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) { self.configuration = configuration }
    func fetch(_ point: WeatherCoordinate) async throws -> WeatherBrief {
        try await forecast(point).brief
    }
    func forecast(_ point: WeatherCoordinate, timeZone: TimeZone = .current) async throws -> WeatherForecast {
        try MetNorwayContract.decodeForecast(await request(MetNorwayContract.url(point)), timeZone: timeZone)
    }
    private func request(_ url: URL) async throws -> Data {
        let operation = WeatherHTTPQuery(configuration: configuration)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let data = try await operation.run(url: url)
            try Task.checkCancellation()
            return data
        } onCancel: { operation.finish(.failure(CancellationError())) }
    }
}

final class WeatherHTTPQuery: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let cache = URLCache(memoryCapacity: 4_000_000, diskCapacity: 0)
    private let lock = NSLock()
    private var finished = false, receivedResponse = false
    private var buffer = Data(), url: URL?
    private var session: URLSession?, task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data, Error>?
    private let configuration: @Sendable () -> URLSessionConfiguration
    init(configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) { self.configuration = configuration; super.init() }
    func run(url: URL) async throws -> Data {
        guard Self.allowed(url) else { throw WeatherFailure.connection }
        return try await withCheckedThrowingContinuation { callback in
            lock.lock()
            guard !finished, continuation == nil else { lock.unlock(); callback.resume(throwing: CancellationError()); return }
            self.url = url; continuation = callback
            let configuration = configuration()
            configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil; configuration.urlCache = Self.cache
            configuration.requestCachePolicy = .useProtocolCachePolicy
            configuration.timeoutIntervalForRequest = 6; configuration.timeoutIntervalForResource = 6
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue); self.session = session
            var request = URLRequest(url: url); request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("TanociGlass/1.3.0 help@tanoci.com", forHTTPHeaderField: "User-Agent")
            let task = session.dataTask(with: request); self.task = task
            task.resume(); lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { [weak self] in self?.finish(.failure(WeatherFailure.timeout)) }
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); let active = !finished, expected = url; lock.unlock()
        guard active, let http = response as? HTTPURLResponse, http.url == expected, http.url.map(Self.allowed) == true else {
            finish(.failure(WeatherFailure.connection)); completionHandler(.cancel); return
        }
        guard (200...299).contains(http.statusCode) else { finish(.failure(WeatherHTTPFailure(status: http.statusCode))); completionHandler(.cancel); return }
        guard response.expectedContentLength <= MetNorwayContract.maximumBytes,
              response.mimeType?.lowercased() == "application/json" else { finish(.failure(WeatherFailure.format)); completionHandler(.cancel); return }
        lock.lock(); receivedResponse = !finished; let accept = !finished; lock.unlock()
        completionHandler(accept ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard receivedResponse, data.count <= MetNorwayContract.maximumBytes - buffer.count else {
            lock.unlock(); finish(.failure(WeatherFailure.format)); return
        }
        buffer.append(data); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil); finish(.failure(WeatherHTTPFailure(status: response.statusCode)))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: finish(.failure(CancellationError()))
            case .timedOut: finish(.failure(WeatherFailure.timeout))
            case .cannotFindHost, .dnsLookupFailed: finish(.failure(WeatherFailure.dns))
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: finish(.failure(WeatherFailure.tls))
            default: finish(.failure(WeatherFailure.connection))
            }
        } else if error != nil { finish(.failure(WeatherFailure.connection)) }
        else {
            lock.lock(); let valid = receivedResponse, bytes = buffer; lock.unlock()
            finish(valid ? .success(bytes) : .failure(WeatherFailure.format))
        }
    }
    func finish(_ result: Result<Data, Error>) {
        lock.lock(); guard !finished else { lock.unlock(); return }; finished = true
        let callback = continuation, session = session, task = task
        continuation = nil; self.session = nil; self.task = nil; buffer = Data(); url = nil
        lock.unlock()
        task?.cancel(); session?.invalidateAndCancel(); callback?.resume(with: result)
    }
    private static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return false }
        return url.host == "api.met.no" && url.path == "/weatherapi/locationforecast/2.0/complete"
    }
}
