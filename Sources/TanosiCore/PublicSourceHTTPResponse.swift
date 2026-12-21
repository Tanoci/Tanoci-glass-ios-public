import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Bounded HTTP/1 text response decoder for the pinned TLS transport. Redirects,
/// compressed bodies and ambiguous framing are never followed or interpreted.
public enum PublicSourceHTTPResponse {
    public static func text(_ bytes:Data,ended:Bool) throws ->String? {
        guard bytes.count<=PublicSourcePageRequest.maximumWireBytes else{throw PublicSearchFailure.limit}
        guard let boundary=bytes.range(of:Data("\r\n\r\n".utf8)) else {
            guard !ended,bytes.count<=PublicSourcePageRequest.maximumHeaderBytes else{throw PublicSearchFailure.invalidResponse};return nil
        }
        guard boundary.lowerBound<=PublicSourcePageRequest.maximumHeaderBytes,let header=String(data:bytes[..<boundary.lowerBound],encoding:.ascii) else{throw PublicSearchFailure.invalidResponse}
        let lines=header.components(separatedBy:"\r\n"),status=lines[0].split(separator:" ",omittingEmptySubsequences:false)
        guard status.count>=2,["HTTP/1.0","HTTP/1.1"].contains(String(status[0])),status[1].count==3,let code=Int(status[1]),(200...299).contains(code) else{throw PublicSearchFailure.invalidResponse}
        var fields:[String:String]=[:]
        for line in lines.dropFirst() {
            guard !line.hasPrefix(" "),!line.hasPrefix("\t"),let colon=line.firstIndex(of:":") else{throw PublicSearchFailure.invalidResponse}
            let key=String(line[..<colon]).lowercased(),value=String(line[line.index(after:colon)...]).trimmingCharacters(in:.whitespaces)
            guard SearchPattern.full(key,#"[!#$%&'*+.^_`|~0-9a-z-]+"#),!value.unicodeScalars.contains(where:{$0.value<32 && $0.value != 9 || $0.value==127}) else{throw PublicSearchFailure.invalidResponse}
            if fields[key] != nil && ["content-length","transfer-encoding","content-type","content-encoding"].contains(key) {throw PublicSearchFailure.invalidResponse}
            fields[key]=value
        }
        let contentType=(fields["content-type"] ?? "").lowercased().split(separator:";").map {$0.trimmingCharacters(in:.whitespaces)}
        guard let type=contentType.first,["text/html","text/plain"].contains(type),fields["content-encoding"]==nil || fields["content-encoding"]?.lowercased()=="identity" else{throw PublicSearchFailure.invalidResponse}
        let charset=contentType.dropFirst().first {$0.hasPrefix("charset=")}.map {String($0.dropFirst(8)).trimmingCharacters(in:CharacterSet(charactersIn:"\"'"))}
        let encoding=try textEncoding(charset)
        let body=Data(bytes[boundary.upperBound...]),payload:Data?
        if let transfer=fields["transfer-encoding"] {
            guard transfer.lowercased()=="chunked",fields["content-length"]==nil else{throw PublicSearchFailure.invalidResponse}
            payload=try chunks(body,ended:ended)
        } else if let length=fields["content-length"] {
            guard SearchPattern.full(length,#"[0-9]{1,10}"#),let count=Int(length),count<=PublicSourcePageRequest.maximumBodyBytes,body.count<=count else{throw PublicSearchFailure.invalidResponse}
            guard body.count==count else {if ended {throw PublicSearchFailure.invalidResponse};return nil};payload=body
        } else {
            guard body.count<=PublicSourcePageRequest.maximumBodyBytes else{throw PublicSearchFailure.limit}
            guard ended else{return nil};payload=body
        }
        guard let payload else{return nil}
        guard let text=String(data:payload,encoding:encoding) else{throw PublicSearchFailure.invalidResponse};return text
    }
    private static func textEncoding(_ charset:String?) throws->String.Encoding {
        guard let charset else{return .utf8}
        #if canImport(CoreFoundation)
        guard SearchPattern.full(charset,#"[a-z0-9._-]{1,64}"#),
              let name=CFStringCreateWithCString(nil,charset,CFStringBuiltInEncodings.UTF8.rawValue) else{throw PublicSearchFailure.invalidResponse}
        let value=CFStringConvertIANACharSetNameToEncoding(name)
        guard value != kCFStringEncodingInvalidId else{throw PublicSearchFailure.invalidResponse}
        return .init(rawValue:CFStringConvertEncodingToNSStringEncoding(value))
        #else
        // Portable Foundation exposes NSString encodings without the CF module.
        // iOS uses the full system IANA mapping above; these are the fixture set.
        switch charset {
        case "utf-8","utf8":return .utf8
        case "us-ascii","ascii":return .ascii
        case "iso-8859-1":return .isoLatin1
        default:throw PublicSearchFailure.invalidResponse
        }
        #endif
    }
    private static func chunks(_ data:Data,ended:Bool) throws->Data? {
        var offset=0,result=Data(),trailerBytes=0
        func incomplete() throws->Data? {if ended {throw PublicSearchFailure.invalidResponse};return nil}
        while true {
            guard let line=data.range(of:Data("\r\n".utf8),in:offset..<data.count) else{return try incomplete()}
            guard line.lowerBound-offset<=128,let text=String(data:data[offset..<line.lowerBound],encoding:.ascii) else{throw PublicSearchFailure.invalidResponse}
            guard let value=text.split(separator:";",maxSplits:1,omittingEmptySubsequences:false).first else{throw PublicSearchFailure.invalidResponse}
            guard SearchPattern.full(String(value),#"[0-9a-fA-F]{1,8}"#),let size=Int(value,radix:16),size<=PublicSourcePageRequest.maximumBodyBytes-result.count else{throw PublicSearchFailure.limit}
            offset=line.upperBound
            if size==0 {
                while true {
                    guard let end=data.range(of:Data("\r\n".utf8),in:offset..<data.count) else{return try incomplete()}
                    trailerBytes+=end.upperBound-offset;guard trailerBytes<=PublicSourcePageRequest.maximumHeaderBytes else{throw PublicSearchFailure.limit}
                    if end.lowerBound==offset {guard end.upperBound==data.count else{throw PublicSearchFailure.invalidResponse};return result}
                    guard let trailer=String(data:data[offset..<end.lowerBound],encoding:.ascii),let colon=trailer.firstIndex(of:":"),!trailer.hasPrefix(" "),!trailer.hasPrefix("\t") else{throw PublicSearchFailure.invalidResponse}
                    let key=String(trailer[..<colon]).lowercased();guard !["content-length","transfer-encoding","content-type","content-encoding"].contains(key) else{throw PublicSearchFailure.invalidResponse}
                    offset=end.upperBound
                }
            }
            guard data.count-offset>=size+2 else{return try incomplete()}
            guard data[offset+size]==13,data[offset+size+1]==10 else{throw PublicSearchFailure.invalidResponse}
            result.append(data[offset..<offset+size]);offset+=size+2
        }
    }
}
