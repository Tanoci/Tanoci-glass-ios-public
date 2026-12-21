import Foundation
import HaishinKit
import CoreMedia
import AVFoundation
public let kRTMPHaishinKitIdentifier="RTMPHaishinKit"
public struct RTMPStatus:Sendable {
    public let code:String;public let level:String;public let description:String
    init(code:String,level:String,description:String="SYNTHETIC-PRIVATE-KEY"){self.code=code;self.level=level;self.description=description}
}
public struct RTMPResponse:Sendable {public let status:RTMPStatus?}
public enum RTMPMock {
    public static var holdTCP=false,holdHandshake=false,holdPublish=false,holdClose=false,failSettings=false
    public static var connection:RTMPConnection?,stream:RTMPStream?
    public static var connectFailure:RTMPConnection.Error?,publishFailure:RTMPStream.Error?
    public static func rejectConnection(_ code:String){connectFailure = .requestFailed(response:RTMPResponse(status:.init(code:code,level:"error")))}
    public static func rejectPublish(_ code:String){publishFailure = .requestFailed(response:RTMPResponse(status:.init(code:code,level:"error")))}
    public static func reset(){holdTCP=false;holdHandshake=false;holdPublish=false;holdClose=false;failSettings=false;connection=nil;stream=nil;connectFailure=nil;publishFailure=nil}
}
public actor RTMPConnection {
    public enum Error:Swift.Error {case requestFailed(response:RTMPResponse),unsupportedCommand(String),connectionTimedOut}
    public enum Code:String {case connectSuccess="success",connectClosed="closed",connectRejected="NetConnection.Connect.Rejected",callProhibited="NetConnection.Call.Prohibited",connectInvalidApp="NetConnection.Connect.InvalidApp"}
    public var connected=false
    public private(set) var connectCalls=0,closeCalls=0,successfulCloses=0
    public private(set) var ingest:String?
    public private(set) var tcpWaiting=false,handshakeWaiting=false,closeWaiting=false
    private var closeWait:CheckedContinuation<Void,Never>?
    private var tcp:CheckedContinuation<Void,Never>?
    private var handshake:CheckedContinuation<Void,Swift.Error>?
    private var canClose=false
    private var events:AsyncStream<RTMPStatus>.Continuation?
    public var status:AsyncStream<RTMPStatus> {AsyncStream {events=$0}}
    public init(timeout:Int,requestTimeout:UInt64){precondition(timeout==15 && requestTimeout==5000);RTMPMock.connection=self}
    public func connect(_ ingest:String) async throws {
        self.ingest=ingest;connectCalls+=1
        if let failure=RTMPMock.connectFailure {throw failure}
        if RTMPMock.holdTCP {tcpWaiting=true;await withCheckedContinuation {tcp=$0};tcpWaiting=false}
        canClose=true
        if RTMPMock.holdHandshake {handshakeWaiting=true;try await withCheckedThrowingContinuation {handshake=$0};handshakeWaiting=false}
        connected=true
    }
    public func releaseTCP(){tcp?.resume();tcp=nil}
    public func releaseHandshake(){handshake?.resume();handshake=nil}
    public func close() async throws {
        closeCalls+=1
        guard canClose else {throw NSError(domain:"preTCP",code:1)}
        successfulCloses+=1;connected=false;canClose=false
        handshake?.resume(throwing:NSError(domain:"closed",code:1));handshake=nil
        if RTMPMock.holdClose {closeWaiting=true;await withCheckedContinuation {closeWait=$0};closeWaiting=false}
        await RTMPMock.stream?.connectionClosed()
        events?.yield(.init(code:"closed",level:"status"))
    }
    public func emitFailure(){events?.yield(.init(code:"failed",level:"error"))}
    public func releaseClose(){closeWait?.resume();closeWait=nil}
}
public actor RTMPStream:StreamConvertible {
    public enum Error:Swift.Error {case requestFailed(response:RTMPResponse),unsupportedCodec,requestTimedOut}
    public enum Code:String {case unpublishSuccess="unpublish",publishIdle="idle",connectRejected="NetStream.Connect.Rejected",publishBadName="NetStream.Publish.BadName",recordNoAccess="NetStream.Record.NoAccess"}
    public var currentFPS:UInt16=30
    public private(set) var publishCalls=0
    public private(set) var key:String?
    public private(set) var publishWaiting=false,audioWaiting=false
    public private(set) var video:[CMSampleBuffer]=[]
    public private(set) var audio:[(Data,AVAudioTime)]=[]
    private var publishWait:CheckedContinuation<Void,Swift.Error>?
    private var audioWait:CheckedContinuation<Void,Never>?
    private var events:AsyncStream<RTMPStatus>.Continuation?
    private var monitor:(any StreamBitRateStrategy)?
    public var status:AsyncStream<RTMPStatus> {AsyncStream {events=$0}}
    public var holdAudio=false
    public init(connection:RTMPConnection){RTMPMock.stream=self}
    public func setVideoSettings(_ settings:VideoCodecSettings) throws {if RTMPMock.failSettings {throw NSError(domain:"settings",code:1)}}
    public func setAudioSettings(_ settings:AudioCodecSettings) throws {}
    public func setVideoInputBufferCounts(_ count:Int){precondition(count==1)}
    public func setBitRateStrategy(_ value:some StreamBitRateStrategy){monitor=value}
    public func publish(_ key:String) async throws {
        self.key=key;publishCalls+=1
        if let failure=RTMPMock.publishFailure {throw failure}
        if RTMPMock.holdPublish {publishWaiting=true;try await withCheckedThrowingContinuation {publishWait=$0};publishWaiting=false}
    }
    public func releasePublish(){publishWait?.resume();publishWait=nil}
    public func connectionClosed(){publishWait?.resume(throwing:NSError(domain:"closed",code:1));publishWait=nil}
    public func append(_ sample:CMSampleBuffer){video.append(sample)}
    public func append(_ buffer:AVAudioPCMBuffer,when:AVAudioTime) async {
        audio.append((buffer.bytes,when))
        if holdAudio {audioWaiting=true;await withCheckedContinuation {audioWait=$0};audioWaiting=false}
    }
    public func setHoldAudio(_ value:Bool){holdAudio=value}
    public func releaseAudio(){holdAudio=false;audioWait?.resume();audioWait=nil}
    public func emitFailure(){events?.yield(.init(code:"failure",level:"error"))}
    public func emitStatus(_ code:String){events?.yield(.init(code:code,level:"error"))}
    public func report(rate:Int,queue:Int) async {await monitor?.adjustBitrate(.status(.init(rate:rate,queue:queue)),stream:self)}
}
