import Foundation

protocol GemmaModelRunning: Sendable {
    func readyModels() async -> Set<GemmaModelKind>
    func isBusy() async -> Bool
    func load(_ kind: GemmaModelKind, file: URL) async throws -> String
    func unload(_ kind: GemmaModelKind) async throws
    func warmUp(_ kind: GemmaModelKind) async throws -> Double
    func benchmark(_ kind: GemmaModelKind) async throws -> [Double]
}
