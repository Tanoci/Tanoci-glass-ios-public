from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime,timezone
import hashlib,json,subprocess
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/phone-conversation-audio-check').resolve();scratch.mkdir(exist_ok=True)
source=product/'App/Platform/PhoneConversationAudio.swift';additional=[product/'App/Platform'/n for n in ['ConversationAudioRouter.swift','ConversationGlassesOutput.swift','ConversationStartupNotice.swift']];core=list((product/'Sources/TanosiCore').glob('*.swift'))
fixtures=Path('work/phone-conversation-audio-harness')
copies=[(source,scratch/'Sources/PhoneAudioHarness/PhoneConversationAudio.swift'),(fixtures/'AVFoundation.swift',scratch/'Sources/AVFoundation/AVFoundation.swift'),(fixtures/'Tests.swift',scratch/'Tests/PhoneAudioTests/Tests.swift')]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in core]
copies += [(p,scratch/'Sources/PhoneAudioHarness'/p.name) for p in additional]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"PhoneAudioCheck",targets:[.target(name:"TanosiCore"),.target(name:"AVFoundation"),
.target(name:"PhoneAudioHarness",dependencies:["TanosiCore","AVFoundation"]),.testTarget(name:"PhoneAudioTests",dependencies:["PhoneAudioHarness","TanosiCore","AVFoundation"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/phone-conversation-audio-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 33 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/phone-conversation-audio-harness';folder.mkdir(exist_ok=True);files=[source,*additional,*core]
for p in fixtures.glob('*.swift'):
 target=folder/p.name;copy_if_changed(p,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=33,failures=0,nativeRuntimeVerified=False,
 scope='Exact complete PhoneConversationAudio, ConversationAudioRouter and ConversationGlassesOutput with real Core MicrophoneMailbox and controlled AVFoundation mock on Windows. Phone speaker/voiceChat and exact confirmed A2DP output/default mode retain built-in microphone; permission, unique input/output identity, PCM mailbox splitting/suppression/overflow, playback conversion/budget/tail/stale completion, route loss before enqueue and Foundation NotificationCenter, native failure/cancel/generation/borrowed-session retirement are exercised. Four integration cases run the actual router together with actual phone adapter, covering attributed A2DP capture/playback, explicit phone override, route-loss sealing before failure callback and cancellation with retained deactivation ownership. Nine further cases cover a new A2DP candidate while idle, loss before a response, refusal to move playing answers, response-boundary promotion retaining the phone input, permanent glasses expectation, failed retirement and failed capture rebuild, and continuing microphone continuity while borrowed navigation output is forbidden during unresolved attribution. New responses also retire the previous physical queue without reactivating the shared native session and ignore its late completion. An additional startup notice/capture integration case verifies no actual phone tap before physical notice completion, deactivation retry and250ms tail, then the same built-in mic and exact A2DP route receive real-mailbox fixture PCM. Converter emits fixture PCM, not real resampling. No Apple typecheck, hardware mic/A2DP route timing/acoustics, actual permission UI or capture verified.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/phone-conversation-audio-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
