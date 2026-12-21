from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime, timezone
import subprocess, json, hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0], 'work/run_core_tests.py', 'exec'), scope, scope)
product=scope['product']; scratch=Path('work/hermes-voice-check').resolve(); scratch.mkdir(exist_ok=True)
apps=[product/'App/Services'/n for n in ['LiveVoiceConversation.swift','ConversationButtonUpload.swift','DeviceConfirmationModel.swift','PhoneToolWriteConsent.swift','PhonePerplexityConsent.swift','PhoneHermesPersonalization.swift','PhonePersonalizationConsent.swift']]
apps += [product/'App/Platform'/n for n in ['ConversationAudioRouter.swift','ConversationGlassesOutput.swift','ConversationStartupNotice.swift','ConversationSearchProgress.swift']]
sources=apps+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(p,scratch/'Sources/HermesVoiceHarness'/p.name) for p in apps]
copies += [(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[len(apps):]]
fixtures=Path('work/hermes-voice-harness')
copies += [(fixtures/'AVFoundation.swift',scratch/'Sources/AVFoundation/AVFoundation.swift')]
copies += [(fixtures/'Stubs.swift',scratch/'Sources/HermesVoiceHarness/Stubs.swift'),(fixtures/'Tests.swift',scratch/'Tests/HermesVoiceTests/Tests.swift')]
for a,b in copies: b.parent.mkdir(parents=True,exist_ok=True); copy_if_changed(a,b)
combine=scratch/'Sources/Combine/Combine.swift';combine.parent.mkdir(exist_ok=True)
combine.write_text('@_exported import FoundationNetworking\npublic protocol ObservableObject: AnyObject {}\n@propertyWrapper public struct Published<Value> { public var wrappedValue: Value; public init(wrappedValue: Value) { self.wrappedValue = wrappedValue } }\n')
fixtureSource=product/'Tests/TanosiCoreTests/HermesPersonalizationTests.swift'
# Reuse only fixture definitions, not the Core test suite or private production code.
(scratch/'Tests/HermesVoiceTests/HermesFixtures.swift').write_text(fixtureSource.read_text(encoding='utf-8').split('@MainActor final class HermesPersonalizationTests:')[0],encoding='utf-8')
memoryFixtureSource=product/'Tests/TanosiCoreTests/ConversationMemoryTests.swift'
(scratch/'Tests/HermesVoiceTests/MemoryFixtures.swift').write_text(memoryFixtureSource.read_text(encoding='utf-8').split('@MainActor final class ConversationMemoryTests:')[0],encoding='utf-8')
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"HermesVoiceCheck",targets:[.target(name:"TanosiCore"),.target(name:"Combine"),.target(name:"AVFoundation"),
.target(name:"HermesVoiceHarness",dependencies:["TanosiCore","Combine","AVFoundation"]),
.testTarget(name:"HermesVoiceTests",dependencies:["HermesVoiceHarness","TanosiCore","AVFoundation"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/hermes-voice-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw); destination.flush(); line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']): print(line,flush=True)
result=process.wait(); log=logpath.read_text(encoding='utf-8',errors='replace')
if result: raise SystemExit(result)
assert 'Executed 134 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/hermes-voice-harness'; folder.mkdir(exist_ok=True)
for name in ['Stubs.swift','Tests.swift','AVFoundation.swift']: copy_if_changed(fixtures/name,folder/name)
copy_if_changed(scratch/'Tests/HermesVoiceTests/HermesFixtures.swift',folder/'HermesFixtures.swift')
copy_if_changed(scratch/'Tests/HermesVoiceTests/MemoryFixtures.swift',folder/'MemoryFixtures.swift')
copy_if_changed(combine,folder/'Combine.swift')
files=sources+[fixtureSource,memoryFixtureSource]+list(folder.glob('*.swift'))
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=134,failures=0,nativeRuntimeVerified=False,liveHTTPVerified=False,
    scope='Exact LiveVoiceConversation, ConversationAudioRouter, ConversationGlassesOutput, DeviceConfirmationModel, PhoneHermesPersonalization and PhonePersonalizationConsent with real Core on Windows. Nineteen original startup, preview, consent and memory cases plus seventy audio/router and actual socket event-loop cases. AVFoundation and phone capture are test doubles; module-local URLSession/URLSessionWebSocketTask receive synthetic credentials and in-memory protocol packets only. SDK capture uses real MainConversationGlassesInput with a controlled transport double. Covers phone and SDK first PCM, exact A2DP confirmation/cancellation, stale selection and rapid cancelled-choice retirement isolation, physical playback completion/tail, tool pause/stop barrier and safe resume, captured device busy, one watchdog retry, heartbeat during slow SDK stop/restart, idle reconnect, borrowed cue retirement, route loss and failed native deactivation lease retention. Eight further cases cover independent phone capture/A2DP output selection without BLE, explicit phone output, denied permission, stale route attribution, frozen input, main event-loop echo admission and selection cleanup. Eight further response-boundary cases verify later BLE/OS output promotion, no pre-attribution playback, independent heartbeat, actual 15-second attribution timeout, cancellation, latched target, in-flight SDK restart, unchanged phone route and no mid-reply selection. Eleven recovered-transport cases verify successful current-transport PCM plus new VAD admission, the real 100ms in-flight race, expiry, old send completion isolation, control/queued/captured frame exclusion, ignored old tools/audio/text, stop, errors and repeated recovery. Twelve startup-notice cases cover exact output player chunking/budget, physical completion, cancellation/deactivation/tail barrier, seven-second deadline, stale completion, original startup sequencing, preview/no-output/missing-asset skip and recovery no-replay. Asset loading is a size-matched fixture; shipped Android assets are separately hash-verified. Ten button-session cases cover current-owner submission, pre-permission buffering, withheld ordinary capture, actual control/PCM send serialization, paced upload, early response handoff, stop/late native send retirement, duplicate/invalid input, preparing-only glasses notice and explicit answer interruption. SDK button event collection is not connected. Fourteen text-chat cases additionally verify no microphone permission/capture, muted reply, literal input and provider-noise rejection, bounds, duplicate send, heartbeat, playback-only phone and attributed glasses output, physical playback/tail, speaker ownership, send failure without replay, stop/late attribution, mode switch, idle expiry, literal tool authority/continuation and stale slow tool results. Three additional exact PhoneToolWriteConsent tests cover local preference defaults/reopen/per-scope revision, corrupt revision rejection and simulated persistence failure. Four additional exact Perplexity preferences tests cover separate default/persistence, pre-prompt admission and no pending-request replay, revocation epoch, failure/corruption, background and dismissal. No external network, actual broker acceptance, Apple SDK typecheck/link, hardware PCM/A2DP acoustics or SwiftUI rendering verified Twelve further progress cases exercise the actual ConversationSearchProgress controller and live event loop: fixed local categories, mute/no asset load, owner/stage recheck after loading, request identity, cancellation/late player callbacks,207360-byte bounded output, real7-second stalled-playback deadline, no microphone in spoken text, tool-receipt drain and stop/late result retirement. Progress asset fixtures are controlled zero PCM; shipped nine Android assets separately hash verified. Ten further background cases cover established phone/SDK capture, foreground return without restart, permission/output-choice cancellation, text/preview exclusion, reconnection ownership, stale stop/failure isolation, SDK retirement before disconnect and loss of attributed output in background.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/hermes-voice-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
