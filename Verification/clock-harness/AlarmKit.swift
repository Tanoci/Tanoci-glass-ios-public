import Foundation
import SwiftUI
public protocol AlarmMetadata: Codable, Hashable, Sendable {}
public struct AlarmButton {public let text:LocalizedStringResource;public init(text:LocalizedStringResource,textColor:Color,systemImageName:String){self.text=text}}
public struct AlarmPresentation {
    public struct Alert {public let title:LocalizedStringResource;public init(title:LocalizedStringResource,stopButton:AlarmButton){self.title=title}}
    public struct Countdown {public init(title:LocalizedStringResource,pauseButton:AlarmButton){}}
    public struct Paused {public init(title:LocalizedStringResource,resumeButton:AlarmButton){}}
    public let alert:Alert,countdown:Countdown?,paused:Paused?
    public init(alert:Alert,countdown:Countdown?=nil,paused:Paused?=nil){self.alert=alert;self.countdown=countdown;self.paused=paused}
}
public struct AlarmAttributes<M:AlarmMetadata> {
    public let presentation:AlarmPresentation,metadata:M?
    public init(presentation:AlarmPresentation,metadata:M?,tintColor:Color){self.presentation=presentation;self.metadata=metadata}
}
public struct Alarm {
    public struct CountdownDuration {public let preAlert:TimeInterval?,postAlert:TimeInterval?;public init(preAlert:TimeInterval?,postAlert:TimeInterval?){self.preAlert=preAlert;self.postAlert=postAlert}}
    public enum Schedule {
        public struct Relative {
            public struct Time {public let hour:Int,minute:Int;public init(hour:Int,minute:Int){self.hour=hour;self.minute=minute}}
            public enum Recurrence {case never,weekly}
            public let time:Time,repeats:Recurrence
            public init(time:Time,repeats:Recurrence){self.time=time;self.repeats=repeats}
        }
        case relative(Relative),fixed(Date)
    }
    public enum State {case scheduled,countdown,paused,alerting}
    public var id:UUID,countdownDuration:CountdownDuration?,schedule:Schedule?,state:State
    public init(id:UUID,countdownDuration:CountdownDuration?,schedule:Schedule?,state:State){self.id=id;self.countdownDuration=countdownDuration;self.schedule=schedule;self.state=state}
}
@MainActor public final class AlarmManager {
    public enum AuthorizationState {case notDetermined,authorized,denied}
    public static let shared = AlarmManager()
    public var authorizationState:AuthorizationState = .authorized
    public var permissionCalls=0,scheduleCalls=0
    public var authorize:(() async throws -> Void)?,rewrite:((Alarm) async throws -> Alarm)?
    public var lastTitle:String?,hadCountdown=false,hadPaused=false
    public var records:[Alarm]=[],readFails=false,keepOnCancel=false,cancelled:[UUID]=[]
    public var alarms:[Alarm] {get throws {if readFails {throw MockError.read};return records}}
    public func cancel(id:UUID) throws {cancelled.append(id);if !keepOnCancel {records.removeAll{$0.id==id}}}
    public enum MockError:Error {case read}
    public struct AlarmConfiguration<M:AlarmMetadata> {
        public let countdownDuration:Alarm.CountdownDuration?,schedule:Alarm.Schedule?,attributes:AlarmAttributes<M>
        public init(countdownDuration:Alarm.CountdownDuration?=nil,schedule:Alarm.Schedule?=nil,attributes:AlarmAttributes<M>){self.countdownDuration=countdownDuration;self.schedule=schedule;self.attributes=attributes}
    }
    public func reset(){authorizationState = .authorized;permissionCalls=0;scheduleCalls=0;authorize=nil;rewrite=nil;lastTitle=nil;hadCountdown=false;hadPaused=false;records=[];readFails=false;keepOnCancel=false;cancelled=[]}
    public func requestAuthorization() async throws -> AuthorizationState {permissionCalls += 1;try await authorize?();return authorizationState}
    public func schedule<M>(id:UUID,configuration:AlarmConfiguration<M>) async throws -> Alarm {
        scheduleCalls += 1;lastTitle=configuration.attributes.presentation.alert.title.value
        hadCountdown=configuration.attributes.presentation.countdown != nil;hadPaused=configuration.attributes.presentation.paused != nil
        let value=Alarm(id:id,countdownDuration:configuration.countdownDuration,schedule:configuration.schedule,state:configuration.countdownDuration == nil ? .scheduled : .countdown)
        let accepted:Alarm
        if let rewrite {accepted=try await rewrite(value)}else{accepted=value}
        records.append(accepted);return accepted
    }
}
