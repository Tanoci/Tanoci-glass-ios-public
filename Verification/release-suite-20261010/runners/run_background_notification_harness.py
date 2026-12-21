from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
from harness_copy import copy_if_changed
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/background-notification-check').resolve();scratch.mkdir(exist_ok=True)
source=product/'App/Platform/ConversationBackgroundNotifications.swift';fixture=Path('work/background-notification-harness/Tests.swift')
copies=[(source,scratch/'Sources/BackgroundNotificationHarness/ConversationBackgroundNotifications.swift'),(fixture,scratch/'Tests/BackgroundNotificationTests/Tests.swift')]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"BackgroundNotificationCheck",targets:[.target(name:"BackgroundNotificationHarness"),.testTarget(name:"BackgroundNotificationTests",dependencies:["BackgroundNotificationHarness"])])
''')
cmd=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(cmd,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/background-notification-harness.log')
with logpath.open('wb') as out:
 for raw in process.stdout:
  out.write(raw);out.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
assert result==0 and 'Executed 14 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
dest=product/'Verification/background-notification-harness/Tests.swift';dest.parent.mkdir(exist_ok=True);copy_if_changed(fixture,dest)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=14,failures=0,nativeRuntimeVerified=False,
 scope='Exact App ConversationBackgroundNotifications controller on Windows with controlled authorization, post and remove operations. Fourteen cases cover owner admission, permission denial/late completion, foreground-only authorization, stale/repeated/unknown actions, exact current stop, delayed post cancellation, rapid lifecycle transitions, separate publication IDs, late failures, and startup cleanup. Native UserNotifications factory/delegate/category installation and physical background execution are not compiled or executed on Windows.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in [source,dest]])
(product/'Verification/background-notification-harness.json').write_text(json.dumps(record,indent=2)+'\n')
