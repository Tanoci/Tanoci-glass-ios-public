from harness_copy import copy_if_changed
from pathlib import Path
import subprocess,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/clock-check').resolve();scratch.mkdir(exist_ok=True)
sources=[product/'App/Services/PhoneClockScheduler.swift',product/'App/Platform/PhoneAlarmKitPort.swift',product/'ClockShared/TanosiAlarmMetadata.swift']+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(p,scratch/'Sources/ClockHarness'/p.name) for p in sources[:3]]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[3:]]
fixtures=[(Path('work/clock-harness/Tests.swift'),'Tests/ClockTests/Tests.swift'),(Path('work/clock-harness/AlarmKit.swift'),'Sources/AlarmKit/AlarmKit.swift'),(Path('work/clock-harness/SwiftUI.swift'),'Sources/SwiftUI/SwiftUI.swift'),(Path('work/current-location-harness/UIKit.swift'),'Sources/UIKit/UIKit.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"ClockCheck",targets:[.target(name:"TanosiCore"),.target(name:"SwiftUI"),.target(name:"UIKit"),.target(name:"AlarmKit",dependencies:["SwiftUI"]),
.target(name:"ClockHarness",dependencies:["TanosiCore","AlarmKit","SwiftUI","UIKit"]),
.testTarget(name:"ClockTests",dependencies:["ClockHarness","TanosiCore","AlarmKit","UIKit"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/clock-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 21 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/clock-harness';folder.mkdir(exist_ok=True)
files=list(sources)
for fixture,_ in fixtures:
 target=folder/fixture.name;copy_if_changed(fixture,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=21,failures=0,nativeRuntimeVerified=False,customerClockSourceConnected=True,
 scope='Exact PhoneClockScheduler, PhoneAlarmKitPort and shared metadata sources compiled on Windows with explicit AlarmKit/SwiftUI/UIKit mocks. Twenty-one tests cover timer/alarm parameters, authorization, readback ID/schedule/state, uncertain commit, no retry, cancellation, foreground changes physical retirement, managed list failures and exact-ID cancellation/readback. Native Apple typechecking, widget AppIntents, Live Activity rendering, system scheduling and audible alerts remain unverified',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/clock-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
copy_if_changed(logpath,product/'Verification/clock-harness.txt')
