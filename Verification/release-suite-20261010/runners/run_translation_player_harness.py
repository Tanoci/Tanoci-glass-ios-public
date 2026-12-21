from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
from harness_copy import copy_if_changed
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/tr-player-check').resolve();scratch.mkdir(exist_ok=True)
fixtures=Path('work/translation-player-harness')
sources=[product/'App/Platform'/n for n in ['TranslationPCMPlayer.swift','TranslationAudioSession.swift']]
core=list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(p,scratch/'Sources/TranslationPlayerHarness'/p.name) for p in sources]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in core]
copies += [(fixtures/'Tests.swift',scratch/'Tests/TranslationPlayerTests/Tests.swift'),(fixtures/'AVFoundation.swift',scratch/'Sources/AVFoundation/AVFoundation.swift')]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"TranslationPlayerCheck",targets:[.target(name:"AVFoundation"),.target(name:"TanosiCore"),
 .target(name:"TranslationPlayerHarness",dependencies:["AVFoundation","TanosiCore"]),
 .testTarget(name:"TranslationPlayerTests",dependencies:["TranslationPlayerHarness","AVFoundation","TanosiCore"])])
''')
cmd=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(cmd,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/translation-player-harness.log')
with logpath.open('wb') as out:
 for raw in process.stdout:
  out.write(raw);out.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
assert result==0 and 'Executed 6 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/translation-player-harness';folder.mkdir(exist_ok=True);files=sources+core
for fixture in fixtures.glob('*.swift'):
 destination=folder/fixture.name;copy_if_changed(fixture,destination);files.append(destination)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=6,failures=0,nativeRuntimeVerified=False,
 scope='Exact TranslationPCMPlayer and TranslationAudioSession with real Core and synthetic AVFoundation. Six cases verify enhancement frozen before asynchronous begin preparation, unchanged disabled PCM and played-byte completion, late completion retirement, actual session factory glasses-only processing, next-turn preference refresh and route loss before enqueue. No Apple SDK typecheck/link, real mixer render, acoustic output or hardware route claim.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/translation-player-harness.json').write_text(json.dumps(record,indent=2)+'\n')
