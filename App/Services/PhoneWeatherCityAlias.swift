@preconcurrency import CoreLocation
import Foundation
import UIKit
import TanosiCore

/// Public city text only. This forward geocoder never asks for phone location
/// permission, reads the GPS, or accepts a street/private-address query.
@MainActor final class PhoneWeatherCityAlias {
    private var coder: CLGeocoder?, pending: CheckedContinuation<[NamedWeatherPlace], Error>?
    private var deadline: Task<Void, Never>?
    private var ticket = UUID()
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let access: ConversationReadAccess?
    init(access: ConversationReadAccess? = nil, sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) { self.access = access; self.sleep = sleep }
    func read(_ name: String, countryCode: String?) async throws -> [NamedWeatherPlace] {
        try Task.checkCancellation(); guard pending == nil else { throw WeatherFailure.failed }
        let owner = access?.owner
        guard NamedWeatherLocationPolicy.query(name) != nil, access?.permits(owner) ?? (UIApplication.shared.applicationState == .active) else { return [] }
        let id = UUID(); ticket = id
        let values = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { callback in
                pending = callback; let coder = CLGeocoder(); self.coder = coder
                deadline = Task { [weak self, sleep] in
                    do { try await sleep(5_000_000_000); try Task.checkCancellation() } catch { return }
                    guard let self, ticket == id else { return }; finish(.success([]))
                }
                coder.geocodeAddressString(name, in: nil, preferredLocale: Locale(identifier: "en_US")) { [weak self] places, _ in
                    Task { @MainActor in
                        guard let self, self.ticket == id, self.pending != nil else { return }
                        guard self.access?.permits(owner) ?? (UIApplication.shared.applicationState == .active) else { self.finish(.success([])); return }
                        let results = (places ?? []).prefix(5).compactMap { place -> NamedWeatherPlace? in
                            guard let city = place.locality?.trimmingCharacters(in: .whitespacesAndNewlines), let country = place.isoCountryCode?.uppercased(),
                                  countryCode == nil || country == countryCode, let coordinate = place.location?.coordinate else { return nil }
                            let value = NamedWeatherPlace(name: city, countryCode: country, latitude: coordinate.latitude, longitude: coordinate.longitude, timeZoneIdentifier: place.timeZone?.identifier)
                            return value.valid ? value : nil
                        }
                        self.finish(.success(results))
                    }
                }
            }
        } onCancel: { [weak self] in Task { @MainActor in guard let self, ticket == id else { return }; cancel() } }
        try Task.checkCancellation(); return values
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ result: Result<[NamedWeatherPlace], Error>) {
        ticket = UUID(); deadline?.cancel(); deadline = nil; coder?.cancelGeocode(); coder = nil
        let callback = pending; pending = nil; callback?.resume(with: result)
    }
}
