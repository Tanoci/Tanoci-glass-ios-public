from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime,timezone
import hashlib,json,subprocess
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=scope['scratch'];package=scratch/'Package.swift';original=package.read_bytes()
core=list((product/'Sources/TanosiCore').glob('*.swift'))
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core)
source=product/'App/Platform/TranslationAudioSession.swift'
fixtures=Path('work/translation-audio-harness')
copies=[(source,scratch/'Sources/TranslationAudioHarness/TranslationAudioSession.swift'),
    (fixtures/'AVFoundation.swift',scratch/'Sources/AVFoundation/AVFoundation.swift'),
    (fixtures/'Player.swift',scratch/'Sources/TranslationAudioHarness/Player.swift'),
    (fixtures/'Tests.swift',scratch/'Tests/TranslationAudioTests/Tests.swift')]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
# Other shared-harness targets are absent from this temporary manifest.
nextPackage=original.decode('utf-8').replace('    targets: [','    targets: [\n        .target(name:"AVFoundation"),\n        .target(name:"TranslationAudioHarness",dependencies:["TanosiCore","AVFoundation"]),\n        .testTarget(name:"TranslationAudioTests",dependencies:["TanosiCore","TranslationAudioHarness","AVFoundation"]),')
try:
 package.write_text(nextPackage,encoding='utf-8')
 command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','TranslationAudioTests',
     '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
 process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
 logpath=Path('work/translation-audio-harness.log')
 with logpath.open('wb') as f:
  for line in process.stdout:
   f.write(line);f.flush();text=line.decode('utf-8',errors='replace').strip()
   if any(x in text for x in ['error:','Fatal error','Executed','Build complete']):print(text,flush=True)
 status=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
 if status:raise SystemExit(status)
 assert 'Executed 10 tests, with 0 failures' in log
 assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
 folder=product/'Verification/translation-audio-harness';folder.mkdir(exist_ok=True)
 files=[source,*core]
 for p in fixtures.glob('*.swift'):
  target=folder/p.name;copy_if_changed(p,target);files.append(target)
 record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=10,failures=0,nativeRuntimeVerified=False,
  scope='Exact complete App TranslationAudioSession compiled/executed with real Core and mock AVFoundation/TranslationPCMPlayer. Eight adapter tests cover success/restart, failed native deactivation ownership, caller cancellation, concurrent stop, player-release ordering, activated-start failure, failed activation isolation and stale permission. Two more run the real LiveTranslationSession plus this adapter and ActivityCoordinator to prove successful-stop and failed-start audio leases remain held through actual mocked deactivation failure. No real AVAudioSession, A2DP, PCM conversion, render or Apple typechecking is claimed.',
  sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
 (product/'Verification/translation-audio-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:package.write_bytes(original)
