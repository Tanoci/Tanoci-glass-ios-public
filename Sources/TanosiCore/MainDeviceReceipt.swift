import Foundation

/// Android MainDeviceReceipt: provider audio is held until final spoken text
/// matches the app-authored result. This verifies provider metadata, not acoustics.
struct MainDeviceReceipt: Sendable {
    private(set) var message: String?
    private var packets: [Data] = []
    private var byteCount = 0
    private var transcripts: [(String, String)] = []
private var text: String?
    private var conflict = false
 var hasAudio: Bool { !packets.isEmpty }
    mutating func expect(_ json: String) throws {
        guard let object = try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any],
              let message = object["message"] as? String, !message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              message.utf16.count <= 16_000, !Self.normalize(message).isEmpty else { throw VoiceFailure.invalidProtocol }
        clear(); self.message = message
    }
    mutating func audio(_ data: Data) throws {
        guard message != nil, !data.isEmpty, data.count.isMultiple(of:2), data.count <= 48_000,
              byteCount <= 2_880_000-data.count, packets.count < 8_192 else { throw VoiceFailure.overloaded }
        packets.append(data); byteCount += data.count
    }
    mutating func transcript(itemID: String, text: String) throws {
        guard !itemID.isEmpty, itemID.utf8.count <= 256, text.utf16.count <= 16_000 else { throw VoiceFailure.invalidProtocol }
        if let index = transcripts.firstIndex(where:{$0.0 == itemID}) {
            if transcripts[index].1 != text { conflict = true }
        } else {
            guard transcripts.count < 128, transcripts.reduce(0,{$0+$1.1.utf16.count}) + text.utf16.count <= 16_000 else { throw VoiceFailure.overloaded }
            transcripts.append((itemID,text))
        }
    }
    mutating func textResult(_ value: String) throws {
        guard value.utf16.count <= 16_000 else { throw VoiceFailure.invalidProtocol }
        if let text, text != value { conflict = true } else { text = value }
    }
    mutating func finish() -> [Data]? {
        defer { clear() }
        guard let message, !packets.isEmpty, !conflict,
              Self.normalize(message) == Self.normalize(transcripts.map{$0.1}.joined()) else { return nil }
        return packets
    }
 mutating func finishText() -> String? {
 defer { clear() }
 guard let message, packets.isEmpty, !conflict, let text,
 Self.normalize(message) == Self.normalize(text) else { return nil }
 return message
 }
    mutating func clear() { message=nil;packets=[];byteCount=0;transcripts=[];text=nil;conflict=false }
    private static func normalize(_ text:String) -> String { text.replacingOccurrences(of:#"[\p{P}\p{Z}\s]+"#,with:"",options:.regularExpression) }
}

/// Feeds verified audio through the existing bounded platform queue. The socket
/// reader stays independent so new speech/stop can cancel this drain immediately.
@MainActor public enum DeviceReceiptPlayback {
    public static func play(_ packets:[Data], current:@MainActor ()->Bool,
                            capacity:@MainActor ()->Int, playing:@MainActor ()->Bool,
                            append:@MainActor (Data)throws->Void,
                            now:@MainActor ()->Double = { ProcessInfo.processInfo.systemUptime },
                            wait:@MainActor () async throws->Void = { try await Task.sleep(nanoseconds:10_000_000) }) async throws {
        let byteCount=packets.reduce(0,{$0+$1.count})
        guard !packets.isEmpty, packets.count <= 8_192,
              packets.allSatisfy({!$0.isEmpty && $0.count <= 48_000 && $0.count.isMultiple(of:2)}),
              byteCount <= 2_880_000 else { throw VoiceFailure.invalidProtocol }
        let started=now()
        let playbackDeadline=Double(byteCount)/48_000+15
        func check() throws {
            try Task.checkCancellation();guard current() else { throw CancellationError() }
            let time=now();guard time.isFinite, started.isFinite, time >= started, time-started < playbackDeadline else { throw VoiceFailure.timeout }
        }
        for packet in packets {
            try check()
            while capacity() < packet.count { try await wait();try check() }
            try append(packet)
        }
        while playing() { try await wait();try check() }
        try check()
    }
}
