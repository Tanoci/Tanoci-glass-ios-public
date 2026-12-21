import Foundation

/// Session-only adjacency for Android WeatherDatePolicy.contextualQuestion.
/// Retains at most the previous explicit city request, never a conversation log.
@MainActor public final class WeatherConversationContext {
    private var candidate: OmniToolInput?, inherited: OmniToolInput?
    private var cityCandidate: WeatherDateRequest?, cityInherited: WeatherDateRequest?
    private var turnID: String?
    public init() {}
    public var cityFollowupAvailable: Bool { cityInherited != nil || cityCandidate != nil }
    public func reset() { candidate = nil; inherited = nil; cityCandidate = nil; cityInherited = nil; turnID = nil }

    /// Called after parsing a packet, BEFORE its actions interrupt the speaker.
    /// A completed network response whose audio is still playing is interrupted,
    /// not a completed spoken pair eligible for the next date-only question.
    public func receive(_ actions: [OmniAction], from machine: OmniProtocol, playbackBusy: Bool) {
        if actions.contains(.speechStarted) {
            inherited = playbackBusy ? nil : candidate
            cityInherited = cityCandidate
            turnID = machine.currentTurnItemID
        }
        if machine.currentTurnItemID != turnID { inherited = nil; cityInherited = nil; turnID = machine.currentTurnItemID }
        candidate = nil; cityCandidate = nil
        guard !actions.contains(where: { if case .receiptRejected = $0 { return true }; return false }),
              let input = machine.completedTurnInput, input.itemID == turnID,
              input.transcript.utf16.count <= 200,
              input.transcript.range(of: #"번역|뜻|예문|지\s*마|취소"#, options: .regularExpression) == nil,
              MainCommunicationTools.intent(input.transcript) == nil,
              MainDeviceIntentPolicy.resolve(input.transcript) == nil else { return }
        if let answer = machine.completedTurn?.answer,
           (answer == WeatherRequestPolicy.clarification || answer == WeatherLookupFailure.placeUnclear.message ||
            answer.range(of: #"날씨.{0,50}(?:어느\s*도시|도시\s*이름|도시인지|지역)"#, options: .regularExpression) != nil) {
            let spokenDate = input.transcript.replacingOccurrences(of: #"^\s*모래(?=\s|$)"#, with: "모레", options: .regularExpression)
            let normalized = WeatherRequestPolicy.normalized(spokenDate)
            let date = WeatherDatePolicy.parse(normalized)
            if date != .unsupported, WeatherRequestPolicy.hasIntent(normalized) || date != .current { cityCandidate = date }
        }
        if WeatherDatePolicy.parse(input.transcript) != .unsupported,
           case .named = WeatherRequestPolicy.target(input.transcript) { candidate = input }
    }
    public func question(for input: OmniToolInput) -> String? {
        guard input.itemID == turnID, input.transcript.utf16.count <= 200 else { return nil }
        if let cityInherited, let city = WeatherRequestPolicy.cityAnswer(input.transcript) {
            let date = cityInherited == .offset(0) ? "오늘 " : cityInherited == .offset(1) ? "내일 " : cityInherited == .offset(2) ? "모레 " : cityInherited == .offset(3) ? "글피 " : cityInherited == .current ? "" : nil
            if let date { return "\(city) \(date)날씨" }
        }
        guard let inherited else { return nil }
        // completedTurnInput already requires a nonempty, accepted assistant
        // answer. The answer's contents are not needed or retained here.
        return WeatherDatePolicy.contextualQuestion(input.transcript,
            previousUser: inherited.transcript, previousAssistant: "completed")
    }
}
