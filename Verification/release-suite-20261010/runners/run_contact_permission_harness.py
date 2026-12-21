from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/contact-perm-check').resolve();scratch.mkdir(exist_ok=True)
app=product/'App/Services/PhoneContactPermissionSettings.swift';sources=[app]
copies=[(app,scratch/'Sources/ContactPermissionHarness'/app.name)]
fixtures=[(Path('work/contact-permission-harness')/(n+'.swift'),'Sources/'+n+'/'+n+'.swift') for n in ['UIKit','Combine','Contacts']]
fixtures += [(Path('work/contact-permission-harness/Tests.swift'),'Tests/ContactPermissionTests/Tests.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"ContactPermissionCheck",targets:[.target(name:"Combine"),.target(name:"UIKit"),.target(name:"Contacts"),
.target(name:"ContactPermissionHarness",dependencies:["Combine","UIKit","Contacts"]),
.testTarget(name:"ContactPermissionTests",dependencies:["ContactPermissionHarness","UIKit","Contacts"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/contact-permission-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 14 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/contact-permission-harness';folder.mkdir(exist_ok=True);files=list(sources)
for path,_ in fixtures:
 target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=14,failures=0,nativeRuntimeVerified=False,
 scope='Exact PhoneContactPermissionSettings with explicit UIKit, Contacts and Combine mocks. Fourteen cases cover read-only status, full versus limited access, explicit undecided-only request, arbitrary-queue callback, duplicate taps, denial/error, inactive alert, background, timeout, cancellation and stale owner. Contact fetch and call/message APIs deliberately absent. Native Apple type checking, contacts prompt, SwiftUI rendering and device execution remain unverified.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/contact-permission-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
