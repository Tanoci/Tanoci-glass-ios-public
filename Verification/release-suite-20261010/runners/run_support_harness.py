from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/support-check').resolve();scratch.mkdir(exist_ok=True)
app=product/'App/Services/PhoneSupportDiagnostics.swift';sources=[app]+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(app,scratch/'Sources/SupportHarness'/app.name)]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[1:]]
fixtures=[(Path('work/support-harness')/(n+'.swift'),'Sources/'+n+'/'+n+'.swift') for n in ['UIKit','AVFoundation','CoreLocation','CoreBluetooth']]
fixtures += [(Path('work/support-harness/Tests.swift'),'Tests/SupportTests/Tests.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"SupportCheck",targets:[.target(name:"TanosiCore"),.target(name:"UIKit"),.target(name:"AVFoundation"),.target(name:"CoreLocation"),.target(name:"CoreBluetooth"),
.target(name:"SupportHarness",dependencies:["TanosiCore","UIKit","AVFoundation","CoreLocation","CoreBluetooth"]),
.testTarget(name:"SupportTests",dependencies:["SupportHarness","TanosiCore","UIKit","AVFoundation","CoreLocation","CoreBluetooth"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/support-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 7 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/support-harness';folder.mkdir(exist_ok=True);files=list(sources)
for path,_ in fixtures:
 target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=7,failures=0,nativeRuntimeVerified=False,
 scope='Exact PhoneSupportDiagnostics and Core sources on Windows with explicit UIKit/AVFoundation/CoreLocation/CoreBluetooth permission facts and URL security-scope mocks. Seven cases cover read-only environment mapping, denied/undecided distinctions, frozen entry snapshot, startup restore/checkpoint and idempotency, immutable verified attachments, failed readback scope retirement, and cancelled startup. File I/O is real Windows Foundation. No Apple permission prompt, SwiftUI rendering, actual share/document picker, iCloud readback, Keychain, file protection or crash capture verified. No network calls.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/support-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
