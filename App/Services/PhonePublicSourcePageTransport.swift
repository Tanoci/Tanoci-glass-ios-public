import Foundation
import TanosiCore

protocol SourcePageCancellation:AnyObject,Sendable {func cancel()}
protocol SourcePageConnection:SourcePageCancellation {
    func start(_ completion:@escaping @Sendable(Result<Void,Error>)->Void)
    func send(_ bytes:Data,completion:@escaping @Sendable(Result<Void,Error>)->Void)
    func receive(maximum:Int,completion:@escaping @Sendable(Data?,Bool,Error?)->Void)
}

/// One deadline covers resolution, TLS and body reads. Factories must return
/// promptly; callbacks may arrive late and are serialized before touching state.
struct PhonePublicSourcePageTransport:Sendable {
    typealias Resolver=@Sendable(String,DispatchQueue,@escaping @Sendable(Result<[[UInt8]],Error>)->Void)throws->any SourcePageCancellation
    typealias Connector=@Sendable(PublicSourceAddress,String,DispatchQueue)throws->any SourcePageConnection
    let resolve:Resolver,connect:Connector
    func read(_ request:PublicSourcePageRequest) async throws->String? {
        let operation=SourcePageOperation(request:request,resolve:resolve,connect:connect)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let text=try await operation.run()
            try Task.checkCancellation();return text
        } onCancel:{operation.cancel()}
    }
}

private final class SourcePageOperation:@unchecked Sendable {
    private let queue=DispatchQueue(label:"com.tanoci.public-source"),request:PublicSourcePageRequest
    private let resolve:PhonePublicSourcePageTransport.Resolver,connect:PhonePublicSourcePageTransport.Connector
    private var dns:(any SourcePageCancellation)?,connection:(any SourcePageConnection)?
    private var continuation:CheckedContinuation<String?,Error>?,finished=false,dnsReceived=false,ready=false,sent=false
    private var buffer=Data()
    init(request:PublicSourcePageRequest,resolve:@escaping PhonePublicSourcePageTransport.Resolver,connect:@escaping PhonePublicSourcePageTransport.Connector) {
        self.request=request;self.resolve=resolve;self.connect=connect
    }
    func run() async throws->String? {
        try await withCheckedThrowingContinuation { callback in queue.async {
            guard !self.finished,self.continuation==nil else{callback.resume(throwing:CancellationError());return}
            self.continuation=callback
            self.queue.asyncAfter(deadline:.now()+2.5) {[weak self] in self?.finish(.failure(PublicSearchFailure.timeout))}
            do {
                self.dns=try self.resolve(self.request.host,self.queue) {[weak self] result in
                    guard let self else{return};self.queue.async{self.resolved(result)}
                }
            } catch {self.finish(.failure(error))}
        }}
    }
    func cancel(){queue.async{self.finish(.failure(CancellationError()))}}
    private func resolved(_ result:Result<[[UInt8]],Error>) {
        guard !finished,!dnsReceived else{return};dnsReceived=true;dns?.cancel();dns=nil
        do {
            let bytes=try result.get()
            guard !bytes.isEmpty,bytes.count<=64 else{throw PublicSearchFailure.invalidResponse}
            // Admit every address in the resolved batch, then pin exactly one.
            let addresses=try bytes.map(PublicSourceAddress.init)
            let socket=try connect(addresses[0],request.host,queue);connection=socket
            socket.start {[weak self] result in guard let self else{return};self.queue.async{self.started(result)}}
        } catch {finish(.failure(error))}
    }
    private func started(_ result:Result<Void,Error>) {
        guard !finished else{return}
        do {
            try result.get();guard !ready else{return};ready=true
            connection?.send(request.httpRequest) {[weak self] result in guard let self else{return};self.queue.async{self.sentRequest(result)}}
        } catch {finish(.failure(error))}
    }
    private func sentRequest(_ result:Result<Void,Error>) {
        guard !finished,!sent else{return}
        do {try result.get();sent=true;receive()}catch{finish(.failure(error))}
    }
    private func receive() {
        guard !finished else{return}
        connection?.receive(maximum:min(16_384,PublicSourcePageRequest.maximumWireBytes-buffer.count+1)) {[weak self] data,ended,error in
            guard let self else{return};self.queue.async{self.received(data,ended:ended,error:error)}
        }
    }
    private func received(_ data:Data?,ended:Bool,error:Error?) {
        guard !finished else{return}
        if let error {finish(.failure(error));return}
        do {
            if let data {
                guard data.count<=PublicSourcePageRequest.maximumWireBytes-buffer.count else{throw PublicSearchFailure.limit}
                buffer.append(data)
            }
            if let text=try PublicSourceHTTPResponse.text(buffer,ended:ended) {finish(.success(text))}
            else if data?.isEmpty != false {finish(.failure(PublicSearchFailure.invalidResponse))}
            else {receive()}
        } catch {finish(.failure(error))}
    }
    private func finish(_ result:Result<String?,Error>) {
        guard !finished else{return};finished=true
        let callback=continuation;continuation=nil
        dns?.cancel();dns=nil;connection?.cancel();connection=nil;buffer=Data()
        callback?.resume(with:result)
    }
}

#if canImport(Network) && canImport(dnssd)
import Network
import Security
import Darwin
import dnssd

extension PhonePublicSourcePageTransport {
    static var live:Self {.init(resolve:{host,queue,callback in try SourcePageDNS(host:host,queue:queue,callback:callback)},
        connect:{address,host,queue in try SourcePageTLS(address:address,host:host,queue:queue)})}
}

/// DNSServiceRef and its unretained callback context live on the operation queue.
/// Deallocation on that same queue stops delivery before this object is released.
private final class SourcePageDNS:SourcePageCancellation,@unchecked Sendable {
    private var service:DNSServiceRef?,addresses:[[UInt8]]=[],completed=false
    private let callback:@Sendable(Result<[[UInt8]],Error>)->Void
    init(host:String,queue:DispatchQueue,callback:@escaping @Sendable(Result<[[UInt8]],Error>)->Void) throws {
        self.callback=callback
        let status=host.withCString {name in
            DNSServiceGetAddrInfo(&service,0,0,0,name,{_,flags,_,error,_,address,_,context in
                guard let context else{return}
                let owner=Unmanaged<SourcePageDNS>.fromOpaque(context).takeUnretainedValue()
                owner.received(flags:flags,error:error,address:address)
            },Unmanaged.passUnretained(self).toOpaque())
        }
        guard status==kDNSServiceErr_NoError,let service else{cancel();throw PublicSearchFailure.connection}
        guard DNSServiceSetDispatchQueue(service,queue)==kDNSServiceErr_NoError else{cancel();throw PublicSearchFailure.connection}
    }
    private func received(flags:DNSServiceFlags,error:DNSServiceErrorType,address:UnsafePointer<sockaddr>?) {
        guard !completed else{return}
        guard error==kDNSServiceErr_NoError,let address,flags & UInt32(kDNSServiceFlagsAdd) != 0 else {
            completed=true;callback(.failure(PublicSearchFailure.connection));return
        }
        let bytes:[UInt8]
        switch Int32(address.pointee.sa_family) {
        case AF_INET:
            bytes=address.withMemoryRebound(to:sockaddr_in.self,capacity:1) {pointer in var ip=pointer.pointee.sin_addr;return withUnsafeBytes(of:&ip){Array($0)}}
        case AF_INET6:
            bytes=address.withMemoryRebound(to:sockaddr_in6.self,capacity:1) {pointer in var ip=pointer.pointee.sin6_addr;return withUnsafeBytes(of:&ip){Array($0)}}
        default:completed=true;callback(.failure(PublicSearchFailure.invalidResponse));return
        }
        guard addresses.count<64,(try? PublicSourceAddress(bytes)) != nil else{completed=true;callback(.failure(PublicSearchFailure.invalidResponse));return}
        if !addresses.contains(bytes) {addresses.append(bytes)}
        if flags & UInt32(kDNSServiceFlagsMoreComing)==0 {completed=true;callback(.success(addresses))}
    }
    func cancel(){if let service {DNSServiceRefDeallocate(service);self.service=nil};completed=true}
}

private final class SourcePageTLS:SourcePageConnection,@unchecked Sendable {
    private let connection:NWConnection,queue:DispatchQueue
    init(address:PublicSourceAddress,host:String,queue:DispatchQueue) throws {
        let endpoint:NWEndpoint.Host
        if address.bytes.count==4,let ip=IPv4Address(address.literal) {endpoint = .ipv4(ip)}
        else if let ip=IPv6Address(address.literal) {endpoint = .ipv6(ip)}
        else {throw PublicSearchFailure.invalidResponse}
        let tls=NWProtocolTLS.Options()
        host.withCString {sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions,$0)}
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions,"http/1.1")
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions,.TLSv12)
        // System certificate verification stays enabled for the original hostname.
        connection=NWConnection(host:endpoint,port:443,using:NWParameters(tls:tls,tcp:NWProtocolTCP.Options()));self.queue=queue
    }
    func start(_ completion:@escaping @Sendable(Result<Void,Error>)->Void) {
        connection.stateUpdateHandler={state in switch state {case .ready:completion(.success(Void()));case .failed(let error):completion(.failure(error));default:break}}
        connection.start(queue:queue)
    }
    func send(_ bytes:Data,completion:@escaping @Sendable(Result<Void,Error>)->Void) {
        connection.send(content:bytes,completion:.contentProcessed {error in if let error {completion(.failure(error))}else{completion(.success(Void()))}})
    }
    func receive(maximum:Int,completion:@escaping @Sendable(Data?,Bool,Error?)->Void) {
        connection.receive(minimumIncompleteLength:1,maximumLength:maximum) {data,_,ended,error in completion(data,ended,error)}
    }
    func cancel(){connection.stateUpdateHandler=nil;connection.cancel()}
}
#endif
