from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime,timezone
import hashlib,json,subprocess
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=scope['scratch'];package=scratch/'Package.swift';original=package.read_bytes()
core=list((product/'Sources/TanosiCore').glob('*.swift'))
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core)
source=product/'App/Platform/ConversationGlassesOutput.swift'
fixtures=Path('work/glasses-output-harness')
copies=[(source,scratch/'Sources/GlassesOutputHarness/ConversationGlassesOutput.swift'),
    (fixtures/'AVFoundation.swift',scratch/'Sources/AVFoundation/AVFoundation.swift'),
    (fixtures/'Tests.swift',scratch/'Tests/GlassesOutputTests/Tests.swift')]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
# Other shared-harness targets are absent from this temporary manifest.
nextPackage=original.decode('utf-8').replace('    targets: [','    targets: [\n        .target(name:"AVFoundation"),\n        .target(name:"GlassesOutputHarness",dependencies:["TanosiCore","AVFoundation"]),\n        .testTarget(name:"GlassesOutputTests",dependencies:["TanosiCore","GlassesOutputHarness","AVFoundation"]),')
try:
 package.write_text(nextPackage,encoding='utf-8')
 command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','GlassesOutputTests',
     '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
 process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
 logpath=Path('work/glasses-output-harness.log')
 with logpath.open('wb') as f:
  for line in process.stdout:
   f.write(line);f.flush();text=line.decode('utf-8',errors='replace').strip()
   if any(x in text for x in ['error:','Fatal error','Executed','Build complete']):print(text,flush=True)
 status=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
 if status:raise SystemExit(status)
 assert 'Executed 18 tests, with 0 failures' in log
 assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
 folder=product/'Verification/glasses-output-harness';folder.mkdir(exist_ok=True)
 files=[source,*core]
 for p in fixtures.glob('*.swift'):
  target=folder/p.name;copy_if_changed(p,target);files.append(target)
 record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=18,failures=0,nativeRuntimeVerified=False,
  scope='Exact complete ConversationGlassesOutput on Windows with mocked AVFoundation. Thirteen tests cover exact A2DP UID, no microphone/permission, PCM conversion/completion, byte budget, stale playback, route loss both before enqueue and through actual NotificationCenter, preparation cancellation, engine/activation/deactivation failure and borrowed cue retirement. Three additional tests cover playback-only text phone output without permission/tap, route loss without unattributed Bluetooth fallback, and deactivation retirement. No real Apple typecheck, A2DP route timing, acoustic output or customer main voice integration verified',
  sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
 (product/'Verification/glasses-output-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:package.write_bytes(original)
