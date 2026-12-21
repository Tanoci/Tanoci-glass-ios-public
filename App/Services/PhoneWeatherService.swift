import Foundation
import UIKit
import TanosiCore

@MainActor final class PhoneWeatherService {
    private let location: PhoneWeatherLocation
    private let cityAlias: PhoneWeatherCityAlias
    private let access: ConversationReadAccess?
    private let defaults: UserDefaults
    private let client: MetNorwayWeatherClient
    private var repository: WeatherRepository?
    private var epoch = UUID(), lookupBusy = false, readBusy = false
    init(defaults: UserDefaults = .standard, client: MetNorwayWeatherClient = .init(), access: ConversationReadAccess? = nil) {
        self.client = client; self.defaults = defaults; self.access = access
        location = PhoneWeatherLocation(access: access, defaults: defaults); cityAlias = PhoneWeatherCityAlias(access: access)
    }
    private func repository(owner: UUID?, ticket: UUID) -> WeatherRepository {
        let key = PhoneWeatherLastLocation.cacheKey
        let defaults = defaults, client = client
        return WeatherRepository(load: { defaults.data(forKey: key) }, save: {
            if let data = $0 { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
        }, fetch: { [weak self] point in
            guard let self else { throw CancellationError() }
            try self.current(owner: owner, ticket: ticket)
            try await self.requireAccess(owner: owner, ticket: ticket)
            let result = try await client.fetch(point)
            try await self.requireAccess(owner: owner, ticket: ticket)
            return result
        })
    }
    func cancel() { epoch = UUID(); location.cancel(); repository?.cancelPending(); cityAlias.cancel() }
    private func current(owner: UUID?, ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == epoch else { throw CancellationError() }
        guard access?.permits(owner) ?? (UIApplication.shared.applicationState == .active) else { throw CancellationError() }
    }
    private func requireAccess(owner: UUID?, ticket: UUID) async throws {
        try current(owner: owner, ticket: ticket)
        let state = try await PhoneLocationState.read { false }
        try current(owner: owner, ticket: ticket)
        guard state.permission == .precise || state.permission == .approximate else {
            PhoneWeatherLastLocation.clear(defaults: defaults)
            throw WeatherFailure.permissionMissing
        }
        guard state.accessIssue == nil else {
            PhoneWeatherLastLocation.clear(defaults: defaults)
            throw WeatherFailure.locationUnavailable
        }
    }
    func read() async throws -> WeatherSnapshot {
        guard !readBusy else { throw WeatherFailure.failed }
        readBusy = true; defer { readBusy = false; repository = nil }
        let ticket = epoch, owner = access?.owner
        try await requireAccess(owner: owner, ticket: ticket)
        // Each physical read retains its original owner through permission probes,
        // network suspension and cache commit. A new conversation cannot adopt it.
        let repository = repository(owner: owner, ticket: ticket); self.repository = repository
        return try await withThrowingTaskGroup(of: WeatherSnapshot.self) { group in
            group.addTask { @MainActor [self] in
                try current(owner: owner, ticket: ticket)
                if let cached = repository.cached(maxAge: 3_600) { return cached }
                let point = try await location.read(); try Task.checkCancellation()
                try await requireAccess(owner: owner, ticket: ticket)
                return try await repository.current(point)
            }
            group.addTask { try await Task.sleep(nanoseconds: 12_000_000_000); throw WeatherFailure.timeout }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw WeatherFailure.failed }
            try current(owner: owner, ticket: ticket); return result
        }
    }
    func lookup(_ request: WeatherRequest) async throws -> WeatherAnswer {
        try Task.checkCancellation(); guard !lookupBusy else { throw WeatherFailure.failed }
        guard request.target != .clarification, request.date != .unsupported else { throw WeatherLookupFailure.placeUnclear }
        lookupBusy = true; defer { lookupBusy = false }; let ticket = epoch, owner = access?.owner
        func current() throws { try self.current(owner: owner, ticket: ticket) }
        return try await withThrowingTaskGroup(of: WeatherAnswer.self) { group in
            group.addTask { @MainActor [self] in
                try current()
                let point: WeatherCoordinate, name: String?, timeZone: TimeZone
                switch request.target {
                case .current:
                    try await requireAccess(owner: owner, ticket: ticket); try current()
                    if let saved = PhoneWeatherLastLocation.latest(defaults: defaults) { point = saved }
                    else { point = try await location.read() }
                    try current(); name = nil; timeZone = .current
                    try await requireAccess(owner: owner, ticket: ticket); try current()
                case .named(let value):
                    guard let query = NamedWeatherLocationPolicy.query(value) else { throw WeatherLookupFailure.placeUnclear }
                    let matches = try await cityAlias.read(query.city, countryCode: query.countryCode)
                    guard let place = NamedWeatherLocationPolicy.uniqueAlias(matches),
                          let identifier = place.timeZoneIdentifier, let zone = TimeZone(identifier: identifier) else {
                        throw WeatherLookupFailure.placeUnclear
                    }
                    try current(); point = try .init(latitude: place.latitude, longitude: place.longitude); name = value; timeZone = zone
                case .clarification: throw WeatherLookupFailure.placeUnclear
                }
                let forecast = try await client.forecast(point, timeZone: timeZone); try current()
                if request.needsPhoneLocation { try await requireAccess(owner: owner, ticket: ticket); try current() }
                // Date-specific and public named-place results never replace the
                // wearer's current-weather cache or use a stale brief as a forecast.
                return try forecast.answer(date: request.date, placeName: name, temperature: request.temperature, metric: request.metric)
            }
            group.addTask { try await Task.sleep(nanoseconds: 28_000_000_000); throw WeatherFailure.timeout }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw WeatherFailure.failed }; try current(); return result
        }
    }
}
