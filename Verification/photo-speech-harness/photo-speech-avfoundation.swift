@_exported import Foundation

public let AVSpeechUtteranceDefaultSpeechRate: Float = 0.5
public let AVAudioSessionInterruptionTypeKey = "type"
public let AVAudioSessionRouteChangeReasonKey = "reason"
@MainActor public final class AVSpeechSynthesisVoice {
    public static var available = true
    public let language: String
    public init?(language: String) { guard Self.available else { return nil }; self.language = language }
}
@MainActor public final class AVSpeechUtterance {
    public let speechString: String
    public var voice: AVSpeechSynthesisVoice?
    public var rate: Float = 0
    public init(string: String) { speechString = string }
}
@MainActor public protocol AVSpeechSynthesizerDelegate: AnyObject {
    func speechSynthesizer(_ source: AVSpeechSynthesizer, didStart phrase: AVSpeechUtterance)
    func speechSynthesizer(_ source: AVSpeechSynthesizer, didFinish phrase: AVSpeechUtterance)
    func speechSynthesizer(_ source: AVSpeechSynthesizer, didCancel phrase: AVSpeechUtterance)
}
@MainActor public final class AVSpeechSynthesizer {
    public enum Boundary { case immediate }
    public static var instances: [AVSpeechSynthesizer] = []
    public weak var delegate: (any AVSpeechSynthesizerDelegate)?
    public var usesApplicationAudioSession = false
    public var isSpeaking = false
    public var isPaused = false
    public var holdsStop = false
    public var phrases: [AVSpeechUtterance] = []
    public var stopCalls = 0
    public init() { Self.instances.append(self) }
    public func speak(_ phrase: AVSpeechUtterance) { phrases.append(phrase); isSpeaking = true }
    @discardableResult public func stopSpeaking(at: Boundary) -> Bool {
        stopCalls += 1
        if !holdsStop { isSpeaking = false; isPaused = false }
        return true
    }
    public func start() { if let phrase = phrases.last { delegate?.speechSynthesizer(self, didStart: phrase) } }
    public func finish() {
        isSpeaking = false; isPaused = false
        if let phrase = phrases.last { delegate?.speechSynthesizer(self, didFinish: phrase) }
    }
    public func cancel() {
        isSpeaking = false; isPaused = false
        if let phrase = phrases.last { delegate?.speechSynthesizer(self, didCancel: phrase) }
    }
}
@MainActor public final class AVAudioSession {
    public enum Category: Equatable { case playback }
    public enum Mode: Equatable { case spokenAudio }
    public struct CategoryOptions: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let duckOthers = Self(rawValue: 1)
        public static let interruptSpokenAudioAndMixWithOthers = Self(rawValue: 2)
    }
    public struct SetActiveOptions: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let notifyOthersOnDeactivation = Self(rawValue: 1)
    }
    public enum InterruptionType: UInt { case began = 1, ended = 0 }
    public enum RouteChangeReason: UInt { case newDeviceAvailable = 1, oldDeviceUnavailable = 2, categoryChange = 3 }
    public nonisolated static let interruptionNotification = Notification.Name("interruption")
    public nonisolated static let routeChangeNotification = Notification.Name("route")
    public nonisolated static let mediaServicesWereResetNotification = Notification.Name("reset")
    public static var instance = AVAudioSession()
    public static func sharedInstance() -> AVAudioSession { instance }
    public var category: Category?
    public var mode: Mode?
    public var categoryOptions: CategoryOptions = []
    public var active = false
    public var failActivation = false
    public var deactivationFailures = 0
    public var deactivationCalls = 0
    public init() {}
    public func setCategory(_ category: Category, mode: Mode, options: CategoryOptions) throws {
        self.category = category; self.mode = mode; categoryOptions = options
    }
    public func setActive(_ active: Bool, options: SetActiveOptions = []) throws {
        if active && failActivation { throw NSError(domain: "activation", code: 1) }
        if !active {
            deactivationCalls += 1
            if deactivationFailures > 0 { deactivationFailures -= 1; throw NSError(domain: "retirement", code: 2) }
        }
        self.active = active
    }
}
