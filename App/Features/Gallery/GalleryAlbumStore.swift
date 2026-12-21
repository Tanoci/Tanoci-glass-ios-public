import SwiftUI
import UIKit
import AVKit
import TanosiCore
import FirebaseAuth
import CoreLocation
import ImageIO
import CoreText
import MapKit
import Intents

struct TravelAlbum: Codable, Identifiable {
    var id = UUID()
    var name: String
    var date: Date
    var endDate: Date? = nil
    var music: GalleryMemoryMusic?

    var dateRangeLabel: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "yyyy. MM. dd."
        return "\(formatter.string(from: date)) ~ \(formatter.string(from: endDate ?? date))"
    }

    func contains(_ captured: Date) -> Bool {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: captured)
        return day >= calendar.startOfDay(for: date) && day <= calendar.startOfDay(for: endDate ?? date)
    }
}

@MainActor final class GalleryAlbumStore: ObservableObject {
    @Published private(set) var albums: [TravelAlbum] = []
    @Published private(set) var favorites: Set<String> = []
    private var key = ""

    init(userID: String?) { switchAccount(userID: userID) }

    func switchAccount(userID: String?) {
        guard let userID else {
            key = ""
            albums = []
            favorites = []
            return
        }
        key = "gallery-albums-\(userID)"
        albums = (UserDefaults.standard.data(forKey: key + "-list")).flatMap { try? JSONDecoder().decode([TravelAlbum].self, from: $0) } ?? []
        var assignedMusic = false
        for index in albums.indices where albums[index].music == nil {
            albums[index].music = GalleryMemoryMusic.soundtrackChoices.randomElement() ?? .serene
            assignedMusic = true
        }
        if assignedMusic, let data = try? JSONEncoder().encode(albums) {
            UserDefaults.standard.set(data, forKey: key + "-list")
        }
        favorites = Set(UserDefaults.standard.stringArray(forKey: key + "-favorites") ?? [])
    }

    func hasAlbum(named name: String) -> Bool {
        albums.contains { $0.name.localizedStandardCompare(name) == .orderedSame }
    }

    func add(name: String, startDate: Date, endDate: Date) {
        guard !key.isEmpty, !hasAlbum(named: name),
              Calendar.current.startOfDay(for: endDate) >= Calendar.current.startOfDay(for: startDate) else { return }
        albums.append(TravelAlbum(name: name, date: startDate, endDate: endDate,
                                  music: GalleryMemoryMusic.soundtrackChoices.randomElement() ?? .serene))
        if let data = try? JSONEncoder().encode(albums) { UserDefaults.standard.set(data, forKey: key + "-list"); AccountStateBackup.schedule() }
    }

    func updateDates(id: UUID, startDate: Date, endDate: Date) {
        guard !key.isEmpty, Calendar.current.startOfDay(for: endDate) >= Calendar.current.startOfDay(for: startDate),
              let index = albums.firstIndex(where: { $0.id == id }) else { return }
        albums[index].date = startDate
        albums[index].endDate = endDate
        if let data = try? JSONEncoder().encode(albums) { UserDefaults.standard.set(data, forKey: key + "-list"); AccountStateBackup.schedule() }
    }

    func remove(id: UUID) {
        guard !key.isEmpty else { return }
        albums.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(albums) { UserDefaults.standard.set(data, forKey: key + "-list"); AccountStateBackup.schedule() }
    }
    func rename(id: UUID, to name: String) {
        guard !key.isEmpty, !name.isEmpty,
              !albums.contains(where: { $0.id != id && $0.name.localizedStandardCompare(name) == .orderedSame }),
              let index = albums.firstIndex(where: { $0.id == id }) else { return }
        albums[index].name = name
        if let data = try? JSONEncoder().encode(albums) { UserDefaults.standard.set(data, forKey: key + "-list"); AccountStateBackup.schedule() }
    }

    func toggleFavorite(_ id: String) {
        guard !key.isEmpty else { return }
        if !favorites.insert(id).inserted { favorites.remove(id) }
        UserDefaults.standard.set(Array(favorites), forKey: key + "-favorites")
        AccountStateBackup.schedule()
    }
}
