import Foundation
public class BGTask {
    public var expirationHandler: (() -> Void)?
    public var completions: [Bool] = []
    public init() {}
    public func setTaskCompleted(success: Bool) { completions.append(success) }
}
public final class BGProcessingTask: BGTask {}
public final class BGProcessingTaskRequest {
    public let identifier: String
    public var requiresNetworkConnectivity = true
    public var requiresExternalPower = true
    public var earliestBeginDate: Date?
    public init(identifier: String) { self.identifier = identifier }
}
@MainActor public final class BGTaskScheduler {
    public static let shared = BGTaskScheduler()
    public var handler: ((BGTask) -> Void)?
    public var requests: [BGProcessingTaskRequest] = []
    public var cancellations: [String] = []
    public var registrations = 0
    public var failSubmit = false
    public func register(forTaskWithIdentifier: String, using: DispatchQueue?, launchHandler: @escaping (BGTask) -> Void) -> Bool {
        registrations += 1; handler = launchHandler; return true
    }
    public func cancel(taskRequestWithIdentifier id: String) { cancellations.append(id); requests.removeAll { $0.identifier == id } }
    public func submit(_ request: BGProcessingTaskRequest) throws {
        if failSubmit { throw NSError(domain: "fixture", code: 1) }; requests.append(request)
    }
    public func launch(_ task: BGTask) { requests = []; handler?(task) }
    public func resetRequests() { requests = []; cancellations = []; failSubmit = false }
}
