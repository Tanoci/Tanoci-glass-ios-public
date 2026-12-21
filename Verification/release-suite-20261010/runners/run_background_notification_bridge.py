from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
from harness_copy import copy_if_changed
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/bg-bridge-check').resolve();scratch.mkdir(exist_ok=True)
fixtures=Path('work/background-notification-bridge')
sources=[product/'App/Platform/ConversationBackgroundNotifications.swift',product/'App/Services/WalkingNotifications.swift']
copies=[(p,scratch/'Sources/BackgroundNotificationBridge'/p.name) for p in sources]
copies += [(fixtures/'Stubs.swift',scratch/'Sources/BackgroundNotificationBridge/Stubs.swift'),(fixtures/'Tests.swift',scratch/'Tests/BackgroundNotificationBridgeTests/Tests.swift')]
copies += [(fixtures/(name+'.swift'),scratch/'Sources'/name/(name+'.swift')) for name in ['UserNotifications','UIKit','TanosiCore']]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"BackgroundNotificationBridgeCheck",targets:[
 .target(name:"UserNotifications"),.target(name:"UIKit"),.target(name:"TanosiCore"),
 .target(name:"BackgroundNotificationBridge",dependencies:["UserNotifications","UIKit","TanosiCore"]),
 .testTarget(name:"BackgroundNotificationBridgeTests",dependencies:["BackgroundNotificationBridge","UserNotifications","TanosiCore"])])
''')
cmd=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(cmd,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/background-notification-bridge.log')
with logpath.open('wb') as out:
 for raw in process.stdout:
  out.write(raw);out.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
assert result==0 and 'Executed 1 test, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/background-notification-bridge';folder.mkdir(exist_ok=True)
files=list(sources)
for fixture in fixtures.glob('*.swift'):
 destination=folder/fixture.name;copy_if_changed(fixture,destination);files.append(destination)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=1,failures=0,nativeRuntimeVerified=False,
 scope='Exact ConversationBackgroundNotifications including canImport(UserNotifications) factory and exact WalkingNotifications delegate compiled/executed with synthetic UserNotifications/UIKit and walking-session types. One end-to-end lifecycle case verifies category registration precedes authorization, preserves other categories, removes stale alerts, emits only fixed local text, current voice open/stop, duplicate old voice action rejection after replacement, and independent walking stop through the same delegate. No Apple typecheck/link, OS delivery/permission behavior, actual walking Core execution in this fixture or physical background claim.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/background-notification-bridge.json').write_text(json.dumps(record,indent=2)+'\n')
