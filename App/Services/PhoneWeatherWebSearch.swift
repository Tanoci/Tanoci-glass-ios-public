import Foundation
import TanosiCore

/// Owns a separate bounded region lookup so weather cannot discard the
/// public-search turn's registered navigation places or source receipt.
@MainActor final class PhoneWeatherWebSearch {
    private let location: PhoneSearchLocation
    private let research: MainRegionalSearch.Provider
    private let access: ConversationReadAccess?
    private var job: Task<String, Error>?, epoch = UUID()
    init(location: PhoneSearchLocation? = nil, access: ConversationReadAccess? = nil, research: @escaping MainRegionalSearch.Provider) {
        self.location = location ?? PhoneSearchLocation(access:access); self.research = research; self.access = access
    }
    static func live(configuration: VoiceConfiguration = .read(), installationID: String, access: ConversationReadAccess? = nil) -> PhoneWeatherWebSearch {
        let native = PhonePublicResearch(configuration: configuration)
        return .init(access:access,research: { try await native.search($0, installationID: installationID).json() })
    }
    func search(budgetMS: Int = 37_000) async throws -> String {
        try Task.checkCancellation(); guard job == nil else { throw VoiceFailure.busy }
        let ticket = epoch, location = location, owner = access?.owner
        let current: @MainActor () throws -> Void = { [self] in
            try Task.checkCancellation()
            guard ticket == epoch, access?.permits(owner) ?? true else { throw CancellationError() }
        }
        try current()
        let regional = try MainRegionalSearch(localConfigured: { false }, localSearch: { _ in throw VoiceFailure.invalidProtocol },
            region: { try await current(); let value = try await location.read().location; try await current(); return value }, research: { [research] query in
                try await current(); let value = try await research(query); try await current(); return value
            }, budgetMS: budgetMS)
        let task = Task { try await regional.search(WeatherSearchFallback.query) }; job = task
        defer { job = nil }
        return try await withTaskCancellationHandler {
            let raw = try await task.value; try Task.checkCancellation()
            try current(); return raw
        } onCancel: { task.cancel() }
    }
    func cancel() { epoch = UUID(); job?.cancel(); location.cancel() }
}
