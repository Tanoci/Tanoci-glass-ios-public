import Foundation
import TanosiCore

/// Progress uses the already selected response output. It never opens capture,
/// chooses a new route, synthesizes speech or interrupts another audio owner.
@MainActor final class ConversationSearchProgress {
    typealias Policy=MainSearchProgressPolicy
    private let audio:ConversationAudioRouter,read:@MainActor(Policy.Notice) async throws -> Data
    private let gateProvider:@MainActor(Bool)->Policy.AudioGate
    private var policy:Policy?,owner:Policy.Owner?,pending=false,requestID:UUID?
    private var task:Task<Void,Never>?,timerID:UUID?,playingID:UUID?
    private(set) var preparingAnswer=false
    init(audio:ConversationAudioRouter,read:@escaping @MainActor(Policy.Notice) async throws -> Data = { try await ChirpSpeech.synthesize($0.text) },
         gate:@escaping @MainActor(Bool)->Policy.AudioGate) {self.audio=audio;self.read=read;gateProvider=gate}
    /// `initialDelayMS`/`intervalMS`: when the first notice plays and how often it continues (#377: with Claude
    /// the whole wait is covered, so a quick answer gets no notice and a long one hears one every few seconds).
    func begin(owner:Policy.Owner,question:String,localOrWeather:Bool,initialDelayMS:Int64=700,intervalMS:Int64=10_000) {
        if self.owner != owner {
            reset();self.owner=owner
            policy=try? Policy(owner:owner,startNotice:Policy.selectStart(question:question,publicQueryAllowed:PublicSearchQueryPolicy.allowed(question),localOrWeather:localOrWeather),startedAtMS:WalkingClock.milliseconds,
                               initialDelayMS:initialDelayMS,intervalMS:intervalMS)
        }
        preparingAnswer=false;requestID=nil;policy?.resumeSearch(owner:owner);pending=true;startTimer()
    }
    func observe(owner:Policy.Owner,progress:MainSearchCoordinator.Progress) {
        guard self.owner==owner,pending,policy != nil else{return}
        if progress.stage == .searching,requestID==nil {requestID=progress.requestID}
        guard progress.requestID==requestID else{return}
        switch progress.stage {
        case .readingSources:policy?.observe(owner:owner,stage:.readingSources)
        case .repairingCoverage:policy?.observe(owner:owner,stage:.checkingDetails)
        case .searching,.completed:break // Completion alone never invents an audible stage.
        }
    }
    func prepareAnswer() {
        guard let owner,policy != nil else{return}
        policy?.observe(owner:owner,stage:.preparingAnswer);preparingAnswer=true;pending=true;startTimer()
    }
    func pauseAndDrain() async {
        let old=task;cancelPending();await old?.value
    }
    /// `gentle` (#377, Claude): the sentence being spoken finishes instead of being cut off mid-word.
    func finish(gentle:Bool=false) async {
        if gentle {letCurrentCueFinish()} else {await pauseAndDrain()}
        if let owner {policy?.finish(owner:owner)};preparingAnswer=false
    }
    /// #377: no new notices, but the one being spoken ends its sentence ("잠시만요. 지금 찾아…" was cut off).
    /// Nothing waits for it: searching goes on meanwhile; only the answer's audio waits (`waitForCueToFinish`).
    func letCurrentCueFinish() {
        guard playingID != nil, let running=task else {cancelPending();return}
        pending=false;timerID=nil;letFinish=true
        finishing=running;task=nil
    }
    /// Before the answer plays: the rest of a notice that is still being spoken (under a second or two).
    func waitForCueToFinish() async {
        await finishing?.value;finishing=nil
    }
    private var letFinish=false
    /// A notice is ending its sentence (see `letCurrentCueFinish`).
    var cueFinishing:Bool {letFinish && playingID != nil}
    private var finishing:Task<Void,Never>?
    func reset() {
        cancelPending();if let owner {policy?.finish(owner:owner)}
        policy=nil;owner=nil;requestID=nil;preparingAnswer=false
    }
    private func cancelPending() {
        pending=false;timerID=nil;task?.cancel();task=nil;letFinish=false
        if playingID != nil {audio.interruptOutput();playingID=nil}
    }
    private func gate()->Policy.AudioGate {
        let current=gateProvider(playingID != nil)
        return .init(owner:current.owner,active:current.active,workPending:pending && current.workPending,voiceEnabled:current.voiceEnabled,
            muted:current.muted,audioBusy:current.audioBusy,answerPlaying:current.answerPlaying)
    }
    private func startTimer() {
        guard task==nil,policy != nil,pending else{return}
        let id=UUID();timerID=id
        task=Task { [weak self] in
            guard let self else{return}
            // A notice still finishing its sentence is not talked over.
            await self.finishing?.value
            while !Task.isCancelled,self.timerID==id,self.pending {
                let gate=self.gate()
                if let cue=self.policy?.next(nowMS:WalkingClock.milliseconds,gate:gate) {await self.play(cue,timer:id)}
                do{try await Task.sleep(nanoseconds:100_000_000)}catch{return}
            }
        }
    }
    private func play(_ cue:Policy.Cue,timer:UUID) async {
        guard timerID==timer,!Task.isCancelled,policy?.canPlay(cue,gate:gate())==true,
              let pcm=try? await read(cue.notice),!pcm.isEmpty,pcm.count.isMultiple(of:2),pcm.count<=336_000,
              timerID==timer,!Task.isCancelled,policy?.canPlay(cue,gate:gate())==true else{return}
        let playback=UUID();playingID=playback
        defer {if playingID==playback {audio.interruptOutput();playingID=nil;letFinish=false}}
        let deadline=ProcessInfo.processInfo.systemUptime+7
        var offset=0
        do {
            while offset<pcm.count || audio.isPlaying {
                try Task.checkCancellation()
                guard playingID==playback,ProcessInfo.processInfo.systemUptime<deadline,
                      letFinish || (timerID==timer && policy?.canPlay(cue,gate:gate())==true) else{return}
                if offset<pcm.count {
                    let end=min(offset+9_600,pcm.count)
                    if audio.availablePlaybackBytes>=end-offset {try audio.play(pcm.subdata(in:offset..<end));offset=end;continue}
                }
                try await Task.sleep(nanoseconds:5_000_000)
            }
        } catch {return} // Optional local progress failure cannot turn retrieval into success/failure.
    }
}
