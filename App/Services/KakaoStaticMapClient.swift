import Foundation
import ImageIO
import TanosiCore

actor KakaoStaticMapClient: KakaoMapProviding {
    private let settings: KakaoMapSettings
    init(settings: KakaoMapSettings) { self.settings = settings }
    func image(_ viewport: KakaoMapViewport) async throws -> Data {
        let credential = try await settings.credential()
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCache = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 6; config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = KakaoStaticMapPolicy.url(viewport)
        var request = URLRequest(url: url); request.httpMethod = "GET"
        request.setValue("KakaoAK " + credential.key, forHTTPHeaderField: "Authorization")
        request.setValue("image/png", forHTTPHeaderField: "Accept")
        do {
            try await settings.require(credential.revision)
            let (bytes, response) = try await session.bytes(for: request)
            try Task.checkCancellation(); try await settings.require(credential.revision)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw KakaoMapFailure.unavailable }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw KakaoMapFailure.authorization
            case 429: throw KakaoMapFailure.rateLimit
            default: throw KakaoMapFailure.unavailable
            }
            guard response.mimeType?.lowercased() == "image/png", response.expectedContentLength <= KakaoStaticMapPolicy.maximumBytes else { throw KakaoMapFailure.invalidImage }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < KakaoStaticMapPolicy.maximumBytes else { throw KakaoMapFailure.invalidImage }
                data.append(byte)
            }
            try KakaoStaticMapPolicy.validateImageHeader(data)
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetStatus(source) == .statusComplete,
                  CGImageSourceGetCount(source) == 1,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                  image.width == 800, image.height == 560 else { throw KakaoMapFailure.invalidImage }
            try Task.checkCancellation(); try await settings.require(credential.revision)
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let failure as KakaoMapFailure { throw failure }
        catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.code == .timedOut ? KakaoMapFailure.timeout : KakaoMapFailure.unavailable
        } catch { throw KakaoMapFailure.unavailable }
    }
}
