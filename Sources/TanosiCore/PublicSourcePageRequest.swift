import Foundation

/// Lexical request admission is separate from DNS/public-address verification.
public struct PublicSourcePageRequest:Sendable {
    public let url:URL,host:String
    public static let maximumBodyBytes=131_072,maximumHeaderBytes=16_384,maximumWireBytes=163_840
    public init(_ raw:String) throws {
        guard MainSearchSourceContext.readableReference(raw),!MainMarketSourceDirectory.providerExcerptOnly(raw),
              let safe=PublicSearchText.publicURL(raw),let url=URL(string:safe),let host=url.host,
              host.utf8.allSatisfy({$0>32 && $0<127}) else{throw PublicSearchFailure.invalidResponse}
        self.url=url;self.host=host
    }
    public var httpRequest:Data {
        let parts=URLComponents(url:url,resolvingAgainstBaseURL:false)!
        let path=parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let target=path+(parts.percentEncodedQuery.map {"?"+$0} ?? "")
        return Data("GET \(target) HTTP/1.1\r\nHost: \(host)\r\nAccept: text/html,text/plain\r\nAccept-Encoding: identity\r\nUser-Agent: TANOCI-SourceReader/1.0\r\nConnection: close\r\n\r\n".utf8)
    }
}

/// An admitted numeric endpoint is pinned for the lifetime of one connection.
public struct PublicSourceAddress:Equatable,Sendable {
    public let bytes:[UInt8]
    public init(_ bytes:[UInt8]) throws {
        let allowed:Bool
        if bytes.count==4 {
            let a=Int(bytes[0]),b=Int(bytes[1])
            allowed = ![0,10,127].contains(a) && a<224 && !(a==100 && (64...127).contains(b)) && !(a==169 && b==254) && !(a==172 && (16...31).contains(b)) && !(a==192 && [0,168].contains(b)) && !(a==198 && (18...19).contains(b))
        } else if bytes.count==16 {
            allowed=(0x20...0x3f).contains(bytes[0]) && !(bytes[0]==0x20 && bytes[1]==0x02)
                && !(bytes[0]==0x20 && bytes[1]==0x01 && (bytes[2]==0 && bytes[3]==0 || bytes[2]==0x0d && bytes[3]==0xb8))
        } else {allowed=false}
        guard allowed else{throw PublicSearchFailure.invalidResponse};self.bytes=bytes
    }
    public var literal:String {
        if bytes.count==4 {return bytes.map(String.init).joined(separator:".")}
        return stride(from:0,to:16,by:2).map {String(UInt16(bytes[$0])<<8 | UInt16(bytes[$0+1]),radix:16)}.joined(separator:":")
    }
}
