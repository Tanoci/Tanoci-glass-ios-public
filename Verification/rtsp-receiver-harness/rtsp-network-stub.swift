import Foundation

public struct NWError: Error, Sendable { public init() {} }
public enum NWInterface { public enum InterfaceType { case wifi, cellular } }
public final class NWParameters {
    public static var tcp: NWParameters { NWParameters() }
    public var requiredInterfaceType: NWInterface.InterfaceType?
}
public enum NWEndpoint {
    public struct Host { public let value: String; public init(_ value: String) { self.value = value } }
    public struct Port { public let rawValue: UInt16; public init?(rawValue: UInt16) { guard rawValue > 0 else { return nil }; self.rawValue = rawValue } }
}
public final class NWConnection: @unchecked Sendable {
    public enum State: Sendable { case setup, preparing, waiting(NWError), ready, failed(NWError), cancelled }
    public struct ContentContext: Sendable {}
    public enum SendCompletion { case contentProcessed((NWError?) -> Void) }
    public static var connections: [NWConnection] = []
    public let parameters: NWParameters
    public let host: NWEndpoint.Host
    public let port: NWEndpoint.Port
    public var stateUpdateHandler: ((State) -> Void)?
    public var sent: [Data] = []
    public var cancelCount = 0
    public var reads = 0
    public var pendingRead: ((Data?, ContentContext?, Bool, NWError?) -> Void)?
    public var pendingSends: [(NWError?) -> Void] = []
    public init(host: NWEndpoint.Host, port: NWEndpoint.Port, using parameters: NWParameters) {
        self.host = host; self.port = port; self.parameters = parameters; Self.connections.append(self)
    }
    public func start(queue: DispatchQueue) {}
    public func cancel() { cancelCount += 1 }
    public func send(content: Data?, completion: SendCompletion) {
        if let content { sent.append(content) }
        if case .contentProcessed(let callback) = completion { pendingSends.append(callback) }
    }
    public func receive(minimumIncompleteLength: Int, maximumLength: Int,
                        completion: @escaping (Data?, ContentContext?, Bool, NWError?) -> Void) {
        precondition(pendingRead == nil); precondition(maximumLength == 65_536)
        reads += 1; pendingRead = completion
    }
    public func emit(_ state: State) { stateUpdateHandler?(state) }
    public func deliver(_ data: Data?, complete: Bool = false, error: NWError? = nil) {
        let callback = pendingRead; pendingRead = nil; callback?(data, nil, complete, error)
    }
}
