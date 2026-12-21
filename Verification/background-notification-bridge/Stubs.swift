import Foundation
@MainActor final class CaptureExportBackground {static let shared=CaptureExportBackground();func register(){}}
@MainActor final class WeatherPrefetchBackground {static let shared=WeatherPrefetchBackground();func register(){}}
enum CaptureLibrary {static let scratch=Scratch();struct Scratch {func prepare() async throws {}}}
