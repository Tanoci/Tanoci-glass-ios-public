import Foundation
import TanosiCore

@main struct LibraryCrashDriver {
    static func testDigest(_ data: Data) -> String {
        // Same explicit non-cryptographic Windows test adapter as Core tests.
        (0..<4).map { lane in
            var value = UInt64(14_695_981_039_346_656_037) &+ UInt64(lane)
            for byte in data { value = (value ^ UInt64(byte)) &* 1_099_511_628_211 }
            return String(format: "%016llx", value)
        }.joined()
    }
    static func main() async throws {
        let mode = CommandLine.arguments[1], root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let directory = root.appendingPathComponent("library", isDirectory: true)
        let marker = root.appendingPathComponent("ready"), index = directory.appendingPathComponent("library-v1.json")
        let journal = directory.appendingPathComponent("library-mutation-v1.json")
        let store = LocalLibrary(directory: directory) { data in
            if mode != "recover", data.starts(with: [0xff, 0xd8, 0xff]), FileManager.default.fileExists(atPath: journal.path) {
                let committed = FileManager.default.fileExists(atPath: index.path)
                let snapshot = (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode(LibrarySnapshot.self, from: $0) }
                let copies = (try? FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("record-") }.count) ?? 0
                let pause = (mode == "before-index" && !committed)
                    || (mode == "after-index" && committed)
                    || (mode == "delete-after-index" && snapshot?.photos.isEmpty == true)
                    || (mode == "partial-migration" && copies == 1)
                if pause {
                    try Data(mode.utf8).write(to: marker, options: .atomic)
                    // Parent observes a live process and kills it here. No Swift
                    // catch/defer or graceful termination can perform cleanup.
                    while true { Thread.sleep(forTimeInterval: 0.1) }
                }
            }
            return testDigest(data)
        }
        if mode == "recover" {
            let snapshot = try await store.load()
            for photo in snapshot.photos { _ = try await store.photoData(id: photo.id) }
            for record in snapshot.records where record.photo != nil { _ = try await store.recordPhotoData(id: record.id) }
            let report: [String: Any] = ["photos": snapshot.photos.count, "records": snapshot.records.count,
                "managedJPEGs": try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".jpg") }.count,
                "journalExists": FileManager.default.fileExists(atPath: journal.path)]
            print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), as: UTF8.self))
            return
        }
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 0xff, 0xd9])
        let photo = try await store.importJPEG(jpeg)
        if mode == "delete-after-index" { try await store.deletePhoto(id: photo.id) }
        if mode == "partial-migration" {
            var second = jpeg; second[4] = 2; _ = try await store.importJPEG(second)
            var old = try await store.load()
            for i in old.photos.indices {
                old.photos[i].analysis = SavedPhotoAnalysis(question: "질문", answer: .init(text: "답변", method: .recognizedText), analyzedAt: Date(timeIntervalSince1970: Double(i)), durationMillis: 10)
            }
            try JSONEncoder().encode(old).write(to: index, options: .atomic)
            _ = try await store.load()
        }
        throw NSError(domain: "crash-driver-did-not-reach-boundary", code: 1)
    }
}
